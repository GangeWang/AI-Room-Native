import AIROOMFiles
import Foundation

/// Only the folders the owner can locate. Never send index rows, file names
/// or paths from an unidentified or unrelated archive to the desktop.
package struct ProjectRetainedBackups: Equatable, Sendable {
    package struct Backup: Equatable, Sendable {
        package let location: URL
        /// Logical file lengths, including the index and completion marker.
        package let bytes: Int64?
        /// Checks marker and file presence only, without reading payloads.
        package let complete: Bool

        package init(location: URL, bytes: Int64?, complete: Bool) {
            self.location = location
            self.bytes = bytes
            self.complete = complete
        }
    }

    package let backups: [Backup]
    /// Some directories could not be checked for ownership.
    package let hasUnknown: Bool

    package init(backups: [Backup], hasUnknown: Bool) {
        self.backups = backups
        self.hasUnknown = hasUnknown
    }
}

/// RoundFileArchive writes the mapping before any payload and the marker
/// last. A stopped copy can still contain the owner's only remaining files.
struct RoundBackupInventory {
    private typealias Backup = ProjectRetainedBackups.Backup
    private let root: URL
    private let files: any ProjectWriteFiles
    private let size: (URL) throws -> Int64

    init(root: URL, files: any ProjectWriteFiles = TransactionFiles(),
         size: @escaping (URL) throws -> Int64 = RoundArchiveFiles.singleFileSize) {
        self.root = root
        self.files = files
        self.size = size
    }

    private struct Owner: Decodable {
        let project, round: UUID
    }

    private struct Contents: Decodable {
        struct Row: Decodable {
            let path: String
            let saved, replacement, proposed: String?
        }
        let files: [Row]

        /// Compare only with names already measured. No index string is
        /// interpreted as a filesystem location.
        func present(in names: Set<String>) -> Bool {
            guard !files.isEmpty else { return false }
            for (i, row) in files.enumerated() {
                guard !row.path.isEmpty, row.saved != nil || row.replacement != nil || row.proposed != nil else { return false }
                if let saved = row.saved, saved != "before-\(i)" || !names.contains(saved) { return false }
                if let replacement = row.replacement, replacement != "after-\(i)" || !names.contains(replacement) { return false }
                if let proposed = row.proposed, proposed != "proposed-\(i)" || !names.contains(proposed) { return false }
            }
            return true
        }
    }

    func retained(for project: UUID) -> ProjectRetainedBackups {
        let parent = root.appendingPathComponent("round-recovery", isDirectory: true)
        do {
            guard let entry = try files.entry(at: parent) else {
                return ProjectRetainedBackups(backups: [], hasUnknown: false)
            }
            return try withDirectory(parent, entry) {
                let reader = try WorkspaceRoot(parent)
                var backups = [Backup](), unknown = false
                for child in try files.children(of: parent) where UUID(uuidString: child.lastPathComponent) != nil {
                    // Enumeration may report /private/var for a root opened
                    // as /var. Show the same path supplied when we saved it.
                    let folder = parent.appendingPathComponent(child.lastPathComponent, isDirectory: true)
                    do {
                        if let item = try inspect(folder, for: project, reader: reader) { backups.append(item) }
                    } catch { unknown = true }
                }
                backups.sort { $0.location.lastPathComponent < $1.location.lastPathComponent }
                return ProjectRetainedBackups(backups: backups, hasUnknown: unknown)
            }
        } catch {
            return ProjectRetainedBackups(backups: [], hasUnknown: true)
        }
    }

    private func withDirectory<T>(_ folder: URL, _ entry: TransactionFiles.Entry, _ body: () throws -> T) throws -> T {
        guard entry.kind == .directory else { throw WorkspaceError.invalidPhase }
        #if os(Windows)
        return try WindowsRecycleFiles.withDirectory(folder, under: root) { stamp in
            guard stamp.matches(entry) else { throw WorkspaceError.invalidPhase }
            return try body()
        }
        #else
        let result = try body()
        guard try files.entry(at: folder) == entry else { throw WorkspaceError.invalidPhase }
        return result
        #endif
    }

    private func inspect(_ folder: URL, for project: UUID, reader: WorkspaceRoot) throws -> Backup? {
        guard let directory = try files.entry(at: folder) else { throw WorkspaceError.invalidPhase }
        return try withDirectory(folder, directory) {
            let index = folder.appendingPathComponent("files.json", isDirectory: false)
            let data = try mapping(index, reader: reader)
            guard try JSONDecoder().decode(Owner.self, from: data).project == project else { return nil }
            let report = try? measure(folder, index: data)
            guard try mapping(index, reader: reader) == data else { throw WorkspaceError.invalidPhase }
            return report ?? Backup(location: folder, bytes: nil, complete: false)
        }
    }

    private func mapping(_ index: URL, reader: WorkspaceRoot) throws -> Data {
        let length = try size(index)
        // Bound memory even if the mapping has been replaced with a large
        // payload. Exceeding this inspection budget cannot block deletion.
        guard length > 0, length <= 16 * 1024 * 1024 else { throw WorkspaceError.invalidPhase }
        let folder = index.deletingLastPathComponent().lastPathComponent
        let data = try reader.read(folder + "/files.json", offset: 0, count: Int(length) + 1)
        guard data.count == length else { throw WorkspaceError.invalidPhase }
        return data
    }

    private func measure(_ folder: URL, index: Data) throws -> Backup {
        // The writer uses a flat directory. If a child is a directory or
        // a link, keep the location and withhold the total rather than
        // descending into it or advertising a subtotal.
        var bytes: Int64 = 0, marked = false
        var names = Set<String>()
        for file in try files.children(of: folder) {
            let length = try size(file)
            guard length >= 0, length <= Int64.max - bytes else { throw WorkspaceError.invalidPhase }
            bytes += length
            let name = file.lastPathComponent
            names.insert(name)
            if name == "complete" { marked = length == 32 }
            if name == "files.json", length != index.count { throw WorkspaceError.invalidPhase }
        }
        guard names.contains("files.json") else { throw WorkspaceError.invalidPhase }
        let contents = try? JSONDecoder().decode(Contents.self, from: index)
        return Backup(location: folder, bytes: bytes, complete: marked && contents?.present(in: names) == true)
    }
}

@MainActor
extension ProjectFlowCoordinator {
    package func retainedBackups(_ id: UUID) -> ProjectRetainedBackups {
        guard flowIndex(id) != nil, state.storageAvailable, let store = state.persistence else {
            return ProjectRetainedBackups(backups: [], hasUnknown: true)
        }
        return RoundBackupInventory(root: store.root).retained(for: id)
    }
}
