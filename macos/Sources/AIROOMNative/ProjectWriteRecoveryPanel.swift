import AppKit
import SwiftUI
import AIROOMCore
import AIROOMWording

/// Keep just this panel's result. A cancelled check must never replace a newer
/// one, even if a user switches away and back while a large tree is being read.
struct ProjectWriteRecoveryPanel: View {
    @ObservedObject var store: ProjectFlowStore
    let check: ProjectWriteCheck
    private struct Request: Equatable, Sendable {
        let check: ProjectWriteCheck
        let attempt: Int
    }
    @State private var attempt = 0
    @State private var result: (request: Request, notice: ProjectWriteNotice)?
    @State private var problem: (check: ProjectWriteCheck, message: String)?

    var body: some View {
        let request = Request(check: check, attempt: attempt)
        Group {
            if let result, result.request == request {
                let message = problem?.check == check ? problem?.message : nil
                ProjectWriteDecision(store: store, notice: result.notice, problem: message) { failure in
                    // Restoring the files can mark the journal rolled back before cleanup fails.
                    problem = failure.map { (store.writeCheck(result.notice.projectID) ?? check, $0) }
                    attempt += 1
                    // A manual refresh must also rediscover a replaced or removed journal.
                    store.objectWillChange.send()
                }
            } else {
                ProgressView(StudioI18n.t("正在核對復原快照…", "Checking recovery snapshots…", store.language))
            }
        }
        .task(id: request) {
            guard result?.request != request else { return }
            let notice = await Task.detached(priority: .userInitiated) { request.check.verifiedNotice() }.value
            guard !Task.isCancelled else { return }
            result = (request, notice)
        }
    }
}

