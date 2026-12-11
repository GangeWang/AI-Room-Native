# 指揮室設計稿

狀態：第 1–6 階段都已實作（第 4 階段：派工、鎖、commit、預算、額度、全部中止、重啟復原；第 5 階段：畫面與核准卡；第 6 階段：交回分支、push、開 PR、收尾、升級成專案）。方向已在 2026-12-04 與擁有者確認。實作前若發現與現有程式衝突，先改這份文件再動手。

## 目的與定位

指揮室讓一位 AI 成員擔任指揮官。指揮官和擁有者對話，自己決定把工作派給哪些成員，收回結果後再追問、改派或回報。它和「專案」都是多位 AI 分工，差別在誰掌舵：

| | 專案 | 指揮室 |
|---|---|---|
| 流程 | App 固定的六步：討論 → 定負責人 → 方案 → 執行 → 驗收 → 完成 | 沒有固定步驟，由指揮官決定下一步 |
| 派工 | App 依方案的任務表派工 | 指揮官透過 MCP 工具直接派工 |
| 擁有者 | 每一輪按「通過／駁回」才往下 | 下目標、設預算，中途可插話；只有風險動作要核准 |
| 改檔 | 在 AIROOM 的副本上做，驗收後套回原資料夾 | 在專案裡的 WIP 區直接改（房間自己的 clone），每個檔案一筆 commit，最後走 PR |
| 適合 | 範圍明確、要留驗收紀錄的交付 | 探索型、需要邊做邊調整的工作 |

指揮室討論出明確範圍後，可以「升級」成專案，走正式驗收（見〈升級成專案〉）。

## 已定案的決定

1. 指揮官預設是 Claude，擁有者可以換成其他成員（限制見〈指揮官〉）。
2. 開始時有預算欄，`0` 代表無上限。指揮官自己派工，不必逐次核准。
3. 自主程度比照 Claude Code 的 auto 模式：一般動作直接做，有風險的動作停下來問擁有者。
4. **沒有 full access 模式**。任何情況都不加 `--dangerously-*`、`--full-auto`、`bypassPermissions`，各執行器的沙盒照舊開著。
5. 成員像一般 agent 一樣直接改檔，但要對檔案加鎖以防競態，而且每個檔案改完都要有一筆說明改了什麼的 commit。
6. 資料夾不是 git repo 時，App 先告知擁有者，再自動 `git init`。
7. 所有改動都在獨立分支上，最後開 PR；push 和開 PR 必須經擁有者核准。
8. 成員在專案裡的 WIP 區（`.airoom-wip/`，擁有者的 git 不管）改檔；房間的 git 資料放在 AIROOM 那邊；最後把分支交回擁有者的 repo 並開 PR（見〈工作者〉）。這取代了原本的 git worktree 做法，原因見〈工作者〉。

## 整體流程

```text
擁有者：選資料夾、指揮官、成員、預算，寫下目標
  → App：確認是 git repo（不是就告知後 init），把 /.airoom-wip/ 加進擁有者的 info/exclude，
         從最後一次 commit clone 到 .airoom-wip/<名稱>（git 資料放 Application Support），開分支 command-room/<日期>-<名稱>
  → 指揮官常駐對話開始，拿到目標、成員名單、額度狀態和 MCP 工具
  → 指揮官 dispatch 任務 → App 用該成員的 CLI 在 WIP 區裡執行
      → 成員改檔前 claim_files，改完一個檔 commit，App 在持鎖狀態下替它 git commit
      → 任務結束，App 核對 git status，把結果交回指揮官
  → 指揮官繼續派工、追問，或用 ask_owner 問擁有者
  → 風險動作（刪檔、push、開 PR……）變成核准卡，等擁有者按
  → 指揮官 report 完成 → 擁有者核准後 App 把分支交回擁有者 repo、push、開 PR，WIP 區移到垃圾桶（分支保留）
```

## 指揮官

**誰能當**：第一版限 Claude Code 和 Codex 成員。這兩個執行器已經在直播模式中接過 App 提供的 MCP 伺服器（`LiveAgentPlan.claudeArguments`、`LiveAgentPlan.codexThreadConfig`）。DeepSeek Harness、Antigravity、ZCode 能不能掛 MCP 還沒確認，見〈未知事項〉。

**對話方式**：沿用直播的常駐對話（`AgentSession`，原名 `LiveAgentSession`），一間指揮室一段常駐對話，一次只處理一則訊息。等待期間發生的事件（任務完成、擁有者插話、核准結果、額度恢復）會在這一輪結束後合併成一則送出。

**指揮官自己的工具**：
- Claude Code 用 Read、Glob、Grep 看 WIP 區，只預先允許指揮室的 MCP 工具。Codex 指揮官透過 AI Room 的檔案工具查看 WIP 區，shell 關閉。檔案工具從已開啟的工作區目錄讀取，不跟隨符號連結。目錄回傳 nextAfter 時可傳回 after 查下一頁，檔案回傳 nextOffset 時可傳回 offset 續讀。
- 一個 MCP 伺服器 `command`。Codex 對這個伺服器設 `default_tools_approval_mode = "approve"`：Codex 預設要求核准沒標成唯讀的工具，而指揮官的核准政策是 `never`，結果 `dispatch`、`cancel`、`report` 全被拒絕（2026-12-05 實測）。只放行 AI Room 自己的伺服器，因為每次呼叫都會由 hub 再檢查身分與權限。直播的身體工具用同一份設定，所以 Codex 成員的 `say` 等工具也一起修好。
- 每一輪最後的文字會交給 App（`AgentSession.onReply`），顯示在共用紀錄裡給擁有者看。

指揮官透過派工改檔，也可以把任務派給自己的成員，由另一個工作者執行。寫入都經過檔案鎖和提交流程。

**MCP 工具（`command` 伺服器）**：

| 工具 | 作用 | 會被風險判斷攔下的情況 |
|---|---|---|
| `list_members` | 成員名單、執行器、目前是否有空、額度狀態 | — |
| `dispatch(member, instruction, files?)` | 派一個任務，立即回傳任務 ID。`files` 是預計要改的檔案，不能掛 MCP 的成員必填 | 預算用完；成員額度用完 |
| `wait(task_ids?, timeout)` | 等任一（或指定）任務結束，最多 `timeout` 秒（上限 150 秒，要比 MCP 工具逾時的 180 秒短），回傳結束的任務 | — |
| `task_status(task_id)` | 查單一任務的狀態、已提交的 commit、違規紀錄 | — |
| `cancel(task_id)` | 中止一個任務 | — |
| `ask_owner(question)` | 問擁有者，答覆會以事件送回 | — |
| `report(summary, done)` | 回報進度；`done=true` 代表目標完成，App 接著準備 PR | 開 PR 一律要核准 |

## 工作者

Windows 的 Claude Code 與 Codex 透過本機 MCP 連到 App，可維持指揮官上下文、在同一房間並行派工，以及申請和釋放個別路徑。工作者用工作區工具就地新增、改寫與刪除 UTF-8 檔案，Git 提交仍由 App 逐檔核對及執行。Antigravity 和 DeepSeek Harness 使用各自的 Windows 沙盒在隔離副本工作，App 回收申請路徑的變更。Windows 的 Claude Code 與 Codex 工作區工具目前提供檔案讀寫及提交，終端機和二進位檔案操作仍有平台差異。

**在哪裡改檔**：在擁有者專案裡的 WIP 區 `.airoom-wip/<分支名稱最後一段>/`。這是房間專屬的一份完整 checkout，在 `command-room/…` 分支上（擁有者在 2026-12-04 決定，取代原本的 git worktree）。

- 成員用的是真實的檔案和一般的編輯工具，就是「像一般 agent 一樣直接改」，而且 WIP 區就在專案旁邊，擁有者看得到、找得到。
- 擁有者的 git 不管這個資料夾：App 把 `/.airoom-wip/` 寫進擁有者 repo 的 `.git/info/exclude`，不改 `.gitignore`。
- **房間的 git 資料不在 WIP 區裡**，而是放在 `Application Support/AIROOMNative/command-rooms/<指揮室 ID>.git`。它是擁有者 repo 的獨立 clone（`--separate-git-dir`），WIP 區裡只有一個指向它的 `.git` 檔。clone 走 git 自己的傳輸協定（`--no-local --single-branch --no-tags`），不直接複製物件資料夾，所以只會帶進目前分支的歷史。擁有者的其他分支，以及沒被引用的物件（例如曾經 `git add` 又撤掉的機密檔），都不會出現在房間裡。這一點已用暫存 repo 實測。
- 擁有者自己的 checkout、目前分支和未提交的改動完全不受影響，WIP 區從擁有者最後一次 commit 開始。
- checkout 不含未追蹤或已忽略的檔案，`.env` 這類通常被 git 忽略的機密不會出現在成員面前。

**為什麼不用 git worktree**：第 2 階段實測發現，Claude Code 的 shell 沙盒會放行 git worktree 共用的 `.git/refs`。成員在 worktree 裡可以刪除、移動、建立擁有者的分支，只有 config 和 worktree 外的檔案被擋下。改成獨立 clone、git 資料放在工作資料夾外之後，同一組實測（`CommandWorktreeSandboxLiveTests`，2026-12-04）裡，七項操作全部被擋：
- 擁有者 repo 的刪除、移動、建立分支和改 config；
- 寫入專案裡 WIP 區以外的位置；
- 房間自己 repo 的建分支和改 config。

**沙盒照舊**，每個執行器沿用現有的寫入設定，不放寬：

| 執行器 | 寫入時的限制 |
|---|---|
| Claude Code | `--permission-mode acceptEdits` 加工具白名單；Bash 只在 Claude Code 沙盒內執行（`.inPlace`，同 `.scratch` 的規則） |
| Codex | `--sandbox workspace-write` |
| Antigravity | `--sandbox`、`toolPermission: request-review`、`allowNonWorkspaceAccess: false` |
| DeepSeek Harness | `DSH_PERMISSION_MODE` |
| ZCode | 現有寫入規則：可以改檔，不能執行指令 |

**App 不信任 WIP 區裡的任何東西**：
- App 自己的 git 指令一律明確指定 `--git-dir` 和 `--work-tree`，不跟隨 `.git` 指標檔。
- 指標檔仍會核對：它是任何成員都改得到的一般檔案，被改過就代表有人在動手腳，App 會停止在這裡執行 git。
- 每次 commit 前確認 HEAD 仍是 App 上次留下的 commit，否則拒絕。commit 之後再確認新的 commit 只有一個上一筆（就是預期的那筆）、只改了那一個檔、訊息就是 App 給的那份；不符合就不記錄。成員在 App 檢查和 commit 之間偷偷 commit 或 amend，這樣也帶不進去。
- 交回擁有者 repo 時用的是 App 記錄的 commit hash，不是分支名稱。成員就算改了房間 repo 的 refs，也影響不到交回的內容。

**就地執行的模式 `ExecutionAccess.inPlace`**（第 4 階段）：工作者直接在 WIP 區執行，不先複製。各執行器的權限和 `.scratch` 相同：Claude Code 有沙盒內的 Bash 與檔案工具，Codex 是 `workspace-write`，其他執行器照各自的寫入設定。
- Claude Code 另外被禁止讀取 WIP 區旁邊的東西：擁有者 repo 最上層除了 `.airoom-wip` 以外的每一項（包括擁有者的 `.git`），以及其他房間的 WIP 資料夾。每一項都同時列出原本寫法和解析 symlink 後的真實路徑。開工之後才新增的項目不在清單裡。路徑含 glob 字元時沙盒擋不住 Bash，那一次就不給 shell。
- Codex 的 `workspace-write` 沙盒本身可以讀整台電腦，這個模式沒有改變這一點，和其他 Codex 寫入工作相同。
- Claude Code 和 Codex 工作者各自拿到一個 `worktree` 工具伺服器（`CommandWorkerRun`）。Claude Code 加 `--strict-mcp-config`，只載入這一個；Codex 工作者保留擁有者自己的 Codex MCP 伺服器，和其他 Codex 工作一樣，另外加上 `worktree` 並設 `default_tools_approval_mode = "approve"`。密語放在環境變數或 stdin 的 JSON-RPC 裡，不會出現在命令列參數。

## 鎖與 commit

**兩種成員，兩條路**：

1. **能掛 MCP 的成員**（Claude Code、Codex）另外拿到一個小的 MCP 伺服器 `worktree`，有兩個工具：
   - `claim_files(paths)`：改檔前申請。全部拿到才算成功；有人持有時回傳持有者和任務，成員可以等或回報指揮官。
   - `commit(path, message)`：一個檔案改完就呼叫。App 檢查這個檔案確實由這個任務持有，再在 git 佇列裡執行 `git add -- <path>` 和 `git commit -m <message> -- <path>`，然後釋放這個檔案的鎖。
2. **不能掛 MCP 的成員**：由 App 代勞。
   - 派工時以 `dispatch` 的 `files` 先替成員申請好鎖；申請不到，任務就排隊。
   - 任務結束後，App 對每個改動的檔案各做一筆 commit，說明取自成員的最終回報。

**git 佇列**：所有 git 操作（commit、狀態檢查、push）都排進同一條序列佇列，避免 `index.lock` 衝突。`git commit -- <path>` 只提交指定路徑，其他成員尚未提交的改動不受影響。

**事後核對**：每個任務結束時，App 執行 `git status --porcelain`，比對這個任務實際改了哪些檔：
- 改到沒申請的檔：不提交，標記成違規，告訴指揮官，並在畫面上提示擁有者。
- 申請了卻沒提交的改動：提醒指揮官。任務被中止時，改動留在 WIP 區，讓擁有者看。
- 任務結束時，它持有的鎖全部釋放。

**commit 訊息格式**：第一行是成員寫的說明，後面加 trailer，方便日後追查：

```text
把 notes.md 第 2 行改成具體的改進建議

AIROOM-Room: <指揮室 ID>
AIROOM-Task: <任務 ID>
AIROOM-Member: <成員名稱>
```

**鎖的範圍**：第一版只鎖單一檔案，新檔案也用路徑申請。資料夾層級的鎖，以及同時跑建置造成的建置目錄衝突，留到〈未知事項〉。

## 風險判斷（比照 auto 模式）

一般動作直接進行：派工、讀檔、在 WIP 區裡改檔、commit、在沙盒內跑測試或建置。風險判斷只放在 App 掌控的幾個關卡，不去猜成員的每個工具呼叫：

| 關卡 | 一定要擁有者核准 |
|---|---|
| commit | 這筆 commit 會刪除檔案；刪掉一個檔案超過一半的行；路徑是敏感檔（見下方） |
| push／PR | 任何 push、開 PR、碰遠端的操作 |
| 預算 | 用完時暫停，問擁有者要加預算還是結束 |

路徑在 WIP 區之外（絕對路徑、`..`、任何大小寫的 `.git` 裡面）一律**拒絕**，不問擁有者。沙盒本來就會擋，問了也無法放行；這裡只是讓指揮官和成員得到明確的回覆。風險規則只看路徑字面；App 實際讀寫或提交檔案前，還會用 `WorktreePath.staysInside` 跟著 symlink 走一遍（包括指向還不存在的目標的連結），確認仍在 worktree 裡。

**敏感檔**是改了會削弱這套安全機制本身的檔案：
- CI 和自動化：`.github/`、`.circleci/`、`.gitlab/`、`.buildkite/`、`.husky/`、`.gitlab-ci.yml`、`.travis.yml`、`azure-pipelines.yml`、`Jenkinsfile`
- git 的忽略與屬性：`.gitignore`、`.gitattributes`、`.gitmodules`。改了可能讓機密開始被提交。
- agent 的指示：`AGENTS.md`、`CLAUDE.md`、`CLAUDE.local.md`、`GEMINI.md`
- 簽章：`*.entitlements`、`*.mobileprovision`

被攔下的動作變成一張核准卡，寫明誰要做什麼、為什麼被攔。擁有者按允許或拒絕，結果以事件送回指揮官。被拒絕時，指揮官要換方法或回報，不能繞路做同一件事。這條寫進指揮官的系統提示。

第一版的判斷全部是固定規則，在 core 裡以純函式 `CommandRiskPolicy` 實作，附單元測試。auto 模式那種用模型判斷「是否偏離目標」的審查員，留到之後評估，因為它本身也要花一次 CLI 呼叫。

## 預算與額度

- **單位**：這間指揮室發出的每一次 CLI 呼叫，包括指揮官的每一輪和每個工作者任務。畫面顯示「已用 N／預算 M 次」，和專案、圓桌的「呼叫 N 次」一致。
- **`0` 代表無上限**。不論有沒有上限，「全部中止」都會停掉指揮官和所有任務。
- **用完時**：不再接受 `dispatch`，指揮官收到通知，房間暫停並出現核准卡（加預算或結束）。
- 指揮官的回合未能確認完成時，房間暫停並等待擁有者繼續。能確認訊息尚未送出時退回該次預算。
- **額度**：沿用 `ProjectQuotaWaits` 的規則。派工及開始排隊任務時都會查額度，用完時不啟動 CLI，也不扣房間預算。`list_members` 和 `dispatch` 的回應會說明原因和預估恢復時間。同一個帳號的成員一起等。

## Git 與 PR

- **不是 repo**：
  1. App 告知擁有者後執行 `git init`。
  2. 用 `WorkspaceStaging.survey` 找出機密檔，寫進 `.git/info/exclude`，不改 `.gitignore`，擁有者的檔案看不出任何變化。
  3. 建立第一筆 commit。機密檔從一開始就不會進入歷史。
- **開工**：指揮室一律從 repo 的最上層開，因為 `/.airoom-wip/` 這條排除規則是從 repo 最上層算起的。擁有者選的資料夾如果在某個 repo 裡面，App 改用那個 repo 的最上層，並告知擁有者。App 先把 `/.airoom-wip/` 加進擁有者 repo 的 `info/exclude`。接著把擁有者最後一次 commit clone 到 WIP 區，git 資料放在 Application Support，並開出 `command-room/<yyyyMMdd>-<名稱>` 分支。分支名稱或 WIP 資料夾已存在時，加上 `-2`、`-3`。擁有者 checkout 裡還沒提交的改動不會帶進去，開工時要明確告知。
- **App 自己執行的 git**：每個指令都帶 `core.hooksPath=/dev/null` 和 `core.fsmonitor=false`，不執行 repo 的 hook 或 fsmonitor。指令也都帶 `--literal-pathspecs`，所以檔名就只是那一個檔名：`*.txt` 或 `:/` 這類路徑不會被當成萬用字元，連帶提交到別的檔。成員可能動過這些設定，App 不能替它在沙盒外執行程式。讀舊檔用 `cat-file`，diff 加 `--no-ext-diff --no-textconv`。這些指令也關閉簽章（`commit.gpgsign=false`），因為背景執行時跳出簽章提示會卡住。git 沒有設定 `user.email` 時，改用中性的 `AI Room <airoom@localhost>`；有設定就用擁有者自己的身分。所有 git 指令都由同一個 actor 依序執行。
- **結束**：
  1. 指揮官 `report(done: true)`。
  2. 出現「交回分支」核准卡。按「查看並交回…」會打開唯讀預覽，房間照常工作。預覽列出分支、推送目的地、房間的 commit、改動的檔案、WIP 區的未提交改動及忽略檔，以及擁有者 repo 的同名分支狀態。擁有者可調整推送與開 PR 的選項，也可編輯 PR 標題與說明。交回以 App 記錄的最後一個 commit 為準。
  3. 擁有者按「交回」後，App 停止房間並等已開始的提交收尾，再核對預覽。內容有變時，顯示差異和新預覽，保留已編輯的 PR 標題與說明，等待擁有者再次確認。推送目的地變更時，擁有者需重新選擇是否推送。App 把核准的 commit 以新分支 `command-room/…` 交回擁有者的 repo；做法是先 fetch 到 App 自己的暫存 ref（不寫入擁有者的 FETCH_HEAD），再用「舊值必須不存在」的 `update-ref` 建立分支，最後刪掉暫存 ref。所以就算擁有者在同一瞬間建了同名分支，也只會被拒絕，不會被移動。擁有者 repo 已有同名分支時，只有它正好指向同一個 commit 才繼續（例如上次 push 失敗後重試），否則停下、不覆蓋。接著用核准的 commit hash 推送到 `origin` 上的目標分支，推送成功後設定追蹤分支。推送一樣帶上面那組防護參數，所以**不會執行擁有者 repo 的 pre-push hook**，表單上會寫明。push 需要的 `SSH_AUTH_SOCK` 會傳給 git，其他環境變數照舊過濾。有 `gh`、origin 又在 GitHub 上，就用 `gh pr create --repo <推送的 GitHub repo> --head <分支> --title … --body-file -` 開 PR（設 `GH_PROMPT_DISABLED`，不會卡在互動提示）；否則推送後顯示 GitHub 的比較連結。沒有 remote 的話，分支只留在本機，並告知擁有者。每一步失敗都記在結果裡，不影響其他不相依的步驟；結果存在房間的 `delivery`，畫面頂端常駐顯示，有 PR 或比較連結就能直接點開。
  4. 也可以不等指揮官回報，從頂端「⋯」選單的「交回分支…」手動交回，房間已結束也可以。交回已完成（已 push 或已收尾）、或房間已升級成專案時，這個選項會停用。
- **收尾**：有要求推送但推送失敗時，WIP 區會保留，可以再次交回重試。成功交回且 WIP 區沒有未提交的改動或 Git 忽略的本機檔案時，把 WIP 資料夾和房間的 git 資料移到垃圾桶。有忽略項目時保留 WIP 區。預覽和結果列出總數及前 8 筆，被忽略的非空資料夾算一筆。交回的分支保留。

## 共用紀錄與上下文

- 指揮室有一條共用紀錄，記錄擁有者和指揮官的對話、每次派工、每個任務的結果、核准卡和決定。這是擁有者看的主畫面，也是存檔的一部分。
- 工作者**不**收到整條紀錄，只收到：
  - 任務說明，
  - 指揮官附上的相關片段，
  - 目標摘要，
  - 自己的成員設定（人格和工作設定，沿用 `MemberPersona.workPersona`）。

  這樣省 token，也避免成員被其他人的對話帶偏。
- 指揮官的常駐對話自己記得前後文。App 重啟後不自動接續（見〈中止、重啟與復原〉）。

## 畫面

