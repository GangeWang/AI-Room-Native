import Foundation
import XCTest
@testable import AIROOMCore

final class Scale478: XCTestCase {
    func testCombinedCountsOnThisHost() throws {
        try scenario(useBytes: false)
    }

    func testCombinedBytesOnThisHost() throws {
        try scenario(useBytes: true)
    }

    func testBothTasksAtTheFileLimit() throws {
        try scenario(useBytes: false, first: 500, second: 500, mustStop: false)
    }

    func testExactlyOneFileTooMany() throws {
        try scenario(useBytes: false, first: 500, second: 501)
    }

    func testBothTasksAtTheByteLimit() throws {
        try scenario(useBytes: true, mustStop: false)
    }

    private func scenario(useBytes: Bool, first:Int=700, second:Int=700, mustStop:Bool=true) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("round-qa-\(UUID())",isDirectory:true)
        let source=root.appendingPathComponent("project",isDirectory:true)
        let fm=FileManager.default
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let original=useBytes ? 1 : 1000
        for n in 0..<original { try Data([65]).write(to: source.appendingPathComponent("start\(n).txt")) }
        let ws=try ProjectWorkspace(root: root.appendingPathComponent("test-state"),flowID: UUID())
        let round=UUID(), a=UUID(), b=UUID()
        let work=try ws.roundFolder(round,original:source.path)
        let A=try ws.taskFolder(a,round:round)
        let B=try ws.taskFolder(b,round:round)
        let count=useBytes ? 1 : first, later=useBytes ? 1 : second
        for (prefix,folder) in [("aa",A),("bb",B)] {
            for n in 0..<(prefix=="aa" ? count : later) {
                let name=folder.appendingPathComponent("\(prefix)\(n).bin")
                try Data([65]).write(to:name)
                if useBytes {
                    let f=try FileHandle(forWritingTo:name)
                    let bytes: UInt64 = 134217728 - (prefix=="bb" && !mustStop ? 1 : 0)
                    try f.truncate(atOffset:bytes)
                    try f.close()
                }
            }
        }
        let individualA=try ws.tasks.changes(id:a).count
        let individualB=try ws.tasks.changes(id:b).count
        let applied=try ws.mergeTask(a,round:round).count
        var blocked=false
        do { try ws.mergeTask(b,round:round) } catch WorkspaceError.exceedsLimit { blocked=true }
        let raw=try fm.contentsOfDirectory(atPath:work.path).count
        let displayed=(try? ws.roundChanges(round).count) ?? -1
        var exact:Int?, readable=true
        do { exact=try ws.rounds.changes(id:round).count } catch WorkspaceError.exceedsLimit { readable=false }
        let kept=ws.existingTaskFolder(b) != nil
        var accepted=true
        do { try ws.acceptRound(round,original:source.path) } catch WorkspaceError.exceedsLimit { accepted=false }
        let entries=try fm.contentsOfDirectory(at:source,includingPropertiesForKeys:[.fileSizeKey])
        let owner=entries.count
        let ownerBytes=try entries.reduce(Int64(0)) { total,f in
            let n=try XCTUnwrap(fm.attributesOfItem(atPath:f.path)[.size] as? NSNumber)
            return total+n.int64Value
        }
        let expectedBytes:Int64=useBytes ? (mustStop ? 134217729 : 268435456) : Int64(original+count+(mustStop ? 0 : later))
        XCTAssertEqual(ownerBytes,expectedBytes)
        print("QA478 bytes=\(useBytes) ownerBytes=\(ownerBytes) mustStop=\(mustStop) independent=\(individualA),\(individualB) first=\(applied) stopped=\(blocked) present=\(raw) shown=\(displayed) read=\(readable) taskRetained=\(kept) accepted=\(accepted) owner=\(owner)")
        XCTAssertEqual(individualA,count)
        XCTAssertEqual(individualB,later)
        XCTAssertEqual(applied,count)
        let expected = count + (mustStop ? 0 : later)
        XCTAssertEqual(displayed, expected)
        XCTAssertEqual(blocked, mustStop)
        XCTAssertEqual(kept, mustStop)
        XCTAssertTrue(readable)
        XCTAssertEqual(exact, expected)
        XCTAssertTrue(accepted)
        XCTAssertEqual(raw,original+expected)
        XCTAssertEqual(owner,original+expected)
    }
}
