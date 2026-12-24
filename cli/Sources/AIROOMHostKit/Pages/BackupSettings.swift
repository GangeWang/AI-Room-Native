import AIROOMCore
import Foundation

/// Everything that goes through the core's backups. It answers with a report, at once; when it
/// stays silent it did nothing, and that must not look like success.
@MainActor
final class BackupActions {
    /// Without words the restore waits for the owner's answer, which every page asks for.
    struct Done: Encodable { let words: String? }
    private let host: WorkstationHost
    private var heard: BackupReport?

    init(host: WorkstationHost, reports: HostReports) {
        self.host = host
        reports.listen { [weak self] in if case .backup(let report) = $0 { self?.heard = report } }
    }

    func carryOut(_ act: () -> Void) throws -> Done {
        heard = nil
        defer { heard = nil }
        act()
        guard let report = heard else { throw HostError("notDone") }
        let words = HostWords(host).backup(report)
        switch report {
        case .backupFailed, .deleteFailed, .exportFailed, .exportUnavailable, .restoreFailed: throw HostError("failed", words)
        case .needsConfirmation: return Done(words: nil)
        case .backedUp, .deleted, .exported, .restored, .cancelled: return Done(words: words)
        }
    }

    /// What the core checks as well, but without saying which of them was in the way.
    func mustAllowRestore() throws {
        let words = HostWords(host)
        guard host.unverifiedCopy == nil else {
            throw HostError("restoreQuestion", words.either("請先回答目前的恢復問題。", "Answer the open question about restoring first."))
        }
        try mustBeIdle()
    }

    func mustBeIdle() throws {
        guard host.canRestore else {
            throw HostError("busy", HostWords(host).either("現在不能換掉資料；等成員的工作結束或全部中止後再試。", "The data cannot be replaced now. Wait until members are done, or stop everything first."))
        }
    }
}

/// What some saved data holds, to look at before it replaces the current data.
struct SavedDataLook: Encodable, Equatable {
    let deskTopics: Int, deskMessages: Int, loungeTopics: Int, loungeMessages: Int
    let memberNames: [String], memories: Int, roundtables: Int, projects: Int, schedules: Int, ownerName: String

    init(_ summary: BackupSummary) {
        deskTopics = summary.deskTopics
        deskMessages = summary.deskMessages
        loungeTopics = summary.loungeTopics
        loungeMessages = summary.loungeMessages
        memberNames = summary.memberNames
        memories = summary.memories
        roundtables = summary.roundtables
        projects = summary.projects
        schedules = summary.schedules
        ownerName = summary.ownerName
    }
}

/// 資料與備份: the backups on this computer, looking into one, and putting it back.
@MainActor
final class BackupSettings {
    struct Backup: Encodable, Equatable { let id: String, createdAt: Date, bytes: Int, isBeforeRestore: Bool, isUnverified: Bool }
    struct Preview: Encodable, Equatable {
        /// The backup in the list, or the path of a file from elsewhere.
        let id: String, name: String, createdAt: Date?
        /// One of the two: what it holds, or why it cannot be read.
        let holds: SavedDataLook?, problem: String?
    }
    private struct Which: Decodable { let id: String }
    private struct Place: Decodable { let path: String }

    private let host: WorkstationHost
    private let actions: BackupActions
    /// Read when the owner looks and after each action, not each time something else changes.
    private var files: [BackupFile]?
    private var preview: (file: URL, look: Preview)?

    init(host: WorkstationHost, actions: BackupActions) {
        self.host = host
        self.actions = actions
    }

    var values: [String: any Encodable & Equatable] { ["preview": preview?.look] }

    var entries: [ViewContent.Entry] {
        if files == nil { reload() }
        return (files ?? []).map {
            ViewContent.Entry(Self.id($0), Backup(id: Self.id($0), createdAt: $0.createdAt, bytes: $0.bytes,
                                                  isBeforeRestore: $0.beforeRestore, isUnverified: $0.unverified))
        }
    }

    func closePreview() { preview = nil }

    func add(to commands: HostCommands, changed: @escaping @MainActor () -> Void) {
        func act(_ body: () throws -> BackupActions.Done) throws -> BackupActions.Done {
            // A restore that failed or waits for an answer has made a copy as well.
            defer { reload(); changed() }
            return try body()
        }
        commands.on("settings.refreshBackups") { [self] (_: Nothing) in reload(); changed() }
        commands.onAsk("settings.backUp") { [host, actions] (_: Nothing) in
            try host.mustBePersistent()
            return try act { try actions.carryOut(host.backup) }
        }
        commands.on("settings.previewBackup") { [self] (with: Which) in
            let file = try file(with.id)
            look(into: file.url, id: with.id, createdAt: file.createdAt)
            changed()
        }
        commands.on("settings.previewFile") { [self] (with: Place) in
            look(into: URL(fileURLWithPath: with.path), id: with.path, createdAt: nil)
            changed()
        }
        commands.onAsk("settings.deleteBackup") { [self, host, actions] (with: Which) in
            let file = try file(with.id)
            try host.mustBePersistent()
            return try act {
                let done = try actions.carryOut { host.desk.backups.deleteBackup(file.url) }
                if preview?.look.id == with.id { closePreview() }
                return done
            }
        }
        // Only what the owner is looking at: the question before this named exactly that one.
        commands.onAsk("settings.restoreBackup") { [self, host, actions] (with: Which) in
            guard let preview, preview.look.id == with.id, preview.look.holds != nil else { throw HostError("noSuchBackup") }
            try actions.mustAllowRestore()
            return try act {
                let done = try actions.carryOut { host.restore(from: .backup(preview.file)) }
                closePreview()
                return done
            }
        }
        commands.onAsk("restoreQuestion.confirm") { [host, actions] (_: Nothing) in
            guard host.unverifiedCopy != nil else { throw HostError("noQuestion") }
            try actions.mustBeIdle()
            return try act { try actions.carryOut(host.confirmRestore) }
        }
        commands.onAsk("restoreQuestion.cancel") { [host, actions] (_: Nothing) in
            guard host.unverifiedCopy != nil else { throw HostError("noQuestion") }
            return try act { try actions.carryOut(host.cancelRestore) }
        }
    }

    private static func id(_ file: BackupFile) -> String { file.url.lastPathComponent }

    private func file(_ id: String) throws -> BackupFile {
        guard let file = files?.first(where: { Self.id($0) == id }) else { throw HostError("noSuchBackup") }
        return file
    }

    private func reload() { files = host.desk.backups.backupFiles() }

    private func look(into file: URL, id: String, createdAt: Date?) {
        let result = host.desk.backups.previewBackup(file)
        let holds: SavedDataLook?, problem: String?
        switch result {
        case .success(let summary): (holds, problem) = (SavedDataLook(summary), nil)
        case .failure(let error): (holds, problem) = (nil, HostWords(host).error(error))
        }
        preview = (file, Preview(id: id, name: file.lastPathComponent, createdAt: createdAt, holds: holds, problem: problem))
    }
}

extension WorkstationHost {
    func mustBePersistent() throws {
        guard storage.canPersist else {
            throw HostError("notSaving", HostWords(self).either("目前沒有存檔，不能這樣做。", "Nothing is being saved now, so this cannot be done."))
        }
    }
}
