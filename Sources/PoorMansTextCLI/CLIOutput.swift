import Foundation
import PoorMansTextCore

/// Dokumentangaben in der JSON-Antwort; nur vorhandene Felder werden
/// geschrieben, Daten als ISO 8601 in UTC.
struct JSONMetadata: Encodable {
    let title: String?
    let author: String?
    let subject: String?
    let description: String?
    let keywords: [String]?
    let created: String?
    let modified: String?

    init(_ metadata: DocumentMetadata) {
        title = metadata.title
        author = metadata.author
        subject = metadata.subject
        description = metadata.description
        keywords = metadata.keywords.isEmpty ? nil : metadata.keywords
        created = metadata.created.map(DocumentMetadata.iso8601)
        modified = metadata.modified.map(DocumentMetadata.iso8601)
    }
}

struct JSONDocument: Encodable {
    let sourceIndex: Int
    let title: String
    let markdownFile: String
    let assets: [String]
    let metadata: JSONMetadata

    init(_ document: ConversionDocument) {
        sourceIndex = document.sourceIndex
        title = document.title
        markdownFile = canonicalPath(document.markdownFile)
        assets = document.assets.map(canonicalPath)
        metadata = JSONMetadata(document.metadata)
    }
}

// Die klassische JSON-Schnittstelle bleibt byteweise strukturgleich.
// Nur Desktop-Adapter erhalten zusätzlich die sprachunabhängige Aktion.
private func desktopRecovery(_ error: Error) -> ConversionRecovery? {
    guard ProcessInfo.processInfo.environment["PMT_DISPLAY_LANGUAGE"] != nil else { return nil }
    return ConversionRecovery(error: error)
}

struct JSONResponse: Encodable {
    let ok: Bool
    let version: String
    let input: String?
    let outputDirectory: String?
    let markdownFile: String?
    let assets: [String]?
    let warnings: [String]?
    var diagnostics: [ConversionWarning]? = nil
    var diagnosticGroups: [ConversionDiagnosticGroup]? = nil
    var sourceIdentity: ConversionSourceIdentity? = nil
    var sourceMappings: [ConversionSourceMapping]? = nil
    var outputFiles: [ConversionOutputFile]? = nil
    var reportFile: String? = nil
    var documents: [JSONDocument]? = nil
    let metadata: JSONMetadata?
    let error: String?
    var displayError: String? = nil
    var recovery: ConversionRecovery? = nil

    init(
        ok: Bool,
        input: String? = nil,
        outputDirectory: String? = nil,
        markdownFile: String? = nil,
        assets: [String]? = nil,
        warnings: [String]? = nil,
        diagnostics: [ConversionWarning]? = nil,
        diagnosticGroups: [ConversionDiagnosticGroup]? = nil,
        sourceIdentity: ConversionSourceIdentity? = nil,
        sourceMappings: [ConversionSourceMapping]? = nil,
        outputFiles: [ConversionOutputFile]? = nil,
        reportFile: String? = nil,
        documents: [JSONDocument]? = nil,
        metadata: JSONMetadata? = nil,
        error: String? = nil
    ) {
        self.ok = ok
        version = ProductInfo.version
        self.input = input
        self.outputDirectory = outputDirectory
        self.markdownFile = markdownFile
        self.assets = assets
        self.warnings = warnings
        self.diagnostics = diagnostics
        self.diagnosticGroups = diagnosticGroups
        self.sourceIdentity = sourceIdentity
        self.sourceMappings = sourceMappings
        self.outputFiles = outputFiles
        self.reportFile = reportFile
        self.documents = documents
        self.metadata = metadata
        self.error = error
    }

    static func success(_ result: ConversionResult) -> JSONResponse {
        JSONResponse(
            ok: true,
            input: canonicalPath(result.inputURL),
            outputDirectory: canonicalPath(result.outputDirectory),
            markdownFile: canonicalPath(result.markdownFile),
            assets: result.assets.map(canonicalPath),
            warnings: result.warnings.map { ConversionWarning.displayText($0, german: germanDisplay) },
            diagnostics: result.diagnostics.isEmpty
                ? nil : result.diagnostics.map { $0.forDisplay(german: germanDisplay) },
            diagnosticGroups: result.diagnostics.isEmpty ? nil : result.diagnosticGroups,
            sourceIdentity: result.sourceIdentity,
            sourceMappings: result.sourceIdentity == nil ? nil : result.sourceMappings,
            outputFiles: result.sourceIdentity == nil ? nil : result.outputFiles,
            reportFile: result.reportFile.map(canonicalPath),
            documents: result.documents.map(JSONDocument.init),
            metadata: JSONMetadata(result.metadata)
        )
    }

