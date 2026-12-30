import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

@MainActor
final class PortableBackupListTests: XCTestCase {
    private func export(_ bench: SettingsBench) async throws -> [String: String] {
        let file = bench.root.appendingPathComponent("transfer.airoomexport")
        let input = ["path": file.path, "password": "only-for-this-test"]
        try await bench.call("settings.export", input)
        return input
    }

    func testRepairReportsOnlyThisImportsOriginalsIncludingAfterConfirmation() async throws {
        for confirm in [false, true] {
            var state = SampleTestCase.empty()
            state.settings.language = confirm ? .english : .zhTW
            let b = try await SettingsBench(state)
            defer { b.remove() }
            let store = try XCTUnwrap(b.host.state.persistence)
            let id = UUID(), bytes = Data("imported attachment".utf8), damaged = Data("unreadable".utf8)
            try store.storeAttachment(bytes, id: id)
            let input = try await export(b)
            let selection = ["id": try XCTUnwrap(input["path"])]
            let file = "attachments/\(id).aesgcm"
            try damaged.write(to: b.root.appendingPathComponent(file))
            let older = b.root.appendingPathComponent("attachment-recovery-\(UUID())", isDirectory: true)
            let fm = FileManager.default
            try fm.createDirectory(at: older, withIntermediateDirectories: false)
            try await b.call("settings.openExport", input)
            if confirm { try b.damageSavedFile() }
            var reply = try await b.call("settings.importExport", selection) as? [String: Any]
            if confirm {
                XCTAssertNil(reply?["words"])
                let answer = try await b.restoreAnswer()
                reply = try await b.call("restoreQuestion.confirm", answer) as? [String: Any]
            }
            let words = try XCTUnwrap(reply?["words"] as? String)
            let names = try fm.contentsOfDirectory(atPath: b.root.path).filter {
                $0.hasPrefix("attachment-recovery-") && $0 != older.lastPathComponent
            }
            XCTAssertEqual(names.count, 1)
            let retained = store.root.appendingPathComponent(try XCTUnwrap(names.first), isDirectory: true)
            XCTAssertEqual(try Data(contentsOf: retained.appendingPathComponent("\(id).aesgcm")), damaged)
            XCTAssertEqual(try store.loadAttachment(id: id), bytes)
            XCTAssertTrue(words.contains(confirm ? "Data replaced" : "匯入完成"))
            XCTAssertTrue(words.contains(confirm ? "original encrypted attachments" : "原本的加密附件"))
            XCTAssertTrue(words.hasSuffix(retained.path))
            XCTAssertFalse(words.contains(older.lastPathComponent))

            // Reusing the identical attachment leaves both older directories untouched.
            try await b.call("settings.openExport", input)
            let repeatReply = try await b.call("settings.importExport", selection) as? [String: Any]
            let second = try XCTUnwrap(repeatReply?["words"] as? String)
            XCTAssertFalse(second.contains("attachment-recovery-"))
            XCTAssertEqual(try Data(contentsOf: retained.appendingPathComponent("\(id).aesgcm")), damaged)
        }
    }

