import Foundation
import XCTest
import AIROOMCore
#if canImport(AIROOMPresentation)
import AIROOMPresentation
#endif

/// The same input and expected strings run on both sides of the target move.
final class CatalogCompatibilityTests: XCTestCase {
    func testAllCatalogEntriesKeepTheirChineseAndEnglishText() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("core/Tests/Fixtures/interface-279.json")
        let expected = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
        XCTAssertEqual(expected.count, 129)
        for (key, english) in expected {
            XCTAssertEqual(LocalizedUI.text(key, language: .zhTW), key)
            XCTAssertEqual(LocalizedUI.text(key, language: .english), english, key)
        }
    }

    func testUnknownMessagesAndUserTextAreReturnedVerbatim() {
        for language in [InterfaceLanguage.zhTW, .english] {
            for value in ["", "未知訊息", "Tea / 🍵\nSecond", "你 ", "已停止", "你已停止討論。"] {
                XCTAssertEqual(LocalizedUI.text(value, language: language), value)
            }
        }
    }

    func testAllProjectPhasesAndFileChangesRemainBilingual() {
        let phases: [(ProjectPhase, String, String)] = [
            (.draft, "草稿", "Draft"), (.executing, "執行中", "Running"),
            (.reviewing, "待驗收", "Review"), (.accepted, "已套用", "Applied"),
            (.rejected, "已駁回", "Rejected"), (.failed, "失敗", "Failed")
        ]
        for (phase, chinese, english) in phases {
            XCTAssertEqual(LocalizedUI.phase(phase, language: .zhTW), chinese)
            XCTAssertEqual(LocalizedUI.phase(phase, language: .english), english)
        }
        let changes: [(ChangeKind, String, String)] = [
            (.added, "新增", "Added"), (.modified, "修改", "Modified"), (.deleted, "刪除", "Deleted")
        ]
        for (change, chinese, english) in changes {
            XCTAssertEqual(LocalizedUI.change(change, language: .zhTW), chinese)
            XCTAssertEqual(LocalizedUI.change(change, language: .english), english)
        }
    }
}
