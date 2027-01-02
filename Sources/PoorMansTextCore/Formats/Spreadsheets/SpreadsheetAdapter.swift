import Foundation

/// Nativer Tabellenimport. Alle Formate enden im selben Workbook-Modell und
/// benutzen denselben Renderer; nur Paket- beziehungsweise OLE-Leser sind
/// formatspezifisch.
struct SpreadsheetAdapter: DocumentConversionAdapter {
    func inspectContents(at inputURL: URL) throws -> SpreadsheetContentSummary {
        try VerifiedFileStaging.withTemporaryCopy(
            of: inputURL.resolvingSymlinksInPath(),
            maximumBytes: 1_073_741_824, describedAs: "the workbook source",
            fileExtension: inputURL.pathExtension
        ) { snapshot in
            let workbook: SpreadsheetWorkbook
            if try ZIPArchiveInspector.looksLikeZIP(at: snapshot) {
                workbook = try ZIPArchiveInspector.withVerifiedReader(at: snapshot) { reader in
                    let metadata = try reader.contents(entryNames: ["mimetype", "content.xml", "styles.xml"])
                    if metadata.entries["mimetype"].map({
                        String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    }) == "application/vnd.oasis.opendocument.spreadsheet",
                        let content = metadata.entries["content.xml"]
                    {
                        return try ODSWorkbookParser.parse(content, styles: metadata.entries["styles.xml"])
                    }
                    guard try XLSXWorkbookParser.spreadsheetKind(reader: reader) != nil else {
                        throw SpreadsheetError("the input is not an XLSX, XLS or ODS workbook")
                    }
                    return try XLSXWorkbookParser.parse(reader: reader)
                }
            } else {
                let data = try VerifiedFileStaging.contents(
                    of: snapshot, maximumBytes: 1_073_741_824, describedAs: "the workbook source")
                guard LegacyXLSWorkbookParser.looksLikeXLS(data) else {
                    throw SpreadsheetError("the input is not an XLSX, XLS or ODS workbook")
                }
                workbook = try LegacyXLSWorkbookParser.parse(data)
            }
            let fingerprint = try ConversionFileFingerprint.read(snapshot)
            return SpreadsheetContentSummary(
                sourceIdentity: ConversionSourceIdentity(
                    name: inputURL.lastPathComponent,
                    sha256: fingerprint.sha256, byteCount: fingerprint.byteCount, unavailableReason: nil),
                sheets: workbook.summaries, previews: workbook.contentSelectionPreviews)
        }
    }

    let supportedFormatDescriptors: [SupportedFormat] = [
        SupportedFormat(
            format: .ods,
            fileExtensions: ["ods"],
            containerKind: .file,
            requiredTools: []
        ),
        SupportedFormat(
            format: .xlsx,
            fileExtensions: ["xlsx", "xlsm", "xltx", "xltm"],
            containerKind: .file,
            requiredTools: []
        ),
        SupportedFormat(
            format: .xls,
            fileExtensions: ["xls"],
            containerKind: .file,
            requiredTools: []
        ),
    ]

    func inspectInput(at inputURL: URL) throws -> AdapterInputDetection {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: inputURL.path, isDirectory: &isDirectory),
            !isDirectory.boolValue
        else {
            return .noMatch
        }

        let extensionFormat: InputFormat? =
            switch inputURL.pathExtension.lowercased() {
            case "ods": .ods
            case "xlsx", "xlsm", "xltx", "xltm": .xlsx
            case "xls": .xls
            default: nil
            }
        guard try ZIPArchiveInspector.looksLikeZIP(at: inputURL) else {
            do {
                // Zuerst nur der Dateikopf: Ohne OLE-Signatur ist die Datei
                // kein Compound-Dokument und damit kein XLS. Die Erkennung
                // läuft für JEDE Nicht-ZIP-Datei durch diesen Zweig — ein
                // großes PDF oder Video würde sonst vollständig in den Speicher
                // gelesen, nur um an acht Bytes zu scheitern.
                let header = try VerifiedFileStaging.prefix(
                    of: inputURL,
                    maximumBytes: 1_073_741_824,
                    prefixBytes: LegacyXLSWorkbookParser.compoundDocumentSignature.count,
                    describedAs: "the XLS source"
                )
                guard LegacyXLSWorkbookParser.hasCompoundDocumentSignature(header) else {
                    return extensionFormat == .xls
                        ? .invalid(
                            format: .xls,
                            priority: 108,
                            reason: "the OLE compound-document header is invalid"
                        )
                        : .noMatch
                }
                // GELESEN, nicht abgebildet — und Prüfung wie Bytes hängen an
                // demselben Deskriptor. Vorher prüfte `resourceValues` den
                // aufgelösten PFAD und `Data(contentsOf:options:
                // [.mappedIfSafe])` bildete die fremde Quelle danach ab: Kürzt
                // ein Abgleichdienst sie während der Erkennung, beendet SIGBUS
                // den ganzen Prozess, und kein `catch` fängt das ab. Der
                // ZIP-Leser trennt fremdes Original und eigene Arbeitskopie
                // längst so. Ein Symlink auf eine
                // gültige XLS-Datei bleibt erlaubt: `open` folgt ihm, und
                // `fstat` beschreibt danach die Datei dahinter.
                let data = try VerifiedFileStaging.contents(
                    of: inputURL,
                    maximumBytes: 1_073_741_824,
                    describedAs: "the XLS source"
                )
                if LegacyXLSWorkbookParser.looksLikeXLS(data) {
                    let workbook = try LegacyXLSWorkbookParser.parse(data)
                    return .match(
                        AdapterInputInspection(
                            format: .xls,
                            priority: 108,
                            expectedWarnings: try warnings(for: workbook, format: .xls)
                        )
                    )
                }
            } catch {
                if extensionFormat == .xls {
                    return .invalid(
                        format: .xls,
                        priority: 108,
                        reason: error.localizedDescription
                    )
                }
            }
            return extensionFormat.map {
                .invalid(
                    format: $0,
                    priority: 108,
                    reason: "the ZIP package signature is missing"
                )
            } ?? .noMatch
        }

