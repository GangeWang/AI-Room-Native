import Foundation

/// The official program a member runs on. Several members may share one.
public enum Executor: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case claude = "Claude Code"
    case codex = "Codex"
    case deepseek = "DeepSeek Harness"
    case antigravity = "Antigravity"
    case zcode = "ZCode"
    /// An unsupported saved selection. Never offered as a runnable program.
    case unavailable = "Unavailable"

    public static let allCases: [Executor] = [.claude, .codex, .deepseek, .antigravity, .zcode]

    public var id: String { rawValue }
    public var executableName: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .deepseek: return "dsh"
        case .antigravity: return "agy"
        case .zcode: return "zcode"
        case .unavailable: return ""
        }
    }
    /// Whether images and files can be sent; the others get text only.
    public var acceptsFiles: Bool {
        switch self {
        case .claude, .codex, .antigravity, .zcode: return true
        case .deepseek, .unavailable: return false
        }
    }
    /// Whether signing in happens in the program's own desktop app instead of a terminal login.
    public var signsInInDesktopApp: Bool {
        switch self {
        case .deepseek, .zcode: return true // DeepSeek Harness keeps its API key in its own settings.
        case .claude, .codex, .antigravity, .unavailable: return false
        }
    }
    public var symbol: String {
        switch self {
        case .claude: return "brain.head.profile"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .deepseek: return "fish"
        case .antigravity: return "sparkles"
        case .zcode: return "bolt.horizontal"
        case .unavailable: return "questionmark.square"
        }
    }
}

/// Who a member is, independent of the program they run on. The two
/// built-in members keep the ids they always had ("Claude Code", "Codex"),
/// so state saved before members and executors were separated reads unchanged.
public struct MemberID: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }

    public static let claude = MemberID(rawValue: Executor.claude.rawValue)
    public static let codex = MemberID(rawValue: Executor.codex.rawValue)
    public static let builtIn: [MemberID] = [.claude, .codex]

    /// A fresh id for an added member, short enough to use as its handle.
    public static func make() -> MemberID {
        MemberID(rawValue: "m-" + UUID().uuidString.prefix(6).lowercased())
    }

    public var id: String { rawValue }
    public var isBuiltIn: Bool { MemberID.builtIn.contains(self) }
    /// The key used in prompts, plans and folder names: "claude" / "codex"
    /// for the built-in members, as before; the id itself for added members.
    public var handle: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        default: return rawValue
        }
    }
    /// Words that name this member besides the card's name: the id and handle,
    /// and "Claude" / "Codex" for the built-in members.
    public var aliases: [String] {
        switch self {
        case .claude: return [rawValue, handle, "Claude"]
        case .codex: return [rawValue, handle]
        default: return [rawValue]
        }
    }
    /// What the built-in members always ran on; added members say so on their card.
    public var builtInExecutor: Executor? {
        switch self {
        case .claude: return .claude
        case .codex: return .codex
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }
    public func encode(to encoder: Encoder) throws {
        var box = encoder.singleValueContainer()
        try box.encode(rawValue)
    }
}

public enum InterfaceLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case zhTW = "zh-Hant"
    case english = "en"
    public var id: String { rawValue }
    public var title: String { self == .zhTW ? "繁體中文" : "English" }
}
