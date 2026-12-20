# 累積差異與驗收交接

本頁是 #286 的交付自查。範圍為 [06b37de 到 ed1b22c](https://github.com/GangeWang/AI-Room-Native/compare/06b37de...ed1b22c)。來源清單、測資和逐名結果以本批 [baseline.json](baseline.json) 與 [cases.tsv](cases.tsv) 為準。判定以實際通過的測試和已檢查的接線為限。

## 交給後續三張驗收單

| 已封存的 A 段資料 | B 段需獨立完成的項目 | 本批可沿用的證據 |
|---|---|---|
| #235 及 [#333](https://github.com/GangeWang/AI-Room-Native/pull/333) 的 [be706a6 到 53696cb 審查](../FullReview-be706a6.md)、[A 段三方簽核](../MacASignoff/README.md) | [#306](https://github.com/GangeWang/AI-Room-Native/issues/306) 對 06b37de 重新審最後候選，前半段引用前兩份紀錄 | 累積結構檢查、A 基線逐案對照、4C 結果與 SHA-256。若最後候選的程式樹不同須重新驗證。 |
| #236 的[正式版驗收](../MacASignoff/README.md) | [#307](https://github.com/GangeWang/AI-Room-Native/issues/307) 在同一候選正式安裝版實走還原、取消、記憶體編輯、重試、確認、結束、直播和各執行器 | 本批的還原、啟動和取消是測試程式驅動。OBS 有實錄，沒有把它計入正式版人工流程。 |
| #237 的[逐項紀錄](../MacASignoff/invariants.tsv) | [#308](https://github.com/GangeWang/AI-Room-Native/issues/308) 以最後候選根目錄的最新清單逐項簽核 | 下列 43 筆具名測試與靜態檢查可供複核。候選 I22–I24 一起列出。 |

## 不變量

[不變量逐案表](invariants.tsv) 從本批全量結果按完整測試名稱取得。Mac 43 筆通過。Linux 26 筆通過，17 筆屬 Mac 目標。Windows 25 過、1 失敗、17 筆屬 Mac 目標。Windows 的 I17 在查找 CLI 時收到 `unsupportedDiscovery("Windows")`，沒有驗到續談回退，見 #386。表中數字是相關案例對應筆數，部分案例可同時支持幾個條件。

| [條目](../../../invariants.md) | 檢查的輸入與預期 | Mac 通過筆數 |
|---|---|---:|
| I1 | 切換三種儲存狀態，僅可存檔或記憶體模式能編輯 | 1 |
| I2 | 切到記憶體模式不得改檔，恢復可存檔時清除記憶體旗標 | 1 |
| I3 | 改變儲存旗標和記憶體旗標，回報對應三態 | 1 |
| I4 | 暫停儲存時備份來源失敗也要結束存取，不能寫正式資料 | 1 |
| I5 | 未確認還原前凍結設定與提醒，取消後才可編輯 | 1 |
| I6 | 工作中、OBS 收尾或提出記憶時拒絕換檔 | 4 |
| I7 | 還原後先重設 App 的編輯器，再公布還原的草稿 | 2 |
| I8 | 啟動先復原再存檔和開背景工作，讀檔失敗保留帳號探測並阻擋寫入 | 2 |
| I9 | 還原取消排程中的草稿存檔，舊計時器不能覆寫新檔 | 2 |
| I10 | 記憶體模式可編輯但不能啟動自動閒聊，等待還原時兩者都擋 | 1 |
| I11 | 權限撤回後不套用編輯，成員提出記憶時暫停也不落盤 | 2 |
| I12 | 儲存暫停時禁止設定舞台和啟動專案 | 2 |
| I13 | 設定發起還原或匯入，確認交給覆蓋層，等待確認時結束仍須提示 | 1 |
| I14 | 檔案大小、Core 無 UI 相依、WorkbenchModel 上限 30 個函式、2 個實例變數、2 個發布屬性 | 4 |
| I15 | 重試時保留第一次暫停前的草稿，排除記憶體期間的修改 | 1 |
| I16 | 失效或不認識的 ZCode 登入格式不得當成可送出的權杖 | 1 |
| I17 | 找不到會話才重送一次完整歷史，先有輸出時不誤判 | 2 |
| I18 | 刪專案存檔失敗或垃圾桶移動失敗，保留專案與副本 | 2 |
| I19 | 圓桌議題寫入失敗不發布，不啟動工作 | 2 |
| I20 | 無人回答的留言不落入房間，交接只在實際發布後算成功 | 2 |
| I21 | ZCode 按順序處理封存附件，續談不重送，取消會清理 | 2 |
| I22 | 確認前變忙時保留待確認副本和損毀內容 | 1 |
| I23 | 指定房間不在時不可轉送到目前選取房間 | 2 |
| I24 | 重複停止不重送已受理的取消，開播與收尾成對，骨架停止不報逾時 | 3 |

