# Bauen, testen und installieren

Für Windows 11 beschreiben [Build und Abnahme](WINDOWS-BUILD.md) die beiden
Zielarchitekturen, das portable Paket und das benutzerbezogene Setup.
Der [Plattformvergleich](WINDOWS-PORT.md) trennt Prüfungen und offene Abweichungen.

Für den Linux-Entwicklungsbuild gelten [Build und Laufzeit](LINUX-BUILD.md).
Die folgenden Bundle-, Signatur- und Installationsschritte betreffen macOS.

## Lokaler Build

Vom Repo-Root:

```sh
./build.sh          # Release
./build.sh debug
swift test
```

`build.sh` ist ein dünner Wrapper für `scripts/build_app.sh`. Release-Builds sind
Universal Binaries für `arm64` und `x86_64`; Debug-Builds verwenden die lokale
Architektur. Ein erfolgreicher Lauf legt zwei gitignorierte Artefakte sichtbar
im Repo-Root ab:

- `Poor Man's Text.app`
- `poormans-text`

Das App-Bundle enthält die CLI unter `Contents/Resources/poormans-text`, die
Projektlizenz unter `Contents/Resources/LICENSE.txt` und das aus
`Assets/AppIcon.png` erzeugte App-Icon. `scripts/build_icon.sh` baut daraus das
vollständige ICNS-Größenset unter `.build/icon/` und komprimiert dessen
PNG-Daten [verlustfrei](MACOS-SIZE.md). Lokale Builds sind ad-hoc-signiert
und dürfen nicht nach `/Applications` kopiert werden.

Dazu kommt der Updater: `scripts/build_app.sh` kopiert das von SwiftPM
aufgelöste `Sparkle.framework` nach `Contents/Frameworks` und Sparkles Lizenz
nach `Contents/Resources/Sparkle-LICENSE.txt`. Ohne diesen Schritt startet die
App nicht, weil dyld Sparkle zur Laufzeit nur dort findet. Sparkles XPC-Dienste
werden entfernt: Poor Man's Text ist nicht sandboxed und braucht sie nicht.
Signiert wird über `scripts/sign_bundle.sh` — beim lokalen Build ad-hoc, beim
Release mit Developer ID, in beiden Fällen von innen nach außen (eingebettete
CLI, `Autoupdate`, `Updater.app`, Framework, zuletzt die App). Vor der
Signatur entfernt der Release-Build Debug- und lokale Symbole aus App und CLI.
Die passenden dSYMs liegen privat als `*.dSYM.tar.xz` unter
`release-symbols/<Version>/<UUIDs>/`, getrennt von App, Paket und Swift-Build-Cache.
Der Verzeichnisname neuer Universal-Archive enthält beide Slice-UUIDs, mit `+`
verbunden. Ältere Archive stehen unter ihrer ersten Slice-UUID.
Der Build prüft beim Anlegen und Wiederverwenden SHA-256 und alle Architektur-UUIDs.
Für die Absturzdiagnose das passende Archiv mit `tar -xJf <Archiv> -C <Zielordner>`
entpacken. `./build.sh debug` behält alle Symbole.
Den Veröffentlichungsweg des Update-Feeds steht in
[SPARKLE-RELEASE.md](SPARKLE-RELEASE.md).

## Architekturprüfungen ohne Rosetta-Nutzung des Produkts

Die beiden Universal-Slices lassen sich prüfen, ohne Intel-Code auszuführen:

```sh
lipo "Poor Man's Text.app/Contents/MacOS/PoorMansTextApp" -verify_arch arm64
lipo "Poor Man's Text.app/Contents/MacOS/PoorMansTextApp" -verify_arch x86_64
lipo "Poor Man's Text.app/Contents/Resources/poormans-text" -verify_arch arm64
lipo "Poor Man's Text.app/Contents/Resources/poormans-text" -verify_arch x86_64
```

Normale Laufzeittests auf Apple Silicon verwenden die native ARM-Version. Bei
einem gezielten CLI-Aufruf lässt sich das ausdrücklich festlegen:

