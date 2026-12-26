import AIROOMCore
import Foundation

extension WindowsExportCryptography: EarlierPortableExportReading {
    package func earlierExport(from authenticatedJSON: Data) throws -> PortableExport? {
        try OldPortableExport.read(authenticatedJSON)
    }
}

/// The .NET password writer used a different JSON encoder from its ordinary
/// state files. Read only those known variants, then reuse the migration checks
/// for dates, property names and sections that Swift might otherwise drop.
private struct OldPortableExport: Decodable {
    let version: Int
    let createdAt: Date
    let attachments: [String: Data]

    /// Probe just the settings. Later .NET builds used string enums too, but
    /// still called the schedule result "result" and the ZCode path "zCodePath".
    private struct Origin: Decodable {
        let state: State
        struct State: Decodable { let settings: Settings? }
        struct Settings: Decodable {
            let isOld: Bool
            private enum Keys: String, CodingKey { case zCodePath, vtsPath, language }
            init(from decoder: Decoder) throws {
                let box = try decoder.container(keyedBy: Keys.self)
                isOld = box.contains(.zCodePath) || box.contains(.vtsPath) || (try? box.decode(Int.self, forKey: .language)) != nil
            }
        }
    }

    static func read(_ data: Data) throws -> PortableExport? {
        let decoder = JSONDecoder()
        guard try decoder.decode(Origin.self, from: data).state.settings?.isOld == true else { return nil }
        let exported = try decoder.decode(Self.self, from: data)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let state = root["state"] as? [String: Any] else { throw PortableExportError.wrongPasswordOrDamaged }
        let normalized = try expand(state, at: [])
        var restored = try OldAppState(JSONSerialization.data(withJSONObject: normalized)).state
        // A file from a different computer must not grant access to OBS or
        // ask it to stream or record. Keep the port and display preferences.
        restored.liveStage.obs.enabled = false
        restored.liveStage.obs.password = ""
        restored.liveStage.obs.output = .none
        var result = PortableExport(state: restored, attachments: exported.attachments, createdAt: exported.createdAt)
        result.version = exported.version
        return result
    }

    private static func expand(_ value: Any, at path: [String]) throws -> Any {
        if let choices = fields[path] {
            if let text = value as? String, choices.contains(text) { return text }
            guard let number = value as? NSNumber, type(of: number) != type(of: NSNumber(value: true)),
                  let index = Int(exactly: number), choices.indices.contains(index) else {
                throw PortableExportError.wrongPasswordOrDamaged
            }
            return choices[index]
        }
        if let list = value as? [Any] { return try list.map { try expand($0, at: path) } }
        guard let object = value as? [String: Any] else { return value }
        var output: [String: Any] = [:]
        for (key, item) in object { output[key] = try expand(item, at: path + [key]) }
        return output
    }

    // Raw ordinals belong to the historical C# declarations. Neither the
    // current Swift enum order nor a key such as "kind" alone identifies them.
    private static let attachmentKinds = ["image", "pdf", "text"]
    private static let programs = ["Claude Code", "Codex", "DeepSeek Harness", "Antigravity", "ZCode"]
    private static let memorySources = ["manual", "imported", "proposed"]
    private static let taskStates = ["pending", "running", "reviewing", "fixing", "done", "failed", "disputed"]
    private static let roundStates = ["pending", "executing", "checking", "awaitingAcceptance", "accepted", "changesRequested"]
    private static let changeKinds = ["added", "modified", "deleted"]
    private static let fields: [[String]: [String]] = [
        ["settings", "language"]: ["zh-Hant", "en"],
        ["conversations", "messages", "role"]: ["user", "assistant"],
        ["conversations", "messages", "attachments", "kind"]: attachmentKinds,
        ["conversations", "draftAttachments", "kind"]: attachmentKinds,
        ["members", "executor"]: programs,
        ["members", "memories", "source"]: memorySources,
        ["members", "memoryProposals", "source"]: memorySources,
        ["members", "talkativeness"]: ["quiet", "normal", "chatty"],
        ["members", "portrait", "kind"]: attachmentKinds,
        ["members", "avatar", "kind"]: attachmentKinds,
        ["members", "look", "suggestedExecutor"]: programs,
        ["rooms", "entries", "speaker"]: ["user", "assistant", "system"],
        ["rooms", "entries", "delivery"]: ["completed", "inProgress", "interrupted", "failed"],
        ["rooms", "entries", "images", "attachment", "kind"]: attachmentKinds,
        ["rooms", "lounge", "style"]: ["chat", "meeting"],
        ["rooms", "lounge", "phase"]: ["idle", "talking", "raising", "awaitingHost", "closing", "summarizing", "waitingUser", "paused"],
        ["roundtableTopics", "kind"]: ["review", "candidates", "proposals"],
        ["roundtableTopics", "attachments", "kind"]: attachmentKinds,
        ["roundtableTopics", "status"]: ["preparing", "prepared", "reviewing", "discussing", "conclusion", "confirmed"],
        ["schedules", "action"]: ["reminder", "roomMessage"],
        ["schedules", "kind"]: ["daily", "once", "interval"],
        ["scheduleRuns", "result"]: ["done", "skipped", "failed"],
        ["liveStage", "obs", "output"]: ["none", "record", "stream", "streamAndRecord"],
        ["projectFlows", "reviewLevel"]: ["deep", "standard", "fast"],
        ["projectFlows", "step"]: ["discussion", "leader", "plan", "executing", "acceptance", "completed"],
        ["projectFlows", "plan", "rounds", "status"]: roundStates,
        ["projectFlows", "plan", "rounds", "changes", "kind"]: changeKinds,
        ["projectFlows", "plan", "tasks", "status"]: taskStates,
        ["projectFlows", "plan", "tasks", "failedAt"]: taskStates,
        ["projectFlows", "plan", "tasks", "changes", "kind"]: changeKinds,
        ["projectFlows", "plan", "tasks", "rulings", "verdict"]: ["author", "review"],
        ["projectFlows", "activeRound", "status"]: roundStates,
        ["projectFlows", "activeRound", "changes", "kind"]: changeKinds
    ]
}
