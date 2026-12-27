#if os(macOS)
import CoreGraphics
import Foundation
import PDFKit

/// Liest PDFs ausschließlich über die macOS-Systemframeworks. Textseiten bleiben
/// bei PDFKit; nur Seiten ohne ausreichend eingebetteten Text werden lokal
/// gerendert und durch Vision gelesen.
struct PDFAdapter: DocumentConversionAdapter {
    let supportedFormatDescriptors: [SupportedFormat] = [PlatformFormatDescriptors.pdf]

    func inspectInput(at inputURL: URL) throws -> AdapterInputDetection {
        let hasPDFExtension = inputURL.pathExtension.lowercased() == "pdf"
        let resolvedURL = inputURL.resolvingSymlinksInPath()

        do {
            let prefix = try VerifiedFileStaging.prefix(
                of: resolvedURL,
                maximumBytes: PDFImportLimits.maximumSourceBytes,
                prefixBytes: PDFImportLimits.signatureBytes,
                describedAs: "the PDF source"
            )
            guard prefix.range(of: Data("%PDF-".utf8)) != nil else {
                throw PDFAdapterError("the PDF signature is missing")
            }
            _ = try VerifiedFileStaging.withTemporaryCopy(
                of: resolvedURL,
                maximumBytes: PDFImportLimits.maximumSourceBytes,
                describedAs: "the PDF source",
                fileExtension: "pdf"
            ) { snapshot in
                try validatedDocument(at: snapshot)
            }
            return .match(
                AdapterInputInspection(
                    format: .pdf,
                    priority: 107,
                    expectedWarnings: [.pdfLayoutNotPreserved]
                )
            )
        } catch {
            return hasPDFExtension
                ? .invalid(format: .pdf, priority: 107, reason: error.localizedDescription)
                : .noMatch
        }
    }

    func inspectContents(at inputURL: URL, maximumPages: Int) throws -> PDFContentSummary {
        guard (1...PDFContentSummary.maximumSummaryPages).contains(maximumPages) else {
            throw PDFAdapterError(
                "the PDF overview limit must be between 1 and \(PDFContentSummary.maximumSummaryPages)")
        }
        return try VerifiedFileStaging.withTemporaryCopy(
            of: inputURL.resolvingSymlinksInPath(),
            maximumBytes: PDFImportLimits.maximumSourceBytes, describedAs: "the PDF source",
            fileExtension: "pdf"
        ) { snapshot in
            let document = try validatedDocument(at: snapshot)
            let fingerprint = try ConversionFileFingerprint.read(snapshot)
            var pages: [PDFPageSummary] = []
            for index in 0..<min(maximumPages, document.pageCount) {
                try ConversionExecution.check()
                guard let page = document.page(at: index) else {
                    throw PDFAdapterError("the PDF page \(index + 1) is unreadable")
                }
                let box = page.bounds(for: .mediaBox)
                let validSize = box.width.isFinite && box.height.isFinite && box.width > 0 && box.height > 0
                pages.append(
                    PDFPageSummary(
                        number: index + 1, label: boundedPageLabel(page.label),
                        width: validSize ? Double(box.width) : nil,
                        height: validSize ? Double(box.height) : nil))
            }
            return PDFContentSummary(
                sourceIdentity: ConversionSourceIdentity(
                    name: inputURL.lastPathComponent,
                    sha256: fingerprint.sha256, byteCount: fingerprint.byteCount, unavailableReason: nil),
                pageCount: document.pageCount, pages: pages, pagesTruncated: pages.count < document.pageCount)
        }
    }

    private func boundedPageLabel(_ label: String?) -> String? {
        guard let label else { return nil }
        guard label.utf8.count > 256 else { return label }
        var bytes = Data(label.utf8.prefix(253))
        for _ in 0..<3 where String(data: bytes, encoding: .utf8) == nil { bytes.removeLast() }
        return (String(data: bytes, encoding: .utf8) ?? "") + "…"
    }