```sh
/usr/bin/arch -arm64 "./Poor Man's Text.app/Contents/Resources/poormans-text" --formats --json
```

Die installierte App, ihre global verlinkte CLI und lokale Kopien mit derselben
Produkt-Bundle-ID dürfen nicht durch erzwungene Intel-Aufrufe getestet werden.
macOS speichert solche Läufe als Rosetta-Nutzung des Produkts. Dadurch kann eine
Warnung über eine künftig inkompatible Komponente entstehen, obwohl App und CLI
im normalen Betrieb nativ laufen. Der Zeitstempel der Warnung kann deutlich vor
dem Zeitpunkt liegen, an dem sie bemerkt wird.

Ein statischer Slice-Test beweist keine Intel-Laufzeitkompatibilität. Für deren
Prüfung einen echten Intel-Mac oder ein isoliertes Testsystem verwenden;
Rosetta-Test-Bundles brauchen dort eine eigene Test-Bundle-ID und einen eigenen
Pfad. Bei einer Intel-Warnung zuerst die tatsächlich ausgeführte Architektur und
die zugehörigen historischen Prozesse prüfen, bevor Produktcode geändert wird.

## App-Intents-Metadaten

Der App-Build verwendet ausdrücklich den SwiftBuild-Backend von SwiftPM. Er
benötigt eine Xcode-Toolchain mit diesem Backend und
`appintentsmetadataprocessor`. `scripts/build_app_intents.py` kompiliert die
echten AppSupport-Quellen ausdrücklich je Architektur in einem temporären
Bereich und erzeugt dabei `.swiftconstvalues`. Dadurch hängt der Schritt nicht
von wechselnden SwiftBuild-Nebenproduktpfaden ab. Die Protokolldatei wird mit
`-Xfrontend -const-gather-protocols-file -Xfrontend <Datei>` übergeben; dieser
Optionsname ist auch in Swift 6.3 vorhanden. Enum-Definitionen werden für den
Vergleich nach ihrem Typnamen geordnet; Parameter und Enum-Fälle behalten ihre
Reihenfolge. Bindestriche im Compiler-Paketnamen werden wie in SwiftPM ersetzt. Die Hilfsobjekte werden nicht
ausgeliefert. Das Skript verarbeitet die Werte mit Apples Werkzeug,
prüft die Konvertieraktion und vergleicht die Metadaten beider Architekturen.
Nur die Reihenfolge der zulässigen Eingabetypen wird dabei normalisiert.

`Contents/Resources/Metadata.appintents` wird vor der Signatur in das Bundle
übernommen. `scripts/verify_bundle.sh` verlangt beide Aktionen, ihre beiden
Dateiparameter, die acht Inhaltsauswahlparameter, die OCR-Methodenwahl, den DOCX-Änderungsmodus, die optionale Profilentität mit
Abfrage sowie beide App-Kurzbefehle. Die Profil-Aktion verlangt ein Profil und
Ja/Nein-Optionen mit dem Default `fromProfile` sowie den Fällen `enabled` und
`disabled`. Native Kurzbefehle initialisieren optionale Bool-Schalter trotzdem
mit `false`; die eigene Aktion verhindert deren unbeabsichtigten Vorrang. Die
bisherige Aktion und ihre Parameter bleiben für gespeicherte Abläufe kompatibel.
Adaptertests prüfen echte Ausgaben mit geerbten und ausdrücklich überschriebenen
Werten. Die native Prüfung muss zusätzlich eine frisch angelegte Profil-Aktion
mit unberührten Optionen und mit ausdrücklichem Aus prüfen.
Ein Build ohne diese Metadaten bricht ab,
statt eine in Kurzbefehle unsichtbare Aktion auszuliefern. Lokalisierungen liegen
in `Localizable.strings` und `AppShortcuts.strings` für Englisch und Deutsch.
Die Systemintegration muss zusätzlich mit dem notarisiert installierten Bundle
in Kurzbefehle geprüft werden; Metadaten allein beweisen keine Ausführung.
Zeigt Kurzbefehle nach einem Update noch alte Parameter, die installierte App
einmal starten und Kurzbefehle neu öffnen. Für die Abnahme eine aktuelle Aktion
aus der Aktionsbibliothek und lokale Datei-/Ordnerauswahl verwenden.

