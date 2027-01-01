# 修復含未完成附件交易的本機還原、缺件提示和並行讀取（#516、#517、#518）

作者驗證 Codex 2026-12-31 21:32 +08:00，macOS 27.3 arm64、Apple Swift 6.4。獨立分支的 114 項聚焦測試全過，無跳過。預期指定案例全過，驗證後再核對全部來源。

[逐案結果](focused.tsv) · [本批來源指紋](source-files.sha256)

在乾淨的獨立副本根目錄執行，沒有使用正式資料或模型帳號。Windows 建置及測試另需先把整棵程序樹限制在同一組 4 個實體核心。

```sh
swift test --disable-automatic-resolution -j 4 --filter 'ConcurrentMaterialAccessTests|TransferredRepairTests|InterruptedMaterialTests|InterruptedRepairTests|StateOnlyRecoveryTests|BackupPresentationTests|AttachmentRepairNoticeTests|BackupPreviewTests|ManualBackupDraftTests|MaterialTransactionTests|ProtectedWriteTests|FilePublicationTests'
```

獨立分支從 main 289b95be 建立，沒有引入 #530 或 2C 的測試和專案復原程式。原先 0dea29df 之上的候選版三平台合計 7,983 通過、35 既有跳過及 78 次反向測試，含 OBS 實錄、Windows 驗包與搬遷。這些是先前候選版的結果。

依柑橘指示先行送審。獨立版三平台全量、反向驗證、OBS 實錄、CI 與 Claude 審查另列。

聚焦測試日誌的 SHA-256 為 `3c6ef6bb37f59d6457c150602c97b5d7ab7e6e3dc795c05d1bca882614629c73`。
