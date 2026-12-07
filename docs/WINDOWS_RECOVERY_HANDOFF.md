# Windows 恢復流程交接

2026-12-03 跟進 macOS 的 PR #63–#67，基準為 main 的 a053f4e。

## 2026-12-07 指揮室建立與 Git 工作區

- 在側邊欄的「指揮室」按「新增指揮室」，選擇已有 commit 的本機 Git 專案、指揮官、參與成員及預算，填入目標。預算 0 表示無上限。從子資料夾選取時，確認畫面會顯示實際的 Git 根目錄與提交。
- 確認後先加密存檔，再從指定 commit 建立專案下的 `.airoom-wip` 和獨立分支。Git 資料放在使用者的 `LocalAppData/AIROOMNative/command-rooms`，並將工作區加入原專案的本機 Git 排除清單。原分支、暫存區和未提交檔案都會保留。
- 準備中可按「取消準備」或「全部中止」。取消或失敗會保留房間紀錄和已建立的檔案。關閉程式會等待準備作業停止，重啟後可查看中斷紀錄。若停在「準備中」且沒有完成紀錄，先核對工作區與獨立 Git 目錄，再建立新的指揮室。
- 目前接受已有 commit 的主要 Git 工作目錄。Git 初始化、連結式工作樹、指揮官會話、派工、執行核准、Git 交付和升級專案仍待跟進。

### SOLID 驗證

| 原則 | 核對結果 |
| --- | --- |
| S 單一職責 | 表單收集輸入，`CommandRoomSetup` 排定檢查點與建立流程，`CommandRoomArchive` 合併存檔，`CommandRoomWorkspace` 管理 Git 工作區。WinUI 建立服務保有取消狀態。 |
| O 開放封閉 | Git 程序、工作區和存檔檢查點可替換。指揮官資格由同一規則供表單及送出時使用。 |
| L 里氏替換 | 用真實 Git 與替身驗證提交檢查。另測到首次存檔失敗時不開工、取消後保留紀錄、確認後 HEAD 變更就中止。 |
| I 介面隔離 | 工作區介面只提供檢查和準備，Git 介面只執行指令。兩者沒有依賴 UI、CLI 帳號或整個工作台介面。 |
| D 依賴反轉 | App 組合正式 Git 執行器及既有加密存檔鎖。核心流程接受替身與時鐘，不會載入 WinUI。 |

新檔均低於檔案上限，Core 沒有 UI 依賴，`WorkbenchModel` 未新增公開成員。既有 Windows 分支上 `WorkbenchModel`、`WorkbenchModel.Project`、`ProjectsPage.xaml.cs` 及 `ZCode.cs` 的絕對行數仍高於主線基準，本輪未增加這些檔案的行數。

## 2026-12-07 第一次跟進 main 0.4.0

- 基準為 main 的 `cddf58c`（PR #110）。從「設定與連接 → 資料與隱私」匯入 macOS 的加密匯出檔後，可在側邊欄「指揮室」查看房間、對話、任務、核准與交付紀錄。匯入預覽也會列出房間引用的資料夾路徑。
- Windows 保存、備份、還原與再匯出都會保留 `commandRooms` 和 `commandQuotaWaits` 的原始資料，包括未知欄位和無法顯示的房間。以 macOS 0.4.0 存檔樣本驗證 Windows 匯入，也涵蓋仍以數字保存部分狀態的舊版 Windows 匯出。
- 原工作副本缺少基準或工作目錄時，工位會保留剩餘的副本與舊輪次快照，再重建新副本。保留資料位在 `desk/copies/retained-…` 與 `desk/rounds/retained-…`。下一輪會開新 CLI 對話，帶上近期對話並提醒成員重新核對檔案。
- Windows 本機測試共 293 項，全數通過。x64 驗收版與 ARM64 Release 建置通過。實機 CLI 測試未列入本輪。
- 該輪提供指揮室唯讀紀錄。畫面、真實 OBS 和正式登入 CLI 的操作仍待實機驗收。

