import AIROOMCore
import AIROOMWindowsStorage
import Foundation
import XCTest

final class WindowsStageTransferTests: XCTestCase {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("stage-transfer-\(UUID())", isDirectory: true)
    private let password = "synthetic portable export"
    private let crypto = WindowsExportCryptography()

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    private func store() throws -> LocalStateStore {
        try LocalStateStore(root: directory, protector: DeviceKeyProtector(root: directory), exportCrypto: crypto)
    }

    private func example() -> SavedState {
        var state = SavedState()
        state.liveStage.obs = OBSSettings(enabled: true, port: 4567, password: "synthetic-obs", output: .streamAndRecord, notes: false)
        state.liveStage.speechEnabled = true
        state.liveStage.vtsEnabled = true
        for agent in [.claude, .codex] as [MemberID] {
            state.liveStage.updateCharacter(agent) {
                $0.vtsToken = "synthetic-\(agent.rawValue)"
                $0.vtsModelID = "sample-model"
                $0.pitch = 1.35
            }
        }
        return state
    }

    private func checkTransfer(_ copy: LiveStageSettings) {
        XCTAssertFalse(copy.obs.enabled)
        XCTAssertTrue(copy.obs.password.isEmpty)
        XCTAssertEqual(copy.obs.output, .none)
        XCTAssertFalse(copy.vtsEnabled)
        XCTAssertTrue(copy.characters.allSatisfy { $0.vtsToken.isEmpty })
        XCTAssertTrue(copy.speechEnabled)
        XCTAssertEqual(copy.obs.port, 4567)
        XCTAssertFalse(copy.obs.notes)
        XCTAssertEqual(copy.character(.codex).vtsModelID, "sample-model")
        XCTAssertEqual(copy.character(.claude).pitch, 1.35)
    }

    func testExportLeavesLocalStudioIntactAndDoesNotCarryItsAccess() throws {
        let local = try store()
        let state = example()
        try local.save(state)
        let bytes = try local.exportPortable(password: password, rounds: 10_000)
        let decoded = try PortableExportCodec.open(bytes, password: password, using: crypto)
        checkTransfer(decoded.state.liveStage)
        XCTAssertEqual(try local.load().liveStage, state.liveStage)
    }

    func testImportIgnoresStudioAccessEvenFromAnOlderExportAndLocalRollbackRetainsIt() throws {
        let local = try store()
        let prior = example()
        try local.save(prior)
        let backup = try local.backup()
        let imported = try local.importPortable(PortableExport(state: prior, attachments: [:]))
        checkTransfer(imported.liveStage)
        checkTransfer(try local.load().liveStage)
        let restored = try local.restore(from: backup)
        XCTAssertEqual(restored.liveStage, prior.liveStage)
    }
}
