import Foundation
import AIROOMFiles

public enum LocalBackupError: LocalizedError {
    case externalBackupTooLarge(maximumMiB: Int)
    case invalidBackupFile(String)
    case redirectedBackupFolder
    case couldNotPreserveCurrentState(String)
    case unreadableCurrentState(String)
    case unverifiedSafetyBackup(URL)

    public var errorDescription: String? {
        switch self {
        case .externalBackupTooLarge(let maximumMiB):
            return "外部備份超過 \(maximumMiB) MiB。若為這台 Mac 建立的備份，請從本機備份清單開啟。"
        case .invalidBackupFile(let name):
            return "無法讀取備份檔案：\(name)"
        case .redirectedBackupFolder:
            return "備份資料夾「backups」是連結或特殊項目。請保留原檔，並將備份放回資料目錄內名為「backups」的一般資料夾。"
        case .couldNotPreserveCurrentState(let reason):
            return "無法建立還原前的保險備份，目前資料仍保留：\(reason)"
        case .unreadableCurrentState(let reason):
            return "目前的存檔無法讀取，備份未建立：\(reason)"
        case .unverifiedSafetyBackup(let file):
            return "目前的存檔無法讀取，已保留未驗證的副本：\(file.path)"
        }
    }
}

public struct BackupDrafts {
    fileprivate let state: SavedState
    /// Nil means the disk revision is stale after a failed save. The full
    /// live snapshot, including any newer composer edits, must be preserved.
    private let topics: Set<UUID>?

    public init(state: SavedState, topics: Set<UUID>) {
        self.state = state
        self.topics = topics
    }

    init(unsaved: SavedState, pending: BackupDrafts?) {
        state = pending?.state ?? unsaved
        topics = nil
    }

    /// Preserve existing references even if their files have gone missing.
    /// A reference in another topic cannot vouch for a newly attached file.
    func addedAttachmentIDs(since disk: SavedState?) -> Set<UUID> {
        var previous = [UUID: Set<UUID>]()
        for topic in disk?.conversations ?? [] where !topic.draftAttachments.isEmpty {
            previous[topic.id] = Set(topic.draftAttachments.map(\.id))
        }
        var added = Set<UUID>()
        for topic in state.conversations where topics?.contains(topic.id) ?? true {
            for item in topic.draftAttachments where previous[topic.id]?.contains(item.id) != true {
                added.insert(item.id)
            }
        }
        return added
    }

    func merging(into disk: SavedState?) -> SavedState {
        guard let disk, let topics else { return state }
        var result = disk
        for draft in state.conversations where topics.contains(draft.id) {
            if let index = result.conversations.firstIndex(where: { $0.id == draft.id }) {
                result.conversations[index].draft = draft.draft
                result.conversations[index].draftAttachments = draft.draftAttachments
            } else {
                // Keep a draft whose topic was removed on disk without changing the active desk topic.
                var archived = draft
                archived.archived = true
                result.conversations.append(archived)
            }
        }
        return result
    }
}

/// The local backups of one saved state: made from the exact bytes on disk, listed, opened and deleted.
/// They contain conversations and metadata, never official CLI credentials.
/// On macOS they are encrypted with the device-bound Keychain key and cannot be
/// restored on another Mac; the password export is for that.
struct StateBackups {
    static let maximumExternalBytes = 128 * 1024 * 1024
    private static let beforeRestoreTag = "-before-restore"
    private static let unverifiedTag = "-unverified"
    private static let prefix = "AIROOM-backup-"

    let directory: URL
    /// The encrypted state file being protected.
    let state: URL
    let files: SealedFiles
    var applyMetadata: (URL, [FileAttributeKey: Any]) throws -> Void = { file, attributes in
        try FileManager.default.setAttributes(attributes, ofItemAtPath: file.path)
    }
    /// Turns a state from before encryption into the encrypted file, if that is all there is.
    let migrate: () throws -> Void

    #if os(Windows)
    private func requireBackupDirectory(_ entry: TransactionFiles.Entry?) throws {
        if entry?.kind == .other { throw LocalBackupError.redirectedBackupFolder }
        guard entry?.kind == .directory else { throw LocalBackupError.invalidBackupFile(directory.lastPathComponent) }
    }
    #endif

