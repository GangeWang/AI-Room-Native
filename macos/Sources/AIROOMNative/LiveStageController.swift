import AIROOMAppleStage
import Foundation
import AIROOMCore

/// Publishes the live stage director's state to SwiftUI; the director drives VTube Studio and the voice.
@MainActor
final class LiveStageController: ObservableObject {
    typealias Connection = LiveStageDirector.Connection

    let director = LiveStageDirector()

    init() { director.onChange = { [weak self] in self?.objectWillChange.send() } }

    var connections: [MemberID: Connection] { director.connections }
    var hotkeys: [MemberID: [VTSHotkey]] { director.hotkeys }
    var models: [MemberID: [VTSModel]] { director.models }
    var speaking: MemberID? { director.speaking }
    var subtitle: String { director.subtitle }
    var lastWarning: String? { director.lastWarning?.displayText }
    /// Set while "Open VTube Studio" is starting instances.
    var launchStatus: String? { director.launchStatus?.displayText }
    func rigStatus(_ agent: MemberID, language: InterfaceLanguage) -> String? {
        director.rigStatus[agent]?.displayText(language: language)
    }

    func connection(_ agent: MemberID) -> Connection { director.connection(agent) }
    func hotkeys(_ agent: MemberID) -> [VTSHotkey] { director.hotkeys(agent) }
    func models(_ agent: MemberID) -> [VTSModel] { director.models(agent) }
    func isConnected(_ agent: MemberID) -> Bool { director.isConnected(agent) }
    func isBusy(_ agent: MemberID) -> Bool { director.isBusy(agent) }

    func connect(_ agent: MemberID, port: Int, token: String, modelID: String, aiRig: Bool,
                 mouthParameter: String, onNewToken: @escaping (String) -> Void) {
        director.connect(agent, port: port, token: token, modelID: modelID, aiRig: aiRig,
                         mouthParameter: mouthParameter, onNewToken: onNewToken)
    }
    func disconnect(_ agent: MemberID) { director.disconnect(agent) }
    func useModel(_ agent: MemberID, modelID: String) { director.useModel(agent, modelID: modelID) }
    func setRig(_ agent: MemberID, on: Bool, mouthParameter: String) {
        director.setRig(agent, on: on, mouthParameter: mouthParameter)
    }
    func refreshHotkeys(_ agent: MemberID) async { await director.refreshHotkeys(agent) }
    func refreshModels(_ agent: MemberID) async { await director.refreshModels(agent) }
    func launchVTubeStudio(ports: [Int], then: @escaping () -> Void) { director.launchVTubeStudio(ports: ports, then: then) }
    func rehearse(_ agent: MemberID, name: String, stage: LiveStageSettings, language: InterfaceLanguage,
                  script: String = "") {
        director.rehearse(agent, name: name, stage: stage, language: language, script: script)
    }
}
