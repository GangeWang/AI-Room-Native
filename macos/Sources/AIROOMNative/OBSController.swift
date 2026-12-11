import Foundation
import AIROOMCore

/// Publishes the OBS show director's state to SwiftUI; the director does the work.
@MainActor
final class OBSController: ObservableObject {
    typealias Connection = OBSShowDirector.Connection
    typealias StopActions = OBSShowDirector.StopActions

    let director: OBSShowDirector

    @Published private(set) var connection: Connection = .off
    @Published private(set) var sceneStatus: String?
    @Published private(set) var lastWarning: String?
    /// What AI Room did with OBS's output this show ("錄影中", "收播時已停止錄影。").
    @Published private(set) var outputStatus: String?
    @Published private(set) var showInProgress = false
    @Published private(set) var stopActions: StopActions?

    init(client: any OBSControlClient = OBSClient()) {
        director = OBSShowDirector(client: client, writeBackground: { try OBSBackground.write(width: $0, height: $1) })
        director.onChange = { [weak self] in self?.copyState() }
    }

    /// Mirrors the director right after it changes, so `$showInProgress` and the rest keep publishing.
    private func copyState() {
        if connection != director.connection { connection = director.connection }
        if sceneStatus != director.sceneStatus { sceneStatus = director.sceneStatus }
        if lastWarning != director.lastWarning { lastWarning = director.lastWarning }
        if outputStatus != director.outputStatus { outputStatus = director.outputStatus }
        if showInProgress != director.showInProgress { showInProgress = director.showInProgress }
        if stopActions != director.stopActions { stopActions = director.stopActions }
    }

    var canRetryStop: Bool { director.canRetryStop }
    var isConnected: Bool { director.isConnected }

    func connect(_ settings: OBSSettings) async { await director.connect(settings) }
    func disconnect() async { await director.disconnect() }
    func buildScene(hosts: [(name: String, vtsPort: Int?)], topic: String) async {
        await director.buildScene(hosts: hosts, topic: topic)
    }
    func showStarted(_ settings: OBSSettings, topic: String) { director.showStarted(settings, topic: topic) }
    func caption(speaker: String, line: String) async { await director.caption(speaker: speaker, line: line) }
    func note(_ who: String, _ text: String) async { await director.note(who, text) }
    func showEnded() { director.showEnded() }
    func retryStop() { director.retryStop() }
    func confirmOutputsStopped() { director.confirmOutputsStopped() }
}
