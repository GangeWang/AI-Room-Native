#if os(Windows)
import AIROOMCore
import AIROOMFiles
import Foundation

/// A client sees the two paths but can only act on a single-use ID issued
/// with its last list. Reopening the page never reuses an earlier decision.
@MainActor
final class RecycleSettings {
    private struct Row: Encodable {
        let id: UUID
        let path, location, date: String
        let canRestore: Bool
        let sizeBytes: Int64?
        let retainedNotice: String?
        var unavailableNotice: String?
        var manualNotice: String?
    }

    private let host: WorkstationHost
    private let actions: BackupActions
    private var activity: WillChangeSubscription?
    private var displayed: [UUID: WorkspaceRecycleBin.Item] = [:]
    private var retained: [UUID: WindowsRetainedSnapshots.Item] = [:]

    init(host: WorkstationHost, actions: BackupActions, reports: HostReports) {
        self.host = host
        self.actions = actions
        activity = host.activity.observeWillChange { [weak self] in self?.close() }
        reports.listen { [weak self] report in
            if case .backup(.restored) = report { self?.close() }
        }
    }

    func close() {
        displayed.removeAll()
        retained.removeAll()
    }

    func add(to commands: HostCommands, changed: @escaping () -> Void) {
        commands.onAsk("settings.recycleList") { [self] (with: [String: UUID]) in
            close()
            guard with.isEmpty else { throw HostError.badCall }
            return try list()
        }
        commands.on("settings.recycleRestore") { [self] (with: [String: UUID]) in
            defer { changed() }
            try decide(with, restore: true)
        }
        commands.on("settings.recycleDelete") { [self] (with: [String: UUID]) in
            defer { changed() }
            try decide(with, restore: false)
        }
        commands.on("settings.recycleRetry") { [self] (with: [String: UUID]) in
            defer { changed() }
            let offered = retained
            close()
            guard with.count == 1, let key = with["id"] else { throw HostError.badCall }
            let bin = try checkedBin()
            guard let item = offered[key] else { throw self.changed() }
            do { try bin.retry(item) }
            catch { throw failure(error) }
        }
    }

    private func checkedBin() throws -> WorkspaceRecycleCatalog {
        let words = HostWords(host)
        guard !host.desk.backups.isRestoring, host.unverifiedCopy == nil else {
            throw HostError("restoreQuestion", words.pick(
                "目前正在還原資料，請等還原結束後再開啟回收區。",
                "A restore is pending. Open AI Room Trash after it finishes."))
        }
        try actions.mustBeIdle()
        try host.mustBePersistent()
        guard !host.state.lastSaveFailed else {
            throw HostError("saveFailed", words.pick(
                "上次儲存失敗，請先存好目前的資料。", "The last save failed. Save your changes first."))
        }
        guard let root = host.stateRoot else { throw HostError("notSaving", words.notSaving()) }
        return WorkspaceRecycleCatalog(root: root)
    }

    private func manualNotice(_ reason: WindowsDeskRecycleContext.ManualReason) -> String {
        let words = HostWords(host)
        switch reason {
        case .missingSource:
            return words.pick(
                "丟棄時無法確認原工作資料夾，無法自動還原。請到設定的 AI Room 回收區，從這筆項目的「回收區位置」複製需要的檔案。",
                "The original working folder could not be verified when you discarded this copy. Open AI Room Trash in Settings and copy the files you need from this item's listed location.")
        case .incompleteCopy:
            return words.pick(
                "丟棄時工作副本不完整，無法自動還原。請到設定的 AI Room 回收區，從這筆項目的「回收區位置」複製需要的檔案。",
                "The task copy was incomplete when you discarded it. Open AI Room Trash in Settings and copy the files you need from this item's listed location.")
        }
    }

    private func list() throws -> [Row] {
        let bin = try checkedBin()
        let formatter = ISO8601DateFormatter()
        do {
            let waiting = try bin.retainedOnOpen()
            let listing = try bin.listing()
            var offered: [UUID: WorkspaceRecycleBin.Item] = [:]
            var rows = listing.items.map { item in
                let key = UUID()
                offered[key] = item
                return Row(id: key, path: PathRules.windows.native(item.original.path),
                           location: PathRules.windows.native(item.location.path),
                           date: formatter.string(from: item.date), canRestore: item.canRestore, sizeBytes: item.sizeBytes,
                           retainedNotice: nil, manualNotice: item.manualReason.map { manualNotice($0) })
            }
            displayed = offered
            for location in listing.unavailable {
                // A display-only ID never enters either action table.
                let path = PathRules.windows.native(location.path)
                let notice = HostWords(host).pick(
                    "這筆回收紀錄或儲存位置無法核對。請檢查下列位置或重新連接磁碟後重新讀取。無法還原或永久刪除這筆項目。",
                    "This record or its storage location could not be verified. Check the location or reconnect the drive and refresh. This item cannot be restored or deleted.")
                rows.append(Row(id: UUID(), path: path, location: path, date: "", canRestore: false,
                                sizeBytes: nil, retainedNotice: nil, unavailableNotice: notice))
            }
            for pending in waiting {
                let ticket = UUID()
                retained[ticket] = pending
                let path = PathRules.windows.native(pending.original.path)
                let notice = pending.reason.map { failure($0).message } ?? HostWords(host).pick(
                    "這份快照仍在原位置，已停用。可單獨移入回收區。", "This inactive snapshot is still in place. You can move it to AI Room Trash.")
                rows.append(Row(id: ticket, path: path, location: path, date: "", canRestore: false,
                                sizeBytes: pending.sizeBytes, retainedNotice: notice))
            }
            return rows
        } catch { throw failure(error) }
    }

