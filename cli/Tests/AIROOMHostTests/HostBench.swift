import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest
#if os(macOS)
import Darwin
#endif

/// The client's end: every line the host wrote, as plain JSON.
final class HostClientDouble: @unchecked Sendable {
    private let lock = NSCondition()
    private var received: [[String: Any]] = []
    private var isReading = true, isGone = false

    // A command can take several Git calls. Signal its own reply from the output
    // thread instead of rescanning every view on the main actor every 2 ms.
    private var pending: [Int: AsyncStream<ContinuousClock.Instant>.Continuation] = [:]

    func observeReply(_ id: Int) -> AsyncStream<ContinuousClock.Instant> {
        let pair = AsyncStream<ContinuousClock.Instant>.makeStream(bufferingPolicy: .bufferingOldest(1))
        lock.withLock { pending[id] = pair.continuation }
        return pair.stream
    }

    func finishObservingReply(_ id: Int) {
        let observer = lock.withLock { pending.removeValue(forKey: id) }
        observer?.finish()
    }

    func take(_ data: Data) throws {
        try lock.withLock {
            while !isReading && !isGone { lock.wait() }
            if isGone { throw CocoaError(.fileWriteUnknown) }
            let line = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            received.append(line)
            if let id = line["id"] as? Int, let observer = pending.removeValue(forKey: id) {
                observer.yield(.now)
                observer.finish()
            }
        }
    }
    var lines: [[String: Any]] { lock.withLock { received } }
    func forget() { lock.withLock { received = [] } }
    func read(_ reads: Bool) { lock.withLock { isReading = reads; lock.broadcast() } }
    func leave() { lock.withLock { isGone = true; lock.broadcast() } }
    func views(_ name: String) -> [[String: Any]] { lines.filter { $0["view"] as? String == name } }

    /// A late update from before a close/reopen is not a complete page. Some
    /// samples also need the verification updates that followed the reset.
    func sampleFrames(_ name: String, key: String) -> [[String: Any]] {
        let rows = views(name).filter { $0["key"] as? String == key }
        guard let start = rows.lastIndex(where: { $0["reset"] as? Bool == true }) else { return [] }
        return Array(rows[start...])
    }

    func samplePages(_ routes: [(String, String)]) -> [[String: Any]]? {
        let pages = routes.compactMap { sampleFrames($0.0, key: $0.1).first }
        return pages.count == routes.count ? pages : nil
    }

    func answer(_ id: Int) -> [String: Any]? { lines.first { $0["id"] as? Int == id } }
}

final class IdleRunner: CLIRunning {
    var observer: (@Sendable (MemberID, CallEvent) -> Void)?
    func setDefaults(_ agent: MemberID, executorName: String, model: String, effort: String) {}
    func executor(for agent: MemberID) -> Executor { .claude }
    func modelChoice(for agent: MemberID) -> (model: String, effort: String) { ("", "") }
    func reserve(_ id: UUID) {}
    func cancel(id: UUID) -> Bool { false }
    func runDetailed(id: UUID, agent: MemberID, prompt: String, settings: NativeSettings, fallbackWorkspace: URL, access: ExecutionAccess,
                     options: CLIRunOptions, onUpdate: @escaping (String) -> Void) async throws -> CLIRunResult { throw CancellationError() }
    func claudeModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { [] }
    func codexModels(settings: NativeSettings) async throws -> [ModelChoice] { [] }
    func antigravityModels(settings: NativeSettings, timeout: TimeInterval) async throws -> [ModelChoice] { [] }
}
@MainActor final class QuietStage: LiveStagePerforming, LiveBroadcasting {
    let showInProgress = false
    func drivesRig(_ agent: MemberID) -> Bool { false }
    func handOver(_ agent: MemberID) {}
    func takeBack(_ agent: MemberID) {}
    func stop() {}
    func perform(_ events: [LiveEvent], stage: LiveStageSettings, language: InterfaceLanguage) async {}
    func resetAvatars() async {}
    func showStarted(_ settings: OBSSettings, topic: String) {}
    func showEnded() {}
    func caption(speaker: String, line: String) async {}
    func note(_ who: String, _ text: String) async {}
}
struct PlainProtector: StateProtector {
    func seal(_ plaintext: Data) throws -> Data { plaintext }
    func open(_ ciphertext: Data) throws -> Data { ciphertext }
}

struct NoQuotas: AccountQuotaReading {
    func query(agent: Executor, settings: NativeSettings, timeout: TimeInterval) async -> AccountQuota { AccountQuota(agent: agent, windows: []) }
}

/// A workstation on made-up data, with nothing installed and nobody signed in.
@MainActor
enum HostBench {
    /// macOS may name the same test file through /var and /private/var.
    /// Keep the comparison exact on Windows.
    static func canonicalTestPath(_ path: String) throws -> String {
        #if os(macOS)
        let resolved = try XCTUnwrap(Darwin.realpath(path, nil))
        defer { Darwin.free(resolved) }
        return String(cString: resolved)
        #else
        return path
        #endif
    }

    static func store(_ root: URL) throws -> LocalStateStore { try LocalStateStore(root: root, protector: PlainProtector(), exportCrypto: nil) }

    static func workstation(_ root: URL, outlets: WorkstationOutlets = WorkstationOutlets(),
                            probe: @escaping OfficialCLIAccountChecks.Probe = { _, _ in .notLoggedIn },
                            quotaReader: (any AccountQuotaReading)? = nil) throws -> WorkstationHost {
        var services = WorkstationServices(stage: { QuietStage() }, broadcast: QuietStage(), home: root, environment: [:])
        services.accountProbe = probe
        // The real one starts the CLIs.
        services.quotaReader = quotaReader ?? NoQuotas()
        return WorkstationHost(store: try store(root), runner: IdleRunner(), services: services, startsBackgroundWork: false, outlets: outlets)
    }
}
