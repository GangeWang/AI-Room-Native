#if os(Windows)
import Foundation
import WinSDK

/// What this module's Win32 calls share.
enum WindowsFileCalls {
    static func failure(_ code: DWORD = GetLastError()) -> NSError { NSError(domain: "Win32", code: Int(code)) }

    static func isMissing(_ code: DWORD) -> Bool { code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND }

    /// Whether the entry stands for something elsewhere: a symbolic link, a
    /// junction, or a kind this program does not know. Files kept in the cloud,
    /// compressed or deduplicated by Windows are what they seem.
    static func isLink(_ handle: HANDLE, attributes: DWORD) throws -> Bool {
        guard attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 else { return false }
        var info = FILE_ATTRIBUTE_TAG_INFO()
        guard GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &info, DWORD(MemoryLayout<FILE_ATTRIBUTE_TAG_INFO>.size)) else { throw failure() }
        return isLink(tag: info.ReparseTag)
    }

    static func isLink(tag: DWORD) -> Bool {
        let compressed: DWORD = 0x8000_0017, deduplicated: DWORD = 0x8000_0013, cloud: DWORD = 0x9000_001A
        // The cloud tag has sixteen variants in bits 12 to 15.
        return tag != compressed && tag != deduplicated && tag & 0xFFFF_0FFF != cloud
    }
}

/// Whole folders, without following a link out of them and without a limit on
/// the length of a path. Names are kept as Windows returns them: some, such as
/// one that ends in a dot, cannot be reached through Foundation at all.
enum WindowsTree {
    private typealias Name = [WCHAR]
    private struct Entry { let name: Name, attributes: DWORD, tag: DWORD
        var isFolder: Bool { attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 }
        var isLink: Bool { attributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 && WindowsFileCalls.isLink(tag: tag) }
    }

    /// Listing names must not try to open the host's exclusive lock or any unrelated entry.
    static func children(of url: URL) throws -> [URL] {
        try entries(in: name(url)).map { entry in
            let component = String(decoding: entry.name, as: UTF16.self)
            guard component.utf16.elementsEqual(entry.name) else { throw WorkspaceFileError.unsafeFile(url.path) }
            return url.appendingPathComponent(component, isDirectory: entry.isFolder)
        }
    }

    /// NTFS answers this from its index without listing the rest of the folder.
    /// It also compares the short 8.3 names, which are not meant here.
    static func names(in url: URL, startingWith prefix: String) throws -> [String] {
        try entries(in: name(url), startingWith: Array(prefix.utf16)).map { String(decoding: $0.name, as: UTF16.self) }
            .filter { $0.hasPrefix(prefix) }
    }

    /// Inspect the exact names the shell must be able to put back. The
    /// extended prefix used for inspection does not count toward either limit.
    static func checkForRecycle(_ url: URL, checkingReaders: Bool = false) throws {
        try checkForRecycle(url, inspection: checkingReaders ? .readers : .shell)
    }

    private enum Inspection { case shell, readers, sharedDeletion }

    /// A reader can prevent renaming the parent even when it permits
    /// deleting its file. Check the entire tree before touching any child.
    static func permitsSharedDeletion(_ url: URL) -> Bool {
        do {
            try checkForRecycle(url, inspection: .readers)
            return false
        } catch {
            guard WindowsRecycleFiles.failure(error) == .busy else { return false }
            return (try? checkForRecycle(url, inspection: .sharedDeletion)) != nil
        }
    }

    private static func checkForRecycle(_ url: URL, inspection: Inspection) throws {
        let top = try name(url), length = url.path.utf16.count
        let (folder, inside) = try checkEntry(top, length: length, inspection: inspection)
        guard inside else { return }
        try withExtendedLifetime(folder) {
            try WindowsFolderWalk.visit(top, enter: { path, entry in
                if inspection == .shell {
                    let component = String(decoding: entry, as: UTF16.self)
                    guard component.utf16.elementsEqual(entry),
                          WindowsLandingPath.canRecycle(component, at: String(decoding: path, as: UTF16.self)) else {
                        throw WindowsRecycleFailure.Reason.unsafeName
                    }
                }
                return try checkEntry(path, length: length + path.count - top.count, inspection: inspection)
            }, leave: { _ in })
        }
    }

    private final class Held {
        let handle: HANDLE
        init(_ handle: HANDLE) { self.handle = handle }
        deinit { CloseHandle(handle) }
    }

