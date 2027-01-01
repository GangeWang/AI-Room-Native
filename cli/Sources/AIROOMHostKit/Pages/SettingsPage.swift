import AIROOMCore
import AIROOMIdentity
import AIROOMWording
import Foundation

/// How members call the owner and the language, above three tabs that each have their own
/// type. The key is the tab to open with; what is sent is the same for all of them.
@MainActor
final class SettingsPage: HostPage {
    struct Address: Encodable, Equatable { let look: MemberLook, address: String }

    private struct Text: Decodable { let value: String }
    private let host: WorkstationHost
    private let connections: ConnectionSettings
    private let actions: BackupActions
    private let backups: BackupSettings
    private let portable: PortableSettings
    private let workbench: WorkbenchSettings
    #if os(Windows)
    private let recycle: RecycleSettings
    #endif

    init(host: WorkstationHost, reports: HostReports, version: String, updates: WorkbenchSettings.Updates = .github,
         loginFolder: URL = LoginScript.defaultFolder, copies: URL = FileManager.default.temporaryDirectory,
         studio: HostStudio? = nil) {
        self.host = host
        actions = BackupActions(host: host, reports: reports, studio: studio)
        connections = ConnectionSettings(host: host, loginFolder: loginFolder)
        backups = BackupSettings(host: host, actions: actions, reports: reports)
        portable = PortableSettings(host: host, actions: actions)
        workbench = WorkbenchSettings(host: host, version: version, updates: updates)
        #if os(Windows)
        recycle = RecycleSettings(host: host, actions: actions, reports: reports, copies: copies)
        #endif
        // The Mac app looks for a new version at the same moment.
        reports.beforeOpening = { [weak workbench] now in workbench?.checkDaily(now: now) }
    }

    var isCheckingUpdates: Bool { workbench.isChecking }

    private static func question(_ key: String, host: WorkstationHost) -> [String: any Encodable & Equatable] {
        #if os(Windows)
        if let copy = host.unverifiedCopy, let id = host.desk.backups.restoreQuestionID {
            return [key: copy.path, "questionID": id]
        }
        #endif
        return [key: host.unverifiedCopy?.path]
    }

    func add(to views: HostViews, _ commands: HostCommands) {
        let changed: @MainActor () -> Void = { [weak views] in views?.changed() }
        #if os(Windows)
        recycle.add(to: commands, changed: changed)
        let closeList: ((String) -> Void)? = { [recycle] _ in recycle.close() }
        #else
        let closeList: ((String) -> Void)? = nil
        #endif
        views.add("settings", onClose: closeList) { [host, connections, backups, portable, workbench, actions] _ in
            let archive = host.archive
            var values: [String: any Encodable & Equatable] = [
                "ownerName": archive.settings.userName, "language": archive.settings.language.rawValue,
                "canEdit": host.storage.canEdit, "canPersist": host.storage.canPersist, "canRestore": actions.canRestore,
                "workspace": archive.settings.workspacePath
            ]
            for part in [Self.question("question", host: host), backups.values, portable.values, workbench.values] {
                values.merge(part) { _, new in new }
            }
            return ViewContent(values: values, lists: [
                "addresses": archive.members.map {
                    ViewContent.Entry($0.agent.rawValue, Address(look: MemberLook($0), address: $0.address(ownerName: archive.settings.ownerName)))
                },
                "programs": connections.entries, "backups": backups.entries
            ])
        }
        // The window asks this one wherever the owner is.
        views.add("restoreQuestion") { [host] _ in ViewContent(values: Self.question("copy", host: host)) }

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
            closeList?("")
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
            throw HostError("notEditable", HostWords(self).notEditable())
        }
    }
}

/// The Settings sentences. Where the shared one names a Mac file or app, or its Terminal,
/// Windows has its own.
extension HostWords {
    /// Empty for a program this host cannot run yet: the shared line names its Mac app.
    func connection(_ program: Executor) -> String {
        switch program {
        case .claude, .codex, .antigravity: ExecutorPresentation(language: language).connection(program)
        case .deepseek, .zcode, .unavailable: ""
        }
    }

    func setupNote(_ program: Executor) -> String {
        switch program {
        case .claude: ExecutorPresentation(language: language).setupNote(program)
        case .codex: pick("留空會先找 ChatGPT 桌面版的 Codex，再找 PATH。檢查登入不會讀取 Token。",
                          "Leave empty to look in the ChatGPT app first, then in PATH. Checking never reads tokens.")
        case .antigravity: pick("留空會找 WinGet 安裝的 agy，再找 PATH。檢查登入是看它能不能列出模型。",
                                "Leave empty to look for the agy from WinGet, then in PATH. The check asks agy to list its models.")
        case .deepseek, .zcode, .unavailable: ""
        }
    }

    func signIn(_ status: OfficialCLIStatus, _ program: Executor) -> String {
        let name = program.executableName
        return switch status {
        case .notLoggedIn: pick("\(name) 還沒登入。桌面 App 的登入不會共用，請按「去登入」。", "\(name) is not signed in. The desktop app does not share its sign-in: choose Sign in.")
        case .notConfirmed: pick("沒辦法確認有沒有登入。", "The sign-in could not be confirmed.")
        default: ExecutorPresentation(language: language).signIn(status, program)
        }
    }
}