## Schneller Developer-ID-Test

```sh
./install.sh --no-notarize
```

Dieser Modus baut Release, signiert App und eingebettete CLI mit Developer ID,
Hardened Runtime und Zeitstempel und prüft das Bundle. Er belässt alles im
Repo-Root und verändert weder `/Applications` noch einen globalen CLI-Pfad.

## Vollständige Installation

Voraussetzungen sind ein Developer-ID-Application-Zertifikat und ein lokales
`notarytool`-Keychain-Profil. Der Profilname kann nur für den aktuellen Clone
gespeichert oder pro Lauf übergeben werden:

```sh
git config --local poormansText.notaryProfile <profil>
./install.sh

NOTARY_PROFILE=<profil> ./install.sh
```

Credentials bleiben im Schlüsselbund. Fehlt das Profil, kann das Skript es in
einer interaktiven lokalen Terminalsitzung über `notarytool store-credentials`
einrichten; das App-Passwort wird nie als Argument oder Datei verarbeitet.

`./install.sh` führt in dieser Reihenfolge aus:

1. Release-Build mit eingebetteter CLI.
2. Developer-ID-Signatur von innen nach außen, Hardened Runtime und Zeitstempel.
3. ZIP-Einreichung bei Apple mit `notarytool --wait`.
4. Ticket stapeln; Codesign, Stapler und Gatekeeper prüfen.
5. Die App nach `/Applications/Poor Man's Text.app` kopieren und erneut prüfen.
6. `poormans-text` im Terminalpfad auf die exakt gleiche eingebettete CLI
   verlinken und die Versionsgleichheit prüfen.

Dieser Lauf erzeugt **kein** DMG. Der Root-Wrapper ruft `scripts/install.sh` mit
`--no-dmg` auf; das Distributionspaket baut `./release.sh` (siehe unten). Für ein
vollständiges Release gibt es `./install.sh --with-dmg` — ein Lauf, der beides
aus demselben signierten Bundle erzeugt.

Das CLI-Verzeichnis ermittelt der Installer selbst: Liegt bereits ein
`poormans-text` im `PATH`, gewinnt dessen Verzeichnis — sonst entstünde eine
zweite Kopie, die von der älteren verschattet würde. Sonst nimmt er das erste
Homebrew-`bin` im `PATH` (`/opt/homebrew/bin`, auf Intel `/usr/local/bin`) und
andernfalls `/usr/local/bin`.

Ein fremdes vorhandenes App- oder CLI-Ziel wird nicht überschrieben. Ist das
Zielverzeichnis nicht beschreibbar, fordert der Installer im Terminal
Administratorrechte an. Ein anderes absolutes Ziel kann für kontrollierte Tests
über `CLI_INSTALL_DIR` gesetzt werden; es muss im aktuellen `PATH` liegen.

Beim atomaren Austausch bleibt die bisherige App bis zur erfolgreichen
Endprüfung an einem eindeutigen Stage-Pfad erhalten. Schlägt auch der Rücktausch
fehl, löscht der Cleanup diesen Rettungspfad nicht, meldet ihn ausdrücklich und
beendet den Lauf mit einem Fehlerstatus.

Ändert dieses Backup während der Endprüfung unerwartet seine Identität, bleibt
das bereits validierte neue Bundle samt CLI installiert. Der verdächtige
Rettungspfad wird weder zurückgetauscht noch gelöscht; der Installer meldet beide
Pfade und endet mit Exit 73.

