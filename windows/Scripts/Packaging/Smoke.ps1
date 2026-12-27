# The command and body helpers report their usage on stderr and exit 64 without
# arguments. This exercises the Windows loader without opening any real service.
function Test-DesktopCompanion {
    param([string] $Run, [string] $HostPath, [string] $Name)
    $file = Join-Path (Split-Path -Parent $HostPath) "$Name.exe"
    $info = New-DesktopProcessInfo $Run $file $HostPath @()
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($info)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        $process.StandardInput.Close()
        if (!$process.WaitForExit(10000)) { throw "$Name did not exit." }
        if ($process.ExitCode -ne 64 -or $stdout.Result.Length -or $stderr.Result -notmatch "usage: $Name\b") {
            throw "Expected $Name usage on stderr, empty MCP stdout and exit 64; got $($process.ExitCode)."
        }
    } finally {
        if (!$process.HasExited) { $process.Kill() }
        $process.Dispose()
    }
}

function Initialize-DesktopProfile {
    param([string] $Run)
    $seed = @{
        settings = @{ checkForUpdates = $false; userName = '測試 使用者' }
        autoChat = @{ enabled = $false; intervalMinutes = 120; dailyLimit = 2; firedDays = @{} }
        schedulesPaused = $true
        dailyOpening = @{ enabled = $false }
    }
    $seed.settings += Get-DesktopTestPrograms $Run
    $seed | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $Run 'app/data/state.json') -Encoding utf8NoBOM
}

function Test-DesktopHost {
    param([string] $Run, [string] $HostPath)
    Initialize-DesktopProfile $Run
    foreach ($expected in '測試 使用者', '重新開啟') {
        $session = Start-DesktopSession $Run $HostPath
        try {
            $look = Invoke-DesktopCall $session 'oldApp.look' @{root = $session.Root}
            if ($look.found -or $look.isUnfinished) { throw 'The smoke test profile was not isolated.' }
            Open-DesktopShell $session $expected
            if ($expected -eq '測試 使用者') {
                $null = Invoke-DesktopCall $session 'settings.setOwnerName' @{ value = '重新開啟' }
            }
            $quit = Invoke-DesktopCall $session 'quit' @{ force = $false }
            if ($quit['reason']) { throw 'Unexpected quit confirmation.' }
        } finally { Stop-DesktopSession $session }
    }
    if (!(Test-Path -LiteralPath (Join-Path $Run 'app/data/state.aesgcm') -PathType Leaf)) {
        throw 'Missing encrypted save after restart.'
    }
    return $session.Modules
}

function Test-DesktopWindow {
    param([string] $Run, [string] $Directory, [string] $HostPath)
    Initialize-DesktopProfile $Run
    $app = Join-Path $Directory 'AIROOM.exe'
    $profilePath = Join-Path $Run 'app'
    $info = New-DesktopProcessInfo $Run $app $HostPath @('--data', $profilePath)
    $process = [Diagnostics.Process]::Start($info)
    $child = $null
    try {
        $stopwatch = [Diagnostics.Stopwatch]::StartNew()
        do {
            Start-Sleep -Milliseconds 150
            $process.Refresh()
            if ($process.HasExited -or $stopwatch.Elapsed.TotalSeconds -gt 35) {
                throw 'The packaged window or test save did not open.'
            }
        } until ($process.MainWindowHandle -ne [IntPtr]::Zero -and (Test-Path -LiteralPath "$profilePath/data/state.aesgcm"))
        Start-Sleep -Seconds 2
        $children = @(Get-CimInstance -ClassName Win32_Process -Filter "ParentProcessId=$($process.Id) AND Name='airoom-host.exe'")
        if ($children.Count -ne 1 -or $children[0].ExecutablePath -ne $HostPath) {
            throw 'The window did not start exactly one packaged host.'
        }
        $child = [Diagnostics.Process]::GetProcessById($children[0].ProcessId)
        # Looking up a PID does not keep a handle. The host normally exits
        # before the UI, so keep its process object alive to read the exit code.
        $null = $child.SafeHandle
        if ($child.MainModule.FileName -ne $HostPath) { throw 'Unexpected host process.' }
        $desktopModules = @(Assert-DesktopLocalModules $process $Directory @('coreclr.dll'))
        $hostModules = @(Assert-DesktopLocalModules $child (Split-Path -Parent $HostPath) @('swiftCore.dll','Foundation.dll'))
        if (!$process.CloseMainWindow() -or !$process.WaitForExit(15000) -or $process.ExitCode -ne 0) {
            throw 'The packaged desktop did not shut down normally.'
        }
        if (!$child.WaitForExit(5000)) { throw 'The packaged host stayed open.' }
        if ($null -eq $child.ExitCode) { throw 'The packaged host exit code is unavailable.' }
        if ($child.ExitCode -ne 0) { throw "The packaged host exited with code $($child.ExitCode)." }
        if ((Test-Path -LiteralPath "$profilePath/app.log") -and
            (Select-String -LiteralPath "$profilePath/app.log" -Pattern 'host (Restarting|Failed)|核心中斷|fatal|unhandled' -Quiet)) {
            throw 'The app log reports a failure or an unexpected host restart.'
        }
        return @{
            desktop = $desktopModules; host = $hostModules; cleanExit = $true
            desktopExitCode = $process.ExitCode; hostExitCode = $child.ExitCode
        }
    } finally {
        if (!$process.HasExited) { $process.Kill() }
        if ($child) { $child.Dispose() }
        $process.Dispose()
    }
}
