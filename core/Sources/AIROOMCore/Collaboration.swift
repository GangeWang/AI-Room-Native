import AIROOMIdentity
import Foundation

/// Persisted user-defined agent cards, separate from the vendor's CLI credentials.
public struct MemberCard: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    /// Who this is. Built-in members keep "Claude Code" / "Codex"; added members get their own.
    public var agent: MemberID
    /// The program this member runs on.
    public var executor: Executor {
        get { savedProgram.executor }
        set {
            guard newValue != .unavailable else { return }
            savedProgram = SavedProgram(newValue)
        }
    }
    /// Keep the original selection on disk even when this build cannot run it.
    private var savedProgram: SavedProgram
    public var executorName: String { savedProgram.name ?? Executor.unavailable.rawValue }
    /// The built-in look this card started from (MemberTemplate.id); nil shows the name's initial.
    public var template: String?
    public var name: String
    public var persona: String
    public var enabled: Bool {
        didSet { if enabled && executor == .unavailable { enabled = false } }
    }
    /// Optional per-person face framing. Nil preserves the pinned original defaults.
    public var avatarCrop: PortraitFaceAnchor?
    /// Long-term memory sent with the persona (entries that are on).
    public var memories: [MemoryEntry]
    /// Suggested by the member from a topic; waiting for the owner to keep or drop.
    public var memoryProposals: [MemoryEntry]
    /// What the member is usually doing in each part of the day, by RoutinePeriod.
    public var routine: [String: String]
    public var quirks: [String]
    public var relations: [MemberRelation]
    public var talkativeness: Talkativeness
    /// How this member addresses the owner; empty means the owner's own name.
    public var userTitle: String
    /// One line shown on the team cards.
    public var motto: String
    /// "#rrggbb"; empty means the built-in color.
    public var color: String
    /// Used when a topic or room doesn't choose; empty follows the CLI's own default.
    public var defaultModel: String
    public var defaultEffort: String
    /// Uploaded artwork in the encrypted attachment store; nil means the built-in art.
    public var portrait: ChatAttachment?
    /// Display size and shift of the portrait in its frame; the image itself is unchanged.
    public var portraitScale: Double?
    public var portraitOffset: PortraitOffset?
    /// A separate uploaded avatar, and its crop; without one the avatar is cut from the portrait.
    public var avatar: ChatAttachment?
    public var avatarImageCrop: PortraitFaceAnchor?
    /// Presentation only: left off the home page and the sidebar.
    public var cardHidden: Bool

    public static let userTitleLimit = 40
    public static let mottoLimit = 80
    public static let personaLimit = 8_000
    public static let portraitScaleRange = 0.6...1.6

    public init(id: UUID = UUID(), agent: MemberID, executor: Executor? = nil, template: String? = nil,
                name: String? = nil, persona: String = "", enabled: Bool = true,
                avatarCrop: PortraitFaceAnchor? = nil) {
        self.id = id
        self.agent = agent
        self.savedProgram = SavedProgram(executor ?? agent.builtInExecutor ?? .claude)
        self.template = template ?? MemberTemplate.builtIn(for: agent)?.id
        self.name = name ?? agent.rawValue
        self.persona = persona
        self.enabled = enabled && executor != .unavailable
        self.avatarCrop = avatarCrop
        memories = []; memoryProposals = []; routine = [:]; quirks = []; relations = []; talkativeness = .normal
        userTitle = ""; motto = ""; color = ""; defaultModel = ""; defaultEffort = ""
        portrait = nil; portraitScale = nil; portraitOffset = nil; avatar = nil; avatarImageCrop = nil; cardHidden = false
    }

    private enum CodingKeys: String, CodingKey {
        case id, agent, template, name, persona, enabled, avatarCrop, memories, memoryProposals, routine, quirks, relations, talkativeness
        case savedProgram = "executor"
        case userTitle, motto, color, defaultModel, defaultEffort, portrait, portraitScale, portraitOffset, avatar, avatarImageCrop, cardHidden
    }

    /// Old encrypted state files do not have avatarCrop; retain default framing.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        agent = try values.decode(MemberID.self, forKey: .agent)
        // Cards saved before members and executors were separated: the id was the executor.
        // A missing key predates program selection. An explicit, unreadable value must
        // never opt a member into a different account, even if the member is built in.
        savedProgram = values.contains(.savedProgram)
            ? try values.decode(SavedProgram.self, forKey: .savedProgram)
            : SavedProgram(agent.builtInExecutor ?? .claude)
        template = (try? values.decodeIfPresent(String.self, forKey: .template)) ?? MemberTemplate.builtIn(for: agent)?.id
        name = try values.decode(String.self, forKey: .name)
        persona = try values.decode(String.self, forKey: .persona)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        if savedProgram.executor == .unavailable { enabled = false }
        avatarCrop = try values.decodeIfPresent(PortraitFaceAnchor.self, forKey: .avatarCrop)
        memories = (try? values.decodeIfPresent([MemoryEntry].self, forKey: .memories)) ?? []
        memoryProposals = (try? values.decodeIfPresent([MemoryEntry].self, forKey: .memoryProposals)) ?? []
        routine = (try? values.decodeIfPresent([String: String].self, forKey: .routine)) ?? [:]
        quirks = (try? values.decodeIfPresent([String].self, forKey: .quirks)) ?? []
        relations = (try? values.decodeIfPresent([MemberRelation].self, forKey: .relations)) ?? []
        talkativeness = (try? values.decodeIfPresent(Talkativeness.self, forKey: .talkativeness)) ?? .normal
        userTitle = (try? values.decodeIfPresent(String.self, forKey: .userTitle)) ?? ""
        motto = (try? values.decodeIfPresent(String.self, forKey: .motto)) ?? ""
        color = (try? values.decodeIfPresent(String.self, forKey: .color)) ?? ""
        defaultModel = (try? values.decodeIfPresent(String.self, forKey: .defaultModel)) ?? ""
        defaultEffort = (try? values.decodeIfPresent(String.self, forKey: .defaultEffort)) ?? ""
        portrait = try? values.decodeIfPresent(ChatAttachment.self, forKey: .portrait)
        portraitScale = try? values.decodeIfPresent(Double.self, forKey: .portraitScale)
        portraitOffset = try? values.decodeIfPresent(PortraitOffset.self, forKey: .portraitOffset)
        avatar = try? values.decodeIfPresent(ChatAttachment.self, forKey: .avatar)
        avatarImageCrop = try? values.decodeIfPresent(PortraitFaceAnchor.self, forKey: .avatarImageCrop)
        cardHidden = (try? values.decodeIfPresent(Bool.self, forKey: .cardHidden)) ?? false
    }

    /// Resetting a persona must not change backend identity, including a future one.
    func resetCard(language: InterfaceLanguage = .zhTW) -> MemberCard {
        var fresh = agent.isBuiltIn ? MemberCard(id: id, agent: agent, executor: executor, enabled: enabled)
            : MemberCard.added(from: look, executor: executor, language: language)
        fresh.id = id
        fresh.agent = agent
        fresh.savedProgram = savedProgram
        fresh.enabled = enabled
        return fresh
    }

    /// What this member calls the owner.
    public func address(ownerName: String) -> String {
        let title = userTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? ownerName : title
    }

    /// Keeps the card's text and framing within bounds; invalid colors fall back to the default.
    public func normalized() -> MemberCard {
        var card = self
        card.name = String(name.prefix(40))
        card.persona = String(persona.prefix(Self.personaLimit))
        card.userTitle = String(userTitle.replacingOccurrences(of: "\n", with: " ").prefix(Self.userTitleLimit))
        card.motto = String(motto.replacingOccurrences(of: "\n", with: " ").prefix(Self.mottoLimit))
        if card.color.range(of: #"^#[0-9a-fA-F]{6}$"#, options: .regularExpression) == nil { card.color = "" }
        card.defaultModel = ModelCatalog.sanitize(defaultModel)
        card.defaultEffort = ModelCatalog.sanitize(defaultEffort)
        if let scale = portraitScale {
            card.portraitScale = scale.isFinite ? min(max(scale, Self.portraitScaleRange.lowerBound), Self.portraitScaleRange.upperBound) : nil
        }
        card.portraitOffset = portraitOffset?.clamped
        return card
    }

    /// Memory and life settings as persona lines (see MemberLife.profile).
    public func profile(team: [MemberCard], ownerName: String) -> String {
        MemberLife.profile(self, team: team, ownerName: ownerName)
    }

    public static var defaults: [MemberCard] { MemberID.builtIn.map { MemberCard(agent: $0) } }

    /// A new member from a template (or blank), with its own id.
    public static func added(from template: MemberTemplate?, executor: Executor, language: InterfaceLanguage = .zhTW) -> MemberCard {
        let blank = language == .english ? "New member" : "新成員"
        var card = MemberCard(agent: .make(), executor: executor, template: template?.id,
                              name: template?.name ?? blank, persona: template?.suggestedPersona(in: language) ?? "")
        if template == nil { card.template = nil }
        card.motto = template?.motto(in: language) ?? ""
        card.color = template?.color ?? ""
        return card
    }

    /// The built-in look, if this card uses one.
    public var look: MemberTemplate? { MemberTemplate.named(template) }
}

