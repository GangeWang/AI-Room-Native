import Foundation

/// What a command room worker's run adds to an ordinary `.inPlace` run: its
/// own `worktree` tool server (lock and commit), for executors that can load
/// one, and the paths around its WIP area that it must not read.
public struct CommandWorkerRun: Sendable, Equatable {
    public static let server = CommandTools.Server.worktree.rawValue

    /// Claude Code and Codex load MCP servers; other executors run without, and
    /// AI Room claims and commits for them.
    public static func loadsTools(_ executor: Executor) -> Bool {
        CommandRoomCapabilities(executor: executor).loadsWorkerTools
    }

    /// The `worktree` server, or nil for executors that cannot load one.
    public var tools: MCPServerLaunch?
    /// Absolute paths the worker must not read (the owner's own files next to
    /// the WIP area). Claude Code enforces this; see `shieldedPaths`.
    public var shielded: [String]

    public init(tools: MCPServerLaunch?, shielded: [String]) {
        self.tools = tools
        self.shielded = shielded
    }

    /// The secret for the tool server, which must be in the CLI's own environment.
    public var environment: [String: String] { tools?.environment ?? [:] }

    /// Claude Code: the worker's tool server as its only MCP server.
    static func claudeArguments(_ launch: MCPServerLaunch) -> [String] {
        AgentSessionArguments.claudeOnlyServer(server, launch: launch)
    }

    /// Codex `thread/start` config for the worker's tool server. The secret
    /// travels in the JSON-RPC message on stdin, not in the arguments. The
    /// owner's own Codex MCP servers stay as in any other run.
    public static func codexThreadConfig(_ launch: MCPServerLaunch) -> [String: Any] {
        AgentSessionArguments.codexThreadConfig(server: server, launch: launch, userServers: [], featuresOff: [])
    }

    /// The entries next to a WIP area that a worker must not read: everything
    /// at the top of the owner's repository except the WIP area folder, and
    /// every other room's WIP folder. Each is listed both as written and with
    /// symlinks resolved, so a linked project folder is covered either way.
    /// Entries made later are not covered.
    public static func shieldedPaths(repository: URL, work: URL, files: FileManager = .default) -> [String] {
        let area = work.deletingLastPathComponent()
        func entries(_ folder: URL, except: String) -> [String] {
            let names = ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != except }
            var bases = [folder.path]
            if let real = WorktreePath.resolve(folder.path, hops: 0, files: files), real != folder.path { bases.append(real) }
            return bases.flatMap { base in names.map { (base as NSString).appendingPathComponent($0) } }
        }
        return Array(Set(entries(repository, except: area.lastPathComponent) + entries(area, except: work.lastPathComponent))).sorted()
    }
}
