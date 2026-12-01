import XCTest
@testable import AIROOMCore

final class OBSTests: XCTestCase {
    func testAuthenticationMatchesTheObsWebsocketFormula() {
        // Independent recomputation of base64(sha256(base64(sha256(password + salt)) + challenge)).
        let password = "supersecretpassword", salt = "lM1GncleQOaCu9lT1yeUZhFYnqhsLLP1G5lAGo3ixaI="
        let challenge = "+IxH4CnCiqpX1rM9scsNynZzbOe4KhDeYcTNS3PDaeY="
        XCTAssertEqual(OBSProtocol.authentication(password: password, salt: salt, challenge: challenge),
                       "1Ct943GAT+6YQUUX47Ia/ncufilbe6+oD6lY+5kaCu4=")
    }

    func testIdentifyOnlyCarriesAuthenticationWhenOBSAsksForIt() throws {
        let open = try OBSProtocol.identify(password: "pw", hello: .object(["rpcVersion": .number(1)]))
        XCTAssertFalse(open.contains("authentication"))
        let locked = try OBSProtocol.identify(password: "pw", hello: .object([
            "authentication": .object(["salt": .string("s"), "challenge": .string("c")])]))
        XCTAssertTrue(locked.contains("\"authentication\""))
        XCTAssertFalse(locked.contains("\"pw\""), "the password itself is never sent")
    }

    func testNDINamesFollowTheVTSPortOrder() {
        XCTAssertEqual(OBSProtocol.vtsNDIName(port: 8001), "Live2D Camera NDI5")
        XCTAssertEqual(OBSProtocol.vtsNDIName(port: 8002), "Live2D Camera NDI5 2")
        XCTAssertEqual(OBSProtocol.vtsNDIName(port: 8003), "Live2D Camera NDI5 3")
        let listed = ["MAC (Live2D Camera NDI5 2)", "MAC (Live2D Camera NDI5)", "MAC (Remote Connection 1)"]
        XCTAssertEqual(OBSProtocol.ndiSource(for: "Live2D Camera NDI5", among: listed), "MAC (Live2D Camera NDI5)")
        XCTAssertEqual(OBSProtocol.ndiSource(for: "Live2D Camera NDI5 2", among: listed), "MAC (Live2D Camera NDI5 2)")
        XCTAssertNil(OBSProtocol.ndiSource(for: "Live2D Camera NDI5 3", among: listed))
        XCTAssertEqual(OBSProtocol.localNDIName(stream: "Live2D Camera NDI5", hostName: "ganges-macbookpro.local"),
                       "GANGES-MACBOOKPRO (Live2D Camera NDI5)")
    }

    func testCaptionsAreOneLineAndClipped() {
        XCTAssertEqual(OBSProtocol.caption(speaker: "Claude", line: "  你好\n世界 "), "Claude：你好 世界")
        XCTAssertEqual(OBSProtocol.caption(speaker: "Claude", line: "  "), "")
        let long = OBSProtocol.caption(speaker: "C", line: String(repeating: "字", count: 300), limit: 10)
        XCTAssertEqual(long, "C：" + String(repeating: "字", count: 9) + "…")
    }

    func testHostsShareTheStageAndTheChatPanelHasTheRight() {
        let left = OBSProtocol.hostPlacement(index: 0, count: 2, width: 1920, height: 1080)
        let right = OBSProtocol.hostPlacement(index: 1, count: 2, width: 1920, height: 1080)
        let stage = 1920 * OBSProtocol.stageFraction
        XCTAssertLessThan(left.x, right.x)
        XCTAssertLessThanOrEqual(right.x + (right.boundsWidth ?? 0) / 2, stage + 0.5, "hosts stay on the stage")
        XCTAssertGreaterThan(OBSProtocol.chatPlacement(width: 1920, height: 1080).x, stage, "the chat panel is right of the stage")
        XCTAssertEqual(left.boundsWidth, right.boundsWidth)
        XCTAssertEqual(OBSProtocol.captionPlacement(width: 1920, height: 1080).x, stage / 2, accuracy: 0.001)
        // Scales with the canvas.
        XCTAssertEqual(OBSProtocol.chatPlacement(width: 3840, height: 2160).x, OBSProtocol.chatPlacement(width: 1920, height: 1080).x * 2, accuracy: 0.001)
    }

    func testTheChatKeepsTheNewestLines() {
        let lines = (1...12).map { "L\($0)" }
        XCTAssertEqual(OBSProtocol.chat(lines, keep: 3), "L10\n\nL11\n\nL12")
        XCTAssertEqual(OBSProtocol.chat([]), "")
    }

