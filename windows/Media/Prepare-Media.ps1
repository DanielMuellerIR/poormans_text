[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $Destination,

    [Parameter(Mandatory = $true)]
    [ValidateSet('arm64', 'x64')]
    [string] $Architecture,

    [string] $DownloadCache
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Exitcodes werden auch dann hier behandelt, wenn die aufrufende Shell
# nichtnull Exitcodes normalerweise in PowerShell-Fehler umwandelt.
$PSNativeCommandUseErrorActionPreference = $false

if ($env:OS -ne 'Windows_NT') {
    throw 'Prepare-Media.ps1 requires a Windows build host.'
}

$Architecture = $Architecture.ToLowerInvariant()
$destinationPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$destinationPath = $destinationPath.TrimEnd([char[]] '\/')
$parent = [System.IO.Path]::GetDirectoryName($destinationPath)
if (!$parent -or ([System.IO.File]::Exists($destinationPath))) {
    throw 'Destination must name a local Media directory.'
}

$systemDirectory = Join-Path $env:SystemRoot 'System32'
$curl = Join-Path $systemDirectory 'curl.exe'
$tar = Join-Path $systemDirectory 'tar.exe'
$manifestPath = Join-Path $PSScriptRoot 'media-dependencies.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
if ($manifest.schemaVersion -ne 1) { throw 'Unsupported media dependency manifest.' }
$archives = $manifest.architectures.$Architecture

[void] [System.IO.Directory]::CreateDirectory($parent)
$work = Join-Path $parent ('.pmt-media-' + [Guid]::NewGuid().ToString('N'))
$payload = Join-Path $work 'payload'
[void] [System.IO.Directory]::CreateDirectory($payload)
$zstd = $null
$nativeZstd = $null

function Get-VerifiedDownload([string] $Url, [string] $SHA256, [string] $Target) {
    if ($SHA256 -notmatch '^[0-9a-f]{64}$') { throw 'Invalid dependency checksum.' }
    if ($DownloadCache) {
        $cache = [IO.Directory]::CreateDirectory($DownloadCache).FullName
        $cached = Join-Path $cache $SHA256
        if ([IO.File]::Exists($cached)) {
            [IO.File]::Copy($cached, $Target, $false)
            if ((Get-FileHash -LiteralPath $Target -Algorithm SHA256).Hash -ne $SHA256) {
                throw "Cached archive failed validation: $cached."
            }
            return
        }
    }
    $curlArguments = @(
        '--proto', '=https', '--proto-redir', '=https', '--fail', '--location', '--silent', '--show-error',
        '--connect-timeout', '10', '--retry', '1', '--max-time', '90', '--output', $Target
    )
    & $curl @curlArguments $Url
    if ($LASTEXITCODE -ne 0 -and $Url.StartsWith('https://repo.msys2.org/')) {
        & $curl @curlArguments ($Url.Replace('https://repo.msys2.org/', 'https://mirror.msys2.org/'))
    }
    if ($LASTEXITCODE -ne 0) { throw "Download failed for $Url." }
    $actual = (Get-FileHash -LiteralPath $Target -Algorithm SHA256).Hash
    if ($actual -ne $SHA256) { throw "SHA-256 mismatch for $Url." }
    if ($DownloadCache) {
        $temporary = "$cached.$([guid]::NewGuid().ToString('N')).tmp"
        try {
            [IO.File]::Copy($Target, $temporary, $false)
            try { [IO.File]::Move($temporary, $cached) }
            catch [IO.IOException] {
                if (![IO.File]::Exists($cached) -or (Get-FileHash -LiteralPath $cached).Hash -ne $SHA256) { throw }
            }
        } finally { [IO.File]::Delete($temporary) }
    }
}

function Get-SafeRelativePath([string] $PathValue) {
    # Dateinamen aus der Prüfsummenliste sind relativ zum jeweiligen Archiv.
    # Auch ein versehentlich falsch gepflegter Eintrag darf das Staging nicht verlassen.
    if (!$PathValue -or $PathValue -match '[:\\<>*?"|\x00-\x1f]' -or
        ($PathValue -split '/' | Where-Object { !$_.Length -or $_ -eq '.' -or $_ -eq '..' -or $_ -match '[. ]$' })) {
        throw "Unsafe media dependency path: $PathValue."
    }
    return $PathValue
}

function Install-VerifiedFile([string] $Source, [string] $RelativePath) {
    $target = Join-Path $payload (Get-SafeRelativePath $RelativePath)
    if (![System.IO.File]::Exists($Source)) { throw "Expected dependency file is missing: $RelativePath." }
    [void] [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($target))
    [System.IO.File]::Copy($Source, $target, $false)
}

function Get-ZstdExtractor {
    if (!$script:zstd) {
        # Einige Windows-Versionen liefern bsdtar ohne zstd. Der feste
        # x64-Entpacker läuft auf dem Buildhost und wird nicht ausgeliefert.
        $zip = Join-Path $work 'zstd.zip'
        $directory = Join-Path $work 'zstd'
        Get-VerifiedDownload 'https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-v1.5.7-win64.zip' `
            'acb4e8111511749dc7a3ebedca9b04190e37a17afeb73f55d4425dbf0b90fad9' $zip
        Expand-Archive -LiteralPath $zip -DestinationPath $directory
        $zstdFiles = @(Get-ChildItem -LiteralPath $directory -Filter 'zstd.exe' -File -Recurse)
        if ($zstdFiles.Count -ne 1) { throw 'The verified zstd archive has an unexpected layout.' }
        $script:zstd = $zstdFiles[0].FullName
    }
    return $script:zstd
}

function Expand-SelectedMembers([string] $InputArchive, [string] $Directory, [string[]] $Members, [string] $Kind) {
    $null = [System.IO.Directory]::CreateDirectory($Directory)
    if ($Kind -ne 'zstd') {
        & $tar -xf $InputArchive -C $Directory -- @Members
        if ($LASTEXITCODE -ne 0) { throw 'Extracting the verified dependency archive failed.' }
        return
    }

    if ($null -eq $script:nativeZstd) {
        & $tar -tf $InputArchive 2>$null | Out-Null
        $script:nativeZstd = $LASTEXITCODE -eq 0
    }
    if ($script:nativeZstd) {
        $readyArchive = $InputArchive
    } else {
        $decompressor = Get-ZstdExtractor
        $readyArchive = "$InputArchive.tar"
        & $decompressor -q -d $InputArchive -o $readyArchive
        if ($LASTEXITCODE -ne 0) { throw 'Decompressing the verified MSYS2 archive failed.' }
    }
    & $tar -xf $readyArchive -C $Directory -- @Members
    if ($LASTEXITCODE -ne 0) { throw 'Extracting the verified MSYS2 archive failed.' }
}

function Publish-Media {
    if (![System.IO.Directory]::Exists($destinationPath)) {
        [System.IO.Directory]::Move($payload, $destinationPath)
        return
    }

    $files = @(Get-ChildItem -LiteralPath $payload -Recurse -File)
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($payload.Length + 1)
        $target = Join-Path $destinationPath $relative
        if ([System.IO.Directory]::Exists($target) -or
            ([System.IO.File]::Exists($target) -and
             (Get-FileHash -LiteralPath $target).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash)) {
            throw "Media dependency conflicts with an existing file: $relative."
        }
    }
    foreach ($file in $files) {
        $relative = $file.FullName.Substring($payload.Length + 1)
        $target = Join-Path $destinationPath $relative
        if (![System.IO.File]::Exists($target)) {
            [void] [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($target))
            [System.IO.File]::Move($file.FullName, $target)
        }
    }
}

try {
    $position = 0
    foreach ($archive in $archives) {
        $position++
        $file = Join-Path $work ("archive-$position")
        $directory = Join-Path $work ("extract-$position")
        $members = @($archive.files.PSObject.Properties | ForEach-Object { Get-SafeRelativePath $_.Name })
        if ($members.Count -eq 0 -or $archive.archive -notin @('tar', 'zip', 'zstd')) {
            throw 'Invalid media archive inventory.'
        }
        Write-Verbose "Extracting $($archive.url)"
        Get-VerifiedDownload $archive.url $archive.sha256 $file
        Expand-SelectedMembers $file $directory $members $archive.archive
        foreach ($member in $members) {
            Install-VerifiedFile (Join-Path $directory $member) $archive.files.$member
        }
        Remove-Item -LiteralPath $file -Force
        Remove-Item -LiteralPath $directory -Recurse -Force
        if ([System.IO.File]::Exists("$file.tar")) { Remove-Item -LiteralPath "$file.tar" -Force }
    }

    foreach ($resource in $manifest.resources) {
        $file = Join-Path $work 'resource'
        Get-VerifiedDownload $resource.url $resource.sha256 $file
        Install-VerifiedFile $file $resource.destination
        Remove-Item -LiteralPath $file -Force
    }
    $licenseTexts = Join-Path $PSScriptRoot 'LicenseTexts'
    foreach ($license in (Get-ChildItem -LiteralPath $licenseTexts -File -Recurse)) {
        $relative = $license.FullName.Substring($licenseTexts.Length + 1).Replace([char]92, [char]47)
        Install-VerifiedFile $license.FullName "Licenses/MSYS2-Upstream/$relative"
    }
    $required = @(
        'pdfium.dll', 'qpdf.exe', 'tesseract.exe', 'tessdata/configs/tsv',
        'tessdata/deu.traineddata', 'tessdata/eng.traineddata', 'tessdata/osd.traineddata'
    )
    foreach ($name in $required) {
        if (![System.IO.File]::Exists((Join-Path $payload $name))) {
            throw "The prepared Media directory is missing $name."
        }
    }
    Install-VerifiedFile $manifestPath 'Licenses/media-dependencies.json'
    Install-VerifiedFile (Join-Path $PSScriptRoot 'THIRD-PARTY-NOTICES.md') 'Licenses/README.md'
    Publish-Media
    Write-Output "Prepared Windows media dependencies for $Architecture in $destinationPath."
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force
}
