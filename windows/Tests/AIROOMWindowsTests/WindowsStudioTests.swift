#if os(Windows)
import AIROOMCore
import AIROOMWindowsTransport
@testable import AIROOMWindowsStage
import Dispatch
import Foundation
import XCTest

private let localMachine = "TEST-RIG"
private let localCamera = "\(localMachine) (Live2D Camera NDI5 2)"

/// Real WinHTTP sockets against synthetic obs-websocket 5 and VTS peers.
/// No configured ports, password files, accounts, devices or broadcasts.
@MainActor
final class WindowsStudioTests: XCTestCase {
    private func wait(_ note: String, until done: @escaping @MainActor () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !done() {
            guard ContinuousClock.now < deadline else { XCTFail(note); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func director(machine: @escaping () throws -> String = { localMachine }) -> OBSShowDirector {
        let client = OBSClient(makeTransport: { WebSocketVTSTransport(port: $0) })
        var inputs = WindowsStudio.inputs
        inputs.ndiHostName = machine
        return OBSShowDirector(client: client, applicationAudioID: nil, openingLimit: .seconds(3),
                               stopLimit: .milliseconds(140), sceneInputs: inputs) { _, _ in "synthetic.png" }
    }

    func testRefusedLocalConnectionsFailWithoutLaunchingAnything() async throws {
        let peer = try LocalWebSocket(listening: false)
        let obs = director()
        await obs.connect(OBSSettings(enabled: true, port: peer.port))
        guard case .failed = obs.connection else { return XCTFail("OBS unexpectedly open") }
        XCTAssertFalse(obs.showInProgress)
        let client = VTubeStudioClient(makeTransport: { WebSocketVTSTransport(port: $0) })
        do {
            _ = try await client.connect(port: peer.port, token: "", plugin: "Offline", mayAsk: false)
            XCTFail("VTS unexpectedly open")
        } catch {}
        await client.disconnect()
        await obs.disconnect()
    }

    func testOBSStopWithoutStoppedEventHoldsTheNextShow() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.noStopEvent) }
        let obs = director()
        let config = OBSSettings(enabled: true, port: peer.port, output: .record)
        await obs.connect(config)
        XCTAssertTrue(obs.isConnected)
        obs.showStarted(config, topic: "測試一")
        await obs.waitForOpening()
        try await wait("record active") { obs.outputStatus == .active([.record]) }
        obs.showEnded()
        try await wait("unconfirmed stop") { obs.stopActions != nil }
        XCTAssertEqual(obs.stopActions, .confirm)
        XCTAssertTrue(obs.showInProgress)
        obs.showStarted(config, topic: "不得開第二場")
        XCTAssertEqual(obs.stopActions, .confirm)
        obs.confirmOutputsStopped()
        XCTAssertFalse(obs.showInProgress)
        await obs.disconnect()
        let log = try await server.value
        XCTAssertEqual(log.calls.filter { $0 == "StartRecord" }.count, 1)
        XCTAssertEqual(log.calls.filter { $0 == "StopRecord" }.count, 1)
    }

