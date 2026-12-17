# #356　選字時的第一次 ⌘Return 留稿

**[PR #358 左右鍵補測](Mouse.md)**　經由正式事件監看，驗證點擊會解除選字保留且傳到視窗。全量 1,267 項、無畫面 231 項、反向 29 組，另驗證 OBS 實錄與還原。

**[前一輪鍵盤監看與外觀](Monitor.md)**　針對 Claude 指出的事件監看缺口，新增兩項 AppKit 測試。全量 1,265 項、無畫面 231 項、反向 24 組，另附主持人輸入區 16 組外觀對照。下文保留 911 當時的結果與清單。

Codex 本機驗證，2026-12-16 23:57 +08:00。以 [907 的時序紀錄](https://github.com/GangeWang/AI-Room-Native/blob/548aa68901ddb53c9da13188d8691b52c9a7d093/docs/verification/MacFinalA/IME.md)作對照。此處只驗 [#356](https://github.com/GangeWang/AI-Room-Native/issues/356) 的行為變更，保留原來的 907 驗收結果。

| 範圍 | 版本與結果 |
|---|---|
| 基線 | `c02fd334a3d95e64f84e9c8fc8772920bfecc701`，0.5.1（907）。工位 12 次快捷鍵中 m3、p4、p7 共三次送出 |
| 第一次修正 | `5b7021e`（908）。工位 p6 仍送出，不能交付。另以後續版本重跑 |
| 第二次修正 | `83856b2`（909）。工位與茶歇室通過。直播主持人一則發言有重複尾字，已另補回歸測試 |
| 第三次修正 | `6b47eef`（910）。同步回填通過，但實機主持人欄仍有一筆尾字重複 |
| 本次 | `0812fc150e64293b941ec49c390e60fde7bc39a0`（911），`macos` 目錄 Git tree `7fe2590d89a838314d0961ad3ae6b5cd79ca1c2f`，403 份追蹤檔逐檔核對 SHA-256 |
| 主機 | macOS 27.3（26C60）arm64、Xcode 27.0（27A266a）、Swift 6.4、系統注音、OBS 33.0.3 |

**驗收結論**　911 在以下八組操作都只於第二次送出一則完整發言。12 筆工位選字快捷鍵與先前確實會送出的 3 筆原稿均未提早發送。已退出隔離 App、恢復原先 ABC 輸入來源並還原 907。嚴格驗簽、41 個檔案的 SHA-256 及正式加密狀態檔的比對都通過。911 仍待獨立複驗。

## 修正依據

沿用 #320 的觀察與 #357 的對照。按下 Command 時輸入法可能先提交組字，Return 抵達時畫面上的按鈕已能送出。第一次修正從 Command 修飾鍵事件開始保留組字狀態。908 仍出現 p6，於是另用未交付的隔離診斷包記錄事件順序。兩次觀察到取消標記的回呼早於本機收到 Command 約 6.6、9.5 ms，其中後一次在回呼中讀系統修飾鍵也還沒有 Command。這些是診斷包的取樣，不能回推每筆歷史操作的事件時間。

909 在同一視窗與焦點編輯器記住最後一次打字鍵抬起時是否仍在組字。若仍有標記或這次手勢已被保留，第一次 ⌘Return 只確認文字並保留草稿。明確的其他按鍵、點擊、換稿、失焦或放開 Command 會解除保留。若輸入法自行提交且沒有可觀察的獨立確認動作，會保守地多留一次草稿。沒有依時間長短猜測使用者意圖。

909 的主持人草稿是 `QAimeHost３`，第一次快捷鍵後仍是一個「３」，第二次只送出一則，但發言是 `QAimeHost３３`。原 XCUITest 只斷言欄位有保留和清空，顯示通過。逐筆檢查畫面與發言全文才抓到差異。後續以自訂 `NSTextInputContext` 重現一種會導致同樣結果的順序。結束轉換時回填最後一字，若組字範圍已清除，回填會變成新增。910 先通知輸入法結束轉換，必要時才取消剩餘標記。這個重現能證明程式有此風險，不能證明當時系統注音內部一定走了同一路徑。

910 在同樣草稿上仍重現一次。另以隔離診斷包取樣，確認也有在 Command 事件到達前約 26 ms 就完成提交的路徑。此時編輯器已無組字範圍，原檢查直接略過結束轉換與同步草稿。911 對已保留的選字手勢一律通知輸入法結束轉換，然後同步編輯器。普通快捷鍵不走這段。沒有對字串做去重。診斷版的事件與多字的兩筆來自不同取樣，無法據此斷定所有輸入法的內部成因。

## 可重跑的測試

在乾淨的 0812fc1 進入 `macos`，使用完整 Xcode。下方是等效重跑步驟，重點組是全量的子集。

```bash
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
focus='CompositionShortcutTests|DeskInputTests|DraftEditorTests|EditorInteractionTests|LiveStoreTests|LiveOutputCompatibilityTests|ArchitectureBudgetTests'
swift test -j 5 --filter "$focus"
swift test --skip-build
bash Scripts/test-headless.sh
swift test -c release -j 5 --filter "$focus"
./Scripts/package-app.sh
```

[逐項結果](https://github.com/GangeWang/AI-Room-Native/blob/26e4199b93a7223c01a0f43dcce325999675b369/docs/verification/Composition356/cases.tsv)以完整 XCTest 名稱對照 907 的兩套預設結果。橫線代表未排入該欄。Swift Testing 的額外 0 項沒有計入。

| 批次 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| Mac 全量 | 1,246 | 17 | 0 |
| 獨立無畫面 | 231 | 0 | 0 |
| 重點 Debug、Release | 各 101 | 0 | 0 |
| 同源隔離副本與真實 OBS | 1 | 0 | 0 |

907 原有的 1,246 + 231 筆結果逐一相同。新增的 17 筆皆為 [CompositionShortcutTests](../../../macos/Tests/AIROOMNativeTests/CompositionShortcutTests.swift)。17 筆預設跳過是外部帳號和環境測試，含 Antigravity 4、指揮官 2、指揮室 1、工作副本 2、模型目錄 2、VTS 1、線上版本 1、ZCode 4。此次只用合成資料和本機替身驗輸入欄，沒有沿用 907 另外補跑的數字，也沒有使用 ZCode。

### 先重現再修正

- 在 907 掛載實際工位、茶歇室與直播畫面，以替身接收請求。給草稿「第一版」，標出組字、按下 Command、改成「確認的稿子３」，等 100 ms 讓畫面更新後才送 Return。舊路徑三個測試都觀察到提前送出和稿件被清空。最初嘗試直接向無鍵盤焦點的 XCTest 視窗送 NSApp 事件沒有觸發快捷鍵，未採用該結果。正式斷言使用掛載欄位的事件過濾器再進入視窗快捷鍵，沒有把這當作真實輸入法。
- 當主持人原生編輯器仍有標記，介面狀態可能還沒更新。第一次只靠介面狀態會送出「第一版」，加上原生欄位即時檢查後，首批 11/11 通過。另以系統注音測出 908 的 p6。
- 在 908 只加四個測試，模擬打字鍵抬起時仍有標記、之後提交文字，100 ms 後才收到 Command。三個輸入欄的留稿斷言都失敗，有獨立 Return 確認的對照通過。修正後 15/15 都通過。
- 以舊順序只加 `testFinalInputMethodCommitReplacesOnlyTheMarkedRange`。正文「稿子３結尾」在中間組另一個「３」，輸入法結束轉換時以未指定取代範圍回填。舊版編輯器及已發布草稿都變成「稿子３３３結尾」，兩個斷言失敗。調整後保留「稿子３３結尾」，確認只有一次回填、沒有剩餘組字、下一次快捷鍵照常通過。整組 16/16 通過。
- 在 910 加入提前解除標記後仍須結束轉換、同步確認稿的測試。舊版的轉換未結束，測試欄位沒有收到同步通知。保留上一筆回填測試作對照。修正後 17/17 通過。
- [18 次反向驗證](https://github.com/GangeWang/AI-Room-Native/blob/26e4199b93a7223c01a0f43dcce325999675b369/docs/verification/Composition356/mutations.tsv)每列記錄替換內容、失敗的測試與原因、還原後結果。以本次 `macos` 的獨立副本先跑 `swift test -j 4 --filter CompositionShortcutTests`。逐列在 `Sources` 下指定檔案替換唯一的 original 為 replacement，空欄代表刪除，⏎ 代表換行。用 `swift test -j 4 --filter "$method"` 跑 failing test 所列方法。每次都只有指定測試失敗，還原原檔、核對 SHA-256 後重跑整組，每次 17/17 通過。

第 18 項獨立重跑。第一份腳本把換行誤作字面上的反斜線和 n，編譯失敗，該次排除。修正腳本後另用同一批核對過的檔案，先確認 17/17，再看到指定測試的待結束轉換與空字串兩個斷言失敗，復原後 17/17。表中只列有效的反向結果。

## 在正式安裝位置驗證

暫存原件前先比對 907 的清單、簽章與版本。每次只啟動一份已驗證的安裝包，使用隔離主目錄和合成帳號 QA356。兩個 CLI 替身只在本機回覆固定文字，記錄請求計數、時間、字數及預設測試標記。關閉自動閒聊、排程、真實模型、語音、VTS、OBS 與更新檢查。直播間僅開文字對談，OBS 另測。

1. 在安裝版聚焦合成文字欄。XCUITest 以已執行中的 bundle 與 PID 附加，確認視窗、焦點及草稿後才送鍵。記下輸入來源，以 TIS 切到 `com.apple.inputmethod.TCIM.Zhuyin`，完成後還原比對。以下使用系統注音搭配兩種合成按鍵工具，不能推算真人誤觸率。
2. 工位兩批沿用 [907 的 14 筆條件](https://github.com/GangeWang/AI-Room-Native/blob/548aa68901ddb53c9da13188d8691b52c9a7d093/docs/verification/MacFinalA/IME.md#最小重跑步驟)。XCUITest 先切換系統注音。每批先放入 QAimeDesk，其他筆由 Computer Use 全選並貼入全形 ｍ１ 至 ｍ５ 或 ｐ１ 至 ｐ７，暫停 160 ms。每次以桌面按鍵逐鍵按 s、u、3，各等 130 ms，實際組成「你」。先確認草稿全文、焦點及「先完成選字」停用狀態。m0、p0 不按鍵，每 400 ms 取樣七次。其餘兩批各多等 0、0.32、1.6、0、0.32 秒及 1.6、1.6、0、3.8、1.6、0.32、0 秒。有等待的再核對狀態後送一次 ⌘Return，一秒後讀取畫面並以 Escape 結束。實際毫秒值從送完三個字鍵及其等待起算，包含介面查詢開銷。
3. XCUITest 各欄雙次確認用表列草稿去掉最後一個「３」作前綴，s、u、3 各等 180 ms，記錄按鍵前的可見值。以 `app.typeKey(.return, modifierFlags: .command)` 送一次，等 80 ms 即開始讀取，確認原欄有焦點、內容相同且發言區沒有該測試文字。讀完後另等 720 ms。再按一次等 1.25 秒，確認原欄清空，逐字比對唯一新增的發言。茶歇室和直播只計該使用者或主持人的發言，兩位替身會自行接話，不能拿整場請求數代替。直播顯示成功提示時，無障礙資料可能附帶 Disabled 狀態，只比對 value。

## 工位的時序和原始測資

- [中文 14 筆](timing-zh.tsv)中，m0、p0 各七次取樣都維持選字、沒有送出。其餘 12 筆均從「先完成選字」變成可傳送，保留完全相同的文字。兩批開始與結束時本機替身計數皆為 44。表中的 -1 表示只觀察，不按鍵。
- [三筆原稿](originals.tsv)另用 XCUITest 確認 907 實際誤送的 m3、p4、p7。先放入全形前綴，在注音下用 `app.typeKey` 依次送 s、u、3，各等 130 ms。核對焦點、選字中及最後文字與 907 相同，依序多等 1.6、3.8、0 秒後送一次 ⌘Return，等 80 ms 開始讀取。三次均留稿、解除標記、本機替身各零收件。
- 兩種資料分開計算。XCUITest 的原值以全形數字結尾，桌面逐鍵輸入得到「你」。911 沒有整批照搬 907 的全形字串。這次刻意更換操作方式並保留所有原先的等待條件，另逐一重試三筆實際收件的原字串。
- 精確時間欄只用來描述本機取樣。XCUITest 和桌面操作都含系統排程、等候畫面和查詢成本，不是硬體事件時間。

## 911 的雙按與其他操作

[八組前後對照](delivery.tsv)（XCUITest 五組，桌面逐鍵三組）逐欄列出可見值、符合測試標記的發言筆數和發言原文。送鍵前後不採用輸入欄以外的重複標題。每組的第一次都是零發言、保留完整草稿，第二次都是清空、只新增一筆相同文字。

- 工位 `QAimeDesk３` 只觸發一個本機替身請求。茶歇室 `QAimeRoom３` 只有一則使用者發言。之後的成員接話不計入使用者發言。
- 從工位進直播，重測 909、910 曾出現額外尾字的 `QAimeHost３`，本次兩次送鍵呼叫間隔約 1.19 秒，得到一則 `QAimeHost３`。另將 `QAimeTwin３` 作為開頭，先切換到觀眾欄再切回，組字後原有的兩個「３」都留下。第三組不另切欄位，`QAimeRepeat３` 也逐字一致。後兩次 XCUITest 讀取快照有額外等待，兩次呼叫的間隔分別為 61.65 秒和 62.03 秒，列為長間隔對照。
- 另用 Computer Use 在主持人欄放入 `QAhostPlain` 按普通 Return，出現一次成功提示且只新增一則。再備好 `QAhostSafe`，於觀眾留言欄輸入 `QAviewer` 並按 ⌘Return，兩欄都仍有各自文字，沒有插話。點擊「插話」後只增加一則 `QAhostSafe`，主持人欄清空，觀眾草稿未變。已結束文字直播。

- 再由 XCUITest 保持系統注音，Computer Use 在工位、直播主持人欄和茶歇室逐鍵送 s、u、3，各等 180 ms。畫面分別呈現 `QAHanDesk你`、`QAHanHost你`、`QAHanRoom你`。第一次 ⌘Return 等 800 ms 後仍完整留稿，第二次等 1.2 秒核對，使用者發言各一則且內容正確。桌面操作使用模擬按鍵，無真人鍵盤操作。主持人欄沒有獨立的「先完成選字」文案，以輸入欄及主持人發言全文核對。

### 未列為通過的探索紀錄

- 909 第二組第一次跑到 p5 時，XCUITest 的全選和輸入出現長時間停頓，實際是一般文字 `ｐ４３5su3`，沒有選字中標示，送到本機替身 1 次。因前置條件不成立，整組排除，補上送鍵前的字串和選字檢查才重跑。909 重跑後 12 次送鍵均留稿，2 次對照仍在選字。
- 909 的隔離診斷包另觀察到主持人文字正確的情形。第一次測試把無障礙狀態「Disabled」也算進發言字串，誤報失敗。之後一組在三筆有效樣本後遇到系統送鍵逾時，另一次只得到一般文字 `su3`。沒有把這些操作當成完整通過的樣本，前兩次中斷也沒有完整的輸入法還原紀錄。
- 910 工位的第一組在最後一個樣本 m5 已留稿，XCUITest 讀取最後快照時逾時。另一次介面讀取看到完整原稿及可用的傳送鈕，該組替身零收件。保留原始中斷紀錄，沒有當作整組成功。910 收到的 `QAimeHost３３` 有獨立的文字和發言畫面佐證。另一次用兩個「３」的對照稿確實送出兩個。
- 探索時切換輸入來源曾只得到 ASCII 的 su3、一般文字與組字混合，或在送鍵前已有多餘字元。這些都不符合目標測資。XCUITest 也發生過合成按鍵逾時及讀取無障礙快照時等候約一分鐘的情況。App 和測試執行器分開取樣，前者在等待事件，後者在等系統快照，無法以此推算一般鍵盤輸入的反應時間。
- 911 的 XCUITest 全量重現第一組時，在 m0 對照結束、準備 m1 全選的按鍵合成逾時，排除該輪。後續改由桌面工具更換前綴。p4 的第一次單獨準備曾在按快捷鍵前已出現 `ｐ４３３`，未通過送鍵前檢查，沒有送出。Escape、全選清空、重放 `ｐ４` 後才取得符合原測資的 `ｐ４３`。這個前置狀態差異仍未釐清，不能把所有重複輸入都視為已排除。桌面逐鍵輸入中文字沒有觀察到同樣情形。
- 每輪都核對個人狀態檔未變。911 最後另用 XCUITest 驗證從測試中的系統注音切回實機驗收前的 `com.apple.keylayout.ABC`。

## OBS 實錄

按[本機錄影與雙停止步驟](../RoomAndLiveSessions.md#obs-實錄與平台驗證)，核對該版 403 檔來源後，只在隔離副本測試目標加入 `LiveOBSRecordingCheck`。使用預先配置的 QA 設定與場景，在 OBS 和 AI Room 都未執行時啟動 OBS。先切 QA 集合，再由 AI Room 切到節目場景、開始本機錄影、送入背景與字幕。在工位和直播有合成請求時連續兩次停止。這是同源 XCTest 的實際錄影，測試主持人插話時另外使用純文字模式。

- 兩個停止呼叫，工位與直播各取消一次。OBS 自身日誌錄影開始、結束各一次，推流零次。已還原原有設定及場景集合並退出。
- 911 同源副本，1920 × 1080 H.264／AAC，5.250 秒。完整解碼通過，SHA-256 `9c077fe3255a284ca9b600c39801305d95dd15274cfb59dc2290699953524050`。不以音軌存在推論語音內容。
- 前兩版也分別實錄、停止、解碼及還原，各 5.250 秒。908 的 SHA-256 為 `0419960f06325d69a6332e347b16632a159db900a318fdc90a1c547945ee7301`，909 為 `372bca4406bbe2204cf707aa9573cac45ce5451b0ed058012958a8b993cd866b`。910 另實錄 5.205 秒，SHA-256 `2bda47754aa1785a1af500e53ff61e5b1bf6700edd2cb904358cfe43110919f9`。影片留本機。

```bash
ffprobe -v error -show_entries stream=codec_name,width,height:format=duration -of json input.mkv
ffmpeg -v error -xerror -nostdin -i input.mkv -map 0 -f null -
shasum -a 256 input.mkv
```

## 程式檢查與界線

- 逐檔比較 c02fd33 與 0812fc1。只動 Mac 的六個 UI 來源檔及一個測試檔，最長分別 538、524 行。Core、WorkbenchModel、存檔格式與模型呼叫介面未動。建置曾見既有 AccountQuota、CLIProcessRunner 的 Sendable 與 CommandWorktree 的未用回傳值警告，測試另有 DeskWorkspaceTests、LiveStageTests、NativeVTSTests、QuotaAndStateTests 的未用回傳值、非同步鎖和多餘預設值警告。上述檔案與 907 相同。
- SOLID 靜態檢查。按鍵狀態交由 CompositionShortcut 判斷，欄位各自負責與 AppKit 同步，提交仍由各自的 store 處理。CommandReturnInput 由多行編輯器和單行主持人欄實作。監看範圍是本 App，限同一視窗、當前焦點和可編輯文字。舊欄位卸載不能解除新欄位保護，其他草稿未啟用這個行為。代價是主持人欄改由 AppKit 管理，必須同步原生編輯器狀態、失焦和觀眾欄焦點。
- Claude 在 [#357 的二審](https://github.com/GangeWang/AI-Room-Native/pull/357#issuecomment-7773159526)以及 [三審](https://github.com/GangeWang/AI-Room-Native/pull/357#issuecomment-7776401448)涵蓋 907 文件與舊行為的對照，沒有計入這次的本機測試。記錄 911 實測時，#356 修正尚未經 GitHub CI 或其他人複驗。Windows、真人實體鍵盤、其他輸入法、實際模型、公開推流及整套 A 段最終重驗不在本次數字內。

## 同步 main 後複驗

Codex 於 2026-12-17 00:05 +08:00 在同一台 Mac 核對 [947c1cc](https://github.com/GangeWang/AI-Room-Native/commit/947c1cca353d7528d2b9d79d958152f6b18e59e2)。已納入 #357 合併後的 main `a549f9d`，`macos` 目錄 Git tree 和 403 份追蹤檔案的 SHA-256 與 911 一致。

1. 在 `macos` 執行 `swift test -j 5`，1,246 通過、17 筆原有跳過、0 失敗。執行 `bash Scripts/test-headless.sh`，231/231 通過。
2. 另以同源副本執行上面的 `LiveOBSRecordingCheck`。OBS 33.0.3 本機錄影 5.250 秒，1920 × 1080 H.264／AAC。背景、字幕、雙停止各工作只取消一次、完整解碼及還原場景與設定均通過。錄影啟停各一次，未推流。影片 SHA-256 為 `2074449cb0be591a3de337a5d2049f2cb6dee6a194ea2460435b7ae62b36e2d9`。
3. 以完整 XCTest 名稱及結果對照[逐項表](https://github.com/GangeWang/AI-Room-Native/blob/26e4199b93a7223c01a0f43dcce325999675b369/docs/verification/Composition356/cases.tsv)的 `full`、`headless`、`obs/launch1` 三欄，共 1,495 筆，零差異。安裝版維持 907，這次沒有重跑上面的 UI 操作、兩種組態的重點測試和反向驗證。
