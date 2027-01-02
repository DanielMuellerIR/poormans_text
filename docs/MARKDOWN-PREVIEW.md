# Markdown-Vorschau

Öffne ein Ergebnis und suche im Markdown, auch wenn nur ein Teil des
Dokuments im Fenster steht. Beim Blättern bleiben mehrbyteige Zeichen wie
Umlaute und Emoji zusammen.

| Plattform | Anzeige | Suche |
| --- | --- | --- |
| macOS | Bis zu 256 KiB pro Abschnitt, der erste wahlweise mit WebKit formatiert | ⌘F, danach Eingabe oder die Trefferpfeile |
| Windows | Bis zu 256 KiB pro Abschnitt, der erste mit WebView2 auch formatiert | Strg+F, dann den vorherigen oder nächsten Treffer wählen |
| Linux | Quelltext in Abschnitten von rund 64 KiB | Suchfeld in der Vorschau, die Trefferliste wird bei Bedarf nachgeladen |

Unter Windows und Linux kann die Vorschau Dateien bis 1 GiB lesen. Die
Abschnittsgröße begrenzt die angezeigte Textmenge. Zum Prüfen des Inhalts
und für die Suche muss die App gegebenenfalls die ganze Datei lesen.

## Auf dem Mac

Die App zeigt ein Konvertierungsergebnis über **Preview / Vorschau** an. Im
ersten Ausschnitt lässt sich zwischen formatiertem Markdown und auswählbarem
Quelltext wechseln. Bei Dateien über 256 KiB blättern die Pfeile zwischen
Ausschnitten. Spätere Ausschnitte erscheinen als Markdown-Quelltext. So
bleiben etwa Listen, Codeblöcke und Referenzlinks, die über Ausschnittsgrenzen
reichen, beim Lesen erhalten.

⌘F fokussiert das Suchfeld. Bei großen Dateien durchsuchen Eingabe und die
Trefferpfeile den gesamten Markdown-Quelltext. Ein Treffer wechselt zum
entsprechenden Ausschnitt und wird markiert. Bei kleinen Dateien sucht die
App in der aktiven Ansicht. Öffnen und Kopieren verwenden die vollständige
Datei.

Überschriften, Listen, Aufgabenmarkierungen, Hervorhebungen, Tabellen, Code,
Zitate und lokale Bilder werden dargestellt. Führende YAML-Dokumentangaben
erscheinen in einem aufklappbaren Bereich. Math- und andere nicht unterstützte
Erweiterungen bleiben Text. Raw HTML wird sichtbar als Text übernommen; nur
das einfache, vom Tabellenkonverter verwendete `<br>` wird als Umbruch behandelt.

### Begrenzte, lokale Darstellung

Ein Ausschnitt umfasst höchstens 256 KiB. Der Leser setzt seine Grenzen auf
UTF-8-Zeichenanfänge. Die Groß- und Kleinschreibung ignorierende Suche
überlappt ihre Leseblöcke, damit auch Treffer über Blockgrenzen gefunden
werden. Sie verarbeitet höchstens 2 KiB Suchtext pro Anfrage. Bei einem
zwischenzeitlichen Dateiaustausch verlangt die Vorschau ein erneutes Öffnen.

Dateizugriffe, Suche, Parser und Renderer laufen im Hintergrund. Für die
formatierte Ansicht gelten 50.000 Knoten, Tiefe 64 und ungefähr 1 MiB
erzeugtes HTML. Eine Begrenzung ist in der Ansicht sichtbar. Ein
Ergebniswechsel oder Schließen verwirft ausstehende Lese- und
Rendering-Ergebnisse.

Swift Markdown 0.8.0 und der in `Package.resolved` fixierte Swift CMark 0.9.0
parsen die Struktur. Ein eigener Renderer maskiert Text und Attribute; der
allgemeine HTML-Formatter des Pakets wird nicht zum Anzeigen fremder Inhalte
verwendet. Seine Quellpositionen sind UTF-8-basiert, wie in der
[Parser-Schnittstelle](https://github.com/swiftlang/swift-markdown/blob/0.8.0/Sources/Markdown/Infrastructure/SourceLocation.swift)
dokumentiert. Die Drittanbieterhinweise liegen als `Markdown-LICENSES.txt` im Bundle.

WebKit verwendet einen flüchtigen Datenspeicher, deaktiviertes
[Inhalts-JavaScript](https://developer.apple.com/documentation/webkit/wkwebpagepreferences/allowscontentjavascript)
und eine Content Security Policy ohne entfernte Ressourcen. Links sind in
dieser Vorschau nicht aktiv. Die Navigationssperre akzeptiert ausschließlich das
intern erzeugte Dokument. Suche und Ankersprünge verwenden eigene WebKit-Aufrufe;
keine Skripte aus dem Quelldokument werden ausgeführt.

### Bilder und Pfade

Ein Bildziel muss genau einem registrierten Ergebnis-Asset entsprechen. Das
Ziel wird einmal dekodiert und auf relative, sichere Komponenten geprüft.
Die Bildanforderung enthält danach nur eine zufällige Vorschaukennung und eine
Assetnummer. Pfade aus Browseranforderungen werden nicht als Dateipfade geöffnet.

Ein gehaltener Ergebnisordner und `openat` ohne Symlink-Verfolgung binden jeden
Pfadbestandteil. Auch Hardlinks, FIFOs, fremde Vorschaukennungen und übergroße
Dateien werden abgewiesen. Vor dem Dekodieren muss eine Rasterbildsignatur
vorliegen; SVG wird nicht geöffnet. Es gelten 16 MiB Quelle je Bild,
64 Millionen Quellpixel, höchstens 2.048 Pixel Vorschaukante und 64 MiB
gespeicherte Vorschaubilder. Höchstens 64 unterschiedliche Bilder werden im
geladenen Ausschnitt eingebunden. Bei mehrteiligen Bildern zeigt das Thumbnail
den ersten Frame. Fehlende oder nicht darstellbare Bilder werden sichtbar gemeldet.
Originalbilder werden nicht verändert.

## Bekannte Ergebnisstellen

Bei einem vorhandenen [Ausgabemanifest](CONVERSION-REPORT.md) prüft der
Leser den Hash gegen denselben Dateistand, aus dem er den ersten Ausschnitt
anzeigt. Vor und nach späteren Dateizugriffen wird dieser Stand erneut über
Dateiidentität, Größe und Änderungszeiten geprüft. Bei späteren
Positionssprüngen prüft der Leser zusätzlich die betreffenden Datenblöcke
gegen die beim ersten Lesen ermittelten Block-Hashes. Eine geänderte Datei
erhält keine bestätigten Sprungpositionen.

In der formatierten Ansicht ordnet der Renderer bekannte Bereiche ihren
tatsächlich dargestellten Elementen zu. Unvollständig gerenderte Elemente
behalten keinen behaupteten Anker. Sprünge zu späteren Ausschnitten
markieren die verifizierten Bytes im Markdown-Quelltext. Bei einer
bestätigten Stelle, die länger als ein Ausschnitt ist, zeigt die App den
Anfang und weist auf die Ausschnittgrenze hin.
