import AIROOMIdentity
import Foundation

/// The models each CLI offers right now. New models appear without an app update:
/// each CLI is asked again on launch and whenever the owner picks "Refresh model list".
@MainActor
public final class ModelCatalogLoader {
    private let runner: any ModelCatalogQuerying

    /// Called before `catalogs` or `loading` changes.
    public var onChange: (() -> Void)?
    /// The last list each CLI returned; a failed or empty answer keeps the previous one.
    public private(set) var catalogs: [Executor: [ModelChoice]] = [:] { willSet { onChange?() } }
    /// CLIs being asked right now.
    public private(set) var loading: Set<Executor> = [] { willSet { onChange?() } }

    public init(runner: any ModelCatalogQuerying) {
        self.runner = runner
    }

    /// The CLI's live catalog; Claude falls back to its family aliases if the query failed.
    public func choices(for executor: Executor) -> [ModelChoice] {
        let live = catalogs[executor] ?? []
        if executor == .deepseek { return DeepSeekHarness.models }
        if executor == .zcode { return ZCode.modelChoices() }
        return live.isEmpty && executor == .claude ? ModelCatalog.claude : live
    }

    /// Asks each CLI again, skipping those already being asked.
    public func refresh(_ agents: [Executor] = Executor.allCases, settings: NativeSettings) {
        // DeepSeek's two models are fixed by DeepSeek Harness's official route.
        for agent in agents where !loading.contains(agent) {
            let query: @MainActor () async throws -> [ModelChoice]
            switch agent {
            case .claude: query = { [runner] in try await runner.claudeModels(settings: settings) }
            case .codex: query = { [runner] in try await runner.codexModels(settings: settings) }
            case .antigravity: query = { [runner] in try await runner.antigravityModels(settings: settings) }
            case .deepseek, .zcode, .unavailable: continue
            }
            loading.insert(agent)
            Task {
                do {
                    let models = try await query()
                    if !models.isEmpty { catalogs[agent] = models }
                } catch {
                    // Keep the previous list; the picker still offers the CLI default.
                }
                loading.remove(agent)
            }
        }
    }
}
