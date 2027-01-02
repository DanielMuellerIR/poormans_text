# Poor Man’s Text verwenden

[Zur deutschen Projektseite](../README.de.md) · [Kommandozeile (Englisch)](CLI.md)

## Download und Installation

Lade das Paket für dein Betriebssystem und die zugehörige Prüfsummendatei von
der [Release-Seite](../../../releases) herunter. Führe die Prüfbefehle im
Download-Ordner aus und verwende den Namen deiner Prüfsummendatei.

| System | Download prüfen | App und CLI starten |
| --- | --- | --- |
| macOS ab 13, Apple Silicon und Intel | `shasum -a 256 -c Poor-Mans-Text-0.41.32.dmg.sha256` | Öffne das notarisierte DMG und ziehe die App in den Programme-Ordner. Die App kann die mitgelieferte CLI in einem Verzeichnis auf `PATH` verlinken. |
| Windows 11, x64 oder ARM64 | Ermittle den Hash etwa mit `Get-FileHash -Algorithm SHA256 .\Dateiname.exe` und vergleiche ihn mit dem Eintrag für das Setup. Prüfe ein ZIP auf dieselbe Weise. | Starte das Setup für dein Windows-Konto oder entpacke das ganze ZIP in einen neuen Ordner. Das Paket enthält Pandoc. Windows kann beim Setup einen unbekannten Herausgeber anzeigen, da die EXE keine Authenticode-Signatur trägt. |
| Linux x86-64 | Führe `sha256sum -c DATEI.sha256` aus. | Installiere das DEB mit `sudo apt install ./DATEI.deb` oder das Arch-Paket mit `sudo pacman -U ./DATEI.pkg.tar.zst`. Im portablen Archiv starten `usr/bin/poormans-text-app` und `usr/bin/poormans-text` die App bzw. die CLI. |

