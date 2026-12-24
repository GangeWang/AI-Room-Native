import AIROOMCore

extension UpdateReminders.Status {
    package var text: String {
        let english = language == .english
        switch phase {
        case .checking:
            return english ? "Checking…" : "正在檢查……"
        case .unreachable:
            return english ? "Couldn't reach GitHub. Try again later." : "無法連到 GitHub，請稍後再試。"
        case .available(let version):
            return english ? "Version \(version) is available." : "有新版本 \(version)。"
        case .current(let version):
            return english ? "You're up to date (\(version))." : "已是最新版本（\(version)）。"
        }
    }
}
