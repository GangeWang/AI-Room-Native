# #543 Linux 中斷與重開驗收

［Codex 作者實測，2027-01-02，台灣時間］

**#533 合併前就會留下存檔和備份暫存物。** 兩個原版每次中斷後都保留暫存物，重開兩次仍然存在。凍結修正版把能核實的暫存物與 30 份收據都在第一次重開時清掉。收據未完成或暫時不在原位時，程式保留無法核實的資料。

| 版本 | 強制中斷 | 正常對照 | 重開後的 .write- 目錄 | 重開後的 .backup- 檔案 |
|---|---:|---:|---:|---:|
| 62ccc07c 主線 | 24 | 5 | 18 | 12 |
| dd16a5ac，#533 合併前 | 24 | 5 | 18 | 12 |
| fixed 凍結版 | 24 | 5 | 0 | 0 |

三版共 87 個標準案例。凍結版另有 10 個併行案例和 8 個反向案例。合計 105 案、610 次 Swift 子程序，90 次寫入者按指定時機以 SIGKILL 結束，其餘 520 次正常退出。另有 16 次 Python 反向檢查器，退出值分開記錄。

- [三版來源與建置指紋](versions.tsv) 和 [凍結版的 Linux 差異檔案](overlay.tsv)
- [標準案例與重開結果](cases.tsv)、[每個程序的退出值](process.tsv)、[中斷時的 90 個暫存項目](stages.tsv)、[351 筆檔案內容與 SHA-256](sha256.tsv)
- [併行讀取及中止時機](concurrent.tsv) 和 [53 筆併行檔案 SHA-256](concurrent-files.tsv)
- [反向變因、檢查器首次失敗與還原後結果](reverse.tsv)

## 環境與測法

Nyarch Linux 7.3.9-arch1-1、x86_64、ext4、Swift 6.4.3、Python 3.14.10、Git 2.56.1。三個版本各自使用新的私有目錄。驗證主機與實體目錄後才傳入資料，所有測試 HOME、TMPDIR、快取、套件副本及儲存目錄互相隔離。Swift 使用兩個工作執行緒，swift-crypto 5.4.0 與 swift-asn1 1.8.1 都從本機鎖定版本離線提供。測試沒有讀寫正式帳號、存檔、附件或備份，也沒有開啟廠商 CLI 或網路服務。

兩個基準都從同一次 Mac 基準使用的 git archive 內容選出 Linux 適用的原始碼、測試、套件和清單。fixed 從 62ccc07c 加上當輪凍結的 38 個檔案，封存 SHA-256 為 782ee42429af827325a192cac6d5d5f9744b7ca60152760ddbe08a00ea181aef。逐檔核對 38 個雜湊後，傳入其中 32 個 Linux 使用的檔案。其餘是 5 個 Mac 檔案與 1 個非本次建置所需的腳本。三版核對 717、675 及 722 份輸入，建置前後與測試後均相同。兩基準的 SealedFiles.swift 和 StateBackups.swift 分別逐位元相同。

[外部探針](probe/StoreInterruption543.swift) 連結原 SwiftPM 偵錯物件檔，產品來源、測試和 Package.swift 未插點。以現有 LocalStateStore 注入介面選擇停止時機。每案都用獨立的 32 位元組合成金鑰，經產品 AuthenticatedCipher 進行 AES-GCM。寫入程序寫出觸發位置後自行執行 Glibc.raise(SIGKILL)，由父程序直接檢查回傳值 -9，沒有指定其他程序的 PID。這是程序中斷實測，沒有操作桌面介面或模擬實體斷電。

每案先建立正式備份 v0、主檔 v1、合成附件 v1。標準案例額外放入兩個名稱相似、內容為有效舊版密文的項目和兩個同樣式符號連結，連結目標在該測試目錄內。第一次預讀後確認它們都沒改變。中斷後另啟未建立 LocalStateStore 的檢驗程序，以原 SealedFiles 解密並核對主檔、附件、正式備份與暫存內容。隨後分別啟動兩個新程序，建立 LocalStateStore、讀主檔、列出及預覽正式備份並開啟附件。兩次內容、清單及檔案指紋都必須相符。

