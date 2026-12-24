import AIROOMAppleStage
import Foundation
import AIROOMCore

/// Publishes the OBS show director's state to SwiftUI; the director does the work.
@MainActor
final class OBSController: ObservableObject {
    typealias Connection = OBSShowDirector.Connection
    typealias StopActions = OBSShowDirector.StopActions

    let director: OBSShowDirector

    @Published private(set) var snapshot: OBSShowDirector.Snapshot
    var showInProgress: Bool { snapshot.showInProgress }

    init(client: any OBSControlClient = OBSClient()) {
        director = OBSShowDirector(client: client, applicationAudioID: Bundle.main.bundleIdentifier) {
            try OBSBackground.write(width: $0, height: $1)
        }
        snapshot = director.snapshot
        director.onChange = { [weak self] in
            guard let self else { return }
            let next = self.director.snapshot
            if next != self.snapshot { self.snapshot = next }
        }
    }

    var isConnected: Bool { director.isConnected }

    func connect(_ settings: OBSSettings) async { await director.connect(settings) }
    func disconnect() async { await director.disconnect() }
    func retryStop() { director.retryStop() }
    func confirmOutputsStopped() { director.confirmOutputsStopped() }
}
