import AIROOMCore
import AIROOMCrypto
import AIROOMFiles
@testable import AIROOMWindowsStorage
import Foundation
import WinSDK
import XCTest

/// The samples were written by the .NET core of three versions with every field filled in. No real data.
@MainActor final class OldWindowsDataTests: XCTestCase {
    private let fm = FileManager.default
    private var base: URL!
    private var data: URL { base.appendingPathComponent("roaming/AIROOMNative", isDirectory: true) }
    private var desk: URL { base.appendingPathComponent("local/AIROOMNative/desk", isDirectory: true) }
    private var root: URL { base.appendingPathComponent("new", isDirectory: true) }
    private var old: OldWindowsData { OldWindowsData(data: data, desk: desk) }
    private let key = Data((0..<32).map { UInt8($0) })
    private let topic = "11111111-2222-3333-4444-555555555555", project = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"

    override func setUp() async throws { base = fm.temporaryDirectory.appendingPathComponent("airoom-old-\(UUID())", isDirectory: true) }
    override func tearDown() async throws {
        try fm.removeItem(at: base)
    }

    private func put(_ content: Data, _ file: URL) throws {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: file)
    }
    private func seal(_ content: Data) throws -> Data { try Data("AIROOM1\n".utf8) + AuthenticatedCipher.sealCombined(content, key: key) }

    private func write(_ version: String) throws {
        let sample = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/old-\(version).json")
        try put(AccountSecret.wrap(key), data.appendingPathComponent("key.bin"))
        try put(seal(Data(contentsOf: sample)), data.appendingPathComponent("state.aesgcm"))
        try put(seal(Data("附件".utf8)), data.appendingPathComponent("attachments/\(topic).aesgcm"))
        try put(Data("AIROOM1\ndamaged".utf8), data.appendingPathComponent("attachments/\(project).aesgcm"))
        try put(Data(), data.appendingPathComponent("backups/AIROOM-backup-x.airoombackup"))
        try put(Data("筆記".utf8), desk.appendingPathComponent("members/claude/home/筆記.md"))
        try put(Data("改到一半".utf8), desk.appendingPathComponent("copies/\(topic)/work/a.txt"))
        try put(Data("原本".utf8), desk.appendingPathComponent("copies/\(topic)/baseline/a.txt"))
        try put(Data("專案".utf8), data.appendingPathComponent("flows/\(project)/tasks/\(topic)/work/b.txt"))
    }

    private func hashes(_ folder: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        for case let file as URL in fm.enumerator(at: folder, includingPropertiesForKeys: nil)! {
            if let content = try? Data(contentsOf: file) { found[file.path] = ContentHash.sha256(content) }
        }
        return found
    }

    private func store() throws -> LocalStateStore { try LocalStateStore(root: root, protector: DeviceKeyProtector(root: root), exportCrypto: nil) }

    func testEveryVersionArrivesWholeAndTheOldFoldersStayAsTheyWere() throws {
        for version in ["main", "0.3.0", "pr111"] {
            try write(version)
            let before = try hashes(base)
            var steps: [OldWindowsData.Step] = []
            let report = try old.bring(trash: MoveTestBin.keep, into: root) { steps.append($0) }
            // The path to VTube Studio is asked for again. The rest has no counterpart in the core.
            XCTAssertEqual(Set(report.notCarried), Set(["settings.vtsPath"] + (version == "main" ? [] : ["liveStage.obs.captions"])
                + (version == "pr111" ? ["roundtableTopics.peerReviews.withheldFiles", "roundtableTopics.submissions.withheldFiles"] : [])), version)
            XCTAssertEqual(steps, [.state, .attachments, .folders, .checking])
            XCTAssertEqual(try hashes(data.deletingLastPathComponent()).merging(hashes(desk)) { a, _ in a }, before, version)
            let state = try store().load()
            XCTAssertEqual(report.topics, state.conversations.count)
            XCTAssertGreaterThan(report.messages, 0)
            XCTAssertEqual([report.attachments, report.unreadableAttachments, report.memberFolders, report.deskCopies, report.projectCopies, report.backupsLeftBehind], [1, 1, 1, 1, 1, 1])
            XCTAssertTrue(report.paused)
            XCTAssertFalse(state.schedules.contains(where: \.enabled))
            // 2026-11-30 08:09:10.25 +08:00 in every sample.
            XCTAssertEqual(state.conversations[0].updatedAt.timeIntervalSince1970, 1_795_997_350.25, accuracy: 0.001)
            XCTAssertEqual(try store().loadAttachment(id: UUID(uuidString: topic)!), Data("附件".utf8))
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).sorted(), [".airoom-material.lock", "attachments", DeviceKeyProtector.fileName, DeviceKeyProtector.spareName, "desk", "flows", "state.aesgcm"].sorted())
            let id = topic.uppercased()
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("desk/copies").path), [id])
            let folder = try DeskWorkspace(root: root.appendingPathComponent("desk"))
            XCTAssertEqual(try String(contentsOf: folder.staging.workingDirectory(UUID(uuidString: id)!).appendingPathComponent("a.txt"), encoding: .utf8), "改到一半")
            XCTAssertEqual(try String(contentsOf: folder.personalFolder(.claude).appendingPathComponent("筆記.md"), encoding: .utf8), "筆記")
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("flows/\(project.uppercased())/tasks/\(id)/work/b.txt"), encoding: .utf8), "專案")
            XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root)) { XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse) }
            try fm.removeItem(at: base)
        }
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
    }

    func testLongSourceMovesToAShortRootWithoutLosingUnappliedEdits() throws {
        try checkMove(longSource: true)
    }

    func testShortSourceMovesToALongRootWithoutLosingUnappliedEdits() throws {
        try checkMove(longSource: false)
    }

    private func checkMove(longSource: Bool) throws {
        try write("main")
        let component = String(repeating: "資料", count: 50)
        let deep = (0..<3).reduce(base!) { url, _ in url.appendingPathComponent(component, isDirectory: true) }
        XCTAssertGreaterThanOrEqual(deep.path.utf16.count, 300)
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        let source = longSource ? deep : base!
        let target = longSource ? root : deep.appendingPathComponent("new", isDirectory: true)
        let roaming = source.appendingPathComponent("roaming")
        let local = source.appendingPathComponent("local")
        if longSource {
            try WorkspaceCopies().copy(data.deletingLastPathComponent(), to: roaming)
            try WorkspaceCopies().copy(desk.deletingLastPathComponent().deletingLastPathComponent(), to: local)
        }
        let app = try XCTUnwrap(OldWindowsData.ofThisAccount(["APPDATA": roaming.path, "LOCALAPPDATA": local.path]))
        XCTAssertTrue(app.exists)
        let destination = try OldWindowsData.destination(target.path, outside: app)
        let id = try XCTUnwrap(UUID(uuidString: topic))
        func sourceFiles() throws -> [String: Data] {
            var snapshot: [String: Data] = [:]
            func collect(_ folder: URL) throws {
                for file in try TransactionFiles().children(of: folder) {
                    if try TransactionFiles().entry(at: file)?.kind == .directory { try collect(file) }
                    else { snapshot[file.path] = try WorkspaceRoot.readRegularFile(file).data }
                }
            }
            try collect(roaming)
            try collect(local)
            return snapshot
        }
        let before = try sourceFiles()
        XCTAssertEqual(before.count, 9)
        if longSource {
            // A sharing failure on a deep attachment must stop publication, even when
            // the old app's other files are readable. The retry uses the same root.
            let file = roaming.appendingPathComponent("AIROOMNative/attachments/\(topic).aesgcm")
            let path = "\\\\?\\" + PathRules.windows.native(file.path)
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { return XCTFail("Could not lock the test attachment") }
            defer { CloseHandle(handle) }
            XCTAssertThrowsError(try app.bring(trash: MoveTestBin.keep, into: destination)) {
                XCTAssertEqual($0 as? OldWindowsDataError, .unreadable("attachments"))
            }
            XCTAssertNil(try TransactionFiles().entry(at: destination.appendingPathComponent("state.aesgcm")))
        }
        XCTAssertEqual(try sourceFiles(), before)
        let result = try app.bring(trash: MoveTestBin.keep, into: destination)
        XCTAssertEqual([result.attachments, result.unreadableAttachments, result.memberFolders, result.deskCopies,
                        result.projectCopies, result.backupsLeftBehind], [1, 1, 1, 1, 1, 1])
        XCTAssertFalse(OldWindowsData.isUnfinished(in: destination))
        let reopened = try LocalStateStore(root: destination, protector: DeviceKeyProtector(root: destination), exportCrypto: nil)
        XCTAssertEqual(try reopened.load().conversations.first?.id, id)
        XCTAssertEqual(try reopened.loadAttachment(id: id), Data("附件".utf8))
        func check(_ name: String, _ expected: String) throws {
            XCTAssertEqual(try WorkspaceRoot.readRegularFile(destination.appendingPathComponent(name)).data, Data(expected.utf8))
        }
        try check("desk/copies/\(id)/work/a.txt", "改到一半")
        try check("desk/copies/\(id)/baseline/a.txt", "原本")
        try check("desk/members/claude/home/筆記.md", "筆記")
        try check("flows/\(project.uppercased())/tasks/\(id)/work/b.txt", "專案")
        XCTAssertEqual(try sourceFiles(), before)
    }

    func testExistingStateAndRecoveryDataPrecludeMigration() throws {
        try put(Data("{}".utf8), data.appendingPathComponent("state.json"))
        XCTAssertTrue(try OldWindowsData.isNew(root))
        for name in ["STATE.JSON", "backups/AIROOM-backup-old", ".pending-project-x/work", ".material-x/item", "DeSk/copy"] {
            let file = root.appendingPathComponent(name)
            try put(Data("keep".utf8), file)
            XCTAssertFalse(try OldWindowsData.isNew(root), name)
            XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root), name) {
                XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse)
            }
            XCTAssertEqual(try Data(contentsOf: file), Data("keep".utf8))
            XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path))
            try fm.removeItem(at: root)
        }
    }

    func testBothOldFoldersAndTheirParentsAreKeptSeparate() throws {
        try put(Data("{}".utf8), data.appendingPathComponent("state.json"))
        try put(Data("mine".utf8), desk.appendingPathComponent("members/claude/home/a.txt"))
        let before = try hashes(base)
        for folder in [data, desk, data.appendingPathComponent("trial"), desk.appendingPathComponent("trial"),
                       data.deletingLastPathComponent(), desk.deletingLastPathComponent()] {
            XCTAssertThrowsError(try OldWindowsData.destination(folder.path, outside: old))
            XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: folder)) {
                XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse)
            }
            XCTAssertEqual(try hashes(base), before)
        }
        XCTAssertNoThrow(try OldWindowsData.destination(root.path, outside: old))
        XCTAssertFalse(fm.fileExists(atPath: root.path))
    }

    func testInvalidScheduleRunsCannotDisappearWhileRenamingFields() throws {
        let input = Data(#"{"scheduleRuns":[null,{"result":"ok"}]}"#.utf8)
        try put(input, data.appendingPathComponent("state.json"))
        XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root)) {
            XCTAssertEqual($0 as? OldWindowsDataError, .incomplete("scheduleRuns"))
        }
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path))
    }

    func testMixedCaseAttachmentExtensionAndAChangeOfStateFormat() throws {
        try put(Data("{}".utf8), data.appendingPathComponent("state.json"))
        let attachment = Data("kept".utf8)
        try put(attachment, data.appendingPathComponent("attachments/\(topic).AesGcm"))
        XCTAssertEqual(try old.bring(trash: MoveTestBin.keep, into: root).attachments, 1)
        XCTAssertEqual(try store().loadAttachment(id: UUID(uuidString: topic)!), attachment)
        let next = base.appendingPathComponent("next", isDirectory: true)
        XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: next) { step in
            if step == .checking {
                do { try self.put(Data("{}".utf8), self.data.appendingPathComponent("state.aesgcm")) }
                catch { XCTFail("Fixture write failed: \(error)") }
            }
        }) {
            XCTAssertEqual($0 as? OldWindowsDataError, .changedMeanwhile)
        }
        XCTAssertFalse(fm.fileExists(atPath: next.appendingPathComponent("state.aesgcm").path))
    }

    func testANewDestinationSaveDuringTheMoveIsKeptEvenOnReopen() throws {
        try put(Data("{}".utf8), data.appendingPathComponent("state.json"))
        for name in ["state.aesgcm", "state.json"] {
            let next = base.appendingPathComponent("new-\(name)")
            let existing = next.appendingPathComponent(name)
            let pending = next.appendingPathComponent(".from-old-app/state.aesgcm")
            XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: next) { step in
                if step == .checking {
                    do { try self.put(Data("another save".utf8), existing) }
                    catch { XCTFail("Fixture write failed: \(error)") }
                }
            }) {
                XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse)
            }
            XCTAssertTrue(OldWindowsData.isUnfinished(in: next))
            OldWindowsData.tidy(next, trash: MoveTestBin.keep)
            XCTAssertThrowsError(try OldWindowsData.abandon(in: next, trash: MoveTestBin.keep))
            XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: next))
            XCTAssertEqual(try Data(contentsOf: existing), Data("another save".utf8))
            XCTAssertTrue(fm.fileExists(atPath: pending.path))
            XCTAssertFalse(fm.fileExists(atPath: next.appendingPathComponent(DeviceKeyProtector.fileName).path))
        }
    }

    func testOnlyThePublishedStateCountsAsFinishedAfterAnInterruption() throws {
        let pending = root.appendingPathComponent(".from-old-app/state.aesgcm")
        let destination = root.appendingPathComponent("state.aesgcm")
        try put(Data("same bytes".utf8), pending)
        try put(Data("same bytes".utf8), destination)
        XCTAssertTrue(OldWindowsData.isUnfinished(in: root), "Equal bytes do not prove an exclusive publication.")
        XCTAssertThrowsError(try TransactionFiles().linkExclusive(from: pending, to: destination))
        try fm.removeItem(at: destination)
        try TransactionFiles().linkExclusive(from: pending, to: destination)
        XCTAssertFalse(OldWindowsData.isUnfinished(in: root))
        OldWindowsData.tidy(root, trash: MoveTestBin.keep)
        XCTAssertFalse(fm.fileExists(atPath: pending.path))
        XCTAssertEqual(try Data(contentsOf: destination), Data("same bytes".utf8))
    }

    /// Cut off at every point, it counts as not begun and works the next time.
    func testAMoveThatWasCutOffStartsOver() throws {
        struct Stop: Error {}
        try write("main")
        let aside = root.appendingPathComponent(".from-old-app")
        for step in [OldWindowsData.Step.attachments, .folders, .checking] {
            // The key was already put in place when the power went.
            var copy: URL?
            XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root) { if $0 == step { copy = aside; try? Data("x".utf8).write(to: self.data.appendingPathComponent("state.aesgcm")) } })
            XCTAssertNotNil(copy)
            XCTAssertTrue(OldWindowsData.isUnfinished(in: root))
            try put(Data("half".utf8), root.appendingPathComponent(DeviceKeyProtector.fileName))
            try put(Data("half".utf8), root.appendingPathComponent("desk/members/claude/home/half.md"))
            try write("main")
        }
        _ = try old.bring(trash: MoveTestBin.keep, into: root)
        XCTAssertFalse(OldWindowsData.isUnfinished(in: root))
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("desk/members/claude/home/half.md").path))
        XCTAssertNoThrow(try store().load())
    }

    /// Nothing may be missing afterwards without the owner being told: a second move is not possible.
    func testAnAttachmentThatCannotBeReadStopsTheMove() throws {
        try write("main")
        let file = data.appendingPathComponent("attachments/\(topic).aesgcm")
        let handle = file.path.replacingOccurrences(of: "/", with: "\\").withCString(encodedAs: UTF16.self) { CreateFileW($0, DWORD(GENERIC_READ), 0, nil, DWORD(OPEN_EXISTING), 0, nil) }
        XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root)) { XCTAssertEqual($0 as? OldWindowsDataError, .unreadable("attachments")) }
        CloseHandle(handle)
        try fm.removeItem(at: file)
        let report = try old.bring(trash: MoveTestBin.keep, into: root)
        XCTAssertEqual([report.attachments, report.unreadableAttachments, report.missingAttachments], [0, 1, 1])
    }

    /// The leftovers of a finished move, then a saved state that disappears: the rest is the owner's work.
    func testLaterWorkIsNeverTakenForAHalfDoneMove() throws {
        try write("main")
        _ = try old.bring(trash: MoveTestBin.keep, into: root)
        let aside = root.appendingPathComponent(".from-old-app"), state = root.appendingPathComponent("state.aesgcm")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path).filter { $0.hasPrefix(".moved") || $0.hasPrefix(".from") }, [])
        try put(Data(), aside.appendingPathComponent("rest"))
        OldWindowsData.tidy(root, trash: MoveTestBin.keep)
        XCTAssertFalse(fm.fileExists(atPath: aside.path))
        try put(Data(), aside.appendingPathComponent("rest"))
        _ = try store().backup()
        try fm.removeItem(at: state)
        XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root)) { XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse) }
        XCTAssertThrowsError(try OldWindowsData.abandon(in: root, trash: MoveTestBin.keep)) { XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse) }
        XCTAssertNoThrow(try DeviceKeyProtector(root: root))
        XCTAssertTrue(fm.fileExists(atPath: root.appendingPathComponent("desk/members/claude/home/筆記.md").path))
    }

    /// A drive without a Recycle Bin must not leave the owner with a folder that neither opens nor fills.
    func testWithoutARecycleBinTheHalfMoveIsSetAside() throws {
        try write("main")
        try put(Data("half".utf8), root.appendingPathComponent(".from-old-app/x"))
        try put(Data("half".utf8), root.appendingPathComponent(DeviceKeyProtector.fileName))
        let kept = try XCTUnwrap(OldWindowsData.abandon(in: root) { _ in throw CocoaError(.featureUnsupported) })
        XCTAssertEqual(try String(contentsOf: kept.appendingPathComponent(DeviceKeyProtector.fileName), encoding: .utf8), "half")
        XCTAssertFalse(OldWindowsData.isUnfinished(in: root))
        _ = try old.bring(trash: MoveTestBin.keep, into: root)
        XCTAssertNoThrow(try store().load())
        XCTAssertTrue(fm.fileExists(atPath: kept.path))
    }

    func testDamagedOrMissingDataChangesNothing() throws {
        XCTAssertFalse(old.exists)
        try write("main")
        XCTAssertTrue(old.exists)
        try put(Data("AIROOM1\nnot sealed with this key at all".utf8), data.appendingPathComponent("state.aesgcm"))
        XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root)) { XCTAssertEqual($0 as? OldWindowsDataError, .unreadable("sealed")) }
        // A section the core cannot read must stop the move, not vanish.
        try put(seal(Data(#"{"conversations":[],"projectFlows":[{"id":"no such shape"}]}"#.utf8)), data.appendingPathComponent("state.aesgcm"))
        XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root)) { XCTAssertEqual($0 as? OldWindowsDataError, .incomplete("projectFlows")) }
        XCTAssertFalse(fm.fileExists(atPath: root.appendingPathComponent("state.aesgcm").path))
        // Work that is already there is never touched.
        try fm.removeItem(at: root)
        try store().save(SavedState())
        let bytes = try Data(contentsOf: root.appendingPathComponent("state.aesgcm"))
        try write("main")
        XCTAssertThrowsError(try old.bring(trash: MoveTestBin.keep, into: root)) { XCTAssertEqual($0 as? OldWindowsDataError, .destinationInUse) }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("state.aesgcm")), bytes)
    }
}
