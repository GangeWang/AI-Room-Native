# Static runtime notices and package-manager notices belong with the binaries.
# No downloads, UI or manual copying are needed at install time.
function Copy-DesktopNotices {
    param([string] $Root, [string] $SwiftScratch, [string] $Destination)
    Copy-Item -LiteralPath (Join-Path $Root 'LICENSE.md') -Destination $Destination
    $licenses = Join-Path $Destination 'Licenses'
    $null = [IO.Directory]::CreateDirectory($licenses)
    $art = Join-Path $Root 'macos/Sources/AIROOMNative/Resources/ARTWORK_NOTICE.txt'
    $bundled = Join-Path $Destination 'Assets/ARTWORK_NOTICE.txt'
    if ((Get-FileHash -LiteralPath $art).Hash -ne (Get-FileHash -LiteralPath $bundled).Hash) {
        throw 'The bundled artwork notice does not match its source.'
    }

    $sources = Join-Path $PSScriptRoot 'Notices/sources.json'
    $entries = Get-Content -LiteralPath $sources -Raw | ConvertFrom-Json -AsHashtable
    $runtime = Join-Path $licenses 'Runtime'
    $null = [IO.Directory]::CreateDirectory($runtime)
    foreach ($name in 'Swift','Foundation','FoundationICU','FoundationCorelibs','Dispatch','LLVM-compiler-rt',
                      'Unicode-ICU','BoringSSL','MSVC-Runtime','curl','Brotli','nghttp2','zlib') {
        $notice = $entries[$name]
        if (!$notice -or $notice.text -notmatch '^[a-zA-Z0-9-]+\.txt$') { throw "Missing runtime notice: $name" }
        $path = Join-Path $PSScriptRoot "Notices/$($notice.text)"
        if ((Get-FileHash -LiteralPath $path).Hash -ne $notice.textSHA256) { throw "Unexpected runtime notice: $name" }
        Copy-Item -LiteralPath $path -Destination $runtime
    }
    Copy-Item -LiteralPath $sources -Destination $runtime

    $pins = (Get-Content (Join-Path $Root 'Package.resolved') -Raw | ConvertFrom-Json -AsHashtable).pins
    foreach ($pin in $pins) {
        if ($pin.identity -notmatch '^[a-z0-9-]+$') { throw 'Invalid Swift package name.' }
        $checkout = Join-Path $SwiftScratch "checkouts/$($pin.identity)"
        if ($pin.identity -eq 'swift-crypto') {
            $hash = Get-Content -LiteralPath (Join-Path $checkout 'Sources/CCryptoBoringSSL/hash.txt') -Raw
            if ($hash -notmatch 'revision ([0-9a-f]{40})' -or !$entries.BoringSSL.url.Contains($Matches[1])) {
                throw 'Check the BoringSSL notice against the pinned swift-crypto checkout.'
            }
        }
        $source = Join-Path $checkout 'LICENSE.txt'
        $destinationFile = Join-Path $licenses "$($pin.identity).txt"
        if (Test-Path -LiteralPath $destinationFile) {
            # SwiftPM checkouts have read-only files. Two checks of the same
            # staging tree may verify them without changing their attributes.
            if ((Get-FileHash -LiteralPath $source).Hash -ne (Get-FileHash -LiteralPath $destinationFile).Hash) {
                throw "Unexpected existing Swift package notice: $($pin.identity)"
            }
        } else {
            Copy-Item -LiteralPath $source -Destination $destinationFile
        }
    }

    # Consume the restore graph for this publish, not whichever SDK is on PATH.
    $assets = Get-Content -LiteralPath (Join-Path $Root 'windows/AIROOMDesktop/obj/project.assets.json') -Raw | ConvertFrom-Json -AsHashtable
    $packages = @($assets.libraries.Values | Where-Object { $_.type -eq 'package' } | ForEach-Object { $_.path })
    $config = Get-Content -LiteralPath (Join-Path $Destination 'AIROOM.runtimeconfig.json') -Raw | ConvertFrom-Json -AsHashtable
    $framework = @($config.runtimeOptions.includedFrameworks | Where-Object { $_.name -eq 'Microsoft.NETCore.App' })
    if ($framework.Count -ne 1) { throw 'Expected a self-contained .NET publish.' }
    $packages += "microsoft.netcore.app.runtime.win-x64/$($framework[0].version)"
    foreach ($package in $packages) {
        # Only a build tool. The SDK license is included with the MSIX package.
        if ($package -match '^microsoft\.windows\.sdk\.buildtools/') { continue }
        if ($package -notmatch '^[a-z0-9_.-]+/\d+[a-z0-9_.+-]*$') { throw "Unexpected NuGet package: $package" }
        $folder = $assets.packageFolders.Keys | ForEach-Object { Join-Path $_ $package } |
            Where-Object { Test-Path -LiteralPath $_ -PathType Container } | Select-Object -First 1
        if (!$folder) { throw "Missing restored package $package" }
        $notices = @(Get-ChildItem -LiteralPath $folder -File |
            Where-Object { $_.Name -match '^(?:sdk_)?license(?:\.txt)?$|^(?:third-?party-?)?notices?\.txt$' })
        if (!($notices | Where-Object { $_.Name -match 'license' })) { throw "Missing license text for $package" }
        $target = Join-Path $licenses ('NuGet/' + $package.Replace('/', '-'))
        $null = [IO.Directory]::CreateDirectory($target)
        foreach ($file in $notices) { Copy-Item -LiteralPath $file.FullName -Destination $target }
    }
}
