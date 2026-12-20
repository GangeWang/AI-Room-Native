# 規劃 18 第 4B 批　#401 初審修正

Codex 於 2026-12-20 依 [Claude 對 48d6b3a 的審查](https://github.com/GangeWang/AI-Room-Native/pull/401#issuecomment-7880225421) 修改。比對對象是本 PR 初版 `48d6b3a`。PR 對 main 的基準仍是 `be05708`。

[逐案結果](cases.tsv) · [反向驗證](reverse.tsv) · [建置及實機摘要](checks.txt) · [初版與完整重跑指令](../README.md)

## 修正及確認範圍

- [原 macOS CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/50577386136/job/156062706135) 在 Apple Swift 6.3.3 報告 ContentView.swift 第 72 行無法存取 StudioDashboard 的逐項初始化器。編譯器列出的初始化參數含私有的 attention。現在 StudioDashboard 和同樣宣告方式的 StudioAttentionView 都明確接收頁面動作，私有的 AttentionSource 不對外開放。舊日誌只報第一處。本機 Swift 6.4 可編譯兩版，較舊工具鏈的結果以新提交的 GitHub Actions 為準。
- [MemberImageCache](../../../../macos/Sources/AIROOMNative/MemberImageCache.swift) 負責讀取和快取解密圖片、選取頭像來源、預設裁切與立繪鍵。ArchiveStore 保存一份與該存檔共用生命週期的快取，不再匯入 AppKit。還原仍在重載編輯器時清除圖片。沒有新增 SwiftUI 環境物件。
- 4B 新增的 OBS 狀態觀察會在錄影收尾完成時重新評估還原按鈕，無須再等其他資料變動。這是畫面更新時機的改善。能否還原仍由 WorkstationHost.canRestore 判斷，未放寬規則。舊版可能要等下一次資料通知才刷新，此點來自程式對照。
- S 與 I 的取捨是圖片處理移出存檔橋接，初始化器只暴露呼叫端所需的動作。O、L 與 D 延用現有服務、替身與觀察來源。沒有改 Core 正式目標、公開 API、資料格式或依賴圖。I14 的工作台上限維持 30／2／2，舊存檔與 I1–I24 的檢查沿用[初版範圍](../README.md#累積自查及限制)，另核對還原時點及圖片重讀。
- 舊測試先保留名稱做逐名比對。第 5 批重建基準時，將 `testExistingWorkbenchObserversReceiveSharedStateChangesBeforeMutation` 列入改名對照，建議新名為 `testStoresPublishBeforeMutationWithoutForwardingThroughWorkbench`。

## 新測試與反向驗證

三項測試直接納入 AIROOMNativeTests，不需截圖、額外環境變數或使用者的存檔。從 macos 執行下列指令即可。

```bash
swift test -j 6 --filter 'WorkbenchEnvironmentTests|WorkbenchHostBindingTests|WorkbenchSharedStateTests|ArchitectureBudgetTests'
```

1. [WorkbenchEnvironmentTests](../../../../macos/Tests/AIROOMNativeTests/WorkbenchEnvironmentTests.swift) 使用正式的 workbenchEnvironment 組裝，於獨立的 AppKit 視窗依序掛載主視窗、選單內容、設定、成員和待辦。Y2、Y3 分別移除 cliAccounts、lifecycle，隔離的 XCTest 程序都在指定測試啟動後因缺少相應的 ObservableObject 終止。兩次都是預期的執行期失敗。
2. 同一組測試分別開啟成員卡、新增成員、頭像裁切三種正式 sheet 內容。父層只提供一次環境。檢查真實附屬視窗已掛載、sheet 內收到同一個 ArchiveStore、切換繁中到英文時收到變更，然後關閉。使用測試容器觸發 sheet，未模擬點擊正式選單或按鈕。
3. [WorkbenchHostBindingTests](../../../../macos/Tests/AIROOMNativeTests/WorkbenchHostBindingTests.swift) 使用實際本機儲存服務和測試保護器。先保存帶有 3 像素寬頭像的卡及備份，確認快取命中。改名並在暫存存檔用相同附件 ID 換成 7 像素寬的 PNG。經正式還原入口復原卡片後驗證名稱、ID、新圖尺寸及下一次命中。備份保留中繼資料，測試自行更換附件內容。Y4 拿掉清除快取後仍取得原物件，寬度為 3 而非預期的 7。
4. Y1 移除 OBS 的 removeDuplicates 後，還原通知從預期的 [false, true] 變成 [false, false, false, true]。另重跑 X4 和 B01–B07。12/12 項都命中，逐項復原後 50/50 通過。每一列的實際修改、篩選名稱、原因和結果見 [reverse.tsv](reverse.tsv)。

僅在拋棄式副本逐列替換，執行 `swift test -j 4 --filter '類別/方法'`。每次復原檔案後才做下一項。Y2、Y3 會終止該次測試程序，請分開啟動。前後各跑下列指令並比對逐名結果。

```bash
swift test -j 4 --filter 'WorkbenchEnvironmentTests|WorkbenchSharedStateTests|WorkbenchHostBindingTests|MemberLifeStoreTests|LiveShowEngineTests|SharedStateBridgeTests|ArchitectureBudgetTests'
```

## Codex 實測和限制

| 環境 | 本輪結果 |
|---|---|
| macOS 27.3（26C62）arm64、Xcode 27.0（27A266a）、Apple Swift 6.4 | 第一次快取定向 24/24，加入環境測試後 26/26。Mac 全量 1,394 通過、17 跳過、零失敗。比初版增加三項，原有 1,408 項逐名一致。 |
| Mac 無畫面、Release 及外部連結 | 無畫面 325/325，Release 定向 246/246。架構預算、依賴圖、SwiftPM 外部消費端和兩支 companion 的 Debug 與 Release、六組交握通過。 |
| Linux x86_64、Swift 6.4.3、Git 2.56.1 | 全量 968 通過、9 跳過。相依圖和 Release Core 通過。 |
| Windows x86_64、NTFS、Swift 6.4.3、Git 2.55.0.windows.3 | 共用測試建置及定向 45/45。未跑 Windows 全量。 |

Mac 套件 489 份檔案比對一致，Linux 與 Windows 各 340 份共用檔案相同。Package.resolved 未變。A 段 `06b37de` 的 1,508 筆結果和 5 份固定測資雜湊一致。環境限制和跳過原因與初版相同。上述整批測試使用[初版指令](../README.md#重跑)，原有 `Workbench` 篩選式也會選到新增測試。

[完整逐案表](cases.tsv) 以測試名稱為單位，`cachecheck`、`envfirst` 為中間兩組定向測試，`verified/*`、`checked-*` 為最終跑次，`rev/start` 與 `rev/restored` 為反向驗證前後。橫線代表未選到，skipped 代表測試框架主動跳過。

### 畫面和 OBS

- 照[實機重跑步驟](../README.md#mac-實機視窗與-obs)以合成資料掛載 14 個 SwiftUI 畫面，檢查繁中到英文、忙碌切換與設定導覽。和 `48d6b3a` 同尺寸 1090 × 720 的 32 張 PNG 對照，29 張逐位元相同。工位兩種語言時間位置各差 212 像素，工作中首頁狀態點與人數區域差 116 像素。目視差異與時間、動畫相符，沒有看到新增跑版。
- OBS 33.0.3 在隔離的 QA 設定與場景使用合成回覆 Cold Start QA277。AI Room 控制一次本機錄影，收到字幕、更新背景，兩次全部中止各工作只取消一次。5.205 秒、1920 × 1080 H.264、AAC，ffmpeg 全段解碼成功。無推流，原場景、設定和正式存檔雜湊核對無異常。影片及截圖留在本機。
- Y4 涵蓋還原時清除解密頭像。另有既有的 PortraitCutouts 去背結果快取，這次未調整其生命週期。若匯入不同內容但相同 UUID 的立繪，記憶體內的舊去背結果是否會被重用，需另外實測，未納入 Y4 的通過範圍。
- 以上是 Codex 在三台主機的結果。未換裝正式 App，未以真實帳號、VTS、公開直播、正式選單操作、Windows 全量、.NET 或 ReFS 進行驗收。未在本機安裝 Swift 6.3.3。GitHub Actions 和他人複審以本次提交對應的紀錄為準。
