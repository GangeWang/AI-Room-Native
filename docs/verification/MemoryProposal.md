# macOS 記憶提議在存檔暫停時不寫入

修正 `#222`。比較基準為 `main` 的 `636bdc0`，修正加上這次的測試。這個修正只動 `MemberLifeEngine.proposeMemories`：CLI 回來後、把提議寫進 `memoryProposals` 之前再檢查一次 `canEdit`。

## 修正情境

測試在 CLI 回覆前直接切換成不可編輯狀態。原本收到回覆後仍會新增待審提議、呼叫 `persist()` 並送出成功通知。工作室的 `canRestore` 會在提議進行中阻擋還原。提議只有在使用者按「保留」後才會成為正式記憶。

修正後，完全不能改的時候（`storage == .unavailable`）不寫入、不存檔、不送成功通知，並提示「記憶提議沒有寫入：存檔目前無法使用，請先恢復存檔再試一次。」。

### 三種存檔狀態的差別

`canEdit` 為真不只代表「可以落盤」。三種狀態的差別如下，這次修正只擋第一種：

| 狀態 | `canEdit` | 提議會不會寫進 `memoryProposals` | 會不會寫進磁碟 | 提議最後進 `memories` 的方式 |
| --- | --- | --- | --- | --- |
| `.unavailable`（完全不能改） | 否 | **不會**（這次修正擋掉） | 不會 | 沒有提議，擁有者恢復存檔後可以再提一次 |
| `.memoryOnly`（只在記憶體） | 是 | 會 | 不會 | 留在 `memoryProposals` 等待審查，**按「保留」才會加入 `memories`** |
| `.saved`（存檔可用） | 是 | 會 | 會 | 留在 `memoryProposals` 等待審查，按「保留」才會加入 `memories` |

重點有兩個：

1. **只有 `.unavailable` 會捨棄本輪結果。** `.memoryOnly` 仍然會接收提議，只是那一筆不會寫進磁碟（結束 App 後會遺失）。
2. **提議不會自己變成記憶。** 不論存檔可不可以，提議都留在 `memoryProposals` 等待擁有者審查；只有按「保留」才會加入 `memories`。這是 `resolveProposal` 的既有行為，這次修正沒有動它。

## 驗證方式

測試 `testAProposalIsNotWrittenWhenSavingIsSuspendedWhileTheMemberAnswers` 用 `MemoryRunGate` 卡住模擬 CLI 的回覆，讓測試在成員還在回答時把 `storageAvailable` 關掉，再放行回覆。

另外兩個測試把上面這張表補完整：

- `testLosingTheEditRightSavesNothingAndShowsNoSuccessNotice`：用 `InMemoryState`（會數 `persist()` 次數）確認失去編輯權後**存檔次數是 0**，而且沒有出現成功通知。
- `testAProposalArrivingWhileOnlyMemoryIsAvailableStaysForReview`：確認 `.memoryOnly` 時提議仍留在 `memoryProposals`、還沒進 `memories`、磁碟沒變。

> **這是測試中模擬狀態改變。** 實際工作室（`WorkbenchModel`）的 `canRestore` 會在 `memberLife.proposingMemory` 不為空時擋下還原，所以提議執行期間不會真的發生「還原把存檔暫停」的情況。這個測試是直接改狀態的 `storageAvailable` 來覆蓋那條路徑，不是重現一個實機上會發生的流程。

| 情境 | 修正前 | 修正後 |
| --- | --- | --- |
| 回答途中存檔變成不能改（`.unavailable`） | 提議寫進記憶體並嘗試存檔 | 沒有寫入、沒有存檔、沒有成功通知 |
| 同一情況下的提示 | 「提議了 1 條記憶，到『成員』頁確認。」 | 「記憶提議沒有寫入：存檔目前無法使用，請先恢復存檔再試一次。」 |
| 回答途中只在記憶體（`.memoryOnly`） | 提議寫進 `memoryProposals`、不落盤 | 行為不變 |
| 磁碟上的加密存檔 | 可能被之後的存檔寫入 | 維持原樣 |
| 存檔可用時 | 提議寫入、存檔、通知 | 行為不變 |

反向驗證見下面的補丁：把修正還原後，有兩個案例失敗、共七個斷言 —— 提議仍被寫入、存檔多呼叫一次、仍發出成功通知，以及提示仍是「提議了 1 條記憶」。

## 在 Mac 重跑

在專案根目錄執行下列指令。

```sh
cd macos
AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'MemoryOnlyEditingTests'
AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test
```

## GitHub CI

GitHub Actions 的 macOS 工作流程（`.github/workflows/macos.yml`）在 `macos-26` 上跑全套測試。PR #246 的結果：

- 全套 894 項，17 項跳過，0 失敗。
- `testAProposalIsNotWrittenWhenSavingIsSuspendedWhileTheMemberAnswers` 通過。
- `testLosingTheEditRightSavesNothingAndShowsNoSuccessNotice` 通過。
- `testAProposalArrivingWhileOnlyMemoryIsAvailableStaysForReview` 通過。
- 既有 `MemoryOnlyEditingTests` 的三項測試都通過。

## 反向驗證

[反向補丁](MemoryProposalRevert.patch) 只還原這次修正的程式碼，保留測試。請在這張 PR 的最新提交執行，指令如下。

預期結果：套上補丁後 `MemoryOnlyEditingTests` 有兩個案例失敗，共七個斷言 —— 多呼叫一次存檔、發出成功通知，以及提議仍被寫入、提示仍是「提議了 1 條記憶」。撤銷補丁後六項全過。

```sh
check=$(mktemp -d)
snapshot=$(git rev-parse HEAD)
git archive "$snapshot" -- macos docs/verification/MemoryProposalRevert.patch | tar -xf - -C "$check"
(
  cd "$check" || exit 1
  patch=docs/verification/MemoryProposalRevert.patch
  git apply --check "$patch" && git apply "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'MemoryOnlyEditingTests')
  git apply -R "$patch" || exit 1
  (cd macos && AIROOM_LIVE_CLI=0 AIROOM_LIVE_VTS=0 swift test --filter 'MemoryOnlyEditingTests')
)
```

## 判斷方式與限制

- 這個修正只在 macOS 端。Windows 端沒有記憶提議這條流程（`windows/` 下找不到 `memoryProposals`），不需要對應修改。
- 修正的是「CLI 跑完之後」那一刻的判斷。擁有者若在成員回答期間讓存檔恢復可用，提案照常寫入，與原本行為相同。
- 這個修正擋的是完全不能改的狀態（`.unavailable`），和 `resolveProposal` 的既有做法一致；`.memoryOnly` 不受影響，見上面那張表。
- 提示沒有列出哪些記憶被丟掉，因為這次根本沒有寫入任何一條；擁有者重新讓存檔可用後可以再提議一次。
