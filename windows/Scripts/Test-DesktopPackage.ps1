#Requires -Version 7.4
<#
.SYNOPSIS
    Check a local AI Room x64 package with an isolated profile and Windows-only PATH.
.DESCRIPTION
    The default does not open any window. -Window also checks the actual WinUI
    launcher, child host, loaded module paths, normal close and the app log.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $Directory,
    [Parameter(Mandatory)][string] $ScratchPath,
    [switch] $Window
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/Packaging/Runtime.ps1"
. "$PSScriptRoot/Packaging/PackageFiles.ps1"
. "$PSScriptRoot/Packaging/IsolatedHost.ps1"
. "$PSScriptRoot/Packaging/Smoke.ps1"

$Directory = (Get-Item -LiteralPath $Directory).FullName
Assert-DesktopInventory $Directory
$run = New-DesktopSandbox $ScratchPath 'package'
Write-Host "Isolated profile: $run"
$hostPath = Join-Path $Directory 'host\airoom-host.exe'
$modules = @(Test-DesktopHost $run $hostPath)
foreach ($companion in 'airoom-command','airoom-body') {
    Test-DesktopCompanion $run $hostPath $companion
}

$result = [ordered]@{
    packageSHA256 = (Get-FileHash -LiteralPath (Join-Path $Directory 'package.json')).Hash
    hostModules = $modules
    reopened = $true
    companionUsage = @('airoom-command','airoom-body')
    desktop = if ($Window) {
        $ui = New-DesktopSandbox $ScratchPath 'window'
        Write-Host "Window profile: $ui"
        Test-DesktopWindow $ui $Directory $hostPath
    }
}
$result | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $run 'result.json') -Encoding utf8NoBOM
Write-Host "PASS x64 package and Windows-only PATH (WinUI=$([bool]$Window))"
