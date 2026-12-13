# macOS 專案副本與寫入失敗驗證

## #203 刪除後從系統垃圾桶還原

在 Mac 建立獨立驗收版。沿用產品的專案工作區、`ProjectFlowCoordinator.delete` 和預設的 `FileManager.trashItem`。只在驗收副本的入口使用新的 bundle ID、隔離資料夾和暫時的測試金鑰，停用背景工作與更新。操作期間不啟動模型。請勿拿正式存檔或既有專案做這項測試。

1. 在新的 `LocalStateStore` 寫入一筆 `ProjectFlow`，成員選 Claude 和 Codex。新增一筆 `TeamRoom`，將 `projectID` 與 `roomID` 互相連結。舊版 `projects` 保持空白。
2. 在獨立的原始資料夾放文字檔與二進位檔。在 `flows/<專案 UUID>/tasks/unaccepted` 放內容不同的同名文字檔、二進位檔及一個中文檔名的新檔。記錄兩邊的目錄清單、SHA-256、權限、大小、檔案編號與修改時間。
3. 在專案工作區對該筆專案按右鍵，選「刪除專案紀錄」。先取消，核對專案仍在。再次操作並確認刪除，檢查畫面清空，從同一個測試 store 重新解密讀回，確認專案及相連會議室都已移除，副本離開原位。
4. 在 Finder 的垃圾桶依剛才的完整 UUID 找到唯一的資料夾。選「放回原處」，確認回到該次驗收的 `flows/<專案 UUID>`。重新核對原始資料夾與副本的各項紀錄。放回的是工作檔案，已刪除的 App 紀錄不會自動重建。

在 `61d49b9` 與套用 #217 修正後的隔離版各驗一次，原始兩檔、未驗收三檔及目錄結構均吻合。另發現首頁沒有統計新式專案，另列 #247。

## #217 先設定檔案權限再替換

原先寫入新內容後才設為 `0600`，後一步拋錯時，專案仍留在記憶體，重讀卻已遺失專案和會議室。現在先在同一父目錄的私有暫存資料夾寫入並設定檔案權限，用同一磁碟區的 `rename` 一次替換。測試從內部初始化方法注入權限設定失敗，沒有更動正式檔案權限或金鑰。

在儲存庫根目錄執行下列兩組指令。第一組會跑八項測試。第二組只在獨立匯出目錄套用[反向補丁](ProtectedWrite_revert.patch)，保留測試與失敗模擬，把寫檔順序改回舊版。

```sh
cd "$(git rev-parse --show-toplevel)"
swift test --package-path macos --filter ProtectedWriteTests
AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --package-path macos
```

```sh
(
  set -eu
  cd "$(git rev-parse --show-toplevel)"
  patch=docs/verification/ProtectedWrite_revert.patch
  check=$(mktemp -d)
  git archive HEAD -- macos "$patch" | tar -xf - -C "$check"
  cd "$check"
  git apply --check "$patch"
  git apply "$patch"
  if swift test --package-path macos --filter ProtectedWriteTests > reverse.log 2>&1
  then
    echo "反向測試意外全過"
    exit 1
  fi
  grep '^Test Case .* failed (' reverse.log
  test "$(grep -c '^Test Case .* failed (' reverse.log)" -eq 4
  git apply -R "$patch"
  swift test --package-path macos --filter ProtectedWriteTests
)
```

反向測試預期四個案例失敗，涵蓋首次寫入、附件覆寫、刪除專案與還原。實測共七個斷言失敗。撤銷後八項全過，另四項涵蓋備份失敗、圓桌附件預備失敗、最後替換失敗及成功寫入的檔案權限。

本輪只驗證單次寫入的失敗邊界。程序遭強制中止時的復原、跨多個檔案的整體交易與失敗後的殘留檔清理，仍要分別評估，見 #216、#221。

## 最終回歸

整合 #246 的 `47e2f64` 後，`72826ed` 共 909 項，892 通過、17 項既有跳過、0 失敗。逐名核對原 901 項結果不變。八項新測試全過。AI Room 控制 OBS 33.0.3 在本機錄影，收到字幕且「全部中止」停止錄影。影片 H.264 1920×1080 及 AAC，5.205 秒，讀回 311 幀。退出輔助指令回報 -128，已確認原設定檔和場景集合還原，沒有 OBS 程序或測試監聽殘留。未對外直播。
