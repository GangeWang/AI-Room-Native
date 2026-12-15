import Foundation

/// User preferences shared by the settings page and callers without a UI.
/// The archive owns change notifications, file releases and save failure reporting.
@MainActor
package struct WorkstationSettings {
    private let state: any SavedStateHolding

    package init(state: any SavedStateHolding) {
        self.state = state
    }

    package func setUserName(_ value: String) {
        guard !state.archive.settings.userName.utf8.elementsEqual(value.utf8) else { return }
        update { $0.userName = value }
    }

    package func setLanguage(_ value: InterfaceLanguage) {
        update { $0.language = value }
    }

    package func setWorkspacePath(_ path: String) {
        update { $0.workspacePath = path }
    }

    package func setExecutablePath(_ path: String, for executor: Executor) {
        update { $0.setPath(path, for: executor) }
    }

    package func setCheckForUpdates(_ enabled: Bool) {
        update { $0.checkForUpdates = enabled }
    }

    package func setReleased(_ file: WithheldFile, in folder: String, released: Bool) {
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
