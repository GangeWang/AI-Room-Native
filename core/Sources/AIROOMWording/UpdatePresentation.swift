import AIROOMCore
import Foundation

extension UpdateReminders.Status {
    package var text: String { text(at: .now) }

    package func text(at now: Date) -> String {
        let english = language == .english
        switch phase {
        case .checking:
            return english ? "Checking…" : "正在檢查……"
        case .unreachable:
            return english ? "Couldn't reach GitHub. Try again later." : "無法連到 GitHub，請稍後再試。"
        case .limited(let until):
            // The time has no seconds. Before the next full minute it could still be too early.
            guard let minute = until.map({ Date(timeIntervalSince1970: ($0.timeIntervalSince1970 / 60).rounded(.up) * 60) }) else {
                return english ? "GitHub is limiting requests from this network. Try again later."
                    : "GitHub 暫時限制這個網路的查詢次數，請稍後再試。"
            }
            // The line stays until the owner checks again. A time that has passed would read as the next day's.
            guard minute > now else {
                return english ? "GitHub was limiting requests from this network. You can try again now."
                    : "GitHub 先前限制了這個網路的查詢次數，現在可以再試一次。"
            }
            let time = minute.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: Calendar.current.timeZone))
            return english ? "GitHub is limiting requests from this network. Try again after about \(time)."
                : "GitHub 暫時限制這個網路的查詢次數，預計 \(time) 後可以再試。"
        case .unusable:
            return english ? "GitHub returned no usable release information. Try again later."
                : "GitHub 沒有回傳可用的版本資訊，請稍後再試。"
        case .available(let version):
            return english ? "Version \(version) is available." : "有新版本 \(version)。"
        case .current(let version):
            return english ? "You're up to date (\(version))." : "已是最新版本（\(version)）。"
        }
    }
}