Im kombinierten Lauf markiert der letzte atomare Move des DMG ein vollständig
veröffentlichtes Release-Paar. Trifft danach ein Signal ein, übernimmt der
Cleanup die bereits geprüfte Installation, statt sie zurückzurollen. Vor diesem
Marker werden Installation und eine erst teilweise sichtbare Prüfsumme weiterhin
vollständig zurückgenommen. Vor App-Tausch, Erstinstallations-Move und CLI-Link
setzt der Installer einen Übergangszustand und merkt die Geräte-/Inode-Identitäten;
der Cleanup erkennt damit auch ein Signal zwischen Dateisystemaufruf und
Shell-Zuweisung. Nach dem DMG-Move müssen DMG und Prüfsumme noch einmal exakt den
gemerkten Identitäten entsprechen. Bei einer Abweichung werden nur eigene,
identitätsgeprüfte Artefakte entfernt; ersetzte Dateien bleiben unangetastet und
die Installation wird zurückgerollt.

## Distributionspaket

```sh
./release.sh
```

`./release.sh` teilt sich mit `./install.sh` Build, Signatur, App-Notarisierung
und Zielprüfung (Schritte 1 bis 4) und schließt statt der Installation so ab:

5. Signiertes DMG mit der gestapelten App und einem `/Applications`-Link bauen.
6. DMG separat notarisieren, stapeln, per Gatekeeper prüfen, headless mounten und
   eine SHA-256-Datei erzeugen.

Ergebnis sind `dist/Poor-Mans-Text-<Version>.dmg` und
`dist/Poor-Mans-Text-<Version>.dmg.sha256`; `/Applications` bleibt
unberührt. Existiert das Paar dieser Version schon, bricht der Lauf mit Exit 73
ab. Nach manueller Installation aus dem DMG lässt sich der CLI-Link
unter **Formate und Werkzeuge** einrichten.

## Vollständiges Release in einem Lauf

```sh
./install.sh --with-dmg
```

Beide Wege gehen über dasselbe `scripts/install.sh`, das die Root-Wrapper mit
`--no-dmg` beziehungsweise `--no-install` ansteuern. `--with-dmg` hebt die
Vorgabe des Installations-Wrappers wieder auf, sodass ein einziger Lauf baut,
signiert, notarisiert, das DMG samt Checksumme erzeugt **und** installiert.

Das ist bewusst der einzige Weg zu einem vollständigen Release, denn
`scripts/verify_release.sh` verlangt alle Artefakte auf einmal und vergleicht die
CodeDirectory-Hashes von Repo-App, installierter App und der App im DMG. Zwei
getrennte Läufe (`./release.sh`, danach `./install.sh`) bauen, signieren und
notarisieren zweimal und überschreiben dabei jeweils die App im Repo-Root; die
drei Kopien stammen dann nicht aus demselben signierten Bundle und der Vergleich
scheitert zu Recht. `./release.sh` allein bleibt richtig, wenn nur ein DMG
gebraucht wird, `./install.sh` allein, wenn nur installiert werden soll.

Die Auswertung der Betriebsarten steht in `scripts/install_modes.sh`, damit sie
ohne Build, Signatur und Notarisierung testbar ist
(`Tests/PoorMansTextCoreTests/InstallModeTests.swift`). Mit `--no-notarize` endet
jeder Lauf weiterhin nach Build und Signatur: ohne Ticket entsteht kein DMG, und
`/Applications` bleibt unberührt.

## Verifikation

Vor einem Release mindestens:

```sh
swift test
./build.sh
scripts/verify_bundle.sh "Poor Man's Text.app"
```

Zusätzlich je ein echtes RTF, RTFD, DOCX, ODT, DOC, ODS, XLSX und XLS über die
gebaute Root-CLI konvertieren, vorhandene Bilder per Hash vergleichen und die App
als Bundle ohne Fokuswechsel starten. DOCX und ODT müssen aus einem anderen
Erzeuger als die Unit-Testdatei stammen; DOC wird wegen möglicher
Systemimportverluste zusätzlich inhaltlich gegen `textutil -convert txt`
geprüft. ODS und XLS werden gegeneinander auf dieselben Zellwerte geprüft; XLSX
zusätzlich gegen einen unabhängigen Pandoc-Lauf. ODM braucht für den Reallauf
mindestens zwei lokale ODT-Teildokumente in verschiedenen Unterverzeichnissen.
Für einen installierten Build und das DMG müssen `stapler`, `spctl`, `codesign`
und `hdiutil verify` am tatsächlichen Ziel erfolgreich sein; ein grüner
SwiftPM-Build allein genügt nicht.

