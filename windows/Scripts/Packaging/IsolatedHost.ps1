#Requires -Version 7.4
# Shared by the cutover rehearsal and the package smoke test. No options accept
# an existing user-data folder. Every invocation gets its own empty profile.
function New-DesktopSandbox {
    param([Parameter(Mandatory)][string] $ScratchPath, [string] $Name = 'test')
    if (!$IsWindows -or ![Environment]::Is64BitProcess) { throw 'Use x64 PowerShell on Windows.' }
    if ($Name -notmatch '^[a-zA-Z0-9._-]+$') { throw 'Invalid test name.' }
    $base = [IO.Path]::GetFullPath($ScratchPath, $PWD.Path)
    $run = Join-Path $base ("airoom-$Name-" + [Guid]::NewGuid().ToString('N').Substring(0, 12))
    $null = New-Item -Path $run -ItemType Directory -ErrorAction Stop
    foreach ($folder in 'USERPROFILE', 'LOCALAPPDATA', 'APPDATA', 'HOME', 'TMP', 'TEMP', 'app/data') {
        $null = [IO.Directory]::CreateDirectory((Join-Path $run $folder))
    }
    return $run
}

# Explicit nonexistent paths prevent account discovery from searching PATH or
# a vendor installation, even if the test runner itself has those programs.
function Get-DesktopTestPrograms {
    param([Parameter(Mandatory)][string] $Run)
    $folder = Join-Path $Run 'unavailable-cli'
    if (Test-Path -LiteralPath $folder) { throw 'The isolated CLI folder must not exist.' }
    $paths = @{}
    foreach ($name in 'claude','codex','deepseek','antigravity','zcode') {
        $paths[$name + 'Path'] = Join-Path $folder "$name.exe"
    }
    return $paths
}

function New-DesktopProcessInfo {
    param([string] $Run, [string] $Executable, [string] $HostPath, [string[]] $Arguments)
    $info = [Diagnostics.ProcessStartInfo]::new()
    $info.FileName = (Get-Item -LiteralPath $Executable).FullName
    $info.UseShellExecute = $false
    $info.WorkingDirectory = $Run
    $info.CreateNoWindow = $true
    foreach ($argument in $Arguments) { $info.ArgumentList.Add($argument) }
    # Do not forward the caller's credentials, overrides or developer PATH.
    $info.Environment.Clear()
    foreach ($name in 'SystemRoot','SystemDrive','windir','ComSpec','PATHEXT','PROCESSOR_ARCHITECTURE','NUMBER_OF_PROCESSORS') {
        $info.Environment[$name] = [Environment]::GetEnvironmentVariable($name)
    }
    $info.Environment['PATH'] = "$env:SystemRoot\System32;$env:SystemRoot"
    foreach ($name in 'USERPROFILE', 'LOCALAPPDATA', 'APPDATA', 'HOME', 'TMP', 'TEMP') {
        $info.Environment[$name] = Join-Path $Run $name
    }
    # Programs that use the drive and path separately must see the same
    # synthetic home as programs that read USERPROFILE.
    $profilePath = $info.Environment['USERPROFILE']
    $drive = [IO.Path]::GetPathRoot($profilePath).TrimEnd([IO.Path]::DirectorySeparatorChar)
    $info.Environment['HOMEDRIVE'] = $drive
    $info.Environment['HOMEPATH'] = $profilePath.Substring($drive.Length)
    $info.Environment['AIROOM_LIVE_CLI'] = '0'
    $info.Environment['AIROOM_LIVE_VTS'] = '0'
    $info.Environment['AIROOM_HOST_EXE'] = (Get-Item -LiteralPath $HostPath).FullName
    $info.Environment['DOTNET_MULTILEVEL_LOOKUP'] = '0'
    return $info
}

function Assert-DesktopLocalModules {
    param([Diagnostics.Process] $Process, [string] $Directory, [string[]] $Required)
    $Process.Refresh()
    $seen = @{}
    foreach ($module in $Process.Modules) {
        if ($module.ModuleName -match '^(?:swift|_?Foundation|BlocksRuntime|dispatch\.dll|msvcp140|vcruntime140|hostfxr\.dll|coreclr\.dll|Microsoft\.UI\.Xaml\.dll|Microsoft\.WindowsAppRuntime\.dll)') {
            if ((Split-Path -Parent $module.FileName) -ne $Directory) {
                throw "Runtime loaded from outside the package: $($module.FileName)"
            }
            $seen[$module.ModuleName] = $true
        }
    }
    foreach ($name in $Required) {
        if (!$seen.ContainsKey($name)) { throw "Expected the packaged process to load $name" }
    }
    return @($seen.Keys | Sort-Object)
}