    func convert(_ context: AdapterConversionContext) throws -> StagedConversionResult {
        guard context.format == .pdf else {
            throw ConversionError.unsupportedInput(context.inputURL)
        }

        let stagedInput = context.workDirectory.appendingPathComponent("verified-source.pdf")
        do {
            try VerifiedFileStaging.stage(
                from: context.resolvedInputURL,
                to: stagedInput,
                maximumBytes: PDFImportLimits.maximumSourceBytes,
                describedAs: "the PDF source"
            )
        } catch let error as VerifiedFileStaging.StagingError where error.kind == .source {
            throw ConversionError.invalidInput(
                context.inputURL,
                format: .pdf,
                reason: error.reason
            )
        } catch let error as VerifiedFileStaging.StagingError {
            throw ConversionError.fileSystemFailure(error.reason)
        } catch {
            throw ConversionError.fileSystemFailure(error.localizedDescription)
        }

        let document: PDFDocument
        do {
            document = try validatedDocument(at: stagedInput)
        } catch {
            throw ConversionError.invalidInput(
                context.inputURL,
                format: .pdf,
                reason: "the verified PDF source changed after inspection: \(error.localizedDescription)"
            )
        }

        let extracted: PDFExtraction
        do {
            extracted = try extractText(from: document, options: context.options)
        } catch {
            throw ConversionError.invalidInput(
                context.inputURL,
                format: .pdf,
                reason: error.localizedDescription
            )
        }

        let markdown: String
        var annotationWarnings: [ConversionWarning] = []
        do {
            let annotations = PDFAnnotations(document: document, selectedPages: Set(extracted.pageNumbers))
            markdown = try renderedMarkdown(
                from: extracted.pages, pageNumbers: extracted.pageNumbers, sourceURL: context.inputURL,
                isStructured: extracted.isStructured, retainedSources: extracted.retainedSources,
                annotations: annotations)
            annotationWarnings = annotations.warnings
        } catch {
            throw ConversionError.invalidInput(
                context.inputURL,
                format: .pdf,
                reason: error.localizedDescription
            )
        }
        let markdownName = try context.writeMarkdown(markdown)

        var warnings = [ConversionWarning.pdfLayoutNotPreserved]
        if extracted.usedOCR {
            warnings.append(.pdfOCRApplied)
        }
        if extracted.hadOCRFailure
            && !extracted.diagnostics.contains(where: { $0.code == ConversionWarning.pdfOCRFailed.code })
        {
            warnings.append(.pdfOCRFailed)
        }
        if extracted.hasPageWithoutText
            && !extracted.diagnostics.contains(where: {
                $0.code == ConversionWarning.pdfPageTextUnavailable.code
            })
        {
            warnings.append(.pdfPageTextUnavailable)
        }
        return StagedConversionResult(
            markdownRelativePath: markdownName,
            assetRelativePaths: [],
            warnings: warnings + extracted.diagnostics + annotationWarnings,
            metadata: Self.metadata(of: document)
        )
    }

    /// Das Info-Wörterbuch des PDFs; PDFKit liefert Daten schon als `Date`.
    private static func metadata(of document: PDFDocument) -> DocumentMetadata {
        let attributes = document.documentAttributes ?? [:]
        func string(_ key: PDFDocumentAttribute) -> String? {
            attributes[key] as? String
        }
        func date(_ key: PDFDocumentAttribute) -> Date? {
            attributes[key] as? Date
        }
        return DocumentMetadata(
            title: string(.titleAttribute),
            author: string(.authorAttribute),
            subject: string(.subjectAttribute),
            keywords: (attributes[PDFDocumentAttribute.keywordsAttribute] as? [String])
                ?? string(.keywordsAttribute).map(DocumentMetadata.splitKeywords) ?? [],
            created: date(.creationDateAttribute),
            modified: date(.modificationDateAttribute)
        )
    }

    private func validatedDocument(at url: URL) throws -> PDFDocument {
        // Regularität, Größe und Signatur hängen an EINEM Deskriptor. Vorher
        // beschrieb `resourceValues` den Pfad und `FileHandle` öffnete ihn
        // danach ein zweites Mal — ohne `O_NONBLOCK`, sodass eine
        // untergeschobene FIFO das Öffnen ohne Zeitgrenze anhalten konnte.
        try VerifiedFile.open(at: url, failure: Self.sourceFailure) { source in
            guard source.isRegularFile else {
                throw PDFAdapterError("the PDF source is not a regular file")
            }
            guard source.info.st_size <= Int64(PDFImportLimits.maximumSourceBytes) else {
                throw PDFAdapterError("the PDF source exceeds the supported size limit")
            }
            guard try hasPDFSignature(source) else {
                throw PDFAdapterError("the PDF signature is missing")
            }
        }
        // PDFKit öffnet den Pfad selbst; der Aufrufer übergibt ihm deshalb nur
        // eine private Kopie, die aus dem geprüften Deskriptor entstanden ist.
        guard let document = PDFDocument(url: url) else {
            throw PDFAdapterError("the PDF document is damaged or unreadable")
        }
        guard !document.isEncrypted else {
            throw PDFAdapterError("password-protected PDFs are not supported")
        }
        guard !document.isLocked else {
            throw PDFAdapterError("the PDF document is locked")
        }
        guard document.pageCount > 0 else {
            throw PDFAdapterError("the PDF document contains no pages")
        }
        guard document.pageCount <= PDFImportLimits.maximumPages else {
            throw PDFAdapterError("the PDF document exceeds the supported page limit")
        }
        return document
    }