## PR #69 回歸更正

- OBS 必須在同一條連線收到對應啟動回覆和同一段輸出的事件，才能代為停止。手動停止後另開的輸出會保留。斷線或缺少事件時，請在 OBS 直接確認；可用「我已在 OBS 確認」清除待確認狀態。
- 工位寫回與撤銷會保存操作前後的獨立檔案快照，原檔、工作副本與基準使用同一份紀錄。中斷後可按「回復到操作前」，或在檔案總管查看紀錄。舊格式的紀錄保留供人工比對。個人資料夾中斷後可重建快照，並逐檔勾選要撤銷的變更。
- 手動備份先驗證能否解密並解碼。還原或匯入遇到損壞的目前存檔，會保留「未驗證原始副本」，並再確認是否覆蓋。備份只將待存的草稿與附件引用合併到磁碟內容，會保留磁碟上較新的設定。未驗證副本可在備份清單辨識。
- Windows 上覆寫既有檔案使用系統的檔案替換操作。ACL、SMB、FAT32、exFAT 與真實 OBS 仍需依各自實機環境覆驗。 [Microsoft 檔案替換說明](https://learn.microsoft.com/en-us/windows/win32/fileio/moving-and-replacing-files)

## 工作副本

- 工位與專案會顯示副本過濾的項目。圓桌會在已收到的準備或互評結果中顯示這些項目。
- 寫回前會比對原檔與基準。原資料夾已有同名項目時，新增檔案會報衝突。連續寫回保留同一輪開始前的基準，寫回衝突也會保留已成功寫回的紀錄。
- 工位個人資料夾的撤銷依該輪前後快照逐檔比對。同一資料夾其他話題的獨立修改會保留。撤銷範圍是普通檔案內容，空目錄、重新解析點與僅變更屬性的項目不在範圍內。
- 沒有完整快照格式的舊輪次，開始下一輪時會移到 `desk/rounds/retained-…`。若出現 `write-back.json`、`undo.json`、`undo-work.json` 或 `undo-baseline.json`，先複製整個工作副本目錄與輪次快照，再用紀錄內列出的目標、基準和工作副本路徑核對磁碟內容。基準交換中斷時一併保留 `baseline-next`、`baseline-previous`。重啟後會保留未完成的紀錄。
- 本機驗證使用一般 Windows 檔案系統。SMB、實體 FAT32 與 exFAT 的寫回和撤銷仍待覆驗。

## 備份、CLI 與直播

- 本機備份保留加密存檔的原始位元組。還原與匯入會先保險備份，再暫停排程、成員閒聊與每日開場。外部同機備份的預覽與還原上限是 128 MiB。
- CLI 可在準備副本、傳送前及等候回應時取消。Codex 的等待上限依輸出進度更新。已交給執行端的操作可能已完成，取消後可查閱工位與副本確認結果。
- 若 OBS 接受啟動要求後還沒回報 active，收播會保留該輸出的追蹤。可在「直播」或「舞台設定」重試停止。實際確認 OBS 的錄影與推流都停止後，可按「我已在 OBS 確認」清除追蹤。
- 圓桌可重試未完成的準備、繼續互評，或略過未完成的互評。圓桌與專案的頭像選人從同一列橫向捲動。

## 驗證

```powershell
dotnet test windows/AIROOMCore.Tests/AIROOMCore.Tests.csproj -c Release --filter 'FullyQualifiedName!~ZCodeAppServerLiveTests&FullyQualifiedName!~ProjectFlowLiveTests&FullyQualifiedName!~RoundtableLiveTests'
dotnet publish windows/AIROOMApp/AIROOMApp.csproj -c Release -r win-x64 -p:Platform=x64 --self-contained true
```

這輪以本機檔案與 OBS、CLI 替身驗證。Windows 新版的視窗與全螢幕外觀、真實 OBS 和已登入 CLI 的完整圓桌流程仍待實機確認。ZCode 實測等額度恢復。
