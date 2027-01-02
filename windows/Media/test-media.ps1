param(
    [Parameter(Mandatory = $true)]
    [string] $MediaExecutable,
    [string] $CliExecutable
)

$ErrorActionPreference = 'Stop'
$MediaExecutable = (Resolve-Path -LiteralPath $MediaExecutable).Path
if ($CliExecutable) { $CliExecutable = (Resolve-Path -LiteralPath $CliExecutable).Path }
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("pmt-media-test-" + [Guid]::NewGuid().ToString("N"))

function Invoke-Media {
    $result = & $MediaExecutable @args
    if ($LASTEXITCODE -ne 0) { throw "Media helper exited with status $LASTEXITCODE." }
    return $result | ConvertFrom-Json
}

function Assert-Media([bool] $Condition, [string] $Message) {
    if (!$Condition) { throw $Message }
}

function New-Pdf([string] $Path) {
    $first = "BT /F1 14 Tf 40 400 Td (Receipt number 1042) Tj ET"
    $second = "BT /F1 14 Tf 60 300 Td (Second page 8670) Tj ET"
    $records = @(
        '<< /Type /Catalog /Pages 2 0 R >>'
        '<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>'
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 500] /UserUnit 2 /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>'
        '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 500] /Rotate 90 /Resources << /Font << /F1 5 0 R >> >> /Contents 7 0 R >>'
        '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'
        "<< /Length $($first.Length) >>`nstream`n$first`nendstream"
        "<< /Length $($second.Length) >>`nstream`n$second`nendstream"
    )
    Write-PdfFixture $Path $records
}

function Write-PdfFixture([string] $Path, [string[]] $Records) {
    $pdf = [System.Text.StringBuilder]::new("%PDF-1.7`n")
    $offsets = @()
    for ($i = 0; $i -lt $records.Count; $i++) {
        $offsets += $pdf.Length
        [void] $pdf.Append("$($i + 1) 0 obj`n$($records[$i])`nendobj`n")
    }
    $xref = $pdf.Length
    $entries = $Records.Count + 1
    [void] $pdf.Append("xref`n0 $entries`n0000000000 65535 f `n")
    foreach ($offset in $offsets) {
        [void] $pdf.Append(("{0:0000000000} 00000 n `n" -f $offset))
    }
    [void] $pdf.Append("trailer`n<< /Size $entries /Root 1 0 R >>`nstartxref`n$xref`n%%EOF`n")
    [System.IO.File]::WriteAllText($Path, $pdf.ToString(), [System.Text.Encoding]::ASCII)
}

function New-PdfStream([string] $Options, [string] $Data) {
    "<< $Options /Length $($Data.Length) >>`nstream`n$Data`nendstream"
}

function New-FormScan([string] $Path) {
    $heading = 'BT /F1 14 Tf 25 460 Td (Digital heading for the scanned page) Tj ET'
    $large = "$heading q 0.8 0 0 0.8 20 20 cm /Outer Do Q"
    $small = "$heading q 0.1 0 0 0.1 20 20 cm /Outer Do Q"
    $resources = '/Resources << /Font << /F1 5 0 R >> /XObject << /Outer 8 0 R >> >>'
    # Dasselbe Bild liegt in zwei verschachtelten Forms mit eigenen Matrizen.
    # Die Platzierung auf der Seite entscheidet, ob das Bild als Scan zählt.
    $image = 'FF22' * 32768 + '>'
    $outerClip = '40 20 m 260 20 l 276 20 280 24 280 40 c 280 410 l 280 426 276 430 260 430 c 40 430 l 24 430 20 426 20 410 c 20 40 l 20 24 24 20 40 20 c h'
    # Gleiche Umlaufrichtung. W* lässt bei zwei Konturen nur den schmalen Rahmen.
    $innerClip = '48 34 m 252 34 l 266 34 268 38 268 52 c 268 398 l 268 412 266 416 252 416 c 48 416 l 34 416 32 412 32 398 c 32 52 l 32 38 34 34 48 34 c h'
    $records = @(
        '<< /Type /Catalog /Pages 2 0 R >>'
        '<< /Type /Pages /Kids [3 0 R 4 0 R 11 0 R 13 0 R 15 0 R 17 0 R 19 0 R] /Count 7 >>'
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 500] $resources /Contents 6 0 R >>"
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 500] $resources /Contents 7 0 R >>"
        '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>'
        (New-PdfStream '' $large)
        (New-PdfStream '' $small)
        (New-PdfStream '/Type /XObject /Subtype /Form /BBox [0 0 500 350] /Matrix [0 1 -1 0 350 0] /Resources << /XObject << /Inner 9 0 R >> >>' '/Inner Do')
        (New-PdfStream '/Type /XObject /Subtype /Form /BBox [0 0 300 200] /Matrix [1.5 0 0 1.5 0 0] /Resources << /XObject << /Scan 10 0 R >> >>' 'q 300 0 0 200 0 0 cm /Scan Do Q')
        (New-PdfStream '/Type /XObject /Subtype /Image /Width 256 /Height 256 /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /ASCIIHexDecode' $image)
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 500] $resources /Contents 12 0 R >>"
        (New-PdfStream '' "$heading q 0.8 0 0 0.8 280 20 cm /Outer Do Q")
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 500] $resources /Contents 14 0 R >>"
        (New-PdfStream '' "$heading q 90 60 40 30 re W n 0.8 0 0 0.8 20 20 cm /Outer Do Q")
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 500] $($resources.Replace('8 0 R','16 0 R')) /Contents 6 0 R >>"
        (New-PdfStream '/Type /XObject /Subtype /Form /BBox [0 0 40 40] /Matrix [0 1 -1 0 350 0] /Resources << /XObject << /Inner 9 0 R >> >>' '/Inner Do')
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 500] $($resources.Replace('/Outer 8 0 R','/Scan 10 0 R')) /Contents 18 0 R >>"
        (New-PdfStream '' "$heading q $outerClip W n 300 0 0 450 0 0 cm /Scan Do Q")
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 500] $($resources.Replace('/Outer 8 0 R','/Scan 10 0 R')) /Contents 20 0 R >>"
        (New-PdfStream '' "$heading q $outerClip $innerClip W* n 300 0 0 450 0 0 cm /Scan Do Q")
    )
    Write-PdfFixture $Path $records
}

