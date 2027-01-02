import Foundation

/// CSV und TSV als Ein-Blatt-Arbeitsmappe über den gemeinsamen Tabellen-Renderer.
///
/// Reiner Text lässt sich am Inhalt nicht als Tabelle erkennen — jede
/// Textdatei „ist“ eine einspaltige CSV. Deshalb ist dies der einzige Adapter,
/// der die Dateiendung verlangt: `.csv` oder `.tsv`. Der Inhalt muss danach
/// trotzdem Text sein (kein NUL-Byte, dekodierbar), sonst gilt die Datei als
/// ungültig.
struct DelimitedTextAdapter: DocumentConversionAdapter {
    let supportedFormatDescriptors: [SupportedFormat] = [
        SupportedFormat(
            format: .csv,
            fileExtensions: ["csv", "tsv"],
            containerKind: .file,
            requiredTools: []
        )
    ]

    private static let detectionPriority = 100

    func inspectInput(at inputURL: URL) throws -> AdapterInputDetection {
        let fileExtension = inputURL.pathExtension.lowercased()
        guard fileExtension == "csv" || fileExtension == "tsv" else {
            return .noMatch
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: inputURL.path, isDirectory: &isDirectory),
            !isDirectory.boolValue
        else {
            return .noMatch
        }
        do {
            let prefix = try VerifiedFileStaging.prefix(
                of: inputURL,
                maximumBytes: DelimitedTextLimits.maximumSourceBytes,
                prefixBytes: DelimitedTextLimits.inspectionBytes,
                describedAs: "the delimited text source"
            )
            let decoded = try DelimitedTextDecoder.decode(prefix, truncated: true)
            return .match(
                AdapterInputInspection(
                    format: .csv,
                    priority: Self.detectionPriority,
                    expectedWarnings: decoded.assumedEncoding ? [.delimitedTextEncodingAssumed] : []
                )
            )
        } catch {
            return .invalid(
                format: .csv,
                priority: Self.detectionPriority,
                reason: error.localizedDescription
            )
        }
    }

    func convert(_ context: AdapterConversionContext) throws -> StagedConversionResult {
        guard context.format == .csv else {
            throw ConversionError.unsupportedInput(context.inputURL)
        }
        let stagedInput = context.workDirectory.appendingPathComponent("verified-source.txt")
        let isTSV = context.inputURL.pathExtension.lowercased() == "tsv"
        var probe = DelimitedTextProbe(sniffDelimiter: !isTSV)
        do {
            try VerifiedFileStaging.stage(
                from: context.resolvedInputURL,
                to: stagedInput,
                maximumBytes: DelimitedTextLimits.maximumSourceBytes,
                describedAs: "the delimited text source",
                observeChunk: { chunk in try autoreleasepool { try probe.consume(chunk) } }
            )
            let encoding = try probe.finish()
            let delimiter = isTSV ? UInt8(ascii: "\t") : probe.delimiter
            let markdownName = try VerifiedFileStaging.withVerifiedSource(
                at: stagedInput, maximumBytes: DelimitedTextLimits.maximumSourceBytes,
                describedAs: "the verified delimited text snapshot", followSourceSymlink: false
            ) { snapshot, byteCount in
                var inspection = DelimitedTextParser(
                    separator: delimiter,
                    mode: context.options.spreadsheetRendering == .tabSeparated ? .fence : .dimensions
                )
                try encoding.read(snapshot, byteCount: byteCount) { try inspection.consume($0) { _ in } }
                try inspection.finish { _ in }
                return try SpreadsheetMarkdownRenderer.writeDelimited(
                    rowCount: inspection.rowCount, columnCount: inspection.columnCount,
                    longestBackticks: inspection.longestBackticks, context: context
                ) { row in
                    var parser = DelimitedTextParser(separator: delimiter, mode: .rows)
                    try encoding.read(snapshot, byteCount: byteCount) { try parser.consume($0, row: row) }
                    try parser.finish(row: row)
                }
            }
            return StagedConversionResult(
                markdownRelativePath: markdownName,
                assetRelativePaths: [],
                warnings: encoding == .windows1252 ? [.delimitedTextEncodingAssumed] : []
            )
        } catch let error as ConversionError {
            throw error
        } catch let error as VerifiedFileStaging.StagingError where error.kind == .destination {
            throw ConversionError.fileSystemFailure(error.reason)
        } catch {
            throw ConversionError.invalidInput(
                context.inputURL, format: .csv, reason: error.localizedDescription)
        }
    }
}

