# Baut die lokale CLI und die Desktop-Komponenten. Keine Installation oder Veröffentlichung.
[CmdletBinding()]
param(
    [ValidateSet('arm64','x64')][string]$Architecture = 'arm64',
    [ValidateSet('debug','release')][string]$Configuration = 'release',
    [string]$BuildDirectory,
    [switch]$Test,
    [switch]$CliOnly
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (!$BuildDirectory) { $BuildDirectory = Join-Path $PSScriptRoot '.build\windows' }
$build = [IO.Path]::GetFullPath((Join-Path $BuildDirectory $Architecture))
$source = $PSScriptRoot
$swiftArch = if ($Architecture -eq 'arm64') { 'aarch64' } else { 'x86_64' }
function Invoke-Checked([string]$Program, [string[]]$Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program failed ($LASTEXITCODE)." }
}
function Import-BuildEnvironment {
    $locator = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $tools = & $locator -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (!$tools) { throw 'Visual Studio C++ Build Tools are required.' }
    $script = Join-Path $tools 'Common7\Tools\VsDevCmd.bat'
    $hostArch = if ([Runtime.InteropServices.RuntimeInformation]::OSArchitecture -eq 'Arm64') { 'arm64' } else { 'amd64' }
    $settings = & cmd.exe /d /s /c "`"`"$script`" -no_logo -arch=$Architecture -host_arch=$hostArch >nul && set`""
    if ($LASTEXITCODE) { throw 'Cannot configure the Visual C++ environment.' }
    foreach ($line in $settings) {
        if ($line -match '^([^=]+)=(.*)$') { [Environment]::SetEnvironmentVariable($matches[1], $matches[2], 'Process') }
    }
}
function Initialize-Zlib {
    # Statisches zlib für den jeweiligen Windows-ABI, unabhängig von zufälligen DLLs auf PATH.
    $archive = Join-Path $build 'zlib-1.4.tar.gz'
    $folder = Join-Path $build 'zlib-1.4'
    $hash = '02dd159783677a749c04adbdd02b55b8a2bcc7e054f51b76b549199a916ad584'
    if (!(Test-Path -LiteralPath $archive) -or (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $hash) {
        $download = "$archive.$([Guid]::NewGuid().ToString('N')).part"
        try {
            Invoke-Checked 'curl.exe' @('--fail','--silent','--show-error','--location','--proto','=https',
                '--proto-redir','=https','--output',$download,'https://zlib.net/zlib-1.4.tar.gz')
            if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash -ne $hash) { throw 'zlib checksum mismatch.' }
            if (Test-Path -LiteralPath $archive) {
                # Windows PowerShell kann $null bei String-Parametern als
                # leeren Pfad übergeben. Einen eigenen Sicherungsnamen nutzen.
                [IO.File]::Replace($download, $archive, "$download.old")
                [IO.File]::Delete("$download.old")
            }
            else { [IO.File]::Move($download, $archive) }
        } finally {
            if (Test-Path -LiteralPath $download) { [IO.File]::Delete($download) }
        }
    }
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $hash) { throw 'zlib checksum mismatch.' }
    if (!(Test-Path -LiteralPath (Join-Path $folder 'z.lib'))) {
        Invoke-Checked 'tar.exe' @('-xzf',$archive,'-C',$build)
        Push-Location $folder
        try {
            $files = @('adler32.c','compress.c','crc32.c','deflate.c','gzclose.c','gzlib.c','gzread.c','gzwrite.c',
                'infback.c','inffast.c','inflate.c','inftrees.c','trees.c','uncompr.c','zutil.c')
            Invoke-Checked 'cl.exe' (@('/nologo','/c','/MD','/O2','/D_CRT_SECURE_NO_WARNINGS','/DWIN32') + $files)
            Invoke-Checked 'lib.exe' (@('/nologo','/OUT:z.lib') + @($files | ForEach-Object { $_ -replace '\.c$','.obj' }))
        } finally { Pop-Location }
    }
    $env:INCLUDE = "$folder;$env:INCLUDE"
    $env:LIB = "$folder;$env:LIB"
    $script:zlib = $folder
}

