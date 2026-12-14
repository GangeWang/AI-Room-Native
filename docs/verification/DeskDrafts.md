# 工位話題與草稿驗收（#266）

基準為合併 #268 後的 `6df2748`。這一批沿用存檔順序，以該成員最後一個未封存的話題為準。側欄依日期排序不影響草稿歸屬。

## 自動驗收

在 `macos` 目錄執行，先確認 CI 的完整結果，再視需要單獨重跑。

```sh
swift build --build-tests
swift test --skip-build
swift test --skip-build --filter 'DeskDraftCoordinatorTests|ChatDraftBookTests|DeskEngineTests|DeskStoreTests|WorkbenchSharedStateTests|RecoveryTests'
```

- 比對基線的 955 個測試名稱和結果，另有六個新增案例。保留原本的實機條件，確認沒有多跳過測試。
- `DeskDraftCoordinatorTests` 檢查多話題的安全備份、全部封存或尚無話題的重載、切換前的阻擋與延遲存檔、空話題重用、附件存取和超長輸入。
- `DeskEngineTests` 檢查模型設定寫到正確話題，重新開啟後目標跟著改變。舊測試繼續檢查實際 App 綁定、延遲儲存、復原、移除成員和失敗時保留草稿。

## Mac 實機交接

可與 [#265](https://github.com/GangeWang/AI-Room-Native/issues/265) 和 [#269](https://github.com/GangeWang/AI-Room-Native/issues/269) 共用隔離的測試資料與同一個安裝版本。以下是待驗收項目。

1. 選兩位現有成員。第一位用有對話的話題 A，輸入合成草稿並附小文字檔，編輯後立刻開 B。B 不應帶入 A 的內容。另一位的草稿應保持原樣。
2. 在 B 只附檔，切回 A 並等超過 800 毫秒。確認兩份草稿與附件各自保留，移除 B 的附件後重啟，A 的附件仍可讀。
3. 輸入超過 30,000 字的合成文字後嘗試送出。應提示過長、保留輸入與附件，沒有發送請求。存檔中的草稿仍依既有限制最多保存 30,000 字。
4. 搭配 [還原流程](AppCore215.md) 核對還原前的安全副本包含正確話題的待存草稿。確認、取消與重試後，舊計時器都不能把還原後的內容蓋掉。
5. 依 [啟動流程](LaunchSequence.md) 由 AI Room 控制 OBS 本機錄影、確認字幕及全部中止，完成後還原測試設定。不要公開推流。

記錄驗收的 commit、通過和未測項目。各張實機驗收單依自身完成條件註記。
