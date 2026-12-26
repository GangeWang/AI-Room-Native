#if os(Windows)
import AIROOMCore
import AIROOMIdentity
@testable import AIROOMHostKit
import Foundation
import XCTest

@MainActor
final class WindowsSceneTests: XCTestCase {
    func testSceneNameFailureReachesTheHostPageInBothLanguages() async throws {
        for language in [InterfaceLanguage.zhTW, .english] {
            var state = StudioFixture.state(output: OBSSettings.Output.none)
            state.settings.language = language
            let fixture = StudioFixture()
            let bench = try await RoomBench("live", state: state, studio: fixture.studio)
            defer { bench.close() }
            try await bench.call("stage.connectOBS")
            let obs = fixture.studio.obs
            await obs.buildScene(hosts: [("Alice", 8001), ("ALICE", 8002)], topic: "Fixture")
            guard case .failed = obs.sceneStatus else {
                XCTFail("A duplicate reached the scene builder")
                await obs.disconnect()
                continue
            }
            let expected = language == .english ? "distinct display name" : "不同的顯示名稱"
            try await bench.wait("explanation of the conflict") {
                (bench.object("obs")["scene"] as? String ?? "").contains(expected)
            }
            await obs.disconnect()
        }
    }
}
#endif
