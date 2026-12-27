#Requires -Version 7.5
# The only inputs are committed synthetic fixtures. Use .NET, independently of
# Swift, to prepare the encrypted old folder and check the new folder's bytes.
function Protect-DesktopSample {
    param([byte[]] $Bytes, [byte[]] $Key)
    $nonce = [Security.Cryptography.RandomNumberGenerator]::GetBytes(12)
    $body = [byte[]]::new($Bytes.Length)
    $tag = [byte[]]::new(16)
    $aes = [Security.Cryptography.AesGcm]::new($Key, 16)
    try { $aes.Encrypt($nonce, $Bytes, $body, $tag) } finally { $aes.Dispose() }
    $out = [IO.MemoryStream]::new()
    try {
        $out.Write([Text.Encoding]::ASCII.GetBytes("AIROOM1`n"))
        $out.Write($nonce)
        $out.Write($body)
        $out.Write($tag)
        return ,$out.ToArray()
    } finally { $out.Dispose() }
}

function Read-DesktopSample {
    param([string] $File, [byte[]] $Key)
    $sealed = [IO.File]::ReadAllBytes($File)
    if ($sealed.Length -lt 36 -or [Text.Encoding]::ASCII.GetString($sealed, 0, 8) -cne "AIROOM1`n") { throw 'Bad state header.' }
    $plain = [byte[]]::new($sealed.Length - 36)
    $aes = [Security.Cryptography.AesGcm]::new($Key, 16)
    try {
        $aes.Decrypt([byte[]]$sealed[8..19], [byte[]]$sealed[20..($sealed.Length - 17)], [byte[]]$sealed[-16..-1], $plain)
    } finally { $aes.Dispose() }
    return [Text.Encoding]::UTF8.GetString($plain)
}

function Get-DesktopSampleKey {
    param([string] $Path)
    $key = [Security.Cryptography.ProtectedData]::Unprotect([IO.File]::ReadAllBytes($Path), $null, 'CurrentUser')
    if ($key.Length -ne 32) { throw 'Bad synthetic key.' }
    return ,$key
}

