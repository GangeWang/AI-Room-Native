import Foundation

/// The caller decides which paths belong in a copy, when to commit and how to recover.
public struct WorkspaceCopies {
    private let manager: FileManager

    public init(manager: FileManager = .default) { self.manager = manager }

    public var snapshots: WorkspaceSnapshots { WorkspaceSnapshots(manager: manager) }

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

    /// This lexical check uses native path conventions. The caller separately
    /// resolves links when selecting the destination for a write-back.
    public func overlaps(_ first: URL, _ second: URL) -> Bool {
        #if os(Windows)
        let a = first.path.lowercased(), b = second.path.lowercased()
        return a == b || a.hasPrefix(b.hasSuffix("/") ? b : b + "/") || b.hasPrefix(a.hasSuffix("/") ? a : a + "/")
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
        try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }

    public func read(_ file: URL) throws -> Data { try Data(contentsOf: file) }
    public func copy(_ source: URL, to destination: URL) throws { try manager.copyItem(at: source, to: destination) }
    public func move(_ source: URL, to destination: URL) throws { try manager.moveItem(at: source, to: destination) }
    public func remove(_ item: URL) throws { try manager.removeItem(at: item) }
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
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
            throw WorkspaceFileError.unsafeFile(path)
        }
        #if os(Windows)
        for name in components {
            let base = name.prefix { $0 != "." }.trimmingCharacters(in: .whitespaces).uppercased()
            let device = ["AUX", "NUL", "PRN", "CON", "CONIN$", "CONOUT$"].contains(base)
                || (base.count == 4 && (base.hasPrefix("COM") || base.hasPrefix("LPT"))
                    && "0123456789¹²³".contains(base.suffix(1)))
            guard !device, !name.contains("\\"), !name.contains(":"), !name.hasSuffix("."), !name.hasSuffix(" ") else {
                throw WorkspaceFileError.unsafeFile(path)
            }
        }
        #endif
        return components
    }
}
