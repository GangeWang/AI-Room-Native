import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

/// There is a single runner but a project's controls only address that project.
@MainActor
final class ProjectControlScopeTests: XCTestCase {
    private var bench: ProjectBench!
    private let site = ProjectStates.siteID.uuidString
    private let other = ProjectStates.menuID.uuidString

    override func tearDown() async throws {
        if let bench, let active = bench.host.projectFlow.runningProjectID {
            bench.host.projectFlow.stop(active)
            try await bench.wait("runner stopped") { !bench.host.activity.flowRunning }
        }
        bench?.close()
    }

    private func startFirst() async throws {
        var state = ProjectStates.running { $0.paused = true }
        state.projectFlows[1].step = .executing
        state.projectFlows[1].plan = ProjectStates.plan()
        state.projectFlows[1].plan?.rounds[0].status = .executing
        bench = try await ProjectBench(state, key: site)
        bench.host.state.archive.projectFlows[0].folder = bench.site.path
        try await bench.project("setParallel", ["count": 1])
        try await bench.project("resume")
        try await bench.wait("running") { bench.runner.calls.count == 1 && bench.value("isRunning") as? Bool == true }
    }

    func testAnotherProjectsPageKeepsTheGlobalBusyFlagWithoutShowingThisJob() async throws {
        try await startFirst()
        XCTAssertEqual(bench.object("runningProject")["id"] as? String, site)
        try await bench.sample("projects-running-here")
        try await bench.open(other)
        XCTAssertEqual(bench.object("project")["id"] as? String, other)
        XCTAssertEqual(bench.value("isRunning") as? Bool, true)
        XCTAssertEqual(bench.object("runningProject")["id"] as? String, site)
        XCTAssertEqual(bench.object("runningProject")["title"] as? String, "茶館官網改版")
        XCTAssertNil(bench.value("activity"))
        try await bench.sample("projects-running-elsewhere")
        try await bench.refused("resume", code: "running")
        try await bench.open(site)
        try await bench.project("pause")
        try await bench.wait("paused here") { bench.object("project")["isPaused"] as? Bool == true }
        try await bench.project("stop")
        try await bench.wait("finished") { bench.value("isRunning") as? Bool == false }
        XCTAssertNil(bench.value("runningProject"))
        XCTAssertNil(bench.value("activity"))
    }

    func testWrongProjectCannotPauseOrStopTheRunner() async throws {
        try await startFirst()
        try await bench.open(other)
        try await bench.refused("pause", code: "notRunning")
        try await bench.refused("stop", code: "notRunning")
        XCTAssertEqual(bench.host.projectFlow.runningProjectID, ProjectStates.siteID)
        XCTAssertFalse(bench.host.archive.projectFlows[0].paused)
        XCTAssertFalse(bench.host.archive.projectFlows[1].paused)
    }

    func testUnscopedLegacyStopIsRejected() async throws {
        try await startFirst()
        do {
            try await bench.call("projects.stop")
            XCTFail("A missing project must never act like Stop All")
        } catch let failure as HostError {
            XCTAssertEqual(failure.code, "badCall")
        }
        XCTAssertEqual(bench.host.projectFlow.runningProjectID, ProjectStates.siteID)
    }
}