        do {
            let package = try ZIPArchiveInspector.packageContents(
                at: inputURL,
                entryNames: ["mimetype", "content.xml", "styles.xml"]
            )
            if package.entryNames.contains("mimetype"),
                package.entryNames.contains("content.xml"),
                let mimetype = package.entries["mimetype"].map({
                    String(decoding: $0, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }),
                mimetype == "application/vnd.oasis.opendocument.spreadsheet"
            {
                let workbook = try ODSWorkbookParser.parse(
                    package.entries["content.xml"]!, styles: package.entries["styles.xml"])
                return .match(
                    AdapterInputInspection(
                        format: .ods,
                        priority: 108,
                        expectedWarnings: try warnings(for: workbook, format: .ods)
                    )
                )
            }
            if let kind = try XLSXWorkbookParser.spreadsheetKind(packageAt: inputURL) {
                let workbook = try XLSXWorkbookParser.parse(packageAt: inputURL)
                return .match(
                    AdapterInputInspection(
                        format: .xlsx,
                        priority: 108,
                        expectedWarnings: try warnings(for: workbook, format: .xlsx, kind: kind)
                    )
                )
            }
            return extensionFormat.map {
                .invalid(
                    format: $0,
                    priority: 108,
                    reason: "the required spreadsheet-package metadata is missing or invalid"
                )
            } ?? .noMatch
        } catch {
            return extensionFormat.map {
                .invalid(
                    format: $0,
                    priority: 108,
                    reason: error.localizedDescription
                )
            } ?? .noMatch
        }
    }

    func convert(_ context: AdapterConversionContext) throws -> StagedConversionResult {
        guard context.format == .ods || context.format == .xlsx || context.format == .xls else {
            throw ConversionError.unsupportedInput(context.inputURL)
        }
        let stagedInput: URL
        var workbook: SpreadsheetWorkbook
        var xlsxKind: OOXMLSpreadsheetKind?
        var packageReader: ZIPPackageReader?
        do {
            if context.format == .xls {
                stagedInput = context.workDirectory.appendingPathComponent("verified-source.xls")
                // Die Größenprüfung bindet sich an die geöffnete Datei und gilt
                // auch während des Kopierens.
                do {
                    try VerifiedFileStaging.stage(
                        from: context.resolvedInputURL,
                        to: stagedInput,
                        maximumBytes: 1_073_741_824,
                        describedAs: "the XLS source"
                    )
                } catch let error as VerifiedFileStaging.StagingError
                    where error.kind == .source
                {
                    throw SpreadsheetError(error.reason)
                } catch let error as VerifiedFileStaging.StagingError {
                    throw ConversionError.fileSystemFailure(error.reason)
                }
                workbook = try LegacyXLSWorkbookParser.parse(
                    Data(contentsOf: stagedInput, options: [.mappedIfSafe])
                )
            } else {
                let reader = try ZIPArchiveInspector.openVerifiedPackage(
                    from: context.resolvedInputURL,
                    into: context.workDirectory,
                    named: "verified-source.\(context.format.rawValue)"
                )
                stagedInput = reader.url
                packageReader = reader
                if context.format == .ods {
                    let package = try reader.contents(
                        entryNames: ["mimetype", "content.xml", "styles.xml"]
                    )
                    guard let content = package.entries["content.xml"],
                        let mimetype = package.entries["mimetype"].map({
                            String(decoding: $0, as: UTF8.self)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                        }),
                        mimetype == "application/vnd.oasis.opendocument.spreadsheet"
                    else {
                        throw SpreadsheetError("the verified ODS package changed after inspection")
                    }
                    workbook = try ODSWorkbookParser.parse(content, styles: package.entries["styles.xml"])
                } else {
                    guard let kind = try XLSXWorkbookParser.spreadsheetKind(reader: reader) else {
                        throw SpreadsheetError("the verified XLSX package changed after inspection")
                    }
                    xlsxKind = kind
                    workbook = try XLSXWorkbookParser.parse(reader: reader)
                }
            }
        } catch let error as ConversionError {
            throw error
        } catch {
            throw ConversionError.invalidInput(
                context.inputURL,
                format: context.format,
                reason: error.localizedDescription
            )
        }

        let markdownName: String
        do {
            if let selection = context.options.spreadsheetSelection {
                workbook = try workbook.selecting(selection)
            }
            if context.format == .xlsx {
                markdownName = try SpreadsheetMarkdownRenderer.write(workbook, context: context)
            } else {
                let markdown = try SpreadsheetMarkdownRenderer.render(
                    workbook, sourceURL: context.inputURL, style: context.options.spreadsheetRendering)
                markdownName = try context.writeMarkdown(markdown)
            }
        } catch let error as ConversionError {
            throw error
        } catch {
            throw ConversionError.invalidInput(
                context.inputURL,
                format: context.format,
                reason: error.localizedDescription
            )
        }
        let metadata: DocumentMetadata
        switch context.format {
        case .ods:
            metadata =
                packageReader.map { PackageMetadataParser.read(from: $0, entryName: "meta.xml") }
                ?? DocumentMetadata()
        case .xlsx:
            metadata =
                packageReader.map { PackageMetadataParser.read(from: $0, entryName: "docProps/core.xml") }
                ?? DocumentMetadata()
        default:
            // Das BIFF-SummaryInformation-Stream von XLS wird nicht gelesen.
            metadata = DocumentMetadata()
        }
        return StagedConversionResult(
            markdownRelativePath: markdownName,
            assetRelativePaths: [],
            warnings: try warnings(
                for: workbook, format: context.format, kind: xlsxKind, includeLocations: true),
            metadata: metadata
        )
    }

