# 發版規則

同一個 repo 放 macOS 和 Windows 兩個 App，Releases 也共用，所以 tag 要分平台。

| 平台 | tag | 標題 | 附件 | Latest |
|---|---|---|---|---|
| macOS | `macos-v<版本>`（例：`macos-v0.2.108`） | `AI Room Native <版本> for macOS` | `AI-Room-Native-<版本>.dmg` | 可以 |
| Windows | `windows-v<版本>` | `AI Room Native <版本> for Windows` | Windows zip（免安裝，解壓即用） | **不可以**：`gh release create … --latest=false` |

macOS 0.2.107 以前用的是 `v<版本>`，0.2.101 起的 App 兩種 tag 都認得。0.2.64 以前的 App 只認得 `v<版本>`。

`v0.2.46`～`v0.2.107` 這 11 版在 2026-11-09 改成草稿，2026-11-30 又重新公開，當作舊版紀錄，標題保留當時的名稱「AIROOM Native」。公開時每一版都加了 `--latest=false`。往後如果要把草稿或舊版改回公開，也一定要加 `--latest=false`：GitHub 會把剛公開的版本自動標成 Latest，那樣只看 Latest 的舊版 App 就會被誤導。

```bash
gh release edit v<版本> --draft=false --latest=false
```

## 為什麼 Windows 版不能標成 Latest

0.2.64 以前的 macOS App 只讀 GitHub 的「Latest」那一版來提醒更新。Windows 版若成了 Latest：

- 舊的 macOS App 讀不懂 `windows-v…`，於是不再提醒任何 macOS 更新；
- tag 若沒有平台前綴，舊 App 還可能把 Windows 的版本號當成 macOS 的新版。

0.2.65 起的 macOS App 改讀整份發版清單，只挑 `v…` 或 `macos-v…`、而且附有 DMG 的版本，不再受 Latest 影響。但只要還有人用舊版，就要遵守上面的規則。

## 版本號

**從 0.3.0 起，兩個平台共用 repo 根目錄的 `VERSION` 檔**（一行，例如 `0.3.0`）。這是產品版號；兩個平台各自發版、各自打 tag，但號碼都從這個檔讀。

- 改版號：開一個 PR 只改 `VERSION`（說明這版為什麼是 patch／minor），合併後再發版。同一個號碼在同一平台只發一次。
  - 修正為主 → 第三碼 +1（0.3.0 → 0.3.1）；新功能 → 第二碼 +1、第三碼歸零（0.3.x → 0.4.0）。
  - 兩個平台不必同時發版。例如 Mac 已發 0.3.0、Windows 還沒追上時，Windows 下一次發版就用當時 `VERSION` 的號碼。
- **macOS**：`macos/Scripts/package-app.sh` 讀 `VERSION` 寫進 `CFBundleShortVersionString`；`CFBundleVersion`（build 號）仍是整個 repo 的 commit 數，只用來分辨每一次打包。`VERSION` 格式不對時打包會失敗。
- **Windows**：`windows/AIROOMApp/AIROOMApp.csproj` 的 `<Version>` 改成讀同一個檔，取代手動填 `0.2.<commit 數>`：

  ```xml
  <Version>$([System.IO.File]::ReadAllText('$(MSBuildThisFileDirectory)../../VERSION').Trim())</Version>
  ```

  （路徑是從 `windows/AIROOMApp/` 往上兩層到 repo 根目錄。改完用 `dotnet build` 確認輸出的檔案版本是 `VERSION` 的號碼。這一步要在 Windows 上做，Mac 這邊還沒實測。）
- **為什麼不是 0.2.<commit 數> 了**：commit 數會被另一個平台的 commit 推著跳號，號碼不連續，也看不出這版改了多少。0.3.0 之後改成語意化版號。
- **更新提醒不受影響**：macOS App 逐段比數字（`UpdateCheck.isNewer`），`0.3.0` 比 `0.2.233` 新，所以裝著 0.2.x 的人會收到 0.3.0 的更新提醒。之後 0.3.1 > 0.3.0 也一樣。tag 規則不變：`macos-v<版本>`、`windows-v<版本>`。

0.2.x 時期的舊規則：版本是 `0.2.<commit 數>`，commit 數算整個 repo。

## macOS 發版步驟

```bash
cd macos
swift test
./Scripts/package-app.sh && ./Scripts/make-dmg.sh
# <版本> = cat ../VERSION
gh release create macos-v<版本> dist/AI-Room-Native-<版本>.dmg --target main --title "AI Room Native <版本> for macOS" --notes-file <說明檔>
```

## Windows 發版步驟

前置：.NET 10 SDK（`winget install Microsoft.DotNet.SDK.10`），不需要 Visual Studio。版本號來自 repo 根目錄的 `VERSION`（見上方「版本號」）；還沒把 csproj 改成讀 `VERSION` 之前，至少手動把 `<Version>` 填成跟 `VERSION` 一樣。

```bash
# 測試（單元全量；live 管線另加 AIROOM_LIVE_CLI=1）
dotnet test windows/AIROOMCore.Tests/AIROOMCore.Tests.csproj -c Release

# publish：自含、免安裝。先殺掉在跑的舊版，否則輸出檔被鎖住
taskkill //IM AIROOM.exe //F
dotnet publish windows/AIROOMApp/AIROOMApp.csproj -c Release -r win-x64 -p:Platform=x64 --self-contained true
```

輸出在 `windows/AIROOMApp/bin/x64/Release/net10.0-windows10.0.19041.0/win-x64/publish/`。csproj 已有 `WindowsPackageType=None`＋`WindowsAppSDKSelfContained=true`，所以整個 `publish/` 資料夾自含 .NET 與 Windows App SDK 執行階段，解壓後直接跑 `AIROOM.exe`，免安裝。

```bash
cd windows/AIROOMApp/bin/x64/Release/net10.0-windows10.0.19041.0/win-x64
zip -r AI-Room-Native-<版本>-windows-x64.zip publish
gh release create windows-v<版本> AI-Room-Native-<版本>-windows-x64.zip \
  --target <載體 commit> --title "AI Room Native <版本> for Windows" \
  --notes-file <說明檔> --latest=false
```

注意：

- `--latest=false` 不可省（見上表）。
- `--target` 指到帶著這個版本的 commit。版本號修改的 PR 若還沒合併，就指到那個分支的末端，不必等 PR（0.2.111 實際指到 `windows-release-version` 的 `a7a63c3`，PR #29 之後才合併）。
- 發完用 `gh release view windows-v<版本> --json tagName,isDraft,assets` 驗證。瀏覽器和 Releases 頁面的 HTML 快取很重，頁面看不到不代表沒發出去，以 API 為準。
- 附件命名 `AI-Room-Native-<版本>-windows-x64.zip`；說明檔裡的安裝需求至少要有 Windows 10 19041（x64）。