Nach Commit, annotiertem Release-Tag und vollständiger Notarisierung prüft
`scripts/verify_release.sh <Version>` zusätzlich einen sauberen Git-Stand, die
Tag- und Versionsgleichheit, Universal Binaries, beide App-Kopien, DMG und
SHA-256-Datei. Der öffentliche Ablauf steht in
[GITHUB-RELEASE.md](GITHUB-RELEASE.md).

## App-Optionen headless prüfen

`swift test --filter AppOptionsTests` prüft gespeicherte Optionen und Requests,
einen realen temporären CSV-Import als Textbundle mit unabhängig gezählten
Zellwerten, unveränderte Quellen und Altausgaben, Wiederholung nur fehlgeschlagener
Eingaben, stabile Ergebnisreihenfolge, gespiegelte Unterordner sowie die begrenzte
UTF-8-Vorschau und das sofortige Zurückweisen einer FIFO-Datei.
App-Modelltests verwenden eigene flüchtige Einstellungen und eine eigene
Zwischenablage; sie verändern keine Benutzerpräferenzen.
`./build.sh debug` kopiert `App/en.lproj` und `App/de.lproj` in das lokale Bundle.
Diese Prüfungen belegen Modell und Bundle, keine visuelle Bedienprüfung.

`ClipboardImportTests` verwendet eigene benannte Zwischenablagen und echte
temporäre Klartext-, RTF-, RTFD- und HTML-Dateien. Die Prüfungen belegen Formatvorrang,
ausdrückliches Lesen verzögert angebotener Daten, Listen/Links, unveränderte
Quell- und Assetbytes, Vorschau, getrennte temporäre und dauerhafte Ergebnisse,
Zielschutz, Abbruch, fehlendes Pandoc und Aufräumen beim normalen Beenden.
`ClipboardImageTests` ergänzt Bildbytes in sieben Formaten, OCR/strukturierte
Erkennung, Orientierung, Alpha, Retina-Pixel, große Abmessungen, eingefrorene
Profile, reine Textausgabe und verzögert angebotene Daten.
`ServicesProviderTests` erhält die vorhandenen Dienste und prüft denselben Weg.
Die native Abnahme ergänzt echtes ⌘V, bearbeitbare Textfelder, leere/reine
Textzwischenablagen, Vorschau, Abbruch, Sichern und die dauerhaft auflösbaren
Assetverweise am notarisiert installierten Bundle. Verhalten und Grenzen stehen
in [CLIPBOARD-IMPORT.md](CLIPBOARD-IMPORT.md).

## Fenster und Bedienungshilfen unter macOS

`scripts/windows_checks/capture_macos.sh` kann neben dem historischen
Vergleichsstand auch den aktuellen Quellbaum prüfen. Im temporären
Arbeitsverzeichnis ein neues Ausgabeziel wählen. Die Probe benötigt
Bildschirmaufnahme und Bedienungshilfen für den aufrufenden Prozess.

```sh
export AGENT_WORK="$(mktemp -d)"
python3 scripts/windows_checks/selection_fixtures.py ./poormans-text "$AGENT_WORK/selection"
PMT_CAPTURE_CURRENT=1 PMT_CAPTURE_ALL=1 bash scripts/windows_checks/capture_macos.sh \
  "$AGENT_WORK/views" "$AGENT_WORK/selection"
```

Der Hilfsprozess öffnet die echten Ansichten ohne Aktivierung mit eigener
Bundle-Kennung, Testdokumenten und flüchtigen Einstellungen. Ein zweiter
Prozess prüft die Fensterstruktur, Sichtbarkeit der zentralen Bedienelemente
und die Navigation zu den Optionen über die Bedienungshilfen. Die Aufnahmen
decken Deutsch und Englisch im hellen und dunklen Modus ab.
`PMT_ONLY_VARIANT=de-light` begrenzt den Lauf auf eine Variante.

## Abbruch und Zeitlimits headless prüfen

