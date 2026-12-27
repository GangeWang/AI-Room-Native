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
    #if os(Windows)
    public func files(in folder: URL) throws -> [String: URL] {
        // Foundation's enumerator walks into a junction, and round one that leads back.
        let entries = TransactionFiles(manager: manager)
        var files: [String: URL] = [:]
        func add(_ directory: URL, _ prefix: String) throws {
            for name in try manager.contentsOfDirectory(atPath: directory.path) {
                let url = directory.appendingPathComponent(name)
                switch try entries.entry(at: url)?.kind {
                case .regular:
                    // NTFS can store distinct spellings that Swift treats as
                    // one key. An incomplete undo could discard both originals.
                    guard files.updateValue(url, forKey: prefix + name) == nil else {
                        throw WorkspaceFileError.unsafeFile(url.path)
                    }
                case .directory: try add(url, prefix + name + "/")
                case .other: break
                case nil: throw WorkspaceFileError.missing(url.path)
                }
            }
        }
        guard try isPlainDirectory(folder) else { throw WorkspaceFileError.missing(folder.path) }
        try add(folder, "")
        return files
    }
    #else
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
    #endif

    public enum Item {
        case regular(permissions: Int?)
        case directory(names: [String])
        case symbolicLink(destination: String)
    }

    /// Inspect one frozen item, streaming file bytes without following a link or
    /// loading a whole workspace into memory. Never traverse a link's destination.
    public func inspect(_ url: URL, receive: (Data) -> Void) throws -> Item {
        guard let entry = try TransactionFiles(manager: manager).entry(at: url) else {
            throw WorkspaceFileError.missing(url.path)
        }
        switch entry.kind {
        case .regular:
            return .regular(permissions: try WorkspaceRoot.readSnapshot(url, receive: receive))
        case .directory:
            return .directory(names: try manager.contentsOfDirectory(atPath: filePath(url)))
        case .other:
            return .symbolicLink(destination: try manager.destinationOfSymbolicLink(atPath: filePath(url)))
        }
    }

    public func sameTree(_ a: URL, _ b: URL) throws -> Bool {
        #if os(Windows)
        // Foundation can report a missing item for an existing receipt below a long
        // transaction path. Inspect ordinary entries through the same Win32 path as equal().
        let entries = TransactionFiles(manager: manager)
        guard let left = try entries.entry(at: a), let right = try entries.entry(at: b) else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        if left.kind == .regular && right.kind == .regular {
            return try WorkspaceRoot.equal(a, b, checkPermissions: true)
        }
        if left.kind == .other || right.kind == .other {
            guard left.kind == .other, right.kind == .other else { return false }
            return try manager.destinationOfSymbolicLink(atPath: filePath(a)) == manager.destinationOfSymbolicLink(atPath: filePath(b))
        }
        guard left.kind == .directory, right.kind == .directory else { return false }
        #else
        let keys: Set<URLResourceKey> = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey]
        let left = try a.resourceValues(forKeys: keys), right = try b.resourceValues(forKeys: keys)
        if left.isSymbolicLink == true || right.isSymbolicLink == true {
            guard left.isSymbolicLink == true, right.isSymbolicLink == true else { return false }
            return try manager.destinationOfSymbolicLink(atPath: a.path) == manager.destinationOfSymbolicLink(atPath: b.path)
        }
        if left.isRegularFile == true && right.isRegularFile == true {
            return try WorkspaceRoot.equal(a, b, checkPermissions: true)
        }
        guard left.isDirectory == true, right.isDirectory == true else { return false }
        #endif
        let names = try manager.contentsOfDirectory(atPath: filePath(a)).sorted()
        guard try names == manager.contentsOfDirectory(atPath: filePath(b)).sorted() else { return false }
        return try names.allSatisfy { try sameTree(a.appendingPathComponent($0), b.appendingPathComponent($0)) }
    }
}
