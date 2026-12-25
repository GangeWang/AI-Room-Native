import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// The page on a workstation of its own, with a made-up home folder to import from.
@MainActor
private final class MembersBench {
    let folder: URL, home: URL
    let host: WorkstationHost
    private let commands = HostCommands(), client = HostClientDouble(), views: HostViews
    private var watch: HostWatch!

    init(_ state: SavedState) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-members-\(UUID())", isDirectory: true)
        home = folder.appendingPathComponent("home", isDirectory: true)
        let root = folder.appendingPathComponent("data", isDirectory: true)
        try HostBench.store(root).save(state)
        host = try HostBench.workstation(root)
        views = HostViews(output: HostOutput { [client] in try client.take($0) })
        MembersPage(host: host, reports: HostReports(), home: home).add(to: views, commands)
        watch = HostWatch(host) { [views] in views.changed() }
    }
    func close() { client.leave(); watch.cancel(); try? FileManager.default.removeItem(at: folder) }

    @discardableResult
    func call(_ name: String, _ with: [String: Any]) throws -> [String: Any] {
        guard case .now(let body)? = commands.handler(for: name) else { throw HostError.unknownCall }
        let answer = try body(JSONSerialization.data(withJSONObject: ["with": with]))
        return try JSONSerialization.jsonObject(with: HostWire.encode(["answer": WireValue(answer)])) as? [String: Any] ?? [:]
    }
    /// The code of the refusal. Nil: it was carried out.
    func refusal(_ name: String, _ with: [String: Any]) -> String? {
        do { try call(name, with); return nil } catch { return (error as? HostError)?.code ?? "\(error)" }
    }
    func open(_ view: String = "members", key: String = "") throws { try views.open(view, key: key) }
    func line(_ view: String) -> [String: Any]? { client.views(view).last }
    /// The latest of a member's card that was sent.
    func sent(_ agent: MemberID) -> [String: Any]? {
        client.views("members").compactMap { line in
            ((line["lists"] as? [String: [String: Any]])?["cards"]?["put"] as? [String: Any])?[agent.rawValue] as? [String: Any]
        }.last
    }
    func write(_ text: String, to path: String) throws {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
}

@MainActor
final class MembersPageTests: SampleTestCase {
    private static let ds = MemberID(rawValue: "member-ds"), claude = MemberID.claude.rawValue, codex = MemberID.codex.rawValue
    private var benches: [MembersBench] = []

    override func tearDown() async throws {
        benches.forEach { $0.close() }
        benches = []
        try await super.tearDown()
    }

    private func bench(_ change: (inout SavedState) -> Void = { _ in }) async throws -> MembersBench {
        var state = Self.team()
        change(&state)
        let bench = try MembersBench(state)
        benches.append(bench)
        try await wait { bench.host.isLoaded }
        return bench
    }

    /// The two built-in members and DS.
    private static func team() -> SavedState {
        var state = empty()
        var ds = MemberCard(id: id(3), agent: Self.ds, executor: .deepseek, template: "deepseek", name: "DS")
        ds.motto = MemberTemplate.named("deepseek")?.motto ?? ""
        ds.color = "#3c66d9"
        state.members[0].id = id(1)
        state.members[1].id = id(2)
        state.addMember(ds)
        return state
    }

    private func memory(_ number: Int, _ text: String, _ source: MemorySource = .manual, _ origin: String = "", off: Bool = false) -> MemoryEntry {
        MemoryEntry(id: Self.id(100 + number), text: text, source: source, origin: origin, createdAt: Self.now, off: off)
    }

    // MARK: What the page is sent

    private func cards(_ content: [String: Any]) throws -> [String: [String: Any]] {
        try XCTUnwrap((content["lists"] as? [String: [String: Any]])?["cards"]?["put"] as? [String: [String: Any]])
    }

