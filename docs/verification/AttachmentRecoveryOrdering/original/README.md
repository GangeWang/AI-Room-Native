# #543 存檔與備份中斷基準

［作者驗證 Codex 2027-01-02 +08:00］

**Mac 實測顯示，#533 合併前就會留下這兩種暫存物。** 對照指定的 main `62ccc07c` 和 #533 合併提交 `cacc8999` 的第一父提交 `dd16a5ac`，兩版在相同的 8 個中斷點都會殘留。各自重開兩次後，數量與內容相同。這是修正前的基準，沒有驗證新的回收邏輯。

| 版本 | 強制中止 | 正常對照 | 殘留 .write- 目錄 | 殘留 .backup- 檔案 |
|---|---:|---:|---:|---:|
| `62ccc07c` | 24 | 5 | 18 | 12 |
| `dd16a5ac` | 24 | 5 | 18 | 12 |

[58 筆程序與重開結果](cases.tsv) ｜ [60 個殘留項目的型別、內容及權限](stages.tsv) ｜ [234 筆檔案內容與 SHA-256](sha256.tsv) ｜ [匯出檔案校驗](versions.tsv) ｜ [關鍵來源檔案指紋](inputs.tsv)

每次用新測試目錄，兩個版本各有 8 個中斷點，每點重跑 3 次。每版另有一般存檔、備份、還原、含草稿的備份與附件寫入各 1 次正常對照。兩個草稿中斷點會同時留下兩項，所以殘留件數高於中止次數。預先放好的模擬使用者檔案和連結不列入殘留數。

## 實測方法

- macOS 27.3 26C62、Apple Silicon、APFS、Apple Swift 6.4。透過 git archive 匯出原始檔，兩版分開建置。測試結束後重新匯出相同的路徑，逐檔比對共 1,533 與 1,489 份檔案。產品原始碼、套件清單和原有測試未插入程式碼。兩版的 SealedFiles.swift 與 StateBackups.swift 分別逐位元相同。LocalState.swift 的互斥及還原順序有差異。
- [獨立測試程式](StoreInterruption543.swift) 連結各版 SwiftPM 的偵錯物件檔，以 `@testable import` 存取現有注入介面。使用原有 KeychainStateProtector 的測試金鑰入口，每個案例產生專用 32 位元組金鑰，AES-GCM 仍由產品本身執行。所有資料都由測試產生，沒有讀取登入鑰匙圈、真實帳號、既有附件或備份。
- 每組先放一份內容為 QA543-v0 的正式備份、一份 QA543-v1 主檔及一份合成附件。另放同樣命名且包含有效舊版密文的檔案與目錄各一個，再放兩個同樣命名的連結。連結目標也只在該組私人目錄裡。每組第一次開啟先確認狀態正確，備份清單只能看到 v0。
- 在注入的檢查點寫下該筆測試標記，再由測試寫入程序自行呼叫 `Darwin.raise(SIGKILL)`，沒有向外部 PID 發送訊號。Python 直接取得 48 次回傳值 -9。10 個正常寫入都回傳 0，沒有新增殘留物。另起不建立 LocalStateStore 的程序，以 SealedFiles 開啟選定的正式及暫存內容。之後另啟兩個程序，每次建立新 LocalStateStore、載入主檔、列舉及預覽正式備份、讀回附件。58 次檢驗和 116 次重開全數回傳 0。
- 檢查點會影響停止的時機。這是使用原產品物件檔和注入回呼的程序級實驗，未操作桌面 App，也沒有做實體斷電實驗。

## 中斷點

`publish` 回呼位於 SealedFiles.write 的正式換檔處，原始碼第 33 行。回呼使用與正式程式相同的 0600 權限。置換後的測點先真實呼叫 FilePublication.publish，再於回呼返回前中止。`open` 回呼位於 StateBackups.make 的暫存備份驗證處，第 148 行。先用產品的 AES-GCM 開啟，核對正在讀的資料確為目前主檔與唯一新暫存檔的內容，才在解密回呼返回前中止。兩版皆用相同判準。