    static func failure(_ error: Error) -> JSONResponse {
        var response = JSONResponse(ok: false, error: error.localizedDescription)
        response.recovery = desktopRecovery(error)
        if germanDisplay { response.displayError = diagnosticText(error, german: true) }
        return response
    }
}

/// Ein Eintrag der Listenantwort bei mehreren Eingaben. Erfolg und Fehler
/// tragen beide den Eingabepfad, damit ein Skript die Zeilen zuordnen kann;
/// die Version steht nur einmal im Kopf der Liste.
struct JSONBatchEntry: Encodable {
    let ok: Bool
    let input: String
    let outputDirectory: String?
    let markdownFile: String?
    let assets: [String]?
    let warnings: [String]?
    var diagnostics: [ConversionWarning]? = nil
    var diagnosticGroups: [ConversionDiagnosticGroup]? = nil
    var sourceIdentity: ConversionSourceIdentity? = nil
    var sourceMappings: [ConversionSourceMapping]? = nil
    var outputFiles: [ConversionOutputFile]? = nil
    var reportFile: String? = nil
    var documents: [JSONDocument]? = nil
    let metadata: JSONMetadata?
    let error: String?
    var displayError: String? = nil
    var recovery: ConversionRecovery? = nil

    static func success(_ result: ConversionResult) -> JSONBatchEntry {
        JSONBatchEntry(
            ok: true,
            input: canonicalPath(result.inputURL),
            outputDirectory: canonicalPath(result.outputDirectory),
            markdownFile: canonicalPath(result.markdownFile),
            assets: result.assets.map(canonicalPath),
            warnings: result.warnings.map { ConversionWarning.displayText($0, german: germanDisplay) },
            diagnostics: result.diagnostics.isEmpty
                ? nil : result.diagnostics.map { $0.forDisplay(german: germanDisplay) },
            diagnosticGroups: result.diagnostics.isEmpty ? nil : result.diagnosticGroups,
            sourceIdentity: result.sourceIdentity,
            sourceMappings: result.sourceIdentity == nil ? nil : result.sourceMappings,
            outputFiles: result.sourceIdentity == nil ? nil : result.outputFiles,
            reportFile: result.reportFile.map(canonicalPath),
            documents: result.documents.map(JSONDocument.init),
            metadata: JSONMetadata(result.metadata),
            error: nil
        )
    }

    static func failure(_ inputURL: URL, _ error: Error) -> JSONBatchEntry {
        JSONBatchEntry(
            ok: false,
            input: canonicalPath(inputURL),
            outputDirectory: nil,
            markdownFile: nil,
            assets: nil,
            warnings: nil,
            metadata: nil,
            error: error.localizedDescription,
            displayError: germanDisplay ? diagnosticText(error, german: true) : nil,
            recovery: desktopRecovery(error)
        )
    }
}

/// Listenantwort für mehrere Eingaben oder einen Ordner. `ok` ist nur wahr,
/// wenn jede Eingabe gelungen ist.
struct JSONBatchResponse: Encodable {
    let ok: Bool
    let version: String
    let results: [JSONBatchEntry]
}

/// Maschinenlesbarer Formatkatalog. Bewusst eine eigene Antwortform: Ein
/// aufrufendes Programm soll den Katalog nicht aus einer Konvertierungsantwort
/// heraussuchen müssen.
struct FormatsJSONResponse: Encodable {
    struct Entry: Encodable {
        let format: String
        let extensions: [String]
        let container: String
        let containers: [String]
        let requires: [String]
        let available: Bool
        let unavailableReason: String?