    func testAMemberWithNothingSetShowsWhatComesFromTheirLook() async throws {
        let content = try await sample("members-list-edit", route: "members", state: Self.team())
        let values = try XCTUnwrap(content["set"] as? [String: Any]), cards = try cards(content)
        XCTAssertEqual(values["canEdit"] as? Bool, true)
        XCTAssertEqual(values["canStorePictures"] as? Bool, true)
        XCTAssertEqual(values["storage"] as? String, "saved")
        XCTAssertEqual(values["programs"] as? [String], ["Claude Code", "Codex", "DeepSeek Harness", "Antigravity", "ZCode"])
        XCTAssertEqual((values["templates"] as? [[String: Any]])?.count, MemberTemplate.all.count)
        let claude = try XCTUnwrap(cards[Self.claude]), ds = try XCTUnwrap(cards[Self.ds.rawValue])
        XCTAssertEqual(claude["personaFile"] as? String, "CLAUDE.md")
        XCTAssertEqual(claude["importsFrom"] as? String, "Claude")
        XCTAssertEqual((claude["models"] as? [Any])?.isEmpty, false)
        XCTAssertEqual((claude["relations"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["Codex", "DS"])
        XCTAssertEqual(claude["quote"] as? String, "")
        XCTAssertEqual(ds["quote"] as? String, "「好的，這件交給我！」")
        XCTAssertEqual((ds["look"] as? [String: Any])?["art"] as? String, "ds.webp")
    }

    func testMemoriesAndSuggestionsKeepTheirOwnMember() async throws {
        var state = Self.team()
        state.members[1].name = "GPTia"
        state.members[1].persona = "說話直接，先給結論。"
        state.members[1].quirks = ["轉筆", "邊想邊哼歌"]
        state.members[1].relations = [MemberRelation(agent: .claude, text: "老搭檔，常互相吐槽")]
        state.members[1].memories = [
            memory(1, "喜歡先看結論，再看細節"),
            memory(2, "週五下午不排會議", .imported, "Codex 記憶 · 使用者偏好"),
            memory(3, "正在學做麵包，常問水量和發酵時間", .proposed, "GPTia · 話題「週末計畫」", off: true),
        ]
        state.members[1].memoryProposals = [memory(4, "下個月要搬到有大廚房的房子", .proposed, "GPTia · 話題「看房心得」")]
        let content = try await sample("members-memories", route: "members", key: Self.codex, state: state)
        let lists = try XCTUnwrap(content["lists"] as? [String: [String: Any]]), codex = try XCTUnwrap(cards(content)[Self.codex])
        let memories = try XCTUnwrap(lists["memories"]?["put"] as? [String: [String: Any]])
        XCTAssertEqual(lists["memories"]?["order"] as? [String], [101, 102, 103].map { "Codex/\(Self.id($0))" })
        XCTAssertEqual(memories["Codex/\(Self.id(102))"]?["note"] as? String, "匯入 · Codex 記憶 · 使用者偏好")
        XCTAssertEqual(memories["Codex/\(Self.id(103))"]?["isOn"] as? Bool, false)
        XCTAssertEqual((lists["proposals"]?["put"] as? [String: [String: Any]])?.values.first?["note"] as? String, "GPTia · 話題「看房心得」")
        XCTAssertEqual(codex["memoriesOn"] as? Int, 2)
        XCTAssertEqual(codex["memoryCharacters"] as? Int, MemberLife.activeText(state.members[1].memories).count)
    }

    func testHiddenAndDisabledMembersAndAProgramThisVersionCannotRun() async throws {
        var state = Self.team()
        state.members[0].cardHidden = true
        state.members[2].enabled = false
        // A program from a later version. Saved cards keep its name.
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(state.members[2])) as? [String: Any])
        saved["executor"] = "Future CLI"
        state.members[2] = try JSONDecoder().decode(MemberCard.self, from: JSONSerialization.data(withJSONObject: saved))
        let content = try await sample("members-hidden-disabled", route: "members", key: Self.ds.rawValue, state: state)
        let cards = try cards(content), ds = try XCTUnwrap(cards[Self.ds.rawValue])
        XCTAssertEqual(cards[Self.claude]?["isHidden"] as? Bool, true)
        XCTAssertEqual(ds["isEnabled"] as? Bool, false)
        XCTAssertTrue((ds["notice"] as? String)?.contains("Future CLI") == true)
        XCTAssertNil(ds["personaFile"] as? String)
        XCTAssertNil(ds["importsFrom"] as? String)
    }

