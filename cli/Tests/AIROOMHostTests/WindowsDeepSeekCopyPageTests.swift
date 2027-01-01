#if os(Windows)
import AIROOMFiles
@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

/// AI Room Trash also names the DeepSeek copies that could not be removed.
/// The page only looks; what may be removed is decided at the next request.
@MainActor
final class WindowsDeepSeekCopyPageTests: XCTestCase {
    private struct Row: Decodable {
        let id: UUID
        let path, location, date: String
        let canRestore: Bool
        let sizeBytes: Int64?
        let unavailableNotice, retainedNotice, manualNotice: String?
    }

    private let files = TransactionFiles()
    private typealias Lease = DeepSeekCopyLease<WindowsRecycleFiles.Stamp>

    private func rows(_ bench: SettingsBench) async throws -> [Row] {
        let answer = try await bench.call("settings.recycleList")
        return try JSONDecoder().decode([Row].self, from: JSONSerialization.data(withJSONObject: XCTUnwrap(answer)))
    }

    private func leave(_ copy: String, in folder: URL, recorded: Bool = true) throws {
        let place = folder.appendingPathComponent(copy, isDirectory: true)
        try files.createPrivateDirectory(place)
        try Data("project text".utf8).write(to: place.appendingPathComponent("note.txt"))
        guard recorded else { return }
        try Lease.encode(WindowsRecycleFiles.identity(of: place), name: copy).write(to: folder.appendingPathComponent(DeepSeekCopyNames.lease(copy)))
    }

    private func state(_ folder: URL) throws -> [String] {
        try files.children(of: folder).flatMap { item -> [String] in
            let entry = try XCTUnwrap(files.entry(at: item))
            let line = "\(item.lastPathComponent) \(entry.number) \(entry.upperNumber)"
            return try entry.kind == .directory ? [line] + state(item) : [line + " " + files.read(item).base64EncodedString()]
        }.sorted()
    }

    func testEveryLeftoverIsShownWithItsPlaceAndReasonAndNothingChanges() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let folder = bench.root.appendingPathComponent("copies", isDirectory: true)
        let without = try await rows(bench)
        XCTAssertTrue(without.isEmpty, "A missing temporary folder is no failure")
        try files.createPrivateDirectory(folder)
        func name(_ digit: Int) -> String { "ax-000000000000000\(digit)" }
        func lease(_ digit: Int) -> URL { folder.appendingPathComponent(DeepSeekCopyNames.lease(name(digit))) }
        try leave(name(1), in: folder)
        try leave("airoom-readonly-dsh-0000000000000002", in: folder, recorded: false)
        try leave(name(3), in: folder)
        try Data("not a record".utf8).write(to: lease(3))
        try leave(name(4), in: folder)
        try WorkspaceCopies().remove(folder.appendingPathComponent(name(4)))
        try leave(name(4), in: folder, recorded: false)
        try leave(name(5), in: folder)
        try WorkspaceCopies().remove(folder.appendingPathComponent(name(5)))
        try Data("a file".utf8).write(to: folder.appendingPathComponent(name(5), isDirectory: false))
        try leave(name(6), in: folder)
        let running = try WindowsFileLease(lease(6))
        try running.write(Data())
        // Blocked during the last request, which then went on elsewhere.
        try leave(name(0), in: folder)
        let release = try WindowsRecyclePageTests.hold(folder.appendingPathComponent(name(0)).appendingPathComponent("note.txt"))
        WindowsDeepSeekLeases(temporary: folder).sweep(sparing: bench.root.appendingPathComponent("project"))
        // Neither a lease without a folder nor other temporary files are left-over copies.
        try Data().write(to: lease(7))
        for other in [".airoom-dsh-v2-1.json", "airoom-dsh-slot-0011223344556677", "adobe"] { try Data("x".utf8).write(to: folder.appendingPathComponent(other)) }

        let expected = [
            ("airoom-readonly-dsh-0000000000000002", "沒有可核對的紀錄", "no record"), (name(0), "請關閉占用的程式", "Close it"),
            (name(1), "下次使用 DeepSeek 時會再嘗試清除", "next time DeepSeek is used"), (name(3), "紀錄損壞或無法辨識", "damaged or not recognized"),
            (name(4), "現在是另一個資料夾", "different folder"), (name(5), "現在是連結或檔案", "a link or a file")
        ]
        let before = try state(folder)
        for english in [false, true] {
            bench.host.state.archive.settings.language = english ? .english : .zhTW
            let shown = try await rows(bench)
            XCTAssertEqual(shown.map(\.location), expected.map { PathRules.windows.native(folder.appendingPathComponent($0.0).path) })
            for (row, (place, chinese, text)) in zip(shown, expected) {
                let notice = try XCTUnwrap(row.unavailableNotice)
                XCTAssertTrue(notice.contains(english ? text : chinese), "\(place): \(notice)")
                XCTAssertTrue(notice.contains("DeepSeek"))
                // What the Windows client requires of a row that is only shown.
                XCTAssertEqual(row.path, row.location)
                XCTAssertEqual(row.date, "")
                XCTAssertFalse(row.canRestore)
                XCTAssertNil(row.sizeBytes)
                XCTAssertNil(row.retainedNotice)
                XCTAssertNil(row.manualNotice)
            }
            for call in ["settings.recycleDelete", "settings.recycleRestore", "settings.recycleRetry"] {
                let again = try await rows(bench)
                let refusal = await bench.refusal(call, ["id": try XCTUnwrap(again.first).id.uuidString.lowercased()])
                XCTAssertEqual(refusal, "recycleChanged")
            }
        }
        running.close()
        release()
        XCTAssertEqual(try state(folder), before)
    }

    func testEveryReasonHasItsOwnWordsInBothLanguages() async throws {
        let bench = try await SettingsBench(SampleTestCase.empty())
        defer { bench.remove() }
        let issues: [DeepSeekCopyIssue] = [.interrupted, .noRecord, .damagedRecord, .replaced, .notAFolder, .busy, .denied, .tooDeep, .unavailable, .unsearchable]
        for english in [false, true] {
            bench.host.state.archive.settings.language = english ? .english : .zhTW
            let words = HostWords(bench.host)
            XCTAssertNil(words.deepSeekCopy(.inUse))
            XCTAssertEqual(Set(issues.compactMap(words.deepSeekCopy)).count, issues.count)
        }
    }
}
#endif