    private func warnings(
        for workbook: SpreadsheetWorkbook,
        format: InputFormat,
        kind: OOXMLSpreadsheetKind? = nil,
        includeLocations: Bool = false
    ) throws -> [ConversionWarning] {
        var result = [ConversionWarning]()
        if kind?.hasMacros == true {
            result.append(.spreadsheetMacrosNotPreserved)
        }
        if kind?.isTemplate == true {
            result.append(.spreadsheetTemplateSemanticsNotPreserved)
        }
        if workbook.hasFlattenedMerges {
            result.append(.spreadsheetMergesFlattened)
        }
        if workbook.hasFormulaWithoutResult {
            result.append(.spreadsheetFormulaResultMissing)
        }
        if workbook.hasUnsupportedObjects {
            result.append(.spreadsheetUnsupportedObjects)
        }
        if format == .xls {
            result.append(.legacySpreadsheetPotentialLoss)
        }
        guard includeLocations else { return result }
        result += workbook.locatedDiagnostics
        var detailed = 0
        var omittedFormulas = 0
        for sheet in workbook.sheets {
            for (rowIndex, row) in sheet.rows.enumerated() {
                try ConversionExecution.check()
                let columns = row.storedColumns
                for index in 0..<(columns?.count ?? row.count) {
                    let columnIndex = columns?[index] ?? index
                    let cell = row[columnIndex]
                    guard cell.formula != nil, cell.displayText.isEmpty else { continue }
                    guard detailed < 256 else {
                        omittedFormulas += 1
                        continue
                    }
                    var column = columnIndex + sheet.originColumn + 1
                    var name = ""
                    while column > 0 {
                        column -= 1
                        name = String(UnicodeScalar(65 + column % 26)!) + name
                        column /= 26
                    }
                    result.append(
                        ConversionWarning.spreadsheetFormulaResultMissing.at(
                            ConversionLocation(
                                sheet: sheet.name, cell: "\(name)\(rowIndex + sheet.originRow + 1)",
                                sheetIndex: sheet.selectionLabel == nil ? nil : sheet.sourceIndex)))
                    detailed += 1
                }
            }
        }
        if workbook.omittedDiagnosticCount > 0 || omittedFormulas > 0 {
            result.append(
                ConversionWarning(
                    code: "diagnostics.locationsLimited",
                    message:
                        "Location details are limited to the first 256 package warnings and 256 missing formula results; \(workbook.omittedDiagnosticCount) further package locations and \(omittedFormulas) further formula locations were omitted. Summary warnings still apply to the whole workbook.",
                    omittedCount: workbook.omittedDiagnosticCount + omittedFormulas))
        }
        return result
    }

    private struct SpreadsheetError: LocalizedError {
        let reason: String
        init(_ reason: String) { self.reason = reason }
        var errorDescription: String? { reason }
    }
}