/// Portrait shift from its default framing, as fractions of the frame's width and height.
public struct PortraitOffset: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
    public var clamped: PortraitOffset {
        PortraitOffset(x: x.isFinite ? min(max(x, -1), 1) : 0, y: y.isFinite ? min(max(y, -1), 1) : 0)
    }
}

public enum Speaker: String, Codable, Sendable { case user, assistant, system }

/// A streamed reply is never eligible for another model's context until it has
/// completed successfully. Legacy persisted entries decode as completed.
public enum RoomDelivery: String, Codable, Equatable, Sendable {
    case completed, inProgress, interrupted, failed
}

public struct RoomEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var speaker: Speaker
    public var agent: MemberID?
    public var displayName: String
    public var body: String
    public var createdAt: Date
    public var delivery: RoomDelivery
    /// An emoji-only response (body is the emoji).
    public var isReaction: Bool
    /// Meeting minutes written at the end of a meeting.
    public var isMinutes: Bool
    /// An image request to Codex (the owner's message) or its reply.
    public var isImageRequest: Bool
    /// Pictures on this entry: generated images, or references the owner attached to a request.
    public var images: [RoomImage]

    public init(id: UUID = UUID(), speaker: Speaker, agent: MemberID? = nil,
                displayName: String, body: String, createdAt: Date = .now,
                delivery: RoomDelivery = .completed, isReaction: Bool = false, isMinutes: Bool = false,
                isImageRequest: Bool = false, images: [RoomImage] = []) {
        self.id = id; self.speaker = speaker; self.agent = agent
        self.displayName = displayName; self.body = body
        self.createdAt = createdAt; self.delivery = delivery
        self.isReaction = isReaction; self.isMinutes = isMinutes
        self.isImageRequest = isImageRequest; self.images = images
    }

    private enum CodingKeys: String, CodingKey {
        case id, speaker, agent, displayName, body, createdAt, delivery, isReaction, isMinutes, isImageRequest, images
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        speaker = try values.decode(Speaker.self, forKey: .speaker)
        agent = try values.decodeIfPresent(MemberID.self, forKey: .agent)
        displayName = try values.decode(String.self, forKey: .displayName)
        body = try values.decode(String.self, forKey: .body)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        isReaction = try values.decodeIfPresent(Bool.self, forKey: .isReaction) ?? false
        isMinutes = try values.decodeIfPresent(Bool.self, forKey: .isMinutes) ?? false
        isImageRequest = try values.decodeIfPresent(Bool.self, forKey: .isImageRequest) ?? false
        images = (try? values.decodeIfPresent([RoomImage].self, forKey: .images)) ?? []
        if let stored = try values.decodeIfPresent(RoomDelivery.self, forKey: .delivery) {
            delivery = stored
        } else {
            // Earlier app versions stored an unfinished/failed response as
            // display text with no status. Do not mistake those placeholders
            // for trustworthy model output during migration.
            let marker = body.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let incomplete = ["執行中", "running…", "running...", "結果待核對", "result needs verification"]
            delivery = speaker == .assistant && incomplete.contains(where: { marker.hasPrefix($0) })
                ? .interrupted : .completed
        }
    }
}

