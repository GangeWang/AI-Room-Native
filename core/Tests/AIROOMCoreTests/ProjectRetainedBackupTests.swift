import AIROOMFiles
import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class ProjectRetainedBackupTests: ProjectFlowBenchCase {
    private typealias Report = ProjectRetainedBackups
    private let fm = FileManager.default
    private let project = UUID()
    private var parent: URL { root.appendingPathComponent("round-recovery", isDirectory: true) }
    private var report: Report { RoundBackupInventory(root: root).retained(for: project) }

    private func mapping(_ id: UUID, round: UUID = UUID(), row: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "project": id.uuidString, "round": round.uuidString, "files": [row]
        ])
    }

    @discardableResult
    private func create(_ id: UUID, named name: String = UUID().uuidString, round: UUID = UUID(),
                        conflict: Bool = false) throws -> Report.Backup {
        let folder = parent.appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        var data = ["before-0": Data("現況".utf8), "complete": Data(repeating: 1, count: 32)]
        var row: [String: Any] = ["path": "notes/報告.txt", "saved": "before-0"]
        if conflict {
            row["conflict"] = true
            row["replacement"] = "after-0"
            row["proposed"] = "proposed-0"
            data["after-0"] = Data("baseline".utf8)
            data["proposed-0"] = Data("proposal".utf8)
        }
        data["files.json"] = try mapping(id, round: round, row: row)
        for (key, value) in data { try value.write(to: folder.appendingPathComponent(key)) }
        return Report.Backup(location: folder, bytes: Int64(data.values.reduce(0) { $0 + $1.count }), complete: true)
    }

    func testNoBackupDoesNotCreateTheParentOrClaimAnUnrelatedProject() async throws {
        let empty = Report(backups: [], hasUnknown: false)
        XCTAssertEqual(report, empty)
        XCTAssertFalse(exists(parent))
        try create(UUID())
        try create(project, named: "not-a-backup")
        XCTAssertEqual(report, empty)
    }

    func testAllRoundsAndRepeatedBackupsCountOnlyThisProjectsFiles() async throws {
        let round = UUID()
        let first = try create(project, round: round)
        let again = try create(project, round: round)
        let second = try create(project, conflict: true)
        let extra = Data("one more".utf8)
        try extra.write(to: second.location.appendingPathComponent("additional"))
        let updated = Report.Backup(location: second.location, bytes: try XCTUnwrap(second.bytes) + Int64(extra.count), complete: true)
        let other = try create(UUID(), round: round, conflict: true)
        try fm.createDirectory(at: other.location.appendingPathComponent("unknown"), withIntermediateDirectories: false)
        let expected = [first, again, updated].sorted { $0.location.lastPathComponent < $1.location.lastPathComponent }
        XCTAssertEqual(report, Report(backups: expected, hasUnknown: false))
    }

    func testMissingOrTruncatedMarkerIsIncompleteButTheSavedBytesAreVisible() async throws {
        let saved = try create(project)
        let marker = saved.location.appendingPathComponent("complete")
        try fm.removeItem(at: marker)
        let partial = try XCTUnwrap(saved.bytes) - 32
        XCTAssertEqual(report, Report(backups: [.init(location: saved.location, bytes: partial, complete: false)], hasUnknown: false))
        try Data([1]).write(to: marker)
        XCTAssertEqual(report.backups, [.init(location: saved.location, bytes: partial + 1, complete: false)])
    }

    func testMarkerAloneDoesNotConfirmMissingOriginalReplacementOrProposal() async throws {
        let saved = try create(project, conflict: true)
        for name in ["before-0", "after-0", "proposed-0"] {
            let file = saved.location.appendingPathComponent(name)
            let data = try Data(contentsOf: file)
            try fm.removeItem(at: file)
            let remaining = try XCTUnwrap(saved.bytes) - Int64(data.count)
            XCTAssertEqual(report.backups, [.init(location: saved.location, bytes: remaining, complete: false)], name)
            try data.write(to: file)
            XCTAssertEqual(report.backups, [saved])
        }
    }

    func testUnidentifiedCopiesRevealNothingAndDoNotHideKnownLocations() async throws {
        let valid = try create(project)
        let broken = try create(project)
        try Data("{".utf8).write(to: broken.location.appendingPathComponent("files.json"))
        try fm.createDirectory(at: parent.appendingPathComponent(UUID().uuidString), withIntermediateDirectories: false)
        XCTAssertEqual(report, Report(backups: [valid], hasUnknown: true))
    }

    func testMappingIsBoundedBeforeReadingEvenWhenItsJSONIsValid() async throws {
        let saved = try create(project)
        let file = saved.location.appendingPathComponent("files.json")
        var bytes = try Data(contentsOf: file)
        bytes.append(Data(repeating: 32, count: 16 * 1024 * 1024))
        try bytes.write(to: file)
        XCTAssertEqual(report, Report(backups: [], hasUnknown: true))
    }

    func testIndexNamesCannotDirectInspectionOutsideTheFolder() async throws {
        let saved = try create(project)
        let external = root.appendingPathComponent("elsewhere")
        let content = Data("External".utf8)
        try content.write(to: external)
        let forged = try mapping(project, row: ["path": external.path, "saved": "../../elsewhere"])
        try forged.write(to: saved.location.appendingPathComponent("files.json"))
        let total = Int64(forged.count + Data("現況".utf8).count + 32)
        XCTAssertEqual(report.backups, [.init(location: saved.location, bytes: total, complete: false)])
        XCTAssertEqual(try Data(contentsOf: external), content)
    }

    func testSizeFailureOrOverflowNeverProducesAPartialTotal() async throws {
        let saved = try create(project)
        for length: Int64? in [nil, Int64.max] {
            let inventory = RoundBackupInventory(root: root) { file in
                if file.lastPathComponent == "before-0" {
                    guard let length else { throw CocoaError(.fileReadNoPermission) }
                    return length
                }
                return Int64(try Data(contentsOf: file).count)
            }
            let expected = Report.Backup(location: saved.location, bytes: nil, complete: false)
            XCTAssertEqual(inventory.retained(for: project), Report(backups: [expected], hasUnknown: false))
        }
    }

    func testDifferentIndexLengthDuringEnumerationCannotBecomeAPreciseTotal() async throws {
        let saved = try create(project)
        var reads = 0
        let inventory = RoundBackupInventory(root: root) { file in
            let count = Int64(try Data(contentsOf: file).count)
            if file.lastPathComponent == "files.json" {
                reads += 1
                if reads == 2 { return count + 1 }
            }
            return count
        }
        let expected = Report.Backup(location: saved.location, bytes: nil, complete: false)
        XCTAssertEqual(inventory.retained(for: project), Report(backups: [expected], hasUnknown: false))
    }

    func testAnIndexThatChangesOwnersDuringInspectionWithholdsTheLocation() async throws {
        let saved = try create(project)
        let index = saved.location.appendingPathComponent("files.json")
        let other = try mapping(UUID(), row: ["path": "notes/報告.txt", "saved": "before-0"])
        let inventory = RoundBackupInventory(root: root) { file in
            if file.lastPathComponent == "before-0" { try other.write(to: index) }
            return Int64(try Data(contentsOf: file).count)
        }
        XCTAssertEqual(inventory.retained(for: project), Report(backups: [], hasUnknown: true))
        XCTAssertEqual(try Data(contentsOf: index), other)
        XCTAssertEqual(report, Report(backups: [], hasUnknown: false))
    }

    private func link(_ url: URL, to directory: URL) throws {
        #if os(Windows)
        try WindowsFileFixture.junction(at: url, to: directory)
        #else
        try fm.createSymbolicLink(at: url, withDestinationURL: directory)
        #endif
    }

    func testNeitherParentNorBackupDirectoryMayBeALink() async throws {
        let saved = try create(project)
        let external = root.appendingPathComponent("elsewhere", isDirectory: true)
        try fm.moveItem(at: saved.location, to: external)
        try link(saved.location, to: external)
        XCTAssertEqual(report, Report(backups: [], hasUnknown: true))
        try fm.removeItem(at: saved.location)
        try fm.moveItem(at: external, to: saved.location)
        XCTAssertEqual(report.backups, [saved])
        try fm.moveItem(at: parent, to: external)
        try link(parent, to: external)
        XCTAssertEqual(report, Report(backups: [], hasUnknown: true))
        XCTAssertTrue(exists(external.appendingPathComponent(saved.location.lastPathComponent + "/before-0")))
    }

    func testLinksInsideABackupCannotContributeBytesOrEstablishOwnership() async throws {
        let saved = try create(project)
        let external = root.appendingPathComponent("elsewhere", isDirectory: true)
        try write("Other data", to: external.appendingPathComponent("note"))
        let linked = saved.location.appendingPathComponent("linked")
        try link(linked, to: external)
        let unknownSize = Report.Backup(location: saved.location, bytes: nil, complete: false)
        XCTAssertEqual(report.backups, [unknownSize])
        try fm.removeItem(at: linked)
        let copied = external.appendingPathComponent("alias")
        let hardLink = TransactionFiles()
        try hardLink.linkExclusive(from: saved.location.appendingPathComponent("before-0"), to: copied)
        XCTAssertEqual(report.backups, [unknownSize])
        try hardLink.unlinkIfPresent(copied)
        XCTAssertEqual(report.backups, [saved])
        try hardLink.linkExclusive(from: saved.location.appendingPathComponent("files.json"), to: copied)
        XCTAssertEqual(report, Report(backups: [], hasUnknown: true))
        XCTAssertTrue(exists(copied))
    }

    func testActualReductionCanBeLocatedAfterCancellationDeletionAndReopening() async throws {
        let b = try await atAcceptance()
        let store = try XCTUnwrap(b.state.persistence)
        let ws = try limitedWorkspace(b, files: 2)
        var flow = b.flow
        flow.step = .executing
        flow.paused = true
        flow.plan?.rounds[0].status = .executing
        let round = try XCTUnwrap(flow.activeRound)
        let note = ws.rounds.workingDirectory(round.id).appendingPathComponent("extra")
        try write("retained", to: note)
        let recovery = ProjectLimitRecovery(flow: flow, workspace: ws, root: store.root)
        let check = try XCTUnwrap(recovery.review())
        let index = try XCTUnwrap(check.items.firstIndex { $0.path == "extra" })
        try recovery.resolve(check, action: .reduce, indices: [index])
        XCTAssertFalse(exists(note))
        try store.save(b.state.archive)
        let original = try store.load()
        let requests = b.runner.requests.count
        let displayed = b.flows.retainedBackups(b.id)
        let folder = check.backup
        let mapping = try Data(contentsOf: folder.appendingPathComponent("files.json"))
        let marker = try Data(contentsOf: folder.appendingPathComponent("complete"))
        let bytes = Int64(mapping.count + marker.count + "retained".utf8.count)
        XCTAssertEqual(displayed, Report(backups: [.init(location: folder, bytes: bytes, complete: true)], hasUnknown: false))

        // Cancel without submitting a deletion. Reopen and ask again.
        let state = try SealedState(store.load(), root: store.root)
        XCTAssertEqual(state.archive, original)
        let aside = root.appendingPathComponent("test-bin", isDirectory: true)
        let reopened = ProjectFlowCoordinator(state: state, services: ProjectFlowServices(
            runner: b.runner, workspace: root, quotaWaits: RecordingQuotaWaits(), activity: activity,
            moveToTrash: { try FileManager.default.moveItem(at: $0, to: aside) }))
        XCTAssertEqual(reopened.retainedBackups(b.id), displayed)
        XCTAssertFalse(exists(aside))
        XCTAssertTrue(reopened.delete(b.id))
        XCTAssertTrue(exists(aside))
        XCTAssertEqual(reopened.retainedBackups(b.id), Report(backups: [], hasUnknown: true))
        let after = try SealedState(store.load(), root: store.root)
        XCTAssertTrue(after.archive.projectFlows.isEmpty)
        XCTAssertEqual(RoundBackupInventory(root: try XCTUnwrap(after.persistence).root).retained(for: b.id), displayed)
        let retained = try XCTUnwrap(displayed.backups.first).location
        XCTAssertEqual(try Data(contentsOf: retained.appendingPathComponent("files.json")), mapping)
        XCTAssertEqual(try Data(contentsOf: retained.appendingPathComponent("complete")), marker)
        XCTAssertEqual(try Data(contentsOf: retained.appendingPathComponent("before-0")), Data("retained".utf8))
        XCTAssertEqual(b.text("sample.txt"), "Original fixture")
        XCTAssertNil(b.text("extra"))
        XCTAssertEqual(b.runner.requests.count, requests)
    }
}