## 標準檢驗

每版的 8 個中斷點各重播 3 次。save、backup、restore、draft、attachment 另各跑一次正常寫入。正常寫入均回 0，沒有新增暫存物。每版 21 次中斷維持主檔 v1，另外 3 次已經發布 v2。三版既有 v0 備份、未換檔的正式附件、4 個模擬使用者項目及連結目標都完整保留。

| 中斷點 | 中止前已發生的動作 | 中斷當下新增的暫存項目 |
|---|---|---|
| save | 主檔 v2 寫好，還沒替換 v1 | .write- 內的 v2 |
| save-published | 主檔 v2 已發布，回呼尚未返回 | 空 .write- |
| backup | 目前主檔複製完成，剛通過解密 | .backup- v1 |
| restore-backup | 還原前保險備份正在驗證 | .backup- v1 |
| restore-write | 保險備份 v1 已發布，正要用 v0 取代主檔 | .write- 內的 v0 |
| draft-write | 已有 v1 暫存副本，正要寫入草稿 v2 | .backup- v1、.write- 內的 v2 |
| draft-published | 草稿 v2 已替換暫存副本，正式備份尚未發布 | .backup- v2 和空 .write- |
| attachment | 附件 v2 寫好，尚未替換附件 v1 | attachments 中的 .write- 內有附件 v2 |

主檔及附件採用發布回呼，在真正的 FilePublication.publish 前後分別中止。備份案例在測試解密器開啟正確密文後，確認該密文同時符合主檔與唯一的新暫存備份，再於回呼返回前中止。兩個草稿中斷點同時有兩項，故每版 24 次中止共新增 30 項。雜湊表中的短橫線表示檔案不存在。各案金鑰與 nonce 獨立，請比較同一列的不同時間。

## 併行與反向檢驗

凍結版另做 10 次併行中斷。包括主檔、一般備份、附件、草稿發布前後、第一次套用備份屬性前後、覆寫草稿屬性前後、以及收據剛建立但還沒寫入。屬性測點在同一把 MaterialTransaction 鎖內使用原 StateBackups.make 和 applyMetadata 回呼。另一個程序在 load 前發出就緒標記，實測 350 至 351 毫秒內讀寫兩程序仍在，目錄不變。之後只有寫入者自行中止，讀者和下一次重開都回 0。這個觀測區間不能當作完整的等待時間。9 案清除全部新增項目，空收據一案安全保留收據、目錄和檔案共 3 項，原內容都在。

8 個反向案例使用固定的同一支修正版執行檔，**改動的是合成收據是否位於原處**。每點另建新案例，中止後只把這次新增的 1 份收據移到測試目錄內的 held 子目錄。兩個草稿點各移 2 份。重開兩次仍應能讀取所有正式資料。接著刻意執行要求「所有暫存物都已清理」的獨立檢查器。8 次都因預期保留的項目仍在而回 3。這個退出值來自檢查器，產品讀取程序都回 0。

| 測試 | 暫移收據後未通過清除檢查的原因 | 收據還原後 |
|---|---|---|
| save | 目錄和 v2 主檔仍在 | 兩次重開及檢查均 0 |
| save-published | 空目錄仍在 | 兩次重開及檢查均 0 |
| backup | v1 暫存備份仍在 | 兩次重開及檢查均 0 |
| restore-backup | v1 保險備份的暫存檔仍在 | 兩次重開及檢查均 0 |
| restore-write | 目錄和 v0 還原檔仍在 | 兩次重開及檢查均 0 |
| draft-write | v1 暫存備份、目錄及 v2 草稿三項仍在 | 兩次重開及檢查均 0 |
| draft-published | v2 暫存備份和空目錄仍在 | 兩次重開及檢查均 0 |
| attachment | 目錄和 v2 附件仍在 | 兩次重開及檢查均 0 |

[反向腳本](negative/reverse543.py) 在 finally 區塊把原收據原地移回，核對檔案識別、權限、時間與內容雜湊，確保還原到中斷時的目錄清單。所有案例第一次重開都清掉目標，下一次重開沒有再改動。過程沒有替換或移除產品邏輯。

