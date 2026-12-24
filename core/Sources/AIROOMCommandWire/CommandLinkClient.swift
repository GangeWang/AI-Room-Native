import Foundation
import AIROOMTransport

package protocol CommandLinkConnection: AnyObject, Sendable {
    func send(_ line: Data) -> Bool
    func readCommandLines(_ handle: (Data) -> Void)
    func close()
}

extension LineSocket: CommandLinkConnection {
    package func readCommandLines(_ handle: (Data) -> Void) { readLines(handle) }
}

/// `airoom-command`'s link to AI Room. It connects and introduces itself on
/// demand, so when AI Room drops a link (a reply it could not deliver in time),
/// the next call opens a new one instead of failing for the rest of the session.
/// Calls still waiting on a dropped link are handed to `onLost`.
public final class CommandLinkClient: @unchecked Sendable {
    private let path: String
    private let hello: CommandLinkMessage
    private let open: @Sendable (String) -> (any CommandLinkConnection)?
    private let lock = NSLock()
    private var socket: (any CommandLinkConnection)?
    /// Call IDs sent on each open link and not answered yet.
    private var outstanding: [ObjectIdentifier: Set<String>] = [:]
    private var closed = false

    /// A reply from AI Room.
    public var onReply: (@Sendable (CommandLinkMessage) -> Void)?
    /// Call IDs whose link closed before AI Room answered them.
    public var onLost: (@Sendable ([String]) -> Void)?

    public convenience init(path: String, secret: String, server: CommandTools.Server) {
        self.init(path: path, secret: secret, server: server, open: { LineSocket.connect(to: $0) })
    }

    package init(path: String, secret: String, server: CommandTools.Server,
         open: @escaping @Sendable (String) -> (any CommandLinkConnection)?) {
        self.path = path
        self.open = open
        hello = CommandLinkMessage(kind: .hello, secret: secret, server: server.rawValue)
    }

    /// Opens the link now if it is not open; false when AI Room cannot be reached.
    @discardableResult
    public func connect() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return openLocked() != nil
    }

    /// Sends once on the current link, opening it first when necessary.
    /// A failed attempt is never replayed. A later call can open a new link.
    public func send(_ message: CommandLinkMessage) -> Bool {
        lock.lock()
        guard let socket = openLocked() else { lock.unlock(); return false }
        let key = ObjectIdentifier(socket)
        let callID = message.kind == .call ? message.id : nil
        if let callID { outstanding[key, default: []].insert(callID) }
        lock.unlock()

        if socket.send(message.encoded()) { return true }

        lock.lock()
        if let callID { outstanding[key]?.remove(callID) }
        if self.socket === socket { self.socket = nil }
        lock.unlock()
        socket.close()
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
    private func openLocked() -> (any CommandLinkConnection)? {
        if let socket { return socket }
        guard !closed, let fresh = open(path) else { return nil }
        guard fresh.send(hello.encoded()) else { fresh.close(); return nil }
        socket = fresh
        outstanding[ObjectIdentifier(fresh)] = []
        let thread = Thread { [weak self] in
            fresh.readCommandLines { line in
                guard let message = CommandLinkMessage.parse(line) else { return }
                self?.received(message, on: fresh)
            }
            self?.ended(fresh)
        }
        thread.name = "AIROOM command link"
        thread.start()
        return fresh
    }

    private func received(_ message: CommandLinkMessage, on link: any CommandLinkConnection) {
        guard message.kind == .reply, let id = message.id else { return }
        let accepted = lock.withLock { outstanding[ObjectIdentifier(link)]?.remove(id) != nil }
        if accepted { onReply?(message) }
    }

    private func ended(_ link: any CommandLinkConnection) {
        lock.lock()
        let lost = outstanding.removeValue(forKey: ObjectIdentifier(link)) ?? []
        if socket === link { socket = nil }
        lock.unlock()
        if !lost.isEmpty { onLost?(lost.sorted()) }
    }
}
