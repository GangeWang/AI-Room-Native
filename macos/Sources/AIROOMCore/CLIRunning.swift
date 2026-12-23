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

/// What the model pickers ask the official CLIs. Asking runs no member and changes no default.
public protocol ModelCatalogQuerying: AnyObject {
    func claudeModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice]
    func codexModels(settings: NativeSettings) async throws -> [ModelChoice]
    func antigravityModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice]
}

public protocol CLIRunning: CLITaskRunning, ModelCatalogQuerying {
    var observer: (@Sendable (MemberID, CallEvent) -> Void)? { get set }

    /// Takes the saved name: an unsupported choice is shown by its name, not just the marker.
    func setDefaults(_ agent: MemberID, executorName: String, model: String, effort: String)
    func executor(for agent: MemberID) -> Executor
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

public extension ModelCatalogQuerying {
    func claudeModels(settings: NativeSettings) async throws -> [ModelChoice] {
        try await claudeModels(settings: settings, timeout: 10)
    }

    func antigravityModels(settings: NativeSettings) async throws -> [ModelChoice] {
        try await antigravityModels(settings: settings, timeout: 15)
    }
}
