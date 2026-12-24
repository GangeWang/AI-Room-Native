## Codex 複驗通過 · #430

［驗證 Codex 2026-12-24 19:19 +08:00］我在 [`fb4ced6`](https://github.com/GangeWang/AI-Room-Native/commit/fb4ced6b271c72e0fa4d26c00638f2f8bf42ec66)（0.6.0，1146）複驗 [I10 的開播按鈕](https://github.com/GangeWang/AI-Room-Native/pull/430#issuecomment-8030196603)。**原保留項已解除。** 我同意 #308 通過，#307 和 #372 維持前次驗收結論。[修正 `ba6dfc5`](https://github.com/GangeWang/AI-Room-Native/commit/ba6dfc59ea03a492b978230cda46c472228294ca) 到這一版的 macos 內容相同。

### 補測與實機結果

Mac arm64、macOS 27.3、Xcode 27.0、Swift 6.4。兩位主持人從頭到尾都勾選，主題非空。我分別在安裝版檢查整個工作台，在隔離 XCTest 單獨掛載直播頁，從 AX 樹讀取按鈕本身的 enabled。單獨掛載可排除提示框遮住其他控制項造成的假通過。

| 階段 | 直播頁的開始直播 | 安裝版實測 |
|---|---|---|
| 正常載入 | 可用 | QA430-pending，Claude Code、Codex 的勾選值均為 1 |
| 首次等待覆蓋 | 停用 | 只剩「取消」「繼續覆蓋目前資料」 |
| 取消後只在記憶體 | 停用 | 兩個勾選值仍為 1，試按後維持 OFF AIR |
| 重試等待覆蓋 | 停用 | 同樣兩個動作。⌘Q 再取消，回到原問題 |
| 確認覆蓋後 | 可用 | 從同一個直播間開播，兩位本機替身各回覆一次，完成 2 輪後手動停播 |

實機先建立手動備份，保持程式開啟，只把隔離主檔換成 24 位元組的 `SYNTHETIC-UNREADABLE-279`。兩次等待時主檔、手動備份及呼叫紀錄都沒變，各多一份內容相同的不可讀原檔保護副本。確認覆蓋後才執行開播。Core 的啟動保護保留。沒有額外增加介面、依賴或工作台職責。

### 反向驗證

在 PR 以外的隔離副本，把下方斷言加進 `LiveStartButtonTests.testStartFollowsStorageWhenTheRoomAndItsHostsAlreadyExist`。先跑通，再每次只改一項，以 `swift test -j 3 --filter LiveStartButtonTests` 重跑，逐一還原。

| 刻意改動 | 該案實際失敗處 | 還原後 |
|---|---|---|
| 移除開播按鈕的 `!store.storageAvailable` | 首次等待、取消後、重試等待均誤亮，3 處 | 1/1 |
| 測試副本讓 `LiveStore.storageAvailable` 回傳 `archiveStore.storage != .memoryOnly` | **只在兩次等待誤亮**，2 處。原本三個狀態仍符合預期 | 1/1 |
| 把按鈕首個停用條件改成 `true` | 正常載入與還原後也停用，2 處 | 1/1 |

補測版再連跑三次通過，與 LiveStore、LiveProgramQuota、LiveShowEngine、Recovery 合跑 95/95。撤回補測後原版案例再跑通過。另獨立重跑[原 53 組反向驗證](https://github.com/GangeWang/AI-Room-Native/blob/fb4ced6b271c72e0fa4d26c00638f2f8bf42ec66/docs/verification/BFinalSignoff/codex/reverse-results.tsv)，每組改壞都有對應案例失敗，失敗名單與先前紀錄一致。還原後累計 681 次通過、0 失敗，4 次 ZCode 帳號測試略過。F-H 另加入啟停案後 6 敗，還原後 16/16 過。X-1 的額度恢復案另單跑確認失敗，還原後 1/1 過。最後逐檔比對兩份隔離副本，Sources 和 Tests 均回到 `fb4ced6`。

### 此次全量與 OBS

| 實測 | 通過 | 失敗 | 略過 |
|---|---:|---:|---:|
| Mac | 1,696 | 0 | 17 |
| Mac 無畫面 | 417 | 0 | 0 |
| Linux x86_64（Swift 6.4.3） | 1,170 | 0 | 9 |
| Windows x86_64（Swift 6.4.3） | 1,012 | 76 | 76 |

以 [1139 逐案清單](https://github.com/GangeWang/AI-Room-Native/blob/fb4ced6b271c72e0fa4d26c00638f2f8bf42ec66/docs/verification/BFinalSignoff/codex/cases.tsv) 比對，既有案例結果未變。三平台各新增 4 個額度案例，Mac 再多 1 個開播按鈕案例，全部通過。Windows 失敗仍為 #386（67）、#387（1）、#388（6）、#389（2）。兩台的直播相關篩選各 79/79。略過原因同前次，包含選用的真實服務、雙 VTS、線上更新與 Windows 固定 Git 路徑。

OBS 33.0.3 由 1146 控制，測試場景只擷取 AI Room。第一場 3 輪自然收播 22.720 秒，第二場上限 12 輪，插話 `TEAL1146`，完成 5 輪後手動停播 31.125 秒。兩場各啟停一次、零推流、字幕送達。H.264 1080p、AAC 48 kHz 雙聲道，完整解碼，峰值分別為 25,470 與 25,503。OBS 設定各 12/12 一致。原安裝版 1024 已還原，簽章有效、41/41 檔案相符，367 個日常檔案的長度、雜湊、修改時間相符。

重跑步驟沿用[既有驗收說明](https://github.com/GangeWang/AI-Room-Native/blob/fb4ced6b271c72e0fa4d26c00638f2f8bf42ec66/docs/verification/BFinal307/Rerun.md)，使用 1146，Mac、Linux 執行 `swift test -j 5`，Windows 執行 `swift test -j 8`。Mac 另跑無畫面、套件、SwiftPM Debug 與 Release 用戶端（129 鍵、雙語），兩台遠端另跑 Release Core 及套件，皆通過。

本輪針對 I10 補驗，未重跑前次 937 換版匯入和四個真實帳號工位，未啟動 VTS、ZCode 真實服務或公開推流。GitHub [Mac CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/51571092000) 與 [Linux CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/51571091963) 另行通過。


### 本機附件

[GitHub 已署名的複驗紀錄](https://github.com/GangeWang/AI-Room-Native/pull/430#pullrequestreview-6495400700) · [測試差異檔](waiting.patch)

在乾淨的 `fb4ced6` 隔離副本根目錄執行 `git apply --check /path/to/waiting.patch`，然後 `git apply /path/to/waiting.patch`。進入 macos 後依上面指令跑測試。這份補測僅延伸既有測試，新增兩次等待斷言。未推送修改，未合併 PR。

- [四目標全量清單](cases.tsv)與[其他套件、補測、重跑](additional.tsv)。後者含三個刻意改壞的測試結果，獨立於全量。
- [81 筆不變量對照](invariants.tsv)、[原 53 組改動和還原](reverse-results.tsv)、[失敗斷言位置](reverse-failures.tsv)、[額外兩組篩選](reverse-extra.tsv)、[等待狀態三組反向](pending-reverse.tsv)。X-1 的一筆案例沒有輸出斷言行號，該處 0 只代表沒有可解析的行號。
- [存檔雜湊](storage.tsv)、[OBS 影音核對](obs1146.tsv)。本機驗收停用外部推流，合成場景主題 QA236、兩個替身主持、間隔 4 秒，開啟語音。以 ffprobe 讀取媒體軌，ffmpeg 完整解碼並以 16 位元有號 PCM 檢查非靜音。沒有辨識每句語音內容。
- 預設 SDK 路徑失效，打包時單獨指定 `SDKROOT=/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk`。未改系統設定，結束時注音輸入法與測前一致。
