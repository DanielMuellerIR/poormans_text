import Foundation

extension ConversionWarning {
    // An der Anzeigegrenze übersetzen. Gespeicherte Berichte, Diagnosecodes
    // und Meldungen externer Werkzeuge behalten ihren ursprünglichen Inhalt.
    private static let germanMessages: [String: String] = [
        metadataUnavailable.message:
            "Die Quelle enthält weder Titel noch Autor oder Datum. Der YAML-Kopf entfällt.",
        richTextColorNotPreserved.message: "Farbige Schrift aus der RTF-Datei wurde nicht übernommen.",
        wordProcessingCommentsNotPreserved.message: "Dokumentkommentare fehlen im Markdown.",
        wordProcessingChangesAccepted.message:
            "Nachverfolgte Textänderungen der DOCX-Datei wurden angenommen.",
        wordProcessingMacrosNotPreserved.message: "Word-Makros wurden nicht übernommen.",
        wordProcessingTemplateSemanticsNotPreserved.message:
            "Die Word-Vorlagenfunktion wurde nicht übernommen.",
        openDocumentChangesNotPreserved.message: "Nachverfolgte Änderungen im ODT können im Markdown fehlen.",
        legacyWordPotentialLoss.message:
            "Beim DOC-Import können OLE-Objekte, Textfelder, Makros und weitere Word-Inhalte fehlen.",
        spreadsheetMergesFlattened.message:
            "Bei verbundenen Zellen wurde der Wert der Zelle oben links übernommen.",
        spreadsheetFormulaResultMissing.message:
            "Mindestens eine Formel hat kein gespeichertes Ergebnis. Die Zelle bleibt leer.",
        spreadsheetUnsupportedObjects.message:
            "Diagramme, Bilder, Kommentare, Makros, Linkziele oder andere Tabellenobjekte fehlen im Markdown.",
        spreadsheetMacrosNotPreserved.message: "Excel-Makros wurden nicht übernommen.",
        spreadsheetTemplateSemanticsNotPreserved.message:
            "Die Excel-Vorlagenfunktion wurde nicht übernommen.",
        textEncodingAssumed.message:
            "Der Text ist kein gültiges UTF-8 und wurde als Windows-1252 gelesen. Bitte Umlaute und Sonderzeichen prüfen.",
        htmlStructureSimplified.message: "Skripte, Stile, Formulare und Seitenlayout fehlen im Markdown.",
        epubFlattened.message:
            "Das Buch wurde in einer Markdown-Datei zusammengeführt. Einzelne Kapiteldateien, Stile und Navigation entfallen.",
        latexSimplified.message:
            "Eigene LaTeX-Makros, Pakete und Layout entfallen. Formeln bleiben als LaTeX-Quelltext erhalten.",
        legacySpreadsheetPotentialLoss.message:
            "Beim XLS-Import bleiben gespeicherte Zellwerte erhalten. Formatierungen und Funktionen können fehlen.",
        openDocumentMasterFlattened.message:
            "Die Abschnitte des Globaldokuments wurden zusammengeführt. Vorlagen, Verzeichnisse und übergreifendes Seitenlayout entfallen.",
        pdfLayoutNotPreserved.message:
            "Komplexes PDF-Layout und Textpositionen können abweichen. Bitte Überschriften, Tabellen und Spaltenfolge prüfen.",
        pdfOCRApplied.message:
            "Seiten mit wenig eingebettetem Text wurden lokal per Texterkennung gelesen. Bitte das Ergebnis prüfen.",
        pdfPageTextUnavailable.message:
            "Auf mindestens einer PDF-Seite ließ sich auch mit Texterkennung kein Text lesen.",
        pdfOCRFailed.message:
            "Die Texterkennung ist bei mindestens einer PDF-Seite fehlgeschlagen. Eingebetteter Text blieb erhalten.",
        imageOCRApplied.message: "Der lokal erkannte Text wurde neben dem Originalbild eingefügt.",
        imageOCRDownscaled.message:
            "Für die Texterkennung wurde mindestens ein Bild verkleinert. Kleine Schrift kann fehlen. Das Originalbild blieb unverändert.",
        imageOCRFailed.message:
            "Die Texterkennung ist bei mindestens einem Bild fehlgeschlagen. Das Original blieb erhalten.",
        imageTextUnavailable.message: "Aus mindestens einem Bild ließ sich kein Text auslesen.",
    ]

    package static func displayText(_ message: String, german: Bool) -> String {
        guard german else { return message }
        if let translated = germanMessages[message] { return translated }
        // Manche Aufrufer haben der Warnung die Fundstelle bereits vorangestellt.
        if let separator = message.range(of: ": ", options: .backwards),
            let translated = germanMessages[String(message[separator.upperBound...])]
        {
            return String(message[..<separator.upperBound]) + translated
        }
        let attachment = "Attachment was not represented in the generated Markdown: "
        if message.hasPrefix(attachment) {
            return "Anhang im Markdown nicht dargestellt: " + message.dropFirst(attachment.count)
        }
        if let count = Int(message.prefix(while: { $0.isNumber })) {
            if message == remoteImagesKeptAsLinks(count).message {
                return "Externe Bilder als Links beibehalten, ohne sie zu laden: \(count)."
            }
            if message == missingImagesDropped(count).message {
                return "Fehlende Bilder ausgelassen: \(count). Alternativtexte bleiben erhalten."
            }
        }
        return message
    }

    package func forDisplay(german: Bool) -> ConversionWarning {
        ConversionWarning(
            code: code, message: Self.displayText(message, german: german), location: location,
            kind: kind, omittedCount: omittedCount)
    }
}
