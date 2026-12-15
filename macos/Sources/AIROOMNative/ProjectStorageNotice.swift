import SwiftUI
import AIROOMCore

/// A missing diff while storage is suspended says nothing about the files in the copy.
struct ProjectStorageNotice: View {
    let storage: StorageStatus
    let language: InterfaceLanguage

    var message: String? {
        switch storage {
        case .saved:
            return nil
        case .memoryOnly:
            return StudioI18n.t("目前只在記憶體中編輯。恢復儲存後，才能執行專案、查看檔案差異或寫回原始資料夾。",
                                "Edits are in memory only. Restore saving to run projects, view file changes or write back to the original folder.",
                                language)
        case .unavailable:
            return StudioI18n.t("存檔暫時無法使用。專案執行與寫回已停用，檔案差異暫不顯示。",
                                "Storage is unavailable. Project runs and writeback are disabled, and file changes are hidden.",
                                language)
        }
    }

    var body: some View {
        if let message {
            Label(message, systemImage: "lock.fill")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.vertical, 9)
                .background(.orange.opacity(0.12))
        }
    }
}
