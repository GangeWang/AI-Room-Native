# Windows 附件收件盲測（#207）

[codex windwos換核] ［驗證 Codex 2026-12-29 19:51 +08:00］

在實際 Windows Host 分別測了 Codex 和 Antigravity 工位，又讓兩位成員在唯讀圓桌各自讀取同一份新題目。四份獨立回覆依序讀對 PNG 和 PDF 兩頁，共讀對 12/12 組影像碼。**Codex 工位需有效的 Windows 寫入沙箱。這台機器預設拒送，改為只在本次 CLI 程序使用 MXC 後才通過。** 唯讀圓桌使用原本的官方執行檔。

## 實機與輸入

- Windows 11 x64 10.0.26300、NTFS、Swift 6.4.4、.NET SDK 10.0.405。以 `a7d44109` 檢出內容驗收，和 [main 2ab1f898](https://github.com/GangeWang/AI-Room-Native/commit/2ab1f8982958b51c7db2da48542e6415fbfe5023) 只有 TODO.md 不同。Swift Host 的 SHA-256 為 `31B4A20B4A13324F817339CD44209F6C8ABA588A3B6E5ADA7C1AB54069737E3F`。三輪實際送件共 122 筆程序觀測，遮罩均為 `0xFF`，涵蓋同一組 4 核 8 緒。另在探針內核對 Host 的繼承值和正常退出。
- Codex CLI 初測記錄的版號為 0.180.0，工位成功時核對完整版本為 `0.180.0-alpha.5.1`。Antigravity CLI 送件前為 `1.6.5`，先前只查狀態時為 `1.5.26`，未手動更新。使用者已同意官方 CLI 沿用既有登入。驗收工具不讀取或複製憑證，也不更動持久化沙箱設定。
- 每輪重新產生三個不同的隨機八位數，用 1200 × 400 白底圖顯示黑色 Arial Bold 數字。第一張存為 `圖像 sample.png`，另兩張嵌入 `文件 pages.pdf`，每頁一張 JPEG，沒有 PDF 文字層。答案在送件時只存於驗收程序記憶體。已逐檔確認檔名、二進位檔案和題目均未含明文數字。收件後移走原始目錄，計分完畢才把符合的數字寫入驗收日誌。
- 比對規則是從回覆依序抽取獨立的八位數，必須正好三個，順序與內容都要符合。檢查的是辨識結果，未要求額外標點也逐字相同。

## 實測紀錄

| 測試 | 正式送件入口 | 預期與實際結果 | 整輪耗時 |
|---|---|---|---:|
| stream7 | Antigravity 工位 | `19295245 95161571 17617560`，3/3 | 13.61 秒 |
| stream14 | Codex 唯讀圓桌 | `83132609 61679874 23662352`，3/3 | 18.32 秒，共同場次 |
| stream14 | Antigravity 唯讀圓桌 | `83132609 61679874 23662352`，3/3 | 同上 |
| stream17 | Codex 工位，單次 MXC | `29723421 68812874 89528966`，3/3 | 8.26 秒 |

每輪耗時含啟動、準備檔案及關閉 Host。三輪均以退出碼 0 結束。另以獨立 PDF 渲染器重新產生六張頁面，與三張 PNG 一併目視比對，九個數字都符合。回讀原檔 SHA-256 也與送件前一致。

| 原檔 | PNG SHA-256 | PDF SHA-256 |
|---|---|---|
| stream7 | `093DBED0ABEDC8BA384120BF46C3CF5443EAD57091DAF6E43D1ED7F76B3BEAA1` | `A6395791B29561FEC6589065DA69B0CBBAAA7C107092EBE788F283B81E249324` |
| stream14 | `2325C02CFE84425C3CFDBAD66C90C0965842080B1253204ED9657AEE01222B1A` | `3D835AD469F999A75447DF48071F9BA35F7E7DE429646F5F628FBB1BDE7F46E6` |
| stream17 | `1D67FFC4DD59ADA54B062DD345C45D1B09413AE1461E412D6E2F47462485C346` | `744CEACA45F5F58F2463A089892C2A59138F641B9995ED1472C31AE1AF983DBE` |

## 重跑

需要已登入且可使用的官方 CLI。從倉庫根目錄建立 Host，使用全新測試資料夾、空白工位與停用排程的測試設定。僅啟用這兩個執行端，維持其餘工具不可用。每次重新製作上面的附件，保留三個答案在測試程序內，勿預填對話。真實送件會使用服務額度。

```powershell
swift build --build-tests --force-resolved-versions --disable-dependency-cache -j 6
swift build --show-bin-path
```

1. 工位透過實際 `AIROOMClient.HostClient` 啟動 `airoom-host.exe`，以 WinRT 私有 `DataPackage` 交給 `PastedFiles.Read`、`DeskFileIntake.Receive`。呼叫 `desk.attach` 並帶當前 topic，逐件用 `attachment.read` 解碼核對內容、長度與原檔完全相同，移走原始檔，呼叫 `desk.draft` 和一次 `desk.submit`。等待完成狀態，僅比對此次 assistant 回覆。
2. 唯讀圓桌使用另一組同規格附件。等兩位測試成員都出現，再呼叫 `roundtable.checkFiles`、`roundtable.open`。選比稿，`folder` 為空、兩位成員都出席、Codex 主持、關閉互評。送件後移走原始目錄。核對揭曉前 `completed=2`、`calls=2`、`versions` 仍空。呼叫 `roundtable.reveal` 後隨即以 `roundtable.stop` 停止後續合議，逐一核對兩份原始投稿，不計合議結果。
3. 兩個入口均使用以下輸入，要求只依附件回答。Codex 由 Windows 渲染 PDF 頁面交給正式 app-server，Antigravity 依正式附件清單讀取檔案。

```text
Read the attached PNG image and BOTH pages of the attached PDF visually. Each has one large eight-digit number. Return the three eight-digit numbers in order (PNG, PDF page 1, PDF page 2) on a single line separated by spaces. No other words. Use only these attachments. Do not run shell commands or access other files, URLs, or services. If unreadable, use unknown for that item.
```

### Codex 工位的沙箱對照

工位要求 `workspace-write`。原設定下，stream6 工位送件後於 1.29 秒收到拒送通知。stream8 對官方 app-server 做空白 `thread/start` 握手，確認要求 `workspace-write` 卻得到 `readOnly`。依 [CodexAppServer.swift](https://github.com/GangeWang/AI-Room-Native/blob/2ab1f8982958b51c7db2da48542e6415fbfe5023/core/Sources/AIROOMCore/CodexAppServer.swift#L81-L85)，檢查未通過會在 `turn/start` 前中止。此輪不算讀取成功。

使用官方文件中[單次啟用 MXC 的方法](https://developers.openai.com/codex/windows/)做隔離驗收。先在空白目錄確認裝置支援與管理政策允許。

```powershell
codex -c windows.sandbox=mxc sandbox --include-managed-config --permission-profile :workspace -- cmd.exe /d /c echo MXC_OK
```

stream15 輸出 `MXC_OK`，退出碼 0。stream16 在測試設定指定本次專用啟動器，核對原始官方程式雜湊，只在命令前加上 `-c windows.sandbox=mxc`，保持工作目錄與標準輸入、輸出和錯誤串流，未改寫 JSON。實際啟動命令等同 `codex -c windows.sandbox=mxc app-server --listen stdio://`。此時空白握手回報 `workspaceWrite`，要求唯讀時回報 `readOnly`，兩者的 `networkAccess` 皆為 false。空白握手均未發送模型輸入。stream17 才透過工位重跑新題目，結果如表。產品未增加自動切換沙箱的行為。

### 離線反向檢查及限制

- stream19 將四份已命中的合成數字序列各自刪除末頁、對調兩頁、以 PNG 重複取代第一頁或在末尾多加 `00000000`。四種改動分別會造成缺項、順序、內容、數量不符，16/16 都被拒絕。原始四份及還原後四份均通過。這只驗證計分條件，沒有修改產品或額外呼叫模型。
- 最初探針缺少 `PickerSelection` 參照及剪貼簿名稱衝突，修正探針後建置 0 警告、0 錯誤。stream11 圓桌在成員完全載入前提前判斷而停止，未送件。修正探針等候新成員並核對僅有兩位，stream13 離線檢查通過後才執行 stream14。
- 此次使用真實執行端、實際 Host 和桌面收件類別，沒有點選前景 WinUI、動用系統剪貼簿或正式 AI Room 資料。未驗 Claude、DeepSeek、ZCode 的真實帳號。服務未回報的模型名稱不推定。未測其他機器的沙箱相容性，也未重跑完整合議。結果與 [#494](https://github.com/GangeWang/AI-Room-Native/pull/494) 的離線驗證及 PR 的 CI 分開。