`ConversionCancellationTests`, `CLICancellationTests` und die PDF-Adaptertests
prüfen Abbruch an der Veröffentlichungsgrenze, nach einer fertigen Batch-Datei
und an einer echten PDF-Seite. Temporäre CSV-/RTFD-/PDF-Quellen werden vor und
nach dem Lauf unabhängig verglichen; Ergebnis- und Arbeitsordner des abgebrochenen
Dokuments dürfen nicht zurückbleiben. Prozessprüfungen haben eigene Fristen und
beenden nur ihre aufgezeichneten Prozesse, falls die getestete Beendigung ausfällt.
Die CLI-Signaltests verlangen Exit 130 für SIGINT und SIGTERM, die Timeoutprüfung
Exit 124 und eine dennoch gelungene nachfolgende CSV-Eingabe.

## Paket- und Speicherprüfung

`ZIPPackageReaderTests` prüft die Bindung an die private Kopie nach Quell- und
Symlink-Austausch, die Vollprüfung auch ungelesener Medieneinträge und das
Aufräumen kurzlebiger Leser. Die vorhandenen ZIP-, XLS-, XLSX-, ODS- und
ODM-Tests bleiben unveränderte Verhaltensprüfungen der Sicherheitsgrenzen.
`ZIPBoundedInspectionTests` prüft zusätzlich widersprüchliche Schlussblöcke
gegen die tatsächlichen Sichten von Python und Info-ZIP, reguläre Zusatzblöcke,
Lücken, Deflate-Restbytes sowie die Deskriptorbindung nach Quellaustausch und
Kürzung. `scripts/benchmark_zip_detection.py` vergleicht die isolierte Erkennung
mit einer Git-Basis an identischen temporären ODT-Paketen und kontrolliert
Metadaten sowie Quellenhashes. Große Nutzlasten werden dabei nicht entpackt;
die vollständige Inhaltsprüfung bleibt Aufgabe des Konvertierungswegs.
Für eine reproduzierbare Release-Messung mit vollständigem Inhaltsvergleich
siehe [PERFORMANCE.md](PERFORMANCE.md) und `scripts/benchmark_packages.py`.

## Kompatibilitätsblöcke und Notebook-Ressourcen

`PresentationNotebookTests` erzeugt PPTX- und Notebook-Dateien temporär und
konvertiert sie über `DocumentConverter`. Die Prüfungen zählen ausgewählte
Folieninhalte, verwerfen nicht unterstützte Alternativen und prüfen auch lokal
neu gebundene XML-Präfixe. Notebook-Tests prüfen vollständige Bildziele mit
Leerzeichen, ausgeglichenen Klammern und Escapes, unveränderte Codebeispiele
sowie Zeilengrenzen in Tracebacks bei weiterhin verbundenen Quelltextfragmenten.
`PDFQualityTests.testInheritedPageResourcesDetectScanCandidates` erzeugt zwei
PDFs mit gleichem digitalen Kopf und Bild, einmal mit direkten und einmal mit
geerbten Ressourcen. Beide müssen die automatische OCR auslösen. Alle drei
Dokumenttypen werden zusätzlich auf unveränderte Quelldateien geprüft.

## Bild-Deskriptor und gemeinsame Tabellenbudgets

`VerifiedImageSourceTests` prüft Pfadaustausch gegen reguläre Datei/FIFO,
nicht reguläre Quellen, Größenüberschreitung, Kürzung/Wachstum und gleich große
Änderungen. ImageIO sieht einen eigenen Snapshot aus dem gehaltenen Deskriptor,
auf APFS per Clone und sonst über den begrenzten Staging-Puffer. Tests prüfen
beide Kopierwege sowie die Deskriptorfreigabe. `ImageAdapterTests` ergänzt echte
PNG-/TIFF-Fixtures, OCR, Verkleinerung und bytegleiche Originalassets.

`SpreadsheetBudgetTests` prüft die gemeinsamen Grenzen bei und über der
gewählten Zeilen-/Zell-/Spaltengrenze, über mehrere Blätter, mit aufgefüllten
Leerzellen und in beiden Rendering-Stilen. Parserprüfungen bleiben frühzeitig
aktiv; Link-Scan-, XML-, Text- und Ausgabebudgets sind zusätzliche Grenzen.

