#if os(Windows)
@testable import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Exercise the complete host command sequence on an isolated settings and
/// project session. A local backup contains project records, not work files.
@MainActor
final class WindowsProjectTrashPageTests: XCTestCase {
    private let id = ProjectStates.siteID
    private let draft = Data("unaccepted work 🍵".utf8)
    private let fm = FileManager.default

    private func copies(_ bench: ProjectBench, legacy: Bool) throws -> URL {
        let directory = legacy ? bench.data.appendingPathComponent("flows/\(id)", isDirectory: true)
                               : try WorkspacePaths.project(bench.data, id, create: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try draft.write(to: directory.appendingPathComponent("draft.txt"))
        return directory
    }

    private func ticket(_ bench: ProjectBench, for original: URL) async throws -> [String: String] {
        let reply = try await bench.call("settings.recycleList")
        let rows = try XCTUnwrap(reply as? [[String: Any]])
        let name = original.path.replacingOccurrences(of: "/", with: "\\")
        let row = try XCTUnwrap(rows.first { $0["path"] as? String == name })
        return ["id": try XCTUnwrap(row["id"] as? String)]
    }

    func testProjectRestoredFromBackupCanRetrieveItsOwnWorkAndThenBeDeletedAgain() async throws {
        for legacy in [false, true] {
            let bench = try await ProjectBench(ProjectStates.state(.discussion), key: id.uuidString)
            defer { bench.close() }
            let store = try HostBench.store(bench.data)
            let directory = try copies(bench, legacy: legacy)
            let record = bench.data.appendingPathComponent(".pending-project-\(id)")
            try await bench.call("settings.backUp")
            let backup = try XCTUnwrap(store.backups().first { !$0.beforeRestore })
            let selected = ["id": backup.url.lastPathComponent]
            try await bench.call("projects.delete", ["project": id.uuidString])
            XCTAssertFalse(fm.fileExists(atPath: directory.path))
            XCTAssertTrue(fm.fileExists(atPath: record.path))
            XCTAssertFalse(bench.host.archive.projectFlows.contains { $0.id == id })

            try await bench.call("settings.previewBackup", selected)
            try await bench.call("settings.restoreBackup", selected)
            XCTAssertTrue(bench.host.archive.projectFlows.contains { $0.id == id })
            XCTAssertFalse(fm.fileExists(atPath: directory.path))
            let before = try store.load()
            let restore = try await ticket(bench, for: directory)
            try await bench.call("settings.recycleRestore", restore)
            XCTAssertFalse(fm.fileExists(atPath: record.path))
            XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("draft.txt")), draft)
            XCTAssertEqual(try store.load().projectFlows, before.projectFlows)
            XCTAssertEqual(try store.load().rooms, before.rooms)
            XCTAssertTrue(try bench.host.projectFlow.interruptedProjects().isEmpty)

            try await bench.call("projects.delete", ["project": id.uuidString])
            XCTAssertFalse(fm.fileExists(atPath: directory.path))
            XCTAssertTrue(fm.fileExists(atPath: record.path))
            let saved = try XCTUnwrap(WorkspaceRecycleBin(root: bench.data).contents().first)
            XCTAssertEqual(try Data(contentsOf: saved.location.appendingPathComponent("draft.txt")), draft)
            XCTAssertTrue(try store.load().projectFlows.contains { $0.id == ProjectStates.menuID })
        }
    }

    func testViewingAndPreviewingAcceptanceKeepTheRestoredProjectsCopySlotFree() async throws {
        for legacy in [false, true] {
            let name = "draft.txt"
            let original = Data("original".utf8)
            let state = ProjectStates.state(.acceptance) { flow in
                flow.plan!.rounds[0].status = .awaitingAcceptance
                flow.plan!.rounds[0].changes = [FileChange(path: name, kind: .modified)]
                for index in 0..<3 { flow.plan!.tasks[index].status = .done }
            }
            let bench = try await ProjectBench(state, key: ProjectStates.menuID.uuidString) { store in
                let site = store.root.deletingLastPathComponent().appendingPathComponent("site", isDirectory: true)
                var local = state
                local.projectFlows[0].folder = site.path
                local.rooms[0].readFolder = site.path
                try store.save(local)
            }
            defer { bench.close() }
            let store = try HostBench.store(bench.data)
            let round = try XCTUnwrap(state.projectFlows[0].activeRound)
            let file = bench.site.appendingPathComponent(name)
            try original.write(to: file)
            let directory = try copies(bench, legacy: legacy)
            let work: URL
            if legacy {
                let storage = directory.appendingPathComponent("rounds", isDirectory: true)
                work = try WorkspaceStaging(storage: storage).prepare(id: round.id, source: bench.site)
            } else {
                let project = try ProjectWorkspace(root: bench.data, flowID: id)
                work = try project.roundFolder(round.id, original: bench.site.path)
            }
            try draft.write(to: work.appendingPathComponent(name))
            try await bench.call("settings.backUp")
            let backup = try XCTUnwrap(store.backups().first { !$0.beforeRestore })
            let selected = ["id": backup.url.lastPathComponent]
            let record = bench.data.appendingPathComponent(".pending-project-\(id)")
            for language in [InterfaceLanguage.zhTW, .english] {
                try await bench.call("projects.delete", ["project": id.uuidString])
                try await bench.call("settings.previewBackup", selected)
                try await bench.call("settings.restoreBackup", selected)
                try await bench.call("settings.setLanguage", ["value": language.rawValue])
                XCTAssertTrue(fm.fileExists(atPath: record.path))
                XCTAssertFalse(fm.fileExists(atPath: directory.path))
                let before = try store.load()
                try await bench.open(id.uuidString)
                XCTAssertEqual(bench.object("acceptance")["count"] as? Int, 1)
                let files = try await bench.project("changes")
                let rows = try XCTUnwrap(files as? [[String: Any]])
                XCTAssertEqual(rows.compactMap { $0["path"] as? String }, [name])
                try await bench.refused("preview", ["path": name], code: "noSuchFile")
                XCTAssertFalse(fm.fileExists(atPath: directory.path))
                XCTAssertFalse(fm.fileExists(atPath: try WorkspacePaths.project(bench.data, id).path))

                // Even an explicit decision must not start a replacement
                // round while a sealed record still owns the original copy.
                let expected = language == .english
                    ? "The project copy is still in AI Room Trash. Restore it in Settings → Data & Backup, then try again."
                    : "專案副本仍在 AI Room 回收區。請先到「設定」→「資料與備份」還原副本，再重試。"
                let acceptance = try await bench.refused("accept", ["files": files], code: "failed")
                XCTAssertEqual(acceptance, expected)
                let destination = try WorkspacePaths.project(bench.data, id)
                guard !fm.fileExists(atPath: destination.path) else {
                    return XCTFail("A blocked acceptance created a replacement project directory.")
                }
                let revision = try await bench.refused("return", ["note": "Revise this draft"], code: "failed")
                let deletion = try await bench.refused("delete", ["project": id.uuidString], code: "failed")
                XCTAssertEqual(revision, expected)
                XCTAssertEqual(deletion, expected)
                XCTAssertTrue(fm.fileExists(atPath: record.path))
                XCTAssertFalse(fm.fileExists(atPath: directory.path))
                XCTAssertFalse(fm.fileExists(atPath: try WorkspacePaths.project(bench.data, id).path))
                XCTAssertTrue(bench.runner.calls.isEmpty)

                let restore = try await ticket(bench, for: directory)
                try await bench.call("settings.recycleRestore", restore)
                XCTAssertFalse(fm.fileExists(atPath: record.path))
                let preview = try await bench.project("preview", ["path": name])
                let sides = try XCTUnwrap(preview as? [String: Any])
                XCTAssertEqual(sides["before"] as? String, String(decoding: original, as: UTF8.self))
                XCTAssertEqual(sides["after"] as? String, String(decoding: draft, as: UTF8.self))
                XCTAssertEqual(try Data(contentsOf: work.appendingPathComponent(name)), draft)
                XCTAssertEqual(try Data(contentsOf: file), original)
                XCTAssertEqual(try store.load().projectFlows, before.projectFlows)
                XCTAssertEqual(try store.load().rooms, before.rooms)
                XCTAssertTrue(try WorkspaceRecycleBin(root: bench.data).contents().isEmpty)
            }
        }
    }

    func testAnUnrelatedConflictOrPendingWriteNeverSuggestsRestoringTrash() async throws {
        let bench = try await ProjectBench(ProjectStates.state(.discussion), key: id.uuidString)
        defer { bench.close() }
        for language in [InterfaceLanguage.zhTW, .english] {
            try await bench.call("settings.setLanguage", ["value": language.rawValue])
            let words = HostWords(bench.host)
            let writes = words.project(.applyFailed(WorkspaceError.recoveryRequired("pending/undo.json")))
            let conflict = words.project(.locatingCopiesFailed(CocoaError(.fileWriteFileExists)))
            XCTAssertTrue(writes.contains("pending/undo.json"), writes)
            for message in [writes, conflict] {
                XCTAssertFalse(message.isEmpty)
                XCTAssertFalse(message.contains("AI Room Trash"), message)
                XCTAssertFalse(message.contains("AI Room 回收區"), message)
            }
        }
    }

    func testConfirmedPermanentRemovalLeavesNoInterruptedCardAfterReopeningProjects() async throws {
        for legacy in [false, true] {
            let bench = try await ProjectBench(ProjectStates.state(.discussion), key: id.uuidString)
            defer { bench.close() }
            let store = try HostBench.store(bench.data)
            let directory = try copies(bench, legacy: legacy)
            let record = bench.data.appendingPathComponent(".pending-project-\(id)")
            try await bench.call("projects.delete", ["project": id.uuidString])
            XCTAssertTrue(fm.fileExists(atPath: record.path))
            let remove = try await ticket(bench, for: directory)
            try await bench.call("settings.recycleDelete", remove)
            XCTAssertTrue(try WorkspaceRecycleBin(root: bench.data).contents().isEmpty)
            XCTAssertFalse(fm.fileExists(atPath: record.path))
            try await bench.call("projects.lookForInterrupted")
            try await bench.open(ProjectStates.menuID.uuidString)
            XCTAssertTrue(bench.list("interrupted").isEmpty)
            XCTAssertTrue(try store.projectJournal.pending(in: store.load()).isEmpty)
            XCTAssertEqual(try store.load().projectFlows.map(\.id), [ProjectStates.menuID])
            XCTAssertEqual(try store.load().rooms.compactMap(\.projectID), [ProjectStates.menuID])
        }
    }
}
#endif