    func make(beforeRestore: Bool, drafts: BackupDrafts? = nil,
              currentAlreadyPreserved: Bool = false,
              checkAddedAttachments: ((Set<UUID>) throws -> Void)? = nil) throws -> URL {
        let fm = FileManager.default
        let target = try FileAccessPath.url(directory)
        #if os(Windows)
        let disk = TransactionFiles()
        if try disk.entry(at: directory) == nil {
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
        }
        try requireBackupDirectory(disk.entry(at: directory))
        #else
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        #endif
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
        let now = Date()
        let date = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        let name = "\(Self.prefix)\(date)-\(UUID().uuidString)\(beforeRestore ? Self.beforeRestoreTag : "")"
        let suffix = ".airoombackup"
        let file = directory.appendingPathComponent(name + suffix, isDirectory: false)
        try migrate() // Before making an encrypted backup.
        // Foundation can round the birth time differently while setting
        // attributes. Use a prescribed whole millisecond that round-trips.
        let created = Date(timeIntervalSince1970: (now.timeIntervalSince1970 * 1_000).rounded(.down) / 1_000)
        let output = ArchiveWriteRecovery.Output.backup(UUID(), creation: created)
        let temporary = directory.appendingPathComponent(output.name, isDirectory: false)
        let staged = try FileAccessPath.url(temporary)
        let ownership = ArchiveWriteRecovery(root: state.deletingLastPathComponent(), protector: files.protector)
        var ticket: ArchiveWriteRecovery.Ticket?
        defer { ticket?.finish() }
        // Establish ownership before changing attributes. Replacing a draft
        // changes file identity even though the temporary name stays put.
        func registered() {
            let previous = ticket
            ticket = ownership.track(output)
            previous?.finish(superseded: true)
        }
        #if os(Windows)
        // Inaccessible state must not be mistaken for a new account with no state.
        let copyFromDisk = try !currentAlreadyPreserved && disk.entry(at: state) != nil
        #else
        let copyFromDisk = !currentAlreadyPreserved && fm.fileExists(atPath: state.path)
        #endif
        if copyFromDisk {
            let source = try FileAccessPath.url(state)
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw LocalBackupError.invalidBackupFile(source.lastPathComponent)
            }
            try fm.copyItem(at: source, to: staged)
            registered()
        } else {
            try files.write(try files.seal(drafts?.state ?? SavedState()), to: temporary,
                            tracking: output, published: registered)
        }
        try applyMetadata(staged, [.posixPermissions: 0o600, .creationDate: created, .modificationDate: now])
        let decoded: SavedState
        do {
            // Validate the exact bytes we will publish without re-encrypting or applying the external-file size limit.
            decoded = try files.openState(Data(contentsOf: staged, options: .mappedIfSafe))
        } catch {
            guard beforeRestore else { throw LocalBackupError.unreadableCurrentState(error.localizedDescription) }
            let unverified = directory.appendingPathComponent(name + Self.unverifiedTag + suffix, isDirectory: false)
            try fm.moveItem(at: staged, to: FileAccessPath.url(unverified))
            throw LocalBackupError.unverifiedSafetyBackup(unverified)
        }
        // Compare with the same verified revision that receives the draft edits.
        // On first save the staged file contains the edits themselves.
        if let drafts, let checkAddedAttachments {
            try checkAddedAttachments(drafts.addedAttachmentIDs(since: copyFromDisk ? decoded : nil))
        }
        if let drafts, copyFromDisk {
            try files.write(try files.seal(drafts.merging(into: decoded)), to: temporary,
                            tracking: output, published: registered)
            try applyMetadata(staged, [.creationDate: created, .modificationDate: now])
            _ = try files.openState(Data(contentsOf: staged, options: .mappedIfSafe))
        }
        try fm.moveItem(at: staged, to: FileAccessPath.url(file))
        return file
    }

    /// The safety copy made just before the state is replaced.
    func preserveCurrent(confirmedUnverifiedCopy: URL?, drafts: BackupDrafts?) throws {
        do {
            let current = state
            if let confirmedUnverifiedCopy,
               let copy = try listed().files.first(where: {
                   $0.beforeRestore && $0.unverified
                       && $0.url.resolvingSymlinksInPath().path == confirmedUnverifiedCopy.resolvingSymlinksInPath().path
               }),
               (try? WorkspaceDirectory.equal(copy.url, current)) == true {
                // The explicit approval only covers these exact bytes of the current state.
                if let drafts { _ = try make(beforeRestore: true, drafts: drafts, currentAlreadyPreserved: true) }
            } else {
                _ = try make(beforeRestore: true, drafts: drafts)
            }
        }
        catch LocalBackupError.unverifiedSafetyBackup(let file) { throw LocalBackupError.unverifiedSafetyBackup(file) }
        catch LocalBackupError.redirectedBackupFolder { throw LocalBackupError.redirectedBackupFolder }
        catch { throw LocalBackupError.couldNotPreserveCurrentState(error.localizedDescription) }
    }

    private static func hasBackupName(_ url: URL) -> Bool {
        ["airoombackup", "json"].contains(url.pathExtension) && url.lastPathComponent.hasPrefix(prefix)
    }

    /// Backups in the backup folder, newest first.
    func listed() throws -> BackupListing {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        #if os(Windows)
        let disk = TransactionFiles()
        guard let folder = try disk.entry(at: directory) else { return BackupListing(files: [], skipped: 0) }
        try requireBackupDirectory(folder)
        let files = try disk.children(of: directory)
        #else
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))) ?? []
        #endif
        let isoDate = ISO8601DateFormatter()
        func metadata(_ url: URL) throws -> BackupFile? {
            guard Self.hasBackupName(url) else { return nil }
            #if os(Windows)
            guard let item = try disk.entry(at: url) else { return nil }
            guard item.kind == .regular else { throw LocalBackupError.invalidBackupFile(url.lastPathComponent) }
            let values = try FileAccessPath.url(url).resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true, values.fileSize != nil else {
                throw LocalBackupError.invalidBackupFile(url.lastPathComponent)
            }
            #else
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            #endif
            let name = url.deletingPathExtension().lastPathComponent
            let unverified = name.hasSuffix(Self.unverifiedTag)
            let baseName = unverified ? String(name.dropLast(Self.unverifiedTag.count)) : name
            let stamp = name.dropFirst(Self.prefix.count).prefix(20)
            let time = stamp.dropFirst(11).replacingOccurrences(of: "-", with: ":")
            let namedDate = isoDate.date(from: String(stamp.prefix(11)) + time)
            let fileDate = values.creationDate ?? values.contentModificationDate ?? .distantPast
            // Older copies may still carry the source file's creation time. Keep fractional seconds for new copies.
            let createdAt = namedDate.map { abs(fileDate.timeIntervalSince($0)) < 1 ? fileDate : $0 } ?? fileDate
            return BackupFile(url: url, createdAt: createdAt,
                              bytes: values.fileSize ?? 0,
                              beforeRestore: baseName.hasSuffix(Self.beforeRestoreTag), unverified: unverified)
        }
        // An unrelated entry must not prevent confirming a safety copy or deleting
        // a readable backup. The directory itself must still have been enumerated.
        var skipped = 0
        let backups = files.compactMap { url -> BackupFile? in
            do { return try metadata(url) }
            catch { skipped += 1; return nil }
        }
        return BackupListing(files: backups.sorted { $0.createdAt > $1.createdAt }, skipped: skipped)
    }

    /// Only a plain file directly inside the backup folder can be deleted.
    func delete(_ file: URL) throws {
        let opened = try FileAccessPath.url(file)
        let values = try opened.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard file.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              values.isRegularFile == true, values.isSymbolicLink != true,
              try listed().files.contains(where: { $0.url.standardizedFileURL == file.standardizedFileURL }) else {
            throw WorkspaceError.unsafeFile(file.lastPathComponent)
        }
        try FileManager.default.removeItem(at: opened)
    }

    /// Decrypting is the integrity check: a damaged or altered file, or one sealed with another Mac's key, fails here.
    func open(_ file: URL) throws -> SavedState {
        let opened = try FileAccessPath.url(file)
        let values = try opened.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else {
            throw LocalBackupError.invalidBackupFile(file.lastPathComponent)
        }
        let local = Self.hasBackupName(file)
            && file.deletingLastPathComponent().resolvingSymlinksInPath() == directory.resolvingSymlinksInPath()
        if local {
            // A locally preserved copy is subject to the same decoding and
            // authentication as the live state, including large local state files.
            return try files.openState(Data(contentsOf: opened, options: .mappedIfSafe))
        }
        let exceeded = LocalBackupError.externalBackupTooLarge(maximumMiB: Self.maximumExternalBytes / 1_048_576)
        guard size <= Self.maximumExternalBytes else { throw exceeded }
        let handle = try FileHandle(forReadingFrom: opened)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: size + 1) ?? Data()
        guard data.count <= Self.maximumExternalBytes else { throw exceeded }
        guard data.count == size else { throw LocalBackupError.invalidBackupFile(file.lastPathComponent) }
        return try files.openState(data)
    }
}

