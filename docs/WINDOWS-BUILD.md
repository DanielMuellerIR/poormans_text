# Windows 11 bauen und prüfen

## Voraussetzungen

Verwende einen kurzen lokalen Checkout auf NTFS und ein normales Windows-Konto.
Das [Swift-SDK für Windows](https://www.swift.org/install/windows/manual/)
benötigt Visual Studio 2022 Build Tools mit den C++-Werkzeugen v143 für x64
und ARM64 sowie einem Windows-SDK. Der Bauweg verwendet Swift 6.4.4, .NET SDK
10 und Windows PowerShell. Für die unabhängigen Abnahmetests kommt Python 3.13
hinzu. Der GUI-Test braucht eine freie interaktive Desktopsitzung. Während der
Prüfung der Belegauswahl bewegt er kurz den Mauszeiger über der Testanwendung
und stellt die Position wieder her. Alle Maustastenereignisse gehen direkt
an das geprüfte Editorfenster.

SwiftPM verwendet dieselben festgehaltenen Revisionen wie Linux. Das separate
Buildverzeichnis enthält das Manifest, die nötigen Quell- und Testverzeichnisse
und die Auflösung für Windows. Die Auflösung für macOS im Checkout bleibt
erhalten. `--force-resolved-versions` verhindert eine abweichende Auflösung.
Die native zlib wird aus dem SHA-256-geprüften Quellarchiv statisch gebaut.
Die WPF-App und der Medienhelfer bringen eine eigene .NET-Laufzeit mit.

```powershell
.\build-windows.ps1 -Architecture arm64 -Configuration debug -CliOnly
.\build-windows.ps1 -Architecture arm64 -Configuration release -Test
.\release-windows.ps1 -Architecture arm64 -SkipBuild
.\release-windows.ps1 -Architecture x64
```

`-SkipBuild` setzt einen erfolgreichen Release-Build desselben Quellstands
voraus. Der reguläre Paketbau kompiliert selbst.
Für die optionalen Integrationsfälle der Swift-Tests müssen die passenden
Werkzeuge auch im Produktordner des Test-Builds bereitstehen. Für einen
vollständigen Importtest verwende die entpackte Distribution. ZIP, Setup und Prüfsummen
landen gemeinsam in einem nach Version und Architektur benannten Unterordner
von `.build\windows\ARCH\packages`. Mit `-Destination` lässt sich ein eigener
übergeordneter Ausgabeordner angeben. Das Setup enthält das erstellte ZIP als
Ressource. Das Skript bereitet die drei Dateien auf dem Zielvolume vor und
veröffentlicht sie durch Umbenennen des Unterordners. Ein gleichnamiges
Paket wird nicht ersetzt.
Die Paketierung installiert nichts und lädt keine Ergebnisse hoch.

Der Paketbau liest die native Laufzeit aus dem Swift-Benutzerverzeichnis.
Bei abweichender Zielarchitektur liest `windows/Runtime` das passende
Merge-Modul (`rtl.shared.*.msm`) des Swift-SDKs als MSI-Datenbank. Alternativ bezeichnet
`-SwiftRuntime` den zur Architektur passenden Ordner mit `swiftCore.dll`.
Der Paketbau prüft die PE-Maschinenkennung. ZIP-Einträge sind ordinal sortiert
und haben einen festen Zeitstempel. Ein identisches ZIP setzt auch identische
Eingabebinärdateien und Kompressionsbibliotheken voraus.

## Abhängigkeiten

Für den ersten Build werden die Quellpakete aus SwiftPM, NuGet-Pakete und
die in den Skripten angegebenen Komponenten benötigt. Die lokale Konvertierung
selbst braucht keine Netzwerkverbindung. `windows/Media/media-dependencies.json`
hält pro Architektur Archive, Prüfsummen, Zieldateien und Herkunft fest.
[Hinweise zu PDFium, qpdf, Tesseract und Sprachdaten](../windows/Media/THIRD-PARTY-NOTICES.md)
beschreiben die verwendeten Laufzeiten. [Pandoc 3.15](https://github.com/jgm/pandoc/releases/tag/3.15)
liegt im Windows-ZIP als x64-Programm vor. Die ARM64-Variante benötigt für
dieses einzelne Werkzeug Windows-x64-Emulation. Für Weitergabe sind die
Lizenzbedingungen und Quellangebote aller Komponenten separat zu prüfen.
Das Setup trägt keine Authenticode-Signatur. Die Signatur des Update-Manifests
ist davon unabhängig.

## Windows-Updates veröffentlichen

Beide Setups und die ZIPs samt Prüfsummen in einem neuen Verzeichnis sammeln.
Auf dem Mac mit dem zugehörigen Schlüssel im lokalen Schlüsselbund ausführen:

```sh
swift scripts/sign_windows_update.swift "$VERSION" "$WINDOWS_RELEASE_DIRECTORY"
dotnet run --project windows/PreviewTests
dotnet run --project windows/UpdateTests -- "$WINDOWS_RELEASE_DIRECTORY" "$VERSION"
```

Der zweite Aufruf prüft die Signatur und beide Setups gegen den in der App
hinterlegten öffentlichen Schlüssel. Die Datei `windows-update.json` zusammen
mit den sechs Windows-Dateien an das reguläre GitHub-Release `v$VERSION`
hängen. Keine vorhandene Version ersetzen. Nach der Freigabe den Übergang von
einer älteren Installation prüfen. Bei erstmaliger Einrichtung eines eigenen
Vertriebskanals erzeugt `swift scripts/sign_windows_update.swift --init` einen
P-256-Schlüssel, falls noch keiner existiert, und zeigt den öffentlichen Teil.
Vor der ersten Auslieferung den privaten Schlüssel gesichert verwahren.
Ein neuer Schlüssel kann bereits verteilte Apps nicht ohne ein zuvor mit dem
alten Schlüssel signiertes Übergangsrelease erreichen.

Die installierte App fragt beim Start ohne Dokument höchstens einmal täglich
`releases/latest/download/windows-update.json` ab. Der signierte Teil enthält
die Schema-Kennung, eine dreiteilige Version und je Architektur die Dateigröße
und SHA-256-Prüfsumme. Die App akzeptiert nur neuere Versionen. Sie bildet den
Downloadpfad selbst und erlaubt HTTPS-Umleitungen nur zu GitHub und seinen
Release-Servern. Nach Bestätigung wird das Setup geladen, geprüft und mit
den bisherigen Installationsoptionen ausgeführt. ZIP und CLI prüfen keine Updates.
Die manuelle Suche und der Schalter für die automatische Suche liegen unter
**F10 → Datei**.

## Abnahme

Die Abnahme erfolgt in einer vollständig entpackten Kopie. `$bin` bezeichnet
den Wurzelordner dieser Kopie. Das Testverzeichnis für UI Automation muss auf
einem lokalen Laufwerk existieren. Für den Setuptest wird ein getrenntes Konto
ohne vorhandene Einträge des Produkts benötigt. Verwende für den Test der
Aktualisierung zwei verschiedene Setups mit ansteigender Versionsnummer.
Mit `-PortableZip` prüft das Skript direkt nach dem Upgrade Anzahl, relative
Pfade und SHA-256 aller installierten Programmdateien gegen das portable
ZIP derselben Architektur und Version. Dafür das von `release-windows.ps1`
erzeugte ZIP ohne zusätzliche Verzeichnis- oder Metadateneinträge verwenden.
Die Fensterprüfung erfordert WebView2, die Prüfung aller 29 Formatfamilien
eine lokale LibreOffice-Installation mit Writer und Python-UNO sowie die
benötigten Bilddecoder. Die zusätzliche CLI-Prüfung mit `--clean-path`
schränkt die Werkzeugsuche ein. Sie entfernt weder installierte SDKs noch
Windows-Systemkomponenten.

```powershell
$cli = Join-Path $bin 'poormans-text.exe'
python scripts/windows_checks/verify_contract.py $cli --clean-path
python scripts/windows_checks/verify_cli.py $cli
python scripts/windows_checks/verify_formats.py $cli --corpus $corpus --require-all
python scripts/windows_checks/verify_options.py $cli --corpus $corpus
python scripts/windows_checks/verify_pdf_links.py $cli
python scripts/windows_checks/verify_receipts.py $cli
python scripts/windows_checks/verify_ocr.py $cli
dotnet run --project windows/ProfileTests/ProfileTests.csproj -- $cli
dotnet run --project windows/UpdateTests
dotnet run --project windows/SetupTests
dotnet run --project windows/ClipboardTests/ClipboardTests.csproj -- $flatRtfd
.\windows\Media\test-media.ps1 -MediaExecutable "$bin\pmt-media.exe" -CliExecutable $cli
.\windows\Word\test-legacy-doc.ps1 -Cli $cli -Pandoc "$bin\Pandoc\pandoc.exe"
.\scripts\windows_checks\Test-Desktop.ps1 -AppExe "$bin\PoorMansText.exe" -TestRoot $testRoot -ReceiptPdf $receiptPdf
.\windows\Setup\Test-Setup.ps1 -Setup $olderInstaller -Upgrade $newerInstaller -PortableZip $newerZip
```

Für die Arbeitsfläche und die abschnittsweise Vorschau gibt es zwei
separate Aufrufe. Verwende die zusammen mit der aktuellen App gebaute CLI.
Der erste Lauf prüft das Zurücksetzen einzelner Profilwerte sowie das
Überspringen und Umbenennen belegter Ziele. Er pausiert außerdem einen
laufenden Stapel vor dem zweiten Dokument und setzt ihn fort. Der zweite sucht in einer neu
erzeugten langen Tabelle bis zum letzten Textabschnitt. Die separaten
`PreviewTests` prüfen zusätzlich UTF-8-Grenzen, Dateiwechsel und Suchumläufe.

```powershell
.\scripts\windows_checks\Test-Desktop.ps1 -AppExe "$bin\PoorMansText.exe" -TestRoot $testRoot -WorkspaceOnly -RequireBatchPlan -RequireProfileCompare -RequireRunningPause
.\scripts\windows_checks\Test-Desktop.ps1 -AppExe "$bin\PoorMansText.exe" -TestRoot $testRoot -LargePreviewOnly
```

Das portable Paket und das Setup teilen die bytegleichen .NET-Laufzeitdateien
von Oberfläche und Medienhelfer. Wenn beim Zusammenführen derselbe Pfad
unterschiedliche Dateien enthält, bricht der Paketbau ab. `pmt-media.exe`
liegt im Programmordner. Die CLI kopiert für den abgeschotteten
Medienprozess genau die Dateien aus der Liste
`pmt-media.runtime-files.json`. PDFium und seine nativen DLLs bleiben mit
Tesseract und qpdf unter `Media`.

Eine Messung der ARM64-Publish-Verzeichnisse für 0.41.36 ergab 398 Dateien
im Medienhelfer. Davon stimmten 394 Dateien mit insgesamt 158.185.152 Byte
(150,9 MiB) bytegenau mit Dateien der App überein. Das gemeinsame Paket legt
diese Dateien nur einmal ab. Diese Zahl bezieht sich auf entpackte Dateien vor
der Zusammenführung. Sie ist keine Ersparnis gegenüber einer bereits gemeinsam
gepackten Vorversion. Die Werkzeugübersicht zeigt die Größen der lokal
vorliegenden Komponenten.

`UpdateTests` prüft unter Windows auch den Abbruch eines Downloadprozesses,
den Schutz aktiver und ausgetauschter Dateien und den Versionsvergleich bei
abweichenden Registrierungswerten. `SetupTests` prüft Kopierabbruch, gesperrte
Löschvormerkung, fehlgeschlagenes Austragen und eine direkt gestartete,
gemappte EXE in einem temporären Verzeichnis.
Beide Prüfungen benötigen keine Installation. Der reguläre Desktop-Test wiederholt
einen Auftrag nach einem leeren Eingabeordner und nach einer nicht beschreibbaren
Wiederholungsliste. Er prüft dabei auch den Erhalt der erfolgreichen Ausgabe.

`ProfileTests` verwendet dieselben Einstellungen wie die WPF-App und ein
temporäres Profilverzeichnis. Der Test läuft auch mit .NET 10 und der aus
diesem Quellstand gebauten macOS-CLI. Er prüft einzelne Änderungen aller
16 Felder und lädt zwei über die CLI gespeicherte Profile. Für das zweite
Profil müssen Deutsch und Englisch als OCR-Sprachen verfügbar sein.
Ein temporäres EPUB mit zwei Kapiteln prüft außerdem die Profilbindung, den
Vollimport, eine abweichende Kapitelauswahl und das Leeren der OCR-Sprachen.
Dafür wird Pandoc benötigt. Der Desktop-Test verwendet Python für ein PDF ohne
Textebene und prüft die Fehlermeldungen bei einer ungültigen Belegmaske und
einer nachträglich verschobenen Markdown-Datei.

Für `$flatRtfd` erzeugt `swift scripts/windows_checks/ClipboardReference.swift sample.flatrtfd`
auf macOS einen AppKit-Datenstrom mit Text und einem Anhang. Der WPF-Test
verwendet ein eigenes Datenobjekt und lässt die Systemzwischenablage unberührt.
Der zusätzliche Aufruf `ClipboardTests.exe --isolated-session` prüft RTF, HTML
und PNG über die echte Win32-Schnittstelle. Er setzt eine leere, eigene
nichtinteraktive Windows-Fensterstation eines separaten Testkontos in
Sitzung 0 voraus. Er verweigert die Ausführung auf dem interaktiven Desktop.
`verify_ocr.py` erzeugt über System.Drawing einen Scan und bettet ihn zusätzlich
in ein PDF ohne Textschicht ein. Die Prüfung erwartet vier eindeutige Textstellen
pro Erkennung und vergleicht bei ausgeschalteter OCR das JPEG bytegenau.

Erzeuge `$corpus` auf dem Referenzsystem mit
`python3 scripts/windows_checks/verify_formats.py "$cli" --write-corpus corpus.zip --require-all`.
Übertrage das unveränderte ZIP und die Datei `receipt.pdf` aus der unten
beschriebenen Bildschirmaufnahme als `$receiptPdf` ins lokale Testverzeichnis.
Die macOS-Schnittstelle in `scripts/windows_checks/reference.json` stammt aus
`--help` und `--formats --json` von Version 0.41.28. Eine fehlende Formatfamilie
ist ein Testfehler. `verify_formats.py` unterscheidet fehlende Laufzeitkomponenten
von fehlerhaften Konvertierungen und kann mit `--write-corpus DATEI` und
`--corpus DATEI` dieselben Bytes plattformübergreifend verwenden. Die
Belegprüfung erzeugt vier PDF-Drehungen, kontrolliert Werte und Herkunft und
prüft die Kollision mit bereits exportierten Daten.

Für den vollständigen Ergebnisvergleich auf jeder Plattform denselben Korpus
mit `verify_formats.py` verarbeiten. Ergänze auf dem Mac
`--corpus corpus.zip --write-results mac.json` und auf Windows
`--corpus corpus.zip --write-results windows.json`. Die neue Datei enthält
das Markdown der Testdokumente im Klartext und wird nur angelegt, wenn alle
29 Formatfamilien bestanden haben. Ein vorhandener Dateiname wird abgelehnt.

```sh
python3 scripts/windows_checks/compare_results.py mac.json windows.json
```

Der Vergleich verlangt identische Eingabedateien. Er prüft die relativen
Pfade und SHA-256-Werte sämtlicher Ausgabedateien außer dem Bericht.
Aus dem Bericht vergleicht er Quellbezüge, die Anzahl ausgelassener Zuordnungen
und die Folge der Diagnosecodes. Abweichungen liefern Exitcode 1, fehlende
Formate, widersprüchliche Markdown-Prüfsummen oder abweichende Eingaben 2.
Weder Zeilenenden noch Leerzeichen werden vereinheitlicht.

`verify_pdf_links.py` erzeugt zwei PDFs mit denselben fünf Links. Die zweite
Datei hat einen abweichenden Seitenausschnitt und eine Drehung um 90 Grad.
Ihr erstes Linkrechteck umschließt den Satz, während die vier Markierungspunkte
nur das verlinkte Wort umschließen. Das Skript prüft beide Layouts mit
abgeschalteter OCR, den Link im Satz, drei getrennte Ziele bei wiederholten
und überlappenden Textstellen und einen inaktiven JavaScript-Verweis. Es liest
die fünf UTF-8-Bereiche aus dem Bericht im fertigen Markdown nach und
vergleicht die Quelldateien vor und nach jedem Lauf byteweise.

`capture_macos.sh AUSGABE` baut die macOS-Referenz aus dem Git-Stand
`a5ec5d1` unter einem eigenen Programmeinstieg mit separaten Testdaten.
`AGENT_WORK` muss auf ein leeres temporäres Buildverzeichnis zeigen. Die
Bildschirmaufnahme benötigt die macOS-Freigabe. Der Windows-Test protokolliert
die tatsächlichen DPI, die Position des Clientbereichs und die UIA-Elemente.
Führe ihn in beiden Sprachen und Farbschemata bei 96, 120, 144 und 192 DPI aus.
Jeder vollständige Durchgang mit `-ReceiptPdf` erfasst je Sprach- und
Farbvariante elf mit macOS vergleichbare Ansichten. Zu Start, Ergebnis,
Profilen, Vorschau, Vergleich, Inhaltsauswahl, Belegeditor und Maskenstapel
kommen die geöffneten Optionen,
ein fehlerhaftes XLSX und das Ergebnis eines Stapels aus zwei CSV-Dateien.
Hinzu kommt das Windows-Einstellungsfenster. Der Test öffnet das Menü
mit F10, liest Sprache und Farbschema und prüft den Fokus vor und nach
dem Übernehmen. Das Fenster hat keine eigene macOS-Referenz. Seine
`*-settings.png` und die zugehörigen UI-Automation-Daten werden separat geprüft.

Der Test öffnet außerdem die Liste der Tabellenformate, wählt den tabgetrennten
Text aus und kehrt per Pos1 zu Markdown-Tabellen zurück. Er schließt die
Optionen per Leertaste und prüft bei fehlender
Fastra-Installation den lokalisierten Hinweis. Bei der Profilverwaltung
prüft er einen zerlegt eingegebenen Umlaut, die aktive Auswahl nach dem
Speichern und Duplizieren sowie den Inhalt der JSON-Datei nach dem
Aktualisieren. Ohne Änderung muss die Schaltfläche deaktiviert bleiben.

UI Automation kann einen Zustandswechsel melden, bevor Windows den
Fensterinhalt neu gezeichnet hat.
Deshalb prüft der Test vor dem Speichern zwei aufeinanderfolgende Aufnahmen
des jeweiligen Fensters. In der Hauptansicht sucht er die Farbe des erwarteten
Statussymbols, bei geöffneten Optionen dessen Abwesenheit und den Textkontrast.
Bei Vorschau und Vergleich muss im Bereich der CSV-Tabelle Textkontrast
vorliegen. Nach 15 Sekunden ohne passenden Bildinhalt schlägt die Prüfung fehl.
Vergleiche jede Prozessorarchitektur separat. Der erwartete Umfang beträgt
44 Referenzbilder und 192 Windows-Aufnahmen je Architektur. Davon gehören
176 zum Bildvergleich und 16 zum separaten Einstellungsfenster.
`python3 scripts/windows_checks/compare_views.py REFERENZ AUFNAHME ... --require-settings --require-exact`
benötigt Pillow und meldet jede fehlende Kombination sowie Größen- und
Farbabweichungen. Doppelte Kombinationen aus Ansicht, Sprache, Farbschema
und DPI werden abgewiesen. Das JSON-Feld `summary` enthält die Summen
insgesamt sowie je Ansicht und DPI. `percentOver8` ist der Anteil der
Pixel der gemeinsamen Fläche, bei denen mindestens ein RGB-Kanal um mehr
als acht von 255 Stufen abweicht. Die Prüfung mit `--require-exact` verlangt
weiterhin identische Maße und alle Farbwerte ohne Toleranz.
Die Option `--require-settings` verlangt alle 16 Windows-spezifischen
Aufnahmen. Das Skript kontrolliert deren Clientgröße, die Lage und
Fokussierbarkeit der beiden Auswahlfelder und der Schaltfläche zum
Übernehmen sowie den Bildkontrast innerhalb dieser drei Elemente.
Diese Ergebnisse stehen unter `settings` und `missingSettings` und gehen
in keine der macOS-Pixelzahlen ein.
Der Vergleich entfernt nur den gemessenen Windows-Rahmen.
Eine Skalierung der Referenz auf die gemessene Pixeldichte ersetzt keine
Messung bei der jeweiligen Windows-Skalierung.

Für den Namensdialog starte `Test-Desktop.ps1` separat mit
`-SelectionProfileOnly -ReceiptPdf PFAD` und der einseitigen Referenz-PDF.
Pro Skalierung und Architektur entstehen vier weitere Aufnahmen
(`*-profileName.png`) mit UI-Automation-Daten. Der Test öffnet das
Kontextmenü im Feld für Seitenzahlen per Tastatur, prüft den Fokus und die
Validierung des Profilnamens und speichert das Profil. Für die Aufnahme
müssen zwei aufeinanderfolgende Bilder im Namensfeld und auf der
OK-Schaltfläche Textkontrast zeigen. Der Test vergleicht den
gespeicherten Seitenbereich, die Bytezahl und den SHA-256-Wert mit der
PDF-Datei und prüft, dass die Quelle unverändert geblieben ist. Die
Ergebnisdaten stehen unter `cases[].profile`. Die separaten Aufnahmen
haben keine zugehörige macOS-Bildreferenz.

Für den Installationsdialog verwende `-SetupOnly` und übergib mit
`-AppExe` den Pfad zur Setup-EXE in einem Windows-Konto ohne vorhandene
Installation. Der Test startet die Installations- und Deinstallationsansicht
jeweils mit `--lang de` und `--lang en`. Er prüft die Lage und
Fokussierbarkeit der Schaltflächen, schaltet alle vier Installationsoptionen
einmal um und zurück und bricht beide Vorgänge vor der Bestätigung ab.
Die vier Screenshots pro Lauf können den lokalen Zielpfad enthalten.
Die tatsächliche Installation prüft weiterhin `Test-Setup.ps1`.

### Inhaltsauswahl mit identischen Quelldateien

Für diese Serie ein neues Verzeichnis verwenden. Die Mac-CLI aus
`a5ec5d1` erzeugt die Vergleichsergebnisse. Das Testprogramm für
die Bilder baut das Skript aus demselben Git-Stand. Es setzt nach dem
Laden der Inhaltsübersicht die gewünschten Eingabewerte in der
SwiftUI-Ansicht und verwendet deren ursprüngliche Validierung und Darstellung.

```bash
python3 scripts/windows_checks/selection_fixtures.py "$mac_cli" "$inputs"
scripts/windows_checks/capture_macos.sh "$mac_images" "$inputs"
```

Kopiere den gesamten Eingabeordner mit `reference.json` unverändert in den
lokalen Arbeitsordner des Gasts. Führe die Tests für jede Architektur mit
der entpackten Distribution aus. Der Python-Test benötigt nur die
Standardbibliothek. Die PowerShell-Prüfung benötigt die freie Benutzersitzung.

```powershell
python.exe -B .\scripts\windows_checks\selection_fixtures.py $cli $inputs --check
.\scripts\windows_checks\Test-Desktop.ps1 -AppExe "$bin\PoorMansText.exe" -TestRoot $testRoot -SelectionFixtures $inputs
```

Die CLI vergleicht den vollständigen Import mit der Auswahl. So ist für
PDF, XLSX, PPTX und das kurze EPUB belegt, dass die ausgeschlossenen Texte
in der vollständigen Ausgabe tatsächlich vorkommen. Beim langen EPUB prüft
sie die 200 angezeigten von 1.000 Kapiteln, zwei nicht lesbare Kapitel,
die Abweisung des Bereichs 799–801 und die Quellreihenfolge einer
unsortierten Auswahl mit Wiederholung.

Die GUI-Prüfung bedient den Dateidialog, wählt alle und keine Einträge,
probiert ungültige Bereiche und konvertiert jede gültige Auswahl. Beim
langen EPUB prüft sie auch, ob über dem Zähler für fünf ausgewählte Kapitel
der Hinweis auf die begrenzte Übersicht sichtbar ist. Sie vergleicht
die SHA-256-Werte von Quelldatei, vollständigem Markdown und
EPUB-Bild mit der Mac-Referenz. Die sechs Ansichten ergeben pro
Architektur und Skalierung 24 Aufnahmen. Die Bildprüfung läuft für jede
Architektur separat mit einem eigenen Referenzordner.

```bash
python3 scripts/windows_checks/compare_views.py "$mac_images" "$win100" "$win125" "$win150" "$win200" --selection-only --require-exact
```

Für Teilläufe die vorhandenen Aufnahmeordner angeben. Ohne
`--require-exact` gibt das Programm auch für unvollständige Messreihen
Statistiken aus. Fehlende Kombinationen stehen unter `missing`. Pro
Aufnahme kontrolliert der Vergleich Position, Fokussierbarkeit und Kontrast
von sieben gemeinsamen Bedienelementen. Bei XLSX kommen Zellbereich und
Blattsichtbarkeit hinzu, bei den beiden Folienzuständen der Notizschalter.
Das ergibt 184 Bedienelemente pro Architektur und Skalierung.