    /// The entry, held open, and whether it is a folder to look into.
    private static func checkEntry(_ path: Name, length: Int, inspection: Inspection) throws -> (entry: Held, inside: Bool) {
        // A reader diagnostic uses exact NTFS names after a refusal. A path
        // the shell cannot restore must not hide a reader later in the tree.
        guard inspection != .shell || length < 260 else { throw WindowsRecycleFailure.Reason.pathTooLong }
        if inspection == .readers {
            // Only after an actual refusal. Readers may allow a move, so a
            // watcher alone must not reject the initial recycle request.
            let probe = call(path) {
                CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES) | DWORD(DELETE), 0, nil, DWORD(OPEN_EXISTING),
                            DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
            }
            guard let probe, probe != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            CloseHandle(probe)
        }
        // Check sharing restrictions without changing the item. Pin each
        // directory until its children have been examined; never traverse a link.
        let handle = call(path) {
            CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES) | DWORD(DELETE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                        nil, DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        let held = Held(handle)
        var info = FILE_ATTRIBUTE_TAG_INFO()
        guard GetFileInformationByHandleEx(held.handle, FileAttributeTagInfo, &info, DWORD(MemoryLayout<FILE_ATTRIBUTE_TAG_INFO>.size)) else {
            throw WindowsFileCalls.failure()
        }
        guard info.FileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 else { return (held, false) }
        guard inspection != .shell || length < 248 else { throw WindowsRecycleFailure.Reason.pathTooLong }
        let isLink = info.FileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 && WindowsFileCalls.isLink(tag: info.ReparseTag)
        return (held, !isLink)
    }

    static func remove(_ url: URL) throws {
        let path = try name(url)
        try remove(path, entry(at: path))
    }

    /// A junction is made again with the same target; it needs no privilege.
    static func copy(_ source: URL, to destination: URL, keepDates: Bool = false) throws {
        let from = try name(source), to = try name(destination)
        try copy(from, entry(at: from), to: to, keepDates: keepDates)
    }

    private static func name(_ url: URL) throws -> Name {
        guard let path = try WindowsLandingPath.extended(url) else { throw CocoaError(.fileNoSuchFile) }
        return Array(path.utf16)
    }