/// Keep the decision tied to the record displayed when the owner opened the alert.
private struct ProjectWriteDecision: View {
    @ObservedObject var store: ProjectFlowStore
    let notice: ProjectWriteNotice
    let problem: String?
    let recheck: (String?) -> Void
    @State private var confirmation: ProjectWriteNotice?
    @State private var manual = false

    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, store.language) }
    private var busy: Bool { !store.canRunProjects || store.flowRunning || store.roomRunning }
    private var confirmationTitle: String {
        if !manual { return t("回復到寫入前？", "Restore files to before the write?") }
        return confirmation?.canRecordCompletedWrite == true
            ? t("保留已寫入的版本？", "Keep the written versions?")
            : t("確認已手動處理？", "Confirm manual recovery?")
    }
    private var title: String {
        if let n = notice.roundNumber {
            return t("第 \(n) 輪寫入中斷", "Round \(n) write interrupted")
        }
        return t("請檢查專案寫入紀錄", "Check the project write record")
    }

    var body: some View {
        StudioPanel {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: "exclamationmark.triangle.fill")
                    .font(.headline).foregroundStyle(StudioTheme.warning)
                Text(t("原始資料夾可能只寫入了部分檔案。復原前會暫停派工、驗收及刪除這個專案。",
                       "Some files may already have changed. Tasks, acceptance and deletion are paused for this project."))
                if notice.canRecover {
                    Text(t("會先比對每個檔案。如果發現你後來的修改，會停止復原並保留紀錄。",
                           "All files are checked first. If a later edit is found, recovery stops and keeps the record."))
                } else if !notice.canFinishManually {
                    Text(t("無法讀取寫入紀錄。請先在 Finder 確認檔案位置與讀取權限，再按「重新檢查」。",
                           "The write record could not be read. Check its location and read permissions in Finder, then choose Check again."))
                } else {
                    Text(t("目前無法安全地自動回復。請檢查原始資料夾、檔案權限及下方紀錄。",
                           "Automatic recovery is unavailable. Check the original folder, permissions and the record below."))
                }
                if !notice.paths.isEmpty {
                    let count = notice.paths.count
                    DisclosureGroup(t("涉及 \(count) 個檔案", count == 1 ? "1 affected file" : "\(count) affected files")) {
                        ScrollView {
                            LazyVStack(alignment: .leading) {
                                ForEach(notice.paths, id: \.self) { Text(verbatim: $0).font(.caption.monospaced()) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 120).textSelection(.enabled)
                    }
                }
                Text(verbatim: notice.journal.path).font(.caption.monospaced())
                    .foregroundStyle(.secondary).textSelection(.enabled)
                if let problem { Text(problem).foregroundStyle(StudioTheme.warning).textSelection(.enabled) }
                ViewThatFits(in: .horizontal) {
                    HStack { actions }
                    VStack(alignment: .leading) { actions }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .alert(confirmationTitle,
               isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
               presenting: confirmation) { shown in
            Button(t("取消", "Cancel"), role: .cancel) {}
            Button(manual ? t("封存紀錄", "Archive record") : t("回復", "Restore"), role: manual ? .destructive : nil) {
                do {
                    try store.resolveWrite(shown, manual: manual)
                } catch { recheck(ProjectPresentation(language: store.language).failure(error)) }
            }.disabled(busy)
        } message: { shown in
            if !manual {
                Text(t("回復本次寫入的檔案並保留工作副本。完成後請重新檢查，再決定是否通過。",
                       "Restore the files changed by this write and keep the working copy. Review the round again before accepting it."))
            } else if shown.manualAction == .compareFirstWrite {
                Text(t("這是本輪第一次寫入，原檔與工作副本相符。封存不會更動原檔。駁回時會再次比對，之後通過的修正版可取代相符的檔案。紀錄及復原快照會移到垃圾桶。",
                       "This is the first write for this round. The original files match the working copy. Archiving leaves the originals untouched. Rejecting the round checks them again. An accepted revision can replace matching files. The record and recovery snapshots will move to the Trash.")
                    + pathList(shown))
            } else if shown.canRecordCompletedWrite {
                Text(t("原始檔案已符合本次寫入。封存只會更新寫入紀錄，不會更動原檔。駁回後再通過，修正版可取代下列路徑的已寫入版本。復原快照會移到垃圾桶。",
                       "The original files match this write. Archiving updates the receipt without changing those files. If you reject the round and accept a revision, it can replace the written versions at the paths below. Recovery snapshots will move to the Trash.")
                    + pathList(shown))
            } else {
                Text(t("請先備份並逐一核對原檔與工作副本。尚未確認的版本不會補登為已寫入，後續遇到衝突仍會停止。確認已手動處理後再封存。紀錄及可辨識的復原快照會移到垃圾桶，原檔不變。",
                       "Back up and compare the originals with the working copy first. Unverified versions will not be recorded as written. Conflicts will still block a later write. Archive only after handling the files yourself. The record and identifiable snapshots will move to the Trash. The originals stay untouched."))
            }
        }
    }

    private func pathList(_ shown: ProjectWriteNotice) -> String {
        "\n" + shown.paths.prefix(5).joined(separator: "\n")
            + (shown.paths.count > 5 ? t("\n其餘路徑請在完整清單查看。", "\nSee the full list for remaining paths.") : "")
    }

    @ViewBuilder private var actions: some View {
        if notice.canRecover {
            Button(t("回復到寫入前…", "Restore previous files…")) { manual = false; confirmation = notice }
                .disabled(busy).buttonStyle(.studioPrimary)
        }
        if notice.canRecordCompletedWrite {
            Button(t("保留已寫入的版本…", "Keep written versions…")) { manual = true; confirmation = notice }
                .disabled(busy)
        } else if notice.canFinishManually && (!notice.canRecover || problem != nil) {
            Button(t("我已手動處理…", "I handled this manually…")) { manual = true; confirmation = notice }
                .disabled(busy)
        }
        Button(t("在 Finder 顯示", "Show in Finder")) {
            NSWorkspace.shared.activateFileViewerSelecting([notice.journal])
        }
        Button(t("重新檢查", "Check again")) { recheck(nil) }
    }
}
