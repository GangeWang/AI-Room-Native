# 帳號探測補測

以下是獨立、預期在有問題的版本失敗的診斷案例。只在乾淨副本加入測試檔，未更動指定候選。測試不讀登入檔，不啟動供應商程式，不送出提示。[逐次觀察值](probes.tsv) 的 suite_exit 代表整組退出碼，有一個斷言失敗就會是 1。這些結果沒有併入正式套件通過數。

## [#407](https://github.com/GangeWang/AI-Room-Native/issues/407)　指定家目錄和 CLI 探測使用的 HOME 不一致

**判定 P2，工作站公開入口的相依注入有缺口。** 當外部宿主指定另一個 home，預期帳號檢查也以這個目錄為準。若執行環境原本有不同的 HOME，即使只傳 home 而未傳 environment，替身程式看到的仍是環境值。可能顯示另一組帳號的狀態。這次沒有證據顯示預設 Mac 設定實際發生錯認，或任何真實登入資料被存取。

[WorkstationServices](https://github.com/GangeWang/AI-Room-Native/blob/9620a0719304d0722d1ed82951821c65a5cad66e/macos/Sources/AIROOMCore/WorkstationServices.swift#L67-L90) 把 home 與 environment 交給 [OfficialCLIProbe](https://github.com/GangeWang/AI-Room-Native/blob/9620a0719304d0722d1ed82951821c65a5cad66e/macos/Sources/AIROOMCore/DesktopApps.swift#L53-L95)。本機檔案檢查採用 home，啟動 CLI 時走 [CLIEnvironment](../../../macos/Sources/AIROOMCore/CLIEnvironment.swift#L11)，優先使用來源環境的 HOME。[工作站文件](../WorkstationHost.md) 則把登入目錄與執行檔搜尋環境分開。這也是為何原本以空環境測試的案例會過。

| 版本與入口 | 空環境 | 同一 HOME | 不同 HOME | 只傳 home，沿用環境 |
|---|---|---|---|---|
| Mac 06b37de，直接 probe | 已登入 | 已登入 | 未登入 | 本組未選取 |
| Mac 2569c36（#398），工作站服務 | 已登入 | 已登入 | 未登入 | 未登入 |
| Mac 9620a07，工作站服務 | 已登入 | 已登入 | 未登入 | 未登入 |
| Linux 9620a07，工作站服務，兩次 | 已登入 | 已登入 | 未登入 | 未登入 |

判斷依據是本機替身只在 HOME 以 injected 結尾時回傳成功。底層的優先順序在 [06b37de](https://github.com/GangeWang/AI-Room-Native/blob/06b37de4ff12bc829190e61c0458a0e7c4fa8fd2/macos/Sources/AIROOMCore/PrivacyGuard.swift#L195) 已存在。[#398](https://github.com/GangeWang/AI-Room-Native/pull/398) 新增公開工作站時將這條路徑帶給外部使用者。#402 移動程式碼後仍相同。

控制對照 check-home 只改隔離副本中傳給 cliEnvironment 的環境，合併 `["HOME": home]` 並讓明確傳入值優先。Mac 直接檢查和工作站兩個測試都通過。還原後再次失敗。正式處理時要區分沒有指定 home 和有指定值的呼叫，避免改變其他 CLI 的環境契約。

## [#408](https://github.com/GangeWang/AI-Room-Native/issues/408)　Mac 和 Linux 的大型模型清單會使狀態探測逾時

**判定 P3，A 段已存在。** 用可正常解析的合成模型列測傳輸，不代表真實服務的清單已有這個大小。相同輸出直接交給解析器全部被判定為已登入。

原始替身使用 `/bin/cat`。下表與 probes.tsv 保留第一次驗收的結果。

| 組別 | 限時 | 46 bytes | 276,000 bytes | 再次 46 bytes |
|---|---|---|---|---|
| Mac 06b37de | 2、8 秒 | 已登入 | 逾時 | 已登入 |
| Mac 2569c36 | 2 秒 | 已登入 | 逾時 | 已登入 |
| Mac 9620a07 | 2、8 秒 | 已登入 | 逾時 | 已登入 |
| Linux 9620a07 | 2 秒，兩次 | 已登入 | 已登入 | 已登入 |
| Mac 隔離副本 check-output | 2 秒 | 已登入 | 已登入 | 已登入 |

### 改用一般寫入後的結果

[Claude 在 #409 的對照](https://github.com/GangeWang/AI-Room-Native/pull/409#issuecomment-7885456628) 顯示，Linux 的 `cat` 即使傳送 276,000 bytes 也可能完成。改用 `/bin/dd if="$0.txt" bs=1024` 後，兩台主機都能重現。兩種工具在 Linux 上差異的底層原因未查證。

Codex 另以 #409 合併點 `4977ab8` 的原始產品程式、2 秒期限與合成 CLI 測試。每行 `model`、Tab、`Synthetic`、LF 共 16 bytes，重複 4,096 行。兩個邊界變體分別多一個 LF 或原本的 46 bytes 模型列。三組資料直接解析都能辨識模型。

| 使用 dd 的未修版本 | 65,536 bytes | 65,537 bytes | 65,582 bytes | 276,000 bytes |
|---|---|---|---|---|
| macOS 27.3 arm64 | 已登入 | 逾時 | 逾時 | 逾時 |
| Linux x86_64 | 已登入 | 逾時 | 逾時 | 逾時 |

64 KiB 是這兩台主機在上述條件下的觀察值，其他環境的管線容量可能不同。修正後的[正式測試](../../../macos/Tests/AIROOMCoreTests/AccountProbeTests.swift) 要求所有大小都能完成，無須假設平台的管線容量。重跑方法及刻意改回舊順序的結果見[修復驗收](../AccountProbes407/README.md)。

[舊版等待順序](https://github.com/GangeWang/AI-Room-Native/blob/06b37de4ff12bc829190e61c0458a0e7c4fa8fd2/macos/Sources/AIROOMCore/DesktopApps.swift#L75-L90) 與[原候選 9620a07](https://github.com/GangeWang/AI-Room-Native/blob/9620a0719304d0722d1ed82951821c65a5cad66e/macos/Sources/AIROOMCore/DesktopApps.swift#L73-L85) 都是等待子程序退出後才讀 stdout。控制組僅將讀取移到等待之前，三組皆過。還原後大清單再次逾時。現象符合寫出端等待管線可寫、父程序仍在等結束的情況。沒有量測作業系統管線容量。

控制組只有會自行結束的合成程式可用。正式修復建議同時排空輸出並監視整體截止時間，限制保留量、終止後清理，再驗證無輸出和遲遲不結束的程式。單純交換阻塞讀取和等待的順序會失去逾時保護。

## 重跑

在含有本報告的倉庫根目錄執行。Mac 用 `06b37de`、`2569c36`、`9620a07`。每輪建立新的目錄。這些探測會按上表出現斷言失敗，詳見 [ProbeChecks.swift](ProbeChecks.swift) 與 [HostProbeChecks.swift](HostProbeChecks.swift)。

```bash
version=9620a07
work="$(mktemp -d)"
git archive "$version" macos AGENTS.md | tar xf - -C "$work"
checks=docs/verification/BReview306
dest="$work/macos/Tests/AIROOMCoreTests/Review306ProbeTests.swift"
cp "$checks/ProbeChecks.swift" "$dest"
if [ "$version" != 06b37de ]; then
  cat "$checks/HostProbeChecks.swift" >> "$dest"
fi
swift test --package-path "$work/macos" -j 4 --filter Review306ProbeTests
```

- probeA、probe398、probeB 依序為上述三版的 Mac 測試。probeA-default 與 probeB-default 將暫存副本內的 `timeout: 2` 改為 `timeout: 8`，其餘不動。
- Linux 只在目前候選額外放入探測。將 testWorkstationServicesHome 的簽名改為 `async throws` 以供測試發現使用，從共用套件路徑跑 `swift test -j 5 --filter Review306ProbeTests`，再用 `swift test --skip-build --filter Review306ProbeTests` 重跑。
- check-restored 在 Mac 回復 DesktopApps.swift 原始位元組，再以 2 秒重跑全部三個探測。結果回到 probeB。Windows 的原生 CLI 查找未支援，沒有把這兩項探測算在 Windows 內。
