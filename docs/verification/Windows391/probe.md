# #386 附加實測 · Windows 原生帳號探測

2026-12-29 在 Windows 11 x64 26300、NTFS、Swift 6.4.4 實測。以 `ab6c940` 同樹的 `abf8df5` 偵錯版 AIROOMCore 執行 [OfficialCLIProbe.check](../../../core/Sources/AIROOMCore/DesktopApps.swift#L71)，使用自建無視窗的原生程式和獨立空目錄。沒有讀取帳號或呼叫服務。原始本機 AIROOMCore.lib 的 SHA-256 為 `8c1cfacf0eddea6a328c1f754793dc7616da6f06e83aa7b94be5f813abda27c9`，其他電腦重建無須同雜湊。

16 項符合預期。1–11 每項的讀取與程序結束共用 5 秒期限，12–16 為 750 毫秒。後五項都在 780–793 毫秒回傳逾時，沒有等到替身原訂的 10 秒。第 15 項另含一個保持輸出管線的子程序。17 個程序均記錄到親和性遮罩 255（實體 4 核、8 緒），最後核對均已退出。這批是本機補驗，未併入 CI 的 264 項。

| 編號 | 輸入 | 預期 | 實際 | 毫秒 |
|---:|---|---|---|---:|
| 1 | 單列模型，46 B | authenticated | authenticated | 82 |
| 2 | 6,000 列，276,000 B | authenticated | authenticated | 91 |
| 3 | 模型清單 65,536 B | authenticated | authenticated | 91 |
| 4 | 清單加換行，65,537 B | authenticated | authenticated | 91 |
| 5 | 清單再加一列，65,582 B | authenticated | authenticated | 106 |
| 6 | 單列 70,000 B | notConfirmed | notConfirmed | 91 |
| 7 | 超長列後接沒有行尾的有效模型 | authenticated | authenticated | 91 |
| 8 | 空模型清單 | notLoggedIn | notLoggedIn | 76 |
| 9 | 明示未登入，退出碼 1 | notLoggedIn | notLoggedIn | 74 |
| 10 | 無輸出，退出碼 2 | notConfirmed | notConfirmed | 76 |
| 11 | 登入狀態回傳 true | authenticated | authenticated | 78 |
| 12 | 無輸出，延遲退出 | timedOut | timedOut | 792 |
| 13 | 先關 stdout，延遲退出 | timedOut | timedOut | 793 |
| 14 | 先輸出模型，延遲退出 | timedOut | timedOut | 780 |
| 15 | 上層程式結束，下層仍持有寫入端 | timedOut | timedOut | 792 |
| 16 | 每 5 毫秒持續輸出 | timedOut | timedOut | 793 |

### 親和性驗證的反向檢查

初版重跑範例以同一變數儲存父程序預期值與子程序讀值，最後一筆可能覆寫預期值。原始驗收直接比對固定的 255，未使用這段範例。修正後先保存父程序遮罩，再逐筆核對子程序的 64 位元值和退出狀態。

在同一台機器逐字重跑下方範例，16 項均符合預期，5 項逾時在 783–809 毫秒內回傳。另在隔離目錄複製 17 份記錄，只改副本中的遮罩數值，不更動實際 CPU 設定。以同一批程序退出後的記錄重跑初版及修正版的比較段，父程序遮罩為 255。

| 副本中的刻意變更 | 初版 `a71bb3b2` | 修正版 |
|---|---|---|
| 17 筆都改為 15 | 誤判通過，最後一筆覆寫 255 | 拒絕 |
| 僅首筆改為 15 | 拒絕 | 拒絕 |
| 僅末筆改為 15 | 拒絕 | 拒絕 |
| 缺少首筆記錄 | 拒絕 | 拒絕 |
| 還原 17 份原始記錄 | 通過 | 通過 |

## 重跑

在 Windows x64 已限制處理器親和性的 PowerShell 7 執行，沿用 [驗收說明](README.md) 的 x64 Swift 偵錯版建置結果。將下方兩段程式分別存成 UTF-8 的 `stub.c`、`main.swift`，放在同一個全新、可寫入的短路徑目錄。把 `$build` 指向包含 `out/Products/Debug-windows-x86_64` 的 scratch 目錄。於該新目錄執行下列命令，勿重用上輪 PID 檔案。記錄的遮罩依硬體配對而異，重跑時請核對實際指定的遮罩。

```powershell
$root = (Get-Location).Path
$bin="$build/out/Products/Debug-windows-x86_64"
$lib="$bin/AIROOMCore.lib"
$modules="$build/out/Intermediates.noindex/GeneratedModuleMaps-windows-x86_64"
& clang -fuse-ld=lld stub.c -o stub.exe -Xlinker /subsystem:windows *> child-build.txt
if($LASTEXITCODE){Get-Content child-build.txt -Tail 12;throw 'stub error'}
$flags=@('-j','2','-package-name','AIROOMNative','-I',$bin,'-L',$bin,'main.swift',$lib,'-o',"$root/Probe.exe")
foreach($map in (Get-ChildItem -LiteralPath $modules -File -Filter 'CWindows*.modulemap')){
    $flags+=@('-Xcc',"-fmodule-map-file=$($map.FullName)")
}
foreach($library in 'advapi32','bcrypt','crypt32','shell32','ole32','user32','ws2_32'){
    $flags+=@('-Xlinker',"$library.lib")
}
& swiftc @flags *> build.txt
if($LASTEXITCODE){Get-Content build.txt -Tail 12;throw 'compile failed'}
$env:TEMP=$env:TMP=$root
$parentAffinity = [Diagnostics.Process]::GetCurrentProcess().ProcessorAffinity.ToInt64()
$expectedMask = [BitConverter]::ToUInt64([BitConverter]::GetBytes($parentAffinity), 0)
& "$root/Probe.exe" > result.tsv 2> trial.txt
$rc=$LASTEXITCODE
$until=[DateTimeOffset]::Now.AddSeconds(3)
$markers=@((1..16|ForEach-Object { "$_.exe.pid" })) + @('15.exe.writer')
$check=foreach($f in $markers) {
  if(!(Test-Path -LiteralPath $f -PathType Leaf)){[pscustomobject]@{marker=$f;mask=-1;alive='missing'};continue}
  $n,$childMask=(Get-Content -LiteralPath $f -Raw).Split(' ')
  while ((Get-Process -Id ([int]$n) -ErrorAction SilentlyContinue) -and [DateTimeOffset]::Now -lt $until){Start-Sleep -Milliseconds 40}
  $alive=[bool](Get-Process -Id ([int]$n) -ErrorAction SilentlyContinue)
  [pscustomobject]@{marker=$f;mask=[uint64]$childMask;alive=$alive}
}
$check|Export-Csv markers.tsv -Delimiter ([char]9)
Get-Content result.tsv
if($rc -or $check.Count -ne 17 -or @($check|Where-Object {$_.alive -or $_.mask -ne $expectedMask}).Count){throw 'results or child mismatch'}
'16/16 responses. 17/17 masks inherited and no live child.'
```

### stub.c

```c
#include <windows.h>
#include <stdio.h>
#include <wchar.h>
#include <string.h>
static void sendBytes(const char *p, size_t n) {
    DWORD written;
    while (n) {
        DWORD part = n > 1024 ? 1024 : (DWORD)n;
        if (!WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), p, part, &written, NULL) || !written) ExitProcess(9);
        p += written;
        n -= written;
    }
}
static void put(const char *s) { sendBytes(s, strlen(s)); }
int WINAPI WinMain(HINSTANCE a, HINSTANCE b, LPSTR args, int show) {
    WCHAR exe[1024], pidFile[1100];
    DWORD_PTR mask, system;
    if (!GetModuleFileNameW(NULL, exe, 1024) ||
        !GetProcessAffinityMask(GetCurrentProcess(), &mask, &system)) return 8;
    int secondary = strstr(args,"keep-open") != NULL;
    swprintf(pidFile, 1100, L"%ls.%ls", exe, secondary ? L"writer" : L"pid");
    FILE *f = NULL;
    if (_wfopen_s(&f, pidFile, L"wx") || !f) return 8;
    fprintf(f, "%lu %llu", GetCurrentProcessId(), (unsigned long long)mask);
    fclose(f);
    if (secondary) { Sleep(10000); return 0; }
    int mode = _wtoi(wcsrchr(exe, L'\\') + 1);
    const char *row = "gemini-3.8-flash-high\tGemini 3.8 Flash (High)\n";
    if (mode == 1 || mode == 2) {
        for (int i=0; i < (mode==1 ? 1 : 6000); ++i) put(row);
    } else if (mode >= 3 && mode <= 5) {
        for (int i=0; i<4096; ++i) put("model\tSynthetic\n");
        if (mode==4) put("\n");
        if (mode==5) put(row);
    } else if (mode == 6 || mode == 7) {
        static char line[70000];
        memset(line, 'x', sizeof line);
        sendBytes(line, sizeof line);
        if (mode==7) put("\nmodel-1\tReady");
    } else if (mode==8) return 0;
    else if (mode==9) { put("Not logged in"); return 1; }
    else if (mode==10) return 2;
    else if (mode==11) put("{\"loggedIn\":true}");
    else if (mode==12 || mode==13 || mode==14) {
        if (mode==13) CloseHandle(GetStdHandle(STD_OUTPUT_HANDLE));
        if (mode==14) put("model-1\tReady\n");
        Sleep(10000);
    } else if (mode==15) {
        STARTUPINFOW si = {sizeof(si)};
        PROCESS_INFORMATION pi = {0};
        WCHAR cmd[] = L"writer keep-open";
        si.dwFlags = STARTF_USESTDHANDLES;
        si.hStdOutput = GetStdHandle(STD_OUTPUT_HANDLE);
        si.hStdError = GetStdHandle(STD_ERROR_HANDLE);
        si.hStdInput = GetStdHandle(STD_INPUT_HANDLE);
        if (!SetHandleInformation(si.hStdOutput, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT) ||
            !CreateProcessW(exe,cmd,NULL,NULL,TRUE,CREATE_NO_WINDOW,NULL,NULL,&si,&pi)) return 8;
        CloseHandle(pi.hThread);
        CloseHandle(pi.hProcess);
    } else if (mode==16) {
        DWORD start=GetTickCount();
        while (GetTickCount()-start<10000) { put("working\n"); Sleep(5); }
    } else return 8;
    return 0;
}
```

### main.swift

```swift
import Foundation
import AIROOMCore

let home = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
let expected: [OfficialCLIStatus] = [
    .authenticated, .authenticated, .authenticated, .authenticated, .authenticated,
    .notConfirmed, .authenticated, .notLoggedIn, .notLoggedIn, .notConfirmed,
    .authenticated, .timedOut, .timedOut, .timedOut, .timedOut, .timedOut
]
var failures = 0
for (index, want) in expected.enumerated() {
    let number = index + 1
    let file = home.appendingPathComponent("\(number).exe")
    try FileManager.default.copyItem(at: home.appendingPathComponent("stub.exe"), to: file)
    let agent: AIROOMCore.Executor = (9...10).contains(number) ? .codex :
        (number == 11 || number == 15 ? .claude : .antigravity)
    var settings = NativeSettings()
    settings.codexPath = file.path
    settings.claudePath = file.path
    settings.antigravityPath = file.path
    let timeout = number >= 12 ? 0.75 : 5.0
    let now = Date()
    let got = OfficialCLIProbe.check(agent: agent, settings: settings, environment: [:],
                                     home: home.path, timeout: timeout)
    let ms = Int(Date().timeIntervalSince(now) * 1000)
    print("\(number)\t\(want.rawValue)\t\(got.rawValue)\t\(ms)")
    if want != got || (number >= 12 && !(650..<4000).contains(ms)) { failures += 1 }
}
if failures > 0 { exit(1) }
```
