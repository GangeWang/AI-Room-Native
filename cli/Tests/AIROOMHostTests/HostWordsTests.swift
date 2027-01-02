@testable import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest
#if os(Windows)
@testable import AIROOMFiles
#endif

@MainActor
final class HostWordsTests: SampleTestCase {
    /// Everything the made-up owner typed. Any other Chinese in an English window is ours.
    private static let typed = ["柑橘", "首頁改版", "整理發版清單", "先跑測試", "都過了", "喜歡先看到結論", "喜歡短句", "做事俐落。",
                                "先弄懂，再動手", "茶歇室", "橘色還是墨綠色？", "泡茶", "老搭檔", "寫到一半", "先看數字"]

    func testFileFolderMessagesPreservePathInBothLanguagesAndSavedErrors() async throws {
        let path = "這台 Mac/this Mac/to Trash/資料 🍵%@"
        for language in [InterfaceLanguage.zhTW, .english] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            try HostBench.store(root).save(Self.studio(language))
            let workstation = try HostBench.workstation(root)
            try await wait { workstation.isLoaded }
            let words = HostWords(workstation)
            for toFolder in [true, false] {
                let error = toFolder ? WorkspaceTypeChange.fileToFolder(path) : .folderToFile(path)
                let reports: [WorkstationReport] = [
                    .desk(.applyFailed(error)), .project(.applyFailed(error)),
                    .project(.paused(detail: error.localizedDescription)), .legacyProject(.applyFailed(error))
                ]
                let messages = try reports.map { report -> String in
                    let notice = try XCTUnwrap(words.notice(report))
                    XCTAssertTrue(notice.isProblem)
                    return notice.text
                }
                for text in messages + [words.error(error)] {
                    XCTAssertTrue(text.contains(path), text)
                    if language == .english {
                        XCTAssertTrue(text.contains(toFolder ? "A folder cannot replace the file" : "A file cannot replace the folder"), text)
                        XCTAssertTrue(text.contains("Nothing was written"), text)
                        XCTAssertTrue(text.contains(toFolder ? "new folder a different name" : "new file a different name"), text)
                    } else {
                        XCTAssertTrue(text.contains(toFolder ? "檔案改成資料夾" : "資料夾改成檔案"), text)
                        XCTAssertTrue(text.contains("另取名稱"), text)
                    }
                }
            }
        }
    }

    func testRepairedAttachmentPathIsNeverRewordedAsPlatformText() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("retained-words-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("這台 Mac/this Mac/to Trash/資料 🍵+/attachment-recovery-\(UUID())")
        for language in [InterfaceLanguage.zhTW, .english] {
            try HostBench.store(root).save(Self.studio(language))
            let host = try HostBench.workstation(root)
            try await wait { host.isLoaded }
            let report = BackupReport.restored(.repairedAttachments(at: folder, confirmed: false),
                                                previousLanguage: language, paused: true)
            let notice = try XCTUnwrap(HostWords(host).notice(.backup(report)))
            XCTAssertFalse(notice.isProblem)
            XCTAssertTrue(notice.text.contains(language == .english ? "this computer" : "這台電腦"))
            XCTAssertTrue(notice.text.contains(language == .english ? "are paused" : "已暫停"))
            XCTAssertTrue(notice.text.hasSuffix("\n" + folder.path))
        }
    }

    func testTransferredAttachmentsExplainHowToRetryInBothLanguages() async throws {
        for language in [InterfaceLanguage.zhTW, .english] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("moved-words-\(UUID())", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try HostBench.store(root).save(Self.studio(language))
            let host = try HostBench.workstation(root)
            try await wait { host.isLoaded }
            let moved = MaterialTransaction.Transferred(id: UUID(), folder: root,
                directory: .init(kind: .directory, volume: 1, number: 3),
                marker: .init(kind: .regular, volume: 1, number: 4), ids: [UUID()])
            let text = HostWords(host).error(moved)
            XCTAssertTrue(text.contains(language == .english ? "complete password-protected export" : "完整密碼匯出檔"))
        }
    }

    func testBlockedLocalAttachmentNamesAreVerbatimInOwnerRecoveryInstructionsOnly() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("recover-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let paths = ["這台 Mac", "this Mac", "to Trash"].map { "\($0)/資料 🍵+/attachments/\(UUID()).aesgcm" }
        let privateText = ".material-private/airoom-repair-ready"
        let cause = NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: privateText])
        let blocked = AttachmentRollbackError(cause: cause, remaining: [privateText], blockedPaths: paths)
        let unverified = AttachmentRollbackError(cause: cause, remaining: [privateText], blockedPaths: [])
        for language in [InterfaceLanguage.zhTW, .english] {
            try HostBench.store(folder).save(Self.studio(language))
            let host = try HostBench.workstation(folder)
            try await wait { host.isLoaded }
            let words = HostWords(host)
            let english = language == .english
            let messages = [words.archiveFailure(blocked), words.error(blocked),
                            words.backup(.restoreFailed(blocked, previousLanguage: language)),
                            words.backup(.backupFailed(blocked)), words.backup(.exportFailed(blocked))]
            for text in messages {
                XCTAssertTrue(text.hasSuffix("\n" + paths.joined(separator: "\n")), text)
                XCTAssertTrue(text.contains(english ? "Move only the listed files" : "只將下列檔案移到"), text)
                XCTAssertTrue(text.contains(english ? "same drive" : "同一磁碟"), text)
                XCTAssertTrue(text.contains(english ? "Reopen AI Room" : "重新開啟 AI Room"), text)
                XCTAssertTrue(text.contains(english ? "original encrypted attachments" : "原本的加密附件"), text)
                XCTAssertTrue(text.contains(english ? "Local backups do not include attachments" : "本機備份不含附件"), text)
                XCTAssertTrue(text.contains(english ? "complete password-protected export" : "完整密碼匯出檔"), text)
                XCTAssertFalse(text.contains(privateText))
            }
            XCTAssertTrue(words.archiveFailure(blocked).contains(english ? "Saving stopped" : "已停止寫入"))
            for text in [words.archiveFailure(unverified), words.error(unverified), blocked.localizedDescription] {
                XCTAssertFalse(text.contains(privateText))
                XCTAssertFalse(text.contains("aesgcm"))
                XCTAssertFalse(text.contains(english ? "Move only the listed files" : "只將下列檔案移到"))
            }
        }
    }

    func testRedirectedAttachmentFolderExplainsWhereToMoveTheFilesInBothLanguages() async throws {
        for language in [InterfaceLanguage.zhTW, .english] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("attachment-words-\(UUID())", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }
            try HostBench.store(root).save(Self.studio(language))
            let host = try HostBench.workstation(root)
            try await wait { host.isLoaded }
            let words = HostWords(host)
            let text = words.error(AttachmentError.redirectedFolder)
            XCTAssertTrue(text.contains("attachments"))
            XCTAssertTrue(text.contains(language == .english ? "link" : "連結"))
            XCTAssertTrue(text.contains(language == .english ? "move" : "搬回"))
            XCTAssertEqual(words.desk(.failure(AttachmentError.redirectedFolder)).text, text)
        }
    }

    private static func studio(_ language: InterfaceLanguage) -> SavedState {
        var state = empty()
        state.settings.language = language
        state.members[0].persona = "做事俐落。"
        state.members[0].motto = "先弄懂，再動手"
        state.members[0].memories = [MemoryEntry(text: "喜歡短句", source: .manual)]
        state.members[0].memoryProposals = [MemoryEntry(text: "喜歡先看到結論", source: .proposed)]
        state.members[0].quirks = ["先看數字"]
        state.members[0].routine = Dictionary(uniqueKeysWithValues: RoutinePeriod.allCases.map { ($0.rawValue, "泡茶") })
        state.members[0].relations = [MemberRelation(agent: .codex, text: "老搭檔")]
        var room = TeamRoom(title: "茶歇室")
        room.lounge.questions = [LoungeQuestion(from: .claude, text: "橘色還是墨綠色？", entryID: id(1))]
        state.rooms = [room]
        var topic = Conversation(agent: .claude, title: "整理發版清單")
        topic.messages = [ChatMessage(role: .user, body: "先跑測試"), ChatMessage(role: .assistant, body: "都過了")]
        topic.draft = "寫到一半"
        var untouched = Conversation(agent: .claude, title: TopicNaming.defaultTitle)
        untouched.archived = true
        topic.messages.append(ChatMessage(role: .assistant, body: "\(ArchiveText.deskRunning.text(in: .zhTW))", delivery: .inProgress))
        topic.messages.append(ChatMessage(role: .assistant, body: "\(ArchiveText.deskFailed.text(in: .zhTW)): timeout", delivery: .failed))
        state.conversations = [topic, untouched]
        state.projects = [ProjectRecord(id: id(4), title: "首頁改版", originalFolder: "C:/export", phase: .reviewing)]
        state.projectFlows = [ProjectFlow(title: "首頁改版", folder: "C:/site", members: [.claude, .codex])]
        return state
    }

    func testAnEnglishWindowHoldsNoChineseButTheOwners() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-english-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try HostBench.store(root).save(Self.studio(.english))
        let client = HostClientDouble(), output = HostOutput { try client.take($0) }
        var host: WorkstationHost!
        let session = HostSession(output: output, version: "test") { _, outlets in
            let windows = [QuotaWindow(id: "five", label: "5 小時", usedPercent: 40, resetsAt: nil),
                           QuotaWindow(id: "week", label: "每週", usedPercent: 10, resetsAt: nil)]
            host = try HostBench.workstation(root, outlets: outlets, quotaReader: MadeUpQuotas { AccountQuota(agent: $0, windows: windows) })
            return host
        }
        func call(_ id: Int, _ name: String, _ with: [String: Any]) throws {
            _ = session.receive(try JSONSerialization.data(withJSONObject: ["id": id, "call": name, "with": with]))
        }
        try call(1, "start", ["protocol": 1, "root": root.path])
        try await wait { host.isLoaded }
        for executor in Set(host.archive.members.map(\.executor)) { host.cliAccounts.check(executor, settings: host.archive.settings) }
        try await wait { host.cliAccounts.statuses.values.allSatisfy { $0 != .checking } }
        try call(20, "quotas.refreshAll", [:])
        try await wait { host.quotas.refreshing.isEmpty }
        try call(21, "settings.backUp", [:])
        let pages = [("shell", ""), ("attention", ""), ("home", ""), ("quotas", ""), ("settings", ""), ("members", ""), ("desk", MemberID.claude.rawValue)]
        for (number, page) in pages.enumerated() { try call(number + 2, "open", ["view": page.0, "key": page.1]) }
        try await wait { pages.allSatisfy { !client.views($0.0).isEmpty } }

        var found: Set<String> = []
        func look(_ value: Any, at place: String) {
            if let text = value as? String {
                let rest = Self.typed.reduce(text) { $0.replacingOccurrences(of: $1, with: "") }
                if rest.range(of: "\\p{Han}", options: .regularExpression) != nil { found.insert("\(place): \(text)") }
            } else if let list = value as? [Any] {
                for item in list { look(item, at: place) }
            } else if let object = value as? [String: Any] {
                for (name, item) in object { look(item, at: place + "." + name) }
            }
        }
        for (view, _) in pages {
            for line in client.views(view) {
                look(line["set"] ?? [:], at: view)
                look(line["lists"] ?? [:], at: view)
            }
        }
        XCTAssertGreaterThan(client.views("desk").count + client.views("home").count, 1)
        XCTAssertEqual(found.sorted(), [])
        client.leave()
    }

    #if os(Windows)
    func testRetainedSnapshotExplainsTheReasonAndLocationWithoutAskingToRepeatTheAction() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snapshot-words-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let round = root.appendingPathComponent("快照 %s tea 🍵", isDirectory: true)
        let path = PathRules.windows.native(round.path)
        for language in [InterfaceLanguage.zhTW, .english] {
            try HostBench.store(root).save(Self.studio(language))
            let host = try HostBench.workstation(root)
            try await wait { host.isLoaded }
            let words = HostWords(host)
            let english = language == .english
            let reasons: [(RecycleFailure.Reason, String, String)] = [
                (.pathTooLong, "路徑太長", "too long"),
                (.unsafeName, "原名", "original name"),
                (.unavailable, "無法移到", "could not be moved"),
                (.accessDenied, "拒絕存取", "denied access")
            ]
            for (reason, zh, en) in reasons {
                let refusal = RecycleFailure(reason: reason, path: path)
                var result = DeskWorkspace.DiscardResult(trashedSnapshots: [], remainingSnapshots: [round])
                result.refusals[round] = refusal
                let notice = words.desk(.snapshots(after: nil, result: result))
                XCTAssertFalse(notice.isProblem)
                XCTAssertTrue(notice.text.contains(english ? en : zh), notice.text)
                XCTAssertTrue(notice.text.contains(english ? "AI Room Trash" : "AI Room 回收區"), notice.text)
                XCTAssertTrue(notice.text.contains(english ? "no longer used for undo" : "不再用於撤銷"), notice.text)
                XCTAssertEqual(notice.text.components(separatedBy: path).count, 2, notice.text)
                XCTAssertFalse(notice.text.contains(english ? "try again" : "重試"), notice.text)
                XCTAssertTrue(words.desk(.failure(refusal)).isProblem, "A refused copy is still a real failure.")
            }
        }
    }
    #endif

    func testDeskRecyclingTranslatesLabelsWithoutChangingAnyLocation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-words-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let named = root.appendingPathComponent("this Mac/to Trash/這台 Mac/移到垃圾桶", isDirectory: true)
        let moved = named.appendingPathComponent("copy"), old = named.appendingPathComponent("old")
        let kept = named.appendingPathComponent("kept")
        let result = DeskWorkspace.DiscardResult(trashedSnapshots: [old], remainingSnapshots: [kept])
        #if os(Windows)
        let desk = try WorkspaceRecyclePolicy.desk(in: named)
        let topic = UUID()
        let round = try WorkspacePaths.resolve(desk.root.appendingPathComponent("rounds"), topic, reserve: true)
        try FileManager.default.createDirectory(at: round, withIntermediateDirectories: true)
        let busy = round.appendingPathComponent("busy")
        try Data("held".utf8).write(to: busy)
        let release = try WindowsRecyclePageTests.hold(busy)
        defer { release() }
        let failure: RecycleFailure
        do { try desk.discard(topic: topic); return XCTFail("An open snapshot must stay in place") }
        catch let error as RecycleFailure { failure = error }
        XCTAssertEqual(failure.reason, .inUse)
        #else
        let failure = CocoaError(.fileWriteNoPermission)
        #endif
        for language in [InterfaceLanguage.zhTW, .english] {
            try HostBench.store(root).save(Self.studio(language))
            let host = try HostBench.workstation(root)
            try await wait { host.isLoaded }
            let words = HostWords(host)
            let partial = words.desk(.copyMovedToTrash(moved, snapshots: result, failure: failure))
            XCTAssertTrue(partial.isProblem)
            #if os(Windows)
            XCTAssertTrue(partial.text.contains(failure.path))
            XCTAssertTrue(words.desk(.failure(failure)).text.contains(failure.path))
            var refused = DeskWorkspace.DiscardResult(trashedSnapshots: [], remainingSnapshots: [round])
            refused.refusals[round] = failure
            let notice = words.desk(.snapshots(after: nil, result: refused))
            XCTAssertTrue(notice.text.contains(failure.path))
            XCTAssertTrue(notice.text.contains(language == .english ? "in use" : "正被使用"))
            XCTAssertFalse(notice.text.contains(language == .english ? "remain in place" : "舊快照保留在原處"))
            let project = try XCTUnwrap(words.notice(.project(.movingCopiesFailed(failure))))
            XCTAssertTrue(project.isProblem)
            XCTAssertTrue(project.text.contains(failure.path), project.text)
            let destination = language == .english ? "AI Room Trash" : "AI Room 回收區"
            XCTAssertTrue(project.text.contains(destination), project.text)
            let generic = try XCTUnwrap(words.notice(.project(.movingCopiesFailed(CommandWorktreeError.gitDirectoryTooLong(failure.path)))))
            XCTAssertTrue(generic.text.contains(destination), generic.text)
            XCTAssertTrue(generic.text.contains(failure.path), generic.text)
            let recovery = words.desk(.recovery(DeskRecoveryResult(outcome: .cleanupIncomplete, language: language)))
            XCTAssertTrue(recovery.text.contains(destination), recovery.text)
            #endif
            XCTAssertTrue(partial.text.components(separatedBy: "\n").contains(moved.path))
            for notice in [partial, words.desk(.snapshots(after: nil, result: result))] {
                let lines = notice.text.components(separatedBy: "\n")
                XCTAssertTrue(lines.contains(old.path))
                XCTAssertTrue(lines.contains(kept.path))
                XCTAssertTrue(lines.first?.contains(language == .english ? "AI Room Trash" : "AI Room 回收區") == true)
            }
        }
    }

    func testCommandRoomLogsKeepTheActualTrashDestinationWhenTheLanguageChanges() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("room-words-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = #"E:\this Mac\移到垃圾桶\資源回收筒\to Trash\Recycle Bin\茶🍵 %@"#
        let records: [(String, String)] = [
            ("WIP 區和房間的 git 資料已移到垃圾桶。", "The worktree and the room's git data are in the Trash."),
            ("工作樹和房間的 Git 資料已移到 AI Room 回收區。", "The worktree and the room’s Git data are in AI Room Trash."),
            ("工作樹已移到資源回收筒。請先將它還原到「\(path)」，再重試清理。",
             "The worktree is already in the Recycle Bin. Restore it to “\(path)” before retrying cleanup."),
            ("工作樹已移到 AI Room 回收區。請先到「設定」將它還原到「\(path)」，再重試清理。",
             "The worktree is in AI Room Trash. In Settings, restore it to “\(path)” before retrying cleanup.")
        ]
        for language in [InterfaceLanguage.zhTW, .english] {
            try HostBench.store(root).save(Self.studio(language))
            let host = try HostBench.workstation(root)
            try await wait { host.isLoaded }
            let words = HostWords(host)
            for (zh, en) in records {
                let current = language == .english ? en : zh
                for saved in [zh, en] {
                    let entry = CommandEntry(kind: .system, body: saved)
                    let reopened = try JSONDecoder().decode(CommandEntry.self, from: JSONEncoder().encode(entry))
                    XCTAssertEqual(words.commandLine(reopened, of: nil), current)
                    XCTAssertEqual(words.commandLine(CommandEntry(kind: .owner, body: saved), of: nil), saved)
                    let header = CommandLogText.delivered.text("topic", "1234abcd", english: false)
                    let report = CommandEntry(kind: .system, body: header + "\n" + saved)
                    let shown = CommandLogText.delivered.text("topic", "1234abcd", english: language == .english)
                    XCTAssertEqual(words.commandLine(report, of: nil), shown + "\n" + current)
                }
            }
        }
    }

    #if os(Windows)
    func testWorkingCopyLengthExplainsCharactersWithoutTranslatingTheFileName() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-length-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = #"E:\this Mac\to Trash\茶🍵"#
        for language in [InterfaceLanguage.zhTW, .english] {
            try HostBench.store(root).save(Self.studio(language))
            let host = try HostBench.workstation(root)
            try await wait { host.isLoaded }
            for count in [1, 3] {
                let text = HostWords(host).error(WindowsCopyBudget(file: name, excess: count))
                let expected = language == .english ? (count == 1 ? "1 character too long" : "3 characters too long") : "\(count) 個字元"
                XCTAssertTrue(text.contains(expected), text)
                XCTAssertTrue(text.hasSuffix(name), text)
                XCTAssertFalse(text.contains("UTF-16"), text)
            }
        }
    }
    #endif

    func testTheGitDirectoryWarningNamesThePathAndExplainsTheDeletionRisk() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-words-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = #"E:\this Mac\to Trash\茶🍵"#
        let error = CommandWorktreeError.gitDirectoryTooLong(path)
        XCTAssertEqual(error.localizedDescription, "工作路徑「\(path)」太長，Windows 上的 Git 可能誤判檔案已刪除。已停止操作，請先備份，再改用較短的路徑重試。")
        for language in [InterfaceLanguage.zhTW, .english] {
            try HostBench.store(root).save(Self.studio(language))
            let host = try HostBench.workstation(root)
            try await wait { host.isLoaded }
            let message = HostWords(host).commandFailure(error)
            XCTAssertTrue(message.contains(path))
            let commit = String(repeating: "a3", count: 20)
            let missing = HostWords(host).commandFailure(CommandDeliveryError.localCopyUnverified(commit))
            XCTAssertTrue(missing.contains(commit))
            XCTAssertTrue(missing.contains(language == .english ? "a local branch" : "本機分支"))
            XCTAssertTrue(message.contains(language == .english ? "mistake existing files for deletions" : "誤判檔案已刪除"))
            XCTAssertTrue(message.contains(language == .english ? "shorter path" : "較短的路徑"))
        }
    }

    func testEveryReportHasWordsThatDoNotNameAMac() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-words-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let failure = LocalBackupError.externalBackupTooLarge(maximumMiB: 64)
        for language in [InterfaceLanguage.zhTW, .english] {
            try HostBench.store(root).save(Self.studio(language))
            let host = try HostBench.workstation(root)
            try await wait { host.isLoaded }
            let words = HostWords(host)
            let reports: [WorkstationReport] = [
                .loadFailed(failure), .saveFailed(failure, language), .desk(.stopNotAccepted),
                .desk(.recovery(DeskRecoveryResult(outcome: .cleanupIncomplete, language: language))),
                .backup(.restored(.portable, previousLanguage: language, paused: true)), .backup(.restored(.backup, previousLanguage: language, paused: false)),
                .backup(.restoreFailed(failure, previousLanguage: language)), .member(.busy(.claude)), .room(.failure(failure)),
                .project(.movingCopiesFailed(failure)), .legacyProject(.approvalRequired), .live(.topicRequired)
            ]
            for report in reports {
                let text = try XCTUnwrap(words.notice(report)?.text, "\(report)")
                // Only the exact name of the app's own area is appropriate.
                let other = text.replacingOccurrences(of: "\\bAI Room Trash\\b", with: "", options: .regularExpression)
                XCTAssertNil(other.range(of: "Mac|Trash|垃圾桶|Recycle Bin|資源回收筒|Terminal|終端機|Keychain|\\.app\\b", options: .regularExpression), text)
            }
            for program in [Executor.claude, .codex, .antigravity] {
                for text in [words.connection(program), words.setupNote(program)] + [OfficialCLIStatus.notLoggedIn, .notConfirmed, .missingExecutable].map({ words.signIn($0, program) }) {
                    XCTAssertNil(text.range(of: "Terminal|終端機|\\.app\\b|~/\\.local", options: .regularExpression), text)
                }
            }
            XCTAssertNil(words.notice(.roomProgress(nil)))
            XCTAssertNil(words.notice(.project(nil)))
        }
    }
}
