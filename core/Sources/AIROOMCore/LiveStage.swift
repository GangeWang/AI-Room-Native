import Foundation
import AIROOMIdentity
import AIROOMStage

public struct LiveStageSettings: Codable, Equatable, Sendable {
    public var speechEnabled: Bool
    public var vtsEnabled: Bool
    public var characters: [LiveCharacterStage]
    /// Members on Claude Code or Codex speak and move through their own body
    /// tools during a show; AI Room only manages the floor.
    public var agentBodies: Bool
    /// OBS Studio: AI Room's scene, chat panel and (optionally) record/stream.
    public var obs: OBSSettings

    public init(speechEnabled: Bool = false, vtsEnabled: Bool = false, characters: [LiveCharacterStage] = [],
                agentBodies: Bool = true, obs: OBSSettings = OBSSettings()) {
        self.speechEnabled = speechEnabled
        self.vtsEnabled = vtsEnabled
        self.agentBodies = agentBodies
        self.obs = obs
        var unique: [LiveCharacterStage] = []
        for item in characters where !unique.contains(where: { $0.agent == item.agent }) { unique.append(item) }
        for agent in MemberID.builtIn where !unique.contains(where: { $0.agent == agent }) {
            unique.append(LiveCharacterStage(agent: agent, drivesAvatar: true))
        }
        self.characters = unique
    }

    private enum CodingKeys: String, CodingKey { case speechEnabled, vtsEnabled, characters, agentBodies, obs }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(speechEnabled: try box.decodeIfPresent(Bool.self, forKey: .speechEnabled) ?? false,
                  vtsEnabled: try box.decodeIfPresent(Bool.self, forKey: .vtsEnabled) ?? false,
                  characters: try box.decodeIfPresent([LiveCharacterStage].self, forKey: .characters) ?? [],
                  agentBodies: try box.decodeIfPresent(Bool.self, forKey: .agentBodies) ?? true,
                  obs: (try? box.decodeIfPresent(OBSSettings.self, forKey: .obs)) ?? OBSSettings())
    }

    public var performs: Bool { speechEnabled || vtsEnabled }

    public func character(_ agent: MemberID) -> LiveCharacterStage {
        characters.first(where: { $0.agent == agent }) ?? LiveCharacterStage(agent: agent)
    }

    public mutating func updateCharacter(_ agent: MemberID, _ change: (inout LiveCharacterStage) -> Void) {
        if !characters.contains(where: { $0.agent == agent }) { characters.append(LiveCharacterStage(agent: agent, drivesAvatar: true)) }
        guard let index = characters.firstIndex(where: { $0.agent == agent }) else { return }
        change(&characters[index])
        let edited = characters[index]
        characters[index] = LiveCharacterStage(agent: edited.agent, voiceIdentifier: edited.voiceIdentifier,
            speechRate: edited.speechRate, pitch: edited.pitch, drivesAvatar: edited.drivesAvatar,
            vtsPort: edited.vtsPort, vtsToken: edited.vtsToken,
            vtsModelID: edited.vtsModelID, vtsModelName: edited.vtsModelName, aiRig: edited.aiRig, mouthParameter: edited.mouthParameter, emotionHotkeys: edited.emotionHotkeys)
    }
}
