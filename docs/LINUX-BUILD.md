# Linux-Installation und Build

Die GTK-App und die CLI für Linux x86-64 stehen im
[GitHub-Release](https://github.com/DanielMuellerIR/poormans_text/releases/latest) als Debian-Paket, Arch-Paket
und portable TAR- und ZIP-Archive bereit. Die Paket- und Desktop-Abläufe
wurden auf Linux Mint 22.2 unter Cinnamon/X11 und auf CachyOS unter KDE/Wayland
geprüft. Mint und Ubuntu benötigen glibc 2.39 oder neuer. Bei den portablen
Archiven gelten dieselben Systemvoraussetzungen für die enthaltene Laufzeit.

Linux und macOS nutzen denselben Konvertierungskern und dieselben JSON-Masken
für Belege mit eingebettetem PDF-Text. Unter Linux liest Poppler die PDFs,
qpdf prüft Seitengeometrie und Verschlüsselung, und Tesseract übernimmt
Standard-OCR. Strukturierte OCR ist mit einer separaten Offline-Laufzeit
verfügbar. Die folgenden Abschnitte nennen die Abhängigkeiten und Grenzen.

## Pakete installieren

Prüfe den Download mit seiner `.sha256`-Datei. Installiere das DEB mit
`sudo apt install ./<Datei>.deb` oder das Arch-Paket mit
`sudo pacman -U ./<Datei>.pkg.tar.zst`. APT installiert üblicherweise die
empfohlenen Werkzeuge für Pandoc- und PDF-Import mit. Unter Arch und bei den
portablen Archiven müssen die in der Tabelle unter **Laufzeit und Grenzen**
genannten Pakete passend zu den benötigten Formaten vorhanden sein.

Die installierte App erscheint als **Poor Man’s Text** im Anwendungsmenü.
Aus einem entpackten Archiv startet sie über `usr/bin/poormans-text-app`.
Die CLI liegt im selben Verzeichnis. Für ein Upgrade das neuere Paket über
den Paketmanager installieren. Zum Entfernen `sudo apt remove poormans-text`
oder `sudo pacman -R poormans-text` ausführen. Portable Kopien lassen sich
durch Entfernen des entpackten Programmordners deinstallieren.

## Lokal bauen

Benötigt werden Swift 6.2 oder neuer, Python 3 sowie die Entwicklungsbibliotheken
für zlib und libpng. Alternativ lässt sich ausdrücklich ein vorhandenes lokales
Docker-Buildimage wählen:

```sh
docker build -t pmt-linux-builder -f scripts/LinuxBuild.Dockerfile .
PMT_LINUX_BUILD_IMAGE=pmt-linux-builder ./build.sh debug
```

Ohne `PMT_LINUX_BUILD_IMAGE` verwendet `./build.sh` die native Swift-Installation.
Das Skript lädt kein Dockerimage automatisch herunter. SwiftPM-Abhängigkeiten
werden beim ersten Build aufgelöst; danach kann mit vorhandenem Cache offline
gebaut werden. Die Konvertierung selbst lädt keine Werkzeuge oder Inhalte nach.

Hinweis zur Linux-Toolchain: Swift 6.4.2 reichte beim Linux-Build `-static-stdlib`
an Clang weiter und brach dort ab; für CI und Paketbau bleibt deshalb die geprüfte
Version Swift 6.2.1 festgelegt.

Der Build erzeugt nur lokale Artefakte: den Launcher `poormans-text` im Repo-Root
und sein Paket unter `.build/linux-runtime`. Darin liegen die echte CLI und der
Prozessguard nebeneinander. Swift-Laufzeitbibliotheken sowie benötigte XML-/ICU-
und Bildbibliotheken werden für den Start ohne Swift-SDK mitgeliefert.
glibc und der ELF-Loader bleiben Systemabhängigkeiten.
Der Paketbau legt vorhandene Hinweise zur Swift-Laufzeit, zu mitgelieferten
Systembibliotheken sowie zu Swift Crypto und Swift ASN.1 unter `licenses` ab.
Beim Erstellen der vier Distributionspakete ergänzt der Paketbau auch mit
`--no-build` die [Lizenztexte zu Swift Markdown und swift-cmark](../App/Markdown-LICENSES.txt).
Sie liegen im Paket unter `usr/lib/poormans-text/licenses/Markdown-LICENSES.txt`.
Bei einem Versionswechsel die Texte mit den in `Package.linux.resolved`
festgelegten Quellen vergleichen und bei Änderungen die SHA-256-Prüfsumme
in [package_linux.py](../scripts/package_linux.py) aktualisieren.
[Weitere Drittanbieterhinweise](../THIRD-PARTY-NOTICES.md)
Die [Paketprüfung zur Veröffentlichung](releases/0.41.24-verification.md)
belegt isolierte Installations- und Paketläufe. Die
öffentliche Modellverteilung benötigt weiterhin eine eigene Lizenzfreigabe.

Linux verwendet `Package.linux.resolved` und eine temporäre Quellkopie außerhalb
des Repositories. Der Mac-Lockfile `Package.resolved` wird dadurch nicht verändert.
Native und Docker-Buildcaches bleiben getrennt. Vorherige Laufzeiten/GUI-Artefakte
bleiben nach einem erfolgreichen Austausch als `linux-runtime-old-*` beziehungsweise
`ui-old-*` erhalten. Fehlgeschlagene UUID-Stages werden ebenfalls erhalten statt
unbekannte nachträgliche Inhalte zu löschen. Sie dürfen nach eigener Prüfung
gezielt entfernt werden; der Build führt keine pauschale Bereinigung aus.

Die gemeinsamen und Linux-spezifischen Unit-Tests lassen sich in einer isolierten
Quellkopie mit `swift test --jobs 6` ausführen. Für die RTF- und RTFD-Tests
muss `pandoc` bereits über `PATH` erreichbar sein. Für PDF-Belege sind außer
Poppler auch die Python-Anbindung und `/usr/bin/qpdf` nötig. Die
[Paketliste](#laufzeit-und-grenzen) nennt die Abhängigkeiten je Distribution.
Für den Produktprüflauf kannst du den Pandoc-Pfad direkt angeben.

```sh
python3 scripts/linux_checks/verify_product.py ./poormans-text --pandoc /pfad/zu/pandoc
```

Der Prüflauf erzeugt seine Dokumente temporär und räumt sie selbst auf.

Sandboxabhängige Bubblewrap-Tests können in einem unprivilegierten
Linux-Buildcontainer am verweigerten `/proc`-Mount scheitern; das gebaute
Test-Binary für diese Prüfungen nativ auf einem Linux-Host mit erlaubten
Namespaces ausführen.

## GTK-Oberfläche aus dem Quellcode bauen

Die Oberfläche ist ein dünner Rust-/GTK-Adapter derselben lokalen CLI. Sie bietet
Datei-/Ordnerauswahl, mehrere Quellen, Optionen, sichere Textvorschau,
Fortschritt/Abbruch, Diagnosen, Assets, Clipboardformate und CLI-Profile.
PDF-Seiten und Bildframes lassen sich passiv neben verifizierten UTF8-Referenzen
vergleichen; Anpassen und 25–400 % manueller Zoom verwenden dieselben begrenzten
Vorschaupixel ohne neue Konvertierung. Clipboardoriginale liegen bis 64 MiB in versiegelten memfds; die
gebundene private Quelle ist für Konvertierung, Profile und Vergleich dieselbe.
Der gesamte private /dev-Baum ist für die äußere CLI schreibgeschützt.
Die Vorschau führt weder HTML noch Links aus. Allgemeine GUI-Einstellungen und Fensterzustand werden über das mitgelieferte
GSettings-Schema gespeichert; Dokumentpfade und dokumentbezogene Auswahlen bleiben
auf die Sitzung begrenzt. Profile können bewusst gespeichert werden. Dies ist eine Entwicklungsvorschau, keine vollständige Desktopabnahme.

Für den nativen Bau sind Rust ab 1.92, GTK 4 ab 4.12 und dessen
Entwicklungsbibliotheken nötig. Der qualifizierte Ubuntu-24.04-Bau verwendet
eine gepinnte Rust-Toolchain; er vermeidet neuere Host-glibc-Abhängigkeiten:

```sh
# Einmalig die gelockten öffentlichen Crates bewusst bereitstellen:
cargo fetch --locked
# Einmalig das lokale GUI-Buildimage erstellen:
docker build -t pmt-linux-gui-builder -f scripts/LinuxGUIBuild.Dockerfile .
PMT_LINUX_BUILD_IMAGE=pmt-linux-builder PMT_LINUX_GUI_BUILD_IMAGE=pmt-linux-gui-builder ./build.sh --with-gui release
./linux/run.sh
./release.sh --no-build --with-gui
```

Der eigentliche Cargo-Bau läuft immer `--locked --offline`; Container ziehen
keine Images automatisch nach. Native und Ubuntu-Targets sind getrennt.
Die Registrydaten werden ohne Cargo-Credentials oder Konfiguration in den
lokalen Buildcache übernommen; `PMT_CARGO_HOME` kann einen ausdrücklich
bereitgestellten Cache wählen. Pakete weisen jedes ELF oberhalb glibc 2.39 ab.

GTK benutzt die Systembibliotheken. Nur der CLI-Kindprozess erhält die
mitgelieferte Swift-Bibliothekssuche; sie wird nicht in den GTK-Prozess injiziert.
Die Oberfläche wird durch einen eigenen PID-/Netznamespace beaufsichtigt:
Ohne bestätigten namespace-pidfd startet die CLI nicht. Der Prozessbaum ist vor
der Abschlussmeldung beendet. Unter `ui/THIRD-PARTY-NOTICES.txt` stehen die
unveränderten Lizenztexte und Copyright-Hinweise der gelockten Rust-Crates
samt Hashindex, die Hinweise der tatsächlich verwendeten Rust-Toolchain und
die SIL Open Font License 1.1 der eingebetteten Schriftfamilien Geist und
Geist Mono 1.10.0 von Vercel.
GTK und seine GNOME-Systembibliotheken bleiben separat lizenzierte Abhängigkeiten.

GUI-Pakete ergänzen `poormans-text-app` und eine `.desktop`-Datei; sie setzen
keine Dateityp-Standardzuordnungen. Mit `--cli-only` bleiben die neuen Linux-Wrapper unabhängig von GTK nutzbar.
`./install.sh` delegiert unter Linux an den unten beschriebenen nativen Installer.

### GTK und die Verbindung zur CLI prüfen

Nach einem lokalen Build mit GUI startet `./linux/test.sh` die Tests des
Rust-Workspace und die zusätzlichen Tests mit echter CLI und Prozesswächter.
Dafür müssen die in `Cargo.lock` festgelegten Pakete im lokalen Cache liegen.
Die Integrationstests brauchen einen Linux-Host mit erlaubten Benutzer-,
Mount- und PID-Namespaces.

Für die Bedienproben brauchst du zusätzlich Xvfb, D-Bus und Python mit
Pillow. Wähle einen neuen, privaten Testordner mit kurzem absolutem Pfad.
D-Bus ergänzt unterhalb von `session-runtime` einen eigenen Socketnamen.
Wird der gesamte Pfad zu lang, scheitert der Sitzungsstart schon vor GTK.

```sh
testdir=$(mktemp -d "${XDG_RUNTIME_DIR:?}/pmt.XXXXXXXX") || exit 1
PMT_ISOLATED_DISPLAY=1 PMT_UI_TEST_ROOT="$testdir" \
  xvfb-run -a ./linux/test.sh
```

Der erste Selbsttest prüft unter anderem die Übergabe weiterer Dateien an
das laufende Fenster, unveränderte Quellen und die Bereinigung nach einem
Abbruch. Der zweite prüft die Zwischenablage und das Laden, Exportieren und
Importieren von Profilen. Beide laufen in der privaten Xvfb-Anzeige. Die
Testdaten in `$testdir` kannst du nach dem Lauf entfernen.

Die Selbsttests ersetzen keine Prüfung mit aktivem Bildschirmleser oder
AT-SPI. Verwende dafür eine separate Sitzung mit aktivierten Bedienungshilfen
und eigenem D-Bus. Prüfe insbesondere die folgenden Abläufe in beiden Sprachen.

1. Wähle zwei Quelldateien und belege eines der Ziele mit einem vorhandenen
   Ordner. Prüfe den Stapel. Die Vorschau muss einen freien Namen anbieten,
   ohne das Ziel oder die Quellen zu verändern.
2. Erzeuge eine Liste mit Erfolg und Zielkonflikt. Prüfe bei 780 × 690 und
   1.100 × 800 Pixeln, ob die Aktionen erreichbar sind. Suche das Eingabefeld
   über den Namen „Ergebnisse suchen“ bzw. „Search results“. Filtere die
   Liste, leere den Filter und wähle beide Einträge mit Strg+A aus.
3. Übernimm eine PDF-Seitenauswahl und merke den Auftrag vor. Lies die
   Bedienelemente der Warteschlange sofort über AT-SPI aus. Schließe die
   Liste mit Escape und öffne sie mehrmals erneut. Der Fokus soll zum
   Auslöser zurückkehren und der Auftrag bis zum Entfernen erhalten bleiben.
   Öffne und schließe auch die Optionen wiederholt. Prüfe, ob Änderungen
   erhalten bleiben und ob AT-SPI die sichtbaren Fenster weiter abfragen kann.

## Build-, Paket- und Signaturskripte

Die expliziten Linux-Einstiege bauen standardmäßig CLI und GTK-Oberfläche:

| Skript | Wirkung |
| --- | --- |
| `./build-linux.sh [debug|release]` | Nur lokale Laufzeit bauen; keine Installation. |
| `./release-linux.sh` | Bauen und DEB, Arch-Paket, Tar-Zstandard und ZIP erzeugen. |
| `./sign-linux.sh DATEI --key FINGERPRINT` | Vorhandenes Artefakt mit einer separaten OpenPGP-Signatur `.sig` versehen. |
| `./verify-linux-release.sh DATEI --keyring SCHLÜSSELRING --fingerprint FINGERPRINT` | Signatur gegen einen expliziten öffentlichen Schlüssel und vollständigen Fingerprint prüfen. |
| `./install-linux.sh` | Ein natives Paket bauen und über apt beziehungsweise pacman installieren. |

`build-linux.sh`, `release-linux.sh` und `install-linux.sh` akzeptieren `--cli-only`.
Die älteren Linux-Einstiege `build.sh` und `release.sh` behalten ihren CLI-Standard;
dort aktiviert `--with-gui` die Oberfläche. Die macOS-Abläufe bleiben unverändert.
DMG und Apple-Notarisierung gehören ausschließlich zu macOS. Unter Linux dienen
ZIP und Tar als portable Archive; DEB und `.pkg.tar.zst` sind native Pakete.

```sh
PMT_LINUX_BUILD_IMAGE=pmt-linux-builder PMT_LINUX_GUI_BUILD_IMAGE=pmt-linux-gui-builder ./build-linux.sh release
# Vorhandene qualifizierte Laufzeit paketieren, ohne erneut zu bauen:
./release-linux.sh --no-build --format all --output-directory .build/meine-linux-pakete
# Alternativ einzelne Formate: deb, arch, tar oder zip.
```

Jedes Paket erhält eine SHA-256-Datei. Vorhandene Ausgaben werden nicht
überschrieben; bei Kollision ist ein neues Ausgabeverzeichnis zu wählen.
Optionale Modelllaufzeiten werden separat bereitgestellt und bleiben außerhalb
der Basispakete. Portable Archive mit `tar --zstd -xf DATEI` beziehungsweise
`unzip DATEI` entpacken; anschließend `usr/bin/poormans-text` oder
`usr/bin/poormans-text-app` starten. Das Entpackwerkzeug muss Unix-Ausführungsrechte
wiederherstellen; Python `zipfile.extractall` tut dies nicht automatisch.

Signieren ist optional und benötigt GnuPG sowie einen bereits eingerichteten
eigenen Signierschlüssel. Es gibt keinen eingebauten Schlüssel und keine
Verwendung des Apple-/Sparkle-Schlüssels. Der vollständige öffentliche Fingerprint
wird bewusst angegeben; die private Schlüsselverwaltung bleibt bei GnuPG und
seinem Agenten. Zum Prüfen genügt `gpgv` mit einem exportierten öffentlichen
Schlüsselring. Den erwarteten Fingerprint über einen vertrauenswürdigen Weg prüfen.

```sh
# PMT_SIGNING_KEY enthält den vollständigen eigenen öffentlichen Fingerprint.
./release-linux.sh --no-build --format zip --output-directory .build/signierte-linux-pakete --sign-key "$PMT_SIGNING_KEY"
# Alternativ ein vorhandenes Paket signieren:
./sign-linux.sh /pfad/paket.zip --key "$PMT_SIGNING_KEY"
gpg --export "$PMT_SIGNING_KEY" > /pfad/pmt-release-key.gpg
./verify-linux-release.sh /pfad/paket.zip --keyring /pfad/pmt-release-key.gpg --fingerprint "$PMT_SIGNING_KEY"
```

Die `.sig` authentifiziert die Paketbytes. Eine reine Prüfsumme ersetzt diese
Signaturprüfung nicht. apt prüft eine danebenliegende `.sig` bei lokalen DEBs
nicht automatisch. Der Installer kann diese Prüfung vor dem Aufruf des
Paketmanagers ausdrücklich durchführen:

```sh
./install-linux.sh --package /pfad/paket.deb --keyring /pfad/pmt-release-key.gpg --fingerprint "$PMT_SIGNING_KEY"
# Nur Befehle anzeigen; weder bauen noch installieren:
./install-linux.sh --no-build --dry-run
# Vorhandene Laufzeit als natives GUI-Paket bauen und installieren:
./install-linux.sh --no-build
```

Ohne `--package` wählt der Installer apt oder pacman anhand des Systems;
`--package-manager apt|pacman` überschreibt diese Wahl. Er verwendet eine eigene
temporäre Paketkopie für Prüfung und Installation und räumt sie anschließend auf.
Er verlangt bei Bedarf `sudo`, übernimmt die interaktive Bestätigung des
Paketmanagers und verändert dessen Signaturrichtlinien oder Schlüsselvertrauen
nicht. pacman erhält eine vorhandene `.sig` neben dem Paket und wendet zusätzlich
seine native Vertrauensrichtlinie an. Ohne `--keyring` erfolgt keine zusätzliche
PMT-Signaturprüfung. Es gibt keine automatische Veröffentlichung.

Automatische Werkzeugtests: `python3 scripts/test_linux_release.py`.
Der Paketprüflauf für alle vier Formate lautet:

```sh
python3 scripts/linux_checks/verify_packages.py --packages .build/meine-linux-pakete --packager scripts/package_linux.sh
```

Die Paketprüfung entpackt jedes Archiv, vergleicht `Markdown-LICENSES.txt`
bytegenau mit der Quelldatei, prüft die Dateirechte und startet die enthaltene CLI. Die
[Veröffentlichungsprüfung](releases/0.41.24-verification.md) umfasst zusätzlich
native Paketmanager und die Desktop-App.

## Laufzeit und Grenzen

```sh
./poormans-text --formats --json
./poormans-text --json --report --output /neues/ziel -- /pfad/quelle.docx
```

Pandoc und `/usr/bin/bwrap` ab 0.9 müssen für externe Konvertierungen lokal vorhanden
sein. Der PMT-Prozessguard gehört zum lokalen Build. Optionale Backends verwenden
ausdrücklich installierte Distributionspakete:

| Fähigkeit | Mint/Ubuntu | Arch |
| --- | --- | --- |
| Rasterdecoder | `python3-pil` | `python-pillow` |
| HEIC (optional) | `libheif1`, `libheif-plugin-libde265` | `libheif`; beim geprüften Pluginstand zusätzlich `ffmpeg` |
| PDF | `python3-gi`, `python3-cairo`, `python3-gi-cairo`, `gir1.2-poppler-0.18` | `python-gobject`, `python-cairo`, `poppler-glib` |
| PDF-Belegdaten | PDF-Abhängigkeiten und `qpdf` ab Version 11 | PDF-Abhängigkeiten und `qpdf` ab Version 11 |
| Legacy-DOC | `libreoffice-writer`, `python3-uno`, Pandoc | `libreoffice-fresh`, zum System-Python passende UNO-Bindings, Pandoc |
| Standard-OCR | `tesseract-ocr` und gewählte Sprachpakete | `tesseract` und gewählte `tesseract-data-*` |

Es gibt keine automatischen Paket- oder Sprachdownloads. Ohne explizite
Sprachauswahl verwendet Tesseract installiertes Englisch, andernfalls die erste
installierte Erkennungssprache; eine Diagnose nennt diese Wahl. Dies ist keine
automatische Mehrsprachenerkennung wie bei Vision. Der Formatkatalog meldet
fehlende Werkzeuge und Plattformbackends; ein vorhandenes Werkzeug allein
belegt nicht die vollständige Unterstützung jeder Dokumentvariante.

Statische PNG-Assets werden mit libpng vollständig geprüft; weitere Rasterformate
und APNG verwenden Pillow im begrenzten isolierten Hilfsprozess. Alle Frames
werden validiert; Originalbildbytes bleiben erhalten. Für OCR werden EXIF-Lage,
Alpha auf weißem Hintergrund und ein gemeinsames Pixelbudget berücksichtigt.
Der Decoder begrenzt Quelldaten, Framezahl, Pixel, Speicher und Prozesslaufzeit.
HEIC übernimmt die Originalbytes und erzeugt für jedes Top-Level-Bild zusätzlich eine 8-Bit-RGBA-PNG-Darstellung. HDR, Farbprofile, Hilfsbilder und Metadaten besitzen ausdrücklich benannte Grenzen; siehe [Bildimport](IMAGE-IMPORT.md). RTFD unterstützt geprüfte lokale statische PNG-, JPEG-, TIFF-, GIF-, BMP-, WebP-
und optionale HEIC-Anhänge; mehrere Frames, Inline-Bild-/Objektziele und komplexe
Attachmentnamen werden ausdrücklich abgewiesen. Originalbytes bleiben erhalten.

PDF übernimmt Poppler-Text, Positionen, Bilder, sichere Links und Annotationen.
Die gemeinsame Zeilenlogik erhält Lesereihenfolge, optionale Randbereinigung
und konservative Dehyphenation. Standard-OCR ergänzt Digitaltext ohne ihn zu
ersetzen. Tabellen-/Typografierekonstruktion, Vektorgrafiken und besondere
Annotationsfelder besitzen ausdrücklich benannte Grenzen; dies ist keine
vollständige Mac-Funktionsgleichheit.

Die Linux-Prozessaufsicht verwendet einen eigenen PID-/Netz-Namespace, gehaltene
Verzeichnis- und Prozessdeskriptoren und einen Lebensdauerkanal. Fehlende oder
gesperrte Namespaces führen zum Fehler; es gibt keinen unsicheren Fallback.
Ausgaben entstehen in einem privaten Bereich am Ziel und werden erst vollständig
atomar veröffentlicht. Zielkomponenten mit Symlinks werden derzeit abgewiesen.
Bei einem ausgetauschten Elternpfad bleibt ein vollständiges Ergebnis zur
Wiederherstellung erhalten; ein Erfolg für den inzwischen anderen Pfad wird
nicht gemeldet.

Das isolierte Legacy-DOC-Backend mit LibreOffice benötigt unter Ubuntu 24.04
zusätzlich eine schreibgeschützte Einbindung von `/etc/libreoffice` im
Bubblewrap-Dateisystem. Mit genau dieser Einbindung bestehen sowohl die positive
Makro-Kontrollprobe als auch die im Produktpfad aktive Makrosperre.

Die [Funktionsmatrix](releases/0.41.24-verification.md) dokumentiert die Desktop- und Paketprüfungen.

## Lokale Pakete bauen

```sh
PMT_LINUX_BUILD_IMAGE=pmt-linux-builder \
PMT_LINUX_GUI_BUILD_IMAGE=pmt-linux-gui-builder ./release-linux.sh --format all
```

Das Skript erzeugt lokale Debian-, Arch-, TAR- und ZIP-Pakete samt
SHA-256-Dateien in `.build/linux-packages`. `--format deb|arch|tar|zip`
wählt ein Format. `--no-build` verwendet einen vorhandenen Build derselben
Version. Vorhandene Pakete bleiben geschützt.

## Optionale lokale strukturierte OCR

Standard-OCR bleibt die Voreinstellung. Die optionale strukturierte Methode
verwendet eine separat geprüfte lokale Docling-/TableFormer-CPU-Runtime mit
mitgeliefertem CPython3.12; sie setzt keine passende Host-Python-ABI voraus.
Sie lädt während der Konvertierung weder Modelle noch Sprachdaten herunter.
Tesseract und die gewählten Sprachdaten bleiben lokale Distributionspakete.

Der lokale Installer erwartet eine bereits entpackte, extern geprüfte Quelle
und einen bestehenden privaten Produktlaufzeitordner. Er lädt nichts herunter,
entpackt keine Archive, installiert keine Hostpakete und ersetzt kein Ziel:

```sh
python3 scripts/install_linux_ocr_runtime.py \
  --source /absoluter/pfad/zur/geprueften-runtime \
  --runtime-directory /absoluter/pfad/zur/produktlaufzeit \
  --expected-manifest-sha256 aab3d38bb01bfdb8e0e29df133b6bbf7848609842ab38d97a632631cdccbbdce
```

Der Produktordner enthält `bin/poormans-text` und `lib`; der Installer ergänzt
`structured-ocr` direkt daneben. Sein Aufruferhash allein aktiviert keine neue
Runtime: der Swift-Kern akzeptiert ausschließlich seinen separat geprüften
festen Manifestpins. Adapter2 bindet30.994 Dateien und ergänzt konservative
lokale Wortverfeinerung für Englisch/Deutsch. Adapter1 mit Manifest
`cd4673de443d7e2570d6c4c4666cecb4924e2ceaf22703cba2a273a544eface6`
bleibt kompatibel. Vor Ausführung werden sämtliche gebundenen Inhalte geprüft.
Ein vorhandenes Ziel bleibt erhalten. Fehler behalten ausschließlich den eigenen
privaten Stage zur Inspektion; die Diagnose nennt dessen Basename.

Die neue Runtime benötigt etwa2,26GB zusätzlich. Basispakete schließen
`structured-ocr` ausdrücklich aus, auch wenn sie lokal bereits ergänzt wurde.
Es gibt hiermit keine öffentliche Modelldistribution oder Lizenzfreigabe.

```sh
./poormans-text --json --ocr-method structured --ocr-language en \
  --output /neues/ziel -- /pfad/scan.png
```

Fehlende oder veränderte Runtime führt zu69 ohne veröffentlichtes Ergebnis.
Die Methode ist eine Annäherung: erkannte Zeichen und Tabellen können vom
Original abweichen. Originalassets bleiben erhalten, Diagnosen benennen den
Einsatz und nötigenfalls den Standard-OCR-Fallback. Ein positives technisches
Ergebnis ist keine Inhaltsvollständigkeitsgarantie; die strenge automatische
Qualitätsauswertung bleibt getrennt.

Die [Qualitätsprüfung](CONVERSION-QUALITY.md) unterscheidet bestandene
synthetische Qualitäts- und Sicherheitsproben von weiterhin fehlerhaften
natürlichen Dokumenten. Der zusätzliche Leser verändert weder Satzzeichen noch
Geometrie und garantiert keine vollständige Zeichenerkennung. Die bisherige
PDF-Rasterauflösung bleibt erhalten; ein 300-dpi-Versuch wurde wegen tatsächlicher
Integrationsregression verworfen.
