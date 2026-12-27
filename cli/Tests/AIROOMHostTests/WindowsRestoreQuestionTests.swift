#if os(Windows)
import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

@MainActor
final class WindowsRestoreQuestionTests: XCTestCase {
    private let confirm = "restoreQuestion.confirm"
    private let cancel = "restoreQuestion.cancel"

    private func ask(_ b: SettingsBench) async throws {
        let file = try await b.backUp("2026-12-24T06-19-02Z", number: 3)
        try await b.call("settings.setOwnerName", ["value": "Current"])
        try b.damageSavedFile()
        try await b.call("settings.previewBackup", ["id": file])
        try await b.call("settings.restoreBackup", ["id": file])
        XCTAssertNotNil(b.host.unverifiedCopy)
    }

    private func displayed(_ b: SettingsBench) async throws -> String {
        let settings = try await b.value("questionID") as? String
        let window = try await b.value("questionID", of: "restoreQuestion") as? String
        let id = try XCTUnwrap(window)
        XCTAssertEqual(settings, id)
        XCTAssertNotNil(UUID(uuidString: id))
        XCTAssertFalse(try XCTUnwrap(b.host.unverifiedCopy).path.contains(id), "Do not derive the ID from a path.")
        return id
    }

    private func assertCleared(_ b: SettingsBench) async throws {
        XCTAssertNil(b.host.unverifiedCopy)
        for page in ["settings", "restoreQuestion"] {
            let fields = try await b.open(page)["set"] as? [String: Any]
            XCTAssertNil(try XCTUnwrap(fields)["questionID"], "An absent question has no identifier.")
        }
    }

    func testMissingWrongOrMistypedAnswersNeverConsumeTheQuestion() async throws {
        for command in [confirm, cancel] {
            let b = try await SettingsBench(SampleTestCase.empty())
            defer { b.remove() }
            try await assertCleared(b)
            try await ask(b)
            let copy = try XCTUnwrap(b.host.unverifiedCopy)
            let input = b.root.appendingPathComponent("state.aesgcm")
            let before = try Data(contentsOf: input)
            let invalid: [[String: Any]] = [[:], ["questionID": ""], ["questionID": NSNull()],
                                             ["questionID": copy.path], ["questionID": UUID().uuidString]]
            for fields in invalid {
                let code = await b.refusal(command, fields)
                XCTAssertEqual(code, "noQuestion", command)
                XCTAssertEqual(b.host.unverifiedCopy, copy)
                XCTAssertEqual(try Data(contentsOf: input), before)
                XCTAssertEqual(b.host.archive.settings.userName, "Current")
            }
            let malformed = await b.refusal(command, ["questionID": 7])
            XCTAssertEqual(malformed, "badCall")
            let id = try await displayed(b)
            try await b.call(command, ["questionID": id])
            try await assertCleared(b)
            let duplicate = await b.refusal(command, ["questionID": id])
            XCTAssertEqual(duplicate, "noQuestion")
        }
    }

    func testConfirmingChangedCurrentBytesCreatesAnotherQuestionAndRejectsBothStaleAnswers() async throws {
        let b = try await SettingsBench(SampleTestCase.empty())
        defer { b.remove() }
        try await ask(b)
        let first = try await displayed(b)
        let firstCopy = try XCTUnwrap(b.host.unverifiedCopy)
        let input = b.root.appendingPathComponent("state.aesgcm")
        let changed = Data("different damaged bytes".utf8)
        try changed.write(to: input)
        try await b.call(confirm, ["questionID": first])
        let secondCopy = try XCTUnwrap(b.host.unverifiedCopy)
        XCTAssertNotEqual(firstCopy, secondCopy)
        XCTAssertEqual(try Data(contentsOf: secondCopy), changed)
        let second = try await displayed(b)
        XCTAssertNotEqual(first, second)
        try await b.call("settings.leave")
        for command in [cancel, confirm] {
            let code = await b.refusal(command, ["questionID": first])
            XCTAssertEqual(code, "noQuestion")
            XCTAssertEqual(b.host.unverifiedCopy, secondCopy)
            XCTAssertEqual(try Data(contentsOf: input), changed)
            let current = try await displayed(b)
            XCTAssertEqual(current, second)
        }
        try await b.call(confirm, ["questionID": second])
        XCTAssertEqual(b.host.storage, .saved)
        XCTAssertNotEqual(b.host.archive.settings.userName, "Current")
        try await assertCleared(b)
    }

    func testStaleBackupReplyCannotCancelOrConfirmANewPortableImport() async throws {
        let b = try await SettingsBench(SampleTestCase.empty())
        defer { b.remove() }
        let file = b.root.appendingPathComponent("fixture.airoomexport").path
        let fixture = ["path": file, "password": "synthetic-only-42"]
        try await b.call("settings.export", fixture)
        try await ask(b)
        let previous = try await displayed(b)
        try await b.call(cancel, ["questionID": previous])
        try await assertCleared(b)
        try await b.call("settings.openExport", fixture)
        try await b.call("settings.importExport", ["id": file])
        let current = try await displayed(b)
        XCTAssertNotEqual(current, previous)
        for command in [confirm, cancel] {
            let code = await b.refusal(command, ["questionID": previous])
            XCTAssertEqual(code, "noQuestion")
            XCTAssertEqual(b.host.archive.settings.userName, "Current")
        }
        try await b.call(confirm, ["questionID": current])
        XCTAssertEqual(b.host.storage, .saved)
        XCTAssertNotEqual(b.host.archive.settings.userName, "Current")
        try await assertCleared(b)
    }

    func testObserverCannotReenterWithTheIDBeingConsumed() async throws {
        let b = try await SettingsBench(SampleTestCase.empty())
        defer { b.remove() }
        try await ask(b)
        let reply = try await b.restoreAnswer()
        let center = b.host.desk.backups
        let saved = center.onChange
        defer { center.onChange = saved }
        var reentered = false
        center.onChange = { [self] in
            saved?()
            guard !reentered else { return }
            reentered = true
            XCTAssertEqual(b.immediateRefusal(cancel, reply), "noQuestion")
            XCTAssertEqual(b.immediateRefusal(confirm, reply), "noQuestion")
        }
        try await b.call(confirm, reply)
        XCTAssertTrue(reentered)
        XCTAssertEqual(b.host.storage, .saved)
        try await assertCleared(b)
    }
}
#endif
