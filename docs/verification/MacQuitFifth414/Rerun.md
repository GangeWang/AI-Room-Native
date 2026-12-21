# #414 四審後的重跑方式

測試產品為 [be3f4f1](https://github.com/GangeWang/AI-Room-Native/commit/be3f4f126adbd6264eb8fa11b228b908e7218938)（0.6.0，1041）。從完整歷史的獨立工作樹執行，另用一份乾淨副本做反向驗證。以下路徑以產品所在的 `macos` 為準。實機資料、檔案權限、模型工作目錄和設定都要和日常使用分開。

## C6、N7 與 N1

先在 08f9b8c 的乾淨副本只套入 5d9f1dc 的四審測試。這一步刻意使用中間版的測試差異，因為最終版另有測試需要新的 Native 欄位處理。Mac 需有登入的圖形工作階段。

```bash
git -C .. diff 08f9b8c 5d9f1dc -- macos/Tests/AIROOMNativeTests/WorkbenchEnvironmentTests.swift macos/Tests/AIROOMCoreTests/WorkstationHostTests.swift | git -C .. apply
swift test -j 5 --filter 'testClosingNoticeRestores|testFailedSaveWarnsUntilARealRetrySucceeds|testHeadlessQuitSeesFailureDuringFlushAndCanRetry'
```

在 08f9b8c，預期兩個工作台測試都在重新啟用後等不到編輯器。兩個宿主應已正確存下最新草稿。切回獨立的 be3f4f1 副本，執行以下命令。先核對實際名稱與數量，避免篩到零項。依序應通過 54、4、14 項，三組有重疊。

```bash
swift test -j 5 --filter 'WorkbenchEnvironmentTests|WorkstationHostTests|ChatDraftBookTests|QuitConfirmationTests'
swift test --skip-build --filter 'testClosingNoticeRestores|testFailedSaveWarnsUntilARealRetrySucceeds|testHeadlessQuitSeesFailureDuringFlushAndCanRetry'
swift test --skip-build --filter 'testReturningFocusDoesNotResave|testFocusWithoutAnEdit|testClosingNoticeRestores|testEditedTextKeeps|WorkbenchSettingsTests'
```

- 54 項中的兩個 SwiftUI 測試在實際 `WorkbenchPrompts` 內掛載一個 `TextField`。把「甲🍵乙」的共用編輯器設為第一回應者，分別選取中間的 🍵 及放到尾端。發出寫入失敗提醒，等到欄位停用且共用編輯器離開，關閉後認同一欄位、第一回應者、完整字串及 UTF-16 的 `{1,2}` 或 `{4,0}`。另保留 AppKit 同層對照。
- 兩個宿主的測試都先拒絕計時寫入 `seed`，檢查退出原因為 `.saveFailed`，再改成可寫。輸入 `seedk`，確認排程還在，不推進時鐘就呼叫退出。核對退出原因清空、只多一次寫入、排程取消、從儲存服務重新讀到 `seedk`。

## 關閉提醒後又觸發儲存

使用實際的直播頁、人物卡、作息與關係表單，及 OBS、VTS 數字欄。每個案例另建儲存空間，將該案例的主檔換成同名目錄，使寫入確實失敗。連接埠測試只操作本機欄位。

1. 把直播主題、成員姓名、稱呼、簡介、作息、關係分別設為 `abcde`。移到第二個字後，插入 `x`。核對記憶體為 `abxcde`，背景已停用，再關閉提醒。要求提醒不再出現，原欄位是第一回應者，游標在 3。直接插入 `y`，應再次收到寫入失敗，關閉後是 `abxycde` 和位置 4。
2. 埠號分別初始化為 4455 和 8123。顯示無關提醒再關閉。沒有輸入任何新數字時，失敗旗標要維持關閉。把四個數字都換為 4556，記憶體要改變且要收到存檔失敗。
3. 文字值逐位元組比對。預組字元 `é` 重送時寫入零次，換為 `e` 加 U+0301 要寫一次，UTF-8 為 `65 cc 81`，再送相同內容不增加。設定頁也重跑長姓名和儲存保護測試。

## 全量和逐案反向

在 Mac 執行 `swift test -j 5` 和 `bash Scripts/test-headless.sh`。沿用 [Mac、Windows、Linux 及獨立套件](../MacSave415/Rerun.md)、[工作流程補充](../MacQuitRetry414/Rerun.md) 和 [1038 重跑方式](../MacQuitReview414/Rerun.md) 的環境與命令。產品統一替換為 be3f4f1。Linux 的工作站數量仍為 16。定向集合使用以下命令，與完整套件有重疊。

```bash
set -euo pipefail
swift test list --skip-build > "$TMPDIR/airoom-1041-cases.txt"
bash Scripts/check-replay-cases.sh "$TMPDIR/airoom-1041-cases.txt" AIROOMCoreTests
test "$(grep -c 'AIROOMCoreTests\.WorkstationHostTests/' "$TMPDIR/airoom-1041-cases.txt")" -eq 16
python3 Scripts/check-core-graph.py
swift test --skip-build --filter "$(cat ../docs/verification/MacAcceptance307/test-filter.txt)"
swift test --skip-build --filter 'ZCodeTests|ZCodeResumeTests'
swift test --skip-build --filter 'WorkbenchEnvironmentTests|DeskInputTests|CompositionShortcutTests'
swift test -j 5 -c release --filter 'WorkbenchEnvironmentTests|QuitConfirmationTests|ChatDraftBookTests|DeliveryReplayTests|DeskReplayTests|HeadlessDeskHostTests|StateRestorerTests|WorkstationHostTests'
python3 ../docs/verification/Execution285/companions.py debug release
for p in AIROOMFiles AIROOMCrypto; do swift test --package-path "Packages/$p" -j 4; done
for p in material workspace execution media companions; do bash "Scripts/test-$p.sh"; done
for c in debug release; do bash Scripts/test-swiftpm-consumers.sh "$c"; done
git diff --exit-code -- Package.resolved
```

在兩台遠端主機各建隔離路徑，從同一版本傳送非 Apple 的套件、共用來源、測試及腳本。逐次核對傳輸包及四份目標來源的 SHA-256。Linux 執行 `swift test -j 5`，Windows 在 NTFS 執行 `swift test -j 8`。兩者都跑下列篩選、獨立套件，並核對清單。Windows 另跑 MaterialLockCheck，Linux 另在機上按 [workflow](../../../.github/workflows/core-linux.yml) 的順序執行 12 步。

```bash
swift test list --skip-build
swift test --skip-build --filter "WorkstationHostTests|ChatDraftBookTests|HeadlessDeskHostTests|DeskReplayTests|DeliveryReplayTests"
```

按 [反向表](reverse.tsv) 每次只動一處。`Native/` 和 `Core/` 分別對應 `Sources/AIROOMNative/` 和 `Sources/AIROOMCore/`。表中換行攤成空格，`(remove)` 代表移除。兩個 N1 列使用同一種順序錯誤，分別執行有介面與無畫面宿主的測試。

1. Mac 執行 `swift test -j 4 --filter '類別/方法'`。需要命中指定案例的斷言。每次把檔案還原成原始位元組，再跑上方 54 項。最後逐檔比對 Sources 與 Tests。
2. Windows 和 Linux 在每次改動、每次還原後都先執行 `swift package clean`。沿用各平台的平行度，以 `--filter "WorkstationHostTests.方法"` 驗證指定測試失敗。還原後改用 `--filter "WorkstationHostTests|ChatDraftBookTests"`，應為 20 項全通過。核對還原後的來源清單與雜湊。
3. 編譯失敗、跑錯案例、未執行、篩到零項都不能算作反向命中。

## 安裝版共用步驟

在 Xcode 27.0 的 macOS SDK 下從 be3f4f1 執行 `./Scripts/package-app.sh`。核對候選版和原安裝版的簽章團隊、版本、三個 arm64 執行檔與檔案清單，保存原 1024。將候選版暫放到正式安裝位置。只有合成資料使用另一份含測試範本的副本，安裝版執行檔不含測試掛鉤。

依 [#307 隔離資料與 XCUITest 範本](../MacAcceptance307/Rerun.md)、[1036 流程](../MacQuitRetry414/Rerun.md) 和 [1038 提前退出、注音、OBS](../MacQuitReview414/Rerun.md) 操作。每個案例核對前景 PID、安裝路徑、獨立家目錄、正式主檔摘要及輸入來源。所有 0500 都只作用於該輪新建的合成資料夾，使用不跟隨連結的目錄描述符核對 inode，並在 finally 恢復 0700。切勿在日常資料上模擬寫入失敗。

保留原本完整流程。測試結束後關閉受控程序，先逐欄比對兩次 OBS 的私有設定副本，再只還原已核對、期間沒有被他人修改的差異檔案，重驗 12 份設定。還原原安裝版並核對簽章、檔案、輸入來源及正式主檔摘要。


## 1041 新增的 16 次 XCUITest

以 [#307 的 UI 範本](../MacAcceptance307/fixtures) 產生新的合成工位，每組都先核對 ABC 與視窗。每個案例含四次 XCUITest，分別是準備、主流程、結束及重開確認。N1 的四次改為準備、基準重開、輸入後立即退出、再次重開。只檢查由自己啟動的隔離程序。

- **topic**　先在可寫狀態開「直播間」，把主題設成 `abcde`，移到第二個字後。切換 0500，輸入 `x`，等儲存失敗按 Return。核對 `abxcde` 及焦點。直接打 `y`，再等一次真正的儲存失敗，按一次 Return。核對 `abxycde` 及焦點。還原 0700 並退出，重開核對主題。
- **mid**　先在可寫狀態切到合成 Claude Code 工位，核對 `seed307`。切換 0500，⌘K 開「前往…」並點入，填 `a bc d`。回到草稿刪除最後一字，立刻在搜尋欄的 `bc` 雙擊選字。等提醒，Return 關閉，確認單行欄有鍵盤焦點。直接按 `x`，核對 `a x d`，草稿保持 `seed30`。還原 0700，退出重開核對草稿。
- **end**　相同步驟，以 `abcde` 為搜尋文字，刪除草稿末字後立刻點搜尋欄文字右側，提醒關閉後打 `x` 應為 `abcdex`。重開核對 `seed30`。這兩組驗實際取代與插入結果，精確 UTF-16 索引另由 SwiftUI 測試讀取。
- **N1**　從 `seed307` 刪成 `seed30`，存檔並退出重開。0500 下刪掉最後兩字，等待寫入失敗，Return 關閉。確認未存標記、`seed` 和原輸入框焦點，恢復 0700。送出 `k` 後立即 ⌘Q。記錄兩次呼叫的開始時差與返回時間，都要小於 800 ms。無額外警告，重開讀回 `seedk`。

上述動作發生在通知測試裡，和真正要求模型回答的四個工位分開。沒有使用實體鍵盤。測試資料、一次性憑證、原始使用者設定與錄影不放進儲存庫。
