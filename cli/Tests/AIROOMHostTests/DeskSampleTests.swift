import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// The desk in the states of the reference pictures, on made-up data. With AIROOM_SAMPLES they are written down.
@MainActor
final class DeskSampleTests: XCTestCase {
    func testSampleIgnoresLateUpdatesAndKeepsOnlyTheCurrentResetAndItsDeltas() throws {
        let client = HostClientDouble()
        func send(_ number: Int, key: String, reset: Bool = false) throws {
            var line: [String: Any] = ["view": "desk", "key": key, "set": ["n": number]]
            if reset { line["reset"] = true }
            try client.take(JSONSerialization.data(withJSONObject: line))
        }
        try send(0, key: "a")
        try send(1, key: "b", reset: true)
        XCTAssertTrue(client.sampleFrames("desk", key: "a").isEmpty)
        try send(2, key: "a", reset: true)
        try send(3, key: "a", reset: true)
        try send(4, key: "b")
        try send(5, key: "a")
        let frames = client.sampleFrames("desk", key: "a")
        XCTAssertEqual(frames.compactMap { ($0["set"] as? [String: Int])?["n"] }, [3, 5])
        XCTAssertTrue(client.sampleFrames("shell", key: "a").isEmpty)
        XCTAssertNil(client.samplePages([("desk", "a"), ("shell", "")]))
        let pages = try XCTUnwrap(client.samplePages([("desk", "a"), ("desk", "b")]))
        XCTAssertEqual(pages.compactMap { $0["key"] as? String }, ["a", "b"])
    }

    private var bench: DeskBench!
    override func tearDown() async throws { bench?.close() }

    private static func at(_ minute: Double) -> Date { SampleTestCase.now.addingTimeInterval(3_600 + minute * 60) }
    private static let question = ChatMessage(id: SampleTestCase.id(11), role: .user, body: "幫我把這次發版前要確認的事列出來。", createdAt: at(2))
    private static let answer = ChatMessage(id: SampleTestCase.id(12), role: .assistant,
                                            body: "整理好了，**三件事**要先做：\n- 全量測試跑過一次\n- 安裝檔的簽章確認有效\n- 舊版存檔能正常打開\n\n其他的可以等發版後再補。",
                                            createdAt: at(3), modelUsed: "sample-model", delivery: .completed)
    private static let next = ChatMessage(id: SampleTestCase.id(13), role: .user, body: "先跑測試，失敗的列給我。", createdAt: at(5))

