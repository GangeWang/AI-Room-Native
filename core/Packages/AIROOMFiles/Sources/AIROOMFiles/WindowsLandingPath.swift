#if os(Windows)
import Foundation
import WinSDK

/// Where a path really ends up, as the volume itself reports it: every link
/// followed, long names instead of short ones, and the case on the disk.
public enum WindowsLandingPath {
    /// With `/` separators, and `C:/` or `//server/share/` at the start. Names
    /// that do not exist yet keep their spelling. nil when Windows cannot tell:
    /// a link to something missing, an entry this account cannot open, a device.
    public static func of(_ path: String) -> String? {
        guard case .at(let place) = landing(of: path, asking: answer) else { return nil }
        return place
    }

    /// The same, apart from `unknown`: an entry that could not be opened this time
    /// may still lead somewhere. `asking` answers in the words of `answer`.
    public static func landing(of path: String, asking: (PathQuestion) -> PathAnswer) -> PathLanding {
        guard let full = fullPath(path), let (root, names) = PathRules.windows.rooted(full) else { return .nowhere }
        func entry(_ count: Int) -> String { extended(root, names.prefix(count)) }
        func below(_ landing: String, _ count: Int) -> String? {
            guard let folder = plain(landing) else { return nil }
            let missing = names.dropFirst(count).joined(separator: "/")
            return missing.isEmpty ? folder : PathRules.windows.join(folder, missing)
        }
        // Most paths exist. Otherwise look for the deepest part that does, by
        // halves: a member can send a path with thousands of parts.
        var found = -1, landing = PathLanding.unknown, missing = names.count + 1
        var next = names.count
        while found + 1 < missing {
            switch asking(PathQuestion(.target, entry(next))) {
            case .leads(let place): found = next; landing = .at(place)
            case .nowhere: found = next; landing = .nowhere
            case .present, .unknown: found = next; landing = .unknown
            case .absent: missing = next
            }
            next = next == names.count && names.count > 0 && found < 0 ? names.count - 1 : (found + missing) / 2
        }
        guard case .at(let place) = landing else { return landing }
        if missing <= names.count {
            switch asking(PathQuestion(.entry, entry(missing))) {
            case .absent: break
            case .unknown: return .unknown
            // An entry that is there but leads nowhere is a dangling link. Writing
            // through it would create the file at its target.
            case .leads, .present, .nowhere: return .nowhere
            }
        }
        return below(place, found).map(PathLanding.at) ?? .nowhere
    }

    /// Asks Windows about a path in the `extended` spelling.
    public static func answer(_ question: PathQuestion) -> PathAnswer {
        switch question.subject {
        case .target: follow(question.path)
        case .entry: entry(question.path)
        }
    }

    /// The spelling for Win32 calls that may meet a path longer than 260 characters.
    public static func extended(_ url: URL) throws -> String? {
        let path = try filePath(url)
        // filePath validates and extends long names itself. A second prefix would turn them into a device path.
        if path != url.path { return path }
        guard let full = fullPath(path), let (root, names) = PathRules.windows.rooted(full) else { return nil }
        return extended(root, names[...])
    }

    /// Whether the entry is really called `name`, apart from case. A second,
    /// short name for it is not. True when there is no such entry.
    static func isOwnName(_ name: String, in folder: URL) -> Bool {
        guard let (root, names) = PathRules.windows.rooted(folder.path) else { return false }
        let (handle, code) = open(extended(root, (names + [name])[...]), flags: DWORD(FILE_FLAG_OPEN_REPARSE_POINT))
        guard let handle else { return code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND }
        defer { CloseHandle(handle) }
        guard let found = finalName(handle).flatMap({ PathRules.windows.names(in: $0).last }) else { return false }
        return isSameName(found, name)
    }

    /// Names as NTFS compares them: without case, and without joining accents.
    static func isSameName(_ first: String, _ second: String) -> Bool {
        first.withCString(encodedAs: UTF16.self) { a in
            second.withCString(encodedAs: UTF16.self) { b in CompareStringOrdinal(a, -1, b, -1, true) == CSTR_EQUAL }
        }
    }