public struct TeamRoom: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var entries: [RoomEntry]
    public var participants: [MemberID]
    public var updatedAt: Date
    public var lounge: LoungeState
    /// Compressed context: prompts use this summary plus entries after `summaryThroughEntryID`.
    public var summary: String
    public var summaryThroughEntryID: UUID?
    /// Summary of the previous topic, carried into this one when it was opened.
    public var carriedSummary: String
    /// Set for a roundtable's deliberation room, which is hidden from the lounge.
    public var roundtableID: UUID?
    /// Material every member should know (roundtable versions, issue list), outside the transcript.
    public var briefing: String
    /// Set for a project room: members may read (never edit) a copy of this folder.
    public var projectID: UUID?
    public var readFolder: String
    /// Each member's own CLI conversation in this room, and the last entry it has seen.
    public var sessions: [String: RoomSession]
    /// The AI live show's own room (the 直播間), kept apart from the lounge topics.
    public var isLiveRoom: Bool

    public static let defaultTitle = AppName.lounge.rawValue

    public init(id: UUID = UUID(), title: String = Self.defaultTitle, entries: [RoomEntry] = [], participants: [MemberID] = MemberID.builtIn,
                updatedAt: Date = .now, lounge: LoungeState = LoungeState(), summary: String = "",
                summaryThroughEntryID: UUID? = nil, carriedSummary: String = "",
                roundtableID: UUID? = nil, briefing: String = "", projectID: UUID? = nil, readFolder: String = "",
                isLiveRoom: Bool = false) {
        self.id = id; self.title = title; self.entries = entries; self.participants = participants; self.updatedAt = updatedAt
        self.lounge = lounge; self.summary = summary; self.summaryThroughEntryID = summaryThroughEntryID
        self.carriedSummary = carriedSummary
        self.roundtableID = roundtableID
        self.briefing = briefing
        self.projectID = projectID
        self.readFolder = readFolder
        self.sessions = [:]
        self.isLiveRoom = isLiveRoom
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, entries, participants, updatedAt, lounge, summary, summaryThroughEntryID, carriedSummary,
             roundtableID, briefing, projectID, readFolder, sessions, isLiveRoom
    }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        title = try box.decode(String.self, forKey: .title)
        entries = try box.decode([RoomEntry].self, forKey: .entries)
        participants = try box.decode([MemberID].self, forKey: .participants)
        updatedAt = try box.decode(Date.self, forKey: .updatedAt)
        lounge = try box.decodeIfPresent(LoungeState.self, forKey: .lounge) ?? LoungeState()
        summary = try box.decodeIfPresent(String.self, forKey: .summary) ?? ""
        summaryThroughEntryID = try box.decodeIfPresent(UUID.self, forKey: .summaryThroughEntryID)
        carriedSummary = try box.decodeIfPresent(String.self, forKey: .carriedSummary) ?? ""
        roundtableID = try box.decodeIfPresent(UUID.self, forKey: .roundtableID)
        briefing = try box.decodeIfPresent(String.self, forKey: .briefing) ?? ""
        projectID = try box.decodeIfPresent(UUID.self, forKey: .projectID)
        readFolder = try box.decodeIfPresent(String.self, forKey: .readFolder) ?? ""
        sessions = (try? box.decodeIfPresent([String: RoomSession].self, forKey: .sessions)) ?? [:]
        // Saved before the live room existed: every room was a lounge, roundtable or project room.
        isLiveRoom = try box.decodeIfPresent(Bool.self, forKey: .isLiveRoom) ?? false
    }

    /// Hidden from the lounge: roundtable, project and live rooms live in their own pages.
    public var isLounge: Bool { roundtableID == nil && projectID == nil && !isLiveRoom }

    /// Replies still streaming when the state was loaded (after a relaunch, a
    /// restore or an import) can never finish. Each is marked interrupted, so
    /// it neither spins in the room nor reaches another member's context.
    public static func interruptUnfinishedReplies(in rooms: inout [TeamRoom], reason: String) {
        for roomIndex in rooms.indices {
            for entryIndex in rooms[roomIndex].entries.indices
                where rooms[roomIndex].entries[entryIndex].delivery == .inProgress {
                rooms[roomIndex].entries[entryIndex].delivery = .interrupted
                rooms[roomIndex].entries[entryIndex].body = RuntimeNote.replyInterrupted.text(reason)
            }
        }
    }
}

