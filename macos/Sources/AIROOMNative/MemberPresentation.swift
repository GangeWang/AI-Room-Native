import AIROOMCore
import Foundation

struct MemberPresentation: BilingualPresentation {
    let language: InterfaceLanguage

    func talkativeness(_ value: Talkativeness) -> String {
        guard language == .english else { return value.title }
        switch value {
        case .quiet: return "Quiet"
        case .normal: return "Normal"
        case .chatty: return "Chatty"
        }
    }

    func source(_ value: MemorySource) -> String {
        guard language == .english else { return value.title }
        switch value {
        case .manual: return "Manual"
        case .imported: return "Imported"
        case .proposed: return "Member suggestion"
        }
    }

    func routine(_ period: RoutinePeriod) -> (title: String, example: String) {
        guard language == .english else { return (period.title, period.example) }
        switch period {
        case .morning: return ("Morning", "Make tea and catch up on the news")
        case .day: return ("Daytime", "Focus on work and take breaks to stretch")
        case .evening: return ("Evening", "Organize today's notes")
        case .night: return ("Night", "Go to bed or curl up with a book")
        }
    }

    func text(_ report: MemberReport) -> String {
        switch report {
        case .busy:
            return pick("這位成員正在工作，請先停止。", "This member is busy. Stop their work first.")
        case .failure(let error):
            return error.localizedDescription
        case let .imported(count, disabled):
            return disabled > 0
                ? pick("已匯入；其中 \(disabled) 條超過啟用上限，先關閉保存，精簡後可再打開。", "Import complete. Disabled entries over the active limit: \(disabled). Shorten them before enabling them again.")
                : pick("已匯入 \(count) 條記憶。", "Memories imported: \(count).")
        case .proposalBlocked:
            return language == .english
                ? "The memory proposal was not written: storage is unavailable. Restore saving and try again."
                : "記憶提議沒有寫入：存檔目前無法使用，請先恢復存檔再試一次。"
        case .nothingToPropose(let member):
            return pick("\(member) 覺得這個話題沒有需要長期記住的事。", "\(member) found no long-term memories to keep from this topic.")
        case let .proposed(member, count):
            return pick("\(member) 提議了 \(count) 條記憶，到「成員」頁確認。", "\(member) suggested new memories (\(count)). Review them in Members.")
        case .proposalFailed(let error):
            return pick("記憶提議沒有完成：\(error.localizedDescription)", "Could not finish the memory proposal: \(error.localizedDescription)")
        }
    }

    func notification(_ notice: MemoryProposalNotice) -> (title: String, body: String) {
        (pick("\(notice.member) 提議了新的記憶", "\(notice.member) suggested new memories"), notice.entries.joined(separator: "\n"))
    }

    func imageFailure(_ failure: AttachmentImportFailure) -> String {
        switch failure {
        case .unreadableOrTooLarge(let limit): pick("圖片需在 \(limit / 1_048_576) MB 以內。", "Images must be \(limit / 1_048_576) MB or smaller.")
        case .unsupportedImage: pick("只支援 PNG、JPG 或 WebP 圖片。", "Only PNG, JPG and WebP images are supported.")
        case .storage(let error): error.localizedDescription
        }
    }
}

extension MemberCard {
    func unavailableNotice(in language: InterfaceLanguage) -> String {
        let name = String(executorName.prefix(80))
        return language == .english
            ? "This version cannot run “\(name)”. The member is paused. Update AI Room or choose another program on the member card, then enable the member."
            : "此版本不支援「\(name)」，已暫停這位成員。請更新 AI Room 或到人物卡選擇其他程式，再啟用成員。"
    }
}
