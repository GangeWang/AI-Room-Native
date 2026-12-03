# Windows 恢復流程交接

2026-12-03 跟進 macOS 的 PR #63–#67，基準為 main 的 a053f4e。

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
