import Foundation
import PoorMansTextCore
#if os(Windows)
import WinSDK
#endif

// Die Sprache der Oberfläche hat Vorrang vor Datums- und Zahlenformaten.
// JSON-Felder, Fortschrittsprotokoll und konvertierte Inhalte bleiben stabil.
let germanCLI: Bool = {
    let override = ProcessInfo.processInfo.environment["PMT_LANGUAGE"]
    if let override, !override.isEmpty {
        return override.prefix { !":_-.@".contains($0) }.lowercased() == "de"
    }
    #if os(Windows)
    return GetUserDefaultUILanguage() & 0x03ff == 0x07
    #elseif os(Linux)
    let environment = ProcessInfo.processInfo.environment
    let language =
        ["LANGUAGE", "LC_ALL", "LC_MESSAGES", "LANG"]
        .compactMap { environment[$0] }.first { !$0.isEmpty } ?? ""
    #else
    let language = Locale.preferredLanguages.first ?? ""
    #endif
    #if !os(Windows)
    return language.prefix { !":_-.@".contains($0) }.lowercased() == "de"
    #endif
}()

let germanUsage = """
    Aufruf: poormans-text [Optionen] EINGABE [EINGABE ...]
            poormans-text --formats [--json] [--pandoc PFAD]
            poormans-text extract --mask DATEI [--output-dir ORDNER] [--format json] EINGABE [EINGABE ...]

    Dokumente, Tabellen, Präsentationen, Notizbücher, E-Mails, ENEX-Notizen,
    PDFs oder Bilder in neue Markdown-Ordner umwandeln.
    Hilfe zur Belegerkennung mit poormans-text extract --help.

    Ein- und Ausgabe:
      -o, --output ORDNER     Neuen Ausgabeordner festlegen.
          --retry-inputs DATEI  Nur absolute Eingabepfade aus dieser JSON-Liste verarbeiten.
          --pandoc PFAD       Bestimmtes Pandoc-Programm verwenden.
          --formats           Unterstützte Formate und verfügbare Werkzeuge auflisten.
          --expected-source DATEI  Quelle mit der zuvor geprüften Datei abgleichen.
          --frontmatter       Titel, Autor und Datumsangaben als YAML-Kopf voranstellen.
          --textbundle        EINGABE.textbundle mit text.md, assets/ und info.json schreiben.
          --source-map        Geprüfte Quellbezüge ausgeben (mit --json oder --report).
          --report            Prüfsummen, Optionen und Quellbezüge in conversion-report.json speichern.
          --stdout            Nur Markdown ausgeben und temporäre Dateien wieder entfernen.
          --progress          Fortschritt auf der Standardfehlerausgabe melden.
          --literal-text      Eine UTF-8-Datei (.txt, bis 64 MiB) wörtlich übernehmen.
          --plan --json       Stapel und geplante Ziele ohne Schreibzugriff prüfen.
          --rename-conflicts  Bei belegten Stapelzielen freie Namen verwenden.
          --jobs auto         Anzahl nach Dateityp, Größe und Arbeitsspeicher wählen.
          --jobs 1..4         Bis zu vier Dokumente gleichzeitig verarbeiten (Standard 1).
          --timeout SEKUNDEN  Laufzeit jedes externen Werkzeugs begrenzen (positiver Wert).
          --json              Maschinenlesbares Ergebnis ausgeben.
      -h, --help              Diese Hilfe anzeigen.
      -V, --version           Programmversion anzeigen.

    Profile:
          --profile NAME      Profil anwenden. Explizite Optionen haben Vorrang.
          --save-profile NAME Optionen ohne Umwandlung speichern.
          --show-profile NAME Vollständiges Profil als JSON ausgeben.
          --replace-profile DATEI  Beim Speichern das bisherige Profil aus DATEI voraussetzen.
          --delete-profile NAME --expected-profile DATEI  Nur unverändertes Profil löschen.
          --list-profiles     Profilnamen und Geltungsbereiche auflisten.
          --import-profile DATEI  Profil importieren, vorhandene Namen schützen.
          --export-profile DATEI  Mit --profile NAME in eine neue Datei exportieren.
          --profiles-directory ORDNER  Anderen lokalen Profilordner verwenden.
          --profile-source DATEI  Inhaltsauswahl an genau dieses Dokument binden.
          --profile-local     Lokale Ziele für Profilvorgänge erlauben.
          --clear-profile-selection  An ein Profil gebundene Auswahl verwerfen.
          --no-frontmatter, --markdown-folder, --no-source-map, --no-report
                              Entsprechende Ausgabevorgaben des Profils abschalten.
          --no-pdf-remove-headers-footers, --no-pdf-dehyphenate
                              Entsprechende PDF-Bereinigung des Profils abschalten.

    Inhalte auswählen:
          --spreadsheet-format table|tsv  GFM-Tabelle (Standard) oder maskiertes TSV schreiben.
          --list-sheets       Blattnamen, Nummern und Sichtbarkeit anzeigen.
          --sheets all|visible|BEREICHE  Blätter wählen, z. B. 1,3-5.
          --sheet-name NAME   Blattname (wiederholbar, schließt --sheets aus).
          --cell-range A1:B8  Zellbereich je gewähltem Blatt (wiederholbar).
          --list-slides       Folientitel und Verweise auf lokale Notizen anzeigen.
          --slides BEREICHE   Folien auswählen, z. B. 1,3-5 (PPTX/PPTM/POTX/ODP).
          --notes on|off      Präsentationsnotizen übernehmen (Standard on).
          --default-notes on|off  Notizvorgabe auch bei gemischten Eingaben setzen.
          --list-chapters     Lesereihenfolge und Navigation im EPUB anzeigen.
          --epub-chapters BEREICHE  EPUB-Kapitel auswählen, z. B. 1,3-5.
          --docx-changes accept|reject|mark  Änderungen annehmen (Standard), ablehnen oder markieren.
                              Kommentare bleiben erhalten.

    PDF, Bilder und lokale Texterkennung:
          --list-pages        Seitenzahl, Seitenbezeichnungen und Maße anzeigen.
          --pdf-pages BEREICHE  PDF-Seiten auswählen, z. B. 1,3-5.
          --preview-page N / --preview-frame N  PNG-Vorschau als JSON (Linux und Windows, mit --json).
          --image-ocr on|off  Bildtext erkennen (Standard) oder nur das Bild behalten.
          --pdf-ocr auto|always|off  Texterkennung für PDFs wählen (Standard auto).
          --ocr-method standard|structured  Verfahren wählen. Strukturerkennung erfordert
                              passende lokale Komponenten, auf dem Mac mindestens macOS 26.
          --ocr-language CODES  Sprachen, z. B. de,en. Mit --ocr-language= zurücksetzen.
          --pdf-layout auto|legacy  Struktur rekonstruieren oder bisheriges Verfahren verwenden.
          --pdf-remove-headers-footers  Wiederkehrende Kopf- und Fußzeilen entfernen.
          --pdf-dehyphenate   Eindeutige Worttrennungen bei Kleinbuchstaben aufheben.

    Standardziel ist EINGABE-markdown neben der Quelle. Vorhandene Ordner
    bleiben erhalten. Bei mehreren Eingaben ist --output der übergeordnete
    Ordner. Unterordner werden durchsucht und die Verzeichnisstruktur bleibt
    erhalten. Versteckte Dateien, symbolische Links und frühere Ergebnisse
    werden übersprungen. Pakete wie .rtfd zählen als ein Dokument.
    Fehler brechen den Stapel nicht ab. Das erste Dokument reserviert sein
    Ziel. Ergebnisse bleiben in Eingabereihenfolge, Texterkennung läuft seriell.
    Für Skripte und Pfade mit Zeilenumbrüchen empfiehlt sich --json (results).

    --stdout verarbeitet genau ein Dokument ohne Bilddateien und lässt sich
    nicht mit --json, --output, --textbundle, --jobs oder Ordnern kombinieren.
    MBOX und ENEX erzeugen Sammlungen und benötigen einen Ausgabeordner.
    ENEX liest mit Pandoc lokale Exporte bis 16 MiB ohne Netzwerkzugriff.
    --formats erwartet weder Dokumente noch Ausgabe- oder Konvertierungsoptionen.

    Rückgabewerte: 0 Erfolg, 64 ungültiger Aufruf, 65 ungültige Daten,
    66 fehlende Eingabe, 69 fehlendes Werkzeug, 70 Umwandlungsfehler,
    73 Zielkonflikt, 74 Dateisystemfehler, 124 Zeitüberschreitung, 130 Abbruch.
    Im Stapel zählt der erste Fehler.
    """

