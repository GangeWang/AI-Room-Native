import Foundation
import AIROOMTransport

public typealias CommandRoomToolHandler = @Sendable (CommandCaller, CommandToolCall) async -> CommandToolReply

/// The part of a room's tool link used to issue and revoke caller registrations.
public protocol CommandRoomToolLink: AnyObject {
    var path: String { get }
    func register(_ caller: CommandCaller, english: Bool) -> String
    func revoke(_ caller: CommandCaller)
    func stop()
}

/// AI Room's end of the command tools' local socket. Each commander or worker
/// is registered with its own random secret; a connection becomes that caller
/// only by presenting it, and may then call only its own tool set. The work
/// itself is the handler's (the command room store).
public final class CommandHub: CommandRoomToolLink, @unchecked Sendable {
    public typealias Handler = CommandRoomToolHandler

    public static let secretVariable = CommandLinkMessage.secretVariable

    public var path: String { listener.path }
    private let listener: any LineSocketListening
    private let handler: Handler
    private let lock = NSLock()
    private var callers: [String: (caller: CommandCaller, english: Bool)] = [:]
    private var links: [ObjectIdentifier: (socket: LineSocket, secret: String?)] = [:]
    private var stopped = false

    /// Listens in `folder` (the per-user temporary folder by default).
    public init(folder: URL = FileManager.default.temporaryDirectory,
                makeListener: (String) throws -> any LineSocketListening = LocalListener.open,
                handler: @escaping Handler) throws {
        let path = folder.appendingPathComponent("airoom-command-\(UUID().uuidString.prefix(8)).sock").path
        listener = try makeListener(path)
        self.handler = handler
        listener.acceptLoop { [weak self] socket in self?.serve(socket) }
    }

    /// Opens a command room's live tool link in the configured socket folder.
    public static func openForRoom(in folder: URL, handler: @escaping Handler) throws -> any CommandRoomToolLink {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return try CommandHub(folder: folder, handler: handler)
    }

    deinit { stop() }

    /// A new secret for `caller`, to hand to its `airoom-command` through
    /// `secretVariable`. Registering a caller again replaces its secret.
    public func register(_ caller: CommandCaller, english: Bool = false) -> String {
        let secret = UUID().uuidString + UUID().uuidString
        lock.lock()
        let dropped = removeRegistration(for: caller)
        if !stopped { callers[secret] = (caller, english) }
        lock.unlock()
        dropped.forEach { $0.close() }
        return secret
    }

    /// Forgets `caller` and drops its connections; later calls are refused.
    public func revoke(_ caller: CommandCaller) {
        lock.lock()
        let dropped = removeRegistration(for: caller)
        lock.unlock()
        dropped.forEach { $0.close() }
    }

    /// Called with the hub lock held. Detach these links before closing them.
    private func removeRegistration(for caller: CommandCaller) -> [LineSocket] {
        guard let secret = callers.first(where: { $0.value.caller == caller })?.key else { return [] }
        callers.removeValue(forKey: secret)
        let dropped = links.filter { $0.value.secret == secret }
        for key in dropped.keys { links.removeValue(forKey: key) }
        return dropped.values.map(\.socket)
    }

    public var connectedCallers: Set<CommandCaller> {
        lock.lock(); defer { lock.unlock() }
        return Set(links.values.compactMap { link in link.secret.flatMap { callers[$0]?.caller } })
    }

    public func stop() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        stopped = true
        callers = [:]
        let all = links.values.map(\.socket)
        links = [:]
        lock.unlock()
        listener.close()
        all.forEach { $0.close() }
    }

    // MARK: Connections

    private func serve(_ socket: LineSocket) {
        let key = ObjectIdentifier(socket)
        lock.lock()
        if stopped { lock.unlock(); socket.close(); return }
        links[key] = (socket, nil)
        lock.unlock()
        let thread = Thread { [weak self] in
            socket.readLines { line in self?.received(line, on: socket) }
            self?.dropped(key)
        }
        thread.name = "AIROOM command link"
        thread.start()
    }

    private func dropped(_ key: ObjectIdentifier) {
        lock.lock(); links[key] = nil; lock.unlock()
    }

    private func received(_ line: Data, on socket: LineSocket) {
        guard let message = CommandLinkMessage.parse(line) else { return }
        let key = ObjectIdentifier(socket)
        lock.lock()
        guard let link = links[key] else { lock.unlock(); return }
        guard let secret = link.secret else {
            // The tool set and caller come from this exact registration.
            guard message.kind == .hello, let secret = message.secret, let registration = callers[secret],
                  message.server == registration.caller.server.rawValue else {
                lock.unlock()
                socket.close()
                return
            }
            links[key]?.secret = secret
            lock.unlock()
            return
        }
        let registration = callers[secret]
        lock.unlock()
        guard let registration else { socket.close(); return }
        guard message.kind == .call, let id = message.id else { return }
        let (caller, english) = registration
        let call = CommandTools.call(caller.server, name: message.tool ?? "", arguments: message.argumentObject)
        let handler = self.handler
        Task { [weak self] in
            guard self?.isRegistered(secret, on: key) == true else { return }
            let reply: CommandToolReply
            switch call {
            case .success(let call): reply = await handler(caller, call)
            case .failure(.unknownTool(let tool)):
                reply = CommandToolReply(english ? "No such tool: \(tool)" : "沒有這個工具：\(tool)", isError: true)
            case .failure(.badArguments(let why)):
                reply = CommandToolReply(english ? "Bad arguments: \(why)" : "參數不對：\(why)", isError: true)
            }
            socket.send(CommandLinkMessage(kind: .reply, id: id, text: reply.text, isError: reply.isError).encoded())
        }
    }

    private func isRegistered(_ secret: String, on key: ObjectIdentifier) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return links[key]?.secret == secret && callers[secret] != nil
    }
}