## 重跑

從放有本說明的 Linux 目錄執行。repo 指向已有兩個提交的本機儲存庫，candidate 指向本次凍結來源樹，或私有的 sources.tar.gz。crypto 和 asn 指向本機已快取且含對應標籤的 Git 儲存庫。每次執行會建立一個全新的私人目錄。若只想核對來源，執行 prepare543.py 時省略 --output 和 --bundles。

~~~bash
set -euo pipefail
umask 077
repo="$(git rev-parse --show-toplevel)"
candidate="$repo"
crypto="$(find "$HOME/.cache/org.swift.swiftpm/repositories" -maxdepth 1 -type d -name 'swift-crypto-????????' -print -quit)"
asn="$(find "$HOME/.cache/org.swift.swiftpm/repositories" -maxdepth 1 -type d -name 'swift-asn1-????????' -print -quit)"
test -d "$crypto" && test -d "$asn"
docs="$PWD"
lab="$(mktemp -d /var/tmp/q543.XXXXXXXX)"
git -C "$crypto" bundle create "$lab/swift-crypto.bundle" refs/tags/5.4.0
git -C "$asn" bundle create "$lab/swift-asn1.bundle" refs/tags/1.8.1
for base in 62ccc07c dd16a5ac; do
    mkdir "$lab/export-$base"
    git -C "$repo" archive "$base" -- Package.swift Package.resolved core cli | tar -xf - -C "$lab/export-$base"
done
for tag in 62ccc07c dd16a5ac fixed; do
    base="$tag"
    mode=baseline
    args=()
    if [ "$tag" = fixed ]; then
        base=62ccc07c
        mode=clean
        args=(--fixed "$candidate")
    fi
    work="$lab/run-$tag"
    python3 -B "$docs/prepare543.py" "$tag" "$lab/export-$base" "${args[@]}" --output "$work" --bundles "$lab"
    (
        cd "$work"
        export HOME="$work/home" TMPDIR="$work/tmp" XDG_CACHE_HOME="$work/cache" XDG_CONFIG_HOME="$work/config"
        export GIT_ALLOW_PROTOCOL=file GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 PYTHONDONTWRITEBYTECODE=1
        unset AIROOM_LIVE_CLI AIROOM_LIVE_VTS
        python3 probe/build543.py "$tag"
        python3 probe/link543.py "$tag"
        python3 probe/run543.py "$tag" --run trials --mode "$mode" --repeats 3
        if [ "$tag" = fixed ]; then
            python3 probe/extra543.py fixed extra
            python3 negative/reverse543.py
        fi
    )
done
printf 'Evidence in %s\n' "$lab"
~~~

每版的 trials 內有 cases.tsv 和 sha256.tsv。修正版另有 extra 與 negativeCases。各組資料包含合成金鑰，請只分享已去識別的清單。[預備腳本](prepare543.py) 可在送入 Linux 前核對三版彙總來源雜湊。實測採分開傳送與離線核對，所附建置、連結、標準、併行、反向腳本與正式測試使用的檔案逐位元相同。整段重跑指令只是將這些步驟集中，沒有另外從頭執行第二輪完整編譯。

## 邊界與自審

- 主線首次準備離線套件時，實驗腳本太早設定 Git 組態數量，還沒提供對應鍵值，Git 在編譯開始前即退出。修正測試腳本的設定順序後三版都建置、連結及執行成功。Swift 6.4.3 提醒 native 建置模式已被標為棄用，未來版本需要確認是否仍提供物件清單。
- 外部測試程式只處理合成資料、檢查點與狀態讀回。Python 分別管理建置、連結、案例與驗收。測試沿用原有的注入介面，未擴增公開介面或產品相依。新增 Swift 探針 229 行。比對兩個基準、正常對照、兩次重開、同名未知資料和併行讀取，沒有觀察到已發布內容受損。
- 這份紀錄只包含本人在 Nyarch 上的外部重播。Mac 及 Windows 實測、CI、產品完整測試套件由其他紀錄分列。未涵蓋磁碟故障、非 ext4 檔案系統、電源突然中斷、所有可能的排程或真實使用者資料。
