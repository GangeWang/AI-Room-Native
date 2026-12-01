# Windows 端 UI 復刻交接：macOS 版的設計規格

這份文件寫給負責 Windows 版（WinUI 3）的 session。內容是 macOS 版從 PR #40 到 #56 這一輪 UI 美化做出來的結果：設計數值、元件規格、動畫規則，以及每一頁的版面，並標出 Windows 現在已經有哪些、還缺哪些。

依據是 2026-12-01 的 main（`a4b0cc5`，macOS 0.2.223）。

## 0. 先讀這段：怎麼「復刻」

- **復刻的是設計意圖和數值，不是 Mac 的外觀。** macOS 版遵循 Apple HIG，Windows 版就遵循 Fluent。兩邊共用同一套品牌 token（顏色、圓角、字級、間距）、同一套版面規則和動畫意圖。外框和系統控制項則各用各的平台元件，例如 Mac 用系統側欄，Windows 用 `NavigationView`。
- **系統元件的動畫不要重新計時。** Mac 端沒動系統的 sheet、push、選單動畫；Windows 也一樣，頁面導覽、Flyout、ContentDialog 用 Fluent 內建的轉場。自訂的時長和曲線只用在自己做的元件上。
- **淺色不等於白色。** 使用者形容 Mac 舊版淺色模式「像閃光彈」。大面積近白會刺眼，頁面要用略暗的暖紙色，卡片只比頁面亮一階。
- **一切以量測為準。** 對齊、置中、顏色都要截圖量像素，不要用肉眼判斷，方法見第 9 節。回報時分清「已驗證、推論、未測」。

## 1. 現況對照

| 項目 | macOS | Windows（main `a4b0cc5`） |
|---|---|---|
| 色票、圓角、字級 token | `StudioDesign.swift` | `Design/StudioTheme.xaml` 已有，數值有小差異，見 §2 |
| 平面卡片＋細邊框 | `studioCard` / `StudioPanel` | `StudioPanel` 樣式已有 |
| 標題列顯示目前頁名 | `.navigationTitle` | 已有（`TitleText`） |
| 快速導覽 ⌘K／Ctrl+K | 有 | **缺** |
| 儲存加密狀態圖示 | 工具列右上，純圖示 | **缺** |
| 側欄分區（團隊、專案）、成員列、徽章 | 有 | 平面清單，**缺分區與成員列** |
| 側欄第一項與標題列之間留 8pt | 有（#54） | 未量 |
| 頁首（標題＋一句說明） | `StudioPageHeading` | 有 `StudioTitle`／`StudioSubtitle` 樣式，各頁用法不一 |
| 空狀態（置中、圖示＋標題＋說明） | `StudioEmptyState`（#56） | **缺**，「待你處理」只有一行文字 |
| 提示框（安全說明） | `StudioNotice` | **缺** |
| 狀態徽章／階段膠囊 | `StudioStatusBadge` / `StudioPhasePill` | 未確認，請盤點 |
| 主要／次要按鈕 | `.studioPrimary` / `.studioSecondary` | 有用 `AccentButtonStyle`，次要按鈕未統一 |
| 按下回饋（自訂卡片） | `.studioPressable`，縮到 0.98 | 只有首頁有 Pointer 事件 |
| hover（不會卡住） | `StudioHoverReader` | **缺** |
| 換頁、分頁、訊息進場動畫 | 有 | **完全沒有**（無 Transition、Storyboard） |
| 減少動態效果 | `accessibilityReduceMotion` | **缺**（`UISettings.AnimationsEnabled`） |

## 2. 設計 token（精確值）

### 2.1 顏色

以 macOS `StudioTheme` 為準，數值已換算成 sRGB hex。**粗體**是 Windows 目前和 macOS 不一致的值，請改成左欄的值。

| token | 深色（macOS） | 淺色（macOS） | Windows 目前 |
|---|---|---|---|
| background | `#181513` | `#E7E2DA` | 深色 **`#18150F`** |
| sidebar | `#1F1B17` | `#E2DBD2` | 深色 **`#1F1A17`** |
| surface（卡片） | `#25201D` | `#F0ECE5` | 深色 **`#25201C`** |
| elevated（輸入框、晶片、巢狀列） | `#2E2824` | `#ECE7E0` | 一致 |
| secondary | `#2A2420` | `#EAE5DD` | 一致 |
| border | `#413932` | `#D1C9BE` | 深色 **`#413832`**、淺色 **`#D1CABE`** |
| hairline | border × 0.75 不透明 | border × 0.85 不透明 | Windows 用實色 `#3A322C`／`#D5CEC3`，可接受 |
| ink（主文字） | `#F2EBE0` | `#332921` | 一致 |
| well（面板內的凹槽） | `#1D1916` | `#E4DED6` | **缺**，請新增 `StudioWellColor` |
| subtleFill | ink × 6% | ink × 4.5% | 未確認 |

