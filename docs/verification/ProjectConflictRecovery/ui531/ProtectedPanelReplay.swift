import AppKit
import XCTest
@testable import AIROOMWording
@testable import AIROOMNative

@MainActor
final class ProtectedPanelReplay: XCTestCase {
    func testMissingProposalNeverAuthorizesEitherAction() throws {
        // Mac doesn't produce the Windows metadata condition. Send the
        // same presentation that the host creates when file protections block both choices.
        let panel = RoundLimitPresentation.Panel(title: "要用哪個版本續做？",
            message: "檔案標記或權限不相容，無法將本輪版本複製到任務。\n請先核對備份及檔案保護，取消後可重試。",
            backup: "/private/sample/round-recovery/abc",
            choices: ["[衝突] \"變更.txt\"   本輪 3 B   任務起點 1 B   提案 2 B"],
            uncertain: true, primary: "以本輪版本續做", secondary: nil, cancel: "取消",
            conflicted: true, canUseRound: false)
        let ui = RoundLimitConfirmation(panel, language: .zhTW)
        ui.alert.layout()
        XCTAssertEqual(ui.alert.buttons.map(\.title), ["取消", "以本輪版本續做"])
        XCTAssertEqual(ui.alert.buttons.filter(\.isEnabled).map(\.title), ["取消"])
        XCTAssertNil(ui.answer(.alertSecondButtonReturn))
        XCTAssertNil(ui.answer(.alertThirdButtonReturn))
        XCTAssertNil(ui.selectAllButton.superview)
        let timer = Timer(timeInterval: 0.35, repeats: false) { _ in
            MainActor.assumeIsolated {
                let window = ui.alert.window
                XCTAssertTrue(window.isVisible)
                let buttons = ui.alert.buttons
                let cancel = buttons[0].convert(buttons[0].bounds, to: nil)
                let primary = buttons[1].convert(buttons[1].bounds, to: nil)
                XCTAssertFalse(cancel.intersects(primary))
                XCTAssertEqual((ui.backup.documentView as? NSTextView)?.string, panel.backup)
                print("APPKIT531P window=\(window.frame.size) cancel=\(cancel) primary=\(primary) enabled=\(buttons.filter(\.isEnabled).map(\.title))")
                buttons[0].performClick(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        XCTAssertNil(ui.answer(ui.alert.runModal()))
    }
}
