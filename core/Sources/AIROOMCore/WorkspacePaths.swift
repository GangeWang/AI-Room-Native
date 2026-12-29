import AIROOMFiles
import Foundation

/// Only long-lived desk and project storage opts into short names. The UUID in
/// saved state, prompts, deletion receipts and write journals never changes.
enum WorkspacePaths {
    static func folder(_ parent: URL, _ id: UUID) -> URL {
        #if os(Windows)
        // Queries that cannot throw use the old spelling on a bad mapping.
        // Preparation, recovery and disposal verify the mapping before use.
        if let path = try? resolve(parent, id) { return path }
        #endif
        return parent.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func project(_ root: URL, _ id: UUID, create: Bool = false) throws -> URL {
        let parent = root.appendingPathComponent("flows", isDirectory: true)
        #if os(Windows)
        return try resolve(parent, id, reserve: create)
        #else
        return folder(parent, id)
        #endif
    }

    static func stages(in project: URL, tasks: Bool) -> URL {
        #if os(Windows)
        if short(project.lastPathComponent) {
            return project.appendingPathComponent(tasks ? "t" : "r", isDirectory: true)
        }
        #endif
        return project.appendingPathComponent(tasks ? "tasks" : "rounds", isDirectory: true)
    }

    static func identifier(of folder: URL) throws -> UUID? {
        if let id = UUID(uuidString: folder.lastPathComponent) { return id }
        #if os(Windows)
        let name = folder.lastPathComponent
        if short(name) {
            let parent = folder.deletingLastPathComponent()
            guard let id = try owner(of: name, in: parent),
                  try resolve(parent, id).lastPathComponent == name else { throw WorkspaceError.unsafeFile(folder.path) }
            return id
        }
        #endif
        return nil
    }

    static func matches(_ folder: URL, _ id: UUID) throws -> Bool {
        #if os(Windows)
        if short(folder.lastPathComponent) { return try identifier(of: folder) == id }
        #endif
        return folder.lastPathComponent == id.uuidString
    }

    #if os(Windows)
    static func short(_ name: String) -> Bool {
        [8, 12, 16, 20, 24, 28, 32].contains(name.utf8.count) && name.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0)
        }
    }

    private static func token(_ id: UUID, _ length: Int) -> String {
        String(id.uuidString.replacingOccurrences(of: "-", with: "").suffix(length))
    }

    private static func slot(_ key: String, in parent: URL) -> URL {
        parent.appendingPathComponent(".id-" + key)
    }

    /// The reservation lives beside the directory. Moving the copy out, or
    /// restoring it later, must not let a different UUID reuse its address.
    private static func owner(of key: String, in parent: URL) throws -> UUID? {
        let marker = slot(key, in: parent)
        guard let entry = try TransactionFiles().entry(at: marker) else { return nil }
        guard entry.kind == .regular else { throw WorkspaceError.unsafeFile(marker.path) }
        return try WindowsRecycleFiles.withOwner(marker) { data in
            guard let id = UUID(uuidString: String(decoding: data, as: UTF8.self)),
                  data.elementsEqual(id.uuidString.utf8), token(id, key.count) == key else {
                throw WorkspaceError.unsafeFile(marker.path)
            }
            return id
        }
    }

    /// Never move or rename an existing long-format workspace. An 8-digit
    /// collision extends the name instead of sharing a working directory.
    static func resolve(_ parent: URL, _ id: UUID, reserve: Bool = false) throws -> URL {
        let files = TransactionFiles()
        let legacy = parent.appendingPathComponent(id.uuidString, isDirectory: true)
        if let entry = try files.entry(at: parent), entry.kind != .directory {
            throw WorkspaceError.unsafeFile(parent.path)
        }
        if reserve { try WorkspaceCopies().create(parent, privateRoot: true) }
        let existing = try files.entry(at: legacy)
        if let existing, existing.kind != .directory { throw WorkspaceError.unsafeFile(legacy.path) }
        var firstFree: String?
        var assigned: URL?
        for length in stride(from: 8, through: 32, by: 4) {
            let key = token(id, length)
            let folder = parent.appendingPathComponent(key, isDirectory: true)
            if let owner = try owner(of: key, in: parent) {
                guard owner == id else { continue }
                guard assigned == nil else { throw WorkspaceError.unsafeFile(folder.path) }
                if let entry = try files.entry(at: folder), existing != nil || entry.kind != .directory {
                    throw WorkspaceError.unsafeFile(folder.path)
                }
                assigned = folder
                // A shorter reservation may have been restored over the
                // previous owner. Check every possible longer alias as well.
                continue
            }
            guard try files.entry(at: folder) == nil else { throw WorkspaceError.unsafeFile(folder.path) }
            if firstFree == nil { firstFree = key }
        }
        if existing != nil { return legacy }
        if let assigned { return assigned }
        guard let key = firstFree else { throw WorkspaceError.unsafeFile(legacy.path) }
        if reserve {
            let marker = slot(key, in: parent)
            do { try files.writeNew(Data(id.uuidString.utf8), to: marker) }
            catch {
                guard try owner(of: key, in: parent) == id else { throw error }
            }
        }
        return parent.appendingPathComponent(key, isDirectory: true)
    }
    #endif
}
