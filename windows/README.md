# Poor Man’s Text für Windows 11

Das ZIP enthält die Desktop-App `PoorMansText.exe` und das Kommandozeilenprogramm
`poormans-text.exe`. Entpacke das ganze Archiv in einen neuen lokalen Ordner.
Die Programme verwenden Bibliotheken und Hilfsprogramme aus demselben Paket.
Lass die Unterordner an ihrem Platz. Die EXE-Dateien haben keine Authenticode-Signatur.

## Erste Konvertierung

Öffne die App und ziehe eine Kopie eines Dokuments in die Ablagefläche.
Alternativ öffnet Strg+O die Dateiauswahl. Wähle **Inhalte auswählen**, wenn du
nur einzelne Seiten, Folien, Tabellenbereiche oder Kapitel brauchst. Das
Ergebnis liegt in einem neuen Ordner. Ein vorhandener Ordner wird abgewiesen.
Verwende lokale Dateien. Netzwerkfreigaben, Platzhalter und umgeleitete Pfade
über symbolische Links oder Junctions sind als Quelle oder Ziel ungeeignet.

Im Terminal zeigen diese Aufrufe die Hilfe und die auf diesem Rechner
verfügbaren Formate. Der dritte Aufruf erwartet eine vorhandene CSV-Datei.

```powershell
.\poormans-text.exe --help
.\poormans-text.exe --formats --json
.\poormans-text.exe --progress --json --report -- .\Beispiel.csv
```

In **Profile verwalten** wird ein neu gespeichertes oder dupliziertes Profil
sofort aktiv. Ändere die Optionen im Hauptfenster und wähle anschließend
**Profil aktualisieren**, um die Änderungen im aktiven Profil zu speichern.
Zielordner und Zahl der parallelen Aufträge bleiben getrennt. Mit **Profil
neu laden** übernimmst du die gespeicherten Werte eines ausgewählten Profils.

Die Vorschau verwendet die installierte WebView2-Runtime. Ist sie nicht
verfügbar, bleibt die Markdown-Textansicht. Die lokale Texterkennung enthält
Deutsch und Englisch. Die Erkennung von Tabellen und Listen unter
**Strukturiert** prüft die Positionen der erkannten Wörter. Prüfe Zahlen und
Spalten vor der Weiterverwendung. HEIC und WebP hängen von den vorhandenen
Windows-Bilddecodern ab. Für alte DOC-Dateien braucht das Programm lokal
installiertes LibreOffice mit Writer und Python-UNO sowie eine erfolgreiche
isolierte Startprüfung. Prüfe die Verfügbarkeit mit `--formats --json`.

Starte die CLI für Konvertierungen in einer angemeldeten Windows-Sitzung,
etwa in Windows Terminal. Beim Aufruf über OpenSSH in Sitzung 0 konnten
die isolierten Hilfsprogramme für DOC und Pandoc auf einem Testsystem
nicht starten. Die [Prüfmatrix](../docs/WINDOWS-PORT.md) beschreibt den
Vergleich mit der Desktop-Sitzung und die Unterschiede zur macOS-Ausgabe.

## Installation und Aktualisierung

Das Setup installiert die Programme im aktuellen Windows-Konto. Startmenü,
**Öffnen mit**, **Senden an** und ein PowerShell-Startpunkt sind wählbar.
Die PowerShell-Verknüpfung ergänzt den Suchpfad nur in dieser Sitzung.
Die Oberfläche nutzt die Windows-Anzeigesprache Deutsch und sonst Englisch.
Unter **F10 → Datei → Einstellungen** kannst du die Sprache wechseln.
Unter **Datei** lässt sich die automatische Suche nach Updates auf GitHub
abschalten oder eine Prüfung starten. Beim normalen Start prüft die installierte
App einmal täglich das signierte Manifest. Nach deiner Bestätigung lädt sie das
Setup, prüft Größe und SHA-256-Wert und startet nach der Installation neu.
Alternativ schließe die App und starte ein neueres Setup von Hand. Über
**Einstellungen → Apps → Installierte Apps** lässt sich das Programm entfernen.
Dasselbe ZIP kann ohne Setup genutzt werden. Entpacke ein Update in ein neues
Verzeichnis. Beide Varianten speichern Einstellungen und Profile unter
`%LOCALAPPDATA%\PoorMansText`. Sie bleiben bei der Deinstallation erhalten.

Die SHA-256-Datei enthält die Prüfsummen von ZIP und Setup. Vergleiche die
Werte mit `Get-FileHash -Algorithm SHA256` und einer vertrauenswürdigen Kopie der
Prüfsummen. Eine Prüfsumme allein bestätigt keinen Herausgeber.

### Gegenproben für die Windows-Oberfläche

- Während der Updatesuche einen modalen Dialog öffnen. Vor dem Angebot
  die eigenen Nebenfenster und den nativen Fensterzustand prüfen.
  `Window.IsEnabled` kann trotz nativ gesperrtem Besitzerfenster wahr bleiben.
  Die Prüfung in `UpdateWindow.cs` nutzt deshalb auch `IsWindowEnabled`.
- Das von `OpenVerifiedIdentity()` zurückgegebene Lesehandle bis zum
  Prozessende halten. `FILE_SHARE_READ` erlaubt dem Loader den Start des
  geprüften Setups und blockiert Schreib- und Löschzugriffe.
- In der echten WebView2-Vorschau die geladenen Schnitte von Geist und
  Geist Mono prüfen. Eine weitere Sicherheitsrichtlinie im Vorschaudokument
  kann die Schriften trotz korrekter CSS-Deklaration blockieren.

## Komponenten

Die Programmdateien enthalten die passenden Swift- und .NET-Laufzeiten. Der
separate Pandoc-Prozess wird auch im ARM64-Paket als x64-Programm ausgeführt.
Die Lizenztexte stehen in `LICENSE`, `Licenses`, `Media\Licenses` und
`Pandoc`. Die eingebetteten Schriftfamilien Geist und Geist Mono 1.10.0
von Vercel stehen unter der SIL Open Font License 1.1
(`Licenses\Geist-OFL.txt`). Die Konvertierung lädt keine Komponenten nach.
