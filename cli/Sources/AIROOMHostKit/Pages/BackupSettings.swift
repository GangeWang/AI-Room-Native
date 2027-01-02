import AIROOMCore
import Foundation
#if os(Windows)
import AIROOMFiles

typealias BackupRead = WorkspaceRoot.ReadLease
#else
private final class BackupRead {
    init(_ file: URL) throws {}
}
#endif

/// A path alone can point at different data by the time the owner clicks Restore.
private struct ReviewedBackup {
    let file: URL, size: Int, digest: String

    init(_ file: URL, expectedSize: Int? = nil) throws {
        #if os(Windows)
        let source = try FileAccessPath.url(file)
        #else
        let source = file
        #endif
        // Reject a larger replacement before scanning it for a digest.
        guard let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              expectedSize == nil || size == expectedSize,
              let digest = PrivacyGuard.digest(of: source) else { throw CocoaError(.fileReadUnknown) }
        self.file = file
        self.size = size
        self.digest = digest
    }

    @MainActor func verified<T>(_ host: WorkstationHost, _ read: () throws -> T) throws -> T {
        let changed = HostError("backupChanged", HostWords(host).pick(
            "這份備份已經變更或暫時讀不到，請重新預覽。", "This backup changed or cannot be read. Preview it again."))
        guard let access = try? BackupRead(file) else { throw changed }
        return try withExtendedLifetime(access) {
            guard let current = try? ReviewedBackup(file, expectedSize: size), current.digest == digest else { throw changed }
            return try read()
        }
    }
}

/// Restores report synchronously. A manual copy can also wait for the
/// archive and returns its own report to the original caller.
@MainActor
final class BackupActions {
    /// Without words the restore waits for the owner's answer, which every page asks for.
    struct Done: Encodable { let words: String? }
    private let host: WorkstationHost
    private let reports: HostReports

    private let studio: HostStudio?
    var canRestore: Bool { host.canRestore && studio?.blocksRestore != true }

    init(host: WorkstationHost, reports: HostReports, studio: HostStudio? = nil) {
        self.studio = studio
        self.host = host
        self.reports = reports
    }

    func carryOut(_ act: () -> Void) throws -> Done {
        let heard = reports.during(act) { if case .backup(let report) = $0 { report } else { nil } }
        guard let report = heard.last else { throw HostError("notDone") }
        return try answer(report)
    }

    func copy(_ request: BackupCenter.Copy, reply: @escaping HostCommands.Reply) {
        host.desk.backups.copy(request) { [self] report in
            reply(Result { try answer(report) })
        }
    }

    private func answer(_ report: BackupReport) throws -> Done {
        if case .needsConfirmation = report { return Done(words: nil) }
        let words = HostWords(host).backup(report)
        guard !HostWords.isProblem(report) else { throw HostError("failed", words) }
        return Done(words: words)
    }

    /// What the core checks as well, but without saying which of them was in the way.
    func mustAllowRestore() throws {
        let words = HostWords(host)
        guard host.unverifiedCopy == nil else {
            throw HostError("restoreQuestion", words.pick("請先回答目前的恢復問題。", "Answer the open question about restoring first."))
        }
        try mustBeIdle()
        // A failed timer save may already have removed drafts from the pending list.
        // The live archive is the only copy of these edits until saving succeeds.
        if host.storage.canPersist {
            if host.state.lastSaveFailed, let store = host.state.persistence {
                // Retry the same write that quit would retry, but never overwrite a
                // primary file we can no longer verify on the way into recovery.
                let current = store.root.appendingPathComponent("state.aesgcm")
                if (try? store.preview(current)) != nil { _ = host.prepareToQuit() }
            }
            host.commands.flushPendingSave()
            guard !host.state.lastSaveFailed else {
                throw HostError("saveFailed", words.pick(
                    "上次儲存失敗，請先將目前的修改存好再還原。", "The last save failed. Save your changes before restoring."))
            }
        }
    }

