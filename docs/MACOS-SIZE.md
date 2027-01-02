# Größe von App und CLI unter macOS

## App-Icon

Der macOS-Build komprimiert nach `iconutil` die PNG-Daten im ICNS-Container
neu. Die übrigen Einträge, der PNG-Farbprofilblock und andere Metadaten bleiben
bytegleich. `Assets/AppIcon.png` bleibt die Vorlage und wird im Build nur
gelesen. Für diese Kompression genügen Python und seine Standardbibliothek,
die der macOS-Build bereits verwendet.

| ICNS aus derselben Vorlage | Byte |
| --- | ---: |
| Vor der zusätzlichen Kompression | 2.565.917 |
| Nach der zusätzlichen Kompression | 2.014.945 |
| Ersparnis | 550.972 (21,5 % des ursprünglichen ICNS) |

In acht PNG-Einträgen war die neue Kodierung kleiner. Ein unabhängiger
Vergleich ergab identische entpackte Bilddaten und identische Metadaten.
ImageIO dekodierte in beiden Varianten alle zehn Icon-Darstellungen zwischen
16 und 1.024 Pixeln mit denselben Pixelbytes, Alphakanälen und sRGB-Farbräumen.

Zum Prüfen erzeugt `scripts/build_icon.sh` das ICNS unter `.build/icon/`.
Aus dem erzeugten `AppIcon.iconset` lässt sich das Vergleichs-ICNS mit
`iconutil -c icns .build/icon/AppIcon.iconset -o ORIGINAL.icns` erneut
erzeugen. `python3 scripts/compress_icon.py ORIGINAL.icns NEUES-ZIEL.icns`
komprimiert es separat. Das Ziel muss neu sein.

## Universal-Build für 0.41.36

Die Release-Konfiguration verwendet `-Osize` für die Swift-Module. Beide
Programme bleiben für arm64 und x86_64 verfügbar. Gemessen wurde der
belegte Platz mit `du -sk`, einschließlich eingebetteter CLI im App-Bundle.
Die getrennte CLI in der zweiten Spalte ist eine zusätzliche Einzeldatei.

| Universal-Build | App in KiB | Separate CLI in KiB |
| --- | ---: | ---: |
| Standardoptimierung | 30.748 | 10.548 |
| Größenoptimierung | 27.220 | 9.000 |

Die App belegt in diesem Vergleich 3.528 KiB weniger. Beim CSV-Millionentest
mit zehn Spalten stieg der Zeitmedian auf Apple Silicon von 1,325 auf 1,51 s
bei sechs Läufen je Variante in wechselnder Reihenfolge. Beide Varianten
lieferten bytegleiches Markdown. Die größte gemessene Prozessbelegung lag
in beiden Serien unter 17 MiB. Bei einzelnen Importen ist die Standardoptimierung
also schneller. Der kleinere Build erhält den größten Teil des
[Geschwindigkeitsgewinns durch die neue Tabellenverarbeitung](PERFORMANCE.md).

Die spätere Abnahme von 0.41.36 mit den Ergänzungen zu Stapelpause und
JSON-Ausgabe ergab 27.288 KiB für die App und 9.032 KiB für die separate
CLI. Die zum Vergleich lokal installierte 0.41.32 belegte als App
28.648 KiB. Der lokale Testbuild ist ad hoc signiert.

## Gemeinsamer Swift-Kern

Gemessen mit Quellstand 0.41.35 als nativer macOS-Release-Build für `arm64`.
Für beide Varianten wurden die ausführbaren Dateien mit `strip -S -x`
bereinigt und ad-hoc signiert. Die Tabelle zählt die Mach-O-Dateien. Unveränderte
Bundle-Inhalte wie Sparkle und das Icon sind darin nicht enthalten.

| Linkvariante | App | CLI im Bundle | Gemeinsame Bibliothek | Zusammen |
| --- | ---: | ---: | ---: | ---: |
| Eingebetteter Kern in beiden Programmen | 6.543.392 | 4.842.464 | – | 11.385.856 |
| App und CLI mit gemeinsamer Bibliothek | 3.267.664 | 1.505.536 | 3.495.424 | 8.268.624 |
| App mit Bibliothek, CLI weiter eigenständig | 3.267.664 | 4.842.464 | 3.495.424 | 11.605.552 |

Angaben in Byte. Die gemeinsame Bibliothek spart 3.117.232 Byte, also
27,4 % der beiden ursprünglichen Mach-O-Dateien. Dynamisches Linken nur
in der App erhöht die Summe um 219.696 Byte oder 1,9 %.

Ein temporäres SwiftPM-Manifest mit einem zusätzlichen dynamischen Produkt
erzeugte die Bibliothek. App und CLI linkten ihre Target-Abhängigkeit
weiterhin statisch. Für die Vergleichsvariante wurden beide
Release-Linkschritte mit denselben Objektdateien wiederholt. Statt der
Core-Objekte banden beide Programme `libPoorMansTextCore.dylib` ein.
`otool -L` bestätigte die gemeinsame Abhängigkeit und `lipo -verify_arch arm64`
prüfte die gemessene Architektur.

Beide Probe-Bundles bestanden `codesign --verify --deep --strict`. Die App
und die eingebettete CLI wandelten in beiden Varianten dieselbe CSV-Datei in
bytegleiches Markdown um. Die CLI startete jeweils auch über einen Symlink
zum eingebetteten Programm. Ohne Bundle und Bibliothek konnte nur die
statische CLI aus einer einzelnen kopierten Datei starten. Für die
dynamische Kopie meldete `dyld` die fehlende Bibliothek.

### Startzeit der CLI bei warmem Dateicache

Die Messung verwendet dieselben nativen Release-Linkvarianten aus 0.41.35
wie der Kernvergleich. Die dynamische CLI und ihre Bibliothek lagen im
selben Verzeichnis. Gemessen wurde die verstrichene Zeit vom Prozessaufruf bis zum
Ende mit erfasster Standardausgabe. Nach sechs Aufwärmpaaren je Befehl
folgten 40 Messpaare. Die Reihenfolge statisch–dynamisch und
dynamisch–statisch wechselte. Die Ausgaben beider Varianten waren bytegleich.

| CLI-Aufruf | Statisch, Median [Q1–Q3] | Dynamisch, Median [Q1–Q3] | Differenz je Paar, Median [Q1–Q3] |
| --- | ---: | ---: | ---: |
| `--version` | 4,830 [4,659–5,165] ms | 5,306 [5,055–5,578] ms | +0,432 [+0,251–+0,534] ms |
| `--formats --json` | 6,536 [6,142–6,925] ms | 6,941 [6,599–7,187] ms | +0,360 [+0,143–+0,606] ms |

Der Bereich von Q1 bis Q3 umfasst die mittleren 50 Prozent der Messwerte. Die Paardifferenz ist
jeweils die dynamische Zeit minus der statischen Zeit desselben Messpaars.
In beiden Serien dauerte der dynamische CLI-Aufruf im Median der
Paardifferenzen rund 0,4 ms länger.

Die Icon-Kompression bleibt im Build. Der Swift-Kern bleibt in beiden
ausgelieferten Programmen statisch. So bleibt die kopierte CLI eigenständig
und der bestehende Signaturablauf gilt weiterhin. Eine getrennte dynamische
Bundle-CLI und statische Einzeldatei würden zwei Auslieferungsvarianten
erfordern. Für eine solche Umstellung wären Universal-Build, Developer-ID-
Signatur und Notarisierung der Bibliothek sowie die Prüfung beider CLI-Wege
nötig. Diese Schritte waren nicht Teil des nativen Größenversuchs.