I13 額外靜態核對 [SettingsView](../../../macos/Sources/AIROOMNative/SettingsView.swift) 的還原與匯入、[ContentView](../../../macos/Sources/AIROOMNative/ContentView.swift) 的覆蓋層，以及 [WorkbenchModel](../../../macos/Sources/AIROOMNative/WorkbenchModel.swift) 到工作站的確認與取消。I13 的自動測試直接驗結束提醒，畫面入口位置靠讀碼確認。I16、I21 只驗離線資料。I24 的 OBS 中止用本機錄影，骨架回合用替身。

## 從 A 段到交付點的結構檢查

`git diff --shortstat 06b37de ed1b22c -- macos/Sources` 涉及 141 個檔案，增加 4,221 行、刪除 3,271 行。以下對照歷次搬移紀錄、候選版的組裝、相依圖與回歸結果，屬本批的結構檢查。完整累積差異的獨立逐項審查留 #306。

| 原則 | 檢查與證據 | 取捨 |
|---|---|---|
| S 單一職責 | [儲存](../Storage284/README.md)、[附件交易](../Material284/README.md)、[執行](../Execution285/README.md)、[媒體](../Media285/README.md) 各有邊界。工作站組裝及還原資格由 Core 管理，App 透過 Store 發布畫面狀態。兩個入口用同一套重播。 | WorkstationHost 負責較多組裝。它公開房間引擎，畫面沒有另建一套工作引擎。 |
| O 開放封閉 | [4C](../CLIPlatform286/README.md) 由 CLIHost 集中選擇平台。新平台可分別提供查找和登入。實際檢查相依圖、程式優先序及不支援路徑。 | 新平台仍需在組裝點明確選擇。Windows 原生支援另排。 |
| L 替換原則 | 用 Mac、工位和完整工作站三個入口逐欄驗工位契約，包括損毀存檔、重送、取消和草稿。獨立重跑 CallEventTests 揭露 Windows 無法啟動替身 CLI。 | 共用的狀態語意可比，尚未證明各平台實際外部服務等價。 |
| I 介面隔離 | [4A](../CoreCleanup286/README.md) 移除單一回呼與舊等待路徑。[4B](../WorkbenchStores286/review/README.md) 改由畫面直接觀察 Store。外部 SwiftPM 客戶端驗證公開別名與訂閱生命週期。 | 保留公開別名，需長期維護。底層取消物件與宿主取消閉包有不同用途，見下節。 |
| D 依賴反轉 | [工作站](../WorkstationHost.md) 可注入 runner、舞台、廣播、時鐘和儲存。無畫面套件排除 App 與 Apple 服務，Mac 有另跑實體 OBS。 | 測試保護器和假 CLI 無法覆蓋真實鑰匙圈與供應商服務。 |

## 4A 和 4B 留下的決定

- [#400 意見](https://github.com/GangeWang/AI-Room-Native/pull/400#issuecomment-7879053660) 的取消介面保留現狀。ArchiveState、ActivityState 回傳一個 WillChangeSubscription，取消或釋放就解除該訂閱。HeadlessDeskHost、WorkstationHost 將多個來源組合成一個可取消閉包。兩者都在主執行緒取消，宿主不必公開每個來源。為統一語法而改回傳型別會破壞既有客戶端。R3 已驗其中一個來源漏取消時會失敗。
- [#401 複審](https://github.com/GangeWang/AI-Room-Native/pull/401#issuecomment-7880723330) 與 #400 提到的四個舊名稱以 [cases.tsv](cases.tsv) 的 `report_alias` 對照。搜尋 LegacyCallback、SingleCallback 及 ExistingWorkbenchObservers 即可查到新描述。依交接的文件與測資範圍，Swift 方法名稱保留，篩選仍用 `case`，不會讓逐名比對少掉原案例。
- [#402 審查](https://github.com/GangeWang/AI-Room-Native/commit/ade08b49f98ef6d1ae6d7c551c54118abe896340) 留下的 Linux 暫存登入資料夾由 [#403](https://github.com/GangeWang/AI-Room-Native/issues/403) 追蹤。先前的 #400、#401 已有上述審查與複審留言。這一批沒有替其他人簽核。
