import AIROOMCore
import AIROOMPresentation
import Foundation

/// Presentation only. Room entries, model input and saved schedule history never pass through here.
package struct RoomPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    private func shared(_ key: String) -> String {
        LocalizedUI.text(key, language: language)
    }

    package func text(_ report: RoomReport) -> String {
        switch report {
        case .rejected(let reason):
            return rejection(reason)
        case let .reminder(name, text):
            return pick("排程提醒 · \(name)：\(text)", "Reminder · \(name): \(text)")
        case .failure(let error):
            return failure(error)
        case .scheduleSaveFailed(let error):
            return "\(pick("排程未儲存", "Schedule not saved")) · \(failure(error))"
        case .imageSaveFailed(let error):
            return "\(shared("無法儲存本機對話紀錄")) · \(failure(error))"
        case .imageCleanupFailed(let remaining):
            return "\(shared("無法清除本次新增的附件")) · \(remaining.joined(separator: ", "))"
        case let .roundtableSaveFailed(error, remaining):
            let problem = "\(shared("無法儲存本機對話紀錄")): \(failure(error))"
            guard !remaining.isEmpty else { return problem }
            return "\(problem)\n\(shared("無法清除本次新增的附件")): \(remaining.joined(separator: ", "))"
        case .summaryFailed(let error):
            return pick("摘要沒有完成: \(failure(error))", "Could not finish the summary: \(failure(error))")
        case let .memberChatFailed(member, cause):
            return pick("\(member) 的日常發言沒有完成：\(failure(cause))", "\(member) could not finish the chat message: \(failure(cause))")
        }
    }

    private func rejection(_ reason: RoomRejection) -> String {
        switch reason {
        case .meetingInProgress:
            return pick("會議正在進行，請等這一輪結束或按停止。", "A meeting is in progress. Wait for this round to finish or click Stop.")
        case .invalidRoomMessage:
            return pick("共用對話室每則訊息需介於 1 至 8,000 字。", "Enter a room message of 1 to 8,000 characters.")
        case .noEnabledMember:
            return shared("請先啟用至少一位成員")
        case .unreadableReference:
            return pick("無法讀取參考圖片，請確認檔案存在且可讀取。",
                        "Cannot read the reference image. Check that the file exists and is readable.")
        case .oversizedReference(let bytes):
            let size = bytes / 1_048_576
            return pick("參考圖片需在 \(size) MB 以內。", "Reference images must be \(size) MB or smaller.")
        case .unsupportedReference:
            return pick("參考圖片只支援 PNG、JPG 或 WebP。", "Reference images must be PNG, JPG or WebP.")
        case .memoryOnlySchedule:
            return pick("目前只在記憶體中編輯，無法建立或修改排程。",
                        "Schedules cannot be created or edited in memory-only mode.")
        case .unavailableSchedule:
            return pick("存檔暫時無法使用，無法變更排程。", "Saving is unavailable. Schedules cannot be changed.")
        case .invalidSchedule:
            return pick("請填寫有效的排程名稱、時間與內容（最多 8000 字）。",
                        "Enter a valid schedule name, time and message (up to 8,000 characters).")
        case .pastSchedule:
            return pick("一次性排程要選未來的時間。", "Choose a future time for a one-time schedule.")
        case .missingSchedule:
            return pick("找不到原排程，請重新選取。", "The original schedule is missing. Select a schedule again.")
        case .scheduleRefused(let name):
            return pick("房間未接收排程「\(name)」，請確認有成員可回覆。",
                        "The room did not accept “\(name)”. Check that a participant is enabled.")
        case .missingMaterial:
            return pick("請寫下材料或要求。", "Enter material or instructions.")
        case .materialTooLong(let limit):
            let count = limit.formatted(.number.locale(Locale(identifier: "en_US")))
            return pick("材料超過 \(count) 字，請縮短後再開始。",
                        "Material exceeds \(count) characters. Shorten it before starting.")
        case .tooFewMembers:
            return pick("圓桌至少需要兩位已啟用的成員。", "A roundtable requires at least two enabled members.")
        case .missingFolder(let path):
            return pick("找不到資料夾：\(path)", "Folder not found: \(path)")
        case .peerReviewTooLong:
            return shared("互評提示超過 30,000 字（含材料、附件或資料夾排除清單），這次沒有送出。請調整資料夾內容後按「繼續互評與整理」重試、按「略過未完成的互評」繼續，或另開議題更換材料與附件。")
        case .invalidDeliberationMessage:
            return shared("訊息需介於 1 至 8,000 字。")
        }
    }

    package func title(_ notice: RoomNotice) -> String {
        switch notice {
        case .question(let member): pick("\(member) 問你", "\(member) has a question")
        case .waitingForOwner: pick("茶歇室在等你", "The lounge is waiting for you")
        case .minutesReady: pick("會議紀要已整理", "Meeting notes are ready")
        case .imageReady(let member): pick("\(member) 畫好了", "\(member) finished the image")
        case .roundtableReady: pick("圓桌準備完成", "The roundtable is ready")
        case .reminder(let name): pick("排程提醒 · \(name)", "Reminder · \(name)")
        }
    }

    /// The lounge puts its waiting reason in the notification. Other notices carry a member's text.
    package func body(_ notice: RoomNotice, _ text: String) -> String {
        guard notice == .waitingForOwner else { return text }
        // Without a reason the notification names the room.
        return NamePresentation(language: language).room(SystemNotePresentation(language: language).waitingReason(text))
    }

    package func roundtable(_ kind: RoundtableKind) -> (title: String, detail: String) {
        guard language == .english else { return (kind.title, kind.detail) }
        switch kind {
        case .review: return ("Review", "Everyone checks the same material and points out problems")
        case .candidates: return ("Candidates", "Everyone writes a version of the same piece")
        case .proposals: return ("Proposals", "Everyone proposes a plan")
        }
    }

    package func progress(_ value: RoomProgress) -> String {
        switch value {
        case .compressingContext: pick("正在壓縮上下文……", "Compressing context…")
        case .summarizingPreviousTopic: pick("正在整理上一個話題的摘要……", "Summarizing the previous topic…")
        }
    }
}
