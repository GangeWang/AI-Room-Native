import Foundation
import AIROOMFiles
import AIROOMCrypto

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
    @MainActor private(set) lazy var writes = ArchiveWriteQueue()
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
        if let root { self.root = try FileAccessPath.ordinary(root) }
        else {
            let base = try UserDirectories.applicationSupport()
            self.root = base.appendingPathComponent("AIROOMNative", isDirectory: true)
        }
        let storage = try FileAccessPath.url(self.root)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storage.path)
    }

    /// Whether this protector opens the saved state in a folder. Nil when there is none.
    package static func savedStateOpens(in root: URL, with protector: any StateProtector) -> Bool? {
        guard let data = try? Data(contentsOf: FileAccessPath.url(root.appendingPathComponent("state.aesgcm"))) else { return nil }
        return (try? SealedFiles(protector: protector, publish: { _, _ in }, setPermissions: { _ in }).open(data)) != nil
    }

    public func load() throws -> SavedState {
        let transaction = MaterialTransaction(root: root)
        return try transaction.locked {
            try load(under: transaction)
        }
    }

    private func load(under transaction: MaterialTransaction) throws -> SavedState {
        try transaction.recover(openingState: true)
        let state = try readState() ?? SavedState()
        ArchiveWriteRecovery(root: root, protector: files.protector).reopen()
        return state
    }

    private func hasStateFile(_ file: URL) throws -> Bool {
        #if os(Windows)
        // Only a missing file permits migration or an empty initial state.
        return try TransactionFiles().entry(at: file) != nil
        #else
        return FileManager.default.fileExists(atPath: file.path)
        #endif
    }

    private func readState() throws -> SavedState? {
        if try hasStateFile(protectedState) {
            return try files.openState(Data(contentsOf: FileAccessPath.url(protectedState)))
        }
        if try hasStateFile(legacyState) {
            let legacy = try FileAccessPath.url(legacyState)
            let value = try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: legacy))
            try writeState(value) // Never erase legacy data before verifying the encrypted write.
            _ = try files.openState(Data(contentsOf: FileAccessPath.url(protectedState)))
            try FileManager.default.removeItem(at: legacy)
            return value
        }
        return nil
    }

    /// Check the live file without migrating it or applying an external backup's size limit.
    func verifyBeforeFlush() throws {
        guard try hasStateFile(protectedState) else {
            if try hasStateFile(legacyState) { throw CocoaError(.fileReadUnknown) }
            return
        }
        let url = try FileAccessPath.url(protectedState)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadUnknown) }
        _ = try files.openState(Data(contentsOf: url, options: .mappedIfSafe))
    }

    public func save(_ state: SavedState) throws {
        try save(state, waiting: !Thread.isMainThread)
    }

    /// Background storage clients may wait in the kernel. Interactive
    /// clients explicitly opt out even on hosts without a main UI thread.
    private func writing<T>(waiting: Bool, _ body: (MaterialTransaction) throws -> T) throws -> T {
        let transaction = MaterialTransaction(root: root)
        var entered = false
        do {
            return try transaction.locked(waiting: waiting) {
                entered = true
                return try body(transaction)
            }
        } catch TransactionFiles.AccessError.busy where !entered {
            throw ArchiveWriteError.busy
        } catch ArchiveWriteError.busy where entered {
            // A nested operation or an injected writer can report contention
            // too. Never run the outer publication a second time for it.
            throw ArchiveWriteError.interrupted
        }
    }

    func save(_ state: SavedState, waiting: Bool, verifying: Bool = false) throws {
        try writing(waiting: waiting) { _ in
            if verifying { try verifyBeforeFlush() }
            try writeState(state)
        }
    }

    @MainActor func saveCandidate(_ state: SavedState, adding added: [PickedMaterial]? = nil) throws {
        try writes.requireIdle()
        if let added { try save(state, adding: added, waiting: false) }
        else { try save(state, waiting: false) }
    }

    /// Only inside the material lock or in a private, unpublished stage.
    private func writeState(_ state: SavedState) throws {
        try files.write(try files.seal(state), to: protectedState, tracking: .state)
    }

    var projectJournal: ProjectDeletionJournal {
        ProjectDeletionJournal(root: root, protector: files.protector, write: files.write)
    }

    // MARK: Attachments

    private var attachments: AttachmentVault {
        AttachmentVault(directory: root.appendingPathComponent("attachments", isDirectory: true), files: files)
    }

    public func storeAttachment(_ data: Data, id: UUID) throws {
        let transaction = MaterialTransaction(root: root)
        try transaction.locked {
            try transaction.checkAccess(to: id)
            try attachments.store(data, id: id)
        }
    }

    public func loadAttachment(id: UUID) throws -> Data {
        try readAttachment(id: id, waiting: true)
    }

    /// Rendering may retry a busy archive. Only a successful read can be
    /// cached. A missing or unpublished file must not start a polling loop.
    package enum AttachmentPreview: Equatable, Sendable {
        case busy, unavailable, ready(Data)

        package var data: Data? {
            if case .ready(let bytes) = self { return bytes }
            return nil
        }
    }

    package func previewAttachment(id: UUID) -> AttachmentPreview {
        do { return .ready(try readAttachment(id: id, waiting: false)) }
        catch TransactionFiles.AccessError.busy, TransactionFiles.AccessError.reentrant { return .busy }
        catch { return .unavailable }
    }

    private func readAttachment(id: UUID, waiting: Bool) throws -> Data {
        let transaction = MaterialTransaction(root: root)
        return try transaction.locked(waiting: waiting) {
            try transaction.checkAccess(to: id)
            return try attachments.load(id: id)
        }
    }

    /// Read only the publication receipts. No attachment or user data is
    /// included in the result, even if the state itself cannot be opened.
    func pendingAttachmentRepairs(waiting: Bool = true) throws -> AttachmentRepairs {
        let transaction = MaterialTransaction(root: root)
        return try transaction.locked(waiting: waiting) { try transaction.pendingRepairs() }
    }

    /// The existing query describes copied repairs requiring an export.
    package func hasPendingAttachmentRepair() throws -> Bool {
        try pendingAttachmentRepairs().transferred
    }

    /// Ids of the attachments stored here (pictures, avatars, files).
    func attachmentIDs() throws -> [UUID] { try attachments.ids() }

    /// Finish encryption and permissions in a private directory on the same volume.
    /// Only files installed by this attempt may be rolled back. The final rename is
    /// the commit point, so a failure can never remove files referenced by the new state.
    func save(_ state: SavedState, adding added: [PickedMaterial], waiting: Bool = !Thread.isMainThread) throws {
        try writing(waiting: waiting) { transaction in
            _ = try commit(state, additions: added.map { ($0.attachment.id, $0.data) }, under: transaction)
        }
    }

    private func commit(_ state: SavedState, additions: [(id: UUID, data: Data)],
                        reuseIdentical: Bool = false, under transaction: MaterialTransaction) throws -> URL? {
        let pending = try transaction.recover(acceptingCopy: true)
        if !pending.isEmpty {
            let supplied = Set(additions.map(\.id))
            for copy in pending where reuseIdentical ? !copy.ids.isSubset(of: supplied) : !copy.ids.isDisjoint(with: supplied) {
                throw copy
            }
        }
        if additions.isEmpty {
            try writeState(state)
            return nil
        }
        let plan = try reuseIdentical ? attachments.planImport(additions) : AttachmentVault.ImportPlan(additions: additions)
        let added = plan.additions
        let directory = try transaction.begin(ids: added.map(\.id), encrypted: true,
                                              replacing: plan.repairs.mapValues { $0.entry })
        var retained: URL?
        do {
            let staged = try LocalStateStore(root: directory, protector: files.protector, exportCrypto: exportCrypto,
                                             publish: files.publish, setFilePermissions: files.setPermissions)
            try staged.writeState(state)
            for file in added { try staged.attachments.store(file.data, id: file.id) }
            if !added.isEmpty { try attachments.prepareDirectory() }
            if !plan.repairs.isEmpty {
                retained = try transaction.retainedDirectory(for: directory)
                try transaction.retainOriginals(in: directory) { id, bytes in
                    PlatformSHA256().hash(bytes) == plan.repairs[id]?.digest
                }
            }
            for file in added { try transaction.install(file.id, from: directory) }
            if reuseIdentical { try transaction.stageReimport(pending, in: directory) }
            try files.publish(staged.protectedState, protectedState)
        } catch let failure {
            do { try transaction.finish(directory) }
            catch let error as AttachmentRollbackError {
                throw AttachmentRollbackError(cause: failure, remaining: error.remaining, blockedPaths: error.blockedPaths)
            }
            throw failure
        }
        try? transaction.finish(directory)
        return retained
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

    private var localBackups: StateBackups { backupShelf() }

    private func backupShelf(under transaction: MaterialTransaction? = nil) -> StateBackups {
        StateBackups(directory: backupDirectory, state: protectedState, files: files) { [self] in
            guard try !hasStateFile(protectedState), try hasStateFile(legacyState) else { return }
            // Manual draft copies already hold the non-recursive material lock.
            if let transaction { _ = try load(under: transaction) }
            else { _ = try load() }
        }
    }

    public func backup(beforeRestore: Bool = false) throws -> URL {
        try backup(drafts: nil, beforeRestore: beforeRestore, waiting: !Thread.isMainThread)
    }

    /// A manual copy must not introduce a missing or withheld attachment.
    func backup(drafts: BackupDrafts?, beforeRestore: Bool = false, waiting: Bool = !Thread.isMainThread) throws -> URL {
        try writing(waiting: waiting) { transaction in
            let shelf = backupShelf(under: transaction)
            guard let drafts else { return try shelf.make(beforeRestore: beforeRestore) }
            return try shelf.make(beforeRestore: beforeRestore, drafts: drafts) { [self] added in
                for id in added {
                    try transaction.checkAccess(to: id)
                    _ = try attachments.load(id: id)
                }
            }
        }
    }

    /// Backups in the backup folder, newest first.
    public func backups() -> [BackupFile] { (try? listedBackups()) ?? [] }
    func listedBackups() throws -> [BackupFile] { try backupListing().files }
    func backupListing() throws -> BackupListing { try localBackups.listed() }

    /// Opens a backup without changing anything.
    public func preview(_ file: URL) throws -> BackupSummary { BackupSummary(try localBackups.open(file)) }

    public func restore(from file: URL, confirmedUnverifiedCopy: URL? = nil, drafts: BackupDrafts? = nil,
                        prepare: (inout SavedState) -> Void = { _ in }) throws -> SavedState {
        var restored = try localBackups.open(file)
        prepare(&restored)
        let transaction = MaterialTransaction(root: root)
        try transaction.locked {
            // The verified backup contains only the account. Keep all copied
            // receipts in place, including the quarantine on their attachments.
            try backupShelf(under: transaction).preserveCurrent(confirmedUnverifiedCopy: confirmedUnverifiedCopy, drafts: drafts)
            try transaction.recover(openingState: true)
            try writeState(restored)
        }
        return restored
    }

    /// Only a plain file directly inside the backup folder can be deleted.
    public func deleteBackup(_ file: URL) throws { try localBackups.delete(file) }

    // MARK: Password export — the way to move to another Mac.

    /// The current data and every attachment, decrypted and sealed again with the password.
    public func exportPortable(password: String, rounds: UInt32 = PortableExportCodec.defaultRounds) throws -> Data {
        try exportPortable(password: password, rounds: rounds, drafts: nil)
    }

    private func exportPortable(password: String, rounds: UInt32, drafts: BackupDrafts?,
                                waiting: Bool = !Thread.isMainThread) throws -> Data {
        guard let exportCrypto else { throw PortableExportError.cryptoUnavailable }
        let export = try writing(waiting: waiting) { transaction in
            try transaction.recover()
            let disk = try readState()
            let state = drafts?.merging(into: disk) ?? disk ?? SavedState()
            var materials: [String: Data] = [:]
            // Enumeration cannot reveal a missing new attachment. A pre-existing
            // missing file must not block rescue of other data after a failed save.
            for id in try Set(attachmentIDs()).union(drafts?.addedAttachmentIDs(since: disk) ?? []) {
                materials[id.uuidString] = try attachments.load(id: id)
            }
            return PortableExport(state: state, attachments: materials)
        }
        return try PortableExportCodec.seal(export, password: password, rounds: rounds, using: exportCrypto)
    }

    /// Writes the export to a file only the owner can read.
    public func exportPortable(to file: URL, password: String,
                               rounds: UInt32 = PortableExportCodec.defaultRounds) throws {
        try exportPortable(to: file, password: password, rounds: rounds, drafts: nil)
    }

    func exportPortable(to file: URL, password: String, rounds: UInt32 = PortableExportCodec.defaultRounds,
                        drafts: BackupDrafts?, waiting: Bool = !Thread.isMainThread) throws {
        let output = try FileAccessPath.url(file)
        try exportPortable(password: password, rounds: rounds, drafts: drafts, waiting: waiting).write(to: output, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
    }

    /// Opens an export without changing anything; a wrong password fails here.
    public func openPortable(_ file: URL, password: String) throws -> PortableExport {
        guard let exportCrypto else { throw PortableExportError.cryptoUnavailable }
        let input = try FileAccessPath.url(file)
        guard let size = try input.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= PortableExportCodec.maximumBytes else { throw PortableExportError.tooLarge }
        return try PortableExportCodec.open(Data(contentsOf: input), password: password, using: exportCrypto)
    }

    /// Backs up the current data first, stores the attachments under this Mac's key,
    /// then replaces the state. Attachments already here are kept. Program paths and
    /// the default work folder are not taken from the file (see clearMachineSettings).
    public func importPortable(_ export: PortableExport, confirmedUnverifiedCopy: URL? = nil, drafts: BackupDrafts? = nil,
                               prepare: (inout SavedState) -> Void = { _ in }) throws -> SavedState {
        try importPortableWithReceipt(export, confirmedUnverifiedCopy: confirmedUnverifiedCopy, drafts: drafts,
                                      prepare: prepare).state
    }

    func importPortableWithReceipt(_ export: PortableExport, confirmedUnverifiedCopy: URL? = nil, drafts: BackupDrafts? = nil,
                                   prepare: (inout SavedState) -> Void = { _ in }) throws -> (state: SavedState, retained: URL?) {
        var ids = Set<UUID>()
        let incoming = try export.attachments.map { name, data in
            guard let id = UUID(uuidString: name), ids.insert(id).inserted else {
                throw PortableExportError.wrongPasswordOrDamaged
            }
            return (id: id, data: data)
        }
        var state = export.state
        state.clearMachineSettings()
        // User preparation must run outside the non-recursive transaction.
        prepare(&state)
        let transaction = MaterialTransaction(root: root)
        return try transaction.locked {
            // Preserve exactly the state this import can replace. A concurrent
            // repair may have published a newer state while we were waiting.
            try backupShelf(under: transaction).preserveCurrent(confirmedUnverifiedCopy: confirmedUnverifiedCopy, drafts: drafts)
            if incoming.isEmpty {
                if let copy = try transaction.recover(openingState: true).first { throw copy }
                try writeState(state)
                return (state, nil)
            }
            let retained = try commit(state, additions: incoming, reuseIdentical: true, under: transaction)
            return (state, retained)
        }
    }
}

// Keep presentation templates out of the standalone material transaction.
extension MaterialTransaction.Transferred: LocalizedError {
    var errorDescription: String? { FailureNote.transferredAttachments.text() }
}

extension AttachmentRollbackError: LocalizedError {
    // Keep saved messages and general warnings free of owner-only paths.
    package var errorDescription: String? { FailureNote.unpublishedAttachment.text() }
}

extension MaterialTransaction.Unpublished: LocalizedError {
    var errorDescription: String? { FailureNote.unpublishedAttachment.text() }
}