enum DelimitedTextLimits {
    static let maximumSourceBytes = 256 * 1_024 * 1_024
    static let inspectionBytes = 65_536
    static let maximumRows = SpreadsheetLimits.maximumRows
    static let maximumCells = SpreadsheetLimits.maximumCells
    static let maximumColumns = SpreadsheetLimits.maximumColumns
}

/// Bestimmt die Kodierung: BOM zuerst, sonst strenges UTF-8, sonst Windows-1252
/// mit Hinweis. Ein NUL-Byte heißt Binärdatei.
enum DelimitedTextDecoder {
    struct Decoded {
        let text: String
        let assumedEncoding: Bool
    }

    static func decode(_ data: Data, truncated: Bool) throws -> Decoded {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return try decodeUTF8(data.dropFirst(3), truncated: truncated, strict: true)
        }
        if data.starts(with: [0xFF, 0xFE]) {
            return try decodeUTF16(data.dropFirst(2), encoding: .utf16LittleEndian, truncated: truncated)
        }
        if data.starts(with: [0xFE, 0xFF]) {
            return try decodeUTF16(data.dropFirst(2), encoding: .utf16BigEndian, truncated: truncated)
        }
        guard !data.contains(0) else {
            throw DelimitedTextError("the file contains binary data, not delimited text")
        }
        return try decodeUTF8(data[...], truncated: truncated, strict: false)
    }

    private static func decodeUTF8(_ bytes: Data.SubSequence, truncated: Bool, strict: Bool) throws -> Decoded
    {
        guard !bytes.contains(0) else {
            throw DelimitedTextError("the file contains binary data, not delimited text")
        }
        var slice = Data(bytes)
        // Ein abgeschnittenes Mehrbyte-Zeichen am Ende des Prüffensters ist
        // kein Kodierungsfehler; bis zu drei unvollständige Bytes fallen weg.
        for _ in 0..<(truncated ? 4 : 1) {
            if let text = String(data: slice, encoding: .utf8) {
                return Decoded(text: text, assumedEncoding: false)
            }
            guard truncated, !slice.isEmpty else {
                break
            }
            slice = slice.dropLast()
        }
        guard !strict, let text = try? DelimitedWindows1252.decode(bytes) else {
            throw DelimitedTextError("the file is neither valid UTF-8 nor Windows-1252 text")
        }
        return Decoded(text: text, assumedEncoding: true)
    }

    private static func decodeUTF16(_ bytes: Data.SubSequence, encoding: String.Encoding, truncated: Bool)
        throws -> Decoded
    {
        // Ein halbes Codeunit am Ende ist nur im abgeschnittenen Prüffenster
        // harmlos. In der vollständigen Datei ist es ein Defekt, der sonst
        // still ein Zeichen verlieren würde.
        guard bytes.count % 2 == 0 || truncated else {
            throw DelimitedTextError("the file has a UTF-16 byte-order mark but ends in half a character")
        }
        var even = bytes.count % 2 == 0 ? Data(bytes) : Data(bytes.dropLast())
        if truncated, even.count >= 2 {
            let last = even.count - 2
            let unit =
                encoding == .utf16LittleEndian
                ? UInt16(even[last]) | UInt16(even[last + 1]) << 8
                : UInt16(even[last]) << 8 | UInt16(even[last + 1])
            // Das Prüffenster darf auch zwischen den beiden Codeunits eines
            // Surrogatpaars enden; nur dessen unvollständigen Anfang entfernen.
            if (0xd800...0xdbff).contains(unit) { even.removeLast(2) }
        }
        guard let text = String(data: even, encoding: encoding) else {
            throw DelimitedTextError("the file has a UTF-16 byte-order mark but invalid UTF-16 text")
        }
        // Dieselbe Regel wie in den beiden anderen Zweigen: Ein NUL-Zeichen
        // heißt Binärdatei. Ohne diese Prüfung galt dieselbe Datei je nach
        // Stückliste einmal als Binärdatei und einmal als Text, und das NUL
        // landete im Markdown.
        guard !text.unicodeScalars.contains(where: { $0.value == 0 }) else {
            throw DelimitedTextError("the file contains binary data, not delimited text")
        }
        return Decoded(text: text, assumedEncoding: false)
    }
}

struct DelimitedTextError: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}
