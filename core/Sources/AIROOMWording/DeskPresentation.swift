import AIROOMCore
import AIROOMPresentation
import Foundation

/// Only transient feedback passes through here. Engine-generated session notes stay in Core.
package struct DeskPresentation: BilingualPresentation {
    package let language: InterfaceLanguage
    package init(language: InterfaceLanguage) { self.language = language }

    package func comparisonFailure(_ error: any Error) -> String {
        let reason = failure(error)
        return pick("無法比對工作副本，尚未確認變更。\(reason)", "Could not compare the task copy. Changes are unknown. \(reason)")
    }

    /// A host can change the name of its trash facility. Apply that vocabulary
    /// to labels before inserting paths, never to the completed message.
    package func text(_ report: DeskReport, trashLabel: (String) -> String = { $0 }) -> String {
        switch report {
        case .inputTooLong(let limit):
            let maximum = limit.formatted(.number.locale(Locale(identifier: "en_US")))
            return pick("輸入文字不可超過 \(maximum) 字。", "Input must be \(maximum) characters or fewer.")
        case .textOnly(let program):
            return pick(
                "\(program.rawValue) 只收文字。訊息未送出，草稿已保留。請移除圖片和 PDF，或換用支援這些附件的程式。",
                "\(program.rawValue) accepts only text. Your draft remains unsent. Remove images and PDFs or switch to a program that supports them."
            )
        case .unreadableText(let name):
            return pick(
                "無法讀取文字檔「\(name)」。訊息未送出，草稿已保留。請移除這份檔案或重新附上。",
                "Could not read “\(name)”. Your draft remains unsent. Remove the file or attach it again."
            )
        case .omittedText(let files):
            let names = files.joined(separator: pick("、", ", "))
            return pick(
                "前面的文字檔占用了大部分字數，無法完整附上「\(names)」。訊息未送出，草稿已保留。請縮短前面的文字檔，或移除部分附件。",
                "Earlier text files leave too little room for these attachments: \(names). Your draft remains unsent. Shorten earlier text files or remove some attachments."
            )
        case .attachmentFailed(let error), .failure(let error):
            return failure(error)
        case .workspaceFailed(let error):
            return pick("無法準備工作資料夾: \(failure(error))", "Could not prepare the workspace: \(failure(error))")
        case .stopRequested(let member):
            return pick("已要求停止 \(member). 尚未確認的工作結果不會自動重送。",
                        "Stop requested for \(member). Unconfirmed work will not be retried automatically.")
        case .stopNotAccepted:
            return pick("程序可能已經結束，請檢查本輪回覆。", "Process may have finished. Check the latest response.")
        case .recovery(let summary):
            return Self.recovery(summary)
        case let .snapshots(summary, result):
            var lines: [String] = []
            if let summary { lines.append(trashLabel(Self.recovery(summary))) }
            lines.append(contentsOf: snapshotLines(result, label: trashLabel))
            return lines.joined(separator: "\n")
        case let .copyMovedToTrash(copy, result, error):
            #if os(Windows)
            let label = pick("無法確認工作副本有沒有改動，整份已移到 AI Room 回收區",
                             "Could not check the working copy for changes, so all of it was moved to AI Room Trash")
            #else
            let label = pick("無法確認工作副本有沒有改動，整份已移到垃圾桶",
                             "Could not check the working copy for changes, so all of it was moved to Trash")
            #endif
            var lines = [trashLabel(label), copy.path]
            lines.append(contentsOf: snapshotLines(result, label: trashLabel))
            if let error {
                lines.append(pick("舊快照沒有清除，工作資料夾沒有更換: \(failure(error))",
                                  "The old snapshots were not cleared and the working folder was not changed: \(failure(error))"))
            }
            return lines.joined(separator: "\n")
        case .unappliedChanges:
            return pick("工作副本還有未套用的變更，請先「應用到原資料夾」或「丟棄工作副本」。", "The working copy has unapplied changes. Apply them to the original folder or discard the working copy first.")
        case .applied(let count):
            return pick("已應用到原資料夾: \(count) 個檔案",
                        count == 1 ? "Applied 1 file to the original folder." : "Applied \(count) files to the original folder.")
        case .keptOriginals(let count):
            return pick("已保留 \(count) 個檔案，沒有其他變更。",
                        count == 1 ? "Kept 1 file. No other changes." : "Kept \(count) files. No other changes.")
        case .applyFailed(let error):
            let reason = LocalizedUI.text("拒絕寫入，請檢查差異及衝突", language: language)
            return "\(reason): \(failure(error))"
        case .revertedSelection(let count):
            return pick("已撤銷選取的 \(count) 個檔案。", count == 1 ? "Reverted 1 selected file." : "Reverted \(count) selected files.")
        case .revertedRound:
            return pick("已恢復到這一輪開始前的樣子。", "Restored the state from before this turn.")
        case .revertedWithSnapshot(let count, let remaining):
            let restored = text(count.map { .revertedSelection(count: $0) } ?? .revertedRound)
            return restored + pick("舊快照未清理完畢，請檢查下列位置。", " The old snapshot could not be fully removed. Check this location.")
                + "\n" + remaining.path
        case .undoFailed(let error):
            return pick("無法撤銷: \(failure(error))", "Could not undo: \(failure(error))")
        }
    }

    private func snapshotLines(_ result: DeskWorkspace.DiscardResult, label: (String) -> String) -> [String] {
        var lines: [String] = []
        if !result.retainedPreparations.isEmpty { lines.append(retainedFiles(result.retainedPreparations)) }
        if !result.trashedSnapshots.isEmpty {
            #if os(Windows)
            lines.append(pick("舊快照已移到 AI Room 回收區", "Old snapshots moved to AI Room Trash"))
            #else
            lines.append(label(pick("舊快照已移到垃圾桶", "Old snapshots moved to Trash")))
            #endif
            lines.append(contentsOf: result.trashedSnapshots.map(\.path))
        }
        var remaining = result.remainingSnapshots
        #if os(Windows)
        if !result.refusals.isEmpty {
            lines.append(pick("舊快照的回收結果", "Previous snapshot cleanup"))
            let kept = Set(remaining)
            var locations = [String: [String]]()
            for (url, refusal) in result.refusals.sorted(by: { $0.value.path < $1.value.path }) {
                if kept.contains(url), let reason = snapshotReason(refusal) {
                    locations[reason, default: []].append(refusal.path)
                } else {
                    lines.append(refusal.message(english: language == .english))
                }
            }
            if !locations.isEmpty {
                lines.append(pick("以下舊快照已保留，不再用於撤銷。", "These snapshots were kept and are no longer used for undo."))
                for reason in locations.keys.sorted() {
                    lines.append(reason)
                    lines.append(contentsOf: locations[reason] ?? [])
                }
            }
            remaining.removeAll { result.refusals[$0] != nil }
        }
        #endif
        if !remaining.isEmpty {
            #if os(Windows)
            lines.append(pick("無法移到 AI Room 回收區，舊快照保留在原處",
                              "Old snapshots could not be moved to AI Room Trash and remain in place"))
            #else
            lines.append(label(pick("無法移到垃圾桶，舊快照保留在原處", "Old snapshots could not be moved to Trash and remain in place")))
            #endif
            lines.append(contentsOf: remaining.map(\.path))
        }
        return lines
    }

    #if os(Windows)
    /// The main action has succeeded. Do not ask the owner to repeat it.
    private func snapshotReason(_ refusal: RecycleFailure) -> String? {
        switch refusal.reason {
        case .pathTooLong: pick("路徑太長，無法移到 AI Room 回收區。", "The path is too long for AI Room Trash.")
        case .unsafeName: pick("AI Room 回收區可能無法還原檔案原名。", "AI Room Trash may not restore the original name.")
        case .unavailable: pick("這些快照無法移到 AI Room 回收區。", "These snapshots could not be moved to AI Room Trash.")
        case .accessDenied: pick("Windows 拒絕存取，無法移到 AI Room 回收區。", "Windows denied access to move the snapshots to AI Room Trash.")
        case .inUse, .unconfirmed: nil
        }
    }
    #endif

    private static func recovery(_ summary: DeskRecoveryResult) -> String {
        let pick = DeskPresentation(language: summary.language).pick
        return switch summary.outcome {
        case .recovered:
            pick("已回復到中斷的操作之前。", "Recovered the state before the interrupted operation.")
        case .cleanupIncomplete:
            #if os(Windows)
            pick("復原資料尚未全部移到 AI Room 回收區，請再試一次。", "Some recovery files could not be moved to AI Room Trash. Try again.")
            #else
            pick("復原資料尚未全部移到垃圾桶，請再試一次。", "Some recovery files are still in place. Try again.")
            #endif
        case .unlocked:
            pick("話題已解鎖。", "The topic is unlocked.")
        case .anotherRecordPending:
            pick("這份復原紀錄已處理，話題還有其他待處理的紀錄。", "This recovery record is cleared. Another record still needs attention.")
        }
    }

    package func notification(_ notice: DeskNotice) -> (title: String, body: String) {
        switch notice {
        case let .reply(member, text): (pick("\(member) 回覆了", "\(member) replied"), text)
        case .unfinished(let member): (pick("\(member) 的回覆未完成", "\(member) did not finish replying"), pick("結果待核對，沒有自動重送。", "Check the result. The message was not sent again automatically."))
        }
    }
}

extension BilingualPresentation {
    func retainedFiles(_ files: [URL]) -> String {
        let detail = pick("無法確認下列空檔是否由 AI Room 建立，已保留在原處。",
                          "AI Room could not verify that it created these empty files. They were left in place.")
        return ([detail] + files.map(\.path)).joined(separator: "\n")
    }
}
