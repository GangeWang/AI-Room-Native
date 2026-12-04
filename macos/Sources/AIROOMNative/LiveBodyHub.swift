import Foundation
import AIROOMCore

/// AI Room's end of the bodies' local socket. It only hands each body its
/// settings and says who holds the floor; it never speaks or moves for anyone.
/// The socket lives in the per-user temporary folder, and a body must present
/// the show's random secret before it gets anything.
@MainActor
final class LiveBodyHub {
    let path: String
    let secret: String
    private let configs: [MemberID: LiveBodyConfig]
    private let listener: LineSocketListener
    private var links: [MemberID: LineSocket] = [:]
    /// Which member each introduced connection speaks for.
    private var members: [ObjectIdentifier: MemberID] = [:]
    private(set) var floor: MemberID?
    private var closed = false

    var onSpeech: ((MemberID, String, Bool) -> Void)?
    var onToken: ((MemberID, String) -> Void)?
    var onStatus: ((MemberID, String) -> Void)?

    init(configs: [MemberID: LiveBodyConfig]) throws {
        self.configs = configs
        secret = UUID().uuidString + UUID().uuidString
        let folder = FileManager.default.temporaryDirectory.path
        path = (folder as NSString).appendingPathComponent("airoom-body-\(UUID().uuidString.prefix(8)).sock")
        do {
            listener = try LineSocketListener(path: path)
        } catch LineSocketError.pathTooLong {
            throw NativeCLIError.processFailed("socket path too long")
        } catch {
            throw NativeCLIError.processFailed("cannot listen on the body socket")
        }
        let hub = WeakHub(self)
        listener.acceptLoop { socket in
            Thread {
                // A body sends short lines; anything huge is not a body.
                socket.readLines(limit: 1_000_000) { line in
                    guard let message = LiveBodyMessage.parse(line) else { return }
                    Task { @MainActor in hub.value?.received(message, from: socket) }
                }
                Task { @MainActor in hub.value?.dropped(socket) }
            }.start()
        }
    }

    var connected: Set<MemberID> { Set(links.keys) }

    func setFloor(_ member: MemberID?) {
        floor = member
        for (agent, link) in links { link.send(LiveBodyMessage(kind: .floor, granted: agent == member).encoded()) }
    }

    func stop() {
        guard !closed else { return }
        closed = true
        setFloor(nil)
        for link in links.values { link.close() }
        links = [:]
        members = [:]
        listener.close()
    }

    private func received(_ message: LiveBodyMessage, from socket: LineSocket) {
        guard !closed else { return }
        if message.kind == .hello {
            guard message.secret == secret, let raw = message.member,
                  let config = configs[MemberID(rawValue: raw)] else { socket.close(); return }
            let member = MemberID(rawValue: raw)
            links[member]?.close()
            links[member] = socket
            members[ObjectIdentifier(socket)] = member
            socket.send(LiveBodyMessage(kind: .config, config: config).encoded())
            socket.send(LiveBodyMessage(kind: .floor, granted: floor == member).encoded())
            return
        }
        // Everything else must come from an introduced body, about itself.
        guard let member = members[ObjectIdentifier(socket)], links[member] === socket else { return }
        switch message.kind {
        case .speech: onSpeech?(member, message.text ?? "", message.done ?? false)
        case .token: if let token = message.token, !token.isEmpty { onToken?(member, token) }
        case .status: if let text = message.text { onStatus?(member, String(text.prefix(300))) }
        default: break
        }
    }

    private func dropped(_ socket: LineSocket) {
        guard let member = members.removeValue(forKey: ObjectIdentifier(socket)), links[member] === socket else { return }
        links[member] = nil
    }
}

private final class WeakHub: @unchecked Sendable {
    weak var value: LiveBodyHub?
    init(_ value: LiveBodyHub) { self.value = value }
}
