import Foundation
import XCTest
@testable import AIROOMCore

@MainActor
final class ScheduleAndReferenceTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("schedule-reference-\(UUID())")
    private let activity = ActivityState()
    private let runner = ScriptedRunner()
    private var reports: [RoomReport] = []
    private var rejections: [RoomRejection?] {
        reports.map {
            guard case .rejected(let reason) = $0 else { return nil }
            return reason
        }
    }

    override func tearDown() async throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private func fixture() throws -> ArchiveState {
        let disk = try LocalStateStore(root: root, protector: BackupTestProtector())
        let state = ArchiveState(persistence: disk, runner: CLIProcessRunner(pdfRenderer: UnexpectedPDFRenderer()))
        let room = TeamRoom(title: "Synthetic", participants: [.codex])
        state.acceptLoadedState(SavedState(rooms: [room]))
        try state.saveArchive()
        return state
    }

    private var png: Data {
        Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/l2UAAAAASUVORK5CYII=")!
    }

    private var files: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("attachments").path)) ?? []
    }

    private func images(_ state: ArchiveState) -> ImageGenerationEngine {
        ImageGenerationEngine(state: state, services: ImageGenerationServices(
            runner: runner, workspace: root, activity: activity, report: { [unowned self] in reports.append($0) }))
    }

    private func scheduler(_ state: ArchiveState) -> AutomationEngine {
        AutomationEngine(state: state, services: AutomationServices(
            activeRoomID: { state.archive.rooms.first?.id }, activity: activity,
            post: { _, _, _, _ in false }, enqueueLive: { _, _ in false },
            memberChat: { _ in }, quotaExhausted: { _, _ in false },
            report: { [unowned self] in reports.append($0) }))
    }

    private func pick(_ engine: ImageGenerationEngine, name: String = "look.png") throws -> LoungeImageReference {
        let url = root.appendingPathComponent(name)
        try png.write(to: url)
        return try XCTUnwrap(engine.pickReference(url))
    }

    func testInjectedReferenceReaderReturnsOnlyAnInMemoryPick() throws {
        let state = try fixture()
        let input = root.appendingPathComponent("virtual.png")
        var reads = 0
        var services = ImageGenerationServices(runner: runner, workspace: root, activity: activity)
        let data = png
        services.readReference = { url, limit in
            reads += 1
            XCTAssertEqual(url, input)
            XCTAssertEqual(limit, 5 * 1_048_576)
            return .bytes(data)
        }
        let engine = ImageGenerationEngine(state: state, services: services)
        XCTAssertEqual(engine.pickReference(input)?.preview, data)
        XCTAssertEqual(reads, 1)
        XCTAssertTrue(files.isEmpty)
    }

    #if !os(Windows)
    /// Codex is started with HOME but without CODEX_HOME, so its pictures are under HOME/.codex.
    func testGeneratedPictureIsReadFromTheHomeGivenToCodex() async throws {
        let home = root.appendingPathComponent("home")
        let environment = ProcessInfo.processInfo.environment
        setenv("HOME", home.path, 1)
        setenv("CODEX_HOME", root.appendingPathComponent("elsewhere").path, 1)
        defer {
            for name in ["HOME", "CODEX_HOME"] {
                if let value = environment[name] { setenv(name, value, 1) } else { unsetenv(name) }
            }
        }
        let child = PrivacyGuard.cliEnvironment(from: CLIHost.environment, executable: URL(fileURLWithPath: "/fixture/codex"))
        XCTAssertNil(child["CODEX_HOME"])
        let saved = URL(fileURLWithPath: try XCTUnwrap(child["HOME"])).appendingPathComponent(".codex/generated_images/a.png")
        try FileManager.default.createDirectory(at: saved.deletingLastPathComponent(), withIntermediateDirectories: true)
        try png.write(to: saved)
        runner.images = [GeneratedImagePayload(itemID: "a", savedPath: saved.path)]
        runner.script = { _ in "" }
        let state = try fixture()
        let engine = images(state)
        engine.generateImage(request: "fixture", references: [], in: try XCTUnwrap(state.archive.rooms.first)) {}
        for _ in 0..<400 where activity.roomRunning { try await Task.sleep(for: .milliseconds(5)) }
        let entry = try XCTUnwrap(state.archive.rooms.first?.entries.last)
        XCTAssertEqual(entry.delivery, .completed)
        XCTAssertEqual(entry.body, "畫好了。", "the member drew without a word")
        XCTAssertEqual(engine.imageData(try XCTUnwrap(entry.images.first)), png)
        XCTAssertEqual(entry.images.first?.attachment.fileName, "AIROOM-圖片.png")

        state.archive.settings.language = .english
        engine.generateImage(request: "fixture", references: [], in: try XCTUnwrap(state.archive.rooms.first)) {}
        for _ in 0..<400 where activity.roomRunning { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(state.archive.rooms.first?.entries.last?.images.first?.attachment.fileName, "AIROOM-image.png")
    }
    #endif

    func testRemovingOrCancellingPickedReferencesLeavesOnlyPreexistingFiles() throws {
        let state = try fixture()
        let engine = images(state)
        let existing = try XCTUnwrap(engine.storeReference(png, fileName: "kept.png"))
        let original = files
        let disk = try XCTUnwrap(state.persistence)
        let before = try Data(contentsOf: root.appendingPathComponent("state.aesgcm"))
        var selection = [LoungeImageReference(stored: existing), try pick(engine)]
        XCTAssertNil(selection.first?.preview)
        XCTAssertEqual(selection.last?.preview, png)
        let fresh = try XCTUnwrap(selection.last)
        XCTAssertThrowsError(try disk.loadAttachment(id: fresh.id))
        selection.removeLast()
        selection.append(try pick(engine, name: "other.png"))
        selection.removeAll()
        XCTAssertEqual(files, original)
        XCTAssertEqual(engine.imageData(existing), png)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("state.aesgcm")), before)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testBlockedPickerAndSubmissionCannotWriteOrRunAfterLosingPermission() throws {
        let state = try fixture()
        let engine = images(state)
        let fresh = try pick(engine)
        let room = try XCTUnwrap(state.archive.rooms.first)
        let url = root.appendingPathComponent("look.png")
        let original = state.archive
        state.storageAvailable = false
        for memory in [false, true] {
            state.memoryOnly = memory
            XCTAssertNil(engine.pickReference(url))
            XCTAssertFalse(engine.submitImage(request: "Tea", references: [fresh], in: room.id) { XCTFail("Started") })
        }
        state.storageAvailable = true
        XCTAssertFalse(engine.submitImage(request: "Tea", references: [fresh], in: UUID()) { XCTFail("Wrong room") })
        XCTAssertFalse(engine.submitImage(request: "  ", references: [fresh], in: room.id) { XCTFail("Blank") })
        // Distinct IDs ensure a collision cannot hide a missing count check.
        let five = try (1...5).map { try pick(engine, name: "picture-\($0).png") }
        XCTAssertFalse(engine.submitImage(request: "Tea", references: five, in: room.id) { XCTFail("Too many") })
        activity.roomRunning = true
        XCTAssertFalse(engine.submitImage(request: "Tea", references: [fresh], in: room.id) { XCTFail("Busy") })
        activity.roomRunning = false
        XCTAssertTrue(state.archive == original)
        XCTAssertTrue(files.isEmpty)
        XCTAssertTrue(runner.requests.isEmpty)
    }

    func testRejectedImagePublicationRollsBackOnlyTheNewFilesAndAllowsRetry() async throws {
        let state = try fixture()
        let engine = images(state)
        let room = try XCTUnwrap(state.archive.rooms.first)
        let disk = try XCTUnwrap(state.persistence)
        let old = try XCTUnwrap(engine.storeReference(png, fileName: "kept.png"))
        let original = files
        let first = try pick(engine)
        let second = try pick(engine, name: "second.png")
        let refs = [LoungeImageReference(stored: old), first, second]
        let fm = FileManager.default
        let file = root.appendingPathComponent("state.aesgcm")
        let saved = root.appendingPathComponent("prior")
        try fm.moveItem(at: file, to: saved)
        try fm.createDirectory(at: file, withIntermediateDirectories: false)
        try Data("cannot publish".utf8).write(to: file.appendingPathComponent("block"))
        var starts = 0
        XCTAssertFalse(engine.submitImage(request: "Tea", references: refs, in: room.id) { starts += 1 })
        XCTAssertEqual(starts, 0)
        XCTAssertFalse(activity.roomRunning)
        XCTAssertTrue(runner.requests.isEmpty)
        XCTAssertTrue(state.archive.rooms[0].entries.isEmpty)
        XCTAssertEqual(files, original)
        XCTAssertEqual(engine.imageData(old), png)
        XCTAssertEqual(reports.count, 1)
        guard case .imageSaveFailed? = reports.first else { return XCTFail("Expected imageSaveFailed") }

        try fm.moveItem(at: file, to: root.appendingPathComponent("blocker"))
        try fm.moveItem(at: saved, to: file)
        try fm.removeItem(at: root.appendingPathComponent("look.png"))
        runner.script = { _ in throw NativeCLIError.processFailed("Expected synthetic failure") }
        XCTAssertTrue(engine.submitImage(request: "Tea", references: refs, in: room.id) { starts += 1 })
        XCTAssertEqual(starts, 1)
        let entry = try XCTUnwrap(try disk.load().rooms.first?.entries.first)
        XCTAssertEqual(entry.images.map(\.id), refs.map(\.id))
        XCTAssertEqual(files.count, 3)
        for reference in refs { XCTAssertEqual(try disk.loadAttachment(id: reference.id), png) }
        for _ in 0..<500 where activity.roomRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(activity.roomRunning)
        XCTAssertEqual(runner.requests.count, 1)
        XCTAssertEqual(runner.requests.first?.options.attachments.map(\.attachment.id), refs.map(\.id))
        XCTAssertEqual(try disk.load().rooms.first?.entries.last?.delivery, .failed)
        XCTAssertEqual(files.count, 3)
    }

    func testPickerRejectsUnreadableOversizeAndNonImageFilesWithoutStaging() throws {
        let state = try fixture()
        let engine = images(state)
        let url = root.appendingPathComponent("reference.png")
        XCTAssertNil(engine.pickReference(url))
        try Data().write(to: url)
        XCTAssertNil(engine.pickReference(url))
        try Data("not a picture".utf8).write(to: url)
        XCTAssertNil(engine.pickReference(url))
        try (png + Data(count: 5 * 1_048_576)).write(to: url)
        XCTAssertNil(engine.pickReference(url))
        XCTAssertNil(engine.pickReference(root))
        XCTAssertEqual(rejections, [.unreadableReference, .unsupportedReference, .unsupportedReference,
                                    .oversizedReference(maxBytes: 5 * 1_048_576), .unreadableReference])
        XCTAssertTrue(files.isEmpty)
    }

    func testReferenceReadFailureAndSizeLimitInEnglish() throws {
        let state = try fixture()
        state.archive.settings.language = .english
        let engine = images(state)
        let url = root.appendingPathComponent("reference.png")
        let limit = 5 * 1_048_576
        let exact = png + Data(count: limit - png.count)
        try exact.write(to: url)
        XCTAssertEqual(engine.pickReference(url)?.preview, exact)
        XCTAssertTrue(reports.isEmpty)
        try (exact + Data([0])).write(to: url)
        XCTAssertNil(engine.pickReference(url))
        XCTAssertNil(engine.storeReference(exact + Data([0]), fileName: "large.png"))
        XCTAssertNil(engine.storeReference(nil, fileName: "missing.png"))
        XCTAssertNil(engine.pickReference(root))
        XCTAssertNil(engine.storeReference(Data("not a picture".utf8), fileName: "note.txt"))
        let tooLarge = RoomRejection.oversizedReference(maxBytes: 5 * 1_048_576)
        XCTAssertEqual(rejections, [tooLarge, tooLarge, .unreadableReference, .unreadableReference, .unsupportedReference])
        XCTAssertTrue(files.isEmpty)
    }

    func testUnreadableRegularReferenceIsNotReportedAsOversized() throws {
        let state = try fixture()
        let engine = images(state)
        let url = root.appendingPathComponent("private.png")
        try png.write(to: url)
        #if os(Windows)
        let release = try WindowsFileFixture.denyReading(of: url)
        defer { release() }
        #else
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
        #endif
        XCTAssertNil(engine.pickReference(url))
        XCTAssertEqual(rejections, [.unreadableReference])
        XCTAssertTrue(files.isEmpty)
    }

    func testPickerRechecksAnImageReplacedAfterItsSizeWasCached() throws {
        let state = try fixture()
        let engine = images(state)
        let url = root.appendingPathComponent("replaced.png")
        let oversized = 5 * 1_048_576 + 1
        try Data(count: oversized).write(to: url)
        XCTAssertEqual(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, oversized)
        try png.write(to: url)
        XCTAssertEqual(engine.pickReference(url)?.preview, png)
        XCTAssertTrue(reports.isEmpty)
        XCTAssertTrue(files.isEmpty)
    }

    func testReferenceStorageRespectsAllThreeStates() throws {
        let state = try fixture()
        let engine = images(state)
        state.storageAvailable = false
        for memory in [false, true] {
            state.memoryOnly = memory
            XCTAssertNil(engine.storeReference(png, fileName: "ref.png"))
            XCTAssertTrue(files.isEmpty)
        }
        state.storageAvailable = true
        let saved = try XCTUnwrap(engine.storeReference(png, fileName: "ref.png"))
        XCTAssertEqual(engine.imageData(saved), png)
        XCTAssertEqual(files.count, 1)
    }

    func testScheduleRefusalsPreserveNamesAndDoNotReportEveryTick() throws {
        let state = try fixture()
        let scheduler = scheduler(state)
        let due = Date.now.addingTimeInterval(60)
        XCTAssertFalse(scheduler.saveSchedule(name: "Tea", text: "Break", kind: .once, hour: 12, minute: 0,
                                               onceAt: .distantPast, action: .roomMessage, target: nil))
        XCTAssertFalse(scheduler.saveSchedule(id: UUID(), name: "Tea", text: "Break", hour: 12, minute: 0,
                                               action: .roomMessage, target: nil))
        XCTAssertTrue(scheduler.saveSchedule(name: "Tea 🍵", text: "Break", kind: .once, hour: 12, minute: 0,
                                              onceAt: due, action: .roomMessage, target: nil))
        scheduler.tick(now: due)
        state.archive.settings.language = .english
        scheduler.tick(now: due.addingTimeInterval(10))
        XCTAssertEqual(rejections, [.pastSchedule, .missingSchedule, .scheduleRefused(name: "Tea 🍵")])
        XCTAssertTrue(state.archive.scheduleRuns.isEmpty)
        XCTAssertEqual(try state.persistence?.load().schedules.map(\.name), ["Tea 🍵"])
    }

    func testValidScheduleWithSuspendedStorageReportsTheActualReason() throws {
        let state = try fixture()
        let engine = scheduler(state)
        state.storageAvailable = false
        for memory in [false, true] {
            state.memoryOnly = memory
            engine.saveSchedule(name: "Tea", text: "Break", hour: 12, minute: 0, action: .reminder, target: nil)
            XCTAssertTrue(state.archive.schedules.isEmpty)
            XCTAssertEqual(try XCTUnwrap(rejections.last), memory ? .memoryOnlySchedule : .unavailableSchedule)
        }
        state.storageAvailable = true
        engine.saveSchedule(name: "Tea", text: "Break", hour: 12, minute: 0, action: .reminder, target: nil)
        XCTAssertEqual(state.archive.schedules.map(\.name), ["Tea"])
        XCTAssertEqual(reports.count, 2)
    }
}
