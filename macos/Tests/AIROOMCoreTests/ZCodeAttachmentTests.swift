import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import AIROOMCore

final class ZCodeAttachmentTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("glm-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    private func fixture(_ name: String, _ data: Data) throws -> PreparedAttachment {
        let file = folder.appendingPathComponent(name)
        try data.write(to: file)
        return PreparedAttachment(attachment: try AttachmentPolicy.classify(fileName: name, data: data), file: file)
    }

    static func chart() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 320, height: 240, bitsPerComponent: 8,
                                               bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
        context.setFillColor(red: 0, green: 0.7, blue: 0, alpha: 1)
        context.fill(CGRect(x: 65, y: 20, width: 70, height: 65))
        context.setFillColor(red: 1, green: 0.5, blue: 0, alpha: 1)
        context.fill(CGRect(x: 185, y: 20, width: 70, height: 175))
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return bytes as Data
    }

    @MainActor
    func testDeskImportsSealedFilesInOrderAndDoesNotResendOnANewSession() async throws {
        let card = MemberCard(agent: .make(), executor: .zcode)
        let id = card.agent
        let state = try SealedState(SavedState(conversations: [Conversation(agent: id)], members: [card]), root: folder)
        let store = try XCTUnwrap(state.persistence)
        let bytes = try [Self.chart(), Data("inline only".utf8), FixturePDF.make()]
        let urls = try zip(["圖 表.png", "note.txt", "paper.pdf"], bytes).map { try fixture($0, $1).file }
        let imported = AttachmentImporter(persistence: store).addToMessage(urls, existing: [], executor: .zcode)
        XCTAssertTrue(imported.problems.isEmpty)
        XCTAssertEqual(imported.attachments.map(\.kind), [.image, .text, .pdf])
        XCTAssertEqual(try imported.attachments.map { try store.loadAttachment(id: $0.id) }, bytes)
        let runner = ScriptedRunner()
        runner.script = { request in
            if request.prompt.contains("first turn") && !request.options.attachments.isEmpty {
                XCTAssertEqual(try request.options.attachments.map { try Data(contentsOf: $0.file) }, [bytes[0], bytes[2]])
            }
            return "done"
        }
        let activity = ActivityState()
        let desk = try DeskWorkspace(root: folder.appendingPathComponent("desk"), trashSnapshot: { $0 })
        let engine = DeskEngine(state: state, services: DeskServices(runner: runner, workspace: folder, activity: activity,
            report: { _ in }, notify: { _, _ in }), deskWorkspace: desk)
        XCTAssertTrue(engine.submit("first turn", attachments: imported.attachments, to: id))
        for _ in 0..<500 where !activity.isDeskIdle(id) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(activity.isDeskIdle(id))
        let request = try XCTUnwrap(runner.requests.first)
        XCTAssertTrue(request.prompt.contains("inline only"))
        XCTAssertEqual(request.options.attachments.map(\.attachment), imported.attachments.filter { $0.kind != .text })
        XCTAssertEqual(request.options.attachments.count, 2)
        XCTAssertTrue(request.options.attachments.allSatisfy { !FileManager.default.fileExists(atPath: $0.file.path) })
        XCTAssertTrue(engine.submit("next turn", attachments: [], to: id))
        for _ in 0..<500 where !activity.isDeskIdle(id) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(runner.requests.count, 2)
        XCTAssertTrue(try XCTUnwrap(runner.requests.last).options.attachments.isEmpty)
    }

    @MainActor
    func testRoundtableForwardsBothFilesToGLMAndCleansUpAfterCancellation() async throws {
        let glm = MemberCard(agent: .make(), executor: .zcode)
        let other = MemberCard(agent: .claude)
        let cards = [glm, other]
        let state = try SealedState(SavedState(members: cards), root: folder)
        let runner = ScriptedRunner()
        runner.script = { [weak runner] request in
            await runner?.untilCancelled(request.id)
            throw CancellationError()
        }
        let activity = ActivityState()
        let engine = RoundtableEngine(state: state, deliberation: RecordingDeliberation(),
            services: RoundtableServices(runner: runner, workspace: folder, activity: activity))
        let pdf = try fixture("two.pdf", FixturePDF.make())
        let image = try fixture("chart.png", Self.chart())
        let picks = AttachmentImporter(persistence: try XCTUnwrap(state.persistence)).pickMaterial([pdf.file, image.file])
        XCTAssertEqual(picks.files.count, 2)
        _ = try XCTUnwrap(engine.open(title: "Fixture", kind: .review, material: "Read", attachments: [],
            members: cards.map(\.agent), lead: other.agent, peerReview: false, pickedFiles: picks.files))
        defer { engine.stop() }
        for _ in 0..<500 where runner.requests.count < 2 { try await Task.sleep(for: .milliseconds(10)) }
        let files = try XCTUnwrap(runner.requests.first { $0.agent == glm.agent }).options.attachments
        XCTAssertEqual(files.map(\.attachment), picks.files.map(\.attachment))
        XCTAssertEqual(try files.map { try Data(contentsOf: $0.file) }, try [pdf, image].map { try Data(contentsOf: $0.file) })
        engine.stop()
        for _ in 0..<500 where activity.roundtableRunning || files.contains(where: { FileManager.default.fileExists(atPath: $0.file.path) }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(runner.cancellations, Set(runner.requests.map(\.id)))
        XCTAssertFalse(activity.roundtableRunning)
        XCTAssertTrue(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.file.path) })
    }
}
