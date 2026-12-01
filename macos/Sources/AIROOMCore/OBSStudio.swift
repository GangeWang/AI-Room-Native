import Foundation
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
    public var captions: Bool
    /// Host cut-ins and audience comments as a block on screen.
    public var notes: Bool

    public init(enabled: Bool = false, port: Int = 4455, password: String = "", output: Output = .none,
                captions: Bool = true, notes: Bool = true) {
        self.enabled = enabled
        self.port = min(65_535, max(1_024, port))
        self.password = String(password.prefix(256))
        self.output = output
        self.captions = captions
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey { case enabled, port, password, output, captions, notes }
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        self.init(enabled: try box.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
                  port: try box.decodeIfPresent(Int.self, forKey: .port) ?? 4455,
                  password: try box.decodeIfPresent(String.self, forKey: .password) ?? "",
                  output: (try? box.decodeIfPresent(Output.self, forKey: .output)) ?? Output.none,
                  captions: try box.decodeIfPresent(Bool.self, forKey: .captions) ?? true,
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
    public static let captionInput = "AI Room 字幕"
    public static let topicInput = "AI Room 主題"
    public static let chatInput = "AI Room 聊天室"
    /// Inputs earlier builds made; the scene builder removes them (they are AI Room's own).
    public static let retiredInputs = ["AI Room 背景", "AI Room 留言"]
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
        var d: [String: JSONValue] = ["rpcVersion": .number(Double(rpcVersion)), "eventSubscriptions": .number(0)]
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

    /// The text shown as the caption: who is speaking and the line, on at most a few lines.
    public static func caption(speaker: String, line: String, limit: Int = 140) -> String {
        let flat = line.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = flat.count > limit ? String(flat.prefix(limit - 1)) + "…" : flat
        return clipped.isEmpty ? "" : "\(speaker)：\(clipped)"
    }

    /// Where each of AI Room's items goes on a canvas. The left 65.5 % is the stage (hosts
    /// side by side, the topic top left, the caption at their feet); the right holds the chat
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
    public static func captionPlacement(width: Double, height: Double) -> Placement {
        Placement(x: width * stageFraction / 2, y: height * 0.975, alignment: 8, boundsWidth: nil, boundsHeight: nil)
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
    public static func chat(_ lines: [String], keep: Int = 8) -> String {
        lines.suffix(keep).joined(separator: "\n\n")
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

    /// FreeType text settings, wrapped at `wrapWidth`. Text on the open stage gets an outline and
    /// shadow so it reads on any background; text inside the dark panel does not need them.
    public static func textSettings(_ text: String, size: Int, wrapWidth: Double, outlined: Bool = true,
                                    color: UInt32 = 0xFFFFFFFF) -> [String: JSONValue] {
        ["text": .string(text),
         "font": .object(["face": .string(textFace), "style": .string("Medium"), "size": .number(Double(size)),
                          "flags": .number(0)]),
         "outline": .bool(outlined), "drop_shadow": .bool(outlined),
         "word_wrap": .bool(true), "custom_width": .number(wrapWidth.rounded()),
         "color1": .number(Double(color)), "color2": .number(Double(color))]
    }
}

// MARK: Client

public actor OBSClient {
    public typealias TransportFactory = @Sendable (Int) -> any VTSTransport

    private let makeTransport: TransportFactory
    private var transport: (any VTSTransport)?
    private var receiver: Task<Void, Never>?
    private var pending: [String: CheckedContinuation<JSONValue, Error>] = [:]
    private var hello: CheckedContinuation<JSONValue, Error>?
    private var identified: CheckedContinuation<Void, Error>?
    /// Hello / Identified can arrive before anyone waits for them.
    private var earlyHello: JSONValue?
    private var earlyIdentified = false
    /// Bumped on every connect, so a late timeout from an earlier attempt is ignored.
    private var generation = 0
    private var onLost: (@Sendable () -> Void)?
    public private(set) var connected = false

    public init(makeTransport: @escaping TransportFactory) { self.makeTransport = makeTransport }

    #if canImport(Darwin)
    public init() {
        self.init(makeTransport: { WebSocketVTSTransport(url: URL(string: "ws://127.0.0.1:\(min(65_535, max(1_024, $0)))")!) })
    }
    #endif

    public func setOnConnectionLost(_ handler: (@Sendable () -> Void)?) { onLost = handler }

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
                    await self?.deliver(text)
                } catch {
                    await self?.connectionLost(link)
                    return
                }
            }
        }
        let greeting = try await awaitHello(timeout: timeout)
        try await link.send(try OBSProtocol.identify(password: password, hello: greeting))
        do {
            try await awaitIdentified(timeout: timeout)
        } catch {
            disconnect()
            throw OBSError.authenticationFailed
        }
        connected = true
        let version = try? await request("GetVersion")
        return version?["obsVersion"]?.string ?? ""
    }

    public func disconnect() {
        receiver?.cancel(); receiver = nil
        transport?.close(); transport = nil
        connected = false
        earlyHello = nil; earlyIdentified = false
        hello?.resume(throwing: OBSError.disconnected); hello = nil
        identified?.resume(throwing: OBSError.disconnected); identified = nil
        let waiting = pending; pending = [:]
        for (_, waiter) in waiting { waiter.resume(throwing: OBSError.disconnected) }
    }

    @discardableResult
    public func request(_ type: String, _ data: [String: JSONValue] = [:], timeout: TimeInterval = 10) async throws -> JSONValue {
        guard let transport else { throw OBSError.disconnected }
        let id = UUID().uuidString
        let text = try OBSProtocol.request(type, id: id, data: data)
        // A waiter is always resumed: by the reply, by the timeout below, or by disconnect().
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            await self?.expire(id, type)
        }
        return try await withCheckedThrowingContinuation { continuation in
            Task { await self.register(id, continuation, send: text, over: transport) }
        }
    }

    private func expire(_ id: String, _ type: String) {
        pending.removeValue(forKey: id)?.resume(throwing: OBSError.timedOut(type))
    }

    private func register(_ id: String, _ waiter: CheckedContinuation<JSONValue, Error>, send text: String,
                          over link: any VTSTransport) async {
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

    private func deliver(_ text: String) {
        guard let data = text.data(using: .utf8), let message = try? JSONDecoder().decode(JSONValue.self, from: data),
              let op = message["op"]?.number, let d = message["d"] else { return }
        switch Int(op) {
        case 0:
            if let waiter = hello { hello = nil; waiter.resume(returning: d) } else { earlyHello = d }
        case 2:
            if let waiter = identified { identified = nil; waiter.resume() } else { earlyIdentified = true }
        case 7:
            guard let id = d["requestId"]?.string, let waiter = pending.removeValue(forKey: id) else { return }
            let status = d["requestStatus"]
            if status?["result"]?.bool == true {
                waiter.resume(returning: d["responseData"] ?? .object([:]))
            } else {
                waiter.resume(throwing: OBSError.requestFailed(d["requestType"]?.string ?? "?",
                                                               status?["comment"]?.string ?? "code \(Int(status?["code"]?.number ?? 0))"))
            }
        default: break
        }
    }

    private func connectionLost(_ link: any VTSTransport) {
        guard transport === link else { return }
        let wasConnected = connected
        disconnect()
        if wasConnected { onLost?() }
    }
}