強調色（兩種外觀共用）：

| token | macOS | Windows 目前 |
|---|---|---|
| amber | `#E69E4C` | **`#DB964A`** |
| orange | `#E06E30` | **`#D9692F`** |
| violet | `#7D70DB` | **`#7A6ED6`** |
| moss | `#459463` | **`#3D8A5C`** |
| warning | `#B57829` | **`#A66E24`** |
| sky | `#4585DB` | 一致 |
| teal | `#2E9499` | 一致 |
| rose | `#DB5C80` | **`#DB5C7F`** |
| plum | `#9E61BD` | 一致 |
| slate | `#787580` | 一致 |

強調色的差異可能是當初刻意調的，例如考量 Windows 的對比。如果是刻意的，請在 `StudioTheme.xaml` 註明原因；如果不是，就對齊 macOS。

陰影：只在淺色模式加極淡的一層，色 `#6B4D2E`、不透明度約 6%、模糊 3、往下 1。深色模式不加陰影，層級靠「亮一階的面＋細邊框」來分。

**品牌色放哪裡**：橘色（orange）只用在內容區，例如主要按鈕、區塊標題圖示。側欄的選取色跟系統強調色走，Mac 依 HIG 這樣做，Windows 的 `NavigationView` 選取指示器本來就跟系統強調色，維持即可，不要硬改成橘色。

### 2.2 尺寸

| token | 值 |
|---|---|
| 頁面外距 | 28 |
| 對話類頁面的閱讀欄寬上限 | 860（標題、訊息列表、輸入框共用左右邊緣） |
| 一般內容欄上限 | 900，置中 |
| 圓角：控制項／卡片／面板 | 10 / 14 / 16 |
| 面板內距 | 18 |
| 間距刻度 | 4、8、12、14、16、20、24、32。同職責的元素用同一個值；群組內距要小於群組間距 |

### 2.3 字體

| 角色 | macOS | Windows 建議 |
|---|---|---|
| 頁面標題 | 26 semibold rounded | 26 SemiBold（已有 `StudioTitle`） |
| 首頁大標 | 32 semibold rounded | 32 SemiBold |
| 區塊標題 | 15 semibold rounded | 15 SemiBold（已有 `StudioSectionTitle`） |
| 頁首說明 | callout（13）、secondary、行距 +2 | 13、不透明度約 0.72（已有 `StudioSubtitle`） |
| 小字（提示、徽章） | caption（11–12） | 12 |

字重只用 Regular、Medium、SemiBold，層級靠字級和顏色區分。會變動的數字用等寬數字。WinUI 3 支援哪種寫法請實際查證；不支援的話，就給數字一個固定寬度的容器，避免數字跳動時版面跟著抖。

## 3. 外框（MainWindow）

### 3.1 側欄結構

macOS 的側欄依序是：

1. **首頁**：上方沒有分區標題，所以和標題列之間要留 8pt，否則選取底色會貼到標題列下緣。
2. **團隊**分區：分區標題右側有一個「管理人物卡」小按鈕。每位成員一列，間距 8，包含：
   - 28pt 圓形頭像：成員色 15% 底、34% 外框。
   - 右下角狀態點：工作中是 amber，閒置是 moss；工作中還有擴散圈。
   - 名字，加一行 caption 次要色的狀態文字，超出截斷。工作中顯示「正在工作」，停用時顯示「已停用」，否則依時段顯示成員的日常（例如「在工位把難題拆成小塊慢慢…」），每 5 分鐘更新一次。
   - 額度小指示。
   - 列尾一個「人物卡」圖示按鈕，次要色、無外框。

   點一下成員列會進成員工位；人物卡按鈕和右鍵選單會開人物卡。
