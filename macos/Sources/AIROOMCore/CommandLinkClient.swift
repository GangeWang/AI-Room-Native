import Foundation

/// `airoom-command`'s link to AI Room. It connects and introduces itself on
/// demand, so when AI Room drops a link (a reply it could not deliver in time),
/// the next call opens a new one instead of failing for the rest of the session.
/// Calls still waiting on a dropped link are handed to `onLost`.
public final class CommandLinkClient: @unchecked Sendable {
    private let path: String
    private let hello: CommandLinkMessage
    private let lock = NSLock()
    private var socket: LineSocket?
    /// Call IDs sent on each open link and not answered yet.
    private var outstanding: [ObjectIdentifier: Set<String>] = [:]
    private var closed = false

    /// A reply from AI Room.
    public var onReply: (@Sendable (CommandLinkMessage) -> Void)?
    /// Call IDs whose link closed before AI Room answered them.
    public var onLost: (@Sendable ([String]) -> Void)?

    public init(path: String, secret: String, server: CommandTools.Server) {
        self.path = path
        hello = CommandLinkMessage(kind: .hello, secret: secret, server: server.rawValue)
    }

    /// Opens the link now if it is not open; false when AI Room cannot be reached.
    @discardableResult
    public func connect() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return openLocked() != nil
    }

    /// Sends one message, reconnecting first if the link is down. False when
    /// it could not be delivered; the caller answers that call itself.
    public func send(_ message: CommandLinkMessage) -> Bool {
        // A link AI Room just closed may not have been noticed yet: one retry on a fresh link.
        for _ in 0..<2 {
            lock.lock()
            guard let socket = openLocked() else { lock.unlock(); return false }
            let key = ObjectIdentifier(socket)
            let callID = message.kind == .call ? message.id : nil
            if let callID { outstanding[key, default: []].insert(callID) }
            lock.unlock()
            if socket.send(message.encoded()) { return true }
            lock.lock()
            if let callID { outstanding[key]?.remove(callID) }
            // Its reader thread still holds it, so no new link can reuse its identity.
            if self.socket === socket { self.socket = nil }
            lock.unlock()
        }
        return false
    }

    /// Closes the link for good (the agent's CLI went away).
    public func close() {
        lock.lock()
        closed = true
        let current = socket
        socket = nil
        lock.unlock()
        current?.close()
    }

    /// Called with the lock held.
    private func openLocked() -> LineSocket? {
        if let socket { return socket }
        guard !closed, let fresh = LineSocket.connect(to: path) else { return nil }
        guard fresh.send(hello.encoded()) else { fresh.close(); return nil }
        socket = fresh
        outstanding[ObjectIdentifier(fresh)] = []
        let thread = Thread { [weak self] in
            fresh.readLines { line in
                guard let message = CommandLinkMessage.parse(line) else { return }
                self?.received(message, on: fresh)
            }
            self?.ended(fresh)
        }
        thread.name = "AIROOM command link"
        thread.start()
        return fresh
    }

    private func received(_ message: CommandLinkMessage, on link: LineSocket) {
        if message.kind == .reply, let id = message.id {
            lock.lock(); outstanding[ObjectIdentifier(link)]?.remove(id); lock.unlock()
        }
        onReply?(message)
    }

    private func ended(_ link: LineSocket) {
        lock.lock()
        let lost = outstanding.removeValue(forKey: ObjectIdentifier(link)) ?? []
        if socket === link { socket = nil }
        lock.unlock()
        if !lost.isEmpty { onLost?(lost.sorted()) }
    }
}