function New-Gif([string] $Path, [bool] $Transparent) {
    $keep = if ($Transparent) { '05' } else { '04' }
    $restore = if ($Transparent) { '09' } else { '08' }
    # Der globale Hintergrund ist Blau (Index 2). Im zweiten Frame steht
    # an Index 2 seiner lokalen Palette eine andere Farbe.
    $hex = @"
        47 49 46 38 39 61 04 00 02 00 F1 02 00
        00 00 00 8E 1D 29 0F 2F C1 21 9A 40
        21 F9 04 $keep 00 00 00 00
        2C 01 00 00 00 02 00 02 00 00 02 04 0C C3 30 05 00
        21 F9 04 $restore 00 00 00 00
        2C 02 00 00 00 02 00 01 00 81
        00 00 00 8E 1D 29 F0 B0 22 21 9A 40
        02 02 1C 57 00
        21 F9 04 $keep 00 00 00 00
        2C 00 00 00 00 01 00 01 00 00 02 02 5C 01 00
        3B
"@
    $bytes = [byte[]] ($hex.Trim() -split '\s+' | ForEach-Object { [Convert]::ToByte($_, 16) })
    [System.IO.File]::WriteAllBytes($Path, $bytes)
}

function Test-Gif([string] $Path, [bool] $Transparent) {
    New-Gif $Path $Transparent
    $expected = if ($Transparent) { [Drawing.Color]::White } else { [Drawing.Color]::FromArgb(15, 47, 193) }
    $red = [Drawing.Color]::FromArgb(142, 29, 41)
    $green = [Drawing.Color]::FromArgb(33, 154, 64)
    $root = Split-Path -Parent $Path
    $png = Join-Path $root 'raster.png'
    $sourceHash = (Get-FileHash -LiteralPath $Path).Hash
    $preview = Invoke-Media 'image-render' $Path '1' 'preview'
    Assert-Media ($preview.count -eq 3 -and $preview.width -eq 4 -and $preview.height -eq 2) 'The GIF canvas dimensions changed.'
    $bitmap = [Drawing.Bitmap]::new($png)
    try {
        Assert-Media ($bitmap.GetPixel(0, 0).ToArgb() -eq $expected.ToArgb()) "Invalid initial GIF background (transparent: $Transparent)."
        Assert-Media ($bitmap.GetPixel(1, 0).ToArgb() -eq $red.ToArgb()) 'The first GIF frame was not placed at its offset.'
    } finally { $bitmap.Dispose() }
    Remove-Item -LiteralPath $png

    $null = Invoke-Media 'image-render' $Path '2' 'preview'
    $bitmap = [Drawing.Bitmap]::new($png)
    try {
        Assert-Media ($bitmap.GetPixel(2, 0).ToArgb() -eq $green.ToArgb()) 'The GIF frame was disposed before rendering.'
    } finally { $bitmap.Dispose() }
    Remove-Item -LiteralPath $png

    $null = Invoke-Media 'image-render' $Path '3' 'preview'
    $bitmap = [Drawing.Bitmap]::new($png)
    try {
        Assert-Media ($bitmap.GetPixel(0, 0).ToArgb() -eq $green.ToArgb()) 'The third GIF frame did not render.'
        Assert-Media ($bitmap.GetPixel(2, 0).ToArgb() -eq $expected.ToArgb()) "Invalid GIF background after disposal 2 (transparent: $Transparent)."
        Assert-Media ($bitmap.GetPixel(2, 1).ToArgb() -eq $red.ToArgb()) 'GIF disposal changed pixels outside the frame.'
    } finally { $bitmap.Dispose() }
    Remove-Item -LiteralPath $png
    Assert-Media ((Get-FileHash -LiteralPath $Path).Hash -eq $sourceHash) 'The GIF source changed.'
}