public enum ProjectPhase: String, Codable, Sendable {
    case draft, executing, reviewing, accepted, rejected, failed
}

public struct ProjectRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var originalFolder: String
    public var task: String
    public var agent: MemberID
    public var phase: ProjectPhase
    public var report: String
    public var reviewNotes: String?
    public var createdAt: Date
    public init(id: UUID = UUID(), title: String, originalFolder: String, task: String = "", agent: MemberID = .codex, phase: ProjectPhase = .draft, report: String = "", reviewNotes: String? = nil, createdAt: Date = .now) {
        self.id = id; self.title = title; self.originalFolder = originalFolder; self.task = task; self.agent = agent; self.phase = phase; self.report = report; self.reviewNotes = reviewNotes; self.createdAt = createdAt
    }
}

public struct StoredRoundtable: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var question: String
    public var results: [RoundtableResult]
    public var createdAt: Date
    public var reviews: [CandidateReview]
    public var adopted: MemberID?
    public var handoffProjectID: UUID?
    public init(id: UUID = UUID(), question: String, results: [RoundtableResult],
                createdAt: Date = .now, reviews: [CandidateReview] = [],
                adopted: MemberID? = nil, handoffProjectID: UUID? = nil) {
        self.id = id; self.question = question; self.results = results
        self.createdAt = createdAt; self.reviews = reviews
        self.adopted = adopted; self.handoffProjectID = handoffProjectID
    }
    private enum CodingKeys: String, CodingKey {
        case id, question, results, createdAt, reviews, adopted, handoffProjectID
    }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(UUID.self, forKey: .id)
        question = try box.decode(String.self, forKey: .question)
        results = try box.decode([RoundtableResult].self, forKey: .results)
        createdAt = try box.decode(Date.self, forKey: .createdAt)
        reviews = try box.decodeIfPresent([CandidateReview].self, forKey: .reviews) ?? []
        adopted = try box.decodeIfPresent(MemberID.self, forKey: .adopted)
        handoffProjectID = try box.decodeIfPresent(UUID.self, forKey: .handoffProjectID)
    }
}

