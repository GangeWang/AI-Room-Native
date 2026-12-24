import Foundation

/// Snapshot operations for undo and recovery. Keep link targets separate
/// from the regular files whose contents can be written back.
public struct WorkspaceSnapshots {
    private let manager: FileManager

    init(manager: FileManager) { self.manager = manager }

    public func createPrivateTransaction(_ folder: URL) throws {
        try TransactionFiles(manager: manager).createPrivateDirectory(folder)
    }

    public func entries(in folder: URL) throws -> [URL] {
        try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

    public func write(_ data: Data, to file: URL, atomic: Bool) throws {
        try data.write(to: file, options: atomic ? .atomic : [])
    }

    public func isPlainDirectory(_ url: URL) throws -> Bool {
        #if os(Windows)
        return try TransactionFiles(manager: manager).entry(at: url)?.kind == .directory
        #else
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return values.isDirectory == true && values.isSymbolicLink != true
        #endif
    }

    /// Undo manages regular files only. A link or special file at a target
    /// is refused by WorkspaceRoot when the edit is checked.
    public func files(in folder: URL) throws -> [String: URL] {
        let directory = folder.resolvingSymlinksInPath()
        var failure: Error?
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let entries = manager.enumerator(at: directory, includingPropertiesForKeys: keys, errorHandler: { _, error in
            failure = error
            return false
        }) else { throw WorkspaceFileError.missing(folder.path) }
        var files: [String: URL] = [:]
        for case let url as URL in entries {
            let values = try url.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true { entries.skipDescendants() }
            guard values.isRegularFile == true, values.isSymbolicLink != true else { continue }
            let path = url.resolvingSymlinksInPath().path
            let prefix = directory.path + "/"
            guard path.hasPrefix(prefix) else { throw WorkspaceFileError.unsafeFile(path) }
            files[String(path.dropFirst(prefix.count))] = url
        }
        if let failure { throw failure }
        return files
    }

    /// Foundation calls a Windows directory junction an ordinary folder.
    private func isLink(_ url: URL, _ values: URLResourceValues) throws -> Bool {
        #if os(Windows)
        return try TransactionFiles(manager: manager).entry(at: url)?.kind == .other
        #else
        return values.isSymbolicLink == true
        #endif
    }

    public func sameTree(_ a: URL, _ b: URL) throws -> Bool {
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey]
        let left = try a.resourceValues(forKeys: keys), right = try b.resourceValues(forKeys: keys)
        let leftIsLink = try isLink(a, left), rightIsLink = try isLink(b, right)
        if leftIsLink || rightIsLink {
            guard leftIsLink, rightIsLink else { return false }
            return try manager.destinationOfSymbolicLink(atPath: a.path) == manager.destinationOfSymbolicLink(atPath: b.path)
        }
        if left.isRegularFile == true && right.isRegularFile == true {
            return try WorkspaceRoot.equal(a, b, checkPermissions: true)
        }
        guard left.isDirectory == true, right.isDirectory == true else { return false }
        let names = try manager.contentsOfDirectory(atPath: a.path).sorted()
        guard try names == manager.contentsOfDirectory(atPath: b.path).sorted() else { return false }
        return try names.allSatisfy { try sameTree(a.appendingPathComponent($0), b.appendingPathComponent($0)) }
    }
}
