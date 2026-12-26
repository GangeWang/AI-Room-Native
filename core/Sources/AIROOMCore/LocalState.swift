import Foundation
import AIROOMFiles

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
        // Missing in older archives. A malformed project must fail the read so the host
        // protects the file instead of saving an empty project list over every project.
        projectFlows = try container.decodeIfPresent([ProjectFlow].self, forKey: .projectFlows) ?? []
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

/// The one folder a workstation saves in: the encrypted state, its attachments, backups and
/// portable exports. It owns the order in which they change; each part's files are its own type's.
public final class LocalStateStore {
    public let root: URL
    private let files: SealedFiles
    private let exportCrypto: (any PortableExportCryptography)?
    private var protectedState: URL { root.appendingPathComponent("state.aesgcm") }
    private var legacyState: URL { root.appendingPathComponent("state.json") }

    /// Hosts must supply device protection. Without a password cipher the store
    /// can use local backups, but cannot read or write portable exports.
    public convenience init(root: URL? = nil, protector: (any StateProtector)?,
                            exportCrypto: (any PortableExportCryptography)?) throws {
        try self.init(root: root, protector: protector, exportCrypto: exportCrypto) { file in
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    init(root: URL?, protector: (any StateProtector)?, exportCrypto: (any PortableExportCryptography)? = nil,
         publish: @escaping @Sendable (URL, URL) throws -> Void = { try FilePublication.publish($0, to: $1) },
         setFilePermissions: @escaping @Sendable (URL) throws -> Void) throws {
        guard let protector else { throw StateProtectionError.encryptionUnavailable }
        files = SealedFiles(protector: protector, publish: publish, setPermissions: setFilePermissions)
        self.exportCrypto = exportCrypto
        if let root { self.root = root }
        else {
            let base = try UserDirectories.applicationSupport()
            self.root = base.appendingPathComponent("AIROOMNative", isDirectory: true)
        }
        try FileManager.default.createDirectory(at: self.root, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: self.root.path)
    }

    /// Whether this protector opens the saved state in a folder. Nil when there is none.
    package static func savedStateOpens(in root: URL, with protector: any StateProtector) -> Bool? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("state.aesgcm")) else { return nil }
        return (try? SealedFiles(protector: protector, publish: { _, _ in }, setPermissions: { _ in }).open(data)) != nil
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
            return try files.openState(Data(contentsOf: protectedState))
        }
        if fm.fileExists(atPath: legacyState.path) {
            let value = try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: legacyState))
            try save(value) // Never erase legacy data before verifying the encrypted write.
            _ = try files.openState(Data(contentsOf: protectedState))
            try fm.removeItem(at: legacyState)
            return value
        }
        return SavedState()
    }

    public func save(_ state: SavedState) throws {
        try files.write(try files.seal(state), to: protectedState)
    }

    var projectJournal: ProjectDeletionJournal {
        ProjectDeletionJournal(root: root, protector: files.protector, write: files.write)
    }

    // MARK: Attachments

    private var attachments: AttachmentVault {
        AttachmentVault(directory: root.appendingPathComponent("attachments", isDirectory: true), files: files)
    }

    public func storeAttachment(_ data: Data, id: UUID) throws { try attachments.store(data, id: id) }
    public func loadAttachment(id: UUID) throws -> Data { try attachments.load(id: id) }
    /// Ids of the attachments stored here (pictures, avatars, files).
    func attachmentIDs() -> [UUID] { attachments.ids() }

    /// Finish encryption and permissions in a private directory on the same volume.
    /// Only files installed by this attempt may be rolled back. The final rename is
    /// the commit point, so a failure can never remove files referenced by the new state.
    func save(_ state: SavedState, adding added: [PickedMaterial]) throws {
        let transaction = MaterialTransaction(root: root)
        try transaction.locked {
            try transaction.recover()
            let directory = try transaction.begin(ids: added.map(\.attachment.id), encrypted: true)
            do {
                let staged = try LocalStateStore(root: directory, protector: files.protector, exportCrypto: exportCrypto,
                                                 publish: files.publish, setFilePermissions: files.setPermissions)
                try staged.save(state)
                for file in added { try staged.storeAttachment(file.data, id: file.attachment.id) }
                if !added.isEmpty { try attachments.prepareDirectory() }
                for file in added { try transaction.install(file.attachment.id, from: directory) }
                try files.publish(staged.protectedState, protectedState)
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

    /// The shared folder members work in when a task names no other folder.
    public var workspace: URL { Self.workspace(in: root) }

    public static func workspace(in root: URL) -> URL { root.appendingPathComponent("workspace", isDirectory: true) }

    /// Creates the workspace if it is missing; a failure shows up later, when a member runs there.
    public func prepareWorkspace() {
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
    }

    // MARK: Local backups

    static var maximumExternalBackupBytes: Int { StateBackups.maximumExternalBytes }
    public var backupDirectory: URL { root.appendingPathComponent("backups", isDirectory: true) }

    private var localBackups: StateBackups {
        StateBackups(directory: backupDirectory, state: protectedState, files: files) { [self] in
            let fm = FileManager.default
            if !fm.fileExists(atPath: protectedState.path), fm.fileExists(atPath: legacyState.path) { _ = try load() }
        }
    }

    public func backup(beforeRestore: Bool = false) throws -> URL { try localBackups.make(beforeRestore: beforeRestore) }

    /// Backups in the backup folder, newest first.
    public func backups() -> [BackupFile] { localBackups.list() }

    /// Opens a backup without changing anything.
    public func preview(_ file: URL) throws -> BackupSummary { BackupSummary(try localBackups.open(file)) }

    public func restore(from file: URL, confirmedUnverifiedCopy: URL? = nil, drafts: BackupDrafts? = nil,
                        prepare: (inout SavedState) -> Void = { _ in }) throws -> SavedState {
        let shelf = localBackups
        var restored = try shelf.open(file)
        prepare(&restored)
        try shelf.preserveCurrent(confirmedUnverifiedCopy: confirmedUnverifiedCopy, drafts: drafts)
        try save(restored)
        return restored
    }

    /// Only a plain file directly inside the backup folder can be deleted.
    public func deleteBackup(_ file: URL) throws { try localBackups.delete(file) }

    // MARK: Password export — the way to move to another Mac.

    /// The current data and every attachment, decrypted and sealed again with the password.
    public func exportPortable(password: String, rounds: UInt32 = PortableExportCodec.defaultRounds) throws -> Data {
        guard let exportCrypto else { throw PortableExportError.cryptoUnavailable }
        let transaction = MaterialTransaction(root: root)
        let export = try transaction.locked {
            try transaction.recover()
            let state = try readState()
            var materials: [String: Data] = [:]
            for id in attachmentIDs() { materials[id.uuidString] = try loadAttachment(id: id) }
            return PortableExport(state: state, attachments: materials)
        }
        return try PortableExportCodec.seal(export, password: password, rounds: rounds, using: exportCrypto)
    }

    /// Writes the export to a file only the owner can read.
    public func exportPortable(to file: URL, password: String,
                               rounds: UInt32 = PortableExportCodec.defaultRounds) throws {
        try exportPortable(password: password, rounds: rounds).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Opens an export without changing anything; a wrong password fails here.
    public func openPortable(_ file: URL, password: String) throws -> PortableExport {
        guard let exportCrypto else { throw PortableExportError.cryptoUnavailable }
        let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= PortableExportCodec.maximumBytes else { throw PortableExportError.tooLarge }
        return try PortableExportCodec.open(Data(contentsOf: file), password: password, using: exportCrypto)
    }

    /// Backs up the current data first, stores the attachments under this Mac's key,
    /// then replaces the state. Attachments already here are kept. Program paths and
    /// the default work folder are not taken from the file (see clearMachineSettings).
    public func importPortable(_ export: PortableExport, confirmedUnverifiedCopy: URL? = nil, drafts: BackupDrafts? = nil,
                               prepare: (inout SavedState) -> Void = { _ in }) throws -> SavedState {
        try localBackups.preserveCurrent(confirmedUnverifiedCopy: confirmedUnverifiedCopy, drafts: drafts)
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
}
