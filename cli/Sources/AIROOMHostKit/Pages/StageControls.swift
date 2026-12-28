import AIROOMCore
import AIROOMWording
import Foundation

/// The stage tab. Every edit changes only the named field. Changing a server
/// address invalidates its grant instead of sending it to the new listener.
@MainActor
final class StageControls {
    private let door: LiveDoor
    private(set) var voices: [HostStudio.Voice] = []
    private var readingVoices = false

    init(door: LiveDoor) { self.door = door }

    private struct Switches: Decodable { let speech: Bool?, vts: Bool?, bodies: Bool? }
    private struct Broadcast: Decodable {
        let enabled: Bool?, port: Int?, password: String?, clearPassword: Bool?, output: OBSSettings.Output?, notes: Bool?
    }
    private struct Person: Decodable { let agent: MemberID }
    private struct Character: Decodable {
        let agent: MemberID
        let voice: String?, rate: Double?, pitch: Double?, avatar: Bool?, port: Int?, rig: Bool?, mouth: String?
    }
    private struct Model: Decodable { let agent: MemberID, id: String }
    private struct Mapping: Decodable { let agent: MemberID, emotion: LiveEmotion, id: String }
    private struct Rehearsal: Decodable { let agent: MemberID, script: String }
    private var invalid: HostError {
        HostError("badStageValue", door.words.pick("請核對目前的舞台設定，再試一次。", "Check the current stage settings and try again."))
    }

    private func editable(_ agent: MemberID? = nil) throws -> (HostStudio, LiveStageSetup) {
        try door.edit()
        guard let studio = door.studio, let setup = door.setup else { throw invalid }
        if let agent {
            try door.member(agent)
            guard !studio.stage.isBusy(agent) else { throw door.busy }
        }
        return (studio, setup)
    }

    private func connected(_ agent: MemberID) throws -> (HostStudio, LiveStageSetup) {
        let (studio, setup) = try editable(agent)
        guard door.stage.vtsEnabled, door.stage.character(agent).drivesAvatar,
              studio.stage.isConnected(agent) else { throw invalid }
        return (studio, setup)
    }

    private func validate(_ port: Int?) throws {
        if let port, !(1024...65535).contains(port) { throw invalid }
    }

    func add(to commands: HostCommands, changed: @escaping () -> Void) {
        commands.onLater("stage.voices") { [self] (_: Nothing) in
            guard let studio = door.studio, door.canSave, door.stage.speechEnabled else { throw invalid }
            guard !readingVoices else { return Nothing() }
            readingVoices = true
            defer { readingVoices = false }
            let list = studio.voices
            let found = await Task.detached(priority: .utility) { list() }.value
            var seen = Set<String>()
            voices = found.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
            changed()
            return Nothing()
        }
        commands.on("stage.set") { [self] (with: Switches) in
            let (studio, setup) = try editable()
            if with.vts == false {
                for agent in Array(studio.stage.connections.keys) { studio.stage.disconnect(agent) }
            }
            setup.updateLiveStage {
                if let speech = with.speech { $0.speechEnabled = speech }
                if let vts = with.vts { $0.vtsEnabled = vts }
                if let bodies = with.bodies { $0.agentBodies = bodies }
            }
            try door.mustSave()
        }
        commands.on("stage.character") { [self] (with: Character) in try editCharacter(with) }
        commands.on("stage.rehearse") { [self] (with: Rehearsal) in
            let (_, setup) = try editable(with.agent)
            guard door.stage.performs, with.script.count <= 2_000 else { throw invalid }
            setup.rehearseStage(with.agent, script: with.script)
        }
        commands.on("stage.stopRehearsal") { [door] (_: Nothing) in
            guard !door.active, let stage = door.studio?.stage, stage.isRehearsing else { throw door.stale }
            stage.stop()
        }
        addOBS(to: commands)
        addAvatar(to: commands)
    }

    private func editCharacter(_ input: Character) throws {
        let agent = input.agent
        let (studio, setup) = try editable(agent)
        let old = door.stage.character(agent)
        try validate(input.port)
        if let voice = input.voice, !voice.isEmpty, voice != old.voiceIdentifier,
           !voices.contains(where: { $0.id == voice }) { throw invalid }
        let changeServer = input.port != nil && input.port != old.vtsPort
        if input.avatar == false || changeServer { studio.stage.disconnect(agent) }
        setup.updateStageCharacter(agent) {
            if let voice = input.voice { $0.voiceIdentifier = voice }
            if let rate = input.rate { $0.speechRate = rate }
            if let pitch = input.pitch { $0.pitch = pitch }
            if let avatar = input.avatar { $0.drivesAvatar = avatar }
            if let port = input.port { $0.vtsPort = port }
            if changeServer { $0.vtsToken = "" }
            if let rig = input.rig { $0.aiRig = rig }
            if let mouth = input.mouth { $0.mouthParameter = mouth }
        }
        try door.mustSave()
        if input.mouth != nil || input.rig != nil {
            let saved = door.stage.character(agent)
            studio.stage.setRig(agent, on: saved.aiRig, mouthParameter: saved.mouthParameter)
        }
    }

