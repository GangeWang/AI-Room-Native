import AIROOMIdentity
import Foundation

public enum MessageRole: String, Codable, Sendable { case user, assistant }

public struct ChatMessage: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var role: MessageRole
    public var body: String
    public var createdAt: Date
    public var attachments: [ChatAttachment]
    /// The model the CLI actually reported for this reply.
    public var modelUsed: String?
    /// How the reply ended. Nil in archives saved before it was recorded, and for the owner's messages.
    public var delivery: RoomDelivery?

    // Interrupted output and local failure text are visible to the owner, but
    // they are not an answer that the Windows app can quote back to a member.
    var isUnconfirmedReply: Bool {
        #if os(Windows)
        return role == .assistant && delivery != nil && delivery != .completed
        #else
        return false
        #endif
    }

    var belongsInHistory: Bool { !body.isEmpty && !isUnconfirmedReply }

    public init(id: UUID = UUID(), role: MessageRole, body: String, createdAt: Date = .now,
                attachments: [ChatAttachment] = [], modelUsed: String? = nil, delivery: RoomDelivery? = nil) {
        self.id = id
        self.role = role
        self.body = body
        self.createdAt = createdAt
        self.attachments = attachments
        self.modelUsed = modelUsed
        self.delivery = delivery
    }

    private enum CodingKeys: String, CodingKey { case id, role, body, createdAt, attachments, modelUsed, delivery }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        role = try box.decode(MessageRole.self, forKey: .role)
        body = try box.decode(String.self, forKey: .body)
        createdAt = try box.decode(Date.self, forKey: .createdAt)
        attachments = try box.decodeIfPresent([ChatAttachment].self, forKey: .attachments) ?? []
        modelUsed = try box.decodeIfPresent(String.self, forKey: .modelUsed)
        // Keep older messages readable even if a future delivery status is unknown.
        delivery = (try? box.decodeIfPresent(RoomDelivery.self, forKey: .delivery)) ?? nil
    }
}

/// One member-desk topic. Each member has one open topic; "new topic"
/// archives it, and any archived topic can be reopened later.
public struct Conversation: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var agent: MemberID
    public var title: String
    public var messages: [ChatMessage]
    public var updatedAt: Date
    public var archived: Bool
    /// True once the user typed a title; auto-naming then leaves it alone.
    public var titleLocked: Bool
    /// Empty means the CLI's default model / effort.
    public var model: String
    public var effort: String
    public var draft: String
    public var draftAttachments: [ChatAttachment]
    /// Folder this topic works on. Empty = the member's personal folder
    /// (edited in place); otherwise a task copy of this folder is edited.
    public var workFolder: String
    /// The CLI conversation this topic continues, and the last reply it already contains.
    public var sessionID: String?
    public var sessionThrough: UUID?
    /// Only a live CLI session remembers an undone edit. In contrast, an
    /// owner's keep decision must also reach a fresh session until it answers.
    private var continuationNotes: [String]
    private var retainedFileNotes: [String]?
    var notesForNewSession: [String] { retainedFileNotes ?? [] }
    public var sessionNotes: [String] {
        get { notesForNewSession + continuationNotes }
        set {
            // Existing clients may still append an untyped continuation note.
            // Do not turn the decisions they left in place into one-shot notes.
            let kept = notesForNewSession
            if newValue.starts(with: kept) {
                continuationNotes = Array(newValue.dropFirst(kept.count))
            } else {
                continuationNotes = newValue
                retainedFileNotes = nil
            }
        }
    }

    mutating func noteRetainedFiles(_ note: String) {
        retainedFileNotes = notesForNewSession + [DeletionReview.excerpt(note)]
    }

    mutating func noteUndo(_ note: String) { continuationNotes.append(note) }

    mutating func consumeContinuationNotes() { continuationNotes.removeAll() }

    /// Fingerprint of the persona and memory that conversation was last given.
    public var sessionProfile: String?

    public init(id: UUID = UUID(), agent: MemberID, title: String = TopicNaming.defaultTitle,
                messages: [ChatMessage] = [], updatedAt: Date = .now, archived: Bool = false,
                titleLocked: Bool = false, model: String = "", effort: String = "",
                draft: String = "", draftAttachments: [ChatAttachment] = [], workFolder: String = "") {
        self.id = id
        self.agent = agent
        self.title = title
        self.messages = messages
        self.updatedAt = updatedAt
        self.archived = archived
        self.titleLocked = titleLocked
        self.model = model
        self.effort = effort
        self.draft = draft
        self.draftAttachments = draftAttachments
        self.workFolder = workFolder
        self.sessionID = nil
        self.sessionThrough = nil
        self.continuationNotes = []
        self.sessionProfile = nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, agent, title, messages, updatedAt, archived, titleLocked, model, effort, draft, draftAttachments, workFolder,
             sessionID, sessionThrough, continuationNotes = "sessionNotes", retainedFileNotes, sessionProfile
    }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        agent = try box.decode(MemberID.self, forKey: .agent)
        title = try box.decode(String.self, forKey: .title)
        messages = try box.decode([ChatMessage].self, forKey: .messages)
        updatedAt = try box.decode(Date.self, forKey: .updatedAt)
        archived = try box.decodeIfPresent(Bool.self, forKey: .archived) ?? false
        titleLocked = try box.decodeIfPresent(Bool.self, forKey: .titleLocked) ?? false
        model = try box.decodeIfPresent(String.self, forKey: .model) ?? ""
        effort = try box.decodeIfPresent(String.self, forKey: .effort) ?? ""
        draft = try box.decodeIfPresent(String.self, forKey: .draft) ?? ""
        draftAttachments = try box.decodeIfPresent([ChatAttachment].self, forKey: .draftAttachments) ?? []
        workFolder = try box.decodeIfPresent(String.self, forKey: .workFolder) ?? ""
        sessionID = try box.decodeIfPresent(String.self, forKey: .sessionID)
        sessionThrough = try box.decodeIfPresent(UUID.self, forKey: .sessionThrough)
        continuationNotes = try box.decodeIfPresent([String].self, forKey: .continuationNotes) ?? []
        retainedFileNotes = try box.decodeIfPresent([String].self, forKey: .retainedFileNotes)
        // Early #469 builds mixed both kinds in sessionNotes. Recognize only
        // their two saved keep headers during migration, never UI text at send time.
        if retainedFileNotes == nil {
            let kept = continuationNotes.filter(Self.legacyKeepNote)
            if !kept.isEmpty {
                retainedFileNotes = kept
                continuationNotes.removeAll(where: Self.legacyKeepNote)
            }
        }
        sessionProfile = try box.decodeIfPresent(String.self, forKey: .sessionProfile)
    }

    private static func legacyKeepNote(_ text: String) -> Bool {
        text.hasPrefix("實際結果以此為準。已保留 ") || text.hasPrefix("Actual result overrides earlier reports. Kept ")
    }

    /// Continue the CLI conversation only when nothing happened since its last reply.
    public var canContinueSession: Bool {
        sessionID != nil && sessionThrough != nil && messages.last?.id == sessionThrough
            && messages.last?.isUnconfirmedReply != true
    }

    package var hasReplyForMemories: Bool {
        messages.contains { $0.role == .assistant && $0.belongsInHistory }
    }
}

