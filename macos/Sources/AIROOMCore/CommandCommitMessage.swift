import Foundation

/// The message of a per-file commit in a command room: the member's own words,
/// then trailers that tie the commit to its room, task and member.
public enum CommandCommitMessage {
    public static let maxSubject = 72
    public static let trailerPrefix = "AIROOM-"

    /// Trailers that say who did the work. A member cannot write them itself:
    /// AI Room adds its own, and GitHub credits co-authors from these lines.
    static let identityTrailers = ["co-authored-by:", "signed-off-by:", "reviewed-by:", "acked-by:",
                                   "tested-by:", "reported-by:", "suggested-by:", "helped-by:"]

    static func isForgedTrailer(_ line: Substring) -> Bool {
        let key = line.trimmingCharacters(in: .whitespaces).lowercased()
        return key.hasPrefix(trailerPrefix.lowercased()) || identityTrailers.contains { key.hasPrefix($0) }
    }

    public static func make(summary: String, path: String, room: UUID, task: UUID, member: String) -> String {
        // Lines keep their indentation; only forged trailers are dropped.
        func blank(_ line: Substring) -> Bool { line.trimmingCharacters(in: .whitespaces).isEmpty }
        var lines = summary.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !isForgedTrailer($0) }[...]
        while let first = lines.first, blank(first) { lines.removeFirst() }
        while let last = lines.last, blank(last) { lines.removeLast() }
        var subject = lines.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        var rest = lines.dropFirst()
        while let first = rest.first, blank(first) { rest.removeFirst() }
        var body = rest.joined(separator: "\n")
        if subject.isEmpty { subject = "Update \(path)" }
        if subject.count > maxSubject {
            // Keep every word: the cut part leads the body.
            body = (String(subject.dropFirst(maxSubject - 1)) + (body.isEmpty ? "" : "\n\n" + body))
            subject = String(subject.prefix(maxSubject - 1)) + "…"
        }
        var message = subject
        if !body.isEmpty { message += "\n\n" + body }
        message += "\n\n\(trailerPrefix)Room: \(room.uuidString)"
        message += "\n\(trailerPrefix)Task: \(task.uuidString)"
        message += "\n\(trailerPrefix)Member: \(oneLine(member))"
        return message
    }

    private static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
