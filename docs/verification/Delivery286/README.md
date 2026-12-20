# 共用 Core 交付驗收

Codex 於 2026-12-20 在 [#402 合併點 ed1b22c](https://github.com/GangeWang/AI-Room-Native/commit/ed1b22c57fb657457efdcc8807f6df7fe2e617fe) 驗收規劃 18 第 5 批。**Mac App 與獨立 Core 重播同一份 16 點測資，兩端都通過。** Linux 在沒有 App 與 Apple 目標的環境完成工作站測試及 Release 建置。Windows 只列 Swift 套件觀察結果，全量仍有 75 項既有失敗。這批只封存文件與測資。

[版本、雜湊和計數](baseline.json) · [逐案表](cases.tsv) · [建置及錄影摘要](checks.txt) · [重跑方法](Rerun.md) · [反向驗證](reverse.tsv) · [不變量與 SOLID](Review.md)

## 版本與判定

- 候選版本 0.6.0，`macos` 樹 `3144b284d5acc85bf13e859d17365ffcf8446bd7`，與 [4C 實測版 18cd365](../CLIPlatform286/README.md) 相同。Mac 核對 494 個套件檔案。兩台非 Apple 主機各從乾淨目錄接收相同的 345 個共用檔案。三台的 `Package.resolved` 一致。
- 對 [A 段 06b37de](../ABaseline/README.md) 保留全量 1,277、獨立無畫面 231 個名稱及其結果。固定工位、介面與三版存檔共 5 份 SHA-256 均相同。對 4C 前次結果逐一比對，沒有新增失敗、跳過或消失的名稱。未用這批結果重寫預期值。
- 下表為 Codex 實機結果。各套件的篩選有重疊，不相加。GitHub 對合併點另跑的 [macOS](https://github.com/GangeWang/AI-Room-Native/actions/runs/50589762092) 與 [Linux Core](https://github.com/GangeWang/AI-Room-Native/actions/runs/50589762048) 都通過。[Linux 工作流程](../../../.github/workflows/core-linux.yml) 設有路徑條件，單改文件不會觸發。這兩次 CI 都屬於 `ed1b22c`。

| 主機／套件 | 通過 | 失敗 | 跳過 | 與前次的差異 |
|---|---:|---:|---:|---|
| macOS 27.3（26C62）arm64，Xcode 27.0，Swift 6.4 全量 | 1,401 | 0 | 17 | 與 4C 逐名相同 |
| Mac 獨立無畫面套件 | 332 | 0 | 0 | 與 4C 逐名相同 |
| Mac 獨立套件另加完整工作站、測試替身及舊檔 | 353 | 0 | 0 | 含原本 332 項，詳見下表 |
| Mac Release 定向 | 202 | 0 | 4 | 四個真實 ZCode 案例未開啟 |
| Linux x86_64，Swift 6.4.3，Git 2.56.1 全量 | 976 | 0 | 9 | 與 4C 逐名相同 |
| Windows NTFS x86_64，Swift 6.4.3，Git 2.55.0.windows.3 全量 | 832 | 75 | 76 | 僅 [#395](https://github.com/GangeWang/AI-Room-Native/issues/395) 從失敗變為通過，單獨重跑也過。未修改這項間歇失敗 |

Mac 單獨驗工作區 23、媒體 7、附件交易 15、執行層 8、AIROOMFiles 36、AIROOMCrypto 3 項均過。SwiftPM 外部客戶端 Debug 和 Release 覆蓋訂閱取消、Mac 登入預覽、執行、舞台、檔案、儲存和 129 個鍵的兩種語言。兩支 companion 都能單獨建置，兩模式共六次本機交握通過。

## 宿主差異與觀察結果

| 項目 | Mac App 入口 | 無畫面入口 |
|---|---|---|
| 組裝 | [MacReplayHost](../../../macos/Tests/AIROOMNativeTests/MacReplayHost.swift) 透過 WorkbenchModel、各 Store 和正式 WorkstationHost。以 XCTest 建立模型。 | [CoreReplayHost](../../../macos/Tests/AIROOMCoreTests/CoreReplayHost.swift) 使用 HeadlessDeskHost。另用公開 WorkstationHost 接同一批斷言，覆蓋完整工作站。沒有把 Mac 畫面搬到 Linux。 |
| 正常輸入，檢查點 1–6 | 兩位訂閱者看到更新前的名稱，分別取消後釋放。保留 30,001 個字的被拒草稿，送出 T-279，忙碌時擋下第二次，收到 answer-279。 | 兩個入口逐欄一致。每個檢查點比對 18 個欄位，包括磁碟、CLI 輸入、忙碌、草稿、訊息和取消次數。 |
| 還原，檢查點 7–12 | 損毀內容保持原樣，不接工作。取消還原進入記憶體模式，重試後確認，結束提醒隨狀態改變。 | 同一份損毀位元組與備份。未確認時不可寫入，確認後重載原話題。兩個入口的檢查點均一致。 |
| 取消，檢查點 13–16 | 同一請求只接受一次取消，忙碌時未建立第二個請求。 | 兩個入口都比對請求 ID 與次數。刻意把預期改成 0 時，Mac 三個入口、Linux 和 Windows 各兩個入口都失敗。 |
| 啟動與事件 | WorkbenchSharedStateTests 驗開啟背景工作才接帳本，WorkbenchHostBindingTests 驗還原時先重設編輯器。OBS 另用實體程式。 | [WorkstationHostTests](../../../macos/Tests/AIROOMCoreTests/WorkstationHostTests.swift) 共 12 項，驗啟動復原、背景開關、帳號與模型、房間隔離、全部中止、排程與指揮室收尾、直播、還原及結束提醒。舞台、廣播、CLI 用替身。 |
| 舊檔與冷啟動 | Mac 全量跑原始舊檔解析與重編碼，另在 Mac 純 Core 套件驗兩次啟動。 | 三台都由空白暫存目錄放入 0.2.49、0.4.0、0.6.0 的 state.json。首次轉存後原檔移除，再建新的 store 及 host 讀回。比對房間 ID、成員、話題、訊息、指揮室 ID 與不可辨識紀錄數。每次停止後無工作和 CLI 請求。用測試保護器，沒有驗正式鑰匙圈。 |

標準 [DeskReplayTests](../../../macos/Tests/AIROOMCoreTests/DeskReplayTests.swift) 的 5 個案例還包括 799+1 毫秒草稿計時、還原時取消計時器、工作中拒絕還原、空房間與設定寫入。App 和 Core 兩份測試及 FakeCLIRunner 有逐位元組比對。獨立套件新增的 21 項由 12 項 WorkstationHostTests、3 項 ModelCatalogLoaderTests、5 項完整工作站重播、1 項舊檔雙啟動組成。以相依圖及 otool 確認無畫面測試沒有連入 App 和受限的 Apple 畫面、影音、PDF 框架。

### OBS 本機錄影

Mac 上原有正式 AI Room 正在執行。第一次前置檢查停在這一步，尚未啟動 OBS。確認 OBS、VTS 與兩個埠均未使用後，保留原 App，只對本次測試允許該程序存在。獨立的 WorkbenchModel 使用暫存資料與測試回覆 Cold Start QA277，經 AI Room 控制新開的 OBS 33.0.3。錄影開始、背景與字幕更新均通過，兩次全部中止只取消工位和直播各一次。錄影 5.250 秒，H.264 1920 × 1080、AAC，ffmpeg 全段解碼成功。已還原設定檔與場景集合，關閉本次 OBS，核對原 App 仍在執行、正式存檔雜湊不變。沒有推流。原片僅留本機，雜湊見 baseline.json。

### Windows、跳過與未測

- Windows 的 75 個失敗均見於 4C。按 [#386](https://github.com/GangeWang/AI-Room-Native/issues/386) 66、[#387](https://github.com/GangeWang/AI-Room-Native/issues/387) 1、[#388](https://github.com/GangeWang/AI-Room-Native/issues/388) 6、[#389](https://github.com/GangeWang/AI-Room-Native/issues/389) 2 列在逐案表。Windows 換核由 #391 另排。
- 三台的補充工作站驗證各 28 項通過，篩選內容見重跑方法。**另一組**含呼叫事件的 28 項定向，Linux 全過，Windows 26 過、2 失敗。成功與送出後失敗的替身都只收到 `attempt → notSent`，未到 `delivered → completed / unknown`。相同兩項在全量及上輪皆失敗，已含在 #386 的 66 項中。
- Mac 跳過 Antigravity 4、指揮官 2、指揮室 1、工作樹沙箱 2、外部模型目錄 2、線上發行 1、雙 VTS 1、真實 ZCode 4。Linux 跳過其中 Antigravity、工作樹沙箱、外部模型目錄、線上發行共 9 項。Windows 另有 67 項固定檢查 `/usr/bin/git`，即使已安裝 Git 仍跳過。
- 未安裝候選 App、未重做正式畫面的全套人工操作、未登入真實模型、未啟動 VTS 或正式推流。未測 Windows .NET 宿主、ReFS 或 Linux 桌面。Linux 登入腳本暫存目錄見 #403，與本次舊檔暫存目錄分開追蹤。此次沒有修錯或變更存檔格式。
