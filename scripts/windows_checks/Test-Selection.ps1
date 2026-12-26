# Aufruf über Test-Desktop.ps1 -SelectionFixtures. Nur die eigene WPF-Instanz
# und die im privaten Testverzeichnis erzeugten Kopien bedienen.
function Test-ContentSelection {
    param($App, $Main, $Variant, $Documents, $Labels, $Fixtures)
    $reference = Get-Content -LiteralPath (Join-Path $Fixtures 'reference.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $cases = [ordered]@{
        pages = 'pages.pdf'
        sheets = 'sheets.xlsx'
        notes = 'slides.pptx'
        slides = 'slides.pptx'
        book = 'book.epub'
        large = 'large.epub'
    }
    foreach ($case in $cases.Keys) {
        $expected = $reference.$case
        $name = $cases[$case]
        $directory = [IO.Directory]::CreateDirectory((Join-Path $Documents $case)).FullName
        $source = Join-Path $directory $name
        [IO.File]::Copy((Join-Path $Fixtures $name), $source, $false)
        $before = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash
        Assert-Check ($name -ceq $expected.source -and $before -eq $expected.sha256) "Unerwartete Eingabe für $case."
        [void](Wait-Observation $App "Dateiauswahl vor $case" {
            $choose = Find-Control $Main 'selectionChoose'
            $choose -and $choose.Current.IsEnabled -and $Main.Current.IsEnabled
        })
        Select-DialogFile $App $Main 'selectionChoose' $source
        $window = Wait-Observation $App "Inhaltsübersicht für $case" {
            $dialog = Find-Window $App 'selectionWindow'
            if ($dialog) {
                $button = Find-Control $dialog 'selectionConvert'
                if ($button -and $button.Current.IsEnabled) { $dialog }
            }
        }
        $convert = Require-Control $window 'selectionConvert'
        $positions = Get-Pattern (Require-Control $window 'selectionPositions') ([System.Windows.Automation.ValuePattern]::Pattern)
        $all = switch ($case) {
            'pages' { '1-3' }
            'large' { '1-2,4-799,801-1000' }
            default { '1-2' }
        }
        Assert-Check ($positions.Current.Value -ceq $all) "Unerwartete Vorauswahl für $case."
        Invoke-Control $window 'selectionNone'
        [void](Wait-Observation $App "leere Auswahl für $case" {
            $positions.Current.Value -ceq '' -and !$convert.Current.IsEnabled
        })
        Invoke-Control $window 'selectionAll'
        [void](Wait-Observation $App "vollständige Auswahl für $case" {
            $positions.Current.Value -ceq $all -and $convert.Current.IsEnabled
        })
        # Kapitel 800 ist nicht lesbar und liegt außerhalb der ersten 200 Zeilen.
        if ($case -eq 'large') { $positions.SetValue('799-801') }
        else { $positions.SetValue('1,4') }
        [void](Wait-Observation $App "ungültige Position für $case" { !$convert.Current.IsEnabled })
        switch ($case) {
            'pages' {
                Invoke-Control $window 'selectionReadAgain'
                [void](Wait-Observation $App 'erneut eingelesene PDF-Seiten' {
                    $positions.Current.Value -ceq '1-3' -and $convert.Current.IsEnabled
                })
                $positions.SetValue('1,3')
            }
            'sheets' {
                Invoke-Control $window 'selectionVisibleSheets'
                [void](Wait-Observation $App 'nur das sichtbare Tabellenblatt' {
                    $positions.Current.Value -ceq '1' -and $convert.Current.IsEnabled
                })
                $cells = Get-Pattern (Require-Control $window 'selectionCells') ([System.Windows.Automation.ValuePattern]::Pattern)
                $cells.SetValue('B2:A1')
                [void](Wait-Observation $App 'rückwärts angegebener Zellbereich' { !$convert.Current.IsEnabled })
                $cells.SetValue('A1:B2')
            }
            { $_ -in 'notes','slides' } {
                $positions.SetValue('2')
                $notes = Get-Pattern (Require-Control $window 'selectionNotes') ([System.Windows.Automation.TogglePattern]::Pattern)
                $include = $case -eq 'notes'
                if (($notes.Current.ToggleState -eq 'On') -ne $include) { $notes.Toggle() }
                Assert-Check (($notes.Current.ToggleState -eq 'On') -eq $include) 'Falscher Notizstatus.'
            }
            'book' { $positions.SetValue('2') }
            'large' { $positions.SetValue('1000,799,801,1-2,799') }
        }
        [void](Wait-Observation $App "gültige Auswahl für $case" { $convert.Current.IsEnabled })
        Assert-Focus $window $App 'selectionPositions'
        if ($case -eq 'large') {
            # Die Liste endet nach 200 Zeilen. Hinweis und Zähler müssen auch
            # bei einer Auswahl jenseits der Übersicht getrennt sichtbar sein.
            if ($Variant -like 'de-*') {
                $hint = 'Übersicht begrenzt. Weitere Einträge lassen sich oben über ihre Quellnummern auswählen.'
                $count = '5 von 1000 ausgewählt'
            }
            else {
                $hint = 'Overview limited. Enter source numbers above to select items beyond this list.'
                $count = '5 of 1000 selected'
            }
            $limit = Require-Control $window 'selectionLimited' $hint
            $status = Require-Control $window 'selectionValidation' $count
            Assert-Check (!$limit.Current.IsOffscreen -and !$status.Current.IsOffscreen -and
                $limit.Current.BoundingRectangle.Bottom -lt $status.Current.BoundingRectangle.Top) 'Hinweis zur begrenzten Übersicht fehlt oberhalb des Auswahlzählers.'
        }
        $value = $positions.Current.Value
        Save-WindowPng $window $App (Join-Path $evidence "$Variant-$case.png")
        Invoke-Control $window 'selectionConvert'
        [void](Wait-Observation $App "Konvertierung von $case" {
            if (Find-Control $Main 'retryConversion') {
                $problem = Find-Control -Window $Main -Name $Labels.error
                $detail = if ($problem) { (Get-Pattern $problem ([System.Windows.Automation.ValuePattern]::Pattern)).Current.Value }
                throw "Auswahl für $case fehlgeschlagen: $detail"
            }
            Find-Control $Main 'showPreview'
        })
        $files = @(Get-ChildItem -LiteralPath $directory -Recurse -File)
        $markdown = @($files | Where-Object Extension -eq '.md')
        Assert-Check ($markdown.Count -eq 1) "Unerwartete Anzahl von Markdown-Dateien für $case."
        $text = [IO.File]::ReadAllText($markdown[0].FullName)
        foreach ($marker in $expected.wanted) { Assert-Check ($text.Contains($marker)) "Bei $case fehlt $marker." }
        foreach ($marker in $expected.excluded) { Assert-Check (!$text.Contains($marker)) "Bei $case erschien $marker." }
        $hash = (Get-FileHash -LiteralPath $markdown[0].FullName -Algorithm SHA256).Hash
        Assert-Check ($hash -eq $expected.markdownSha256) "Markdown für $case weicht von der Referenz ab: $text"
        $images = @($files | Where-Object Extension -eq '.png')
        $asset = $null
        if ($case -in 'book','large') {
            Assert-Check ($images.Count -eq 1 -and $text.Contains('(images/image01.png)')) 'EPUB-Bild oder Verweis fehlt.'
            $imagePath = Join-Path $markdown[0].DirectoryName 'images\image01.png'
            Assert-Check ($images[0].FullName -ceq $imagePath) 'EPUB-Bild liegt nicht am verlinkten Ort.'
            $asset = (Get-FileHash -LiteralPath $imagePath -Algorithm SHA256).Hash
            Assert-Check ($asset -eq $expected.assetSha256) 'Falscher EPUB-Bildinhalt.'
        }
        else { Assert-Check ($images.Count -eq 0) "Unerwartetes Bild für $case." }
        Assert-Check ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -eq $before) "Quelle für $case geändert."
        Write-Verbose "$Variant/$case stimmt mit der Referenz überein."
        [ordered]@{ test = $case; positions = $value; sha256 = $before; markdownSha256 = $hash; assetSha256 = $asset }
        Invoke-Control $Main 'resetConversion' $Labels.reset
    }
}
