import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

/// A local, deterministic studio. No process, microphone, speakers or network.
@MainActor
final class StudioFixture {
    final class Voice: SpeechPlaying {
        var spoken: [String] = []
        var waiting = false
        func stop() { waiting = false }
        func speak(_ text: String, character: LiveCharacterStage, language: InterfaceLanguage,
                   onMouth: @escaping (Double) async -> Void) async {
            spoken.append(text)
            while waiting && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            await onMouth(0)
        }
    }

    @MainActor final class Grants {
        var paused = false
        var awaiting = false
        private(set) var requested = 0
        private(set) var modelLoads = 0
        var currentModel = "sample-model"
        func loadModel() {
            modelLoads += 1
            currentModel = "sample-model"
        }
        var dropLastLink: (() -> Void)?
        func connected(_ drop: @escaping @MainActor @Sendable () -> Void) { dropLastLink = drop }
        func beforeGrant() async {
            requested += 1
            awaiting = true
            while paused && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
            awaiting = false
        }
    }

    let grants = Grants()
    let recorder = Recorder()
    let speech = Voice()
    let studio: HostStudio

    init(launcher custom: VTubeStudioLauncher? = nil) {
        let launcher = custom ?? VTubeStudioLauncher(isListening: { _ in false }, launch: { _ in XCTFail("Unexpected launch") })
        let grants = self.grants
        let stage = LiveStageDirector(speech: speech, launcher: launcher) {
            VTubeStudioClient(makeTransport: { _ in StudioAvatarTransport(grants) })
        }
        let obs = OBSShowDirector(client: recorder, applicationAudioID: nil, stopLimit: .milliseconds(120),
                                  writeBackground: { _, _ in "fake-background.png" })
        studio = HostStudio(stage: stage, obs: obs, hasBody: true, voices: {
            [.init(id: "fixture", name: "測試聲音", language: "zh-TW"),
             .init(id: "fixture", name: "Repeated", language: "en-US"),
             .init(id: "", name: "Invalid", language: "en-US")]
        })
    }

    static func state(ready: Bool = true, output: OBSSettings.Output? = nil) -> SavedState {
        var state = SampleTestCase.empty()
        if ready { state.liveShow.topic = "今天聊聊深夜茶館的菜單" }
        state.liveStage.agentBodies = false
        if let output {
            state.liveStage.obs = OBSSettings(enabled: true, port: 4455, password: "SYNTHETIC-OBS-ONLY", output: output)
        }
        state.liveStage.updateCharacter(.claude) { $0.aiRig = false }
        state.liveStage.updateCharacter(.codex) { $0.aiRig = false }
        return state
    }

    actor Recorder: OBSControlClient {
        private var output: (@Sendable (OBSOutputEvent) -> Void)?
        private var lost: (@Sendable () -> Void)?
        private var lifecycle: UUID?
        private(set) var attempts = 0, starts = 0, stops = 0
        private var refuses = false

        func refuseConnection() { refuses = true }
        func connect(port: Int, password: String, timeout: TimeInterval) async throws -> String {
            attempts += 1
            if refuses { throw OBSError.authenticationFailed }
            return "31.0"
        }
        func disconnect() async {}
        func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) async { lost = handler }
        func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) async { output = handler }
        func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval) async throws -> JSONValue {
            switch type {
            case "GetRecordStatus", "GetStreamStatus": return .object(["outputActive": .bool(lifecycle != nil)])
            case "GetCurrentProgramScene": return .object(["currentProgramSceneName": .string(OBSProtocol.sceneName)])
            case "GetVideoSettings": return .object(["baseWidth": .number(1920), "baseHeight": .number(1080)])
            case "GetSceneList": return .object(["scenes": .array([])])
            case "GetSceneItemList": return .object(["sceneItems": .array([])])
            case "GetInputList": return .object(["inputs": .array([])])
            case "GetInputPropertiesListPropertyItems":
                let names = [8001, 8002].map { OBSProtocol.localNDIName(stream: OBSProtocol.vtsNDIName(port: $0),
                                                                       hostName: ProcessInfo.processInfo.hostName) }
                return .object(["propertyItems": .array(names.map { .object(["itemValue": .string($0)]) })])
            case "CreateInput", "CreateSceneItem", "GetSceneItemId": return .object(["sceneItemId": .number(1)])
            default: return .object([:])
            }
        }
        func startOutput(_ kind: OBSOutputEvent.Output, timeout: TimeInterval,
                         onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws {
            starts += 1
            lifecycle = UUID()
            output?(.init(output: kind, state: .starting, lifecycle: lifecycle))
            output?(.init(output: kind, state: .started, lifecycle: lifecycle))
            onReply(.accepted)
        }
        func stopOutput(_ kind: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws {
            guard self.lifecycle == lifecycle else { throw OBSError.disconnected }
            stops += 1
            // Never invent a STOPPED event. Tests separately drive confirmation.
            throw OBSError.timedOut("StopRecord")
        }
        func finish() {
            output?(.init(output: .record, state: .stopped, lifecycle: lifecycle))
            lifecycle = nil
        }
        func loseConnection() { lost?() }
    }
}

private final class StudioAvatarTransport: VTSTransport {
    private let channel = AsyncStream<String>.makeStream()
    private let grants: StudioFixture.Grants
    init(_ grants: StudioFixture.Grants) { self.grants = grants }

    func close() { channel.continuation.finish() }
    func receive() async throws -> String {
        for await reply in channel.stream { return reply }
        throw VTSError.disconnected
    }

    func send(_ text: String) async throws {
        let request = try VTSProtocol.decode(text)
        let model: JSONValue = .object(["modelLoaded": .bool(true), "modelID": .string("sample-model"),
                                        "modelName": .string("sample-model")])
        let data: JSONValue
        switch request.messageType {
        case "AuthenticationTokenRequest":
            await grants.beforeGrant()
            data = .object(["authenticationToken": .string("SYNTHETIC-VTS-ONLY")])
        case "AuthenticationRequest":
            await grants.connected { [weak self] in self?.close() }
            data = .object(["authenticated": .bool(true)])
        case "AvailableModelsRequest": data = .object(["availableModels": .array([model])])
        case "CurrentModelRequest":
            let current = await grants.currentModel
            data = .object(["modelLoaded": .bool(true), "modelID": .string(current), "modelName": .string(current)])
        case "ModelLoadRequest":
            await grants.loadModel()
            data = .object([:])
        case "HotkeysInCurrentModelRequest":
            data = .object(["availableHotkeys": .array([
                .object(["hotkeyID": .string("key-happy"), "name": .string("Happy"), "type": .string("ToggleExpression")]),
                .object(["hotkeyID": .string("key-shy"), "name": .string("Shy"), "type": .string("ToggleExpression")])
            ])])
        default: data = .object([:])
        }
        let type = request.messageType.replacingOccurrences(of: "Request", with: "Response")
        channel.continuation.yield(try VTSProtocol.encode(.init(requestID: request.requestID, messageType: type, data: data)))
    }
}
