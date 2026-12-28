param(
    [Parameter(Mandatory = $true)][string]$Setup,
    [Parameter(Mandatory = $true)][string]$Upgrade,
    [string]$PortableZip
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Setup = (Resolve-Path -LiteralPath $Setup).ProviderPath
$Upgrade = (Resolve-Path -LiteralPath $Upgrade).ProviderPath
if ($PortableZip) { $PortableZip = (Resolve-Path -LiteralPath $PortableZip).ProviderPath }
$base = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'PoorMansText'
$control = Join-Path $base 'Installer'
$state = Join-Path $control 'state.json'
$manager = Join-Path $control 'PoorMansText.exe'
$uninstallKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\PoorMansText'
$openWith = 'HKCU:\Software\Classes\Applications\PoorMansText.exe'
$userChoice = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\.docx\UserChoice'
$programs = [Environment]::GetFolderPath('Programs')
$sendTo = [Environment]::GetFolderPath('SendTo')
$startLink = Join-Path $programs "Poor Man's Text.lnk"
$cliLink = Join-Path $programs "Poor Man's Text CLI.lnk"
$sendLink = Join-Path $sendTo "Poor Man's Text.lnk"
$sentinel = 'pmt-setup-test-' + [Guid]::NewGuid().ToString('N')
$outside = Join-Path $base ($sentinel + '.txt')
$oldDirectory = $null
$newDirectory = $null
$changed = $null
$changedHash = $null
$foreignRegistryValue = 'PMTTestForeignValue'

function Assert-True([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Invoke-Setup([string]$Executable, [string[]]$Arguments, [int]$ExpectedExit = 0) {
    $start = [Diagnostics.ProcessStartInfo]::new($Executable, ($Arguments -join ' '))
    $start.UseShellExecute = $false
    $start.RedirectStandardError = $true
    $process = [Diagnostics.Process]::Start($start)
    try {
        $diagnostics = $process.StandardError.ReadToEndAsync()
        # Der Launcher startet die GUI. Nur auf den beauftragten Prozess
        # warten, damit der Test die gestartete GUI danach selbst schließen kann.
        if (!$process.WaitForExit(300000)) {
            $process.Kill()
            $process.WaitForExit()
            throw "$Executable did not exit within five minutes."
        }
        if ($process.ExitCode -ne $ExpectedExit) {
            $detail = if ($diagnostics.Wait(1000)) { $diagnostics.Result } else { 'No complete diagnostic available.' }
            throw ('{0} {1} exited with {2}: {3}' -f $Executable, ($Arguments -join ' '), $process.ExitCode, $detail)
        }
    }
    finally { $process.Dispose() }
}

function Assert-Text([string]$Path, [string]$Expected) {
    Assert-True ((Get-Content -LiteralPath $Path -Raw) -eq $Expected) "Unexpected file content at $Path"
}

function Assert-PortableBundle([string]$Directory, [string]$Bundle) {
    # Unabhängig vom Installationsjournal alle Dateien des Upgrades prüfen.
    # Nur die lokale Auflistung liefert Dateipfade. ZIP-Namen dienen als Schlüssel.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($Bundle)
    try {
        $prefix = $Directory.TrimEnd('\') + '\'
        $files = [IO.Directory]::GetFiles($prefix, '*', [IO.SearchOption]::AllDirectories)
        Assert-True ($files.Length -eq $archive.Entries.Count) 'Installed file count differs from the portable ZIP'
        foreach ($file in $files) {
            $relative = $file.Substring($prefix.Length).Replace('\', '/')
            $entry = $archive.GetEntry($relative)
            Assert-True ($null -ne $entry) "Installed file missing from portable ZIP: $relative"
            $stream = $entry.Open()
            try { $expected = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
            finally { $stream.Dispose() }
            Assert-True ((Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash -eq $expected) "Installed file differs from portable ZIP: $relative"
        }
        Write-Output "Verified $($files.Length) installed files against the portable ZIP."
    }
    finally { $archive.Dispose() }
}

function Read-UserChoice {
    if (Test-Path -LiteralPath $userChoice) {
        Get-ItemProperty -LiteralPath $userChoice | Select-Object -Property ProgId, Hash | ConvertTo-Json -Compress
    }
    else { '' }
}

function Set-SetupJournal([string]$Name, $Entry) {
    $serialized = Get-Content -LiteralPath $state -Raw
    $empty = '"' + $Name + '": null'
    Assert-True ($serialized.Contains($empty)) "Fixture needs an idle $Name journal"
    $updated = '"' + $Name + '": ' + ($Entry | ConvertTo-Json -Compress -Depth 20)
    [IO.File]::WriteAllText($state, $serialized.Replace($empty, $updated))
}

function New-PreparedBundle([bool]$AlreadyMoved) {
    $id = [Guid]::NewGuid().ToString('N')
    $directory = "pmt-1.0.0-$id"
    $stage = ".stage-$id"
    $location = Join-Path (Join-Path $base 'Application') $(if ($AlreadyMoved) { $directory } else { $stage })
    [IO.Directory]::CreateDirectory($location) | Out-Null
    $file = Join-Path $location 'fixture.txt'
    [IO.File]::WriteAllText($file, $sentinel)
    Set-SetupJournal 'PreparedApplication' @{
        Directory = $directory; Version = '1.0.0'
        Files = @{ 'fixture.txt' = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash }; Directories = @()
    }
    return $location
}

function Wait-TestImageRelease([string]$Path) {
    # XtaCache hält emulierte Programmdateien unter Last noch mehrere Minuten
    # nach Prozessende offen. Die Wartezeit gilt nur für die Testkopien.
    $elapsed = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try {
            $handle = [IO.File]::Open($Path, 'Open', 'Read', 'None')
            $handle.Dispose()
            return
        }
        catch [IO.IOException] {
            if (($_.Exception.GetBaseException().HResult -band 0xffff) -ne 32 -or
                $elapsed.Elapsed.TotalSeconds -ge 300) { throw }
            Start-Sleep -Milliseconds 500
        }
    }
}

function Test-LaunchWaitsForSetup {
    $serialized = Get-Content -LiteralPath $state -Raw
    $active = ($serialized | ConvertFrom-Json).Active.Directory
    $directory = "pmt-1.0.0-$([Guid]::NewGuid().ToString('N'))"
    $location = Join-Path (Join-Path $base 'Application') $directory
    [IO.Directory]::CreateDirectory($location) | Out-Null
    $executable = Join-Path $location 'PoorMansText.exe'
    $marker = Join-Path $location 'probe.txt'
    $lock = [IO.File]::Open((Join-Path $control 'setup.lock'), 'Open', 'ReadWrite', 'None')
    try {
        try {
            # Der Ersatz schreibt nur eine Datei im Startordner und öffnet
            # keine Produktoberfläche. Eine Sperre simuliert laufendes Setup.
            Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\cmd.exe') -Destination $executable
            [IO.File]::WriteAllText($state, $serialized.Replace('"' + $active + '"', '"' + $directory + '"'))
            $launcher = Start-Process -FilePath $manager -ArgumentList 'launch-gui', '--', '/d', '/c', 'echo OK>probe.txt' -PassThru
            Assert-True (-not $launcher.WaitForExit(1500)) 'GUI launch did not wait for the installer lock'
            Assert-True (-not (Test-Path -LiteralPath $marker)) 'GUI started while setup owned the lock'
        }
        finally { $lock.Dispose() }
        Assert-True ($launcher.WaitForExit(30000) -and $launcher.ExitCode -eq 0) 'GUI launch did not resume when setup unlocked'
        for ($i = 0; $i -lt 50 -and -not (Test-Path -LiteralPath $marker); ++$i) { Start-Sleep -Milliseconds 100 }
        Assert-True ((Get-Content -LiteralPath $marker).Trim() -eq 'OK') 'Manager did not launch the selected executable'
        $launcher.Dispose()
    }
    finally {
        [IO.File]::WriteAllText($state, $serialized)
        if (Test-Path -LiteralPath $marker) { [IO.File]::Delete($marker) }
        if (Test-Path -LiteralPath $executable) {
            Wait-TestImageRelease $executable
            [IO.File]::Delete($executable)
        }
        [IO.Directory]::Delete($location)
    }
    Wait-TestImageRelease $manager
}

function Test-InterruptedManagerUpdate([string]$Replacement, [bool]$AlreadyPublished, [bool]$CancelOnUninstall = $false) {
    $serialized = Get-Content -LiteralPath $state -Raw
    $fixture = $serialized | ConvertFrom-Json
    $id = [Guid]::NewGuid().ToString('N')
    $version = '2147483647.0.0'
    $directoryName = "pmt-$version-$id"
    $applications = Join-Path $base 'Application'
    $location = Join-Path $applications $directoryName
    [IO.Directory]::CreateDirectory($location) | Out-Null
    $files = @{}
    foreach ($name in @('PoorMansText.exe', 'poormans-text.exe')) {
        $existing = Join-Path (Join-Path $applications $fixture.Active.Directory) $name
        $copy = Join-Path $location $name
        Copy-Item -LiteralPath $existing -Destination $copy
        $files[$name] = (Get-FileHash -LiteralPath $copy -Algorithm SHA256).Hash
    }

    $stagedManager = Join-Path $control ".next-$id.exe"
    $backupManager = Join-Path $control ".previous-$id.exe"
    Copy-Item -LiteralPath $Replacement -Destination $stagedManager
    $nextHash = (Get-FileHash -LiteralPath $stagedManager -Algorithm SHA256).Hash
    Assert-True ($nextHash -ne $fixture.ManagerHash) 'Recovery fixtures must use different manager executables'
    $journal = @{
        Id = $id; PreviousHash = $fixture.ManagerHash; NextHash = $nextHash; Options = $fixture.Options
        Application = @{ Directory = $directoryName; Version = $version; Files = $files; Directories = @() }
    }
    Set-SetupJournal 'Pending' $journal
    if ($CancelOnUninstall) { return $location }
    Move-Item -LiteralPath $manager -Destination $backupManager
    if ($AlreadyPublished) {
        Move-Item -LiteralPath $stagedManager -Destination $manager
    }

    # Der Wiederanlauf muss den gespeicherten Austausch abschließen, bevor
    # dieses absichtlich ältere Setup erwartungsgemäß abgelehnt wird.
    Invoke-Setup $Upgrade @('install', '--silent') 1
    $resumed = Get-Content -LiteralPath $state -Raw | ConvertFrom-Json
    Assert-True ($null -eq $resumed.Pending) 'Setup left the interrupted publication unresolved'
    Assert-True ($resumed.Active.Directory -eq $directoryName) 'Recovery did not commit the staged bundle'
    Assert-True ($resumed.ManagerHash -eq $nextHash) 'Recovery did not commit the new manager hash'
    Assert-True ((Get-FileHash -LiteralPath $manager -Algorithm SHA256).Hash -eq $nextHash) 'Recovery did not restore the manager path'
    Assert-True (Test-Path -LiteralPath $backupManager) 'Recovery lost the recorded backup'
}

foreach ($path in @($state, $manager, $uninstallKey, $openWith, $startLink, $cliLink, $sendLink)) {
    if (Test-Path -LiteralPath $path) {
        throw "Run these tests in a disposable Windows user account. Existing artifact was preserved: $path"
    }
}

$choice = Read-UserChoice
$testFailure = $null
try {
    [IO.Directory]::CreateDirectory($base) | Out-Null
    [IO.File]::WriteAllText($outside, $sentinel)

    Invoke-Setup $Setup @('install', '--silent', '--lang', 'en')
    Assert-True (Test-Path -LiteralPath $manager) 'Setup did not write the local manager'
    Assert-True (Test-Path -LiteralPath $uninstallKey) 'The uninstaller is not registered'
    foreach ($optional in @($openWith, $startLink, $cliLink, $sendLink)) {
        Assert-True (-not (Test-Path -LiteralPath $optional)) "Installation enabled an unrequested integration: $optional"
    }

    [IO.File]::WriteAllText($cliLink, $sentinel)
    Invoke-Setup $Setup @('install', '--silent', '--start-menu', '--open-with', '--send-to', '--cli-shortcut')
    Assert-Text $cliLink $sentinel
    foreach ($requested in @($openWith, $startLink, $sendLink)) {
        Assert-True (Test-Path -LiteralPath $requested) "Missing requested integration: $requested"
    }

    # Der fremde Eintrag wird nur vom Test entfernt, danach kann Setup eine eigene Verknüpfung anlegen.
    Remove-Item -LiteralPath $cliLink
    Invoke-Setup $Setup @('install', '--silent')
    Assert-True (Test-Path -LiteralPath $cliLink) 'The selected CLI shortcut was not installed'
    $shell = New-Object -ComObject WScript.Shell
    try {
        foreach ($link in @($startLink, $sendLink, $cliLink)) {
            $shortcut = $shell.CreateShortcut($link)
            try {
                Assert-True ($shortcut.TargetPath -eq $manager) "The shortcut does not point to the manager: $link"
            }
            finally {
                [Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) | Out-Null
            }
        }
    }
    finally {
        [Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) | Out-Null
    }

    $before = Get-ItemProperty -LiteralPath $uninstallKey
    $oldDirectory = $before.InstallLocation
    $protected = Join-Path $oldDirectory ($sentinel + '.txt')
    [IO.File]::WriteAllText($protected, $sentinel)
    $changed = Join-Path $oldDirectory 'poormans-text.exe'
    [IO.File]::AppendAllText($changed, $sentinel)
    $changedHash = (Get-FileHash -LiteralPath $changed -Algorithm SHA256).Hash
    [IO.File]::WriteAllText($startLink, $sentinel)

    $stagedBundle = New-PreparedBundle $false
    Invoke-Setup $Upgrade @('install', '--silent', '--lang', 'de')
    Assert-True (-not (Test-Path -LiteralPath $stagedBundle)) 'Setup left the interrupted extraction behind'

    $expectedVersion = Get-ItemPropertyValue -LiteralPath $uninstallKey -Name DisplayVersion
    $uninstallRegistryPath = $uninstallKey.Replace('HKCU:', '').TrimStart('\')
    $versionJournal = @{
        Id = $uninstallRegistryPath + [char]0 + 'DisplayVersion'
        Value = @{ Data = $sentinel; IsNumber = $false }
    }
    Set-SetupJournal 'RegistryWrite' $versionJournal
    Set-ItemProperty -LiteralPath $uninstallKey -Name DisplayVersion -Value $sentinel
    New-ItemProperty -LiteralPath $openWith -Name $foreignRegistryValue -Value $sentinel -PropertyType String | Out-Null
    Invoke-Setup $Upgrade @('install', '--silent', '--no-open-with')
    Assert-True ((Get-ItemPropertyValue -LiteralPath $uninstallKey -Name DisplayVersion) -eq $expectedVersion) 'Setup could not resume a registry write'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $openWith 'shell\open\command'))) 'The Open with command was not disabled'

    Set-SetupJournal 'RegistryWrite' $versionJournal
    Set-ItemProperty -LiteralPath $uninstallKey -Name DisplayVersion -Value "foreign-$sentinel"
    Invoke-Setup $Upgrade @('install', '--silent', '--open-with')
    Assert-True ((Get-ItemPropertyValue -LiteralPath $uninstallKey -Name DisplayVersion) -eq "foreign-$sentinel") 'Setup overwrote a foreign value after an interrupted registry write'
    Set-ItemProperty -LiteralPath $uninstallKey -Name DisplayVersion -Value $expectedVersion
    # Ein anderer Schreiber kann einen noch nicht bestätigten Wert mit
    # genau dem vorgesehenen Inhalt angelegt haben.
    Set-SetupJournal 'RegistryWrite' @{
        Id = $openWith.Replace('HKCU:', '').TrimStart('\') + [char]0 + $foreignRegistryValue
        Value = @{ Data = $sentinel; IsNumber = $false }
    }
    Assert-True (Test-Path -LiteralPath (Join-Path $openWith 'shell\open\command')) 'Setup could not reactivate Open with beside a foreign value'
    Assert-True ((Get-ItemPropertyValue -LiteralPath $openWith -Name $foreignRegistryValue) -eq $sentinel) 'Setup overwrote the foreign Open with value'
    Test-LaunchWaitsForSetup
    Assert-True ((Get-FileHash -LiteralPath $manager).Hash -eq (Get-FileHash -LiteralPath $Upgrade).Hash) 'Upgrade retained an outdated launcher'
    $after = Get-ItemProperty -LiteralPath $uninstallKey
    $newDirectory = $after.InstallLocation
    Assert-True ($after.DisplayVersion -ne $before.DisplayVersion) 'The upgrade package must have a newer product version'
    Assert-True ($newDirectory -ne $oldDirectory) 'The upgrade did not use a new bundle directory'
    Assert-True (Test-Path -LiteralPath (Join-Path $newDirectory 'PoorMansText.exe')) 'The new GUI is missing'
    Assert-True (Test-Path -LiteralPath (Join-Path $newDirectory 'poormans-text.exe')) 'The new CLI is missing'
    if ($PortableZip) { Assert-PortableBundle $newDirectory $PortableZip }
    # Nur das tatsächlich installierte Programm starten. Entwicklerpfade
    # dürfen keine fehlende Laufzeit des neuen Pakets verdecken.
    $probe = Join-Path $base ($sentinel + '.csv')
    $pathBefore = $env:Path
    $csv = "Name,Amount`r`nInstalledMarker,4723`r`n"
    [IO.File]::WriteAllText($probe, $csv, [Text.Encoding]::ASCII)
    try {
        $env:Path = "$env:SystemRoot\System32;$env:SystemRoot"
        $converted = & (Join-Path $newDirectory 'poormans-text.exe') --stdout -- $probe | Out-String
        Assert-True ($LASTEXITCODE -eq 0 -and $converted.Contains('InstalledMarker') -and $converted.Contains('4723')) 'The installed CLI could not convert CSV'
        Assert-Text $probe $csv
        Write-Output 'Installed CLI converted CSV with a system-only PATH.'
    }
    finally {
        $env:Path = $pathBefore
        if ([IO.File]::ReadAllText($probe) -ceq $csv) { [IO.File]::Delete($probe) }
    }
    Wait-TestImageRelease (Join-Path $newDirectory 'poormans-text.exe')
    $previousGui = Join-Path $oldDirectory 'PoorMansText.exe'
    Assert-True (Test-Path -LiteralPath $previousGui) 'Upgrade removed the old bundle before the new GUI was ready'
    $activeGui = Join-Path $newDirectory 'PoorMansText.exe'
    try {
        Invoke-Setup $manager @('launch-gui')
        Assert-True (-not (Test-Path -LiteralPath $previousGui)) 'A successful launch did not remove the unchanged old executable'
    }
    finally {
        # Nur die in diesem Test installierte App schließen.
        foreach ($app in (Get-Process PoorMansText -ErrorAction SilentlyContinue | Where-Object Path -EQ $activeGui)) {
            if (!$app.CloseMainWindow() -or !$app.WaitForExit(10000)) { $app.Kill(); $app.WaitForExit() }
            $app.Dispose()
        }
        Wait-TestImageRelease $activeGui
    }
    Assert-True ((Get-FileHash -LiteralPath $changed -Algorithm SHA256).Hash -eq $changedHash) 'Upgrade modified a changed executable'
    Assert-Text $protected $sentinel
    Assert-Text $outside $sentinel
    Assert-Text $startLink $sentinel
    Assert-True ((Read-UserChoice) -eq $choice) 'Setup changed the Windows default app'

    $newProtected = Join-Path $newDirectory ($sentinel + '.txt')
    [IO.File]::WriteAllText($newProtected, $sentinel)
    Test-InterruptedManagerUpdate $Setup $false
    Test-InterruptedManagerUpdate $Upgrade $true
    $cancelledDirectory = Test-InterruptedManagerUpdate $Setup $false $true
    $movedBundle = New-PreparedBundle $true

    $heldShortcut = [IO.File]::Open($cliLink, 'Open', 'Read', 'None')
    try {
        Invoke-Setup $manager @('uninstall', '--silent') 2
        Assert-True (Test-Path -LiteralPath $cliLink) 'The locked shortcut should remain available for retry'
        Assert-True (Test-Path -LiteralPath $state) 'Uninstall lost the state needed for the retry'
        Assert-True (Test-Path -LiteralPath $uninstallKey) 'Uninstall removed the retry entry'
        Assert-True (Test-Path -LiteralPath $manager) 'Uninstall removed the manager needed for the retry'
        Assert-True (-not (Test-Path -LiteralPath $cancelledDirectory)) 'Uninstall did not remove the unpublished bundle'
        Assert-True (-not (Test-Path -LiteralPath $movedBundle)) 'Uninstall left the bundle moved before the interruption'
    }
    finally { $heldShortcut.Dispose() }

    $heldManager = [IO.File]::Open($manager, 'Open', 'Read', 'Read')
    try {
        Invoke-Setup $Upgrade @('uninstall', '--silent') 2
        Assert-True (Test-Path -LiteralPath $state) 'A blocked manager lost the state needed for the retry'
        Assert-True (Test-Path -LiteralPath $uninstallKey) 'A blocked manager lost the uninstall entry needed for the retry'
        Assert-True (Test-Path -LiteralPath $manager) 'Uninstall unexpectedly removed the blocked manager'
    }
    finally { $heldManager.Dispose() }

    Invoke-Setup $manager @('uninstall', '--silent') 2
    for ($i = 0; $i -lt 150 -and (Test-Path -LiteralPath $state); ++$i) {
        Start-Sleep -Milliseconds 200
    }
    Assert-True (-not (Test-Path -LiteralPath $uninstallKey)) 'The uninstall registration was left behind'
    Assert-True (-not (Test-Path -LiteralPath $state)) 'The active installer state was left behind'
    Assert-True (-not (Test-Path -LiteralPath $sendLink)) 'The Send to shortcut was left behind'
    Assert-True (-not (Test-Path -LiteralPath $cliLink)) 'The CLI shortcut was left behind'
    Assert-Text $startLink $sentinel
    Assert-Text $protected $sentinel
    Assert-Text $newProtected $sentinel
    Assert-Text $outside $sentinel
    Assert-True ((Get-ItemPropertyValue -LiteralPath $openWith -Name $foreignRegistryValue) -eq $sentinel) 'The unrelated Windows value was removed'
    Assert-True ('PoorMansTextSetupOwner' -notin (Get-Item -LiteralPath $openWith).GetValueNames()) 'Uninstall left the Open with owner marker'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $openWith 'shell\open\command'))) 'The Open with command was left behind'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $newDirectory 'PoorMansText.exe'))) 'Uninstall left the current GUI executable'
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $newDirectory 'poormans-text.exe'))) 'Uninstall left the current CLI executable'
    Assert-True ((Read-UserChoice) -eq $choice) 'Uninstall changed the Windows default app'
    for ($i = 0; $i -lt 150 -and (Test-Path -LiteralPath $manager); ++$i) {
        Start-Sleep -Milliseconds 200
    }
    Assert-True (-not (Test-Path -LiteralPath $manager)) 'The running uninstaller copy was left behind'
    'Passed silent install, local upgrade, interrupted publication recovery, and retryable uninstall with foreign data preserved.'
}
catch {
    $testFailure = $_
    throw
}
finally {
    if (Test-Path -LiteralPath $state) {
        try { Invoke-Setup $Upgrade @('uninstall', '--silent') }
        catch {
            if ($null -eq $testFailure) { throw }
            Write-Warning "Cleanup also failed: $($_.Exception.Message)"
        }
    }
    if (Test-Path -LiteralPath $openWith) {
        $value = Get-ItemPropertyValue -LiteralPath $openWith -Name $foreignRegistryValue -ErrorAction SilentlyContinue
        if ($value -eq $sentinel) { Remove-ItemProperty -LiteralPath $openWith -Name $foreignRegistryValue }
        $key = Get-Item -LiteralPath $openWith
        if ($key.ValueCount -eq 0 -and $key.SubKeyCount -eq 0) { Remove-Item -LiteralPath $openWith }
    }
    foreach ($path in @($outside, $startLink, $cliLink)) {
        if ((Test-Path -LiteralPath $path -PathType Leaf) -and (Get-Content -LiteralPath $path -Raw) -eq $sentinel) {
            Remove-Item -LiteralPath $path
        }
    }
    foreach ($directory in @($oldDirectory, $newDirectory)) {
        if ($null -eq $directory) { continue }
        $testFile = Join-Path $directory ($sentinel + '.txt')
        if (Test-Path -LiteralPath $testFile -PathType Leaf) { Remove-Item -LiteralPath $testFile }
        if ($directory -eq $oldDirectory -and $null -ne $changedHash -and (Test-Path -LiteralPath $changed -PathType Leaf) -and
            (Get-FileHash -LiteralPath $changed -Algorithm SHA256).Hash -eq $changedHash) {
            Remove-Item -LiteralPath $changed
        }
        if ((Test-Path -LiteralPath $directory -PathType Container) -and
            -not (Get-ChildItem -LiteralPath $directory -Force | Select-Object -First 1)) {
            Remove-Item -LiteralPath $directory
        }
    }
}
