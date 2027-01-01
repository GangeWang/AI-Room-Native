import Foundation
import XCTest
@testable import AIROOMCore

final class FilePublicationTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent("publish-\(UUID())")
    private var main: URL { root.appendingPathComponent("state.aesgcm") }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
    }

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var files = [String]()
        var recorded: [String] { lock.withLock { files } }
        func record(_ name: String) { lock.withLock { files.append(name) } }
    }

    func testFinalPublicationFailureRollsBackOnlyNewLinks() throws {
        let good = try LocalStateStore(root: root, protector: BackupTestProtector())
        let oldID = UUID()
        let previous = SavedState(rooms: [TeamRoom(title: "before")])
        try good.save(previous)
        try good.storeAttachment(Data([0]), id: oldID)
        let oldBytes = try Data(contentsOf: main)
        let destination = main
        let recorder = Recorder()
        let materials = ["first.txt", "second.txt"].map {
            PickedMaterial(attachment: ChatAttachment(fileName: $0, kind: .text, mediaType: "text/plain", byteCount: 1),
                           data: Data([1]))
        }
        let names = materials.map { $0.attachment.id.uuidString + ".aesgcm" }
        let failing = try LocalStateStore(root: root, protector: BackupTestProtector(), publish: { source, target in
            recorder.record(target.lastPathComponent)
            let fm = FileManager.default
            let mode = try fm.attributesOfItem(atPath: source.path)[.posixPermissions] as? NSNumber
            XCTAssertEqual(mode?.intValue, 0o600)
            if target == destination {
                let dir = destination.deletingLastPathComponent().appendingPathComponent("attachments")
                XCTAssertTrue(names.allSatisfy { fm.fileExists(atPath: dir.appendingPathComponent($0).path) })
                throw CocoaError(.fileWriteNoPermission)
            }
            // The first three destinations are new files inside the isolated staging directory.
            try fm.moveItem(at: source, to: target)
        }) { url in
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        XCTAssertThrowsError(try failing.save(SavedState(), adding: materials)) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertEqual(recorder.recorded, ["state.aesgcm"] + names + ["state.aesgcm"])
        XCTAssertEqual(try Data(contentsOf: main), oldBytes)
        XCTAssertEqual(try good.attachmentIDs(), [oldID])
        XCTAssertEqual(try good.loadAttachment(id: oldID), Data([0]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(),
                       expectedAfterMaterialLock(["attachments", "state.aesgcm"]))
        XCTAssertEqual(try good.load(), previous)
    }

    func testPermissionFailureStopsBeforePublishAndPreservesDestination() throws {
        let good = try LocalStateStore(root: root, protector: BackupTestProtector())
        try good.save(SavedState())
        let original = try Data(contentsOf: main)
        let failing = try LocalStateStore(root: root, protector: BackupTestProtector(), publish: { _, _ in
            XCTFail("Publication ran before permissions were established")
        }) { _ in throw CocoaError(.fileWriteNoPermission) }
        XCTAssertThrowsError(try failing.save(SavedState())) {
            XCTAssertEqual(($0 as? CocoaError)?.code, .fileWriteNoPermission)
        }
        XCTAssertEqual(try Data(contentsOf: main), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(),
                       expectedAfterMaterialLock(["state.aesgcm"]))
    }
}
