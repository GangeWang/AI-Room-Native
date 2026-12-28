import AIROOMCore
import AIROOMWording
import Foundation

/// Whitelisted display fields only. In particular neither the OBS password nor
/// a VTS plugin token (including those of disabled members) belongs on the wire.
@MainActor
struct StageLook {
    struct Status: Encodable, Equatable {
        let speech: Bool, vts: Bool, bodies: Bool, hasBody: Bool, busy: Bool, rehearsing: Bool
        let launch: String?, warning: String?, speechProblem: String?, subtitle: String
        let speaking: MemberID?
    }
    struct Broadcast: Encodable, Equatable {
        let enabled: Bool, port: Int, hasPassword: Bool, output: OBSSettings.Output, notes: Bool
        let connection: String, detail: String?, scene: String?, status: String?, warning: String?
        let pending: Bool, canRetry: Bool, canConfirm: Bool
    }
    struct Option: Encodable, Equatable {
        let id: String, name: String
    }
    struct Character: Encodable, Equatable {
        let look: MemberLook, enabled: Bool, participating: Bool, busy: Bool, note: String?
        let voice: String, rate: Double, pitch: Double, avatar: Bool, port: Int, hasToken: Bool
        let connection: String, detail: String?, model: String, modelName: String
        let models: [Option], rig: Bool, mouth: String, diagnostic: String?
        let hotkeys: [Option], mapping: [String: String]
    }

    let status: Status
    let broadcast: Broadcast
    let members: [Character]

    init(_ door: LiveDoor) {
        let studio = door.studio, stage = studio?.stage, settings = door.stage, words = door.words
        let language = words.language
        status = Status(speech: settings.speechEnabled, vts: settings.vtsEnabled, bodies: settings.agentBodies,
                        hasBody: studio?.hasBody == true, busy: studio?.settingUp == true, rehearsing: stage?.isRehearsing == true,
                        launch: stage?.launchStatus?.displayText(language: language),
                        warning: stage?.lastWarning?.displayText(language: language),
                        speechProblem: settings.speechEnabled ? studio?.speechProblem(language) : nil,
                        subtitle: stage?.speaking != nil ? stage?.subtitle ?? "" : "", speaking: stage?.speaking)
        let obs = studio?.obs.snapshot, stored = settings.obs
        let state: (String, String?) = switch obs?.connection ?? .off {
        case .off: ("off", nil)
        case .connecting: ("connecting", nil)
        case .connected(let version): ("connected", version)
        case .failed(let error): ("failed", error.displayText(language: language))
        }
        broadcast = Broadcast(enabled: stored.enabled, port: stored.port, hasPassword: !stored.password.isEmpty,
                              output: stored.output, notes: stored.notes, connection: state.0, detail: state.1,
                              scene: obs?.sceneStatus(language: language), status: obs?.outputStatus(language: language),
                              warning: obs?.lastWarning(language: language), pending: obs?.showInProgress == true,
                              canRetry: obs?.stopActions == .retryOrConfirm, canConfirm: obs?.stopActions != nil)

        let live = LivePresentation(language: language)
        let owners = Set(door.hosts), enabled = Set(door.host.enabledMemberIDs)
        members = door.host.archive.members.map { card -> Character in
            let agent = card.agent, character = settings.character(agent)
            let state: (String, String?) = switch stage?.connection(agent) ?? .off {
            case .off: ("off", nil)
            case .connecting: ("connecting", nil)
            case .connected(let model): ("connected", model)
            case .reconnecting(let attempt): ("reconnecting", String(attempt))
            case .failed(let issue): ("failed", issue.displayText(language: language))
            }
            let models = (stage?.models(agent) ?? []).map { Option(id: $0.id, name: $0.name) }
            let keys = (stage?.hotkeys(agent) ?? []).map { Option(id: $0.id, name: $0.name) }
            return Character(look: MemberLook(card), enabled: enabled.contains(agent), participating: owners.contains(agent),
                             busy: stage?.isBusy(agent) == true, note: door.active ? door.live.bodyNotes[agent].map(live.note) : nil,
                             voice: character.voiceIdentifier, rate: character.speechRate, pitch: character.pitch,
                             avatar: character.drivesAvatar, port: character.vtsPort, hasToken: !character.vtsToken.isEmpty,
                             connection: state.0, detail: state.1, model: character.vtsModelID, modelName: character.vtsModelName,
                             models: models, rig: character.aiRig, mouth: character.mouthParameter,
                             diagnostic: stage?.rigStatus[agent]?.displayText(language: language),
                             hotkeys: keys, mapping: character.emotionHotkeys)
        }
    }
}