    func testTheCardToLookAtIsGoneWithItsMember() async throws {
        let bench = try await bench { $0.members[2].persona = "做事俐落。" }
        try bench.open("memberCard", key: Self.ds.rawValue)
        try await wait { bench.line("memberCard") != nil }
        XCTAssertEqual(((bench.line("memberCard")?["set"] as? [String: Any])?["card"] as? [String: Any])?["persona"] as? String, "做事俐落。")
        try bench.call("members.remove", ["agent": Self.ds.rawValue])
        try await wait { bench.line("memberCard")?["gone"] as? Bool == true }
    }

    // MARK: What it can ask for

    func testATypedTextIsSavedAndComesBackWithTheClientsOwnCount() async throws {
        let bench = try await bench()
        try bench.open()
        try await wait { bench.sent(.claude) != nil }
        try bench.call("members.text", ["agent": Self.claude, "field": "name", "text": String(repeating: "長", count: 50), "edit": 7])
        try await wait { ((bench.sent(.claude)?["name"] as? [String: Any])?["edit"] as? Int) == 7 }
        XCTAssertEqual((bench.sent(.claude)?["name"] as? [String: Any])?["text"] as? String, String(repeating: "長", count: 40), "Cut by the core.")
        XCTAssertEqual((bench.sent(.claude)?["persona"] as? [String: Any])?["edit"] as? Int, 0)
        for (field, text) in [("userTitle", "柑橘"), ("motto", "先弄懂，再動手"), ("persona", "第一行\n第二行")] {
            try bench.call("members.text", ["agent": Self.claude, "field": field, "text": text, "edit": 1])
        }
        try bench.call("members.text", ["agent": Self.claude, "field": "routine", "of": "morning", "text": "泡茶 ", "edit": 1])
        try bench.call("members.text", ["agent": Self.claude, "field": "relation", "of": Self.codex, "text": "老搭檔", "edit": 1])
        let card = try XCTUnwrap(bench.host.member(.claude))
        XCTAssertEqual([card.userTitle, card.motto, card.persona], ["柑橘", "先弄懂，再動手", "第一行\n第二行"])
        XCTAssertEqual(card.routine["morning"], "泡茶 ", "A space between two words is not taken away while typing.")
        XCTAssertEqual(card.relations, [MemberRelation(agent: .codex, text: "老搭檔")])
    }

    func testATextForNobodyIsRefused() async throws {
        let bench = try await bench()
        func text(_ agent: String, _ field: String, of: String? = nil) -> [String: Any] {
            var with: [String: Any] = ["agent": agent, "field": field, "text": "x", "edit": 1]
            with["of"] = of
            return with
        }
        XCTAssertEqual(bench.refusal("members.text", text("nobody", "name")), "noSuchMember")
        XCTAssertEqual(bench.refusal("members.text", text(Self.claude, "nickname")), "badCall")
        XCTAssertEqual(bench.refusal("members.text", text(Self.claude, "routine", of: "noon")), "badCall")
        XCTAssertEqual(bench.refusal("members.text", text(Self.claude, "relation", of: "nobody")), "noSuchMember")
        XCTAssertEqual(bench.refusal("members.text", text(Self.claude, "relation", of: Self.claude)), "noSuchMember")
    }

    func testSwitchesColorAndTalkativeness() async throws {
        let bench = try await bench()
        try bench.call("members.enable", ["agent": Self.claude, "on": false])
        try bench.call("members.hide", ["agent": Self.claude, "on": true])
        try bench.call("members.color", ["agent": Self.claude, "value": "#2b8a98"])
        try bench.call("members.talkativeness", ["agent": Self.claude, "value": "chatty"])
        let card = try XCTUnwrap(bench.host.member(.claude))
        XCTAssertFalse(card.enabled)
        XCTAssertTrue(card.cardHidden)
        XCTAssertEqual(card.color, "#2b8a98")
        XCTAssertEqual(card.talkativeness, .chatty)
        XCTAssertEqual(bench.refusal("members.color", ["agent": Self.claude, "value": "teal"]), "badCall")
        XCTAssertEqual(bench.host.member(.claude)?.color, "#2b8a98")
        try bench.call("members.color", ["agent": Self.claude, "value": ""])
        XCTAssertEqual(bench.host.member(.claude)?.color, "")
        XCTAssertEqual(bench.refusal("members.talkativeness", ["agent": Self.claude, "value": "loud"]), "badCall")
    }