// Nur die Desktop-Adapter fordern übersetzte Texte in ihrer JSON-Antwort an.
let germanDisplay =
    ProcessInfo.processInfo.environment["PMT_DISPLAY_LANGUAGE"].map {
        $0 == "system" ? germanCLI : $0 == "de"
    } ?? false

func diagnosticText(_ message: String, german: Bool = germanCLI) -> String {
    guard german else { return message }
    let translations = [
        ("Unknown option: ", "Unbekannte Option: "),
        ("Missing value for ", "Fehlender Wert für "),
        (
            "--formats lists formats only; it takes no input document, output directory, or conversion option.",
            "--formats erwartet keine Eingaben, Ausgabeordner oder Konvertierungsoptionen."
        ),
    ]
    for (prefix, translation) in translations where message.hasPrefix(prefix) {
        return translation + message.dropFirst(prefix.count)
    }
    return ConversionWarning.displayText(message, german: true)
}

/// Die Fälle des Kerns liefern Kennung und Parameter unabhängig vom englischen
/// Diagnosewortlaut. Desktop und Textausgabe verwenden dieselbe Übersetzung.
func diagnosticText(_ error: Error, german: Bool) -> String {
    guard german else { return error.localizedDescription }
    switch error {
    case let argumentError as CLIArgumentError:
        return argumentError.germanDescription
    case ConversionError.unsupportedInput(let url):
        return "Nicht unterstütztes Eingabeformat: \(url.path)"
    case ConversionError.inputDoesNotExist(let url), InputEnumerationError.inputDoesNotExist(let url):
        return "Eingabe nicht vorhanden: \(url.path)"
    case ConversionError.outputAlreadyExists(let url):
        return "Ausgabe bereits vorhanden, sie bleibt unverändert: \(url.path)"
    case ConversionError.outputParentDoesNotExist(let url):
        return "Übergeordneter Ausgabeordner fehlt: \(url.path)"
    case ConversionError.outputInsideInput(let url):
        return "Der Ausgabeordner darf nicht im Quelldokument liegen: \(url.path)"
    case InputEnumerationError.noSupportedDocuments(let url):
        return "Keine unterstützten Dokumente im Ordner: \(url.path)"
    case ConversionError.unsafeImageReference(let reference):
        return "Das erzeugte Dokument enthält einen unsicheren Bildverweis: \(reference)"
    case ConversionError.fileSystemFailure(let detail):
        return "Dateisystemoperation fehlgeschlagen: \(detail)"
    case ConversionError.cancelled: return "Umwandlung abgebrochen."
    case ConversionError.processTimedOut:
        return "Das Konvertierungswerkzeug hat sein Zeitlimit überschritten."
    case ConversionError.pandocNotFound:
        return "Pandoc wurde nicht gefunden. Installiere Pandoc oder gib --pandoc PFAD an."
    default: return diagnosticText(error.localizedDescription, german: german)
    }
}
