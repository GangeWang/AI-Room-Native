import Foundation

/// Opens and edits regular files relative to a pinned workspace root. Every component
/// underneath that root is opened without following symlinks.
final class WorkspaceDirectory {
    struct Edit {
        var path: String
        var before: URL?
        var after: URL?
    }

    private let root: Int32
    private let rootPath: String

    init(_ folder: URL) throws {
        rootPath = folder.path
        root = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard root >= 0 else { throw Self.fileError(folder.path) }
    }

    deinit { close(root) }

    static func equal(_ first: URL, _ second: URL) throws -> Bool {
        let a = try openFile(at: AT_FDCWD, path: first.path)
        let b = try openFile(at: AT_FDCWD, path: second.path)
        guard let a, let b else { throw WorkspaceError.missing(a == nil ? first.path : second.path) }
        return try equal(a, b)
    }

    func transact(_ edits: [Edit], journal: URL, commit: () throws -> Void = {}) throws {
        guard !FileManager.default.fileExists(atPath: journal.path) else {
            throw WorkspaceError.recoveryRequired(journal.path)
        }
        let conflicts = try edits.filter { try !matches($0.path, $0.before) }.map(\.path)
        guard conflicts.isEmpty else { throw WorkspaceError.conflict(conflicts) }
        let entries = edits.map {
            ["path": $0.path, "before": $0.before?.path ?? "", "after": $0.after?.path ?? ""]
        }
        let data = try JSONSerialization.data(withJSONObject: ["destination": rootPath, "edits": entries],
                                              options: [.prettyPrinted, .sortedKeys])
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
        var applied: [Edit] = []
        do {
            for edit in edits {
                try replace(edit.path, expected: edit.before, with: edit.after)
                applied.append(edit)
            }
            try commit()
        } catch {
            var restored = true
            for edit in applied.reversed() {
                do { try replace(edit.path, expected: edit.after, with: edit.before) }
                catch { restored = false }
            }
            if case WorkspaceError.recoveryRequired = error { throw error }
            if !restored { throw WorkspaceError.recoveryRequired(journal.path) }
            try? FileManager.default.removeItem(at: journal)
            throw error
        }
        do { try FileManager.default.removeItem(at: journal) }
        catch { throw WorkspaceError.recoveryRequired(journal.path) }
    }

    private func matches(_ path: String, _ expected: URL?) throws -> Bool {
        try withParent(path, create: false) { parent, name in
            try Self.matches(parent, name, expected)
        } ?? (expected == nil)
    }

    private static func matches(_ parent: Int32, _ name: String, _ expected: URL?) throws -> Bool {
        let actual = try openFile(at: parent, path: name)
        guard let expected else { return actual == nil }
        guard let saved = try openFile(at: AT_FDCWD, path: expected.path) else {
            throw WorkspaceError.missing(expected.path)
        }
        guard let actual else { return false }
        return try equal(saved, actual)
    }

    private func replace(_ path: String, expected: URL?, with replacement: URL?) throws {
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
                guard try Self.matches(parent, name, expected) else { throw WorkspaceError.conflict([path]) }
                if expected == nil {
                    try installNewFile(parent: parent, temporary: temporary, name: name, prepared: out, path: path)
                } else if renameat(parent, temporary, parent, name) != 0 {
                    throw Self.fileError(path)
                }
            } else {
                guard try Self.matches(parent, name, expected) else { throw WorkspaceError.conflict([path]) }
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
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard let name = components.last,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            throw WorkspaceError.unsafeFile(path)
        }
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

    private static func equal(_ first: FileHandle, _ second: FileHandle) throws -> Bool {
        while true {
            let a = try first.read(upToCount: 65_536) ?? Data()
            let b = try second.read(upToCount: 65_536) ?? Data()
            if a != b { return false }
            if a.isEmpty { return true }
        }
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
