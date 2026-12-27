import Foundation
import AIROOMStage
import AIROOMIdentity
import AIROOMTransport
#if os(Windows)
import AIROOMWindowsSpeech
import AIROOMWindowsTransport
#elseif canImport(AIROOMSpeech)
import AIROOMSpeech
#endif

// A member's body during a live show. The member's own agent CLI starts this
// as its MCP server (stdio). It speaks and moves only when the agent calls a
// tool, and holds the last pose (VTube Studio drops an injected value after
// ~1 s without a resend). It has no behavior of its own: no idle motion.
//
// stdout is the MCP channel. Nothing else may ever be written to it.

#if os(Windows)
import WinSDK

// Bypass CRT newline conversion, as airoom-command does. Nothing besides
// MCP responses may go to the standard output pipe.
func writeBodyData(_ data: Data, to stream: DWORD) {
    guard let handle = GetStdHandle(stream), handle != INVALID_HANDLE_VALUE else { return }
    data.withUnsafeBytes { bytes in
        var offset = 0
        while offset < bytes.count {
            var written: DWORD = 0
            guard WriteFile(handle, bytes.baseAddress! + offset, DWORD(bytes.count - offset), &written, nil), written > 0 else { break }
            offset += Int(written)
        }
    }
}

func note(_ text: String) { writeBodyData(Data("[airoom-body] \(text)\n".utf8), to: STD_ERROR_HANDLE) }
#else
setvbuf(stderr, nil, _IONBF, 0)
func note(_ text: String) { FileHandle.standardError.write(Data("[airoom-body] \(text)\n".utf8)) }
#endif

let arguments = CommandLine.arguments
func option(_ name: String) -> String? {
    guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
    return arguments[index + 1]
}
guard let memberArg = option("--member"), let socketPath = option("--socket") else {
    note("usage: airoom-body --member <id> --socket <path> [--english]")
    exit(64)
}
let englishArg = arguments.contains("--english")
let secret = ProcessInfo.processInfo.environment["AIROOM_BODY_SECRET"] ?? ""

/// The local link to AI Room (the floor manager).
final class RoomLink: @unchecked Sendable {
    private let socket: LineSocket
    init?(path: String) {
        guard let socket = LineSocket.connect(to: path) else { return nil }
        self.socket = socket
    }

    #if os(Windows)
    @discardableResult
    func send(_ message: LiveBodyMessage) -> Bool { socket.send(message.encoded()) }
    #else
    func send(_ message: LiveBodyMessage) { socket.send(message.encoded()) }
    #endif

    /// Blocks; calls `handle` for each message until the socket closes.
    func readLoop(_ handle: @escaping (LiveBodyMessage) -> Void) {
        socket.readLines { line in if let message = LiveBodyMessage.parse(line) { handle(message) } }
    }
}

@MainActor
final class Body {
    let member: MemberID
    var english: Bool
    let room: RoomLink?
    var config: LiveBodyConfig?
    let vts = VTubeStudioClient(makeTransport: { WebSocketVTSTransport(port: $0) })
    var connected = false
    var modelName = ""
    var hotkeys: [VTSHotkey] = []
    var expressions: [VTSExpression] = []
    /// Blinks by itself; everything else moves only when the agent moves it.
    var animator = LivePoseAnimator(idle: false, blinks: true)
    /// While a motion plays (until this time) the head and arms are left to it.
    var motionUntil: TimeInterval = 0
    var motionName = ""
    let clock = Date()
    var floor = false
    var speaking = false
    var vtsNote = ""
    #if os(Windows) || canImport(AIROOMSpeech)
    let speech = SpeechPlayer()
    #endif

    init(member: MemberID, english: Bool, room: RoomLink?) {
        self.member = member; self.english = english; self.room = room
    }

    var now: TimeInterval { Date().timeIntervalSince(clock) }
    func t(_ zh: String, _ en: String) -> String { english ? en : zh }

    // MARK: Room

    #if os(Windows)
    private var ending = false

    /// Both channels belong to this show. A CLI can keep its MCP input open
    /// after the room is gone, including while VTS is waiting for approval.
    func finish() async {
        guard !ending else { return }
        ending = true
        connected = false
        roomClosed()
        await vts.setOnConnectionLost(nil)
        await vts.disconnect()
        exit(0)
    }
    #endif

