<p align="center">
  <img src="Assets/AppIcon.png" width="128" alt="App-Symbol von Poor Man's Text">
</p>

# Poor Man’s Text

[English](README.md) · [Deutsch](README.de.md)

Wandle Dokumente, Tabellen, Folien, PDFs und Scans in Markdown um. Lies Felder
aus PDF-Rechnungen und Lieferscheinen als JSON aus. Desktop-App und
Kommandozeilenprogramm `poormans-text` verarbeiten die Dokumente lokal.

![Hauptfenster von Poor Man’s Text](docs/images/main-window.de.png)

## Download

Wähle auf der [Release-Seite](../../releases) das passende Paket und lade
die zugehörige SHA-256-Prüfsummendatei herunter.

| Plattform | Paket und Installation |
| --- | --- |
| macOS ab 13 | Öffne das notarisierte Universal-DMG und ziehe die App in den Programme-Ordner. Falls Pandoc fehlt, bietet die App Hilfe zur Installation an. |
| Windows 11 | Wähle das Setup für x64 oder ARM64 oder entpacke das portable ZIP vollständig. Beide Pakete enthalten Pandoc. [Windows-Installation](windows/README.md) |
| Linux x86-64 | Installiere das DEB- oder Arch-Paket. Alternativ entpackst du das portable Archiv und startest `usr/bin/poormans-text-app`. [Linux-Installation und Abhängigkeiten](docs/LINUX-BUILD.md) |

[Prüfsummen kontrollieren](docs/USER-GUIDE.de.md#download-und-installation) · [Datenschutz und Update-Einstellungen](PRIVACY.md)

## In drei Schritten zu Markdown

1. Öffne die App und wähle **Markdown-Ordner** oder **Textbundle**. Stelle bei
   Bedarf einen anderen Zielordner ein.
2. Lege Dateien oder einen Ordner in der App ab oder nutze die Dateiauswahl.
   Wenn die App **Umwandeln** anzeigt, starte dort. Die Inhaltsauswahl
   beschränkt das Ergebnis auf einzelne Seiten, Blätter, Folien oder Kapitel.
3. Sieh dir das Ergebnis in der Vorschau an oder öffne es im Markdown-Editor.
   Für `Bericht.docx` entsteht üblicherweise `Bericht-markdown/Bericht.md`
   neben dem Original. Lass zugehörige Bilder und Anhänge bei der Markdown-Datei.

## Beispiele

```sh
poormans-text Bericht.docx
poormans-text --textbundle Praesentation.pptx
poormans-text --output ./Konvertiert --jobs 2 ./Quelldateien
```

`poormans-text --formats` zeigt die auf deinem Rechner verfügbaren Importe.
Die [CLI-Anleitung (Englisch)](docs/CLI.md) erklärt Inhaltsauswahl, Profile,
Automatisierung und das Wiederholen fehlgeschlagener Stapelaufträge.

## Anleitungen

- [Gebrauchsanleitung](docs/USER-GUIDE.de.md) mit Formaten, Texterkennung,
  Ausgabevarianten und Hilfe bei Problemen.
- [Zwischenablage](docs/CLIPBOARD-IMPORT.md) für Klartext, formatierten Text und Bilder.
- [Belege auslesen mit Bild](docs/USER-GUIDE.de.md#belegdaten-auslesen) und
  [technische Details zur Belegextraktion](docs/RECEIPT-EXTRACTION.md).
- [Architektur](docs/ARCHITECTURE.md) und Build-Anleitungen für
  [macOS](docs/BUILD-AND-TEST.md), [Windows](docs/WINDOWS-BUILD.md) und
  [Linux](docs/LINUX-BUILD.md).

Quellversion **0.41.38**. [Versionshinweise](docs/releases/0.41.38.md) · [Änderungsprotokoll](CHANGELOG.md)

Für Poor Man’s Text gilt die **WTFPL**, Version 2. [LICENSE](LICENSE) · [Drittanbieterhinweise](THIRD-PARTY-NOTICES.md)
