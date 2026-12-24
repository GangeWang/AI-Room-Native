import AIROOMCore
import AIROOMIdentity
import Foundation

/// Words of the desk. The Mac app's own wording lives in its Presentation files and will be shared;
/// until then these are the core's texts or short plain sentences.
extension HostWords {

    /// Mac: DeskPresentation.text(_: DeskReport).
    func desk(_ report: DeskReport) -> HostNotice {
        func problem(_ chinese: String, _ english: String) -> HostNotice { HostNotice(text: pick(chinese, english), isProblem: true) }
        func done(_ chinese: String, _ english: String) -> HostNotice { HostNotice(text: pick(chinese, english), isProblem: false) }
        switch report {
        case .inputTooLong(let limit): return problem("訊息太長，最多 \(limit) 字。", "The message is too long. The limit is \(limit) characters.")
        case .textOnly(let program):
            return problem("\(program.rawValue) 只收文字檔。訊息沒有送出，草稿還在。", "\(program.rawValue) takes text files only. Nothing was sent; your draft is still here.")
        case .unreadableText(let name):
            return problem("讀不到「\(name)」。訊息沒有送出，草稿還在。", "“\(name)” cannot be read. Nothing was sent; your draft is still here.")
        case .omittedText(let names):
            let list = names.joined(separator: pick("、", ", "))
            return problem("文字檔太長，放不下「\(list)」。訊息沒有送出，草稿還在。", "The text files are too long to include \(list). Nothing was sent; your draft is still here.")
        case .attachmentFailed(let error), .failure(let error): return HostNotice(text: self.error(error), isProblem: true)
        case .workspaceFailed(let error): return problem("沒辦法準備工作資料夾：\(self.error(error))", "The work folder could not be prepared: \(self.error(error))")
        case .stopRequested(let member): return done("已請 \(member) 停下。還沒確認的結果不會自動重送。", "\(member) was asked to stop. Nothing is sent again on its own.")
        case .stopNotAccepted: return problem("停不下來，可能剛好做完了。請看最後一則回覆。", "It could not be stopped and may have just finished. Look at the last reply.")
        case .recovery(let summary): return done(recovery(summary), recovery(summary))
        case let .snapshots(summary, result):
            let lines = [summary.map(recovery),
                         result.trashedSnapshots.isEmpty ? nil : pick("舊快照移到資源回收筒：", "Old snapshots moved to the Recycle Bin:"),
                         names(result.trashedSnapshots),
                         result.remainingSnapshots.isEmpty ? nil : pick("這些舊快照移不走，還留在原處：", "These old snapshots could not be moved and are still in place:"),
                         names(result.remainingSnapshots)].compactMap { $0 }.joined(separator: "\n")
            return done(lines, lines)
        case .unappliedChanges:
            return problem("工作副本還有沒套用的變更。請先應用到原資料夾，或丟棄工作副本。", "The task copy still has changes. Apply them to the original folder or discard the copy first.")
        case .applied(let count): return done("已應用到原資料夾：\(count) 個檔案。", "Applied to the original folder: \(count) files.")
        case .applyFailed(let error): return problem("沒有寫入原資料夾：\(self.error(error))", "Nothing was written to the original folder: \(self.error(error))")
        case .revertedSelection(let count): return done("已撤銷選取的 \(count) 個檔案。", "The \(count) selected files were undone.")
        case .revertedRound: return done("已恢復到這一輪開始前的樣子。", "Everything is as it was before this round.")
        case .undoFailed(let error): return problem("沒辦法撤銷：\(self.error(error))", "This could not be undone: \(self.error(error))")
        }
    }

    /// Mac: DeskPresentation.recovery(_: DeskRecoveryResult), inside text(_:).
    private func recovery(_ summary: DeskRecoveryResult) -> String {
        switch summary.outcome {
        case .recovered: pick("已回復到中斷的操作之前。", "Everything is as it was before the operation that was cut off.")
        case .cleanupIncomplete: pick("還有復原資料沒移走，請再試一次。", "Some recovery files are still in place. Try again.")
        case .unlocked: pick("可以繼續這個話題了。", "You can go on with this topic.")
        case .anotherRecordPending: pick("這份紀錄處理好了，還有另一份要處理。", "This record is done. Another one still needs you.")
        }
    }

    private func names(_ files: [URL]) -> String? { files.isEmpty ? nil : files.map(\.lastPathComponent).joined(separator: "\n") }

    /// Mac: MemberPresentation.text(_: MemberReport), for what comes after "propose memories".
    func deskProposal(_ report: MemberReport) -> HostNotice? {
        switch report {
        case .nothingToPropose(let member): HostNotice(text: pick("\(member) 沒有想補充的記憶。", "\(member) has no new memories to suggest."), isProblem: false)
        case .proposed(let member, let count):
            HostNotice(text: pick("\(member) 提議了 \(count) 則記憶，請到人物卡確認。", "\(member) suggests \(count) memories. Look at them on the member card."), isProblem: false)
        case .proposalBlocked: HostNotice(text: pick("資料現在不能修改，這次的記憶提議沒有存下來。", "The data cannot be changed now, so these suggestions were not kept."), isProblem: true)
        case .proposalFailed(let error): HostNotice(text: pick("記憶提議沒有完成：", "The memory suggestions were not finished: ") + self.error(error), isProblem: true)
        case .busy, .failure, .imported: nil
        }
    }


    /// Mac: NamePresentation.topic(_:).
    func deskTopic(_ title: String) -> String { title }
    /// Mac: NamePresentation.savedTopic(_:), so that saving an untouched name keeps it untouched.
    func deskSavedTopic(_ typed: String) -> String { typed }
    /// Mac: ChatMessage.displayedBody(language:) in RoomEntryPresentation.swift.
    func deskMessage(_ message: ChatMessage) -> String { message.body }
    /// Mac: ProjectPresentation.preview(_:), for a side of a file that has nothing to show.
    func deskFailure(_ saved: String) -> String { saved }

    func deskPDFNotYet(for program: Executor) -> String {
        program == .codex
            ? pick("這一版 Windows 還不能把 PDF 交給 Codex。請移除 PDF 再送出，或改請 Claude Code 看。", "This Windows version cannot give a PDF to Codex yet. Remove it before sending, or ask Claude Code.")
            : pick("這一版 Windows 還不能把圖片和 PDF 交給 \(program.rawValue)。請移除後再送出。", "This Windows version cannot give pictures or PDFs to \(program.rawValue) yet. Remove them before sending.")
    }

    /// Only seen when the page was a moment behind; it does not offer what cannot be done.
    func deskRefusal(_ why: DeskDoor.Refusal) -> String {
        switch why {
        case .closed: pick("資料現在不能修改。", "The data cannot be changed right now.")
        case .busy: pick("成員正在工作，等這一輪結束再試。", "The member is working. Try again after this round.")
        case .notSaved: pick("目前沒有存檔，這個動作要先能存檔。", "Nothing is being saved right now, and this needs saving.")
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
        case .nothingChanged: pick("工作副本沒有變更。", "The task copy has no changes.")
        case .nothingToUndo: pick("沒有可以撤銷的一輪。", "There is no round to undo.")
        case .nothingToRecover: pick("沒有這樣可以處理的復原紀錄。", "There is no recovery record to handle this way.")
        case .recoveryChanged: pick("復原紀錄剛剛變了，請再看一次。", "The recovery record has just changed. Look at it again.")
        case .noSuchFile: pick("這個檔案不在略過清單裡，或一律不給成員。", "This file is not on the list, or is never given to members.")
        }
    }
}
