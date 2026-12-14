# macOS 中斷復原驗收（#216、#221）

在專案根目錄執行以下指令，可單獨跑這七個案例。

```sh
swift test --package-path macos --filter 'InterruptedMaterialTests|testRecoveryBeforeTrashReopensOnlyTheDeletedProject|testAfterTrashRequiresTheOriginalDirectoryAndNeverMovesTwice'
```

## 覆蓋範圍

- #216 的 [ProjectFlowCoordinatorTests](../../macos/Tests/AIROOMCoreTests/ProjectFlowCoordinatorTests.swift) 用隔離資料夾模擬移到垃圾桶前、移動後但回執仍在的磁碟狀態。重啟後只還原原目錄對應的專案與會議室，專案保持暫停，保留未驗收內容和較新的使用者設定。原目錄還沒放回時，同名替代目錄和符號連結都不能復原。放回原目錄後可復原一次，沒有第二次移動。
- #221 的 [InterruptedMaterialTests](../../macos/Tests/AIROOMCoreTests/InterruptedMaterialTests.swift) 模擬附件安裝前、安裝後但存檔尚未替換、存檔已替換的三個時點，另讓撤回及目錄清理失敗。核對重新載入及可攜式匯出。未提交的附件應撤回，已提交的附件、先前備份的附件、同名替代檔和無標記的舊目錄應保留。

這些案例重建中斷時的檔案狀態。未在實機斷電、強制結束 App 或操作系統垃圾桶，亦未驗收恢復清單的畫面。附件交易需要同卷硬連結與目錄鎖。

## 反向驗證

[反向補丁](InterruptedRecovery_revert.patch) 讓專案查詢回傳空清單，並停用重開及匯出時的附件復原。測試不變。以下指令只操作暫存副本，請在包含本文件的提交執行。

```sh
(
  set -eu
  scratch="$(mktemp -d)"
  echo "驗收副本位於 $scratch"
  git archive HEAD macos AGENTS.md VERSION TODO.md docs/verification/InterruptedRecovery_revert.patch | tar -x -C "$scratch"
  cd "$scratch"
  patch=docs/verification/InterruptedRecovery_revert.patch
  filter='InterruptedMaterialTests|testRecoveryBeforeTrashReopensOnlyTheDeletedProject|testAfterTrashRequiresTheOriginalDirectoryAndNeverMovesTwice'
  git apply --check "$patch"
  git apply "$patch"
  if swift test --package-path macos --filter "$filter" >reverse.log 2>&1; then
    echo '反向測試意外通過'
    exit 1
  fi
  git apply -R "$patch"
  grep '^Test Case .* failed (' reverse.log
  test "$(grep -c '^Test Case .* failed (' reverse.log)" -eq 7
  swift test --package-path macos --filter "$filter"
)
```

## 整合驗收

在 `78c4ab9` 反向驗證時，七個案例均失敗，共 11 個斷言失敗。撤銷補丁後七項全過。Mac 全套 943 項中 926 通過、17 跳過、0 失敗。逐項比對 [main `df7d057` 的 macOS CI](https://github.com/GangeWang/AI-Room-Native/actions/runs/49194935038)，原有 936 項結果相同。

AI Room 控制 OBS 33.0.3 本機錄影 5.184 秒，字幕送達，「全部中止」停止錄影，H.264 1920×1080 與 AAC 完整解碼。OBS 設定檔與場景集合均已還原。退出輔助指令回報 `-128`，另查 OBS 已退出，4455 與 4467 均無監聽。未對外直播。
