import AIROOMCore
import AIROOMIdentity
import AIROOMWording

/// What the desk says.
extension HostWords {
    func desk(_ report: DeskReport) -> HostNotice {
        let isProblem = switch report {
        case .copyMovedToTrash(_, _, let failure): failure != nil
        case .stopRequested, .recovery, .snapshots, .applied, .keptOriginals, .revertedSelection, .revertedRound: false
        case .inputTooLong, .textOnly, .unreadableText, .omittedText, .attachmentFailed, .failure, .workspaceFailed,
             .stopNotAccepted, .unappliedChanges, .applyFailed, .undoFailed: true
        }
        let presentation = DeskPresentation(language: language)
        switch report {
        case .copyMovedToTrash, .snapshots:
            return HostNotice(text: presentation.text(report, trashLabel: onWindows), isProblem: isProblem)
        #if os(Windows)
        case .failure(let busy as DeskWorkspace.BusyCopy):
            let message = pick("工作副本正被使用，已保留在「\(busy.path)」。請關閉占用程式後重試。",
                               "The task copy is in use. It remains at “\(busy.path)”. Close the program using it and try again.")
            return HostNotice(text: message, isProblem: isProblem)
        case .failure(let remainder as WorkspaceStaging.IncompleteDiscard):
            let message = pick("工作副本未能完全刪除。剩餘內容位於「\(remainder.path)」，請先檢查，再自行移除。",
                               "The task copy could not be fully deleted. Check the remaining files at “\(remainder.path)” before removing them manually.")
            return HostNotice(text: message, isProblem: isProblem)
        case .failure(is WorkspaceStaging.StaleDiscard):
            return HostNotice(text: deskRefusal(.comparisonChanged), isProblem: isProblem)
        case .failure(is RecycleFailure):
            return HostNotice(text: presentation.text(report), isProblem: isProblem)
        #endif
        default:
            return HostNotice(text: onWindows(presentation.text(report)), isProblem: isProblem)
        }
    }

    /// Only this host has no reader for these yet.
    func deskPDFNotYet(for program: Executor) -> String {
        program == .codex
            ? pick("這一版 Windows 還不能把 PDF 交給 Codex。請移除 PDF 再送出，或改請 Claude Code 看。", "This Windows version cannot give a PDF to Codex yet. Remove it before sending, or ask Claude Code.")
            : pick("這一版 Windows 還不能把圖片和 PDF 交給 \(program.rawValue)。請移除後再送出。", "This Windows version cannot give pictures or PDFs to \(program.rawValue) yet. Remove them before sending.")
    }

    /// Only seen when the page was a moment behind; it does not offer what cannot be done.
    func deskRefusal(_ why: DeskDoor.Refusal) -> String {
        switch why {
        case .comparisonChanged: pick("話題或工作副本已改變，請重新比對後再決定。", "The topic or task copy changed. Compare it again before deciding.")
        case .closed: notEditable()
        case .busy: MemberPresentation(language: language).text(.busy(MemberID(rawValue: "")))
        case .notSaved: notSaving()
        case .notWorking: pick("成員現在沒有在工作。", "The member is not working right now.")
        case .notHere: pick("成員正在別的地方工作，或已經收到停止的要求。", "The member is working somewhere else, or was already asked to stop.")
        case .stillEmpty: pick("這個話題還是空的，直接用就可以。", "This topic is still empty. Just use it.")
        case .alreadyOpen: pick("這個話題已經開著。", "This topic is already open.")
        case .nothingToRemember: pick("這個話題還沒有可以整理的回覆，或正在整理。", "This topic has no replies to read yet, or is being read.")
        case .nothingToSend: pick("還沒有要送出的內容。", "There is nothing to send yet.")
        case .needsRecovery: pick("上次的寫回或撤銷沒有完成，請先處理。", "The last write-back or undo did not finish. Deal with it first.")
        case .notSent: pick("訊息沒有送出，草稿還在。", "The message was not sent. Your draft is still here.")
        case .noSuchAttachment: pick("這個附件已經不在了。", "This attachment is already gone.")
        case .noSuchFolder: pick("找不到這個資料夾。", "This folder was not found.")
        case .sameFolder: pick("已經在用這個資料夾。", "This folder is already in use.")
        case .noFolder: pick("現在沒有工作資料夾可以顯示。", "There is no work folder to show right now.")
        case .noSuchModel: pick("模型清單裡沒有這個模型。", "This model is not in the list.")
        case .noSuchEffort: pick("這個模型沒有這個思考程度。", "This model does not offer this effort.")
        case .fixedModels: pick("這個程式的模型清單不用重新讀取。", "This program's model list does not need reloading.")
        case .nothingChanged: pick("目前沒有列出工作副本的變更。", "No changes are listed for the task copy.")
        case .nothingToUndo: pick("沒有可以撤銷的一輪。", "There is no round to undo.")
        case .nothingToRecover: pick("沒有這樣可以處理的復原紀錄。", "There is no recovery record to handle this way.")
        case .recoveryChanged: pick("復原紀錄剛剛變了，請再看一次。", "The recovery record has just changed. Look at it again.")
        case .noSuchFile: pick("這個檔案不在略過清單裡，或一律不給成員。", "This file is not on the list, or is never given to members.")
        }
    }
}
