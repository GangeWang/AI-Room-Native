import Foundation

/// The execution operations used by consumers that run work without configuring the CLI.
public protocol CLITaskRunning: AnyObject {
    func modelChoice(for agent: MemberID) -> (model: String, effort: String)

    func reserve(_ id: UUID)
    @discardableResult func cancel(id: UUID) -> Bool
    func runDetailed(id: UUID, agent: MemberID, prompt: String, settings: NativeSettings,
                     fallbackWorkspace: URL, access: ExecutionAccess, options: CLIRunOptions,
                     onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult
}

public protocol CLIRunning: CLITaskRunning {
    var observer: (@Sendable (MemberID, CallEvent) -> Void)? { get set }

    func setDefaults(_ agent: MemberID, executor: Executor?, model: String, effort: String)
    /// Hosts that display an unsupported choice need its saved name, not just the marker.
    func setDefaults(_ agent: MemberID, executorName: String, model: String, effort: String)
    func executor(for agent: MemberID) -> Executor
    func claudeModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice]
    func codexModels(settings: NativeSettings) async throws -> [ModelChoice]
    func antigravityModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice]
}

public extension CLITaskRunning {
    /// The text-only form uses the same execution and cancellation path.
    func run(id: UUID = UUID(), agent: MemberID, prompt: String, settings: NativeSettings,
             fallbackWorkspace: URL, access: ExecutionAccess = .readOnly,
             onUpdate: @escaping (String) -> Void) async throws -> String {
        try await runDetailed(id: id, agent: agent, prompt: prompt, settings: settings, fallbackWorkspace: fallbackWorkspace,
                              access: access, options: CLIRunOptions(), onUpdate: onUpdate).text
    }
}

public extension CLIRunning {
    func setDefaults(_ agent: MemberID, executorName: String, model: String, effort: String) {
        setDefaults(agent, executor: Executor(rawValue: executorName) ?? .unavailable, model: model, effort: effort)
    }

    func claudeModels(settings: NativeSettings) async throws -> [ModelChoice] {
        try await claudeModels(settings: settings, timeout: 10)
    }

    func antigravityModels(settings: NativeSettings) async throws -> [ModelChoice] {
        try await antigravityModels(settings: settings, timeout: 15)
    }
}