| cases.tsv 的中斷點 | 中止時機 | 每次重開後實際狀態 |
|---|---|---|
| interrupt-save | 主檔暫存 v2 已完整寫好，尚未替換 | 主檔 v1，根目錄 .write- 內有 v2 |
| interrupt-save-published | 主檔已替換，目錄清理尚未執行 | 主檔 v2，留下空 .write- |
| interrupt-backup | 一般備份暫存檔已複製完成，正在驗證 | 正式備份仍只列 v0，backups 內有 .backup- v1 |
| interrupt-restore-backup | 還原前保險備份正在驗證 | 主檔 v1，正式備份仍只列 v0，.backup- 內為 v1 |
| interrupt-restore-write | 已正式保留 v1 的保險備份，尚未換入 v0 主檔 | 主檔 v1，正式備份列 v0 和保險備份 v1，.write- 內為 v0 |
| interrupt-draft-write | 保留 v1 暫存副本，準備將草稿 v2 加入備份 | backups 內有 .backup- v1 和 .write- 目錄內的 v2 |
| interrupt-draft-published | 草稿 v2 已換入暫存副本，正式備份尚未發布 | backups 內有 .backup- v2 和空 .write- |
| interrupt-attachment | 附件暫存 v2 寫完，尚未替換 | 正式附件 v1，attachments 內的 .write- 含 v2 |

每版有 21 次中止維持 v1 主檔的原始雜湊。其餘 3 次在主檔已正式替換後中止，內容如預期為 v2。48 次中止的既有附件均未改變，58 組原有 v0 備份的內容與雜湊完全保留。所有案例中，兩次重開的主檔與正式備份雜湊都和寫入程序結束時相同。各組的四個同樣式模擬使用者項目及連結目標也完全保留。

`sha256.tsv` 的 before、atStop、first、second 依序指寫入前、寫入程序結束、第一次重開和第二次重開。短橫線表示該檔案先前不存在。每組金鑰與加密時使用的隨機值各自獨立，請比較同一列的狀態，不要期待不同組產生相同密文。

## 重跑

從本機倉庫內含這份說明及三個測試程式檔案的目錄執行。若驗收目錄另放在倉庫外，先把 repo 設成能讀取這兩個提交的本機倉庫。SwiftPM 必須已有 Package.resolved 鎖定的相依套件副本。腳本限制只能使用本機 Git 來源，Swift 以兩個工作執行緒編譯。這份測試使用 Swift 6.4 的 `--build-system native` 取得物件檔。該選項已標為日後會移除。

```sh
set -eu
umask 077
repo="$(git rev-parse --show-toplevel)"
lab="$(mktemp -d "${TMPDIR%/}/qa543.XXXXXXXX")"
cp StoreInterruption543.swift build543.py run543.py "$lab/"
cd "$lab"
for tag in 62ccc07c dd16a5ac
do
    mkdir "$tag"
    git -C "$repo" archive "$tag" -- Package.swift Package.resolved core macos cli windows AGENTS.md | tar -xf - -C "$tag"
    GIT_ALLOW_PROTOCOL=file swift build --package-path "$lab/$tag" --build-system native --target AIROOMCore --disable-automatic-resolution --scratch-path "$lab/obj-$tag" -j 2
done
python3 -Bu build543.py 62ccc07c dd16a5ac
python3 -Bu run543.py --run compare --repeats 3 --mode baseline 62ccc07c dd16a5ac
```

[建置腳本](build543.py) 和 [驗證腳本](run543.py) 只會在測試目錄內建置及產生測試資料。結果會寫到 compare/cases.tsv、compare/sha256.tsv 與各案的狀態紀錄。重跑時使用全新的 `--run` 名稱。保留這些測試目錄供核對時不要將原始測試金鑰或整個測試目錄提交。

本次僅驗證 Mac 原有行為，未判定 Windows、Linux、仍在寫入中的其他程序、後續回收修正或損壞磁碟的結果。由於每次精準選擇中斷時點，不能據此推估真實操作中的發生率。