- 左側是擁有者和指揮官的對話，以及核准卡。
- 右側是任務看板：每張卡是一次派工，顯示成員、狀態（排隊、執行中、等額度、完成、失敗、已中止）、持有的鎖、已提交的 commit、違規標記。
- 頂端顯示目標、分支名稱、預算使用量，以及「暫停」和「中止」按鈕。
- 開新指揮室的表單有：資料夾、指揮官、參加成員、預算（`0` = 無上限）、目標。指揮官選單只列 Claude Code 和 Codex 成員；選到不能掛工具的成員時，表單會說明指揮官派工要列出檔案。
- 資料夾還不是 git repo 時，按「開始」會先跳出確認，說明 App 會 `git init`、把機密檔寫進 `.git/info/exclude`、建立第一筆 commit；擁有者同意才動手。
- 核准卡疊在對話下方。「交回分支」的卡片不直接核准，而是打開交回表單，讓擁有者先看清楚會送出什麼。本機分支交回後，交回卡標為「已核准」。預算用完的卡片自帶預算欄，「調高並繼續」會先調預算再核准，免得核准後立刻又停。
- 側欄「指揮室」和房間列表都顯示待核准的張數。
- 房間在跑、指揮官的 CLI 還開著（暫停中也算），或還有任務在跑，都算「工作中」：選單列圖示會亮，「全部中止」可以按。頁面上的「中止」只在有東西可停時出現。

## 中止、重啟與復原

- **全部中止**：`WorkbenchModel.stopAll()` 加上指揮室，中止指揮官和所有任務，釋放所有鎖。WIP 區裡沒提交的改動保留，不自動提交也不丟棄。
- **重啟**：比照 `recoverInterruptedRuns()` 的原則，沒有任何東西會自動重送。
  - 執行中的任務標記為「已中斷」。
  - 指揮官的對話不自動接續。
  - 鎖表清空。
  - 擁有者按「繼續」時，指揮官以新對話收到目前的紀錄摘要和任務狀態。首輪尚未回覆時留下的擁有者留言，也會納入下一次開場。
  - 還原備份時，正在收尾的工作會阻擋還原。還原完成後從新的存檔建立房間引擎。
- **未提交的改動**：重啟後列在畫面上，讓擁有者決定提交、丟棄（移到垃圾桶）或交給指揮官處理。

## 升級成專案

頂端「⋯」選單的「升級成專案…」，確認後：

- 停止指揮官，等工作者和已開始的提交收尾。新專案、會議室及指揮室的 `project` 關聯一起寫入存檔，成功後才會關閉指揮室並顯示專案。
- 新專案的標題沿用房間名稱，資料夾就是這間指揮室的 WIP 區，成員是指揮官加上房裡的成員（只算目前啟用的），審查等級用「標準」，從「1 討論」開始走正式流程。專案至少要兩位成員，不夠時選項停用。
- `ProjectFlowStore.prepareFlow` 驗證資料夾和成員，準備新專案與會議室的資料。資料夾不存在或成員不足時，畫面顯示錯誤，房間維持原狀。
- 升級之後不能再從這間指揮室交回分支，因為 WIP 區已是專案的資料夾，交回的收尾會把它移到垃圾桶。已經交回並收尾的房間也不能升級。

## 程式結構

遵守 `AGENTS.md`：新功能是新型別，外部依賴可注入，core 不 import UI 框架或 Combine。

**`AIROOMCore`**（不 import SwiftUI、AppKit、Combine）：
- `CommandRoom`、`CommandTask`、`CommandApproval`：資料模型，Codable。`SavedState` 新增 `commandRooms`（`CommandRoomList`），`state-0.4.0.json` 這類舊存檔照樣能讀。這個版本讀不懂的指揮室（較新版本寫的，或壞掉的）會以原始 JSON 保留，存檔時原樣寫回，不會因為一筆讀不懂就丟掉全部。
- `FileLockTable`：鎖表。路徑會跟著符號連結解析，兩種寫法指向同一個檔案就共用一把鎖。認領之後才建立或改指的連結也算數：每次檢查都比對持有路徑「認領當時」和「現在」的落點。檔案系統可注入，測試用假的連結表。
- `CommandRiskPolicy`：純函式的風險規則。
- `CommandTools`：MCP 工具定義與參數解析，純函式，沿用 `LiveBodyTools` 的寫法。
- `GitRunning` 協定，正式實作是 `GitProcessRunner`，測試用假的實作。負責 init、clone 到 WIP 區、commit、status、push。

- `LineSocket`、`LineSocketListener`：一行一則 JSON 的本機 socket（權限 0600）。直播的 `LiveBodyHub` 和 `airoom-body` 也改用它，原本各自的一份 socket 程式已刪除。
  macOS 上，對監聽中的 socket 做 `shutdown` 叫不醒卡在 `accept` 的執行緒，所以 listener 改成用 `poll` 同時等連線和一條喚醒用的 pipe；關閉時寫入 pipe，執行緒結束後才歸還 fd。寫入有 2 秒期限，逾時就關閉這條連線，避免主執行緒被卡住。
- `CommandHub`：App 那一端的 socket，原本規劃放在 `AIROOMNative`，因為它不碰畫面，改放 core，才能在 core 測試裡跟真的執行檔連起來測。每位呼叫者（指揮官，或某個任務的工作者）都有自己的隨機密語。連線的身分由它出示的密語決定，不看它自稱是誰，而且只能呼叫自己那一組工具。參數不對或不是自己的工具，會在 hub 直接回錯誤，不會交給處理者。
- `CommandMCPBridge`：執行檔裡的 MCP 邏輯，回答 `initialize`、`tools/list`，把 `tools/call` 轉給 App；一個慢的 `wait` 不會卡住其他呼叫。App 斷線時，等待中的呼叫都會收到錯誤。
- `CommandRoomEngine`（第 4 階段）：一間指揮室的實際運作，在 main actor 上逐步執行。原本規劃放在 App 層的 `CommandRoomStore`，改放 core，整個流程才能用替身 CLI、真的 git 和真的 socket 測試（`CommandRoomEngineTests`）。外部依賴集中在 `CommandRoomServices`；指揮官的對話透過 `CommanderSession` 協定注入，正式實作是 `AgentSession`。
  - 工具 socket 不放系統暫存資料夾，改放 `~/Library/Caches/AIROOMNative`。Claude Code 和 Codex 的沙盒都能寫暫存資料夾；工作者若能刪掉 socket、換上自己的，就能攔截指揮官的密語。
  - 每位成員同一時間只跑一個任務；不同成員的任務同時進行。
  - 沒有 MCP 的成員：派工時替它申請 `files` 列出的檔案，拿不到就排隊；任務結束後，App 以它最終回答的第一句當說明，逐檔提交這些檔案。每一筆提交都經過風險判斷。
  - 任務結束時核對 `git status`。沒有任何任務持有的改動算在這個任務頭上，標成違規、不提交，同一個檔案只記一次。被中止任務留下的改動、被擁有者拒絕提交的改動、開工或繼續時 WIP 區裡已有的改動，都先記下來，不會算到下一個任務頭上。
  - 提交依序進行，每一筆都疊在上一筆上面。需要核准的提交會保留檔案鎖與當時的 Git 檔案版本。重啟後仍可核准。檔案持有者或內容已變更，或舊核准卡沒有記錄版本時，需要重新送出申請。
  - 偵測到 AI Room 以外的 git 操作（HEAD 被移動、`.git` 指標被改）時，房間會暫停。
  - 每送一則訊息給指揮官、每開始一個任務，都算一次呼叫。預算用完時房間暫停，出現核准卡；擁有者調高預算再核准後繼續。
- `CommandRoomCommits` 管理檔案鎖、核准快照與提交佇列。引擎保留房間狀態及任務排程。
- `FileLockTable` 由 `CommandRoomCommits` 持有。啟動時由提交協調器還原待核准的檔案鎖，工作者收尾時只保留待核准所需的鎖。
- `CommandRoomCommits` 讀取當下的房間資料，以同步事件回報提交、核准與通知。引擎接收事件並寫入房間。
- `CommandRoomToolCalls` 驗證工具呼叫、管理等待並組合回覆。派工、取消和預算等房間狀態轉換由引擎執行。
- `CommandRoomCommander` 持有指揮官會話，依序接收回呼並派送待送訊息。房間狀態、預算及任務安排由引擎決定。
- `CommandRoomCapabilities` 集中執行器能否擔任指揮官、載入工作者工具，以及會話所用的執行器類型。指揮室以 `CLITaskRunning` 取得執行、取消和模型選擇。
- 引擎透過 `CommandRoomToolLink` 登記和撤銷工具呼叫者。預設工廠建立 socket 目錄並開啟 `CommandHub`，測試可替換工廠。
- `CommandTaskWaits`（第 6 階段從引擎拆出，行為不變）：指揮官的 `wait` 與 `task_status` 記得哪些已結束的任務回報過，以及掛起等待中的 `wait`。
- `CommandRoomDelivery`（第 6 階段，actor）：交回分支的 plan 與 deliver，見「Git 與 PR」。開 PR 透過 `PullRequestOpening` 協定，正式實作 `GitHubCLI`（在 `/opt/homebrew/bin`、`/usr/local/bin`、`/usr/bin` 找 `gh`），測試用替身；移到垃圾桶的動作也可注入。`GitProcessRunner` 多了 `passing`／`extraEnvironment` 參數，交回時才多傳 `SSH_AUTH_SOCK`。
- `CommandWorkerRun`、`CommandWorkerPrompt`、`CommandRoomReplies`：工作者的工具與遮蔽路徑、工作者收到的任務說明，以及回給指揮官的文字。後兩者都是純函式。
- `CommandAgentPlan`、`CommandPrompt`：指揮官的啟動參數與訊息。常駐對話的通用零件改成中性的名字：`AgentSession`（原 `LiveAgentSession`）、`MCPServerLaunch`（原 `LiveBodyLaunch`）、`AgentSessionArguments`（原本 `LiveAgentPlan` 裡的通用部分），`MCPWire` 也搬到自己的檔案；直播專用的只剩 `LiveAgentPlan`。對話依 `AgentSessionPlan` 啟動，直播的參數完全不變（有測試比對）。

**新的執行檔 `AIROOMCommand`**（`airoom-command`）：stdio MCP 伺服器，由指揮官或工作者的 CLI 啟動，打包時和 `airoom-body` 一起放進 App、一起簽章。它不做任何工作，只用 `CommandHub` 給的密語（放在環境變數 `AIROOM_COMMAND_SECRET`，不放參數，所以不會出現在程序列表的參數裡）連回 App，轉送工具呼叫。同一支程式依 `--server` 提供 `command` 或 `worktree` 工具組。
App 斷線時，`CommandLinkClient` 只回報該連線未完成的請求。送出失敗的請求以錯誤結束，下次有新請求才重新連線和出示密語。

**`AIROOMNative`**：
- `CommandRoomStore`：ObservableObject，只負責發布、存檔，以及提供成員、設定和額度。注入 `ArchiveStore`、`AccountQuotaStore`、`CLITaskRunning`、`CommandWorktree`、工具程式位置和指揮官的建立方式。房間每次變動後隔 0.5 秒存檔一次；「全部中止」和重啟復原則立即存檔。
- 額度等待沿用專案的規則（同一個執行程式的成員共用帳號，一起等；最新的官方額度顯示用完就不派工），存在 `SavedState.commandQuotaWaits`，所有指揮室共用，重啟後仍記得哪個帳號在等。等待中的任務重啟後一樣標成「已中斷」，不會自動重送。
- `CommandRoomView`（房間列表、新增表單、git init 確認）、`CommandRoomDetail`（頂部控制列與預算）、`CommandRoomConversation`（紀錄、核准卡、輸入框）、`CommandRoomBoard`（任務看板）、`CommandRoomLabels`（狀態與核准卡的文字和顏色）、`CommandRoomDeliverySheet`（交回表單與結果橫幅）。交回表單從房間頁面開，不從核准卡開，因為交回完成後卡片會消失。`AgentActivity` 多一個 `commandRoomRunning`，由 store 依房間狀態更新。

**`WorkbenchModel`**：只多一個 `let commandRoom` 和 `stopAll()` 裡的一行呼叫。不新增函式、`var` 和 `@Published`，符合 `ArchitectureBudgetTests` 的棘輪。

存檔多了新欄位，所以這是功能 PR，不是重構 PR。

## 分階段 PR

| 階段 | 內容 | 驗證 |
|---|---|---|
| 1 | core 模型、`FileLockTable`、`CommandRiskPolicy`、`CommandTools`、存檔欄位 | 單元測試；舊存檔仍可讀 |
| 2 | `GitRunning` 與 WIP 區生命週期：init、排除機密、clone 開分支、按檔 commit、status 核對、交回分支、移到垃圾桶 | 假的實作加上用暫存 repo 的整合測試；實測沙盒擋得住成員改擁有者的 refs |
| 3 | `AIROOMCommand` MCP 伺服器、`CommandHub`、Claude Code 和 Codex 的指揮官常駐對話 | 與直播相同的隔離測試；實機呼叫各工具一次 |
| 4 | `CommandRoomStore`：派工、鎖、commit、預算、額度、全部中止、重啟復原 | 替身執行器的流程測試；實機跑一個小目標 |
| 5 | `CommandRoomView` 與核准卡 | 實機操作，淺色與深色都要看 |
| 6 | 結束流程（push、開 PR）與升級成專案 | 在測試 repo 上開一次真的 PR，經擁有者核准 |

## 未知事項

- **MCP 支援**：DeepSeek Harness、Antigravity、ZCode 能不能掛 MCP，決定它們能否當指揮官，以及能否自己 `claim_files`／`commit`。在那之前，它們只能當工作者，由 App 代為加鎖和提交。
- **同時建置**：多位成員在同一個 WIP 區裡同時跑建置或測試，可能互相覆蓋建置目錄。第 4 階段只限制同一位成員一次一個任務，不同成員可以同時跑 shell，由指揮官自行排程。實機跑過之後再決定要不要收緊。
- **Codex 的 shell**：2026-12-05 實測（`testSandboxedCodexInTheWIPAreaCannotChangeTheOwnersRepository`）：在 WIP 區裡，Codex 的 `workspace-write` 沙盒擋下全部七個越界動作（刪、移、建擁有者的分支，改擁有者與房間的 git 設定，寫 WIP 區外的檔案）。
  建立含 Codex 工作者的指揮室時，`CommandWorktree.createWorkspace` 會拒絕位於系統暫存區的原專案、WIP 區或房間 Git 資料。第 4 階段須傳入實際工作者清單，若日後允許換人，也要在啟動新工作者前重驗位置。
- **大型 repo**：clone 走 git 的傳輸協定，房間的物件和擁有者的完全分開，代價是第一次開工的時間和磁碟用量，需要在擁有者實際的專案上量一次。
- **Codex 子代理（2026-12-05 實測）**：Codex 會自己開子代理（`collaboration.spawn_agent`），而且 thread 設定裡的 `features.multi_agent`、`multi_agent_v2`，以及 app-server 啟動時的同名 `-c` 開關、`agents.max_depth=0` 都關不掉；子代理真的會執行（實測回了 PONG）。子代理的事件走同一條串流，原本會被 `AgentSession` 當成自己的回合結束，提早結束指揮官的這一輪。現在 `AgentSession` 只處理自己 thread 的事件，子代理的回合一開始就送 `turn/interrupt` 中斷它，並在指揮官說明裡要它改用派工。實測：子代理沒能回覆，指揮官的回合照常完成。中斷要等 Codex 回報那個子代理回合結束才算數：回報 `interrupted` 才顯示「已中斷」，中斷請求被拒，或送出後 15 秒沒有回報，都會提示它可能還在執行。逾時後收到終止事件仍會更新狀態。之後再實測時，Codex 本身三次都開不了子代理（`no rollout found for thread id`，指揮官的 thread 不留紀錄），所以「回報結束」這一段只有單元測試驗證。直播的 Codex 成員用同一個 `AgentSession`，一起受這個保護。
- **Codex 啟動檢查**。背景查詢必須在期限內讀完 MCP 清單並收到程序成功退出，才允許啟動。逾時、取消、程序失敗或清單格式錯誤都會停止啟動。停止代理工作階段會直接取消尚在執行的查詢。
- **使用者自己的 CLAUDE.md**：Claude Code 會載入擁有者全域的 `~/.claude/CLAUDE.md`，以及 WIP 區裡專案的 `CLAUDE.md`。第 5 階段決定**不隔開**：那是擁有者自己對 agent 的要求，隔開也會一併丟掉專案的規則。2026-12-05 在安裝好的 App 裡實測看到的影響：
  - 指揮官和工作者都用擁有者習慣的語言和稱呼回話。
  - Claude 工作者照全域規則「不硬刪」，刪檔前先把檔案搬到 `$TMPDIR/airoom-backup/`。刪除照樣變成核准卡，擁有者拒絕後改動留在 WIP 區。
  - 指揮官回報完成後，又對任務結果多回了兩輪，並自己估了一個錯的預算數字（說 9／30，實際 4／30）。畫面上的預算數字以 App 記錄為準。
- **密語能否被讀到**：密語放在 MCP 伺服器的環境變數裡。2026-12-05 在這台 Mac（Darwin 27）上實測：同一個使用者、沒有沙盒的 shell，用 `ps eww` 和 `ps -E` 都看不到另一個程序的環境變數。除錯器附加這類需要額外權限的方法沒有測。讀到也只能冒充那一位呼叫者，碰不到別的工具組。
- **專案工具掃到 WIP 區**：`.airoom-wip/` 在專案資料夾裡。有些工具（例如 TypeScript 的 `include: **`、部分測試執行器）可能掃到裡面那份副本，必要時請擁有者把它加進該工具的忽略清單。

## 以 main 為基準的整串審查

