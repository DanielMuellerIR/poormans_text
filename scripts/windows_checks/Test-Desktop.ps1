#requires -Version 5.1
<#
.SYNOPSIS
Prüft Poor Man's Text im interaktiven Windows-Gast mit UI Automation.

.PARAMETER AppExe
Pfad zur fertig gebauten PoorMansText.exe mit CLI und WebView2-Loader daneben.
Bei SetupOnly ist stattdessen der Pfad zur Setup-EXE erforderlich.

.PARAMETER TestRoot
Vorhandener lokaler Arbeitsordner des Gasts. Unterordner für Profile,
Konvertierungen und temporäre Dateien werden nach dem Test entfernt.
PNG-Prüfbelege bleiben in einem eigenen Unterordner erhalten.

.PARAMETER SelectionProfileOnly
Prüft separat den Namensdialog und die Dateibindung eines Auswahlprofils.
Erfordert eine einseitige PDF-Datei als ReceiptPdf.

.PARAMETER SetupOnly
Prüft die Installations- und Deinstallationsfenster in beiden Sprachen in
einem Konto ohne Installation. Bricht jeweils vor der Bestätigung ab.

.PARAMETER WorkspaceOnly
Prüft die neue Arbeitsfläche und die Warteschlange in beiden Sprachen.

.PARAMETER RequireBatchPlan
Prüft zusätzlich die Vorprüfung, das Überspringen und das Umbenennen belegter Ziele.
Erfordert den mit der aktuellen App gebauten CLI.

.PARAMETER LargePreviewOnly
Prüft Ausschnittwechsel und Suche bis ans Ende einer langen Markdown-Ausgabe.

.PARAMETER RequireRunningPause
Prüft, dass der laufende Stapel ein begonnenes Dokument beendet und weitere bis
zum Fortsetzen zurückhält.

.PARAMETER RequireProfileCompare
Prüft im Workspace-Lauf das gezielte Wiederherstellen eines einzelnen Profilwerts.

.PARAMETER SelectionFixtures
Prüft separat die Inhaltsauswahl mit dem von selection_fixtures.py erzeugten
lokalen Verzeichnis und vergleicht Markdown und Bild mit der Referenz.

.EXAMPLE
powershell.exe -NoProfile -STA -File .\Test-Desktop.ps1 -AppExe C:\pmt\PoorMansText.exe -TestRoot C:\pmt-test
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$AppExe,
    [Parameter(Mandatory = $true)][string]$TestRoot,
    [string]$ReceiptPdf,
    [switch]$SelectionProfileOnly,
    [switch]$SetupOnly,
    [switch]$WorkspaceOnly,
    [switch]$LargePreviewOnly,
    [switch]$RequireBatchPlan,
    [switch]$RequireRunningPause,
    [switch]$RequireProfileCompare,
    [string]$SelectionFixtures,
    [ValidateSet("light","dark","both")][string]$Theme = "both",
    [ValidateRange(10, 180)][int]$TimeoutSeconds = 45
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($SelectionProfileOnly -and !$ReceiptPdf) { throw 'Für die Auswahlprüfung fehlt ReceiptPdf.' }
if ($RequireProfileCompare -and !$WorkspaceOnly) { throw 'Der Profilvergleich gehört zum Workspace-Lauf.' }
if ($SetupOnly -and ($SelectionProfileOnly -or $WorkspaceOnly -or $LargePreviewOnly -or $RequireBatchPlan -or $RequireRunningPause)) { throw 'Setup und App getrennt prüfen.' }
if ($SelectionFixtures) {
    if ($SetupOnly -or $SelectionProfileOnly -or $WorkspaceOnly -or $LargePreviewOnly) { throw 'Die Inhaltsauswahl separat prüfen.' }
    . (Join-Path $PSScriptRoot 'Test-Selection.ps1')
}
if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'Dieser Desktop-Test braucht einen interaktiven Windows-Gast.'
}
if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
    throw 'Bitte Windows PowerShell mit -STA starten.'
}
$session = [Diagnostics.Process]::GetCurrentProcess().SessionId
if ($session -eq 0 -or -not [Environment]::UserInteractive) {
    throw 'Der Test muss in der angemeldeten Windows-Desktopsitzung laufen.'
}

function Initialize-Native {
    param([string]$Path)
    [void][IO.Directory]::CreateDirectory($Path)
    $savedTemp = @{}
    $names = @('TEMP', 'TMP', 'TMPDIR')
    foreach ($name in $names) { $savedTemp[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
    try {
        foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $Path, 'Process') }
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase, System.Drawing, System.Windows.Forms
        if (-not ('PmtDesktopNative' -as [type])) {
            Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class PmtDesktopNative
{
    [StructLayout(LayoutKind.Sequential)]
    public struct Rect { public int Left, Top, Right, Bottom; }
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hwnd, uint message, IntPtr key, IntPtr data);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern IntPtr SetThreadDpiAwarenessContext(IntPtr value);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hwnd, IntPtr after,
        int x, int y, int width, int height, uint flags);
    [StructLayout(LayoutKind.Sequential)] public struct Point { public int X, Y; }
    [DllImport("user32.dll")] public static extern bool GetClientRect(IntPtr hwnd, out Rect rect);
    [DllImport("user32.dll")] public static extern bool ClientToScreen(IntPtr hwnd, ref Point point);
    [DllImport("dwmapi.dll")] public static extern int DwmFlush();

    // Nach SetValue meldet UIA den neuen Namen teils schon beim alten
    // Bild. Im Feldinneren müssen Schrift und Grund erkennbar sein.
    // Rahmen und Fokuslinie bleiben außerhalb des Messbereichs.
    public static bool HasText(System.Drawing.Bitmap frame, int x, int y, int width, int height)
    {
        if (x < 0 || y < 0 || x + width > frame.Width || y + height > frame.Height) return false;
        int min = 255, max = 0;
        for (int j = y + height / 5; j < y + height - height / 5; ++j)
        for (int i = x + 3; i < x + width - 3; ++i)
        {
            int green = frame.GetPixel(i, j).G;
            min = Math.Min(min, green);
            max = Math.Max(max, green);
            if (max - min >= 100) return true;
        }
        return false;
    }

    // UI Automation kann den neuen Baum bereits melden, während PrintWindow
    // noch das alte Bild oder die leere WebView2-Fläche liefert. Erst einen
    // tatsächlich gezeichneten Zustand gegen die Referenz vergleichen.
    public static bool IsPainted(System.Drawing.Bitmap frame, string view)
    {
        if (view != "preview" && view != "comparison") return true;
        int left = frame.Width * 4 / 100;
        int right = frame.Width * 17 / 100;
        int top = frame.Height * 32 / 100;
        int bottom = frame.Height * 55 / 100;
        int min = 255, max = 0;
        for (int y = top; y < bottom; y += 3)
        for (int x = left; x < right; x += 3)
        {
            var c = frame.GetPixel(x, y);
            min = Math.Min(min, (int)c.G);
            max = Math.Max(max, (int)c.G);
        }
        return max - min > 70;
    }
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out Point point);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(Point point);
    [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr dialog, int id);
}
'@
        }
    }
    finally {
        foreach ($name in $names) { [Environment]::SetEnvironmentVariable($name, $savedTemp[$name], 'Process') }
    }
}

function Assert-Check {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
}

function Get-OwnedHwnd {
    param([System.Windows.Automation.AutomationElement]$Element, [Diagnostics.Process]$App)
    $info = $Element.Current
    $handle = [IntPtr]::new($info.NativeWindowHandle)
    [uint32]$ownerId = 0
    [void][PmtDesktopNative]::GetWindowThreadProcessId($handle, [ref]$ownerId)
    Assert-Check ($handle -ne [IntPtr]::Zero -and $ownerId -eq $App.Id -and $info.ProcessId -eq $App.Id) 'Das UIA-Fenster gehört nicht zum gestarteten Testprozess.'
    return $handle
}

function Find-Window {
    param([Diagnostics.Process]$App, [string]$Id)
    $byProcess = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $App.Id)
    $byId = [System.Windows.Automation.PropertyCondition]::new(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty, $Id)
    $condition = [System.Windows.Automation.AndCondition]::new([System.Windows.Automation.Condition[]]@($byProcess, $byId))
    $rootElement = [System.Windows.Automation.AutomationElement]::RootElement
    $match = $rootElement.FindFirst([System.Windows.Automation.TreeScope]::Children, $condition)
    if ($null -ne $match -or $Id -eq 'mainWindow') { return $match }
    # WPF kann modale Fenster als Kinder ihres Owners veröffentlichen.
    # Keine globale Suche in Bedienelementen fremder Anwendungen.
    foreach ($owned in $rootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $byProcess)) {
        $match = $owned.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
        if ($null -ne $match) { return $match }
    }
}

function Find-Control {
    param([System.Windows.Automation.AutomationElement]$Window, [string]$Id, [string]$Name)
    if ($Id) {
        $condition = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::AutomationIdProperty, $Id)
    }
    else {
        $condition = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::NameProperty, $Name)
    }
    return $Window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
}

# Der Windows-Dateidialog ist ein untergeordnetes Fenster der laufenden App.
# Nur dessen Dateinamensfeld bedienen, niemals Tasten an das aktive Fenster senden.
function Select-DialogFile {
    param($App, $Main, $Button, $FileName, [switch]$Save)
    Invoke-Control $Main $Button
    $dialog = Wait-Observation $App 'Dateidialog' {
        $byClass = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::ClassNameProperty, '#32770')
        $candidate = $Main.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $byClass)
        if ($null -ne $candidate -and $candidate.Current.ProcessId -eq $App.Id) { $candidate }
    }
    $dialogHandle = Get-OwnedHwnd $dialog $App
    $entry = Wait-Observation $App 'Dateiname im Dateidialog' {
        $slot = Find-Control $dialog 'FileNameControlHost'
        if ($null -eq $slot) { $slot = Find-Control $dialog '1148' }
        if ($null -ne $slot) {
            $edit = [System.Windows.Automation.ControlType]::Edit
            if ($slot.Current.ControlType -eq $edit) { $slot }
            else {
                $condition = [System.Windows.Automation.PropertyCondition]::new(
                    [System.Windows.Automation.AutomationElement]::ControlTypeProperty, $edit)
                $slot.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
            }
        }
    }
    $value = Get-Pattern $entry ([System.Windows.Automation.ValuePattern]::Pattern)
    $entry.SetFocus()
    Assert-Check (($Save -or [IO.File]::Exists($FileName)) -and [IO.Path]::IsPathRooted($FileName)) 'Testpfad fehlt.'
    $value.SetValue($FileName)
    Assert-Check ($value.Current.Value -ceq $FileName) 'Dateiname im Dateidialog stimmt nicht überein.'
    # Die Shell meldet IDOK mitunter als Pane. Auch der erste Listeneintrag
    # trägt die ID 1. Nur die native Schaltfläche dieses Dialogs betätigen.
    $openButton = Wait-Observation $App 'Öffnen-Knopf' {
        $handle = [PmtDesktopNative]::GetDlgItem($dialogHandle, 1)
        if ($handle -ne [IntPtr]::Zero) {
            $open = [System.Windows.Automation.AutomationElement]::FromHandle($handle)
            if ($open.Current.ClassName -eq 'Button' -and $open.Current.IsEnabled -and
                !$open.Current.IsOffscreen -and (Get-OwnedHwnd $open $App) -eq $handle) { $handle }
        }
    }
    Assert-Check ([PmtDesktopNative]::PostMessage($openButton, 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero)) 'BM_CLICK fehlgeschlagen.'
    [void](Wait-Observation $App 'Schließen des Dateidialogs' {
        ![PmtDesktopNative]::IsWindowVisible($dialogHandle)
    })
}