function New-Tiff([string] $Path) {
    # Zwei echte, unkomprimierte 8-Bit-Seiten als Baseline-TIFF.
    $writer = [System.IO.BinaryWriter]::new([System.IO.File]::Create($Path))
    try {
        $writer.Write([uint16] 0x4949)
        $writer.Write([uint16] 42)
        $writer.Write([uint32] 8)
        $ifdSize = 2 + 9 * 12 + 4
        $firstStrip = 8 + 2 * $ifdSize
        $frames = @(
            @{ Width = 12; Height = 8; Offset = $firstStrip; Next = 8 + $ifdSize }
            @{ Width = 9; Height = 17; Offset = $firstStrip + 12 * 8; Next = 0 }
        )
        foreach ($frame in $frames) {
            $entries = @(
                @{ Tag = 256; Type = 4; Value = $frame.Width }
                @{ Tag = 257; Type = 4; Value = $frame.Height }
                @{ Tag = 258; Type = 3; Value = 8 }
                @{ Tag = 259; Type = 3; Value = 1 }
                @{ Tag = 262; Type = 3; Value = 1 }
                @{ Tag = 273; Type = 4; Value = $frame.Offset }
                @{ Tag = 277; Type = 3; Value = 1 }
                @{ Tag = 278; Type = 4; Value = $frame.Height }
                @{ Tag = 279; Type = 4; Value = ($frame.Width * $frame.Height) }
            )
            $writer.Write([uint16] $entries.Count)
            foreach ($entry in $entries) {
                $writer.Write([uint16] $entry.Tag)
                $writer.Write([uint16] $entry.Type)
                $writer.Write([uint32] 1)
                $writer.Write([uint32] $entry.Value)
            }
            $writer.Write([uint32] $frame.Next)
        }
        foreach ($frame in $frames) {
            $writer.Write([byte[]]::new($frame.Width * $frame.Height))
        }
    } finally { $writer.Dispose() }
}

