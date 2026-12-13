import XCTest
import AIROOMCore
@testable import AIROOMNative

final class DashboardProjectsTests: XCTestCase {
    private func flow(_ title: String) -> ProjectFlow {
        ProjectFlow(title: title, folder: "/new/\(title)", members: [.codex])
    }

    private func older(_ title: String) -> ProjectRecord {
        ProjectRecord(title: title, originalFolder: "/old/\(title)", phase: .accepted)
    }

    func testFlowOnlyIsNotEmptyAndUsesWorkspaceOrder() {
        let flows = (0..<5).map { flow("Project \($0)") }
        let dashboard = DashboardProjects(SavedState(projectFlows: flows))
        XCTAssertEqual(dashboard.count, 5)
        XCTAssertEqual(dashboard.flows, flows.prefix(4))
        XCTAssertTrue(dashboard.legacy.isEmpty)
    }

    func testLegacyOnlyRetainsExistingOrderAndPhases() {
        let projects = (0..<5).map { older("Project \($0)") }
        let dashboard = DashboardProjects(SavedState(projects: projects))
        XCTAssertEqual(dashboard.count, 5)
        XCTAssertTrue(dashboard.flows.isEmpty)
        XCTAssertEqual(dashboard.legacy, projects.prefix(4))
    }

    func testMixedProjectsShareFourPlacesAndCountAllRecordsEvenWithTheSameName() {
        let projects = [older("Shared"), older("B"), older("C")]
        var flows = [flow("Shared"), flow("Other")]
        flows[0].step = .completed
        var state = SavedState(projects: projects, projectFlows: flows)
        let mixed = DashboardProjects(state)
        XCTAssertEqual(mixed.count, 5)
        XCTAssertEqual(mixed.count, BackupSummary(state).projects)
        XCTAssertEqual(Array(mixed.flows), flows)
        XCTAssertEqual(mixed.legacy, projects.prefix(2))

        state.projectFlows += [flow("A"), flow("B")]
        let full = DashboardProjects(state)
        XCTAssertTrue(full.legacy.isEmpty)
        XCTAssertEqual(full.count, 7)
    }

    func testEveryFlowStepHasALocalizedLabelAndOnlyPausedExecutionReadsPaused() throws {
        var project = flow("Project")
        let english: [FlowStep: String] = [.discussion: "Discussion", .leader: "Choose lead", .plan: "Plan",
                                           .executing: "Running", .acceptance: "Awaiting review", .completed: "Completed"]
        for step in FlowStep.allCases {
            let expected = try XCTUnwrap(english[step])
            project.step = step
            project.paused = false
            XCTAssertEqual(DashboardProjects.status(for: project, language: .zhTW), step.title)
            XCTAssertEqual(DashboardProjects.status(for: project, language: .english), expected)
            project.paused = true
            XCTAssertEqual(DashboardProjects.status(for: project, language: .zhTW), step == .executing ? "已暫停" : step.title)
            XCTAssertEqual(DashboardProjects.status(for: project, language: .english), step == .executing ? "Paused" : expected)
        }
    }
}
