# #541 在 Mac 工作台持鎖兩秒時操作

終版測點 [WorkbenchLock541.swift](WorkbenchLock541.swift) 把正式的 `ContentView` 和 `WorkbenchModel` 掛入 XCTest 的 AppKit 視窗。另一個本機程序用 `flock` 持有合成帳號資料目錄的排他鎖。正式輸入框、草稿計時器、停止按鈕、提醒、側欄和離開前存檔流程都在同一次測試裡執行。

## 實測

2027-01-02（UTC+8），arm64、macOS 27.3（26C62）、Xcode 27.0（27A266a）、Apple Swift 6.4（swiftlang-6.4.0.34.1）、Python 3.9.6。Debug，SwiftPM `-j 2`。基準 `62ccc07ce9991961d0bbe3c5469bf46416ae279b` 疊上 #544、#541、#543 終版。測試前後以 [38 個雜湊](SHA256SUMS) 核對原工作樹和隔離副本。探針在副本中另存為測試檔。

下表採用 [逐次時間與原始日誌雜湊](timing.tsv) 的 `final2`。事件時間從測試程序觀察到另一個程序已持鎖起算。持鎖程序自行計時 2,007.376 ms，持鎖開始與釋放前的 `state.aesgcm` 位元組相同。

|工作台操作與檢查點|毫秒|
|---|---:|
|甲工位的 NSTextView 接受含中文和換行的輸入，正式草稿綁定更新|6.105|
|原有的 800 ms 自動儲存觸發，主畫面仍可操作，寫入尚待完成|808.815|
|按「停止」後假 CLI 收到原先唯一那筆要求的取消，甲工位解除忙碌|848.726|
|按「確定」關閉已要求停止的工作台提醒|859.045|
|在 NSTableView 側欄從第 2 列切到第 3 列，畫面已換成乙工位的原稿和新編輯器|905.356|
|乙工位輸入第二份草稿並確認綁定|907.213|
|從正式 AppDelegate 的離開判斷取得 terminateLater|907.354|
|仍在鎖內時改寫乙工位最後一筆，確認尚未回覆離開|1,635.603|
|待寫排空，收到唯一一次同意離開的回覆|2,021.071|

側欄列號從 0 開始。最後一次輸入和離開回覆相隔約 385.5 ms，早於一般 800 ms 儲存計時。回覆時讀取的檔案與所有完成檢查後的檔案逐位元組相同，且和持鎖前不同。以同一把臨時測試金鑰建立新的 LocalStateStore，依兩個話題 ID 重開，甲稿與乙工位最後輸入的多行草稿皆一致。甲工位已停止的回覆標示為 failed，乙工位沒有額外送出訊息。假 CLI 只有一筆請求和同 ID 一次取消。所有時間都是實測樣本。

## 反向、還原及初期觀察

以 [reverse.py](reverse.py) 一次只改隔離副本的一項行為，每次重新建置，以相同案例和新的合成帳號重跑。必須同時看到正確的 XCTest 案名、失敗退出碼、指定的 XCTest 錯誤文字和獨立事件，才算辨認問題。每次還原原位元組後，重驗全部 38 個雜湊、重新建置並重跑。見 [逐檔變體與還原](controls.tsv) 和 [去識別事件](events.txt)。

|外部副本的刻意改動|終版測點實際失敗原因|還原後|
|---|---|---|
|ArchiveState 讓存檔同步等待鎖|等不到草稿進入待寫狀態，回報 `wait expired real draft autosave`|同案通過|
|AppDelegate 反轉是否有待寫的判斷|仍在持鎖卻未延後離開，回報 `quit not deferred`|同案通過|
|WorkstationHost 排空前一輪儲存後省略最後一次收取編輯|重新開檔不是最後一筆草稿，回報 `reopened drafts differ`|同案通過|

