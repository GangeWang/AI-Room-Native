# 固定 OBS 測試的重查、開場與停止時序，保留正式時限（#472、#491、#498）

作者驗證 Codex 2026-12-31 21:32 +08:00，macOS 27.3 arm64、Apple Swift 6.4。獨立分支的 56 項聚焦測試全過，無跳過。預期指定案例全過，驗證後再核對全部來源。

[逐案結果](focused.tsv) · [本批來源指紋](source-files.sha256)

在乾淨的獨立副本根目錄執行，沒有使用正式資料或模型帳號。Windows 建置及測試另需先把整棵程序樹限制在同一組 4 個實體核心。

```sh
swift test --disable-automatic-resolution -j 4 --filter 'OBSOpeningSafetyTests|OBSStopNoticeTests|OBSAudioRefreshTests|OBSLiveOutputTests|OBSProgramSceneTests|OBSStopWaitTests|OBSSceneTests'
```

獨立分支從 main 289b95be 建立，不含 #530、2C 或附件修復。正式預設仍使用 ContinuousClock 和 Task.sleep。前置 Mac 反向分別將一秒期限提前到查詢前、把停止計時提前到收到回覆前，新增案例分別觸發 3 和 7 個斷言失敗，還原後各通過。

依柑橘指示先行送審。獨立版三平台全量、反向驗證、OBS 實錄、CI 與 Claude 審查另列。

聚焦測試日誌的 SHA-256 為 `1928efb12087d506b97ee3a6aeae98e0c1fda91bbd84dfddc071e10fe99b33dd`。
