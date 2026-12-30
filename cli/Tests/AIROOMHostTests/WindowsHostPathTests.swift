#if os(Windows)
import AIROOMCore
import AIROOMFiles
import AIROOMIdentity
import Foundation
import XCTest
@testable import AIROOMHostKit

@MainActor
final class WindowsHostPathTests: XCTestCase {
    func testDeskAttachReadAndSubmitAtTheWindowsLimit() async throws {
        for units in [259, 260, 300] {
            for picker in [false, true] {
                try await verify(units: units, picker: picker)
            }
        }
    }

    private func verify(units: Int, picker: Bool) async throws {
        var state = SampleTestCase.empty()
        state.members[0].executor = .claude
        state.conversations = [Conversation(agent: .claude)]
        let bench = try await DeskBench(state)
        defer { bench.close() }
        let disk = TransactionFiles()
        let text = "檔案內容+1234567890123456"
        let png = try XCTUnwrap(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAAXNSR0IArs4c6QAAAARnQU1BAACxjwv8YQUAAAAJcEhZcwAADsMAAA7DAcdvqGQAAAARSURBVBhXY/jPwPCfgeH/fwAP+QP9M0IZBwAAAABJRU5ErkJggg=="))
        let samples = [("檔案_長度,測試.txt", Data(text.utf8)), ("一+二.png", png), ("簡報.pdf", Data("%PDF-1.4\n%%EOF".utf8))]
        let paths = try samples.enumerated().map { index, sample in
            let (name, bytes) = sample
            let count = units - bench.root.path.utf16.count - name.utf16.count - 3
            guard count > 0 && count < 254 else { throw CocoaError(.fileWriteInvalidFileName) }
            let dir = bench.root.appendingPathComponent("\(index)" + String(repeating: "x", count: count), isDirectory: true)
            try disk.createPrivateDirectory(dir)
            let file = dir.appendingPathComponent(name, isDirectory: false)
            XCTAssertEqual(file.path.utf16.count, units)
            try disk.writeNew(bytes, to: file)
            return (picker ? "//?/" : "") + file.path
        }
        let topic = try XCTUnwrap(bench.host.activeTopic(for: .claude)?.id.uuidString)
        try await bench.desk("draft", ["text": "閱讀", "edit": 1])
        let result = try await bench.desk("attach", ["files": paths, "topic": topic])
        XCTAssertEqual(result["added"] as? Int, samples.count)
        XCTAssertNil(result["problem"])
        let saved = bench.host.attachments(for: .claude)
        XCTAssertEqual(saved.map(\.fileName), samples.map(\.0))
        for (item, sample) in zip(saved, samples) {
            let bytes = try await bench.response("attachment.read", ["id": item.id.uuidString])
            XCTAssertEqual(bytes as? String, sample.1.base64EncodedString())
        }
        try await bench.desk("submit")
        try await bench.wait("single delivery") { bench.runner.calls.count == 1 }
        let call = try XCTUnwrap(bench.runner.calls.first)
        XCTAssertTrue(call.prompt.contains(text))
        XCTAssertEqual(try call.options.attachments.map { try Data(contentsOf: $0.file) }, samples.dropFirst().map(\.1))
        bench.runner.answer(.success(CLIRunResult(text: "收到")))
        try await bench.wait("private files removed") {
            !bench.host.isBusy(.claude) && call.options.attachments.allSatisfy { !FileManager.default.fileExists(atPath: $0.file.path) }
        }
    }
}
#endif