初次 `try1` 成功輸入並停止，但未確認「已要求停止」提醒就嘗試切換工位，未完成第二頁面操作。原版只留下通用的 `InvalidTransition` 訊息。檢查 WorkbenchPrompts 可知提醒會鎖住背後畫面。加入對提醒文字和「確定」按鈕的驗證後，`try2` 通過。再增加測試應用程式未啟用到前景的斷言，`final1` 和 `controls` 三項還原都通過。第一次反向中的失敗原因只能從 UI541 事件區分，XCTest 還是記錄籠統的錯誤。終版 `final2` 由測試外層攔下錯誤並直接交給 XCTFail，`controls2` 重新驗證三個指定的失敗及三次還原。兩輪屬於同三個變體，沒有重複計算不同保護。

## 重播

從有候選內容的原始碼庫根目錄執行 Bash。請把 `docs` 指向這份證據的絕對路徑。已提交完整候選時，直接使用該 commit。如果使用本次未提交工作樹的終版封存檔，將 `revision` 設為 `62ccc07c`，並在核對雜湊前以 `tar -xzf /path/to/snapshot-543/sources.tar.gz -C "$qa/src"` 套入終版。此處假設 SwiftPM 已有相對應的本機套件快取。

```bash
set -euo pipefail
docs=/absolute/path/to/review-docs
revision=HEAD
qa="$(mktemp -d /private/tmp/mac-workbench541.XXXXXXXX)"
mkdir "$qa/src" "$qa/tmp"
git archive "$revision" -- Package.swift Package.resolved core cli macos | tar -xf - -C "$qa/src"
cd "$qa/src"
shasum -a 256 -c "$docs/SHA256SUMS"
test ! -e macos/Tests/AIROOMNativeTests/WorkbenchLock541.swift
cp "$docs/WorkbenchLock541.swift" macos/Tests/AIROOMNativeTests/
export TMPDIR="$qa/tmp/" AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 GIT_ALLOW_PROTOCOL=file
cache="$HOME/Library/Caches/org.swift.swiftpm/repositories"
export GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_0="url.file://$cache/swift-crypto-7e0614ea.insteadOf"
export GIT_CONFIG_VALUE_0=https://github.com/apple/swift-crypto.git
export GIT_CONFIG_KEY_1="url.file://$cache/swift-asn1-7065ad2c.insteadOf"
export GIT_CONFIG_VALUE_1=https://github.com/apple/swift-asn1.git
swift build --build-tests --scratch-path ../build --disable-automatic-resolution -j 2
python3 -B "$docs/replay.py" "$qa/build/out/Products/Debug/AIROOMNativeTests.xctest" "$qa/normal"
python3 -B "$docs/reverse.py" "$qa" "$qa/controls"
shasum -a 256 -c "$docs/SHA256SUMS"
```

[重播器](replay.py) 只選 `AIROOMNativeTests.WorkbenchLock541/testEditNavigateStopAndQuit`，不重跑其他組。每次建立全新的合成資料目錄和 XCTest 設定目錄，先按工作台「傳送」讓假 Claude 保持一筆未完成要求。收到測試就緒標記後，重播器以唯讀方式開啟該資料夾並取排他鎖，與 macOS 的 TransactionFiles.withExclusiveAccess 相同。計時滿兩秒才釋放，這段時間不依靠測試主執行緒計時。所有鎖內操作都必須在釋放前完成。成功的回覆與最後輸入間隔須小於 800 ms，若過久就無法區分離開前收尾與普通定時存檔。

## 邊界

- 實際掛載 SwiftUI 工作台並透過 AppKit 的 NSTextView、NSTableView 和程序內按鈕動作驗證。視窗透明、置後、不能變成主視窗或鍵盤焦點視窗。每個關鍵步驟都核對測試程式沒有啟用到前景。僅切換測試視窗內部的第一回應者，沒有操作使用者視窗、傳送全域按鍵、讀取螢幕、變更系統或使用者設定。
- 使用現有 WorkbenchFixture、TestStateProtector、FakeCLIRunner、FakeQuotaReader 與 TestOBS。背景工作停用。僅對測試程序自己的 AppKit 無障礙樹開啟查詢並於結束前還原；該 API 有棄用警告。
- 直接呼叫正式的 AppDelegate.attemptToQuit 並攔收回覆，未真正關閉使用者應用程式、啟動確認對話框或模擬作業系統終止程序。沒有呼叫模型、使用實際帳號、操作實體鍵盤或驗證輸入法組字、Windows、Linux、OBS、CI 或全部測試。