function Test-Profiles {
    param($App, $Main, $Variant, $Settings)
    Invoke-Control $Main 'manageProfiles'
    $window = Wait-Observation $App 'Profilverwaltung' { Find-Window $App 'profilesWindow' }
    $name = 'Büro PMT'
    $exchange = Join-Path $privateRun ($Variant.Substring(3) + "-export.json")
    if ($Variant.StartsWith('de-')) {
        $inputField = Require-Control $window 'newProfileName'
        # Die CLI speichert Profilnamen in NFC. Den Rückweg aus einer
        # zerlegten Eingabe einschließlich der aktiven Auswahl prüfen.
        (Get-Pattern $inputField ([System.Windows.Automation.ValuePattern]::Pattern)).SetValue(
            $name.Normalize([Text.NormalizationForm]::FormD))
        Invoke-Control $window 'profileCreate'
    } else {
        Select-DialogFile $App $window 'profileImport' $exchange
    }
    $stored = Wait-Observation $App 'gespeichertes Profil' {
        $files = @(Get-ChildItem (Join-Path $Settings 'Profiles') -Filter '*.json' -File -ErrorAction SilentlyContinue)
        if ($files.Count -eq 1 -and (Find-Control $window 'profileExport').Current.IsEnabled) { $files[0] }
    }
    $json = Get-Content -LiteralPath $stored.FullName -Encoding UTF8 -Raw | ConvertFrom-Json
    Assert-Check ($json.name -ceq $name) 'Name des gespeicherten Profils weicht ab.'
    if ($Variant.StartsWith('de-')) {
        Assert-Check (!(Require-Control $window 'profileUpdate').Current.IsEnabled) 'Unverändertes Profil kann überschrieben werden.'
        Select-DialogFile $App $window 'profileExport' $exchange -Save
        [void](Wait-Observation $App 'exportiertes Profil' { [IO.File]::Exists($exchange) })
    }
    [void](Wait-Observation $App 'Ende der Profilaktion' { (Find-Control $window 'profileExport').Current.IsEnabled })
    Save-WindowPng $window $App (Join-Path $evidence "$Variant-profiles.png")
    if ($Variant.StartsWith('de-')) {
        (Get-Pattern $window ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
        [void](Wait-Observation $App 'automatische Profilwahl nach Speichern' {
            $picker = Find-Control $Main 'conversionProfile'
            if (!$Main.Current.IsEnabled -or !$picker) { return $false }
            $active = (Get-Pattern $picker ([System.Windows.Automation.SelectionPattern]::Pattern)).Current.GetSelection()
            $active.Count -eq 1 -and $active[0].Current.Name -ceq $name
        })
        $options = Get-Pattern (Require-Control $Main 'conversionOptions') ([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
        $options.Expand()
        $report = Wait-Observation $App 'Berichtsoption im Profil' { Find-Control $Main 'conversionReport' }
        $toggle = Get-Pattern $report ([System.Windows.Automation.TogglePattern]::Pattern)
        Assert-Check ($toggle.Current.ToggleState -eq 'Off') 'Das Profil enthält unerwartet eine Berichtsoption.'
        $toggle.Toggle()
        [void](Wait-Observation $App 'eingeschalteter Bericht' { $toggle.Current.ToggleState -eq 'On' })
        $options.Collapse()
        Invoke-Control $Main 'manageProfiles'
        $window = Wait-Observation $App 'Verwaltung des geänderten Profils' { Find-Window $App 'profilesWindow' }
        Invoke-Control $window 'profileUpdate'
        [void](Wait-Observation $App 'gespeicherte Änderung der Berichtsoption' {
            if (!(Find-Control $window 'profileExport').Current.IsEnabled -or
                (Find-Control $window 'profileUpdate').Current.IsEnabled) { return $false }
            (Get-Content -LiteralPath $stored.FullName -Encoding UTF8 -Raw | ConvertFrom-Json).options.conversionReport -eq $true
        })
        Write-Verbose 'Automatische Profilwahl, Änderung und gespeicherter Bericht geprüft.'
    }
    if ($Variant -eq 'de-light') {
        $inputField = Require-Control $window 'newProfileName'
        (Get-Pattern $inputField ([System.Windows.Automation.ValuePattern]::Pattern)).SetValue('Profilkopie')
        Invoke-Control $window 'profileDuplicate'
        [void](Wait-Observation $App 'Profilkopie' {
            $files = @(Get-ChildItem (Join-Path $Settings 'Profiles') -Filter '*.json' -File)
            $files.Count -eq 2 -and (Find-Control $window 'profileReload').Current.IsEnabled
        })
        Assert-Check (!(Require-Control $window 'profileUpdate').Current.IsEnabled) 'Die gerade erstellte Kopie gilt als geändert.'
        (Get-Pattern $window ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
        [void](Wait-Observation $App 'automatische Profilwahl nach Duplizieren' {
            $picker = Find-Control $Main 'conversionProfile'
            if (!$Main.Current.IsEnabled -or !$picker) { return $false }
            $active = (Get-Pattern $picker ([System.Windows.Automation.SelectionPattern]::Pattern)).Current.GetSelection()
            $active.Count -eq 1 -and $active[0].Current.Name -ceq 'Profilkopie'
        })
        Invoke-Control $Main 'manageProfiles'
        $window = Wait-Observation $App 'Verwaltung der Profilkopie' { Find-Window $App 'profilesWindow' }
        Invoke-Control $window 'profileReload'
        [void](Wait-Observation $App 'erneut geladenes Profil' {
            (Find-Control $window 'profileExport').Current.IsEnabled -and
                (Find-Control $window 'profileRefresh').Current.IsEnabled
        })
        Invoke-Control $window 'profileRefresh'
        [void](Wait-Observation $App 'aktuelle Profilliste' { (Find-Control $window 'profileExport').Current.IsEnabled })
        Write-Verbose 'Duplizieren, erneutes Laden und Aktualisieren der Profilliste geprüft.'
    }
    (Get-Pattern $window ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
    [void](Wait-Observation $App 'geschlossene Profilverwaltung' { $Main.Current.IsEnabled })
}

function Test-ReceiptDrag {
    param($App, $Window)
    $canvas = Require-Control $Window 'receiptCanvas'
    $rect = $canvas.Current.BoundingRectangle
    $target = Get-OwnedHwnd $Window $App
    $origin = [PmtDesktopNative+Point]::new()
    Assert-Check ([PmtDesktopNative]::ClientToScreen($target, [ref]$origin)) 'Keine Position für die Belegfläche.'
    # WPF liest die Position während der Mausaufzeichnung erneut vom Desktop.
    # Nur den sichtbaren Editor der Test-App ansteuern, keine globalen Klicks.
    Assert-Focus $Window $App 'receiptCanvas'
    $original = [PmtDesktopNative+Point]::new()
    Assert-Check ([PmtDesktopNative]::GetCursorPos([ref]$original)) 'Mausposition fehlt.'
    try {
        foreach ($step in @(@(512, 0, 0.06, 0.10), @(513, 1, 0.06, 0.10),
                            @(512, 1, 0.45, 0.18), @(514, 0, 0.45, 0.18))) {
            $screen = [PmtDesktopNative+Point]::new()
            $screen.X = [int]($rect.X + $rect.Width * $step[2])
            $screen.Y = [int]($rect.Y + $rect.Height * $step[3])
            $x = $screen.X - $origin.X
            $y = $screen.Y - $origin.Y
            Assert-Check ($x -gt 0 -and $x -lt 32768 -and $y -gt 0 -and $y -lt 32768) 'Bereich liegt außerhalb der Seite.'
            Assert-Check ([PmtDesktopNative]::GetForegroundWindow() -eq $target -and
                [PmtDesktopNative]::WindowFromPoint($screen) -eq $target) 'Der Belegeditor ist verdeckt.'
            Assert-Check ([PmtDesktopNative]::SetCursorPos($screen.X, $screen.Y)) 'Mausposition konnte nicht gesetzt werden.'
            Start-Sleep -Milliseconds 80
            $point = [IntPtr](($y -shl 16) -bor $x)
            Assert-Check ([PmtDesktopNative]::PostMessage($target, $step[0], [IntPtr]$step[1], $point)) 'Mausereignis nicht zugestellt.'
            Start-Sleep -Milliseconds 100
        }
    } finally { [void][PmtDesktopNative]::SetCursorPos($original.X, $original.Y) }
    [void](Wait-Observation $App 'Rahmenauswahl auf dem Beleg' {
        $area = Find-Control $Window 'receiptSelectedRegion'
        $null -ne $area -and $area.Current.Name -match 'mm'
    })
    Invoke-Control $Window 'receiptClearRegion'
    [void](Wait-Observation $App 'aufgehobene Rahmenauswahl' { $null -eq (Find-Control $Window 'receiptSelectedRegion') })
    Write-Verbose 'Rahmenauswahl und Aufheben geprüft.'
}

function Test-ReceiptExport {
    param($App, $Window, $Documents)
    Assert-Focus $Window $App 'receiptCanvas'
    $target = Get-OwnedHwnd $Window $App
    # Pfeil rechts markiert das erste Wort, Escape hebt die Markierung auf.
    foreach ($key in @(39, 27)) {
        Assert-Check ([PmtDesktopNative]::PostMessage($target, 256, [IntPtr]$key, [IntPtr]1)) 'Taste nicht zugestellt.'
        [void][PmtDesktopNative]::PostMessage($target, 257, [IntPtr]$key, [IntPtr](-1073741823))
        [void](Wait-Observation $App "Textauswahl mit Taste $key" {
            $selected = Find-Control $Window 'receiptSelectedRegion'
            ($key -eq 39) -eq ($null -ne $selected -and !$selected.Current.IsOffscreen)
        })
    }
    $mask = Join-Path $Documents 'mask.json'
    $export = Join-Path $Documents 'receipt-export.json'
    $field = @{ id = [guid]::NewGuid().ToString(); name = 'Line'; rule = @{
        region = @{ page = 0; rectangle = @{ x = 1; y = 1; width = 206; height = 294 } }
    }}
    $spec = @{ version = 1; partner = 'Vendor'; documentType = 'Invoice'; fields = @($field) }
    [IO.File]::WriteAllText($mask, ($spec | ConvertTo-Json -Depth 7), [Text.UTF8Encoding]::new($false))
    $original = (Get-FileHash -LiteralPath $mask).Hash
    Select-DialogFile $App $Window 'receiptLoadMask' $mask
    [void](Wait-Observation $App 'ausgewertete Maske' {
        (Find-Control $Window 'receiptExportJson').Current.IsEnabled
    })
    Select-DialogFile $App $Window 'receiptExportJson' $export -Save
    [void](Wait-Observation $App 'Belegausgabe' { [IO.File]::Exists($export) })
    $result = Get-Content -LiteralPath $export -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-Check ($result.data.Line -ceq 'Receipt 12345' -and !$result.needsReview) 'Abweichender Wert im Belegexport.'
    Assert-Check ($result.sources.Line[0].page -eq 0 -and $result.sources.Line[0].origin -eq 'embeddedText') 'Falsche Belegquelle.'
    Assert-Check ((Get-FileHash -LiteralPath $mask).Hash -eq $original) 'Maske wurde unerwartet verändert.'
    Write-Verbose 'Belegauswahl, Laden der Maske, Wert, Herkunft und Export geprüft.'
}

function Test-ReceiptBatch {
    param($App, $Main, $Documents, $Pdf)
    $second = Join-Path $Documents 'Zweiter Beleg.pdf'
    [IO.File]::Copy($Pdf, $second, $false)
    $mask = Join-Path $Documents 'mask.json'
    $hash = (Get-FileHash -LiteralPath $Pdf).Hash
    $maskHash = (Get-FileHash -LiteralPath $mask).Hash
    Invoke-Control $Main 'receiptBatch'
    $batch = Wait-Observation $App 'Maskenstapel mit Belegen' { Find-Window $App 'receiptBatchWindow' }
    $invalid = Join-Path $Documents 'incomplete-mask.json'
    [IO.File]::WriteAllText($invalid, '{}')
    Select-DialogFile $App $batch 'receiptBatchChooseMask' $invalid
    [void](Wait-Observation $App 'Ablehnung einer unvollständigen Stapelmaske' {
        $status = Find-Control $batch 'receiptBatchStatus'
        $null -ne $status -and $status.Current.Name -match 'Invalid mask JSON'
    })
    Select-DialogFile $App $batch 'receiptBatchChooseMask' $mask
    [void](Wait-Observation $App 'geladene Stapelmaske' {
        $choose = Find-Control $batch 'receiptBatchChooseFiles'
        $null -ne $choose -and $choose.Current.IsEnabled -and $null -ne (Find-Control -Window $batch -Name 'mask.json')
    })
    foreach ($path in @($Pdf, $second)) {
        Select-DialogFile $App $batch 'receiptBatchChooseFiles' $path
        [void](Wait-Observation $App 'Datei in der Stapelliste' {
            Find-Control -Window $batch -Name ([IO.Path]::GetFileName($path))
        })
    }
    Invoke-Control $batch 'receiptBatchApply'
    [void](Wait-Observation $App 'zwei abgeschlossene Belege' {
        # Während des Laufs ersetzt die Abbruchtaste die Starttaste.
        $apply = Find-Control $batch 'receiptBatchApply'
        $status = Find-Control $batch 'receiptBatchStatus'
        $null -ne $apply -and $apply.Current.IsEnabled -and $null -ne $status -and $status.Current.Name -match '^2 von 2'
    })
    foreach ($path in @($Pdf, $second)) {
        $result = Get-Content -LiteralPath "$path.json" -Raw -Encoding UTF8 | ConvertFrom-Json
        Assert-Check ($result.data.Line -ceq 'Receipt 12345' -and !$result.needsReview -and
            $result.sources.Line[0].origin -eq 'embeddedText') 'Wert oder Herkunft im Belegstapel falsch.'
        Assert-Check ((Get-FileHash -LiteralPath $path).Hash -eq $hash) 'Beleg im Stapel verändert.'
    }
    Assert-Check ((Get-FileHash -LiteralPath $mask).Hash -eq $maskHash) 'Stapelmaske verändert.'
    (Get-Pattern $batch ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
    Write-Verbose 'Zwei PDF-Belege über die Stapelansicht ausgewertet und beide JSON-Dateien geprüft.'

    # Mit pauschalen Unicode-Escapes überschreitet schon der Text der
    # Arbeitskopie 1 MB. Die eigentliche UTF-8-Maske ist weniger als halb so groß.
    [void](Wait-Observation $App 'Rückkehr aus dem Belegstapel' { $Main.Current.IsEnabled })
    $large = Join-Path $Documents 'unicode-mask.json'
    $third = Join-Path $Documents 'Dritter Beleg.pdf'
    [IO.File]::Copy($Pdf, $third, $false)
    $label = 'ä' * 200
    $fields = foreach ($index in 1..500) {
        @{ id = [guid]::NewGuid().ToString(); name = "$label$index"
           rule = @{ rightOf = @{ label = $label; kind = 'identifier' } } }
    }
    $spec = @{ version = 1; partner = 'Vendor'; documentType = 'Invoice'; fields = $fields }
    [IO.File]::WriteAllText($large, ($spec | ConvertTo-Json -Compress -Depth 7), [Text.UTF8Encoding]::new($false))
    Assert-Check ((Get-Item -LiteralPath $large).Length -lt 500000) 'Die UTF-8-Testmaske ist zu groß.'
    $original = (Get-FileHash -LiteralPath $large).Hash
    Invoke-Control $Main 'receiptBatch'
    $batch = Wait-Observation $App 'neuer Belegstapel' { Find-Window $App 'receiptBatchWindow' }
    Select-DialogFile $App $batch 'receiptBatchChooseMask' $large
    [void](Wait-Observation $App 'geladene Unicode-Maske' { Find-Control -Window $batch -Name 'unicode-mask.json' })
    Select-DialogFile $App $batch 'receiptBatchChooseFiles' $third
    [void](Wait-Observation $App 'Beleg für die Unicode-Maske' { (Require-Control $batch 'receiptBatchApply').Current.IsEnabled })
    Invoke-Control $batch 'receiptBatchApply'
    [void](Wait-Observation $App 'Belegergebnis der Unicode-Maske' { Find-Control $batch 'receiptBatchReview' })
    $result = Get-Content -LiteralPath "$third.json" -Raw -Encoding UTF8 | ConvertFrom-Json
    $names = @($result.data.PSObject.Properties.Name)
    Assert-Check ($result.needsReview -and $names.Count -eq 500 -and $names -ccontains "${label}500") 'Felder der Unicode-Maske fehlen.'
    Assert-Check ((Get-FileHash -LiteralPath $large).Hash -eq $original -and
        (Get-FileHash -LiteralPath $third).Hash -eq $hash) 'Unicode-Maske oder Beleg verändert.'
    (Get-Pattern $batch ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
    Write-Verbose 'Unicode-Maske mit 500 Feldern über den Belegstapel geprüft.'
}

function Test-SelectionProfile {
    param($App, $Main, $Variant, $Documents, $Settings)
    $pdf = Join-Path $Documents 'selection.pdf'
    [IO.File]::Copy((Get-Item -LiteralPath $ReceiptPdf).FullName, $pdf, $false)
    $hash = (Get-FileHash -LiteralPath $pdf -Algorithm SHA256).Hash
    # Der Fenstertitel ist schon vor dem asynchronen Laden der Profile sichtbar.
    [void](Wait-Observation $App 'abgeschlossene Profilinitialisierung' {
        $picker = Find-Control $Main 'conversionProfile'
        $picker -and $picker.Current.IsEnabled
    })
    Select-DialogFile $App $Main 'selectionChoose' $pdf
    $window = Wait-Observation $App 'verifizierte Seitenauswahl' {
        $dialog = Find-Window $App 'selectionWindow'
        if ($dialog) {
            $convert = Find-Control $dialog 'selectionConvert'
            if ($convert -and $convert.Current.IsEnabled) { $dialog }
        }
    }
    Assert-Focus $window $App 'selectionPositions'
    # Kontextmenütaste nur an das eigene Fenster schicken.
    $target = Get-OwnedHwnd $window $App
    Assert-Check ([PmtDesktopNative]::PostMessage($target, 256, [IntPtr]93, [IntPtr]1)) 'Kontextmenütaste nicht zugestellt.'
    Assert-Check ([PmtDesktopNative]::PostMessage($target, 257, [IntPtr]93, [IntPtr](-1073741823))) 'Kontextmenütaste nicht losgelassen.'
    $save = Wait-Observation $App 'Auswahl als Profil speichern' { Find-Window $App 'selectionSaveProfile' }
    (Get-Pattern $save ([System.Windows.Automation.InvokePattern]::Pattern)).Invoke()
    $prompt = Wait-Observation $App 'Name des Auswahlprofils' { Find-Window $App 'textDialog' }
    $geometry = Assert-WindowGeometry $prompt $App 490 260
    $title = if ($Variant.StartsWith('de-')) { 'Profil speichern' } else { 'Save Profile' }
    Assert-Check ($prompt.Current.Name -ceq $title) 'Falscher Titel des Namensdialogs.'
    Assert-Focus $prompt $App 'dialogValue'
    $field = Get-Pattern (Require-Control $prompt 'dialogValue') ([System.Windows.Automation.ValuePattern]::Pattern)
    $field.SetValue('  ')
    Assert-Check (!(Require-Control $prompt 'dialogAccept').Current.IsEnabled) 'Leerer Profilname zugelassen.'
    $name = 'Büro 1'
    $field.SetValue($name)
    [void](Wait-Observation $App 'gültiger Profilname' { (Find-Control $prompt 'dialogAccept').Current.IsEnabled })
    Save-WindowPng $prompt $App (Join-Path $evidence "$Variant-profileName.png")
    Invoke-Control $prompt 'dialogAccept'
    $file = Wait-Observation $App 'gespeicherte Seitenauswahl' {
        $files = @(Get-ChildItem (Join-Path $Settings 'Profiles') -Filter '*.json' -File -ErrorAction SilentlyContinue)
        if ($files.Count -eq 1 -and $window.Current.IsEnabled -and (Find-Control $window 'selectionConvert').Current.IsEnabled) { $files[0] }
    }
    $savedProfile = Get-Content -LiteralPath $file.FullName -Encoding UTF8 -Raw | ConvertFrom-Json
    $binding = $savedProfile.documentBinding
    Assert-Check ($savedProfile.name -ceq $name -and $binding.sha256 -eq $hash -and
        $binding.byteCount -eq (Get-Item -LiteralPath $pdf).Length -and
        $binding.selection.pdfPages -ceq '1') 'Falscher Profilname, Dateiinhalt oder Seitenbereich.'
    Assert-Check ((Get-FileHash -LiteralPath $pdf -Algorithm SHA256).Hash -eq $hash) 'PDF-Quelle verändert.'
    Invoke-Control $window 'selectionCancel'
    [void](Wait-Observation $App 'Rückkehr zur Hauptansicht' { $Main.Current.IsEnabled })
    return [ordered]@{ dialog = $geometry; binding = $binding; name = $savedProfile.name }
}

function Test-DocumentWindows {
    param($App, $Main, $Variant, $Documents)
    Invoke-Control $Main 'receiptWorkspace'
    [void](Wait-Observation $App 'sichtbarer Belegbereich' {
        $control = Find-Control $Main 'receiptBatch'
        $control -and !$control.Current.IsOffscreen
    })
    Invoke-Control $Main 'receiptBatch'
    $batch = Wait-Observation $App 'Maskenstapel' { Find-Window $App 'receiptBatchWindow' }
    [void](Require-Control $batch 'receiptBatchChooseFiles')
    [void](Require-Control $batch 'receiptBatchChooseMask')
    Save-WindowPng $batch $App (Join-Path $evidence "$Variant-batch.png")
    (Get-Pattern $batch ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
    Invoke-Control $Main 'convertWorkspace'
    if (!$ReceiptPdf) { return }
    $pdf = Join-Path $Documents 'receipt.pdf'
    [IO.File]::Copy((Get-Item -LiteralPath $ReceiptPdf).FullName, $pdf, $false)
    $hash = (Get-FileHash -LiteralPath $pdf).Hash
    foreach ($case in @(
        @('selectionChoose', 'selectionWindow', 'selectionConvert', 'selection'),
        @('chooseReceipt', 'receiptEditor', 'receiptSourceStatus', 'receipt')
    )) {
        if ($case[1] -eq 'receiptEditor') {
            Invoke-Control $Main 'receiptWorkspace'
            [void](Wait-Observation $App 'sichtbare Belegauswahl' {
                $control = Find-Control $Main 'chooseReceipt'
                $control -and !$control.Current.IsOffscreen
            })
        }
        Select-DialogFile $App $Main $case[0] $pdf
        $window = Wait-Observation $App $case[1] {
            $window = Find-Window $App $case[1]
            if ($null -eq $window) { $window = Find-Control $Main $case[1] }
            if ($null -ne $window) {
                $control = Find-Control $window $case[2]
                if ($null -ne $control -and $control.Current.IsEnabled) {
                    if ($case[1] -ne 'receiptEditor' -or
                        $control.Current.Name -match '^(Click a word|Klicke auf ein Wort)') { $window }
                }
            }
        }
        Save-WindowPng $window $App (Join-Path $evidence "$Variant-$($case[3]).png")
        if ($case[1] -eq 'receiptEditor' -and $Variant -eq 'de-light') {
            Test-ReceiptExport $App $window $Documents
        }
        if ($case[1] -eq 'receiptEditor' -and $Variant -eq 'en-dark') {
            Test-ReceiptDrag $App $window
        }
        if ($case[1] -eq 'selectionWindow' -and $Variant -eq 'en-light') {
            Invoke-Control $window 'selectionConvert'
            [void](Wait-Observation $App 'konvertierte Seitenauswahl' { Find-Control $Main 'showPreview' })
            $results = @(Get-ChildItem -LiteralPath $Documents -Filter '*.md' -File -Recurse |
                Where-Object { (Get-Content -LiteralPath $_.FullName -Encoding UTF8 -Raw) -match 'Receipt 12345' })
            Assert-Check ($results.Count -eq 1) 'Die Seitenauswahl lieferte nicht den erwarteten Text.'
            Invoke-Control $Main 'resetConversion'
            [void](Wait-Observation $App 'Auswahl nach PDF-Konvertierung' { Find-Control $Main 'chooseDocuments' })
            Write-Verbose 'Konvertierung der ausgewählten PDF-Seite geprüft.'
        } else {
            (Get-Pattern $window ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
        }
        [void](Wait-Observation $App 'Rückkehr zur Dateiauswahl' { $Main.Current.IsEnabled })
        Assert-Check ((Get-FileHash -LiteralPath $pdf).Hash -eq $hash) 'Beleg-PDF wurde geändert.'
    }
    # Der echte PDF-Auftrag bleibt lange genug aktiv, um vor seiner
    # Veröffentlichung über den normalen WPF-Knopf abzubrechen.
    if ($Variant -eq 'de-light') {
        # Eine reine Bildseite muss eine verständliche Ablehnung liefern.
        # Anschließend muss dieselbe Instanz einen gültigen Stapel verarbeiten.
        $scan = Join-Path $Documents 'Ohne Text.pdf'
        @'
from pathlib import Path
import sys
sys.path.insert(0, sys.argv[1])
from verify_receipts import pdf_page
Path(sys.argv[2]).write_bytes(pdf_page(0, 1, b"q 240 0 0 400 20 20 cm BI /W 1 /H 1 /CS /RGB /BPC 8 /F /AHx ID AAAAAA> EI Q"))
'@ | python.exe -B - $PSScriptRoot $scan
        if ($LASTEXITCODE) { throw 'Bild-PDF konnte nicht angelegt werden.' }
        Select-DialogFile $App $Main 'chooseReceipt' $scan
        $editor = Wait-Observation $App 'Beleg ohne Textebene' { Find-Window $App 'receiptEditor' }
        [void](Wait-Observation $App 'Hinweis zur fehlenden Textebene' {
            $status = Find-Control $editor 'receiptEditorStatus'
            $null -ne $status -and $status.Current.Name -match 'no usable embedded text'
        })
        (Get-Pattern $editor ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
        [void](Wait-Observation $App 'Hauptfenster nach fehlender Textebene' { $Main.Current.IsEnabled })
        Test-ReceiptBatch $App $Main $Documents $pdf
        Invoke-Control $Main 'convertWorkspace'
        [void](Wait-Observation $App 'sichtbare Dateiauswahl' {
            $control = Find-Control $Main 'chooseDocuments'
            $control -and !$control.Current.IsOffscreen
        })
        $before = @(Get-ChildItem -LiteralPath $Documents -Force | ForEach-Object Name)
        Select-DialogFile $App $Main 'chooseDocuments' $pdf
        [void](Wait-Observation $App 'laufender PDF-Auftrag' { Find-Control $Main 'cancelConversion' })
        Invoke-Control $Main 'cancelConversion'
        [void](Wait-Observation $App 'Wiederholung nach Abbruch' { Find-Control $Main 'retryConversion' })
        Assert-Check ($null -ne (Find-Control -Window $Main -Name 'Umwandlung abgebrochen')) 'Abbruchstatus fehlt.'
        $after = @(Get-ChildItem -LiteralPath $Documents -Force | ForEach-Object Name)
        Assert-Check (-not (Compare-Object $before $after)) 'Der Abbruch hinterließ eine Ausgabe.'
        Invoke-Control $Main 'retryConversion'
        [void](Wait-Observation $App 'erfolgreicher neuer PDF-Auftrag' { Find-Control $Main 'showPreview' })
        Assert-Check ((Get-FileHash -LiteralPath $pdf).Hash -eq $hash) 'Die Wiederholung änderte die Quelle.'
        $matches = @(Get-ChildItem -LiteralPath $Documents -Filter '*.md' -File -Recurse |
            Where-Object { (Get-Content -LiteralPath $_.FullName -Encoding UTF8 -Raw) -match 'Receipt 12345' })
        Assert-Check ($matches.Count -eq 1) 'Die Wiederholung enthält den Belegtext nicht genau einmal.'
    }
}

function Wait-Observation {
    param([Diagnostics.Process]$App, [string]$Description, [scriptblock]$Probe)
    $watch = [Diagnostics.Stopwatch]::StartNew()
    do {
        if ($App.HasExited) { throw "Die Testanwendung wurde mit Status $($App.ExitCode) beendet. Erwartet: $Description" }
        try {
            $value = & $Probe
            if ($value) { return $value }
        }
        catch [System.Windows.Automation.ElementNotAvailableException] {
            # Das Fenster baut seine Ergebnisansicht neu auf.
        }
        Start-Sleep -Milliseconds 150
    } while ($watch.Elapsed.TotalSeconds -lt $TimeoutSeconds)
    throw "Zeitüberschreitung beim Prüfen von $Description."
}

function Require-Control {
    param([System.Windows.Automation.AutomationElement]$Window, [string]$Id, [string]$ExpectedName)
    $control = Find-Control -Window $Window -Id $Id
    Assert-Check ($null -ne $control) "UIA-Steuerelement fehlt: $Id"
    Assert-Check ($control.Current.ProcessId -eq $Window.Current.ProcessId) "UIA-Steuerelement gehört zu einem anderen Prozess: $Id"
    if ($ExpectedName) {
        $actual = $control.Current.Name
        # Zugriffstasten-Markierung und typografisch gleiche Auslassungspunkte.
        Assert-Check ($actual.Replace('_', '').Replace('...', '…') -ceq $ExpectedName) "UIA-Name für $Id lautet '$actual'. Erwartet: '$ExpectedName'."
    }
    return $control
}

function Get-Pattern {
    param([System.Windows.Automation.AutomationElement]$Element, [System.Windows.Automation.AutomationPattern]$Pattern)
    $value = $null
    if (-not $Element.TryGetCurrentPattern($Pattern, [ref]$value)) {
        throw "Das Element '$($Element.Current.Name)' unterstützt $($Pattern.ProgrammaticName) nicht."
    }
    return $value
}

function Invoke-Control {
    param([System.Windows.Automation.AutomationElement]$Window, [string]$Id, [string]$ExpectedName)
    $control = Require-Control -Window $Window -Id $Id -ExpectedName $ExpectedName
    Assert-Check $control.Current.IsEnabled "Die Schaltfläche $Id ist deaktiviert."
    (Get-Pattern $control ([System.Windows.Automation.InvokePattern]::Pattern)).Invoke()
}

function Assert-WindowGeometry {
    param([System.Windows.Automation.AutomationElement]$Window, [Diagnostics.Process]$App,
        [double]$MinimumWidth, [double]$MinimumHeight)
    $handle = Get-OwnedHwnd $Window $App
    $bounds = $Window.Current.BoundingRectangle
    $dpi = [PmtDesktopNative]::GetDpiForWindow($handle)
    Assert-Check ($dpi -gt 0) 'Windows meldet keine gültige DPI für das Testfenster.'
    $scale = $dpi / 96.0
    Assert-Check (-not $bounds.IsEmpty -and -not $Window.Current.IsOffscreen -and
        $bounds.Width -ge ($MinimumWidth * $scale) -and $bounds.Height -ge ($MinimumHeight * $scale)) "Ungültige Fenstergeometrie ($bounds) bei $dpi DPI."
    $screen = [System.Windows.Forms.Screen]::FromHandle($handle).Bounds
    $overlapWidth = [Math]::Min($screen.Right, $bounds.Right) - [Math]::Max($screen.Left, $bounds.Left)
    $overlapHeight = [Math]::Min($screen.Bottom, $bounds.Bottom) - [Math]::Max($screen.Top, $bounds.Top)
    Assert-Check ($overlapWidth -ge $bounds.Width * 0.9 -and $overlapHeight -ge $bounds.Height * 0.9) "Das Testfenster liegt überwiegend außerhalb seines Bildschirms ($bounds, $screen)."
    return [ordered]@{ width = $bounds.Width; height = $bounds.Height; dpi = $dpi }
}

function Assert-Focus {
    param([System.Windows.Automation.AutomationElement]$Window, [Diagnostics.Process]$App, [string]$Id)
    $handle = Get-OwnedHwnd $Window $App
    [void](Wait-Observation $App "aktives Testfenster für $Id" {
        [PmtDesktopNative]::GetAncestor([PmtDesktopNative]::GetForegroundWindow(), 2) -eq $handle
    })
    $control = Require-Control -Window $Window -Id $Id
    Assert-Check $control.Current.IsKeyboardFocusable "Das Element $Id kann keinen Tastaturfokus erhalten."
    $control.SetFocus()
    [void](Wait-Observation $App "sichtbaren Tastaturfokus auf $Id" {
        $focused = [System.Windows.Automation.AutomationElement]::FocusedElement
        if ($null -eq $focused -or $focused.Current.ProcessId -ne $App.Id) { return $false }
        # WPF meldet den Expander als fokussiertes Element, obwohl der
        # Tastaturfokus auf dessen Schalter liegt. Nur den sichtbaren Kopf
        # prüfen, die aufgeklappte Gruppe darf höher als das Fenster sein.
        if ($Id -eq 'HeaderSite' -and $focused.Current.AutomationId -eq 'conversionOptions' -and
            $control.Current.HasKeyboardFocus) { $focused = $control }
        if ($focused.Current.AutomationId -ne $Id) { return $false }
        $area = $focused.Current.BoundingRectangle
        $outer = $Window.Current.BoundingRectangle
        # Die PDF-Zeichenfläche kann im ScrollViewer höher als das Fenster sein.
        if ($focused.Current.IsOffscreen -or $area.IsEmpty) { return $false }
        if ($Id -eq 'receiptCanvas') { return $outer.IntersectsWith($area) }
        $outer.Contains($area)
    })
}

function Test-TablePicker {
    param($Window, $App, $Labels)
    Assert-Focus $Window $App 'spreadsheetFormat'
    $picker = Require-Control $Window 'spreadsheetFormat'
    $selection = Get-Pattern $picker ([System.Windows.Automation.SelectionPattern]::Pattern)
    $menu = Get-Pattern $picker ([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
    $menu.Expand()
    $alternate = Wait-Observation $App 'sichtbarer Eintrag für Tabtexte' {
        $item = Find-Control -Window $picker -Name $Labels.tsv
        if ($item -and !$item.Current.IsOffscreen -and !$item.Current.BoundingRectangle.IsEmpty) { $item }
    }
    (Get-Pattern $alternate ([System.Windows.Automation.SelectionItemPattern]::Pattern)).Select()
    if ($menu.Current.ExpandCollapseState -eq 'Expanded') { $menu.Collapse() }
    [void](Wait-Observation $App 'Tabtext als ausgewähltes Format' {
        $selected = $selection.Current.GetSelection()
        $selected.Count -eq 1 -and $selected[0].Current.Name -ceq $Labels.tsv
    })
    # Pos1 in der geschlossenen Liste wählt den ersten Eintrag wieder aus.
    Assert-Focus $Window $App 'spreadsheetFormat'
    $target = Get-OwnedHwnd $Window $App
    Assert-Check ([PmtDesktopNative]::GetForegroundWindow() -eq $target) 'Falsches Fenster für die Tabellenwahl.'
    Assert-Check ([PmtDesktopNative]::PostMessage($target, 256, [IntPtr]36, [IntPtr]1)) 'Pos1 nicht zugestellt.'
    Assert-Check ([PmtDesktopNative]::PostMessage($target, 257, [IntPtr]36, [IntPtr](-1073741823))) 'Pos1 nicht losgelassen.'
    [void](Wait-Observation $App 'Markdown-Tabellen nach Pos1' {
        $selected = $selection.Current.GetSelection()
        $selected.Count -eq 1 -and $selected[0].Current.Name -ceq $Labels.tables
    })
    Write-Verbose 'Tabellenformat über die geöffnete Liste geändert und per Tastatur zurückgesetzt.'
}

function Test-SettingsWindow {
    param($Window, $App, $Variant, $Labels)
    $previous = Require-Control $Window 'chooseDocuments'
    $target = Get-OwnedHwnd $Window $App
    Assert-Check ([PmtDesktopNative]::GetForegroundWindow() -eq $target) 'Falsches Fenster für das Anwendungsmenü.'
    Assert-Check ([PmtDesktopNative]::PostMessage($target, 256, [IntPtr]121, [IntPtr]1)) 'F10 nicht zugestellt.'
    Assert-Check ([PmtDesktopNative]::PostMessage($target, 257, [IntPtr]121, [IntPtr](-1073741823))) 'F10 nicht losgelassen.'
    $item = Wait-Observation $App 'Einstellungen im geöffneten Dateimenü' {
        $action = Find-Window $App 'showSettings'
        if ($action -and !$action.Current.IsOffscreen) { $action }
    }
    (Get-Pattern $item ([System.Windows.Automation.InvokePattern]::Pattern)).Invoke()
    $dialog = Wait-Observation $App 'Einstellungsfenster' { Find-Window $App 'settingsWindow' }
    [void](Assert-WindowGeometry $dialog $App 460 152)
    foreach ($pair in @(@('appLanguage', $Labels.language), @('appAppearance', $Labels[$Variant.Split('-')[1]]))) {
        $field = Require-Control $dialog $pair[0]
        $value = (Get-Pattern $field ([System.Windows.Automation.SelectionPattern]::Pattern)).Current.GetSelection()
        Assert-Check ($value.Count -eq 1 -and $value[0].Current.Name -ceq $pair[1]) "Unerwartete Einstellung für $($pair[0])."
    }
    # Sprache und Erscheinungsbild liegen auf dem Mac im System bzw. Menü.
    # Der separate Windows-Dialog hat keine eigene SwiftUI-Referenz.
    Save-WindowPng $dialog $App (Join-Path $evidence "$Variant-settings.png")
    Assert-Focus $dialog $App 'appAppearance'
    Invoke-Control $dialog 'applySettings'
    [void](Wait-Observation $App 'Hauptfenster nach den Einstellungen' {
        # Nach dem Schließen des Dialogs ersetzt die App die komplette
        # Ansicht. Der alte Button kann dabei kurz wieder aktiv sein.
        $next = Find-Control $Window 'chooseDocuments'
        $null -ne $next -and $Window.Current.IsEnabled -and $next.Current.IsEnabled -and
            ![System.Windows.Automation.Automation]::Compare($previous, $next)
    })
    Write-Verbose 'F10, Sprache, Farbschema und Fokus im Einstellungsfenster geprüft.'
}

function Save-WindowPng {
    param([System.Windows.Automation.AutomationElement]$Window, [Diagnostics.Process]$App, [string]$Path)
    $handle = Get-OwnedHwnd $Window $App
    $rect = [PmtDesktopNative+Rect]::new()
    Assert-Check ([PmtDesktopNative]::IsWindowVisible($handle) -and
        [PmtDesktopNative]::GetWindowRect($handle, [ref]$rect)) 'Das Testfenster ist für den Prüfbeleg nicht sichtbar.'
    $width = $rect.Right - $rect.Left
    $height = $rect.Bottom - $rect.Top
    Assert-Check ($width -gt 0 -and $height -gt 0 -and $width -le 8000 -and $height -le 8000) "Ungültige Bildgröße: ${width} × ${height}."
    $bitmap = [System.Drawing.Bitmap]::new($width, $height, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $view = [IO.Path]::GetFileNameWithoutExtension($Path).Split('-')[-1]
        $paintIds = switch ($view) {
            'profileName' { 'dialogValue'; 'dialogAccept' }
            'start' { 'chooseDocuments'; 'conversionProfile' }
            'options' { 'spreadsheetFormat'; 'conversionProfile' }
            'result' { 'showPreview'; 'resultSearch' }
            'documents' { 'resultSearch'; 'chooseDocuments' }
            'failure' { 'retryConversion' }
            'queue' { 'pauseConversionQueue' }
            'receipts' { 'chooseReceipt'; 'receiptBatch' }
        }
        $textAreas = foreach ($id in $paintIds) {
            (Require-Control $Window $id).Current.BoundingRectangle
        }
        $painted = 0
        $watch = [Diagnostics.Stopwatch]::StartNew()
        do {
            Start-Sleep -Milliseconds 240
            [void][PmtDesktopNative]::DwmFlush()
            $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
            try {
                $hdc = $graphics.GetHdc()
                try {
                    # PrintWindow greift ausschließlich auf das geprüfte HWND zu.
                    $captured = [PmtDesktopNative]::PrintWindow($handle, $hdc, 2)
                }
                finally { $graphics.ReleaseHdc($hdc) }
            }
            finally { $graphics.Dispose() }
            foreach ($area in $textAreas) {
                if (![PmtDesktopNative]::HasText($bitmap, ($area.X - $rect.Left), ($area.Y - $rect.Top),
                    $area.Width, $area.Height)) { $captured = $false }
            }
            if ($captured -and [PmtDesktopNative]::IsPainted($bitmap, $view)) { $painted++ }
            else { $painted = 0 }
        } while ($painted -lt 2 -and $watch.Elapsed.TotalSeconds -lt 15)
        Assert-Check ($painted -eq 2) "Der erwartete Inhalt von $view wurde nicht vollständig gezeichnet."
        $colors = [Collections.Generic.HashSet[int]]::new()
        for ($y = 0; $y -lt $height; $y += 8) {
            for ($x = 0; $x -lt $width; $x += 8) {
                [void]$colors.Add($bitmap.GetPixel($x, $y).ToArgb())
            }
            if ($colors.Count -ge 5) { break }
        }
        Assert-Check ($colors.Count -ge 5) 'Der Prüfbeleg enthält keine erkennbar gezeichnete Fensteroberfläche.'
        $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
        $origin = [PmtDesktopNative+Point]::new()
        $client = [PmtDesktopNative+Rect]::new()
        Assert-Check ([PmtDesktopNative]::GetClientRect($handle, [ref]$client) -and
            [PmtDesktopNative]::ClientToScreen($handle, [ref]$origin)) 'Die Client-Geometrie fehlt.'
        $controls = foreach ($node in $Window.FindAll([System.Windows.Automation.TreeScope]::Descendants,
            [System.Windows.Automation.Condition]::TrueCondition)) {
            try {
                $current = $node.Current
                $bounds = $current.BoundingRectangle
                if ($current.ProcessId -ne $App.Id -or $bounds.IsEmpty -or $current.IsOffscreen) { continue }
                [ordered]@{
                    id = $current.AutomationId; role = $current.ControlType.ProgrammaticName
                    x = $bounds.X - $origin.X; y = $bounds.Y - $origin.Y
                    width = $bounds.Width; height = $bounds.Height
                    focusable = $current.IsKeyboardFocusable; focused = $current.HasKeyboardFocus
                }
            } catch [System.Windows.Automation.ElementNotAvailableException] { continue }
        }
        $geometry = [ordered]@{
            dpi = [PmtDesktopNative]::GetDpiForWindow($handle)
            x = $origin.X - $rect.Left; y = $origin.Y - $rect.Top
            width = $client.Right; height = $client.Bottom; controls = @($controls)
        }
        [IO.File]::WriteAllText([IO.Path]::ChangeExtension($Path, '.json'),
            ($geometry | ConvertTo-Json -Depth 6), [Text.UTF8Encoding]::new($false))
    }
    finally { $bitmap.Dispose() }
}

function Close-OwnedApp {
    param([Diagnostics.Process]$App)
    if ($App.HasExited) { return }
    foreach ($id in @('comparisonWindow', 'previewWindow')) {
        try {
            $window = Find-Window $App $id
            if ($null -ne $window) {
                [void](Get-OwnedHwnd $window $App)
                (Get-Pattern $window ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
            }
        }
        catch { Write-Verbose "Das Testfenster $id ließ sich nicht separat schließen." }
    }
    if ($App.HasExited) { return }
    try { [void]$App.CloseMainWindow() }
    catch [InvalidOperationException] { if (-not $App.HasExited) { throw } }
    if (-not $App.WaitForExit(6000)) {
        $App.Kill()
        if (-not $App.WaitForExit(6000)) { throw 'Der gestartete Testprozess ließ sich nicht beenden.' }
    }
}

function Remove-TestEntry {
    param([IO.FileSystemInfo]$Entry)
    $attributes = $Entry.Attributes
    if (($attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
        if ($Entry -is [IO.DirectoryInfo]) {
            foreach ($child in $Entry.EnumerateFileSystemInfos()) { Remove-TestEntry $child }
        }
        elseif (($attributes -band [IO.FileAttributes]::ReadOnly) -ne 0) {
            $Entry.Attributes = $attributes -band (-bnot [IO.FileAttributes]::ReadOnly)
        }
    }
    # DirectoryInfo.Delete() ohne Rekursion entfernt auch einen Link selbst.
    $Entry.Delete()
}

function Remove-TestData {
    param([string]$Path)
    # Unter x64-Emulation hält Windows teils noch Laufzeitabbilder gesperrt.
    for ($attempt = 0; $attempt -lt 180; $attempt++) {
        try {
            Remove-TestEntry ([IO.DirectoryInfo]::new($Path))
            return
        }
        catch [System.IO.IOException], [UnauthorizedAccessException] {
            if ($attempt -eq 179) { throw }
            Start-Sleep -Milliseconds 250
        }
    }
}

function New-BatchInputs {
    param([string]$Directory)
    $first = Join-Path $Directory 'Stapel A.csv'
    $second = Join-Path $Directory 'Stapel B.csv'
    $encoding = [Text.UTF8Encoding]::new($false)
    [IO.File]::WriteAllText($first, "Key,Value`r`nAlpha,711", $encoding)
    [IO.File]::WriteAllText($second, "Key,Value`r`nBeta,842", $encoding)
    return ('"{0}" "{1}"' -f $first, $second)
}

function Assert-BatchOutput {
    param([string]$Directory)
    foreach ($case in @(@('Stapel A', 'Alpha', '711'), @('Stapel B', 'Beta', '842'))) {
        $folder = Join-Path $Directory ($case[0] + '-markdown')
        $md = @(Get-ChildItem -LiteralPath $folder -Filter '*.md' -File)
        Assert-Check ($md.Count -eq 1) 'Unerwartete Anzahl Markdown-Dateien im Stapel.'
        $value = [IO.File]::ReadAllText($md[0].FullName)
        Assert-Check ($value.Contains($case[1]) -and $value.Contains($case[2])) 'Falsche Zuordnung im Stapel.'
    }
}

function Test-MissingFastra {
    param($App, $Main, $Labels)
    # Bei einer vorhandenen Registrierung kein fremdes Programm starten.
    foreach ($hive in 'CurrentUser', 'LocalMachine') {
        foreach ($view in 'Registry64', 'Registry32') {
            $rootKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, $view)
            try {
                $entry = $rootKey.OpenSubKey('SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\Fastra.exe')
                if ($null -ne $entry) {
                    $entry.Dispose()
                    Write-Verbose 'Fastra ist registriert. Negativtest übersprungen.'
                    return
                }
            }
            finally { $rootKey.Dispose() }
        }
    }
    Invoke-Control $Main 'openInFastra'
    [void](Wait-Observation $App 'Hinweis auf fehlendes Fastra' { Find-Control -Window $Main -Name $Labels.noFastra })
    Write-Verbose 'Hinweis auf fehlendes Fastra geprüft.'
}

function Test-SetupWindow {
    param([string]$Language, [string]$Action)
    $remove = $Action -eq 'uninstall'
    $cancel = if ($Language -eq 'de') { 'Abbrechen' } else { 'Cancel' }
    $apply = if ($Language -eq 'de') {
        if ($remove) { 'Deinstallieren' } else { 'Installieren' }
    } else {
        if ($remove) { 'Uninstall' } else { 'Install' }
    }
    $launch = [Diagnostics.ProcessStartInfo]::new()
    $launch.FileName = $resolvedExe
    $launch.WorkingDirectory = $privateRun
    $launch.Arguments = "$Action --lang $Language"
    $launch.UseShellExecute = $false
    foreach ($key in @('TMP', 'TEMP', 'TMPDIR', 'DOTNET_BUNDLE_EXTRACT_BASE_DIR')) {
        $launch.EnvironmentVariables[$key] = $privateRun
    }
    $app = [Diagnostics.Process]::Start($launch)
    try {
        [void]$app.Handle
        Assert-Check ($app.SessionId -eq $session) 'Setup läuft in einer anderen Sitzung.'
        $window = Wait-Observation $app 'Setup-Fenster' {
            $app.Refresh()
            if ($app.MainWindowHandle -ne [IntPtr]::Zero) {
                $candidate = [System.Windows.Automation.AutomationElement]::FromHandle($app.MainWindowHandle)
                if ($candidate.Current.ProcessId -eq $app.Id -and (Find-Control $candidate -Name $cancel)) { $candidate }
            }
        }
        $geometry = Assert-WindowGeometry $window $app 460 140
        $confirm = Find-Control $window -Name $apply
        $stop = Find-Control $window -Name $cancel
        foreach ($button in @($confirm, $stop)) {
            Assert-Check ($button -and $button.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and
                $button.Current.IsEnabled -and !$button.Current.IsOffscreen -and $button.Current.IsKeyboardFocusable -and
                $window.Current.BoundingRectangle.Contains($button.Current.BoundingRectangle)) "Setup-Schaltfläche fehlt für $Language/$Action."
        }
        $filter = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::CheckBox)
        $items = $window.FindAll([System.Windows.Automation.TreeScope]::Descendants, $filter)
        $expected = if ($remove) { 0 } else { 4 }
        Assert-Check ($items.Count -eq $expected) 'Unerwartete Anzahl von Setup-Optionen.'
        foreach ($item in $items) {
            Assert-Check ($item.Current.IsKeyboardFocusable -and !$item.Current.IsOffscreen -and
                $window.Current.BoundingRectangle.Contains($item.Current.BoundingRectangle)) 'Setup-Option abgeschnitten.'
            $toggle = Get-Pattern $item ([System.Windows.Automation.TogglePattern]::Pattern)
            $before = $toggle.Current.ToggleState
            $toggle.Toggle()
            Assert-Check ($toggle.Current.ToggleState -ne $before) 'Setup-Option unverändert.'
            $toggle.Toggle()
            Assert-Check ($toggle.Current.ToggleState -eq $before) 'Setup-Option nicht zurückgesetzt.'
        }
        $stop.SetFocus()
        [void](Wait-Observation $app 'Fokus auf Abbrechen' { $stop.Current.HasKeyboardFocus })
        Save-WindowPng $window $app (Join-Path $evidence "$Language-$Action.png")
        # Nie die Standardaktion auslösen. Ausschließlich Abbrechen aufrufen.
        (Get-Pattern $stop ([System.Windows.Automation.InvokePattern]::Pattern)).Invoke()
        Assert-Check ($app.WaitForExit(10000) -and $app.ExitCode -eq 0) 'Setup nicht sauber abgebrochen.'
        return [ordered]@{ language = $Language; action = $Action; dialog = $geometry; toggles = $expected; ok = $true }
    }
    finally {
        try { Close-OwnedApp $app }
        finally { $app.Dispose() }
    }
}

function Test-RunningBatchPause {
    $base = Join-Path $privateRun 'active-pause'
    $settings = Join-Path $base 'Settings'
    $inputs = Join-Path $base 'Inputs'
    [void][IO.Directory]::CreateDirectory($settings)
    [void][IO.Directory]::CreateDirectory($inputs)
    [IO.File]::WriteAllText((Join-Path $settings 'settings.json'),
        '{"Language":"de","Appearance":"light","AutomaticUpdates":false,"Conversion":{"Jobs":1}}')
    $first = Join-Path $inputs 'A-heavy.csv'
    $second = Join-Path $inputs 'B-later.csv'
    $third = Join-Path $inputs 'C-later.csv'
    $utf8 = [Text.UTF8Encoding]::new($false)
    $lines = @('Name,Value') + @(1..12000 | ForEach-Object { "Fixture row $_ with conversion work before the pause,42" })
    [IO.File]::WriteAllLines($first, [string[]]$lines, $utf8)
    [IO.File]::WriteAllLines($second, [string[]]@('Name,Value', 'Second,17'), $utf8)
    [IO.File]::WriteAllLines($third, [string[]]@('Name,Value', 'Third,9'), $utf8)
    $launch = [Diagnostics.ProcessStartInfo]::new($resolvedExe, ('"{0}" "{1}" "{2}"' -f $first, $second, $third))
    $launch.UseShellExecute = $false
    $launch.WorkingDirectory = [IO.Path]::GetDirectoryName($resolvedExe)
    $launch.EnvironmentVariables['PMT_SETTINGS_DIRECTORY'] = $settings
    $app = [Diagnostics.Process]::Start($launch)
    try {
        [void]$app.Handle
        $main = Wait-Observation $app 'Hauptfenster des laufenden Stapels' { Find-Window $app 'mainWindow' }
        [void](Wait-Observation $app 'laufendes erstes Dokument mit Pausenschalter' {
            $status = Find-Control $main 'conversionProgressStatus'
            $pause = Find-Control $main 'pauseBatchConversion'
            $status -and $status.Current.Name -like '*A-heavy.csv*' -and $pause -and $pause.Current.IsEnabled
        })
        Invoke-Control $main 'pauseBatchConversion'
        $output = Join-Path $inputs 'A-heavy-markdown\A-heavy.md'
        $pending = Join-Path $inputs 'B-later-markdown\B-later.md'
        [void](Wait-Observation $app 'fertiges erstes Dokument bei angeforderter Pause' {
            $pause = Find-Control $main 'pauseBatchConversion'
            [IO.File]::Exists($output) -and $pause -and $pause.Current.Name -eq 'Fortsetzen'
        })
        Assert-Check (![IO.File]::Exists($pending)) 'Das nächste Dokument wurde während der Pause fertig.'
        $before = (Get-FileHash -LiteralPath $output).Hash
        Start-Sleep -Milliseconds 600
        Assert-Check (![IO.File]::Exists($pending)) 'Der Stapel lief während der Pause weiter.'
        Invoke-Control $main 'pauseBatchConversion' 'Fortsetzen'
        [void](Wait-Observation $app 'fortgesetzter Stapel' {
            [IO.File]::Exists($pending) -and [IO.File]::Exists((Join-Path $inputs 'C-later-markdown\C-later.md')) -and
                (Find-Control $main 'batchResults')
        })
        Assert-Check ((Get-FileHash -LiteralPath $output).Hash -eq $before) 'Das fertige Dokument wurde erneut veröffentlicht.'
        Write-Verbose 'Der laufende Stapel beendet das aktive Dokument, wartet und setzt ohne neue Veröffentlichung fort.'
    }
    finally {
        try { Close-OwnedApp $app }
        finally { $app.Dispose() }
    }
}

function Test-BatchPlan {
    foreach ($action in @('batchPlanSkip', 'batchPlanRename')) {
        $base = Join-Path $privateRun $action
        $settings = Join-Path $base 'Settings'
        $inputs = Join-Path $base 'Inputs'
        $blocked = Join-Path $inputs 'Stapel B-markdown'
        [void][IO.Directory]::CreateDirectory($settings)
        [void][IO.Directory]::CreateDirectory($blocked)
        [IO.File]::WriteAllText((Join-Path $settings 'settings.json'),
            '{"Language":"de","Appearance":"light","ReviewBatch":true,"AutomaticUpdates":false}')
        $marker = Join-Path $blocked 'marker.txt'
        [IO.File]::WriteAllText($marker, 'Belegtes Ziel')
        $launch = [Diagnostics.ProcessStartInfo]::new($resolvedExe, (New-BatchInputs $inputs))
        $launch.UseShellExecute = $false
        $launch.WorkingDirectory = [IO.Path]::GetDirectoryName($resolvedExe)
        $launch.EnvironmentVariables['PMT_SETTINGS_DIRECTORY'] = $settings
        $app = [Diagnostics.Process]::Start($launch)
        try {
            [void]$app.Handle
            $main = Wait-Observation $app 'Hauptfenster der Vorprüfung' { Find-Window $app 'mainWindow' }
            $window = Wait-Observation $app 'berechnete Vorprüfung' {
                $window = Find-Window $app 'batchPlanWindow'
                if ($window) {
                    $button = Find-Control $window $action
                    if ($button -and $button.Current.IsEnabled) { $window }
                }
            }
            $status = Require-Control $window 'batchPlanStatus'
            Assert-Check ($status.Current.Name -eq '2 Quellen · 1 Zielkonflikt') 'Die Vorprüfung zeigt falsche Mengen an.'
            $firstOutput = Join-Path $inputs 'Stapel A-markdown'
            Assert-Check (![IO.Directory]::Exists($firstOutput)) 'Die Vorprüfung hat bereits eine Ausgabe angelegt.'
            Save-WindowPng $window $app (Join-Path $evidence "$action-plan.png")
            Invoke-Control $window $action
            [void](Wait-Observation $app 'Ergebnisse des vorgeprüften Stapels' { Find-Control $main 'batchResults' })
            Assert-Check ([IO.File]::ReadAllText($marker) -eq 'Belegtes Ziel') 'Das belegte Ziel wurde verändert.'
            $md = @(Get-ChildItem -LiteralPath $inputs -File -Recurse -Filter '*.md')
            $expected = if ($action -eq 'batchPlanSkip') { 1 } else { 2 }
            Assert-Check ($md.Count -eq $expected) 'Falsche Anzahl an Ausgaben nach der Vorprüfung.'
            Assert-Check (@($md | Where-Object { [IO.File]::ReadAllText($_.FullName).Contains('Alpha') }).Count -eq 1) 'Die freie Ausgabe fehlt.'
            if ($action -eq 'batchPlanRename') {
                Assert-Check (@($md | Where-Object {
                    $_.DirectoryName -ne $blocked -and [IO.File]::ReadAllText($_.FullName).Contains('Beta')
                }).Count -eq 1) 'Die Ausgabe am Alternativziel fehlt.'
            }
        }
        finally {
            try { Close-OwnedApp $app }
            finally { $app.Dispose() }
        }
    }
}

function Test-LargePreview {
    param($App, $Main, $Variant, $Documents, $Labels)
    Invoke-Control $Main 'resetConversion'
    $source = Join-Path $Documents 'Large preview.csv'
    $target = Join-Path $Documents 'Large preview-markdown\Large preview.md'
    $tail = 'LastPreviewRowNeedle'
    $lines = @('Name,Value') + @(1..15000 | ForEach-Object { "Fixture row $_ with enough content for paging,17" }) + @("$tail,789")
    [IO.File]::WriteAllLines($source, [string[]]$lines, [Text.UTF8Encoding]::new($false))
    $sourceHash = (Get-FileHash -LiteralPath $source).Hash
    Select-DialogFile $App $Main 'chooseDocuments' $source
    [void](Wait-Observation $App 'konvertierte große Vorschauquelle' { Find-Control $Main 'showPreview' })
    Assert-Check ((Get-Item -LiteralPath $target).Length -gt 3 * 256KB) 'Die Vorschaufixture ist zu klein.'
    Assert-Check (([IO.File]::ReadAllText($target)).Contains($tail)) 'Die Konvertierung hat die letzte Zeile verloren.'
    Invoke-Control $Main 'showPreview' $Labels.preview
    $preview = Wait-Observation $App 'Vorschau der großen Markdown-Datei' { Find-Window $App 'previewWindow' }
    $first = Wait-Observation $App 'sichtbarer erster Ausschnitt' {
        $range = Find-Control $preview 'previewExcerptRange'
        if ($range -and !$range.Current.IsOffscreen -and $range.Current.Name) { $range.Current.Name }
    }
    Invoke-Control $preview 'nextPreviewExcerpt'
    $second = Wait-Observation $App 'Anderer Ausschnitt nach Weiter' {
        $range = Find-Control $preview 'previewExcerptRange'
        if ($range -and $range.Current.Name -ne $first) { $range.Current.Name }
    }
    Invoke-Control $preview 'previousPreviewExcerpt'
    [void](Wait-Observation $App 'Erster Ausschnitt nach Zurück' {
        (Find-Control $preview 'previewExcerptRange').Current.Name -eq $first
    })
    $searchBox = Wait-Observation $App 'wieder aktivierte Suche nach Ausschnittwechsel' {
        $control = Find-Control $preview 'previewSearch'
        if ($control -and $control.Current.IsEnabled) { $control }
    }
    $field = Get-Pattern $searchBox ([System.Windows.Automation.ValuePattern]::Pattern)
    $field.SetValue($tail)
    [void](Wait-Observation $App 'Suchaktion für lange Markdown-Datei' {
        $next = Find-Control $preview 'nextPreviewMatch'
        $next -and $next.Current.IsEnabled
    })
    Invoke-Control $preview 'nextPreviewMatch'
    [void](Wait-Observation $App 'Suchtreffer im letzten Ausschnitt' {
        $raw = Find-Control -Window $preview -Name $Labels.raw
        if (!$raw -or $raw.Current.IsOffscreen) { return $false }
        $value = (Get-Pattern $raw ([System.Windows.Automation.ValuePattern]::Pattern)).Current.Value
        $value.Contains($tail) -and $value.Length -le 256KB -and
            (Find-Control $preview 'previewExcerptRange').Current.Name -notin @($first, $second)
    })
    Save-WindowPng $preview $App (Join-Path $evidence "$Variant-large-excerpt.png")
    Invoke-Control $preview 'closePreview'
    Assert-Check ((Get-FileHash -LiteralPath $source).Hash -eq $sourceHash) 'Die große Vorschau hat die Quelldatei verändert.'
}

function Test-ProfileComparison {
    param($App, $Main, $Variant)
    Invoke-Control $Main 'manageProfiles'
    $profiles = Wait-Observation $App 'Profilverwaltung für Vergleich' { Find-Window $App 'profilesWindow' }
    $name = Get-Pattern (Require-Control $profiles 'newProfileName') ([System.Windows.Automation.ValuePattern]::Pattern)
    $name.SetValue('Profile Comparison')
    Invoke-Control $profiles 'profileCreate'
    [void](Wait-Observation $App 'gespeichertes Vergleichsprofil' {
        $export = Find-Control $profiles 'profileExport'
        $export -and $export.Current.IsEnabled
    })
    (Get-Pattern $profiles ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
    [void](Wait-Observation $App 'gewähltes Vergleichsprofil' {
        $picker = Find-Control $Main 'conversionProfile'
        if (!$picker -or !$picker.Current.IsEnabled) { return $false }
        $selected = (Get-Pattern $picker ([System.Windows.Automation.SelectionPattern]::Pattern)).Current.GetSelection()
        $selected.Count -eq 1 -and $selected[0].Current.Name -eq 'Profile Comparison'
    })
    Assert-Focus $Main $App 'outputLayout'
    $handle = Get-OwnedHwnd $Main $App
    [void][PmtDesktopNative]::PostMessage($handle, 256, [IntPtr]35, [IntPtr]1)
    [void][PmtDesktopNative]::PostMessage($handle, 257, [IntPtr]35, [IntPtr](-1073741823))
    [void](Wait-Observation $App 'Textbundle als geänderte Ausgabe' {
        $picker = Require-Control $Main 'outputLayout'
        $selected = (Get-Pattern $picker ([System.Windows.Automation.SelectionPattern]::Pattern)).Current.GetSelection()
        $selected.Count -eq 1 -and $selected[0].Current.Name -eq 'Textbundle'
    })
    $expand = Get-Pattern (Require-Control $Main 'conversionOptions') ([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
    $expand.Expand()
    $report = Wait-Observation $App 'Berichtsoption als zweiter Vergleichswert' { Find-Control $Main 'conversionReport' }
    (Get-Pattern $report ([System.Windows.Automation.TogglePattern]::Pattern)).Toggle()
    $expand.Collapse()

    Invoke-Control $Main 'manageProfiles'
    $profiles = Wait-Observation $App 'Profilverwaltung nach Änderungen' { Find-Window $App 'profilesWindow' }
    Invoke-Control $profiles 'profileCompare'
    $comparison = Wait-Observation $App 'Profilvergleich' { Find-Window $App 'profileComparisonWindow' }
    $label = if ($Variant.StartsWith('de-')) { 'Gespeicherten Wert für Ausgabe übernehmen' } else { 'Use saved value for Output' }
    $restore = Wait-Observation $App 'gezielte Wiederherstellung des Ausgabeformats' { Find-Control -Window $comparison -Name $label }
    (Get-Pattern $restore ([System.Windows.Automation.InvokePattern]::Pattern)).Invoke()
    Invoke-Control $comparison 'closeProfileComparison'
    [void](Wait-Observation $App 'Rückkehr zur Profilverwaltung' { $profiles.Current.IsEnabled })
    (Get-Pattern $profiles ([System.Windows.Automation.WindowPattern]::Pattern)).Close()
    [void](Wait-Observation $App 'wiederhergestelltes Ausgabeformat' {
        $picker = Find-Control $Main 'outputLayout'
        if (!$picker -or !$picker.Current.IsEnabled) { return $false }
        $selected = (Get-Pattern $picker ([System.Windows.Automation.SelectionPattern]::Pattern)).Current.GetSelection()
        $selected.Count -eq 1 -and $selected[0].Current.Name -ne 'Textbundle'
    })
    $expand = Get-Pattern (Require-Control $Main 'conversionOptions') ([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
    $expand.Expand()
    $report = Wait-Observation $App 'weiterhin geänderte Berichtsoption' { Find-Control $Main 'conversionReport' }
    Assert-Check ((Get-Pattern $report ([System.Windows.Automation.TogglePattern]::Pattern)).Current.ToggleState -eq 'On') 'Beim Wiederherstellen der Ausgabe wurde ein weiterer Wert geändert.'
    $expand.Collapse()
    Invoke-Control $Main 'resetProfileOptions'
    [void](Wait-Observation $App 'zurückgesetzte Profiländerungen' {
        $reset = Find-Control $Main 'resetProfileOptions'
        !$reset -or $reset.Current.IsOffscreen
    })
}

function Test-Workspace {
    param($App, $Main, $Variant, $Documents, $Labels)
    $resultList = Get-Pattern (Require-Control $Main 'batchResults') ([System.Windows.Automation.GridPattern]::Pattern)
    Assert-Check ($resultList.Current.RowCount -eq 1) 'Ein Ergebnis erwartet.'
    $search = Get-Pattern (Require-Control $Main 'resultSearch') ([System.Windows.Automation.ValuePattern]::Pattern)
    $search.SetValue('NoResult')
    [void](Wait-Observation $App 'leere Ergebnisliste nach Suche' { $resultList.Current.RowCount -eq 0 })
    $search.SetValue('')
    [void](Wait-Observation $App 'Ergebnisliste nach Suchreset' { $resultList.Current.RowCount -eq 1 })
    Assert-Focus $Main $App 'resultFilter'
    $handle = Get-OwnedHwnd $Main $App
    [void][PmtDesktopNative]::PostMessage($handle, 256, [IntPtr]35, [IntPtr]1)
    [void][PmtDesktopNative]::PostMessage($handle, 257, [IntPtr]35, [IntPtr](-1073741823))
    [void](Wait-Observation $App 'Erfolg durch Fehlerfilter ausgeblendet' { $resultList.Current.RowCount -eq 0 })
    [void][PmtDesktopNative]::PostMessage($handle, 256, [IntPtr]36, [IntPtr]1)
    [void][PmtDesktopNative]::PostMessage($handle, 257, [IntPtr]36, [IntPtr](-1073741823))
    [void](Wait-Observation $App 'Ergebnisliste nach Statusreset' { $resultList.Current.RowCount -eq 1 })
    Save-WindowPng $Main $App (Join-Path $evidence "$Variant-result.png")

    $focus = Find-Control $Main 'showPreview'
    if ($null -eq $focus -or $focus.Current.IsOffscreen) {
        # Nach einem Suchreset kann dieselbe Zeile erneut gewählt werden.
        $cell = $resultList.GetItem(0, 0)
        $parent = [System.Windows.Automation.TreeWalker]::ControlViewWalker.GetParent($cell)
        (Get-Pattern $parent ([System.Windows.Automation.SelectionItemPattern]::Pattern)).Select()
    }
    Invoke-Control $Main 'showPreview' $Labels.preview
    $preview = Wait-Observation $App $Labels.previewTitle { Find-Window $App 'previewWindow' }
    [void](Assert-WindowGeometry $preview $App 850 500)
    [void](Wait-Observation $App 'formatierte Vorschau' {
        $mode = Find-Control $preview 'togglePreviewMode'
        $mode -and $mode.Current.IsEnabled
    })
    Save-WindowPng $preview $App (Join-Path $evidence "$Variant-preview.png")
    Invoke-Control $preview 'closePreview'
    [void](Wait-Observation $App 'geschlossene Vorschau' { $null -eq (Find-Window $App 'previewWindow') })

    Invoke-Control $Main 'resetConversion'
    $hwnd = Get-OwnedHwnd $Main $App
    $scale = [PmtDesktopNative]::GetDpiForWindow($hwnd) / 96.0
    # Größe am eigenen Fenster prüfen, auch wenn dessen UIA-Transformanbieter
    # nach der Rückkehr aus einem modalen Fenster kein Resize meldet.
    Assert-Check ([PmtDesktopNative]::SetWindowPos($hwnd, [IntPtr]::Zero, 0, 0,
        [int](640 * $scale), [int](502 * $scale), 0x16)) 'Das Testfenster konnte nicht verkleinert werden.'
    [void](Wait-Observation $App 'kompaktes Hauptfenster' { $Main.Current.BoundingRectangle.Width -le 645 * $scale })
    $expand = Get-Pattern (Require-Control $Main 'conversionOptions') ([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
    $expand.Expand()
    foreach ($id in @('chooseDocuments', 'conversionProfile', 'outputLayout')) {
        $control = Require-Control $Main $id
        Assert-Check (!$control.Current.IsOffscreen -and $Main.Current.BoundingRectangle.Contains($control.Current.BoundingRectangle)) "Bei aufgeklappten Optionen liegt $id außerhalb der Arbeitsfläche."
    }
    Test-TablePicker $Main $App $Labels
    Save-WindowPng $Main $App (Join-Path $evidence "$Variant-options.png")
    $expand.Collapse()
    Save-WindowPng $Main $App (Join-Path $evidence "$Variant-start.png")

    Invoke-Control $Main 'receiptWorkspace'
    [void](Wait-Observation $App 'sichtbarer Belegbereich' {
        $extract = Find-Control $Main 'chooseReceipt'
        $extract -and !$extract.Current.IsOffscreen
    })
    Assert-Check ($null -eq (Find-Control $Main 'chooseDocuments')) 'Die Dateiauswahl bleibt im Belegbereich sichtbar.'
    Save-WindowPng $Main $App (Join-Path $evidence "$Variant-receipts.png")
    Invoke-Control $Main 'convertWorkspace'
    [void](Wait-Observation $App 'zurück zur Umwandlung' { Find-Control $Main 'chooseDocuments' })

    Invoke-Control $Main 'showConversionQueue'
    $queue = Wait-Observation $App 'Warteschlange' { Find-Window $App 'conversionQueueWindow' }
    Invoke-Control $queue 'pauseConversionQueue'
    Invoke-Control $queue 'closeConversionQueue'
    [void](Wait-Observation $App 'geschlossene Warteschlange' { $null -eq (Find-Window $App 'conversionQueueWindow') })
    $queued = Join-Path $Documents 'Enqueued.csv'
    [IO.File]::WriteAllText($queued, "Key,Value`r`nQueued,789")
    Select-DialogFile $App $Main 'chooseDocuments' $queued
    $expected = Join-Path $Documents 'Enqueued-markdown\Enqueued.md'
    Assert-Check (![IO.File]::Exists($expected)) 'Die pausierte Warteschlange hat bereits umgewandelt.'
    $output = Require-Control $Main 'outputLayout'
    $output.SetFocus()
    $target = Get-OwnedHwnd $Main $App
    [void][PmtDesktopNative]::PostMessage($target, 256, [IntPtr]35, [IntPtr]1)
    [void][PmtDesktopNative]::PostMessage($target, 257, [IntPtr]35, [IntPtr](-1073741823))
    [void](Wait-Observation $App 'Ausgabeformat für neue Aufträge geändert' {
        $item = (Get-Pattern $output ([System.Windows.Automation.SelectionPattern]::Pattern)).Current.GetSelection()
        $item.Count -eq 1 -and $item[0].Current.Name -eq 'Textbundle'
    })
    Invoke-Control $Main 'showConversionQueue'
    $queue = Wait-Observation $App 'Warteschlange mit Auftrag' { Find-Window $App 'conversionQueueWindow' }
    $waiting = Require-Control $queue 'pendingConversionJobs'
    [void](Wait-Observation $App 'eingereihter CSV-Auftrag' { Find-Control $waiting 'pendingConversionJob0' })
    Save-WindowPng $queue $App (Join-Path $evidence "$Variant-queue.png")
    Invoke-Control $queue 'pauseConversionQueue'
    [void](Wait-Observation $App 'Ausgabe mit eingefrorenem Format' { [IO.File]::Exists($expected) })
    Assert-Check (([IO.File]::ReadAllText($expected)).Contains('789')) 'Warteschlange hat falschen Inhalt ausgegeben.'
    Assert-Check (![IO.Directory]::Exists((Join-Path $Documents 'Enqueued.textbundle'))) 'Der wartende Auftrag hat das geänderte Ausgabeformat übernommen.'
    Invoke-Control $queue 'closeConversionQueue'
}

function Test-BatchRetry {
    $base = Join-Path $privateRun 'retry'
    $first = Join-Path $base 'First'
    $second = Join-Path $base 'Second'
    $settings = Join-Path $base 'Settings'
    foreach ($path in @($first, $second, $settings)) { [void][IO.Directory]::CreateDirectory($path) }
    [IO.File]::WriteAllText((Join-Path $settings 'settings.json'), '{"Language":"de"}')
    [IO.File]::WriteAllText((Join-Path $first 'A.csv'), "Name,Value`nAlpha,42`n")
    $launch = [Diagnostics.ProcessStartInfo]::new($resolvedExe, ('"{0}" "{1}"' -f $first, $second))
    $launch.UseShellExecute = $false
    $launch.WorkingDirectory = [IO.Path]::GetDirectoryName($resolvedExe)
    $launch.EnvironmentVariables['PMT_SETTINGS_DIRECTORY'] = $settings
    $launch.EnvironmentVariables['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $base 'WebView'
    $app = [Diagnostics.Process]::Start($launch)
    try {
        [void]$app.Handle
        $main = Wait-Observation $app 'Auftrag mit leerem Ordner' { Find-Window $app 'mainWindow' }
        [void](Wait-Observation $app 'Auftrag wiederholbar' { Find-Control $main 'retryConversion' })
        $message = Find-Control -Window $main -Name 'Konvertierungsfehler'
        $detail = (Get-Pattern $message ([System.Windows.Automation.ValuePattern]::Pattern)).Current.Value
        Assert-Check ($detail -like 'Keine unterstützten Dokumente im Ordner:*Second*') "Falsche Ordnerdiagnose: $detail"
        [IO.File]::WriteAllText((Join-Path $second 'B.csv'), "Name,Value`nBeta,17`n")
        $blocked = [IO.Directory]::CreateDirectory((Join-Path $second 'B-markdown'))
        Invoke-Control $main 'retryConversion'
        [void](Wait-Observation $app 'Teilerfolg' { Find-Control $main 'retryFailedInputs' })
        $done = Join-Path $first 'A-markdown\A.md'
        $hash = (Get-FileHash -LiteralPath $done).Hash
        $blocked.Delete()
        # Eine Datei anstelle des Einstellungsordners verhindert die neue Liste.
        $backup = Join-Path $base 'Saved'
        [IO.Directory]::Move($settings, $backup)
        [IO.File]::WriteAllText($settings, 'blocked')
        try {
            Invoke-Control $main 'retryFailedInputs'
            [void](Wait-Observation $app 'Wiederholung nach Schreibfehler' {
                $list = Find-Control $main 'batchResults'
                if (!$list -or !(Find-Control $main 'retryFailedInputs')) { return $false }
                $grid = Get-Pattern $list ([System.Windows.Automation.GridPattern]::Pattern)
                $grid.Current.RowCount -eq 2 -and
                    (Find-Control $main 'resultCount').Current.Name -eq '2 / 2'
            })
            Save-WindowPng $main $app (Join-Path $evidence 'de-retry.png')
        }
        finally {
            [IO.File]::Delete($settings)
            [IO.Directory]::Move($backup, $settings)
        }
        Invoke-Control $main 'retryFailedInputs'
        [void](Wait-Observation $app 'erfolgreicher Restauftrag' {
            (Find-Control $main 'batchResults') -and !(Find-Control $main 'retryFailedInputs') -and
                [IO.File]::Exists((Join-Path $second 'B-markdown\B.md'))
        })
        Assert-Check ((Get-FileHash -LiteralPath $done).Hash -eq $hash) 'Früherer Erfolg verändert.'
    }
    finally {
        try { Close-OwnedApp $app }
        finally { $app.Dispose() }
    }
}

function Test-Language {
    param([string]$Language, [hashtable]$Labels, [string]$Appearance)
    $variant = "$Language-$Appearance"
    $casePath = Join-Path $privateRun $variant
    $documents = Join-Path $casePath 'documents'
    $settings = Join-Path $casePath 'settings'
    $tempPath = Join-Path $casePath 'temp'
    foreach ($path in @($documents, $settings, $tempPath)) { [void][IO.Directory]::CreateDirectory($path) }

    $utf8 = [Text.UTF8Encoding]::new($false)
    $fixture = Join-Path $documents 'desktop-smoke.csv'
    $csv = [string]::Join([Environment]::NewLine, @('Name,Value', 'DeskSmokeNeedle,42', 'Other row,17', ''))
    [IO.File]::WriteAllText($fixture, $csv, $utf8)
    $sourceHash = (Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash
    [IO.File]::WriteAllText((Join-Path $settings 'settings.json'),
        (@{ Language = $Language; Appearance = $Appearance; OptionsExpanded = $false } | ConvertTo-Json -Compress), $utf8)
    $launch = [Diagnostics.ProcessStartInfo]::new()
    $launch.FileName = $resolvedExe
    $launch.WorkingDirectory = [IO.Path]::GetDirectoryName($resolvedExe)
    if (!$SelectionProfileOnly) { $launch.Arguments = '"' + $fixture + '"' }
    $launch.UseShellExecute = $false
    $launch.EnvironmentVariables['PMT_SETTINGS_DIRECTORY'] = $settings
    $launch.EnvironmentVariables['WEBVIEW2_USER_DATA_FOLDER'] = Join-Path $settings 'WebView'
    foreach ($variable in @('TEMP', 'TMP', 'TMPDIR')) { $launch.EnvironmentVariables[$variable] = $tempPath }

    $app = [Diagnostics.Process]::Start($launch)
    Assert-Check ($null -ne $app) 'Die Testanwendung konnte nicht gestartet werden.'
    try {
        # Ein offener Prozesshandle bindet spätere Aufräumaktionen an dieselbe Instanz.
        [void]$app.Handle
        Assert-Check ($app.SessionId -eq $session) 'Der Testprozess läuft in einer anderen Sitzung.'
        $main = Wait-Observation $app 'Hauptfenster' { Find-Window $app 'mainWindow' }
        $mainGeometry = Assert-WindowGeometry $main $app 550 440
        foreach ($id in @('conversionProfile', 'chooseDestination', 'outputLayout', 'receiptWorkspace')) {
            [void](Wait-Observation $app "sichtbarer Hauptfensterbereich $id" {
                $control = Find-Control $main $id
                $control -and !$control.Current.IsOffscreen -and $main.Current.BoundingRectangle.Contains($control.Current.BoundingRectangle)
            })
        }
        [void](Wait-Observation $app $Labels.subtitle { Find-Control -Window $main -Name $Labels.subtitle })
        if ($SelectionProfileOnly) {
            $savedProfile = Test-SelectionProfile $app $main $variant $documents $settings
            return [ordered]@{ language = $Language; appearance = $Appearance; profile = $savedProfile; ok = $true }
        }
        $previewButton = Wait-Observation $app $Labels.success {
            if (Find-Control -Window $main -Name $Labels.failure) {
                $problem = Find-Control -Window $main -Name $Labels.error
                $detail = if ($null -eq $problem) { $Labels.failure } else {
                    (Get-Pattern $problem ([System.Windows.Automation.ValuePattern]::Pattern)).Current.Value
                }
                throw "CSV-Konvertierung fehlgeschlagen: $detail"
            }
            $button = Find-Control -Window $main -Id 'showPreview'
            if ($null -ne $button -and $button.Current.IsEnabled) { $button }
        }
        Assert-Check ($previewButton.Current.Name -ceq $Labels.preview) 'Falsche Sprachfassung der Vorschau-Schaltfläche.'
        [void](Wait-Observation $app $Labels.success { Find-Control -Window $main -Name $Labels.success })
        Assert-Check ((Get-FileHash -LiteralPath $fixture -Algorithm SHA256).Hash -eq $sourceHash) 'Die Konvertierung hat die CSV-Quelldatei geändert.'
        $results = @(Get-ChildItem -LiteralPath $documents -File -Recurse -Filter '*.md')
        Assert-Check ($results.Count -eq 1) "Erwartet wurde eine Markdown-Datei. Gefunden: $($results.Count)."
        $markdown = [IO.File]::ReadAllText($results[0].FullName, $utf8)
        foreach ($text in @('DeskSmokeNeedle', 'Other row', '42', '17')) {
            Assert-Check ($markdown.Contains($text)) "Das Markdown enthält '$text' nicht."
        }
        if ($LargePreviewOnly) {
            Test-LargePreview $app $main $variant $documents $Labels
            return [ordered]@{ language = $Language; appearance = $Appearance; largePreview = $true; ok = $true }
        }
        if ($WorkspaceOnly) {
            if ($RequireProfileCompare) { Test-ProfileComparison $app $main $variant }
            Test-Workspace $app $main $variant $documents $Labels
            return [ordered]@{ language = $Language; appearance = $Appearance; workspace = $true; ok = $true }
        }
        if ($SelectionFixtures) {
            Invoke-Control $main 'resetConversion' $Labels.reset
            $checks = Test-ContentSelection $app $main $variant $documents $Labels $SelectionFixtures
            return [ordered]@{ language = $Language; appearance = $Appearance; selections = $checks; ok = $true }
        }
        Save-WindowPng $main $app (Join-Path $evidence "$variant-result.png")

        $expander = Require-Control $main 'conversionOptions' $Labels.options
        $expand = Get-Pattern $expander ([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
        Assert-Check ($expand.Current.ExpandCollapseState -eq 'Collapsed') 'Die Optionen starten aufgeklappt.'
        $expand.Expand()
        [void](Wait-Observation $app 'aufgeklappte Konvertierungsoptionen' {
            $expand.Current.ExpandCollapseState -eq 'Expanded'
        })
        $tables = Require-Control $main 'spreadsheetFormat'
        $selection = (Get-Pattern $tables ([System.Windows.Automation.SelectionPattern]::Pattern)).Current.GetSelection()
        Assert-Check ($selection.Count -eq 1) "Erwartet wurde ein ausgewähltes Tabellenformat. Gefunden: $($selection.Count)."
        Assert-Check ($selection[0].Current.Name -ceq $Labels.tables) "UIA meldet Tabellenformat '$($selection[0].Current.Name)' statt '$($Labels.tables)'."
        Test-TablePicker $main $app $Labels
        $report = Require-Control $main 'conversionReport' $Labels.report
        $toggle = Get-Pattern $report ([System.Windows.Automation.TogglePattern]::Pattern)
        $before = $toggle.Current.ToggleState
        $toggle.Toggle()
        [void](Wait-Observation $app 'geänderte Berichtsoption' { $toggle.Current.ToggleState -ne $before })
        $toggle.Toggle()
        [void](Wait-Observation $app 'wiederhergestellte Berichtsoption' { $toggle.Current.ToggleState -eq $before })
        $expand.Collapse()
        [void](Wait-Observation $app 'geschlossene Konvertierungsoptionen' {
            $expand.Current.ExpandCollapseState -eq 'Collapsed'
        })

        Invoke-Control $main 'showPreview' $Labels.preview
        $preview = Wait-Observation $app $Labels.previewTitle { Find-Window $app 'previewWindow' }
        Assert-Check ($preview.Current.Name -ceq $Labels.previewTitle) 'Der Vorschautitel ist falsch lokalisiert.'
        $previewGeometry = Assert-WindowGeometry $preview $app 530 430
        [void](Wait-Observation $app 'formatierte Markdown-Vorschau' {
            $mode = Find-Control -Window $preview -Id 'togglePreviewMode'
            $fallback = Find-Control -Window $preview -Name $Labels.raw
            if ($null -ne $fallback -and !$fallback.Current.IsOffscreen -and $fallback.Current.HelpText) {
                throw "WebView2 konnte die Vorschau nicht anzeigen. $($fallback.Current.HelpText)"
            }
            $null -ne $mode -and $mode.Current.IsEnabled
        })
        Save-WindowPng $preview $app (Join-Path $evidence "$variant-preview.png")
        $search = Require-Control $preview 'previewSearch' $Labels.search
        Assert-Focus $preview $app 'previewSearch'
        $query = Get-Pattern $search ([System.Windows.Automation.ValuePattern]::Pattern)
        $query.SetValue('DeskSmokeNeedle')
        [void](Wait-Observation $app 'Treffer im formatierten Markdown' {
            Find-Control -Window $preview -Name $Labels.oneMatch
        })
        Invoke-Control $preview 'togglePreviewMode' $Labels.showRaw
        $raw = Wait-Observation $app $Labels.raw {
            $candidate = Find-Control -Window $preview -Name $Labels.raw
            if ($null -ne $candidate -and -not $candidate.Current.IsOffscreen) { $candidate }
        }
        $rawValue = (Get-Pattern $raw ([System.Windows.Automation.ValuePattern]::Pattern)).Current
        Assert-Check ($rawValue.IsReadOnly -and $rawValue.Value.Contains('DeskSmokeNeedle')) 'Die Quelltextansicht zeigt den erwarteten Markdown-Inhalt nicht schreibgeschützt.'
        $query.SetValue('TokenThatDoesNotExist')
        [void](Wait-Observation $app 'Suche ohne Treffer im Markdown-Quelltext' {
            Find-Control -Window $preview -Name $Labels.noMatches
        })
        if ($Language -eq 'de') {
            # Escape nur an das zuvor geprüfte Fenster der eigenen Instanz senden.
            Assert-Focus $preview $app 'previewSearch'
            $target = Get-OwnedHwnd $preview $app
            Assert-Check ([PmtDesktopNative]::PostMessage($target, 256, [IntPtr]27, [IntPtr]65537)) 'Escape nicht zugestellt.'
            [void][PmtDesktopNative]::PostMessage($target, 257, [IntPtr]27, [IntPtr](-1073676287))
        } else {
            Invoke-Control $preview 'closePreview' $Labels.done
        }
        [void](Wait-Observation $app 'Rückkehr zur Ergebnisansicht' {
            $null -eq (Find-Window $app 'previewWindow') -and
                (Require-Control $main 'showPreview').Current.IsEnabled
        })

        if ($variant -eq 'de-light') {
            $original = $results[0].FullName
            $moved = "$original.moved"
            [IO.File]::Move($original, $moved)
            try {
                Invoke-Control $main 'showPreview' $Labels.preview
                $missing = Wait-Observation $app 'fehlende Markdown-Ausgabe' { Find-Window $app 'previewWindow' }
                [void](Wait-Observation $app 'Hinweis zur verschobenen Ausgabe' {
                    Find-Control -Window $missing -Name 'Die Markdown-Vorschau konnte nicht geladen werden.'
                })
                Invoke-Control $missing 'closePreview' $Labels.done
                [void](Wait-Observation $app 'Rückkehr nach fehlender Ausgabe' { $main.Current.IsEnabled })
            } finally { [IO.File]::Move($moved, $original) }
        }
        Invoke-Control $main 'showComparison' $Labels.compare
        $compare = Wait-Observation $app $Labels.comparisonTitle { Find-Window $app 'comparisonWindow' }
        Assert-Check ($compare.Current.Name -ceq $Labels.comparisonTitle) 'Der Vergleichstitel ist falsch lokalisiert.'
        [void](Assert-WindowGeometry $compare $app 700 430)
        [void](Wait-Observation $app 'verifizierte CSV-Quelle' { Find-Control -Window $compare -Name $Labels.verified })
        [void](Require-Control $compare 'comparisonSections' $Labels.sections)
        [void](Require-Control $compare 'comparisonDiagnosticKind' $Labels.kind)
        [void](Wait-Observation $app 'formatierter Quellenvergleich' {
            $mode = Find-Control -Window $compare -Id 'togglePreviewMode'
            $null -ne $mode -and $mode.Current.IsEnabled
        })
        Save-WindowPng $compare $app (Join-Path $evidence "$variant-comparison.png")
        [IO.File]::AppendAllText($fixture, "Changed,23" + [Environment]::NewLine, $utf8)
        [void](Wait-Observation $app 'erkannte Änderung der CSV-Quelle' {
            Find-Control -Window $compare -Name $Labels.changed
        })
        Invoke-Control $compare 'verifyComparison' $Labels.recheck
        [void](Wait-Observation $app 'abweichender Hash der CSV-Quelle' {
            Find-Control -Window $compare -Name $Labels.mismatch
        })
        [IO.File]::WriteAllText($fixture, $csv, $utf8)
        [void](Wait-Observation $app 'erkannte Wiederherstellung der CSV-Quelle' {
            Find-Control -Window $compare -Name $Labels.changed
        })
        Invoke-Control $compare 'verifyComparison' $Labels.recheck
        [void](Wait-Observation $app 'wieder verifizierte CSV-Quelle' {
            Find-Control -Window $compare -Name $Labels.verified
        })
        Invoke-Control $compare 'closePreview' $Labels.done
        [void](Wait-Observation $app 'geschlossener Quellenvergleich' { $null -eq (Find-Window $app 'comparisonWindow') })

        Test-MissingFastra $app $main $Labels
        Invoke-Control $main 'resetConversion' $Labels.reset
        [void](Wait-Observation $app 'Rückkehr zur Dateiauswahl' {
            $choose = Find-Control -Window $main -Id 'chooseDocuments'
            $null -ne $choose -and $choose.Current.IsEnabled
        })
        [void](Require-Control $main 'chooseDocuments' $Labels.choose)
        Save-WindowPng $main $app (Join-Path $evidence "$variant-start.png")
        $expand = Get-Pattern (Require-Control $main 'conversionOptions') ([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
        $expand.Expand()
        [void](Wait-Observation $app 'offene Optionen' { $expand.Current.ExpandCollapseState -eq 'Expanded' })
        [void](Wait-Observation $app 'sichtbares Tabellenformat' {
            $field = Find-Control $main 'spreadsheetFormat'
            $null -ne $field -and !$field.Current.IsOffscreen
        })
        Assert-Check (!(Require-Control $main 'conversionProfile').Current.IsOffscreen) 'Beim Öffnen der Optionen ist die Profilzeile aus dem Fenster gesprungen.'
        Save-WindowPng $main $app (Join-Path $evidence "$variant-options.png")
        # Der Kopf ist der einzige Tabstopp der Gruppe. Leertaste gezielt
        # ans eigene Fenster senden und die Wirkung über UI Automation prüfen.
        Assert-Focus $main $app 'HeaderSite'
        $target = Get-OwnedHwnd $main $app
        Assert-Check ([PmtDesktopNative]::GetForegroundWindow() -eq $target) 'Optionsfenster ist nicht aktiv.'
        Assert-Check ([PmtDesktopNative]::PostMessage($target, 256, [IntPtr]32, [IntPtr]1)) 'Leertaste nicht zugestellt.'
        Assert-Check ([PmtDesktopNative]::PostMessage($target, 257, [IntPtr]32, [IntPtr](-1073741823))) 'Leertaste nicht losgelassen.'
        [void](Wait-Observation $app 'eingeklappte Optionen' { $expand.Current.ExpandCollapseState -eq 'Collapsed' })
        Write-Verbose 'Optionskopf per Tastatur geschlossen.'
        Assert-Focus $main $app 'chooseDocuments'
        Test-SettingsWindow $main $app $variant $Labels
        Assert-Focus $main $app 'chooseDocuments'

        $broken = Join-Path $casePath 'broken.xlsx'
        [IO.File]::WriteAllText($broken, 'not-a-zip', $utf8)
        Select-DialogFile $app $main 'chooseDocuments' $broken
        [void](Wait-Observation $app $Labels.failure { Find-Control -Window $main -Name $Labels.failure })
        [void](Require-Control $main 'retryConversion')
        Assert-Check ($null -eq (Find-Control $main 'alternativeDestination')) 'Ein Formatfehler bietet eine unpassende Zielauswahl an.'
        $errorBox = Find-Control -Window $main -Name $Labels.error
        $detail = (Get-Pattern $errorBox ([System.Windows.Automation.ValuePattern]::Pattern)).Current.Value
        Assert-Check ($detail.StartsWith($Labels.unsupported) -and $detail.EndsWith('broken.xlsx')) 'Sprache oder Pfad in der Fehlerbeschreibung falsch.'
        Assert-Check (![IO.Directory]::Exists((Join-Path $casePath 'broken-markdown'))) 'Fehlgeschlagene Konvertierung hat ein Ziel hinterlassen.'
        Assert-Check ([IO.File]::ReadAllText($broken) -ceq 'not-a-zip') 'Fehlerhafte Datei wurde verändert.'
        Save-WindowPng $main $app (Join-Path $evidence "$variant-failure.png")
        Invoke-Control $main 'resetConversion'

        # Den Referenzstapel vor der Profilwahl mit den Standardoptionen starten.
        Close-OwnedApp $app
        $app.Dispose()
        $launch.Arguments = New-BatchInputs $casePath
        $app = [Diagnostics.Process]::Start($launch)
        [void]$app.Handle
        $main = Wait-Observation $app 'Hauptfenster mit Stapel' { Find-Window $app 'mainWindow' }
        [void](Wait-Observation $app 'Stapel ohne Profil' { Find-Control $main 'batchResults' })
        Assert-BatchOutput $casePath
        $resultList = Get-Pattern (Require-Control $main 'batchResults') ([System.Windows.Automation.GridPattern]::Pattern)
        Assert-Check ($resultList.Current.RowCount -eq 2) 'Die Ergebnisliste hat eine falsche Zeilenzahl.'
        $resultSearch = Get-Pattern (Require-Control $main 'resultSearch') ([System.Windows.Automation.ValuePattern]::Pattern)
        $resultSearch.SetValue('Stapel B')
        [void](Wait-Observation $app 'ein gefiltertes Ergebnis' { $resultList.Current.RowCount -eq 1 })
        $resultSearch.SetValue('Kein Ergebnis')
        [void](Wait-Observation $app 'leere Ergebnisliste' { $resultList.Current.RowCount -eq 0 })
        $resultSearch.SetValue('')
        [void](Wait-Observation $app 'alle Ergebnisse nach Suchreset' { $resultList.Current.RowCount -eq 2 })
        Save-WindowPng $main $app (Join-Path $evidence "$variant-documents.png")
        Invoke-Control $main 'resetConversion'
        [void](Wait-Observation $app 'Dateiauswahl nach Stapel' { Find-Control $main 'chooseDocuments' })
        Test-Profiles $app $main $variant $settings
        Test-DocumentWindows $app $main $variant $documents
        if ($variant -eq 'de-light') {
            $launch.Arguments = ''
            foreach ($missing in @($false, $true)) {
                Close-OwnedApp $app
                $app.Dispose()
                if ($missing) {
                    Move-Item -LiteralPath (Join-Path $settings 'Profiles') -Destination (Join-Path $casePath 'saved')
                    $launch.Arguments = ''
                } else {
                    $launch.Arguments = New-BatchInputs $documents
                }
                $app = [Diagnostics.Process]::Start($launch)
                [void]$app.Handle
                $main = Wait-Observation $app 'Hauptfenster nach Neustart' { Find-Window $app 'mainWindow' }
                [void](Wait-Observation $app 'gespeicherte Profilwahl nach Neustart' {
                    $picker = Find-Control $main 'conversionProfile'
                    if ($null -eq $picker -or !$picker.Current.IsEnabled) { return $false }
                    $selection = (Get-Pattern $picker ([System.Windows.Automation.SelectionPattern]::Pattern)).Current.GetSelection()
                    if ($selection.Count -ne 1) { return $false }
                    if ($missing) {
                        $selection[0].Current.Name -like 'Profilkopie *' -and
                            (Find-Control $main 'profileNotice').Current.Name -match 'bestätigt'
                    } else { $selection[0].Current.Name -ceq 'Profilkopie' }
                })
                if (!$missing) {
                    [void](Wait-Observation $app 'Stapel nach Neustart' { Find-Control $main 'batchResults' })
                    Assert-BatchOutput $documents
                    Write-Verbose 'Zwei CSV-Dateien beim Neustart mit gespeichertem Profil konvertiert.'
                }
            }
            Write-Verbose 'Profilwahl nach Neustart und Hinweis bei fehlendem Profil geprüft.'
        }

        return [ordered]@{ language = $Language; appearance = $Appearance; main = $mainGeometry; preview = $previewGeometry; ok = $true }
    }
    finally {
        try { Close-OwnedApp $app }
        finally { $app.Dispose() }
    }
}

$labelsDe = @{
    language = 'Deutsch'; light = 'Hell'; dark = 'Dunkel'
    tsv = 'Tabgetrennter Text'
    noFastra = 'Fastra ist nicht installiert. Installiere Fastra oder nutze „Markdown öffnen“.'
    unsupported = 'Nicht unterstütztes Eingabeformat: '
    subtitle = 'Dateien in Markdown umwandeln'; options = 'Konvertierungsoptionen'; tables = 'Markdown-Tabellen'
    report = 'Konvertierungsbericht schreiben'; success = 'Markdown erstellt'; failure = 'Konvertierung fehlgeschlagen'
    error = 'Konvertierungsfehler'; preview = 'Vorschau'; previewTitle = 'Markdown-Vorschau'
    search = 'In der Vorschau suchen'; oneMatch = '1 von 1'; noMatches = 'Keine Treffer'
    showRaw = 'Quelltext anzeigen'; raw = 'Markdown-Quelltext'; done = 'Fertig'
    compare = 'Vergleichen'; comparisonTitle = 'Quelle und Ergebnis vergleichen'; verified = 'Die Quellbytes stimmen mit der Konvertierung überein.'
    changed = 'Quelle oder Ordner wurde geändert. Bitte erneut prüfen.'; mismatch = 'Die Quelldatei wurde geändert.'
    recheck = 'Erneut prüfen'; sections = 'Quellabschnitt'; kind = 'Diagnoseart'
    reset = 'Weiteres Dokument'; choose = 'Dateien auswählen…'
}
$labelsEn = @{
    language = 'English'; light = 'Light'; dark = 'Dark'
    tsv = 'Tab-separated text'
    noFastra = 'Fastra is not installed. Install Fastra or use Open Markdown.'
    unsupported = 'Unsupported input format: '
    subtitle = 'Convert files to Markdown'; options = 'Conversion Options'; tables = 'Markdown tables'
    report = 'Write conversion report'; success = 'Markdown created'; failure = 'Conversion failed'
    error = 'Conversion error'; preview = 'Preview'; previewTitle = 'Markdown preview'
    search = 'Find in preview'; oneMatch = '1 of 1'; noMatches = 'No matches'
    showRaw = 'Show source text'; raw = 'Markdown source text'; done = 'Done'
    compare = 'Compare'; comparisonTitle = 'Compare source and result'; verified = 'Source bytes match the conversion.'
    changed = 'Source or folder changed. Recheck the comparison.'; mismatch = 'The source file has changed.'
    recheck = 'Recheck'; sections = 'Source section'; kind = 'Diagnostic kind'
    reset = 'Convert Another'; choose = 'Choose Files…'
}

$resolvedExe = (Get-Item -LiteralPath $AppExe).FullName
Assert-Check ([IO.File]::Exists($resolvedExe) -and [IO.Path]::GetExtension($resolvedExe) -ieq '.exe') 'AppExe muss auf die gebaute Windows-Anwendung zeigen.'
$root = Get-Item -LiteralPath $TestRoot
Assert-Check ($root -is [IO.DirectoryInfo] -and
    [IO.DriveInfo]::new([IO.Path]::GetPathRoot($root.FullName)).DriveType -eq [IO.DriveType]::Fixed) 'TestRoot muss ein vorhandener lokaler Gast-Ordner sein.'
for ($directory = $root; $null -ne $directory; $directory = $directory.Parent) {
    Assert-Check (($directory.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) 'TestRoot darf keine Verzeichnisumleitung enthalten.'
}
$mutex = [System.Threading.Mutex]::new($false, 'Local\PoorMansText.DesktopSmoke')
$claimed = $false
$privateRun = $null
$previousDpi = [IntPtr]::Zero
try {
    try { $claimed = $mutex.WaitOne(0) }
    catch [System.Threading.AbandonedMutexException] { $claimed = $true }
    Assert-Check $claimed 'In dieser Sitzung läuft bereits ein Desktop-Test.'
    $processName = [IO.Path]::GetFileNameWithoutExtension($resolvedExe)
    $other = @(Get-Process -Name $processName -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $session })
    Assert-Check ($other.Count -eq 0) 'In dieser Sitzung läuft bereits eine App-Instanz. Der Test lässt sie unberührt.'
    $runId = [Guid]::NewGuid().ToString('N')
    $privateRun = Join-Path $root.FullName "desktop-$runId-work"
    $evidence = Join-Path $root.FullName "desktop-$runId-png"
    [void][IO.Directory]::CreateDirectory($privateRun)
    [void][IO.Directory]::CreateDirectory($evidence)
    Write-Verbose "Fensterbilder werden in $evidence gespeichert."
    Initialize-Native (Join-Path $privateRun 'runtime')
    $previousDpi = [PmtDesktopNative]::SetThreadDpiAwarenessContext([IntPtr]::new(-4))
    Assert-Check ($previousDpi -ne [IntPtr]::Zero) 'Der Test konnte keinen DPI-bewussten Thread für die Fensterprüfung einrichten.'
    if ($SetupOnly) {
        $cases = foreach ($action in @('install', 'uninstall')) {
            Test-SetupWindow 'de' $action
            Test-SetupWindow 'en' $action
        }
    }
    else {
        if (!$SelectionFixtures -and !$SelectionProfileOnly -and !$WorkspaceOnly -and !$LargePreviewOnly) { Test-BatchRetry }
        if ($RequireBatchPlan) { Test-BatchPlan }
        if ($RequireRunningPause) { Test-RunningBatchPause }
        $cases = foreach ($mode in @('light', 'dark')) {
            if ($Theme -ne 'both' -and $Theme -ne $mode) { continue }
            Test-Language 'de' $labelsDe $mode
            Test-Language 'en' $labelsEn $mode
        }
    }
}
finally {
    try {
        if ($null -ne $privateRun -and [IO.Directory]::Exists($privateRun)) { Remove-TestData $privateRun }
    }
    finally {
        if ($previousDpi -ne [IntPtr]::Zero) { [void][PmtDesktopNative]::SetThreadDpiAwarenessContext($previousDpi) }
        if ($claimed) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}
[ordered]@{ ok = $true; screenshots = $evidence; cases = $cases } | ConvertTo-Json -Depth 8
