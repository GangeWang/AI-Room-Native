# Mac 工位、排程、參考圖和茶歇室測試驗收

Codex 於 2026-12-16 在 Apple Silicon、macOS 27.3（26C60）、Xcode 27.0、Swift 6.4 執行。基線為 [fb9d51c](https://github.com/GangeWang/AI-Room-Native/commit/fb9d51ce0bc971defc991e3f1dd54d153e7a713a)，候選版為 [48fa0ec](https://github.com/GangeWang/AI-Room-Native/commit/48fa0ec66caa78636d9a28c8dd0b292ed85ab74c)。macos 目錄樹 `60f2d5a1986030b85f996aaa345303c4202c45c4`，核對 364 檔。

[逐名結果](cases.tsv)列出基線、候選、重點與 Release 四欄，未選的案例標為 `-`。[反向驗證](mutations.tsv)記錄變更檔案、行號、移除與插入的程式、命中的測試、失敗原因及復原結果。[離屏畫面重跑](surfaces.md)附額外測試來源和限制。CI 與其他審查者結果另看 PR。

## 自己執行的測試

| 批次 | 通過 | 跳過 | 失敗 |
|---|---:|---:|---:|
| 修正前相關測試 | 64 | 0 | 0 |
| 修正前新增三個重現案例 | 0 | 0 | 3 |
| 最終 Mac 全量 | 1,135 | 17 | 0 |
| 最終獨立 Core 套件 | 145 | 0 | 0 |
| Debug 重點 | 145 | 0 | 0 |
| Release 重點 | 145 | 0 | 0 |

Mac 的 1,152 項包括 Native 272 項和 Core 880 項。無畫面套件含既有重播和以獨立模組重跑的 Core 測試。兩個目標合計 1,297 筆，1,280 通過，17 跳過。對照 [基線清單](../MacA279/cases.tsv) 的 candidate 欄，原有 1,278 筆結果逐名一致，增加 13 個測試方法及其中 6 個無畫面重跑。Debug、Release 重點另計。以檔名加訊息去重，Release 有 11 種、無畫面有 6 種既有編譯警告，沒有新增種類。

- **#329**。把合成的加密主檔換成不可讀資料，啟動測試工作台並掛載 ChatView。修正前沒有待確認的還原問題時，文字框仍可編輯，兩個斷言失敗。修正後禁止編輯。另用原有草稿要求還原，對照等待時不能改、取消後可輸入但不能送出、主檔仍為原損壞內容，重試確認後顯示已還原草稿並可編輯。此處是 AppKit 測試視窗。
- **#330**。有效的 Tea／Break 排程在不可用和僅記憶體兩態原本都顯示錯誤的輸入提示，兩個斷言失敗。現在分辨儲存原因。另驗空白、合成的敏感內容、8,000 與 8,001 個「茶」、已過期的一次性排程、失效的 ID、修改和刪除失敗。用非空目錄阻止覆寫合成主檔。拒收保留全部欄位和舊紀錄，成功才清稿。暫存期間開關和刪除只影響這次工作台。
- **#331**。用合成 PNG 直接呼叫 Core，舊版兩個不可寫狀態都產生附件，連同正常對照共五個斷言失敗。修正後直接存圖需可儲存。選圖階段只持有記憶體快照，移除和取消測試以捨棄選擇集合驗證。拒絕不支援、無法讀取、超出 5 MiB、第五張、房間變更及遲到的請求。五張上限案例改用不同 ID，避免同檔衝突遮蔽上限。混用一張既有圖和兩張新圖，故意阻擋主檔發布後只剩舊圖、未啟動請求。移走其中一份選圖來源再重試，三張圖都可讀、順序相同，只送出一次。另以替身核對產圖成功、取消及不自動重送。
- **#334**。用 AppKit 組字「answer」後加回答前綴，分成直接送出和續打「好」後送出。測試替身在記錄請求前延後 350 毫秒。改回固定等 140 毫秒時兩案都讀到 0 次。改等請求出現且房間結束後兩案都收到 1 次且原文相符。移除送出快捷鍵仍會在 5 秒上限內報錯。這證實固定等待有風險，無法由先前 CI 的單一失敗紀錄推定唯一原因。

## 如何重跑

從 macos 執行。Release 在獨立匯出的同版副本執行。全量與獨立套件各跑過兩次，第二次採用加強後的五份不同 ID 測資，正式程式未變。

```bash
unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
swift build --build-tests -j 5
focus='ScheduleAndReferenceTests|LoungeAutomationStoreTests|SuspendedWorkflowTests|DeskInputTests|DraftEditorTests|EditorInteractionTests|SmallEngineTests|RoomHandoffTests|WorkbenchStopAllTests|ArchitectureBudgetTests|SavedStateCompatibilityTests|DeskReplayTests|MaterialTransactionTests|RoundtableStoreTests'
swift test --skip-build --filter "$focus"
swift test --skip-build
bash Scripts/test-headless.sh
swift test -c release -j 4 --filter "$focus"
```

重現修正前的三個失敗，可在 fb9d51c 的獨立副本，從候選版取 DeskInputTests 中的啟動失敗案例及其 fixture、mount、editor 輔助改動，另取 ScheduleAndReferenceTests 的 fixture、images、scheduler、png、files、testReferenceStorageRespectsAllThreeStates 與 testValidScheduleWithSuspendedStorageReportsTheActualReason。未修正版本沒有新選圖 API，請勿把依賴該 API 的後續案例一起移植。

反向驗證使用 `git archive 48fa0ec macos` 匯出的隔離副本，先要求 13 個對照案例通過。每次只改 [清單](mutations.tsv) 一列，依 method 欄取類別和方法，在 macos 執行 `swift test -j 4 --filter 'ClassName.testMethod$'`。第 17 列要同時改兩個檔案並跑兩個方法，另以原版等待條件搭配同一延遲重跑。所有案例都要求能編譯且只有指定測試出現預期失敗。18 組共 19 次測試方法失敗，逐次還原並比對 364 份雜湊，最後重跑 13/13，保留延遲的兩案也通過。

## OBS 和未測範圍

在沒有其他使用中的測試實例、OBS 或 VTS 時，以獨立 QA 設定和場景集合開 OBS 33.0.3。使用本機既有的 LiveOBSRecordingCheck 驗收入口，合成主持和工位工作由替身提供，錄製與停止由 AI Room 實際控制。確認背景和字幕已收到，連按兩次全部停止，工位和直播各取消一次。錄影片長依序 5.250、5.184 秒。ffprobe 驗 H.264 1920×1080 及 AAC，ffmpeg 對全部串流執行 `-v error -xerror -nostdin -i 錄影.mkv -map 0 -f null -` 解碼成功。兩次都核對原設定和場景集合已復原，OBS 退出，沒有推流。

17 個外部測試維持基線的跳過狀態。Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、模型目錄 2、VTS 1、版本查詢 1、ZCode 4。本輪不啟動付費帳號、外部版本服務或 VTS，ZCode 僅離線。沒有把其他版本的實帳號結果算入。未執行 Windows，未取代 #236 的正式安裝版真實輸入法與逐頁操作。#332 獨立重構，#279 尚未簽核。

## SOLID 與相容性複核

表單狀態由 ScheduleForm 管理，畫面依狀態控制操作，Core 驗證輸入與寫入結果。排程新增及刪除的回傳型別改成可忽略的 Bool，若外部直接把方法當成回傳 Void 的函式值使用，需調整。既有應用程式及無畫面組裝已編譯。既有公開存圖及產圖入口保留。新圖使用既有 ScopedFileAccess 與附件交易，避免刪除不屬於這次選擇的圖片。取捨是每個視窗最多保留四份各 5 MiB 的原始圖片資料，另有解碼成本。未新增 Core 的 UI 框架依賴、WorkbenchModel 成員或存檔欄位。大小限制、舊存檔、雙宿主重播、停止及附件測試均通過。