    func mustBeIdle() throws {
        guard canRestore else {
            throw HostError("busy", HostWords(host).pick("現在不能換掉資料；等成員的工作結束或全部中止後再試。", "The data cannot be replaced now. Wait until members are done, or stop everything first."))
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
    #if os(Windows)
    private struct Answer: Decodable { let questionID: String? }
    #else
    private typealias Answer = Nothing
    #endif

    private let host: WorkstationHost
    private let actions: BackupActions
    /// Read when the owner looks and after each action, not each time something else changes.
    private var files: [BackupFile]?
    #if os(Windows)
    private enum ListStatus {
        case ready, skipped(Int), redirected, unavailable
    }
    private var listStatus = ListStatus.ready
    #endif
    private var preview: (source: ReviewedBackup?, look: Preview)?
    private var awaitingConfirmation: ReviewedBackup?

    init(host: WorkstationHost, actions: BackupActions, reports: HostReports) {
        self.host = host
        self.actions = actions
        // A portable import runs outside this page's backup commands. Even a failed
        // restore or one waiting for confirmation may already have made a copy.
        reports.listen { [weak self] report in
            switch report {
            case .backup(.restored), .backup(.needsConfirmation), .backup(.restoreFailed):
                self?.files = nil
            default: break
            }
        }
    }

    var values: [String: any Encodable & Equatable] {
        #if os(Windows)
        if files == nil { reload() }
        let notice: String?, unavailable: Bool
        switch listStatus {
        case .ready:
            (notice, unavailable) = (nil, false)
        case .skipped(let count):
            unavailable = false
            notice = HostWords(host).pick(
                "有 \(count) 份備份無法列出。請檢查檔案和權限後重新整理。",
                "Could not list \(count) \(count == 1 ? "backup" : "backups"). Check the files and permissions, then refresh.")
        case .redirected:
            unavailable = true
            notice = HostWords(host).error(LocalBackupError.redirectedBackupFolder)
        case .unavailable:
            (notice, unavailable) = (nil, true)
        }
        return ["preview": preview?.look, "backupListUnavailable": unavailable, "backupListNotice": notice]
        #else
        return ["preview": preview?.look]
        #endif
    }

    // The client can act on a displayed ID before the next settings update.
    private var currentFiles: [BackupFile] {
        if files == nil { reload() }
        return files ?? []
    }

    var entries: [ViewContent.Entry] {
        currentFiles.map {
            ViewContent.Entry(Self.id($0), Backup(id: Self.id($0), createdAt: $0.createdAt, bytes: $0.bytes,
                                                  isBeforeRestore: $0.beforeRestore, isUnverified: $0.unverified))
        }
    }

    func closePreview() { preview = nil }

    private func requireQuestion(_ answer: Answer) throws {
        guard host.unverifiedCopy != nil else { throw HostError("noQuestion") }
        #if os(Windows)
        guard let current = host.desk.backups.restoreQuestionID, answer.questionID == current else {
            throw HostError("noQuestion", HostWords(host).pick(
                "這次回覆已失效，請先核對目前的還原問題。", "This reply is no longer valid. Check the current restore question."))
        }
        #endif
    }

    func add(to commands: HostCommands, changed: @escaping @MainActor () -> Void) {
        func act(_ body: () throws -> BackupActions.Done) throws -> BackupActions.Done {
            // A restore that failed or waits for an answer has made a copy as well.
            defer { reload(); changed() }
            return try body()
        }
        commands.on("settings.refreshBackups") { [self] (_: Nothing) in reload(); changed() }
        commands.onQueued("settings.backUp") { [self, host, actions] (_: Nothing, reply) in
            try host.mustBePersistent()
            actions.copy(.backup) { [self] result in
                reload()
                changed()
                reply(result)
            }
        }
        commands.on("settings.previewBackup") { [self] (with: Which) in
            let file = try file(with.id)
            look(into: file.url, id: with.id, createdAt: file.createdAt)
            changed()
        }
        commands.on("settings.previewFile") { [self] (with: Place) in
            #if os(Windows)
            // Accept the picker's extended spelling only for an already valid
            // local path. Do not let Foundation turn relative names into one.
            let path = with.path.replacingOccurrences(of: "\\", with: "/")
            let extended = path.hasPrefix("//?/")
            let plain = extended ? String(path.dropFirst(4)) : path
            guard (!extended || plain.utf16.count >= 260), BackupRead.accepts(plain),
                  let file = try? FileAccessPath.ordinary(URL(fileURLWithPath: with.path, isDirectory: false)),
                  BackupRead.accepts(file.path), PathRules.windows.isSame(file.path, plain) else {
                closePreview()
                changed()
                throw HostError("badPath")
            }
            #else
            let file = URL(fileURLWithPath: with.path, isDirectory: false)
            #endif
            look(into: file, id: with.path, createdAt: nil)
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
            guard let preview, preview.look.id == with.id, let source = preview.source else { throw HostError("noSuchBackup") }
            try actions.mustAllowRestore()
            return try act {
                let done = try source.verified(host) {
                    try actions.carryOut { host.restore(from: .backup(source.file)) }
                }
                if host.unverifiedCopy != nil { awaitingConfirmation = source }
                closePreview()
                return done
            }
        }
        commands.onAsk("restoreQuestion.confirm") { [self, host, actions] (answer: Answer) in
            try requireQuestion(answer)
            try actions.mustBeIdle()
            defer { if host.unverifiedCopy == nil { awaitingConfirmation = nil } }
            return try act {
                if let source = awaitingConfirmation {
                    return try source.verified(host) { try actions.carryOut(host.confirmRestore) }
                }
                // A portable import holds the opened contents themselves.
                return try actions.carryOut(host.confirmRestore)
            }
        }
        commands.onAsk("restoreQuestion.cancel") { [self, host, actions] (answer: Answer) in
            try requireQuestion(answer)
            defer { if host.unverifiedCopy == nil { awaitingConfirmation = nil } }
            return try act { try actions.carryOut(host.cancelRestore) }
        }
    }

    private static func id(_ file: BackupFile) -> String { file.url.lastPathComponent }

    private func file(_ id: String) throws -> BackupFile {
        guard let file = currentFiles.first(where: { Self.id($0) == id }) else { throw HostError("noSuchBackup") }
        return file
    }

    private func reload() {
        #if os(Windows)
        do {
            let listing = try host.desk.backups.backupListing()
            files = listing.files
            listStatus = listing.skipped == 0 ? .ready : .skipped(listing.skipped)
        } catch LocalBackupError.redirectedBackupFolder {
            files = []
            listStatus = .redirected
        } catch {
            files = []
            listStatus = .unavailable
        }
        #else
        files = host.desk.backups.backupFiles()
        #endif
    }

    private func look(into file: URL, id: String, createdAt: Date?) {
        do {
            let access = try BackupRead(file)
            try withExtendedLifetime(access) {
                // Validate the file and the external size limit before taking its digest.
                let summary = try host.desk.backups.previewBackup(file).get()
                let source = try ReviewedBackup(file)
                preview = (source, Preview(id: id, name: file.lastPathComponent, createdAt: createdAt,
                                           holds: SavedDataLook(summary), problem: nil))
            }
        } catch {
            preview = (nil, Preview(id: id, name: file.lastPathComponent, createdAt: createdAt,
                                    holds: nil, problem: HostWords(host).error(error)))
        }
    }
}

extension WorkstationHost {
    func mustBePersistent() throws {
        guard storage.canPersist else {
            throw HostError("notSaving", HostWords(self).notSaving())
        }
    }
}
