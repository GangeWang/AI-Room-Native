import AIROOMCore
import AIROOMIdentity
import Foundation

/// How members call the owner and the language, above three tabs that each have their own
/// type. The key is the tab to open with; what is sent is the same for all of them.
@MainActor
final class SettingsPage: HostPage {
    struct Address: Encodable, Equatable { let look: MemberLook, address: String }

    private struct Text: Decodable { let value: String }
    private let host: WorkstationHost
    private let connections: ConnectionSettings
    private let backups: BackupSettings
    private let portable: PortableSettings
    private let workbench: WorkbenchSettings

    init(host: WorkstationHost, reports: HostReports, version: String, updates: WorkbenchSettings.Updates = .github,
         loginFolder: URL = LoginScript.defaultFolder) {
        self.host = host
        let actions = BackupActions(host: host, reports: reports)
        connections = ConnectionSettings(host: host, loginFolder: loginFolder)
        backups = BackupSettings(host: host, actions: actions)
        portable = PortableSettings(host: host, actions: actions)
        workbench = WorkbenchSettings(host: host, version: version, updates: updates)
        // The Mac app looks for a new version at the same moment.
        reports.beforeOpening = { [weak workbench] now in workbench?.checkDaily(now: now) }
    }

    var isCheckingUpdates: Bool { workbench.isChecking }

    func add(to views: HostViews, _ commands: HostCommands) {
        let changed: @MainActor () -> Void = { [weak views] in views?.changed() }
        views.add("settings") { [host, connections, backups, portable, workbench] _ in
            let archive = host.archive
            var values: [String: any Encodable & Equatable] = [
                "ownerName": archive.settings.userName, "language": archive.settings.language.rawValue,
                "canEdit": host.storage.canEdit, "canPersist": host.storage.canPersist, "canRestore": host.canRestore,
                "workspace": archive.settings.workspacePath, "question": host.unverifiedCopy?.path
            ]
            for part in [backups.values, portable.values, workbench.values] { values.merge(part) { _, new in new } }
            return ViewContent(values: values, lists: [
                "addresses": archive.members.map {
                    ViewContent.Entry($0.agent.rawValue, Address(look: MemberLook($0), address: $0.address(ownerName: archive.settings.ownerName)))
                },
                "programs": connections.entries, "backups": backups.entries
            ])
        }
        // The window asks this one wherever the owner is.
        views.add("restoreQuestion") { [host] _ in ViewContent(values: ["copy": host.unverifiedCopy?.path]) }

        commands.onAsk("settings.setOwnerName") { [host] (with: Text) in
            try host.mustBeEditable()
            host.preferences.setUserName(with.value)
            return host.archive.settings.userName
        }
        commands.on("settings.setLanguage") { [host] (with: Text) in
            guard let language = InterfaceLanguage(rawValue: with.value) else { throw HostError("noSuchLanguage") }
            try host.mustBeEditable()
            host.preferences.setLanguage(language)
        }
        commands.onAsk("settings.setWorkspace") { [host] (with: Text) in
            try host.mustBeEditable()
            host.preferences.setWorkspacePath(with.value)
            return host.archive.settings.workspacePath
        }
        // What was opened to look at does not stay in memory after the owner left the page.
        commands.on("settings.leave") { [backups, portable] (_: Nothing) in
            backups.closePreview()
            portable.close()
            changed()
        }
        connections.add(to: commands)
        backups.add(to: commands, changed: changed)
        portable.add(to: commands, changed: changed)
        workbench.add(to: views, commands, changed: changed)
        WithheldFilesCalls(host: host).add(to: commands)
    }
}

extension WorkstationHost {
    /// The core leaves settings alone without a word while the data is not open.
    func mustBeEditable() throws {
        guard storage.canEdit else {
            throw HostError("notEditable", HostWords(self).either("資料沒有打開，現在不能修改。", "The data is not open, so nothing can be changed."))
        }
    }
}

/// Stand-ins until the Mac app's wording files are shared. Each names the text it stands for.
extension HostWords {
    /// Which of the two the owner reads.
    func either(_ chinese: String, _ english: String) -> String { language == .english ? english : chinese }