New-Item -ItemType Directory -Path $work | Out-Null
Push-Location -LiteralPath $work
try {
    Assert-Media ((Invoke-Media 'probe' 'pdf').version -eq 1) 'The PDFium probe failed.'
    Assert-Media ((Invoke-Media 'probe' 'image').version -eq 1) 'The WIC probe failed.'

    $mediaDirectory = Split-Path -Parent $MediaExecutable
    if (Test-Path -LiteralPath (Join-Path $mediaDirectory 'pmt-media.runtime-files.json')) {
        $mediaDirectory = Join-Path $mediaDirectory 'Media'
    }
    $tesseract = Join-Path $mediaDirectory 'tesseract.exe'
    $models = Join-Path $mediaDirectory 'tessdata'
    $languages = & $tesseract '--tessdata-dir' $models '--list-langs'
    Assert-Media ($LASTEXITCODE -eq 0) 'Tesseract could not start with the packaged DLLs.'
    foreach ($language in @('deu', 'eng', 'osd')) {
        Assert-Media ($language -in $languages) "The packaged Tesseract data for $language is missing."
    }

    $source = Join-Path $work 'source.pdf'
    New-Pdf $source
    $sourceHash = (Get-FileHash -LiteralPath $source).Hash
    $info = Invoke-Media 'pdf-info' $source '2'
    Assert-Media ($info.pageCount -eq 2 -and $info.pages[1].width -eq 500) 'The PDF page or its rotation was lost.'

    $selection = Join-Path $work 'pages.json'
    [System.IO.File]::WriteAllText($selection, '[2]')
    $manifest = Invoke-Media 'pdf-text' $source $selection
    $page = Get-Content -Raw 'page-2.json' | ConvertFrom-Json
    Assert-Media ($manifest.indices.Count -eq 1 -and $page.text.Trim() -eq 'Second page 8670') 'PDF text selection changed.'
    Assert-Media ($page.geometry.width -eq 500 -and $page.geometry.height -eq 300) 'Wrong text geometry after page rotation.'
    Assert-Media ($page.geometry.lines.Count -eq 1 -and $page.geometry.lines[0].text -eq 'Second page 8670') 'Lost line geometry.'
    Assert-Media ([Math]::Abs($page.geometry.lines[0].bounds.x - 300) -lt 6) 'The rotated line origin is incorrect.'
    Assert-Media (!(Test-Path 'page-1.json')) 'An unselected PDF page was extracted.'

    Remove-Item -LiteralPath 'page-2.json'
    $forms = Join-Path $work 'forms.pdf'
    New-FormScan $forms
    $formHash = (Get-FileHash -LiteralPath $forms).Hash
    [System.IO.File]::WriteAllText($selection, '[1,2,3,4,5,6,7]')
    $null = Invoke-Media 'pdf-text' $forms $selection
    foreach ($number in 1..7) {
        $page = Get-Content -Raw "page-$number.json" | ConvertFrom-Json
        Assert-Media ($page.text.Trim() -eq 'Digital heading for the scanned page') 'The digital heading was lost.'
        Assert-Media ($page.hasGraphics -and ($page.scanCandidate -eq ($number -in 1,6))) "Invalid scan candidate on Form XObject page $number."
        Remove-Item -LiteralPath "page-$number.json"
    }
    Assert-Media ((Get-FileHash -LiteralPath $forms).Hash -eq $formHash) 'The PDF source changed.'

    $manifest = Invoke-Media 'pdf-receipt' $source
    $receipt = Get-Content -Raw 'receipt-1.json' | ConvertFrom-Json
    Assert-Media ($manifest.indices.Count -eq 2 -and ($receipt.words.text -join ' ') -eq 'Receipt number 1042') 'The receipt words were lost.'
    Assert-Media ([Math]::Abs($receipt.words[0].rectangle.x - (40 * 25.4 / 72)) -lt 1) 'Receipt coordinates use the wrong units or origin.'
    $receipt = Get-Content -Raw 'receipt-2.json' | ConvertFrom-Json
    Assert-Media ($receipt.geometry.rotation -eq 90) 'Receipt rotation was lost.'

    $preview = Invoke-Media 'pdf-render' $source '2' 'preview'
    Assert-Media ($preview.width -eq 500 -and $preview.height -eq 300 -and (Test-Path 'raster.png')) 'The rotated preview has incorrect dimensions.'
    Assert-Media ((Get-FileHash -LiteralPath $source).Hash -eq $sourceHash) 'The PDF source changed.'
    Remove-Item -LiteralPath 'raster.png'

    $null = Invoke-Media 'pdf-render' $source '1' 'ocr'
    $raster = Join-Path $work 'raster.png'
    $tsv = & $tesseract $raster 'stdout' '--tessdata-dir' $models '-l' 'eng' '--psm' '6' 'tsv'
    Assert-Media ($LASTEXITCODE -eq 0) 'Tesseract could not read the generated PDF raster.'
    Assert-Media ($tsv[0].StartsWith("level`tpage_num`t") -and ($tsv -match "`t1042$")) 'Tesseract omitted the receipt number or TSV geometry.'
    Remove-Item -LiteralPath $raster

    Add-Type -AssemblyName System.Drawing
    Test-Gif (Join-Path $work 'opaque.gif') $false
    Test-Gif (Join-Path $work 'transparent.gif') $true

    $image = Join-Path $work 'frames.tiff'
    New-Tiff $image
    $info = Invoke-Media 'image-info' $image
    Assert-Media ($info.frameCount -eq 2 -and $info.width -eq 12 -and $info.height -eq 8) 'The TIFF frame inventory changed.'
    $preview = Invoke-Media 'image-render' $image '2' 'preview'
    Assert-Media ($preview.count -eq 2 -and $preview.width -eq 9 -and $preview.height -eq 17) 'The wrong TIFF frame was rendered.'

    if ($CliExecutable) {
        $request = Join-Path $work 'receipt-request.json'
        $wire = @{
            action = 'inspect'
            source = $source
            page = 0
        } | ConvertTo-Json -Compress
        [System.IO.File]::WriteAllText($request, $wire)
        $response = & $CliExecutable 'receipt-editor' '--request' $request
        Assert-Media ($LASTEXITCODE -eq 0) 'The receipt editor could not open the fixture.'
        $response = $response | ConvertFrom-Json
        $expectedWidth = 2 * 300 * 25.4 / 72
        Assert-Media ($response.ok -and $response.pages.Count -eq 2) 'The receipt editor lost PDF pages.'
        Assert-Media ([Math]::Abs($response.pages[0].bounds.width - $expectedWidth) -lt 0.01) 'Receipt coordinates ignored PDF UserUnit.'
        Assert-Media ($response.sourceIdentity.sha256 -eq $sourceHash.ToLowerInvariant()) 'The preview referenced other PDF bytes.'
        Assert-Media ($response.preview.width -eq 300 -and $response.preview.height -eq 500) 'The receipt preview did not match its PDF page.'
    }

    Write-Output 'Windows media fixtures passed.'
} finally {
    Pop-Location
    Remove-Item -LiteralPath $work -Recurse -Force
}