    func testModelsEffortsAndTheProgram() async throws {
        let bench = try await bench()
        let model = try XCTUnwrap(bench.host.modelCatalogs.choices(for: .claude).first)
        try bench.call("members.model", ["agent": Self.claude, "value": model.id])
        try bench.call("members.effort", ["agent": Self.claude, "value": "high"])
        XCTAssertEqual(bench.host.member(.claude)?.defaultModel, model.id)
        XCTAssertEqual(bench.host.member(.claude)?.defaultEffort, "high")
        XCTAssertEqual(bench.refusal("members.model", ["agent": Self.claude, "value": "made-up"]), "noSuchModel")
        XCTAssertEqual(bench.refusal("members.effort", ["agent": Self.claude, "value": "made-up"]), "noSuchEffort")
        XCTAssertNil(bench.refusal("members.refreshModels", ["agent": Self.claude]))
        try bench.call("members.program", ["agent": Self.claude, "value": "Codex"])
        XCTAssertEqual(bench.host.member(.claude)?.executor, .codex)
        XCTAssertEqual(bench.host.member(.claude)?.defaultModel, "", "Model names belong to one program.")
        XCTAssertEqual(bench.refusal("members.program", ["agent": Self.claude, "value": "Unavailable"]), "badCall")
        bench.host.activity.busyAgents.insert(.claude)
        XCTAssertEqual(bench.refusal("members.program", ["agent": Self.claude, "value": "Claude Code"]), "busy")
        XCTAssertEqual(bench.refusal("members.remove", ["agent": Self.claude]), "busy")
        XCTAssertEqual(bench.host.member(.claude)?.executor, .codex)
    }

    func testAddingResettingAndRemoving() async throws {
        let bench = try await bench()
        let added = try XCTUnwrap(bench.call("members.add", ["template": "gemini", "program": "Codex", "name": " 小雙 "])["answer"] as? String)
        let card = try XCTUnwrap(bench.host.member(MemberID(rawValue: added)))
        XCTAssertEqual([card.name, card.executor.rawValue, card.template], ["小雙", "Codex", "gemini"])
        XCTAssertEqual(bench.refusal("members.add", ["template": "nothing", "program": "Codex", "name": "x"]), "badCall")
        XCTAssertEqual(bench.refusal("members.add", ["program": "Unavailable", "name": "x"]), "badCall")
        try bench.call("members.addMemory", ["agent": added, "text": "記得"])
        try bench.call("members.text", ["agent": added, "field": "persona", "text": "改過", "edit": 1])
        try bench.call("members.reset", ["agent": added])
        XCTAssertEqual(bench.host.member(card.agent)?.memories, [])
        XCTAssertEqual(bench.host.member(card.agent)?.persona, card.look?.suggestedPersona)
        try bench.call("members.remove", ["agent": added])
        XCTAssertNil(bench.host.member(card.agent))
        XCTAssertEqual(bench.refusal("members.remove", ["agent": added]), "noSuchMember")
        XCTAssertEqual(bench.refusal("members.remove", ["agent": Self.claude]), "cannotRemove")
        XCTAssertNotNil(bench.host.member(.claude))
    }

