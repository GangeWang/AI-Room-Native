import AIROOMCore
@testable import AIROOMHostKit
import AIROOMIdentity
import Foundation
import XCTest

/// Answers instead of the official programs, so nothing is started.
private final class MadeUpQuotas: AccountQuotaReading, @unchecked Sendable {
    let answer: @Sendable (Executor) async -> AccountQuota
    private let lock = NSLock()
    private var asked: [Executor] = []
    var questions: [Executor] { lock.withLock { asked } }

    init(_ answer: @escaping @Sendable (Executor) async -> AccountQuota) { self.answer = answer }

    func query(agent: Executor, settings: NativeSettings, timeout: TimeInterval) async -> AccountQuota {
        lock.withLock { asked.append(agent) }
        return await answer(agent)
    }
}

final class QuotasPageTests: SampleTestCase {
    private func programs(_ content: [String: Any]) throws -> [[String: Any]] {
        let list = try XCTUnwrap((content["lists"] as? [String: [String: Any]])?["programs"])
        let order = list["order"] as? [String] ?? [], put = list["put"] as? [String: [String: Any]] ?? [:]
        return order.compactMap { put[$0] }
    }

    private static func window(_ id: String, _ label: String, _ used: Double, _ reset: TimeInterval?) -> QuotaWindow {
        let json: [String: Any] = ["id": id, "windowDurationMins": label == "5 小時" ? 300 : 10080, "usedPercent": used,
                                   "resetsAt": reset.map { now.timeIntervalSince1970 + $0 } ?? 0]
        return QuotaProjection.codex(["rateLimits": ["primary": json]])[0]
    }

    func testNothingAskedYet() async throws {
        let content = try await sample("quotas-empty", route: "quotas", quotaReader: MadeUpQuotas { AccountQuota(agent: $0, windows: []) })
        let programs = try programs(content)
        XCTAssertEqual(programs.compactMap { $0["id"] as? String }, Executor.allCases.map(\.rawValue))
        XCTAssertEqual(Set(programs.compactMap { $0["state"] as? String }), ["never"])
        XCTAssertEqual(programs.compactMap { $0["canRefresh"] as? Bool }, [true, true, false, false, false])
        XCTAssertEqual((content["set"] as? [String: Any])?["canRefreshAll"] as? Bool, true)
    }

    func testEveryKindOfAnswer() async throws {
        let five = Self.window("a", "5 小時", 38, 7_200), week = Self.window("b", "每週", 86.5, 200_000)
        let open = Self.window("c", "5 小時", 12, nil)
        let reader = MadeUpQuotas { program in
            switch program {
            case .claude: AccountQuota(agent: program, windows: [five, week])
            case .codex: AccountQuota(agent: program, windows: [open])
            case .deepseek: AccountQuota(agent: program, windows: [])
            case .antigravity: AccountQuota(agent: program, checkedAt: .now.addingTimeInterval(-3_600), windows: [five])
            default: await { try? await Task.sleep(for: .seconds(60)); return AccountQuota(agent: program, windows: []) }()
            }
        }
        // The last one is left hanging only so that the picture has the checking state in it.
        let content = try await sample("quotas-mixed", route: "quotas", quotaReader: reader) { host in
            for program in Executor.allCases { host.quotas.refresh(for: program) }
            try await wait { host.quotas.refreshing == [.zcode] }
        }
        let programs = try programs(content)
        XCTAssertEqual(programs.compactMap { $0["state"] as? String }, ["ready", "ready", "noData", "stale", "never"])
        XCTAssertEqual(programs.compactMap { $0["isRefreshing"] as? Bool }, [false, false, false, false, true])
        XCTAssertEqual((programs[3]["windows"] as? [Any])?.count, 0, "old numbers are not shown")
        XCTAssertEqual((programs[0]["windows"] as? [[String: Any]])?.compactMap { $0["remaining"] as? Double }, [62, 13.5])
        XCTAssertNil((programs[1]["windows"] as? [[String: Any]])?.first?["resetsAt"] as? Double)
    }

    func testRefreshingOneOrAllAndItsRefusals() async throws {
        let reader = MadeUpQuotas { program in
            try? await Task.sleep(for: .milliseconds(150))
            return AccountQuota(agent: program, windows: [])
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("airoom-quotas-\(UUID())", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        try HostBench.store(root).save(Self.empty())
        let host = try HostBench.workstation(root, quotaReader: reader)
        try await wait { host.isLoaded }
        let commands = HostCommands()
        QuotasPage(host: host).add(to: HostViews(output: HostOutput { _ in }), commands)
        func code(_ name: String, _ program: String = "") -> String? {
            guard case .now(let body)? = commands.handler(for: name) else { return "unknownCall" }
            do {
                _ = try body(JSONSerialization.data(withJSONObject: ["id": 1, "call": name, "with": ["program": program]]))
                return nil
            } catch { return (error as? HostError)?.code }
        }
        XCTAssertEqual(code("quotas.refresh", "nothing"), "noSuchProgram")
        XCTAssertEqual(code("quotas.refresh", Executor.zcode.rawValue), "noQuotaReport")
        XCTAssertNil(code("quotas.refresh", Executor.claude.rawValue))
        XCTAssertEqual(code("quotas.refresh", Executor.claude.rawValue), "busy")
        XCTAssertNil(code("quotas.refreshAll"))
        XCTAssertEqual(host.quotas.refreshing, [.claude, .codex])
        XCTAssertEqual(code("quotas.refreshAll"), "busy")
        XCTAssertNil(code("quotas.recheck"))
        try await wait { host.quotas.refreshing.isEmpty }
        XCTAssertEqual(reader.questions.count, 2)
    }
}
