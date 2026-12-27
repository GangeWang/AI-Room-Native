# Portable package inventory. Hashes detect transfer/build errors; a local
# inventory does not replace signing and must not be used to trust a download.
function Get-DesktopFileHashes {
    param([string] $Directory)
    $items = [ordered]@{}
    foreach ($file in Get-ChildItem -LiteralPath $Directory -Recurse -Force | Sort-Object FullName) {
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Unexpected link in package: $($file.Name)" }
        if ($file.PSIsContainer) { continue }
        $key = [IO.Path]::GetRelativePath($Directory, $file.FullName).Replace('\','/')
        if ($key -eq 'package.json') { continue }
        $items[$key] = (Get-FileHash -Algorithm SHA256 -LiteralPath $file.FullName).Hash
    }
    return $items
}

function Assert-DesktopPackageTree {
    param([string] $Directory)
    $required = @(
        'AIROOM.exe','AIROOM.dll','AIROOMClient.dll','AIROOM.deps.json','AIROOM.runtimeconfig.json',
        'AIROOM.pri','Microsoft.UI.pri','Microsoft.UI.Xaml.Controls.pri',
        'coreclr.dll','hostfxr.dll','hostpolicy.dll','Microsoft.WindowsAppRuntime.dll','Microsoft.UI.Xaml.dll',
        'vcruntime140.dll','vcruntime140_1.dll','msvcp140.dll','Assets/airoom.ico','Assets/airoom.png',
        'Assets/ARTWORK_NOTICE.txt','LICENSE.md','Cutover.zh-Hant.md','Licenses/Runtime/sources.json','Licenses/Runtime/Swift.txt',
        'Licenses/Runtime/Unicode-ICU.txt','Licenses/Runtime/MSVC-Runtime.txt','Licenses/swift-crypto.txt',
        'host/airoom-host.exe','host/airoom-command.exe','host/airoom-body.exe',
        'host/swiftCore.dll','host/Foundation.dll','host/_FoundationICU.dll','host/vcruntime140.dll'
    )
    foreach ($name in $required) {
        $path = Join-Path $Directory $name
        if (!(Test-Path -LiteralPath $path -PathType Leaf) -or !(Get-Item -LiteralPath $path).Length) {
            throw "Missing or empty package file: $name"
        }
    }
    foreach ($file in Get-ChildItem -LiteralPath $Directory -Recurse -File -Filter '*.exe') {
        Assert-DesktopX64 $file.FullName
    }
    foreach ($file in Get-ChildItem -LiteralPath (Join-Path $Directory 'host') -File -Filter '*.dll') {
        Assert-DesktopX64 $file.FullName
    }
    $config = Get-Content -LiteralPath (Join-Path $Directory 'AIROOM.runtimeconfig.json') -Raw | ConvertFrom-Json -AsHashtable
    if ($config.runtimeOptions.includedFrameworks.name -notcontains 'Microsoft.NETCore.App') {
        throw 'The desktop runtime is not self-contained.'
    }
    $deps = Get-Content -LiteralPath (Join-Path $Directory 'AIROOM.deps.json') -Raw | ConvertFrom-Json -AsHashtable
    if (!$deps.runtimeTarget.name.EndsWith('/win-x64') -or @($deps.libraries.Keys -match '^AIROOM(Core|App|Body)/').Count) {
        throw 'Unexpected target or legacy dependency.'
    }
    foreach ($file in Get-ChildItem -LiteralPath $Directory -Recurse -Force -File) {
        if ($file.Name -match '^AIROOM(Core|App|Body)\.(exe|dll)$|^state\.(aesgcm|json)$|^key\.bin$|^device-key.*\.dpapi$') {
            throw "Legacy program or private data in package: $($file.Name)"
        }
    }
}

function Assert-DesktopInventory {
    param([string] $Directory)
    $record = Get-Content -LiteralPath (Join-Path $Directory 'package.json') -Raw | ConvertFrom-Json -AsHashtable
    if ($record.runtime -cne 'win-x64' -or $record.files -isnot [Collections.IDictionary]) { throw 'Bad inventory.' }
    $actual = Get-DesktopFileHashes $Directory
    if ($actual.Count -ne $record.files.Count) { throw 'Missing or extra files in package.' }
    foreach ($name in $actual.Keys) {
        if ($actual[$name] -ne $record.files[$name]) { throw "Wrong checksum for $name" }
    }
    Assert-DesktopPackageTree $Directory
}

function New-DesktopArchive {
    param([string] $Directory, [string] $OutputPath)
    $manifest = Join-Path $Directory 'package.json'
    $expected = (Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json -AsHashtable).files
    $expected['package.json'] = (Get-FileHash -LiteralPath $manifest).Hash
    $temporary = $OutputPath + '.partial'
    [IO.Compression.ZipFile]::CreateFromDirectory($Directory, $temporary, [IO.Compression.CompressionLevel]::Optimal, $true)
    $zip = [IO.Compression.ZipFile]::OpenRead($temporary)
    try {
        $prefix = (Split-Path -Leaf $Directory) + '/'
        foreach ($entry in $zip.Entries) {
            if (!$entry.FullName.StartsWith($prefix, [StringComparison]::Ordinal)) { throw 'Unexpected archive root.' }
            if (!$entry.Name) { continue }
            $name = $entry.FullName.Substring($prefix.Length)
            $stream = $entry.Open()
            try { $hash = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash } finally { $stream.Dispose() }
            if ($hash -ne $expected[$name]) { throw "Archive mismatch: $name" }
            $expected.Remove($name)
        }
        if ($expected.Count) { throw 'The zip is missing files.' }
    } finally { $zip.Dispose() }
    [IO.File]::Move($temporary, $OutputPath)
    $digest = (Get-FileHash -Algorithm SHA256 -LiteralPath $OutputPath).Hash
    "$digest  $(Split-Path -Leaf $OutputPath)" | Set-Content -Encoding ascii -LiteralPath "$OutputPath.sha256"
}
