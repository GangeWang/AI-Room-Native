@testable import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import AIROOMWording
import Foundation
import XCTest

@MainActor
final class SettingsPageTests: XCTestCase {
    private var benches: [SettingsBench] = []

    override func tearDown() async throws { benches.forEach { $0.remove() } }

    private func bench(_ state: SavedState? = nil,
                       probe: @escaping OfficialCLIAccountChecks.Probe = { _, _ in .authenticated }) async throws -> SettingsBench {
        let bench = try await SettingsBench(state ?? SampleTestCase.empty(), probe: probe)
        benches.append(bench)
        return bench
    }

    /// Two members at work for a while.
    private static func busy() -> SavedState {
        var state = SampleTestCase.empty()
        state.members[1].userTitle = "老闆"
        state.members[0].memories = [MemoryEntry(text: "喜歡先看到結論", source: .manual), MemoryEntry(text: "慣用繁體中文", source: .manual)]
        state.conversations = [
            Conversation(agent: .claude, title: "整理首頁", messages: [ChatMessage(role: .user, body: "首頁太擠了"), ChatMessage(role: .assistant, body: "我先把卡片分成兩區。")]),
            Conversation(agent: .codex, title: "修匯出", messages: [ChatMessage(role: .user, body: "匯出檔打不開")])
        ]
        state.conversations[0].workFolder = "D:/work/homepage"
        return state
    }

    // MARK: Above the tabs

    func testOwnerNameAndLanguageAreSavedAndAnsweredAsKept() async throws {
        let bench = try await bench(Self.busy())
        var addresses = try await bench.entries("addresses")
        XCTAssertEqual(addresses.map { $0["address"] as? String }, ["柑橘", "老闆"])
        let kept = try await bench.call("settings.setOwnerName", ["value": String(repeating: "橘", count: 50)]) as? String
        XCTAssertEqual(kept, String(repeating: "橘", count: 40), "the client shows what was kept")
        try await bench.call("settings.setOwnerName", ["value": ""])
        addresses = try await bench.entries("addresses")
        XCTAssertEqual(addresses.map { $0["address"] as? String }, ["使用者", "老闆"])
        try await bench.call("settings.setLanguage", ["value": "en"])
        let language = try await bench.value("language") as? String
        XCTAssertEqual(language, "en")
        let refusal = await bench.refusal("settings.setLanguage", ["value": "tlh"])
        XCTAssertEqual(refusal, "noSuchLanguage")
    }

    // MARK: 連接與版本

    func testEachProgramShowsItsStateAndTheUnsupportedOnesKeepTheirPath() async throws {
        var state = Self.busy()
        state.settings.zcodePath = "C:/Tools/ZCode/ZCode.exe"
        let bench = try await bench(state) { program, _ in
            switch program { case .claude: .authenticated; case .codex: .notLoggedIn; default: .missingExecutable }
        }
        var programs = try await bench.entries("programs")
        XCTAssertEqual(programs.map { $0["name"] as? String }, Executor.allCases.map(\.rawValue))
        XCTAssertNil(programs[0]["status"] as? String, "not looked at yet")
        for program in Executor.allCases { bench.host.cliAccounts.check(program, settings: bench.host.archive.settings) }
        try await bench.wait { bench.host.cliAccounts.statuses.values.allSatisfy { $0 != .checking } }
        programs = try await bench.entries("programs")
        XCTAssertEqual(programs[0]["status"] as? String, "authenticated")
        XCTAssertEqual(programs[1]["status"] as? String, "notLoggedIn")
        XCTAssertFalse((programs[1]["statusWords"] as? String ?? "").isEmpty)
        XCTAssertEqual(programs.map { $0["opensDesktopApp"] as? Bool }, [true, true, false, false, false])
        try await bench.record("settings-connections", tab: "connections")
        #if os(Windows)
        XCTAssertEqual(programs.map { $0["isSupported"] as? Bool }, [true, true, false, true, false])
        XCTAssertNil(programs[4]["status"] as? String, "not said to be missing")
        XCTAssertEqual(programs[4]["path"] as? String, "C:/Tools/ZCode/ZCode.exe")
        for call in ["settings.checkProgram", "settings.loginScript", "settings.desktopLink"] {
            let refusal = await bench.refusal(call, ["program": "ZCode"])
            XCTAssertEqual(refusal, "unsupported", call)
        }
        let refusal = await bench.refusal("settings.setProgramPath", ["program": "ZCode", "path": ""])
        XCTAssertEqual(refusal, "unsupported")
        XCTAssertEqual(bench.host.archive.settings.zcodePath, "C:/Tools/ZCode/ZCode.exe")
        #endif
    }

