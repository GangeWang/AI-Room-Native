import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

@MainActor
final class SettingsRecycleTests: XCTestCase {
    #if os(Windows)
    private struct Row: Decodable {
        let id: UUID
        let path, location, date: String
        let canRestore: Bool
        let sizeBytes: Int64?
        let retainedNotice: String?
        let unavailableNotice: String?
        let manualNotice: String?
        var answer: [String: String] { ["id": id.uuidString.lowercased()] }
    }

    private func list(_ bench: SettingsBench) async throws -> [Row] {
        let answer = try await bench.call("settings.recycleList")
        let data = try JSONSerialization.data(withJSONObject: XCTUnwrap(answer))
        return try JSONDecoder().decode([Row].self, from: data)
    }

    private func selected(_ bench: SettingsBench, _ original: URL) async throws -> Row {
        let rows = try await list(bench)
        return try XCTUnwrap(rows.first { $0.path == original.path.replacingOccurrences(of: "/", with: "\\") })
    }

    /// A legacy location and a real receipt, both strictly inside SettingsBench.
    private func move(_ bench: SettingsBench, parent: String = "copies") throws -> URL {
        let folder = bench.root.appendingPathComponent("desk/\(parent)/\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("未套用的內容 🍵".utf8).write(to: folder.appendingPathComponent("note.txt"))
        try WorkspaceRecycleBin(root: bench.root).move(folder)
        return folder
    }

    private struct Discarded {
        let topic: UUID
        let source, stage, snapshot: URL
    }

    private func discard(_ bench: SettingsBench) throws -> Discarded {
        let engine = bench.host.desk.engine
        let source = bench.root.appendingPathComponent("A", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        engine.setTopicFolder(.claude, to: source)
        let topic = try XCTUnwrap(engine.activeTopic(for: .claude))
        XCTAssertEqual(topic.workFolder, source.standardizedFileURL.path)
        let desk = try DeskWorkspace(root: bench.root.appendingPathComponent("desk", isDirectory: true))
        try desk.beginRound(topic: topic.id, agent: .claude, original: topic.workFolder)
        let work = try desk.workingFolder(topic: topic.id, agent: .claude, original: topic.workFolder)
        try Data("未套用的內容 🍵".utf8).write(to: work.appendingPathComponent("note.txt"))
        let stage = desk.staging.stageDirectory(topic.id)
        engine.refresh(topic.id)
        engine.discardCopy(.claude)
        let saved = try WorkspaceRecycleBin(root: bench.root).contents()
        let snapshot = try XCTUnwrap(saved.first { $0.original.deletingLastPathComponent().lastPathComponent == "rounds" })
        XCTAssertEqual(saved.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
        return Discarded(topic: topic.id, source: source, stage: stage, snapshot: snapshot.original)
    }

    func testConfirmedDiscardUnlocksTheFolderButNeverRestoresAnUnboundCopy() async throws {
        for missingSource in [true, false] {
            let bench = try await SettingsBench(SampleTestCase.empty())
            defer { bench.remove() }
            let engine = bench.host.desk.engine
            let fm = FileManager.default
            let source = bench.root.appendingPathComponent("project", isDirectory: true)
            let next = bench.root.appendingPathComponent("new", isDirectory: true)
            for folder in [source, next] { try fm.createDirectory(at: folder, withIntermediateDirectories: false) }
            engine.setTopicFolder(.claude, to: source)
            let topic = try XCTUnwrap(engine.activeTopic(for: .claude))
            let desk = try DeskWorkspace(root: bench.root.appendingPathComponent("desk", isDirectory: true))
            try desk.beginRound(topic: topic.id, agent: .claude, original: topic.workFolder)
            let stage = desk.staging.stageDirectory(topic.id)
            let note = Data("never overwrite this edit".utf8)
            try note.write(to: stage.appendingPathComponent("work/only.txt"))
            engine.refresh(topic.id)
            let moved = missingSource ? source : desk.staging.baselineDirectory(topic.id)
            try fm.moveItem(at: moved, to: bench.root.appendingPathComponent("moved"))
            engine.setTopicFolder(.claude, to: next)
            XCTAssertEqual(engine.activeTopic(for: .claude)?.workFolder, topic.workFolder)
            engine.discardCopy(.claude)
            engine.setTopicFolder(.claude, to: next)
            XCTAssertEqual(engine.activeTopic(for: .claude)?.workFolder, next.path)
            for english in [false, true] {
                bench.host.state.archive.settings.language = english ? .english : .zhTW
                let rows = try await list(bench)
                XCTAssertEqual(rows.count, 2)
                let word = missingSource
                    ? (english ? "original working folder could not be verified" : "無法確認原工作資料夾")
                    : (english ? "task copy was incomplete" : "副本不完整")
                for row in rows {
                    XCTAssertFalse(row.canRestore)
                    let reason = try XCTUnwrap(row.manualNotice)
                    XCTAssertTrue(reason.contains(word))
                    XCTAssertNil(row.unavailableNotice)
                    XCTAssertNil(row.retainedNotice)
                }
            }
            let saved = try await selected(bench, stage)
            let stored = URL(fileURLWithPath: saved.location.replacingOccurrences(of: "\\", with: "/"), isDirectory: true)
            let rejected = await bench.refusal("settings.recycleRestore", saved.answer)
            XCTAssertEqual(rejected, "recycleManual")
            XCTAssertEqual(try Data(contentsOf: stored.appendingPathComponent("work/only.txt")), note)
            XCTAssertFalse(fm.fileExists(atPath: stage.path))
            XCTAssertTrue(try fm.contentsOfDirectory(atPath: next.path).isEmpty)
        }
    }

    func testRestoreReturnsTheExactCopyAndPermanentlyRemovingAnotherLeavesItAlone() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let copy = try discard(bench)
        let original = copy.stage, snapshot = copy.snapshot
        let bin = WorkspaceRecycleBin(root: bench.root)
        let live = try XCTUnwrap(bin.contents().first { $0.original.path == original.path })
        let restore = try await selected(bench, original)
        XCTAssertTrue(restore.canRestore)
        XCTAssertEqual(restore.sizeBytes, Int64("未套用的內容 🍵".utf8.count))
        XCTAssertNotEqual(restore.id, live.id)
        XCTAssertEqual(restore.location, live.location.path.replacingOccurrences(of: "/", with: "\\"))
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: restore.date))
        XCTAssertEqual(date.timeIntervalSince1970, live.date.timeIntervalSince1970, accuracy: 1)
        let restored = try await bench.call("settings.recycleRestore", restore.answer) as? [String: Any]
        XCTAssertTrue(try XCTUnwrap(restored).isEmpty)
        let remove = try await selected(bench, snapshot)
        let removed = try await bench.call("settings.recycleDelete", remove.answer) as? [String: Any]
        XCTAssertTrue(try XCTUnwrap(removed).isEmpty)
        XCTAssertTrue(try bin.contents().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: remove.location))
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.path))
        XCTAssertEqual(try Data(contentsOf: original.appendingPathComponent("work/note.txt")), Data("未套用的內容 🍵".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.source.appendingPathComponent("note.txt").path))
    }

    func testDiscardedWorkNeverFollowsTheTopicToAnotherFolderOrAReplacementAtTheSamePath() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let copy = try discard(bench)
        let engine = bench.host.desk.engine
        let other = bench.root.appendingPathComponent("B", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: false)
        let offer = try await selected(bench, copy.stage)
        engine.setTopicFolder(.claude, to: other)
        XCTAssertEqual(engine.activeTopic(for: .claude)?.id, copy.topic)
        XCTAssertEqual(engine.activeTopic(for: .claude)?.workFolder, other.standardizedFileURL.path)
        for english in [false, true] {
            bench.host.state.archive.settings.language = english ? .english : .zhTW
            let row = try await selected(bench, copy.stage)
            do {
                try await bench.call("settings.recycleRestore", row.answer)
                XCTFail("The new file must never be presented as a change for B.")
            } catch let error as HostError {
                XCTAssertEqual(error.code, "recycleDeskChanged")
                XCTAssertTrue(error.message.contains(english ? "folder" : "資料夾"), error.message)
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: offer.location))
        engine.applyChanges(.claude)
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent("note.txt").path))
        let aside = bench.root.appendingPathComponent("old-A", isDirectory: true)
        try FileManager.default.moveItem(at: copy.source, to: aside)
        engine.setTopicFolder(.claude, to: aside)
        let renamed = try await selected(bench, copy.stage)
        let moved = await bench.refusal("settings.recycleRestore", renamed.answer)
        XCTAssertEqual(moved, "recycleDeskChanged", "A renamed source retains its disk identity but not its approved path.")
        try FileManager.default.createDirectory(at: copy.source, withIntermediateDirectories: false)
        engine.setTopicFolder(.claude, to: copy.source)
        let fresh = try await selected(bench, copy.stage)
        let refused = await bench.refusal("settings.recycleRestore", fresh.answer)
        XCTAssertEqual(refused, "recycleDeskChanged")
        XCTAssertTrue(FileManager.default.fileExists(atPath: offer.location))
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.stage.path))
        XCTAssertEqual(try WorkspaceRecycleBin(root: bench.root).contents().count, 2)
    }

    func testOnlyTheOriginalStageAndRoundMayAcceptASnapshot() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let copy = try discard(bench)
        let engine = bench.host.desk.engine
        let index = try XCTUnwrap(bench.host.state.archive.conversations.firstIndex { $0.id == copy.topic })
        func denied(_ folder: URL) async throws {
            let row = try await selected(bench, folder)
            let reason = await bench.refusal("settings.recycleRestore", row.answer)
            XCTAssertEqual(reason, "recycleDeskChanged")
            XCTAssertTrue(FileManager.default.fileExists(atPath: row.location))
        }
        try await denied(copy.snapshot)
        bench.host.state.archive.conversations[index].agent = .codex
        try await denied(copy.stage)
        bench.host.state.archive.conversations[index].agent = .claude
        bench.host.state.archive.conversations[index].id = UUID()
        try await denied(copy.stage)
        bench.host.state.archive.conversations[index].id = copy.topic
        let stage = try await selected(bench, copy.stage)
        try await bench.call("settings.recycleRestore", stage.answer)
        XCTAssertEqual(engine.changes[copy.topic]?.map(\.path), ["note.txt"])
        for name in ["work", "baseline"] {
            let child = copy.stage.appendingPathComponent(name, isDirectory: true)
            let aside = bench.root.appendingPathComponent("old-" + name, isDirectory: true)
            try FileManager.default.moveItem(at: child, to: aside)
            try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
            try await denied(copy.snapshot)
            try FileManager.default.removeItem(at: child)
            try FileManager.default.moveItem(at: aside, to: child)
        }
        bench.host.state.archive.conversations[index].messages.append(ChatMessage(role: .user, body: "New round"))
        try await denied(copy.snapshot)
        bench.host.state.archive.conversations[index].messages.removeLast()
        let same = try await selected(bench, copy.snapshot)
        try await bench.call("settings.recycleRestore", same.answer)
        XCTAssertTrue(engine.undoable.contains(copy.topic))
        XCTAssertTrue(try WorkspaceRecycleBin(root: bench.root).contents().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.source.appendingPathComponent("note.txt").path))
    }

    func testPersonalUndoRequiresTheOriginalMemberHomeEvenWhenNoStageExists() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let engine = bench.host.desk.engine
        let topic = try XCTUnwrap(engine.activeTopic(for: .claude))
        XCTAssertTrue(topic.workFolder.isEmpty)
        let desk = try DeskWorkspace(root: bench.root.appendingPathComponent("desk", isDirectory: true))
        let home = try desk.personalFolder(.claude)
        let note = home.appendingPathComponent("note.txt")
        try Data([1]).write(to: note)
        try desk.beginRound(topic: topic.id, agent: .claude, original: "")
        try Data([2]).write(to: note)
        try desk.finishRound(topic: topic.id, agent: .claude, original: "")
        engine.discardCopy(.claude)
        let item = try XCTUnwrap(WorkspaceRecycleBin(root: bench.root).contents().first)
        let aside = bench.root.appendingPathComponent("old-home", isDirectory: true)
        try FileManager.default.moveItem(at: home, to: aside)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let wrong = try await selected(bench, item.original)
        let denied = await bench.refusal("settings.recycleRestore", wrong.answer)
        XCTAssertEqual(denied, "recycleDeskChanged")
        try FileManager.default.removeItem(at: home)
        try FileManager.default.moveItem(at: aside, to: home)
        let right = try await selected(bench, item.original)
        try await bench.call("settings.recycleRestore", right.answer)
        XCTAssertTrue(engine.undoable.contains(topic.id))
        XCTAssertEqual(try Data(contentsOf: note), Data([2]))
    }

    func testOrphanedDeskReceiptsCannotBeRestoredButMayBeExplicitlyCleared() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        for parent in ["copies", "rounds"] {
            let raw = try move(bench, parent: parent)
            let row = try await selected(bench, raw)
            let refused = await bench.refusal("settings.recycleRestore", row.answer)
            XCTAssertEqual(refused, "recycleDeskChanged")
            XCTAssertFalse(FileManager.default.fileExists(atPath: raw.path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: row.location))
            let cleanup = try await selected(bench, raw)
            try await bench.call("settings.recycleDelete", cleanup.answer)
            XCTAssertTrue(try WorkspaceRecycleBin(root: bench.root).contents().isEmpty)
        }
    }

    func testRoundAndTaskRestoreUseTheRecordedProjectLocations() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let owner = bench.root.appendingPathComponent("site", isDirectory: true)
        try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: false)
        try Data([1]).write(to: owner.appendingPathComponent("a"))
        let flows = bench.host.projectFlow
        let flow = try XCTUnwrap(flows.create(title: "Keep my work", folder: owner.path,
                                             members: [.claude, .codex], reviewLevel: .standard))
        let room = try XCTUnwrap(bench.host.state.archive.rooms.first { $0.projectID == flow })
        let round = UUID(), task = UUID()
        let project = try ProjectWorkspace(root: bench.root, flowID: flow)
        let work = try project.roundFolder(round, original: owner.path)
        let copy = try project.taskFolder(task, round: round)
        try Data([2]).write(to: copy.appendingPathComponent("a"))
        // Project deletion moves the whole private project, keeping the
        // independently reserved task and round folders together.
        let directory = project.rounds.storage.deletingLastPathComponent()
        XCTAssertEqual(project.tasks.storage.deletingLastPathComponent().path, directory.path)
        XCTAssertTrue(flows.delete(flow))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertTrue(try flows.interruptedProjects().isEmpty)
        let item = try await selected(bench, directory)
        try await bench.call("settings.recycleRestore", item.answer)
        XCTAssertTrue(bench.host.state.archive.projectFlows.isEmpty)
        let pending = try XCTUnwrap(flows.interruptedProjects().first)
        XCTAssertEqual(pending.copies?.path, directory.path)
        XCTAssertFalse(pending.canDismiss)
        try flows.restoreInterruptedProject(flow)
        XCTAssertEqual(bench.host.state.archive.projectFlows.first?.id, flow)
        XCTAssertEqual(bench.host.state.archive.projectFlows.first?.paused, true)
        XCTAssertTrue(bench.host.state.archive.rooms.contains(room))
        XCTAssertTrue(try flows.interruptedProjects().isEmpty)
        let reopened = try ProjectWorkspace(root: bench.root, flowID: flow)
        XCTAssertTrue(reopened.hasWholeRound(round))
        XCTAssertEqual(reopened.existingTaskFolder(task)?.path, copy.path)
        XCTAssertEqual(try Data(contentsOf: copy.appendingPathComponent("a")), Data([2]))
        for folder in [work, owner] {
            XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("a")), Data([1]))
        }
    }

    func testAValidBinTicketCannotReplaceTheSealedProjectRecoveryRecord() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let project = try ProjectWorkspace(root: bench.root, flowID: UUID())
        let directory = project.rounds.storage.deletingLastPathComponent()
        let bin = WorkspaceRecycleBin(root: bench.root)
        let held = try bin.move(directory)
        for name in ["settings.recycleRestore", "settings.recycleDelete"] {
            let item = try await selected(bench, directory)
            let refusal = await bench.refusal(name, item.answer)
            XCTAssertEqual(refusal, "recycleProjectChanged")
            XCTAssertTrue(FileManager.default.fileExists(atPath: held.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        }
        XCTAssertEqual(try bin.contents().count, 1)
    }

    func testOpeningAgainLeavesRestoredSnapshotsInPlaceAndOnlyRetriesOneBusySnapshot() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let rounds = bench.root.appendingPathComponent("desk/rounds", isDirectory: true)
        let old = rounds.appendingPathComponent("retained-\(UUID())-\(UUID())", isDirectory: true)
        let busy = rounds.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let data = Data("unaccepted".utf8)
        for folder in [old, busy] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: folder.appendingPathComponent("draft"))
        }
        try Data().write(to: busy.appendingPathComponent("retained"))
        let bin = WorkspaceRecycleBin(root: bench.root)
        bench.host.activity.roomRunning = true
        let blocked = await bench.refusal("settings.recycleList")
        XCTAssertEqual(blocked, "busy")
        XCTAssertTrue(try bin.contents().isEmpty)
        bench.host.activity.roomRunning = false
        do {
            let release = try WindowsRecyclePageTests.hold(busy.appendingPathComponent("draft"))
            defer { release() }
            for english in [false, true] {
                bench.host.state.archive.settings.language = english ? .english : .zhTW
                let row = try await selected(bench, busy)
                XCTAssertFalse(row.canRestore)
                XCTAssertEqual(row.path, row.location)
                XCTAssertEqual(row.date, "")
                XCTAssertEqual(row.sizeBytes, Int64(data.count))
                XCTAssertTrue(try XCTUnwrap(row.retainedNotice).contains(english ? "in use" : "使用"))
                let denied = await bench.refusal("settings.recycleRetry", row.answer)
                XCTAssertEqual(denied, "failed")
                let stale = await bench.refusal("settings.recycleRetry", row.answer)
                XCTAssertEqual(stale, "recycleChanged")
            }
        }
        let transferred = try await selected(bench, old)
        XCTAssertNil(transferred.retainedNotice)
        XCTAssertTrue(transferred.canRestore)
        try await bench.call("settings.recycleRestore", transferred.answer)
        for action in ["settings.recycleRestore", "settings.recycleDelete"] {
            let row = try await selected(bench, old)
            XCTAssertNotNil(row.retainedNotice)
            let denied = await bench.refusal(action, row.answer)
            XCTAssertEqual(denied, "recycleChanged")
        }
        let ready = try await selected(bench, busy)
        try await bench.call("settings.recycleRetry", ready.answer)
        XCTAssertEqual(try bin.contents().map { $0.original.path }, [busy.path])
        XCTAssertEqual(try Data(contentsOf: old.appendingPathComponent("draft")), data)
        let moved = try await selected(bench, busy)
        let repeatRetry = await bench.refusal("settings.recycleRetry", moved.answer)
        XCTAssertEqual(repeatRetry, "recycleChanged")
        XCTAssertTrue(moved.canRestore)
        XCTAssertNil(moved.retainedNotice)
    }

    func testOnlyTheLatestListingAuthorizesOneActionAndNeverAClientPath() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let original = try move(bench)
        let bin = WorkspaceRecycleBin(root: bench.root)
        let receipt = try XCTUnwrap(bin.contents().first)
        let direct = await bench.refusal("settings.recycleDelete", ["id": receipt.id.uuidString])
        XCTAssertEqual(direct, "recycleChanged")
        let first = try await selected(bench, original)
        let second = try await selected(bench, original)
        XCTAssertNotEqual(first.id, second.id)
        let stale = await bench.refusal("settings.recycleDelete", first.answer)
        XCTAssertEqual(stale, "recycleChanged")
        let consumed = await bench.refusal("settings.recycleRestore", second.answer)
        XCTAssertEqual(consumed, "recycleChanged")
        let current = try await selected(bench, original)
        for payload in [["id": original.path], ["id": current.id.uuidString, "path": receipt.id.uuidString]] {
            let refused = await bench.refusal("settings.recycleDelete", payload)
            XCTAssertEqual(refused, "badCall")
        }
        let left = try await selected(bench, original)
        try await bench.call("settings.leave")
        let abandoned = await bench.refusal("settings.recycleDelete", left.answer)
        XCTAssertEqual(abandoned, "recycleChanged")
        let closed = try await selected(bench, original)
        _ = try await bench.open()
        let inactive = await bench.refusal("settings.recycleRestore", closed.answer)
        XCTAssertEqual(inactive, "recycleChanged")
        XCTAssertEqual(try bin.contents(), [receipt])
    }

    func testAnOccupiedNameIsNeverOverwrittenAndFailureConsumesTheSelection() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let original = try discard(bench).stage
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
        let owner = original.appendingPathComponent("notes")
        try Data([9]).write(to: owner)
        for english in [false, true] {
            bench.host.state.archive.settings.language = english ? .english : .zhTW
            let row = try await selected(bench, original)
            do {
                try await bench.call("settings.recycleRestore", row.answer)
                XCTFail("An occupied name cannot be reused")
            } catch let error as HostError {
                XCTAssertEqual(error.code, "recycleOccupied")
                XCTAssertTrue(error.message.contains(english ? "original location" : "原位置"), error.message)
            }
            let replay = await bench.refusal("settings.recycleDelete", row.answer)
            XCTAssertEqual(replay, "recycleChanged")
        }
        XCTAssertEqual(try Data(contentsOf: owner), Data([9]))
        XCTAssertEqual(try WorkspaceRecycleBin(root: bench.root).contents().count, 2)
    }

    func testUnreadableEntryIsVisibleButNeverGetsAnActionTicket() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let good = try discard(bench)
        let bin = WorkspaceRecycleBin(root: bench.root)
        let bad = try move(bench)
        let damaged = try XCTUnwrap(bin.contents().first { $0.original.path == bad.path })
        let slot = damaged.location.deletingLastPathComponent()
        let receipt = slot.appendingPathComponent("receipt.json")
        try Data("not a receipt".utf8).write(to: receipt)
        for call in ["settings.recycleDelete", "settings.recycleRestore", "settings.recycleRetry"] {
            let rows = try await list(bench)
            XCTAssertEqual(rows.count, 3)
            let blocked = try XCTUnwrap(rows.first { $0.unavailableNotice != nil })
            XCTAssertEqual(blocked.location, slot.path.replacingOccurrences(of: "/", with: "\\"))
            XCTAssertFalse(blocked.canRestore)
            XCTAssertNil(blocked.retainedNotice)
            let reason = await bench.refusal(call, blocked.answer)
            XCTAssertEqual(reason, "recycleChanged")
        }
        let active = try await selected(bench, good.stage)
        try await bench.call("settings.recycleRestore", active.answer)
        XCTAssertTrue(FileManager.default.fileExists(atPath: good.stage.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: damaged.location.path))
        XCTAssertEqual(try Data(contentsOf: receipt), Data("not a receipt".utf8))
    }

    func testInProgressDeletionInvalidatesBothOldButtonsAndNeverOffersPartialRestore() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let original = try move(bench)
        let first = try await selected(bench, original)
        let bin = WorkspaceRecycleBin(root: bench.root)
        let complete = try XCTUnwrap(bin.contents().first)
        let removing = complete.location.deletingLastPathComponent().appendingPathComponent("removing", isDirectory: true)
        // The durable boundary between beginning permanent cleanup and its first removal.
        try FileManager.default.moveItem(at: complete.location, to: removing)
        let outdated = await bench.refusal("settings.recycleDelete", first.answer)
        XCTAssertEqual(outdated, "recycleChanged")
        let partial = try await selected(bench, original)
        XCTAssertFalse(partial.canRestore)
        let denied = await bench.refusal("settings.recycleRestore", partial.answer)
        XCTAssertEqual(denied, "failed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: removing.appendingPathComponent("note.txt").path))
        let retry = try await selected(bench, original)
        try await bench.call("settings.recycleDelete", retry.answer)
        XCTAssertTrue(try bin.contents().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: removing.path))
    }

    func testWorkAndMemoryOnlyModePreventReadingOrActingOnTheList() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let original = try move(bench)
        let rows = try await list(bench)
        let item = try XCTUnwrap(rows.first)
        bench.host.activity.commandRoomRunning = true
        bench.host.activity.commandRoomRunning = false
        let skipped = await bench.refusal("settings.recycleDelete", item.answer)
        XCTAssertEqual(skipped, "recycleChanged")
        for name in ["settings.recycleRestore", "settings.recycleDelete"] {
            let current = try await selected(bench, original)
            bench.host.activity.roomRunning = true
            let busy = await bench.refusal(name, current.answer)
            XCTAssertEqual(busy, "busy")
            let noList = await bench.refusal("settings.recycleList")
            XCTAssertEqual(noList, "busy")
            bench.host.activity.roomRunning = false
            let fresh = try await selected(bench, original)
            bench.host.state.storageAvailable = false
            bench.host.state.memoryOnly = true
            let refused = await bench.refusal(name, fresh.answer)
            XCTAssertEqual(refused, "notSaving")
            let noAccess = await bench.refusal("settings.recycleList")
            XCTAssertEqual(noAccess, "notSaving")
            bench.host.state.storageAvailable = true
        }
        XCTAssertEqual(try WorkspaceRecycleBin(root: bench.root).contents().count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
    }

    func testAWaitingRestoreAndItsCompletionCannotChangeTheRecycleBin() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let backup = try await bench.backUp("2026-12-24T06-19-02Z", number: 2)
        let original = try move(bench)
        try bench.damageSavedFile()
        try await bench.call("settings.previewBackup", ["id": backup])
        let row = try await selected(bench, original)
        try await bench.call("settings.restoreBackup", ["id": backup])
        XCTAssertNotNil(bench.host.unverifiedCopy)
        for name in ["settings.recycleRestore", "settings.recycleDelete"] {
            let blocked = await bench.refusal(name, row.answer)
            XCTAssertEqual(blocked, "restoreQuestion")
        }
        var observed: String?
        bench.reports.listen { [weak bench] report in
            if case .backup(.restored) = report {
                observed = bench?.immediateRefusal("settings.recycleList", [:])
            }
        }
        let answer = try await bench.restoreAnswer()
        try await bench.call("restoreQuestion.confirm", answer)
        XCTAssertEqual(observed, "restoreQuestion")
        XCTAssertNil(bench.host.unverifiedCopy)
        XCTAssertEqual(try WorkspaceRecycleBin(root: bench.root).contents().count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
    }
    #else
    func testWindowsRecycleCommandsAreNotRegisteredOnOtherPlatforms() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        for call in ["settings.recycleList", "settings.recycleRestore", "settings.recycleDelete", "settings.recycleRetry"] {
            let refused = await bench.refusal(call)
            XCTAssertEqual(refused, "unknownCall")
        }
    }
    #endif
}
