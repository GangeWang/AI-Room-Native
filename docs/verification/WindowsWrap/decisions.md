# 指揮室的拒絕與核准回覆（#499）

[codex windwos換核]　2026-12-29。Windows 11 26300 x64、NTFS、Swift 6.4.4、Git for Windows 2.56.1、PowerShell 7。以 `2ab1f898` 為基準，只修改測試，限制在同一組 4 核 8 緒（0xFF）。

## 要查的現象

[#499](https://github.com/GangeWang/AI-Room-Native/issues/499) 先前只有「等不到 commandRooms.decide」的紀錄，缺少呼叫編號和決定種類。同時間的程序取樣曾連續看到長時間存活的 Git 子程序。核准會用 Git 重新檢查快照、建立提交及更新 HEAD。舊紀錄不能定位當時執行的命令，也不能證明曾遺失回覆。

[測試客戶端](../../../cli/Tests/AIROOMHostTests/HostBench.swift) 先按編號訂閱回覆，再由 [CommandBench](../../../cli/Tests/AIROOMHostTests/CommandBench.swift) 將資料交給 HostSession。收到 JSON 回覆便從輸出執行緒通知等待者，避免每 2 毫秒掃描所有訊息。即使回覆先到，也會保留第一筆時間。從進入 HostSession 到客戶端收到相符回覆仍限 30 秒。只有決定的種類、編號與單調時鐘會出現在計時紀錄。結束測試時也關閉輸出執行緒。

## 正向驗收

在儲存庫根目錄以隔離的暫存資料夾執行。[原案例與回覆順序測試](../../../cli/Tests/AIROOMHostTests/CommandRoomsPageTests.swift) 使用合成專案與真 Git，不啟動真實模型或存取遠端儲存庫。

```powershell
swift test -j 4 --filter '^AIROOMHostTests\.CommandRoomsPageTests/'
```

- 在副本刪除 `old/menu-2019.html`，先拒絕提交。原始 HEAD 必須不變，該路徑仍留在未提交清單，工作紀錄沒有提交。
- 再次認領、申請並核准。核對副本 HEAD 確實改變且與房間紀錄相同、工作樹乾淨、該檔消失、原始專案的舊菜單仍在。歷史由新到舊為 approved、rejected。
- 另一案先送回 17，再送無關的檢視，最後送回 16。核對兩筆回覆的歸屬和時間，未回覆的 18 不得取得結果。

修改前單跑刪除決定通過，3.482 秒。修改後 19 項指揮室測試全過，刪除決定 4.680 秒。另用同一份執行檔重跑以下三個案例 5 次，共 15/15。首次本機建置曾需調整測試初始化和 actor 等待，首輪新增 Git 檢查誤指向資料根。改用 Host 的 `command-rooms` 子目錄後才取得正確的私有 Git 資料。

```powershell
$filter = 'testAnApprovedDeletionIsCommittedAndARejectedOneStays|testRepliesAreMatchedByIDAndBufferedBeforeTheWait|testBodyShowHandsBackBothRigsAndIgnoresThePreviousSpeakersLateLine'
1..5 | ForEach-Object { swift test --skip-build -j 1 --filter $filter }
```

| 輪次 | 拒絕 ID 16（毫秒） | 核准 ID 17（毫秒） | 整個刪除案例（秒） | 回覆順序（秒） | 直播交棒（秒） |
|---:|---:|---:|---:|---:|---:|
| 1 | 0.9844 | 883.9059 | 4.549 | 0.001 | 0.872 |
| 2 | 1.0756 | 853.7027 | 4.600 | 0.002 | 0.996 |
| 3 | 0.9307 | 826.2608 | 4.304 | 0.001 | 0.819 |
| 4 | 1.1649 | 1147.8736 | 4.970 | 0.000 | 1.009 |
| 5 | 1.0339 | 945.7773 | 4.758 | 0.001 | 0.856 |

## 反向驗證

在另一份隔離副本用 `swift test -j 3 --filter` 選取各案例，每次只改一處，重編後確認預期失敗，再還原並比對原始檔。

1. 在 `HostSession.carryOut` 讓核准作業執行完成後不傳送成功回覆，保留拒絕回覆。ID 16 正常收到，刪除案例在 30.014 秒後明確指出 `commandRooms.decide approve id=17` 未收到及時回覆。
2. 將測試客戶端的 16、17 通知對調，回覆順序案例的時間比較各失敗一次。

還原後兩案分別在 3.280、0.001 秒通過，連同交棒案例共 3/3。沒有延長逾時、重送決定或改動產品的核准、拒絕規則。這次沒有自然重現原始逾時，無法保證真實 Git 在任意負載下都能在期限內完成。

自審後另補初始化丟錯時釋放測試輸出，以及同一時鐘刻度的檢查。只送回 ID 17，ID 16 必須保持空白。再跑兩組反向，漏回核准於 30.003 秒失敗，通知對調則另外觸發 ID 16 不應有值及 17 不應為空的斷言。還原並比對來源後三案分別 3.930、0.001、0.993 秒通過。