`ContentSelectionTests` und `SourceIdentityBindingTests` prüfen echte temporäre
PDF-/XLSX-/XLS-/ODS-/PPTX-/ODP-/EPUB-Eingaben, ursprüngliche Indizes,
Kurzbefehle-Parameter, fehlende Auswahlübertragung, Abbruch und Quellenwechsel.
Die verbindliche Quellenbindung wird auch ohne Bericht/Mapping geprüft. GUI-
Auswahl und Kurzbefehle benötigen zusätzlich einen echten Lauf am notarisierten
Bundle; Metadaten und Modelltests ersetzen diese Abnahme nicht.

`CollectionOutputTests` verwendet echte MIME-Nachrichten in einem temporären
ZIP-Testcontainer, einschließlich gleicher Titel/Assetnamen, Unicode, Bildern
und Anhängen. Der Testadapter dient ausschließlich der gemeinsamen Ausgabe;
er registriert kein öffentliches Eingabeformat. Beide Layouts, Frontmatter,
Datei-/Quellenbelege, endgültige Bereiche, Abbruch und Zielkollision werden
geprüft. Unsichere, fehlende, nicht gemeldete und übergroße Ergebnisse dürfen
keine Sammlung veröffentlichen. CLI-Prüfungen erhalten die bestehenden
Einzeldateifelder und prüfen die additive Dokumentliste.

Reguläre MBOX-Dateien verwenden `MBOXReader`, `MBOXAdapter`, die vorhandene
MIME-/Mail-Engine und den gemeinsamen Sammlungsvertrag. Varianten, Ressourcen-
und Fehlergrenzen stehen in [MBOX.md](MBOX.md). `MBOXReaderTests` prüfen reale
Dateien, Körper-/Headerbestand, Anhangsbytes, Zeilenenden und atomaren Abbruch.

`ENEXReader`, `ENEXXML`, `ENMLConverter` und `ENEXAdapter` lesen begrenzte
Notizexporte über denselben Sammlungsvertrag. `ENEXReaderTests` und
`ENEXConversionTests` prüfen XML-Grenzen, Metadaten, statische Aufgaben,
verschlüsselte/wörtliche Inhalte und atomare Ausgabe; [ENEX.md](ENEX.md)
beschreibt unterstützte Varianten und offene Ressourcen-/Linkgrenzen.

`ENEXResources` prüft und übernimmt Originalressourcen mit getrennten Ordinalpfaden;
`ENEXNoteLinks` löst ausschließlich eindeutige explizite Identitäten auf.
`ENEXResourceTests` decken Raster-/PDF-/Binärbytes, Dubletten, gefährliche Namen,
Quellreferenzen, Identitätskonflikte, Budgets und atomaren Abbruch ab.

`AppCollectionTests` prüft beide MBOX-Formen, Nachrichtenauswahl, Kopieren,
Vorschau, Dienst und Intent-Ausgabe. `MBOXReaderTests` ergänzt Paketgrenzen,
Deskriptorbindung und den ausdrücklich benannten Postfachhash. Native Finder-/
Kurzbefehle-Läufe und eine Sichtprüfung bleiben zusätzlich erforderlich.

Die Systemdienste brauchen einen expliziten `NSPortName` passend zum App-Namen
und `NSRequiredContext` (hier ein leeres Dictionary). Ohne den Kontext kann macOS
den Dienst registrieren, ohne ihn im Finder-Menü anzubieten. Siehe Apples
[Services Properties](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/SysServices/Articles/properties.html).
Die native Prüfung muss den Menüeintrag mit einer markierten Datei und einem
Apple-Mail-Export tatsächlich ausführen; ein Aufruf des Dienstanbieters im Unit-Test
belegt die Registrierung allein nicht.
Die App aktualisiert den macOS-Dienstkatalog nach dem Registrieren des Anbieters,
damit geänderte Definitionen nach einem App-Tausch ohne neue Anmeldung verfügbar
werden.
