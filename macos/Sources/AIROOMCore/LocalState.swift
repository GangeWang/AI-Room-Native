import Foundation

public struct SavedState: Codable, Equatable, Sendable {
    public var settings: NativeSettings
    public var conversations: [Conversation]
    public var members: [MemberCard]
    public var rooms: [TeamRoom]
    public var projects: [ProjectRecord]
    public var roundtables: [StoredRoundtable]
    public var schedules: [ScheduledActivity]
    public var autoChat: AutoChatSettings
    public var teamWorkflows: [TeamProjectWorkflow]
    public var liveShow: LiveShowSettings
    public var liveStage: LiveStageSettings
    public var calls: CallLedger
    public var roundtableTopics: [RoundtableTopic]
    public var projectFlows: [ProjectFlow]
    public var dailyOpening: DailyOpeningSettings
    /// Needs-attention items the owner ignored, by id, with the version ignored.
    public var attentionDismissals: [String: String]
    /// Every schedule paused at once; triggers that come due meanwhile are skipped.
    public var schedulesPaused: Bool
    /// Recent schedule triggers, newest last (kept short).
    public var scheduleRuns: [ScheduleRun]
    /// Names of removed members, by id, so their old lines still say who wrote them.
    public var formerMembers: [String: String]
    /// 指揮室 sessions (docs/COMMAND_ROOM.md).
    public var commandRooms: CommandRoomList
    /// Command room members out of quota, one per account (program); see `QuotaSignal`.
    public var commandQuotaWaits: [FlowQuotaWait]
    public init(settings: NativeSettings = NativeSettings(), conversations: [Conversation] = [],
                members: [MemberCard] = MemberCard.defaults, rooms: [TeamRoom] = [TeamRoom()],
                projects: [ProjectRecord] = [], roundtables: [StoredRoundtable] = [],
                schedules: [ScheduledActivity] = [], autoChat: AutoChatSettings = AutoChatSettings(),
                teamWorkflows: [TeamProjectWorkflow] = [], liveShow: LiveShowSettings = LiveShowSettings(),
                liveStage: LiveStageSettings = LiveStageSettings(), calls: CallLedger = CallLedger(),
                roundtableTopics: [RoundtableTopic] = [], projectFlows: [ProjectFlow] = [],
                dailyOpening: DailyOpeningSettings = DailyOpeningSettings()) {
        self.settings = settings
        self.conversations = conversations
        self.members = members
        self.rooms = rooms
        self.projects = projects
        self.roundtables = roundtables
        self.schedules = schedules
        self.autoChat = autoChat
        self.teamWorkflows = teamWorkflows
        self.liveShow = liveShow
        self.liveStage = liveStage
        self.calls = calls
        self.roundtableTopics = roundtableTopics
        self.projectFlows = projectFlows
        self.dailyOpening = dailyOpening
        attentionDismissals = [:]
        schedulesPaused = false
        scheduleRuns = []
        formerMembers = [:]
        commandRooms = CommandRoomList()
        commandQuotaWaits = []
    }
    private enum CodingKeys: String, CodingKey { case settings, conversations, members, rooms, projects, roundtables, schedules, autoChat, teamWorkflows, liveShow, liveStage, calls, roundtableTopics, projectFlows, dailyOpening, attentionDismissals, schedulesPaused, scheduleRuns, formerMembers, commandRooms, commandQuotaWaits }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        settings = try container.decodeIfPresent(NativeSettings.self, forKey: .settings) ?? NativeSettings()
        conversations = try container.decodeIfPresent([Conversation].self, forKey: .conversations) ?? []
        members = try container.decodeIfPresent([MemberCard].self, forKey: .members) ?? MemberCard.defaults
        rooms = try container.decodeIfPresent([TeamRoom].self, forKey: .rooms) ?? [TeamRoom()]
        projects = try container.decodeIfPresent([ProjectRecord].self, forKey: .projects) ?? []
        roundtables = try container.decodeIfPresent([StoredRoundtable].self, forKey: .roundtables) ?? []
        schedules = try container.decodeIfPresent([ScheduledActivity].self, forKey: .schedules) ?? []
        autoChat = try container.decodeIfPresent(AutoChatSettings.self, forKey: .autoChat) ?? AutoChatSettings()
        teamWorkflows = try container.decodeIfPresent([TeamProjectWorkflow].self, forKey: .teamWorkflows) ?? []
        liveShow = try container.decodeIfPresent(LiveShowSettings.self, forKey: .liveShow) ?? LiveShowSettings()
        liveStage = try container.decodeIfPresent(LiveStageSettings.self, forKey: .liveStage) ?? LiveStageSettings()
        calls = (try? container.decodeIfPresent(CallLedger.self, forKey: .calls)) ?? CallLedger()
        roundtableTopics = (try? container.decodeIfPresent([RoundtableTopic].self, forKey: .roundtableTopics)) ?? []
        projectFlows = (try? container.decodeIfPresent([ProjectFlow].self, forKey: .projectFlows)) ?? []
        dailyOpening = (try? container.decodeIfPresent(DailyOpeningSettings.self, forKey: .dailyOpening)) ?? DailyOpeningSettings()
        attentionDismissals = (try? container.decodeIfPresent([String: String].self, forKey: .attentionDismissals)) ?? [:]
        schedulesPaused = (try? container.decodeIfPresent(Bool.self, forKey: .schedulesPaused)) ?? false
        scheduleRuns = (try? container.decodeIfPresent([ScheduleRun].self, forKey: .scheduleRuns)) ?? []
        formerMembers = (try? container.decodeIfPresent([String: String].self, forKey: .formerMembers)) ?? [:]
        commandRooms = (try? container.decodeIfPresent(CommandRoomList.self, forKey: .commandRooms)) ?? CommandRoomList()
        commandQuotaWaits = (try? container.decodeIfPresent([FlowQuotaWait].self, forKey: .commandQuotaWaits)) ?? []
    }

    /// Reopening moves the topic to the end. Archive order, not updatedAt, wins
    /// if more than one topic for this member is open.
    func openTopicIndex(for agent: MemberID) -> Int? {
        conversations.lastIndex { $0.agent == agent && !$0.archived }
    }
}