    func testMemories() async throws {
        let bench = try await bench { $0.members[0].memoryProposals = [memory(1, "第一條"), memory(2, "第二條")] }
        func saved() -> [String] { bench.host.member(.claude)?.memories.map(\.text) ?? [] }
        try bench.call("members.addMemory", ["agent": Self.claude, "text": "喜歡先看結論"])
        let id = try XCTUnwrap(bench.host.member(.claude)?.memories.first?.id.uuidString)
        try bench.call("members.editMemory", ["agent": Self.claude, "id": id, "text": "先看結論"])
        try bench.call("members.switchMemory", ["agent": Self.claude, "id": id, "on": false])
        XCTAssertEqual(saved(), ["先看結論"])
        XCTAssertEqual(bench.host.member(.claude)?.memories.first?.off, true)
        try bench.call("members.keepProposal", ["agent": Self.claude, "id": Self.id(101).uuidString])
        try bench.call("members.dropProposal", ["agent": Self.claude, "id": Self.id(102).uuidString])
        XCTAssertEqual(saved(), ["先看結論", "第一條"])
        XCTAssertEqual(bench.host.member(.claude)?.memoryProposals, [])
        XCTAssertEqual(bench.refusal("members.keepProposal", ["agent": Self.claude, "id": Self.id(102).uuidString]), "noSuchMemory")
        XCTAssertEqual(bench.refusal("members.editMemory", ["agent": Self.claude, "id": id, "text": "  "]), "emptyMemory")
        XCTAssertEqual(bench.refusal("members.addMemory", ["agent": Self.claude, "text": "\n"]), "emptyMemory")
        XCTAssertEqual(bench.refusal("members.addMemory", ["agent": Self.claude, "text": String(repeating: "長", count: MemberLife.entryLimit + 1)]), "memoryLimit")
        try bench.call("members.removeMemory", ["agent": Self.claude, "id": id])
        XCTAssertEqual(bench.refusal("members.removeMemory", ["agent": Self.claude, "id": id]), "noSuchMemory")
        XCTAssertEqual(saved(), ["第一條"])
    }

    func testHabits() async throws {
        let bench = try await bench()
        for number in 1...MemberLife.quirksMax { try bench.call("members.addQuirk", ["agent": Self.claude, "text": "習慣 \(number)"]) }
        XCTAssertEqual(bench.refusal("members.addQuirk", ["agent": Self.claude, "text": "再一個"]), "tooManyQuirks")
        try bench.call("members.removeQuirk", ["agent": Self.claude, "text": "習慣 1"])
        XCTAssertEqual(bench.refusal("members.removeQuirk", ["agent": Self.claude, "text": "習慣 1"]), "noSuchQuirk")
        XCTAssertEqual(bench.refusal("members.addQuirk", ["agent": Self.claude, "text": "習慣 2"]), "sameQuirk")
        XCTAssertEqual(bench.host.member(.claude)?.quirks.count, MemberLife.quirksMax - 1)
    }

    /// The folder is made up. The owner's own is never read here.
    func testImportingFromTheProgramsOwnFiles() async throws {
        let bench = try await bench()
        XCTAssertEqual(bench.refusal("members.findPersona", ["agent": Self.claude]), "noPersonaFile")
        try bench.write("我是柑橘的助手。\n", to: ".claude/CLAUDE.md")
        let found = try XCTUnwrap(bench.call("members.findPersona", ["agent": Self.claude])["answer"] as? [String: Any])
        XCTAssertEqual(found["text"] as? String, "我是柑橘的助手。")
        XCTAssertEqual(bench.host.member(.claude)?.persona, "", "Looking changes nothing.")
        try bench.call("members.importPersona", ["agent": Self.claude, "value": "我是柑橘的助手。"])
        XCTAssertEqual(bench.host.member(.claude)?.persona, "我是柑橘的助手。")

        try bench.write("---\nname: 偏好\n---\n先看結論。", to: ".claude/projects/-tmp-demo/memory/a.md")
        let sources = try XCTUnwrap((bench.call("members.memorySources", ["agent": Self.claude])["answer"] as? [String: Any])?["sources"] as? [[String: Any]])
        XCTAssertEqual(sources.compactMap { $0["count"] as? Int }, [1])
        let source = try XCTUnwrap(sources.first?["id"] as? String)
        let items = try XCTUnwrap(bench.call("members.memoriesIn", ["agent": Self.claude, "source": source])["answer"] as? [[String: Any]])
        XCTAssertEqual(items.compactMap { $0["text"] as? String }, ["先看結論。"])
        try bench.call("members.importMemories", ["agent": Self.claude, "items": items])
        XCTAssertEqual(bench.host.member(.claude)?.memories.map(\.source), [.imported])
        XCTAssertEqual(bench.refusal("members.memoriesIn", ["agent": Self.claude, "source": "claude:../.."]), "noMemories")
    }

