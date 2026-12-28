# Erstellt lokale, unsignierte Windows-Pakete. Kein Upload und keine Installation.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('arm64','x64')][string]$Architecture,
    [string]$SwiftRuntime,
    [string]$BuildDirectory,
    [string]$Destination,
    [switch]$SkipBuild
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if (!$BuildDirectory) { $BuildDirectory = Join-Path $PSScriptRoot '.build\windows' }
$build = [IO.Path]::GetFullPath((Join-Path $BuildDirectory $Architecture))
if (!$Destination) { $Destination = Join-Path $build 'packages' }
$Destination = [IO.Path]::GetFullPath($Destination)
$versionText = Get-Content -Raw -LiteralPath (Join-Path $PSScriptRoot 'Sources\PoorMansTextCore\ProductInfo.swift')
if ($versionText -notmatch 'static let version = "([0-9]+\.[0-9]+\.[0-9]+)"') { throw 'Invalid product version.' }
$version = $Matches[1]
$baseName = "Poor-Mans-Text-$version-windows-$Architecture"
$targetMachine = if ($Architecture -eq 'arm64') { 0xAA64 } else { 0x8664 }
$swiftArch = if ($Architecture -eq 'arm64') { 'aarch64' } else { 'x86_64' }
function Read-Machine([string]$Path) {
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        if ($reader.ReadUInt16() -ne 0x5a4d) { throw "Invalid DOS header: $Path" }
        $reader.BaseStream.Position = 60
        $reader.BaseStream.Position = $reader.ReadUInt32()
        if ($reader.ReadUInt32() -ne 0x4550) { throw "Invalid PE header: $Path" }
        return $reader.ReadUInt16()
    } finally { $reader.Dispose() }
}
function Assert-Machine([string]$Path) {
    if ((Read-Machine $Path) -ne $targetMachine) { throw "Expected $Architecture binary: $Path" }
}
function Get-CheckedFile([string]$Url, [string]$Hash, [string]$Name) {
    $folder = Join-Path $build 'downloads'
    [void][IO.Directory]::CreateDirectory($folder)
    $file = Join-Path $folder $Name
    if (!(Test-Path -LiteralPath $file)) {
        $partial = "$file.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            & curl.exe --proto '=https' --proto-redir '=https' --location --fail --silent --show-error --retry 2 --output $partial $Url
            if ($LASTEXITCODE -ne 0 -or (Get-FileHash -LiteralPath $partial).Hash -ne $Hash) { throw "Invalid download: $Url" }
            [IO.File]::Move($partial, $file)
        } finally { if (Test-Path -LiteralPath $partial) { [IO.File]::Delete($partial) } }
    }
    if ((Get-FileHash -LiteralPath $file).Hash -ne $Hash) { throw "Checksum mismatch: $file" }
    return $file
}
function Copy-Licenses([string]$Source, [string]$Component) {
    $items = @(Get-ChildItem -LiteralPath $Source -File | Where-Object Name -Match '^(license|licence|copying|notice|copyright|third-party-notices)([.-]|$)')
    if (!$items.Count) { throw "No license found for $Component." }
    $folder = Join-Path $licenses $Component
    [void][IO.Directory]::CreateDirectory($folder)
    foreach ($item in $items) { [IO.File]::Copy($item.FullName, (Join-Path $folder $item.Name)) }
}
function Add-SharedMediaRuntime([string]$Source, [string]$Bundle) {
    $files = [Collections.Generic.List[string]]::new()
    $savedBytes = 0L
    foreach ($file in (Get-ChildItem -LiteralPath $Source -Recurse -File)) {
        $name = $file.FullName.Substring($Source.Length + 1)
        $target = Join-Path $Bundle $name
        if ([IO.File]::Exists($target)) {
            if ($file.Length -ne [IO.FileInfo]::new($target).Length -or
                (Get-FileHash -LiteralPath $file.FullName).Hash -ne (Get-FileHash -LiteralPath $target).Hash) {
                throw "App and Media publish different files at the same path: $name"
            }
            $savedBytes += $file.Length
        } else {
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
            [IO.File]::Copy($file.FullName, $target)
        }
        $files.Add($name.Replace('\','/'))
    }
    Write-Verbose "Shared .NET runtime: $savedBytes duplicate bytes omitted."
    return ,$files
}
function Write-PortableZip([string]$Root, [string]$Zip) {
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::Open($Zip, [IO.Compression.ZipArchiveMode]::Create)
    try {
        [string[]]$paths = [IO.Directory]::GetFiles($Root, '*', [IO.SearchOption]::AllDirectories)
        [array]::Sort($paths, [StringComparer]::Ordinal)
        foreach ($file in $paths) {
            $name = $file.Substring($Root.Length + 1).Replace('\','/')
            $entry = $archive.CreateEntry($name, [IO.Compression.CompressionLevel]::Optimal)
            $entry.LastWriteTime = [DateTimeOffset]::new(2000,1,1,0,0,0,[TimeSpan]::Zero)
            $source = [IO.File]::OpenRead($file)
            try {
                $destinationStream = $entry.Open()
                try { $source.CopyTo($destinationStream) } finally { $destinationStream.Dispose() }
            } finally { $source.Dispose() }
        }
    } finally { $archive.Dispose() }
}

if (!$SkipBuild) {
    & (Join-Path $PSScriptRoot 'build-windows.ps1') -Architecture $Architecture -Configuration release -BuildDirectory $BuildDirectory
}
$swift = Join-Path $build "swift\out\Products\Release-windows-$swiftArch\poormans-text.exe"
Assert-Machine $swift
$published = Join-Path $build 'publish\release'
$work = Join-Path $build ("package-" + [Guid]::NewGuid().ToString('N'))
$bundle = Join-Path $work 'bundle'
$media = Join-Path $bundle 'Media'
$licenses = Join-Path $bundle 'Licenses'
[void][IO.Directory]::CreateDirectory($Destination)
$packageDirectory = Join-Path $Destination $baseName
if (Test-Path -LiteralPath $packageDirectory) { throw "Package already exists: $packageDirectory" }
[void][IO.Directory]::CreateDirectory($work)
try {
    if (!$SwiftRuntime) {
        $swiftRoot = Join-Path $env:LOCALAPPDATA 'Programs\Swift'
        $defaultRuntime = Join-Path $swiftRoot 'Runtimes\6.4.4\usr\bin'
        if ((Test-Path -LiteralPath "$defaultRuntime\swiftCore.dll") -and
            (Read-Machine "$defaultRuntime\swiftCore.dll") -eq $targetMachine) {
            $SwiftRuntime = $defaultRuntime
        } else {
            $platform = if ($Architecture -eq 'arm64') { 'arm64' } else { 'amd64' }
            $modules = @(Get-ChildItem -LiteralPath $swiftRoot -File -Recurse -Filter "rtl.shared.$platform.msm" |
                Where-Object { $_.FullName.Contains('6.4.4') })
            if ($modules.Count -ne 1) { throw 'Specify -SwiftRuntime with the target Swift 6.4.4 binary directory.' }
            $SwiftRuntime = Join-Path $work 'SwiftRuntime'
            $helper = Join-Path $work 'SwiftRedist'
            & dotnet.exe build (Join-Path $PSScriptRoot 'windows\Runtime\SwiftRedist.csproj') -c Release --artifacts-path (Join-Path $work 'dotnet') -o $helper
            if ($LASTEXITCODE) { throw 'Swift runtime extractor build failed.' }
            & dotnet.exe (Join-Path $helper 'SwiftRedist.dll') $modules[0].FullName $SwiftRuntime
            if ($LASTEXITCODE) { throw 'Swift runtime extraction failed.' }
        }
    }
    Assert-Machine (Join-Path $SwiftRuntime 'swiftCore.dll')
    Copy-Item -LiteralPath (Join-Path $published 'App') -Destination $bundle -Recurse
    $mediaRuntime = Add-SharedMediaRuntime (Join-Path $published 'Media') $bundle
    Copy-Item -LiteralPath $swift -Destination $bundle
    Assert-Machine (Join-Path $bundle 'PoorMansText.exe')
    Assert-Machine (Join-Path $bundle 'pmt-media.exe')
    foreach ($file in (Get-ChildItem -LiteralPath $SwiftRuntime -Filter '*.dll' -File)) {
        # Die ARM64-Toolchain 6.4.4 legt auch diese reine x64-Ergänzung
        # neben die nativen VC-Laufzeiten. Kein x64-Modul ins ARM64-App-Verzeichnis übernehmen.
        if ($Architecture -eq 'arm64' -and $file.Name -ieq 'vcruntime140_1.dll' -and
            (Read-Machine $file.FullName) -eq 0x8664) { continue }
        Assert-Machine $file.FullName
        [IO.File]::Copy($file.FullName, (Join-Path $bundle $file.Name))
    }
    $word = [IO.Directory]::CreateDirectory((Join-Path $bundle 'Word')).FullName
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Sources\PoorMansTextCore\LinuxBackends\legacy_doc.py') -Destination $word
    & (Join-Path $PSScriptRoot 'windows\Media\Prepare-Media.ps1') -Architecture $Architecture -Destination $media -DownloadCache (Join-Path $BuildDirectory 'downloads\media')
    foreach ($binary in 'tesseract.exe','qpdf.exe','pdfium.dll') { Assert-Machine (Join-Path $media $binary) }
    # Der Swift-Prozess braucht die C++-Laufzeit auch ohne PATH oder installierte Build Tools.
    foreach ($item in (Get-ChildItem -LiteralPath $media -File | Where-Object Name -Match '^(msvcp|vcruntime|concrt)14.*\.dll$')) {
        $to = Join-Path $bundle $item.Name
        if (!(Test-Path -LiteralPath $to)) { [IO.File]::Copy($item.FullName, $to) }
    }
    # PDFium behält seine eigenen VC-DLLs neben den übrigen nativen
    # Medienwerkzeugen. Gleichnamige Swift-DLLs können eine andere Version haben.
    $mediaRuntime.Add('Media/pdfium.dll')
    foreach ($item in (Get-ChildItem -LiteralPath $media -File | Where-Object Name -Match '^(msvcp|vcruntime|concrt)14.*\.dll$')) {
        $mediaRuntime.Add('Media/' + $item.Name)
    }
    $mediaRuntime.Sort([StringComparer]::Ordinal)
    $inventory = ConvertTo-Json -InputObject ($mediaRuntime.ToArray()) -Compress
    [IO.File]::WriteAllText((Join-Path $bundle 'pmt-media.runtime-files.json'), $inventory)
    $archive = Get-CheckedFile 'https://github.com/jgm/pandoc/releases/download/3.15/pandoc-3.15-windows-x86_64.zip' 'e2a4ef90759932b574f4e4afcf624b7f8b9b14cbba8744e86266a9096d351247' 'pandoc-3.15.zip'
    Expand-Archive -LiteralPath $archive -DestinationPath (Join-Path $work 'pandoc')
    [IO.Directory]::Move((Join-Path $work 'pandoc\pandoc-3.15'), (Join-Path $bundle 'Pandoc'))
    if ((Read-Machine (Join-Path $bundle 'Pandoc\pandoc.exe')) -ne 0x8664) { throw 'Unexpected Pandoc architecture.' }

    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'LICENSE') -Destination $bundle
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'windows\README.md') -Destination $bundle
    [void][IO.Directory]::CreateDirectory($licenses)
    foreach ($package in 'swift-markdown','swift-cmark','swift-asn1','swift-crypto') {
        Copy-Licenses (Join-Path $build "swift\checkouts\$package") $package
    }
    Copy-Licenses (Join-Path $build 'zlib-1.4') 'zlib'
    $nuget = if ($env:NUGET_PACKAGES) { $env:NUGET_PACKAGES } else { Join-Path $env:USERPROFILE '.nuget\packages' }
    Copy-Licenses (Join-Path $nuget 'microsoft.web.webview2\1.0.4443.33') 'WebView2'
    foreach ($entry in @(
        @('swiftlang/swift/swift-6.4.4-RELEASE/LICENSE.txt','770af8291f708538d8ff885a0bbc4e045cd700531741c4f99528d435c14d7f55','Swift.txt'),
        @('swiftlang/swift-corelibs-foundation/swift-6.4.4-RELEASE/LICENSE','0ca84095d1de77cad1a866ebbad28f8db98a0826c6055d92b0608c5baa1643e2','Foundation.txt'),
        @('dotnet/runtime/v10.0.0/LICENSE.TXT','cfc21f5e8bd655ae997eec916138b707b1d290b83272c02a95c9f821b8c87310','dotnet.txt'),
        @('dotnet/runtime/v10.0.0/THIRD-PARTY-NOTICES.TXT','66f1d4e44973185519bb4aa8a9718eb22fc7af2cc532e3ae9cfc4c127ee7fc54','dotnet-notices.txt')
    )) {
        $file = Get-CheckedFile ("https://raw.githubusercontent.com/" + $entry[0]) $entry[1] $entry[2]
        Copy-Item -LiteralPath $file -Destination $licenses
    }

    $zip = Join-Path $work "$baseName.zip"
    Write-PortableZip $bundle $zip
    $setup = Join-Path $work 'setup'
    & dotnet.exe publish (Join-Path $PSScriptRoot 'windows\Setup\PoorMansText.Setup.csproj') -c Release -r "win-$Architecture" --self-contained true "-p:PayloadZip=$zip" "-p:ProductVersion=$version" --artifacts-path (Join-Path $work 'dotnet') -o $setup
    if ($LASTEXITCODE) { throw 'Setup build failed.' }
    $installer = Join-Path $setup 'PoorMansText.Setup.exe'
    Assert-Machine $installer
    $namedInstaller = Join-Path $work "$baseName-Setup.exe"
    [IO.File]::Move($installer, $namedInstaller)
    $hashes = foreach ($file in $zip, $namedInstaller) {
        (Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant() + '  ' + [IO.Path]::GetFileName($file)
    }
    $sumFile = Join-Path $work "$baseName.sha256"
    # LF, damit auch shasum auf macOS die Dateinamen unverändert erkennt.
    [IO.File]::WriteAllText($sumFile, ($hashes -join "`n") + "`n", [Text.Encoding]::ASCII)
    # Erst auf dem Zielvolume fertigstellen. Ein einziger Rename
    # veröffentlicht ZIP, Setup und Prüfsummen zusammen, auch wenn dort
    # schon eine andere Version oder Architektur liegt.
    $pending = Join-Path $Destination ('.pmt-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($pending)
    try {
        foreach ($file in $zip, $namedInstaller, $sumFile) {
            $name = [IO.Path]::GetFileName($file)
            $staged = Join-Path $pending $name
            [IO.File]::Copy($file, $staged)
            if ((Get-FileHash -LiteralPath $staged).Hash -ne (Get-FileHash -LiteralPath $file).Hash) {
                throw "Copy failed: $name"
            }
        }
        [IO.Directory]::Move($pending, $packageDirectory)
    } catch {
        if (Test-Path -LiteralPath $pending) { Remove-Item -LiteralPath $pending -Recurse -Force }
        throw
    }
    Write-Verbose "Package directory: $packageDirectory"
    Write-Output $hashes
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
