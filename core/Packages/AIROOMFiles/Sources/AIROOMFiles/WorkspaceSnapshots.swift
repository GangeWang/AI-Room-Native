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
                case .regular: files[prefix + name] = url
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

    private enum Shape { case link, file, folder, other }

    private func shape(of url: URL) throws -> Shape {
        #if os(Windows)
        // Foundation calls a directory junction an ordinary folder.
        switch try TransactionFiles(manager: manager).entry(at: url)?.kind {
        case .other: return .link
        case .regular: return .file
        case .directory: return .folder
        case nil: throw WorkspaceFileError.missing(url.path)
        }
        #else
        let values = try url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
        if values.isSymbolicLink == true { return .link }
        if values.isRegularFile == true { return .file }
        return values.isDirectory == true ? .folder : .other
        #endif
    }

    public func sameTree(_ a: URL, _ b: URL) throws -> Bool {
        switch (try shape(of: a), try shape(of: b)) {
        case (.link, .link):
            return try manager.destinationOfSymbolicLink(atPath: a.path) == manager.destinationOfSymbolicLink(atPath: b.path)
        case (.file, .file):
            return try WorkspaceRoot.equal(a, b, checkPermissions: true)
        case (.folder, .folder):
            let names = try manager.contentsOfDirectory(atPath: a.path).sorted()
            guard try names == manager.contentsOfDirectory(atPath: b.path).sorted() else { return false }
            return try names.allSatisfy { try sameTree(a.appendingPathComponent($0), b.appendingPathComponent($0)) }
        default: return false
        }
    }
}