    func received(_ message: LiveBodyMessage) {
        #if os(Windows)
        guard !ending else { return }
        #endif
        switch message.kind {
        case .config:
            guard config == nil, let config = message.config else { return }
            self.config = config
            english = config.english
            if config.port > 0 { Task { await self.connectVTS() } }
        case .floor:
            floor = message.granted ?? false
            #if os(Windows) || canImport(AIROOMSpeech)
            if !floor && speaking { speech.stop() }
            #endif
        default: break
        }
    }

    func roomClosed() {
        floor = false
        #if os(Windows) || canImport(AIROOMSpeech)
        speech.stop()
        #endif
    }

    // MARK: VTube Studio

    func connectVTS() async {
        guard let config else { return }
        var token = config.token
        var attempt = 0
        #if os(Windows)
        var disconnected: AsyncStream<Void>?
        #endif
        while !connected {
            do {
                #if os(Windows)
                // Start listening before the initial request. A loss during
                // model setup must not race a second independent retry loop.
                guard !ending else { return }
                let (loss, signal) = AsyncStream<Void>.makeStream()
                disconnected = loss
                await vts.setOnConnectionLost { signal.finish() }
                guard !ending else { return }
                #endif
                let result = try await vts.connect(port: config.port, token: token, plugin: config.plugin,
                                                   mayAsk: attempt == 0 && token.isEmpty, approvalTimeout: 90)
                #if os(Windows)
                guard !ending else { return }
                self.config?.token = result.token
                #endif
                if result.token != token {
                    token = result.token
                    room?.send(LiveBodyMessage(kind: .token, member: member.rawValue, token: token))
                }
                modelName = result.model.name
                connected = true
                vtsNote = ""
            } catch {
                #if os(Windows)
                guard !ending else { return }
                attempt += 1
                let retry: Bool
                switch error {
                case VTSError.needsApproval, VTSError.notAuthenticated:
                    vtsNote = t("VTube Studio 需要重新授權。請在舞台設定按「連線」，再到 VTS 按 Allow。",
                                "VTube Studio needs approval. Click Connect in stage settings, then Allow in VTS.")
                    retry = false
                default:
                    retry = attempt < 30
                    vtsNote = retry
                        ? t("正在重新連接 VTube Studio。", "Reconnecting to VTube Studio.")
                        : t("無法連上 VTube Studio，請確認 API 已開啟後再按「連線」。",
                            "Cannot reach VTube Studio. Enable its API and click Connect.")
                }
                room?.send(LiveBodyMessage(kind: .status, member: member.rawValue, text: vtsNote))
                if !retry { await vts.disconnect(); return }
                #else
                vtsNote = error.localizedDescription
                attempt += 1
                room?.send(LiveBodyMessage(kind: .status, member: member.rawValue,
                                           text: t("身體連不上 VTube Studio：", "Body cannot reach VTube Studio: ") + vtsNote))
                #endif
                try? await Task.sleep(nanoseconds: UInt64(min(10, 1 + attempt)) * 1_000_000_000)
            }
        }
        #if !os(Windows)
        await vts.setOnConnectionLost { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.connected = false
                self.room?.send(LiveBodyMessage(kind: .status, member: self.member.rawValue,
                                                text: self.t("身體和 VTube Studio 斷線，重連中", "Body lost VTube Studio; reconnecting")))
                await self.connectVTS()
            }
        }
        #endif
        let explain = ["AI Room: left arm", "AI Room: right arm", "AI Room: left elbow", "AI Room: right elbow"]
        for (name, text) in zip(config.arms, explain) {
            try? await vts.createParameter(name, explanation: text, min: -1, max: 1, defaultValue: 0)
        }
        try? await vts.createParameter(browInput, explanation: "AI Room: brow angle (-1 angry, 1 worried)",
                                       min: -1, max: 1, defaultValue: 0)
        hotkeys = (try? await vts.hotkeys()) ?? []
        expressions = (try? await vts.expressions()) ?? []
        #if os(Windows)
        let ready = await vts.authenticated
        guard !ending, let disconnected else { return }
        #else
        let ready = true
        #endif
        if ready {
            room?.send(LiveBodyMessage(kind: .status, member: member.rawValue,
                                       text: t("身體已連上 VTube Studio（\(modelName)）", "Body connected to VTube Studio (\(modelName))")))
        }
        #if os(Windows)
        for await _ in disconnected { break }
        guard !ending else { return }
        connected = false
        room?.send(LiveBodyMessage(kind: .status, member: member.rawValue,
                                   text: t("身體和 VTube Studio 斷線，重連中", "Body lost VTube Studio; reconnecting")))
        Task { await self.connectVTS() }
        #endif
    }

    /// Holds the pose: VTube Studio needs every value at least once a second.
    func holdLoop() async {
        while true {
            try? await Task.sleep(nanoseconds: 33_000_000)
            guard connected, let config else { continue }
            let arms: LivePoseAnimator.ArmInputs? = config.arms.count == 4 ? {
                var inputs = LivePoseAnimator.ArmInputs(member: member)
                inputs.armL = config.arms[0]; inputs.armR = config.arms[1]
                inputs.elbowL = config.arms[2]; inputs.elbowR = config.arms[3]
                return inputs
            }() : nil
            var frame = animator.frame(at: now, mouthParameter: config.mouthParameter, arms: arms, browAngle: browInput)
            if now < motionUntil { frame = LivePoseAnimator.yieldingToMotion(frame, arms: arms) }
            await vts.inject(frame)
        }
    }

    var browInput: String { LivePoseAnimator.browAngleInput(member: member) }

    /// Switches `wanted` on (and every other expression off) or off.
    func setExpression(_ wanted: String, on: Bool) async -> (String, Bool) {
        if let fresh = try? await vts.expressions() { expressions = fresh }
        if hotkeys.isEmpty { hotkeys = (try? await vts.hotkeys()) ?? [] }
        guard let target = LiveBodyTools.expression(named: wanted, in: expressions, hotkeys: hotkeys) else {
            let names = expressions.map(\.name)
            return (t("找不到這個表情。可用的：", "No such expression. Available: ")
                    + (names.isEmpty ? t("（無）", "(none)") : names.joined(separator: ", ")), true)
        }
        do {
            if on {
                for other in expressions where other.active && other.file != target.file {
                    try await vts.setExpression(file: other.file, active: false)
                }
            }
            try await vts.setExpression(file: target.file, active: on)
        } catch {
            return (error.localizedDescription, true)
        }
        if let fresh = try? await vts.expressions() { expressions = fresh }
        return on ? (t("已打開「\(target.name)」，其他表情已關掉。", "\"\(target.name)\" is on; the others are off."), false)
                  : (t("已關掉「\(target.name)」。", "\"\(target.name)\" is off."), false)
    }

    func playMotion(_ wanted: String, seconds: Double) async -> (String, Bool) {
        if hotkeys.isEmpty { hotkeys = (try? await vts.hotkeys()) ?? [] }
        guard let hotkey = LiveBodyTools.motion(named: wanted, in: hotkeys) else {
            let names = hotkeys.filter(\.playsAnimation).map(\.name)
            return (t("找不到這個動作。可用的：", "No such motion. Available: ")
                    + (names.isEmpty ? t("（無）", "(none)") : names.joined(separator: ", ")), true)
        }
        do {
            try await vts.trigger(hotkeyID: hotkey.id)
        } catch {
            return (error.localizedDescription, true)
        }
        motionUntil = now + seconds
        motionName = hotkey.name
        return (t("正在播「\(hotkey.name)」；接下來 \(Int(seconds)) 秒頭和手交給動作，之後回到你最後擺的姿勢。",
                  "Playing \"\(hotkey.name)\"; for \(Int(seconds)) s the motion moves your head and arms, then your last pose returns."), false)
    }

    // MARK: Tools

    func call(_ name: String, _ arguments: [String: Any]) async -> (String, Bool) {
        switch LiveBodyTools.command(name: name, arguments: arguments) {
        case .failure(.unknownTool(let tool)): return (t("沒有這個工具：", "No such tool: ") + tool, true)
        case .failure(.badArguments(let why)): return (t("參數不對：", "Bad arguments: ") + why, true)
        case .success(.say(let text)): return await say(text)
        case .success(.pose(let pose)):
            animator.apply(pose, at: now)
            return (connected ? t("好，正在擺這個姿勢。", "OK, moving into the pose.")
                              : t("已記下姿勢，但身體還沒連上 VTube Studio，看不到。", "Pose kept, but VTube Studio is not connected, so it is not visible."), false)
        case .success(.expression(let wanted, let on)):
            guard connected else { return (t("身體還沒連上 VTube Studio。", "VTube Studio is not connected."), true) }
            return await setExpression(wanted, on: on)
        case .success(.motion(let wanted, let seconds)):
            guard connected else { return (t("身體還沒連上 VTube Studio。", "VTube Studio is not connected."), true) }
            return await playMotion(wanted, seconds: seconds)
        case .success(.describe):
            if connected, let fresh = try? await vts.expressions() { expressions = fresh }
            return (describe(), false)
        }
    }

    func say(_ text: String) async -> (String, Bool) {
        guard floor else {
            return (t("現在不是你的發言時間，這句沒有說出來。等主持人說輪到你。", "You do not hold the floor; nothing was said. Wait until it is your turn."), true)
        }
        guard !speaking else { return (t("你正在說上一句，等它念完再說。", "You are still speaking; wait for that line to finish."), true) }
        #if os(Windows) || canImport(AIROOMSpeech)
        speaking = true
        defer { speaking = false }
        #if os(Windows)
        guard let config else { return (t("還在等待舞台設定。", "Waiting for the stage settings."), true) }
        let delivery = await BodySpeech.deliver(text, member: member, config: config,
                                                language: english ? .english : .zhTW, player: speech,
                                                emit: { [room] in room?.send($0) ?? false }) { [weak self] level in
            await MainActor.run { self?.animator.mouth = level }
        }
        animator.mouth = 0
        let completed = floor
        switch delivery {
        case .disconnected:
            return (t("與 AI Room 的連線中斷。請先核對逐字稿，避免重複發言。",
                      "Lost the connection to AI Room. Check the transcript before repeating this line."), true)
        case .textOnly:
            return (t("語音已關閉，已送出文字。", "Voice is off. Sent as text."), false)
        case .empty:
            return (t("這句沒有可朗讀的文字。", "This line has no speakable text."), true)
        case .failed:
            let reason = t("Windows 無法播放這句話，請檢查系統語音和輸出裝置。",
                           "Windows could not play this line. Check the installed voices and output device.")
            room?.send(LiveBodyMessage(kind: .status, member: member.rawValue, text: reason))
            return (reason, true)
        case .interrupted where completed:
            return (t("這句話沒有開始播放。", "Playback did not start."), true)
        case .spoken, .interrupted: break
        }
        #else
        room?.send(LiveBodyMessage(kind: .speech, member: member.rawValue, text: text))
        let character = LiveCharacterStage(agent: member, voiceIdentifier: config?.voiceIdentifier ?? "",
                                           speechRate: config?.speechRate ?? 0.5, pitch: config?.pitch ?? 1)
        await speech.speak(text, character: character, language: english ? .english : .zhTW) { [weak self] level in
            await MainActor.run { self?.animator.mouth = level }
        }
        animator.mouth = 0
        let completed = floor
        room?.send(LiveBodyMessage(kind: .speech, member: member.rawValue, text: text, done: true))
        #endif
        return completed ? (t("說完了。", "Spoken."), false)
            : (t("說到一半被主持人收回了發言權。", "The host took the floor back mid-line."), true)
        #else
        return (t("這個版本沒有語音服務。", "Speech is unavailable in this build."), true)
        #endif
    }

    func describe() -> String {
        let v = animator.frame(at: now, mouthParameter: config?.mouthParameter ?? "MouthOpen")
        let pose = v.prefix(11).map { "\($0.0)=\(String(format: "%.2f", $0.1))" }.joined(separator: " ")
        var lines: [String] = []
        #if os(Windows)
        if config?.speechEnabled == false {
            lines.append(t("語音已關閉。say 仍會把文字送進直播間。", "Voice is off. Use say to send text to the live room."))
        }
        #endif
        if config?.port ?? 0 == 0 {
            #if os(Windows)
            lines.append(t("你這次沒有 Live2D 模型，pose 和 expression 不會有畫面。", "No Live2D model. Pose and expression have no visible effect."))
            #else
            lines.append(t("你這次沒有 Live2D 模型，只有聲音；pose 和 expression 不會有畫面。", "You have no Live2D model this time, only a voice; pose and expression have no visible effect."))
            #endif
        } else if connected {
            lines.append(t("VTube Studio：已連上，模型「\(modelName)」。", "VTube Studio: connected, model \"\(modelName)\"."))
        } else {
            lines.append(t("VTube Studio：尚未連上", "VTube Studio: not connected") + (vtsNote.isEmpty ? "" : "（\(vtsNote)）"))
        }
        lines.append(t("發言權：", "Floor: ") + (floor ? t("在你手上，可以 say。", "yours; you may say.") : t("不在你手上，say 會被拒絕；動作照樣可以做。", "not yours; say is refused, moving is fine.")))
        let none = t("（無）", "(none)")
        lines.append(t("表情（expression）：", "Expressions (expression): ")
                     + (expressions.isEmpty ? none : expressions.map(\.name).joined(separator: ", ")))
        let on = expressions.filter(\.active).map(\.name)
        lines.append(t("目前開著的表情：", "Expressions on now: ") + (on.isEmpty ? none : on.joined(separator: ", ")))
        let motions = hotkeys.filter(\.playsAnimation).map(\.name)
        lines.append(t("動作（motion）：", "Motions (motion): ") + (motions.isEmpty ? none : motions.joined(separator: ", ")))
        if now < motionUntil {
            lines.append(t("正在播動作「\(motionName)」，頭和手暫時交給它。", "Motion \"\(motionName)\" is playing; it has your head and arms for now."))
        }
        lines.append(t("眨眼會自己來；眉毛角度（brow_angle）要在模型參數設定把 \(browInput) 接到眉毛角度才會動。",
                       "You blink by yourself. brow_angle moves only if the model maps \(browInput) to its brow-angle parameters."))
        lines.append(t("目前姿勢：", "Current pose: ") + pose)
        lines.append(t("手臂：", "Arms: ") + ((config?.arms.count ?? 0) == 4 ? t("可以用 arm_left/arm_right/elbow_left/elbow_right。", "use arm_left/arm_right/elbow_left/elbow_right.") : t("這個模型沒有設定手臂。", "not set up on this model.")))
        lines.append(t("不是每個模型都做了所有部位的形變；擺了沒動，就是這個模型沒做那個部位。", "Not every model is rigged for every part; if a pose shows nothing, that part is not rigged."))
        return lines.joined(separator: "\n")
    }

    // MARK: MCP

    func rpc(_ message: [String: Any]) async {
        let method = message["method"] as? String
        guard let id = message["id"] else { return } // notifications need no reply
        switch method {
        case "initialize":
            let requested = (message["params"] as? [String: Any])?["protocolVersion"] as? String
            out(MCPWire.result(id: id, MCPWire.initializeResult(requested: requested, server: "airoom-body")))
        case "tools/list":
            out(MCPWire.result(id: id, ["tools": LiveBodyTools.definitions(english: english)]))
        case "tools/call":
            let params = message["params"] as? [String: Any] ?? [:]
            let (text, isError) = await call(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:])
            out(MCPWire.result(id: id, MCPWire.toolResult(text, isError: isError)))
        case "ping":
            out(MCPWire.result(id: id, [:]))
        default:
            out(MCPWire.error(id: id, code: -32601, message: "Method not found"))
        }
    }

    func out(_ data: Data) {
        #if os(Windows)
        writeBodyData(data, to: STD_OUTPUT_HANDLE)
        #else
        FileHandle.standardOutput.write(data)
        #endif
    }
}

