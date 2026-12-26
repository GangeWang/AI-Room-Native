#Requires -Version 7.5
<#
.SYNOPSIS
    Rehearse upgrading three synthetic Windows data sets and reading the originals again.
.DESCRIPTION
    A Swift toolchain must not be needed at run time. The supplied host must have
    its DLLs beside it. -LegacyCore names a separately built, old AIROOMCore.dll.
    Omitting it performs independent byte and document checks only.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $HostPath,
    [Parameter(Mandatory)][string] $ScratchPath,
    [string] $LegacyCore
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/Packaging/IsolatedHost.ps1"
. "$PSScriptRoot/Packaging/LegacyFixture.ps1"
. "$PSScriptRoot/Packaging/Runtime.ps1"

$HostPath = (Get-Item -LiteralPath $HostPath).FullName
if ((Split-Path -Leaf $HostPath) -ne 'airoom-host.exe') { throw 'Only airoom-host.exe is supported.' }
Assert-DesktopX64 $HostPath
if ($LegacyCore) {
    $LegacyCore = (Get-Item -LiteralPath $LegacyCore).FullName
    if ((Split-Path -Leaf $LegacyCore) -ne 'AIROOMCore.dll') { throw 'Pass the old library, never the old app.' }
    $assembly = [Reflection.Assembly]::LoadFrom($LegacyCore)
    if ($assembly.Location -ne $LegacyCore) { throw 'Start a fresh PowerShell session for this legacy core.' }
}

function Assert-MigrationReport {
    param($Report, $Sample)
    foreach ($name in 'topics','messages','members','memories','rooms','roundtables','projects','schedules','memberFolders','deskCopies',
                      'projectCopies','backupsLeftBehind','unreadableAttachments') {
        if ($Report[$name] -ne 1) { throw "Unexpected $name count: $($Report[$name])" }
    }
    if (!$Report.paused -or $Report.attachments -ne $Sample.AttachmentCount -or $Report.missingAttachments -ne 0) {
        throw 'Wrong migration or attachment counts.'
    }
    $omitted = @('settings.vtsPath')
    if ($Sample.Version -ne 'main') { $omitted += 'liveStage.obs.captions' }
    if ($Sample.Version -eq 'pr111') {
        $omitted += 'roundtableTopics.peerReviews.withheldFiles','roundtableTopics.submissions.withheldFiles'
    }
    if (Compare-Object $omitted $Report.notCarried -CaseSensitive) { throw 'Unexpected list of fields left behind.' }
}

function Invoke-MigrationRehearsal {
    param([string] $Version, [switch] $Interrupt)
    $run = New-DesktopSandbox $ScratchPath $Version
    Write-Host "Synthetic data: $run"
    $sample = New-DesktopLegacySample $run $Version -WithExtraFiles:$Interrupt
    $original = Get-DesktopOriginalHashes $sample
    Assert-DesktopOriginal $sample $original -UseLegacyCore:([bool]$LegacyCore)
    $session = Start-DesktopSession $run $HostPath
    $target = @{ root = $session.Root }
    $open = @{ root = $session.Root; protocol = 1 }
    $destination = Join-Path $run 'app/data'
    $staged = Join-Path $destination '.from-old-app'
    try {
        $look = Invoke-DesktopCall $session 'oldApp.look' $target
        if (!$look.found -or !$look.isNew -or $look.isUnfinished) { throw 'Wrong initial migration state.' }
        if ($Interrupt) {
            Invoke-DesktopCall $session 'oldApp.bring' $target -Interrupt
            if (!(Test-Path -LiteralPath $staged) -or (Test-Path -LiteralPath "$destination/state.aesgcm")) {
                throw 'Interrupted move unexpectedly completed or left no staging area.'
            }
            Assert-DesktopOriginal $sample $original
        }
    } finally { Stop-DesktopSession $session }

    if ($Interrupt) {
        $session = Start-DesktopSession $run $HostPath
        try {
            $look = Invoke-DesktopCall $session 'oldApp.look' $target
            if (!$look.isUnfinished -or !$look.found) { throw 'The restarted host missed a partial move.' }
            Invoke-DesktopCall $session 'start' $open -ExpectedError 'moveUnfinished'
        } finally { Stop-DesktopSession $session }
        # Preserve the exact interrupted files without touching the user's Recycle
        # Bin. The injected-bin Swift test covers the app's own cleanup separately.
        [IO.Directory]::Move($staged, (Join-Path $run 'interrupted'))
    }

    $session = Start-DesktopSession $run $HostPath
    try {
        $report = Invoke-DesktopCall $session 'oldApp.bring' $target
        if (($session.Steps -join ',') -cne 'state,attachments,folders,checking') { throw 'Missing migration progress step.' }
        Assert-MigrationReport $report $sample
        Assert-DesktopOriginal $sample $original
        Assert-DesktopMigrated $sample $destination $sample.Owner
        if (Test-Path -LiteralPath $staged) { throw 'The completed move still looks unfinished.' }
        Open-DesktopShell $session $sample.Owner
        $null = Invoke-DesktopCall $session 'settings.setOwnerName' @{ value = '只在新版' }
        $quit = Invoke-DesktopCall $session 'quit' @{ force = $false }
        if ($quit['reason']) { throw 'Host reported unsaved changes.' }
    } finally { Stop-DesktopSession $session }

    $session = Start-DesktopSession $run $HostPath
    try {
        $look = Invoke-DesktopCall $session 'oldApp.look' $target
        if ($look.isNew -or $look.isUnfinished -or !$look.found) { throw 'Completed move was not recognized.' }
        Invoke-DesktopCall $session 'oldApp.bring' $target -ExpectedError 'folderHasData'
        Open-DesktopShell $session '只在新版'
        $null = Invoke-DesktopCall $session 'quit' @{ force = $false }
    } finally { Stop-DesktopSession $session }
    Assert-DesktopMigrated $sample $destination '只在新版'
    Assert-DesktopOriginal $sample $original -UseLegacyCore:([bool]$LegacyCore)
    $result = [ordered]@{
        fixture = $Version
        hostSHA256 = (Get-FileHash -LiteralPath $HostPath).Hash
        legacyCoreSHA256 = if ($LegacyCore) { (Get-FileHash -LiteralPath $LegacyCore).Hash }
        originalUnchanged = $true
        originalReadByOldCore = [bool]$LegacyCore
        interrupted = [bool]$Interrupt
        interruptedFilesPreserved = [bool]$Interrupt
        migrated = $report
        overwrittenOnRetry = $false
        verifiedNewEdit = $true
        modules = $session.Modules
    }
    $result | ConvertTo-Json -Depth 8 | Set-Content -Encoding utf8NoBOM -LiteralPath (Join-Path $run 'result.json')
    Write-Host "PASS $Version (interruption=$([bool]$Interrupt), legacy core=$([bool]$LegacyCore))"
}

foreach ($version in 'main','0.3.0','pr111') { Invoke-MigrationRehearsal $version }
Invoke-MigrationRehearsal 'main' -Interrupt
if (!$LegacyCore) { Write-Warning 'The old Core was not supplied. Rollback was verified against the original bytes and decoded data only.' }
