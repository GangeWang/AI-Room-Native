import Foundation

/// Opens and edits regular files relative to a pinned workspace root. Every component
/// underneath that root is opened without following symlinks.
final class WorkspaceDirectory {
    struct Edit {
        var path: String
        var before: URL?
        var after: URL?
        var checkPermissions = false
    }

    private let root: Int32
    private let rootPath: String
    private let supportsPermissions: Bool

    init(_ folder: URL) throws {
        rootPath = folder.path
        let descriptor = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw Self.fileError(folder.path) }
        root = descriptor
        #if canImport(Darwin)
        var volume = statfs()
        if fstatfs(descriptor, &volume) == 0 {
            let kind = withUnsafeBytes(of: volume.f_fstypename) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            supportsPermissions = Self.canComparePOSIXPermissions(on: kind)
        } else {
            supportsPermissions = false
        }
        #else
        supportsPermissions = true
        #endif
    }

    deinit { close(root) }

    static func canComparePOSIXPermissions(on fileSystem: String) -> Bool {
        // A mounted volume may report synthesized mode bits even when chmod has no effect.
        fileSystem == "apfs" || fileSystem == "hfs"
    }

    static func equal(_ first: URL, _ second: URL, checkPermissions: Bool = false) throws -> Bool {
        let a = try openFile(at: AT_FDCWD, path: first.path)
        let b = try openFile(at: AT_FDCWD, path: second.path)
        guard let a, let b else { throw WorkspaceError.missing(a == nil ? first.path : second.path) }
        return try equal(a, b, checkPermissions: checkPermissions)
    }

    static func readRegularFile(_ url: URL) throws -> (data: Data, device: dev_t, inode: ino_t) {
        guard let handle = try openFile(at: AT_FDCWD, path: url.path) else { throw WorkspaceError.missing(url.path) }
        let info = try fileStatus(handle)
        return (try handle.readToEnd() ?? Data(), info.st_dev, info.st_ino)
    }

    struct TextPage: Encodable {
        let text: String
        let nextOffset: Int?
    }

    func readText(_ path: String, offset: Int, limit: Int) throws -> TextPage {
        guard offset >= 0 else { throw WorkspaceError.unsafeFile(path) }
        let page = try withParent(path, create: false) { parent, name -> TextPage in
            guard let file = try Self.openFile(at: parent, path: name) else { throw WorkspaceError.missing(path) }
            try file.seek(toOffset: UInt64(offset))
            var bytes = Data()
            while bytes.count <= limit {
                guard let part = try file.read(upToCount: limit + 1 - bytes.count), !part.isEmpty else { break }
                bytes.append(part)
            }
            guard !bytes.contains(0) else { throw WorkspaceError.unsafeFile(path) }

            if bytes.count <= limit, let text = String(data: bytes, encoding: .utf8) {
                return TextPage(text: text, nextOffset: nil)
            }
            if bytes.count > limit {
                // Back up to a UTF-8 scalar boundary. The next page starts at
                // the first byte that was left out of this page.
                for end in stride(from: limit, through: max(1, limit - 3), by: -1) {
                    let (nextOffset, overflow) = offset.addingReportingOverflow(end)
                    if !overflow, let text = String(data: bytes.prefix(end), encoding: .utf8) {
                        return TextPage(text: text, nextOffset: nextOffset)
                    }
                }
            }
            throw WorkspaceError.unsafeFile(path)
        }
        guard let page else { throw WorkspaceError.missing(path) }
        return page
    }

    struct DirectoryPage: Encodable {
        let entries: [String]
        let nextAfter: String?
    }

    func listEntries(_ path: String, after: String?, limit: Int) throws -> DirectoryPage {
        // Use the same byte order for sorting and the cursor comparison.
        func precedes(_ a: String, _ b: String) -> Bool { a.utf8.lexicographicallyPrecedes(b.utf8) }

        func names(_ parent: Int32, _ name: String) throws -> DirectoryPage {
            let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Self.fileError(path) }
            guard let directory = fdopendir(fd) else {
                let error = Self.fileError(path)
                close(fd)
                throw error
            }
            defer { closedir(directory) }
            var entries: [String] = []
            while true {
                errno = 0
                guard let entry = readdir(directory) else {
                    if errno != 0 { throw Self.fileError(path) }
                    break
                }
                var bytes = entry.pointee.d_name
                guard let name = withUnsafeBytes(of: &bytes, { String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8) }),
                      name != ".", name != "..", WorktreePath.normalize(name) == name,
                      after.map({ precedes($0, name) }) ?? true else { continue }
                entries.append(name)
                // Only the first page and one lookahead entry can matter.
                if entries.count == 2 * (limit + 1) {
                    entries.sort(by: precedes)
                    entries.removeLast(limit + 1)
                }
            }
            let page = Array(entries.sorted(by: precedes).prefix(limit))
            return DirectoryPage(entries: page, nextAfter: entries.count > limit ? page.last : nil)
        }

        if path.isEmpty { return try names(root, ".") }
        guard let page = try withParent(path, create: false, names) else { throw WorkspaceError.missing(path) }
        return page
    }

    func transact(_ edits: [Edit], journal: URL, commit: () throws -> Void = {}) throws {
        guard !FileManager.default.fileExists(atPath: journal.path) else {
            throw WorkspaceError.recoveryRequired(journal.path)
        }
        try preflight(edits)
        let entries = edits.map {
            ["path": $0.path, "before": $0.before?.path ?? "", "after": $0.after?.path ?? ""]
        }
        let data = try JSONSerialization.data(withJSONObject: ["destination": rootPath, "edits": entries],
                                              options: [.prettyPrinted, .sortedKeys])
        try Self.writeJournal(data, to: journal)
        try applyJournaled(edits, journal: journal, commit: commit)
        do { try FileManager.default.removeItem(at: journal) }
        catch { throw WorkspaceError.recoveryRequired(journal.path) }
    }

    func preflight(_ edits: [Edit]) throws {
        let conflicts = try edits.filter { try !matches($0.path, $0.before, checkPermissions: $0.checkPermissions) }.map(\.path)
        guard conflicts.isEmpty else { throw WorkspaceError.conflict(conflicts) }
    }

    static func writeJournal(_ data: Data, to journal: URL) throws {
        let fd = open(journal.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if fd < 0, errno == EEXIST { throw WorkspaceError.recoveryRequired(journal.path) }
        guard fd >= 0 else { throw Self.fileError(journal.path) }
        let record = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try record.write(contentsOf: data)
            try record.synchronize()
            try record.close()
        } catch {
            try? FileManager.default.removeItem(at: journal)
            throw error
        }
    }

    func applyJournaled(_ edits: [Edit], journal: URL, commit: () throws -> Void) throws {
        var applied: [Edit] = []
        do {
            try preflight(edits)
            for edit in edits {
                try replace(edit.path, expected: edit.before, with: edit.after, checkPermissions: edit.checkPermissions)
                applied.append(edit)
            }
            try commit()
        } catch {
            var restored = true
            for edit in applied.reversed() {
                do { try replace(edit.path, expected: edit.after, with: edit.before, checkPermissions: edit.checkPermissions) }
                catch { restored = false }
            }
            if case WorkspaceError.recoveryRequired = error { throw error }
            if !restored { throw WorkspaceError.recoveryRequired(journal.path) }
            try? FileManager.default.removeItem(at: journal)
            throw error
        }
    }

    /// Capture the on-disk original and the exact replacement before exposing a recovery record.
    func snapshot(_ edits: [Edit], inside folder: URL, preserveUnchangedPermissions: Bool) throws -> [Edit] {
        try preflight(edits)
        return try edits.enumerated().map { index, edit in
            var before: URL?
            if let expected = edit.before {
                let saved = folder.appendingPathComponent("before-\(index)")
                let captured = try withParent(edit.path, create: false) { parent, name in
                    guard let actual = try Self.openFile(at: parent, path: name),
                          let old = try Self.openFile(at: AT_FDCWD, path: expected.path),
                          try Self.equal(actual, old, checkPermissions: supportsPermissions && edit.checkPermissions) else {
                        throw WorkspaceError.conflict([edit.path])
                    }
                    try actual.seek(toOffset: 0)
                    try Self.save(actual, to: saved)
                    return true
                }
                guard captured == true else { throw WorkspaceError.conflict([edit.path]) }
                before = saved
            }
            var after: URL?
            if let replacement = edit.after {
                let saved = folder.appendingPathComponent("after-\(index)")
                guard let source = try Self.openFile(at: AT_FDCWD, path: replacement.path) else {
                    throw WorkspaceError.missing(replacement.path)
                }
                try Self.save(source, to: saved)
                if preserveUnchangedPermissions, let expected = edit.before, let before,
                   try Self.permissions(expected) == Self.permissions(replacement) {
                    try FileManager.default.setAttributes([.posixPermissions: try Self.permissions(before)], ofItemAtPath: saved.path)
                }
                after = saved
            }
            return Edit(path: edit.path, before: before, after: after, checkPermissions: true)
        }
    }

    /// Classify all paths before recovery writes anything. Return the reverse edits still needed.
    func recoveryEdits(_ edits: [Edit]) throws -> [Edit] {
        var needed: [Edit] = [], conflicts: [String] = []
        for edit in edits.reversed() {
            if try matches(edit.path, edit.before, checkPermissions: edit.checkPermissions) { continue }
            if try matches(edit.path, edit.after, checkPermissions: edit.checkPermissions) {
                needed.append(Edit(path: edit.path, before: edit.after, after: edit.before, checkPermissions: edit.checkPermissions))
            } else {
                conflicts.append(edit.path)
            }
        }
        guard conflicts.isEmpty else { throw WorkspaceError.conflict(conflicts) }
        return needed
    }

    func recover(_ edits: [Edit]) throws {
        for edit in edits {
            try replace(edit.path, expected: edit.before, with: edit.after, checkPermissions: edit.checkPermissions)
        }
    }

    private func matches(_ path: String, _ expected: URL?, checkPermissions: Bool) throws -> Bool {
        try withParent(path, create: false) { parent, name in
            try Self.matches(parent, name, expected, checkPermissions: supportsPermissions && checkPermissions)
        } ?? (expected == nil)
    }

    private static func matches(_ parent: Int32, _ name: String, _ expected: URL?, checkPermissions: Bool) throws -> Bool {
        let actual = try openFile(at: parent, path: name)
        guard let expected else { return actual == nil }
        guard let saved = try openFile(at: AT_FDCWD, path: expected.path) else {
            throw WorkspaceError.missing(expected.path)
        }
        guard let actual else { return false }
        return try equal(saved, actual, checkPermissions: checkPermissions)
    }

    private func replace(_ path: String, expected: URL?, with replacement: URL?, checkPermissions: Bool) throws {
        let found = try withParent(path, create: replacement != nil) { parent, name in
            if let replacement {
                let temporary = ".airoom-\(UUID().uuidString)"
                guard let source = try Self.openFile(at: AT_FDCWD, path: replacement.path) else {
                    throw WorkspaceError.missing(replacement.path)
                }
                let out = openat(parent, temporary, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                guard out >= 0 else { throw Self.fileError(path) }
                defer { close(out); _ = unlinkat(parent, temporary, 0) }
                try Self.copy(source, to: out, path: path)
                guard try Self.matches(parent, name, expected, checkPermissions: supportsPermissions && checkPermissions) else {
                    throw WorkspaceError.conflict([path])
                }
                if expected == nil {
                    try installNewFile(parent: parent, temporary: temporary, name: name, prepared: out, path: path)
                } else if renameat(parent, temporary, parent, name) != 0 {
                    throw Self.fileError(path)
                }
            } else {
                guard try Self.matches(parent, name, expected, checkPermissions: supportsPermissions && checkPermissions) else {
                    throw WorkspaceError.conflict([path])
                }
                if expected != nil, unlinkat(parent, name, 0) != 0 { throw Self.fileError(path) }
            }
            return true
        }
        if found == nil, expected != nil { throw WorkspaceError.conflict([path]) }
    }

    private func installNewFile(parent: Int32, temporary: String, name: String, prepared: Int32, path: String) throws {
        let unsupported = [ENOTSUP, EOPNOTSUPP, EPERM, EXDEV, EINVAL, ENOSYS]
        #if canImport(Darwin)
        if renameatx_np(parent, temporary, parent, name, UInt32(RENAME_EXCL)) == 0 { return }
        if errno == EEXIST { throw WorkspaceError.conflict([path]) }
        guard unsupported.contains(errno) else { throw Self.fileError(path) }
        #endif
        if linkat(parent, temporary, parent, name, 0) == 0 { return }
        if errno == EEXIST { throw WorkspaceError.conflict([path]) }
        guard unsupported.contains(errno) else { throw Self.fileError(path) }

        // Some volumes support neither exclusive rename nor hard links. Reserve
        // the final name exclusively, then copy the prepared content through its
        // descriptor. The new file is visible during the copy on these volumes.
        let destination = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if destination < 0, errno == EEXIST { throw WorkspaceError.conflict([path]) }
        guard destination >= 0 else { throw Self.fileError(path) }
        defer { close(destination) }
        let recoveryPath = URL(fileURLWithPath: rootPath).appendingPathComponent(path).path
        func isOurFile() -> Bool {
            // On exFAT an empty file can receive a new inode when data is written.
            // Compare the live descriptor and directory entry after the copy.
            var opened = stat(), current = stat()
            return fstat(destination, &opened) == 0
                && fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0
                && current.st_dev == opened.st_dev && current.st_ino == opened.st_ino
        }
        do {
            let source = FileHandle(fileDescriptor: prepared, closeOnDealloc: false)
            try source.seek(toOffset: 0)
            try Self.copy(source, to: destination, path: path)
        } catch {
            guard isOurFile(), unlinkat(parent, name, 0) == 0 else {
                throw WorkspaceError.recoveryRequired(recoveryPath)
            }
            throw error
        }
        guard isOurFile() else { throw WorkspaceError.recoveryRequired(recoveryPath) }
    }

    private func withParent<T>(_ path: String, create: Bool, _ action: (Int32, String) throws -> T) throws -> T? {
        let components = try Self.pathComponents(path)
        let name = components[components.count - 1]
        var parent = fcntl(root, F_DUPFD_CLOEXEC, 0)
        guard parent >= 0 else { throw Self.fileError(path) }
        defer { close(parent) }
        for component in components.dropLast() {
            let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
            var next = openat(parent, component, flags)
            if next < 0, errno == ENOENT {
                guard create else { return nil }
                guard mkdirat(parent, component, 0o755) == 0 || errno == EEXIST else { throw Self.fileError(path) }
                next = openat(parent, component, flags)
            }
            guard next >= 0 else { throw Self.fileError(path) }
            close(parent)
            parent = next
        }
        return try action(parent, name)
    }

    @discardableResult
    static func pathComponents(_ path: String) throws -> [String] {
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            throw WorkspaceError.unsafeFile(path)
        }
        return components
    }

    private static func openFile(at parent: Int32, path: String) throws -> FileHandle? {
        let fd = openat(parent, path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw fileError(path) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            throw WorkspaceError.unsafeFile(path)
        }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private static func equal(_ first: FileHandle, _ second: FileHandle, checkPermissions: Bool) throws -> Bool {
        let a = try fileStatus(first), b = try fileStatus(second)
        guard a.st_size == b.st_size else { return false }
        if checkPermissions, a.st_mode & 0o777 != b.st_mode & 0o777 { return false }
        while true {
            let a = try first.read(upToCount: 65_536) ?? Data()
            let b = try second.read(upToCount: 65_536) ?? Data()
            if a != b { return false }
            if a.isEmpty { return true }
        }
    }

    private static func permissions(_ file: URL) throws -> Int {
        guard let handle = try openFile(at: AT_FDCWD, path: file.path) else { throw WorkspaceError.missing(file.path) }
        return try permissions(handle)
    }

    private static func permissions(_ handle: FileHandle) throws -> Int {
        Int(try fileStatus(handle).st_mode & 0o777)
    }

    private static func fileStatus(_ handle: FileHandle) throws -> stat {
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { throw fileError("fstat") }
        return info
    }

    private static func save(_ source: FileHandle, to file: URL) throws {
        let out = open(file.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard out >= 0 else { throw fileError(file.path) }
        defer { close(out) }
        try copy(source, to: out, path: file.path)
    }

    private static func copy(_ source: FileHandle, to output: Int32, path: String) throws {
        #if canImport(Darwin)
        guard fcopyfile(source.fileDescriptor, output, nil, copyfile_flags_t(COPYFILE_ALL)) == 0 else {
            throw fileError(path)
        }
        #else
        let target = FileHandle(fileDescriptor: output)
        while let chunk = try source.read(upToCount: 65_536), !chunk.isEmpty { try target.write(contentsOf: chunk) }
        var info = stat()
        guard fstat(source.fileDescriptor, &info) == 0, fchmod(output, info.st_mode & 0o777) == 0 else {
            throw fileError(path)
        }
        #endif
    }

    private static func fileError(_ path: String) -> Error {
        let code = errno
        if code == ELOOP || code == ENOTDIR { return WorkspaceError.unsafeFile(path) }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
    }
}