    func testPicturesFramingAndCrop() async throws {
        let bench = try await bench()
        let file = bench.folder.appendingPathComponent("portrait.png"), text = bench.folder.appendingPathComponent("notes.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13] + Array("IHDR".utf8) + [0, 0]).write(to: file)
        try Data("not a picture".utf8).write(to: text)
        let face: [String: Any] = ["x": 0.4, "y": 0.2, "zoom": 3.0]
        XCTAssertEqual(bench.refusal("members.crop", ["agent": Self.claude, "isAvatar": true, "face": face]), "noSuchPicture")
        XCTAssertEqual(bench.refusal("members.removePicture", ["agent": Self.claude, "isAvatar": false]), "noSuchPicture")
        try bench.call("members.crop", ["agent": Self.claude, "isAvatar": false, "face": face])
        try bench.call("members.frame", ["agent": Self.claude, "scale": 1.2, "x": 0.1, "y": 0.001])
        XCTAssertEqual(bench.host.member(.claude)?.avatarCrop, PortraitFaceAnchor(x: 0.4, y: 0.2, zoom: 3))
        XCTAssertEqual(bench.host.member(.claude)?.portraitScale, 1.2)
        try bench.call("members.picture", ["agent": Self.claude, "isAvatar": false, "path": file.path])
        let card = try XCTUnwrap(bench.host.member(.claude))
        XCTAssertEqual(card.portrait?.fileName, "portrait.png")
        XCTAssertNil(card.portraitScale, "The framing belonged to the picture before.")
        XCTAssertNil(card.avatarCrop)
        try bench.call("members.picture", ["agent": Self.claude, "isAvatar": true, "path": file.path])
        try bench.call("members.crop", ["agent": Self.claude, "isAvatar": true, "face": face])
        XCTAssertNotNil(bench.host.member(.claude)?.avatarImageCrop)
        try bench.call("members.removePicture", ["agent": Self.claude, "isAvatar": true])
        XCTAssertNil(bench.host.member(.claude)?.avatar)
        XCTAssertNotNil(bench.host.member(.claude)?.portrait)
        XCTAssertEqual(bench.refusal("members.picture", ["agent": Self.claude, "isAvatar": true, "path": text.path]), "badPicture")
        XCTAssertEqual(bench.refusal("members.crop", ["agent": Self.claude, "isAvatar": false, "face": ["x": 2, "y": 0, "zoom": 1]]), "badCall")
        try bench.call("members.frame", ["agent": Self.claude, "scale": 1.001, "x": 0, "y": 0])
        XCTAssertNil(bench.host.member(.claude)?.portraitScale)
    }

    func testTheTemplatePersonaFillsOnlyAnEmptyOne() async throws {
        let bench = try await bench { $0.members[2].template = "gemini" }
        try bench.call("members.templatePersona", ["agent": Self.ds.rawValue])
        XCTAssertEqual(bench.host.member(Self.ds)?.persona, MemberTemplate.named("gemini")?.suggestedPersona)
        XCTAssertEqual(bench.refusal("members.templatePersona", ["agent": Self.ds.rawValue]), "notChanged")
        XCTAssertEqual(bench.refusal("members.templatePersona", ["agent": Self.claude]), "notChanged")
    }

    func testAProgramThisVersionCannotRunStaysOff() async throws {
        let bench = try await bench { state in
            guard var saved = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(state.members[0]))) as? [String: Any] else { return }
            saved["executor"] = "Future CLI"
            if let data = try? JSONSerialization.data(withJSONObject: saved), let card = try? JSONDecoder().decode(MemberCard.self, from: data) { state.members[0] = card }
        }
        XCTAssertEqual(bench.refusal("members.enable", ["agent": Self.claude, "on": true]), "cannotRun")
        XCTAssertEqual(bench.refusal("members.findPersona", ["agent": Self.claude]), "cannotRun")
        XCTAssertEqual(bench.refusal("members.refreshModels", ["agent": Self.claude]), "cannotRun")
        XCTAssertNil(bench.refusal("members.program", ["agent": Self.claude, "value": "Claude Code"]))
        XCTAssertNil(bench.refusal("members.enable", ["agent": Self.claude, "on": true]))
    }
}