    /// Ein PDF darf einen Vorspann haben; `%PDF-` muss deshalb nur innerhalb
    /// der ersten Bytes stehen, nicht ganz am Anfang.
    private func hasPDFSignature(_ source: VerifiedFile) throws -> Bool {
        var bytes = [UInt8](repeating: 0, count: PDFImportLimits.signatureBytes)
        let readTotal = try bytes.withUnsafeMutableBytes { raw in
            try source.readFully(into: raw)
        }
        return Data(bytes[0..<readTotal]).range(of: Data("%PDF-".utf8)) != nil
    }

    private static func sourceFailure(_ reason: VerifiedFile.Failure) -> Error {
        switch reason {
        case .couldNotOpen(let detail):
            PDFAdapterError("the PDF source could not be opened: \(detail)")
        case .couldNotInspect:
            PDFAdapterError("the PDF source could not be inspected")
        case .couldNotRead:
            PDFAdapterError("the PDF source could not be read")
        }
    }

    private func extractText(from document: PDFDocument, options: ConversionOptions) throws -> PDFExtraction {
        let indices =
            try options.pdfPages?.zeroBasedIndices(itemCount: document.pageCount)
            ?? Array(0..<document.pageCount)
        if options.pdfLayout == .legacy
            && (options.ocrMethod == .standard || options.pdfTextRecognition == .disabled)
        {
            return try extractLegacyText(from: document, options: options, indices: indices)
        }
        var pages = [[PDFTextLine]]()
        var structuredPages: [Int: String] = [:]
        var bounds = [CGRect]()
        var plans = [OCRPlan]()
        var diagnostics = BoundedConversionDiagnostics()
        var sourceBytes = 0
        for (outputIndex, index) in indices.enumerated() {
            try ConversionExecution.report(unit: .page, completed: outputIndex, total: indices.count)
            guard let page = document.page(at: index) else {
                throw PDFAdapterError("the PDF page \(index + 1) is unreadable")
            }
            let text = ExtractedText.normalized(page.string ?? "")
            try accountText(text, totalBytes: &sourceBytes)
            let box = page.bounds(for: .mediaBox)
            let lines = try PDFTextLayout.lines(on: page)
            pages.append(lines)
            bounds.append(box)
            if lines.count == 1, lines[0].bounds == box, !text.isEmpty {
                diagnostics.append(
                    ConversionWarning(
                        code: "pdf.layoutFallback",
                        message:
                            "The original PDF text order was retained because page geometry could not be reconstructed safely.",
                        location: ConversionLocation(page: index + 1)))
            }
            // Ein digitaler Kopf beweist nicht, dass der Hauptteil digital ist.
            // Große Bildressourcen lösen deshalb ebenfalls lokale OCR aus.
            let needsOCR =
                options.pdfTextRecognition == .always
                || (options.pdfTextRecognition == .automatic
                    && (text.count < PDFImportLimits.minimumEmbeddedTextCharacters
                        || PDFImageResources.containsScanCandidate(on: page)))
            if needsOCR {
                plans.append(
                    OCRPlan(
                        index: index, outputIndex: outputIndex, page: page,
                        dimensions: try rasterDimensions(for: page)))
                if options.ocrMethod == .structured && options.pdfLayout == .legacy {
                    diagnostics.append(
                        ConversionWarning(
                            code: "pdf.structuredLayoutRetained",
                            message:
                                "Structured OCR uses spatial merging to protect digital PDF text; legacy ordering does not modify OCR pages.",
                            location: ConversionLocation(page: index + 1)))
                }
            } else if options.pdfLayout == .legacy {
                structuredPages[outputIndex] = MarkdownEscaping.literalBlock(text)
            }
        }
        guard plans.reduce(0, { $0 + $1.dimensions.pixelCount }) <= PDFImportLimits.maximumOCRPixels else {
            throw PDFAdapterError("the PDF pages selected for OCR exceed the pixel budget")
        }
        var failed = false
        for plan in plans {
            try ConversionExecution.report(unit: .page, completed: plan.outputIndex, total: indices.count)
            do {
                let box = bounds[plan.outputIndex]
                let original = pages[plan.outputIndex].flatMap { source -> [PDFTextLine] in
                    guard source.bounds == box else { return [source] }
                    guard let text = plan.page.string,
                        let selection = plan.page.selection(
                            for: NSRange(location: 0, length: text.utf16.count))
                    else { return [] }
                    return selection.selectionsByLine().compactMap { selection in
                        let bounds = selection.bounds(for: plan.page)
                        guard let text = selection.string, !bounds.isNull, !bounds.isEmpty,
                            bounds != box, bounds.minX.isFinite, bounds.minY.isFinite,
                            bounds.width.isFinite, bounds.height.isFinite
                        else { return nil }
                        return PDFTextLine(text: text, bounds: bounds)
                    }
                }
                let image = try rasterImage(in: plan.page, dimensions: plan.dimensions)
                let result = try DocumentOCR.recognize(
                    in: image, languages: options.ocrLanguages, method: options.ocrMethod)
                let location = ConversionLocation(page: plan.index + 1)
                if options.ocrMethod == .structured {
                    // Fehlen sichere Einzelpositionen, schützt die ganze digitale
                    // Seite den Originaltext vor einer widersprechenden Ersetzung.
                    let digital =
                        StructuredOCRRendering.inventory(original.map(\.text))
                            == StructuredOCRRendering.inventory(pages[plan.outputIndex].map(\.text))
                        ? original : pages[plan.outputIndex]
                    if let structured = result.structured,
                        let merged = try PDFStructuredOCRMerge.merge(
                            structured, original: digital, bounds: box)
                    {
                        try accountText(merged, totalBytes: &sourceBytes)
                        structuredPages[plan.outputIndex] = merged
                        for warning in result.diagnostics { diagnostics.append(warning.at(location)) }
                        if options.pdfRemoveHeadersFooters || options.pdfDehyphenate {
                            diagnostics.append(
                                ConversionWarning(
                                    code: "pdf.structuredLayoutRetained",
                                    message:
                                        "Structured OCR keeps its recognized paragraphs, lists and tables; margin removal and dehyphenation do not modify these pages.",
                                    location: location))
                        }
                        continue
                    }
                    let standard: VisionTextRecognition
                    if let fallback = result.standard {
                        standard = fallback
                        for warning in result.diagnostics { diagnostics.append(warning.at(location)) }
                    } else {
                        diagnostics.append(
                            ConversionWarning(
                                code: "ocr.structuredFallback",
                                message:
                                    "Structured OCR could not be merged safely with digital PDF text. Standard local OCR was used instead.",
                                location: location))
                        standard = try VisionTextRecognizer.recognize(
                            in: image, languages: options.ocrLanguages)
                    }
                    let supplement = try PDFStructuredOCRMerge.supplementaryLines(
                        standard, original: digital, bounds: box)
                    if supplement.conflict {
                        diagnostics.append(PDFStructuredOCRMerge.conflictWarning.at(location))
                    }
                    for line in supplement.lines {
                        try accountText(line.text, totalBytes: &sourceBytes)
                        pages[plan.outputIndex].append(line)
                    }
                    continue
                }
                guard let recognized = result.standard else {
                    throw PDFAdapterError("the standard OCR result is missing")
                }
                let supplements = try Self.standardOCRLines(recognized, original: original, bounds: box)
                for line in supplements {
                    try accountText(line.text, totalBytes: &sourceBytes)
                    pages[plan.outputIndex].append(line)
                }
            } catch {
                try ConversionExecution.check()
                if error is PDFAdapterError { throw error }
                if error is PDFStructuredOCRMerge.Failure {
                    throw PDFAdapterError(error.localizedDescription)
                }
                failed = true
                if let failure = error as? DocumentOCR.FallbackFailure {
                    diagnostics.append(failure.diagnostic.at(ConversionLocation(page: plan.index + 1)))
                }
                diagnostics.append(
                    ConversionWarning.pdfOCRFailed.at(ConversionLocation(page: plan.index + 1)))
            }
        }
        var retainedSources: [Int: String] = [:]
        if options.pdfRemoveHeadersFooters {
            try ConversionExecution.check()
            let filtered = PDFTextLayout.removingRepeatedMargins(pages, bounds: bounds)
            for index in pages.indices where structuredPages[index] == nil {
                if filtered[index].count != pages[index].count {
                    retainedSources[index] = filtered[index].map(\.text).joined(separator: "\n")
                    diagnostics.append(
                        ConversionWarning(
                            code: "pdf.repeatedMarginRemoved",
                            message: "Repeated text at the page margin was removed by request.",
                            location: ConversionLocation(page: indices[index] + 1)))
                }
                pages[index] = filtered[index]
            }
        }
        // Die Aufbereitung aller Seiten lief bisher ohne jede Abbruchprüfung.
        // Bei einem tausendseitigen PDF wurde ein Abbruch erst danach wirksam.
        let bodyFont = PDFStructuredLayout.bodyFont(in: pages)
        let headingSizes = Set(
            pages.flatMap { $0 }.compactMap { line -> CGFloat? in
                guard let bodyFont, let size = line.fontSize, size > bodyFont else { return nil }
                return size
            }
        ).sorted(by: >)
        let textPages = try pages.indices.map { index -> String in
            try ConversionExecution.check()
            if let structured = structuredPages[index] { return structured }
            guard let page = document.page(at: indices[index]) else {
                throw PDFAdapterError("the PDF page is unreadable")
            }
            let rendered = PDFStructuredLayout.render(
                pages[index], page: page, bodyFont: bodyFont,
                headingSizes: headingSizes, hardHyphens: options.pdfDehyphenate)
            if rendered.ambiguous {
                diagnostics.append(
                    ConversionWarning(
                        code: "pdf.layoutAmbiguous",
                        message: "Aligned text may be a table or parallel columns; row order was retained.",
                        location: ConversionLocation(page: indices[index] + 1)))
            }
            return rendered.markdown
        }
        for index in textPages.indices where textPages[index].isEmpty {
            diagnostics.append(
                ConversionWarning.pdfPageTextUnavailable.at(ConversionLocation(page: indices[index] + 1)))
        }
        try ConversionExecution.report(unit: .page, completed: indices.count, total: indices.count)
        return PDFExtraction(
            pages: textPages, pageNumbers: indices.map { $0 + 1 }, usedOCR: !plans.isEmpty,
            hadOCRFailure: failed,
            hasPageWithoutText: textPages.contains { $0.isEmpty }, diagnostics: diagnostics.result,
            isStructured: true, retainedSources: retainedSources)
    }

