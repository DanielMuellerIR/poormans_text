# Drittanbieterhinweise

Für Poor Man’s Text gilt die [Projektlizenz](LICENSE). Die folgenden Hinweise
nennen Komponenten und Fundstellen in den Ausgaben für macOS, Windows und Linux.
Maßgeblich für ein bestimmtes Paket sind dessen Bestandteile und Lizenztexte.

## macOS

- Sparkle 2.9.4 prüft und installiert App-Updates. Der Build übernimmt die
  Lizenzhinweise des Frameworks nach `Contents/Resources/Sparkle-LICENSE.txt`.
- Swift Markdown 0.8.0 und swift-cmark 0.9.0 verarbeiten Markdown. Die
  mitgelieferten Lizenztexte liegen im Quellcode unter
  [App/Markdown-LICENSES.txt](App/Markdown-LICENSES.txt) und in der App unter
  `Contents/Resources/Markdown-LICENSES.txt`.
- Die App verwendet eine lokal installierte Pandoc-Version.

## Windows

- Das Paket enthält Pandoc 3.15 als separates x64-Programm, auch im ARM64-Paket.
  Die Dateien des Pandoc-Archivs liegen unter `Pandoc/`.
  Im [Release 0.41.32](https://github.com/DanielMuellerIR/poormans_text/releases/tag/v0.41.32)
  enthält `Poor-Mans-Text-0.41.32-windows-sources.zip` unter anderem
  `pandoc-3.15.tar.gz`, die Quellen von Tesseract und `SOURCES.txt`.
  Die Prüfsumme steht in der zugehörigen Datei mit der Endung `.zip.sha256`.
- In `Licenses/` liegen Hinweise zu Swift und Foundation, Swift Markdown,
  swift-cmark, Swift Crypto, Swift ASN.1, zlib, .NET und dem WebView2-Paket.
  Für die gerenderte Vorschau verwendet die App die installierte WebView2-Laufzeit.
- PDFium, qpdf, Tesseract und Sprachdaten liegen unter `Media/`.
  Die [Hinweise zu Windows-Medienkomponenten](windows/Media/THIRD-PARTY-NOTICES.md)
  nennen Versionen, Herkunft und die Ablage unter `Media/Licenses/`.
  Das [Manifest der Medienkomponenten](windows/Media/media-dependencies.json)
  hält die ausgewählten Archive fest.

## Linux

- Im Paket liegen Hinweise zur Swift-Laufzeit und zu ausgewählten Bibliotheken
  unter `usr/lib/poormans-text/licenses/`. Swift Markdown und swift-cmark werden
  auch unter Linux verwendet. Der Paketbau übernimmt ihre gemeinsamen
  [Lizenztexte](App/Markdown-LICENSES.txt) als `Markdown-LICENSES.txt`
  in denselben Ordner. Im veröffentlichten Linux-ZIP von 0.41.32 fehlt
  diese Datei noch.
- Pakete mit GTK-Oberfläche enthalten die Hinweise zu Rust-Abhängigkeiten und
  Schriften unter `usr/lib/poormans-text/ui/THIRD-PARTY-NOTICES.txt`.
- Werkzeuge wie Pandoc und bubblewrap kommen vom Zielsystem.
  Die [Linux-Anleitung](docs/LINUX-BUILD.md) beschreibt die Voraussetzungen.

## Schriften im Quellstand nach 0.41.32

Die Windows- und Linux-Oberflächen enthalten Geist und Geist Mono 1.10.0.
© 2026 The Geist Project Authors. Die [SIL Open Font License 1.1](linux/app/fonts/OFL.txt)
und die [Herkunft der Schriftdateien](linux/app/fonts/SOURCE.json) liegen im
Quellcode. In Windows-Paketen steht die Lizenz unter `Licenses/Geist-OFL.txt`,
in Linux-GTK-Paketen in den oben genannten Hinweisen.
