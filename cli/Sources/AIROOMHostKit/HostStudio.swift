import AIROOMCore
import AIROOMIdentity
import Foundation

/// Runtime resources of this host. The page and the show use exactly the same
/// directors, including while the live page is closed. No device is opened by init.
@MainActor
package final class HostStudio {
    package struct Voice: Sendable, Equatable, Encodable, Identifiable {
        package let id, name, language: String
        package init(id: String, name: String, language: String) {
            self.id = id
            self.name = name
            self.language = language
        }
    }
    let stage: LiveStageDirector
    let obs: OBSShowDirector
    let voices: @Sendable () -> [Voice]
    let speechProblem: (InterfaceLanguage) -> String?
    let hasBody: Bool
    private var changed: () -> Void = {}
    private(set) var configuring = false { didSet { changed() } }

    package init(stage: LiveStageDirector, obs: OBSShowDirector, hasBody: Bool,
                 voices: @escaping @Sendable () -> [Voice],
                 speechProblem: @escaping (InterfaceLanguage) -> String? = { _ in nil }) {
        self.stage = stage
        stage.tracksSetup = true
        self.obs = obs
        self.hasBody = hasBody
        self.voices = voices
        self.speechProblem = speechProblem
    }

    func observe(_ reports: HostReports, changed: @escaping () -> Void) {
        self.changed = changed
        stage.onChange = changed
        obs.onChange = changed
        reports.listen { [weak self] report in
            if case .backup(.restored) = report { self?.leaveOldStudio() }
        }
    }

    /// A connection in automatic retry can still be explicitly disconnected.
    var settingUp: Bool {
        configuring || stage.isRehearsing || stage.launchStatus != nil ||
        obs.connection == .connecting || obs.sceneStatus == .building
    }

    var blocksRestore: Bool {
        obs.showInProgress || settingUp || stage.connections.keys.contains(where: stage.isBusy)
    }

    /// Hold edits while an asynchronous device request uses the old settings.
    func configure(_ work: () async -> Void) async {
        configuring = true
        defer { configuring = false }
        await work()
    }

    private func leaveOldStudio() {
        stage.leaveStudio()
        configuring = true
        Task { [self] in
            defer { configuring = false }
            await obs.leaveStudio()
        }
    }
}