    static func standardOCRLines(_ recognition: TextRecognition, original: [PDFTextLine], bounds: CGRect)
        throws -> [PDFTextLine]
    {
        let candidates = recognition.lines.map { line in
            let rectangle = CGRect(
                x: bounds.minX + line.bounds.minX * bounds.width,
                y: bounds.minY + line.bounds.minY * bounds.height,
                width: line.bounds.width * bounds.width, height: line.bounds.height * bounds.height)
            return PDFTextLine(text: line.text, bounds: rectangle)
        }
        let splitDuplicates = try splitOCRDuplicateIndices(
            recognition, candidates: candidates, original: original)
        return try candidates.indices.compactMap { index in
            try ConversionExecution.check()
            guard !splitDuplicates.contains(index) else { return nil }
            let candidate = candidates[index]
            let key = recognition.lines[index].recognized.trimmingCharacters(in: .whitespacesAndNewlines)
            return original.contains(where: { source in
                source.bounds.intersects(candidate.bounds)
                    && source.text.trimmingCharacters(in: .whitespacesAndNewlines) == key
            }) ? nil : candidate
        }
    }

    private static func splitOCRDuplicateIndices(
        _ recognition: TextRecognition, candidates: [PDFTextLine], original: [PDFTextLine]
    ) throws -> Set<Int> {
        guard candidates.count >= 2, !original.isEmpty, candidates.count <= 1_000_000 / original.count else {
            return []
        }
        func key(_ text: String) -> String {
            text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var duplicates = Set<Int>()
        for source in original {
            try ConversionExecution.check()
            let row = source.bounds
            let edgeTolerance = max(2, row.height / 3)
            // Vision trennt weit auseinander stehende Zellen, die PDFKit als
            // eine Zeile liest. Nur die vollständig belegte Zeile darf entfallen.
            let fragments = candidates.indices.filter { index in
                let rect = candidates[index].bounds
                return abs(rect.midY - row.midY) <= min(rect.height, row.height) * 0.4
                    && rect.minX >= row.minX - edgeTolerance && rect.maxX <= row.maxX + edgeTolerance
            }.sorted { candidates[$0].bounds.minX < candidates[$1].bounds.minX }
            guard fragments.count >= 2, let first = fragments.first, let last = fragments.last,
                abs(candidates[first].bounds.minX - row.minX) <= edgeTolerance,
                abs(candidates[last].bounds.maxX - row.maxX) <= edgeTolerance,
                zip(fragments, fragments.dropFirst()).allSatisfy({
                    candidates[$0].bounds.maxX <= candidates[$1].bounds.minX
                }),
                key(fragments.map { recognition.lines[$0].recognized }.joined(separator: " "))
                    == key(source.text)
            else { continue }
            duplicates.formUnion(fragments)
        }
        return duplicates
    }

    private func extractLegacyText(from document: PDFDocument, options: ConversionOptions, indices: [Int])
        throws -> PDFExtraction
    {
        var pages = [String]()
        var ocrPlans = [OCRPlan]()
        var extractedTextBytes = 0
        var diagnostics = BoundedConversionDiagnostics()

        for (outputIndex, pageIndex) in indices.enumerated() {
            try ConversionExecution.report(unit: .page, completed: outputIndex, total: indices.count)
            guard let page = document.page(at: pageIndex) else {
                throw PDFAdapterError("the PDF page \(pageIndex + 1) is unreadable")
            }
            let extractedText = ExtractedText.normalized(page.string ?? "")
            if options.pdfTextRecognition == .disabled
                || (options.pdfTextRecognition == .automatic
                    && extractedText.count >= PDFImportLimits.minimumEmbeddedTextCharacters)
            {
                try accountText(extractedText, totalBytes: &extractedTextBytes)
                pages.append(extractedText)
            } else {
                let dimensions = try rasterDimensions(for: page)
                ocrPlans.append(
                    OCRPlan(index: pageIndex, outputIndex: outputIndex, page: page, dimensions: dimensions))
                // Der wenige eingebettete Text bleibt als Rückfall stehen.
                // Liefert die OCR nichts oder scheitert sie, ist er weiterhin
                // das, was im Dokument steht — ihn zu verwerfen wäre
                // Inhaltsverlust.
                try accountText(extractedText, totalBytes: &extractedTextBytes)
                pages.append(extractedText)
            }
        }

        let plannedPixels = ocrPlans.reduce(0) { partial, plan in
            partial + plan.dimensions.pixelCount
        }
        guard plannedPixels <= PDFImportLimits.maximumOCRPixels else {
            throw PDFAdapterError("the PDF pages selected for OCR exceed the pixel budget")
        }

        var hadOCRFailure = false
        for plan in ocrPlans {
            try ConversionExecution.report(unit: .page, completed: plan.outputIndex, total: indices.count)
            let recognizedText: String
            do {
                recognizedText = try recognizeText(
                    in: plan.page, dimensions: plan.dimensions, languages: options.ocrLanguages
                ).text
            } catch {
                try ConversionExecution.check()
                hadOCRFailure = true
                diagnostics.append(
                    ConversionWarning.pdfOCRFailed.at(ConversionLocation(page: plan.index + 1)))
                continue
            }
            // Hat die OCR nichts gefunden, bleibt der eingebettete Rückfall
            // stehen statt einer leeren Seite.
            guard !recognizedText.isEmpty else { continue }
            // Der Rückfall wird ersetzt, also gibt er seinen Anteil am Budget
            // wieder frei.
            extractedTextBytes -= pages[plan.outputIndex].lengthOfBytes(using: .utf8)
            try accountText(recognizedText, totalBytes: &extractedTextBytes)
            pages[plan.outputIndex] = recognizedText
        }
        try ConversionExecution.report(unit: .page, completed: indices.count, total: indices.count)
        for index in pages.indices where pages[index].isEmpty {
            diagnostics.append(
                ConversionWarning.pdfPageTextUnavailable.at(ConversionLocation(page: indices[index] + 1)))
        }
        return PDFExtraction(
            pages: pages,
            pageNumbers: indices.map { $0 + 1 },
            usedOCR: !ocrPlans.isEmpty,
            hadOCRFailure: hadOCRFailure,
            hasPageWithoutText: pages.contains { $0.isEmpty }, diagnostics: diagnostics.result
        )
    }

    private func accountText(_ text: String, totalBytes: inout Int) throws {
        let byteCount = text.lengthOfBytes(using: .utf8)
        guard byteCount <= PDFImportLimits.maximumExtractedTextBytes - totalBytes else {
            throw PDFAdapterError("the PDF text exceeds the supported size limit")
        }
        totalBytes += byteCount
    }

    func rasterDimensions(for page: PDFPage) throws -> RasterDimensions {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width.isFinite, bounds.height.isFinite,
            bounds.minX.isFinite, bounds.minY.isFinite,
            bounds.width > 0, bounds.height > 0
        else {
            throw PDFAdapterError("a PDF page has invalid dimensions")
        }
        let fullResolutionPixels =
            bounds.width * bounds.height * PDFImportLimits.ocrScale
            * PDFImportLimits.ocrScale
        guard fullResolutionPixels.isFinite, fullResolutionPixels > 0 else {
            throw PDFAdapterError("a PDF page exceeds the OCR pixel budget")
        }
        // Das Budget gilt für die aufgerundeten Rastermaße. Die größte
        // zulässige lange Kante suchen, ohne die Zielauflösung doppelt in
        // die Flächenrechnung einzubeziehen oder beim Runden zu überschreiten.
        let longestEdge = max(bounds.width, bounds.height)
        var lower = 1
        var upper = Int(
            min(
                CGFloat(PDFImportLimits.maximumRasterDimension),
                ceil(longestEdge * PDFImportLimits.ocrScale)))
        while lower < upper {
            let edge = lower + (upper - lower + 1) / 2
            let candidateScale = min(PDFImportLimits.ocrScale, CGFloat(edge) / longestEdge)
            let width = ceil(bounds.width * candidateScale)
            let height = ceil(bounds.height * candidateScale)
            if width > 0, height > 0,
                width <= CGFloat(PDFImportLimits.maximumRasterDimension),
                height <= CGFloat(PDFImportLimits.maximumRasterDimension),
                width <= CGFloat(PDFImportLimits.maximumPixelsPerPage) / height
            {
                lower = edge
            } else {
                upper = edge - 1
            }
        }
        let scale = min(PDFImportLimits.ocrScale, CGFloat(lower) / longestEdge)
        let renderedWidth = ceil(bounds.width * scale)
        let renderedHeight = ceil(bounds.height * scale)
        guard scale.isFinite, scale > 0,
            renderedWidth.isFinite, renderedHeight.isFinite,
            renderedWidth <= Double(PDFImportLimits.maximumRasterDimension),
            renderedHeight <= Double(PDFImportLimits.maximumRasterDimension)
        else {
            throw PDFAdapterError("a PDF page exceeds the OCR pixel budget")
        }
        let width = Int(renderedWidth)
        let height = Int(renderedHeight)
        guard width > 0, height > 0,
            width <= PDFImportLimits.maximumPixelsPerPage / height
        else {
            throw PDFAdapterError("a PDF page exceeds the OCR pixel budget")
        }
        return RasterDimensions(bounds: bounds, scale: scale, width: width, height: height)
    }

    private func recognizeText(in page: PDFPage, dimensions: RasterDimensions, languages: [String]) throws
        -> VisionTextRecognition
    {
        try VisionTextRecognizer.recognize(
            in: rasterImage(in: page, dimensions: dimensions), languages: languages)
    }

    func rasterImage(in page: PDFPage, dimensions: RasterDimensions) throws -> CGImage {
        try ConversionExecution.check()
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard
            let context = CGContext(
                data: nil,
                width: dimensions.width,
                height: dimensions.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            throw PDFAdapterError("the PDF page could not be rendered for OCR")
        }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: dimensions.width, height: dimensions.height))
        // NICHT spiegeln: Ein CGBitmapContext hat die y-Achse bereits nach oben,
        // und Vision bekommt das Bild mit `orientation: .up`. Der Legacy-Weg
        // kippte die Seite und die Erkennung las gespiegelten Unsinn
        // („HELLO OCR WORLD" wurde zu „НЕГГО ОСЬ MOBD"), ohne Fehler und ohne
        // Warnung.
        context.scaleBy(x: dimensions.scale, y: dimensions.scale)
        context.translateBy(x: -dimensions.bounds.minX, y: -dimensions.bounds.minY)
        // Anmerkungen sind eigene Inhalte, kein zusätzlicher OCR-Seitentext.
        // PDFKits Darstellung erhält weiterhin Rotation und Box-Transformation.
        let displayedAnnotations = page.displaysAnnotations
        page.displaysAnnotations = false
        defer { page.displaysAnnotations = displayedAnnotations }
        page.draw(with: .mediaBox, to: context)
        guard let image = context.makeImage() else {
            throw PDFAdapterError("the rendered PDF page has no image")
        }