let room = RoomLink(path: socketPath)
if room == nil { note("cannot reach AI Room at \(socketPath); speaking is disabled") }
let body = MainActor.assumeIsolated { Body(member: MemberID(rawValue: memberArg), english: englishArg, room: room) }
#if os(Windows)
var introduction = LiveBodyMessage(kind: .hello, member: memberArg, secret: secret)
introduction.supportsSpeechToggle = true
room?.send(introduction)
#else
room?.send(LiveBodyMessage(kind: .hello, member: memberArg, secret: secret))
#endif

if let room {
    Thread {
        room.readLoop { message in Task { @MainActor in body.received(message) } }
        #if os(Windows)
        Task { @MainActor in await body.finish() }
        #else
        Task { @MainActor in body.roomClosed() }
        #endif
    }.start()
}

// MCP on stdin; each request is handled concurrently, so pose works mid-say.
Thread {
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 65_536)
    while true {
        #if os(Windows)
        var bytes: DWORD = 0
        guard let input = GetStdHandle(STD_INPUT_HANDLE), input != INVALID_HANDLE_VALUE,
              ReadFile(input, &chunk, DWORD(chunk.count), &bytes, nil), bytes != 0 else { break }
        let count = Int(bytes)
        #else
        let count = read(STDIN_FILENO, &chunk, chunk.count)
        if count <= 0 { break }
        #endif
        buffer.append(contentsOf: chunk[0..<count])
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            Task { @MainActor in await body.rpc(object) }
        }
    }
    // The agent's CLI closed us: the show is over for this member.
    Task { @MainActor in
        #if os(Windows)
        await body.finish()
        #else
        body.roomClosed()
        await body.vts.disconnect()
        exit(0)
        #endif
    }
}.start()

Task { @MainActor in await body.holdLoop() }
#if os(Windows)
dispatchMain()
#else
RunLoop.main.run()
#endif