        enum CodingKeys: String, CodingKey {
            case format, extensions, container, containers, requires, available, unavailableReason
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(format, forKey: .format)
            try container.encode(extensions, forKey: .extensions)
            try container.encode(self.container, forKey: .container)
            try container.encode(containers, forKey: .containers)
            try container.encode(requires, forKey: .requires)
            try container.encode(available, forKey: .available)
            if let unavailableReason {
                try container.encode(unavailableReason, forKey: .unavailableReason)
            } else {
                try container.encodeNil(forKey: .unavailableReason)
            }
        }
    }

    let ok: Bool
    let version: String
    let formats: [Entry]
}

func formatCatalog(pandocURL: URL?) -> [FormatAvailability] {
    DocumentConverter().formatCatalog(
        resolver: ExternalToolResolver(pandocExecutable: pandocURL)
    )
}

func writeFormats(_ catalog: [FormatAvailability], json: Bool) throws {
    if json {
        let response = FormatsJSONResponse(
            ok: true,
            version: ProductInfo.version,
            formats: catalog.map {
                FormatsJSONResponse.Entry(
                    format: $0.format.format.rawValue,
                    extensions: $0.format.fileExtensions,
                    container: $0.format.containerKind.rawValue,
                    containers: $0.format.containerKinds.map(\.rawValue),
                    requires: $0.format.requiredTools.map(\.rawValue),
                    available: $0.isAvailable,
                    unavailableReason: $0.unavailableReason
                )
            }
        )
        try writeJSON(response)
        return
    }

    // Spaltenbreiten aus dem echten Inhalt, damit die Textausgabe auch mit
    // später hinzukommenden Formaten lesbar bleibt. Die Werkzeugspalte steht
    // hier genauso wie in der JSON-Ausgabe: Ohne sie verschwiege der als
    // selbstbeschreibend zugesagte Katalog etwa, dass DOC sowohl Pandoc als auch
    // `textutil` braucht.
    let rows = catalog.map { entry -> (String, String, String, String, String) in
        (
            entry.format.format.rawValue,
            entry.format.fileExtensions.map { ".\($0)" }.joined(separator: " "),
            entry.format.containerKinds.map(\.rawValue).joined(separator: "/"),
            entry.format.requiredTools.map(\.rawValue).joined(separator: "+"),
            entry.isAvailable
                ? (germanCLI ? "verfügbar" : "available")
                : (germanCLI
                    ? "nicht verfügbar (\(entry.unavailableReason ?? "unbekannt"))"
                    : "unavailable (\(entry.unavailableReason ?? "unknown"))")
        )
    }
    let formatWidth = rows.map(\.0.count).max() ?? 0
    let extensionWidth = rows.map(\.1.count).max() ?? 0
    let containerWidth = rows.map(\.2.count).max() ?? 0
    let toolWidth = rows.map(\.3.count).max() ?? 0
    for row in rows {
        let line =
            row.0.padding(toLength: max(formatWidth, row.0.count) + 2, withPad: " ", startingAt: 0)
            + row.1.padding(toLength: max(extensionWidth, row.1.count) + 2, withPad: " ", startingAt: 0)
            + row.2.padding(toLength: max(containerWidth, row.2.count) + 2, withPad: " ", startingAt: 0)
            + row.3.padding(toLength: max(toolWidth, row.3.count) + 2, withPad: " ", startingAt: 0)
            + row.4
        try writeOutputLine(line)
    }
}

private protocol MappedResponse: Encodable {
    var sourceMappings: [ConversionSourceMapping]? { get set }
}
extension JSONResponse: MappedResponse {}
extension JSONBatchEntry: MappedResponse {}

