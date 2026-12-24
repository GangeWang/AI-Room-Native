import Foundation

/// User preferences shared by the settings page and callers without a UI.
/// The archive owns change notifications, file releases and save failure reporting.
@MainActor
public struct WorkstationSettings {
    private let state: any SavedStateHolding

    public init(state: any SavedStateHolding) {
        self.state = state
    }

    public func setUserName(_ value: String) {
        guard !state.archive.settings.userName.utf8.elementsEqual(value.utf8) else { return }
        update { $0.userName = value }
    }

    public func setLanguage(_ value: InterfaceLanguage) {
        update { $0.language = value }
    }

    public func setWorkspacePath(_ path: String) {
        update { $0.workspacePath = path }
    }

    public func setExecutablePath(_ path: String, for executor: Executor) {
        update { $0.setPath(path, for: executor) }
    }

    public func setCheckForUpdates(_ enabled: Bool) {
        update { $0.checkForUpdates = enabled }
    }

    public func setReleased(_ file: WithheldFile, in folder: String, released: Bool) {
        guard let updated = Workstation.releasedFiles(state.archive.settings.releasedFiles, updating: file,
                                                     in: folder, released: released) else { return }
        update { $0.releasedFiles = updated }
    }

    private func update(_ edit: (inout NativeSettings) -> Void) {
        guard state.canEdit else { return }
        edit(&state.archive.settings)
        state.persist()
    }
}
