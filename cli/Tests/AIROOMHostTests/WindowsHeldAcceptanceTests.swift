#if os(Windows)
@testable import AIROOMCore
@testable import AIROOMHostKit
import Foundation
import WinSDK
import XCTest

/// A file viewer can hold a private file open across the owner's click (#466).
/// Use the commands a real client sends, including the same approval twice.
@MainActor
final class WindowsHeldAcceptanceTests: SampleTestCase {
    private func holding(_ file: URL, while body: () async throws -> Void) async throws {
        let name = file.path.replacingOccurrences(of: "/", with: "\\")
        let handle = name.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else { return XCTFail("Open failed \(GetLastError())") }
        defer { CloseHandle(handle) }
        // Confirm the fixture denies deletion without ever deleting anything.
        let probe = name.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(DELETE), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                        nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        let error = GetLastError()
        if let probe, probe != INVALID_HANDLE_VALUE {
            CloseHandle(probe)
            return XCTFail("The file could still be opened for deletion")
        }
        XCTAssertEqual(error, DWORD(ERROR_SHARING_VIOLATION))
        try await body()
    }

    func testHeldWorkingCopyCannotLeaveACompletedWriteAwaitingAcceptance() async throws {
        try await verifyAcceptance(working: true)
    }

    func testHeldBaselineCannotLeaveACompletedWriteAwaitingAcceptance() async throws {
        try await verifyAcceptance(working: false)
    }

    private func verifyAcceptance(working: Bool) async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        let rounds = try ProjectWorkspace(root: XCTUnwrap(bench.host.stateRoot), flowID: ProjectStates.siteID).rounds
        let round = ProjectStates.plan().rounds[0].id
        let directory = working ? rounds.workingDirectory(round) : rounds.baselineDirectory(round)
        let files = try await bench.project("changes")
        let index = bench.site.appendingPathComponent("index.html")
        try await holding(directory.appendingPathComponent("index.html")) {
            try await bench.project("accept", ["files": files])
            XCTAssertEqual(bench.host.archive.projectFlows[0].plan?.rounds[0].status, .accepted)
            XCTAssertEqual(try Data(contentsOf: index), Data("<h1>暖色</h1>".utf8))
            XCTAssertEqual(try Data(contentsOf: bench.site.appendingPathComponent("menu.json")), Data("[]".utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("old.css").path))
            try Data("owner edit".utf8).write(to: index)
            try await bench.refused("accept", ["files": files], code: "otherStep")
        }
        XCTAssertTrue(bench.runner.calls.isEmpty)
        let saved = try HostBench.store(bench.data).load()
        XCTAssertEqual(saved.projectFlows[0].plan?.rounds[0].status, .accepted)
        XCTAssertEqual(saved.projectFlows[0].currentRound, 1)
        // Check the disk before quitting so a late flush can't hide a failed acceptance save.
        let result = try await bench.call("quit", ["force": false])
        XCTAssertNil(try XCTUnwrap(result as? [String: Any])["reason"])
        // Reopen the actual saved tree. No manual resume or second write is needed.
        let reopened = try HostBench.workstation(bench.data)
        try await wait { reopened.isLoaded }
        let flow = try XCTUnwrap(reopened.archive.projectFlows.first { $0.id == ProjectStates.siteID })
        XCTAssertEqual(flow.step, .executing)
        XCTAssertEqual(flow.plan?.rounds[0].status, .accepted)
        XCTAssertEqual(flow.currentRound, 1)
        XCTAssertEqual(try Data(contentsOf: index), Data("owner edit".utf8))
    }

    func testHeldOriginalRefusesTheWriteAndCanBeRetriedAfterRelease() async throws {
        let bench = try await ProjectAcceptanceTests.waitingForTheOwner()
        defer { bench.close() }
        let index = bench.site.appendingPathComponent("index.html")
        let files = try await bench.project("changes")
        try await holding(index) {
            try await bench.refused("accept", ["files": files], code: "failed")
            XCTAssertEqual(bench.host.archive.projectFlows[0].plan?.rounds[0].status, .awaitingAcceptance)
            XCTAssertEqual(try Data(contentsOf: index), Data("<h1>舊</h1>".utf8))
            XCTAssertEqual(try Data(contentsOf: bench.site.appendingPathComponent("old.css")), Data("body {}".utf8))
            XCTAssertFalse(FileManager.default.fileExists(atPath: bench.site.appendingPathComponent("menu.json").path))
        }
        try await bench.project("accept", ["files": files])
        XCTAssertEqual(bench.host.archive.projectFlows[0].plan?.rounds[0].status, .accepted)
        XCTAssertEqual(try Data(contentsOf: index), Data("<h1>暖色</h1>".utf8))
    }
}
#endif
