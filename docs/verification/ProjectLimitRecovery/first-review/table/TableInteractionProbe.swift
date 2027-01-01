import AppKit
import XCTest
@testable import AIROOMWording
@testable import AIROOMNative

@MainActor
final class TableInteractionProbe: XCTestCase {
    func testOwnerCanClickBoxesAndReadAppKit() throws {
        _ = NSApplication.shared
        let title = "縮減本輪副本"
        let panel = RoundLimitPresentation.Panel(
            title: title,
            message: "目前 4,000 個檔案、4,000 位元組。上限 2,000 個、268,435,456 位元組。\n勾選要另存的變更。備份完成後，新增檔將移出本輪，變大的檔案將還原到本輪開始時的內容。未選項目不動。\n驗收前不會修改原專案。備份位置與檔名對照表（files.json）",
            backup: "/private/sample/round-recovery/41802185-7419-432B-B7EE-25BC53E009AF",
            choices: (0..<4_000).map { "測試資料/level-01/level-02/file-\($0).txt   1 B → 無" },
            uncertain: false, primary: "另存並縮減", secondary: nil, cancel: "取消")
        let ui = RoundLimitConfirmation(panel, language: .zhTW)
        let timer = Timer(timeInterval: 0.4, repeats: false) { _ in
            MainActor.assumeIsolated {
                defer { NSApp.abortModal() }
                let table = ui.table, window = ui.alert.window
                @MainActor func click(_ button: NSButton) {
                    let p = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                    let control = window.contentView?.hitTest(p) as? NSButton
                    XCTAssertTrue(control === button)
                    control?.performClick(nil)
                    let indexes = Array(table.selectedRowIndexes.prefix(10))
                    let count = table.numberOfSelectedRows
                    print("HIT530 first \(indexes) count=\(count)")
                }
                print("GEOM", table.frame, table.visibleRect, table.rows(in: table.visibleRect), table.numberOfRows)
                XCTAssertEqual(table.rows(in: table.visibleRect).location, 0)
                window.contentView?.layoutSubtreeIfNeeded()
                guard let a = table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? RoundLimitCell,
                      let b = table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? RoundLimitCell,
                      let c = table.view(atColumn: 0, row: 4, makeIfNecessary: false) as? RoundLimitCell
                else { XCTFail("no views"); return }
                click(a.box)
                XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 0))
                click(b.box)
                XCTAssertEqual(table.selectedRowIndexes, IndexSet([0, 1]))
                click(a.box)
                XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 1))
                XCTAssertTrue(window.firstResponder === table)
                XCTAssertTrue(c.box.visibleRect.height > 0)
                XCTAssertEqual(table.rows(in: table.visibleRect).location, 0)
                click(ui.selectAllButton)
                XCTAssertEqual(table.numberOfSelectedRows, 4000)
                click(ui.selectAllButton)
                XCTAssertEqual(table.numberOfSelectedRows, 0)
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        ui.alert.layout()
        _ = ui.alert.runModal()
    }
}