    /// A cup on a warm ground as an uncompressed bitmap, 48 by 48.
    private static let picture: Data = {
        func little(_ value: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(value >> ($0 * 8) & 0xFF) } }
        let size = 48
        var data = Array("BM".utf8) + little(54 + size * size * 3, 4) + little(0, 4) + little(54, 4)
        data += little(40, 4) + little(size, 4) + little(size, 4) + little(1, 2) + little(24, 2) + [UInt8](repeating: 0, count: 24)
        for y in 0..<size {
            for x in 0..<size {
                let cup = (12...34).contains(x) && (12...30).contains(y) || (34...40).contains(x) && (18...26).contains(y)
                data += cup ? [240, 246, 250] : [UInt8(60 + y), UInt8(110 + y * 2), 224]
            }
        }
        return Data(data)
    }()

    private static func state(_ messages: [ChatMessage]) -> SavedState {
        var state = SampleTestCase.empty()
        state.conversations = [
            Conversation(id: SampleTestCase.id(1), agent: .claude, title: "整理發版清單", messages: messages, updatedAt: at(6)),
            Conversation(id: SampleTestCase.id(2), agent: .claude, title: "菜單文案", messages: [question], updatedAt: at(-1_500), archived: true)
        ]
        return state
    }

    func testEmpty() async throws {
        var state = SampleTestCase.empty()
        state.conversations = [Conversation(id: SampleTestCase.id(1), agent: .claude, updatedAt: Self.at(0))]
        bench = try await DeskBench(state)
        XCTAssertTrue(bench.list("messages").isEmpty)
        try await bench.sample("desk-empty")
    }

    func testNormal() async throws {
        bench = try await DeskBench(Self.state([Self.question, Self.answer]))
        XCTAssertEqual(bench.list("messages").count, 2)
        try await bench.sample("desk-normal")
    }

    func testReplying() async throws {
        let reply = ChatMessage(id: SampleTestCase.id(14), role: .assistant, body: "測試跑到一半，目前 312 筆通過、0 筆失敗。我先把已經確認的部分",
                                createdAt: Self.at(6), delivery: .inProgress)
        // A running reply begins after startup. A saved one would be interrupted.
        bench = try await DeskBench(Self.state([Self.question, Self.answer, Self.next]))
        bench.host.state.archive.conversations[0].messages.append(reply)
        bench.host.activity.busyAgents.insert(.claude)
        try await bench.wait("busy") { bench.value("isBusy") as? Bool == true }
        XCTAssertEqual(bench.list("messages").last?["state"] as? String, "replying")
        try await bench.sample("desk-replying")
    }

    func testError() async throws {
        let reply = ChatMessage(id: SampleTestCase.id(14), role: .assistant, body: "執行失敗／結果尚待確認: 連線中斷", createdAt: Self.at(6), delivery: .failed)
        bench = try await DeskBench(Self.state([Self.question, Self.answer, Self.next, reply]))
        XCTAssertEqual(bench.list("messages").last?["state"] as? String, "failed")
        try await bench.sample("desk-error")
    }

    func testAttachments() async throws {
        func files(_ first: Int) -> [ChatAttachment] {
            [ChatAttachment(id: SampleTestCase.id(first), fileName: "封面草稿.png", kind: .image, mediaType: "image/png", byteCount: 1_782_579),
             ChatAttachment(id: SampleTestCase.id(first + 1), fileName: "菜單定稿.pdf", kind: .pdf, mediaType: "application/pdf", byteCount: 493_568)]
        }
        var state = Self.state([Self.question, Self.answer, ChatMessage(id: SampleTestCase.id(13), role: .user, body: "封面用這張，菜單照 PDF。",
                                                                        createdAt: Self.at(8), attachments: files(21))])
        state.conversations[0].draft = "另外這份需求也一起看"
        state.conversations[0].draftAttachments = files(31)
            + [ChatAttachment(id: SampleTestCase.id(33), fileName: "需求.md", kind: .text, mediaType: "text/plain", byteCount: 2_048)]
        bench = try await DeskBench(state)
        for id in [21, 31] { try bench.host.state.persistence?.storeAttachment(Self.picture, id: SampleTestCase.id(id)) }
        XCTAssertEqual((bench.value("attachments") as? [Any])?.count, 3)
        try await bench.sample("desk-attachments")
    }

    func testChanges() async throws {
        bench = try await DeskBench(Self.state([Self.question, Self.answer]))
        let folder = bench.root.appendingPathComponent("tea-shop-site", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("old"), withIntermediateDirectories: true)
        for (name, text) in ["index.html": "<h1>茶</h1>\n", "old/menu-2019.html": "舊菜單\n", ".env": "KEY=1\n"] {
            try Data(text.utf8).write(to: folder.appendingPathComponent(name))
        }
        try await bench.desk("setFolder", ["path": folder.path])
        let desk = try DeskWorkspace(root: bench.data.appendingPathComponent("desk"), trashSnapshot: { $0 }), topic = SampleTestCase.id(1)
        try desk.beginRound(topic: topic, agent: .claude, original: folder.path)
        let work = desk.staging.workingDirectory(topic)
        try Data("<h1>新茶上市</h1>\n".utf8).write(to: work.appendingPathComponent("index.html"))
        try FileManager.default.createDirectory(at: work.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data("cover".utf8).write(to: work.appendingPathComponent("assets/cover.webp"))
        try FileManager.default.removeItem(at: work.appendingPathComponent("old/menu-2019.html"))
        try await bench.desk("look")
        try await bench.wait("changes") { bench.object("changes")["count"] as? Int == 3 && bench.object("withheld")["isLooking"] as? Bool == false }
        XCTAssertEqual(bench.object("changes")["canUndo"] as? Bool, true)
        try await bench.sample("desk-changes")
    }

    func testRecovery() async throws {
        bench = try await DeskBench(Self.state([Self.question, Self.answer, Self.next,
                                                ChatMessage(id: SampleTestCase.id(14), role: .assistant, body: "全部通過，沒有失敗的。", createdAt: Self.at(6), modelUsed: "sample-model", delivery: .completed)]))
        let home = try XCTUnwrap(bench.host.desk.engine.folderURL(for: .claude))
        let round = bench.data.appendingPathComponent("desk/rounds/\(SampleTestCase.id(1).uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: round, withIntermediateDirectories: true)
        try Data(DeskPageTests.record(for: home).utf8).write(to: round.appendingPathComponent("undo.json"))
        try await bench.desk("look")
        try await bench.wait("notice") { bench.object("recovery")["action"] as? String == "recover" }
        try await bench.sample("desk-recovery")
    }

    func testLong() async throws {
        let lines = ["再看一次首頁的標題。", "改短了，現在是「**新茶上市**」。", "價格表呢？", "價格表有三個地方要改：\n1. 冬茶的單位\n2. 運費門檻\n3. `price.css` 的對齊"]
        let messages = (0..<300).map { index in
            ChatMessage(id: SampleTestCase.id(1_000 + index), role: index % 2 == 0 ? .user : .assistant, body: lines[index % 4] + "（第 \(index + 1) 則）",
                        createdAt: Self.at(Double(index - 300)), modelUsed: index % 2 == 0 ? nil : "sample-model", delivery: index % 2 == 0 ? nil : .completed)
        }
        bench = try await DeskBench(Self.state(messages))
        XCTAssertEqual(bench.list("messages").count, 300)
        try await bench.sample("desk-long")
    }
}
