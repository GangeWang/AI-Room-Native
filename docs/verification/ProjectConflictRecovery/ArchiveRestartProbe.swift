import Foundation
import XCTest
import AIROOMFiles
@testable import AIROOMCore
#if os(Windows)
import ucrt
#elseif os(Linux)
import Glibc
#else
import Darwin
#endif

// External-only test. Child 1 and 2 exit while publishing. Child 3 resumes.
final class ArchiveRestartProbe: XCTestCase {
    func testProcessExitAndResume() throws {
        let env = ProcessInfo.processInfo.environment
        let location = try XCTUnwrap(env["ROOM_RESTART_HOME"])
        let step = try XCTUnwrap(env["ROOM_RESTART_STEP"])
        let home = URL(fileURLWithPath: location, isDirectory: true)
        let original = home.appendingPathComponent("original", isDirectory: true)
        let fm = FileManager.default
        if step == "make" {
            try fm.createDirectory(at: original, withIntermediateDirectories: false)
            try Data("A".utf8).write(to: original.appendingPathComponent("note"))
        }
        let flow = ProjectFlow(id: Foundation.UUID(uuidString: "FEBBD79D-11C0-4063-9D90-88F2EEFEFFA7")!, title: "QA", folder: original.path, members: [.codex])
        let task = Foundation.UUID(uuidString: "AA292902-54CA-4EFA-B13E-DAAC7941BC49")!
        let round = Foundation.UUID(uuidString: "ABA11379-9369-47A5-BB98-69E3014236E4")!
        let tasks = try WorkspaceStaging(storage: home.appendingPathComponent("tasks"))
        if step == "make" {
            let draft = try tasks.prepare(id: task, source: original)
            try Data("B".utf8).write(to: draft.appendingPathComponent("note"))
        }
        let backup = TaskConflictBackup(tasks: tasks, root: home)
        let saved = try backup.save(flow, round: round, task: task) {
            if step != "finish" { _exit(83) }
        }
        XCTAssertEqual(step, "finish")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: home.appendingPathComponent("round-recovery").path).count, 1)
        XCTAssertEqual(try Data(contentsOf: saved.appendingPathComponent("before-0")), Data("B".utf8))
        XCTAssertEqual(try Data(contentsOf: saved.appendingPathComponent("after-0")), Data("A".utf8))
        XCTAssertEqual(try Data(contentsOf: original.appendingPathComponent("note")), Data("A".utf8))
        XCTAssertEqual(try Data(contentsOf: tasks.workingDirectory(task).appendingPathComponent("note")), Data("B".utf8))
    }
}
