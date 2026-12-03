import Foundation
#if canImport(os)
import os
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: OBS Studio (obs-websocket 5, built into OBS 28+, default ws://127.0.0.1:4455)
// AI Room only ever touches its own scene and the inputs it named "AI Room …":
// it never edits, removes or reorders anything the user made. Loopback only.

/// What AI Room does with OBS during a show.
public struct OBSSettings: Codable, Equatable, Sendable {
    public enum Output: String, Codable, CaseIterable, Sendable {
        /// AI Room only fills its scene; the user starts and stops OBS.
        case none
        case record
        case stream
        case streamAndRecord

        public var records: Bool { self == .record || self == .streamAndRecord }
        public var streams: Bool { self == .stream || self == .streamAndRecord }
    }

    public var enabled: Bool
    public var port: Int
    /// The obs-websocket server password (OBS → Tools → WebSocket Server Settings).
    /// Stored with the encrypted state, like the VTube Studio tokens.
    public var password: String
    public var output: Output
    /// The chat panel: every spoken line, host cut-in and audience comment.
    public var notes: Bool

    public init(enabled: Bool = false, port: Int = 4455, password: String = "", output: Output = .none,
                notes: Bool = true) {
        self.enabled = enabled
        self.port = min(65_535, max(1_024, port))
        self.password = String(password.prefix(256))
        self.output = output
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey { case enabled, port, password, output, notes }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(enabled: try box.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
                  port: try box.decodeIfPresent(Int.self, forKey: .port) ?? 4455,
                  password: try box.decodeIfPresent(String.self, forKey: .password) ?? "",
                  output: (try? box.decodeIfPresent(Output.self, forKey: .output)) ?? Output.none,
                  notes: try box.decodeIfPresent(Bool.self, forKey: .notes) ?? true)
    }
}

public enum OBSError: Error, LocalizedError, Equatable {
    case unexpected(String)
    case authenticationFailed
    case requestFailed(String, String)
    case disconnected
    case timedOut(String)

    public var errorDescription: String? {
        switch self {
        case .unexpected(let what): return "OBS 回了看不懂的訊息：\(what)"
        case .authenticationFailed: return "OBS WebSocket 密碼不對，或 OBS 沒有開啟 WebSocket 伺服器。"
        case .requestFailed(let type, let comment): return "OBS 拒絕了 \(type)：\(comment)"
        case .disconnected: return "和 OBS 的連線中斷了。"
        case .timedOut(let type): return "OBS 沒有回應 \(type)。"
        }
    }
}

public enum OBSProtocol {
    public static let rpcVersion = 1

    /// The scene AI Room builds and owns.
    public static let sceneName = "AI Room 直播"
    public static let backgroundInput = "AI Room 背景圖"
    public static let topicInput = "AI Room 主題"
    public static let chatInput = "AI Room 聊天室"
    /// The Mac's sound (TTS voices) for the recording or stream: OBS on macOS has no
    /// desktop audio by default. macOS Audio Capture, "desktop" mode (type 0) — the voices
    /// come from AI Room and from each member's airoom-body, which an app capture could miss.
    public static let audioInput = "AI Room 聲音"
    public static let audioKind = "sck_audio_capture"
    /// Inputs earlier builds made; the scene builder removes them (they are AI Room's own).
    /// (The stage caption was dropped: it repeated the chat panel and covered the hosts.)
    public static let retiredInputs = ["AI Room 背景", "AI Room 留言", "AI Room 字幕"]
    public static func hostInput(_ name: String) -> String { "AI Room · \(name)" }

    /// DistroAV's NDI receiver (input kind), and its source-name setting.
    public static let ndiKind = "ndi_source"
    public static let ndiSourceSetting = "ndi_source_name"
    /// DistroAV's A/V sync: 1 is "Network" (NDI timestamps). VTube Studio's own help asks
    /// for Network; the default "Source Timing" (2) makes its NDI 5 picture stutter.
    public static let ndiSyncSetting = "ndi_sync"
    public static let ndiSyncNetwork = 1.0
    /// FreeType text on macOS/Linux; GDI+ text on Windows.
    public static let textKind = "text_ft2_source_v2"
    public static let imageKind = "image_source"

    /// obs-websocket's auth: base64(sha256(base64(sha256(password + salt)) + challenge)).
    public static func authentication(password: String, salt: String, challenge: String) -> String {
        #if canImport(CryptoKit)
        let secret = Data(SHA256.hash(data: Data((password + salt).utf8))).base64EncodedString()
        return Data(SHA256.hash(data: Data((secret + challenge).utf8))).base64EncodedString()
        #else
        return ""
        #endif
    }

    public static func message(op: Int, _ d: [String: JSONValue]) throws -> String {
        let data = try JSONEncoder().encode(JSONValue.object(["op": .number(Double(op)), "d": .object(d)]))
        return String(decoding: data, as: UTF8.self)
    }

    public static func identify(password: String, hello: JSONValue) throws -> String {
        // obs-websocket v5 EventSubscription::Outputs.
        var d: [String: JSONValue] = ["rpcVersion": .number(Double(rpcVersion)), "eventSubscriptions": .number(Double(1 << 6))]
        if let auth = hello["authentication"], let salt = auth["salt"]?.string, let challenge = auth["challenge"]?.string {
            d["authentication"] = .string(authentication(password: password, salt: salt, challenge: challenge))
        }
        return try message(op: 1, d)
    }

    public static func request(_ type: String, id: String, data: [String: JSONValue] = [:]) throws -> String {
        var d: [String: JSONValue] = ["requestType": .string(type), "requestId": .string(id)]
        if !data.isEmpty { d["requestData"] = .object(data) }
        return try message(op: 6, d)
    }

    /// The NDI name a VTube Studio instance sends. Instances take ports from 8001 up and
    /// name their NDI output in the same order: "Live2D Camera NDI5", "… NDI5 2", ….
    public static func vtsNDIName(port: Int) -> String {
        let order = port - 8000
        return order <= 1 ? "Live2D Camera NDI5" : "Live2D Camera NDI5 \(order)"
    }

    /// Picks the full NDI source ("MACHINE (Live2D Camera NDI5)") from the names DistroAV
    /// lists. The bracketed part must match exactly, so "… NDI5" never matches "… NDI5 2".
    public static func ndiSource(for stream: String, among names: [String]) -> String? {
        names.first { $0.hasSuffix("(\(stream))") }
    }

    /// An NDI sender on this Mac is announced as "HOSTNAME (stream)", the host name in
    /// capitals without ".local" (VTube Studio here: "GANGES-MACBOOKPRO (Live2D Camera NDI5)").
    /// Used when DistroAV has not listed the sender yet; it connects once the sender appears.
    public static func localNDIName(stream: String, hostName: String) -> String {
        var host = hostName
        if let dot = host.firstIndex(of: ".") { host = String(host[..<dot]) }
        return "\(host.uppercased()) (\(stream))"
    }

    /// One chat line: who spoke and what, flattened to a single line and clipped.
    public static func chatLine(speaker: String, line: String, limit: Int = 90) -> String {
        let flat = line.components(separatedBy: .newlines).filter { !$0.isEmpty }.joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !flat.isEmpty else { return "" }
        let clipped = flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
        return "\(speaker)：\(clipped)"
    }

    /// Breaks text into lines of at most `columns` full-width cells, done here because OBS's
    /// FreeType word wrap only breaks at spaces: in Chinese text a space was the only break
    /// point, so lines split there ("VTube" / "Studio"). CJK and full-width characters take a
    /// cell, others half. A break never leaves a space at the start of a line.
    public static func wrap(_ text: String, columns: Double) -> String {
        guard columns >= 2 else { return text }
        func width(_ c: Character) -> Double {
            guard let v = c.unicodeScalars.first?.value else { return 1 }
            let wide = (0x1100...0x115F).contains(v) || (0x2E80...0xA4CF).contains(v) || (0xAC00...0xD7A3).contains(v)
                || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v) || (0xFF00...0xFF60).contains(v)
                || (0xFFE0...0xFFE6).contains(v) || v >= 0x1F300
            return wide ? 1 : 0.55
        }
        func latin(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber || c == "." || c == "-" || c == "_") }
        return text.components(separatedBy: "\n").map { paragraph -> String in
            var lines: [String] = [], current = "", used = 0.0
            for c in paragraph {
                let w = width(c)
                if used + w > columns, !current.isEmpty {
                    // Keep a Latin word or number whole ("2022", "ChatGPT"): move its start to
                    // the next line when it is short enough to fit there.
                    var carry = ""
                    if latin(c) {
                        while let last = current.last, latin(last) { carry.insert(current.removeLast(), at: carry.startIndex) }
                        if carry.isEmpty || current.isEmpty || Double(carry.count) * 0.55 + w > columns {
                            current += carry; carry = ""
                        }
                    }
                    lines.append(current)
                    current = carry; used = Double(carry.count) * 0.55
                    if c == " ", current.isEmpty { continue }
                }
                current.append(c); used += w
            }
            lines.append(current)
            return lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// Where each of AI Room's items goes on a canvas. The left 65.5 % is the stage (hosts
    /// side by side, the topic top left); the right holds the chat
    /// panel drawn into the background. Sizes scale with the canvas height (1080 = 1).
    public struct Placement: Equatable, Sendable {
        public var x: Double, y: Double, alignment: Int
        public var boundsWidth: Double?, boundsHeight: Double?
    }

    public static let stageFraction = 0.655

    /// OBS alignment flags: left 1, right 2, top 4, bottom 8; 0 is centred.
    public static func hostPlacement(index: Int, count: Int, width: Double, height: Double) -> Placement {
        let stage = width * stageFraction
        let n = Double(max(1, count))
        let slot = stage * 0.92 / n
        let left = stage * 0.04
        return Placement(x: left + slot * Double(index) + slot / 2, y: height * 0.93, alignment: 8,
                         boundsWidth: slot, boundsHeight: height * 0.80)
    }
    public static func topicPlacement(width: Double, height: Double) -> Placement {
        let u = height / 1080
        return Placement(x: width * 0.03 + 92 * u, y: height * 0.058 - 9 * u, alignment: 5, boundsWidth: nil, boundsHeight: nil)
    }
    /// Inside the chat panel, below its header.
    public static func chatPlacement(width: Double, height: Double) -> Placement {
        let u = height / 1080
        return Placement(x: width * 0.68 + 30 * u, y: height * 0.065 + 96 * u, alignment: 5, boundsWidth: nil, boundsHeight: nil)
    }
    public static func chatWrapWidth(width: Double, height: Double) -> Double { width * 0.295 - 60 * height / 1080 }

    /// The last lines of the room, newest at the bottom, each clipped so the panel never overflows.
    /// The chat panel's text: the newest entries that fit in `maxLines` rows once wrapped,
    /// oldest at the top. When the panel is full the oldest scroll off the top; an entry that
    /// only partly fits keeps its last rows.
    public static func chat(_ lines: [String], columns: Double = .infinity, maxLines: Int = .max) -> String {
        var blocks: [[String]] = [], used = 0
        for entry in lines.reversed() {
            var rows = wrap(entry, columns: columns).components(separatedBy: "\n")
            let gap = blocks.isEmpty ? 0 : 1
            if used + gap + rows.count > maxLines {
                let room = maxLines - used - gap
                if room > 0 { rows = Array(rows.suffix(room)); blocks.append(rows) }
                break
            }
            blocks.append(rows)
            used += gap + rows.count
        }
        return blocks.reversed().map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
    }

    /// Rows of chat text that fit in the panel below its header, at a font size.
    public static func chatRows(height: Double, fontSize: Double) -> Int {
        let u = height / 1080
        let inner = height * 0.87 - 96 * u - 28 * u
        return max(4, Int(inner / (fontSize * 1.32)))
    }

    /// How many full-width cells fit in `wrapWidth` at a font size (a small margin kept).
    public static func columns(wrapWidth: Double, fontSize: Double) -> Double {
        (wrapWidth / max(1, fontSize)).rounded(.down) - 0.5
    }

    public static func transform(_ p: Placement) -> JSONValue {
        var t: [String: JSONValue] = ["positionX": .number(p.x), "positionY": .number(p.y),
                                      "alignment": .number(Double(p.alignment))]
        if let w = p.boundsWidth, let h = p.boundsHeight {
            t["boundsType"] = .string("OBS_BOUNDS_SCALE_INNER")
            t["boundsAlignment"] = .number(Double(p.alignment))
            t["boundsWidth"] = .number(w)
            t["boundsHeight"] = .number(h)
        }
        return .object(t)
    }

    /// OBS's FreeType text cannot load PingFang (it lives outside the font folders FreeType
    /// scans: "Failed to load font PingFang TC"); Heiti TC (/System/Library/Fonts/STHeiti
    /// Medium.ttc) has every Traditional Chinese character and loads.
    public static let textFace = "Heiti TC"

    /// FreeType text settings. Lines are broken by `wrap` before they get here. Text on the open stage gets an outline and
    /// shadow so it reads on any background; text inside the dark panel does not need them.
    public static func textSettings(_ text: String, size: Int, wrapWidth: Double, outlined: Bool = true,
                                    color: UInt32 = 0xFFFFFFFF) -> [String: JSONValue] {
        ["text": .string(text),
         "font": .object(["face": .string(textFace), "style": .string("Medium"), "size": .number(Double(size)),
                          "flags": .number(0)]),
         "outline": .bool(outlined), "drop_shadow": .bool(outlined),
         "word_wrap": .bool(false), "custom_width": .number(wrapWidth.rounded()),
         "color1": .number(Double(color)), "color2": .number(Double(color))]
    }
}

// MARK: Client

/// Request names and outcomes only (never settings, text or the password), for
/// `log show --predicate 'subsystem == "dev.airoom.native" AND category == "obs"'`.
public enum OBSLog {
    #if canImport(os)
    static let logger = Logger(subsystem: "dev.airoom.native", category: "obs")
    public static func note(_ message: String) { logger.notice("\(message, privacy: .public)") }
    #else
    public static func note(_ message: String) {}
    #endif
}

public struct OBSOutputEvent: Sendable {
    public enum Output: String, CaseIterable, Sendable {
        case stream = "Stream", record = "Record"
    }

    public enum State: String, Sendable {
        case starting = "OBS_WEBSOCKET_OUTPUT_STARTING"
        case started = "OBS_WEBSOCKET_OUTPUT_STARTED"
        case stopping = "OBS_WEBSOCKET_OUTPUT_STOPPING"
        case stopped = "OBS_WEBSOCKET_OUTPUT_STOPPED"
    }

    public let output: Output
    public let state: State
    /// Local identity for one observed lifecycle on this WebSocket connection.
    public let lifecycle: UUID?

    public init(output: Output, state: State, lifecycle: UUID? = nil) {
        self.output = output
        self.state = state
        self.lifecycle = lifecycle
    }

    init?(_ payload: JSONValue) {
        guard let type = payload["eventType"]?.string,
              let output = Output.allCases.first(where: { type == "\($0.rawValue)StateChanged" }),
              let value = payload["eventData"]?["outputState"]?.string, let state = State(rawValue: value) else { return nil }
        self.init(output: output, state: state)
    }
}

public enum OBSStartReply: Sendable {
    case accepted
    case rejected(String)
}

public actor OBSClient {
    public typealias TransportFactory = @Sendable (Int) -> any VTSTransport

    private let makeTransport: TransportFactory
    private var transport: (any VTSTransport)?
    private var receiver: Task<Void, Never>?
    private var pending: [String: CheckedContinuation<JSONValue, Error>] = [:]
    private struct OutputStart {
        let requestID: String
        let receive: @Sendable (OBSStartReply) -> Void
    }
    private var outputStarts: [OBSOutputEvent.Output: OutputStart] = [:]
    private var hello: CheckedContinuation<JSONValue, Error>?
    private var identified: CheckedContinuation<Void, Error>?
    /// Hello / Identified can arrive before anyone waits for them.
    private var earlyHello: JSONValue?
    private var earlyIdentified = false
    /// Bumped on every connect, so a late timeout from an earlier attempt is ignored.
    private var generation = 0
    private var onLost: (@Sendable () -> Void)?
    private var onOutputEvent: (@Sendable (OBSOutputEvent) -> Void)?
    private var outputLifecycles: [OBSOutputEvent.Output: UUID] = [:]
    public private(set) var connected = false

    public init(makeTransport: @escaping TransportFactory) { self.makeTransport = makeTransport }

    #if canImport(Darwin)
    public init() {
        self.init(makeTransport: { WebSocketVTSTransport(url: URL(string: "ws://127.0.0.1:\(min(65_535, max(1_024, $0)))")!) })
    }
    #endif

    public func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) { onLost = handler }
    public func setOnOutputEvent(_ handler: (@Sendable (OBSOutputEvent) -> Void)?) { onOutputEvent = handler }

    /// Connects, answers the Hello (with the password when OBS asks for one) and waits
    /// for Identified. Returns OBS's version.
    public func connect(port: Int, password: String, timeout: TimeInterval = 8) async throws -> String {
        disconnect()
        generation += 1
        let link = makeTransport(port)
        transport = link
        receiver = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let text = try await link.receive()
                    await self?.deliver(text, from: link)
                } catch {
                    await self?.connectionLost(link)
                    return
                }
            }
        }
        let greeting = try await awaitHello(timeout: timeout)
        guard transport === link else { throw OBSError.disconnected }
        try await link.send(try OBSProtocol.identify(password: password, hello: greeting))
        do {
            try await awaitIdentified(timeout: timeout)
        } catch {
            if transport === link { disconnect() }
            throw OBSError.authenticationFailed
        }
        guard transport === link else { throw OBSError.disconnected }
        connected = true
        let version = try? await request("GetVersion")
        return version?["obsVersion"]?.string ?? ""
    }

    public func disconnect() {
        receiver?.cancel(); receiver = nil
        transport?.close(); transport = nil
        connected = false
        outputLifecycles.removeAll()
        outputStarts.removeAll()
        earlyHello = nil; earlyIdentified = false
        hello?.resume(throwing: OBSError.disconnected); hello = nil
        identified?.resume(throwing: OBSError.disconnected); identified = nil
        let waiting = pending; pending = [:]
        for (_, waiter) in waiting { waiter.resume(throwing: OBSError.disconnected) }
    }

    @discardableResult
    public func request(_ type: String, _ data: [String: JSONValue] = [:], timeout: TimeInterval = 10) async throws -> JSONValue {
        try await request(type, data, timeout: timeout, output: nil)
    }

    public func stopOutput(_ output: OBSOutputEvent.Output, lifecycle: UUID, timeout: TimeInterval) async throws {
        _ = try await request("Stop\(output.rawValue)", [:], timeout: timeout, output: (output, lifecycle))
    }

    /// A request timeout releases the waiter. The same connection can still deliver its eventual reply.
    public func startOutput(_ output: OBSOutputEvent.Output, timeout: TimeInterval,
                            onReply: @escaping @Sendable (OBSStartReply) -> Void) async throws {
        _ = try await request("Start\(output.rawValue)", [:], timeout: timeout, output: nil, start: (output, onReply))
    }

    private func request(_ type: String, _ data: [String: JSONValue], timeout: TimeInterval,
                         output: (OBSOutputEvent.Output, UUID)?,
                         start: (OBSOutputEvent.Output, @Sendable (OBSStartReply) -> Void)? = nil) async throws -> JSONValue {
        guard let transport else { throw OBSError.disconnected }
        let id = UUID().uuidString
        let text = try OBSProtocol.request(type, id: id, data: data)
        OBSLog.note("→ \(type)")
        // A waiter is always resumed: by the reply, by the timeout below, or by disconnect().
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            await self?.expire(id, type)
        }
        return try await withCheckedThrowingContinuation { continuation in
            Task { await self.register(id, continuation, send: text, over: transport, output: output, start: start) }
        }
    }

    private func expire(_ id: String, _ type: String) {
        guard let waiter = pending.removeValue(forKey: id) else { return }
        OBSLog.note("✕ \(type) timed out")
        waiter.resume(throwing: OBSError.timedOut(type))
    }

    private func register(_ id: String, _ waiter: CheckedContinuation<JSONValue, Error>, send text: String,
                          over link: any VTSTransport, output: (OBSOutputEvent.Output, UUID)?,
                          start: (OBSOutputEvent.Output, @Sendable (OBSStartReply) -> Void)?) async {
        guard transport === link else { waiter.resume(throwing: OBSError.disconnected); return }
        if let (kind, lifecycle) = output, outputLifecycles[kind] != lifecycle {
            waiter.resume(throwing: OBSError.requestFailed("Stop\(kind.rawValue)", "OBS 輸出已變更。"))
            return
        }
        if let (kind, receive) = start {
            if outputLifecycles[kind] != nil {
                let reason = "OBS 輸出已啟用。"
                receive(.rejected(reason))
                waiter.resume(throwing: OBSError.requestFailed("Start\(kind.rawValue)", reason))
                return
            }
            outputStarts[kind] = OutputStart(requestID: id, receive: receive)
        }
        pending[id] = waiter
        do { try await link.send(text) }
        catch { pending.removeValue(forKey: id)?.resume(throwing: error) }
    }

    private func awaitHello(timeout: TimeInterval) async throws -> JSONValue {
        if let early = earlyHello { earlyHello = nil; return early }
        let round = generation
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            await self?.expireHandshake(round)
        }
        return try await withCheckedThrowingContinuation { hello = $0 }
    }
    private func awaitIdentified(timeout: TimeInterval) async throws {
        if earlyIdentified { earlyIdentified = false; return }
        let round = generation
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            await self?.expireHandshake(round)
        }
        try await withCheckedThrowingContinuation { identified = $0 }
    }
    private func expireHandshake(_ round: Int) {
        guard round == generation else { return }
        hello?.resume(throwing: OBSError.timedOut("Hello")); hello = nil
        identified?.resume(throwing: OBSError.timedOut("Identify")); identified = nil
    }

    private func deliver(_ text: String, from link: any VTSTransport) {
        guard transport === link,
              let data = text.data(using: .utf8), let message = try? JSONDecoder().decode(JSONValue.self, from: data),
              let op = message["op"]?.number, let d = message["d"] else { return }
        switch Int(op) {
        case 0:
            if let waiter = hello { hello = nil; waiter.resume(returning: d) } else { earlyHello = d }
        case 2:
            if let waiter = identified { identified = nil; waiter.resume() } else { earlyIdentified = true }
        case 5:
            if let event = OBSOutputEvent(d) {
                if event.state == .starting || (event.state == .started && outputLifecycles[event.output] == nil) {
                    outputLifecycles[event.output] = UUID()
                }
                let lifecycle = outputLifecycles[event.output]
                if event.state == .stopped { outputLifecycles.removeValue(forKey: event.output) }
                onOutputEvent?(.init(output: event.output, state: event.state, lifecycle: lifecycle))
            }
        case 7:
            guard let id = d["requestId"]?.string else { return }
            let waiter = pending.removeValue(forKey: id)
            let start = outputStarts.first { $0.value.requestID == id }.flatMap { outputStarts.removeValue(forKey: $0.key) }
            guard waiter != nil || start != nil else { return }
            let status = d["requestStatus"]
            OBSLog.note("← \(d["requestType"]?.string ?? "?") ok=\(status?["result"]?.bool ?? false) code=\(Int(status?["code"]?.number ?? 0)) \(status?["comment"]?.string ?? "")")
            if status?["result"]?.bool == true {
                start?.receive(.accepted)
                waiter?.resume(returning: d["responseData"] ?? .object([:]))
            } else {
                let reason = status?["comment"]?.string ?? "code \(Int(status?["code"]?.number ?? 0))"
                if status?["result"]?.bool == false { start?.receive(.rejected(reason)) }
                waiter?.resume(throwing: OBSError.requestFailed(d["requestType"]?.string ?? "?", reason))
            }
        default: break
        }
    }

    private func connectionLost(_ link: any VTSTransport) {
        guard transport === link else { return }
        OBSLog.note("connection lost (connected=\(connected))")
        let wasConnected = connected
        disconnect()
        if wasConnected { onLost?() }
    }
}
