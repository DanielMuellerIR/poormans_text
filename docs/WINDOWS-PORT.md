# Windows 11 im Vergleich zu macOS

Die Referenz ist der macOS-Stand `a5ec5d1` mit Produktversion 0.41.28.
Die Hilfe und der Formatkatalog stammen von der installierten 0.41.28.
Die Abnahme verwendet [diese Befehle](WINDOWS-BUILD.md). „Offen“ bedeutet,
dass für diese Kombination kein erfolgreicher Lauf belegt ist. Ein erfolgreicher
Import eines Beispiels belegt weder sämtliche Dateivarianten noch optische Parität.

## Arbeitsabläufe in 0.41.36

Am 2026-12-29 liefen die neuen Funktionen unter Windows 11 auf ARM64.
Die ARM64-Fassung lief nativ, die x64-Fassung in der Windows-Emulation.
Geprüft wurden lokale WPF-Builds mit einer im Debug-Modus gebauten Swift-CLI.
Die folgenden Ergebnisse ergänzen den älteren Vergleich weiter unten.

- Unter Windows 11 ARM64 bestanden mit Swift 6.4.4 alle 69 Tests aus
  `PoorMansTextPortableTests` und alle 28 Tests aus `PoorMansTextWindowsTests`.
  Der Lauf umfasste auch die Dateisystem- und Prozessprüfungen, die
  Belegextraktion und die blockweise CLI-Ausgabe. Kein Test wurde übersprungen.
- Auf beiden Architekturen fand die Suche in der deutschen und englischen
  WPF-Vorschau auch den Treffer im letzten Abschnitt einer großen Datei.
- Auf ARM64 prüfte UI Automation bei 200 % Skalierung das kompakte Hauptfenster,
  die Ergebnisfilter, Optionen, den Belegbereich, die Stapelprüfung, die
  Warteschlange und das Wiederherstellen einer einzelnen Profiloption in beiden
  Sprachen. Bei einer Pause im laufenden Stapel wurde anhand der fertigen
  Dateien geprüft, dass das nächste Dokument erst nach dem Fortsetzen startet.
- Auf x64 funktionierten Überspringen und Umbenennen belegter Ziele in beiden
  Sprachen. Die CLI bewahrte bei `--literal-text --stdout` Unicode-Text mit
  Markdown-Zeichen über mehrere Ausgabeblöcke. Die Bytes aus der Zwischenablage
  wurden getrennt geprüft. Das Schließen der Standardeingabe brach auch einen
  pausierten Stapel ab.
- Der x64-Test des Belegprotokolls bestätigte den Vorlagenvorschlag mit einer
  Regel für den Wert rechts neben der Beschriftung. Weitere Prüfungen galten
  den Feldtreffern, zwei Rechnungspositionen, der Summenprüfung, dem gemeinsamen
  CSV-Export und dem Schutz einer vorhandenen CSV-Datei.

Diese Läufe decken weder native x64-Hardware noch die Installation oder die
Übergabe an ein separat installiertes Fastra ab.

## Update-Prüfungen für 0.41.30

Eine installierte x64-Testfassung von 0.41.28 mit dem neuen Update-Menü
erkennt die deutsche Anzeigesprache. Die englische Einstellung, die
Menüeinträge beider Sprachen und das Speichern der automatischen Suche
wurden geprüft. Fehlt das Manifest, zeigt die manuelle Suche einen Hinweis
und startet keine Installation. Der plattformunabhängige .NET-Prüfer
bestätigte das auf macOS signierte Testmanifest für beide 0.41.28-Setups.
Bei verändertem Inhalt, falschem Schlüssel, gekürzter oder veränderter Datei
wurde das Update verworfen.

