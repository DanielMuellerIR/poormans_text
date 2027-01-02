# Use Poor Man’s Text from the command line

[User guide (German)](USER-GUIDE.de.md) · [Integration contract](FASTRA-CONTRACT.md)

## Check the installation

```sh
poormans-text --version
poormans-text --help
poormans-text --formats
poormans-text --formats --json
```

The format catalog shows which tools each import requires and whether the app
can find them. A listed tool does not guarantee every variant of the format
will convert. Use `--pandoc PATH` to test or use a specific Pandoc executable.

The examples use the executable on `PATH`. In a portable Windows package,
run `.\poormans-text.exe` in PowerShell from the extracted directory. In a
portable Linux package, use `./usr/bin/poormans-text`. Where a command creates
a directory, use your shell’s equivalent if needed. The help follows the
system language. Set `PMT_LANGUAGE` to `de` or `en` to override it. Tool
messages and protocol values can still be in English.

## Convert and choose an output

```sh
poormans-text Report.docx
poormans-text --output ./Report-Export Report.docx
poormans-text --textbundle Presentation.pptx
poormans-text --stdout table.csv
poormans-text --literal-text --stdout notes.txt
```

With one document, the default is a sibling directory such as
`Report-markdown` containing `Report.md` and any images or attachments.
`--output` selects a new result directory for one document. With a batch,
`--output` identifies the parent directory for the results. `--textbundle`
packages `text.md`, `info.json` and `assets/` together. For a single document
with `--textbundle --output`, the destination must end in `.textbundle`.

Use `--literal-text` with a single UTF-8 `.txt` file up to 64 MiB. The
converter wraps the text in a Markdown code block so that links, HTML and
formatting examples remain literal. Folder scans skip plain text files.

`--stdout` writes the Markdown of one document without accompanying files.
Use a Markdown folder or Textbundle when the result needs images, attachments
or multiple documents. `--stdout` cannot be combined with `--json`, `--output`,
`--textbundle`, `--jobs` or folder inputs. MBOX and ENEX collections require
folder output.

## Select content and save options

```sh
poormans-text --pdf-pages 2-4 Contract.pdf
poormans-text --sheet-name Budget --cell-range A1:D8 Workbook.xlsx
poormans-text --slides 1,3-5 --notes off Presentation.pptx
poormans-text --epub-chapters 2,4 Book.epub
poormans-text --save-profile 'Office import' --frontmatter --report
poormans-text --profile 'Office import' --no-frontmatter Minutes.docx
```

Page, slide and chapter numbers start at 1. Use `--list-pages`, `--list-sheets`,
`--list-slides` or `--list-chapters` with a source to inspect it before converting.
`--frontmatter` puts available metadata such as title, author or date in a
YAML block at the start of the Markdown. Options supplied on the command line
take precedence over profile values.

[PDF pages](PDF-IMPORT.md#seiten-auswählen) · [Worksheets](SPREADSHEET-SELECTION.md) ·
[Slides](PRESENTATION-SELECTION.md) · [EPUB chapters](EPUB-SELECTION.md) · [Profiles](PROFILES.md)

## Plan and run a batch

```sh
poormans-text --plan --json --output ./Converted ./SourceFiles
poormans-text --json --report --output ./Converted --jobs 2 ./SourceFiles > batch-result.json
```

Use `--plan --json` to check destinations and conflicts before conversion.
Each planned item gives the `input`, detected `format` (or `unknown`),
`outputDirectory`, `missingTools` and `conflict`. A conflicting item can also
include a `suggestedOutputDirectory`. The plan reserves no files, so the
converter checks all destinations again when it runs. Choose `--rename-conflicts` if you
want a conversion to pick another name for a conflicting destination. Existing
results are protected. Use `--jobs auto` to let the program choose concurrency
according to file type, input size, processor count and estimated available
memory at the start of the batch. If the estimate is unavailable the program
runs one conversion at a time. You can also set a fixed number from 1 to 4.

A folder input searches for supported documents and mirrors subfolders under
the batch destination. Each complete result is published separately. A failed
document does not discard other completed results. The JSON `results` array
follows input order and includes an `input` path and `ok` flag for each item.

## Retry selected batch items

1. Correct the problem reported for the failed documents. For a destination
   conflict, supply another destination if needed.
2. Save the absolute paths of the documents to retry as a nonempty JSON array.
   Use input paths from `results[].input`, not the output paths.
3. Repeat the command with the original inputs in their original order and
   add `--retry-inputs retry.json`.

For example, `retry.json` can contain:

```json
[
  "/home/example/SourceFiles/Quarter 2/Contract.pdf"
]
```

```sh
poormans-text --json --report --output ./Converted --jobs 2 --retry-inputs retry.json ./SourceFiles
```

On Windows, use absolute paths with escaped backslashes in JSON, for example
`"C:\\Documents\\SourceFiles\\Contract.pdf"`. The CLI checks that every path
still refers to a member of the batch before writing output. An ambiguous
match is rejected. The first occurrence of each source still determines its
relative destination. All sources from the original batch stay protected,
including items skipped by the retry.

## Process results in scripts

```sh
poormans-text --progress --json --source-map --report --output ./Export -- Report.docx
```

`--json` writes the final response to standard output. `--progress` writes
progress to standard error. `--source-map` records available source positions
when used with `--json` or `--report`. `--report` stores the conversion report
in the result folder. Use `--` before filenames that start with a dash.

On an error, the JSON may include a `recovery` value next to `error`,
including in a failed `results[]` item. Values are `source`, `destination`,
`timeout`, `pandoc` and `retry`. Read the error message for the details of the
failure. [Exit codes and JSON contract](FASTRA-CONTRACT.md) · [Conversion reports](CONVERSION-REPORT.md) ·
[Diagnostics](DIAGNOSTICS.md)

## Apply a receipt mask

```sh
mkdir -p Results
poormans-text extract --mask invoice-mask.json --output-dir Results Invoice-4711.pdf Invoice-4712.pdf
poormans-text extract --mask invoice-mask.json --format csv --output Results/items.csv Invoice-4711.pdf Invoice-4712.pdf
```

The destination folder must already exist. The app and CLI read the same JSON
mask on every supported platform. Image-only PDFs use local OCR. Mixed PDFs
use the embedded text. Review missing or ambiguous values and check the CSV
rows against the source before importing them into another application.
[Receipt extraction and result JSON](RECEIPT-EXTRACTION.md)
