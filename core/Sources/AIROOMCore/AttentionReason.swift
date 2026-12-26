/// Why an item needs the owner. The names come from the owner's own records; a host words the
/// reminder in its interface language.
public enum AttentionReason: Equatable, Sendable {
    case signInUnsupported(members: [String])
    case signInNeeded(members: [String])
    case programMissing(members: [String])
    case memoryProposed(member: String, count: Int, first: String)
    case question(member: String, room: String, text: String)
    case handRaised(room: String)
    case replyUnconfirmed(member: String, room: String)
    case roundtablePrepared(topic: String)
    case conclusionReady(topic: String)
    case planReady(project: String)
    case roundFinished(project: String, round: String)
    case nextRound(project: String)
    case reviewDisputed(project: String, task: String)
    case quotaExhausted(project: String, member: String)
    case quotaRecovered(project: String, member: String)
    case taskUnfinished(project: String)
    case projectStopped(project: String)
    case changesToReview(project: String)
    case runFailed(project: String)

    public var kind: AttentionKind {
        switch self {
        case .signInUnsupported, .signInNeeded: return .login
        case .programMissing: return .missing
        case .question: return .question
        case .replyUnconfirmed, .taskUnfinished, .projectStopped, .runFailed: return .unknown
        case .conclusionReady, .roundFinished, .changesToReview: return .acceptance
        case .memoryProposed, .handRaised, .roundtablePrepared, .planReady, .nextRound,
             .reviewDisputed, .quotaExhausted, .quotaRecovered: return .decision
        }
    }

    /// The reminder in Chinese. Ignored items are saved under this text, so rewording one
    /// brings back everything the owner had ignored.
    public var chinese: (title: String, detail: String) {
        let list = { (members: [String]) in members.joined(separator: "、") }
        switch self {
        case .signInUnsupported(let members):
            return ("\(list(members)) 的登入格式不支援", "AIROOM 目前無法讀取 ZCode 儲存的登入格式，請先在 ZCode 官方 App 使用。")
        case .signInNeeded(let members): return ("\(list(members)) 需要登入", "官方 CLI 尚未登入，成員暫時無法回覆。")
        case .programMissing(let members): return ("\(list(members)) 缺少程式", "找不到官方 CLI，請在設定指定路徑或安裝。")
        case let .memoryProposed(member, count, first): return ("\(member) 提議了 \(count) 條記憶", first)
        case let .question(member, room, text): return ("\(member) 在「\(room)」問你", text)
        case .handRaised(let room): return ("「\(room)」有人舉手", "請點名誰補充，或讓大家等你說話。")
        case let .replyUnconfirmed(member, room): return ("「\(room)」有結果待核對", "\(member) 的回覆沒有確認完成，沒有自動重送。")
        case .roundtablePrepared(let topic): return ("圓桌「\(topic)」準備完成", "大家都交了，可以公開並開始審議。")
        case .conclusionReady(let topic): return ("圓桌「\(topic)」等你確認結論", "會議紀要已整理，請確認結論。")
        case .planReady(let project): return ("專案「\(project)」的方案等你確認", "看過方案後按「確認方案，開工」，或要求修改。")
        case let .roundFinished(project, round): return ("專案「\(project)」：\(round) 等你驗收", "查看成品和改動，選擇通過或駁回。")
        case .nextRound(let project): return ("專案「\(project)」：下一輪等你開始", "按原計劃開始，或要求修改方案。")
        case let .reviewDisputed(project, task): return ("專案「\(project)」：「\(task)」的複核異議等你裁定", "逐條選擇支持作者或維持複核。")
        case let .quotaExhausted(project, member): return ("專案「\(project)」：\(member) 的額度用完了", "可以等恢復、換人接手，其他成員的任務照常進行。")
        case let .quotaRecovered(project, member): return ("專案「\(project)」：\(member) 的額度應該恢復了", "按「接著做」繼續，不會自動重送。")
        case .taskUnfinished(let project): return ("專案「\(project)」有任務沒有完成", "檢查原因後可以繼續，沒有自動重送。")
        case .projectStopped(let project): return ("專案「\(project)」停在半路", "打開專案可以接著做，沒有自動重送。")
        case .changesToReview(let project): return (project, "變更待驗收")
        case .runFailed(let project): return (project, "執行失敗，請檢查結果")
        }
    }

    /// v0.6.0 worded this one reminder in the interface language and saved it that way.
    var olderFingerprint: String? {
        guard case .signInUnsupported(let members) = self else { return nil }
        return "\(kind.rawValue)|\(members.joined(separator: "、")) · Unsupported sign-in format|"
            + "AIROOM can't read the saved ZCode sign-in. Use the official ZCode app for now."
    }
}