Am 2026-12-26 bot diese Testfassung beim Start unter Windows 11 x64 das
[öffentliche Release 0.41.30](https://github.com/DanielMuellerIR/poormans_text/releases/tag/v0.41.30)
an. „Nein“ war vorausgewählt und ließ 0.41.28 unverändert. Nach „Ja“ lud
die App das x64-Setup von GitHub, prüfte und installierte es und startete
aus dem neuen Programmordner. Die manuelle Suche meldete 0.41.30 als
aktuell. Beide Startmenüziele waren vorhanden. Die CLI zeigte deutsche
Hilfe und bei französischer Sprachvorgabe englische Hilfe. Der CSV-Test
bestätigte beide Datenzeilen und die unveränderte Quelldatei.

Für beide Architekturen wurden die Signatur und die Setup-Dateien aus
dem Release-Entwurf sowie die entpackten ZIPs mit bereinigtem Suchpfad
geprüft. Der vollständige Update-Lauf mit Neustart steht auf ARM64 noch aus.

## Import

Die macOS-CLI hat alle 29 Beispiele in `verify_formats.py` verarbeitet.
Der Test prüft gemeldetes Format, erwartete Textstellen, lokale Ressourcen
und unveränderte Eingaben. Die Windows-Spalten unterscheiden native ARM64-
und emulierte x64-Prozesse. Für den zusätzlichen [nativen x64-Lauf](#native-x64-prüfung)
wurden die Resultate aller 29 Familien mit beiden Windows-Spalten verglichen.
Der Vergleich verwendet denselben Korpus mit SHA-256
`57881139ce826414854b5b35262602946e1f1b6d0278dcb76bcf1989ff1a8457`.
Die Spalte ARM64 bezieht sich auf App, CLI und Medienhelfer. Das mitgelieferte
Pandoc 3.15 läuft auch dort als x64-Prozess unter Emulation. Für DOC war
LibreOffice 26.8.4.1 ARM64 lokal installiert. Auch der emulierte x64-Prozess
verwendet die native ARM64-Installation. Die Bildprüfung erkannte die
installierten HEIF- und WebP-Erweiterungen.

| Referenz und Endungen | Windows | Prüfung | ARM64 | x64 emuliert | Abweichung |
|---|---|---|---|---|---|
| rtf (rtf) | Swift und Pandoc | `encoding.rtf`, Inhalt | bestanden | bestanden | Pandoc x64 |
| rtfd (rtfd) | RTFD-Paket und Pandoc | `sample.rtfd`, Inhalt und Ressourcen | bestanden | bestanden | Paketverzeichnis statt textutil |
| docx (docx, docm, dotx, dotm) | Swift und Pandoc | `pandoc.docx`, Inhalt und Ressourcen | bestanden | bestanden | Pandoc x64 |
| odt (odt) | Swift und Pandoc | `pandoc.odt`, Inhalt und Ressourcen | bestanden | bestanden | Pandoc x64 |
| doc (doc) | LibreOfficeKit, UNO und Pandoc | `libreoffice.doc`, Inhalt | bestanden | bestanden | lokales LibreOffice erforderlich |
| ods (ods) | Swift | `multisheet.ods`, Inhalt | bestanden | bestanden | keine im Beispiel |
| xlsx (xlsx, xlsm, xltx, xltm) | Swift | `table.xlsx`, Inhalt | bestanden | bestanden | keine im Beispiel |
| xls (xls) | Swift | `not-word.xls`, Inhalt | bestanden | bestanden | keine im Beispiel |
| odm (odm) | Swift und Pandoc | `sample.odm`, Inhalt und Ressourcen | bestanden | bestanden | Pandoc x64 |
| image (png, jpg, jpeg, heic, tif, tiff, gif, bmp, webp) | WIC, Tesseract | `fixture.png`, Bildressource | bestanden | bestanden | HEIC und WebP codecabhängig |
| pdf (pdf) | PDFium, Tesseract, qpdf | `sample.pdf`, Inhalt | bestanden | bestanden | abweichende Text- und Bildzerlegung |
| pptx (pptx, pptm, potx) | Swift | `sample.pptx`, Inhalt | bestanden | bestanden | keine im Beispiel |
| odp (odp) | Swift | `sample.odp`, Inhalt | bestanden | bestanden | keine im Beispiel |
| ipynb (ipynb) | Swift | `notebook.ipynb`, Inhalt | bestanden | bestanden | keine im Beispiel |
| csv (csv, tsv) | Swift | `table.csv`, Inhalt | bestanden | bestanden | keine im Beispiel |
| html (html, htm, xhtml) | Swift und Pandoc | `source.html`, Inhalt und Ressourcen | bestanden | bestanden | Pandoc x64 |
| webarchive (webarchive) | Swift und Pandoc | `sample.webarchive`, Inhalt und Ressourcen | bestanden | bestanden | Pandoc x64 |
| epub (epub) | Swift und Pandoc | `sample.epub`, Inhalt und Ressourcen | bestanden | bestanden | Pandoc x64 |
| latex (tex, latex) | Swift und Pandoc | `sample.tex`, Inhalt | bestanden | bestanden | Pandoc x64 |
| docbook (dbk, docbook) | Swift und Pandoc | `sample.dbk`, Inhalt | bestanden | bestanden | Pandoc x64 |
| org (org) | Swift und Pandoc | `sample.org`, Inhalt | bestanden | bestanden | Pandoc x64 |
| mediawiki (wiki, mediawiki) | Swift und Pandoc | `sample.wiki`, Inhalt | bestanden | bestanden | Pandoc x64 |
| textile (textile) | Swift und Pandoc | `sample.textile`, Inhalt | bestanden | bestanden | Pandoc x64 |
| rst (rst) | Swift und Pandoc | `sample.rst`, Inhalt | bestanden | bestanden | Pandoc x64 |
| fb2 (fb2) | Swift und Pandoc | `sample.fb2`, Inhalt | bestanden | bestanden | Pandoc x64 |
| eml (eml, emlx) | Swift und Pandoc | `sample.eml`, Inhalt und Ressourcen | bestanden | bestanden | Pandoc x64 |
| mbox (mbox) | Swift und Pandoc | `sample.mbox`, Dokumente und Reihenfolge | bestanden | bestanden | Pandoc x64 |
| enex (enex) | Swift und Pandoc | `sample.enex`, Dokumente und Reihenfolge | bestanden | bestanden | Pandoc x64 |
| msg (msg) | Swift und Pandoc | `sample.msg`, Inhalt | bestanden | bestanden | Pandoc x64 |

## CLI, Integration und Sicherheit

Die Spalte Prüfung nennt jeweils den Test für den beschriebenen Umfang.
`verify_contract.py` vergleicht außerdem alle 53 Optionen aus der Hilfe
mit [reference.json](../scripts/windows_checks/reference.json). Die Nennung
in der Hilfe belegt keine Ausführung der Option.

„Beide“ bezeichnet die native ARM64-CLI und die emulierte x64-CLI
auf Windows 11 ARM64. Die Prüfungen der Prozess- und Dateisystemgrenzen liefen zusätzlich
als Swift-Tests. Vor der Änderung an PDF-Verweisen bestanden je Architektur
20 Windows-spezifische und 56 portable Tests. Die Ausgabe des zusätzlichen Swift-Testing-Runners mit null
Tests ist in diesen XCTest-Zahlen nicht enthalten. Der Integrationsvertrag
wurde an der CLI geprüft. Für die Gegenrichtung „In Fastra öffnen“ stimmen
der Registrierungspfad `HKCU\Software\Microsoft\Windows\CurrentVersion\App Paths\Fastra.exe`
und der erwartete Dateiname mit dem Windows-Setup von Fastra überein.
Poor Man’s Text übergibt den vollständigen Markdown-Pfad als einzelnes
Argument. Der gemeinsame Lauf mit einer installierten Windows-Version
von Fastra steht aus.

| Referenz | Windows | Prüfung | Ergebnis auf Windows | Abweichung oder Prüfgrenze |
|---|---|---|---|---|
| Hilfe, Version, Formate | Swift-CLI, --help, --version, --formats, --format | verify_contract und verify_receipts | beide bestanden | tatsächliche Werkzeugverfügbarkeit je Installation |
| Fastra und Fortschritt | --json, --progress, --stdout | verify_contract, Exitcodes 64/65/66/69/73 | beide bestanden | Integration im aufrufenden Produkt getrennt prüfen |
| Ausgabe und Stapel | --output, --output-dir, --jobs, --markdown-folder, --textbundle | verify_contract, zwei parallele Aufträge und TSV | beide bestanden | große Stapel separat prüfen |
| Bericht, YAML, Quellbezüge | --report, --no-report, --frontmatter, --no-frontmatter, --source-map, --no-source-map | verify_contract und verify_options, Bericht und XLSX-Metadaten | beide bestanden | Negativschalter mit geladenem Profil geprüft |
| Profile | --list-profiles, --profiles-directory, --profile, --profile-local, --profile-source, --save-profile, --import-profile, --export-profile, --clear-profile-selection | verify_cli und verify_options, gebundene Auswahl, Duplikat und veraltete Änderungen einschließlich Export | beide bestanden | Verzeichnis und Dateischutz plattformspezifisch |
| Tabellen | --list-sheets, --sheets, --sheet-name, --cell-range, --spreadsheet-format | verify_cli und verify_options, ODS-Blatt und Zellbereich | beide bestanden | Beispielbereich A1:B2 |
| Folien und Bücher | --list-slides, --slides, --notes, --list-chapters, --epub-chapters | verify_options, ODP und PPTX mit Notizen an und aus, EPUB-Kapitel | beide bestanden | kein vollständiger Buchkorpus |
| Word-Änderungen | --docx-changes | verify_cli und verify_options, Bild, Deflate, annehmen, ablehnen und markieren | beide bestanden | gezielt erzeugte Änderungen |
| PDF | --pdf-pages, --pdf-layout, --pdf-remove-headers-footers, --no-pdf-remove-headers-footers, --pdf-dehyphenate, --no-pdf-dehyphenate | PDFiumGeometryTests, PDFiumAnnotationTests, verify_options und test-media | beide bestanden | PDF-Grenzen siehe unten |
| OCR | --image-ocr, --pdf-ocr, --ocr-method, --ocr-language | TesseractStructuredOCRTests und verify_ocr, JPEG und Scan-PDF | beide bestanden | Tesseract statt Vision, verfügbare lokale Sprachen |
| Belegmaske, extract | --mask, --preview-page, --preview-frame und Editorprotokoll | verify_receipts, vier Drehungen, CropBox, UserUnit, JSON, Kollision | beide bestanden | Seitengeometrie über PDFium |
| Hilfsprozesse | --pandoc, --timeout, AppContainer und Job Object | verify_contract mit Exitcode 124 und unveröffentlichtem Ziel, ProcessRunnerTests für Netzwerk, Schreibgrenzen, Abbruch und Kindprozesse | beide bestanden | jeder Helfer braucht die eigene Laufzeit |
| Quellschutz und Veröffentlichung | Windows-Handles und Umbenennen ohne Ersetzen | WindowsFileSystemTests, verify_cli, Junction, Unicode, lange Pfade, konkurrierende Ziele | beide bestanden | lokale Datenträger, keine Umleitungen |
| Offlinebetrieb | gebündelte Laufzeiten, Diagnose fehlender Werkzeuge | verify_contract --clean-path, getrennte Kopie ohne Werkzeuge, gesperrter Netzausgang von CLI und App, Desktop-Test mit getrenntem Netzwerkadapter | beide bestanden | keine netzlose Neuinstallation |

### Laufzeit und Last

Im ersten gleichzeitigen Lauf mehrerer Tests überschritten die x64-Texterkennung
und die ARM64-Belegprüfung ihre Zeitgrenzen. Beide bestanden einzeln. Der
vollständige erneute Durchlauf mit den ausgelieferten CLI-Binärdateien bestand
auf beiden Architekturen. Bei großen Stapeln auf einem ausgelasteten Rechner
bleibt ein Zeitrisiko. Bei der Prüfung von zwölf RTF-Importen in Folge blieb
höchstens eine durch die Emulation gesperrte Kopie von Pandoc zurück.

### PDF-Verweise und Textbezüge

Im Stand `8ca5ecc` erschienen alle vier sicheren Ziele des Testdokuments
als getrennte Verweise am Seitenende. Jetzt prüft der PDFium-Helfer die
Positionen der Zeichen vor Drehung und Beschnitt. Für markierte Bereiche
liest er die Vierecke aus der PDF-Datei. Der gemeinsame Swift-Code sucht
die markierten Zeilen im digitalen Quelltext und im fertigen Markdown.
Ein Link wird nur dann im Satz eingesetzt, wenn alle Zeilen eindeutig
zuzuordnen sind und sich die Ersetzungen nicht überlappen. OCR-Ergänzungen,
Seitenüberschriften und Bildbeschriftungen dienen unter Windows nicht als
Ersatz für fehlende Textstellen.

`verify_pdf_links.py` prüft auf macOS, ARM64 und emuliertem x64 zwei PDFs
in beiden Layouts. In allen vier Varianten je Plattform war „Unique“ im
Satz verlinkt. Das wiederholte Wort „Repeat“ und die beiden Verweise auf
„Alpha Beta“ und „Beta Gamma“ behielten ihre Ziele im Anhang. Der Verweis
mit JavaScript blieb passiv. Die fünf Quellbezüge pro Lauf verwiesen
im CLI-Ergebnis und im Bericht auf die erwarteten UTF-8-Bereiche.
Die Quellen blieben unverändert.

### Grenzen des Dokumentvergleichs

Am 2026-12-26 wurden die vollständigen Ausgaben der macOS-Referenz und
der Windows-Pakete aus `6c537c6` verglichen. 32 der 33 Markdown-Dateien
und alle neun Bilddateien der Referenz stimmten bytegenau überein. Alle
73 Quellzuordnungen und die Zahl der ausgelassenen Zuordnungen stimmten
ebenfalls überein. Einschließlich der Diagnosecodes waren 26 der 29
Formatfamilien identisch. Bei drei Familien gab es Unterschiede.

* **DOC** – LibreOffice und Pandoc erhalten ein zusätzliches PNG. Die
  macOS-Ausgabe über `textutil` enthält anstelle des anklickbaren Weblinks
  einen Feldbefehl. Überschrift, Liste, Tabellenkopf, Fußnotenverweise,
  Seitenzahl und Umbrüche unterscheiden sich. Der Fußnotentext ist in
  beiden Ausgaben vorhanden.
* **PDF** – Der zusätzliche Hinweis `pdf.windowsLayoutApproximation` weist auf
  mögliche Abweichungen beim Seitenlayout hin.
* **RTFD** – Die zusätzliche Diagnose `rtfd.layoutNotPreserved` warnt vor
  Layoutverlust. Das Markdown enthält wie auf dem Mac den Bildnamen
  `local.png` als Alternativtext.

Für andere Vorlagen gelten weitere Grenzen.

* Beim zusätzlichen RTFD-Beispiel mit dem wörtlichen Dateinamen
  `A&amp;B.png` behielt Windows x64 den Namen im Alternativtext und das
  Bild bytegenau bei. Auf dem Mac scheiterte der Import, weil er nach
  `A&B.png` suchte. Die beiden Namen bezeichnen unterschiedliche Dateien.
* Der PDF-Import verwendet PDFium. Der Test umfasst Seitengeometrie, digitale
  Tabellen, Seitenanker, eine Notiz, statische Formularwerte sowie aktive
  und verworfene Linkziele. Bei schrägen Markierungsvierecken, angeschnittenen
  Wörtern, unklarer Geometrie oder ausgeschöpftem Suchbudget bleiben sichere
  Linkziele getrennt am Seitenende. In einem separaten Beispiel verlinkte
  macOS „ext“ innerhalb des Wortes „text“. Windows behielt das Wort als
  Ganzes und ergänzte dieselbe URL am Seitenende. Die Textauswahl und die Darstellung
  der Metadaten können von PDFKit abweichen. Vererbte Formularwerte können
  fehlen. Die Ausgabe behält bei erkannten Grafiken ein Seitenbild.
  Sie extrahiert weder jedes Grafikobjekt einzeln noch eingebettete Dateien.
* Tesseract arbeitet mit lokalen Sprachmodellen. Die Strukturzuordnung wertet
  Wortpositionen aus. Ungesicherte Struktur führt zu einem Hinweis und einfachem
  Text. Die Scanbeispiele belegen keine allgemeine Gleichwertigkeit mit Vision.
* Das Beispiel je Formatfamilie prüft Textmarken in der richtigen Reihenfolge,
  bei mehrteiligen Ergebnissen auch die Dokumentzuordnung. Bei Ressourcen
  erwartet der Test ein bytegleiches PNG und einen passenden relativen Verweis.
  Eine bestandene Familie deckt nicht jede Endung und jeden Untertyp ab.

## Fenster und Bedienung

Die Referenzbilder stammen aus SwiftUI mit einheitlichen Eingaben in Deutsch
und Englisch, jeweils hell und dunkel. Bei den Größen zählt die Clientfläche
ohne den Fensterrahmen. Die zugehörigen Prüfungen stehen in `Test-Desktop.ps1`
und `compare_views.py`. Eine Aufnahme bei einer DPI-Stufe sagt nichts über
andere DPI-Stufen aus.

| Referenz | Windows | Prüfung | Ergebnis auf Windows | Abweichung oder Prüfgrenze |
|---|---|---|---|---|
| Start, Öffnen und Ablegen | WPF-Hauptfenster | UI Automation, Fokus, Startbild und Dateidialog | beide bestanden | native Titelleiste und Dateidialoge, Ablegen nicht automatisiert |
| Optionen, Sprache und Aussehen | WPF und lokale Einstellungen | Bericht umschalten, Listen öffnen, Tabellenformat ändern und mit Pos1 zurücksetzen, Optionen per Leertaste schließen, F10, Sprache, Farbschema und Fokus prüfen | beide bestanden | Windows-Systemschrift und eigenes Einstellungsfenster |
| In Fastra öffnen | Windows-App-Registrierung | Auswahl ohne registrierte App, Hinweis auf Deutsch und Englisch | beide bestanden | Übergabe an ein installiertes Fastra offen |
| Einzelauftrag und Ergebnis | lokale CLI, Ergebnisfenster | CSV, zwei Tabellenzeilen und unveränderte Eingabe | beide bestanden | Explorer statt Finder |
| Stapel, Fehler, Abbruch, Wiederholen | WPF-Aufträge | zwei CSV-Dateien beim Neustart mit geladenem Profil, PDF abbrechen, keine Teilausgabe, erneuter Start mit Inhaltsprüfung | beide bestanden | kein großer GUI-Stapel |
| Profile | WPF-Profilverwaltung | erstellen, aktive Auswahl prüfen, ändern, gespeichertes JSON lesen, duplizieren, neu laden, Neustart mit und ohne gespeichertes Profil, exportieren und importieren | beide bestanden | Windows-Speicherort |
| Inhaltsauswahl | WPF-Dialog und die vier CLI-Übersichten | Seiten 1 und 3, sichtbares XLSX-Blatt und Zellbereich, Folie mit und ohne Notiz, EPUB mit Bild und Kapitel außerhalb der angezeigten Liste | beide bestanden | mehrteilige Dokumente bei 200 Prozent, weitere Skalierungen offen |
| Auswahl als Profil speichern | Kontextmenü im Feld für Seitenzahlen, Namensdialog und Swift-CLI | leeren Namen ablehnen, „Büro 1“ speichern, Seitenbereich und Dateibindung aus JSON lesen | beide bestanden | einseitige PDF, keine Bildreferenz für den Namensdialog |
| Zwischenablage | Windows-Datenformate und RTFD-Aufbereitung | ClipboardTests, AppKit-RTFD, RTF, HTML, PNG, Fehlerfälle | Datenobjekt und Win32-Rundlauf in eigener Sitzung bestanden | RTFD mit AppKit-Daten, Text und Dateiliste abgewiesen |
| Vorschau, Quelltext und Suche | Swift-HTML und WebView2 | Suchtreffer, kein Treffer, Nur-Lesen, Fokus | beide bestanden | WebView2 statt WebKit |
| Quellenvergleich | Swift-Identität und WPF | ändern, neu prüfen, wiederherstellen und prüfen | beide bestanden | native Dateiwächter |
| Belegeditor und Stapel | WPF-Editor und Maskenstapel | Raster, Tastatur, Mausrahmen, Maskendatei, JSON-Export, zwei PDF-Dateien im Stapelfenster und verify_receipts | beide bestanden | GUI-Stapel mit einer Maske und zwei Eingaben |
| Installation und Explorer | Benutzer-Setup, Öffnen mit, Senden an, CLI-Verknüpfung | Test-Setup, Installation, Upgrade, unterbrochene Aktualisierung, erneute Deinstallation | beide bestanden | 0.41.28 nur per lokalem Setup, ab 0.41.30 [signierter Updateabruf](WINDOWS-BUILD.md#windows-updates-veröffentlichen) |
| Installationsoberfläche | Windows-Setup | Installation und Deinstallation öffnen, vier Optionen umschalten und zurücksetzen, Fokus auf Abbrechen und schließen | beide bestanden | DE/EN mit Systemfarben, Update-Dialog nicht erfasst |
| Portables ZIP | eigenständige App, CLI, Werkzeuge | entpacken und mit reinem System-PATH starten | beide bestanden | x64-Pandoc auf ARM64 emuliert |

## Bildvergleich unter Windows 11

Am 2026-12-25 wurden mit dem Stand `1c6d4a1` je Architektur elf Ansichten auf Deutsch und Englisch,
jeweils hell und dunkel, bei vier Windows-Skalierungen aufgenommen.
Windows meldete 96, 120, 144 und 192 DPI. Die 44 macOS-Referenzen stammen
von `a5ec5d1`. Für die Auswertung vom 2026-12-26 rechnet das Vergleichsprogramm
Aufnahmen mit eingebettetem Farbprofil zuerst nach sRGB um. Bei den übrigen
Bildern setzt es sRGB voraus. Anschließend skaliert es nur die Referenz auf
die gemessene Pixeldichte und schneidet den nativen Windows-Rahmen ab.
Das Profil ist für die Symbolfarben wichtig. Das Blau der Mac-Referenz hat
im Bildschirmprofil den Wert `#3478f6`, in sRGB entspricht das `#007aff`.

Alle 176 Clientflächen je Architektur hatten dieselbe Breite und Höhe wie die Referenz.
Die App rundet die logischen Maße vor der Umrechnung in physische Pixel
auf ganze Einheiten. Das vermeidet eine doppelte Rundung beim Anlegen des
Windows-Fensters. Der Maskenstapel misst bei 125 Prozent nun wie die
Referenz 1012 × 725 Pixel statt 1013 × 725.

Kein Bild war pixelgleich mit macOS. Von 164.933.300 verglichenen
Pixeln je Architektur unterschieden sich auf ARM64 50.411.255, unter
x64-Emulation 50.411.470 in mindestens einem RGB-Kanal. Bei 11.294.399
bzw. 11.299.628 Pixeln lag die Differenz in mindestens einem Kanal über
acht von 255 Stufen. Die Tabellen nennen den Anteil oberhalb dieser Schwelle,
gewichtet nach der verglichenen Fläche. Die Schwelle dient der Auswertung.
Für den strikten Test zählt jede Farbabweichung.

| Skalierung | ARM64 | x64 emuliert | Gleiche Maße je Architektur |
|---|---:|---:|---:|
| 100 % | 7,196 % | 7,201 % | 44 von 44 |
| 125 % | 7,336 % | 7,338 % | 44 von 44 |
| 150 % | 7,117 % | 7,122 % | 44 von 44 |
| 200 % | 6,419 % | 6,421 % | 44 von 44 |
| Insgesamt | 6,848 % | 6,851 % | 176 von 176 |

| Ansicht | Logische Größe | ARM64 | x64 emuliert | Beobachtete Unterschiede |
|---|---:|---:|---:|---|
| Start | 620 × 452 | 9,842 % | 9,842 % | Hintergrundverlauf, Titelgewicht, Profilmenü, Symbolkontur und Umbrüche |
| Optionen | 620 × 452 | 11,548 % | 11,548 % | Schriftbreiten, Auswahlpfeile, Zeilenhöhen und Kontrast der OCR-Eingabe |
| Ergebnis | 620 × 452 | 8,363 % | 8,363 % | Erfolgssymbol, Knopfbreiten und Schrift |
| Fehler | 620 × 452 | 9,716 % | 9,769 % | Symbolkontur, lokaler Dateipfad und Umbruch der Meldung |
| CSV-Stapel | 620 × 452 | 10,359 % | 10,359 % | Markierung, Zeilenabstand und Schrift der Ausgabenamen |
| Vorschau | 800 × 560 | 4,803 % | 4,803 % | Suchfeld, Segmentrahmen und WebView2-Schriftraster |
| Vergleich | 1080 × 760 | 5,529 % | 5,529 % | Abschnittsauswahl, Diagnosen, Suchleiste und Tabellenraster |
| Inhaltsauswahl | 680 × 640 | 4,361 % | 4,362 % | Eingabefokus, Textcursor und Knopfbreiten |
| Belegeditor | 1100 × 720 | 5,807 % | 5,807 % | PDFium-Raster, Felder, Gruppenumrandungen und Scrollleiste |
| Maskenstapel | 810 × 580 | 3,769 % | 3,769 % | Listenrahmen, Auswahlkreise und Knopfbreiten |
| Profile | 600 × 520 | 9,994 % | 9,994 % | Zusätzliche Import- und Exportknöpfe, OCR-Hinweis und Beispielmenü |

Beim früheren Vergleich ohne Profilumrechnung sank der Anteil oberhalb der
Schwelle für die Optionen auf beiden Architekturen von 20,241 auf 11,521
Prozent. Geändert wurden Textgröße, Zeilenabstände, Auswahlfelder und der
Hinweis zur OCR-Sprache.

Zusätzlich wurden pro Sprach- und Farbvariante die Positionen und Größen von
31 Bedienelementen aus UI Automation auf logische Einheiten umgerechnet.
Bei gleicher Skalierung waren die 496 Messungen je Architektur unter ARM64
und x64 identisch. Innerhalb von Windows betrug der größte Unterschied zu
200 Prozent zwei logische Einheiten in der vertikalen Position von
„Open Markdown“ beim englischen Stapelergebnis mit 150 Prozent.

Segoe UI, Windows-Fokusanzeigen und die Rasterung von WebView2 und PDFium
erklären einen Teil der Differenzen. Farben, Symbolkonturen, Abstände und
Umbrüche weichen auch innerhalb der App ab. Für die Windows-Einstellungen
und den Namensdialog eines Auswahlprofils gibt es jeweils 32 zusätzliche
Aufnahmen. Hinzu kommen 32 Aufnahmen des Setups in zwei Sprachen mit den
Systemfarben des Gasts. Die 96 Bilder haben keine macOS-Vergleichsaufnahme
und zählen nicht zur Pixelstatistik. Weitere Dialoge und Zwischenzustände,
etwa das laufende Update, bleiben offen.

### Symbolfarben bei 200 Prozent

Am 2026-12-26 wurden die elf hellen Ansichten mit der Farbkorrektur aus
`a4bfb99` erneut auf Deutsch und Englisch aufgenommen. Alle 22 Clientflächen
je Architektur hatten die Maße der Referenz. Die blauen Dokumentzeichen,
der grüne Haken und das rote Fehlersymbol verwenden jetzt die sRGB-Farben
der Referenz. Die Konturen und die Schriftdarstellung unterscheiden sich
weiterhin. Kein Bild war pixelgleich.

| Architektur | Pixel je Messreihe | Über acht Stufen vor der Änderung | Über acht Stufen nach der Änderung |
|---|---:|---:|---:|
| ARM64 | 37.432.000 | 2.147.768 (5,738 %) | 2.043.335 (5,459 %) |
| x64 emuliert | 37.432.000 | 2.148.471 (5,740 %) | 2.043.333 (5,459 %) |

Die Vergleichswerte stammen aus den entsprechenden hellen Ansichten
der Hauptserie. Dunkle Ansichten und andere Skalierungen sind in dieser
Nachprüfung nicht enthalten.

### Mehrteilige Dokumente in der Inhaltsauswahl

Am 2026-12-25 wurden fünf Dateien auf dem Mac mit der CLI aus `a5ec5d1`
und auf Windows mit beiden portablen Paketen geprüft. Die Programme
verwendeten dieselben Quelldateien. Die Windows-CLI und die über UI
Automation bediente App erzeugten für jede Auswahl bytegleiches Markdown
zur Mac-CLI. Alle Quellen blieben unverändert. Die kurzen Beispiele
wurden zusätzlich vollständig importiert, um die ausgeschlossenen Inhalte
nachzuweisen. Beide EPUBs enthalten dasselbe lokale Testbild.

| Dokument | Prüfung und Ergebnis |
|---|---|
| PDF mit drei Seiten | Nach erneutem Einlesen nur Seite 1 und 3 übernommen, die ursprünglichen Seitennummern blieben erhalten. |
| XLSX mit zwei Blättern | Nur das sichtbare Blatt und A1:B2 übernommen. Die Zellen rechts und unterhalb sowie das versteckte Blatt fehlten wie erwartet. B2:A1 deaktivierte die Konvertierung. |
| PPTX mit zwei Folien | Folie 2 nach Präsentationsreihenfolge ausgewählt. Die Notiz erschien nur bei aktiviertem Schalter. |
| EPUB mit zwei Kapiteln | Nur Kapitel 2 übernommen, Bilddatei und relativer Markdown-Verweis geprüft. |
| EPUB mit 1.000 Kapiteln | Die CLI listete die ersten 200 auf und kennzeichnete 3 und 800 als nicht lesbar. Die GUI wählte anfangs `1-2,4-799,801-1000`. Bei `799-801` blieb die Konvertierung deaktiviert. Die CLI lieferte Exitcode 65 ohne Ausgabeordner. Die Eingabe `1000,799,801,1-2,799` ergab fünf Kapitel in Quellreihenfolge und fünf Verweise auf eine einzige bytegleiche Bilddatei. |

Nach der Anpassung von Zeilenhöhen, Hinweisen und Schaltflächen wurde die
Inhaltsauswahl mit beiden neu gepackten ZIPs erneut geprüft. Bei allen 48
Konvertierungen stimmten Markdown und vorhandene Bilder mit der Mac-Referenz
überein. Beim langen EPUB prüfte UI Automation zusätzlich den übersetzten
Hinweis oberhalb des Zählers für fünf ausgewählte Kapitel. Die CLI und
alle ZIP-Dateien außer `PoorMansText.dll` blieben bytegleich.

Die separate Bildserie umfasst sechs Zustände, jeweils auf Deutsch und
Englisch, hell und dunkel, bei 192 DPI. Die 24 Fenster je Architektur
maßen wie die Referenz 1360 × 1280 Pixel. Die 184 gemessenen Positionen
und Größen von Bedienelementen stimmten zwischen ARM64 und emuliertem
x64 überein. Kein Bild war pixelgleich mit macOS. Von je 41.779.200 Pixeln
lagen auf ARM64 2.046.021 (4,897 Prozent) und auf x64 2.046.161
(4,898 Prozent) oberhalb der beschriebenen Schwelle. Vor der Korrektur
waren es jeweils 5,959 Prozent. Die Werte gehen nicht in die Hauptserie ein.

Über die 24 Ansichten waren auf beiden Plattformen insgesamt 68 Zeilen
zumindest teilweise sichtbar. Zuvor waren es unter Windows 72. Die größte
Abweichung der Oberkanten der entsprechenden Zeilen sank von 25 auf eine
logische Einheit. Gemessen wurde die Hintergrundfarbe der Zeilen rechts
neben dem Text. Sichtbare Unterschiede betreffen unter anderem den
Fokusrahmen, die Schrift, die Scrollleiste und die Konturen der Schaltflächen.
Die neuen Zustände sind bei 100, 125 und 150 Prozent noch nicht vermessen.

### Profilverwaltung

Der .NET-Test `ProfileTests` prüft alle 16 Einstellungen sowie zwei Rundläufe
mit der Swift-CLI. Er bestand auf macOS sowie unter Windows mit beiden
Architekturen. Zielordner und Parallelität lösen
keine Meldung über ungespeicherte Profiländerungen mehr aus. Beim Aktualisieren
eines aktiven Profils übernimmt die App die von der CLI aufgelösten
OCR-Sprachcodes. Aus `de,en` wurde unter Windows `deu,eng`. Die Desktop-Prüfung
verwendet einen zerlegten Umlaut und prüft das sofort aktive Profil nach
Speichern und Duplizieren. Sie verlangt eine deaktivierte Aktualisierung bei
unverändertem Profil und liest nach einer Änderung den Berichtsschalter aus
der gespeicherten Datei.

Beim Auswahlprofil enthielten alle 32 gespeicherten Dateien denselben
Seitenbereich, dieselbe Bytezahl und denselben SHA-256-Wert wie das mit
der macOS-CLI erstellte Profil. Unter x64 bei 125 Prozent zeigte eine
erste Aufnahme noch den leeren Namensdialog. Der Test prüft deshalb vor
der Aufnahme auch den Bildinhalt von Eingabefeld und OK-Schaltfläche.
Der wiederholte Lauf bestand. Die abschließende Bildprüfung erfasste
beide Elemente auf allen 32 Aufnahmen.

## Umfang der Paketprüfung

Die Pakete wurden mit derselben Produktversion wie die Referenz lokal erzeugt
und sind unsigniert.

### Aktuelle Pakete, Stand `6c537c6`

Am 2026-12-26 liefen beide Setups unter Windows 11 ARM64 nacheinander
in einem eigenen Standardkonto. Die Installation der Testversion 0.41.27,
das Upgrade auf 0.41.28, die Wiederherstellung unterbrochener Updates und
die wiederholte Deinstallation bei Dateisperren bestanden. Wie bei der
nativen x64-Prüfung verwendeten beide Versionsnummern denselben
Programminhalt. Der Vergleich mit den portablen ZIPs bestätigte Pfade und
SHA-256 aller 985 Dateien auf ARM64 und aller 989 Dateien unter x64-Emulation.
Die installierte CLI konvertierte jeweils CSV mit reinem System-Suchpfad.
Jedes Setup enthielt das separat bereitgestellte ZIP bytegenau.

Unter gleichzeitiger Last hielt der Windows-Emulationsdienst `XtaCache`
ausgeführte x64-Dateien zeitweise noch nach Prozessende offen. Das störte
in früheren Läufen das Entfernen der Testkopien. Die Tests warten bei
solchen Sperren bis zu fünf Minuten. Der separate Prüflauf des CLI-Vertrags
mit der emulierten x64-Version einschließlich der Bereinigung bestand.

### Native x64-Prüfung

Am 2026-12-26 lief das x64-Paket aus `6c537c6` unter Windows 11 Pro x64
ohne Swift-, .NET- oder Windows-SDK. Das Setup installierte zunächst die
Testversion 0.41.27 mit demselben Programminhalt und aktualisierte sie auf
0.41.28. Alle 989 Dateien stimmten nach Pfad und SHA-256 mit dem portablen ZIP
überein. Die installierte CLI konvertierte CSV mit reinem System-Suchpfad.
Wiederaufnahme unterbrochener Aktualisierungen, erneute Deinstallation nach
einer Sperre und Erhalt fremder Dateien und Einträge bestanden.

Vor der Installation von LibreOffice lieferte DOC den Exitcode 69 und legte
kein Ziel an. Mit LibreOffice 26.8.4.1 x64 verarbeitete die portable CLI
in einer angemeldeten Benutzersitzung alle 29 Beispiele. Eingaben, relative
Ausgabepfade, Markdown, Bilddateien, Quellzuordnungen und Diagnosecodes
stimmten mit ARM64 und emuliertem x64 überein. Die automatisierten
Fenstervergleiche liefen auf dem ARM64-System.

Mit der Python-Laufzeit von LibreOffice bestanden auf x64 auch die
Prüfungen des CLI-Vertrags einschließlich des Hilfetexts mit 53 Optionen,
der getrennten Kopie ohne Werkzeuge, der vier PDF-Linkvarianten sowie
der Standard- und Struktur-OCR für JPEG und PDF. Der Belegtest prüfte
für 0, 90, 180 und 270 Grad die extrahierte Nummer, ihre Herkunft,
die Ausrichtung der Vorschau, die Übernahme einer Korrektur und den
Schutz bereits vorhandener JSON-Dateien.

Unter OpenSSH in Sitzung 0 scheiterte auf diesem Rechner die isolierte
Writer-Prüfung auch mit installiertem LibreOffice. Pandoc meldete beim
MediaWiki-Import den Windows-Startfehler `0xc0000142`. Beide Beispiele
bestanden in der Benutzersitzung mit demselben ZIP und denselben Eingaben.

### Wiederholungen und Dateinamen, Stand `d84d9ed`

In der Nacht vom 2026-12-25 auf den 2026-12-26 liefen die neuen Programme auf
Windows 11 ARM64 und unter x64-Emulation. Die Tests starteten die Release-CLI
und den Medienhelfer direkt im Buildverzeichnis. Die folgende Tabelle
unterscheidet diese Prüfungen von früheren Tests der entpackten Pakete.

| Bereich | Prüfung | Ergebnis auf beiden Architekturen |
|---|---|---|
| Stapel nach Abbruch | Eine verbliebene CSV direkt vor ihrem Ordner und separat nur über den Ordner wiederholen, fehlende Unterordner anlegen | Genau eine Ausgabe mit dem erwarteten Inhalt am richtigen Ort |
| Dateinamen | Vier CSV-Dateien mit verschiedenen Inhalten, darunter İ und i mit kombinierendem Punkt sowie ein führender Akzent | Alle vier Ergebnisse vorhanden und korrekt zugeordnet, Quellen unverändert |
| Profilspeicherung | Bindung an eine gegenüber der Inhaltsübersicht getauschte XLSX-Datei | Speichern abgelehnt, Profilspeicher unverändert |
| Profiloptionen | EPUB mit zwei Kapiteln über die Argumentbildung der App und die Swift-CLI verarbeiten | Gebundene Auswahl, kompletter Import und abweichende Auswahl enthalten die erwarteten Kapitel. Geleerte OCR-Sprachen blieben leer |
| PDF und GIF | Große und kleine Bilder in verschachtelten Form-Objekten, drei Frames mit und ohne Transparenz | Nur der große Scan löste die Scanerkennung aus. Hintergrund und zurückgesetzte Bildregionen entsprachen den erwarteten Pixelfarben |
| Dateizugriffe | Profil löschen und unmittelbar neu anlegen, Quelldatei vor und nach dem Öffnen vergrößern, Kopie abbrechen und Zeitlimit auslösen | Name wieder verfügbar, Änderungen erkannt, Kopien gestoppt |
| DOC | Verfügbarkeitsprüfung abbrechen und wiederholen | Die Wiederholung prüfte das Hilfsprogramm erneut |
| Zeichensätze | E-Mails in ISO-2022-JP und beiden UTF-32-Bytefolgen, XLSX mit langen XML-Deklarationen in Windows-1252 und UTF-32BE | Betreff, Nachrichtentext und alle Tabellenzellen korrekt, Quelldateien unverändert |
| WPF-Fehlerfälle | Markdown vor der Vorschau verschieben, PDF ohne Textebene öffnen und unvollständige Stapelmaske laden | Verständliche Rückmeldung, dieselbe App verarbeitet anschließend gültige Daten |
| Große Maske | 500 Felder mit jeweils 200 Umlauten in Name und Suchtext im Belegstapel verwenden | Alle 500 Feldnamen im JSON, Nachprüfung wegen fehlender Suchtexte erwartet, Maske und PDF unverändert |

Auf macOS bestanden 1.064 Tests des Kernmoduls und 55 portable Tests. Neun
Tests des Kernmoduls wurden übersprungen. Auf Linux x64 bestanden 16 von 17
ausgewählten Tests, einer wurde übersprungen. Unter Windows bestanden je
Architektur alle 26 Tests des Windows-Moduls. Im ersten Lauf bestanden
60 der 61 portablen Tests. Beim PDF mit Anmerkungen erwartete der Test noch
einen separat aufgeführten Seitenverweis. Wie auf macOS ist der Verweis
direkt mit „First page“ verknüpft. Der Bericht ordnet der Anmerkung sowohl
den verlinkten Text als auch die separat ausgegebene Zielseitenangabe zu.
Der angepasste Test in `86231da` prüft beide Textbereiche. Danach bestanden
je Architektur alle 61 portablen Tests. Einschließlich der zusätzlichen
RTFD-Fälle bestanden im Stand `6c537c6` jeweils alle 63 portablen Tests.

Die Desktop-Prüfungen liefen mit der aktualisierten WPF-App und dem Test
aus `d018cf5`. Der Paketbau übernahm die unveränderten Laufzeitdateien aus
den früheren ZIPs. Die Release-CLI, der Medienhelfer und die WPF-Anwendung
wurden neu gebaut. Die Prüfsummen beider ZIPs und beider Setups stimmen.
Jedes Setup enthält das zugehörige ZIP bytegenau.

### PDF-Verweise, Stand `22c0da3`

Am 2026-12-25 bestanden beide entpackten ZIPs den Vergleich der 29
Formatfamilien und des CLI-Vertrags mit eingeschränktem Suchpfad und
fehlenden Werkzeugen. Die Inhaltsauswahl, die vier Varianten der PDF-Verweise,
der Belegeditor mit vier Drehungen sowie Standard- und strukturierte OCR für
JPEG und PDF bestanden ebenfalls. Für beide Architekturen wurden die
PE-Kennungen, die SHA-256-Werte und die Übereinstimmung des eingebetteten
ZIPs mit dem portablen Paket geprüft. Gegenüber `8ca5ecc` änderten sich im
ZIP nur `poormans-text.exe` und `Media/pmt-media.dll`. Die neuen Setups
wurden noch nicht installiert.

Auf macOS bestanden 55 portable Tests und 1.062 Tests des Kernmoduls.
Neun weitere Tests des Kernmoduls wurden übersprungen. Auf Linux x64
bestanden die sieben Tests für PDFium-Geometrie, Annotationen und
Linkzuordnung. Die Windows-Laufzeitprüfung verwendete die ausgelieferten
Programme. Die Swift-Tests wurden unter Windows für diesen Stand noch
nicht wiederholt.

### Inhaltsauswahl, Stand `8ca5ecc`

Am 2026-12-25 wurden die beiden Setups aus `8ca5ecc`,
die eingebetteten ZIPs, die PE-Architekturen und die SHA-256-Werte geprüft.
Ein separates Standardkonto installierte zunächst je Architektur ein
Testsetup mit der Versionsnummer 0.41.27 und demselben Programminhalt.
Nach dem Upgrade auf 0.41.28 stimmten alle 985 installierten Dateien auf
ARM64 und alle 989 unter x64-Emulation nach Pfad und SHA-256 mit dem
jeweiligen portablen ZIP überein. Das prüft den Versionswechsel des Setups.
Die Übernahme von Daten aus einer früheren Windows-Veröffentlichung wurde
damit nicht getestet.

Der Test prüfte außerdem die Wiederherstellung nach zwei unterbrochenen
Aktualisierungen, das Verhalten bei gesperrten Dateien, die erneute
Deinstallation und den Erhalt fremder Daten. Die installierte CLI
konvertierte CSV mit reinem System-Suchpfad. Eine Stichprobe der geladenen
Module beim Stand `1c6d4a1` belegte auf beiden Architekturen, dass die App `coreclr.dll` und die
CLI `swiftCore.dll` aus dem jeweiligen Paket luden. Die Entwicklungswerkzeuge
blieben bei diesen ARM64- und Emulationstests installiert.

Bei der früheren Offline-Prüfung waren ausgehende Verbindungen der getesteten
Programmdateien per Firewall blockiert. Bei 120 DPI lief die Desktop-Hauptserie
beider Architekturen mit getrenntem Netzwerkadapter. Das Windows-Ereignisprotokoll
bestätigte die Wiederverbindung nach dem Ende beider Tests. Bei der separaten
Prüfung des Profilnamens und beim Setup war der Adapter verbunden. Ein gesonderter Test
mit erreichbarer Kontrollverbindung belegte, dass der gekapselte Hilfsprozess keine lokale
Netzwerkverbindung öffnen konnte. Das ersetzt keine Prüfung sämtlicher
Hintergrundprozesse des Betriebssystems.
