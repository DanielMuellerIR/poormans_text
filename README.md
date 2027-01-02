<p align="center">
  <img src="Assets/AppIcon.png" width="128" alt="Poor Man's Text app icon">
</p>

# Poor Man’s Text

[English](README.md) · [Deutsch](README.de.md)

Convert documents, spreadsheets, slides, PDFs and scans to Markdown. Extract
fields from PDF invoices and delivery notes to JSON. Both the desktop app and
the `poormans-text` command-line tool process documents locally.

![Poor Man’s Text main window](docs/images/main-window.png)

## Download

Choose the package and matching SHA-256 checksum on the [release page](../../releases).

| Platform | Package and installation |
| --- | --- |
| macOS 13 or later | Open the notarized Universal DMG and drag the app to Applications. The app can help install Pandoc if it is missing. |
| Windows 11 | Choose the x64 or ARM64 setup for per-user installation, or extract the entire portable ZIP. Both include Pandoc. [Windows installation guide (German)](windows/README.md) |
| Linux x86-64 | Install the DEB or Arch package, or extract the portable archive and run `usr/bin/poormans-text-app`. [Linux installation and dependencies (German)](docs/LINUX-BUILD.md) |

[Checksum commands (German)](docs/USER-GUIDE.de.md#download-und-installation) · [Privacy and update settings](PRIVACY.md)

## Convert a document in three steps

1. Open the app. Choose **Markdown folder** or **Textbundle**, and set another
   destination if you want to keep the result elsewhere.
2. Drop files or a folder into the app, or use the file picker. If the app shows
   **Convert**, start it there. Use content selection for individual pages,
   sheets, slides or chapters.
3. Preview the result in the app or open it in your Markdown editor. A document
   named `Report.docx` usually creates `Report-markdown/Report.md` next to the
   original. Keep any accompanying asset folders with the Markdown file.

## Examples

```sh
poormans-text Report.docx
poormans-text --textbundle Presentation.pptx
poormans-text --output ./Converted --jobs 2 ./SourceFiles
```

Run `poormans-text --formats` to check which imports work with the tools
installed on your computer. See the [CLI guide](docs/CLI.md) for selections,
profiles, automation and retrying failed batch items.

## Guides

- [German user guide](docs/USER-GUIDE.de.md) for supported formats, OCR, output
  choices and troubleshooting.
- [Clipboard import](docs/CLIPBOARD-IMPORT.md) for plain text, formatted text and images.
- [Receipt extraction](docs/RECEIPT-EXTRACTION.md) and an
  [illustrated walkthrough (German)](docs/USER-GUIDE.de.md#belegdaten-auslesen).
- [Architecture](docs/ARCHITECTURE.md) and build instructions for
  [macOS](docs/BUILD-AND-TEST.md), [Windows](docs/WINDOWS-BUILD.md) and
  [Linux](docs/LINUX-BUILD.md).

Source version **0.41.38**. [Release notes](docs/releases/0.41.38.md) · [Changelog](CHANGELOG.md)

Poor Man’s Text uses the **WTFPL**, Version 2. See [LICENSE](LICENSE) · [Third-party notices](THIRD-PARTY-NOTICES.md)
