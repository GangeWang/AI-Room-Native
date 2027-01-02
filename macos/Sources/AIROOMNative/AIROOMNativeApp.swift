import SwiftUI
import AppKit
import AIROOMCore
import AIROOMPresentation

/// The menu bar icon keeps AIROOM running after its window is closed, and a click on
/// the Dock icon then opened nothing by itself, so the app looked stuck.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openWorkbench: (() -> Void)?
    weak var workbench: WorkbenchModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        attemptToQuit(activate: { sender.activate(ignoringOtherApps: true) }, confirm: QuitConfirmation.ask,
                      reply: { sender.reply(toApplicationShouldTerminate: $0) })
    }

    func attemptToQuit(activate: @escaping () -> Void,
                       confirm: @escaping (QuitConfirmation.Reason, InterfaceLanguage) -> Bool,
                       reply: ((Bool) -> Void)? = nil)
        -> NSApplication.TerminateReply {
        guard let workbench else { return .terminateNow }
        let lifecycle = workbench.lifecycle
        guard !lifecycle.confirmingQuit else { return .terminateCancel }
        lifecycle.confirmingQuit = true
        func mayLeave() -> Bool {
            defer { lifecycle.confirmingQuit = false }
            guard lifecycle.host.quitReason != nil else { return true }
            activate()
            // Activation may itself have completed a save. Recheck without writing twice.
            guard let reason = lifecycle.host.quitReason else { return true }
            return confirm(reason, workbench.archiveStore.archive.settings.language)
        }
        _ = lifecycle.host.prepareToQuit()
        guard lifecycle.host.writesPending else { return mayLeave() ? .terminateNow : .terminateCancel }
        guard let reply else {
            lifecycle.confirmingQuit = false
            return .terminateCancel
        }
        Task {
            await lifecycle.host.finishPendingWrites()
            reply(mayLeave())
        }
        return .terminateLater
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Not the flag: the menu bar icon's own window can count as visible.
        let showing = sender.windows.contains { $0.canBecomeMain && $0.isVisible && !$0.isMiniaturized }
        guard !showing else { return true }
        openWorkbench?()
        sender.activate(ignoringOtherApps: true)
        return false
    }
}

/// The menu bar icon. It exists from launch whether or not a window ever opened, so it
/// is what hands the open-window action to the delegate, which has no SwiftUI environment.
private struct MenuBarIcon: View {
    let delegate: AppDelegate
    @ObservedObject var activity: AgentActivity
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Image(systemName: activity.anythingRunning ? "circle.hexagongrid.fill" : "circle.hexagongrid")
            .onAppear { delegate.openWorkbench = { openWindow(id: "main") } }
    }
}

@main
struct AIROOMNativeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var workbench = WorkbenchModel()

    init() {
        // Every rebuild is signed ad hoc with a new identity, so restoring the
        // previous build's window state fails and SwiftUI then opened no
        // window at all. The single workbench window is simply recreated.
        UserDefaults.standard.register(defaults: ["NSQuitAlwaysKeepsWindows": false])
    }

    var body: some Scene {
        // One workbench window: a single scene can always be reopened from the
        // Window menu or the Dock, and never splits state across two windows.
        Window("AI Room Native", id: "main") {
            ContentView()
                .workbenchEnvironment(workbench)
                .frame(minWidth: 840, minHeight: 560)
                .onAppear { delegate.workbench = workbench }
                // Daily opening: the first activation of each day (once the state is unlocked).
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    workbench.windowOpened()
                }
        }
        .defaultSize(width: 1180, height: 780)
        // Like upstream's tray icon: closing the window keeps AIROOM available here.
        MenuBarExtra {
            StudioMenuBar().workbenchEnvironment(workbench)
        } label: {
            MenuBarIcon(delegate: delegate, activity: workbench.activity)
                .onAppear { delegate.workbench = workbench }
        }
        .commands {
            WorkbenchCommands(workbench: workbench, archiveStore: workbench.archiveStore,
                              activity: workbench.activity, updates: workbench.updates,
                              lifecycle: workbench.lifecycle, notices: workbench.status)
        }
    }
}

struct WorkbenchCommands: Commands {
    let workbench: WorkbenchModel
    @ObservedObject var archiveStore: ArchiveStore
    @ObservedObject var activity: AgentActivity
    @ObservedObject var updates: ServiceStore<UpdateReminders>
    @ObservedObject var lifecycle: WorkstationStore
    @ObservedObject var notices: WorkbenchStatus

    private var blocked: Bool {
        notices.prompt(unverifiedCopy: lifecycle.host.unverifiedCopy) != nil
    }

    var updateCommand: some View {
        Button(StudioI18n.t("檢查更新…", "Check for Updates…", archiveStore.archive.settings.language)) {
            workbench.checkForUpdates(manual: true, announce: true)
        }
        .disabled(blocked || updates.service.checking)
    }

    var newTopicCommand: some View {
        Button(LocalizedUI.text("開始新對話", language: archiveStore.archive.settings.language)) { workbench.desk.newTopic(for: .claude) }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(blocked)
    }

    var settingsCommand: some View {
        Button(StudioI18n.t("設定…", "Settings…", archiveStore.archive.settings.language)) {
            workbench.settingsRequest += 1
        }
        .keyboardShortcut(",", modifiers: .command)
        .disabled(blocked)
    }

    var body: some Commands {
        // View › Show/Hide Sidebar (⌃⌘S), as in every Mac app with a sidebar.
        SidebarCommands()
        // AIROOM › Settings… (⌘,), where Mac users look for settings first.
        CommandGroup(replacing: .appSettings) { settingsCommand }
        CommandGroup(after: .appInfo) { updateCommand }
        CommandGroup(replacing: .newItem) { newTopicCommand }
        // The same 全部中止 as the menu bar icon, reachable while the window is in front.
        CommandMenu(StudioI18n.t("工作", "Work", archiveStore.archive.settings.language)) {
            Button(StudioI18n.t("全部中止", "Stop All", archiveStore.archive.settings.language)) { workbench.stopAll() }
                .keyboardShortcut(".", modifiers: [.command, .shift])
                .disabled(!activity.anythingRunning)
        }
    }
}

struct StudioMenuBar: View {
    @EnvironmentObject private var model: WorkbenchModel
    @EnvironmentObject private var archiveStore: ArchiveStore
    @EnvironmentObject private var activity: AgentActivity
    @EnvironmentObject private var updateStore: ServiceStore<UpdateReminders>
    private var attention = AttentionSource()
    @Environment(\.openWindow) private var openWindow
    private func t(_ zh: String, _ en: String) -> String { StudioI18n.t(zh, en, archiveStore.archive.settings.language) }

    var body: some View {
        ForEach(archiveStore.memberIDs) { agent in
            Text(archiveStore.memberName(agent) + t("：", ": ") + (activity.busyAgents.contains(agent) ? t("工作中", "Working") : t("空閒", "Idle")))
        }
        if activity.roomRunning { Text(t("茶歇室討論中", "Lounge is talking")) }
        if !attention.snapshot.visible.isEmpty {
            Text(t("\(attention.snapshot.visible.count) 項待你處理", "\(attention.snapshot.visible.count) items need you"))
        }
        if let release = updateStore.service.available {
            Button(t("有新版本 \(release.version)，前往下載", "Download version \(release.version)")) { model.openUpdatePage() }
        }
        Divider()
        Button(t("打開 AIROOM 工作室", "Open AIROOM")) {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Button(t("全部中止", "Stop All")) { model.stopAll() }
            .disabled(!activity.anythingRunning)
        Divider()
        Button(t("結束 AIROOM", "Quit AIROOM")) { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
