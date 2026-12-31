import Foundation
import XCTest
@testable import AIROOMCore

@MainActor final class Overlap526Check: XCTestCase {
    func testAllPartialSubsetsAndLaterTasks() async throws {
        for mode in ["unrelated", "same", "different", "free"] {
            for failedSave in [false, true] {
                for pauses in [1, 3] {
                    for mask in 0..<16 {
                        try runCase(mode, failedSave, pauses, mask)
                    }
                    print("GRID526 mode=\(mode) failedSave=\(failedSave) pauses=\(pauses) masks=16")
                }
            }
        }
    }

    private func runCase(_ mode: String, _ failedSave: Bool, _ pauses: Int, _ mask: Int) throws {
        let fm = FileManager.default, id = UUID()
        let dir = fm.temporaryDirectory.appendingPathComponent("qa526-\(id)", isDirectory: true)
        defer { try? fm.removeItem(at: dir) }
        let owner = dir.appendingPathComponent("owner")
        try fm.createDirectory(at: owner, withIntermediateDirectories: true)
        func put(_ contents: String?, _ name: String, _ folder: URL) throws {
            let file = folder.appendingPathComponent(name)
            if let contents { try Data(contents.utf8).write(to: file) }
            else if fm.fileExists(atPath: file.path) { try fm.removeItem(at: file) }
        }
        func contents(_ folder: URL) throws -> [String: String] {
            try Dictionary(uniqueKeysWithValues: fm.contentsOfDirectory(atPath: folder.path).map {
                ($0, try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8))
            })
        }
        let initial = ["b": "before", "c": "del"]
        for (key,value) in initial { try put(value, key, owner) }
        let workspace = ProjectWorkspace(rounds: try WorkspaceStaging(storage: dir.appendingPathComponent("r"), maximumBytes: 32),
                                         tasks: try WorkspaceStaging(storage: dir.appendingPathComponent("t"), maximumBytes: 32))
        var round = FlowRound(key: "r", title: "Fixture", goal: "Check")
        round.status = .executing
        var task = FlowTask(id: id, key: "A", roundKey: round.key, title: "First", member: .codex, goal: "First")
        task.status = .running
        var plan = FlowPlan(objective: "QA", scope: "", deliverables: [], acceptance: [], rounds: [round], tasks: [task])
        let combined = try workspace.roundFolder(round.id, original: owner.path)
        let work = try workspace.taskFolder(id, round: round.id)
        try put("0123456789", "prior", combined)
        let proposed = ["a": "same", "b": "edit", "z": String(repeating:"X", count:20)]
        var entries: [[String:String]] = []
        for (index,key) in ["a","b","c","z"].enumerated() {
            try put(proposed[key], key, work)
            if mask & (1 << index) > 0 { try put(proposed[key], key, combined) }
            let before = initial[key] == nil ? "" : workspace.tasks.baselineDirectory(id).appendingPathComponent(key).path
            let after = proposed[key] == nil ? "" : work.appendingPathComponent(key).path
            entries.append(["path":key,"before":before,"after":after])
        }
        let journal = workspace.tasks.stageDirectory(id).appendingPathComponent("write-back.json")
        try JSONSerialization.data(withJSONObject:["destination":combined.path,"edits":entries]).write(to:journal)
        let restore = FlowMergeRecovery(workspace:workspace, round:round)
        XCTAssertTrue(try restore.restore(&plan, whole:true).isEmpty)
        XCTAssertEqual(plan.tasks[0].status, .failed)
        var expected = initial
        expected["prior"] = "0123456789"
        XCTAssertEqual(try contents(combined), expected)
        let other = UUID(), otherWork = try workspace.taskFolder(other, round:round.id)
        switch mode {
        case "same": expected["a"]="same";expected["b"]="edit";expected["c"]=nil
        case "different": expected["a"]="other";expected["b"]="other";expected["c"]="other"
        case "free": expected["prior"]=nil
        default: expected["sibling"]="B"
        }
        for key in ["a","b","c","prior","sibling"] {try put(expected[key],key,otherWork)}
        _ = try workspace.mergeTask(other,round:round.id)
        for _ in 0..<pauses {
            plan = try JSONDecoder().decode(FlowPlan.self, from:JSONEncoder().encode(plan))
            FlowMergeRecovery.resume(&plan.tasks[0], in: workspace)
            XCTAssertTrue(try restore.restore(&plan, whole:true).isEmpty)
            XCTAssertEqual(plan.tasks[0].status,.failed)
            XCTAssertEqual(try contents(combined), expected)
            XCTAssertEqual(try contents(work),proposed)
        }
        plan.tasks[0].addSupplement("narrow")
        FlowMergeRecovery.resume(&plan.tasks[0], in: workspace)
        if failedSave {
            var lost = plan
            XCTAssertEqual(try restore.restore(&lost, whole:true).count,1)
            XCTAssertEqual(try contents(combined), expected)
            XCTAssertTrue(workspace.tasks.wasInterrupted(id))
        }
        let ready = try restore.restore(&plan, whole:true)
        XCTAssertEqual(ready.count,1)
        XCTAssertEqual(plan.tasks[0].unsentSupplements, ["narrow"])
        XCTAssertEqual(plan.tasks[0].status,.fixing)
        try JSONEncoder().encode(plan).write(to:dir.appendingPathComponent("checkpoint"))
        try XCTUnwrap(ready.first).finish(in:workspace.tasks)
        for key in ["a","b","c"] {try put(initial[key],key,work)}
        try put("S","z",work)
        _ = try workspace.mergeTask(id, round:round.id, supplements:1)
        expected["z"]="S"
        XCTAssertEqual(try contents(combined),expected)
        XCTAssertEqual(try contents(owner), initial)
        try workspace.acceptRound(round.id,original:owner.path,reported:workspace.roundChanges(round.id))
        XCTAssertEqual(try contents(owner),expected)
    }
}
