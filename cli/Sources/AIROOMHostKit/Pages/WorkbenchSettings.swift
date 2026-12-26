import AIROOMCore
import AIROOMWording
import Foundation

/// 工作台: this version, and the reminder that a newer one exists. How the window looks
/// belongs to the client.
@MainActor
final class WorkbenchSettings {
    /// Where releases are read, and what remembers the last look and a skipped version.
    struct Updates {
        var fetch: UpdateReminders.Fetch
        var history: (any UpdateReminderHistory)?
        static var github: Updates { Updates(fetch: { try? await UpdateCheck.fetchLatest(of: .windows) }) }
    }
    struct Release: Encodable, Equatable { let version: String, current: String, page: String }
    private struct Switch: Decodable { let value: Bool }

    private let host: WorkstationHost
    private let reminders: UpdateReminders

    init(host: WorkstationHost, version: String, updates: Updates) {
        self.host = host
        #if os(Windows)
        let history = updates.history ?? WindowsUpdateHistory(host: host)
        #else
        let history = updates.history ?? UserDefaults.standard
        #endif
        reminders = UpdateReminders(currentVersion: version, history: history, fetch: updates.fetch,
                                    language: { host.archive.settings.language }, report: { _ in })
    }

    var values: [String: any Encodable & Equatable] {
        ["version": reminders.currentVersion, "checksDaily": host.archive.settings.checkForUpdates, "isCheckingUpdates": reminders.checking,
         "updateWords": reminders.status?.text, "release": release]
    }

    private var release: Release? {
        reminders.available.map { Release(version: $0.version, current: reminders.currentVersion, page: $0.page.absoluteString) }
    }

    var isChecking: Bool { reminders.checking }

    /// At most once a day, and only while the owner wants it.
    func checkDaily(now: Date) { reminders.check(manual: false, automatic: host.archive.settings.checkForUpdates, now: now) }

    func add(to views: HostViews, _ commands: HostCommands, changed: @escaping @MainActor () -> Void) {
        reminders.onChange = changed
        // The strip above every page.
        views.add("update") { [self] _ in ViewContent(values: ["release": release]) }
        commands.on("settings.setDailyCheck") { [host] (with: Switch) in
            try host.mustBeEditable()
            host.preferences.setCheckForUpdates(with.value)
        }
        commands.on("update.check") { [self] (_: Nothing) in
            guard !reminders.checking else { throw HostError("alreadyChecking") }
            reminders.check(manual: true, automatic: false)
        }
        commands.on("update.skip") { [self] (_: Nothing) in try mustHaveRelease(); reminders.skip() }
        commands.on("update.dismiss") { [self] (_: Nothing) in try mustHaveRelease(); reminders.dismiss() }
    }

    private func mustHaveRelease() throws { if reminders.available == nil { throw HostError("noRelease") } }
}