    /// `BackupPresentation.text(_:)`
    func backup(_ report: BackupReport) -> String {
        switch report {
        case .cancelled(let copy):
            either("已取消。接下來的修改不會存檔；原本的資料留在 \(copy.lastPathComponent)。",
                 "Cancelled. Changes from now on are not saved; the original data is in \(copy.lastPathComponent).")
        case .restored(_, _, let paused):
            either("資料已經換好了，請重新檢查各程式的登入。", "The data was replaced. Check each program's sign-in again.")
                + (paused ? either("排程與成員閒聊先暫停了。", " Schedules and member chat are paused.") : "")
        case .needsConfirmation(let copy): error(LocalBackupError.unverifiedSafetyBackup(copy))
        case .restoreFailed(let reason, _): either("沒有換掉目前的資料：", "The current data was not replaced: ") + error(reason)
        case .backedUp(let file): either("已備份：", "Backed up: ") + file.lastPathComponent
        case .backupFailed(let reason): either("沒有備份成功：", "Not backed up: ") + error(reason)
        case .deleted: either("備份刪掉了。", "The backup was deleted.")
        case .deleteFailed(let reason): either("沒有刪掉備份：", "The backup was not deleted: ") + error(reason)
        case .exportUnavailable: either("現在不能存檔，沒有匯出。", "Nothing can be saved now, so nothing was exported.")
        case .exported(let file): either("已匯出：", "Exported: ") + file.lastPathComponent
        case .exportFailed(let reason): either("沒有匯出成功：", "Not exported: ") + error(reason)
        }
    }

    /// `ExecutorPresentation.connection(_:)`
    func connection(_ program: Executor) -> String {
        switch program {
        case .claude: either("使用 Claude 桌面版或另外安裝的 Claude Code", "Uses Claude Code from the Claude app or installed on its own")
        case .codex: either("使用 ChatGPT 桌面版或另外安裝的 Codex", "Uses Codex from the ChatGPT app or installed on its own")
        case .antigravity: either("使用 Google 的 Antigravity CLI（agy）", "Uses Google's Antigravity CLI (agy)")
        case .deepseek, .zcode, .unavailable: ""
        }
    }

    /// `ExecutorPresentation.setupNote(_:)`
    func setupNote(_ program: Executor) -> String {
        switch program {
        case .claude: either("留空會先找 Claude 桌面版的 Claude Code，再找 PATH。檢查登入不會讀取 Token。",
                           "Leave empty to look in the Claude app first, then in PATH. Checking never reads tokens.")
        case .codex: either("留空會先找 ChatGPT 桌面版的 Codex，再找 PATH。檢查登入不會讀取 Token。",
                          "Leave empty to look in the ChatGPT app first, then in PATH. Checking never reads tokens.")
        case .antigravity: either("留空會找 WinGet 安裝的 agy，再找 PATH。檢查登入是看它能不能列出模型。",
                                "Leave empty to look for the agy from WinGet, then in PATH. The check asks agy to list its models.")
        case .deepseek, .zcode, .unavailable: ""
        }
    }

    /// `ExecutorPresentation.signIn(_:_:)`
    func signIn(_ status: OfficialCLIStatus, _ program: Executor) -> String {
        switch status {
        case .authenticated: either("\(program.executableName) 已登入，不代表讀得到桌面 App 的對話。", "\(program.executableName) is signed in. This does not mean the desktop app's chats can be read.")
        case .notLoggedIn: either("\(program.executableName) 還沒登入。桌面 App 的登入不會共用，請按「去登入」。", "\(program.executableName) is not signed in. The desktop app does not share its sign-in: choose Sign in.")
        case .unreadableSignIn: either("讀不懂這個程式存的登入格式。", "The saved sign-in has a format that cannot be read.")
        case .notConfirmed: either("沒辦法確認有沒有登入。", "The sign-in could not be confirmed.")
        case .unsupportedPlatform: either("這個系統還不能檢查。", "This system cannot check it yet.")
        case .missingExecutable: either("找不到 \(program.executableName)，請安裝或選取它的位置。", "\(program.executableName) was not found. Install it or choose where it is.")
        case .timedOut: either("檢查太久沒有回應，登入資料沒有變更。", "The check took too long. No sign-in was changed.")
        case .checking: either("檢查中…", "Checking…")
        }
    }

    /// `UpdateReminders.Status.text`
    func update(_ status: UpdateReminders.Status) -> String {
        // The words stay in the language of the moment they were said.
        func either(_ chinese: String, _ english: String) -> String { status.language == .english ? english : chinese }
        return switch status.phase {
        case .checking: either("正在檢查…", "Checking…")
        case .unreachable: either("連不到 GitHub，請晚點再試。", "GitHub could not be reached. Try again later.")
        case .available(let version): either("有新版本 \(version)。", "Version \(version) is available.")
        case .current(let version): either("\(version) 已經是最新版本。", "\(version) is the latest version.")
        }
    }
}