    /// For a name already present on disk, not a name to create or write.
    /// Some Windows versions preserve AUX.txt and CON.log as ordinary files.
    /// Only let the shell see such a name if it resolves to the exact spelling.
    static func canRecycle(_ component: String, at path: @autoclosure () -> String) -> Bool {
        if PathRules.windows.isPlainName(component) { return true }
        guard component.contains("."), PathRules.windows.isPlainName("_" + component),
              ("/" + component).first == "/" else { return false }
        let supplied = path()
        let native = PathRules.windows.native(plain(supplied) ?? supplied)
        return fullPath(native)?.utf16.elementsEqual(native.utf16) == true
    }

    /// The absolute spelling, with `.` and `..` worked out by Windows.
    private static func fullPath(_ path: String) -> String? {
        guard !path.isEmpty, !path.unicodeScalars.contains("\0") else { return nil }
        return path.withCString(encodedAs: UTF16.self) { name in
            let size = GetFullPathNameW(name, 0, nil, nil)
            guard size > 0 else { return nil }
            var buffer = [WCHAR](repeating: 0, count: Int(size))
            let count = GetFullPathNameW(name, size, &buffer, nil)
            guard count > 0, count < size else { return nil }
            return String(decoding: buffer.prefix(Int(count)), as: UTF16.self)
        }
    }

    /// The same place for the file calls, without the path length limit.
    private static func extended(_ root: String, _ names: ArraySlice<String>) -> String {
        let share = PathRules.windows.startsWithSeparator(root)
        let start = share ? "UNC/" + root.dropFirst(2) : root
        return (["\\\\?"] + PathRules.windows.names(in: start) + (names.isEmpty ? [""] : names)).joined(separator: "\\")
    }

    private static func open(_ path: String, flags: DWORD) -> (handle: HANDLE?, code: DWORD) {
        path.withCString(encodedAs: UTF16.self) { name in
            let share = DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
            // No access is requested: only the name is wanted, so files in use
            // and cloud files that are not downloaded can be asked as well.
            let handle = CreateFileW(name, 0, share, nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS) | flags, nil)
            return handle == INVALID_HANDLE_VALUE ? (nil, GetLastError()) : (handle, 0)
        }
    }

    private static func follow(_ path: String) -> PathAnswer {
        let (handle, code) = open(path, flags: 0)
        guard let handle else { return failure(code) }
        defer { CloseHandle(handle) }
        return finalName(handle).map(PathAnswer.leads) ?? .unknown
    }

    /// Only codes that stay the same however often one asks are an answer. Access
    /// denied is not: Windows also reports it while an entry is being deleted.
    private static func failure(_ code: DWORD) -> PathAnswer {
        if code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND { return .absent }
        if code == ERROR_CANT_RESOLVE_FILENAME || code == ERROR_INVALID_NAME || code == ERROR_BAD_PATHNAME
            || code == ERROR_FILENAME_EXCED_RANGE || code == ERROR_DIRECTORY || code == ERROR_INVALID_REPARSE_DATA
            || code == ERROR_REPARSE_TAG_INVALID { return .nowhere }
        return .unknown
    }

    static func finalName(_ handle: HANDLE, volume: DWORD = DWORD(VOLUME_NAME_DOS)) -> String? {
        var buffer = [WCHAR](repeating: 0, count: 32_768)
        let count = GetFinalPathNameByHandleW(handle, &buffer, DWORD(buffer.count), DWORD(FILE_NAME_NORMALIZED) | volume)
        guard count > 0, count < buffer.count else { return nil }
        return String(decoding: buffer.prefix(Int(count)), as: UTF16.self)
    }

    private static func entry(_ path: String) -> PathAnswer {
        let (handle, code) = open(path, flags: DWORD(FILE_FLAG_OPEN_REPARSE_POINT))
        guard let handle else { return failure(code) }
        CloseHandle(handle)
        return .present
    }

    /// `\\?\C:\x` as `C:/x` and `\\?\UNC\server\share\x` as `//server/share/x`.
    private static func plain(_ path: String) -> String? {
        let names = PathRules.windows.names(in: path)
        guard names.count > 1, names[0] == "?" else { return nil }
        let share = names[1] == "UNC"
        let spelled = (share ? "//" : "") + names.dropFirst(share ? 2 : 1).joined(separator: "/") + "/"
        guard let (root, below) = PathRules.windows.rooted(spelled) else { return nil }
        return root + below.joined(separator: "/")
    }
}
#endif