    private static func call<T>(_ name: Name, _ body: (UnsafePointer<WCHAR>) -> T) -> T {
        (name + [0]).withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    private static func entry(at path: Name) throws -> Entry {
        let handle = call(path) {
            CreateFileW($0, DWORD(FILE_READ_ATTRIBUTES), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                        DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
        defer { CloseHandle(handle) }
        var info = FILE_ATTRIBUTE_TAG_INFO()
        guard GetFileInformationByHandleEx(handle, FileAttributeTagInfo, &info, DWORD(MemoryLayout<FILE_ATTRIBUTE_TAG_INFO>.size)) else {
            throw WindowsFileCalls.failure()
        }
        return Entry(name: path, attributes: info.FileAttributes, tag: info.ReparseTag)
    }

    private static func child(_ folder: Name, _ name: Name) -> Name { folder + [0x5C] + name }

    /// Keep the exact on-disk spelling, including names such as "nul" that a
    /// normal Win32 path cannot address. The caller holds the parent open.
    static func names(in folder: [WCHAR]) throws -> [[WCHAR]] {
        try entries(in: folder).map(\.name)
    }

    private static func entries(in folder: Name, startingWith prefix: Name = []) throws -> [Entry] {
        var data = WIN32_FIND_DATAW()
        guard let search = call(child(folder, prefix + [0x2A]), { FindFirstFileW($0, &data) }), search != INVALID_HANDLE_VALUE else {
            let code = GetLastError()
            if code == ERROR_FILE_NOT_FOUND || code == ERROR_NO_MORE_FILES { return [] }
            throw WindowsFileCalls.failure(code)
        }
        defer { FindClose(search) }
        var found: [Entry] = []
        repeat {
            let name = withUnsafeBytes(of: data.cFileName) { Array($0.bindMemory(to: WCHAR.self).prefix { $0 != 0 }) }
            if name != [0x2E], name != [0x2E, 0x2E] { found.append(Entry(name: name, attributes: data.dwFileAttributes, tag: data.dwReserved0)) }
        } while FindNextFileW(search, &data)
        let code = GetLastError()
        guard code == ERROR_NO_MORE_FILES else { throw WindowsFileCalls.failure(code) }
        return found
    }

    private static func remove(_ path: Name, _ entry: Entry) throws {
        if entry.isFolder {
            // Of a link only the link itself goes, never what it leads to.
            if !entry.isLink {
                let children: [Entry]
                do { children = try entries(in: path) }
                catch let error as NSError where error.code == Int(ERROR_ACCESS_DENIED) {
                    // A member can close a folder it made. It ran as this account, so the folder is ours to open again.
                    try takeAccess(to: path)
                    children = try entries(in: path)
                }
                for item in children { try remove(child(path, item.name), item) }
            }
            try delete(path, entry) { RemoveDirectoryW($0) }
        } else {
            try delete(path, entry) { DeleteFileW($0) }
        }
    }

    private static func delete(_ path: Name, _ entry: Entry, _ body: (UnsafePointer<WCHAR>) -> Bool) throws {
        if entry.attributes & DWORD(FILE_ATTRIBUTE_READONLY) != 0 {
            // A clean task copy may contain read-only Git objects sharing an
            // identity with a file outside the copy. Leave its flags alone.
            let handle = call(path) {
                CreateFileW($0, DWORD(DELETE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                            DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else {
                let code = GetLastError()
                if WindowsFileCalls.isMissing(code) { return }
                throw WindowsFileCalls.failure(code)
            }
            defer { CloseHandle(handle) }
            return try WindowsRemoval.unlinkCopy(handle)
        }
        if call(path, body) { return }
        let code = GetLastError()
        if WindowsFileCalls.isMissing(code) { return }
        guard code == ERROR_ACCESS_DENIED else { throw WindowsFileCalls.failure(code) }
        try takeAccess(to: path)
        guard call(path, body) else { throw WindowsFileCalls.failure() }
    }

    private static func takeAccess(to path: Name) throws {
        var descriptor: PSECURITY_DESCRIPTOR?
        // Full access for the owner of the entry, passed on to what is in it.
        guard "D:(A;OICI;FA;;;OW)".withCString(encodedAs: UTF16.self, {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, DWORD(SDDL_REVISION_1), &descriptor, nil)
        }) else { throw WindowsFileCalls.failure() }
        defer { LocalFree(descriptor) }
        var present = WindowsBool(false), defaulted = WindowsBool(false), rules: PACL?
        guard GetSecurityDescriptorDacl(descriptor, &present, &rules, &defaulted) else { throw WindowsFileCalls.failure() }
        var name = path + [0]
        let code = SetNamedSecurityInfoW(&name, SE_FILE_OBJECT, DWORD(DACL_SECURITY_INFORMATION), nil, nil, rules, nil)
        guard code == DWORD(ERROR_SUCCESS) else { throw WindowsFileCalls.failure(code) }
    }

    private static func copy(_ source: Name, _ entry: Entry, to destination: Name, keepDates: Bool) throws {
        if entry.isLink { return try copyLink(source, entry, to: destination) }
        guard entry.isFolder else {
            guard call(source, { from in call(destination) { CopyFileW(from, $0, true) } }) else { throw WindowsFileCalls.failure() }
            if keepDates { try WindowsUndoMetadata.preserveDates(from: source + [0], to: destination + [0]) }
            return
        }
        guard call(destination, { CreateDirectoryW($0, nil) }) else { throw WindowsFileCalls.failure() }
        for item in try entries(in: source) {
            try copy(child(source, item.name), item, to: child(destination, item.name), keepDates: keepDates)
        }
    }

    private static func copyLink(_ source: Name, _ entry: Entry, to destination: Name) throws {
        func open(_ path: Name, _ access: DWORD) throws -> HANDLE {
            let handle = call(path) {
                CreateFileW($0, access, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil, DWORD(OPEN_EXISTING),
                            DWORD(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            return handle
        }
        // FSCTL_GET_REPARSE_POINT and FSCTL_SET_REPARSE_POINT, macros Swift does not import.
        let get: DWORD = 0x0009_00A8, set: DWORD = 0x0009_00A4
        var target = [UInt8](repeating: 0, count: 16_384), size: DWORD = 0
        let from = try open(source, DWORD(FILE_READ_ATTRIBUTES))
        defer { CloseHandle(from) }
        guard DeviceIoControl(from, get, nil, 0, &target, DWORD(target.count), &size, nil) else { throw WindowsFileCalls.failure() }
        if entry.isFolder {
            guard call(destination, { CreateDirectoryW($0, nil) }) else { throw WindowsFileCalls.failure() }
        } else {
            let file = call(destination) { CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_NEW), 0, nil) }
            guard let file, file != INVALID_HANDLE_VALUE else { throw WindowsFileCalls.failure() }
            CloseHandle(file)
        }
        do {
            let to = try open(destination, DWORD(GENERIC_WRITE))
            defer { CloseHandle(to) }
            guard DeviceIoControl(to, set, &target, size, nil, 0, &size, nil) else { throw WindowsFileCalls.failure() }
        } catch {
            _ = call(destination) { entry.isFolder ? RemoveDirectoryW($0) : DeleteFileW($0) }
            throw error
        }
    }
}
#endif
