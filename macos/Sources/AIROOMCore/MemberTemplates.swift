import Foundation

/// A ready-made look for a member (upstream's 形象模板): name, motto, color
/// and built-in artwork. A template only fills in the card; which program the
/// member runs on is chosen separately and can be changed later.
public struct MemberTemplate: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let motto: String
    private let englishMotto: String
    /// "#rrggbb".
    public let color: String
    /// Bundled artwork; nil shows the name's first letter until a portrait is uploaded.
    public let art: String?
    /// Where the face sits in the artwork, as fractions of it.
    public let face: PortraitFaceAnchor
    /// The program this character is meant for when AIROOM doesn't run it yet
    /// (e.g. "DeepSeek"); until then the member runs on Claude Code or Codex.
    public let plannedProgram: String?
    public let suggestedExecutor: Executor

    public var suggestedPersona: String? { suggestedPersona(in: .zhTW) }

    /// Used only on creation, an explicit reset, or when requested on an empty card.
    public func suggestedPersona(in language: InterfaceLanguage) -> String? {
        guard id == "gemini" else { return nil }
        if language == .english {
            return "I like finding clues in small details, above all by comparing charts with the text around them. I keep a light tone, and when someone sees it differently I ask with curiosity, “Where did you see that?” I separate what I saw from what I guessed, and I say so when something was not clear to me."
        }
        return "我喜歡從小細節裡發現線索，尤其愛對照圖表和文字。說話輕快，遇到不同看法時，會好奇地問一句「你是從哪裡看出來的？」我會分清楚自己看到了什麼、猜到了什麼，沒看清楚的地方也會坦白說。"
    }

    public func motto(in language: InterfaceLanguage) -> String { language == .english ? englishMotto : motto }

    /// The template whose untouched introduction this is, in either language.
    package static func introduced(by motto: String) -> MemberTemplate? {
        all.first { $0.motto == motto || $0.englishMotto == motto }
    }

    /// Faces: offAice/src/renderer/members.tsx, BUILTIN_ART (pinned upstream artwork).
    public static let all: [MemberTemplate] = [
        MemberTemplate(id: "claudia", name: "Claudia", motto: "先弄懂你要什麼，再動手。",
                       englishMotto: "Understand what you need first, then get to work.", color: "#d9692f",
                       art: "claudia.webp", face: PortraitFaceAnchor(x: 0.500, y: 0.123, zoom: 3.6),
                       plannedProgram: nil, suggestedExecutor: .claude),
        MemberTemplate(id: "gptia", name: "GPTia", motto: "需求丟過來，程式我寫給你。",
                       englishMotto: "Hand me the requirements and I’ll write the code.", color: "#7b6fd6",
                       art: "gptia.webp", face: PortraitFaceAnchor(x: 0.487, y: 0.113, zoom: 3.6),
                       plannedProgram: nil, suggestedExecutor: .codex),
        MemberTemplate(id: "deepseek", name: "DS", motto: "好的，這件交給我！",
                       englishMotto: "Got it. Leave this one to me!", color: "#3c66d9",
                       art: "ds.webp", face: PortraitFaceAnchor(x: 0.533, y: 0.118, zoom: 3.3),
                       plannedProgram: nil, suggestedExecutor: .deepseek),
        MemberTemplate(id: "gemini", name: "Gemini", motto: "圖片、PDF 都拿來，我一起看。",
                       englishMotto: "Bring the images and PDFs. I’ll read them together.", color: "#a35bdb",
                       art: "gemini.webp", face: PortraitFaceAnchor(x: 0.490, y: 0.128, zoom: 3.6),
                       plannedProgram: nil, suggestedExecutor: .antigravity),
        MemberTemplate(id: "kimi", name: "Kimi", motto: "長篇資料交給我，讀完再說。",
                       englishMotto: "Give me the long documents. I’ll read them through first.", color: "#2f8f86",
                       art: "kimi.webp", face: PortraitFaceAnchor(x: 0.525, y: 0.150, zoom: 3.4), plannedProgram: "Kimi CLI", suggestedExecutor: .claude),
        MemberTemplate(id: "glm", name: "GLM", motto: "先列好步驟，再一步步做完。",
                       englishMotto: "List the steps first, then finish them one by one.", color: "#3d8b4f",
                       art: "glm.jpg", face: PortraitFaceAnchor(x: 0.540, y: 0.185, zoom: 3.4), plannedProgram: nil, suggestedExecutor: .zcode),
    ]

    /// Framing for an uploaded portrait with no known face position.
    public static let initialFace = PortraitFaceAnchor(x: 0.5, y: 0.15, zoom: 3)

    public static func named(_ id: String?) -> MemberTemplate? {
        guard let id else { return nil }
        return all.first { $0.id == id }
    }

    /// The look the two built-in members have always had.
    public static func builtIn(for member: MemberID) -> MemberTemplate? {
        switch member {
        case .claude: return named("claudia")
        case .codex: return named("gptia")
        default: return nil
        }
    }
}
