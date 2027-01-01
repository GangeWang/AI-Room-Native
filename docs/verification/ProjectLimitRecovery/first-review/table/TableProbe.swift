import AppKit
import XCTest
@testable import AIROOMWording
@testable import AIROOMNative

@MainActor
final class TableProbe: XCTestCase {
    func testCreateAndLayoutAlert() throws {
        let counts = ProcessInfo.processInfo.environment["AIROOM_ROWS"] ?? "500,1000,1500,2100,3000,4000"
        for n in counts.split(separator: ",").compactMap({ Int($0) }) {
            autoreleasepool {
                let panel = RoundLimitPresentation.Panel(
                    title: "Reduce this round’s working copy",
                    message: "Select changes to set aside.",
                    backup: "/private/sample/round-recovery/41802185-7419-432B-B7EE-25BC53E009AF",
                    choices: (0..<n).map { "測試資料/level-01/level-02/file-\($0).txt   1024 B → absent" },
                    uncertain: false, primary: "Back up and reduce", secondary: nil, cancel: "Cancel")
                let start = ProcessInfo.processInfo.systemUptime
                let ui = RoundLimitConfirmation(panel, language: .english)
                ui.alert.layout()
                ui.alert.window.contentView?.layoutSubtreeIfNeeded()
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                print("TABLE530 rows=\(n) layoutMilliseconds=\(Int((elapsed * 1000).rounded()))")
                XCTAssertNil(ui.alert.window.defaultButtonCell)
                XCTAssertFalse(ui.alert.buttons[1].isEnabled)
            }
        }
    }
}