        try ConversionExecution.check()
        return image
    }

    private func renderedMarkdown(
        from pages: [String], pageNumbers: [Int], sourceURL: URL, isStructured: Bool,
        retainedSources: [Int: String], annotations: PDFAnnotations
    ) throws -> String {
        var markdown = ""
        var markdownBytes = 0
        try appendMarkdown(
            "# \(MarkdownEscaping.heading(sourceURL.deletingPathExtension().lastPathComponent))",
            to: &markdown,
            byteCount: &markdownBytes
        )
        for (index, text) in pages.enumerated() {
            let original =
                text.isEmpty
                ? "_No text could be extracted from this page._"
                : (isStructured ? text : MarkdownEscaping.literalBlock(text))
            let content = try annotations.render(
                original, pageNumber: pageNumbers[index], retainedSource: retainedSources[index])
            let offset = markdownBytes
            let prefix =
                "\n\n"
                + (annotations.hasAnnotations ? "<a id=\"pmt-pdf-page-\(pageNumbers[index])\"></a>\n\n" : "")
                + "## Page \(pageNumbers[index])\n\n"
            try appendMarkdown(
                prefix + content.markdown,
                to: &markdown,
                byteCount: &markdownBytes
            )
            ConversionExecution.current?.recording?.record(
                ConversionLocation(page: pageNumbers[index]), offset: offset, length: markdownBytes - offset)
            for mapping in content.mappings {
                ConversionExecution.current?.recording?.record(
                    mapping.location, offset: offset + prefix.utf8.count + mapping.offset,
                    length: mapping.length)
            }
        }
        try appendMarkdown("\n", to: &markdown, byteCount: &markdownBytes)
        return markdown
    }

    private func appendMarkdown(
        _ text: String,
        to markdown: inout String,
        byteCount totalByteCount: inout Int
    ) throws {
        let addedByteCount = text.lengthOfBytes(using: .utf8)
        guard addedByteCount <= PDFImportLimits.maximumMarkdownBytes - totalByteCount else {
            throw PDFAdapterError("the PDF Markdown output exceeds the supported size limit")
        }
        totalByteCount += addedByteCount
        markdown += text
    }

    private struct PDFExtraction {
        let pages: [String]
        let pageNumbers: [Int]
        let usedOCR: Bool
        let hadOCRFailure: Bool
        let hasPageWithoutText: Bool
        var diagnostics: [ConversionWarning] = []
        var isStructured: Bool = false
        var retainedSources: [Int: String] = [:]
    }

    private struct OCRPlan {
        let index: Int
        let outputIndex: Int
        let page: PDFPage
        let dimensions: RasterDimensions
    }

    struct RasterDimensions {
        let bounds: CGRect
        let scale: CGFloat
        let width: Int
        let height: Int

        var pixelCount: Int { width * height }
    }

}

private enum PDFImportLimits {
    static let maximumSourceBytes = 1_073_741_824
    static let signatureBytes = 1_024
    static let maximumPages = 1_000
    static let minimumEmbeddedTextCharacters = 20
    static let ocrScale: CGFloat = 2
    static let maximumPixelsPerPage = 16_000_000
    static let maximumOCRPixels = 64_000_000
    static let maximumRasterDimension = 16_384
    /// Markdown-Metazeichen können den Rohtext beim Maskieren höchstens etwa
    /// verdoppeln. 64 MiB Quelltext bleiben daher unter dem 128-MiB-
    /// Ausgabebudget, das auch die Tabellenkonvertierung schützt.
    static let maximumExtractedTextBytes = 64 * 1_024 * 1_024
    static let maximumMarkdownBytes = 128 * 1_024 * 1_024
}

private struct PDFAdapterError: LocalizedError {
    let reason: String

    init(_ reason: String) {
        self.reason = reason
    }

    var errorDescription: String? { reason }
}
#endif
