import Foundation

/// How an operating system spells paths. Spelling only: links, short names and
/// what is on the disk need `FolderBoundary` or, on
/// Windows, `WindowsLandingPath`. Both sets of rules exist on every
/// host, so the Windows ones are tested on all of them.
public enum PathRules: Sendable {
    case posix, windows

    #if os(Windows)
    public static let current = PathRules.windows
    #else
    public static let current = PathRules.posix
    #endif

    /// The names between separators. Windows takes `\` as well as `/`. It is
    /// split by scalar there: Swift joins a combining mark to the separator
    /// before it, and a comparison by character would no longer see one.
    public func names(in path: String) -> [String] {
        switch self {
        case .posix: return path.split(separator: "/").map(String.init)
        case .windows: return path.unicodeScalars.split(whereSeparator: Self.isWindowsSeparator).map { String($0) }
        }
    }

    public func startsWithSeparator(_ path: String) -> Bool {
        switch self {
        case .posix: return path.hasPrefix("/")
        case .windows: return path.unicodeScalars.first.map(Self.isWindowsSeparator) ?? false
        }
    }

    public func endsWithSeparator(_ path: String) -> Bool {
        switch self {
        case .posix: return path.hasSuffix("/")
        case .windows: return path.unicodeScalars.last.map(Self.isWindowsSeparator) ?? false
        }
    }

    /// Whether the path names one place whatever the current folder and drive
    /// are: from the root, or on Windows from a drive or a network share.
    public func isAbsolute(_ path: String) -> Bool { rooted(path) != nil }

    /// An absolute path as the part above every name (`/`, `C:/`,
    /// `//server/share/`) and the names below it. nil for anything else, such as
    /// `name`, and on Windows `C:name`, `\name` and the device namespaces.
    public func rooted(_ path: String) -> (root: String, names: [String])? {
        switch self {
        case .posix: return path.hasPrefix("/") ? ("/", names(in: path)) : nil
        case .windows:
            let start = Array(path.unicodeScalars.prefix(3)), names = names(in: path)
            guard start.count == 3 else { return nil }
            if start[0].isASCII, start[0].properties.isAlphabetic, start[1] == ":", Self.isWindowsSeparator(start[2]) {
                return (names[0] + "/", Array(names.dropFirst()))
            }
            // `\\?\` and `\\.\` reach devices and skip the usual name rules.
            guard Self.isWindowsSeparator(start[0]), Self.isWindowsSeparator(start[1]), !Self.isWindowsSeparator(start[2]),
                  names.count >= 2, names[0] != "?", names[0] != "." else { return nil }
            return ("//\(names[0])/\(names[1])/", Array(names.dropFirst(2)))
        }
    }

    /// The spelling to hand to other programs.
    public func native(_ path: String) -> String {
        self == .windows ? path.replacingOccurrences(of: "/", with: "\\") : path
    }

    /// Whether two absolute paths start on the same drive or share. Asking the
    /// system about a path on an unexpected share would already contact it.
    public func haveSameRoot(_ first: String, _ second: String) -> Bool {
        guard let first = rooted(first)?.root, let second = rooted(second)?.root else { return false }
        return self == .posix || first.lowercased() == second.lowercased()
    }

    /// Whether two absolute paths are the same but for spelling: on Windows the
    /// case of letters and the kind of separator.
    public func isSame(_ first: String, _ second: String) -> Bool {
        guard self == .windows, let a = rooted(first), let b = rooted(second) else { return first == second }
        return ([a.root] + a.names).map { $0.lowercased() }.elementsEqual(([b.root] + b.names).map { $0.lowercased() }) {
            $0.utf8.elementsEqual($1.utf8)
        }
    }

    public func join(_ folder: String, _ path: String) -> String {
        endsWithSeparator(folder) ? folder + path : folder + "/" + path
    }

    /// What `path` is called from `folder`, or nil when it is not below it. Both
    /// must already be spelled one way: this compares text, not places.
    public func relative(_ path: String, to folder: String) -> String? {
        let prefix = join(folder, "")
        switch self {
        case .posix:
            return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : nil
        case .windows:
            // Swift also matches names that differ only in how an accent is
            // composed. NTFS keeps those apart, so the bytes decide.
            guard path.utf8.count > prefix.utf8.count, path.utf8.starts(with: prefix.utf8) else { return nil }
            return String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self)
        }
    }

    /// Whether a name can be used as it is written. Windows drops trailing dots
    /// and spaces, opens a device or a file's second stream for some names, and
    /// matches others as patterns; none of those may stand for a file. Nor may a
    /// name that Swift joins to a separator beside it, as with a combining mark.
    public func isPlainName(_ name: String) -> Bool {
        guard !name.isEmpty, name != ".", name != "..", !name.unicodeScalars.contains("\0") else { return false }
        guard self == .windows else { return true }
        let scalars = name.unicodeScalars
        guard !scalars.contains(where: { $0.value < 0x20 || "\\/:*?\"<>|".unicodeScalars.contains($0) }),
              scalars.last != ".", scalars.last != " ",
              ("/" + name).first == "/", (name + "/").last == "/" else { return false }
        let base = String(scalars.prefix { $0 != "." }).trimmingCharacters(in: .whitespaces).uppercased()
        let device = ["AUX", "NUL", "PRN", "CON", "CONIN$", "CONOUT$"].contains(base)
            || (base.count == 4 && (base.hasPrefix("COM") || base.hasPrefix("LPT"))
                && "0123456789¹²³".contains(base.suffix(1)))
        return !device
    }

    /// `.git` under any of its names. Case is ignored everywhere because APFS and
    /// NTFS do. An NTFS volume with short names also calls it `GIT~1`, or `GI`,
    /// four hexadecimal digits and `~1` once several names were taken.
    public func isGitFolder(_ name: String) -> Bool {
        let name = name.lowercased()
        guard self == .windows, name != ".git" else { return name == ".git" }
        return name.range(of: "^(git|gi[0-9a-f]{4})~[0-9]+$", options: .regularExpression) != nil
    }

    private static func isWindowsSeparator(_ scalar: Unicode.Scalar) -> Bool { scalar == "/" || scalar == "\\" }
}
