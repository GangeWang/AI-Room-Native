#if os(Windows)
import AIROOMCore
import AIROOMFiles
import Foundation

/// One data folder per host. The host already holds DataFolderLock; an unavailable
/// or unfamiliar preference file leaves the two values in this session only.
@MainActor
final class WindowsUpdateHistory: UpdateReminderHistory {
    static let name = ".airoom-updates.json"

    private struct Record: Codable {
        var format = "AIROOM-updates-1"
        var checked: Date?
        var skipped: String?

        func bytes() throws -> Data {
            guard format == "AIROOM-updates-1" else { throw CocoaError(.fileReadCorruptFile) }
            if let skipped {
                guard (1...128).contains(skipped.utf8.count),
                      skipped.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return try encoder.encode(self)
        }
    }

    private weak var host: WorkstationHost?
    private var directory: TransactionFiles.Entry?
    private var previous: (data: Data, identity: WorkspaceIdentity)?
    private var record = Record()
    private var loaded = false

    init(host: WorkstationHost) {
        self.host = host
        if let root = host.stateRoot, root.isFileURL, WorkspaceRoot.ReadLease.accepts(root.path),
           let entry = try? TransactionFiles().entry(at: root), entry.kind == .directory {
            directory = entry
        }
    }

    var lastUpdateCheck: Date? {
        get { load(); return record.checked }
        set { load(); record.checked = newValue; save() }
    }

    var skippedUpdateVersion: String? {
        get { load(); return record.skipped }
        set { load(); record.skipped = newValue; save() }
    }

    // The opening check runs just before isLoaded changes. Storage already
    // reflects the load result, and it can change again while the fetch awaits.
    private func folder() throws -> WorkspaceRoot {
        guard let host, host.storage.canPersist, host.unverifiedCopy == nil,
              let root = host.stateRoot, let directory else { throw CocoaError(.fileWriteNoPermission) }
        let pinned = try WorkspaceRoot(root)
        guard try TransactionFiles().entry(at: root) == directory,
              let landed = WindowsLandingPath.of(root.path), PathRules.windows.isSame(landed, root.path)
        else { throw CocoaError(.fileWriteNoPermission) }
        return pinned
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        do {
            guard let saved = try folder().preference(Self.name) else { return }
            let decoded = try JSONDecoder().decode(Record.self, from: saved.data)
            // Never replace a different, damaged or newer record with our subset of it.
            guard try decoded.bytes() == saved.data else { throw CocoaError(.fileReadCorruptFile) }
            record = decoded
            previous = saved
        } catch { directory = nil }
    }

    private func save() {
        do {
            let pinned = try folder(), bytes = try record.bytes()
            if previous?.data == bytes { return }
            try pinned.savePreference(bytes, at: Self.name, replacing: previous)
            previous = try pinned.preference(Self.name)
            if previous?.data != bytes { directory = nil }
        } catch { directory = nil }
    }
}
#endif
