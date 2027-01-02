import Foundation

/// The caller decides which paths belong in a copy, when to commit and how to recover.
public struct WorkspaceCopies {
    private let manager: FileManager
    #if os(macOS)
    private var privateLocks: PrivateCopyLocks?
    #endif

    public init(manager: FileManager = .default) { self.manager = manager }

    public var snapshots: WorkspaceSnapshots { WorkspaceSnapshots(manager: manager) }

    /// Opt in at the owner of private storage, never on a general write-back.
    public func managingPrivateCopies(under root: URL, containers: Set<String>) throws -> Self {
        #if os(macOS)
        var result = self
        result.privateLocks = try PrivateCopyLocks(under: root, containers: containers)
        return result
        #else
        return self
        #endif
    }

    public func create(_ folder: URL, privateRoot: Bool = false) throws {
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        #if !os(Windows)
        if privateRoot {
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        }
        #endif
    }

    public func exists(_ file: URL) -> Bool { manager.fileExists(atPath: file.path) }

    public func requireDirectory(_ directory: URL) throws {
        #if os(Windows)
        // A folder saved on a Mac (`/Users/me/x`) would mean the current drive.
        guard PathRules.windows.isAbsolute(directory.path) else { throw WorkspaceFileError.missing(directory.path) }
        #endif
        var isDirectory: ObjCBool = false
        guard manager.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw WorkspaceFileError.missing(directory.path)
        }
        #if os(Windows)
        guard try TransactionFiles(manager: manager).entry(at: directory)?.kind == .directory else {
            throw WorkspaceFileError.unsafeFile(directory.path)
        }
        #else
        if (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            throw WorkspaceFileError.unsafeFile(directory.path)
        }
        #endif
    }

    public func isDirectoryHint(_ file: URL) -> Bool {
        (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    /// A lexical check on Mac and Linux, where the caller separately resolves
    /// links when selecting the destination for a write-back. Windows compares
    /// where both land. A folder that is there but cannot be placed counts as
    /// overlapping; one on a drive that is gone can only be compared as text.
    public func overlaps(_ first: URL, _ second: URL) -> Bool {
        #if os(Windows)
        func place(_ folder: URL) -> String? {
            (WindowsLandingPath.of(folder.path) ?? (exists(folder) ? nil : folder.path))?.lowercased()
        }
        guard let a = place(first), let b = place(second) else { return true }
        return a == b || PathRules.windows.relative(a, to: b) != nil || PathRules.windows.relative(b, to: a) != nil
        #else
        let a = first.path, b = second.path
        return a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
        #endif
    }

    public func children(of folder: URL) throws -> [URL] {
        try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys:
            [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey], options: [])
    }

    public func kind(of file: URL) throws -> TransactionFiles.Entry.Kind {
        #if os(Windows)
        return try TransactionFiles(manager: manager).entry(at: file)?.kind ?? .other
        #else
        let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey])
        if values.isSymbolicLink == true { return .other }
        if values.isDirectory == true { return .directory }
        return values.isRegularFile == true ? .regular : .other
        #endif
    }

    public func size(of file: URL) throws -> Int {
        #if os(Windows)
        // Foundation's resource values stop at 260 characters.
        return try manager.attributesOfItem(atPath: file.path)[.size] as? Int ?? 0
        #else
        return try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        #endif
    }

    public func read(_ file: URL) throws -> Data { try Data(contentsOf: file) }
    #if os(Windows)
    private var keepDates = false

    /// The desk can restore an individual file from a later copy of its snapshot.
    public func keepingFileDates() -> Self {
        var result = self
        result.keepDates = true
        return result
    }

    public func copy(_ source: URL, to destination: URL) throws {
        try WindowsTree.copy(source, to: destination, keepDates: keepDates)
    }
    public func remove(_ item: URL) throws { try WindowsTree.remove(item) }
    public func permitsSharedDeletion(_ item: URL) -> Bool { WindowsTree.permitsSharedDeletion(item) }
    #else
    public func copy(_ source: URL, to destination: URL) throws {
        try manager.copyItem(at: source, to: destination)
        #if os(macOS)
        _ = try privateLocks?.clear(in: destination)
        #endif
    }

    public func remove(_ item: URL) throws {
        #if os(macOS)
        do { try manager.removeItem(at: item) }
        catch {
            // Also retire snapshots written by versions that kept Finder locks.
            guard (try? privateLocks?.clear(in: item)) == true else { throw error }
            try manager.removeItem(at: item)
        }
        #else
        try manager.removeItem(at: item)
        #endif
    }
    #endif
    public func move(_ source: URL, to destination: URL) throws { try manager.moveItem(at: source, to: destination) }
}

/// Failures with workflow meaning. The host supplies localized messages.
public enum WorkspaceFileError: Error {
    case unsafeFile(String)
    case missing(String)
    case conflict([String])
    case recoveryRequired(String)
}

public struct WorkspaceIdentity: Equatable, Sendable {
    let volume: UInt64
    let identifier: Data
}

extension WorkspaceRoot {
    public static func canComparePOSIXPermissions(on fileSystem: String) -> Bool {
        fileSystem == "apfs" || fileSystem == "hfs"
    }

    public static func pathComponents(_ path: String) throws -> [String] {
        let components = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty, components.allSatisfy(PathRules.current.isPlainName) else {
            throw WorkspaceFileError.unsafeFile(path)
        }
        return components
    }
}
