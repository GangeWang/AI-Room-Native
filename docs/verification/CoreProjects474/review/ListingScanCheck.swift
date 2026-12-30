import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import XCTest

@MainActor
final class ListingScanCheck: XCTestCase {
    func testRepeatedEventsWhileAListingIsUnreadable() async throws {
        let b = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { b.close() }
        let flow = try XCTUnwrap(b.host.state.archive.projectFlows.first)
        let id = try XCTUnwrap(flow.activeRound?.id)
        let space = try ProjectWorkspace(root: XCTUnwrap(b.host.stateRoot), flowID: flow.id)
        let baseline = space.rounds.baselineDirectory(id)
        let work = space.rounds.workingDirectory(id)
        let payload = Data(repeating: 65, count: 100_000)
        let fm = FileManager.default
        for directory in [baseline, work] {
            let originals = try fm.contentsOfDirectory(atPath: directory.path)
            XCTAssertEqual(originals.count, 2)
            let names = originals + (0..<1898).map { "example-\($0).txt" }
            for name in names {
                try payload.write(to: directory.appendingPathComponent(name))
            }
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: directory.path).count, 1900)
        }
        let blocked = work.appendingPathComponent(".env")
        try Data().write(to: blocked)
        let door = ProjectDoor(host: b.host, reports: HostReports())
        let prior = PriorProjectAcceptance(door: door)
        let current = ProjectAcceptance(door: door)
        func run(_ name: String, _ read: (ProjectFlow) -> Bool, _ count: () -> Int) async throws {
            var value = flow
            let start = DispatchTime.now().uptimeNanoseconds
            XCTAssertTrue(read(value))
            let cold = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<10 {
                value.calls += 1
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertTrue(read(value))
            }
            let end = DispatchTime.now().uptimeNanoseconds
            print("LISTING519", name, count(), Int((cold - start) / 1_000_000), Int((end - cold) / 1_000_000))
        }
        try await run("prior", { prior.content($0, blocked: false)?.readError != nil }, { prior.scanCount })
        try await run("current", { current.content($0, blocked: false)?.readError != nil }, { current.scanCount })
        XCTAssertEqual(prior.scanCount, 11)
        XCTAssertEqual(current.scanCount, 1)
        try fm.removeItem(at: blocked)
        current.close()
        XCTAssertEqual(current.content(flow, blocked: false)?.count, 2)
        XCTAssertEqual(current.scanCount, 2)
    }
}
