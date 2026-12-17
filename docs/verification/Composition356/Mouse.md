# #358　點擊後的第一個 ⌘Return

**左右鍵都能解除選字保留，點擊本身也會傳到視窗。** [Claude 複審](https://github.com/GangeWang/AI-Room-Native/pull/358#issuecomment-7791587554)發現，若正式監看漏接滑鼠，原有 19 項測試仍會通過。Codex 在獨立副本重現後，以[兩項新測試](https://github.com/GangeWang/AI-Room-Native/blob/540d38322666b9f9ffacbcd225535762640acf53/macos/Tests/AIROOMNativeTests/CompositionShortcutTests.swift#L582-L615)分別驗證左鍵與右鍵。現在刻意拿掉這兩種事件時，原 19 項仍通過，只有新增的兩項失敗。

Codex 於 2026-12-17 09:38 +08:00 核對 [540d383](https://github.com/GangeWang/AI-Room-Native/commit/540d38322666b9f9ffacbcd225535762640acf53)。相對 Claude 署名的 `8e1ad98`，`macos` 只有一個測試檔變動。環境為 macOS 27.3（26C60）arm64、Xcode 27.0（27A266a）、Apple Swift 6.4、OBS 33.0.3。

## 事件與對照

1. 在隱藏的測試視窗把「稿子３３結尾」第二個「３」標為組字。以 `NSApplication.shared.sendEvent` 送出打字鍵放開（20）。編輯器把標記替換為「你」，此時已無組字標記。
2. **無點擊對照**沿用 `testLocalMonitorRemembersMarkedKeyUpWhenTheIMECommitsBeforeCommand`。送出 Command（55）和 Return（36）時，選單應收到零次，編輯器發布確認稿一次。實測符合。
3. **有點擊**在替換後、按 Command 前，另送一次位於編輯器中央的 `.leftMouseDown` 或 `.rightMouseDown`。兩項測試各自使用新視窗。正式監看器放行後，視窗恰好收到對應的滑鼠事件一次，第一回應者仍是編輯器，視窗未顯示，選單與編輯器發布計數皆為零。
4. 接著按同樣的 ⌘Return。兩項都確認選單收到一次、文字為「稿子３你結尾」、編輯器未額外發布。選單只計算此視窗放行的快捷鍵，不會真的送出對話。

最初用文字欄的滑鼠處理函式計數，隱藏視窗下兩鍵均未到達該處。改用測試專用的 `ShortcutWindow.sendEvent`，在正式監看之後記錄點擊並停下，避開文字拖曳追蹤和右鍵選單。其他事件交回 AppKit。沒有加第二個監看器，也沒有直接呼叫 `filter` 代替派送。

## 本機實測

[逐名清單](cases.tsv)含 1,499 筆 XCTest。相對[上一輪 1,497 筆](https://github.com/GangeWang/AI-Room-Native/blob/5bad1125a7cbeb33e89f20227ab44e9fec824aae/docs/verification/Composition356/cases.tsv)，每一批的既有名稱與結果都相同，新增兩個滑鼠案例。重點、重複、反向與獨立探測不另加進全量。

| 批次 | 結果 |
|---|---|
| Mac 全量 | 1,267 項，1,250 通過、17 預設跳過、0 失敗。Native 344 項全過，Core 923 項含全部跳過 |
| 無畫面 | 231/231 |
| Debug、Release 重點 | 各 105/105 |
| 選字與監看 | 選字 21/21，四項監看測試另起程序跑十輪，共 40/40 |
| SwiftPM 外部用戶端 | Debug、Release 都通過產品與獨立目標的 129 鍵、兩語言檢查 |
| 本機 OBS | 同源副本 1/1，錄影詳見下方 |

17 項需要額外環境或帳號，為 Antigravity 4、指揮官 2、指揮室 1、工作副本 2、模型目錄 2、VTS 1、線上版本 1、ZCode 4。本輪未啟用這些外部測試。Release 和外部用戶端的四處既有 Swift 警告與上輪相同，涉及兩個並行捕捉與兩個未使用的 Git 回傳值。本次修改的測試檔沒有編譯警告。

在 `macos` 目錄重跑下列命令。

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
swift test -j 5 --filter CompositionShortcutTests
for i in {1..10}
do
  swift test --skip-build --filter 'CompositionShortcutTests.testLocalMonitor' || exit 1
done
swift test -j 5
bash Scripts/test-headless.sh
focus='CompositionShortcutTests|DeskInputTests|DraftEditorTests|EditorInteractionTests|LiveStoreTests|LiveOutputCompatibilityTests|ArchitectureBudgetTests'
swift test -j 5 --skip-build --filter "$focus"
swift test -c release -j 5 --filter "$focus"
bash Scripts/test-swiftpm-consumers.sh
bash Scripts/test-swiftpm-consumers.sh release
```

## 反向驗證

[29 組逐項紀錄](mutations.tsv)列出路徑、改動前後的字串、應失敗的完整方法名稱、實際原因及復原結果。三份隔離副本各先比對 403 份檔案的 SHA-256，乾淨狀態各 21/21。三批各用一份副本，每次只改一處。

| 編號 | 故意改壞的地方 | 失敗原因 | 失敗／通過 |
|---|---|---|---|
| C25 | 監看清單移除左右鍵 | 視窗仍收到點擊，隨後選單次數從 1 變 0，編輯器發布次數從 0 變 1 | 左右鍵各失敗，2／19 |
| C26 | 只移除左鍵 | 同 C25，只影響左鍵 | 1／20 |
| C27 | 只移除右鍵 | 同 C25，只影響右鍵 | 1／20 |
| C28 | 兩鍵仍受監看，但不再解除保留 | 舊測試發現快捷鍵回傳空值，兩項新測試的選單及發布次數同 C25 | 3／18 |
| C29 | 解除保留後吞掉滑鼠事件 | 舊測試拿不到原事件，兩項新測試的視窗都收到零次點擊 | 3／18 |

從本提交的乾淨副本進入 `macos`，在 `Sources` 下依表中 `file` 逐次替換唯一的 `original` 為 `replacement`，空欄表示移除，⏎ 表示換行。C01–C18 各跑 `swift test -j 4 --filter "$method"`，其中 `method` 為該列的單一失敗方法。C19–C29 每組跑 `swift test -j 4 --filter CompositionShortcutTests`。逐組確認失敗集合及 XCTest 斷言，編譯錯誤或跳過不算命中。每次換回原檔，核對 SHA-256，再跑整組選字測試。29 組都命中，29 次復原皆 21/21。

## 同一程序的清理檢查

獨立副本額外執行一次 `testMouseMonitorCleanup358`，同一程序左右鍵交替十輪，每次離開後核對原主選單、鍵盤焦點視窗及可見視窗集合。20 次均與進入前相同。這個探測和正式的 21 項分開計數。

<details>
<summary>在倉庫根目錄另建暫存副本重跑</summary>

沿用上方的 Xcode 和 SDK 設定。以下命令只會在暫存副本附加探測。

```bash
set -eo pipefail
scratch="$(mktemp -d)"
git archive 540d38322666b9f9ffacbcd225535762640acf53 macos | tar -x -C "$scratch"
cat >> "$scratch/macos/Tests/AIROOMNativeTests/CompositionShortcutTests.swift" <<'SWIFT'

extension CompositionShortcutTests {
    func testMouseMonitorCleanup358() throws {
        let app = NSApplication.shared
        let menu = app.mainMenu
        let key = app.keyWindow
        func visible() -> Set<ObjectIdentifier> {
            Set(app.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        }
        let before = visible()
        for _ in 0..<10 {
            for button: NSEvent.EventType in [.leftMouseDown, .rightMouseDown] {
                try verifyClickReleasesShortcut(button)
                XCTAssertTrue(app.mainMenu === menu)
                XCTAssertTrue(app.keyWindow === key)
                XCTAssertEqual(visible(), before)
            }
        }
    }
}
SWIFT
swift test --package-path "$scratch/macos" -j 4 --filter CompositionShortcutTests.testMouseMonitorCleanup358
```

</details>

## OBS 與驗證界線

依 [OBS 實錄步驟](README.md#obs-實錄)，在同源隔離副本以 `LiveOBSRecordingCheck.testRealOBSRecordsAndStopsThroughAIROOM` 控制本機 OBS。切換節目場景、背景及字幕均成功。連續兩次停止，工位與直播各取消一次，OBS 日誌錄影開始與停止各一次，無推流。原設定檔與場景集合已還原，測試啟動的 OBS 已退出。

MKV 為 5.250 秒、1920 × 1080 H.264／AAC，ffprobe 核對格式，ffmpeg 完整解碼通過。錄影留在本機，SHA-256 為 `7b0cfb512eaca368487a5e17ce493b0c2b91b05fb7271d6f415e6cb14e096ef6`。未判讀音軌內容。

**靜態檢查**　測試檔 650 行。視窗只觀察滑鼠，選單只觀察放行的快捷鍵，兩者都限於測試。沿用原有清理流程。正式來源樹 `f4fbcf055cfe42fa7bd759bc0024207b7eb7e039` 與 911 相同，未擴充正式介面、Core、WorkbenchModel 或存檔格式。

**範圍**　以上為 Codex 本機實測和靜態檢查。AppKit 收到的是合成按下事件，沒有操作實體鍵鼠、測試文字拖曳或開啟右鍵選單。沒有重跑系統注音、[主持人外觀](Monitor.md)或真實模型，保留正式安裝版 907。Claude 對前版的複審與本次 GitHub CI 另計。