3. 無標題分區：茶歇室、圓桌、待你處理（徽章顯示件數）、用量與額度、直播間（直播中顯示「LIVE」徽章）、排程與自動對話。
4. **專案**分區：分區標題右側有「＋」，底下是專案工作區，以及各專案名稱（需要處理的專案會帶提示）。
5. 管理人物卡、設定與連接。

Windows 現在是平面清單，名稱也不同（成員工位、專案會議室、成員、設定）。

**建議**：用 `NavigationViewItemHeader` 做「團隊」「專案」分區。成員列用自訂的 `NavigationViewItem.Content`，放頭像、名字和狀態文字。名稱對齊 macOS。「全部中止」留在頁尾，這是 Windows 特有、合理的位置。

### 3.2 標題列

- 左側：目前頁名（已有）。
- **右側**，由左到右：
  1. **儲存加密狀態**：純圖示，不是按鈕，**不要加按鈕外框或底色**。Mac 上曾經和搜尋按鈕被框在同一個外框裡，使用者分不出哪個能按，所以在 #54 拆開。正常時用次要文字色的「鎖＋盾牌」，儲存受限時用紅色的鎖加驚嘆號。工具提示：「本機資料已加密；機密檔案受保護」或「儲存功能受限：資料不會寫入」。
  2. **快速導覽**：搜尋按鈕，Ctrl+K 打開，Esc 關閉。展開後是約 180 寬的輸入框「前往…」加一個關閉鈕；輸入頁名或成員名，按 Enter 跳過去。WinUI 建議用 `AutoSuggestBox` 加 `KeyboardAccelerator`（Ctrl+K）。
- 這兩個元件要排除在拖曳區之外（`InputNonClientPointerSource` 的 Passthrough 區域），否則點不到。
- 淺色模式下，標題列背景要和頁面同色（`StudioBackground`），不能是系統的近白色。Mac 在 #51 修過這條「白色亮條」。

## 4. 元件規格

| 元件 | 規格 |
|---|---|
| **卡片／面板** | surface 底、1px border、圓角 14（面板 16）、內距 18。同一欄上下疊的面板要撐滿欄寬，左右邊才對齊。高對比模式下邊框加深。 |
| **頁首** | 標題（26 SemiBold）、間距 8、一句說明（13、次要色）、底部再留 4。說明只講事實，不寫「點下方按鈕開始」這種敘述介面的句子。 |
| **區塊標題** | 13pt 的 orange 圖示，固定 18 寬、間距 9，再接 15 SemiBold 標題。 |
| **提示框（Notice）** | 頂端對齊的 12pt warning 色盾牌圖示（寬 16），加 12pt 次要色文字。內距上下 11、左右 12，撐滿寬。底色 amber（深色 8%、淺色 10%），1px 的 amber 22% 外框，圓角 10。 |
| **狀態徽章** | 6pt 圓點（或 10pt 圖示）加 caption SemiBold 文字，間距 5。內距左右 9、上下 4，膠囊形，底色 tint 12%，外框 tint 25%。 |
| **階段膠囊** | 同狀態徽章，圓點 5pt。草稿是 warning、執行中是 violet、審查中是 orange、已驗收是 moss、退回或失敗是紅色。 |
| **空狀態** | 大圖示、標題、一句說明，**在可用寬度內水平置中**（見 §6.1）。Windows 可以用 `FontIcon`（約 48）加 `TextBlock`，標題 SemiBold、說明用次要色。 |
| **主要按鈕** | 實心 tint（預設 orange；在成員編輯器裡用該成員的顏色），白字 SemiBold，圓角 9（小尺寸 7）。按下時變暗約 8%，停用時不透明度 0.42；破壞性動作用紅色。 |
| **次要按鈕**（App 預設） | elevated 底、1px border、ink 字 Medium。按下時疊一層 ink 8%，停用時不透明度 0.45。 |
| **可點的自訂卡片** | 按下時縮到 0.98，160ms 強 ease-out。開了「減少動態效果」就改成不透明度 0.75，不縮放。列表列和文字按鈕不縮放。 |
| **hover** | 只微亮一階底色，或邊框加深。不要放大，也不要加陰影。視窗失去焦點時，一律清掉 hover 狀態（Mac 曾經 hover 卡住，見 §7）。 |
| **頭像** | 圓形、成員色 15% 底加 34% 外框，狀態點是頭像大小的 23%，外圍加 2pt 背景色描邊。工作中的狀態點外圈會擴散淡出，1.1 秒一次；開了「減少動態效果」就不擴散。 |

