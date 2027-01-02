# Extract receipt data

The macOS, Windows and Linux GTK editors save the same versioned JSON mask
for one partner and document type. A region rule reads a rectangle on a given
page. Date and identifier rules look for values of the expected shape on the
same row to the right of a label. The label and value can move together
between receipts. A region stays at its saved location.

The review mode displays missing and ambiguous fields. Show a candidate's
source to highlight it in the PDF, then choose its value directly or enter
a correction. The editor keeps corrections with their source receipt while
you switch between test PDFs. Corrections can be exported to a new result
JSON. They do not change the PDF or the field rule.

Select saved mask files to look for one that matches the current receipt.
A proposal needs the printed partner name and at least one confirmed rule.
Printed document-type text and the proportion of confirmed rules improve
the match. Tied masks require a manual choice. Review the proposed mask
before applying it.

Use **Add Test PDFs…** to compare more examples before you save a mask.
Switch PDFs to inspect individual matches or compare up to 50 at once.
The comparison lists confirmed, missing and ambiguous fields for each PDF
and totals for each field. It measures the rules before manual corrections.
Unreadable files are reported separately and do not count as missing fields.

## Invoice positions and totals

A printed table with a recognized description and amount header can yield
line items. The detector also reads position, quantity and unit price when
their columns have recognized labels. For example, it understands
`Description / Quantity / Unit price / Amount` and
`Bezeichnung / Menge / Einzelpreis / Betrag`. A table begins at its header
and ends at the first nonmatching row. Repeated headers can start new
tables on later pages. Wrapped descriptions, tables continued without a
header and unfamiliar column labels may omit positions. Check the detected
rows against the source before using them.

When net, a single tax total and gross are printed with recognizable labels,
the extractor checks net plus tax against gross using decimal arithmetic.
Both German and English amount formats with two decimal places are supported.
Repeated distinct totals, incompatible currencies and unrecognized layouts
remain unverified. A mismatch or ambiguous total requires review. This check
uses the printed totals. It does not derive tax, sum line items or reconcile
multiple tax lines.

## Unattended CLI

```sh
mkdir -p Results
poormans-text extract --mask northwood-invoice.json --output-dir Results --format json Invoice1.pdf Invoice2.pdf
poormans-text extract --mask northwood-invoice.json --format csv --output Results/invoices.csv Invoice1.pdf Invoice2.pdf
```

With JSON, the output folder must exist. Without `--output-dir`, each result
is written beside its input. JSON is the default format. Use `--` before input
names beginning with a dash. The complete input filename is preserved, for
example `Invoice-4711.pdf.json`. Existing files and same-name collisions in the
chosen directory are reported per input. If two inputs target the same name,
both are flagged. Other inputs still run.

The combined UTF-8 CSV contains one row per recognized position, or one row
with blank position columns when an invoice has no recognized positions.
The source path, partner, type, review status, totals and selected mask
fields are repeated in each row. Mask field columns have the prefix `field:`.
Cells that could be interpreted as spreadsheet formulas begin with an
apostrophe. Full extracted strings and evidence remain available in the
JSON results. The CSV includes all successfully read receipts, including
those that require review. The batch reads the saved mask afresh for each
PDF. Manual corrections made in an editor are kept in that receipt's
individual JSON export. Failed documents are listed in the summary.
Existing destinations are protected. A cancelled run does not publish an
unfinished CSV.

The command writes one JSON summary to stdout and human-readable progress
or errors to stderr. Its `items` array follows input order. Each item has
an absolute `source` path, a `status`, an `output` path for published
individual JSON results, and a `diagnostic` when available. For combined
CSV, the published file appears as `output` at the summary root.

| Exit | Meaning |
| --- | --- |
| 0 | Every document succeeded (`success`). |
| 1 | At least one document needs review (`reviewRequired`) or failed (`failed`). Inspect each item. |
| 2 | The invocation, mask, or shared destination is invalid. The summary includes `error`. |
| 130 | The run was cancelled. Check `cancelled` and per-input status. Completed JSON files remain available. |

## Result JSON, version 1

| Key | Contents |
| --- | --- |
| `partner`, `documentType` | Labels from the mask. |
| `data` | Field names mapped to the exact extracted strings or `null`. |
| `sources` | Field names mapped to lists of text snippets with page, rectangle and origin. |
| `review` | Field names mapped to status and any diagnostic. Choosing a source adds its zero-based index as `selectedSource`. |
| `needsReview` | Whether a field is missing or ambiguous, the extraction flagged possible omitted table rows, or the printed totals disagree or are ambiguous. |
| `lineItems` | Optional list of extracted position rows. Each row has `description`, `amount`, `sources`, and any recognized `position`, `quantity` and `unitPrice`. |
| `lineItemsMayBeIncomplete` | Present and true when a recognized table has indications of unsupported rows or reaches its output limit. |
| `totals` | Optional printed `net`, `tax` and `gross` evidence, with status `matched`, `mismatch`, `incomplete` or `ambiguous`, and `candidates` when more than one printed amount matches a label. |

Field names are unique strings. Field status is `confirmed`, `missing`,
`ambiguous` or `corrected`. Missing and ambiguous fields have a `null` value.
Candidate sources remain available after a correction.

Source pages are zero-based. Rectangles contain `x`, `y`, `width` and
`height` in physical millimeters in unrotated PDF page space, from the PDF
coordinate origin, with y increasing upwards. Cropping and display zoom
do not change these coordinates. Evidence has origin `embeddedText` or `ocr`.

## Local PDF reading

Receipt extraction reads embedded text using PDFKit on macOS, PDFium on
Windows and Poppler on Linux. On Linux, qpdf 11 or later checks PDF encryption
and page geometry. A PDF with no usable embedded text is rendered locally
for word-level OCR using Apple Vision on macOS and Tesseract on Windows
and Linux. Tesseract uses installed German and English models when available,
with an installed language as fallback. OCR precision depends on the scan
quality, language and orientation. Check OCR values against the highlighted
source. In a mixed PDF, extraction currently uses the embedded text.

Anchored rules support printed dates in `YYYY-MM-DD` or day–month–year with
dots, slashes or hyphens, and alphanumeric identifiers containing at least
one digit. The PDF limits are 64 MiB, 1,000 pages, 100,000 UTF-16 units per
page and one million per document. OCR of image-only PDFs is limited to 20
pages and 4,000 raster pixels per edge. A PDF without recognized words, a
password-protected PDF or a missing local OCR backend reports an error.