public struct RoundtableResult: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var agent: MemberID
    public var text: String
    public var error: String?

    public init(id: UUID = UUID(), agent: MemberID, text: String = "", error: String? = nil) {
        self.id = id
        self.agent = agent
        self.text = text
        self.error = error
    }
}

public enum PromptBuilder {
    /// MVP uses fresh read-only CLI executions, so explicit prior turns preserve conversational context.
    /// This is not a native CLI session resume and can consume more tokens.
    public static func build(history: [ChatMessage], newQuestion: String, maxTurns: Int = 8,
                             language: InterfaceLanguage = .zhTW, canWrite: Bool = false, userName: String = "",
                             persona: String = "", profile: String = "") -> String {
        let tail = Array(history.suffix(max(0, maxTurns * 2)))
        let access = canWrite
            ? (language == .english
               ? "You may read and edit files in the current working folder when the request calls for it. Only change files inside this folder; never touch other paths. Summarise what you changed."
               : "需要時可以讀取並修改目前工作資料夾裡的檔案。只修改這個資料夾內的檔案，絕對不要動其他路徑。完成後簡述改了什麼。")
            : (language == .english ? "This is a read-only conversation. Do not modify files or execute changes."
               : "本次是唯讀對話，不要修改檔案或執行變更。")
        var lines = language == .english
            ? ["You are a member of the user's AIROOM team, working with them at your desk (your name and persona follow below). Here is recent conversation history. Reply in English unless the user asks otherwise.", access]
            : ["你是使用者在 AIROOM 工位的成員（你的名字與人物設定在下方）。以下是本工作台保存的近期對話。請使用繁體中文回覆，除非使用者另有要求。", access]
        let name = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty {
            lines.append(language == .english ? "Address the user as \(name)." : "請稱呼使用者為「\(name)」。")
        }
        let persona = persona.trimmingCharacters(in: .whitespacesAndNewlines)
        if !persona.isEmpty {
            lines.append((language == .english ? "Your persona: " : "你的人物設定：") + String(persona.prefix(1_500)))
        }
        if !profile.isEmpty { lines.append(profile) }
        for message in tail where !message.body.isEmpty {
            let name = language == .english
                ? (message.role == .user ? "User" : "Assistant")
                : (message.role == .user ? "使用者" : "助理")
            let files = message.attachments.isEmpty ? "" : " [附件：\(message.attachments.map(\.fileName).joined(separator: "、"))]"
            lines.append("\(name): \(message.body)\(files)")
        }
        lines.append("\(language == .english ? "User" : "使用者")：\(newQuestion)")
        return lines.joined(separator: "\n\n")
    }
}