刪冗規則：每個元素都要對應真實狀態。Mac 已經刪掉的東西，Windows 也不要加：

- 小號大寫的「眉標」
- 永遠亮著的裝飾圓點
- 彩色方塊裡的裝飾圖示
- 漸層和光暈
- 側欄頂端的品牌區
- 寫死的架構標籤（ARM64）

## 5. 動畫

### 5.1 Token

| 名稱 | 曲線（cubic-bezier） | 預設時長 | 用途 |
|---|---|---|---|
| easeOut | `0.23, 1, 0.32, 1` | 0.2s | 進場、退場、回應按下 |
| ease | `0.25, 0.1, 0.25, 1` | 0.2s | 顏色、高亮 |
| press | easeOut | 0.16s | 按下回饋 |
| settle | 彈簧，response 0.32、阻尼 0.9 | — | 被指標推動的東西，不晃 |
| arrival | 不透明度加往上位移 12 | 0.2s easeOut | 新訊息進場 |

WinUI 對應：

- Composition：`compositor.CreateCubicBezierEasingFunction(new(0.23f, 1f), new(0.32f, 1f))`。
- Storyboard：`<KeySpline ControlPoint1="0.23,1" ControlPoint2="0.32,1"/>`。
- 彈簧：`compositor.CreateSpringVector3Animation()`，`DampingRatio = 0.9`。`Period` 請實測調整，目標是約 0.3 秒到位、不回彈。

**永遠不要用 ease-in 做 UI 動畫。** 一般 UI 不超過 0.3 秒，退場要比進場快。

### 5.2 用在哪裡

| 情境 | macOS 做法 | Windows 建議 |
|---|---|---|
| 側欄換頁 | 新頁從下方 8 淡入，舊頁只淡出，0.22s easeOut | 用 Fluent 內建的 `EntranceNavigationTransitionInfo`（系統動畫，不重新計時） |
| 頁內二級分頁（直播間、專案、設定） | 新內容從**它的分頁所在那一側**滑入 28 並淡入，舊內容只淡出，0.22s | `SlideNavigationTransitionInfo`，`Effect` 依新舊分頁的先後選 `FromRight` 或 `FromLeft` |
| 新訊息（成員工位、茶歇室、直播間） | arrival 加 settle | `EntranceThemeTransition`（FromVerticalOffset 12），或用 Composition 自己做 |
| 數字變動 | numericText 轉場加等寬數字 | 等寬數字即可，轉場可省 |
| 狀態點變色 | ease 0.2s | `ColorAnimation` 0.2s |

不要加動畫的地方：

- 鍵盤快捷鍵觸發的動作（Ctrl+K 打開、方向鍵選取）。
- 一天會看上百次的切換，例如側欄選取本身。

### 5.3 減少動態效果

讀 `new UISettings().AnimationsEnabled`，並監聽變更。關閉時：

- 位移、縮放、彈簧都改成短的淡入淡出。
- 自動捲到最新訊息時直接跳，不平滑捲動。
- 頭像的擴散圈不顯示。

## 6. 各頁版面重點

### 6.1 待你處理（#56）

- 有待辦時：頁首，接著每件一個面板（圖示、標題、說明、「忽略」、「前往」），再來「重新顯示已忽略的 N 則」，最後是提示框。
- **沒有待辦時**：頁首在上，空狀態（勾勾圖示、「目前沒有待辦」、「需要你處理的事會出現在這裡。」）放在**剩餘空間的正中間**，提示框「這個頁面只負責帶你過去；不會自動回答、批准寫回或重送任何請求。」貼在欄位**底部**。
  - 做法：內容至少撐滿視窗高，空狀態上下各一個彈性空間（最小 24）。WinUI 可以用 `Grid`，列定義 `Auto, *, Auto`，空狀態放在中間列並置中；或用 `ScrollViewer` 搭配 `MinHeight` 綁定視窗高。
  - Mac 量到的結果：空狀態和提示框的水平中心誤差 0，垂直落在標題和提示框正中間，誤差 2pt。

### 6.2 茶歇室和直播間要分開

使用者明確選擇：

- **直播間有自己的紀錄**，不和茶歇室共用。
- **舞台設定（聲音、表情、VTube Studio）併進直播間**，不放在設定頁或茶歇室。

