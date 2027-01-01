import Foundation

/// One thing to ask the disk about a path.
public struct PathQuestion: Hashable, Sendable {
    public enum Subject: Sendable {
        /// The entry itself: whether it is there and whether it is a link.
        case entry
        /// Where the whole path leads once the system has followed every link.
        case target
    }
    public let subject: Subject
    public let path: String
    public init(_ subject: Subject, _ path: String) { self.subject = subject; self.path = path }

    // By bytes: for Swift, names that differ only in how an accent is composed
    // are equal, but NTFS and ext4 keep them as two entries.
    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.subject == rhs.subject && lhs.path.utf8.elementsEqual(rhs.path.utf8)
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(subject)
        for byte in path.utf8 { hasher.combine(byte) }
    }
}

public enum PathAnswer: Equatable, Sendable {
    /// For an entry the text of its link, for a target the place it leads to.
    case leads(to: String)
    /// There, and not a link.
    case present
    case absent
    /// There, but certain to lead nowhere.
    case nowhere
    /// The disk did not say. Asking again may help.
    case unknown

    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.leads(let one), .leads(let other)): one.utf8.elementsEqual(other.utf8)
        case (.present, .present), (.absent, .absent), (.nowhere, .nowhere), (.unknown, .unknown): true
        default: false
        }
    }
}

/// Where a path ends up after following its links.
public enum PathLanding: Equatable, Sendable {
    case at(String)
    /// Certain to lead nowhere, such as a loop of links.
    case nowhere
    /// The disk could not be read, so this path may lead to any file.
    case unknown
}

/// What one decision read from the disk. Each question is read once, so many
/// paths share the folders above them, and all of it can be checked again
/// before anyone relies on it.
public final class PathReadings {
    public typealias Read = (PathQuestion) -> PathAnswer

    /// How often a question without an answer is asked. At once, because claims
    /// are made on the main actor: whoever needs longer has to come back later.
    public static let tries = 3

    private let read: Read
    private var answers: [PathQuestion: PathAnswer] = [:]
    private var asked: [PathQuestion] = []

    public init(read: @escaping Read) { self.read = read }

    public func answer(_ question: PathQuestion) -> PathAnswer {
        if let known = answers[question] { return known }
        let answer = Self.ask(question, read: read)
        answers[question] = answer
        asked.append(question)
        return answer
    }

    /// Whether every answer still holds. Then all of them were true at one moment,
    /// between the last first reading and this check, unless an entry was changed
    /// and changed back. What could not be read is not compared.
    public func stillHold() -> Bool {
        asked.allSatisfy { answers[$0] == .unknown || Self.ask($0, read: read) == answers[$0] }
    }

    public static func ask(_ question: PathQuestion, read: Read) -> PathAnswer {
        for _ in 1..<tries {
            let answer = read(question)
            if answer != .unknown { return answer }
        }
        return read(question)
    }
}

#if !os(Windows)
extension PathAnswer {
    /// What the entry itself is. Only an answer from the system counts as "not a
    /// link": a failed reading looks the same in the Cocoa error alone.
    public init(entry path: String, files: FileManager) {
        do { self = .leads(to: try files.destinationOfSymbolicLink(atPath: path)) }
        catch {
            let cocoa = error as? CocoaError
            switch (error as? POSIXError ?? cocoa?.underlying as? POSIXError)?.code {
            case .EINVAL?: self = .present
            // A name or path the system finds too long cannot be opened as spelled,
            // and that does not change by asking again.
            case .ENOENT?, .ENOTDIR?, .ENAMETOOLONG?: self = .absent
            case nil where cocoa?.code == .fileReadNoSuchFile || cocoa?.code == .fileNoSuchFile: self = .absent
            default: self = .unknown
            }
        }
    }
}
#endif
