<p align="center">
  <img src="Assets/AppIcon.png" width="128" alt="App-Symbol von Poor Man's Text">
</p>

# Poor Man’s Text

**🌐 Sprache / Language:** [English](README.md) · [Deutsch](README.de.md)

Wandle Dokumente in Markdown um und lies Felder aus PDF-Rechnungen und
Lieferscheinen als JSON aus. Poor Man’s Text enthält eine Desktop-App und das
Kommandozeilenprogramm `poormans-text` für macOS, Windows und Linux.

## Download und Installation

Im [Release für macOS und Windows](../../releases/latest) findest du ein
notarisiertes Universal-DMG für macOS ab Version 13 und Pakete für Windows 11
(x64 und ARM64). Das [Linux-Release](../../releases/tag/linux-v0.41.33) enthält
Pakete für x86-64. Lade die gewünschte Datei und die zugehörige `.sha256`-Datei
herunter. Passe die Versionsnummer in den Beispielen an deinen Download an.

**macOS.** Prüfe den Download mit
`shasum -a 256 -c Poor-Mans-Text-0.41.32.dmg.sha256`. Öffne das DMG und ziehe die
App in den Programme-Ordner. Die App kann das mitgelieferte Kommandozeilenprogramm
in einem Verzeichnis auf `PATH` verlinken. Pandoc gibt es als
[offizielles Installationspaket](https://pandoc.org/installing.html) und über
Homebrew. Falls Pandoc fehlt, bietet die App beim Start Hilfe zur Installation an.

**Windows 11.** Wähle das Setup für x64 (Intel oder AMD) oder ARM64 und
prüfe den SHA-256-Wert mit `Get-FileHash`. Das Setup installiert die App und
die CLI für dein Konto. Windows kann einen unbekannten Herausgeber anzeigen,
da die EXE keine Authenticode-Signatur trägt. Für die portable Nutzung
entpacke das ZIP vollständig in einen neuen Ordner. Pandoc ist enthalten.
[Installation und erste Schritte](windows/README.md) · [Build und Tests](docs/WINDOWS-BUILD.md)

Die Windows-App folgt der Anzeigesprache. Bei Deutsch startet sie auf Deutsch,
sonst auf Englisch. Mit **F10 → Datei → Einstellungen** kannst du die Sprache
wechseln. Unter **Datei** kannst du auch die tägliche Suche nach Updates auf
GitHub abschalten oder selbst starten. Nach deiner Bestätigung lädt die App
das Setup, prüft es anhand der signierten Updateinformationen und startet nach
der Installation neu. Portable Kopien aktualisierst du von Hand.

**Linux.** Prüfe den Download mit `sha256sum -c`. Installiere das DEB mit
`sudo apt install ./poormans-text_0.41.33-1_amd64.deb` oder das Arch-Paket mit
`sudo pacman -U ./poormans-text-0.41.33-1-x86_64.pkg.tar.zst`. Im entpackten
portablen Archiv startet `usr/bin/poormans-text-app` die GTK-App und
`usr/bin/poormans-text` die CLI. [Linux-Abhängigkeiten und Installation](docs/LINUX-BUILD.md)

`poormans-text --formats` zeigt die auf deinem System verfügbaren Importe.
Pandoc liest Formate wie DOCX, ODT, RTF, HTML und EPUB. Tabellen und
Präsentationen liest der gemeinsame Kern direkt. PDF, Bilder und alte
Word-Dateien verwenden die im Formatkatalog aufgeführten Plattformwerkzeuge.

Die CLI-Hilfe folgt ebenfalls der Systemsprache. Mit der Umgebungsvariable
`PMT_LANGUAGE=de` oder `PMT_LANGUAGE=en` kannst du sie gezielt umschalten.
Technische Diagnosen, Werkzeugmeldungen und Protokollwerte können englisch bleiben.

Die Konvertierung läuft lokal. Die macOS-App prüft über Sparkle einen signierten
Update-Feed. Download und Installation bestätigst du in der App. [Datenschutz und Update-Einstellungen](PRIVACY.md)

## Dokument umwandeln

Ziehe eine Datei oder einen Ordner in die App oder klicke auf **Dokument auswählen**.
Zielordner und Konvertierungsoptionen kannst du vor dem Start einstellen.
Das Ergebnis lässt sich im Standardeditor für Markdown oder direkt in Fastra
öffnen, falls Fastra installiert ist. Auf macOS kannst du auch über den
Finder-Dienst und die Kurzbefehle-Aktionen konvertieren.

Im Terminal:

```sh
poormans-text Bericht.docx
poormans-text --output ./Konvertiert --jobs 2 ./Quelldateien
poormans-text --textbundle Praesentation.pptx
poormans-text --stdout Tabelle.csv
```

Für eine einzelne Eingabe entsteht üblicherweise ein Ordner wie
`Bericht-markdown/Bericht.md` neben der Quelle. Bilder und Anhänge werden neben
dem Markdown abgelegt. Ordner werden nach unterstützten Dateien durchsucht.
Der Stapellauf bildet die Unterordner im Ziel ab. Erst nach der vollständigen Konvertierung schreibt das Programm das Ergebnis
an den endgültigen Zielort. Originaldateien und vorhandene
Ergebnisordner bleiben erhalten.

Um nur bestimmte Dateien zu wiederholen, gib die ursprünglichen Eingaben in
derselben Reihenfolge an und ergänze `--retry-inputs wiederholung.json`.
Die Datei enthält ein nicht leeres JSON-Array mit absoluten Pfaden aus dem
Stapel. Die CLI prüft vor der Ausgabe, ob alle genannten Dateien noch zum
Stapel gehören. Du kannst die Pfade aus `results[].input` übernehmen. Verweist
ein solcher Pfad auf mehrere Eingaben, bricht die CLI vor der Ausgabe ab.
Der erste Fund jeder Datei bestimmt den relativen Zielordner. Auch übersprungene
Quelldokumente bleiben vor Schreibzugriffen geschützt.

Textbundle fasst Markdown und Assets in einem Paket zusammen. `--frontmatter`
übernimmt verfügbare Dokumentmetadaten. `--stdout` gibt das Markdown eines
einzelnen Dokuments aus. Wähle einen Ordner oder Textbundle für Ergebnisse mit
Bild- und Anhangsdateien oder mehreren Dokumenten.

## Unterstützte Eingaben

| Eingabe | Formate |
| --- | --- |
| Textverarbeitung | RTF, RTFD, DOCX, DOCM, DOTX, DOTM, ODT, altes DOC, ODM |
| Tabellen | ODS, XLSX, XLSM, XLTX, XLTM, XLS, CSV, TSV |
| Folien und Notebooks | PPTX, PPTM, POTX, ODP, IPYNB |
| PDF und Bilder | PDF, PNG, JPEG, HEIC, TIFF, GIF, BMP, WebP |
| Web und Textformate | HTML, Safari-Webarchive, EPUB, LaTeX, DocBook, Org, MediaWiki, Textile, reStructuredText, FictionBook |
| Mail und Notizen | EML, EMLX, Outlook MSG, MBOX und Apple-Mail-Exporte, Evernote ENEX |

Markdown erhält Text und Strukturen wie Überschriften, Listen, einfache
Hervorhebung, Links und Bilder. Seitenlayout, Schriften und manche Funktionen
des Quellformats lassen sich nur näherungsweise abbilden. Diagnosen machen
bekannte Verluste, Ersatzwege und nicht unterstützte Inhalte sichtbar. Der
Notebook-Import behandelt Inhalte als Daten. Die Konvertierung verwendet
lokale Ressourcen. Links in der Vorschau sind inaktiv.

- [DOCX-Kommentare und Änderungsverfolgung](docs/DOCX-REVIEWS.md)
- [PDF-Text, Seitenauswahl und OCR](docs/PDF-IMPORT.md) · [Strukturierte OCR](docs/STRUCTURED-OCR.md)
- [Bildimport](docs/IMAGE-IMPORT.md) · [Import aus der Zwischenablage](docs/CLIPBOARD-IMPORT.md)
- [Tabellen](docs/SPREADSHEET-IMPORT.md) · [Präsentationen](docs/PRESENTATION-IMPORT.md) · [Notebooks](docs/NOTEBOOK-IMPORT.md)
- [Dokumentensammlungen](docs/COLLECTIONS.md) · [MBOX](docs/MBOX.md) · [ENEX](docs/ENEX.md)

## Inhalte auswählen und Einstellungen speichern

Mit **Inhalte auswählen** kannst du vor der Konvertierung PDF-Seiten,
Tabellenblätter, Folien oder EPUB-Kapitel ansehen. Die CLI unterstützt
`--pdf-pages 2-4`, `--sheet-name Budget`, `--slides 1,3-5` und
`--epub-chapters 2,4`. Die Detailseiten erklären
[Blätter und Zellbereiche](docs/SPREADSHEET-SELECTION.md),
[Präsentationsfolien](docs/PRESENTATION-SELECTION.md) und [EPUB-Kapitel](docs/EPUB-SELECTION.md).

Wiederkehrende Einstellungen lassen sich als benanntes Profil in der App oder
mit `poormans-text --save-profile NAME` speichern. `--profile NAME` wendet das
Profil an. Einzelne CLI-Optionen haben Vorrang. Die Kurzbefehle-Aktion
**Dokument mit Profil umwandeln** bietet **Profilwert**, **Ein** und **Aus**.
[Profile, portables JSON und quellgebundene Auswahl](docs/PROFILES.md)

## Vorschau, Vergleich und Automatisierung

Die App zeigt gerendertes Markdown, den Markdown-Quelltext und unterstützte
lokale Assets an. **Vergleichen** prüft Quelle und Ergebnis anhand ihrer
Fingerabdrücke, bevor es aufgezeichnete Positionen verwendet. PDF-Seiten und
Bildframes lassen sich separat betrachten.
[Markdown-Vorschau](docs/MARKDOWN-PREVIEW.md) · [Quellenvergleich](docs/SOURCE-COMPARISON.md)

`--json` gibt das Ergebnis maschinenlesbar aus. `--source-map` erfasst verfügbare
Quellpositionen, `--report` speichert den Diagnosebericht im Ausgabeordner.
`--formats --json` liefert den Formatkatalog. `--help` zeigt die verfügbaren
CLI-Optionen. [Berichte](docs/CONVERSION-REPORT.md) · [Diagnosen](docs/DIAGNOSTICS.md) · [CLI-Vertrag für Fastra und andere Aufrufer](docs/FASTRA-CONTRACT.md)

## Belegdaten auslesen

Erstelle mit **Belegdaten auslesen** eine JSON-Maske für PDFs mit gleichartigem
Layout. Wähle zum Beispiel Rechnungsnummer und Lieferdatum und prüfe die
gefundenen Wörter anhand ihrer Position auf der Seite. **Maske anwenden**
überträgt eine vorhandene Maske auf mehrere PDFs.

```sh
mkdir -p Ergebnisse
poormans-text extract --mask rechnungsmaske.json --output-dir Ergebnisse Rechnung-4711.pdf Rechnung-4712.pdf
```

Editor und CLI verwenden unter macOS, Windows und Linux dasselbe JSON-Format
für Masken. Die Extraktion liest die Textebene des PDFs und markiert fehlende
oder mehrdeutige Felder. Ein reiner Scan braucht zuerst eine Textebene. [Belegmasken, manuelle Korrekturen und Stapel-JSON](docs/RECEIPT-EXTRACTION.md)

## Bauen und testen

Unter macOS brauchst du Swift ab Version 6.2. Der GTK-Build unter Linux
benötigt zusätzlich Rust und die GTK-Entwicklungspakete. Für Windows brauchst
du das Swift-SDK für Windows, .NET und die Visual Studio C++ Build Tools.

```sh
swift test
./build.sh
```

[macOS-Build und Tests](docs/BUILD-AND-TEST.md) · [Linux-Build und Paketierung](docs/LINUX-BUILD.md) · [Windows-Build und Tests](docs/WINDOWS-BUILD.md) · [Architektur](docs/ARCHITECTURE.md)

Quellversion **0.41.34**. [Versionshinweise](docs/releases/0.41.33.md) · [Änderungsprotokoll](CHANGELOG.md)

## Lizenz

Für Poor Man’s Text gilt die **WTFPL**, Version 2. Der vollständige Text steht in
[LICENSE](LICENSE). Für mitgelieferte Komponenten gelten die jeweiligen
[Drittanbieterhinweise](THIRD-PARTY-NOTICES.md).