function New-DesktopLegacySample {
    param([string] $Run, [ValidateSet('main','0.3.0','pr111')][string] $Version, [switch] $WithExtraFiles)
    $old = Join-Path $Run 'APPDATA/AIROOMNative'
    $desk = Join-Path $Run 'LOCALAPPDATA/AIROOMNative/desk'
    $topic = '11111111-2222-3333-4444-555555555555'
    $project = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
    $source = Join-Path $PSScriptRoot "../../Tests/AIROOMWindowsTests/Fixtures/old-$Version.json"
    $document = Get-Content -LiteralPath $source -Raw -Encoding utf8 | ConvertFrom-Json -AsHashtable -DateKind String
    $paths = Get-DesktopTestPrograms $Run
    foreach ($field in $paths.Keys) {
        $legacyField = if ($field -ceq 'zcodePath') { 'zCodePath' } else { $field }
        $document.settings[$legacyField] = $paths[$field]
    }
    $document.settings.checkForUpdates = $false
    $document.settings.userName = "搬移測試 $Version 🪟"
    $document.settings.workspacePath = Join-Path $Run 'work'
    $document.liveStage.speechEnabled = $false
    $document.liveStage.vtsEnabled = $false
    $document.liveStage.agentBodies = $false
    if ($document.liveStage['obs']) { $document.liveStage.obs.enabled = $false }
    # The owner left some schedules on. No 'start' until we independently verify
    # the migration has disabled all of them, including the daily opening.
    $text = ConvertTo-Json $document -Depth 100 -Compress
    $key = [Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
    foreach ($dir in "$old/attachments","$old/backups","$desk/members/claude/home","$desk/copies/$topic/work",
                     "$desk/copies/$topic/baseline","$old/flows/$project/tasks/$topic/work","$Run/work") {
        $null = [IO.Directory]::CreateDirectory($dir)
    }
    [IO.File]::WriteAllBytes("$old/key.bin", [Security.Cryptography.ProtectedData]::Protect($key, $null, 'CurrentUser'))
    [IO.File]::WriteAllBytes("$old/state.aesgcm", (Protect-DesktopSample ([Text.Encoding]::UTF8.GetBytes($text)) $key))
    [IO.File]::WriteAllBytes("$old/attachments/$topic.aesgcm", (Protect-DesktopSample ([Text.Encoding]::UTF8.GetBytes('附件')) $key))
    [IO.File]::WriteAllText("$old/attachments/$project.aesgcm", "AIROOM1`nbroken")
    [IO.File]::WriteAllText("$old/backups/AIROOM-backup-original.airoombackup", 'kept by the old app')
    [IO.File]::WriteAllText("$desk/members/claude/home/筆記.md", '會員筆記')
    [IO.File]::WriteAllText("$desk/copies/$topic/work/work.txt", '修改中')
    [IO.File]::WriteAllText("$desk/copies/$topic/baseline/work.txt", '修改前')
    [IO.File]::WriteAllText("$old/flows/$project/tasks/$topic/work/task.txt", '專案副本')
    if ($WithExtraFiles) {
        # Keep the attachments step long enough for a genuine interruption.
        $payload = Protect-DesktopSample ([byte[]]::new(2MB)) $key
        1..8 | ForEach-Object { [IO.File]::WriteAllBytes("$old/attachments/$([Guid]::NewGuid()).aesgcm", $payload) }
    }
    return [pscustomobject]@{
        Old = $old
        Desk = $desk
        Topic = $topic
        Project = $project
        Owner = $document.settings.userName
        Programs = $paths
        Version = $Version
        AttachmentCount = if ($WithExtraFiles) { 9 } else { 1 }
    }
}

function Get-DesktopOriginalHashes {
    param($Sample)
    $files = Get-ChildItem -LiteralPath $Sample.Old, $Sample.Desk -Recurse -Force -File | Sort-Object FullName
    return (($files | ForEach-Object { $_.FullName + ' ' + (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash }) -join "`n")
}

function Assert-DesktopOriginal {
    param($Sample, [string] $Hashes, [switch] $UseLegacyCore)
    if ((Get-DesktopOriginalHashes $Sample) -cne $Hashes) { throw 'At least one old file changed or disappeared.' }
    $key = Get-DesktopSampleKey "$($Sample.Old)/key.bin"
    $before = Read-DesktopSample "$($Sample.Old)/state.aesgcm" $key | ConvertFrom-Json -AsHashtable -DateKind String
    if ($before.settings.userName -cne $Sample.Owner -or !$before.schedules[0].enabled) { throw 'Old owner or schedule was overwritten.' }
    if ($UseLegacyCore) {
        # Always pass BOTH parameters. A default protector would search the real account.
        $protector = [AIROOMCore.DpapiStateProtector]::new($key)
        $store = [AIROOMCore.LocalStateStore]::new($Sample.Old, $protector)
        $old = $store.Load()
        if ($old.Settings.UserName -cne $Sample.Owner -or $old.Conversations[0].Draft -cne '合成Draft' -or
            !$old.Schedules[0].Enabled -or [Text.Encoding]::UTF8.GetString($store.LoadAttachment([Guid]$Sample.Topic)) -cne '附件') {
            throw 'The previous Windows core did not read back the original owner, draft, schedule and attachment.'
        }
        if ((Get-DesktopOriginalHashes $Sample) -cne $Hashes) { throw 'The rollback read changed the old folder.' }
    }
}

function Assert-DesktopMigrated {
    param($Sample, [string] $Destination, [string] $Owner)
    $stateKey = Get-DesktopSampleKey "$Destination/device-key.dpapi"
    $state = Read-DesktopSample "$Destination/state.aesgcm" $stateKey | ConvertFrom-Json -AsHashtable -DateKind String
    if ($state.settings.userName -cne $Owner -or $state.conversations[0].draft -cne '合成Draft' -or
        $state.conversations[0].messages[0].body -cne '合成Body' -or $state.members[0].name -cne '合成Name') {
        throw 'Migrated owner, member, message or draft mismatch.'
    }
    foreach ($field in $Sample.Programs.Keys) {
        if ($state.settings[$field] -cne $Sample.Programs[$field] -or
            (Test-Path -LiteralPath $Sample.Programs[$field])) {
            throw "Migration did not preserve the isolated CLI setting for $field."
        }
    }
    if ($state.settings.checkForUpdates -or $state.autoChat.enabled -or $state.dailyOpening.enabled -or
        !$state.schedules.Count -or @($state.schedules | Where-Object { $_.enabled }).Count) {
        throw 'Migration did not pause automatic activity. Refusing to start this profile.'
    }
    if ((Read-DesktopSample "$Destination/attachments/$($Sample.Topic).aesgcm" $stateKey) -cne '附件') {
        throw 'Attachment did not migrate intact.'
    }
    $topic = $Sample.Topic
    $project = $Sample.Project
    $files = @{
        'desk/members/claude/home/筆記.md' = '會員筆記'
        "desk/copies/$topic/baseline/work.txt" = '修改前'
        "desk/copies/$topic/work/work.txt" = '修改中'
        "flows/$project/tasks/$topic/work/task.txt" = '專案副本'
    }
    foreach ($file in $files.Keys) {
        if ([IO.File]::ReadAllText((Join-Path $Destination $file)) -cne $files[$file]) { throw "File mismatch: $file" }
    }
}