New-Item -ItemType Directory -Force -Path $build | Out-Null
# Das Paketmanifest läuft in der Hostarchitektur. Insbesondere darf der
# Linker beim Übersetzen des ARM64-Manifests keine x64-CRT wählen. Nur
# der C-Build benötigt den expliziten Zielkontext von VsDevCmd.
$previousEnvironment = [Environment]::GetEnvironmentVariables('Process')
try {
    Import-BuildEnvironment
    Initialize-Zlib | Out-Host
} finally {
    foreach ($key in [Environment]::GetEnvironmentVariables('Process').Keys) {
        if (!$previousEnvironment.ContainsKey($key)) { [Environment]::SetEnvironmentVariable($key,$null,'Process') }
    }
    foreach ($key in $previousEnvironment.Keys) {
        [Environment]::SetEnvironmentVariable($key,$previousEnvironment[$key],'Process')
    }
}
# Die Apple-Auflösung im Checkout bleibt unverändert. Nur der Manifestordner
# und die für Windows benötigten Quellen werden in den Buildbereich gespiegelt.
$package = Join-Path $build 'package'
New-Item -ItemType Directory -Force -Path $package | Out-Null
foreach ($part in 'Sources\CPMTWindows','Sources\CZlib','Sources\PoorMansTextCore',
    'Sources\PoorMansTextCLI','Sources\PoorMansTextPreview','Tests\Fixtures\PMTWindowsRunner','Tests\Fixtures\Docling','Tests\PoorMansTextCoreTests\Fixtures',
    'Tests\PoorMansTextPortableTests','Tests\PoorMansTextWindowsTests') {
    $from = Join-Path $source $part
    $to = Join-Path $package $part
    if (!(Test-Path -LiteralPath $from -PathType Container)) { throw "Missing source: $part" }
    & robocopy.exe $from $to /MIR /XJ /R:1 /W:1 /NFL /NDL /NJH /NJS /NP
    if ($LASTEXITCODE -ge 8) { throw "Cannot prepare $part." }
}
Copy-Item -LiteralPath (Join-Path $source 'Package.swift') -Destination $package
Copy-Item -LiteralPath (Join-Path $source 'Package.linux.resolved') -Destination (Join-Path $package 'Package.resolved')
Push-Location $package
try {
    # Swift Build 6.4 wählt unter Windows bei --triple allein weiterhin
    # die Hostarchitektur. --arch steuert auch den Linker und den Produktpfad.
    $swiftArgs = @('--scratch-path',(Join-Path $build 'swift'),'--arch',$swiftArch,'-c',$Configuration,
        '--force-resolved-versions','-Xcc',"-I$zlib",'-Xlinker',"/LIBPATH:$zlib")
    Invoke-Checked 'swift.exe' (@('build') + $swiftArgs + @('--product','poormans-text'))
    if ($Test) { Invoke-Checked 'swift.exe' (@('test') + $swiftArgs) }
    if (!$CliOnly) {
        $env:DOTNET_CLI_TELEMETRY_OPTOUT = '1'
        $versionText = Get-Content -Raw -LiteralPath (Join-Path $source 'Sources\PoorMansTextCore\ProductInfo.swift')
        if ($versionText -notmatch 'static let version = "([0-9]+\.[0-9]+\.[0-9]+)"') { throw 'Invalid product version.' }
        $version = $Matches[1]
        # Ein Release darf keine ältere WPF-Assembly übernehmen, wenn
        # Quellarchive identische Änderungszeiten mitbringen.
        $artifacts = Join-Path $build ('dotnet-' + [Guid]::NewGuid().ToString('N'))
        try {
            foreach ($project in 'App\PoorMansText.csproj','Media\PMTMedia.csproj') {
                $out = Join-Path $build ("publish\$Configuration\" + (Split-Path -Parent $project))
                Invoke-Checked 'dotnet.exe' @('publish',(Join-Path $source "windows\$project"),'-c',$Configuration,
                    '-r',"win-$Architecture",'--self-contained','true','-p:DebugType=none',"-p:Version=$version",'-o',$out,'--artifacts-path',$artifacts)
            }
        } finally {
            if (Test-Path -LiteralPath $artifacts) { Remove-Item -LiteralPath $artifacts -Recurse -Force }
        }
    }
} finally { Pop-Location }