    func testOBSConnectionLossLeavesOutputsForTheOwnerToConfirm() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.dropOnStop) }
        let obs = director()
        let config = OBSSettings(enabled: true, port: peer.port, output: .record)
        obs.showStarted(config, topic: "掉線")
        await obs.waitForOpening()
        try await wait("record active") { obs.outputStatus == .active([.record]) }
        obs.showEnded()
        try await wait("disconnected") { obs.stopActions == .confirm && !obs.isConnected }
        XCTAssertTrue(obs.showInProgress)
        XCTAssertFalse(obs.canRetryStop)
        XCTAssertEqual(obs.outputStatus, .disconnected)
        obs.confirmOutputsStopped()
        XCTAssertEqual(obs.outputStatus, .confirmed)
        XCTAssertFalse(obs.showInProgress)
        _ = try await server.value
    }

    func testRetryingARejectedStopWaitsForTheCorrectEvent() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.rejectFirstStop) }
        let obs = director()
        obs.showStarted(OBSSettings(enabled: true, port: peer.port, output: .record), topic: "重試")
        await obs.waitForOpening()
        try await wait("record active") { obs.outputStatus == .active([.record]) }
        obs.showEnded()
        try await wait("retry offered") { obs.canRetryStop }
        XCTAssertTrue(obs.showInProgress)
        obs.retryStop()
        try await wait("stopped event") { !obs.showInProgress }
        XCTAssertEqual(obs.outputStatus, .stopped([.record]))
        await obs.disconnect()
        let log = try await server.value
        XCTAssertEqual(log.calls.filter { $0 == "StopRecord" }.count, 2)
    }

    func testSceneUsesGDIOwnedInputsWithoutChangingTheWindowsMixer() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.normal) }
        let obs = director()
        await obs.connect(OBSSettings(enabled: true, port: peer.port))
        await obs.buildScene(hosts: [("Voice", nil), ("Avatar", 8002)], topic: "台北的傍晚")
        XCTAssertEqual(obs.sceneStatus, .ready(scene: OBSProtocol.sceneName))
        await obs.disconnect()
        let log = try await server.value
        XCTAssertEqual(log.kinds, ["image_source", "ndi_source", "text_gdiplus_v3", "text_gdiplus_v3"])
        XCTAssertEqual(log.sources, [localCamera])
        XCTAssertEqual(log.fonts, ["Microsoft JhengHei", "Microsoft JhengHei"])
        XCTAssertFalse(log.calls.contains("RemoveInput"))
        XCTAssertFalse(log.calls.contains("StartRecord"))
        XCTAssertFalse(log.calls.contains("StartStream"))
    }

    func testNDISelectsTheLocalMachineEvenWhenTheRemoteCameraIsFirst() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.foreignFirst) }
        let obs = director()
        await obs.connect(OBSSettings(enabled: true, port: peer.port))
        await obs.buildScene(hosts: [("Avatar", 8002)], topic: "Local camera")
        XCTAssertEqual(obs.sceneStatus, .ready(scene: OBSProtocol.sceneName))
        await obs.disconnect()
        XCTAssertNil(obs.sceneStatus)
        let log = try await server.value
        XCTAssertEqual(log.sources, ["\(localMachine.lowercased()) (Live2D Camera NDI5 2)"])
    }

    func testNativeNDIHostIsAComputerLabelInsteadOfTheLoopbackAlias() throws {
        let name = try WindowsStudio.inputs.ndiHostName()
        XCTAssertFalse(name.isEmpty)
        XCTAssertFalse(name.contains("."))
        XCTAssertNotEqual(name.lowercased(), "localhost")
    }

    func testUnidentifiedMachineMakesNoSceneChanges() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.normal) }
        let obs = director { throw OBSError.localNDIHostUnavailable }
        await obs.connect(OBSSettings(enabled: true, port: peer.port))
        await obs.buildScene(hosts: [("Avatar", 8002)], topic: "Unknown computer")
        XCTAssertEqual(obs.sceneStatus, .failed(.client(.localNDIHostUnavailable)))
        await obs.disconnect()
        let log = try await server.value
        XCTAssertEqual(log.calls, ["GetVersion"])
    }

    func testRemoteOnlyNDIReportsMissingAndOnlyPreparesTheLocalCamera() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.foreignOnly) }
        let obs = director()
        await obs.connect(OBSSettings(enabled: true, port: peer.port))
        await obs.buildScene(hosts: [("Avatar", 8002)], topic: "Camera pending")
        let status = obs.sceneStatus
        await obs.disconnect()
        XCTAssertNil(obs.sceneStatus)
        let log = try await server.value
        XCTAssertEqual(log.sources, [localCamera])
        guard case .missingSources(let pending) = status else {
            return XCTFail("A remote camera or another local port must not make this scene ready")
        }
        XCTAssertEqual(pending.map(\.host), ["Avatar"])
        XCTAssertEqual(pending.map(\.stream), ["Live2D Camera NDI5 2"])
    }

    func testUnusableCanvasCannotCreateASceneOrCrashTheHost() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.invalidCanvas) }
        let obs = director()
        await obs.connect(OBSSettings(enabled: true, port: peer.port))
        await obs.buildScene(hosts: [], topic: "invalid")
        guard case .failed = obs.sceneStatus else { return XCTFail("invalid canvas was accepted") }
        await obs.disconnect()
        let log = try await server.value
        XCTAssertFalse(log.calls.contains("CreateScene"))
        XCTAssertTrue(log.kinds.isEmpty)
    }

    func testCollidingAvatarNamesRejectTheWholeSceneBeforeWritingAnything() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.normal) }
        let obs = director()
        await obs.connect(OBSSettings(enabled: true, port: peer.port))
        for (left, right) in [("阿月", "阿月"), ("Host", "hOsT"), ("茶 咖", " 茶　 咖 "),
                              ("Ａlice", "Alice"), ("Café", "Cafe\u{301}"), ("Host", "Host\0extra"),
                              ("  ", "Host")] {
            await obs.buildScene(hosts: [(left, 8001), (right, 8002)], topic: "Collision")
            if case .failed = obs.sceneStatus { continue }
            XCTFail("Both avatars could claim one OBS source: \(left) / \(right)")
        }
        await obs.disconnect()
        let log = try await server.value
        XCTAssertEqual(log.calls, ["GetVersion"], "Reject before creating the scene, input or background.")
    }

    func testVoiceOnlyNamesCannotCollideAndDistinctNamesKeepTheirSpelling() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.normal) }
        let obs = director()
        await obs.connect(OBSSettings(enabled: true, port: peer.port))
        await obs.buildScene(hosts: [("Claire", nil), ("Claire", 8002), ("Clairé", 8001), ("Kai 👩‍💻", 8003)],
                             topic: "Distinct")
        await obs.disconnect()
        let log = try await server.value
        XCTAssertEqual(log.avatars, ["AI Room · Claire", "AI Room · Clairé", "AI Room · Kai 👩‍💻"])
    }

    func testVTubeStudioTranscriptUsesTheSyntheticMemberAndDropsCleanly() async throws {
        let peer = try LocalWebSocket()
        // The transcript and the remote disconnect are separate assertions.
        // The server runs on its own blocking queue, never on the main actor.
        let received = DispatchSemaphore(value: 0)
        let server = peer.serve { socket in
            try socket.vts()
            guard received.wait(timeout: .now() + 5) == .success else {
                throw LocalWebSocket.Problem("client did not finish the VTS transcript")
            }
            try socket.frame([3, 232], opcode: 8)
        }
        let client = VTubeStudioClient(makeTransport: { WebSocketVTSTransport(port: $0) })
        let result = try await client.connect(port: peer.port, token: "test-only", plugin: "Offline", mayAsk: false)
        XCTAssertEqual(result.model.name, "練習角色")
        let keys = try await client.hotkeys()
        XCTAssertEqual(keys.first?.name, "開心")
        received.signal()
        _ = try await server.value
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while await client.authenticated, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        let stillConnected = await client.authenticated
        XCTAssertFalse(stillConnected)
        await client.disconnect()
    }

    func testVTubeStudioDisconnectWhileAwaitingHotkeysFailsTheRequest() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.vts(dropOnHotkeys: true) }
        let client = VTubeStudioClient(makeTransport: { WebSocketVTSTransport(port: $0) })
        _ = try await client.connect(port: peer.port, token: "test-only", plugin: "Offline", mayAsk: false)
        do {
            _ = try await client.hotkeys()
            XCTFail("A dropped request has no response")
        } catch {
            XCTAssertEqual(error as? VTSError, .disconnected)
        }
        try await server.value
        let stillConnected = await client.authenticated
        XCTAssertFalse(stillConnected)
        await client.disconnect()
    }

    func testVoiceOnlySceneNeedsNoDistroAVOrCamera() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.noDistro) }
        let obs = director { XCTFail("No camera required"); throw OBSError.localNDIHostUnavailable }
        await obs.connect(OBSSettings(enabled: true, port: peer.port))
        await obs.buildScene(hosts: [("Voice", nil)], topic: "Plain room")
        XCTAssertEqual(obs.sceneStatus, .ready(scene: OBSProtocol.sceneName))
        await obs.disconnect()
        XCTAssertNil(obs.sceneStatus)
        let log = try await server.value
        XCTAssertEqual(log.kinds, ["image_source", "text_gdiplus_v3", "text_gdiplus_v3"])
        XCTAssertTrue(log.sources.isEmpty)
    }

    func testMissingReceiverAndEmptyInputListStillAllowTheRequestedRecording() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.noDistro) }
        let obs = director()
        let config = OBSSettings(enabled: true, port: peer.port, output: .record)
        await obs.connect(config)
        await obs.buildScene(hosts: [("Avatar", 8002)], topic: "Cannot create a receiver")
        guard case .failed(.client(.requestFailed("CreateInput", _))) = obs.sceneStatus else {
            await obs.disconnect()
            _ = try await server.value
            return XCTFail("A missing DistroAV input must not look ready")
        }
        obs.showStarted(config, topic: "No text sources")
        await obs.waitForOpening()
        try await wait("recording without automatic panels") { obs.outputStatus == .active([.record]) }
        await obs.caption(speaker: "Host", line: "No text input")
        XCTAssertEqual(obs.lastWarning, .inputUpdateFailed(name: OBSProtocol.chatInput,
                                                           cause: .client(.missingTextInput(OBSProtocol.chatInput))))
        obs.showEnded()
        try await wait("recording stopped") { !obs.showInProgress }
        await obs.disconnect()
        let log = try await server.value
        XCTAssertEqual(log.calls.filter { $0 == "StartRecord" || $0 == "StopRecord" }, ["StartRecord", "StopRecord"])
        XCTAssertFalse(log.calls.contains("SetInputSettings"))
        XCTAssertFalse(log.calls.contains("StartStream"))
    }

    func testMissingSceneDoesNotRecordAnotherSceneOrLoseTheWarningAfterACaption() async throws {
        let peer = try LocalWebSocket()
        let server = peer.serve { try $0.obs(.missingScene) }
        let obs = director()
        obs.showStarted(OBSSettings(enabled: true, port: peer.port, output: .streamAndRecord), topic: "No scene")
        await obs.waitForOpening()
        XCTAssertEqual(obs.lastWarning, .missingScene(OBSProtocol.sceneName))
        await obs.caption(speaker: "Host", line: "Later in the room")
        XCTAssertEqual(obs.lastWarning, .missingScene(OBSProtocol.sceneName))
        obs.showEnded()
        try await wait("stopped without outputs") { !obs.showInProgress }
        await obs.disconnect()
        let log = try await server.value
        XCTAssertFalse(log.calls.contains("SetInputSettings"))
        XCTAssertFalse(log.calls.contains { $0.hasPrefix("Start") || $0.hasPrefix("Stop") })
    }
}