function Read-DesktopLine {
    param($Session)
    $pending = $Session.Process.StandardOutput.ReadLineAsync()
    if (!$pending.Wait(15000)) { throw 'Host response timed out.' }
    $line = $pending.Result
    if (!$line) { throw 'The host ended before replying. Check the packaged runtime.' }
    $reply = $line | ConvertFrom-Json -AsHashtable -Depth 100
    if ($reply['view'] -eq 'shell' -and $reply['set']) {
        foreach ($name in $reply.set.Keys) { $Session.Shell[$name] = $reply.set[$name] }
    }
    return $reply
}

function Open-DesktopShell {
    param($Session, [string] $Owner)
    $null = Invoke-DesktopCall $Session 'start' @{ root = $Session.Root; protocol = 1 }
    $null = Invoke-DesktopCall $Session 'open' @{ view = 'shell'; key = '' }
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    while (!$Session.Shell['isLoaded']) {
        if ([DateTime]::UtcNow -gt $deadline) { throw 'Host has not loaded the test save.' }
        $null = Read-DesktopLine $Session
    }
    if ($Session.Shell['storage'] -ne 'saved') { throw 'Host could not open the test save for editing.' }
    if ($Owner -and $Session.Shell['ownerName'] -cne $Owner) { throw 'Unexpected owner in the shell.' }
}

function Stop-DesktopSession {
    param($Session)
    if (!$Session) { return }
    $process = $Session.Process
    try {
        if (!$process.HasExited) {
            $process.StandardInput.Close()
            if (!$process.WaitForExit(5000)) {
                $process.Kill()
                $process.WaitForExit()
                throw 'The isolated host did not stop after EOF.'
            }
        }
        if (!$Session.Interrupted -and $process.ExitCode) { throw "Host exited with code $($process.ExitCode)" }
    } finally { $process.Dispose() }
}

function Start-DesktopSession {
    param([string] $Run, [string] $HostPath)
    $root = Join-Path $Run 'app/data'
    $info = New-DesktopProcessInfo $Run $HostPath $HostPath @('--data', $root)
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardInputEncoding = $info.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
    $process = [Diagnostics.Process]::Start($info)
    $session = [pscustomobject]@{
        Process = $process
        Root = $root.Replace('\','/')
        Serial = 0
        Shell = @{}
        Steps = [Collections.Generic.List[string]]::new()
        Modules = @()
        Errors = $process.StandardError.ReadToEndAsync()
        Interrupted = $false
    }
    try {
        if ((Read-DesktopLine $session).hello.protocol -ne 1) { throw 'Unexpected host protocol.' }
        $session.Modules = @(Assert-DesktopLocalModules $process (Split-Path -Parent $info.FileName) @('swiftCore.dll','Foundation.dll'))
        return $session
    } catch {
        Stop-DesktopSession $session
        throw
    }
}

function Invoke-DesktopCall {
    param($Session, [string] $Call, [hashtable] $Parameters, [string] $ExpectedError, [switch] $Interrupt)
    $Session.Serial++
    $request = @{ id = $Session.Serial; call = $Call; with = $Parameters } | ConvertTo-Json -Compress -Depth 8
    $Session.Process.StandardInput.WriteLine($request)
    $Session.Process.StandardInput.Flush()
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    do {
        $reply = Read-DesktopLine $Session
        if ($reply['event'] -eq 'oldApp.step') {
            $Session.Steps.Add([string]$reply['with'])
            if ($Interrupt -and $reply['with'] -eq 'attachments') {
                # This process is ours, identified by the original process handle.
                $Session.Interrupted = $true
                $Session.Process.Kill()
                if (!$Session.Process.WaitForExit(5000)) { throw 'Interrupted host did not exit.' }
                return
            }
        }
        if ([DateTime]::UtcNow -gt $deadline) { throw "Missing response to $Call" }
    } until ($reply['id'] -eq $Session.Serial)
    if ($Interrupt) { throw 'The move was not interrupted at the expected step.' }
    if ($reply['error']) {
        if ($ExpectedError -and $reply.error.code -eq $ExpectedError) { return }
        throw "$Call refused with $($reply.error.code)"
    }
    if ($ExpectedError) { throw "$Call should have returned $ExpectedError" }
    if (!$reply.Contains('ok')) { throw "Malformed response to $Call" }
    return $reply['ok']
}
