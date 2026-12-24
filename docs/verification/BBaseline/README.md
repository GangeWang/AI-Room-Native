# B 段基線（換核與之後的對照用）

**本基線接替 [06b37de](../ABaseline/README.md)。** 06b37de（#366 合併點，2026-12-18）是 B 段（獨立交付 Core）開工前的起點。B 段在 #430 合併後結束，之後的 PR 改以這裡為準。

## 固定點

這裡有兩個提交，用途不同：

| | 產品基線 | 測試基線 |
|---|---|---|
| 提交 | [c055fb8](https://github.com/GangeWang/AI-Room-Native/commit/c055fb8bf62307b2d6b4e38e6193e2274a0f0f4a)（#430 合併點） | [c34ab3e](https://github.com/GangeWang/AI-Room-Native/commit/c34ab3e9a3cc8b868297973721269eb9f4279199)（#431） |
| 用來比對 | 產品碼的累積差異、既有問題 | 測試程式、測資雜湊 |
| `macos` 樹 | `64c1540280bf19db5ecf3b9a69e347fa7ac5dd37` | `8a3e0adaf408baba937b4ecfa09f031786432ba4` |
| `macos/Sources` 樹 | `8ea4be5f2314fbadf1d0543278c2855e5a6b1ec4` | 相同 |
| `macos/Sources/AIROOMCore` 樹 | `7d1746096062a40f173b14b637e73a3aedad6d8e` | 相同 |

測試基線比產品基線多了 0.7.0 存檔樣本和 5 個測試，產品碼完全相同。**要重跑測試或讀第六份測資，請取出 c34ab3e**，c055fb8 裡沒有這些檔案。

**逐名清單例外，請用目前這份 [cases.tsv](cases.tsv)**（SHA-256 `d9726f50c5765eff61d9a936edb772f426f53b424824d9259633a9f45e428fce`）。c34ab3e 裡的舊清單把一個 Windows 專屬案例的模組寫錯，結果和總數沒有受影響。

- 版本：兩個提交的 `VERSION` 都還是 0.6.0。預定以 0.7.0 發行，由下一個 PR 只改 `VERSION`，`macos/Sources` 樹應該維持不變。
- 執行環境：macOS 27.3（26C62）arm64、Xcode 27.0（27A266a）、Swift 6.4；Linux 和 Windows 都是 x86_64、Swift 6.4.3，Windows 使用 NTFS。

同樣的數字也整理在 [baseline.json](baseline.json)，方便程式比對。核對方式：

```bash
git rev-parse <提交>:macos/Sources
```

［補充 Claude 2026-12-24 23:44 +08:00］共用核心之後移到根目錄的 [core/](../../../core/README.md)。兩個基線提交裡的檔案仍在原位，取出 c055fb8 或 c34ab3e 時請用當時的 `macos/` 路徑。搬移之後的提交沒有完整的 `macos/Sources` 可比，改用各模組的樹，搬移前後相同：

| 模組（原 `macos/Sources/`，現 `core/Sources/`） | 樹 |
|---|---|
| `AIROOMCore` | `7d1746096062a40f173b14b637e73a3aedad6d8e` |
| `AIROOMPresentation` | `dfc34bb53ceb2ed52184ebc2ff3c89556bc46fd3` |
| `AIROOMProcesses` | `f4dec1b7c9e2593cee9a4aaff5b03052869b86d7` |
| `AIROOMGit` | `b0daf6473a045236247eee651856d2d88eb34864` |
| `AIROOMStage` | `819a10ef33b4e33f147863dc419da2cd47ed5f3e` |
| `AIROOMTransport` | `7ef2ac284b47fde4590497227301bd64e94fa0d1` |
| `AIROOMIdentity` | `866fdd7350f98ecdca4b82683f6268c73b03f01f` |
| `AIROOMCommandWire` | `3e79b52c84b638cf9f9cfed08f671726095cda76` |

## 怎麼用

- 之後每個 PR 都拿 `c055fb8..head` 的累積差異（加上 `-M`，讓 git 認出搬移的檔案）對照[不變量清單](../../../invariants.md)（I1–I24）。
- 測試結果對照[逐名清單](cases.tsv)：名稱不可消失，結果不可退步。
- 審查找到既有問題時寫「c055fb8 就有」。要分辨是不是 B 段造成的，再往回對 06b37de。
- **Windows 換核**：共用 Core 在 Windows 的起點是下面的 76 筆失敗和 76 筆略過，逐案列在 `windows` 欄。換核的每一階段應該讓這兩個數字變小，不能新增。
- 06b37de 起的舊紀錄保留原樣。

## 基線內容

### 測試名單

[逐名清單](cases.tsv)共 1,722 個名稱，四個批次都在 c34ab3e 執行。完整名稱取自各平台的 `swift test list --skip-build`，類別和方法之間的斜線換成點；無畫面批次的測試檔由腳本從 `AIROOMCoreTests` 複製，所以列在同一個模組。更新清單時也請照這個方式，不要從簡稱推測模組。

| 批次 | 通過 | 失敗 | 略過 |
|---|---:|---:|---:|
| Mac 全量（`swift test`） | 1,701 | 0 | 17 |
| Mac 獨立無畫面（[test-headless.sh](../../../core/Scripts/test-headless.sh)） | 418 | 0 | 0 |
| Linux 全量 | 1,175 | 0 | 9 |
| Windows 全量 | 1,017 | 76 | 76 |

- Mac 的其他套件也通過：workspace 23、material 15、media 7、execution 8、companions，以及 Debug 和 Release 的外部用戶端。Core 相依圖檢查通過，`Package.resolved` 沒有改變。
- `a_segment` 欄是 06b37de 的 Mac 全量結果。A 段的 1,277 個名稱全部存在，結果逐項相同；無畫面批次的 231 個也一樣。
- 比 #430 複驗時的 1146 多 5 個名稱，都是這次新增的 0.7.0 存檔測試。三平台和無畫面批次原有的 1,717 個名稱，結果都沒有改變。
- Windows 的失敗由 #386（67）、#387（1）、#388（6）、#389（2）追蹤。略過的 76 筆有 67 筆是因為測試固定使用 `/usr/bin/git`。

### 測資

| 檔案 | SHA-256 | 用途 |
|---|---|---|
| [desk-replay.json](../../../core/Tests/Fixtures/desk-replay.json) | `73cac73cf7741e52f378df4260154d151dd50c76cb15e7733dfd0b6d01e8e2c8` | 工位 16 個檢查點，Mac 與無畫面兩端各自重播 |
| [interface-279.json](../../../core/Tests/Fixtures/interface-279.json) | `458bbe0b8dfc453676bd8722b5faab269b0c7b1868b0f38d1f9558d20d2e8afb` | #279 介面盤點 |
| [legacy-state-0.2.49.json](../../../core/Tests/AIROOMCoreTests/Fixtures/legacy-state-0.2.49.json) | `0d7ee362fcbf99b9816ddfa17ffdcfa4aeaa074eb59625cf4b6737e51d869a49` | 0.2.49 舊存檔 |
| [state-0.4.0.json](../../../core/Tests/AIROOMCoreTests/Fixtures/state-0.4.0.json) | `b1d6783e73e1a020bbab817c4d7a2a7a01f3a555dedaa93a7a33fc95f98b3a96` | 0.4.0 存檔 |
| [state-0.6.0.json](../../../core/Tests/AIROOMCoreTests/Fixtures/state-0.6.0.json) | `74ea4d7fa8cf49bcc80da878cf4a7346bd41b5247ce1f3871f43e5915146e168` | 0.6.0 存檔 |
| [state-0.7.0.json](../../../core/Tests/AIROOMCoreTests/Fixtures/state-0.7.0.json) | `74e7b0178df8d2f59accc285928dd8648f0d8c00db69314317a78c161e65c930` | **本次新增**，0.7.0 存檔 |

前五份的雜湊和 A 段基線相同。

**0.6.0 之後的存檔變化**。逐一比對兩個提交的可存檔型別，`SavedState` 的頂層欄位沒有增減，存檔主檔的變動只有兩處：

- 對話訊息多了 `delivery`，記下回覆是完成、進行中、中斷還是失敗。舊存檔沒有這個欄位，讀成空值。
- 成員和額度等待裡的執行程式，如果這個版本不認得，會保留原來的文字並暫停該成員，不再改寫成別的程式（#224）。

主檔以外，附件交易的暫存標記多了 `wideDirectory`，只在目錄編號超過 64 位元的檔案系統使用（#377）。Mac 寫出的內容不變，由 `MaterialTransactionTests` 核對。

**0.7.0 存檔樣本**。以 0.6.0 樣本為底，指揮室的內容逐值不變，另外加入上面兩處變化，並補滿 A 段基線列出的 [71 個空白欄位](../ABaseline/uncovered-fields.tsv)。用反射走過解碼後的內容，沒有空集合或沒填的欄位。

這些欄位多半寫成「讀不懂就當成空的」，樣本裡沒有內容時，欄位壞掉也不會有測試失敗。自動對話、每日開場和新增的排程都設成關閉，避免拿樣本開 App 時送出請求。

[SavedStateCompatibilityTests](../../../core/Tests/AIROOMCoreTests/SavedStateCompatibilityTests.swift) 讀回重點欄位，並把重新編碼的 JSON 和原檔逐值比對。[DeliveryReplayTests](../../../core/Tests/AIROOMCoreTests/DeliveryReplayTests.swift) 用無畫面宿主和測試替身 `ReplayProtector`：第一次啟動把 `state.json` 搬移到 `state.aesgcm`，確認舊檔移除；第二次冷啟動再核對指定欄位。替身只在明文前加兩個識別位元組，**不能證明正式加密或鑰匙圈相容**，那部分見 [#372 的實機紀錄](../BFinalSignoff/README.md#372-舊存檔換新版)。

**反向驗證**。每次只改一處 Core，跑上面兩組共 15 個案例，改完還原（在 9725ca4 執行，之後測試只改了排程的取值寫法）：

| 改動 | 0.7.0 樣本 | 0.2.49、0.4.0、0.6.0 樣本 |
|---|---|---|
| 不讀成員關係 | 2 項失敗 | 全過，抓不到 |
| 不讀茶歇室舉手 | 2 項失敗 | 全過，抓不到 |
| 不讀專案任務的爭議 | 2 項失敗 | 全過，抓不到 |
| 存檔時把不認得的程式改寫掉 | 1 項失敗 | 全過，抓不到 |
| 不讀回覆的結束狀態 | 2 項失敗 | 全過，抓不到 |

還原後 15 項全過，`macos/Sources` 沒有差異。另外把樣本的排程縮成 2、1、0 筆，都只有負責的那一項失敗，其他 14 項照常跑完。

### 架構數字

和 [AGENTS.md](../../../AGENTS.md) 及 [ArchitectureBudgetTests](../../../macos/Tests/AIROOMNativeTests/ArchitectureBudgetTests.swift) 相同：

| | 06b37de | c055fb8 |
|---|---:|---:|
| `WorkbenchModel` 函式 | 42 | 30 |
| `WorkbenchModel` 實例屬性 | 28 | 2 |
| `WorkbenchModel` `@Published` | 3 | 2 |
| Mac 最長原始檔 | 769 行 | 737 行（`StudioDesign.swift`） |
| Mac 最長測試檔 | 1,150 行 | 1,156 行（`RecoveryTests.swift`） |

- Windows 六個基線檔的行數和 AGENTS.md 逐一相同。這次只核對行數，沒有建置現行的 .NET 版。
- 相對 06b37de，`macos` 有 431 個路徑變更（+25,806／−6,208），共 177 個非合併提交、40 個合併提交。
- 06b37de 時 Core 在 Linux 有四個編譯錯誤。現在 Linux 和 Windows 都能建置並跑全量，Linux 是合併前的必要檢查。

### 實機

三項最後驗收（#307、#308、#372）由 Claude 和 Codex 各自完成，見[最後版本驗收](../BFinalSignoff/README.md)。主要流程用 1139，開播按鈕的修正用 1144 和 1146 驗過，產品碼和本基線相同。

這份基線沒有重跑實機項目。0.7.0 發版前的安裝核對另外記錄。

### 未驗與保留

- Windows 接入共用 Core 前的缺口：#386、#387、#388、#389，總表是 [#391](https://github.com/GangeWang/AI-Room-Native/issues/391)。現行 .NET 版不在本基線範圍。
- [#363](https://github.com/GangeWang/AI-Room-Native/issues/363)：系統語音聽感不合格，要換引擎。
- [#365](https://github.com/GangeWang/AI-Room-Native/issues/365)：沒有測過注音以外的輸入法，已徵求協助。
- Mac 略過的 17 筆是真實帳號、ZCode、雙 VTube Studio 和線上版本檢查，其中 4 筆 ZCode 目前沒有可用的訂閱。公開推流從來沒有實際跑過。
- `AccountProbeTests.testTimeoutReapsAChildThatIgnoresTermination` 的 0.75 秒時限偏緊，子程式太晚啟動時會偶發失敗。原因和重現方式見[驗收紀錄](../BFinalSignoff/README.md#codex-對修正版的複驗)，產品行為沒有問題。