    func testAProgramIsCheckedWithItsPathAndNotTwiceAtOnce() async throws {
        let gate = DispatchSemaphore(value: 0)
        let bench = try await bench { _, settings in gate.wait(); return settings.claudePath.isEmpty ? .missingExecutable : .authenticated }
        let kept = try await bench.call("settings.setProgramPath", ["program": "Claude Code", "path": "D:/claude.exe"]) as? String
        XCTAssertEqual(kept, "D:/claude.exe")
        try await bench.call("settings.checkProgram", ["program": "Claude Code"])
        let programs = try await bench.entries("programs")
        XCTAssertEqual(programs[0]["status"] as? String, "checking")
        var refusal = await bench.refusal("settings.checkProgram", ["program": "Claude Code"])
        XCTAssertEqual(refusal, "alreadyChecking")
        gate.signal()
        try await bench.wait { bench.host.cliAccounts.statuses[.claude] == .authenticated }
        for call in ["settings.checkProgram", "settings.loginScript", "settings.desktopLink"] {
            refusal = await bench.refusal(call, ["program": "Clippy"])
            XCTAssertEqual(refusal, "noSuchProgram", call)
        }
    }

    func testTheLoginScriptIsWrittenButNotStarted() async throws {
        let bench = try await bench()
        let program = bench.root.appendingPathComponent("claude.exe")
        #if os(Windows)
        // Windows looks inside: any real program will do, since it is never started.
        let system = try XCTUnwrap(ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "SYSTEMROOT" }?.value)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: system + "/System32/where.exe"), to: program)
        #else
        FileManager.default.createFile(atPath: program.path, contents: Data("#!/bin/sh".utf8), attributes: [.posixPermissions: 0o700])
        #endif
        try await bench.call("settings.setProgramPath", ["program": "Claude Code", "path": program.path])
        let answer = try await bench.call("settings.loginScript", ["program": "Claude Code"]) as? String
        let script = try XCTUnwrap(answer)
        XCTAssertFalse(script.contains("\\"), "paths use / on the wire")
        XCTAssertTrue(script.contains("/login/"), script)
        XCTAssertTrue(try String(contentsOf: URL(fileURLWithPath: script), encoding: .utf8).contains("auth login"))
        try await bench.call("settings.setProgramPath", ["program": "Claude Code", "path": bench.root.path + "/gone.exe"])
        let refusal = await bench.refusal("settings.loginScript", ["program": "Claude Code"])
        XCTAssertEqual(refusal, "failed")
    }

    func testDesktopLinksCarryOnlyTheFolder() async throws {
        let bench = try await bench()
        let claude = try await bench.call("settings.desktopLink", ["program": "Claude Code"]) as? String
        XCTAssertEqual(claude, "claude://code/new")
        try await bench.call("settings.setWorkspace", ["value": bench.root.path + "/nowhere"])
        for program in ["Codex", "Antigravity"] {
            let refusal = await bench.refusal("settings.desktopLink", ["program": program])
            XCTAssertEqual(refusal, "failed", program)
        }
    }

    // MARK: 資料與備份

    func testBackupsAreMadeListedLookedIntoAndDeleted() async throws {
        let bench = try await bench(Self.busy())
        var backups = try await bench.entries("backups")
        XCTAssertTrue(backups.isEmpty)
        try await bench.record("settings-storage-empty", tab: "storage")
        try await bench.backUp("2026-12-23T01-30-00Z", number: 1, tags: "-before-restore")
        let newest = try await bench.backUp("2026-12-24T06-19-02Z", number: 2)
        backups = try await bench.entries("backups")
        XCTAssertEqual(backups.map { $0["isBeforeRestore"] as? Bool }, [false, true], "newest first")
        XCTAssertEqual(backups[0]["createdAt"] as? Double, 1_798_093_142_000)
        try await bench.call("settings.previewBackup", ["id": newest])
        let preview = try await bench.look("preview")
        let holds = try XCTUnwrap(preview?["holds"] as? [String: Any])
        XCTAssertEqual(holds["deskTopics"] as? Int, 2)
        XCTAssertEqual(holds["deskMessages"] as? Int, 3)
        XCTAssertEqual(holds["memories"] as? Int, 2)
        XCTAssertEqual(holds["ownerName"] as? String, "柑橘")
        try await bench.record("settings-storage-preview", tab: "storage")
        var refusal = await bench.refusal("settings.deleteBackup", ["id": "../state.aesgcm"])
        XCTAssertEqual(refusal, "noSuchBackup")
        try await bench.call("settings.deleteBackup", ["id": newest])
        backups = try await bench.entries("backups")
        XCTAssertEqual(backups.count, 1)
        let closed = try await bench.look("preview")
        XCTAssertNil(closed, "what was deleted is no longer shown")
        refusal = await bench.refusal("settings.previewBackup", ["id": newest])
        XCTAssertEqual(refusal, "noSuchBackup")
    }

    func testReplacingAPreviewedBackupIsRefusedAtRestoreAndAgainAtConfirmation() async throws {
        for waits in [false, true] {
            let bench = try await bench(Self.busy())
            let name = try await bench.backUp("2026-12-24T06-19-02Z", number: 1)
            let file = bench.root.appendingPathComponent("backups").appendingPathComponent(name)
            // Use two valid files with the same visible summary and different message bodies.
            bench.host.state.archive.conversations[0].messages[0].body = "首頁太大了"
            try bench.host.state.saveArchive()
            let other = try await bench.backUp("2026-12-24T06-19-03Z", number: 2)
            let otherFile = file.deletingLastPathComponent().appendingPathComponent(other)
            try await bench.call("settings.setOwnerName", ["value": "Current"])
            try await bench.call("settings.previewBackup", ["id": name])
            if waits {
                try bench.damageSavedFile()
                try await bench.call("settings.restoreBackup", ["id": name])
                XCTAssertNotNil(bench.host.unverifiedCopy)
                try await bench.call("settings.leave")
            }
            let state = bench.root.appendingPathComponent("state.aesgcm")
            let original = try Data(contentsOf: state)
            try Data(contentsOf: otherFile).write(to: file)
            var parameters = ["id": name]
            if waits { parameters = try await bench.restoreAnswer() }
            let error = await bench.refusal(waits ? "restoreQuestion.confirm" : "settings.restoreBackup", parameters)
            XCTAssertEqual(error, "backupChanged")
            XCTAssertEqual(try Data(contentsOf: state), original)
            XCTAssertEqual(bench.host.archive.settings.userName, "Current")
            if waits {
                XCTAssertNotNil(bench.host.unverifiedCopy)
                try await bench.call("restoreQuestion.cancel", parameters)
                XCTAssertEqual(bench.host.storage, .memoryOnly)
            }
        }
    }

    func testAFailedSaveCannotLoseItsOnlyInMemoryCopyDuringRestoreOrImport() async throws {
        let bench = try await bench(Self.busy())
        let backup = try await bench.backUp("2026-12-24T06-19-02Z", number: 1)
        let export = bench.root.appendingPathComponent("sample.airoomexport").path
        let params = ["path": export, "password": "synthetic-only-42"]
        try await bench.call("settings.export", params)
        try await bench.call("settings.openExport", params)
        try await bench.call("settings.previewBackup", ["id": backup])
        // Block replacing the main file for exactly one save, then release it.
        let files = FileManager.default
        let state = bench.root.appendingPathComponent("state.aesgcm")
        let original = bench.root.appendingPathComponent("original")
        try files.moveItem(at: state, to: original)
        try files.createDirectory(at: state, withIntermediateDirectories: false)
        bench.host.setDraft("草稿測試-7849", for: .claude)
        bench.host.draftChanged(.claude)
        XCTAssertEqual(bench.host.prepareToQuit(), .saveFailed)
        try files.removeItem(at: state)
        let invalid = Data("temporarily-unreadable".utf8)
        try invalid.write(to: state)
        for (call, id) in [("settings.restoreBackup", backup), ("settings.importExport", export)] {
            let error = await bench.refusal(call, ["id": id])
            XCTAssertEqual(error, "saveFailed")
            XCTAssertEqual(bench.host.draft(for: .claude), "草稿測試-7849")
            XCTAssertEqual(try Data(contentsOf: state), invalid)
        }
        try files.removeItem(at: state)
        try files.moveItem(at: original, to: state)
        // A readable primary can be saved again. The restore must include the
        // earlier failed edit in the safety copy with no intervening keystroke.
        try await bench.call("settings.restoreBackup", ["id": backup])
        let safety = try XCTUnwrap(bench.host.desk.backups.backupFiles().first { $0.beforeRestore })
        try await bench.call("settings.previewBackup", ["id": safety.url.lastPathComponent])
        try await bench.call("settings.restoreBackup", ["id": safety.url.lastPathComponent])
        XCTAssertEqual(bench.host.draft(for: .claude), "草稿測試-7849")
    }

    func testAFileThatIsNoBackupSaysSoAndCannotBeRestored() async throws {
        let bench = try await bench()
        let file = bench.root.appendingPathComponent("holiday.jpg")
        try Data("picture".utf8).write(to: file)
        try await bench.call("settings.previewFile", ["path": file.path])
        let preview = try await bench.look("preview")
        XCTAssertNil(preview?["holds"] as? [String: Any])
        XCTAssertFalse((preview?["problem"] as? String ?? "").isEmpty)
        try await bench.record("settings-storage-unreadable", tab: "storage")
        let refusal = await bench.refusal("settings.restoreBackup", ["id": file.path])
        XCTAssertEqual(refusal, "noSuchBackup")
        try await bench.call("settings.leave")
        let closed = try await bench.look("preview")
        XCTAssertNil(closed)
    }

    func testARestoreReplacesTheDataAndIsRefusedWhileMembersWork() async throws {
        let bench = try await bench(Self.busy())
        let backup = try await bench.backUp("2026-12-24T06-19-02Z", number: 2)
        try await bench.call("settings.setOwnerName", ["value": "後來的名字"])
        var refusal = await bench.refusal("settings.restoreBackup", ["id": backup])
        XCTAssertEqual(refusal, "noSuchBackup", "only what the owner is looking at")
        try await bench.call("settings.previewBackup", ["id": backup])
        bench.host.activity.roomRunning = true
        let canRestore = try await bench.value("canRestore") as? Bool
        XCTAssertEqual(canRestore, false)
        refusal = await bench.refusal("settings.restoreBackup", ["id": backup])
        XCTAssertEqual(refusal, "busy")
        XCTAssertEqual(bench.host.archive.settings.userName, "後來的名字")
        bench.host.activity.roomRunning = false
        let done = try await bench.call("settings.restoreBackup", ["id": backup]) as? [String: Any]
        XCTAssertNotNil(done?["words"] as? String)
        XCTAssertEqual(bench.host.archive.settings.userName, "柑橘")
        let backups = try await bench.entries("backups")
        XCTAssertEqual(backups.first?["isBeforeRestore"] as? Bool, true, "the data it replaced was kept")
    }

    func testAnUnverifiedCopyIsAskedAboutEverywhereAndCanBeConfirmed() async throws {
        let bench = try await bench(Self.busy())
        let backup = try await bench.backUp("2026-12-24T06-19-02Z", number: 2)
        for call in ["restoreQuestion.confirm", "restoreQuestion.cancel"] {
            let refusal = await bench.refusal(call)
            XCTAssertEqual(refusal, "noQuestion")
        }
        try bench.damageSavedFile()
        try await bench.call("settings.previewBackup", ["id": backup])
        let done = try await bench.call("settings.restoreBackup", ["id": backup]) as? [String: Any]
        XCTAssertNil(done?["words"] as? String, "nothing has been replaced yet")
        let copy = try await bench.value("copy", of: "restoreQuestion") as? String
        XCTAssertEqual(copy, bench.host.unverifiedCopy?.path)
        XCTAssertNotNil(copy)
        try await bench.record("settings-restore-question", tab: "storage")
        for (call, with) in [("settings.setOwnerName", ["value": "x"]), ("settings.backUp", [:]), ("settings.setDailyCheck", ["value": false])] as [(String, [String: Any])] {
            let refusal = await bench.refusal(call, with)
            XCTAssertNotNil(refusal, "\(call) while the question is open")
        }
        let answer = try await bench.restoreAnswer()
        bench.host.activity.roomRunning = true
        let refusal = await bench.refusal("restoreQuestion.confirm", answer)
        XCTAssertEqual(refusal, "busy", "the question stays")
        bench.host.activity.roomRunning = false
        try await bench.call("restoreQuestion.confirm", answer)
        XCTAssertNil(bench.host.unverifiedCopy)
        XCTAssertEqual(bench.host.storage, .saved)
        XCTAssertEqual(bench.host.archive.conversations.count, 2)
    }

    func testCancellingTheQuestionStopsSaving() async throws {
        let bench = try await bench(Self.busy())
        let backup = try await bench.backUp("2026-12-24T06-19-02Z", number: 2)
        try bench.damageSavedFile()
        try await bench.call("settings.previewBackup", ["id": backup])
        try await bench.call("settings.restoreBackup", ["id": backup])
        let answer = try await bench.restoreAnswer()
        let done = try await bench.call("restoreQuestion.cancel", answer) as? [String: Any]
        XCTAssertNotNil(done?["words"] as? String)
        XCTAssertEqual(bench.host.storage, .memoryOnly)
        for (call, with) in [("settings.backUp", [:]), ("settings.deleteBackup", ["id": backup])] as [(String, [String: Any])] {
            let refusal = await bench.refusal(call, with)
            XCTAssertEqual(refusal, "notSaving", call)
        }
    }

    func testAnExportOpensOnlyWithItsPasswordWhichIsNeverShown() async throws {
        let bench = try await bench(Self.busy())
        let file = bench.root.appendingPathComponent("AIROOM-2026-12-25.airoomexport").path, password = "orange-blossom-9"
        var refusal = await bench.refusal("settings.export", ["path": file, "password": "short"])
        XCTAssertEqual(refusal, "failed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        let done = try await bench.call("settings.export", ["path": file, "password": password]) as? [String: Any]
        XCTAssertNotNil(done?["words"] as? String)
        refusal = await bench.refusal("settings.openExport", ["path": file, "password": "wrong-password"])
        XCTAssertEqual(refusal, "failed")
        try await bench.call("settings.setOwnerName", ["value": "後來的名字"])
        try await bench.call("settings.openExport", ["path": file, "password": password])
        let look = try await bench.look("import")
        XCTAssertEqual(look?["name"] as? String, "AIROOM-2026-12-25.airoomexport")
        XCTAssertEqual(look?["folders"] as? [String], ["D:/work/homepage"])
        try await bench.record("settings-import-preview", tab: "storage")
        refusal = await bench.refusal("settings.importExport", ["id": "another.airoomexport"])
        XCTAssertEqual(refusal, "noSuchExport")
        bench.host.activity.roomRunning = true
        refusal = await bench.refusal("settings.importExport", ["id": file])
        XCTAssertEqual(refusal, "busy")
        bench.host.activity.roomRunning = false
        try await bench.call("settings.importExport", ["id": file])
        XCTAssertEqual(bench.host.archive.settings.userName, "柑橘")
        let closed = try await bench.look("import")
        XCTAssertNil(closed)
        try await bench.call("settings.openExport", ["path": file, "password": password])
        try await bench.call("settings.closeExport")
        let again = try await bench.look("import")
        XCTAssertNil(again)
        XCTAssertFalse(bench.sent.contains(password))
    }

    func testWithheldFilesAreListedAndOnlySomeCanBeReleased() async throws {
        let bench = try await bench()
        let folder = bench.root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("print('hi')".utf8).write(to: folder.appendingPathComponent("main.py"))
        try Data("KEY=1".utf8).write(to: folder.appendingPathComponent(".env"))
        try Data("let password = \"hunter2hunter2\"\n".utf8).write(to: folder.appendingPathComponent("notes.swift"))
        func survey(_ folder: String) async throws -> [[String: Any]] {
            try await bench.call("withheld.survey", ["folder": folder]) as? [[String: Any]] ?? []
        }
        var files = try await survey(folder.path)
        guard files.count == 2 else { return XCTFail("\(files)") }
        XCTAssertEqual(files.map { $0["path"] as? String }, [".env", "notes.swift"])
        XCTAssertEqual(files.map { $0["isReleasable"] as? Bool }, [false, true])
        var release: [String: Any] = ["folder": folder.path, "path": "notes.swift", "reason": files[1]["reason"]!, "digest": files[1]["digest"]!, "released": true]
        try await bench.call("withheld.release", release)
        files = try await survey(folder.path)
        XCTAssertEqual(files[1]["isReleased"] as? Bool, true)
        release["reason"] = "sensitivePath"
        let refusal = await bench.refusal("withheld.release", release)
        XCTAssertEqual(refusal, "notReleasable")
        let nowhere = try await survey(folder.path + "/half-typed")
        XCTAssertTrue(nowhere.isEmpty)
    }

    // MARK: 工作台

    func testANewVersionIsShownUntilSkippedOrDismissed() async throws {
        let bench = try await bench(Self.busy())
        try await bench.record("settings-workbench", tab: "workbench")
        for call in ["update.skip", "update.dismiss"] {
            let refusal = await bench.refusal(call)
            XCTAssertEqual(refusal, "noRelease", call)
        }
        let github = "https://github.com/\(UpdateCheck.repository)/releases"
        bench.release = UpdateCheck.parse(try JSONSerialization.data(withJSONObject: ["tag_name": "windows-v9.9.9", "html_url": github + "/tag/windows-v9.9.9"]), kind: .windows)
        try await bench.call("update.check")
        let refusal = await bench.refusal("update.check")
        XCTAssertEqual(refusal, "alreadyChecking")
        try await bench.settle()
        let release = try await bench.look("release")
        XCTAssertEqual(release?["version"] as? String, "9.9.9")
        XCTAssertEqual(release?["current"] as? String, "0.7.0")
        let banner = try await bench.value("release", of: "update")
        XCTAssertNotNil(banner as? [String: Any])
        try await bench.record("settings-workbench-update", tab: "workbench", with: "update")
        try await bench.call("update.skip")
        let skipped = try await bench.look("release")
        XCTAssertNil(skipped)
        bench.release = nil
        try await bench.call("update.check")
        try await bench.settle()
        let words = try await bench.value("updateWords") as? String
        XCTAssertTrue(words?.contains("GitHub") == true, "says that it could not be reached")
    }

    /// The page tells a limit, an answer without a release and a missing connection apart,
    /// and the check at the opening says nothing about any of them.
    func testAFailedVersionCheckSaysWhy() async throws {
        let bench = try await bench()
        let until = Date(timeIntervalSince1970: 1_798_700_000)
        for error in [UpdateCheckError.limited(until: until), UpdateCheckError.unusable, URLError(.notConnectedToInternet)] as [any Error] {
            bench.failure = error
            bench.reports.outlets.beforeOpening(.now)
            try await bench.settle()
        }
        XCTAssertEqual(bench.fetches, 3)
        let quiet = try await bench.value("updateWords") as? String
        XCTAssertNil(quiet)
        for language in InterfaceLanguage.allCases {
            try await bench.call("settings.setLanguage", ["value": language.rawValue])
            for (error, phase) in [(UpdateCheckError.limited(until: until), .limited(until: until)), (UpdateCheckError.limited(until: nil), .limited(until: nil)),
                                   (UpdateCheckError.unusable, .unusable), (URLError(.timedOut), .unreachable)]
                as [(any Error, UpdateReminders.Status.Phase)] {
                bench.failure = error
                try await bench.call("update.check")
                try await bench.settle()
                let words = try await bench.value("updateWords") as? String
                XCTAssertEqual(words, UpdateReminders.Status(phase: phase, language: language).text)
            }
        }
    }

    func testTheDailyCheckFollowsItsSwitchAndComesBeforeTheOpening() async throws {
        let bench = try await bench()
        try await bench.call("settings.setDailyCheck", ["value": false])
        bench.reports.outlets.beforeOpening(.now)
        XCTAssertFalse(bench.isCheckingUpdates)
        try await bench.call("settings.setDailyCheck", ["value": true])
        bench.reports.outlets.beforeOpening(.now)
        XCTAssertTrue(bench.isCheckingUpdates)
        try await bench.settle()
        XCTAssertEqual(bench.fetches, 1)
    }
}

