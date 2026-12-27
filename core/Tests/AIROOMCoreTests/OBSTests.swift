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
        let identify = try JSONDecoder().decode(JSONValue.self, from: Data(open.utf8))
        XCTAssertEqual(identify["d"]?["eventSubscriptions"]?.number, 64)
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

    func testChatLinesAreOneLineAndClipped() {
        XCTAssertEqual(OBSProtocol.chatLine(speaker: "Claude", line: "  你好\n世界 "), "Claude：你好 世界")
        XCTAssertEqual(OBSProtocol.chatLine(speaker: "Claude", line: "  "), "")
        XCTAssertEqual(OBSProtocol.chatLine(speaker: "GPT", line: "第一行\r\n第二行"), "GPT：第一行 第二行", "CR LF is one break")
        let long = OBSProtocol.chatLine(speaker: "C", line: String(repeating: "字", count: 300), limit: 10)
        XCTAssertEqual(long, "C：" + String(repeating: "字", count: 9) + "…")
        XCTAssertFalse(OBSProtocol.chatLine(speaker: "GPT", line: "我是 GPT").contains("\u{00A0}"),
                       "no no-break spaces: Heiti TC draws them as boxes")
    }

    func testWrappingBreaksAtTheWidthNotAtSpaces() {
        // 10 cells: CJK takes one, Latin about half.
        let wrapped = OBSProtocol.wrap("大家好，我是 GPT，今天第一次跟大家一起開台", columns: 10)
        let lines = wrapped.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "大家好，我是 GPT，", "the space before GPT is not a break point")
        XCTAssertTrue(lines.allSatisfy { !$0.hasPrefix(" ") }, "no line starts with a space")
        XCTAssertEqual(lines.joined().replacingOccurrences(of: " ", with: ""),
                       "大家好，我是GPT，今天第一次跟大家一起開台", "nothing is lost")
        XCTAssertEqual(OBSProtocol.wrap("短", columns: 10), "短")
        XCTAssertEqual(OBSProtocol.wrap("a\nb", columns: 10), "a\nb", "existing breaks stay")
        XCTAssertGreaterThan(OBSProtocol.columns(wrapWidth: 506, fontSize: 26), 18)
        // A number or Latin word is never cut in two.
        let year = OBSProtocol.wrap("ChatGPT 公開推出，2022 年", columns: 10).components(separatedBy: "\n")
        XCTAssertTrue(year.contains { $0.contains("2022") }, "\(year)")
        XCTAssertTrue(year.allSatisfy { !$0.hasPrefix(" ") })
        // A word longer than a line still breaks rather than overflowing forever.
        XCTAssertGreaterThan(OBSProtocol.wrap(String(repeating: "a", count: 40), columns: 5).components(separatedBy: "\n").count, 1)
    }

    func testHostsShareTheStageAndTheChatPanelHasTheRight() {
        let left = OBSProtocol.hostPlacement(index: 0, count: 2, width: 1920, height: 1080)
        let right = OBSProtocol.hostPlacement(index: 1, count: 2, width: 1920, height: 1080)
        let stage = 1920 * OBSProtocol.stageFraction
        XCTAssertLessThan(left.x, right.x)
        XCTAssertLessThanOrEqual(right.x + (right.boundsWidth ?? 0) / 2, stage + 0.5, "hosts stay on the stage")
        XCTAssertGreaterThan(OBSProtocol.chatPlacement(width: 1920, height: 1080).x, stage, "the chat panel is right of the stage")
        XCTAssertEqual(left.boundsWidth, right.boundsWidth)
        // Scales with the canvas.
        XCTAssertEqual(OBSProtocol.chatPlacement(width: 3840, height: 2160).x, OBSProtocol.chatPlacement(width: 1920, height: 1080).x * 2, accuracy: 0.001)
        XCTAssertTrue(OBSProtocol.retiredInputs.contains("AI Room 字幕"), "the stage caption is removed from old scenes")
    }

    func testTheChatKeepsTheNewestThatFitAndScrollsTheOldestOff() {
        let lines = (1...12).map { "L\($0)" }
        // One row each plus a blank row between: 5 rows hold the newest 3.
        XCTAssertEqual(OBSProtocol.chat(lines, columns: 10, maxLines: 5), "L10\n\nL11\n\nL12")
        XCTAssertEqual(OBSProtocol.chat([]), "")
        // A long newest entry fills the panel; older ones scroll off.
        let long = String(repeating: "字", count: 40)            // 4 rows at 10 columns
        let out = OBSProtocol.chat(["舊的", long], columns: 10, maxLines: 4)
        XCTAssertFalse(out.contains("舊的"))
        XCTAssertEqual(out.components(separatedBy: "\n").count, 4)
        // An entry that only partly fits keeps its last rows, never more than the panel holds.
        let partial = OBSProtocol.chat([long, "新"], columns: 10, maxLines: 4)
        XCTAssertEqual(partial.components(separatedBy: "\n").count, 4)
        XCTAssertTrue(partial.hasSuffix("新"))
        XCTAssertGreaterThan(OBSProtocol.chatRows(height: 1080, fontSize: 26), 15)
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

    #if os(Windows)
    func testMalformedNumbersNeverSettleTheWrongOBSRequest() async throws {
        let client = OBSClient(makeTransport: { _ in FakeOBS(password: "pw") })
        _ = try await client.connect(port: 4455, password: "pw")
        let answer = try await client.request("NumericFixture")
        XCTAssertEqual(answer["source"]?.string, "valid", "A non-integral opcode is not a reply.")
        do {
            _ = try await client.request("BadCodeFixture")
            XCTFail("Expected the failure status")
        } catch let error as OBSError {
            XCTAssertEqual(error, .requestFailed("BadCodeFixture", "code 0"))
        }
        do {
            _ = try await client.request("HugeCodeFixture")
            XCTFail("Expected the failure status")
        } catch let error as OBSError {
            XCTAssertEqual(error, .requestFailed("HugeCodeFixture", "code 0"))
        }
        await client.disconnect()
    }

    func testMalformedVTSErrorIsNotAnAuthorizationCode() throws {
        for value in [400.5, -1.25, 1e100, -1e100] {
            let data: JSONValue = .object(["errorID": .number(value), "message": .string("fixture")])
            let response = VTSEnvelope(requestID: "x", messageType: "APIError", data: data)
            XCTAssertThrowsError(try VTSProtocol.payload(response, expecting: "Test")) {
                XCTAssertEqual($0 as? VTSError, .api(code: -1, message: "fixture"))
            }
        }
    }
    #endif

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

    func testInputNotFoundUsesTheStatusCodeRatherThanTheServerComment() async throws {
        let client = OBSClient(makeTransport: { _ in FakeOBS(password: "pw") })
        _ = try await client.connect(port: 4455, password: "pw")
        do {
            try await client.request("GetInputSettings", ["inputName": .string(OBSProtocol.audioInput)])
            XCTFail("Expected missing input")
        } catch let error as OBSError {
            XCTAssertEqual(error, .inputNotFound("fixture"))
        }
        await client.disconnect()
    }

    func testSceneNotFoundDependsOnBothRequestAndStatus() async throws {
        let client = OBSClient(makeTransport: { _ in FakeOBS(password: "pw") })
        _ = try await client.connect(port: 4455, password: "pw")
        for (type, expected) in [("SetCurrentProgramScene", OBSError.sceneNotFound("fixture")),
                                 ("GetCurrentProgramScene", .requestFailed("GetCurrentProgramScene", "fixture")),
                                 ("GetInputSettings", .inputNotFound("fixture"))] {
            do {
                _ = try await client.request(type)
                XCTFail("Expected resource not found")
            } catch let error as OBSError {
                XCTAssertEqual(error, expected)
            }
        }
        do {
            _ = try await client.request("SetCurrentProgramScene", ["sceneName": .string("invalid")])
            XCTFail("Expected a different request failure")
        } catch let error as OBSError {
            XCTAssertEqual(error, .requestFailed("SetCurrentProgramScene", "fixture"))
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

    func testStopCannotCrossObservedOutputLifecycles() async throws {
        let fake = FakeOBS(password: "pw")
        let client = OBSClient(makeTransport: { _ in fake })
        let (events, continuation) = AsyncStream<OBSOutputEvent>.makeStream()
        defer { continuation.finish() }
        await client.setOnOutputEvent { continuation.yield($0) }
        _ = try await client.connect(port: 4455, password: "pw")
        fake.emit(.stream, .starting)
        fake.emit(.stream, .started)
        var iterator = events.makeAsyncIterator()
        let starting = await iterator.next()
        let started = await iterator.next()
        let first = try XCTUnwrap(started?.lifecycle)
        XCTAssertEqual(starting?.lifecycle, first)

        fake.emit(.stream, .stopped)
        fake.emit(.stream, .starting)
        fake.emit(.stream, .started)
        let stopped = await iterator.next()
        let secondStarting = await iterator.next()
        let secondStarted = await iterator.next()
        let second = try XCTUnwrap(secondStarted?.lifecycle)
        XCTAssertEqual(stopped?.lifecycle, first)
        XCTAssertEqual(secondStarting?.lifecycle, second)
        XCTAssertNotEqual(first, second)
        do {
            try await client.stopOutput(.stream, lifecycle: first, timeout: 1)
            XCTFail("an older lifecycle cannot send a Stop request")
        } catch let error as OBSError {
            XCTAssertEqual(error, .requestFailed("StopStream", "OBS 輸出已變更。"))
        }
        try await client.stopOutput(.stream, lifecycle: second, timeout: 1)
        await client.disconnect()
    }

    func testStartReplyIsDeliveredAfterTheRequestTimesOut() async throws {
        let fake = FakeOBS(password: "pw")
        let client = OBSClient(makeTransport: { _ in fake })
        _ = try await client.connect(port: 4455, password: "pw")
        let lateReply = expectation(description: "correlated reply after timeout")
        do {
            try await client.startOutput(.record, timeout: 0.1) { reply in
                if case .accepted = reply { lateReply.fulfill() }
            }
            XCTFail("The Start request should time out before its reply is delivered")
        } catch let error as OBSError {
            XCTAssertEqual(error, .timedOut("StartRecord"))
        }
        try fake.replyToStart()
        await fulfillment(of: [lateReply], timeout: 2)
        await client.disconnect()
    }
}

/// Scripted obs-websocket 5: Hello with a challenge, Identified only for the right password.
private final class FakeOBS: VTSTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var inbox: [String] = []
    private var waiters: [CheckedContinuation<String, Error>] = []
    private var startRequestID: String?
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
            #if os(Windows)
            case "NumericFixture":
                push(#"{"op":1e100,"d":{"requestType":"NumericFixture","requestId":"\#(id)","requestStatus":{"result":true,"code":100}}}"#)
                push(#"{"op":7.5,"d":{"requestType":"NumericFixture","requestId":"\#(id)","requestStatus":{"result":true,"code":100},"responseData":{"source":"invalid"}}}"#)
                push(#"{"op":7,"d":{"requestType":"NumericFixture","requestId":"\#(id)","requestStatus":{"result":true,"code":100},"responseData":{"source":"valid"}}}"#)
            case "HugeCodeFixture":
                push(#"{"op":7,"d":{"requestType":"HugeCodeFixture","requestId":"\#(id)","requestStatus":{"result":false,"code":1e100}}}"#)
            case "BadCodeFixture":
                push(#"{"op":7,"d":{"requestType":"BadCodeFixture","requestId":"\#(id)","requestStatus":{"result":false,"code":600.5}}}"#)
            #endif
            case "GetVersion":
                push(#"{"op":7,"d":{"requestType":"GetVersion","requestId":"\#(id)","requestStatus":{"result":true,"code":100},"responseData":{"obsVersion":"33.0.3"}}}"#)
            case "SetCurrentProgramScene", "GetCurrentProgramScene":
                let code = d?["requestData"]?["sceneName"]?.string == "invalid" ? 400 : 600
                push(#"{"op":7,"d":{"requestType":"\#(type)","requestId":"\#(id)","requestStatus":{"result":false,"code":\#(code),"comment":"fixture"}}}"#)
            case "GetInputSettings":
                push(#"{"op":7,"d":{"requestType":"GetInputSettings","requestId":"\#(id)","requestStatus":{"result":false,"code":600,"comment":"fixture"}}}"#)
            case "GetSceneList":
                push(#"{"op":7,"d":{"requestType":"GetSceneList","requestId":"\#(id)","requestStatus":{"result":true,"code":100},"responseData":{"scenes":[{"sceneName":"Scene"}]}}}"#)
            case "StopStream":
                push(#"{"op":7,"d":{"requestType":"StopStream","requestId":"\#(id)","requestStatus":{"result":true,"code":100}}}"#)
            case "StartRecord":
                lock.withLock { startRequestID = id }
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

    func emit(_ output: OBSOutputEvent.Output, _ state: OBSOutputEvent.State) {
        push(#"{"op":5,"d":{"eventType":"\#(output.rawValue)StateChanged","eventIntent":64,"eventData":{"outputState":"\#(state.rawValue)"}}}"#)
    }

    func replyToStart() throws {
        let id = try XCTUnwrap(lock.withLock { startRequestID })
        push(#"{"op":7,"d":{"requestType":"StartRecord","requestId":"\#(id)","requestStatus":{"result":true,"code":100}}}"#)
    }
}