/// An immutable transcript snapshot is sent independently to each official CLI.
/// It is NOT a shared vendor-side session: each model receives the same selected
/// room history as explicitly attributed, untrusted text.
public struct SharedContextSnapshot: Equatable, Sendable {
    public let entries: [RoomEntry]
    public let omittedEntries: Int
    public let transcript: String

    public var includedCount: Int { entries.count }
}

public enum RoomPromptBuilder {
    /// A hard cap avoids the CLI's 30k character input ceiling and runaway costs.
    /// Most recent *completed* entries take priority; failures, drafts, and system
    /// notifications cannot be mistaken for another agent's genuine reply.
    public static func snapshot(room: TeamRoom, maxEntries: Int = 48,
                                maxCharacters: Int = 22_000,
                                perEntryLimit: Int = 4_000,
                                language: InterfaceLanguage = .zhTW) -> SharedContextSnapshot {
        let eligible = room.entries.filter {
            ($0.speaker == .user || $0.speaker == .assistant) &&
            $0.delivery == .completed &&
            !$0.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let limit = max(0, min(maxCharacters, 26_000))
        let countLimit = max(0, maxEntries)
        let entryLimit = max(0, min(perEntryLimit, limit))
        var chosen: [(RoomEntry, String)] = []
        var used = 0
        for entry in eligible.reversed() {
            guard chosen.count < countLimit else { break }
            // Preserve the entire latest user input (bounded to 8k by the
            // workbench) before spending the context budget on older turns.
            let size = entry.speaker == .user && chosen.isEmpty
                ? min(limit, max(entryLimit, 8_000)) : entryLimit
            // Pictures themselves aren't sent; members only learn one was posted.
            let pictures = entry.images.isEmpty ? "" : (entry.speaker == .user
                ? "\n（附了 \(entry.images.count) 張參考圖片）"
                : "\n（畫了 \(entry.images.count) 張圖片\(entry.images.compactMap(\.revisedPrompt).first.map { "，內容：\(String($0.prefix(300)))" } ?? "")）")
            let body = String(entry.body.prefix(size)) + pictures
            let kind = entry.speaker == .user ? (language == .english ? "USER" : "使用者") : "AI"
            let label = entry.speaker == .user ? "\(kind) [\(entry.displayName.prefix(40))]" : "\(kind) [\(entry.agent?.rawValue ?? "unknown") / \(entry.displayName)]"
            let formatted = entry.isReaction ? "[\(label)]（用表情回應：\(body)）" : "[\(label)]\n\(body)"
            if used + formatted.count + 2 > limit {
                // Preserve the newest messages rather than skipping them for
                // older short messages, which would distort chronology.
                if chosen.isEmpty && limit > label.count + 10 {
                    let available = max(0, limit - label.count - 4)
                    let short = String(body.suffix(available))
                    chosen.append((entry, "[\(label)]\n\(short)"))
                }
                break
            }
            chosen.append((entry, formatted))
            used += formatted.count + 2
        }
        let ordered = chosen.reversed()
        return SharedContextSnapshot(entries: ordered.map { $0.0 },
                                     omittedEntries: eligible.count - chosen.count,
                                     transcript: ordered.map { $0.1 }.joined(separator: "\n\n"))
    }
}

public struct RoomSession: Codable, Equatable, Sendable {
    public var id: String
    /// The newest room entry this member's CLI conversation already contains.
    public var through: UUID
    /// Fingerprint of the persona and memory that conversation was last given.
    public var profile: String?
    public init(id: String, through: UUID, profile: String? = nil) { self.id = id; self.through = through; self.profile = profile }
}
