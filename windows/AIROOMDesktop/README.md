# Windows 新介面

只有畫面。AI Room 怎麼運作都在 [`core/`](../../core)，由 `airoom-host`（[`cli/`](../../cli)）執行，畫面透過 [`AIROOMClient`](../AIROOMClient) 和它溝通。這個專案不可以參考舊的 `windows/AIROOMCore`。

## 一頁由什麼組成

| 檔案 | 內容 |
| --- | --- |
| `cli/Sources/AIROOMHostKit/Pages/XxxPage.swift` | 這一頁看得到的資料（`views.add`）和做得到的事（`commands.on`）。規則一律呼叫核心，不在這裡重寫 |
| `cli/Tests/AIROOMHostTests/XxxPageTests.swift` | 測試，同時錄下畫面用的樣本 |
| `windows/AIROOMDesktop/Pages/XxxPage.xaml`、`.xaml.cs` | 畫面，繼承 `HostPage` |
| `windows/AIROOMPictures/Samples/xxx-狀態.json` | 測試錄的樣本，不要手改 |

`AttentionPage` 是完整範例，照它的寫法。

## 規則

- 頁面不保存資料。`Show(changes)` 從 `View` 讀出來畫；使用者正在打的字由頁面自己保管，宿主隨時可能重開。
- 每個動作用 `Station.Do("頁.動作", new { … })`，失敗時它會自己顯示原因。需要回答用 `Station.Ask<T>`。
- 核心對一個動作的回報由 `HostReports` 交回給它：失敗的變成 `HostError`，成功而有話要說的放在回答裡，頁面用 `Station.Tell` 顯示。沒有動作在等的回報（例如很久以後才結束的工作）會直接出現在視窗上方。
- Windows 版要將同一版的 `AIROOM.exe` 和 `host` 一起交付。還原待確認時，`settings` 和 `restoreQuestion` 都提供當次的 `questionID`。送出 `restoreQuestion.confirm` 或 `restoreQuestion.cancel` 時只使用畫面顯示當下的編號。缺少、不同步或已失效時都不能代為決定。編號只存在這次執行中，不寫入存檔。
- 會丟資料的動作先 `Dialogs.Confirm`。對話框一律經過 `Dialogs`，WinUI 同時開兩個會讓 App 結束。
- 文字用 `T.Of("中文", "English")`，在 `Opened()` 或 `Show()` 裡設定；換語言時頁面會重開。
- 清單有變時只更新有變的列。`Entries()` 沒變的項目是同一個值。
- 選完檔案或資料夾，只把路徑交給宿主，路徑用 `/`。

## 外觀

照 Mac 的畫面，外框、選單、日期格式、對話框用 Windows 的。設計值在 `Design/`，不在頁面寫死顏色、字級和圓角。

- 一個畫面只有一顆實心橘按鈕（`StudioPrimaryButton`），其他用 `StudioButton`、`StudioQuietButton`。
- 字級只有 12、14、16、20、28、32，用 `Studio…` 文字樣式。強調用 Bold，不用 SemiBold，中文會糊掉。
- 程式碼裡要顏色時用 `StudioTheme.Brush(this, "…")`，不用 `Application.Current.Resources`，那個跟著系統的深淺色。
- `Frame.Navigate` 只能開有 XAML 檔的頁面，沒有的會直接當掉。
- 狀態不能只靠顏色，要有文字；只有圖示的按鈕要有 `AutomationProperties.Name` 和提示。

## 看畫面

不必開視窗，也不會碰到任何人的資料：

1. 從倉庫根目錄 `swift build --build-tests`，設定 `AIROOM_SAMPLES` 為 `windows/AIROOMPictures/Samples` 的完整路徑，再 `swift test --filter AIROOMHostTests`。
2. 用 `dotnet build windows/AIROOMPictures/AIROOMPictures.csproj -c Debug -p:Platform=x64` 建置。在預設的 `bin/x64/Debug/net10.0-windows10.0.19041.0/win-x64` 目錄執行 `AIROOMPictures <樣本資料夾> <輸出資料夾> [名稱的一部分]`。請使用新的輸出目錄。本機試過另指定 `dotnet build --output`，結果缺少編譯後的 XAML 檔案，開啟第一頁即失敗。
3. 工具依檔名排序，每批最多 8 份樣本。每份產生淺色與深色各一張，整批結束才啟動下一批。看 `log.txt` 核對尺寸、批次記憶體峰值及第一個失敗位置。某批失敗時工具會以非零狀態結束，後續批次尚未繪製。

畫面打開時會問宿主的內容（例如展開的匯報），由測試把回答放在樣本的 `answers`，照呼叫名稱對應。

用 `AIROOM_PICTURE_WIDTH` 和 `AIROOM_PICTURE_HEIGHT` 調整離線預覽的視窗大小。篩選多種名稱時分別提供引數，例如 `AIROOMPictures <樣本資料夾> <輸出資料夾> live-stage projects-change`。預覽使用真實控制項與錄製回放，會等勾選動畫完成再擷取。它無法證明硬體連線或鍵盤焦點正常。

設定頁會先捲到樣本指定的分頁或備份／匯入預覽，還原確認維持在頁首。其他頁面先保存進入時的畫面，再驗證工位、開播告知與專案操作能否完整顯示。排程樣本會在程式內觸發「查看排程」，驗證可捲到清單且不遮住暫停開關。這些檢查只用回放資料，不執行復原、開播或暫停工作。

實際開窗請照 [隔離封裝驗收](../Scripts/Packaging/README.md) 的 `Test-DesktopPackage.ps1 -Window`，由腳本設定專用 `--data`、`AIROOM_HOST_EXE`、個人目錄及暫存環境。要測既有帳戶資料，請另取得資料擁有者同意。