    private func decide(_ request: [String: UUID], restore: Bool) throws {
        let offered = displayed
        close()
        guard request.count == 1, let key = request["id"] else { throw HostError.badCall }
        let bin = try checkedBin()
        guard let seen = offered[key] else { throw changed() }
        do {
            // Re-read on the same actor before any mutation. Core additionally
            // verifies the receipt and the directory's identity at the operation.
            guard let item = try bin.contents(includeSizes: false).first(where: { $0.id == seen.id }),
                  item.original.path.utf16.elementsEqual(seen.original.path.utf16),
                  item.location.path.utf16.elementsEqual(seen.location.path.utf16),
                  item.date == seen.date, item.canRestore == seen.canRestore else { throw changed() }
            guard let store = host.state.persistence else { throw changed() }
            let cleanup: RecycledProjectCleanup?
            do {
                cleanup = try store.verifyRecycledProject(item, in: host.state.archive, restoring: restore)
            } catch {
                throw HostError("recycleProjectChanged", HostWords(host).pick(
                    "無法核對專案的復原紀錄，或已有相同專案。已保留副本，請先檢查專案及復原清單。",
                    "The project recovery record could not be verified or a project conflicts. The copy was kept. Check Projects and its recovery list."))
            }
            if restore {
                if let reason = item.manualReason { throw HostError("recycleManual", manualNotice(reason)) }
                guard item.canRestore else { throw WorkspaceRecycleBin.Failure.incomplete }
                if let topic = try WindowsDeskRecycleContext.restoring(item, root: store.root, archive: host.state.archive,
                                                                       perform: { try bin.restore(item.id) }) {
                    host.desk.engine.refresh(topic)
                }
            } else {
                try bin.remove(item.id)
            }
            do { try cleanup?.finish() }
            catch {
                throw HostError("recycleRecordPending", HostWords(host).pick(
                    "副本已處理，專案復原紀錄未能清除。請重新整理專案清單。",
                    "The copy was processed but its recovery record could not be cleared. Refresh the project list."))
            }
        } catch { throw failure(error) }
    }

    private func changed() -> HostError {
        HostError("recycleChanged", HostWords(host).pick(
            "這份清單已過期，請重新讀取回收區後再選擇。", "This list is out of date. Refresh AI Room Trash and select the item again."))
    }

    private func failure(_ error: any Error) -> HostError {
        if let error = error as? HostError { return error }
        let words = HostWords(host)
        if let problem = error as? WindowsDeskRestoreFailure {
            let message = switch problem {
            case .noRecord:
                words.pick("找不到可核對的工位復原紀錄，項目仍在回收區。", "The desk recovery record could not be verified. The item remains in Trash.")
            case .topicChanged:
                words.pick("話題、成員或工作輪次已變更。為避免套用到別的工作，項目仍在回收區。",
                           "The topic, member or work round has changed. The item remains in Trash to protect the current work.")
            case .sourceChanged:
                words.pick("原工作資料夾或個人目錄已變更。請回到原話題並重新選取原資料夾。項目仍在回收區。",
                           "The original work or personal folder has changed. Return to the original topic and select its original folder. The item remains in Trash.")
            case .copyChanged:
                words.pick("找不到同一輪的工位副本或快照。請先還原對應的工位副本。項目仍在回收區。",
                           "A matching working copy or snapshot could not be verified. Restore the corresponding working copy first. The item remains in Trash.")
            }
            return HostError("recycleDeskChanged", message)
        }
        let reason = WindowsRecycleFiles.failure(error)
        let message = switch reason {
        case .unsafe:
            words.pick("無法確認這份副本的身分或位置，請檢查後重新讀取。", "Could not verify this copy or its location. Check the folder and refresh.")
        case .occupied:
            words.pick("原位置已有其他項目，無法覆蓋。請先移開它，再重新讀取。", "Another item is at the original location. Move it aside and refresh.")
        case .missing:
            words.pick("找不到這份副本，請重新讀取回收區。", "This copy is missing. Refresh AI Room Trash.")
        case .busy:
            words.pick("副本正在使用中，請關閉占用的程式後重新讀取。", "This copy is in use. Close the program using it and refresh.")
        case .denied:
            words.pick("Windows 拒絕存取，請檢查資料夾權限後重新讀取。", "Windows denied access. Check the folder permissions and refresh.")
        case .incomplete:
            words.pick("這份副本不完整，無法還原。請先檢查回收區留下的檔案。", "This copy is incomplete and cannot be restored. Check the remaining files in AI Room Trash.")
        case .unavailable:
            words.pick("目前無法存取 AI Room 回收區，請稍後重新讀取。", "AI Room Trash is unavailable. Refresh it later.")
        }
        return HostError(reason == .occupied ? "recycleOccupied" : "failed", message)
    }
}
#endif