Unter macOS siehst du unter **Formate und Werkzeuge** die verfügbaren
Importe und kannst fehlende Werkzeuge einrichten. Pandoc gibt es auch als [offizielles Installationspaket](https://pandoc.org/installing.html)
oder über Homebrew.

Unter Windows folgt die App der Anzeigesprache. Bei Deutsch startet sie auf
Deutsch, sonst auf Englisch. Mit **F10 → Datei → Einstellungen** wechselst du
die Sprache. Unter **Datei** startest du eine Updateprüfung oder schaltest die
tägliche Prüfung auf GitHub ab. Nach Bestätigung prüft die App den Download
anhand signierter Updateinformationen, installiert das Setup und startet neu.
Portable Kopien aktualisierst du von Hand. [Windows-Installation und Einstellungen](../windows/README.md)

Unter Linux gelten für die portablen Archive dieselben Laufzeitvoraussetzungen
wie für installierte Pakete. Abhängigkeiten für PDF, Bilder, OCR und alte
DOC-Dateien hängen von der Distribution ab. [Linux-Installation und Paketnamen](LINUX-BUILD.md)

Die Umwandlung verarbeitet Dokumente lokal. Unter macOS verwendet die App den
signierten Sparkle-Feed für Updates. Download und Installation bestätigst du
in der App. [Datenschutz und Update-Einstellungen](../PRIVACY.md)

## Dokumente umwandeln

1. Stelle bei Bedarf Ziel, Ausgabe oder Profil ein, bevor du die Quelle öffnest.
2. Lege Dateien oder Ordner im Fenster ab oder öffne sie über die Dateiauswahl.
   Unter macOS heißt sie **Dateien auswählen …**. Wenn die App einen Startknopf
   anzeigt, bestätige mit **Umwandeln**.
3. Öffne das Ergebnis in der Vorschau, im Standardeditor für Markdown oder in
   Fastra, falls die App auf deinem System dafür eingerichtet ist.

Unter macOS kannst du auch über den Finder-Dienst und Kurzbefehle umwandeln.
Für kopierten Text und Bilder verwende die Eingabe aus der Zwischenablage.
[Zwischenablage je Plattform](CLIPBOARD-IMPORT.md)

Ein Ordner wird nach unterstützten Dokumenten durchsucht. Der Stapel bildet
die Unterordner im Ziel ab. Ausgeblendet bleiben versteckte Einträge,
symbolische Links im durchsuchten Ordner und frühere Ergebnisse. Die App
veröffentlicht jeden fertig umgewandelten Ergebnisordner einzeln. Quelldateien
und schon vorhandene Ergebnisse bleiben erhalten.
[Dokumentensammlungen und Stapel](COLLECTIONS.md)

### Mehrere Dateien planen und Ergebnisse prüfen

Für einen Ordner oder mehrere Dokumente kannst du die Ziele vor dem Start
prüfen. Aktiviere **Stapel vor der Umwandlung prüfen** auf dem Mac unter
**Optionen → Stapel** oder unter Windows in **Ausgabe und Stapel**. Unter
Linux wählst du **Stapel prüfen …**. Die Liste zeigt fehlende Werkzeuge
und belegte Ordner. Bei einem Konflikt kannst du
den Eintrag überspringen oder einen freien Namen verwenden. Beim Speichern
prüft die App jedes Ziel erneut.

In der Warteschlange kannst du noch ausstehende Aufträge verschieben oder
entfernen. Bei einer Pause werden laufende Dokumente noch fertiggestellt.
Die übrigen Dokumente eines Stapels warten, bis du fortsetzt. Auf dem Mac
öffnest du dafür **Warteschlange**, unter Windows kannst du auch direkt im
laufenden Stapel pausieren. Unter Linux hält **Stapel pausieren** vor dem
nächsten Dokument an. Die Pause in der **Warteschlange** selbst greift
erst nach dem laufenden Auftrag. Mit **Zur Umwandlung** oder der Escape-Taste
kommst du aus der Warteschlange zurück. Die vorgemerkten Aufträge bleiben
erhalten. Auf dem Mac übernimmt jeder neu
hinzugefügte Auftrag die dann gewählten Einstellungen.
Die Warteschlange gilt für die laufende App-Sitzung. Auf dem Mac findest du
die früheren Ergebnisse unter **Warteschlange**.

Suche in großen Ergebnislisten nach einem Dateinamen oder filtere nach
Fehlern und Warnungen. Bei einem belegten Ziel hilft ein anderer Name. Bei
einer beschädigten Quelldatei prüfe zuerst das Original. Prüfe bei fehlendem
Text auf einer PDF-Seite oder einem Bild die Texterkennung. **Automatisch**
begrenzt die gleichzeitigen Umwandlungen je nach Dateityp, Größe, Prozessor
und Arbeitsspeicher auf ein bis vier Dokumente.

### Seiten, Blätter, Folien und Kapitel

Öffne **Teile auswählen …** auf dem Mac oder **Inhalte auswählen** unter
Windows und wähle die Quelle. Unter Linux wählst du zuerst eine einzelne
Datei und **Ohne Profil**, dann **Teile auswählen…**. In der Vorschau siehst
du je nach Dokument die PDF-Seite, die ersten Zellen eines Blatts, Folientext
oder die Kapitelstruktur. Mit **Umkehren** wechselst du zwischen ausgewählten
und ausgelassenen Einträgen. Für PDF-Seiten kannst du auch alle geraden oder
ungeraden Nummern auswählen.

| Quelle | Auswahl | Beispiel für die CLI |
| --- | --- | --- |
| PDF | Einzelne Seiten und Seitenbereiche | `--pdf-pages 2-4` |
| Excel oder Calc | Tabellenblätter und Zellbereiche | `--sheet-name Budget --cell-range A1:D8` |
| PowerPoint oder Impress | Folien, bei Bedarf ohne Vortragsnotizen | `--slides 1,3-5 --notes off` |
| EPUB | Kapitel in Lesereihenfolge | `--epub-chapters 2,4` |

[PDF-Seiten](PDF-IMPORT.md#seiten-auswählen) · [Blätter und Zellen](SPREADSHEET-SELECTION.md) ·
[Folien](PRESENTATION-SELECTION.md) · [EPUB-Kapitel](EPUB-SELECTION.md)

### Profile, Vorschau und Vergleich

Speichere wiederkehrende Einstellungen als benanntes Profil. Beim Laden
übernimmt die App dessen Konvertierungsoptionen. Ein Profil kann eine
Inhaltsauswahl an die zugehörige Quelldatei binden. Mit der CLI speicherst du
ein Profil über `--save-profile NAME` und lädst es über `--profile NAME`.
Explizite CLI-Optionen haben Vorrang. Die macOS-Kurzbefehle-Aktion
**Dokument mit Profil umwandeln** bietet **Profilwert**, **Ein** und **Aus**.
In der Profilverwaltung kannst du gespeicherte Einstellungen vergleichen,
einzelne lokale Änderungen zurücksetzen und Profile als JSON übertragen.
Lass lokale Ziel- und Programmpfade beim Austausch zwischen Rechnern weg.
[Profile und portables JSON](PROFILES.md)

Bei langen Ergebnissen kannst du abschnittsweise blättern und den ganzen
Markdown-Text durchsuchen. Auf dem Mac und unter Windows lässt sich der
erste Abschnitt auch formatiert anzeigen. Linux zeigt den Quelltext.
Vorschau-Links sind inaktiv. **Vergleichen** prüft
Datei-Fingerabdrücke von Quelle und Ergebnis, bevor es aufgezeichnete
Positionen verwendet. Für PDF-Seiten und Bildframes gibt es eine passive
Ansicht der Quelle.
[Markdown-Vorschau](MARKDOWN-PREVIEW.md) · [Quellenvergleich](SOURCE-COMPARISON.md)

### Markdown-Ordner oder Textbundle

| Ausgabe | Was du erhältst | Wann sie passt |
| --- | --- | --- |
| Markdown-Ordner | Z. B. `Bericht-markdown/Bericht.md` mit verlinkten Bildern und Anhängen im selben Ausgabeordner | Du möchtest die Markdown-Datei im Texteditor öffnen oder den Ordner im Dateisystem verwalten. |
| Textbundle | Z. B. `Bericht.textbundle` mit `text.md`, `info.json` und `assets/` | Du möchtest Text und zugehörige Dateien als Paket an eine Textbundle-fähige App weitergeben. |
| Nur Markdown per CLI | Ein Markdown-Dokument auf der Standardausgabe | Du übergibst das Ergebnis direkt an ein Skript, und das Dokument benötigt keine mitgelieferten Bilder oder Anhänge. |

Kopiere für ein vollständiges Ergebnis den ganzen Ordner oder das ganze
Textbundle. Relative Links brauchen die Dateien an ihrer ursprünglichen Stelle
innerhalb der Ausgabe. Bei MBOX- oder ENEX-Sammlungen gehören die einzelnen
Markdown-Dokumente und ihre Übersichtsdatei zusammen.
[Ausgabe und Weiterverarbeitung auf der Kommandozeile](CLI.md)

Optional stehen verfügbare Metadaten wie Titel, Autor oder Datum als YAML-Block
am Anfang der Markdown-Datei. Geeignete Editoren und Skripte können diese
Angaben auswerten. Ein gespeicherter Konvertierungsbericht enthält zusätzlich
Diagnosen, Optionen, Prüfsummen und verfügbare Zuordnungen zur Quelle.
[Berichte](CONVERSION-REPORT.md) · [Diagnosen](DIAGNOSTICS.md)

## Formate und Werkzeuge

`poormans-text --formats` zeigt die Verfügbarkeit auf deinem Gerät.
`poormans-text --formats --json` liefert zusätzlich maschinenlesbare Angaben
zu benötigten Werkzeugen und Gründen für fehlende Importe.

| Eingaben | macOS | Windows 11 | Linux |
| --- | --- | --- | --- |
| DOCX, DOCM, DOTX, DOTM, ODT, ODM, RTF | Kern und Pandoc | Kern und mitgeliefertes Pandoc | Kern, Pandoc und Bubblewrap |
| RTFD mit Anhängen | `textutil` aus macOS und Pandoc | RTFD-Paket und Pandoc | RTFD-Paket, Pandoc und Bubblewrap |
| Älteres Word-DOC | `textutil` aus macOS und Pandoc | LibreOffice mit Writer/Python-UNO und Pandoc | LibreOffice mit Writer/Python-UNO, Pandoc und Bubblewrap |
| ODS, XLSX, XLSM, XLTX, XLTM, XLS, CSV, TSV | Gemeinsamer Kern | Gemeinsamer Kern | Gemeinsamer Kern |
| PPTX, PPTM, POTX, ODP, IPYNB | Gemeinsamer Kern | Gemeinsamer Kern | Gemeinsamer Kern |
| PDF | PDFKit, für OCR Apple Vision | PDFium/qpdf, für OCR Tesseract | Poppler, für OCR Tesseract. Belegextraktion benötigt zusätzlich qpdf ab Version 11. |
| PNG, JPEG, HEIC, TIFF, GIF, BMP, WebP | ImageIO, für OCR Apple Vision | Windows-Bilddecoder, für OCR Tesseract. HEIC und WebP hängen von vorhandenen Decodern ab. | Pillow mit optionalem HEIC-Decoder, für OCR Tesseract. |
| HTML, Safari-Webarchive, EPUB, LaTeX, DocBook, Org, MediaWiki, Textile, reStructuredText, FictionBook | Kern und Pandoc | Kern und mitgeliefertes Pandoc | Kern, Pandoc und Bubblewrap |
| EML, EMLX, Outlook MSG, MBOX, Apple-Mail-Exporte, Evernote ENEX | Kern und Pandoc | Kern und mitgeliefertes Pandoc | Kern, Pandoc und Bubblewrap |

Für externe Werkzeuge unter Linux gehört der PMT-Prozessguard zum Build.
Die genauen Distributionspakete nennt die [Linux-Laufzeitmatrix](LINUX-BUILD.md#laufzeit-und-grenzen).
Windows prüft alte DOC-Importe mit einem isolierten LibreOffice-Start.
Die [Windows-Matrix](WINDOWS-PORT.md#import) führt geprüfte Formate und
deren Abweichungen auf.

Markdown übernimmt Text und Strukturen wie Überschriften, Listen, einfache
Hervorhebungen, Links und Bilder. Seitenlayout, Schriftarten und komplexe
Dokumentfunktionen lassen sich nur teilweise abbilden. Diagnosen erklären
bekannte Verluste und Ersatzwege. Notebook-Zellen und ihre Ausgaben werden
als Daten importiert. Die Konvertierung arbeitet mit lokalen Ressourcen.

- [Kommentare und Änderungsverfolgung in Word](DOCX-REVIEWS.md)
- [Tabellen](SPREADSHEET-IMPORT.md), [Präsentationen](PRESENTATION-IMPORT.md)
  und [Notebooks](NOTEBOOK-IMPORT.md)
- [MBOX- und Apple-Mail-Exporte](MBOX.md) und [Evernote-Notizen](ENEX.md)

## Text in PDFs und Bildern erkennen

Texterkennung (OCR) liest Buchstaben aus Bildpixeln. Ein digitales PDF enthält
oft bereits Text, ein reiner Scan dagegen nur Bilder.

- **PDF, automatisch.** Die App übernimmt eingebetteten Text und nutzt OCR
  auf Seiten, die sie als Scan oder als Mischung aus Text und Scan erkennt.
- **PDF, immer.** OCR wird für jede ausgewählte Seite versucht. Das hilft,
  wenn die Automatik den Scananteil übersehen hat.
- **PDF, aus.** Nur die vorhandene Textebene wird ausgewertet. Das eignet sich
  für digitale PDFs, bei denen du keine Texterkennung für Bilder brauchst.
- **Bilder.** OCR ergänzt das ursprüngliche Bild um durchsuchbaren Text im
  Markdown. Schalte sie aus, wenn du etwa für ein Diagramm nur das Bild
  übernehmen willst.

**Standard-OCR** liest Textzeilen. **Strukturierte OCR** versucht zusätzlich,
Absätze, Listen und Tabellen zu erkennen. Wenn die App die Struktur nicht
verlässlich übernehmen kann, erscheint eine Diagnose und der Text kann in
einfacherer Form ausgegeben werden. Prüfe besonders Tabellen, Zahlen,
mehrspaltige Seiten und schlecht lesbare Scans am Original.

| Plattform | Standard | Strukturiert |
| --- | --- | --- |
| macOS | Apple Vision mit automatischer Spracherkennung | Ab macOS 26 mit Apple Vision. Ältere Systeme melden den Rückfall auf Standard-OCR. |
| Windows 11 | Mitgeliefertes Tesseract für Deutsch und Englisch | Tesseract liefert Wortpositionen, aus denen Poor Man’s Text Struktur rekonstruiert. |
| Linux | Tesseract und lokal installierte Sprachpakete | Separate lokale Modelllaufzeit erforderlich. |

Wenn die Dokumentensprache feststeht, kannst du passende Sprachen vorgeben,
zum Beispiel `de,en`. Unter Linux verwendet Tesseract ohne Vorgabe Englisch,
sofern installiert, sonst die erste installierte Sprache. Die Qualität kann
je nach Plattform und Vorlage variieren.
[PDF-Import und Optionen](PDF-IMPORT.md) · [Bildimport](IMAGE-IMPORT.md) · [Strukturierte OCR](STRUCTURED-OCR.md)

## Belegdaten auslesen

Eine Belegmaske speichert, wo ein Wert steht oder wie er neben einer
Beschriftung gefunden wird. Eine Maske eignet sich für wiederkehrende PDFs
eines Partners mit ähnlichem Layout, etwa für Rechnungen desselben Lieferanten.

![Belegeditor mit PDF links und Feldern der JSON-Maske rechts](images/receipt-editor.png)

Im Beispiel ist die Rechnungsnummer bestätigt. Beim Rechnungsdatum hat die
Regel zwei Werte gefunden. Über **Fundstelle zeigen** kannst du die beiden
Positionen prüfen und den richtigen Wert mit **Wert korrigieren…** übernehmen.

1. Öffne auf dem Mac **Belege → Vorlage erstellen …**, unter Windows
   **Belegdaten auslesen…** oder unter Linux **Belegmaske bearbeiten…**.
   Lade ein typisches PDF mit Textebene oder einen gut lesbaren Scan.
2. Markiere Werte wie Rechnungsnummer und Lieferdatum auf der Seite und
   benenne die Felder. Ein fester Rahmen liest Text an derselben Stelle.
   Ein Vorschlag für Datum oder Kennung sucht rechts neben einer Beschriftung
   in derselben Zeile. Damit dürfen Beschriftung und Wert gemeinsam verrutschen.
3. Füge über **Prüf-PDFs hinzufügen …** weitere Belege hinzu. Prüfe die
   gefundenen Werte in der Seite. Fehlende oder mehrdeutige Werte kannst du
   pro Beleg korrigieren. Speichere dann die Regeln als JSON-Maske.
4. Öffne **Vorlage anwenden …** auf dem Mac, **Maske anwenden…** unter
   Windows oder **Belegmaske anwenden…** unter Linux.
   Wähle die Maske und die PDF-Dateien aus und prüfe die Ergebnisse.
   Die Stapelausgabe enthält eine JSON-Datei je PDF.
   Eine fehlende oder mehrdeutige Fundstelle ist darin zur Prüfung markiert.

App und CLI verwenden auf allen drei Plattformen dasselbe Maskenformat.
Bei reinen Scans nutzt die Belegerkennung lokale OCR für bis zu 20 Seiten
pro PDF. In gemischten PDFs verwendet sie den eingebetteten Text. Prüfe die Fundstellen und vergleiche
eine neue Maske an mehreren Beispielen, bevor du sie auf einen Stapel anwendest.
Die Prüfung der gedruckten Summen vergleicht Netto plus Steuer mit Brutto.
Sie addiert keine Einzelpositionen. Kontrolliere besonders umgebrochene
Beschreibungen und Folgeseiten ohne wiederholte Tabellenüberschrift.
Der gemeinsame CSV-Export enthält eine Zeile pro erkannter Position oder
eine Zeile pro Beleg ohne erkannte Positionen. Auch noch zu prüfende Werte
werden exportiert. Der Stapel liest die gespeicherte Maske erneut ein.
Manuelle Korrekturen aus dem Editor bleiben im JSON-Export des jeweiligen
Belegs erhalten.
[Belegregeln, Korrekturen und JSON-Format (Englisch)](RECEIPT-EXTRACTION.md)

## Probleme lösen

| Problem | Lösung |
| --- | --- |
| Ein Format fehlt oder die App meldet ein fehlendes Werkzeug. | Prüfe `poormans-text --formats` oder auf dem Mac **Formate und Werkzeuge**. Installiere nur die Abhängigkeit für das benötigte Format und prüfe die Verfügbarkeit erneut. |
| Ein Zielname ist bereits belegt. | Wähle einen neuen Zielnamen oder Zielordner. In einem Stapel kannst du nur die fehlgeschlagenen Dateien wiederholen. [CLI-Wiederholung](CLI.md#retry-selected-batch-items) |
| Bei einem PDF fehlt Text aus Bildern. | Aktiviere PDF-OCR oder probiere **Immer** für die betroffenen Seiten. Prüfe danach, ob die Erkennung die richtigen Sprachen verwendet hat. |
| Zahlen oder Spalten eines Scans stimmen nicht. | Vergleiche mit der Vorlage oder teste Standard-OCR und strukturierte OCR für die betroffenen Seiten. Unterschiedliche Ergebnisse lassen sich mit der gespeicherten Diagnose nachvollziehen. |
| Nach dem Kopieren fehlen Bilder oder Anhänge. | Gib den vollständigen Markdown-Ordner oder das Textbundle weiter. Nur-Text-Kopien enthalten keine Bilddateien. |
| Ein Belegfeld bleibt leer oder ist mehrdeutig. | Prüfe die Textebene, den markierten Bereich und den Abstand zur Beschriftung. Korrigiere den einzelnen Beleg im Editor, oder passe für wiederkehrende Fälle die Regel in der Maske an. |
| Ein großer Stapel überschreitet unter Linux die Grenze für die Ergebnisdaten. | Prüfe die bereits erzeugten Dateien. Teile die restlichen Quellen in kleinere Stapel auf oder nutze die CLI mit `--source-map --json` und leite die Antwort in eine Datei um. [Speicherbedarf](PERFORMANCE.md#standardausgabe-und-fundstellen) |
| Unter Windows zeigt die Vorschau nur den Markdown-Text. | Die gerenderte Vorschau braucht die WebView2-Runtime. Die Textansicht bleibt verfügbar. |
| Das Ergebnis enthält Hinweise auf Inhalte, die in Markdown anders erscheinen. | Vergleiche die betreffende Stelle mit dem Original. Der Konvertierungsbericht und die Formatseiten oben erläutern bekannte Verluste und Ausweichverfahren. |