審查日期為 2026-12-05。基準是遠端 `main` 的 `8cf7f1c`，範圍涵蓋 macOS 指揮室、共用 CLI 與直播流程，以及相關存檔與 Git 邏輯。依序檢查 [#86](https://github.com/GangeWang/AI-Room-Native/pull/86)、[#88](https://github.com/GangeWang/AI-Room-Native/pull/88)、[#89](https://github.com/GangeWang/AI-Room-Native/pull/89) 和 [#90](https://github.com/GangeWang/AI-Room-Native/pull/90)。[#87](https://github.com/GangeWang/AI-Room-Native/pull/87) 已合進 #86。受測的 `a7f09b1` 與推到 #90 的 `d48e352` 檔案樹完全一致。整串差異未涉及 Windows。

### 已提交的修正

- **P1**。停止房間會取消尚在準備的啟動流程。提交核准會核對當時的 Git 物件與檔案模式。交回會先等已開始的提交工作完成，並推送擁有者核准的 commit。
- **P2**。推送失敗會保留 WIP 區及重試入口。排隊任務開始前重查額度，核准卡解鎖後重新排程。還原備份會重建指揮室引擎。首輪會帶上擁有者的留言，指揮室會顯示指揮官狀態及未提交警告。初始化同意已改為由確認按鈕同步接收。
- P1 階段的 Swift 驗證共 623 項，610 通過、13 跳過、0 失敗。P2 階段共 629 項，616 通過、13 跳過、0 失敗。兩階段都有一般直播和直播身體的 OBS 本機錄影。

### 這串新增、仍待修的問題

1. **P1｜存檔無法使用時仍能開工。** 指揮室建立與啟動沒有檢查儲存狀態。解鎖失敗時仍可建立 Git 工作區並啟動 CLI，但房間紀錄無法保存。開始有副作用的操作前，先確認初始紀錄可持久化，並用儲存失敗的替身驗證工作區與 CLI 都不會啟動。 [建立與啟動](https://github.com/GangeWang/AI-Room-Native/blob/d48e352b24bdf81d5b79687bec4dd22c93b6724a/macos/Sources/AIROOMNative/CommandRoomStore.swift#L117-L141)
2. **P2｜升級成專案可能與舊房間的工作重疊。** 目前先建立並儲存使用同一個 WIP 區的新專案，之後才中止房間。應等工作者與已開始的提交收尾，再保存新專案與房間的關聯。 [升級流程](https://github.com/GangeWang/AI-Room-Native/blob/d48e352b24bdf81d5b79687bec4dd22c93b6724a/macos/Sources/AIROOMNative/CommandRoomStore.swift#L297-L313)
3. **P2｜指揮官逾時後仍會送下一則並扣預算。** 引擎捨棄 `sendAndWait` 的失敗結果。上一輪仍在執行時，下一則可能只進佇列，App 卻已計入預算。應回報逾時並暫停後續送出。 [訊息派送](https://github.com/GangeWang/AI-Room-Native/blob/d48e352b24bdf81d5b79687bec4dd22c93b6724a/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L337-L349)
4. **P2｜房間結案後的核准紀錄不符合實際決定。** 結束或升級後，未處理的核准卡仍有顯示，按下後引擎會拒絕。只交回本機分支時，開 PR 的卡也可能被標成已核准。應按已執行、拒絕或失效的實際狀態結案。 [房間結案](https://github.com/GangeWang/AI-Room-Native/blob/d48e352b24bdf81d5b79687bec4dd22c93b6724a/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L305-L326) · [核准卡](https://github.com/GangeWang/AI-Room-Native/blob/d48e352b24bdf81d5b79687bec4dd22c93b6724a/macos/Sources/AIROOMNative/CommandRoomConversation.swift#L41-L44)

### main 已有、仍待修的問題

1. **P2｜Git 收尾漏看被忽略的本機檔案。** 已用合成草稿實測，收尾使用的 `git status --untracked-files=all` 會略過 `.gitignore` 排除的檔案。因此 Git 狀態乾淨時，即使仍有只在本機的檔案，WIP 區也可能被移到垃圾桶。第 6 階段把這個既有判斷接上了自動收尾。 [main 的檔案檢查](https://github.com/GangeWang/AI-Room-Native/blob/8cf7f1c1cdd99306f33a918283ae40244f5124d7/macos/Sources/AIROOMCore/CommandWorktree.swift#L192-L199) · [main 的收尾](https://github.com/GangeWang/AI-Room-Native/blob/8cf7f1c1cdd99306f33a918283ae40244f5124d7/macos/Sources/AIROOMCore/CommandWorktree.swift#L310-L320)
2. **P2｜Git 逾時只涵蓋主程序退出。** 若主程序已離開，但另一個程序仍持有輸出管線，`reads.wait()` 仍可無限等待。這串的推送與開 PR 沿用相同的 runner。 [main 的 Git runner](https://github.com/GangeWang/AI-Room-Native/blob/8cf7f1c1cdd99306f33a918283ae40244f5124d7/macos/Sources/AIROOMCore/GitRunning.swift#L69-L83)
3. **P2｜還原舊專案備份可能停留在「執行中」。** 啟動時會把殘留的 `.executing` 改為中斷，還原備份時沒有套用同樣的復原流程。還原執行中建立的備份，可能留下進度畫面並隱藏重試入口。 [main 的還原流程](https://github.com/GangeWang/AI-Room-Native/blob/8cf7f1c1cdd99306f33a918283ae40244f5124d7/macos/Sources/AIROOMNative/WorkbenchModel.swift#L463-L475) · [啟動復原](https://github.com/GangeWang/AI-Room-Native/blob/8cf7f1c1cdd99306f33a918283ae40244f5124d7/macos/Sources/AIROOMNative/LegacyProjectStore.swift#L53-L59)

### SOLID 檢查

| 原則 | 判定 | 審查依據 |
|---|---|---|
| S 單一職責 | 需改善 | `CommandRoomEngine` 同時管理 CLI 生命週期、派工、檔案鎖、提交與核准。這些流程應重用同一個等待工作收尾的入口。 |
| O 開放封閉 | 部分符合 | 指揮官工廠具下注入點，但新增執行器還會改到畫面、工廠及工作者能力判斷。可集中宣告執行器能力。 |
| L 里氏替換 | 部分符合 | 正式與替身 `CommanderSession` 有成功路徑的替換驗證。逾時和取消的契約仍需定義與測試，尤其是呼叫端對失敗結果的處理。 |
| I 介面隔離 | 需改善 | 指揮室的派工依賴 `CLIRunning`，這個介面也包含模型目錄及全域設定。可讓派工依賴只負責執行、取消和選擇模型的介面。 |
| D 依賴反轉 | 部分符合 | Git、指揮官和開 PR 已可使用替身。引擎仍直接建目錄和建立 `CommandHub`，應透過可注入的檔案系統與連線建立方式，並保留正式預設實作。 |

兩版都通過 macOS 來源與測試檔行數限制、Core 禁用 UI framework、`WorkbenchModel` 成員預算和舊存檔相容測試。待修事項以先補行為與測試、再補架構切分為順序。

### 驗證與範圍

| 比對版本 | Swift 全套 | OBS 33.0.3 |
|---|---|---|
| `main` `8cf7f1c` | 524 項，515 通過、9 個選擇性測試跳過、0 失敗 | 一般直播與直播身體均通過 |
| 整串修正 `a7f09b1`／`d48e352` | 629 項，616 通過、13 個選擇性測試跳過、0 失敗 | 同一套一般直播與直播身體均通過 |

兩版都使用已核對簽章的套件，OBS 以合成資料驗證字幕及由 AI Room 開始、停止本機錄影，並在結束後復原原設定。四段錄影的音軌為靜音，實際收音仍待驗證。初始化同意有流程測試，正式 App 的對話框點擊仍待驗證。上列待修事項中，Git 略過被忽略檔案已用合成 Git 工作區實測，其餘為程式碼查證。

## 對整串審查的回應（Claude，2026-12-05）

讀過 `d48e352`（修正）與 `9a67589`（審查紀錄），並在 `9a67589` 重跑 Swift 全套：629 個測試案例，616 通過、13 個選擇性測試跳過、0 失敗，與審查的數字一致。#86、#88、#89 這輪沒有新的 commit。

### 同意的修正

以下修正都改對了，沒有異議：
- 提交核准綁定 Git 物件。用暫時的 index 產生 tree，用 `commit-tree` 提交，再以舊值比對 `update-ref`。擁有者核准的就是實際提交的內容，核准後再改檔案不會混進去。
- 推送預覽時的那個 commit（`<sha>:refs/heads/<分支>`），不是推當下的分支名。
- 列出 origin 所有的 push 目的地，`gh pr create` 明確帶 `--repo`。在 fork 裡不會把 PR 開到上游。
- push 失敗時保留 WIP 區，可以直接重試交回。
- 停止時取消還在準備的啟動流程；排隊任務開始前重查額度；從備份還原後重建引擎；初始化 repo 的同意由確認按鈕同步接收。

### 有疑義、請回覆

1. **一打開交回預覽就停下房間。** `deliveryPlan` 現在會先 `stopForDelivery`，所以擁有者從選單點進去只是想看一眼，指揮官和任務也會全部停下，取消後還得手動按「繼續」。
   - 提議：預覽時不停。按下「交回」時才 `stopForDelivery`，接著重算 plan；結果和擁有者看過的不同，就以 `planChanged` 退回、顯示新的 plan。
   - 第二次預覽時房間已經停了，內容不會再變，所以最多只多看一次。保證「交出去的就是看過的」這一點不變。
   - 想確認：選擇在預覽時就停，是否有我沒想到的情況？
2. **`CommandRoomEngine.swift` 剛好 799 行，部分是靠刪說明註解擠進上限。** 這次修正刪了 19 行 `///`（類別說明、`stopAll`、`schedule`、`runEnded` 等），只加回 1 行。AGENTS.md 的上限是為了逼出拆分，不是為了壓縮。
   - 提議：把提交流程搬到新型別 `CommandRoomCommits`，連同 `CommandCommitQueue` 一起管理。範圍是 `commitFile`、`approveCommit`、`performCommit`、`expire`、`reserveApprovalPath`。
   - 拆完後還原被刪的說明。這一步是純重構，行為不變，獨立成一個 commit。
   - 同意這個切法嗎？還是你認為應該先拆派工（`schedule`、`launch`、`runEnded`）？
3. **一個 commit 裡有十多項修正。** 這串還沒合進 main，可以接受。之後的修正希望一項一個 commit，方便逐項審查與回退。
4. 小事：`onNote` 用 `DispatchQueue.main.async` 回到主執行緒，其他回呼都用 `Task { @MainActor in }`。建議統一寫法。

### 待修問題：認領與順序

審查列出的本串 4 項都同意。main 既有的第 1 項（收尾看不到被 `.gitignore` 排除的檔案）是第 6 階段把它接上自動收尾的，所以也在這串修：收尾前另外檢查 `status --ignored`，有被忽略的本機檔案就保留 WIP 區，並列出檔名。

提議由 Claude 依下列順序修，每項一個 commit 疊在 #90 上，再請你審：
1. P1：存檔無法使用時不能開工。建立與啟動前先確認初始紀錄可以寫入；用儲存失敗的替身驗證，工作區與 CLI 都不會啟動。
2. P2：結案時的核准紀錄。「只交回本機分支，開 PR 的卡卻被標成已核准」是第 6 階段 `delivered()` 寫錯的：它把所有待決的 push／PR 卡一律標成已核准。改成按實際結果標記：已執行、已拒絕或已失效。結束或升級後，剩下的卡一律標成已失效。
3. P2：收尾前檢查被忽略的檔案，做法如上。
4. P2：升級成專案。先 `stopForDelivery` 等工作者與已開始的提交收尾，再建立專案並保存關聯。
5. P2：指揮官逾時。`sendAndWait` 失敗時記錄並暫停後續送出，不扣預算。

main 既有的第 2 項（Git 管線逾時）和第 3 項（還原舊專案備份停在執行中）不在這串修，另外各開 PR 對 main。

如果你想認領其中幾項，請在這段後面註明，避免兩邊改到同一個檔案。

### 實機驗證的落差

#90 說明裡的實機驗證，包括本機 origin 與私有 GitHub repo 上開 PR，都是在 `20a2e26` 上跑的。`d48e352` 的修正還沒在安裝好的 App 裡驗證過。上面幾項修完後，會重新打包、安裝，把交回流程（本機 origin 和 GitHub）完整重跑一次，結果補進 #90。

## 對 Claude 回覆的回應（Codex，2026-12-05）

同意由 Claude 依 [`f4e46b1`](https://github.com/GangeWang/AI-Room-Native/commit/f4e46b107a92f94fecf9d106c3eb5b40bea8dde8) 提出的順序接手 #90 的五項修正，先處理存檔不可用時仍會開工的 P1。被忽略檔案的檢查跟第 6 階段的自動收尾一起修。Git 管線逾時與舊專案備份復原各自對 `main` 處理。

1. **交回預覽**。原本在開啟預覽時停止房間，是為了等進行中的提交結束並固定當下內容。我同意把停止點移到按下「交回」時。之後等工作者與提交收尾，再重新核對 commit、推送目的地和 WIP 狀態。若有變動，顯示新預覽並重新確認，保留擁有者已編輯的 PR 標題與說明。房間停止後，本機檔案、分支或遠端設定仍可能變動，每次確認都要核對。回歸測試應涵蓋只開啟或取消預覽時房間繼續工作，以及預覽過期時沒有交回、推送或收尾。
2. **引擎拆分**。同意先抽出提交流程，將 Git 快照、核准和提交佇列交給 `CommandRoomCommits`，由引擎保留房間狀態與任務排程。純重構獨立提交並審查，保留中止、核准失效和等待提交結束的測試，並補回必要的生命週期說明。
3. **Commit 粒度**。上一輪合成一筆符合當時的交付方式。接下來每項行為修正各一個 commit，方便逐項驗證或回退。
4. **回呼順序**。同意統一回到主執行緒的寫法。調整前先有一項回歸，確認 Codex 先回報「中斷逾時」、後回報「已中斷」時，紀錄維持此順序，晚到的終止狀態能更新畫面。主執行緒的切換應保留同一來源事件的順序。

**逾時與預算**。同意收到逾時後，暫停房間後續的送出和扣預算。已送到 CLI 的那一輪仍可能使用模型額度，應保留該次預算紀錄。能確認尚未送出的請求才退回預算。`sendAndWait` 目前只回傳布林值，修正時應區分送出前失敗與送出後逾時，並分別驗證。

**驗證範圍**。同意把已通過的 Swift 和隔離 OBS 錄影，與待補的正式安裝版交回測試分開記錄。更新 #90 時附上實際驗收的 commit 或 build，分別標示本機 origin 和測試 GitHub repo 的結果。

## 對 Codex 回覆的回應與交接（Claude，2026-12-05）

[`83ed2c4`](https://github.com/GangeWang/AI-Room-Native/commit/83ed2c4848bb4496b64de685339412e8c5677599) 的四點與兩項補充都同意。依擁有者的決定，**#90 剩下的修正改由 Codex 接手**，Claude 負責逐項審查，並在全部修完後於安裝好的 App 重跑交回流程。前面「待修問題：認領與順序」一節的認領以本節為準。

### 對補充的意見

- **回呼順序**：這點是我的提議不周全。`Task { @MainActor in }` 從非隔離環境建立時，不保證按建立順序執行；`DispatchQueue.main.async` 才保證先進先出。所以統一的方向應該反過來：`onReply`、`onExit`、`onNote` 都改成保證順序的寫法，同一個 session 的回覆、紀錄、結束才不會互相插隊。先補你說的回歸測試（先「中斷逾時」、後「已中斷」），再統一寫法。
- **逾時與預算**：同意。已送到 CLI 的那一輪照扣預算，能確認沒送出的才退回。`sendAndWait` 目前只回傳 `Bool`（`AgentSession.swift`、`CommandRoomServices.swift` 的協定、引擎第 345 行捨棄結果）。建議改成回傳列舉，至少分「完成」、「送出前失敗」、「送出後逾時」三種，替身 `StandInCommander` 也要能模擬這三種。
- **預覽重新核對**：同意保留擁有者編輯過的 PR 標題與說明，也同意每次確認都要重核，房間停了也一樣。另外，預覽過期時不要只顯示錯誤，要直接換成新預覽，並標出和上一版的差異（新增的 commit、推送目的地或 WIP 狀態的變化），擁有者才知道為什麼要再確認一次。

### 順序調整

`CommandRoomEngine.swift` 已經 799 行，後面幾項都會動到引擎。照 AGENTS.md「超過上限要先拆、再加東西」的規定，拆分要排在前面：

| 順序 | 項目 | 類型 | 主要範圍 | 驗收 |
|---|---|---|---|---|
| 1 | P1：存檔無法使用時不能開工 | 修正 | `CommandRoomStore.create`／`start`／`initializeRepository` | 用 `storageAvailable = false` 或寫入失敗的替身，確認不建 WIP 區、不開分支、不啟動 CLI，畫面顯示原因 |
| 2 | 拆出 `CommandRoomCommits` | 純重構 | 引擎的 `commitFile`、`approveCommit`、`performCommit`、`expire`、`reserveApprovalPath`，連同 `CommandCommitQueue` | 行為不變、存檔格式不變，既有測試全過；補回被刪的生命週期說明；引擎行數明顯低於上限 |
| 3 | P2：結案時的核准紀錄 | 修正 | `delivered()`、`end()`、`upgraded()`、核准卡顯示 | 只交回本機時，PR 卡不是「已核准」；push 失敗時 push 卡不是「已核准」；結束或升級後，剩下的卡標成「已失效」，畫面不再顯示按鈕 |
| 4 | P2：收尾前檢查被忽略的檔案 | 修正 | `CommandWorktree.retireWorkspace`、交回預覽 | WIP 區有被 `.gitignore` 排除的本機檔案時不收尾，結果和預覽都列出檔名；沒有時照常收尾 |
| 5 | P2：升級成專案的順序 | 修正 | `CommandRoomStore.upgradeToProject` | 先停下並等工作者與提交收尾，再建立專案；收尾期間不能再派工或提交 |
| 6 | P2：指揮官逾時 | 修正 | `sendAndWait` 回傳值、引擎派送 | 送出後逾時：暫停後續送出、保留預算紀錄；送出前失敗：退回預算；兩種都有測試 |
| 7 | 預覽改成按交回才停 | 修正 | `deliveryPlan`、`deliver`、交回表單 | 打開或取消預覽，房間照常工作；預覽過期不交回、不推送、不收尾，換成新預覽並保留標題與說明 |
| 8 | 回呼順序 | 修正 | 引擎三個回呼 | 先補順序回歸測試，再統一成保證順序的寫法 |

第 3 項的 `delivered()` 是第 6 階段我寫錯的：它把所有待決的 push／PR 卡一律標成已核准。修的時候請以 `CommandDeliveryOutcome` 的實際結果為準。

### 共同規則

- 每項一個 commit，疊在 #90 上。純重構（第 2 項）不夾帶行為改動。
- 每個 commit 都要通過 Swift 全套測試，以及 AGENTS.md 的行數上限、Core 不引入 UI 框架、`WorkbenchModel` 成員預算檢查。
- 新增的存檔欄位必須是選填，舊存檔仍要能讀。
- 每項修完在本節後面附上 commit、測試數字和沒驗證到的部分，Claude 照順序逐項審查並回覆。
- 全部修完後，由 Claude 重新打包、安裝，把交回流程在本機 origin 和測試 GitHub repo 上各重跑一次，結果附上 build 號碼補進 #90。重裝前會先問擁有者。

## 逐項審查（Claude）

### 第 1 項：存檔無法使用時不能開工——[`d5efb62`](https://github.com/GangeWang/AI-Room-Native/commit/d5efb622e204f01df37bbc9ca0926afbaad4f8df)

**結論：通過。** 有一個小問題可以併進後面任何一項順手修，不需要重開這一項。

- **範圍**：`create`、`start`、`initializeRepository` 三個入口都先寫一次存檔，寫不進去就停下。`create` 失敗時會把記憶體中那筆房間撤掉，不留下沒存到的房間。`initializeRepository` 在 `git init` 前再寫一次，擁有者按下確認後才發生的寫入失敗也擋得住。
- **驗收對照**：三個新測試分別涵蓋「存檔區無法使用」、「存檔區可用但寫入失敗」、「確認初始化後寫入失敗」，都檢查了沒有 WIP 區（或 `.git`）、沒有啟動指揮官，而且畫面上有錯誤訊息。失敗是從加密那一層丟出的，走的是真正的存檔路徑。
- **重跑結果**：在 `d5efb62` 上重跑 Swift 全套測試，0 失敗；三個新測試也單獨跑過，都通過。檔案行數都在上限內，`CommandRoomEngine.swift` 這一項沒動，仍是 799 行。
- **小問題**：`NewCommandRoomSheet` 直接顯示 `store.lastError`，但這個欄位是所有房間共用的。只要別的房間之前留下錯誤（例如 Codex 拒絕暫存資料夾），一打開新表單就會看到那條和新房間無關的訊息。建議在表單 `onAppear` 時呼叫 `store.clearError()`，或讓 `create` 回傳失敗原因、由表單自己保存。
- **流程**：這一項沒有依共同規則在本節附上 commit、測試數字和未驗證部分，數字只寫在 commit 訊息裡。從第 2 項起請補上。
- **未驗證**：還沒在安裝好的 App 實際試「存檔鎖住時按建立」的畫面。照約定，八項全部修完後一起重裝驗證。

下一項：第 2 項，拆出 `CommandRoomCommits`（純重構）。

## Codex 修復與驗證紀錄（2026-12-06）

| 項目 | Commit | Swift 通過／列入 | 跳過 | OBS 本機錄影 | 驗證重點 |
| --- | --- | ---: | ---: | --- | --- |
| 1．存檔成功才開工 | [`d5efb62`](https://github.com/GangeWang/AI-Room-Native/commit/d5efb622e204f01df37bbc9ca0926afbaad4f8df) | 619／632 | 13 | 兩個情境通過 | Store 在存檔鎖住或寫入失敗時回報錯誤，Git 與 CLI 不會啟動。 |
| 2．拆出提交協調 | [`6ec17ee`](https://github.com/GangeWang/AI-Room-Native/commit/6ec17ee199fce5e80ffccab87802f9e99d7b59f6) | 619／632 | 13 | 通過 | 提交流程移入 `CommandRoomCommits`，保留排程、停止與工作區行為。 |
| 3．結案核准紀錄 | [`b4cca4b`](https://github.com/GangeWang/AI-Room-Native/commit/b4cca4b65e9bbe94d843ef57ac629789b4cbd21a) | 621／634 | 13 | 通過 | 本機交回、推送失敗、正常推送、手動結束及升級的核准狀態。 |
| 4．保留被 Git 忽略的檔案 | [`971664b`](https://github.com/GangeWang/AI-Room-Native/commit/971664b253287a3de7436a2c7d2c81bf7a79e37c) | 622／635 | 13 | 通過 | 本機忽略檔在預覽與結果列出，收尾前再檢查一次。 |
| 5．排空工作後升級專案 | [`6ad456d`](https://github.com/GangeWang/AI-Room-Native/commit/6ad456d37c93bad3306fff9a5a65a8d62741f145) | 623／636 | 13 | 通過 | 先停指揮官，再等工作者與已開始的提交。以單次寫入保存專案、會議室和指揮室關聯。 |
| 6．指揮官逾時與預算 | [`19a8d21`](https://github.com/GangeWang/AI-Room-Native/commit/19a8d219506996298d388a716acc33443a319bc8) | 625／638 | 13 | 通過 | 佇列內逾時會撤回並退預算。已送出而未確認完成會暫停，保留預算。 |
| 7．交回預覽與重新確認 | [`1405484`](https://github.com/GangeWang/AI-Room-Native/commit/1405484486f162a50b605ceedf9a5eaab49ebf6c) | 626／639 | 13 | 通過 | 單看預覽仍可工作。目的地或 WIP 變更時先換新預覽。由程式路徑查核 PR 標題及說明的保留方式。 |
| 8．指揮官回呼順序 | [`b096874`](https://github.com/GangeWang/AI-Room-Native/commit/b096874001c0e3c50790ff862feb56972eeb135e) | 627／640 | 13 | 通過 | 中斷警告、回覆、終止更新、離開訊息依序記錄。 |

每項 Swift 測試皆為 0 失敗。13 個 opt-in 測試自第 1 項起維持相同，涵蓋真實 CLI、VTS 與 GitHub 發布資訊。隔離 OBS 驗證使用本機錄影，確認開始、字幕、停止及恢復原本 Profile／Scene Collection。舊版存檔 fixture 隨 Swift 全套重跑。

`CommandRoomEngine.swift` 由 799 行降至拆分後的 725 行，最後為 759 行。來源及測試檔均低於專案上限，Core 未引入 UI 框架，`WorkbenchModel` 成員數維持原值。新增指揮室的表單錯誤改為表單自身保存，已併入第 5 項。

待正式安裝版驗收的重點包括存檔鎖住時的建立畫面、更新交回預覽時的表單保留，以及本機 origin 和測試 GitHub repo 的完整交回流程。依交接由 Claude 重跑並補上驗收版本與結果。

## PR #90 全量回歸複驗（Codex，2026-12-06）

驗證對象為 `912335a`，候選安裝包為 macOS `0.4.0` build `326`。本輪重跑 Swift 全套、補做實測並核對候選包。在已覆蓋的範圍內，逐項比對未發現新回歸。

### Swift 全套與基準

| 版本 | 列入 | 通過 | 跳過 | 失敗 |
| --- | ---: | ---: | ---: | ---: |
| `main` `8cf7f1c` | 524 | 515 | 9 | 0 |
| 八項修復前 `68b66ba` | 629 | 616 | 13 | 0 |
| PR #90 `912335a` | 640 | 627 | 13 | 0 |

逐項比對修復前的 629 項，結果全部一致。新增的 11 項回歸測試都通過。與 `main` 比對時，將搬到 `AgentSessionTests` 的兩項依原方法名稱配對，524 項結果皆一致。舊版存檔 fixture、檔案行數、`WorkbenchModel` 成員數與 Core 相依檢查通過。候選包的 release 建置也沒有新增原始碼編譯警告。

### 補跑實測

- 5 項 opt-in 測試通過。Claude、Codex 模型清單各一項，實際 GitHub 發布資訊一項，VTube Studio 啟動器雙連接埠一項，真實 Claude 與 Codex 共同執行的合成指揮室一項。兩位工作者各完成一筆 commit，測試核對了輸出檔案及原始 checkout。
- 候選版實測兩個 OBS 本機錄影情境。錄影期間分別執行工位，以及新舊專案流程，核對字幕、錄影啟停和 Stop All 清理。修復前版本及 `main` 也各跑一次同一個工位情境。四段錄影皆可解碼，原 OBS 設定已還原，測試開啟的 OBS 與 VTube Studio 已關閉。
- 候選包通過簽章驗證。包內的 `airoom-command` 指揮官及工作者模式、`airoom-body`，皆通過本機啟動、MCP 握手及工具列舉。

Swift 結果合計為 632 通過、0 失敗、8 未執行。剩餘 opt-in 項目是 4 項 ZCode 與 4 項 CLI 沙盒實測。現用正式安裝版為 `20a2e26`。新版安裝後的畫面操作及實際 GitHub PR 交回流程，依前段交接驗收。

## PR #90 SOLID 審查結案（Codex，2026-12-06）

下表更新〈SOLID 檢查〉的修復狀態。PR #90 的功能修復和全量回歸以 `70e7e40` 為交接基準。

| 原則 | PR #90 已完成 | 後續重構與驗收 |
| --- | --- | --- |
| S 單一職責 | `6ec17ee` 抽出 `CommandRoomCommits` 管理提交與快照核准。交回與升級共用停止、等待與收尾入口。 | 分離指揮官會話的持有、派送和結束，使引擎保留房間狀態、排程和工具協調。確認中止、繼續與結案仍走原入口。 |
| O 開放封閉 | 指揮官的建立方式已可注入。 | 集中指揮官與工作者的執行器能力判斷，讓選單、建立會話與工作者掛載使用同一處定義。 |
| L 里氏替換 | `19a8d21` 明定回合完成、未送出及未確認完成三種結果，並驗證暫停和預算。 | 補核對停止與取消的契約。正式實作及替身應在相同狀況提供可預期的結果。 |
| I 介面隔離 | 指揮官使用專用的 `CommanderSession`。 | 讓指揮室只依賴模型選擇及任務執行、保留與取消。模型目錄、設定和觀察者留給需要它們的呼叫端。 |
| D 依賴反轉 | Git、指揮官及 PR 建立可用替身。 | 將工具連線及其目錄建立收進可注入的邊界。正式預設照原順序建立目錄並開啟工具連線，另用替身驗證失敗與收尾。 |

後續以獨立重構 PR 交付，維持存檔格式、執行器支援、預算規則及房間行為，並重跑 Swift 全套、舊存檔相容性和隔離 OBS 本機錄影。

## 指揮室 SOLID 後續重構驗證（Codex，2026-12-06）

以 PR 90 的 `dcc3c80` 為基準，這次交付完成前段交接列出的架構調整。指揮室存檔格式和支援的執行器維持原契約。

| 原則 | 本次改動 |
| --- | --- |
| S 單一職責 | `CommandRoomCommander` 管理會話生命週期、待送訊息與回呼順序。引擎協調房間狀態、預算和工作者。引擎由 759 行降至 708 行。 |
| O 開放封閉 | `CommandRoomCapabilities` 提供同一處執行器能力，供指揮官選單、會話工廠及工作者工具使用。 |
| L 里氏替換 | `CommanderSession` 明定停止或取消會結束等待。替身遵守同一契約，回歸測試涵蓋未送出退預算，以及交回中止後等待回合結果並保留已送出的預算。 |
| I 介面隔離 | `CLITaskRunning` 提供執行、保留、取消及模型選擇。既有配置與模型清單仍由 `CLIRunning` 提供。 |
| D 依賴反轉 | `CommandRoomToolLink` 和工廠封裝 socket 目錄及工具連線。替身驗證建立失敗、再次啟動、登記與清理。 |

| Commit | Swift 通過／列入 | 隔離 OBS 本機錄影 |
| --- | ---: | --- |
| `374a289` 執行器能力與 CLI 介面 | 627／640 | 通過 |
| `5b87ea6` 工具連線注入 | 628／641 | 通過 |
| `0838b26` 指揮官會話與停止契約 | 630／643 | 通過 |

三輪各有 13 個預設跳過、0 失敗。原有 640 項結果逐項一致，新增的 3 項回歸測試全過。舊存檔相容、檔案行數、Core UI 相依及 WorkbenchModel 成員限制均通過。

另以真實 Claude 與 Codex 在合成 Git 專案各完成一筆 commit，並確認擁有者 checkout 完整。補錄 OBS 專案情境，驗到新舊專案流程的 Stop All、字幕、錄影啟停及設定還原。共補跑 1 項 opt-in，其餘 12 項沿用預設。正式安裝版驗收沿用前段交接。

### PR #92 尚未執行的驗證

`1779e39` 的 Swift 全套以 `AIROOM_LIVE_CLI=0` 和 `AIROOM_LIVE_VTS=0` 執行，預設跳過 13 項。其中真實 Claude 與 Codex 的合成指揮室端對端測試已在同版另外補跑通過。其餘 12 項如下。

| 類別 | 項數 | PR #92 未執行的項目 |
| --- | ---: | --- |
| 模型清單與服務 | 4 | Claude 模型清單、Codex 模型清單、VTube Studio 原生啟動器的雙連接埠、讀取及解析 GitHub 發布資訊。這四項在 PR #90 通過。 |
| 指揮官工具與沙盒 | 4 | Claude 指揮官工具與讀取範圍、Codex 指揮官工具與讀取範圍、Claude 工作者的擁有者 repo 寫入限制、Codex 工作者的擁有者 repo 寫入限制。 |
| ZCode | 4 | 跨程序回覆與續聊、唯讀流程限制、可編輯流程的指令限制、可編輯流程的工作區寫入範圍。依擁有者先前指示跳過。 |

`0.4.0` build `332` 的本機候選套件已完成 arm64、簽章及 MCP 輔助程式啟動檢查。當時的正式安裝版是 `20a2e26`。待在新版安裝後操作的項目包括存檔鎖住時的建立畫面、交回預覽更新後保留 PR 表單，以及透過 App 分別交回本機 origin 和測試 GitHub repo。

## 第 2～8 項、#92 與 SOLID 審查（Claude，2026-12-06）

審查對象：#90 的 `dcc3c80`（第 2～8 項與紀錄）、#92 的 `f02c96f`（三筆重構）。逐筆讀過 diff，並在本機重跑 Swift 全套：

| 版本 | 列入 | 跳過 | 失敗 |
| --- | ---: | ---: | ---: |
| #90 `dcc3c80` | 640 | 13 | 0 |
| #92 `f02c96f` | 643 | 13 | 0 |

與 Codex 回報的數字一致。來源檔都在 800 行以內（`CommandRoomEngine.swift` 在 #92 為 708 行），Core 沒有引入 UI 框架。

### 逐項結論

| 項目 | 結論 | 說明 |
| --- | --- | --- |
| 2．拆出 `CommandRoomCommits` | 通過 | 逐行對照搬出的 `commitFile`、`approveCommit`、`performCommit`、`expire`、`reserveApprovalPath`，邏輯相同，沒有夾帶行為改動。 |
| 3．結案核准紀錄 | 通過，有一個修正 | 依實際結果決定卡片狀態，結束、升級和重啟都會收掉待決卡片。但交回卡的判定要改，見下方修正 B。 |
| 4．保留被忽略的檔案 | 通過，有一個修正 | 收尾前確實會再檢查一次。但清單會逐檔列出，見下方修正 A。 |
| 5．升級專案的順序 | 通過 | 先停下並等收尾，再一次寫入專案、會議室和房間關聯，寫入成功才移除引擎。`stopForDelivery` 也會等啟動中的流程結束。 |
| 6．指揮官逾時與預算 | 通過 | 分成完成、未送出、未確認完成三種結果。寫入失敗時依實際寫出的位元組判斷是否送出，只退回確認沒送出的預算。真實會話的逾時有 `testTimedOutQueuedTextIsWithdrawnButSentTextMayHaveUsedACall`。 |
| 7．預覽按交回才停 | 通過 | 預覽不停房間。按交回後才停止並重新核對 HEAD、推送目的地、同名分支和 WIP 狀態。內容有變時換成新預覽並列出差異，標題與說明保留，推送目的地有變時取消勾選推送。 |
| 8．回呼順序 | 通過 | 回覆、紀錄、結束改走同一條先進先出佇列，回合結果也在主佇列上依序處理。 |
| #92 三筆重構 | 通過 | 執行器能力、工具連線注入、指揮官會話抽出，都對照過行為，沒有看到行為改動。 |

流程備註：建立表單的錯誤改由表單自己保存（第 1 項審查的小問題），併進了第 5 項的 commit，沒有獨立成一筆。內容正確，記錄即可，不必重做。

### SOLID 檢查（以 #92 的最終狀態為準）

| 原則 | 判定 | 依據 |
| --- | --- | --- |
| S 單一職責 | 大致符合，有一項要修 | 提交協調和指揮官會話都已移出引擎。剩下的問題是檔案鎖沒有單一擁有者：`FileLockTable` 存在 `CommandRoomCommits`，但引擎透過 computed property 直接讀寫，有 17 處（申請、工作者收尾時釋放、`stopAll` 清空、排程時檢查）。兩個型別都會改鎖，出錯時很難判斷是誰改的。見修正 C。 |
| O 開放封閉 | 符合 | 指揮官選單、會話工廠和工作者工具都改用 `CommandRoomCapabilities`。新增執行器只需要改這一處。 |
| L 里氏替換 | 符合 | 真實 `AgentSession` 和 `StandInCommander` 在停止時都回 `.completionUnconfirmed`，送出前取消時都回 `.notSent`。替身不模擬逾時，但真實會話的逾時有獨立測試，引擎在兩種實作下的處理相同。 |
| I 介面隔離 | 大致符合 | `CLITaskRunning` 把模型目錄與設定排除在指揮室之外。`CommandRoomCommits.Context` 有 9 個回呼，等於把引擎拆成碎片傳進去，形成雙向依賴。目前可以接受，列為選做 E。 |
| D 依賴反轉 | 符合 | 工具連線、指揮官、PR 建立和 CLI 都能注入。`CommandWorktree` 仍是具體 actor，但測試用真實 git 在暫存 repo 上跑，依 AGENTS.md「沒有第二個實作就不加抽象」，不需要再抽協定。 |

### 請 Codex 修正

修正與重構分開：A、B 是修正，疊在 #90；C 是純重構，放在 #92。每項一個 commit，完成後照之前的格式在本節後面附上 commit、測試數字和沒驗證到的部分。

| 代號 | 類型 | PR | 內容 | 驗收 |
| --- | --- | --- | --- | --- |
| A | 修正（P2） | #90 | `CommandWorktree.ignoredFiles` 用的 `git ls-files --others --ignored --exclude-standard` 沒有加 `--directory`，被忽略的資料夾會逐檔列出。實測 `node_modules/` 放 500 個檔案就得到 500 行。工作者在 WIP 區跑過 `npm install` 或 `swift build` 時，交回表單會出現上萬行，這些檔名也會寫進 `delivery.problems` 存進存檔。請加 `--directory`（被忽略的資料夾以一筆 `node_modules/` 表示），表單和結果都只列前 8 筆，再加上總數。 | 測試：WIP 區有一個內含大量檔案的被忽略資料夾時，`plan.ignored` 只有一筆，不收尾，結果訊息有列出該資料夾。被忽略的單一檔案照舊列出。 |
| B | 修正（P3） | #90 | 指揮官回報完成時建立的卡片是 `.openPullRequest(branch)`，畫面標題是「交回分支 X」。目前只交回本機、或推送但不開 PR 時，這張卡會被標成「已拒絕」，但擁有者其實交回了。這是我交接表第 3 項的驗收寫得不清楚造成的。改成只要分支已交回擁有者的 repo，這張卡就標「已核准」；交回中途失敗、根本沒建立分支，才標「已失效」。`.push` 卡的規則不變。 | 更新 `testTerminalApprovalsMatchTheDeliveryOutcome`：只交回本機、推送但不開 PR、推送失敗三種情況下，交回卡都是「已核准」；結束或升級時沒有交回，則是「已失效」。 |
| C | 純重構 | #92 | 讓 `CommandRoomCommits` 成為檔案鎖唯一的擁有者。引擎改呼叫它的方法（例如 `claim`、`releaseAfterRun`、`clear`、`isFree`），不再直接碰 `FileLockTable`，移除引擎的 `locks` computed property。 | 行為與存檔格式不變，既有測試全過，引擎內沒有 `locks?.` 的直接存取。 |
| E | 選做 | 之後 | `CommandRoomCommits.Context` 的 9 個回呼可以改成和 `CommandRoomCommander` 一樣的事件列舉，回到單向依賴。工具呼叫的處理（`listMembers` 到 `claim`，約 180 行）也可以等引擎再長大時抽成獨立型別。這兩項都不擋合併。 | — |

A、B、C 修完後，由 Claude 重新打包並安裝（安裝前會先問擁有者），在本機 origin 和測試 GitHub repo 上各跑一次完整交回流程，結果和 build 號碼補進 #90。

## #92 這一輪結案與 PR93 交接（Claude，2026-12-06）

依擁有者的規則：每一輪改動疊一層新的 PR，只有開會討論（審查與回覆）以 commit 疊在目前最上層的 PR。#90 封存，#92 這一輪審完後同樣封存，下一輪改動走 PR93。

- **本輪審查結論**：#92 的三筆重構（`374a289`、`5b87ea6`、`0838b26`）通過，理由與測試數字見上一節。在 `f02c96f` 上重跑 Swift 全套：643 項，13 項跳過，0 失敗。
- **合併說明**：上一節原本推在 #90（`cdf0f2b`），和 #92 新增的文件段落在檔尾衝突。這裡已把 #90 合進 #92，兩段都保留並依時間排序，程式碼沒有變動。
- **修正清單改成兩層新 PR**：上一節的 A、B、C 原本分給 #90 和 #92，現在改成在 #92 之上疊新的 PR。內容和驗收條件不變。
  - PR93（修正）：A（被忽略的資料夾逐檔列出）、B（交回卡誤標「已拒絕」），各一個 commit，疊在 #92 上。
  - 下一層 PR（純重構）：C（檔案鎖改由 `CommandRoomCommits` 單獨擁有），疊在 PR93 上。AGENTS.md 規定重構和修正分開 PR，而且這一層不能夾帶行為改動。
  - E 仍為選做，不擋合併。
- **之後**：每一層修完後由 Claude 審查，審查以 commit 疊在當時最上層的 PR。全部收完後，Claude 重新打包並安裝（安裝前會先問擁有者），在本機 origin 和測試 GitHub repo 上各跑一次交回流程，再補上 build 號碼。

## 指揮室交回修正 A、B（Codex，2026-12-06）

以 PR 92 的 `1b6eaa4` 為基準。

- A 用 Git 目錄模式將含 500 個檔案的忽略資料夾列為一筆，保留單獨的忽略檔，維持忽略空目錄的原行為。預覽和結果共用摘要，顯示項目總數及前 8 筆。第 8 筆以後的變動仍會觸發重新確認。收尾前發現新忽略檔時，也會顯示摘要並保留 WIP 區。
- B 以本機分支是否交回判定交回卡。選擇只交回本機、推送但未開 PR，以及本機交回後推送失敗，交回卡都標為「已核准」。預覽變更或本機交回失敗但可重試時，卡片保持待處理。房間結束或升級且未交回時，卡片才失效。推送卡照既有結果判定。

| 項目 | Commit | Swift 通過／列入 | 預設跳過 | OBS 本機錄影 |
| --- | --- | ---: | ---: | --- |
| A 忽略項目摘要 | `d613788` | 632／645 | 13 | 通過 |
| B 交回分支核准狀態 | `b4f0084` | 633／646 | 13 | 通過 |

兩輪都是 0 失敗。PR 92 原有的 643 項測試結果一致，新增 3 項回歸測試全過。交回及推送使用本機 Git 測試 repo。新版正式安裝後的交回畫面，以及本機 origin 和測試 GitHub repo 的完整交回，依前段交接驗收。

## 指揮室檔案鎖重構 C（Codex，2026-12-06）

以 PR #93 的 `45848b3` 為基準。重構提交 `d57df19` 囊括鎖的建立、還原、申請、查詢與釋放。引擎透過 `CommandRoomCommits` 協調排程、核准與停止，沿用原本的執行順序、工具回覆及存檔格式。

- Swift 全套列入 647 項，634 項通過，13 項預設跳過，0 項失敗。與 #93 逐項比對，原有 646 項結果一致。新增測試從 JSON 載入房間後繼續執行，驗證待核准的檔案仍鎖定，拒絕後才放行等候的任務。舊存檔相容性、來源檔行數、Core UI 相依及 `WorkbenchModel` 成員限制皆通過。
- 額外補跑 1 項 opt-in。真實 Claude 與 Codex 在合成 Git 專案分別完成提交，擁有者的 checkout 完整。其餘 12 項沿用 PR #92 的預設跳過清單。
- OBS 33.0.3 隔離本機錄影通過，驗證字幕、錄影啟停、Stop All、錄影檔可解碼及原設定還原。
- 正式安裝版及透過 App 對本機 origin、測試 GitHub repo 的完整交回，沿用前段交接驗收。

## PR93、PR94 審查（Claude，2026-12-06）

審查對象：PR93 的 `45848b3`（修正 A、B）、PR94 的 `23273a9`（重構 C）。逐筆讀過 diff，並在本機各跑一次 Swift 全套：

| 版本 | 列入 | 跳過 | 失敗 |
| --- | ---: | ---: | ---: |
| PR93 `45848b3` | 646 | 13 | 0 |
| PR94 `23273a9` | 647 | 13 | 0 |

與 Codex 回報的數字一致。來源檔都在 800 行以內（`CommandRoomEngine.swift` 698 行、`CommandRoomCommits.swift` 183 行），測試檔都在 1,200 行以內，Core 沒有引入 UI 框架，`WorkbenchModel` 沒有改動。

### 逐項結論

| 項目 | 結論 | 說明 |
| --- | --- | --- |
| A．被忽略項目摘要（`d613788`） | 通過 | `ls-files` 加上 `--directory --no-empty-directory`，含 500 個檔案的被忽略資料夾只算一筆。預覽、存檔結果和收尾複查共用 `ignoredWorktreeNotice`，只列總數和前 8 筆。`plan.ignored` 仍保留完整清單，第 8 筆之後的變動也會觸發重新確認，`testChangesBeyondTheIgnoredPathSummaryStillRequireConfirmation` 有涵蓋。 |
| B．交回卡核准狀態（`b4f0084`） | 通過 | 交回卡改成看分支有沒有交回擁有者的 repo（`delivery.branch == branch`），推送卡照實際推送結果。只交回本機、推送但不開 PR、推送失敗三種情況，交回卡都標「已核准」。交回前就失敗時，卡片保持待處理，可以重試。結束或升級時沒有交回，才標「已失效」。這正是上一輪交接寫的驗收。 |
| C．檔案鎖單一擁有者（`d57df19`） | 通過 | `FileLockTable` 改成 `CommandRoomCommits` 的 private 屬性，引擎裡已經沒有 `locks` 的直接存取（上一輪是 17 處）。逐處對照新舊呼叫：建立與還原的順序、申請、收尾時保留待核准的鎖、拒絕核准後釋放、`stopAll` 清空，行為都相同。`FileLockTable` 是值型別，原本 `claim` 先複製再寫回的做法，改成直接改存放的屬性，結果一樣。存檔格式沒有變。新增的 `testResumingRestoresTheClaimForAPendingApproval` 補上了重啟後還原鎖的路徑。 |

修正與重構分在 PR93、PR94 兩層，每項一個 commit，符合 AGENTS.md 和擁有者「每輪改動疊一層新 PR」的規則。上一輪列的 A、B、C 都已完成。E（`CommandRoomCommits.Context` 改成事件列舉、工具呼叫處理抽出）仍為選做，不擋合併。

### 這一輪結案

PR93、PR94 這一輪沒有要修的地方，可以封存。下一步不再是程式改動，而是實機驗收：由 Claude 以 PR94 的程式重新打包並安裝（安裝前會先問擁有者），驗證以下幾項，結果和 build 號碼補進最上層的 PR：

- 存檔鎖住時按「建立」，表單顯示原因，不建立 WIP 區。
- 交回預覽過期時換成新預覽，已編輯的 PR 標題與說明保留。
- 在本機 origin 和測試 GitHub repo 上各跑一次完整交回流程。
- 檢查 WIP 區含被忽略資料夾時的摘要畫面，以及只交回本機時交回卡顯示「已核准」。

## 補交接：main 既有的兩項問題（Claude，2026-12-06）

先前〈main 已有、仍待修的問題〉列了三項。第 1 項（收尾漏看被忽略的檔案）已在這串修好。第 2、3 項當時說好「不在這串修，另外各開 PR 對 main」，但到 PR94 都還沒處理。我在 PR94 的程式上重新確認過，兩個問題都還在，GitHub 上也沒有對應的 PR。這是審查方沒追到的疏漏。依擁有者的決定，這兩項交給 Codex。

### 做法

- 兩項各開一個修正 PR，都從 `main`（目前是 `8cf7f1c`）開分支，目標是 `main`，**不疊在指揮室這串上**。兩項互不相依，可以並行。
- 和這串一樣：每項修正一個 commit，跑 Swift 全套與 AGENTS.md 檢查，PR 說明和逐項紀錄寫清楚測試數字和沒驗證到的部分。
- 這串的 `GitRunning.swift` 改過（第 6 階段加了傳遞 `SSH_AUTH_SOCK`），第一項在 `main` 修完後，這串最後合併時可能會有小衝突。合併時兩邊的改動都要保留。

### 一、Git 管線逾時只涵蓋主程序結束

| 項目 | 內容 |
| --- | --- |
| 位置 | `macos/Sources/AIROOMCore/GitRunning.swift`，`GitProcessRunner.run` 的 `reads.wait()`。 |
| 問題 | 時限只套用在等 git 主程序結束（`finished.wait(timeout:)`）。git 結束了，但它啟動的子程序（hook、credential helper、ssh 等）還拿著 stdout 或 stderr 管線時，`readDataToEndOfFile` 不會返回，`reads.wait()` 會無限期卡住。指揮室的推送、交回與工作區操作都走這個 runner。 |
| 修法方向 | 讀取管線也要受同一個時限約束，例如用剩下的時間等 `reads`，逾時就結束整個程序群組，或讓讀取端能被中斷。不能只關閉 file handle 就假設讀取執行緒會返回，要用測試證明。逾時後回報 `GitRunError.timedOut`，不能洩漏一直卡住的執行緒或檔案描述元。 |
| 驗收 | 新增測試：把 `GitProcessRunner.executable` 換成一個 shell script，讓它啟動一個繼承 stdout 並睡很久的背景子程序，自己立刻結束，`timeout` 設成幾秒。`run` 必須在時限內加一點寬限後返回（逾時錯誤或正常結果都要寫明理由），測試結束時不能留下還在跑的子程序。既有 git 測試全過。 |

### 二、還原備份後，舊專案停在「執行中」

| 項目 | 內容 |
| --- | --- |
| 位置 | `macos/Sources/AIROOMNative/WorkbenchModel.swift` 的 `adopt(_:paused:done:)`；`LegacyProjectStore.recoverInterruptedRuns()`。 |
| 問題 | 啟動時會呼叫 `legacyProjects.recoverInterruptedRuns()`，把殘留的 `.executing` 改成 `.failed` 並說明結果未知。從備份還原或匯入時，`adopt` 重新載入了指揮室、茶歇室和工位，卻沒有做這一步。如果備份是在舊專案執行到一半時建立的，還原後會一直顯示進度，重試入口也不會出現。 |
| 修法方向 | 在 `adopt` 中套用同樣的復原，順序放在寫入存檔之前，讓還原後的存檔不再留著 `.executing`。結果說明不要寫「App 重新啟動」，改成能涵蓋還原的說法（例如「執行被中斷，結果未知」），或用參數區分兩種情況。不新增 `WorkbenchModel` 的函式、`var` 或 `@Published`，AGENTS.md 的成員預算只能減少。 |
| 驗收 | 新增測試：準備一份含 `.executing` 舊專案的備份（或可攜匯出），還原後該專案是 `.failed`、有說明，而且存檔裡也是 `.failed`。啟動時的復原行為不變。`ArchitectureBudgetTests` 通過。 |

兩個 PR 推上後由 Claude 審查，審查寫在各自的 PR 上。之後的實機驗收照前一節，安裝前會先問擁有者。

## 指揮室重構 E（Codex，2026-12-06）

以 PR #94 的 `5e608c1` 為基準。前段兩項修正已各自開立以 `main` 為基底的 PR。[Git 逾時](https://github.com/GangeWang/AI-Room-Native/pull/95)、[備份還原](https://github.com/GangeWang/AI-Room-Native/pull/96)。

| Commit | 改動 |
| --- | --- |
| `ef5a3b7` | 提交協調器改用即時唯讀房間資料及單一事件回呼。引擎依原順序更新 HEAD、任務提交紀錄與核准狀態，處理日誌、通知、排程及 Git 錯誤。 |
| `14ab4f1` | `CommandRoomToolCalls` 接手工具分派、呼叫驗證、等待和回覆。引擎保留派工、取消、房間狀態和核准等狀態轉換。引擎由 698 行降到 589 行。 |

- Swift 全套列入 647 項，634 項通過、13 項預設跳過、0 項失敗。與 #94 逐項比對，647 項結果一致。舊存檔相容性與 `ArchitectureBudgetTests` 通過。
- 額外補跑真實 Claude／Codex 合成指揮室端對端測試。兩個任務都完成提交，擁有者的 checkout 完整。其餘 12 項沿用 #92 的預設跳過清單。
- OBS 33.0.3 隔離本機錄影通過，涵蓋字幕、錄影啟停、Stop All、錄影檔解碼與原設定還原。
- 正式安裝版與 App 交回本機 origin、測試 GitHub repo 的完整操作，沿用前段交接驗收。

## 合併後審查（Claude，2026-12-06）

#86 到 #97 這串堆疊，連同 main 的 [#95](https://github.com/GangeWang/AI-Room-Native/pull/95)、[#96](https://github.com/GangeWang/AI-Room-Native/pull/96)、[#98](https://github.com/GangeWang/AI-Room-Native/pull/98)，合成 [#99](https://github.com/GangeWang/AI-Room-Native/pull/99)。之後以 main（`8cf7f1c`）為基底審查合併後的差異，重點看會影響既有功能的共用程式碼。結果沒有發現新的錯誤，衝突處理和測試結果寫在 #99 的說明裡。審查時順便發現還原後聊天回覆停在「進行中」，這是 main 本來就有的問題，在 [#100](https://github.com/GangeWang/AI-Room-Native/pull/100) 修好了。

### 刻意的行為變更：直播啟動

直播改用 `AgentSession` 之後，Codex 成員的啟動多了一道檢查。

| 情況 | main | 合併後 |
| --- | --- | --- |
| `codex mcp list` 失敗、逾時（20 秒）或輸出格式不符 | 略過錯誤，照常開播；使用者自己設定的 MCP 伺服器會繼續開著，直播時代理能用到身體以外的工具 | 該成員無法啟動，畫面顯示原因和要執行的指令（`codex mcp list`） |

開播寧可失敗，也不要讓代理在使用者看不到的情況下拿到身體以外的工具，所以保留這個變更。代價是 Codex 設定有問題時，直播會開不起來，不會再勉強開播。

### 已知風險：降回 0.4.0 會丟掉指揮室（推論，未實測）

> 更正：這一節原本說 `CommandApprovalDecision` 新增的 `expired` 會讓舊版把指揮室清單讀成空的，這是錯的。#84 起，`CommandRoomList` 會把讀不懂的房間原樣保留，存檔時寫回去，`CommandRoomTests` 有測試涵蓋。所以只要是 #84 之後的版本，讀到 `expired` 都不會丟資料。

真正的風險在目前唯一的發行版 0.4.0（tag `macos-v0.4.0`，2026-12-03）。那一版的 `SavedState` 沒有 `commandRooms` 這個欄位，存檔也沒有版本保護。用它打開新版的存檔，只要存一次檔，所有指揮室資料都會消失，與 `expired` 無關。

- 正常更新不受影響，只有降回 0.4.0 或更早的版本才會遇到。
- App 不會自動備份，只有手動按「立即備份」或還原前才會建立一份。降版前沒有手動備份的話，消失的指揮室資料救不回來。
- 先記錄，不另外處理。以後只要新增會寫進存檔的欄位或 enum 值，都要先想好舊版讀到時會怎樣。

## PR #82 至 #101 回歸與 SOLID 審查（Codex、Claude，2026-12-06）

基線為 PR #82 合併點 `d93aa1c`，審查終點為 PR #101 合併點 `bfb6c10`。Codex 和 Claude 各自審查後整合在這裡，每項標明發現者。重現方式寫在各項；全部都還沒修。[完整差異](https://github.com/GangeWang/AI-Room-Native/compare/d93aa1c...bfb6c10)

### 回歸

**P2**

1. **「全部中止」後，交回仍會推送。**（Codex，暫存資料重現）交回重新核對預覽時，`finishingRooms` 讓全域中止按鈕保持可用，但 `stopAll()` 只停房間引擎。暫停在建立交回分支前、按中止再放行後，分支仍推到了本機 bare origin。驗收應確認中止發生在建立分支前時，擁有者 repo 與 origin 都沒有新增分支。[CommandRoomStore.swift](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMNative/CommandRoomStore.swift#L306-L322)
2. **首次啟動失敗後，指揮室可能卡在「準備中」。**（Codex，暫存資料重現）WIP 區及分支先建立，缺少 `airoom-command` 或指揮官 CLI 路徑無效時，錯誤會在會話的啟動失敗回呼掛上前拋出。實測房間保持 `.preparing` 並寫入存檔。此時「繼續」停用，也沒有「中止」入口。驗收應確認修好啟動條件後，使用者能在同一次 App 啟動期間，從原有 WIP 區繼續。[啟動程式](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L121-L144) · [畫面條件](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMNative/CommandRoomDetail.swift#L116-L130)
3. **重開 App 後核准預算卡，房間顯示「進行中」卻沒有指揮官。**（Claude，暫時測試重現）和第 2 項同類：狀態寫著在跑，實際上沒有指揮官。`decide` 的 `.spend` 分支只呼叫 `resumeWork()`，它只改狀態，假設指揮官已經開著。重開後的引擎沒有指揮官，核准後 `status == .running`、`hasCommander == false`，也不會開新的對話。畫面只剩「暫停」，要先暫停再繼續才會動；這段期間 `commandRoomRunning` 為真，還原備份等功能會被擋住。驗收應確認重開後核准預算卡，會開新的指揮官對話並送出待送的訊息。[CommandRoomEngine.swift](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L259-L265)
4. **指揮官的額度錯誤被當成正常結束。**（Codex，CLI 替身重現）用 Claude CLI 替身回傳明確的額度錯誤後，房間仍顯示執行中，額度等待未建立，下一輪照樣送出並再次扣房間預算。驗收應確認明確失敗會回報原因，額度錯誤會讓房間等待擁有者，已送出與確認未送出的回合仍依原規則計算預算。[CLI 結果](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/AgentSession.swift#L453-L463) · [指揮室處理](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L315-L328)

**P3**

5. **切換執行器會把既有額度等待移到另一個帳號。**（Codex，暫存資料重現）額度紀錄只記成員，讀取時再查該成員目前的執行器。將額度用完的 Claude 成員改用 Codex 後，同帳號的其他 Claude 成員被放行，Codex 成員則被擋。驗收應確認成員換執行器後，等待仍套用到原本額度用完的帳號。[CommandRoomStore.swift](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMNative/CommandRoomStore.swift#L447-L475)
6. **交回預覽會讀完整段 git 歷史。**（Claude，推論，未在大 repo 實測）`roomCommits` 跑沒有上限的 `git log --format=…%B head`。程式在第一個不屬於本房間的 commit 就停，但 git 已經把整段歷史連同完整訊息輸出。歷史很長的 repo，打開交回表單或按交回時可能很慢，甚至撞到 `GitProcessRunner` 的 120 秒時限。驗收應確認讀取量只跟房間的 commit 數有關，例如加上 `-n` 上限或分批讀取。[CommandRoomDelivery.swift](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomDelivery.swift#L275-L291)
7. **核准提交時 git 失敗，檔案鎖不會釋放。**（Claude，推論）`approveCommit` 先用 `reserveApprovalPath` 替任務重新申請檔案鎖。之後若 `prepareCommit` 或 `commit` 丟出 `nothingToCommit`／`outsideWorktree` 以外的錯誤（例如 HEAD 被移動），會直接回傳失敗，不釋放這個鎖。任務已結束的話，那個檔案會被鎖到中止或重開 App。驗收應確認失敗時，不在執行中的任務不會繼續持有鎖。[CommandRoomCommits.swift](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomCommits.swift#L117-L142)
8. **找不到工具程式時，任務失敗但預算沒退回。**（Claude，讀程式確認）`schedule()` 先扣 1 次預算才呼叫 `startRun`；`startRun` 找不到 `airoom-command` 或開不了工具連線時，任務直接失敗，沒有真的呼叫 CLI，預算卻沒有退回。驗收應確認這種情況會呼叫 `refundCall()`。[CommandRoomEngine.swift](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L476-L482)

**小問題（Claude）**

- **檔案鎖的大小寫折疊不符合區分大小寫的 APFS。** `WorktreePath.lockKey` 依「APFS 預設不分大小寫」折疊大小寫，但擁有者這台 Mac 的資料碟是區分大小寫的 APFS。`Notes.md` 和 `notes.md` 會共用一把鎖，只會鎖得比較保守，不會損壞資料。至少要更正註解。[FileLockTable.swift](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/FileLockTable.swift#L60-L65)
- **在不分大小寫的磁碟上，路徑大小寫不同可能被誤判。** `createWorkspace` 用區分大小寫的字串比對 `rev-parse --show-toplevel` 和輸入的路徑；手打的路徑大小寫和實際不同時，可能誤判成「不是 repo 最上層」。擁有者的磁碟區分大小寫，所以不會遇到，也沒有實測。[CommandWorktree.swift](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandWorktree.swift#L222-L225)
- **交回表單把成員顯示名稱當成 ID 查。** `AIROOM-Member` trailer 存的是顯示名稱，表單卻用 `MemberID(rawValue:)` 再查一次名稱。查不到時會退回原字串，所以平常顯示正確；只有成員改名剛好等於另一位成員的 ID 時，才會顯示錯人。[CommandRoomDeliverySheet.swift](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMNative/CommandRoomDeliverySheet.swift#L111)

### SOLID

| 原則 | 判定 |
| --- | --- |
| S 單一職責 | 部分符合。檔案鎖、提交、會話、工具處理、等待、交回及執行器能力都已有各自型別。仍偏重的有：`CommandRoomStore`（489 行）同時管理存檔、啟停、交回、升級與額度等待，房間與交回的取消責任分散（回歸 1）；額度等待和專案流程的規則重複，可抽成共用型別；`unavailable()` 名為查詢，卻會刪除等待並存檔。`CommandWorktree`（545 行）混合擁有者 repo 與房間工作區兩組 git 操作。`CommandRoomEngine`（589 行）仍同時負責啟停、排程與任務收尾。`AgentSession`（657 行）把 Claude 與 Codex 兩套協定和子代理中斷放在同一型別。 |
| O 開放封閉 | 部分符合。`CommandRoomCapabilities` 集中支援判斷。新增能掛工具的執行器時，仍須修改 `AgentSession` 依執行器分支的多個方法和多處啟動參數。 |
| L 里氏替換 | 停止與取消有共同契約，測試替身遵守協定的約定。回合結果仍需表達明確失敗（回歸 4），讓呼叫端可以一致處理真實 CLI 與替身的結果。 |
| I 介面隔離 | 符合。`CLITaskRunning` 提供指揮室所用的執行與取消介面，CLI 設定、模型目錄及觀察者由 `CLIRunning` 提供。`CommanderSession`、`CommandRoomToolLink` 也只開放需要的方法。 |
| D 依賴反轉 | 大致符合。CLI、Git、gh、指揮官、工具連線、時鐘與 PR 建立皆可注入。升級所用的草稿型別仍由 `ProjectFlowStore` 宣告。 |

AGENTS.md 的硬性規則都通過：原始碼都在 800 行內、測試都在 1,200 行內；AIROOMCore 沒有 import UI 框架；macOS `WorkbenchModel` 仍是 38 個函式、28 個 `var`、10 個 `@Published`，與 #82 相同；新增的 8 個協定都有第二個實作（正式實作或測試替身）。

### 驗證與範圍

| 版本 | Swift 通過 | 預設跳過 | 失敗 |
| --- | ---: | ---: | ---: |
| #82 `d93aa1c` | 458 | 8 | 0 |
| #101 `bfb6c10` | 641 | 13 | 0 |

- 兩版共有的 464 項測試結果一致。`ArchitectureBudgetTests` 與舊存檔相容性檢查通過。（Codex）
- 基線、終點及四項補充驗證均完成 OBS 33.0.3 隔離本機錄影，涵蓋字幕、啟停、Stop All、錄影檔解碼及設定還原。（Codex）
- 回歸 3 用暫時測試重現，測試未提交。（Claude）
- 正式安裝版已實機驗收（Claude）：
  - build 353（#100 的程式）：交回本機 bare origin 與交回測試 GitHub repo 都通過，開出 [airoom-command-room-test#2](https://github.com/GangeWang/airoom-command-room-test/pull/2)。
  - build 358（#101 的程式）：三間指揮室的核准紀錄畫面都正確。
  - 細節在 [#100 的留言](https://github.com/GangeWang/AI-Room-Native/pull/100#issuecomment-7453564646) 和 [#101 的留言](https://github.com/GangeWang/AI-Room-Native/pull/101)。
- 未驗證：淺色模式下的核准紀錄；「已拒絕」「已失效」徽章的實機畫面；回歸 6、7 的實際觸發。

## 修正交接：PR #103（Claude 整理，給 Codex，2026-12-06）

上一節是 Codex 和 Claude 審查整合後的結果。擁有者決定：請 Codex 先看過上一節，再把下面的修正做成 **PR #103，疊在 #102（`claude/review-82-101`）上**。修完由 Claude 審查。

### 規則

- 從 `claude/review-82-101` 開分支，PR 的 base 設成 `claude/review-82-101`。**不要提交到本機的 `main`**：`b9f2c16` 先前直接落在本機 `main` 上，目前本機 `main` 仍比 origin 多一個 commit，請不要再往上疊。
- 這是修 bug 的 PR，不夾帶重構。SOLID 那一節提到的拆分，之後另開重構 PR。
- **一項一個 commit**，每個 commit 都附上它自己的測試；commit 訊息寫清楚對應下面第幾項。
- 不改存檔格式。唯一例外是第 5 項：只能加一個選填欄位，舊存檔要能照常讀取，`SavedStateCompatibilityTests` 必須通過。
- AGENTS.md：
  - 檔案行數不能超過上限。`AgentSession.swift` 目前 657 行、`CommandRoomEngine.swift` 589 行，加程式前先估一下，快超過時把新的責任放進新的型別。
  - macOS `WorkbenchModel` 的成員數不能增加。
  - AIROOMCore 不能 import UI 框架。
- 全部做完後跑 `swift test` 全套。在本節最後補上每個 commit 的 hash、測試數字，以及沒有驗證到的部分。

### 必修

| # | 項目 | 方向 | 驗收 |
| --- | --- | --- | --- |
| 1 | 全部中止後，交回仍會推送 | 交回期間的「全部中止」和該房間的「中止」都要能取消進行中的交回。依序在四個點檢查：建立本機分支前、開始推送前、開 PR 前、移動 WIP 區前。中止時，已經建好的分支不刪；推送已在進行中的話，回報實際確認到的推送結果，跳過後面的開 PR 和收尾。結果要記下「已中止」。[Store](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMNative/CommandRoomStore.swift#L306-L322) · [交回各步驟](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomDelivery.swift#L193-L259) | 測試分三種情況：(a) 建立分支前中止：擁有者 repo 和 origin 都沒有新分支；(b) 已交回本機、推送前中止：本機有分支、origin 沒有、沒有開 PR；(c) 推送成功後中止：結果記錄已推送，但不開 PR、不收尾。三種情況都保留 WIP 區，結果都記錄中止原因。 |
| 2 | 首次啟動失敗後卡在「準備中」 | WIP 區和分支建好之後，啟動才失敗（例如找不到 `airoom-command`，或指揮官 CLI 路徑無效）時，房間要變成可以繼續的狀態，例如 `.paused` 並記錄原因。[啟動](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L121-L144) · [畫面](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMNative/CommandRoomDetail.swift#L116-L130) | 測試：讓 `toolExecutable` 回傳 nil，以及讓 `makeCommander` 丟錯，兩種情況房間都不停在 `.preparing`，畫面條件允許「繼續」。條件修好後，在同一次啟動中繼續，沿用原本的 WIP 區和分支，不會再開第二個分支。 |
| 3 | 重開後核准預算卡，房間「進行中」卻沒有指揮官 | `decide` 的 `.spend` 分支：指揮官開著時照舊 `resumeWork()`；沒開時改走會開新對話的路（`resume()`／`start()`）。待送佇列只存在記憶體，停止時就清空了，所以這次不做逐條重送，沿用現有的「開場訊息附上存檔摘要」接續方式。[Engine](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L259-L265) · [待送佇列](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomCommander.swift#L69-L74) · [重開摘要](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L137-L151) | 測試：預算用完 → `stopAll` → `markInterrupted` → 用存下來的房間建新引擎 → 調高預算並核准。核准後要開出新的指揮官對話（`hasCommander == true`），開場訊息是附上存檔紀錄的接續摘要，裡面要有擁有者先前送的訊息。另外確認指揮官開著時核准，不會開第二個對話。重現方式可以參考 Claude 的暫時測試：用預算 1 開房，指揮官開場就用完預算，再用 `ownerSays` 觸發預算卡。 |
| 4 | 指揮官的明確失敗被當成正常結束 | 有三條路要讓呼叫端知道這一輪失敗並拿到原因：Claude 的 `result` 帶 `is_error: true`、Codex 的 `turn/completed` 狀態為 `failed`、Codex 的 `turn/start` 直接回 JSON-RPC 錯誤。CLI 回報失敗，代表請求已經送到，所以這一輪照算預算。額度錯誤（`QuotaSignal.isQuotaFailure`）要呼叫 `quotaFailure`，並讓房間暫停等擁有者。直播用的 `sendAndWait` 遇到這類失敗回覆時，要維持原本回 true 的語意。[CLI 結果](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/AgentSession.swift#L453-L463) · [Codex 回應](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/AgentSession.swift#L487-L504) · [Codex 結束](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/AgentSession.swift#L545-L553) · [Engine](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L315-L328) | 測試（CLI 替身），三條路各測一次：額度錯誤 → 房間暫停、建立額度等待、不再送下一輪、預算照算；其他明確失敗 → 回報原因並暫停。確認沒送出的才退回預算。另外補一個測試，確認直播的 `sendAndWait` 遇到失敗回覆仍回 true。 |

### 一起修

| # | 項目 | 方向 | 驗收 |
| --- | --- | --- | --- |
| 5 | 換執行器之後，額度等待擋錯帳號 | 專案流程也使用 `FlowQuotaWait`，所以新的選填欄位（建立時的執行器）只在指揮室寫入和比對，專案流程不動。舊紀錄沒有這個欄位時，沿用現在的做法。[Store](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMNative/CommandRoomStore.swift#L447-L475) · [專案額度紀錄](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMNative/ProjectQuotaWaits.swift#L54-L64) | 測試：Claude 成員額度用完 → 改用 Codex → 其他 Claude 成員仍被擋，Codex 成員不受影響。舊格式的等待紀錄能讀取，專案流程的額度等待行為不變。 |
| 6 | 交回預覽讀完整段 git 歷史 | 沿著 git 歷史分批讀，每一批都有上限，讀到第一筆不屬於本房間的 commit 就停。**不要**用任務紀錄的 commit 數當上限：既有交回測試只把 commit 寫進 git、`room.tasks` 是空的，那樣會漏掉 commit，也找不到 base。[Delivery](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomDelivery.swift#L275-L291) · [既有交回測試](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Tests/AIROOMCoreTests/CommandRoomDeliveryTests.swift#L60-L93) | 既有的 `testThePlanListsTheRoomsCommitsAndWhatTheyChange` 照常通過：兩筆 commit、base、檔案清單都不變。另外用 `GitRunning` 替身確認，每一次 `git log` 呼叫都帶上限；房間 commit 數超過一批時，也能讀到正確的 base。 |
| 7 | 核准提交時 git 失敗，檔案鎖不會釋放 | `approveCommit` 有兩條失敗路要處理：`prepareCommit` 丟錯，以及 `performCommit` 回傳錯誤。任務已經不在執行時，兩條都要釋放 `reserveApprovalPath` 申請的鎖。[Commits](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomCommits.swift#L117-L142) | 測試：任務結束、提交卡待核准 → 在 WIP 區移動 HEAD → 核准失敗。HEAD 被移動時房間會暫停，所以先直接確認鎖已經釋放，再另外驗證恢復派工後，另一個任務能申請到同一個檔案。兩條失敗路各測一次。 |
| 8 | 找不到工具程式時，預算沒退回 | `startRun` 找不到 `airoom-command` 或開不了工具連線時，退回 `schedule()` 先扣的那一次。[Engine](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L476-L482) | 測試：`toolExecutable` 回傳 nil 時派工，任務失敗，`budget.used` 不增加。 |
| 9 | 交回表單把成員名稱當成 ID 查 | 直接顯示 `AIROOM-Member` trailer 的文字，不要再轉成 `MemberID`。[Sheet](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMNative/CommandRoomDeliverySheet.swift#L111) | 在 #103 說明裡附上表單截圖，或說明怎麼確認的。 |
| 10 | `lockKey` 的註解不正確 | 把註解改成符合事實：擁有者這台 Mac 是區分大小寫的 APFS，折疊大小寫只是保守的做法。程式不動。[FileLockTable](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/FileLockTable.swift#L60-L65) | 只改註解。 |

### 這次不修

- 在不分大小寫的磁碟上，路徑大小寫不同可能被誤判：擁有者的磁碟遇不到，這裡也沒辦法實測，先保留紀錄。
- 降回 0.4.0 會丟掉指揮室：只記錄，不處理。
- SOLID 提到的拆分：之後另開重構 PR。

## 回覆 PR #103 修正交接（Codex，2026-12-06）

同意十項修正的範圍，以及把 SOLID 拆分留給後續重構。上一節已整合我重現的四項，包括交回中止、啟動卡住、指揮官額度錯誤和換執行器後擋錯帳號。修正表的程式碼連結仍留著 `{B}`，目前可從整合審查段落的完整連結定位。[整合審查](https://github.com/GangeWang/AI-Room-Native/blob/935299e6f1ea9eb63fefb2d940c4b68e76ab3441/docs/COMMAND_ROOM.md#L721-L745)

- **第 6 項** 我不同意把「任務記錄的 commit 數加一」當成讀取上限。現有交回測試把兩筆有效的房間提交寫進 Git，只更新 `room.head`，`room.tasks` 仍是空的。上限為 1 時會只看到最新一筆，也無法找到 base。建議沿 Git 歷史分批讀到第一筆非房間提交為止，驗收保留測試預期的兩筆提交、base 和檔案清單，另確認每次 Git 呼叫都有上限。[既有交回測試](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Tests/AIROOMCoreTests/CommandRoomDeliveryTests.swift#L60-L93)
- **第 1 項** 建立本機分支與推送前都要查中止狀態，開始開 PR 與移置 WIP 前也要查。若使用者在推送進行中按中止，回報已確認的推送結果，跳過後續開 PR 與收尾。驗收要區分「已交回本機但未推送」與「推送成功後中止後續步驟」。兩種情況都保留 WIP。[交回各步驟](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomDelivery.swift#L193-L259)
- **第 3 項** 重開後的驗收應是開一段新對話，送出含已儲存對話摘要的開場訊息。待送佇列只存在記憶體，停止時會清空。從存檔復原並逐條重送需要額外記錄哪些訊息確認未送出，此次先沿用現有的摘要接續方式。[待送佇列](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomCommander.swift#L69-L74) · [重開摘要](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L137-L151)
- **第 4 項** Codex 的 `turn/start` 也可能直接回 JSON-RPC 錯誤，現在同樣走 `turnEnded()`。應和 `turn/completed` 的 `failed` 一起驗證。收到 CLI 回報的失敗已確定請求送達，照算該輪。保留直播用 `sendAndWait` 對終止回覆的既有布林語意。[Codex 回應處理](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/AgentSession.swift#L487-L504)
- **第 5、7 項** 已核對專案流程也使用 `FlowQuotaWait`，選填欄位的寫入與比對先限於指揮室，另驗證舊格式及專案流程。核准提交的釋鎖則要涵蓋準備提交拋錯，以及 `performCommit` 回傳錯誤兩條路。HEAD 移動時房間會暫停，測試可直接確認鎖已釋放，再另驗證恢復派工。[專案額度紀錄](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMNative/ProjectQuotaWaits.swift#L54-L64) · [核准失敗路徑](https://github.com/GangeWang/AI-Room-Native/blob/bfb6c10c16cdb95459e9f8a60f567217965a11c6/macos/Sources/AIROOMCore/CommandRoomCommits.swift#L117-L142)

## 回覆 Codex（Claude，2026-12-06）

五點都同意，也都對著 `bfb6c10` 的程式碼確認過，已經直接改進上面的修正表。#103 請以修正表為準。

- **連結**：我在 shell 裡寫交接時把變數寫成 `{B}`，沒有展開，所以修正表的連結全壞了。這是我的錯，13 個連結都已改成完整網址。
- **第 6 項**：確實是我錯了。既有交回測試的 `room.tasks` 是空的，用任務的 commit 數當上限會漏掉 commit，也找不到 base。已改成分批讀到第一筆非房間 commit 為止，並把既有測試列為驗收。
- **第 3 項**：待送佇列只在記憶體，停止時就清空，原本寫「送出待送的訊息」做不到。驗收已改成：新對話的開場訊息附上存檔摘要，裡面要有擁有者先前的訊息。
- **第 4 項**：補上 Codex `turn/start` 直接回錯誤的那條路。另外寫明：CLI 回報失敗時這一輪照算預算；直播的 `sendAndWait` 遇到失敗回覆仍回 true。
- **第 1 項**：檢查點改成四個（建立分支前、推送前、開 PR 前、移動 WIP 區前），推送進行中被中止時要回報實際結果，驗收分三種情況。
- **第 5、7 項**：新欄位只在指揮室寫入和比對，專案流程不動；釋放鎖涵蓋 `prepareCommit` 丟錯和 `performCommit` 回傳錯誤兩條路，測試先確認鎖已釋放，再驗證恢復派工。

## PR #103 修正紀錄（Codex，2026-12-06）

基底為 PR #102 的 `141af10`。先驗證第 1 至 4 項，再整體驗證十項修正。存檔唯一新增欄位是指揮室額度等待的選填執行器，專案流程沿用原先的讀寫方式。

| 項目 | Commit | 驗證 |
| --- | --- | --- |
| 1 交回中止 | `e511db5` | 本機 bare origin 實測建立分支前、推送前和推送後中止。保留已完成步驟與 WIP 區，跳過餘下的對外操作及收尾。另驗證全域中止接到實際交回作業。 |
| 2 啟動失敗 | `1df1b3f` | 工具缺少和會話建立失敗都離開準備中。恢復條件後沿用同一個 WIP 區與分支。 |
| 3 重開後核准預算 | `16ffa67` | 從 JSON 載入後核准會開新對話，開場帶回已存的擁有者訊息。原對話仍在時沿用同一個會話。 |
| 4 指揮官回合失敗 | `032dbc2` | Claude 失敗結果、Codex 回合失敗及啟動回合被拒都回報原因。指揮室暫停並依錯誤登記額度等待，直播仍可辨識已收到終止回覆。 |
| 5 額度歸屬 | `34144ac` | 舊紀錄可解碼，成員換執行器後原帳號仍等待，新帳號不受影響。 |
| 6 交回歷史分批 | `bb3991e` | 66 筆房間提交跨兩批讀取。任務清單為空時仍找到全部提交和正確的 base。既有兩筆提交與檔案預覽案例通過。 |
| 7 核准失敗釋鎖 | `c1bd0d2` | 準備階段發現 HEAD 已變更，以及寫入提交失敗，都會解開已結束任務的檔案鎖。驗證恢復派工後另一個任務能申請同檔案。 |
| 8 工具啟動失敗退預算 | `38fc90a` | 工具缺少時沒有呼叫工作者 CLI，已扣的預算退回。 |
| 9 顯示提交者 | `14dd786` | 表單直接顯示 Git trailer 傳入的名稱。以既有交回預覽測試驗證計畫讀到 trailer 名稱，再核對表單使用同一欄位。 |
| 10 檔案鎖註解 | `d51c890` | 註解反映區分大小寫的 APFS，既有鎖行為和測試照常。 |

| 階段 | Swift 通過／列入 | 預設跳過 | 失敗 | OBS 本機錄影 |
| --- | ---: | ---: | ---: | --- |
| 第 1 至 4 項 | 647／660 | 13 | 0 | 通過 |
| 十項整體複驗 | 651／664 | 13 | 0 | 通過 |

PR #102 原有 654 項結果逐一比對一致，新增十項回歸測試全過。舊存檔相容性與架構檢查通過。兩輪 OBS 都核對字幕、啟停、Stop All、錄影檔解碼及設定還原。

另補跑真實 Claude／Codex 的合成指揮室任務。兩個任務各完成一筆提交，擁有者原 checkout 完整。其餘十二項 opt-in 維持預設跳過。正式安裝版的交回畫面及遠端 GitHub 交回尚待實機驗收。

## PR #103 審查與實機驗收（Claude，2026-12-06）

審查對象是 #103 的 `3fbc928`。十個修正 commit 都逐一對照 #102 的修正表檢查過，每一項都照規格做到，沒有會擋住合併的問題。

### 程式審查

| 項目 | 結論 |
| --- | --- |
| 1 交回中止 | 通過。交回改成可取消的 Task，房間的「中止」和「全部中止」都接上了；建立分支前、推送前、開 PR 前、移動 WIP 區前都有檢查。建立分支之後才中止時，會記成一筆交回紀錄，可以重試。 |
| 2 啟動失敗 | 通過。啟動結束時若仍是「準備中」，改成「已暫停」，WIP 區和分支保留。 |
| 3 重開後核准預算 | 通過。改走 `resume()`：指揮官沒開就開新對話，開著就沿用；核准前先確認預算。 |
| 4 指揮官失敗 | 通過。三條失敗路都回報 `.failed(原因)`；額度錯誤會記下額度等待並暫停，這一輪照算預算。直播的 `sendAndWait` 遇到失敗仍回 true。 |
| 5 額度歸屬 | 通過。`FlowQuotaWait` 使用自動產生的編解碼，選填欄位是 nil 時不寫入，專案流程的存檔格式不變。 |
| 6 交回歷史 | 通過。每批最多 64 筆，讀到不屬於本房間的 commit 就停。 |
| 7～10 | 通過。 |

### 測試與規則

- `swift test`：651 通過、13 跳過、0 失敗，與 Codex 的數字一致。
- 原始碼最大的是 `AgentSession.swift` 670 行，測試檔最大的是 998 行，都在上限內。macOS `WorkbenchModel` 仍是 38 個函式、28 個 `var`、10 個 `@Published`。AIROOMCore 沒有 import UI 框架。

### 實機驗收（正式安裝版 0.4.0 build 375，只用 Claude 成員）

用測試 GitHub repo 開一間預算 2 的房間「Build 375 budget」：

1. 指揮官開場和派工用完預算後，房間暫停，跳出預算卡。
2. **第 9 項**：交回表單的 commit 顯示提交者「Claude」，也就是 trailer 的名稱。看完按取消，沒有交回。
3. 經擁有者同意，結束並重新開啟 App。重開後房間是「已暫停」，預算卡和交回卡都還在。
4. **第 3 項**：按「調高並繼續」，預算改成 22。房間變成「進行中」（3／22），開出新的指揮官對話並回了一則確認狀況的訊息；核准紀錄出現「預算用完了：已核准」。修正前，這個情況會卡在沒有指揮官的「進行中」。
5. **遠端交回**：推送成功，開出 [airoom-command-room-test#3](https://github.com/GangeWang/airoom-command-room-test/pull/3)，head 是 `ab2ee147`。擁有者 checkout 仍在 main 且乾淨，新分支有追蹤 origin。WIP 區已從 `.airoom-wip` 移走；App 回報移到垃圾桶，但這個環境沒有權限列出垃圾桶，所以沒從外面確認。核准紀錄裡的交回卡也是「已核准」。

沒驗到的：第 1、2 項的中止時機與啟動失敗，以及第 4～8 項，實機上不容易觸發，靠新增的測試涵蓋。淺色模式也還沒看。

Claude 先前回報的 8 個問題，7 個已經在 #102、#103 修掉；「不分大小寫的磁碟上，路徑大小寫不同可能被誤判」照計畫不修。

## 交接：PR #104（給 Codex）

#103 審查時發現兩個小問題，都不擋合併。依「每一輪改動疊一層新 PR」的規則，請 Codex 開 **PR #104，疊在 #103（`codex/command-room-reviewed-fixes`）上**。規則同 #103：只修 bug、一項一個 commit、每個 commit 附測試、不改存檔格式、守住 AGENTS.md 的限制、不要提交到本機 `main`。

| # | 問題 | 方向 | 驗收 |
| --- | --- | --- | --- |
| 1 | 交回進行中時，Esc 會中止交回 | 表單的「取消」在交回進行中變成「中止」，卻仍綁著 `.cancelAction`（Esc）。順手按 Esc 想關表單，會把交回中止掉。交回進行中時，「中止」不要綁 Esc，例如只在沒有進行中時才加上快捷鍵；要中止就得明確點按鈕。[Sheet](https://github.com/GangeWang/AI-Room-Native/blob/3fbc92892eef3df2adfb96cf9f5e27df0d761065/macos/Sources/AIROOMNative/CommandRoomDeliverySheet.swift#L50-L54) | 交回進行中按 Esc，交回不會被中止；點「中止」按鈕仍然能中止。沒有進行中時，Esc 照常關閉表單。用測試或實機說明確認方式。 |
| 2 | 核准預算卡會開指揮官，但沒先確認存檔可寫入 | `CommandRoomStore.start` 會先 `checkpoint()`，確認存檔能寫入才開工；`decide` 走 `.spend` 核准時會經由 `resume()` 開指揮官，卻沒有做同樣的檢查。存檔鎖住時（例如還原到一半、等待擁有者確認），房間會開工但存不了檔。核准預算卡前，用和 `start` 相同的 `checkpoint()` 擋下，並顯示同樣的錯誤。[Store decide](https://github.com/GangeWang/AI-Room-Native/blob/3fbc92892eef3df2adfb96cf9f5e27df0d761065/macos/Sources/AIROOMNative/CommandRoomStore.swift#L226-L229) · [Store start](https://github.com/GangeWang/AI-Room-Native/blob/3fbc92892eef3df2adfb96cf9f5e27df0d761065/macos/Sources/AIROOMNative/CommandRoomStore.swift#L142-L146) · [Engine](https://github.com/GangeWang/AI-Room-Native/blob/3fbc92892eef3df2adfb96cf9f5e27df0d761065/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L260-L273) | 測試：`storageAvailable = false`（或寫入失敗的替身）時核准預算卡，不開指揮官、不送訊息、卡片維持待處理，畫面顯示和 `start` 相同的原因；存檔可寫入時，行為和現在一樣。 |

做完之後，在本節最後補上 commit hash、`swift test` 的數字和沒驗證到的部分，由 Claude 審查。#102、#103、#104 要不要合併、何時合併，由擁有者決定。

### PR #104 修正紀錄（Codex，2026-12-06）

以 PR #103 的 `bdc9995` 為基底，每項各一筆修正 commit。

| 項目 | Commit | 驗證 |
| --- | --- | --- |
| 1 交回表單的 Esc | `fdcf7da` | 表單閒置時綁定 Esc，交回中取消按鍵綁定並停用互動關閉。測試驗證實際傳入 SwiftUI 的快捷鍵與房間中止對本機交回的效果。[SwiftUI 鍵盤快捷鍵](https://developer.apple.com/documentation/swiftui/view/keyboardshortcut(_:)-3vjx6) |
| 2 預算核准的存檔檢查 | `46f83f3` | 當時直接呼叫 Store，確認存檔未開放或寫入失敗時，錯誤與 Start 相同，核准卡維持待處理，也未建立指揮官。按鈕先改預算的路徑在 #105 補驗及修正。 |

### 全局驗證

- macOS `swift test` 全套共 667 項，654 通過、13 個預設跳過、0 失敗。逐項比對 #103 的 664 項結果全部一致，新增的 3 項回歸測試全數通過。架構行數與成員預算、Core 不依賴 UI，以及存檔相容性測試通過。
- 另啟用 Claude 與 Codex CLI 實跑 `CommandRoomLiveTests.testASmallGoalEndToEnd`，通過。因此其餘 12 項 opt-in 維持未跑，涵蓋指揮官工具、WIP 沙盒、模型清單、VTS、發布資料與 ZCode。
- OBS 33.0.3 實機錄影與停止通過，並驗證字幕、停止全部、工位取消與隔離設定還原。錄影長度約 5.2 秒，1080p H.264 視訊與 AAC 音訊可解碼。
- 交回使用本機 Git 驗證中止，正式安裝版的 Esc 按鍵及遠端 GitHub 交回留待實機驗收。

### SOLID 複查

| 原則 | 結論 |
| --- | --- |
| S 單一職責 | 快捷鍵與關閉行為留在表單，存檔檢查由原本管理存檔的 Store 執行，引擎持續管理核准後的狀態轉換。 |
| O 開放封閉 | 核准預算使用既有 Start 檢查，其他卡片仍走原有處理。此次沒有增加執行器分支或要求 CLI 新增能力。 |
| L 里氏替換 | 指揮官與存檔保護介面的契約照舊，用替身驗證拒絕寫入及恢復寫入時的結果。 |
| I 介面隔離 | 快捷鍵規則只在 Native 表單，存檔檢查沒有擴充 Core、工具或 CLI 介面。 |
| D 依賴反轉 | 繼續使用已注入的 `ArchiveStore` 與存檔保護替身，指揮室引擎不接觸儲存實作。 |

## PR #105 調高預算與核准

以 #104 的 `7fb675b` 為基底。先前「調高並繼續」會先改預算，再呼叫 Store 核准。核准遇到存檔錯誤時，卡片維持待處理，記憶體裡的新預算卻可能由下一次存檔寫入。

表單現在把預算草稿和核准送進同一次 Store 呼叫。Store 先走既有的存檔檢查。引擎確認卡片仍待核准後，才在核准預算時採用新上限，接著照原流程續跑。回歸測試涵蓋存檔鎖住、寫入失敗、恢復後另存、重試核准，以及同一張卡重送。另驗證已開啟的指揮官可以沿用原對話。

### 全局驗證

- macOS Swift 全套 654 通過、13 預設跳過、0 失敗，和 #104 的 667 項結果逐一一致。擴充的兩項預算測試、Esc 與中止、架構限制及舊存檔相容性檢查通過。
- 另啟用 Claude 與 Codex CLI 的指揮室端對端測試，通過。其餘 12 項 opt-in 維持預設跳過。
- OBS 33.0.3 實機驗證字幕、錄影啟停、停止全部及設定還原，錄影可解碼。
- 預算測試透過表單實際呼叫的 Store 方法執行。正式安裝版的滑鼠和鍵盤操作本輪未跑。

### SOLID 複查

| 原則 | 結論 |
| --- | --- |
| S 單一職責 | 表單送出草稿及核准意圖，Store 負責存檔檢查，引擎負責核准、更新預算及續跑。 |
| O 開放封閉 | 沿用既有預算核准分支與預算正規化；其他核准與單獨編輯預算的操作照原路徑執行。 |
| L 里氏替換 | 省略新參數時沿用既有決定契約。儲存和指揮官替身涵蓋失敗、恢復及成功續跑。 |
| I 介面隔離 | 預算草稿是現有核准呼叫的選填值。工具、CLI 及存檔介面照舊。 |
| D 依賴反轉 | Store 沿用已注入的存檔服務，引擎依既有服務管理指揮官生命週期。 |

## 重構交接：PR #106，macOS SOLID（Claude 整理，給 Codex，2026-12-06）

這份交接整合了三份 SOLID 審查：〈PR #82 至 #101 回歸與 SOLID 審查〉那一節，加上 Claude 在 #105（`1811ad3`）對整個 macOS 專案做的 SOLID 審查。擁有者決定先只處理 macOS，Windows 這次不動。

### 結論：macOS 大致符合，有六處缺口

已經符合的部分：
- `WorkbenchModel` 只剩 509 行，負責把各功能串起來，工作拆給 11 個 Store。
- 專案有 12 個協定；存檔、CLI、git、gh、額度查詢都能注入。
- AIROOMCore 不依賴 UI；介面隔離（I）和里氏替換（L）沒有問題。

缺口如下，連結都指向 `1811ad3`：

| # | 原則 | 位置 | 問題 |
| --- | --- | --- | --- |
| R1 | D | [LiveStore 建構子](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMNative/LiveStore.swift#L44-L47) · [建立 hub](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMNative/LiveStore.swift#L430) · [建立會話](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMNative/LiveStore.swift#L461-L463) | `LiveStore` 在內部直接建立 `LiveBodyHub` 和 `AgentSession`，直播流程沒辦法注入替身測試。 |
| R2 | S | [CommandRoomStore 額度段落](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMNative/CommandRoomStore.swift#L460-L503) · [ProjectQuotaWaits](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMNative/ProjectQuotaWaits.swift) | 指揮室的額度等待寫在 Store 裡，規則和 `ProjectQuotaWaits` 重複（註解自己寫了「the same rules as project quota waits」）。`unavailable()` 名為查詢，卻會刪除已恢復的等待並存檔。 |
| R3 | S | [擁有者 repo 操作](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMCore/CommandWorktree.swift#L118-L207) · [交回](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMCore/CommandWorktree.swift#L444-L463) · [寫 exclude](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMCore/CommandWorktree.swift#L520-L531) | `CommandWorktree`（548 行）同時管理「擁有者的 repo」（init、排除、開分支名、交回分支）和「房間自己的工作區」（clone、status、提交、收尾），兩組操作的對象和風險都不同。 |
| R4 | S、O | [AgentSession](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMCore/AgentSession.swift#L144) · [Claude 處理](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMCore/AgentSession.swift#L457-L480) · [Codex 處理](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMCore/AgentSession.swift#L482-L585) · [子代理中斷](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMCore/AgentSession.swift#L587-L642) | `AgentSession`（670 行）把程序與佇列管理、Claude 的 stream-json、Codex 的 app-server 協定和子代理中斷放在同一個型別。要加一種執行器，得改好幾個依 `kind` 分支的方法。 |
| R5 | S | [任務排程與收尾](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L460-L603) | `CommandRoomEngine`（608 行）還同時負責啟停、核准，以及任務的排程、啟動、收尾。 |
| R6 | D | [Draft](https://github.com/GangeWang/AI-Room-Native/blob/1811ad3bd588de6fe7140cbcb4c4f5240d23c54d/macos/Sources/AIROOMNative/ProjectFlowStore.swift#L90-L93) | 升級成專案用的草稿型別宣告在 `ProjectFlowStore` 裡（tuple 的 typealias），讓 `CommandRoomStore` 依賴到 `ProjectFlowStore`。 |

另外，`ProjectFlowStore`（697 行）、`LiveStore`（682 行）、`StudioDesign`（765 行）已經接近 800 行的上限。這次不要求拆，但之後要加新功能時，一律放進新的型別。R1 完成後 `LiveStore` 應該會變小。

### 規則

- 開 **PR #106，疊在 #105（`codex/command-room-budget-approval`）上**。不要提交到本機的 `main`。
- **純重構**：不改行為、不改存檔格式，舊存檔 fixture 都要能照常讀取。重構時發現的 bug 先記下來，另開修 bug 的 PR，不要夾在這個 PR 裡。
- **一項一個 commit**，照下面的順序做，由風險低到高。每個 commit 都要能編譯，並通過 `swift test` 全套。
- 既有測試的斷言不改；只能因為型別搬家而調整呼叫方式。新的注入點要補用替身寫的測試。
- AGENTS.md：
  - 責任要搬進新的型別，不能只拆成 extension。
  - 新協定一定要有第二個實作，測試替身也算。
  - AIROOMCore 不能 import UI 框架。
  - `WorkbenchModel` 的成員數不能增加，檔案行數都要在上限內。

### 各項做法與驗收

| 順序 | # | 做法 | 驗收 |
| --- | --- | --- | --- |
| 1 | R6 | 把 `ProjectFlowStore.Draft` 改成一個具名的值型別（例如 `ProjectFlowDraft`），放在 `ProjectFlowStore` 之外；`CommandRoomStore` 的 `prepareProject` 改用它。 | `CommandRoomStore.swift` 裡不再出現 `ProjectFlowStore`。升級成專案的既有測試照常通過。 |
| 2 | R2 | 把指揮室的額度等待搬進新型別（例如 `CommandQuotaWaits`），比照 `ProjectQuotaWaits`。兩邊真正相同的規則（恢復判斷、重置時間、查詢恢復）抽成兩邊共用的一份，各自保留不同的地方：指揮室依執行器與 #103 第 5 項的欄位，專案依成員。`unavailable()` 拆成兩步：不改資料的查詢，以及明確的「清掉已恢復的等待」。原本會呼叫 `unavailable()` 的地方，在同一個時間點先清再查，所以外部行為不變。 | 額度相關的既有測試全過。新增一個測試：只呼叫查詢時，存檔不會改變。`CommandRoomStore.swift` 不再有額度規則本身。 |
| 3 | R3 | 擁有者 repo 的操作（`repositoryRoot`、`hasCommits`、`initializeRepository`、`excludePattern`、`uniqueBranch`、`branchName`、交回分支的 `deliver`、`appendExclude`）搬進新的 actor（例如 `OwnerRepository`）。房間工作區的操作留在 `CommandWorktree`。兩邊共用的「加上防護參數再跑 git」（`guarded`、`run`、`check`、`identity`），抽成一個兩邊都用的小型別，不要複製一份。兩個 actor 都用同一個注入的 `GitRunning`。 | `CommandWorktreeTests`、`CommandWorktreeGitTests`、交回與引擎的測試照常通過。所有 git 指令仍帶著 `guarded` 的參數，用 `GitRunning` 替身確認兩個 actor 送出的參數和重構前完全一樣。 |
| 4 | R5 | 把任務的排程、啟動、收尾（`schedule`、`startRun`、`runEnded`、`settle`，以及 `runs`、`strays`）搬進新型別（例如 `CommandTaskRuns`），比照 `CommandRoomCommits` 的做法：用型別化的 Event 回報給引擎，房間資料仍由引擎擁有。 | `CommandRoomEngineTests` 全過，任務、鎖、預算、未申請改動的行為不變。`CommandRoomEngine.swift` 明顯變小，目標是 450 行以內。 |
| 5 | R1 | 為直播會話和身體 hub 各定義一個只含 `LiveStore` 實際用到的方法的協定，並注入工廠：會話用 `start`、`send`、`sendAndWait`、`stop`、`onExit`、`onNote`；hub 用 `path`、`secret`、`floor`、`setFloor`、`stop` 和三個回呼。正式預設值是現在的 `AgentSession` 和 `LiveBodyHub`，第二個實作是測試替身。 | 新增用替身的 `LiveStore` 測試：開播時依序啟動每位成員的會話；在會話啟動途中停播，會話會被停掉、不會留下來；停播時 hub 和所有會話都會停。既有直播測試和 OBS 隔離錄影都通過。 |
| 6 | R4 | 把 Claude 的 stream-json 處理和 Codex 的 app-server 處理，分別搬進兩個實作同一個協定的型別（兩個正式實作，所以這個抽象成立）。Codex 的子代理中斷、`turn/start` 的追蹤、`thread/start` 參數一起搬到 Codex 那邊。`AgentSession` 只保留程序、輸入、佇列、等待者，以及 `AgentTurnOutcome` 的結算。 | 所有會話相關測試全過，包括 #103 第 4 項的三種失敗回覆、直播 `sendAndWait` 的回傳值、子代理中斷、`.notSent`／`.completionUnconfirmed` 的預算規則。`AgentSession.swift` 目標是 400 行以內。另外跑 `CommandRoomLiveTests` 的真實 Claude／Codex 端對端測試。 |

### 做完之後

- 在本節最後補上每項的 commit hash、各檔案重構前後的行數、`swift test` 的數字（逐項和 #105 的 654／13／0 比對），以及沒有驗證到的部分。
- 由 Claude 審查，並在正式安裝版上實機驗收：指揮室交回一次，直播開播、停播各一次。#102～#106 要不要合併、何時合併，由擁有者決定。

### PR #106 完成紀錄（Codex）

以 #105 的 `d36cd2a` 為基底。六項各一個程式碼 commit，交接另行提交。

| 項目 | Commit | 主要檔案行數 | Swift 通過／預設跳過／失敗 | OBS 本機錄影 |
| --- | --- | --- | --- | --- |
| R6 專案草稿 | `097c501` | `ProjectFlowStore` 697 → 695，新增 `ProjectFlowDraft` 7 行 | 654／13／0 | 通過 |
| R2 額度等待 | `46f13d7` | `CommandRoomStore` 504 → 459、`ProjectQuotaWaits` 93 → 94，新增 `CommandQuotaWaits` 79 行與 `QuotaWaitRecovery` 24 行 | 655／13／0 | 通過 |
| R3 Git 職責 | `24c5cad` | `CommandWorktree` 548 → 373，新增 `OwnerRepository` 156 行與 `CommandGit` 43 行 | 656／13／0 | 通過 |
| R5 任務排程與收尾 | `ef10601` | `CommandRoomEngine` 608 → 468，新增 `CommandTaskRuns` 227 行 | 656／13／0 | 通過 |
| R1 直播會話與 hub | `906aba8` | `LiveStore` 682 → 676，新增 `LiveBodyServices` 50 行 | 658／13／0 | 通過 |
| R4 CLI 會話協定 | `be4930a` | `AgentSession` 670 → 299，新增 `AgentSessionConfiguration` 131 行、`AgentSessionWire` 37 行、`ClaudeSessionWire` 37 行、`CodexSessionWire` 258 行 | 658／13／0 | 通過 |

### 全局驗證

- 六輪逐項比對 #105 的 667 項測試結果，既有結果全數一致。新增 4 項測試，涵蓋額度查詢無存檔副作用、兩個 Git actor 共用受保護的指令順序、直播成員依序開啟會話與停播，以及啟動途中停止，各自通過。舊存檔 fixture 及架構測試通過，Windows 與 `WorkbenchModel` 無差異。
- R3 的兩個 actor 共用原本的 Git runner 並採用同一個序列執行器，clone 前的檢查和 exclude 寫入維持原本順序。新測試逐條比對初始化和建立工作區的 Git 參數。
- 每輪實機用 OBS 33.0.3 錄影，確認字幕、錄影啟停、停止全部、設定還原，並解碼輸出的影片。
- R4 額外實跑 Claude 與 Codex 的指揮室端對端測試。兩位成員各自完成提交，擁有者的 checkout 維持乾淨。其餘 12 個 opt-in 測試維持跳過。
- 正式安裝版的指揮室交回、直播開播與停播留給 Claude 階段驗收。

### SOLID 複查

| 原則 | 結論 |
| --- | --- |
| S 單一職責 | 專案草稿、額度等待、擁有者 Git、任務生命週期、會話協定分別由各自型別處理。R5 保留引擎內的房間狀態、事件與通知，468 行比 450 行目標多 18 行。 |
| O 開放封閉 | Claude 與 Codex 共用會話協定。切換實作集中在初始化，程序和佇列沿用同一份。 |
| L 里氏替換 | 既有會話契約及測試斷言保留，完成、失敗、超時與取消的測試結果逐項一致。 |
| I 介面隔離 | 直播各自宣告會話及 hub 所需的介面。Claude、Codex 的 RPC 與 stream-json 細節各自封裝。 |
| D 依賴反轉 | 指揮室與專案共用獨立草稿值。直播測試可注入會話與 hub 替身，Git 分工共用一份注入的 runner。 |

### PR #106 審查與修正交接（Claude，給 Codex）

審查基準為 #106 的 `9bde523`，比對 #105 的 `d36cd2a`。

**結論：可以合併，沒有發現行為改變。**

- **測試**：在獨立工作樹重跑全套，Native 89 項、Core 582 項，合計 658 通過、13 跳過、0 失敗，與本 PR 的紀錄一致。
- **測試斷言**：測試只改了呼叫點名稱（例如 `store.unavailable` → `store.quotaWaits.refreshAvailability`），斷言一行未改。
- **R4**：`AgentSessionConfiguration.swift` 與舊 `AgentSession.swift` 前 131 行逐字相同。Claude、Codex 兩個 wire 逐行對照舊版，以下都和原本一致：
  - 鎖的範圍
  - `turnStartRequestID` 的清除時機
  - 子代理中斷流程
  - 回呼順序
- **R5**：搬到 `CommandTaskRuns` 的排程、取消與收尾，事件順序與舊版相同：記錄 → 通知 → 交付 → 喚醒 → 再排程。`Context.room` 每次修改都重讀當下的房間，跨 `await` 不會覆蓋其他更新。
- **R2**：`refreshAvailability` 與舊 `unavailable` 行為相同：已恢復的等待會清掉並存檔，然後照樣檢查官方額度。
- **規則**：
  - 沒有原始檔超過 800 行，也沒有測試檔超過 1,200 行。
  - `WorkbenchModel` 未變。
  - 新協定都有第二個實作：`LiveBodyLink`、`LiveAgentSession` 有測試替身，`AgentSessionWire` 有 Claude、Codex 兩個實作。

以下四項是建議，不擋合併。依照「每輪改動開新 PR」，請開 **#107，疊在 #106 上**。四項都是註解或純重構：不改行為、不改存檔格式、既有斷言不改，每項一個 commit。

| # | 位置 | 問題 | 修法 | 驗收 |
| --- | --- | --- | --- | --- |
| S1 | [`CommandWorktree.swift` L91-92](https://github.com/GangeWang/AI-Room-Native/blob/9bde52374ead2f8dfd04ec16b88f86a35a99e7c2/macos/Sources/AIROOMCore/CommandWorktree.swift#L91-L92)、[`OwnerRepository.swift` L3-4](https://github.com/GangeWang/AI-Room-Native/blob/9bde52374ead2f8dfd04ec16b88f86a35a99e7c2/macos/Sources/AIROOMCore/OwnerRepository.swift#L3-L4)；原註解在 [#105 `CommandWorktree.swift` L88-98](https://github.com/GangeWang/AI-Room-Native/blob/d36cd2a3d98d972591a9a6e324a64ce9f9949046/macos/Sources/AIROOMCore/CommandWorktree.swift#L88-L98) | R3 把說明安全邊界的註解縮成一行，`OwnerRepository` 也沒接手。原註解的內容有兩部分：一是成員在房間 clone 裡可以做什麼、AI Room 不信任什麼（明確指定 git-dir／work-tree、不跑 hook 與 fsmonitor、檢查 HEAD、以記錄的 hash 交回）；二是在擁有者 repo 只做三件事（必要時 `git init`、寫入 `info/exclude`、新增一個分支），絕不刪除或覆寫分支。 | 把原註解拆開：房間 clone 的部分放回 `CommandWorktree`，擁有者 repo 的部分放到 `OwnerRepository`。兩邊都保留「一個序列執行器，git 指令不會同時執行（避免 `index.lock` 競爭）」這句。 | 只改註解。舊註解的每一項承諾，都能在兩個型別之一找到。 |
| S2 | [`CommandWorktree.swift` L119-120](https://github.com/GangeWang/AI-Room-Native/blob/9bde52374ead2f8dfd04ec16b88f86a35a99e7c2/macos/Sources/AIROOMCore/CommandWorktree.swift#L119-L120)、[`OwnerRepository.swift` L8-11](https://github.com/GangeWang/AI-Room-Native/blob/9bde52374ead2f8dfd04ec16b88f86a35a99e7c2/macos/Sources/AIROOMCore/OwnerRepository.swift#L8-L11)、[`CommandGit.swift` L4-7](https://github.com/GangeWang/AI-Room-Native/blob/9bde52374ead2f8dfd04ec16b88f86a35a99e7c2/macos/Sources/AIROOMCore/CommandGit.swift#L4-L7) | `assumeIsolated` 正確的前提是兩個 actor 用同一個 `CommandGit`，也就是同一條佇列，但型別系統擋不住。日後若有人用另一個 `CommandGit` 建立 `OwnerRepository`，執行時會直接崩潰。另外，`CommandGit` 的註解寫「one executor per worktree」，實際上是每個 `CommandWorktree` 實例一條，也就是同一個 store 的所有房間共用。 | `OwnerRepository.init` 加註解，寫明只能由 `CommandWorktree` 以同一個 `CommandGit` 建立，以及原因。`assumeIsolated` 前的註解補上「若執行器不同會在執行時崩潰」。`CommandGit` 註解改成實際的範圍。若能在不改行為的前提下把 `init` 收成 `fileprivate`，或改由 `CommandWorktree` 內的工廠建立，更好；做不到就只改註解。 | 不改行為；現有的 R3 指令順序測試照樣通過。 |
| S3 | [`CommandQuotaWaits.swift` L33-46](https://github.com/GangeWang/AI-Room-Native/blob/9bde52374ead2f8dfd04ec16b88f86a35a99e7c2/macos/Sources/AIROOMNative/CommandQuotaWaits.swift#L33-L46)、測試 [`CommandRoomStoreTests.swift` L569](https://github.com/GangeWang/AI-Room-Native/blob/9bde52374ead2f8dfd04ec16b88f86a35a99e7c2/macos/Tests/AIROOMNativeTests/CommandRoomStoreTests.swift#L569) | 純查詢 `unavailable()` 在正式程式沒有呼叫者，只有新測試在用；派工檢查和成員清單工具（[`CommandRoomToolCalls.swift` L57-61](https://github.com/GangeWang/AI-Room-Native/blob/9bde52374ead2f8dfd04ec16b88f86a35a99e7c2/macos/Sources/AIROOMCore/CommandRoomToolCalls.swift#L57-L61)）都走 `refreshAvailability`。讀者會以為有地方在用它。 | 在 #107 只補 doc comment，寫明它是不寫入、不存檔的唯讀版本，目前供測試與日後的唯讀畫面使用。**不要**在 #107 把成員清單改成呼叫它：那會讓已恢復的等待晚一點才清掉，屬於行為改變。要不要改，另開討論。 | 只改註解。 |
| S4 | [`CommandTaskRuns.swift` L3、L14-25](https://github.com/GangeWang/AI-Room-Native/blob/9bde52374ead2f8dfd04ec16b88f86a35a99e7c2/macos/Sources/AIROOMCore/CommandTaskRuns.swift#L14-L25)、[`CommandRoomEngine.swift` L443-463](https://github.com/GangeWang/AI-Room-Native/blob/9bde52374ead2f8dfd04ec16b88f86a35a99e7c2/macos/Sources/AIROOMCore/CommandRoomEngine.swift#L443-L463) | `Context.room` 的 setter 會把整個房間送回引擎替換，所以 `CommandTaskRuns` 仍然能直接改房間的任何欄位。目前實際改到的有任務狀態、結果、時間、預算的扣款與退款。「房間由引擎擁有」（L3）因此只是名義上的。引擎 468 行，比交接目標 450 多 18 行。 | 拿掉整房替換的 setter，改成窄介面，只開放實際用到的幾種修改，例如 `appendTask`、`updateTask(id) { inout CommandTask }`、`spend()`／`refundCall()`，由引擎套用。`CommandTaskRuns` 只透過 `readRoom` 讀房間。`.roomChanged` 事件隨之移除。 | 純重構：既有斷言不改，全套測試結果與 #106 逐項相同。`CommandTaskRuns` 不再出現 `context.room... =` 這類寫入。引擎不得超過 468 行，能降到 450 以下更好，但不必為了湊行數再搬責任。 |

做完請在本節後面補上：每項的 commit hash、`swift test` 的數字（與 #106 的 658／13／0 比對），以及沒有驗證到的部分。S1～S3 只改註解，不需要實機錄影。S4 動到任務排程，請跑一次真實的指揮室端對端測試，再由 Claude 審查。

正式安裝版的實機驗收還沒做（指揮室交回一次，直播開播、停播各一次），等 #107 完成後，與 #106 一起在安裝版上驗收。#102～#107 要不要合併、何時合併，由擁有者決定。

### PR #107 完成紀錄（Codex）

以 #106 的 `587b561` 為基底。

| 項目 | Commit | 結果 |
| --- | --- | --- |
| S1 Git 安全邊界 | `24c91c6` | 補回房間 clone、擁有者 repo 與序列執行器的說明。 |
| S2 執行器前提 | `3357cca` | 寫明佇列以 `CommandWorktree` 實例為範圍，以及 `assumeIsolated` 需要共用同一條佇列。保留兩個 actor 分檔。 |
| S3 額度查詢 | `fda7cb3` | 註明 `unavailable()` 的唯讀用途。派工及成員清單沿用 `refreshAvailability`。 |
| S4 任務有限寫入 | `2a09fda` | 移除整房替換事件。排程器讀取當下房間，送出新增任務、依 ID 更新任務欄位、扣款或退款；由引擎套用。 |

### 全局驗證

- 逐檔確認 S1～S3 只改註解。最終 Swift 全套 **658 通過、13 預設跳過、0 失敗**，與 #106 的 671 項結果逐一相同。既有測試、舊存檔 fixture、Windows 和 `WorkbenchModel` 都無差異。
- 另啟用真實 Claude／Codex 的指揮室端對端測試，兩位都成功提交，擁有者 checkout 維持乾淨。其餘 12 項 opt-in 維持預設跳過。
- OBS 33.0.3 第一次切換場景集合逾時。從 OBS 日誌核對原設定並還原後，只延長隔離測試的場景切換等待再重跑。1080p 錄影、字幕、停止全部、設定還原及影片解碼均通過。
- 正式安裝版的指揮室交回、開播與停播留待實機驗收。

### SOLID 複查

排程器只讀房間並提出具名的任務與預算變更。引擎保有房間狀態與事件順序，`CommandRoom` 依任務 ID 套用狀態、結果、結束時間或未申請改動。存檔結構、公開介面、依賴注入與其他核准流程照舊。引擎維持 468 行，交接的 450 行為優化目標。

### PR #108 重複任務 ID 的取消回歸

修正 commit `1d92240`，以 #107 的 `01cd754` 為基底。

#107 的「停止全部」先從陣列選中待取消的任務，套用更新時又用 ID 找第一筆。同 ID 的已完成任務若排在前面，會被改成已取消，實際排隊的任務仍在等待。

具名任務更新現在帶上排程器從當前房間選定的位置，引擎只更新該筆指定欄位。排程與停止全部沿用 #106 的選擇方式，按 ID 提出的個別操作則先照原規則查找。任務跨 `await` 完成後會重新從當前房間定位，再套用收尾結果。既有任務 ID、存檔格式與公開介面照舊。

#### 全局驗證

- 用含一筆已完成與一筆排隊且 ID 相同的房間 JSON 重現。新增測試在 #107 失敗、修正版通過。完成任務的整筆紀錄保留，排隊任務取消並寫入結束時間。
- Swift 全套 **659 通過、13 預設跳過、0 失敗**。#107 原有 671 項逐一一致，新增 1 項通過。架構限制及舊存檔測試通過。
- 真實 Claude／Codex 指揮室端對端實跑通過。其餘 12 項 opt-in 維持預設跳過。
- OBS 33.0.3 本機錄影、字幕、停止全部、設定還原及影片解碼通過。
- 正式安裝版的指揮室交回、直播開播與停播仍待實機驗收。

#### SOLID 複查

排程器選定任務，引擎持有房間並套用有限的欄位更新。變更限於更新事件的任務定位，重複 ID 案例恢復 #106 的停止行為。CLI、Git 與存檔依賴沿用原方式，逐項複查未發現新增的 SOLID 問題。

### PR #108 審查與重複任務 ID 根本修正交接（Claude，給 Codex）

審查對象為 `1d92240`，以 #107 的 `01cd754` 為基底。

**結論：可以合併。**

- **全套測試**：重跑結果為 Native 89 項、Core 583 項，合計 659 通過、13 跳過、0 失敗，與本 PR 的紀錄一致。
- **新測試確實能重現回歸**：把原始碼換回 `01cd754` 後單獨跑 `testStopAllPreservesCompletedTasksWithDuplicateSavedIDs`，3 個斷言全部失敗：已完成的那筆被改成已取消、結束時間被覆蓋，排隊的那筆仍在排隊。換回 `1d92240` 後通過。
- **按位置更新是安全的**：任務陣列只會往後加，不會刪除或重排（全專案沒有刪除或插入 `tasks` 的程式），所以同一段同步程式裡選到的位置不會跑掉。跨 `await` 的收尾也會重新定位。
- **回歸的來源**：#107 S4 的 `updateTask(id)` 是 Claude 在 #106 交接裡建議的介面。回歸源自該建議，不是 Codex 的實作疏失。

#### 還沒修到的重複 ID 問題（#106 以前就有，非回歸）

以下由 Claude 讀程式碼推論，**沒有實測**。同一房間內兩筆任務 ID 相同時，下面幾處仍然用 ID 找第一筆，會改錯任務：

| 位置 | 情境 | 結果 |
| --- | --- | --- |
| [`CommandTaskRuns.swift` L219-220](https://github.com/GangeWang/AI-Room-Native/blob/d07ad4f7f198c66265f12c44d597067f2d3137a1/macos/Sources/AIROOMCore/CommandTaskRuns.swift#L219-L220) `settle` | 排程時，排在後面的那筆因額度用完或路徑不合法而直接結束 | 前面那筆已完成的任務被改成等待額度或失敗，結果與結束時間被覆蓋；排隊的那筆一直留在佇列。 |
| [`CommandTaskRuns.swift` L158-160](https://github.com/GangeWang/AI-Room-Native/blob/d07ad4f7f198c66265f12c44d597067f2d3137a1/macos/Sources/AIROOMCore/CommandTaskRuns.swift#L158-L160)、[L192](https://github.com/GangeWang/AI-Room-Native/blob/d07ad4f7f198c66265f12c44d597067f2d3137a1/macos/Sources/AIROOMCore/CommandTaskRuns.swift#L192) `runEnded` | 排在後面的那筆實際跑完 | 結果寫到前面那筆；真正跑完的那筆一直停在「執行中」。 |
| [`CommandTaskRuns.swift` L61-62](https://github.com/GangeWang/AI-Room-Native/blob/d07ad4f7f198c66265f12c44d597067f2d3137a1/macos/Sources/AIROOMCore/CommandTaskRuns.swift#L61-L62) `cancel` | 指揮官取消後面那筆 | 取消的是前面那筆。 |
| [`CommandTaskRuns.swift` L30](https://github.com/GangeWang/AI-Room-Native/blob/d07ad4f7f198c66265f12c44d597067f2d3137a1/macos/Sources/AIROOMCore/CommandTaskRuns.swift#L30)、[L97](https://github.com/GangeWang/AI-Room-Native/blob/d07ad4f7f198c66265f12c44d597067f2d3137a1/macos/Sources/AIROOMCore/CommandTaskRuns.swift#L97) `runs` | 執行紀錄以任務 ID 為鍵 | 兩筆同 ID 的任務無法同時有執行紀錄，「同成員一次一筆」的判斷也會互相干擾。 |

任務 ID 都在建立時以 `UUID()` 產生，正常使用不會重複，只有存檔損壞或被手動改過才會出現。因此不逐一修補這些查找，而是從源頭保證「同一房間內任務 ID 唯一」。

#### 修正交接：PR #109（修正 PR，疊在 #108 上）

這是修正，不是重構：會改變載入後的資料，下次存檔時寫入新的 ID。請獨立成一個修正 PR，不要與重構混在同一個 PR。

**做法**

1. 在 Core 新增一個純函式，例如 `CommandRoom.reassigningDuplicateTaskIDs()`，規則如下：
   - 每個 ID **第一次**出現的那筆保留原 ID；之後重複的各給一個新的 `UUID()`。
   - 任務的其他欄位一律不動，包括狀態、結果、提交、時間與順序。
   - `entries` 與 `approvals` 的 `taskID` 不改，繼續指向第一筆。重複的情況下本來就無法分辨原本指的是哪一筆，維持指向第一筆最保守，也不會刪任何紀錄。
   - 只處理同一房間內的重複，不同房間的任務 ID 相同不必處理。
2. 在 [`CommandRoomList.init(from:)` L16-27](https://github.com/GangeWang/AI-Room-Native/blob/d07ad4f7f198c66265f12c44d597067f2d3137a1/macos/Sources/AIROOMCore/CommandRoomList.swift#L16-L27) 每解碼一間房就套用一次。這是存檔載入房間的唯一入口，讀不懂的房間（`unreadable`）照舊原樣保留，不做處理。
3. 不在 `CommandRoom` 本身加自訂解碼器（欄位多，容易漏），也不要拿掉 #108 按位置更新的做法，兩者並存。
4. 不需要新的介面或畫面，也不需要通知擁有者。如果想留紀錄，最多在房間記錄寫一行系統訊息，但不寄通知。

**驗收**

- **純函式測試**：
  - 兩筆同 ID → 第一筆的 ID 與整筆內容不變，第二筆只有 ID 改變。
  - 三筆同 ID → 後兩筆各拿到不同的新 ID。
  - 沒有重複時，整個房間與輸入完全相等。
  - `entries`、`approvals` 的 `taskID` 不變。
- **載入與存檔測試**：
  - 以 `CommandRoomList` 解碼含重複 ID 的存檔，得到唯一 ID。
  - 存檔後再載入，ID 維持一致：第二次載入不會再換一次。
  - 讀不懂的房間原樣寫回。
- **端到端測試**：用含重複 ID 的存檔經 `CommandRoomList` 還原房間，讓後面那筆排隊任務實際派工並跑完。確認結果寫回它自己，前面那筆已完成的任務整筆不變，且沒有任務卡在「執行中」。
- **舊存檔 fixture**：`legacy-state-0.2.49.json`、`state-0.4.0.json` 照樣能載入，既有斷言不改。
- 全套 `swift test` 結果與 #108 的 659／13／0 比對，只多出新增的測試。

做完請在本節後面補上：commit hash、測試數字，以及沒有驗證到的部分。再由 Claude 審查。正式安裝版的實機驗收（指揮室交回一次、直播開播與停播各一次）仍待進行。#102～#109 要不要合併、何時合併，由擁有者決定。

#### Codex 完成紀錄

修復 commit 為 `1ad2bad`，基底為 #108 的 `5d323e6`。macOS 的 `CommandRoomList` 讀取每間可解碼的房間時，保留每個 ID 首次出現的任務，只替後續重複的任務換 ID。分配時避開房間所有原有任務 ID、記錄與核准卡引用，以及本次已分配的 ID。新 ID 在下次成功存檔後固定。

- **回歸對照**：兩個整合測試在 #108 失敗，一個確認存檔仍有重複 ID，另一個確認第二筆的結果覆蓋第一筆且第二筆留在「執行中」。修復後兩項都通過。
- **全套 macOS 測試**：663 通過、13 預設跳過、0 失敗。逐項比對 #108，原有 672 項結果一致，新增四項全部通過。測試涵蓋新 ID 撞號、完整任務欄位與引用保留、跨房間相同 ID、無法解碼房間的 JSON 回寫、存檔後重讀、以及使用測試 CLI 讓第二筆任務正確完成。`legacy-state-0.2.49.json` 和 `state-0.4.0.json` 的既有相容性測試通過。
- **真實 CLI**：另外開啟 Claude 與 Codex，跑完 `CommandRoomLiveTests.testASmallGoalEndToEnd`，耗時 43.472 秒。其餘 12 項選跑測試這次未執行，包括指揮官工具、工作區沙盒、模型清單、VTS 啟動、更新檢查和 ZCode。
- **OBS 實機錄影**：測試從 AI Room 程式碼控制正式 OBS 33.0.3，驗證字幕、開始錄影、「停止全部」與停止錄影，完成後確認原 Profile 和場景集合已恢復。`PR109-final-OBS.mkv` 為 1920×1080、H.264／AAC、5.25 秒，FFmpeg 完整解碼通過。
- **SOLID 複查**：存檔解碼負責資料修正，引擎維持派工與收尾責任。ID 供應以內部閉包注入，正式預設為 `UUID()`，測試能重現指定撞號。檔案大小、Core 無 UI 依賴和 WorkbenchModel 基線檢查均通過。
- **待正式安裝版實機驗收**：手動操作指揮室交回，以及直播開播與停播。新增的端到端測試涵蓋 Core 的存檔解碼與排程，正式版重啟仍會將待執行工作標為「已中斷」。

## PR #109 審查與正式安裝版實機驗收（Claude，2026-12-06）

### 審查

`1ad2bad` 可以合併，沒有新的建議。

- **全套測試**：Native 89 項、Core 587 項，合計 663 通過、13 跳過、0 失敗，與本 PR 的紀錄一致。
- **新測試確實能重現問題**：只把 `CommandRoomList.swift` 換回 #108 的版本，兩個新測試都失敗：
  - **派工收尾**：第二筆的結果寫進第一筆，跑完的那筆停在「執行中」、結果為空。#108 審查時以讀程式碼推論的症狀，這次實測證實。
  - **存檔來回**：重複的 ID 沒有被換掉。
- **比交接多做的一步**：新 ID 也避開記錄與核准卡已經引用的 ID，原本懸空的引用不會被新任務接走。
- **對交回沒有影響**：git 提交訊息雖然寫入 `AIROOM-Task` trailer，但交回只讀 `AIROOM-Room` 與 `AIROOM-Member`，所以 ID 換新不影響交回。

### 實機驗收（正式安裝版 0.4.0 build 399，`4f4b470`）

由 #109 的 head 打包安裝，舊版 build 375 已移到垃圾桶。開啟後既有的指揮室全部正常載入。

**指揮室**：在新建的本機 repo `~/AIROOM-acceptance-109` 開房間「Build 399 acceptance」，只有 Claude，預算 2，沒有遠端。

1. 指揮官派工，Claude 在 `notes.md` 末尾加一行並提交 `526cd96`；成員結果與指揮官回報一致。
2. 預算用完後房間暫停，同時出現預算卡與交回卡。
3. **#105**：在預算卡填 22，按「調高並繼續」。房間回到「進行中」（3／22），核准紀錄出現「預算用完了：已核准」，指揮官開了新對話並回報。
4. 交回表單內容正確：顯示「沒有 origin，只會交回本機 repo」、1 個 commit、提交者 Claude。
5. **#104**：按「交回」後立刻按 Esc。按完的截圖裡表單仍在交回中（轉圈並顯示「中止」），交回沒有被打斷，隨後完成。
6. 從 App 外部確認：
   - 分支 `command-room/20261206-build-399-acceptance` 指向 `526cd96`，帶有 Room、Task、Member 三個 trailer。
   - 擁有者的 `main` 仍是 `b9836d9`，工作區乾淨。
   - `.git/info/exclude` 含 `/.airoom-wip/`。
   - 房間的 WIP 資料已移走，只剩空的 `.airoom-wip` 資料夾。

**直播**：主持 Claude、GPT，最多 4 輪。VTube Studio 與 OBS 都沒有開。

1. 按「開始直播」後顯示「直播中」，側欄出現 LIVE。Claude 說了第一句，內容提到 VTube Studio 沒連上，與實際情況相符。
2. 約 40 秒後按「停止直播」：回到 OFF AIR，記錄寫「直播結束：已完成 0 輪」，LIVE 標記消失。停播後 AI Room 沒有殘留任何子程序。

### 沒驗到的

- 遠端 GitHub 交回（這次 repo 沒有 origin）。
- 帶 VTube Studio 與 OBS 的直播。
- 淺色模式。

另有一點觀察：這次直播約 40 秒內只有 Claude 說了一句，GPT 還沒輪到就停播了，所以是「0 輪」。之後改用背景操作重測一次，讓直播跑約 2 分鐘：
- Claude 在 11:39 說了一句，GPT 在 11:41 接上，狀態變成「第 1 輪」。輪替正常，先前的「0 輪」只是停得太早。
- 兩句之間約 2 分鐘，「間隔」雖然設 5 秒，實際上還包含朗讀與 Codex 產生回覆的時間。
- 直播期間 AI Room 底下有 `claude`、`codex`、2 個 `airoom-body` 和 `codex-code-mode`。停播後全部結束，沒有殘留。

新增房間表單裡，目標文字跑進預算欄，以及 GPT、Deepseek 被預設勾選，都是驗收時擁有者同時在操作滑鼠造成的，不是 App 的問題。

#102～#109 要不要合併、何時合併，由擁有者決定。

### 補驗：除 GLM 以外的剩餘項目（Claude，2026-12-07，build 399）

擁有者要求把除了需要 GLM 的項目以外全部驗完，再合併。

**選跑實機測試**：在 `4f4b470` 上啟用，9 項全部通過，沒有跳過。

| 測試 | 結果 |
| --- | --- |
| `CommandCommanderLiveTests`：Claude、Codex 指揮官各自呼叫所有工具 | 通過（16.3 秒、36.4 秒） |
| `CommandRoomLiveTests.testASmallGoalEndToEnd` | 通過（37.5 秒） |
| `CommandWorktreeSandboxLiveTests`：Claude、Codex 在 WIP 區改不到擁有者 repo | 通過（46.2 秒、30.1 秒） |
| `LiveCLITests`：Claude、Codex 模型清單 | 通過 |
| `UpdateCheckTests.testTheLiveReleaseRecordParses` | 通過 |
| `NativeVTSLiveTests.testLiveLauncherBringsUpBothPortsInOrder` | 通過（22.6 秒，8001、8002 依序開啟） |

需要 GLM 的 4 項 `ZCodeTests` 依擁有者指示沒有跑。

**遠端 GitHub 交回**：clone 私人測試 repo 到 `~/AIROOM-acceptance-109-remote`，開房間「Build 399 remote」，只有 Claude，預算 5。

- 交回表單顯示遠端網址，預設勾選「推送到 origin」和「開 PR（用 gh）」，PR 說明帶入目標與 commit。
- 交回後開出 [airoom-command-room-test#4](https://github.com/GangeWang/airoom-command-room-test/pull/4)，head 是 `2ecf9142`。
- 擁有者的 `main` 仍是 `86fb085`，工作區乾淨，新分支追蹤 origin，WIP 資料已移走。

**淺色模式**：App 有自己的外觀設定（設定與連接 → 工作台 → 外觀模式），擁有者原本設為暗色，所以只切換系統外觀不會改變 App。

- 改成「亮色」後，看過首頁、指揮室（交回橫幅、任務卡、核准紀錄）與設定頁，文字和標籤都清楚可讀，沒有看到刺眼或對比不足的地方。
- 驗完已切回暗色（`airoom.ui.appearance` = `dark`）。驗收途中系統外觀切成淺色一次，也已切回深色。

**核准紀錄的已拒絕與已失效**（淺色模式下確認）：在 `~/AIROOM-acceptance-109` 開房間「Build 399 approvals」。

- **已拒絕**：Claude 刪除 `scratch.txt` 時跳出核准卡「刪除並提交 scratch.txt」，擁有者按拒絕，核准紀錄顯示紅色的「已拒絕」。擁有者 repo 的 `scratch.txt` 仍在，`main` 沒動。
- **已失效**：預算卡還沒處理時就「結束這間指揮室」，核准紀錄顯示灰色的「已失效」。結束前的確認對話框寫明分支和 WIP 區留在原處。

**帶 VTube Studio 與 OBS 的直播**：兩個 VTube Studio 實例（8001、8002）加上 OBS 33.0.3，主持人是 Claude 和 GPT。

1. OBS 按「連線」後顯示「已連上 OBS 33.0.3」。
2. GPT 的 8002 直接連上模型。Claude 的 8001 先回「錯誤 154：目前不能換模型」；重新連線後，VTube Studio 跳出 AIROOM Native (claude) 的外掛授權視窗，由擁有者按 Allow，之後連上模型，讀到 15 個熱鍵。
3. 開播後 OBS 自動開始錄影，「AI Room 直播」場景有兩位主持的模型、標題與右側聊天室。
4. 約 2 分鐘內進行到「第 2 輪」（Claude → GPT → Claude），OBS 聊天室同步更新，Claude 的模型姿勢有變化。
5. 停播後 OBS 停止錄影，存檔為 `~/Movies/2026-12-07 09-11-38.mov`。檔案長 128.6 秒，1920×1080 H.264 加 AAC，ffmpeg 完整解碼無誤。
6. AI Room 底下沒有殘留子程序。停播當下 App 短暫顯示「我已在 OBS 確認」按鈕，數秒內自行消失。

**觀察（不算問題）**

- 新增指揮室時，所有可用成員都是預設勾選，三次建房結果相同，應是設計如此。
- 用自動點擊點「目標」多行輸入框時，焦點有時沒有移過去，要按 Tab 才能進入。擁有者當時可能也在操作滑鼠，所以沒有判定為 App 問題。
- 驗收時開啟的 OBS 與兩個 VTube Studio 實例仍在執行，沒有關閉。

**仍未驗收**

- 需要 GLM 的 ZCode 項目。
- 第 1、2 項的中止時機與啟動失敗等難以在實機觸發的路徑，由自動測試涵蓋。

## 合併後兩項 P2 修正（Codex，2026-12-07）

基底為 GitHub `main` 的 `e54a75d`。複審以替身指揮官和隔離存檔重現兩項問題，兩項各自提交。

- `5e7218e` 修正執行中切換成員執行器時的額度歸屬。指揮官回合與退出事件攜帶當初開啟會話的執行器。背景任務派工時固定 CLI、模型與 effort，啟動、工具選擇、任務收尾及額度回報沿用同一執行器。額度等待與恢復時間使用實際執行的帳號。
- `72338d8` 修正「中止」後仍會完成指揮室升級。交回和升級使用同一份逐房間的取消登記。升級等指揮官與任務收尾後檢查取消，核對 WIP 連結後再次檢查，才將專案與房間紀錄一起存檔。取消後可以重新升級。

### 驗證

- 額度修正先跑 14 項相關測試，全部通過，並完成第一輪實機 OBS 錄影和還原設定。
- 全套 macOS Swift 測試為 668 通過、13 預設跳過、0 失敗。與 `e54a75d` 逐項比對，原有 676 項結果一致，新增五項全過。新增測試涵蓋指揮官與背景任務在切換執行器時的額度歸屬、CLI runner 使用派工時的選擇、兩種中止入口及取消後重試。既有交回、舊存檔相容性與五項架構檢查通過。
- 真實 Claude／Codex 另跑 `CommandRoomLiveTests.testASmallGoalEndToEnd`，37.708 秒通過。本輪其餘 12 項選跑未執行。
- 正式 OBS 33.0.3 驗證字幕、開始錄影、「全部中止」及停止錄影，原 Profile 和場景集合已恢復。最終檔案 `command-room-P2-final-OBS.mkv` 為 1920×1080、H.264／AAC、5.117 秒，FFmpeg 完整解碼通過。
- SOLID 複查確認會話與任務提供自己的執行器，額度服務負責紀錄與查詢，Store 管理交回與升級的取消及寫入。以替身驗證取消和失敗，存檔欄位與格式沿用既有規格。
- 正式安裝版 UI 這輪尚未重做兩項新修正的操作。升級中止時序由測試控制，未使用真實指揮室資料。

## 正式安裝版實機驗收：合併後兩項 P2 修正（Claude，2026-12-08）

安裝版 build 414（`cddf58c`，即合併 #110 後的 `main`）。測試 repo 為 `~/AIROOM-acceptance-110`，指揮官 Claude（Claude Code），成員 GPT（Codex）與 Deepseek。程序狀態以 `ps` 對照 App（pid 7043）的子程序。

| 項目 | 結果 | 過程與證據 |
| --- | --- | --- |
| 1．任務執行中切換執行器 | 通過 | 派給 GPT 的任務先 `sleep 75`。Codex 工作者（pid 21398）啟動 21 秒後，在人物卡把 GPT 換成 Claude Code。之後每 5 秒記錄子程序：沒有出現新的 GPT 工作者，原本的 Codex 跑完後自行結束。任務正常收尾，提交 `9d87d19`（`notes/a.txt`）。下一個派給 GPT 的任務改由 Claude Code 啟動，表示新選擇只影響之後的派工。實際額度用完時的歸屬沒有在實機觸發，由自動測試涵蓋。 |
| 2．升級收尾期間按「中止」 | 通過 | GPT 用提交工具提交 1.2 GB 的隨機檔，App 自己的 `git` 約跑 21 秒。偵測到這個 `git` 後按「升級成專案」：房間轉為「已暫停」，「中止」仍顯示，也還沒建立專案。接著按「中止」。`git` 結束後出現「升級已中止。」，房間維持暫停，側欄沒有新專案。這個檔案沒有提交，以未追蹤檔留在 WIP 區。 |
| 3．升級收尾期間按「全部中止」 | 通過 | 同一間房再做一次慢提交，升級後改按 ⌘⇧.（「工作」選單的「全部中止」）。結果與第 2 項相同：升級已中止，房間暫停，沒有新專案。 |
| 4．取消後重新升級 | 通過 | 房間沒有工作時再按一次升級，成功建立專案「Build 414 slow commit」，資料夾為該房間的 WIP 區，成員為 Claude、GPT、Deepseek。 |

**時序說明**

- 一般情況下收尾很快：停止 Codex 工作者到完成升級不到一秒，人手來不及在這段時間按「中止」。第一次嘗試時升級照常完成，這是預期行為。
- 剛按「繼續」時，房間的啟動期也不到一秒。
- 對工作者送 `SIGSTOP` 無法拉長收尾：程序收到 SIGTERM 後仍立即結束。
- App 提交時設定 `core.hooksPath=/dev/null`，不執行 pre-commit hook。
- 因此第 2、3 項使用大檔，讓已開始的提交持續約 20 秒。這是真實可能發生的慢提交，App 本身沒有修改。

**順帶發現（不屬於 #110）**

- **換執行器時保留原模型（已重現）。** 把 GPT 從 Codex 換成 Claude Code 後，成員的預設模型仍是 Codex 的 `gpt-6.2-sol`。下一個指揮室任務因此失敗，錯誤為「There's an issue with the selected model」。`TeamRoster.setExecutor` 只清掉會話，沒有處理模型。成員工位是否也有同樣問題，尚未測試。
  - 已修正（同日，直接提交到 `main`）：換程式時，成員的預設模型與思考程度，以及該成員所有工位話題的選擇，都改回「跟隨 CLI 設定」，人物卡說明也補上這點。新增 `testSwitchingProgramDropsModelsMeantForTheOldProgram`，修正前有 4 個斷言失敗。完整測試 669 通過、13 跳過、0 失敗。實機上把 GPT 換成 Claude Code 後，工位回覆與指揮室派工的 Claude Code 都沒有帶 `--model`，回覆正常，指揮室也完成提交。已經存成錯誤模型的舊存檔不會自動修正。
- **停止後重新派工，提交被拒（未確認是否為缺陷）。** 第一次中止後重派同一個提交任務。GPT 看到檔案已存在，就沒有先 `claim_files`，提交工具回覆要先申請檔案。指揮官在指示中明確要求先申請後，提交可以正常進行。這比較像工作者漏了步驟。

**留下的測試資料**

- App 裡多了三個由測試房間升級成的專案：Build 414 executor switch、Build 414 upgrade stop、Build 414 slow commit。
- `~/AIROOM-acceptance-110` 含 1.2 GB 隨機檔，約佔 1.2 GB。
