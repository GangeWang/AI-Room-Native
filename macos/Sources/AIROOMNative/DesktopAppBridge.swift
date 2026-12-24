import AppKit
import Foundation
import AIROOMCore
import AIROOMWording

/// Opens an official desktop app. Every program states here how its app is reached.
/// AIROOM's conversation text, local encrypted state and credentials are
/// intentionally never forwarded, and this does not claim session sync.
@MainActor
struct VendorDesktop {
    let settings: NativeSettings
    private var english: Bool { settings.language == .english }

    /// Returns what to tell the owner, or nil when the app was asked to open.
    func open(_ agent: Executor) -> String? {
        switch agent {
        case .claude, .unavailable: return newSession(agent, app: "Claude")
        case .codex: return newSession(agent, app: "Codex")
        // These have no new-session link: just bring the app forward.
        case .deepseek:
            let app = CommandPlan.bundledDeepSeekPaths().map { URL(fileURLWithPath: $0) }
                .first { FileManager.default.fileExists(atPath: $0.path) }?
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            return bringForward(app, name: "DeepSeek Harness")
        case .antigravity: return bringForward(installed: "Antigravity")
        case .zcode: return bringForward(installed: "ZCode")
        }
    }

    private func bringForward(installed name: String) -> String? {
        let app = URL(fileURLWithPath: "/Applications/\(name).app")
        return bringForward(FileManager.default.fileExists(atPath: app.path) ? app : nil, name: name)
    }

    private func bringForward(_ app: URL?, name: String) -> String? {
        guard let app else { return english ? "\(name).app was not found." : "找不到 \(name).app。" }
        NSWorkspace.shared.open(app)
        return nil
    }

    /// The vendor's official *new Code session* flow.
    private func newSession(_ agent: Executor, app: String) -> String? {
        do {
            let url = try DesktopAppHandoff.newCodeSession(agent: agent, selectedWorkspace: settings.workspacePath)
            guard NSWorkspace.shared.urlForApplication(toOpen: url) != nil else {
                return english
                    ? "The official \(app) desktop app is not installed or its link handler is unavailable."
                    : "找不到 \(app) 桌面 App，或其連結協定尚未註冊。"
            }
            guard !NSWorkspace.shared.open(url) else { return nil }
            return english ? "Unable to open the official desktop app." : "無法開啟官方桌面 App。"
        } catch {
            return MemberPresentation(language: settings.language).failure(error)
        }
    }
}

@MainActor
extension WorkbenchModel {
    func openVendorDesktop(for member: MemberID) { openVendorDesktop(executor: archiveStore.executor(of: member)) }

    func openVendorDesktop(executor agent: Executor) {
        if let message = VendorDesktop(settings: archiveStore.archive.settings).open(agent) { status.message = message }
    }

    func checkVendorCLIAccount(for agent: Executor) { cliAccounts.service.check(agent, settings: archiveStore.archive.settings) }
}