    func testSettingsDecodeOldStateAndClampValues() throws {
        let old = try JSONDecoder().decode(LiveStageSettings.self, from: Data(#"{"speechEnabled":true}"#.utf8))
        XCTAssertEqual(old.obs, OBSSettings())
        XCTAssertFalse(old.obs.enabled)
        XCTAssertEqual(OBSSettings(port: 80).port, 1_024)
        XCTAssertEqual(OBSSettings(password: String(repeating: "x", count: 900)).password.count, 256)
        let odd = try JSONDecoder().decode(OBSSettings.self, from: Data(#"{"enabled":true,"output":"broadcast"}"#.utf8))
        XCTAssertEqual(odd.output, .none, "an unknown output never starts anything")
        var stage = LiveStageSettings()
        stage.obs = OBSSettings(enabled: true, password: "pw", output: .stream)
        let back = try JSONDecoder().decode(LiveStageSettings.self, from: JSONEncoder().encode(stage))
        XCTAssertEqual(back.obs, stage.obs)
    }

    func testClientIdentifiesThenRequests() async throws {
        let fake = FakeOBS(password: "pw")
        let client = OBSClient(makeTransport: { _ in fake })
        let version = try await client.connect(port: 4455, password: "pw")
        XCTAssertEqual(version, "33.0.3")
        let scenes = try await client.request("GetSceneList")
        XCTAssertEqual(scenes["scenes"]?.array?.count, 1)
        do {
            try await client.request("CreateInput", ["inputName": .string("x")])
            XCTFail("a failed request throws")
        } catch let error as OBSError {
            XCTAssertEqual(error, .requestFailed("CreateInput", "already exists"))
        }
        await client.disconnect()
    }

    func testAWrongPasswordIsReported() async {
        let client = OBSClient(makeTransport: { _ in FakeOBS(password: "right") })
        do {
            _ = try await client.connect(port: 4455, password: "wrong", timeout: 1)
            XCTFail("should not connect")
        } catch let error as OBSError {
            XCTAssertEqual(error, .authenticationFailed)
        } catch { XCTFail("\(error)") }
    }
}

/// Scripted obs-websocket 5: Hello with a challenge, Identified only for the right password.
private final class FakeOBS: VTSTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var inbox: [String] = []
    private var waiters: [CheckedContinuation<String, Error>] = []
    private let password: String
    private let salt = "c2FsdA==", challenge = "Y2hhbGxlbmdl"

    init(password: String) {
        self.password = password
        push(#"{"op":0,"d":{"obsWebSocketVersion":"5.5.0","rpcVersion":1,"authentication":{"salt":"c2FsdA==","challenge":"Y2hhbGxlbmdl"}}}"#)
    }

    func send(_ text: String) async throws {
        let message = try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
        let d = message["d"]
        switch Int(message["op"]?.number ?? -1) {
        case 1:
            let expected = OBSProtocol.authentication(password: password, salt: salt, challenge: challenge)
            if d?["authentication"]?.string == expected { push(#"{"op":2,"d":{"negotiatedRpcVersion":1}}"#) }
        case 6:
            let id = d?["requestId"]?.string ?? "", type = d?["requestType"]?.string ?? ""
            switch type {
            case "GetVersion":
                push(#"{"op":7,"d":{"requestType":"GetVersion","requestId":"\#(id)","requestStatus":{"result":true,"code":100},"responseData":{"obsVersion":"33.0.3"}}}"#)
            case "GetSceneList":
                push(#"{"op":7,"d":{"requestType":"GetSceneList","requestId":"\#(id)","requestStatus":{"result":true,"code":100},"responseData":{"scenes":[{"sceneName":"Scene"}]}}}"#)
            default:
                push(#"{"op":7,"d":{"requestType":"\#(type)","requestId":"\#(id)","requestStatus":{"result":false,"code":601,"comment":"already exists"}}}"#)
            }
        default: break
        }
    }
    func receive() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if inbox.isEmpty { waiters.append(continuation); lock.unlock() }
            else { let next = inbox.removeFirst(); lock.unlock(); continuation.resume(returning: next) }
        }
    }
    func close() {
        lock.lock(); let pending = waiters; waiters = []; lock.unlock()
        pending.forEach { $0.resume(throwing: OBSError.disconnected) }
    }
    private func push(_ text: String) {
        lock.lock()
        if waiters.isEmpty { inbox.append(text); lock.unlock() }
        else { let waiter = waiters.removeFirst(); lock.unlock(); waiter.resume(returning: text) }
    }
}
