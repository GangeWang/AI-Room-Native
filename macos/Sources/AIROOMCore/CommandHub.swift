import Foundation

/// AI Room's end of the command tools' local socket. Each commander or worker
/// is registered with its own random secret; a connection becomes that caller
/// only by presenting it, and may then call only its own tool set. The work
/// itself is the handler's (the command room store).
public final class CommandHub: @unchecked Sendable {
    public typealias Handler = @Sendable (CommandCaller, CommandToolCall) async -> CommandToolReply

    public static let secretVariable = "AIROOM_COMMAND_SECRET"

    public var path: String { listener.path }
    private let listener: LineSocketListener
    private let handler: Handler
    private let lock = NSLock()
    private var callers: [String: (caller: CommandCaller, english: Bool)] = [:]
    private var links: [ObjectIdentifier: (socket: LineSocket, caller: CommandCaller?)] = [:]
    private var stopped = false

    /// Listens in `folder` (the per-user temporary folder by default).
    public init(folder: URL = FileManager.default.temporaryDirectory, handler: @escaping Handler) throws {
        let path = folder.appendingPathComponent("airoom-command-\(UUID().uuidString.prefix(8)).sock").path
        listener = try LineSocketListener(path: path)
        self.handler = handler
        listener.acceptLoop { [weak self] socket in self?.serve(socket) }
    }

    /// A new secret for `caller`, to hand to its `airoom-command` through
    /// `secretVariable`. Registering a caller again replaces its secret.
    public func register(_ caller: CommandCaller, english: Bool = false) -> String {
        let secret = UUID().uuidString + UUID().uuidString
        lock.lock()
        callers = callers.filter { $0.value.caller != caller }
        callers[secret] = (caller, english)
        lock.unlock()
        return secret
    }

    /// Forgets `caller` and drops its connections; later calls are refused.
    public func revoke(_ caller: CommandCaller) {
        lock.lock()
        callers = callers.filter { $0.value.caller != caller }
        let dropped = links.values.filter { $0.caller == caller }.map(\.socket)
        lock.unlock()
        dropped.forEach { $0.close() }
    }

    public var connectedCallers: Set<CommandCaller> {
        lock.lock(); defer { lock.unlock() }
        return Set(links.values.compactMap(\.caller))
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
        let introduced = links[key]?.caller
        if introduced == nil {
            // The first message must be a hello with a known secret, for the tool set that secret allows.
            let known = message.kind == .hello ? message.secret.flatMap { callers[$0] } : nil
            guard let known, message.server == known.caller.server.rawValue else {
                lock.unlock()
                socket.close()
                return
            }
            links[key]?.caller = known.caller
            lock.unlock()
            return
        }
        // A caller revoked since it connected gets nothing more.
        let current = callers.values.first { $0.caller == introduced }
        lock.unlock()
        guard let caller = introduced, let english = current?.english else { socket.close(); return }
        guard message.kind == .call, let id = message.id else { return }
        let call = CommandTools.call(caller.server, name: message.tool ?? "", arguments: message.argumentObject)
        let handler = self.handler
        Task {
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
}