    func testAnImportShowsItsSafetyCopyAndTheOwnerCanRestoreItWithoutRefreshing() async throws {
        let b = try await SettingsBench(SampleTestCase.empty())
        defer { b.remove() }
        let input = try await export(b)
        try await b.call("settings.setOwnerName", ["value": "Before import"])
        let existing = try await b.backUp("2026-12-23T12-34-56Z", number: 1)
        let before = try await b.entries("backups")
        XCTAssertEqual(before.compactMap { $0["id"] as? String }, [existing])
        try await b.call("settings.openExport", input)
        try await b.call("settings.importExport", ["id": try XCTUnwrap(input["path"])])
        XCTAssertNotEqual(b.host.archive.settings.userName, "Before import")

        let rows = try await b.entries("backups")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.filter { $0["id"] as? String == existing }.count, 1)
        let added = try XCTUnwrap(rows.first { $0["isBeforeRestore"] as? Bool == true })
        let id = try XCTUnwrap(added["id"] as? String)
        XCTAssertEqual(added["isUnverified"] as? Bool, false)
        try await b.call("settings.previewBackup", ["id": id])
        let preview = try await b.look("preview")
        let contents = try XCTUnwrap(preview?["holds"] as? [String: Any])
        XCTAssertEqual(contents["ownerName"] as? String, "Before import")
        try await b.call("settings.restoreBackup", ["id": id])
        XCTAssertEqual(b.host.archive.settings.userName, "Before import")
    }

    // A client can use the ID it already saw before the next settings update arrives.
    private func importWithListedBackup(_ b: SettingsBench) async throws -> String {
        let input = try await export(b)
        try await b.call("settings.setOwnerName", ["value": "Saved owner"])
        let id = try await b.backUp("2026-12-23T12-34-56Z", number: 1)
        let rows = try await b.entries("backups")
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, [id])
        try await b.call("settings.openExport", input)
        try await b.call("settings.importExport", ["id": try XCTUnwrap(input["path"])])
        XCTAssertNotEqual(b.host.archive.settings.userName, "Saved owner")
        return id
    }

    func testAnExistingBackupCanBePreviewedBeforeTheListRedrawsAfterImport() async throws {
        let b = try await SettingsBench(SampleTestCase.empty())
        defer { b.remove() }
        let id = try await importWithListedBackup(b)
        try await b.call("settings.previewBackup", ["id": id])
        let preview = try await b.look("preview")
        XCTAssertEqual(preview?["id"] as? String, id)
        let contents = try XCTUnwrap(preview?["holds"] as? [String: Any])
        XCTAssertEqual(contents["ownerName"] as? String, "Saved owner")
    }

    func testAnExistingBackupCanBeDeletedBeforeTheListRedrawsAfterImport() async throws {
        let b = try await SettingsBench(SampleTestCase.empty())
        defer { b.remove() }
        let id = try await importWithListedBackup(b)
        try await b.call("settings.deleteBackup", ["id": id])
        let remaining = try await b.entries("backups")
        XCTAssertEqual(remaining.count, 1)
        XCTAssertEqual(remaining.first?["isBeforeRestore"] as? Bool, true)
        XCTAssertNotEqual(remaining.first?["id"] as? String, id)
    }

    func testAnImportWaitingForConfirmationAlreadyShowsTheUnverifiedCopy() async throws {
        let b = try await SettingsBench(SampleTestCase.empty())
        defer { b.remove() }
        let input = try await export(b)
        try await b.call("settings.openExport", input)
        let before = try await b.entries("backups")
        XCTAssertTrue(before.isEmpty)
        try b.damageSavedFile()
        try await b.call("settings.importExport", ["id": try XCTUnwrap(input["path"])])
        let copy = try XCTUnwrap(b.host.unverifiedCopy)
        let rows = try await b.entries("backups")
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, [copy.lastPathComponent])
        XCTAssertEqual(rows.first?["isUnverified"] as? Bool, true)
        let answer = try await b.restoreAnswer()
        try await b.call("restoreQuestion.cancel", answer)
        XCTAssertNil(b.host.unverifiedCopy)
    }

    func testFailedRestoreRevealsACopyMadeBeforeTheFailure() async throws {
        let b = try await SettingsBench(SampleTestCase.empty())
        defer { b.remove() }
        let before = try await b.entries("backups")
        XCTAssertTrue(before.isEmpty)
        // Reproduce the two events separately without depending on an OS-specific write failure.
        let store = try XCTUnwrap(b.host.state.persistence)
        let copy = try store.backup(beforeRestore: true)
        b.reports.take(.backup(.restoreFailed(CocoaError(.fileWriteUnknown), previousLanguage: b.host.archive.settings.language)))
        let rows = try await b.entries("backups")
        XCTAssertEqual(rows.compactMap { $0["id"] as? String }, [copy.lastPathComponent])
    }

    func testOpeningClosingAndRefusingAnImportDoNotRescanBackups() async throws {
        let b = try await SettingsBench(SampleTestCase.empty())
        defer { b.remove() }
        let before = try await b.entries("backups")
        XCTAssertTrue(before.isEmpty)
        // A change outside the page makes an unnecessary rescan observable.
        let store = try XCTUnwrap(b.host.state.persistence)
        let outside = try store.backup()
        let input = try await export(b)
        let path = try XCTUnwrap(input["path"])
        let wrong = await b.refusal("settings.openExport", ["path": path, "password": "wrong-for-this-test"])
        XCTAssertEqual(wrong, "failed")
        try await b.call("settings.openExport", input)
        let stale = await b.refusal("settings.importExport", ["id": "previous.airoomexport"])
        XCTAssertEqual(stale, "noSuchExport")
        b.host.activity.roomRunning = true
        let busy = await b.refusal("settings.importExport", ["id": path])
        b.host.activity.roomRunning = false
        XCTAssertEqual(busy, "busy")
        try await b.call("settings.closeExport")
        let unchanged = try await b.entries("backups")
        XCTAssertTrue(unchanged.isEmpty)
        try await b.call("settings.refreshBackups")
        let refreshed = try await b.entries("backups")
        XCTAssertEqual(refreshed.compactMap { $0["id"] as? String }, [outside.lastPathComponent])
    }
}
