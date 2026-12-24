import AIROOMAppleStage
import Foundation
import AIROOMCore

/// Publishes the live stage director's state to SwiftUI; the director drives VTube Studio and the voice.
@MainActor
final class LiveStageController: ObservableObject {
    typealias Connection = LiveStageDirector.Connection

    let director = LiveStageDirector()

    init() { director.onChange = { [weak self] in self?.objectWillChange.send() } }

    var hotkeys: [MemberID: [VTSHotkey]] { director.hotkeys }
    var models: [MemberID: [VTSModel]] { director.models }
    var speaking: MemberID? { director.speaking }
    var lastWarning: LiveStageIssue? { director.lastWarning }
    /// Set while "Open VTube Studio" is starting instances.
    var launchStatus: LiveStageLaunch? { director.launchStatus }
    func rigStatus(_ agent: MemberID, language: InterfaceLanguage) -> String? {
        director.rigStatus[agent]?.displayText(language: language)
    }

    func connection(_ agent: MemberID) -> Connection { director.connection(agent) }
    func hotkeys(_ agent: MemberID) -> [VTSHotkey] { director.hotkeys(agent) }
    func models(_ agent: MemberID) -> [VTSModel] { director.models(agent) }
    func isConnected(_ agent: MemberID) -> Bool { director.isConnected(agent) }
    func isBusy(_ agent: MemberID) -> Bool { director.isBusy(agent) }

    func disconnect(_ agent: MemberID) { director.disconnect(agent) }
    func refreshHotkeys(_ agent: MemberID) async { await director.refreshHotkeys(agent) }
}