/// Eine große Zuordnungsliste darf der Encoder nicht als gesamten Objektbaum
/// vorhalten. Alle Werte bleiben beim JSONEncoder. Nur die äußeren Klammern
/// und Trennzeichen der Teilstücke werden hier zusammengesetzt.
private func appendMappedResponse(
    _ value: some MappedResponse, encoder: JSONEncoder, to bytes: inout Data
) throws {
    guard let mappings = value.sourceMappings, mappings.count >= 4096 else {
        bytes.append(try encoder.encode(value))
        return
    }
    var header = value
    header.sourceMappings = nil
    // Beide Antworttypen enthalten mindestens das Feld „ok“.
    bytes.append(try encoder.encode(header).dropLast())
    bytes.append(contentsOf: #","sourceMappings":["#.utf8)
    for lower in stride(from: 0, to: mappings.count, by: 1024) {
        if lower != 0 { bytes.append(0x2C) }
        let block = try encoder.encode(Array(mappings[lower..<min(lower + 1024, mappings.count)]))
        bytes.append(block.dropFirst().dropLast())
    }
    bytes.append(contentsOf: "]}".utf8)
}

func writeJSON(_ response: some Encodable) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    // Bei großen Zuordnungslisten können schon die Einrückungen die
    // GTK-Antwort über die 16-MiB-Grenze der Prozessbrücke heben.
    var data = Data()
    if let item = response as? JSONResponse, (item.sourceMappings?.count ?? 0) >= 4096 {
        try appendMappedResponse(item, encoder: encoder, to: &data)
    } else if let batch = response as? JSONBatchResponse,
        batch.results.reduce(0, { $0 + ($1.sourceMappings?.count ?? 0) }) >= 4096
    {
        data.append(contentsOf: #"{"ok":"#.utf8)
        data.append(try encoder.encode(batch.ok))
        data.append(contentsOf: #","results":["#.utf8)
        for (index, item) in batch.results.enumerated() {
            if index != 0 { data.append(0x2C) }
            try appendMappedResponse(item, encoder: encoder, to: &data)
        }
        data.append(contentsOf: #"],"version":"#.utf8)
        data.append(try encoder.encode(batch.version))
        data.append(0x7D)
    } else {
        encoder.outputFormatting.insert(.prettyPrinted)
        data = try encoder.encode(response)
    }
    data.append(0x0A)
    try writeOutput(data)
}

func writeWarning(_ message: String) {
    writeDiagnostic((germanCLI ? "Warnung: " : "Warning: ") + diagnosticText(message) + "\n")
}

func writeError(_ message: String) {
    writeDiagnostic((germanCLI ? "Fehler: " : "Error: ") + diagnosticText(message) + "\n")
}

func canonicalPath(_ url: URL) -> String {
    EnumeratedInput.reportedPath(url)
}

enum CLIExitCode: Int32 {
    case success = 0
    case cancelled = 130
    case timedOut = 124
    case usage = 64
    case dataError = 65
    case noInput = 66
    case unavailable = 69
    case software = 70
    case cannotCreate = 73
    case inputOutput = 74
}

func exitCode(for error: Error) -> CLIExitCode {
    if let error = error as? ConversionProfileError {
        switch error.kind {
        case .invalid: return .dataError
        case .collision: return .cannotCreate
        case .missing: return .noInput
        case .localPermission: return .usage
        case .fileSystem: return .inputOutput
        }
    }

    if let enumerationError = error as? InputEnumerationError {
        switch enumerationError {
        case .inputDoesNotExist, .noSupportedDocuments, .earlierResult:
            return .noInput
        case .fileSystemFailure:
            return .inputOutput
        }
    }
    if error is PlatformBackendUnavailable { return .unavailable }
    guard let conversionError = error as? ConversionError else {
        return error is CLIArgumentError ? .usage : .software
    }

    switch conversionError {
    case .cancelled: return .cancelled
    case .processTimedOut: return .timedOut
    case .inputDoesNotExist:
        return .noInput
    case .unsupportedInput, .invalidInput, .ambiguousInput,
        .invalidRichText, .unsafeImageReference:
        return .dataError
    case .pandocNotFound:
        return .unavailable
    case .outputAlreadyExists, .outputParentDoesNotExist, .outputInsideInput:
        return .cannotCreate
    case .invalidOutputName:
        return .usage
    case .textutilFailed, .pandocFailed:
        return .software
    case .fileSystemFailure:
        return .inputOutput
    }
}

struct JSONSourcePreview: Encodable {
    let ok = true
    let version = ProductInfo.version
    let operation = "source-preview"
    let preview: SourcePreview
}

struct PDFOverviewResponse: Encodable {
    let ok = true
    let version = ProductInfo.version
    let pdf: PDFContentSummary
}
