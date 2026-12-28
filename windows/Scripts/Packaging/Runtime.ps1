#Requires -Version 7.4
# Private helpers for creating an app-local Windows x64 runtime. Never search PATH for
# individual DLLs: development machines have unrelated copies in Python, Git and VS.
function Assert-DesktopX64 {
    param([Parameter(Mandatory)][string] $Path)

    $stream = [IO.File]::OpenRead($Path)
    try {
        $image = [System.Reflection.PortableExecutable.PEReader]::new($stream)
        try {
            if ($image.PEHeaders.CoffHeader.Machine -ne [System.Reflection.PortableExecutable.Machine]::Amd64) {
                throw "Expected an x64 executable image at $Path"
            }
        } finally { $image.Dispose() }
    } finally { $stream.Dispose() }
}

function Assert-DesktopBuildPathsAbsent {
    param(
        [Parameter(Mandatory)][string] $Path,
        [Parameter(Mandatory)][string[]] $Directories
    )

    $prefixes = foreach ($directory in $Directories) {
        if ([string]::IsNullOrWhiteSpace($directory)) { continue }
        # A compiler can use the ordinary spelling of a long drive path.
        $plain = $directory.Replace('/', '\') -replace '^\\\\[?.]\\(?=[a-z]:\\)', ''
        $plain = $plain -replace '^\\\\[?.]\\UNC\\', '\\'
        $full = [IO.Path]::GetFullPath($plain)
        if ($full -ne [IO.Path]::GetPathRoot($full)) {
            $full.TrimEnd('\').Replace('\\', '\')
        }
    }
    # Wide strings in an executable can start on either byte boundary.
    # Fold case on decoded characters, never on the bytes of a UTF-16 name.
    $bytes = [IO.File]::ReadAllBytes($Path)
    $comparison = [StringComparison]::OrdinalIgnoreCase
    # Preserve longer sibling names, including ones such as "repo backup".
    [char[]] $nameExtras = '_.- '
    foreach ($encoding in [Text.Encoding]::UTF8, [Text.Encoding]::Unicode) {
        foreach ($offset in 0..($encoding.GetByteCount('a') - 1)) {
            if ($offset -ge $bytes.Length) { continue }
            $text = $encoding.GetString($bytes, $offset, $bytes.Length - $offset).Replace('/', '\')
            while ($text.Contains('\\')) { $text = $text.Replace('\\', '\') }
            foreach ($prefix in $prefixes) {
                $at = $text.IndexOf($prefix, $comparison)
                while ($at -ge 0) {
                    $end = $at + $prefix.Length
                    # Passing the whole file through PowerShell is costly on every match.
                    # Two UTF-16 code units cover even a surrogate pair.
                    if ($end -eq $text.Length -or
                        ($text[$end] -notin $nameExtras -and
                         [char]::GetUnicodeCategory(
                             $text.Substring($end, [Math]::Min(2, $text.Length - $end)), 0) -notmatch '(Letter|Number|Mark)$')) {
                        throw "Build path embedded in $([IO.Path]::GetFileName($Path)). Check the Release build flags."
                    }
                    # A sibling such as src-backup must not hide a later match.
                    $at = $text.IndexOf($prefix, $at + 1, $comparison)
                }
            }
        }
    }
}

function Assert-DesktopReleaseSections {
    param(
        [Parameter(Mandatory)][string] $Name,
        [Parameter(Mandatory)][int] $ReaderExit,
        [string[]] $Sections
    )

    # llvm-readobj prints the section name followed by a space and its bytes.
    if ($ReaderExit -ne 0 -or !($Sections -match '^\s*Name:\s+\.text(?:\s|$)') -or
        ($Sections -match '^\s*Name:\s+\.z?debug(?:[_$]|\s|$)')) {
        throw "Missing Release sections or unexpected debug data in $Name."
    }
}

function Get-DesktopVCRuntime {
    param([string] $Directory)

    if (!$Directory) {
        $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
        if (!(Test-Path -LiteralPath $vswhere -PathType Leaf)) { throw 'Specify -VCRuntime with the x64 Microsoft.VC143.CRT directory.' }
        $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if ($LASTEXITCODE -or !$vs) { throw 'No Visual Studio C++ tools. Specify -VCRuntime explicitly.' }
        $Directory = Get-ChildItem -LiteralPath (Join-Path $vs 'VC/Redist/MSVC') -Directory |
            Where-Object { $_.Name -match '^14\.\d+\.\d+$' } |
            Sort-Object { [Version]$_.Name } -Descending |
            ForEach-Object { Join-Path $_.FullName 'x64/Microsoft.VC143.CRT' } |
            Where-Object { Test-Path -LiteralPath $_ -PathType Container } | Select-Object -First 1
    }
    if (!$Directory) { throw 'Missing the x64 VC143 redistributable runtime.' }
    $directoryPath = (Get-Item -LiteralPath $Directory).FullName
    foreach ($name in 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
        Assert-DesktopX64 (Join-Path $directoryPath $name)
    }
    return $directoryPath
}

function Get-DesktopSwiftRuntime {
    param([string] $Directory)
    if (!$Directory) { $Directory = Split-Path -Parent (Get-Command swiftCore.dll -CommandType Application).Source }
    $directoryPath = (Get-Item -LiteralPath $Directory).FullName
    Assert-DesktopX64 (Join-Path $directoryPath 'swiftCore.dll')
    return $directoryPath
}

function Copy-DesktopVCRuntime {
    param([string] $VCRuntime, [string] $Destination)
    # Copy the VS redistributable CRT set for the WinUI process. Do not copy a
    # system DLL, development runtime or Windows SDK binaries from System32.
    foreach ($file in Get-ChildItem -LiteralPath $VCRuntime -File -Filter '*.dll') {
        if ($file.Name -notmatch '^(?:vcruntime140|msvcp140|vccorlib140|concrt140)(?:_\w+)?\.dll$') {
            throw "Unexpected VC redistributable $($file.Name)"
        }
        Assert-DesktopX64 $file.FullName
        Copy-Item -LiteralPath $file.FullName -Destination $Destination -ErrorAction Stop
    }
}

function Copy-DesktopSwiftRuntime {
    param([string] $SwiftRuntime, [string] $VCRuntime, [string] $Destination)
    $reader = (Get-Command llvm-readobj.exe -CommandType Application).Source
    # A developer machine may have additional redistributables in System32.
    # Never count those as Windows components when deciding what can be omitted.
    $system = @('advapi32','bcrypt','crypt32','dbghelp','iphlpapi','kernel32','normaliz','ole32','secur32',
                'shell32','shlwapi','user32','userenv','winmm','ws2_32','oleaut32','combase','windowscodecs',
                'shcore','ntdll','gdi32','gdiplus','winhttp','d2d1','dwrite','d3d11','dxgi','msvcrt','ucrtbase')
    $queue = [Collections.Generic.Queue[string]]::new()
    $known = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($file in Get-ChildItem -LiteralPath $Destination -File -Filter '*.exe') {
        Assert-DesktopX64 $file.FullName
        # Scan only the app's three executables, before copying vendor DLLs.
        $sections = & $reader --sections $file.FullName
        Assert-DesktopReleaseSections -Name $file.Name -ReaderExit $LASTEXITCODE -Sections $sections
        $queue.Enqueue($file.FullName)
    }
    if (!$queue.Count) { throw 'No Swift executables to inspect.' }
    # Follow normal and delay-load PE imports. FoundationNetworking can bring in
    # _FoundationICU without the executable mentioning it directly.
    while ($queue.Count) {
        $path = $queue.Dequeue()
        $table = & $reader --coff-imports $path
        if ($LASTEXITCODE) { throw "PE import scan failed for $path" }
        foreach ($row in $table) {
            if ($row -notmatch '^\s+Name: (.+\.dll)$') { continue }
            $name = $Matches[1]
            if ($name -notmatch '^[a-z0-9_+.-]+\.dll$') { throw "Invalid DLL name $name" }
            if (!$known.Add($name)) { continue }
            if ($name -match '^(?:api|ext)-ms-win-') { continue }
            if ($name -match '^(?:vcruntime|msvcp|vccorlib|concrt)\d+') {
                $source = Join-Path $VCRuntime $name
            } elseif ($name -match '^(?:swift|_?Foundation|dispatch|BlocksRuntime)' -or
                      (Test-Path -LiteralPath (Join-Path $SwiftRuntime $name) -PathType Leaf)) {
                $source = Join-Path $SwiftRuntime $name
            } elseif ([IO.Path]::GetFileNameWithoutExtension($name) -in $system -and
                      (Test-Path -LiteralPath (Join-Path ([Environment]::SystemDirectory) $name) -PathType Leaf)) {
                # Only the dependencies supplied by Windows are intentionally external.
                continue
            } else { throw "Unresolved dependency $name required by $path" }

            if (!(Test-Path -LiteralPath $source -PathType Leaf)) { throw "Missing runtime DLL $source required by $path" }
            Assert-DesktopX64 $source
            $target = Join-Path $Destination $name
            Copy-Item -LiteralPath $source -Destination $target -ErrorAction Stop
            $queue.Enqueue($target)
        }
    }
    if (!$known.Contains('swiftCore.dll')) { throw 'No Swift runtime dependency was found.' }
}
