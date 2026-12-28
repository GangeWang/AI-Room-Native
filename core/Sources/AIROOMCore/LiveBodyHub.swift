import Foundation
import AIROOMTransport

#if os(Windows)
/// A restarted body must still have the member's permission to use that avatar.
/// Keep this capability local to Windows, outside the public floor protocol.
@MainActor
protocol LiveAvatarChecking: AnyObject {
    var allowsAvatar: ((MemberID, LiveBodyConfig) -> Bool)? { get set }
}

extension LiveBodyHub: LiveAvatarChecking {}
#endif

/// AI Room's end of the bodies' local socket. It only hands each body its
/// settings and says who holds the floor; it never speaks or moves for anyone.
/// The socket lives in the per-user temporary folder, and a body must present
/// the show's random secret before it gets anything.
@MainActor
public final class LiveBodyHub: LiveBodyLink {
    public let path: String
    public let secret: String
    #if os(Windows)
    private var configs: [MemberID: LiveBodyConfig]
    private var avatars = Set<ObjectIdentifier>()
    var allowsAvatar: ((MemberID, LiveBodyConfig) -> Bool)?
    #else
    private let configs: [MemberID: LiveBodyConfig]
    #endif
    private let listener: any LineSocketListening
    private var links: [MemberID: LineSocket] = [:]
    private var connections: [ObjectIdentifier: LineSocket] = [:]
    /// Which member each introduced connection speaks for.
    private var members: [ObjectIdentifier: MemberID] = [:]
    public private(set) var floor: MemberID?
    private var closed = false

    public var onSpeech: ((MemberID, String, Bool) -> Void)?
    public var onToken: ((MemberID, String) -> Void)?
    public var onStatus: ((MemberID, String) -> Void)?

    public init(configs: [MemberID: LiveBodyConfig],
                makeListener: (String) throws -> any LineSocketListening = LocalListener.open) throws {
        self.configs = configs
        secret = UUID().uuidString + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.path
        path = (folder as NSString).appendingPathComponent("airoom-body-\(UUID().uuidString.prefix(8)).sock")
        do {
            listener = try makeListener(path)
        } catch LineSocketError.pathTooLong {
            throw NativeCLIError.processFailed(RuntimeNote.bodySocketPathTooLong.text())
        } catch {
            throw NativeCLIError.processFailed(RuntimeNote.bodySocketUnavailable.text())
        }
        let hub = WeakHub(self)
        listener.acceptLoop { socket in
            Task { @MainActor in
                guard let hub = hub.value else { socket.close(); return }
                hub.serve(socket)
            }
        }
    }

    private func serve(_ socket: LineSocket) {
        guard !closed else { socket.close(); return }
        connections[ObjectIdentifier(socket)] = socket
        let hub = WeakHub(self)
        Thread {
            socket.readLines { line in
                guard let message = LiveBodyMessage.parse(line) else { return }
                Task { @MainActor in hub.value?.received(message, from: socket) }
            }
            Task { @MainActor in hub.value?.dropped(socket) }
        }.start()
    }

    public var connected: Set<MemberID> { Set(links.keys) }

    public func setFloor(_ member: MemberID?) {
        floor = member
        for (agent, link) in links { link.send(LiveBodyMessage(kind: .floor, granted: agent == member).encoded()) }
    }

    public func stop() {
        guard !closed else { return }
        closed = true
        floor = nil
        for socket in connections.values { socket.close() }
        connections = [:]
        links = [:]
        members = [:]
        #if os(Windows)
        avatars.removeAll()
        configs.removeAll()
        #endif
        listener.close()
    }

    private func received(_ message: LiveBodyMessage, from socket: LineSocket) {
        let key = ObjectIdentifier(socket)
        guard !closed, connections[key] != nil else { return }
        if message.kind == .hello {
            guard members[key] == nil else { return }
            guard message.secret == secret, let raw = message.member,
                  let config = configs[MemberID(rawValue: raw)] else { socket.close(); return }
            let member = MemberID(rawValue: raw)
            #if os(Windows)
            // Reject an incompatible replacement before disclosing an
            // avatar token, displacing a working helper or granting a turn.
            if config.speechEnabled == false, message.supportsSpeechToggle != true {
                socket.close()
                onStatus?(member, RuntimeNote.bodyMuteUnsupported.text())
                return
            }
            var current = config
            if config.port <= 0 || allowsAvatar?(member, config) == false {
                current.port = 0
                current.token = ""
            } else { avatars.insert(key) }
            #else
            let current = config
            #endif
            links[member]?.close()
            links[member] = socket
            members[key] = member
            socket.send(LiveBodyMessage(kind: .config, config: current).encoded())
            socket.send(LiveBodyMessage(kind: .floor, granted: floor == member).encoded())
            return
        }
        // Everything else must come from an introduced body, about itself.
        guard let member = members[ObjectIdentifier(socket)], links[member] === socket else { return }
        switch message.kind {
        case .speech: onSpeech?(member, message.text ?? "", message.done ?? false)
        case .token:
            guard let token = message.token, !token.isEmpty else { return }
            #if os(Windows)
            guard avatars.contains(key), token.count <= 512, let config = configs[member], config.port > 0,
                  allowsAvatar?(member, config) != false else { return }
            #endif
            onToken?(member, token)
            #if os(Windows)
            // The owner may have refused this renewal or closed the show
            // while saving. Only a confirmed token can replace the old one.
            var renewed = config
            renewed.token = token
            guard !closed, links[member] === socket, allowsAvatar?(member, renewed) != false else { return }
            configs[member] = renewed
            #endif
        case .status: if let text = message.text { onStatus?(member, String(text.prefix(300))) }
        default: break
        }
    }

    private func dropped(_ socket: LineSocket) {
        let key = ObjectIdentifier(socket)
        connections.removeValue(forKey: key)
        #if os(Windows)
        avatars.remove(key)
        #endif
        guard let member = members.removeValue(forKey: key), links[member] === socket else { return }
        links[member] = nil
    }
}

private final class WeakHub: @unchecked Sendable {
    weak var value: LiveBodyHub?
    init(_ value: LiveBodyHub) { self.value = value }
}