package struct BackupListing {
    package let files: [BackupFile]
    package let skipped: Int
}

public struct BackupFile: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public var url: URL
    public var createdAt: Date
    public var bytes: Int
    /// Made automatically just before a restore replaced the data.
    public var beforeRestore: Bool
    public var unverified = false
}

/// What a backup holds, to look at before restoring it.
public struct BackupSummary: Equatable, Sendable {
    public var deskTopics: Int
    public var deskMessages: Int
    public var loungeTopics: Int
    public var loungeMessages: Int
    public var memberNames: [String]
    public var memories: Int
    public var roundtables: Int
    public var projects: Int
    public var schedules: Int
    public var ownerName: String

    public init(_ state: SavedState) {
        deskTopics = state.conversations.count
        deskMessages = state.conversations.reduce(0) { $0 + $1.messages.count }
        let lounges = state.rooms.filter(\.isLounge)
        loungeTopics = lounges.count
        loungeMessages = lounges.reduce(0) { $0 + $1.entries.count }
        memberNames = state.members.map(\.name)
        memories = state.members.reduce(0) { $0 + $1.memories.count }
        roundtables = state.roundtableTopics.count
        projects = state.projectFlows.count + state.projects.count
        schedules = state.schedules.count
        ownerName = state.settings.userName
    }
}
