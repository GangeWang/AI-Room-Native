#Requires -Version 7.4
<#
.SYNOPSIS
    Build and check the new Windows x64 desktop and its Swift companions locally.
.DESCRIPTION
    Pass a short, dedicated SwiftPM scratch path. Each run gets an empty output
    folder. No old app is built or launched. No GUI, install, signing or upload.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string] $ScratchPath,
    [string] $Destination = (Join-Path $PSScriptRoot '../dist'),
    [string] $SwiftRuntime,
    [string] $VCRuntime,
    [string] $NuGetSource,
    [ValidateRange(1, 128)][int] $Jobs = 6
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/Packaging/Runtime.ps1"
. "$PSScriptRoot/Packaging/Notices.ps1"
. "$PSScriptRoot/Packaging/PackageFiles.ps1"

if (!$IsWindows -or [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
    throw 'Use x64 PowerShell on Windows.'
}
$root = (Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path
$scratch = [IO.Path]::GetFullPath($ScratchPath, $PWD.Path)
$parent = [IO.Path]::GetFullPath($Destination, $PWD.Path)
$version = (Get-Content -LiteralPath "$root/VERSION" -Raw).Trim()
if ($version -notmatch '^\d+\.\d+\.\d+(?:[-+][a-z0-9.-]+)?$') { throw 'Unexpected VERSION.' }
$swiftDLLs = Get-DesktopSwiftRuntime $SwiftRuntime
$vcDLLs = Get-DesktopVCRuntime $VCRuntime
$tools = @('airoom-host', 'airoom-command', 'airoom-body')
$null = [IO.Directory]::CreateDirectory($scratch)
$swiftPaths = @('--package-path', $root, '--scratch-path', $scratch)
$build = $swiftPaths + @('--disable-automatic-resolution', '-c', 'release', '-j', "$Jobs")
# Release builds can still contain DWARF paths to the developer's Swift SDK.
# C and C++ can also embed __FILE__ in diagnostic strings outside DWARF.
$build += @('-debug-info-format', 'none')
foreach ($flag in "-ffile-prefix-map=$root=src", "-ffile-prefix-map=$scratch=build") {
    $build += @('-Xcc', $flag, '-Xcxx', $flag)
}

# A stale helper in a reused output directory cannot satisfy the product check.
$raw = & swift package @swiftPaths dump-package
if ($LASTEXITCODE) { throw 'SwiftPM could not read Package.swift.' }
$products = (($raw -join "`n") | ConvertFrom-Json -AsHashtable).products
foreach ($tool in $tools) {
    if (!($products | Where-Object { $_.name -ceq $tool -and $_.type.Contains('executable') })) {
        throw "No Windows executable product $tool in this checkout. No package was created."
    }
}

Push-Location -LiteralPath $root
try {
    foreach ($tool in $tools) {
        & swift build @build --product $tool
        if ($LASTEXITCODE) { throw "Swift build failed for $tool" }
    }
    $bin = & swift build @build --show-bin-path
    if ($LASTEXITCODE -or !$bin) { throw 'Swift product folder unknown.' }
    foreach ($tool in $tools) { Assert-DesktopX64 (Join-Path $bin "$tool.exe") }

    $label = "AI-Room-Native-$version-windows-x64"
    $work = Join-Path $parent ($label + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $work
    $app = Join-Path $work 'AIROOM'
    $publish = @(
        'publish', 'windows/AIROOMDesktop/AIROOMDesktop.csproj', '-c', 'Release', '-r', 'win-x64',
        '--self-contained', 'true', '-p:Platform=x64', '-p:WindowsAppSDKSelfContained=true',
        '-p:DefaultLanguage=zh-TW', '-p:DebugType=None', '-p:DebugSymbols=false', '-o', $app
    )
    if ($NuGetSource) { $publish += @('--source', $NuGetSource) }
    & dotnet @publish
    if ($LASTEXITCODE) { throw 'WinUI publish failed.' }

    $helpers = Join-Path $app 'host'
    $null = New-Item -ItemType Directory -Path $helpers
    $localPaths = @($root, $scratch, $parent, [IO.Path]::GetDirectoryName($root),
                    [Environment]::GetFolderPath('UserProfile')) | Where-Object { $_ }
    # Inspect our own published .NET files as well as the Swift executables.
    foreach ($name in 'AIROOM.exe', 'AIROOM.dll', 'AIROOMClient.dll', 'AIROOM.pri', 'AIROOM.deps.json', 'AIROOM.runtimeconfig.json') {
        Assert-DesktopBuildPathsAbsent -Path (Join-Path $app $name) -Directories $localPaths
    }
    foreach ($tool in $tools) {
        Copy-Item -LiteralPath (Join-Path $bin "$tool.exe") -Destination $helpers
        Assert-DesktopBuildPathsAbsent -Path (Join-Path $helpers "$tool.exe") -Directories $localPaths
    }
    Copy-DesktopSwiftRuntime $swiftDLLs $vcDLLs $helpers
    Copy-DesktopVCRuntime $vcDLLs $app
    Copy-DesktopNotices $root $scratch $app
    Copy-Item -LiteralPath "$PSScriptRoot/Packaging/Cutover.zh-Hant.md" -Destination $app
    Assert-DesktopPackageTree $app

    $inventory = [ordered]@{
        runtime = 'win-x64'
        version = $version
        swift = (& swift --version | Select-Object -First 1)
        dotnet = (& dotnet --version)
        vc = (Get-Item -LiteralPath "$vcDLLs/vcruntime140.dll").VersionInfo.FileVersion
        files = Get-DesktopFileHashes $app
    }
    $inventory | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$app/package.json" -Encoding utf8NoBOM
    & "$PSScriptRoot/Test-DesktopPackage.ps1" -Directory $app -ScratchPath "$work/checks"
    $archive = Join-Path $work "$label.zip"
    New-DesktopArchive $app $archive
    Write-Host "Verified local package: $archive"
    Write-Host "SHA-256: $archive.sha256"
    Write-Host 'Run Test-DesktopPackage.ps1 -Window separately to verify the WinUI window.'
} finally { Pop-Location }