private extension LocalWebSocket.Peer {
    struct OBSLog: Sendable {
        var calls = [String](), kinds = [String](), fonts = [String](), sources = [String]()
        var avatars: [String] = []
    }
    enum Mode {
        case normal, invalidCanvas, noStopEvent, rejectFirstStop, dropOnStop, foreignFirst, foreignOnly
        case noDistro, missingScene
    }

    func obs(_ mode: Mode) throws -> OBSLog {
        var log = OBSLog()
        var active = false
        var hasScene = mode == .noDistro
        var created: [JSONValue] = []
        try text(#"{"op":0,"d":{"obsWebSocketVersion":"5.5.0","rpcVersion":1}}"#)
        let identify = try JSONDecoder().decode(JSONValue.self, from: Data(message().utf8))
        guard identify["op"]?.number == 1 else { throw LocalWebSocket.Problem("identify") }
        try text(#"{"op":2,"d":{"negotiatedRpcVersion":1}}"#)
        func event(_ state: String) throws {
            try text(#"{"op":5,"d":{"eventType":"RecordStateChanged","eventIntent":64,"eventData":{"outputState":"OBS_WEBSOCKET_OUTPUT_\#(state)"}}}"#)
        }
        while true {
            let frame = try next()
            if frame.opcode == 8 { try self.frame(frame.data, opcode: 8); return log }
            let request = try JSONDecoder().decode(JSONValue.self, from: Data(frame.data))
            guard let d = request["d"], let name = d["requestType"]?.string, let id = d["requestId"]?.string else {
                throw LocalWebSocket.Problem("request")
            }
            log.calls.append(name)
            let data = d["requestData"]
            var answer = [String: JSONValue](), code = 100
            switch name {
            case "GetVersion":
                answer["obsVersion"] = .string("test-only")
                answer["availableRequests"] = .array([.string("GetSceneList")])
            case "GetSceneList":
                let scene = hasScene ? OBSProtocol.sceneName : "Other"
                answer["scenes"] = (hasScene || mode == .missingScene)
                    ? .array([.object(["sceneName": .string(scene)])]) : .array([])
            case "GetSceneItemList": answer["sceneItems"] = .array(created)
            case "GetInputList": answer["inputs"] = .array(created)
            case "GetVideoSettings":
                answer["baseWidth"] = .number(mode == .invalidCanvas ? 1e50 : 1280)
                answer["baseHeight"] = .number(720)
            case "GetCurrentProgramScene": answer["currentProgramSceneName"] = .string(OBSProtocol.sceneName)
            case "GetInputSettings": code = 600
            case "GetInputPropertiesListPropertyItems":
                var names = [localCamera]
                if mode == .foreignFirst || mode == .foreignOnly {
                    names = ["OTHER-" + localCamera, "\(localMachine).elsewhere (Live2D Camera NDI5 2)",
                             "\(localMachine) (Live2D Camera NDI5 20)", "\(localMachine) (live2d camera ndi5 2)"]
                    if mode == .foreignFirst { names.append("\(localMachine.lowercased()) (Live2D Camera NDI5 2)") }
                }
                var items: [JSONValue] = names.map {
                    .object(["itemName": .string(localCamera), "itemValue": .string($0)])
                }
                if mode == .foreignOnly {
                    items.append(.object(["itemValue": .string(localCamera), "itemEnabled": .bool(false)]))
                    items.append(.object(["itemValue": .number(4), "itemName": .string(localCamera)]))
                }
                answer["propertyItems"] = .array(items)
            case "CreateInput":
                log.kinds.append(data?["inputKind"]?.string ?? "missing")
                if mode == .noDistro && data?["inputKind"]?.string == OBSProtocol.ndiKind {
                    code = 605
                    break
                }
                if data?["inputKind"]?.string == OBSProtocol.ndiKind { log.avatars.append(data?["inputName"]?.string ?? "") }
                if let font = data?["inputSettings"]?["font"]?["face"]?.string { log.fonts.append(font) }
                let itemID = JSONValue.number(Double(log.kinds.count))
                let source = data?["inputName"] ?? .null
                created.append(.object(["inputName": source, "sourceName": source, "inputKind": data?["inputKind"] ?? .null,
                                        "sceneItemId": itemID, "sceneItemEnabled": .bool(true)]))
                answer["sceneItemId"] = itemID
            case "SetInputSettings":
                if let source = data?["inputSettings"]?[OBSProtocol.ndiSourceSetting]?.string { log.sources.append(source) }
            case "GetRecordStatus": answer["outputActive"] = .bool(active)
            case "StartRecord":
                try event("STARTING")
                active = true
            case "StopRecord":
                if mode == .dropOnStop { return log }
                if mode == .rejectFirstStop && log.calls.filter({ $0 == "StopRecord" }).count == 1 { code = 500 }
                else { active = false }
            case "SetCurrentProgramScene":
                if mode == .missingScene { code = 600 }
            case "CreateScene": hasScene = true
            case "SetSceneItemIndex", "SetSceneItemTransform": break
            default: throw LocalWebSocket.Problem("unexpected OBS call: \(name)")
            }
            let response: [String: JSONValue] = [
                "requestType": .string(name), "requestId": .string(id),
                "requestStatus": .object(["result": .bool(code == 100), "code": .number(Double(code))]),
                "responseData": .object(answer)
            ]
            try text(OBSProtocol.message(op: 7, response))
            if name == "StartRecord" { try event("STARTED") }
            if name == "StopRecord", code == 100, mode != .noStopEvent {
                try event("STOPPING")
                try event("STOPPED")
            }
        }
    }

    func vts(dropOnHotkeys: Bool = false) throws {
        for name in ["Authentication", "CurrentModel", "HotkeysInCurrentModel"] {
            let query = try JSONDecoder().decode(JSONValue.self, from: Data(message().utf8))
            guard let id = query["requestID"]?.string, query["messageType"]?.string == name + "Request" else {
                throw LocalWebSocket.Problem("unexpected VTS call")
            }
            if dropOnHotkeys && name == "HotkeysInCurrentModel" {
                try frame([3, 232], opcode: 8)
                return
            }
            let data: [String: JSONValue]
            switch name {
            case "Authentication": data = ["authenticated": .bool(query["data"]?["authenticationToken"]?.string == "test-only")]
            case "CurrentModel": data = ["modelLoaded": .bool(true), "modelID": .string("sample"), "modelName": .string("練習角色")]
            default: data = ["availableHotkeys": .array([.object(["hotkeyID": .string("key"), "name": .string("開心")])])]
            }
            let value: [String: JSONValue] = [
                "apiName": .string("VTubeStudioPublicAPI"), "apiVersion": .string("1.0"),
                "messageType": .string(name + "Response"), "requestID": .string(id), "data": .object(data)
            ]
            try text(String(decoding: JSONEncoder().encode(value), as: UTF8.self))
        }
    }
}
#endif