兩頁各自把主要內容放在中央，次要資訊收到側邊。兩頁都用同一個閱讀欄（上限 860）。

### 6.3 首頁

PR #53 已經照 Mac 復刻（大標、成員卡、開工前檢查、專案進度），這裡不重複。要確認的是：成員卡可以點，所以要有按下回饋和 hover；卡片那一排要依實際寬度排列，按鈕固定在卡片底部（#53 已處理）。

### 6.4 空狀態一律置中

所有放空狀態的地方（茶歇室、直播間、圓桌、專案）都要在可用寬度內水平置中。放進靠左對齊的容器時特別容易偏，Mac 偏了約 150pt。

## 7. Mac 上踩過、Windows 也可能踩到的坑

- **hover 卡住**：視窗失焦時收不到離開事件。監聽 `Window.Activated`，在 `WindowActivationState.Deactivated` 時清掉所有 hover 狀態。
- **展開區塊後整頁排版爆掉**：Mac 的 `DisclosureGroup` 在 split view 裡會把整欄撐高。Windows 的 `Expander` 放在不限高的容器裡也可能有類似問題，展開時要量內容區有沒有被撐出視窗。
- **改了顏色，畫面卻不一樣**：Mica、Acrylic 會疊色，程式裡的顏色不等於螢幕上的顏色。改完要截圖取樣。
- **以為改了，其實沒寫進去**：編輯失敗但打包照樣跑完。打包前先 `git diff`。
- **內容全擠在頁面上方**：沒有資料的頁面，內容要撐滿視窗高，再分配空間（見 §6.1）。

**不用搬到 Windows 的**（純 macOS 問題）：

- 連結 SDK 版本造成的工具列接縫（#51）。
- macOS 26 共用玻璃的 `sharedBackgroundVisibility`（#54）。
- 側欄 `contentMargins` 沒有作用的問題。

## 8. 建議的施工順序

1. 對齊 §2 的色票，補上 well。
2. 加入 §5 的動畫 token 和減少動態效果的判斷，讓之後的元件直接用。
3. 新增共用元件：頁首、空狀態、提示框、狀態徽章、可按卡片樣式、hover 處理。
4. 外框：標題列右側的狀態圖示和快速導覽（Ctrl+K）、側欄分區和成員列、首頁上方 8 的間距。
5. 逐頁套用：先做待你處理（最小、最好驗證），再做茶歇室、直播間、專案、圓桌、設定。
6. 動畫：換頁、二級分頁、訊息進場。

每一步都：全量測試（`dotnet test`）、publish、實際開 App 看過，淺色、深色、高對比各截一輪，再開 PR。

## 9. 驗證方法

- **截圖量像素**：截 App 視窗，沿一列或一欄找顏色變化點，邊緣位置就出來了。
  - 量對齊：比較兩個元素的左緣 x。
  - 量置中：比較兩個元素的中心 x。
  - Windows 的 DPI 縮放會讓像素和 DIP 不是 1:1，回報時要寫清楚縮放比例。
- **兩種外觀都要看**：淺色、深色，再加高對比。
- **互動要真的點過**：按下、hover、Ctrl+K、Esc、分頁切換。開關「減少動態效果」各看一次。
- **回報格式**：已驗證（附量到的數字）、推論、未測，三類分開寫。

## 10. 參考

- macOS 原始碼：
  - `macos/Sources/AIROOMNative/StudioDesign.swift`：token、元件、動畫。
  - `ContentView.swift`：側欄、標題列、快速導覽。
  - `StudioDashboard.swift`：首頁、待你處理。
- 相關 PR：#40（初版美化）、#43（Mac 原生外框）、#44（直播間）、#51（接縫、淺色）、#54（工具列外框、側欄間距）、#56（空狀態置中）。
- 設計原則與完整踩坑清單：使用者的 skill `~/.claude/skills/apple-ui-craft/`，透過 `claude-profile` 同步，Windows 那台也有。內容以 Apple 平台為主，但其中的原則（平台優先、刪冗、動畫決策、驗證方法）適用 Windows。
- 外部來源：Apple Human Interface Guidelines；Emil Kowalski 的設計工程筆記，經 [emil-design-swiftui](https://github.com/OrenSegal/emil-design-swiftui)（MIT）移植；Windows 端請對照 Microsoft 的 Fluent Design／WinUI 設計指引。
