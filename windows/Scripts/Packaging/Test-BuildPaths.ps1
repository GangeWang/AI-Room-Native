#Requires -Version 7.4
# Synthetic directory names only. The contents are byte strings, not executables.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
. "$PSScriptRoot/Runtime.ps1"

$root = 'Q:\fixture\src'
$long = '\\?\Q:\fixture\src'
$repo = 'E:\work\repo'
$cases = @(
    @($root, 'Q:\fixture\src\one.cpp', $true),
    @($root, 'Q:/fixture/SRC/one.cpp', $true),
    @($root, 'Q:\fixture/src\one.cpp', $true),
    @($root, 'Q:\\fixture\\src\\one.cpp', $true),
    @($root, 'Q:\fixture\src', $true),
    @($long, 'Q:/fixture/src/one.cpp', $true),
    @($long, '\\?\Q:\fixture\src\one.cpp', $true),
    @('Q:\工程\成品 測試', 'Q:\工程/成品 測試\檔案.swift', $true),
    @('Q:\fixture\Café', 'q:\fixture\CAFÉ\one.cpp', $true),
    @('Q:\fixture\李', 'Q:\fixture\杮\one.cpp', $false),
    @($root, 'Q:\fixture\src-backup\one.cpp', $false),
    @($root, 'Q:\fixture\src.pdb', $false),
    @($root, 'R:\fixture\src\one.cpp', $false),
    @($root, 'src\one.cpp', $false),
    @($root, '{"src":"Q:\\fixture\\src"}', $true),
    @($root, ($root + [char]9 + 'field'), $true),
    @($root, ($root + [char]10 + 'next'), $true),
    @($root, ($root + [char]13 + 'next'), $true),
    @($root, 'Q:\fixture\src-backup Q:\fixture\src\one.cpp', $true),
    @('\\?\UNC\server\share\src', '\\server\share\src\one.cpp', $true),
    @('\\server\share\src', '\\?\UNC\server\share\src\one.cpp', $true),
    @('\\.\Q:\fixture\src', 'Q:\fixture\src\one.cpp', $true),

    # These delimiters end the directory even when more text follows.
    @($repo, 'E:\work\repo;next', $true),
    @($repo, "'E:\work\repo'", $true),
    @($repo, '<p>E:\work\repo</p>', $true),
    @($repo, '(E:\work\repo)', $true),
    @($repo, 'E:\work\repo,other', $true),
    @($repo, '<E:\work\repo>', $true),
    @($repo, 'E:\work\repo|next', $true),

    # A space may belong to a sibling name. Plain prose is ambiguous too.
    @($repo, 'E:\work\repo-old\a', $false),
    @($repo, 'E:\work\repo2\a', $false),
    @($repo, 'E:\work\repo.pdb', $false),
    @($repo, 'E:\work\repo backup\a', $false),
    @($repo, 'root E:\work\repo built', $false),
    @($repo, 'E:\work\repo_1\a', $false),
    @($repo, 'E:\work\repo資料\a', $false),
    @($repo, 'E:\work\repo²\a', $false),
    @($repo, "E:\work\repo`u{0301}\a", $false),
    @($repo, "E:\work\repo`u{20000}\a", $false),
    @($repo, "E:\work\repo`u{1D7D8}\a", $false),
    @($repo, "E:\work\repo`u{E0100}\a", $false),
    @($repo, 'E:\work\report;E:\work\repo)', $true)
)
$file = [IO.Path]::GetTempFileName()
$checked = 0
try {
    foreach ($case in $cases) {
        $prefix, $path, $shouldBlock = $case
        foreach ($encoding in [Text.Encoding]::UTF8, [Text.Encoding]::Unicode) {
            foreach ($offset in 0..($encoding.GetByteCount('a') - 1)) {
                foreach ($suffix in ('', [string][char]0)) {
                    $sample = [byte[]]::new($offset) + $encoding.GetBytes($path + $suffix)
                    [IO.File]::WriteAllBytes($file, $sample)
                    $blocked = $false
                    try {
                        Assert-DesktopBuildPathsAbsent -Path $file -Directories @($prefix)
                    } catch {
                        if ($_.Exception.Message -notlike 'Build path embedded*' -or
                            $_.Exception.Message.Contains($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw }
                        $blocked = $true
                    }
                    if ($blocked -ne $shouldBlock) { throw "Unexpected result for case $checked ($($encoding.WebName), offset $offset)." }
                    $checked++
                }
            }
        }
    }
} finally {
    [IO.File]::Delete($file)
}
if ($checked -ne $cases.Count * 6) { throw 'Incomplete path check.' }
Write-Output "PASS $checked synthetic Release path checks"

$text = '    Name: .text (2E 74 65 78 74 00 00 00)'
$sectionCases = @(
    @{ lines = @($text, '    Name: .data'); exitCode = 0; valid = $true },
    @{ lines = @($text); exitCode = 1; valid = $false },
    @{ lines = @(); exitCode = 0; valid = $false },
    @{ lines = @('    Name: .text.extra'); exitCode = 0; valid = $false },
    @{ lines = @($text, '    Name: .debug_info'); exitCode = 0; valid = $false },
    @{ lines = @($text, '    Name: .zdebug_line'); exitCode = 0; valid = $false },
    @{ lines = @($text, '    Name: .debug$S'); exitCode = 0; valid = $false }
)
$index = 0
foreach ($case in $sectionCases) {
    $accepted = $true
    try {
        Assert-DesktopReleaseSections -Name 'sample.exe' -ReaderExit $case.exitCode -Sections $case.lines
    } catch {
        if ($_.Exception.Message -notlike 'Missing Release sections*') { throw }
        $accepted = $false
    }
    if ($accepted -ne $case.valid) { throw "Unexpected section check result at $index." }
    $index++
}
Write-Output "PASS $index synthetic Release section checks"
