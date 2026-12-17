# #358　選字事件監看與主持人欄複驗

Codex 於 2026-12-17 08:55 +08:00 核對 [a33ef03](https://github.com/GangeWang/AI-Room-Native/commit/a33ef0370ce42ad74b5e17f3eb8c4d3f8905ecaf)。相對 [Claude 審查的 26e4199](https://github.com/GangeWang/AI-Room-Native/pull/358#issuecomment-7777778309)，`macos` 下只改 [CompositionShortcutTests.swift](../../../macos/Tests/AIROOMNativeTests/CompositionShortcutTests.swift)。正式來源和 911 相同。測試環境為 macOS 27.3（26C60）arm64、Xcode 27.0（27A266a）、Swift 6.4、OBS 33.0.3。

**驗證結果**　直接放行正式監看收到的事件後，原有 17 項都通過，兩項新測試都失敗。還原後 19/19 通過。若仍呼叫過濾函式、卻一律放行原事件，兩項也都會失敗。

## 為什麼要經過 AppKit

舊測試的 `route` 直接呼叫 `filter`，能確認按鍵處理和 SwiftUI 的提交行為。正式註冊的監看器若漏掉某一種事件，這個入口仍會收到測試手動送來的事件。新測試用 `NSApplication.shared.sendEvent` 派送合成按鍵，經過正式註冊的本機監看器，以測試程序的暫時選單計算放行的 ⌘Return，並獨立核對編輯器的文字、發布內容和次數。

- `testLocalMonitorInterceptsOnlyTheComposingShortcutAndDetaches` 先按 Command，再讓輸入法提交，最後按 Return。組字從「稿子３３結尾」的第二個「３」變成「你」。第一次選單收到零次，保留「稿子３你結尾」並發布一次。完整放開再按，選單收到一次，沒有重複發布。解除監看後重新標記「注音ㄋㄧ」，再送快捷鍵可以到達選單，組字仍在。
- `testLocalMonitorRemembersMarkedKeyUpWhenTheIMECommitsBeforeCommand` 先讓打字鍵在組字中放開，輸入法提交之後才送 Command 與 Return。此時已無組字標記，仍應攔截，完整保留並只發布一次。

測試視窗不必取得系統鍵盤焦點。最初試過直接觀察視窗事件，正常放行也收不到。另一種試法加入第二個監看器，七輪中曾因順序不同而誤報，已捨棄。現在只計同一測試視窗的快捷鍵，使用同步主執行緒區塊並在退出時還原原選單、解除監看與關閉視窗。選單計數證明 AppKit 是否繼續傳遞按鍵。發言筆數與實際文字另見 [911 的八組實機對照](delivery.tsv)。

## 本機重跑

在 `macos` 目錄指定完整 Xcode，依序重跑下列命令。完整逐名清單見 [cases.tsv](https://github.com/GangeWang/AI-Room-Native/blob/5bad1125a7cbeb33e89f20227ab44e9fec824aae/docs/verification/Composition356/cases.tsv)。重點測試和重複執行均不加進全量。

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

| 驗證 | 本機結果 |
|---|---|
| Mac 全量 | 1,265 項，1,248 通過、17 原有跳過、0 失敗 |
| 無畫面重播 | 231/231 |
| Debug、Release 重點 | 各 103/103 |
| 新增兩項 | 另起測試程序重跑十輪，20/20 |
| SwiftPM 外部用戶端 | Debug、Release 都通過，兩種語言、129 個鍵、產品和獨立目標 |
| 實際 OBS | 同源隔離副本 1/1，完整解碼、還原及關閉通過 |

與上一版[測試表](https://github.com/GangeWang/AI-Room-Native/blob/26e4199b93a7223c01a0f43dcce325999675b369/docs/verification/Composition356/cases.tsv)逐欄比對，原有結果沒有差異。完整表含 1,497 個具名 XCTest。17 筆跳過的外部環境及帳號測試仍和 [911 的分項說明](README.md#可重跑的測試)相同。本次未連線真實模型、重做真人鍵盤或其他輸入法測試，未更動正式安裝的 907。

## 反向驗證

在兩份隔離副本先比對 403 份追蹤檔的 SHA-256。逐列按 [mutations.tsv](https://github.com/GangeWang/AI-Room-Native/blob/5bad1125a7cbeb33e89f20227ab44e9fec824aae/docs/verification/Composition356/mutations.tsv) 的 `file` 在 `macos/Sources` 下替換唯一的 `original`。空欄表示移除，⏎ 表示換行。C01–C18 在各自副本執行 `swift test -j 4 --filter "$method"`，逐一確認指定斷言失敗。C19–C24 每次都跑 `swift test -j 4 --filter CompositionShortcutTests`，以完整 19 項驗證影響範圍。每次復原原檔、核對雜湊後重跑整組，24 次均 19/19。編譯失敗不列為命中。

| 編號 | 刻意改動 | 觀察到的失敗 | 其他測試通過 |
|---|---|---|---:|
| C19 | 回呼直接回傳原事件 | 兩種順序都漏攔，選單收到第一次按鍵，確認稿未發布 | 17 |
| C20 | 遮罩去掉 flagsChanged | 在 Command 後提交的路徑漏攔 | 18 |
| C21 | 遮罩去掉 keyUp | 在 Command 前提交的路徑漏攔 | 18 |
| C22 | 遮罩去掉 keyDown | 兩種順序都收不到 Return，均漏攔 | 17 |
| C23 | 呼叫 filter 卻忽略回傳結果 | 兩種順序都有發布確認稿，選單卻也收到第一次按鍵 | 17 |
| C24 | 略過已掛載欄位的無參數 detach | 卸載後仍吞鍵、清掉組字並再次發布 | 18 |

## 主持人輸入欄

在隔離副本，同一個 `LiveStore` 和本機替身分別掛載 907 與 911 的 `LiveRoomView`。舊畫面取自 `c02fd33`，僅改名以便同時比較。以繁中、英文 × 淺色、深色 × 760、1,100 pt 寬（高 770 pt）× 空白、填入「QAimeHost３ 你好」得到 16 對輸入區。每次核對主持人、觀眾暱稱與留言欄的幾何位置、字級及基線，並以 AppKit 渲染底部區域。

- [16 組量測和 PNG 雜湊](appearance.tsv)全部逐位元組相同。48 對欄位的位置、寬高、字級與基線均一致，無交疊。主持人欄高 24 pt、字級 13 pt、首行基線距頂 17 pt。系統回報字型名稱從 `.SFNS-Regular` 變為 `.AppleSystemUIFont`，本機成對輸出的像素沒有差異。
- 另回看 907 及 911 正式安裝時的深色畫面，並看過 911 的聚焦與「你」組字畫面。沒有看到欄位、焦點外框、文字或按鈕裁切。這些來自先前實機驗收。16 組逐位元組比對只適用於本輪同機渲染的輸入區，不表示兩次正式版截圖整張相同或跨系統雜湊會固定。

以下為本機渲染的 911 輸入區，兩組對應的 907 圖檔都與其相同。

![繁中、深色、寬 1100 pt、空白主持人欄](host-empty.png)

![英文、淺色、寬 760 pt、含中英文的主持人欄](host-filled.png)

### 重跑外觀對照

在本 PR 的倉庫根目錄執行。這個[額外測試](HostAppearance.swift)只附加到暫存副本，沿用同檔案內的私有 fixture，不計入 Mac 全量。完成後 `$HOST_VISUAL_TEST` 會保留兩版的 PNG 和 96 列量測資料。相同組合各自核對兩版，跨機器不要求相同雜湊。已另在乾淨副本重跑此程序，欄位量測表與第一輪一致，16 對圖均通過。

```bash
set -eo pipefail
scratch="$(mktemp -d)"
git archive a33ef03 macos | tar -x -C "$scratch"
git show c02fd33:macos/Sources/AIROOMNative/LiveRoomView.swift \
  | sed 's/struct LiveRoomView:/struct PriorLiveRoomView:/' \
  > "$scratch/macos/Sources/AIROOMNative/PriorLiveRoomView.swift"
cat docs/verification/Composition356/HostAppearance.swift \
  >> "$scratch/macos/Tests/AIROOMNativeTests/CompositionShortcutTests.swift"
export HOST_VISUAL_TEST="$scratch/screens"
mkdir "$HOST_VISUAL_TEST"
echo "$HOST_VISUAL_TEST"
swift test --package-path "$scratch/macos" -j 4 --filter CompositionShortcutTests.testAppearance358
cd "$HOST_VISUAL_TEST"
for old in 907-*.png
do
  cmp "$old" "911-${old#907-}"
done
```

## OBS 及範圍

按[本機實錄流程](README.md#obs-實錄)，以獨立副本的 `LiveOBSRecordingCheck` 由 AI Room 啟動與停止本機錄影。OBS 33.0.3 的節目場景、背景和字幕均更新，連續兩次停止只取消工位與直播各一次。OBS 日誌的錄影開始與結束各一次，無推流。1920 × 1080 H.264／AAC，5.317 秒，完整解碼後確認原設定及場景集合還原、程序退出。錄影留本機，SHA-256 為 `e179d75e3514c32a8468546e67c02753436c8d8fa7cdae6be0eddf2b8a827227`。

本輪產品來源未變。測試新增的選單只負責觀察放行事件，沒有擴大正式介面，也沒有變更 Core、WorkbenchModel 或儲存格式。測試檔 602 行。以上是 Codex 本機結果，Claude 的原始探測、後續複審和 GitHub CI 分開計算。
