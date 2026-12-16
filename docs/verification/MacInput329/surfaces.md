# 補充驗證中英文畫面

這是隔離副本的額外測試。從倉庫根目錄執行以下命令，用本檔的 Swift 區塊在新目錄增加 SurfaceCheck335.swift 並輸出測試圖。僅使用合成資料及替身。需要登入 Mac 桌面，不用連線到模型。

```bash
work="$(mktemp -d)"
git archive 48fa0ec macos | tar -xf - -C "$work"
awk '/^```swift$/ { emit=1; next } /^```$/ { emit=0 } emit' docs/verification/MacInput329/surfaces.md > "$work/macos/Tests/AIROOMNativeTests/SurfaceCheck335.swift"
mkdir "$work/pages"
cd "$work/macos"
OUT335="$work/pages" swift test -j 4 --filter SurfaceCheck335
```

Codex 在 48fa0ec 的程式樹渲染繁中和英文兩種語言。排程頁分已儲存、等待還原、暫存、已恢復，另各一張參考圖畫面，共十張。測試確認狀態提示是否出現，兩張預覽各有 1,234 個取樣點符合藍色色域，關閉後無新增附件，沒有發出模型請求。

第一輪使用動態系統色做測資，AppKit 未能解析像素顏色。改成指定 RGB 並檢查原圖及預覽以後才計通過。抽看排程頁的中文暫存、英文等待狀態及畫圖縮圖。離屏擷取部分原生按鈕只顯示底色，沒有驗證真人點選、所有標籤或可存取性。這些留待 #236。

```swift
import AppKit
import SwiftUI
import XCTest
@testable import AIROOMCore
@testable import AIROOMNative

@MainActor
final class SurfaceCheck335: XCTestCase {
    private func snap<V: View>(_ body: V, _ model: WorkbenchModel, _ name: String, _ size: CGSize) async throws {
        let folder = URL(fileURLWithPath: try XCTUnwrap(ProcessInfo.processInfo.environment["OUT335"]))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = NSHostingView(rootView: body.environmentObject(model))
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(240))
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let data = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(data.count, 2_000)
        try data.write(to: folder.appendingPathComponent(name + ".png"))
        if name.hasSuffix("-picker") {
            var blue = 0
            for y in stride(from: 0, to: rep.pixelsHigh, by: 4) {
                for x in stride(from: 0, to: rep.pixelsWide / 6, by: 4) {
                    if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                       c.alphaComponent > 0.8 && c.blueComponent > 0.85 && c.redComponent < 0.3 && c.greenComponent < 0.45 { blue += 1 }
                }
            }
            print("BLUE335", name, blue)
            XCTAssertGreaterThan(blue, 120)
        }
        print("PAGE335",name,Int(view.bounds.width),Int(view.bounds.height))
    }

    func testScheduleAndPictureSheet() async throws {
        _ = NSApplication.shared
        for language in InterfaceLanguage.allCases {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("surface-335-\(UUID())")
            defer { try? FileManager.default.removeItem(at: dir) }
            let disk = try LocalStateStore(root: dir, protector: TestStateProtector())
            let item = ScheduledActivity(name: "QA Tea", action: .reminder, text: "Green", hour: 12, minute: 0)
            var saved = SavedState(rooms:[TeamRoom(title: "QA", participants: [.codex])], schedules: [item])
            saved.settings.language = language
            try disk.save(saved)
            let runner = FakeCLIRunner([:])
            let model = WorkbenchModel(store: disk, startsBackgroundWork: false, runner: runner,
                                       quotaReader: FakeQuotaReader(result: AccountQuota(agent: .claude,windows: [])))
            for _ in 0..<400 where !model.stateLoaded { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(model.storage,.saved)
            let backup = try disk.backup()
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 20, bitsPerSample: 8,
                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            for x in 0..<20 { for y in 0..<20 { rep.setColor(NSColor(deviceRed: 0.1, green: 0.23, blue: 1, alpha: 1), atX: x, y: y) } }
            XCTAssertGreaterThan(try XCTUnwrap(rep.colorAt(x: 7, y: 7)).blueComponent, 0.9)
            let file = dir.appendingPathComponent("synthetic.png")
            try XCTUnwrap(rep.representation(using:.png,properties:[:])).write(to:file)
            let ref = try XCTUnwrap(model.lounge.imageGeneration.pickImageReference(file))
            try await snap(ImageRequestSheet(store: model.lounge, target: model.lounge.draftGeneration,
                         text: "QA", references: [ref]), model, language.rawValue+"-picker", CGSize(width: 560, height: 380))
            XCTAssertThrowsError(try disk.loadAttachment(id: ref.id))
            let broken = dir.appendingPathComponent("state.aesgcm")
            for stage in ["saved","pending","memory","restored"] {
                switch stage {
                case "pending":
                    try Data("broken".utf8).write(to:broken)
                    model.restore(from:backup)
                    XCTAssertEqual(model.storage,.unavailable)
                case "memory": model.cancelUnverifiedRestore(); XCTAssertEqual(model.storage,.memoryOnly)
                case "restored": model.restore(from:backup);model.confirmUnverifiedRestore();XCTAssertEqual(model.storage,.saved)
                default: break
                }
                let page = AutomationView(store:model.automation)
                XCTAssertEqual(page.storageNotice == nil, model.storage == .saved)
                try await snap(page, model,language.rawValue+"-"+stage, CGSize(width: 860, height: 690))
            }
            XCTAssertTrue(runner.requests.isEmpty)
        }
    }
}
```
