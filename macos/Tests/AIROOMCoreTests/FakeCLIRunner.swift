import Foundation
import AIROOMCore

// Used by the desk replay cases and the App tests. Compiled into AIROOMNativeTests and
// AIROOMCoreTests; ArchitectureBudgetTests keeps the two copies byte-identical.
final class FakeCLIRunner: CLIRunning {
    struct Request {
        let id: UUID
        let agent: MemberID
        let prompt: String
        let access: ExecutionAccess
        let options: CLIRunOptions
    }

    struct Stub {
        let result: Result<CLIRunResult, Error>
        var waitsForRelease = false
        var partial: String?
    }

    struct UnscriptedRequest: LocalizedError {
        let agent: MemberID
        var errorDescription: String? { "No fixture reply for \(agent.rawValue)." }
    }

    private struct Pending {
        let result: Result<CLIRunResult, Error>
        let continuation: CheckedContinuation<CLIRunResult, Error>
    }

    private let lock = NSLock()
    private let stubs: [MemberID: Stub]
    private var recordedRequests: [Request] = []
    private var cancellationObserver: (@Sendable (UUID) -> Void)?
    private var recordedCancellations: [UUID] = []
    private var declineOnce = false
    private var reservations: Set<UUID> = []
    private var cancelledBeforeStart: Set<UUID> = []
    private var pending: [UUID: Pending] = [:]
    private var defaults: [MemberID: (executor: Executor, model: String, effort: String)] = [:]
    var observer: (@Sendable (MemberID, CallEvent) -> Void)?

    init(_ stubs: [MemberID: Stub]) { self.stubs = stubs }

    var requests: [Request] { lock.withLock { recordedRequests } }
    var cancellations: [UUID] { lock.withLock { recordedCancellations } }

    /// Observe the synchronous cancellation order without holding the runner lock.
    var onCancel: (@Sendable (UUID) -> Void)? {
        get { lock.withLock { cancellationObserver } }
        set { lock.withLock { cancellationObserver = newValue } }
    }

    func setDefaults(_ agent: MemberID, executor: Executor?, model: String, effort: String) {
        lock.withLock {
            let program = executor ?? defaults[agent]?.executor ?? agent.builtInExecutor ?? .claude
            defaults[agent] = (program, model, effort)
        }
    }

    func executor(for agent: MemberID) -> Executor {
        lock.withLock { defaults[agent]?.executor ?? agent.builtInExecutor ?? .claude }
    }

    func modelChoice(for agent: MemberID) -> (model: String, effort: String) {
        lock.withLock { (defaults[agent]?.model ?? "", defaults[agent]?.effort ?? "") }
    }

    func reserve(_ id: UUID) { _ = lock.withLock { reservations.insert(id) } }

    func declineNextCancellation() { lock.withLock { declineOnce = true } }

    func cancel(id: UUID) -> Bool {
        onCancel?(id)
        let result: (Bool, Pending?) = lock.withLock {
            recordedCancellations.append(id)
            if declineOnce {
                declineOnce = false
                return (false, nil)
            }
            guard reservations.contains(id) else { return (false, nil) }
            if let call = pending.removeValue(forKey: id) {
                reservations.remove(id)
                return (true, call)
            }
            cancelledBeforeStart.insert(id)
            return (true, nil)
        }
        result.1?.continuation.resume(throwing: CancellationError())
        return result.0
    }

    func release(_ id: UUID) {
        let call = lock.withLock {
            if pending[id] != nil { reservations.remove(id) }
            return pending.removeValue(forKey: id)
        }
        if let call { call.continuation.resume(with: call.result) }
    }

    func runDetailed(id: UUID, agent: MemberID, prompt: String, settings: NativeSettings,
                     fallbackWorkspace: URL, access: ExecutionAccess, options: CLIRunOptions,
                     onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult {
        let stub = stubs[agent] ?? Stub(result: .failure(UnscriptedRequest(agent: agent)))
        return try await withCheckedThrowingContinuation { continuation in
            let immediate: Result<CLIRunResult, Error>? = lock.withLock {
                recordedRequests.append(Request(id: id, agent: agent, prompt: prompt, access: access, options: options))
                if cancelledBeforeStart.remove(id) != nil {
                    reservations.remove(id)
                    return .failure(CancellationError())
                }
                if stub.waitsForRelease {
                    reservations.insert(id)
                    pending[id] = Pending(result: stub.result, continuation: continuation)
                    return nil
                }
                reservations.remove(id)
                return stub.result
            }
            if let partial = stub.partial { onUpdate(partial) }
            if let immediate { continuation.resume(with: immediate) }
        }
    }

    func claudeModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { [] }
    func codexModels(settings: NativeSettings) async throws -> [ModelChoice] { [] }
    func antigravityModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { [] }
}
