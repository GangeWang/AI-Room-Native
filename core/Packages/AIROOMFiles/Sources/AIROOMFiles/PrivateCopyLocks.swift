#if os(macOS)
import Darwin
import Foundation

/// Finder's lock follows copyItem. Drop only that bit on *private copies*.
/// Do not resolve a path supplied by a workspace through a link, or change
/// another name for a file the owner may still have outside the copy.
final class PrivateCopyLocks {
    private let root: Int32
    private let directory: URL
    private let prefixes: [[UInt8]]
    private let containers: Set<String>
    private let volume: dev_t
    private let inode: ino_t

    init(under directory: URL, containers: Set<String>) throws {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0 else {
            if fd >= 0 { close(fd) }
            throw WorkspaceFileError.unsafeFile(directory.path)
        }
        root = fd
        self.directory = directory
        volume = info.st_dev
        inode = info.st_ino
        // Foundation may list /var/... as /private/var/... . Get the other
        // spelling from the pinned root, never by resolving a child link.
        var paths = [Array((directory.path + "/").utf8)]
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        if buffer.withUnsafeMutableBytes({ fcntl(fd, F_GETPATH, $0.baseAddress!) }) == 0 {
            paths.append(Array(buffer.prefix { $0 != 0 }) + [47])
        }
        prefixes = paths
        self.containers = containers
    }

    deinit { close(root) }

    /// Receives only newly copied items or the remains of a failed removal.
    /// The container itself, siblings (including personal folders) and the
    /// source of a copy are never candidates.
    func clear(in item: URL) throws -> Bool {
        let path = item.path.utf8
        guard let prefix = prefixes.first(where: { path.starts(with: $0) }) else { return false }
        var current = stat()
        guard lstat(directory.path, &current) == 0, current.st_dev == volume, current.st_ino == inode else {
            throw WorkspaceFileError.unsafeFile(item.path)
        }
        var names = path.dropFirst(prefix.count).split(separator: 47, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        guard names.count > 1, containers.contains(names[0]), names.allSatisfy(PathRules.posix.isPlainName) else {
            return false
        }
        let name = names.removeLast()
        let parent = openat(root, names.joined(separator: "/"), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { throw WorkspaceFileError.unsafeFile(item.path) }
        defer { close(parent) }
        return try visit(name, at: parent, item: item)
    }

    private func visit(_ name: String, at parent: Int32, item: URL) throws -> Bool {
        var entry = stat()
        guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0, entry.st_dev == volume else {
            throw WorkspaceFileError.unsafeFile(item.path)
        }
        let directory = (entry.st_mode & S_IFMT) == S_IFDIR
        let lock = UInt32(UF_IMMUTABLE)
        guard directory || ((entry.st_mode & S_IFMT) == S_IFREG && entry.st_flags & lock != 0) else { return false }
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw WorkspaceFileError.unsafeFile(item.path) }
        defer { close(fd) }
        var current = stat()
        guard fstat(fd, &current) == 0, current.st_dev == volume, current.st_ino == entry.st_ino else {
            throw WorkspaceFileError.unsafeFile(item.path)
        }
        var changed = false
        if current.st_flags & lock != 0 {
            guard directory || current.st_nlink == 1, fchflags(fd, current.st_flags & ~lock) == 0 else {
                throw WorkspaceFileError.unsafeFile(item.path)
            }
            changed = true
        }
        guard directory else { return changed }
        let handle = dup(fd)
        guard handle >= 0, let contents = fdopendir(handle) else {
            if handle >= 0 { close(handle) }
            throw WorkspaceFileError.unsafeFile(item.path)
        }
        defer { closedir(contents) }
        while true {
            errno = 0
            guard let child = readdir(contents) else {
                guard errno == 0 else { throw WorkspaceFileError.unsafeFile(item.path) }
                return changed
            }
            var bytes = child.pointee.d_name
            guard let component = withUnsafeBytes(of: &bytes, { String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8) }),
                  component != ".", component != ".." else { continue }
            if try visit(component, at: fd, item: item) { changed = true }
        }
    }
}
#endif
