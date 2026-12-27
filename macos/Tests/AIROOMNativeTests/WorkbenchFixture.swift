import AppKit
import SwiftUI
import AIROOMCore
@testable import AIROOMNative

/// Keep the Core inputs to arrange states that the UI must only observe.
@MainActor
struct WorkbenchFixture {
    let model: WorkbenchModel
    let state: ArchiveState
    let activity: ActivityState

    init(store: LocalStateStore, runner: any CLIRunning,
         quotaReader: any AccountQuotaReading = AccountQuotaReader()) {
        let status = WorkbenchStatus()
        let archive = ArchiveStore(persistence: store, runner: runner, status: status)
        let activity = AgentActivity()
        state = archive.state
        self.activity = activity.state
        model = WorkbenchModel(archiveStore: archive, activity: activity, status: status,
                               obs: OBSController(client: TestOBS()), startsBackgroundWork: false,
                               quotaReader: quotaReader)
    }
}

/// Inspect the real SwiftUI hierarchy without taking keyboard focus or changing the user's window.
@MainActor
func withWorkbenchWindow<Content: View>(
    size: CGSize, @ViewBuilder content: () -> Content,
    actions: @MainActor (NSWindow, NSView) async throws -> Void
) async throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.animationBehavior = .none
    let host = NSHostingView(rootView: content())
    window.contentView = host
    window.orderBack(nil)
    let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
    let previous = NSApp.accessibilityAttributeValue(enhanced) as? Bool ?? false
    NSApp.accessibilitySetValue(true, forAttribute: enhanced)
    defer {
        if let sheet = window.attachedSheet { window.endSheet(sheet) }
        NSApp.accessibilitySetValue(previous, forAttribute: enhanced)
        window.close()
    }
    try await actions(window, host)
}
