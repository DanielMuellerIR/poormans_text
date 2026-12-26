param(
    [Parameter(Mandatory = $true)]
    [string]$Cli,

    [Parameter(Mandatory = $true)]
    [string]$Pandoc
)

$ErrorActionPreference = 'Stop'
$Cli = (Resolve-Path -LiteralPath $Cli).Path
$Pandoc = (Resolve-Path -LiteralPath $Pandoc).Path
$fixture = Join-Path $PSScriptRoot '..\..\Tests\PoorMansTextCoreTests\Fixtures\WordProcessing\libreoffice.doc'
$workspace = Join-Path ([System.IO.Path]::GetTempPath()) "pmt-doc-test-$([Guid]::NewGuid().ToString('N'))"
$source = Join-Path $workspace 'Document with spaces.doc'
$output = Join-Path $workspace 'result'

try {
    New-Item -ItemType Directory -Path $workspace | Out-Null
    Copy-Item -LiteralPath $fixture -Destination $source
    $sourceHash = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash

    $catalog = & $Cli --formats --json --pandoc $Pandoc | Out-String | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0) { throw 'Reading the format catalog failed.' }
    $doc = @($catalog.formats | Where-Object { $_.format -eq 'doc' })
    if ($doc.Count -ne 1 -or -not $doc[0].available) {
        throw "The isolated DOC backend is unavailable. $($doc[0].unavailableReason)"
    }

    $conversion = & $Cli --json --pandoc $Pandoc --output $output $source | Out-String | ConvertFrom-Json
    if ($LASTEXITCODE -ne 0 -or -not $conversion.ok) { throw "DOC conversion failed. $($conversion.error)" }
    $markdown = Get-Content -LiteralPath $conversion.markdownFile -Encoding UTF8 -Raw
    # Writer darf Text innerhalb eines Absatzes über mehrere Zeilen umbrechen.
    $markdown = $markdown -replace '\s+', ' '
    foreach ($fragment in @('Fixture heading', 'First list item', 'Second list item', 'Birnen',
            'Final paragraph')) {
        if ([regex]::Matches($markdown, [regex]::Escape($fragment)).Count -ne 1) {
            throw "Expected one occurrence of '$fragment' in Markdown."
        }
    }
    if ($conversion.diagnostics.code -notcontains 'legacyWord.potentialLoss') {
        throw 'The DOC content loss diagnostic is missing.'
    }
    if (@($conversion.assets).Count -ne 1 -or -not (Test-Path -LiteralPath $conversion.assets[0] -PathType Leaf)) {
        throw 'The DOC image export is missing.'
    }
    if ((Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash -ne $sourceHash) {
        throw 'The source DOC changed.'
    }
} finally {
    if (Test-Path -LiteralPath $workspace) { Remove-Item -LiteralPath $workspace -Recurse -Force }
}
