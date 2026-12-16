import AIROOMCore
import Foundation

struct MemberPresentation {
    let language: InterfaceLanguage

    func text(_ report: MemberReport) -> String {
        switch report {
        case .busy:
            return "這位成員正在工作，請先停止。"
        case .failure(let error):
            return error.localizedDescription
        case let .imported(count, disabled):
            return disabled > 0
                ? "已匯入；其中 \(disabled) 條超過啟用上限，先關閉保存，精簡後可再打開。"
                : "已匯入 \(count) 條記憶。"
        case .proposalBlocked:
            return language == .english
                ? "The memory proposal was not written: storage is unavailable. Restore saving and try again."
                : "記憶提議沒有寫入：存檔目前無法使用，請先恢復存檔再試一次。"
        case .nothingToPropose(let member):
            return "\(member) 覺得這個話題沒有需要長期記住的事。"
        case let .proposed(member, count):
            return "\(member) 提議了 \(count) 條記憶，到「成員」頁確認。"
        case .proposalFailed(let error):
            return "記憶提議沒有完成：\(error.localizedDescription)"
        }
    }

    static func notification(_ notice: MemoryProposalNotice) -> (title: String, body: String) {
        ("\(notice.member) 提議了新的記憶", notice.entries.joined(separator: "\n"))
    }

    static func imageFailure(_ failure: AttachmentImportFailure) -> String {
        switch failure {
        case .unreadableOrTooLarge(let limit): "圖片需在 \(limit / 1_048_576) MB 以內。"
        case .unsupportedImage: "只支援 PNG、JPG 或 WebP 圖片。"
        case .storage(let error): error.localizedDescription
        }
    }
}
