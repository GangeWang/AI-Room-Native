import Foundation

/// What command rooms start or touch outside the core. Each part has the production default;
/// tests put stand-ins here, so that no CLI starts and nothing reaches the computer's own Trash.
public struct CommandRoomOutside {
    public typealias MakeCommander = (Executor, URL, AgentSessionPlan, String, String, NativeSettings) throws -> any CommanderSession

    /// Where the tool link listens.
    public var socketFolder: URL = CommandRoomHub.defaultSocketFolder
    /// `airoom-command`, or nil when it is missing.
    public var toolExecutable: () -> URL? = CommandRoomHub.bundledTool
    public var makeCommander: MakeCommander = CommandRoomServices.agentSession
    public var delivery = CommandRoomDelivery()
    /// Puts a retired WIP area aside; nil means the Trash.
    public var moveAside: (@Sendable (URL) throws -> Void)?

    public init() {}
}