    private func addOBS(to commands: HostCommands) {
        commands.onLater("stage.obs") { [self] (with: Broadcast) in
            let (studio, setup) = try editable()
            try validate(with.port)
            let prior = door.stage.obs
            let changeServer = with.port != nil && with.port != prior.port
            if let password = with.password, password.count > 256 || with.clearPassword == true { throw invalid }
            let password = with.password.flatMap { $0.isEmpty ? nil : $0 }
            if changeServer || with.enabled == false || password != nil || with.clearPassword == true {
                await studio.configure { await studio.obs.leaveStudio() }
                try door.edit()
            }
            setup.updateLiveStage {
                if let enabled = with.enabled { $0.obs.enabled = enabled }
                if let port = with.port { $0.obs.port = port }
                if changeServer || with.clearPassword == true { $0.obs.password = "" }
                if let password { $0.obs.password = password }
                if let output = with.output { $0.obs.output = output }
                if let notes = with.notes { $0.obs.notes = notes }
            }
            try door.mustSave()
            return Nothing()
        }
        commands.onLater("stage.connectOBS") { [self] (_: Nothing) in
            let (studio, _) = try editable()
            let settings = door.stage.obs
            guard settings.enabled, !studio.obs.isConnected else { throw invalid }
            await studio.configure { await studio.obs.connect(settings) }
            return Nothing()
        }
        commands.onLater("stage.disconnectOBS") { [door] (_: Nothing) in
            guard door.free, let studio = door.studio else { throw door.busy }
            await studio.configure { await studio.obs.leaveStudio() }
            return Nothing()
        }
        commands.onLater("stage.scene") { [self] (_: Nothing) in
            let (studio, setup) = try editable()
            guard door.stage.obs.enabled, studio.obs.isConnected, !door.hosts.isEmpty else { throw invalid }
            let request = setup.sceneRequest(participants: door.hosts)
            let ports = request.hosts.compactMap(\.vtsPort)
            guard Set(ports).count == ports.count else { throw duplicatePort }
            await studio.configure { await studio.obs.buildScene(hosts: request.hosts, topic: request.topic) }
            return Nothing()
        }
    }

    private var duplicatePort: HostError {
        HostError("duplicatePort", door.words.pick("請替每個形象指定不同的 VTube Studio 連接埠。",
                                                 "Use a different VTube Studio port for each avatar."))
    }

    private func addAvatar(to commands: HostCommands) {
        commands.on("stage.launch") { [self] (_: Nothing) in
            let (studio, setup) = try editable()
            let members = setup.avatarMembers
            guard door.stage.vtsEnabled, !members.isEmpty, !members.contains(where: studio.stage.isBusy) else { throw invalid }
            let ports = members.map { door.stage.character($0).vtsPort }
            guard Set(ports).count == ports.count else { throw duplicatePort }
            setup.launchVTubeStudio()
        }
        commands.on("stage.connect") { [self] (with: Person) in
            let (studio, setup) = try editable(with.agent)
            let avatar = door.stage.character(with.agent)
            guard door.stage.vtsEnabled, avatar.drivesAvatar, !studio.stage.isConnected(with.agent) else { throw invalid }
            guard !setup.avatarMembers.contains(where: { $0 != with.agent && door.stage.character($0).vtsPort == avatar.vtsPort })
            else { throw duplicatePort }
            setup.connectVTubeStudio(with.agent)
        }
        commands.on("stage.disconnect") { [door] (with: Person) in
            guard door.free, let stage = door.studio?.stage else { throw door.busy }
            stage.disconnect(with.agent)
        }
        commands.on("stage.forget") { [self] (with: Person) in
            let (_, setup) = try editable(with.agent)
            setup.forgetVTubeStudioToken(with.agent)
            try door.mustSave()
        }
        commands.onLater("stage.refresh") { [self] (with: Person) in
            let (studio, _) = try connected(with.agent)
            await studio.configure {
                await studio.stage.refreshModels(with.agent)
                await studio.stage.refreshHotkeys(with.agent)
            }
            return Nothing()
        }
        commands.on("stage.model") { [self] (with: Model) in
            let (studio, setup) = try connected(with.agent)
            let model = studio.stage.models(with.agent).first { $0.id == with.id }
            guard with.id.isEmpty || model != nil else { throw invalid }
            setup.chooseStageModel(with.agent, with.id.isEmpty ? nil : model)
            try door.mustSave()
        }
        commands.onAsk("stage.match") { [self] (with: Person) in
            let (_, setup) = try connected(with.agent)
            let number = setup.autoMapStageEmotions(with.agent)
            try door.mustSave()
            return number
        }
        commands.on("stage.hotkey") { [self] (with: Mapping) in
            let (studio, setup) = try connected(with.agent)
            guard with.emotion != .neutral, with.id.isEmpty || studio.stage.hotkeys(with.agent).contains(where: { $0.id == with.id })
            else { throw invalid }
            setup.updateStageCharacter(with.agent) { $0.emotionHotkeys[with.emotion.rawValue] = with.id.isEmpty ? nil : with.id }
            try door.mustSave()
        }
    }
}