public enum LocalBackupError: LocalizedError {
    case externalBackupTooLarge(maximumMiB: Int)
    case invalidBackupFile(String)
    case couldNotPreserveCurrentState(String)
    case unreadableCurrentState(String)
    case unverifiedSafetyBackup(URL)

    public var errorDescription: String? {
        switch self {
        case .externalBackupTooLarge(let maximumMiB):
            return "外部備份超過 \(maximumMiB) MiB。若為這台 Mac 建立的備份，請從本機備份清單開啟。"
        case .invalidBackupFile(let name):
            return "無法讀取備份檔案：\(name)"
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
    private let topics: Set<UUID>

    public init(state: SavedState, topics: Set<UUID>) {
        self.state = state
        self.topics = topics
    }

    fileprivate func merging(into disk: SavedState) -> SavedState {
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

/// Saving failed and one or more new attachments could not be rolled back.
struct AttachmentRollbackError: Error {
    let cause: Error
    let remaining: [String]
}

public final class LocalStateStore {
    public let root: URL
    private let protector: (any StateProtector)?
    private let setFilePermissions: @Sendable (URL) throws -> Void
    private let magic = Data("AIROOM1\n".utf8)
    private var protectedState: URL { root.appendingPathComponent("state.aesgcm") }
    private var legacyState: URL { root.appendingPathComponent("state.json") }

    public convenience init(root: URL? = nil, protector: (any StateProtector)? = nil) throws {
        try self.init(root: root, protector: protector) { file in
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    init(root: URL?, protector customProtector: (any StateProtector)?,
         setFilePermissions: @escaping @Sendable (URL) throws -> Void) throws {
        self.setFilePermissions = setFilePermissions
        if let root { self.root = root }
        else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.root = base.appendingPathComponent("AIROOMNative", isDirectory: true)
        }
        #if os(macOS)
        self.protector = customProtector ?? KeychainStateProtector()
        #else
        self.protector = customProtector // Foundation tests only; shipping app is macOS-only.
        #endif
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.root.path)
    }

    private func decode(_ data: Data) throws -> SavedState {
        if data.starts(with: magic) {
            guard let protector else { throw StateProtectionError.encryptionUnavailable }
            return try JSONDecoder().decode(SavedState.self, from: protector.open(Data(data.dropFirst(magic.count))))
        }
        guard protector == nil else { throw StateProtectionError.invalidCiphertext }
        return try JSONDecoder().decode(SavedState.self, from: data)
    }

    private func encode(_ state: SavedState) throws -> Data {
        let plaintext = try JSONEncoder().encode(state)
        guard let protector else { return plaintext }
        return magic + (try protector.seal(plaintext))
    }

    /// Permission errors must happen before the old record is replaced. A failed
    /// save tells callers (notably project deletion) to keep using that record.
    private func protectedWrite(_ data: Data, to file: URL) throws {
        let fm = FileManager.default
        let staging = file.deletingLastPathComponent().appendingPathComponent(".write-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent(file.lastPathComponent)
        try data.write(to: temporary, options: .withoutOverwriting)
        try setFilePermissions(temporary)
        try publish(temporary, to: file)
    }

    /// Both paths are on the same volume. Nothing after this point may turn a
    /// successful replacement into a reported failure.
    private func publish(_ source: URL, to target: URL) throws {
        guard rename(source.path, target.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    public func load() throws -> SavedState {
        let transaction = MaterialTransaction(root: root)
        return try transaction.locked {
            // A file cleanup failure need not prevent opening a valid archive.
            try? transaction.recover()
            return try readState()
        }
    }

    private func readState() throws -> SavedState {
        let fm = FileManager.default
        if fm.fileExists(atPath: protectedState.path) {
            return try decode(Data(contentsOf: protectedState))
        }
        if fm.fileExists(atPath: legacyState.path) {
            let value = try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: legacyState))
            if protector != nil {
                try save(value) // Fail closed: never erase legacy data before verifying encrypted write.
                _ = try decode(Data(contentsOf: protectedState))
                try fm.removeItem(at: legacyState)
            }
            return value
        }
        return SavedState()
    }

    public func save(_ state: SavedState) throws {
        try protectedWrite(try encode(state), to: protector == nil ? legacyState : protectedState)
    }

    var projectJournal: ProjectDeletionJournal {
        ProjectDeletionJournal(root: root, protector: protector, write: protectedWrite)
    }

    // MARK: Attachments — sealed like the state file, one file per attachment.
    private var attachmentDirectory: URL { root.appendingPathComponent("attachments", isDirectory: true) }

    private func prepareAttachmentDirectory() throws {
        try FileManager.default.createDirectory(at: attachmentDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: attachmentDirectory.path)
    }

    private func attachmentFile(_ id: UUID) -> URL {
        attachmentDirectory.appendingPathComponent("\(id.uuidString).aesgcm")
    }

    public func storeAttachment(_ data: Data, id: UUID) throws {
        try prepareAttachmentDirectory()
        let sealed = try protector.map { magic + (try $0.seal(data)) } ?? data
        try protectedWrite(sealed, to: attachmentFile(id))
    }

    /// Finish encryption and permissions in a private directory on the same volume.
    /// Only files installed by this attempt may be rolled back. The final rename is
    /// the commit point, so a failure can never remove files referenced by the new state.
    func save(_ state: SavedState, adding files: [PickedMaterial]) throws {
        let transaction = MaterialTransaction(root: root)
        try transaction.locked {
            try transaction.recover()
            let directory = try transaction.begin(ids: files.map(\.attachment.id), encrypted: protector != nil)
            do {
                let staged = try LocalStateStore(root: directory, protector: protector, setFilePermissions: setFilePermissions)
                try staged.save(state)
                for file in files { try staged.storeAttachment(file.data, id: file.attachment.id) }
                if !files.isEmpty { try prepareAttachmentDirectory() }
                for file in files { try transaction.install(file.attachment.id, from: directory) }
                try publish(protector == nil ? staged.legacyState : staged.protectedState,
                            to: protector == nil ? legacyState : protectedState)
            } catch let failure {
                do { try transaction.finish(directory) }
                catch let error as AttachmentRollbackError {
                    throw AttachmentRollbackError(cause: failure, remaining: error.remaining)
                }
                throw failure
            }
            try? transaction.finish(directory)
        }
    }

    public func loadAttachment(id: UUID) throws -> Data {
        let data = try Data(contentsOf: attachmentFile(id))
        guard data.starts(with: magic) else {
            guard protector == nil else { throw StateProtectionError.invalidCiphertext }
            return data
        }
        guard let protector else { throw StateProtectionError.encryptionUnavailable }
        return try protector.open(Data(data.dropFirst(magic.count)))
    }

    /// Backups contain conversations and metadata, never official CLI credentials.
    /// On macOS they are encrypted with the device-bound Keychain key and cannot be
    /// restored on another Mac; use the password export (`exportPortable`) for that.
    public var backupDirectory: URL { root.appendingPathComponent("backups", isDirectory: true) }

    /// The shared folder members work in when a task names no other folder.
    public var workspace: URL { Self.workspace(in: root) }

    public static func workspace(in root: URL) -> URL { root.appendingPathComponent("workspace", isDirectory: true) }

    /// Creates the workspace if it is missing; a failure shows up later, when a member runs there.
    public func prepareWorkspace() {
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }
    static let maximumExternalBackupBytes = 128 * 1024 * 1024
    static let beforeRestoreTag = "-before-restore"
    private static let unverifiedTag = "-unverified"
    private static let backupPrefix = "AIROOM-backup-"

    public func backup(beforeRestore: Bool = false) throws -> URL {
        try makeBackup(beforeRestore: beforeRestore)
    }

    private func makeBackup(beforeRestore: Bool, drafts: BackupDrafts? = nil,
                            currentAlreadyPreserved: Bool = false) throws -> URL {
        let fm = FileManager.default
        let target = backupDirectory
        try fm.createDirectory(at: target, withIntermediateDirectories: true)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
        let now = Date()
        let date = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        let name = "\(Self.backupPrefix)\(date)-\(UUID().uuidString)\(beforeRestore ? Self.beforeRestoreTag : "")"
        let suffix = protector == nil ? ".json" : ".airoombackup"
        let file = target.appendingPathComponent(name + suffix)
        let source = protector == nil ? legacyState : protectedState
        if protector != nil, !fm.fileExists(atPath: source.path), fm.fileExists(atPath: legacyState.path) {
            _ = try load() // Migrate before making an encrypted backup.
        }
        let temporary = target.appendingPathComponent(".backup-\(UUID())")
        defer { try? fm.removeItem(at: temporary) }
        let copyFromDisk = !currentAlreadyPreserved && fm.fileExists(atPath: source.path)
        if copyFromDisk {
            let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw LocalBackupError.invalidBackupFile(source.lastPathComponent)
            }
            try fm.copyItem(at: source, to: temporary)
        } else {
            try protectedWrite(try encode(drafts?.state ?? SavedState()), to: temporary)
        }
        try fm.setAttributes([.posixPermissions: 0o600, .creationDate: now, .modificationDate: now], ofItemAtPath: temporary.path)
        let decoded: SavedState
        do {
            // Validate the exact bytes we will publish without re-encrypting or applying the external-file size limit.
            decoded = try decode(Data(contentsOf: temporary, options: .mappedIfSafe))
        } catch {
            guard beforeRestore else { throw LocalBackupError.unreadableCurrentState(error.localizedDescription) }
            let unverified = target.appendingPathComponent(name + Self.unverifiedTag + suffix)
            try fm.moveItem(at: temporary, to: unverified)
            throw LocalBackupError.unverifiedSafetyBackup(unverified)
        }
        if let drafts, copyFromDisk {
            try protectedWrite(try encode(drafts.merging(into: decoded)), to: temporary)
            try fm.setAttributes([.creationDate: now, .modificationDate: now], ofItemAtPath: temporary.path)
            _ = try decode(Data(contentsOf: temporary, options: .mappedIfSafe))
        }
        try fm.moveItem(at: temporary, to: file)
        return file
    }

    private func preserveCurrentState(confirmedUnverifiedCopy: URL?, drafts: BackupDrafts?) throws {
        do {
            let current = protector == nil ? legacyState : protectedState
            if let confirmedUnverifiedCopy,
               let copy = backups().first(where: {
                   $0.beforeRestore && $0.unverified
                       && $0.url.resolvingSymlinksInPath().path == confirmedUnverifiedCopy.resolvingSymlinksInPath().path
               }),
               (try? WorkspaceDirectory.equal(copy.url, current)) == true {
                // The explicit approval only covers these exact bytes of the current state.
                if let drafts { _ = try makeBackup(beforeRestore: true, drafts: drafts, currentAlreadyPreserved: true) }
            } else {
                _ = try makeBackup(beforeRestore: true, drafts: drafts)
            }
        }
        catch LocalBackupError.unverifiedSafetyBackup(let file) { throw LocalBackupError.unverifiedSafetyBackup(file) }
        catch { throw LocalBackupError.couldNotPreserveCurrentState(error.localizedDescription) }
    }

    private static func hasBackupName(_ url: URL) -> Bool {
        ["airoombackup", "json"].contains(url.pathExtension) && url.lastPathComponent.hasPrefix(backupPrefix)
    }

    /// Backups in the backup folder, newest first.
    public func backups() -> [BackupFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: backupDirectory, includingPropertiesForKeys: keys)) ?? []
        let isoDate = ISO8601DateFormatter()
        return files.compactMap { url -> BackupFile? in
            guard Self.hasBackupName(url),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            let unverified = name.hasSuffix(Self.unverifiedTag)
            let baseName = unverified ? String(name.dropLast(Self.unverifiedTag.count)) : name
            let stamp = name.dropFirst(Self.backupPrefix.count).prefix(20)
            let time = stamp.dropFirst(11).replacingOccurrences(of: "-", with: ":")
            let namedDate = isoDate.date(from: String(stamp.prefix(11)) + time)
            let fileDate = values.creationDate ?? values.contentModificationDate ?? .distantPast
            // Older copies may still carry the source file's creation time. Keep fractional seconds for new copies.
            let createdAt = namedDate.map { abs(fileDate.timeIntervalSince($0)) < 1 ? fileDate : $0 } ?? fileDate
            return BackupFile(url: url, createdAt: createdAt,
                              bytes: values.fileSize ?? 0,
                              beforeRestore: baseName.hasSuffix(Self.beforeRestoreTag), unverified: unverified)
        }
        .sorted { $0.createdAt > $1.createdAt }
    }

    /// Opens a backup without changing anything. Decrypting it is the integrity check:
    /// a damaged or altered file, or one sealed with another Mac's key, fails here.
    public func preview(_ file: URL) throws -> BackupSummary {
        BackupSummary(try decodeBackup(file))
    }

    public func restore(from file: URL, confirmedUnverifiedCopy: URL? = nil, drafts: BackupDrafts? = nil,
                        prepare: (inout SavedState) -> Void = { _ in }) throws -> SavedState {
        var restored = try decodeBackup(file)
        prepare(&restored)
        try preserveCurrentState(confirmedUnverifiedCopy: confirmedUnverifiedCopy, drafts: drafts)
        try save(restored)
        return restored
    }

    /// Only a plain file directly inside the backup folder can be deleted.
    public func deleteBackup(_ file: URL) throws {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard file.deletingLastPathComponent().standardizedFileURL.path == backupDirectory.standardizedFileURL.path,
              values.isRegularFile == true, values.isSymbolicLink != true,
              backups().contains(where: { $0.url.standardizedFileURL == file.standardizedFileURL }) else {
            throw WorkspaceError.unsafeFile(file.lastPathComponent)
        }
        try FileManager.default.removeItem(at: file)
    }

    // MARK: Password export — the way to move to another Mac.

    /// Ids of the attachments stored here (pictures, avatars, files).
    func attachmentIDs() -> [UUID] {
        let files = (try? FileManager.default.contentsOfDirectory(at: attachmentDirectory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "aesgcm" }
            .compactMap { UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }
    }

    /// The current data and every attachment, decrypted and sealed again with the password.
    public func exportPortable(password: String, rounds: UInt32 = PortableExportCodec.defaultRounds) throws -> Data {
        let transaction = MaterialTransaction(root: root)
        let export = try transaction.locked {
            try transaction.recover()
            let state = try readState()
            var attachments: [String: Data] = [:]
            for id in attachmentIDs() { attachments[id.uuidString] = try loadAttachment(id: id) }
            return PortableExport(state: state, attachments: attachments)
        }
        return try PortableExportCodec.seal(export, password: password, rounds: rounds)
    }

    /// Writes the export to a file only the owner can read.
    public func exportPortable(to file: URL, password: String,
                               rounds: UInt32 = PortableExportCodec.defaultRounds) throws {
        try exportPortable(password: password, rounds: rounds).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Opens an export without changing anything; a wrong password fails here.
    public func openPortable(_ file: URL, password: String) throws -> PortableExport {
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= PortableExportCodec.maximumBytes else { throw PortableExportError.tooLarge }
        return try PortableExportCodec.open(Data(contentsOf: file), password: password)
    }

    /// Backs up the current data first, stores the attachments under this Mac's key,
    /// then replaces the state. Attachments already here are kept. Program paths and
    /// the default work folder are not taken from the file (see clearMachineSettings).
    public func importPortable(_ export: PortableExport, confirmedUnverifiedCopy: URL? = nil, drafts: BackupDrafts? = nil,
                               prepare: (inout SavedState) -> Void = { _ in }) throws -> SavedState {
        try preserveCurrentState(confirmedUnverifiedCopy: confirmedUnverifiedCopy, drafts: drafts)
        for (name, data) in export.attachments {
            guard let id = UUID(uuidString: name) else { continue }
            try storeAttachment(data, id: id)
        }
        var state = export.state
        state.clearMachineSettings()
        prepare(&state)
        try save(state)
        return state
    }

    private func decodeBackup(_ file: URL) throws -> SavedState {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true, let size = values.fileSize else {
            throw LocalBackupError.invalidBackupFile(file.lastPathComponent)
        }
        let local = Self.hasBackupName(file)
            && file.deletingLastPathComponent().resolvingSymlinksInPath() == backupDirectory.resolvingSymlinksInPath()
        if local {
            // A locally preserved copy is subject to the same decoding and
            // authentication as the live state, including large local state files.
            return try decode(Data(contentsOf: file, options: .mappedIfSafe))
        }
        let exceeded = LocalBackupError.externalBackupTooLarge(maximumMiB: Self.maximumExternalBackupBytes / 1_048_576)
        guard size <= Self.maximumExternalBackupBytes else { throw exceeded }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: size + 1) ?? Data()
        guard data.count <= Self.maximumExternalBackupBytes else { throw exceeded }
        guard data.count == size else { throw LocalBackupError.invalidBackupFile(file.lastPathComponent) }
        return try decode(data)
    }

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