/// The same page behind a whole connection: the core's reports have to reach it.
@MainActor
final class SettingsSessionTests: XCTestCase {
    func testAnActionIsAnsweredWithWhatTheCoreReported() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-settings-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let client = HostClientDouble(), output = HostOutput { try client.take($0) }
        var host: WorkstationHost!
        let session = HostSession(output: output, version: "0.7.0") { _, outlets in
            host = try HostBench.workstation(root, outlets: outlets)
            return host
        }
        func call(_ id: Int, _ name: String, _ with: [String: Any]) async throws -> [String: Any] {
            _ = session.receive(try JSONSerialization.data(withJSONObject: ["id": id, "call": name, "with": with]))
            let deadline = ContinuousClock.now + .seconds(8)
            while client.answer(id) == nil {
                guard ContinuousClock.now < deadline else { XCTFail("no answer to \(name)"); throw CancellationError() }
                try await Task.sleep(for: .milliseconds(2))
            }
            return client.answer(id)!
        }
        _ = try await call(1, "start", ["protocol": 1, "root": root.path])
        while !host.isLoaded { try await Task.sleep(for: .milliseconds(2)) }
        let made = try await call(2, "settings.backUp", [:])
        XCTAssertNotNil((made["ok"] as? [String: Any])?["words"] as? String, "\(made)")
        // This workstation has no cipher for exports.
        let refused = try await call(3, "settings.export", ["path": root.path + "/x.airoomexport", "password": "long enough"])
        XCTAssertEqual((refused["error"] as? [String: Any])?["code"] as? String, "failed")
        client.leave()
    }
}

extension SettingsBench {
    var isCheckingUpdates: Bool { page.isCheckingUpdates }
    func settle() async throws { try await wait { !self.isCheckingUpdates } }
}
