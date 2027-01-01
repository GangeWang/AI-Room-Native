#if !os(Windows)
import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Directory-relative operations on a pinned descriptor. Do not reconstruct a
/// path from the original URL after opening the root.
public final class WorkspaceRoot {
    private let root: Int32
    private let rootPath: String
    private let supportsPermissions: Bool

    public init(_ folder: URL) throws {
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

    public static func equal(_ first: URL, _ second: URL, checkPermissions: Bool = false) throws -> Bool {
        let a = try openFile(at: AT_FDCWD, path: first.path)
        let b = try openFile(at: AT_FDCWD, path: second.path)
        guard let a, let b else { throw WorkspaceFileError.missing(a == nil ? first.path : second.path) }
        return try equal(a, b, checkPermissions: checkPermissions)
    }

    /// Read through a single, non-link handle. Windows does not restore POSIX modes.
    static func readSnapshot(_ url: URL, receive: (Data) -> Void) throws -> Int? {
        guard let file = try openFile(at: AT_FDCWD, path: url.path) else { throw WorkspaceFileError.missing(url.path) }
        while let part = try file.read(upToCount: 65_536), !part.isEmpty { receive(part) }
        return try permissions(file)
    }

    public static func readRegularFile(_ url: URL) throws -> (data: Data, identity: WorkspaceIdentity) {
        guard let handle = try openFile(at: AT_FDCWD, path: url.path) else { throw WorkspaceFileError.missing(url.path) }
        let info = try fileStatus(handle)
        let identity = WorkspaceIdentity(volume: UInt64(truncatingIfNeeded: info.st_dev),
                                         identifier: withUnsafeBytes(of: UInt64(info.st_ino)) { Data($0) })
        return (try handle.readToEnd() ?? Data(), identity)
    }

    public func read(_ path: String, offset: Int, count: Int) throws -> Data {
        guard offset >= 0, count >= 0 else { throw WorkspaceFileError.unsafeFile(path) }
        let page = try withParent(path, create: false) { parent, name -> Data in
            guard let file = try Self.openFile(at: parent, path: name) else { throw WorkspaceFileError.missing(path) }
            try file.seek(toOffset: UInt64(offset))
            var bytes = Data()
            while bytes.count < count {
                guard let part = try file.read(upToCount: count - bytes.count), !part.isEmpty else { break }
                bytes.append(part)
            }
            return bytes
        }
        guard let page else { throw WorkspaceFileError.missing(path) }
        return page
    }

    public func forEachName(in path: String, _ visit: (String) -> Void) throws {
        func names(_ parent: Int32, _ name: String) throws -> Bool {
            let fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw Self.fileError(path) }
            guard let directory = fdopendir(fd) else {
                let error = Self.fileError(path)
                close(fd)
                throw error
            }
            defer { closedir(directory) }
            while true {
                errno = 0
                guard let entry = readdir(directory) else {
                    if errno != 0 { throw Self.fileError(path) }
                    break
                }
                var bytes = entry.pointee.d_name
                guard let name = withUnsafeBytes(of: &bytes, { String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8) }),
                      name != ".", name != ".." else { continue }
                visit(name)
            }
            return true
        }
        if path.isEmpty { _ = try names(root, ".") }
        else if try withParent(path, create: false, names) == nil { throw WorkspaceFileError.missing(path) }
    }

    public static func writeJournal(_ data: Data, to journal: URL) throws {
        let fd = open(journal.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        if fd < 0, errno == EEXIST { throw WorkspaceFileError.recoveryRequired(journal.path) }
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

    public func saveOriginal(_ path: String, expected: URL, to saved: URL, checkPermissions: Bool) throws {
        let captured = try withParent(path, create: false) { parent, name in
            guard let actual = try Self.openFile(at: parent, path: name),
                  let old = try Self.openFile(at: AT_FDCWD, path: expected.path),
                  try Self.equal(actual, old, checkPermissions: supportsPermissions && checkPermissions) else {
                throw WorkspaceFileError.conflict([path])
            }
            try actual.seek(toOffset: 0)
            try Self.save(actual, to: saved)
            return true
        }
        guard captured == true else { throw WorkspaceFileError.conflict([path]) }
    }

    public func saveReplacement(_ replacement: URL, to saved: URL, expected: URL?, before: URL?) throws {
        guard let source = try Self.openFile(at: AT_FDCWD, path: replacement.path) else {
            throw WorkspaceFileError.missing(replacement.path)
        }
        try Self.save(source, to: saved)
        if let expected, let before, try Self.permissions(expected) == Self.permissions(replacement) {
            try FileManager.default.setAttributes([.posixPermissions: try Self.permissions(before)], ofItemAtPath: saved.path)
        }
    }

    public func matches(_ path: String, _ expected: URL?, checkPermissions: Bool) throws -> Bool {
        try withParent(path, create: false) { parent, name in
            try Self.matches(parent, name, expected, checkPermissions: supportsPermissions && checkPermissions)
        } ?? (expected == nil)
    }

    private static func matches(_ parent: Int32, _ name: String, _ expected: URL?, checkPermissions: Bool) throws -> Bool {
        let actual = try openFile(at: parent, path: name)
        guard let expected else { return actual == nil }
        guard let saved = try openFile(at: AT_FDCWD, path: expected.path) else {
            throw WorkspaceFileError.missing(expected.path)
        }
        guard let actual else { return false }
        return try equal(saved, actual, checkPermissions: checkPermissions)
    }

    public func replace(_ path: String, expected: URL?, with replacement: URL?, checkPermissions: Bool) throws {
        try replace(path, expected: expected, with: replacement, checkPermissions: checkPermissions, preparation: nil)
    }

    public func replace(_ path: String, expected: URL?, with replacement: URL?, checkPermissions: Bool,
                        preparation: WorkspacePreparation?) throws {
        let found = try withParent(path, create: replacement != nil) { parent, name in
            if let replacement {
                guard let source = try Self.openFile(at: AT_FDCWD, path: replacement.path) else {
                    throw WorkspaceFileError.missing(replacement.path)
                }
                // Inherit the destination group and directory ACL at creation.
                // A rename from a private staging directory does not reapply them.
                let token = UUID()
                let temporary = ".airoom-\(token)"
                try preparation?.reserve(token, path: path, source: replacement)
                let out = openat(parent, temporary, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                guard out >= 0 else {
                    let error = Self.fileError(path)
                    try preparation?.finish(token)
                    throw error
                }
                defer {
                    if Self.isOpenFile(out, at: parent, name: temporary) { _ = unlinkat(parent, temporary, 0) }
                    var status = stat()
                    if preparation != nil, fstatat(parent, temporary, &status, AT_SYMLINK_NOFOLLOW) < 0, errno == ENOENT {
                        try? preparation?.finish(token)
                    }
                    close(out)
                }
                let info = try Self.preparedStatus(of: out)
                if let preparation {
                    let file = TransactionFiles.Entry(kind: .regular, volume: UInt64(truncatingIfNeeded: info.st_dev),
                                                      number: UInt64(info.st_ino))
                    let anchor = PreparationAnchor.read(parent: parent, file: out, info: info,
                                                        source: try Self.fileStatus(source))
                    try preparation.record(token, file: file, anchor: anchor)
                }
                try preparation?.created(path)
                #if os(macOS)
                try Self.copyForPublication(source, to: out, group: info.st_gid, path: path)
                #else
                try Self.copy(source, to: out, path: path)
                #endif
                guard Self.isOpenFile(out, at: parent, name: temporary),
                      try Self.matches(parent, name, expected, checkPermissions: supportsPermissions && checkPermissions) else {
                    throw WorkspaceFileError.conflict([path])
                }
                if expected == nil {
                    try installNewFile(parent: parent, temporary: temporary, name: name, prepared: out, path: path)
                } else if renameat(parent, temporary, parent, name) != 0 {
                    throw Self.fileError(path)
                }
            } else {
                guard try Self.matches(parent, name, expected, checkPermissions: supportsPermissions && checkPermissions) else {
                    throw WorkspaceFileError.conflict([path])
                }
                if expected != nil, unlinkat(parent, name, 0) != 0 { throw Self.fileError(path) }
            }
            return true
        }
        if found == nil, expected != nil { throw WorkspaceFileError.conflict([path]) }
    }

    private static func isOpenFile(_ fd: Int32, at parent: Int32, name: String) -> Bool {
        var opened = stat(), current = stat()
        return fstat(fd, &opened) == 0 && fstatat(parent, name, &current, AT_SYMLINK_NOFOLLOW) == 0
            && current.st_dev == opened.st_dev && current.st_ino == opened.st_ino
    }

    private static func preparedStatus(of fd: Int32) throws -> stat {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw CocoaError(.fileReadUnknown)
        }
        return info
    }

    /// Derive the sibling name from
    /// the transaction, and its parent from a validated edit under the root.
    public func recoverPreparation(_ preparation: WorkspacePreparation) throws {
        guard let (item, path, source) = try preparation.pending() else { return }
        _ = try withParent(path, create: false) { parent, target in
            guard let file = try Self.openFile(at: parent, path: item.name) else { return }
            let info = try Self.fileStatus(file)
            let location = String(path.dropLast(target.count)) + item.name
            if item.isReservation {
                guard info.st_size == 0, info.st_nlink == 1 else { throw WorkspaceFileError.conflict([location]) }
                try preparation.preserve(item)
                return
            }
            guard let saved = try Self.openFile(at: AT_FDCWD, path: source.path) else {
                throw WorkspaceFileError.conflict([location])
            }
            let frozen = try Self.fileStatus(saved)
            let entry = TransactionFiles.Entry(kind: .regular, volume: UInt64(truncatingIfNeeded: info.st_dev),
                                               number: UInt64(info.st_ino))
            if let expected = item.anchor {
                guard entry.number == item.number, entry.upperNumber == item.upper,
                      let actual = PreparationAnchor.read(parent: parent, file: file.fileDescriptor, info: info, source: frozen),
                      expected.matches(actual, sameDevice: item.volume == entry.volume, complete: info.st_size == frozen.st_size)
                else { throw WorkspaceFileError.conflict([location]) }
            } else if !item.matches(entry) {
                throw WorkspaceFileError.conflict([location])
            }
            // A hard link is allowed solely in the linkat-to-unlink interval
            // of publishing a new file. Never unlink an unrelated extra name.
            if info.st_nlink == 2 {
                guard Self.isOpenFile(file.fileDescriptor, at: parent, name: target),
                      try Self.equal(file, saved, checkPermissions: false) else {
                    throw WorkspaceFileError.conflict([location])
                }
            } else {
                guard info.st_nlink == 1 else { throw WorkspaceFileError.conflict([location]) }
                while let data = try file.read(upToCount: 65_536), !data.isEmpty {
                    guard try saved.read(upToCount: data.count) == data else { throw WorkspaceFileError.conflict([location]) }
                }
            }
            guard Self.isOpenFile(file.fileDescriptor, at: parent, name: item.name),
                  unlinkat(parent, item.name, 0) == 0 else { throw WorkspaceFileError.recoveryRequired(item.name) }
        }
        try preparation.finish(item.token)
    }

    private func installNewFile(parent: Int32, temporary: String, name: String, prepared: Int32, path: String) throws {
        let unsupported = [ENOTSUP, EOPNOTSUPP, EPERM, EXDEV, EINVAL, ENOSYS]
        #if canImport(Darwin)
        if renameatx_np(parent, temporary, parent, name, UInt32(RENAME_EXCL)) == 0 { return }
        if errno == EEXIST { throw WorkspaceFileError.conflict([path]) }
        guard unsupported.contains(errno) else { throw Self.fileError(path) }
        #endif
        if linkat(parent, temporary, parent, name, 0) == 0 { return }
        if errno == EEXIST { throw WorkspaceFileError.conflict([path]) }
        guard unsupported.contains(errno) else { throw Self.fileError(path) }

        // Some volumes support neither exclusive rename nor hard links. Reserve
        // the final name exclusively, then copy the prepared content through its
        // descriptor. The new file is visible during the copy on these volumes.
        let destination = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if destination < 0, errno == EEXIST { throw WorkspaceFileError.conflict([path]) }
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
                throw WorkspaceFileError.recoveryRequired(recoveryPath)
            }
            throw error
        }
        guard isOurFile() else { throw WorkspaceFileError.recoveryRequired(recoveryPath) }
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

    private static func openFile(at parent: Int32, path: String) throws -> FileHandle? {
        let fd = openat(parent, path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == ENOENT { return nil }
        guard fd >= 0 else { throw fileError(path) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            close(fd)
            throw WorkspaceFileError.unsafeFile(path)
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
        guard let handle = try openFile(at: AT_FDCWD, path: file.path) else { throw WorkspaceFileError.missing(file.path) }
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

    #if os(macOS)
    // COPYFILE_STAT can replace the inherited group with that of a private
    // snapshot. The writer may have access to the folder without belonging
    // to its group, so changing the group back is not always permitted.
    private static func copyForPublication(_ source: FileHandle, to output: Int32, group: gid_t, path: String) throws {
        let attributes = try fileStatus(source)
        let parts = copyfile_flags_t(COPYFILE_DATA | COPYFILE_XATTR | COPYFILE_ACL)
        let times = [attributes.st_atimespec, attributes.st_mtimespec]
        guard fcopyfile(source.fileDescriptor, output, nil, parts) == 0,
              fchmod(output, attributes.st_mode & 0o777) == 0,
              futimens(output, times) == 0 else { throw fileError(path) }

        // Preserve user metadata without importing snapshot locks or replacing
        // filesystem-managed flags on the prepared file.
        let current = try preparedStatus(of: output)
        let mask = UInt32(UF_HIDDEN | UF_NODUMP)
        let flags = (current.st_flags & ~mask) | (attributes.st_flags & mask)
        if flags != current.st_flags, fchflags(output, flags) != 0 { throw fileError(path) }
        guard current.st_gid == group else { throw WorkspaceFileError.unsafeFile(path) }
    }
    #endif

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
        if code == ELOOP || code == ENOTDIR { return WorkspaceFileError.unsafeFile(path) }
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path])
    }
}
#endif
