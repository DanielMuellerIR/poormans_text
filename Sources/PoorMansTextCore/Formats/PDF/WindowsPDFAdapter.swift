#if os(Windows)
import Foundation

struct WindowsPDFAdapter: DocumentConversionAdapter {
    let supportedFormatDescriptors = [PlatformFormatDescriptors.pdf]

    private struct TextPage: Decodable {
        let number: Int
        let text: String
        let unicodeMissing: Bool
        let hasGraphics: Bool
        let scanCandidate: Bool
        let geometry: PDFiumTextGeometry?
        let annotations: [PDFiumAnnotations.Entry]
    }

    func unavailableReason(for format: InputFormat) -> String? {
        WindowsMediaBackend.unavailableReason(format)
    }

    func inspectInput(at inputURL: URL) throws -> AdapterInputDetection {
        let expected = inputURL.pathExtension.lowercased() == "pdf"
        do {
            let prefix = try VerifiedFileStaging.prefix(
                of: inputURL, maximumBytes: WindowsMediaBackend.maximumSourceBytes,
                prefixBytes: 1024, describedAs: "the PDF source")
            guard prefix.range(of: Data("%PDF-".utf8)) != nil else {
                return expected
                    ? .invalid(format: .pdf, priority: 107, reason: "the PDF signature is missing") : .noMatch
            }
            try WindowsMediaBackend.withTemporaryDirectory { directory in
                let snapshot = directory.appendingPathComponent("source.pdf")
                try WindowsMediaBackend.stage(inputURL, to: snapshot)
                _ = try WindowsMediaBackend.pdfInfo(snapshot, maximumPages: 1, in: directory)
            }
            return .match(.init(format: .pdf, priority: 107, expectedWarnings: [.pdfLayoutNotPreserved]))
        } catch {
            try ConversionExecution.check()
            if case ConversionError.processTimedOut = error { throw error }
            if case ConversionError.fileSystemFailure = error { throw error }
            return expected
                ? .invalid(format: .pdf, priority: 107, reason: error.localizedDescription) : .noMatch
        }
    }

    func inspectContents(at url: URL, maximumPages: Int) throws -> PDFContentSummary {
        guard (1...PDFContentSummary.maximumSummaryPages).contains(maximumPages) else {
            throw failure(url, "the PDF overview limit is outside its supported range")
        }
        do {
            return try WindowsMediaBackend.withTemporaryDirectory { directory in
                let snapshot = directory.appendingPathComponent("source.pdf")
                try WindowsMediaBackend.stage(url, to: snapshot)
                let info = try WindowsMediaBackend.pdfInfo(
                    snapshot, maximumPages: maximumPages, in: directory)
                return PDFContentSummary(
                    sourceIdentity: try WindowsMediaBackend.identity(of: snapshot, original: url),
                    pageCount: info.pageCount, pages: info.pages,
                    pagesTruncated: info.pages.count < info.pageCount)
            }
        } catch let error as WindowsMediaBackend.InvalidMedia {
            throw failure(url, error.reason)
        } catch let error as VerifiedFileStaging.StagingError where error.kind == .source {
            throw failure(url, error.reason)
        }
    }

    func convert(_ context: AdapterConversionContext) throws -> StagedConversionResult {
        let snapshot = context.workDirectory.appendingPathComponent("verified-source.pdf")
        do {
            try WindowsMediaBackend.stage(context.resolvedInputURL, to: snapshot)
            return try WindowsMediaBackend.withTemporaryDirectory { directory in
                let info = try WindowsMediaBackend.pdfInfo(snapshot, maximumPages: 1, in: directory)
                let numbers: [Int]
                do {
                    numbers =
                        try context.options.pdfPages?.zeroBasedIndices(itemCount: info.pageCount)
                        .map { $0 + 1 } ?? Array(1...info.pageCount)
                } catch { throw failure(context.inputURL, error.localizedDescription) }
                let indexFile = directory.appendingPathComponent("selection.json")
                try JSONEncoder().encode(numbers).write(to: indexFile, options: .withoutOverwriting)
                let manifest: WindowsMediaBackend.Manifest = try WindowsMediaBackend.request(
                    [
                        "pdf-text", WindowsMediaBackend.nativePath(snapshot),
                        WindowsMediaBackend.nativePath(indexFile),
                    ],
                    in: directory, inputs: [snapshot, indexFile])
                guard manifest.pageCount == info.pageCount, manifest.indices == numbers else {
                    throw WindowsMediaBackend.protocolFailure
                }
                return try writePages(
                    numbers, info: info, snapshot: snapshot, extractionDirectory: directory, context: context)
            }
        } catch let error as WindowsMediaBackend.InvalidMedia {
            throw failure(context.inputURL, error.reason)
        } catch let error as VerifiedFileStaging.StagingError where error.kind == .source {
            throw failure(context.inputURL, error.reason)
        }
    }

    private func writePages(
        _ numbers: [Int], info: WindowsMediaBackend.PDFInfo, snapshot: URL,
        extractionDirectory: URL, context: AdapterConversionContext
    ) throws -> StagedConversionResult {
        let title = MarkdownEscaping.heading(context.inputURL.deletingPathExtension().lastPathComponent)
        var markdown = "# \(title)"
        var assetBytes = 0
        var remainingOCRPixels = 256_000_000
        var assets: [String] = []
        var diagnostics = BoundedConversionDiagnostics()
        diagnostics.append(.pdfLayoutNotPreserved)
        diagnostics.append(
            ConversionWarning(
                code: "pdf.windowsLayoutApproximation",
                message:
                    "Windows PDF conversion uses PDFium text positions when verified and retains visual content as passive page images.",
                kind: .approximation))
        if info.hasAttachments {
            diagnostics.append(
                ConversionWarning(
                    code: "pdf.attachmentsNotExtracted",
                    message: "Embedded PDF file attachments were not extracted.", kind: .contentLoss))
        }
        let pages: [TextPage] = try numbers.map { number in
            try ConversionExecution.check()
            let page: TextPage = try WindowsMediaBackend.pageResult(
                "page-\(number).json", in: extractionDirectory)
            guard page.number == number, page.text.utf8.count <= 400_000 else {
                throw WindowsMediaBackend.protocolFailure
            }
            return page
        }
        let verified = pages.map { $0.geometry?.verifiedLines(matching: $0.text) }
        let original = verified.map { $0 ?? [] }
        let pageBounds = pages.map { $0.geometry?.bounds ?? CGRect(x: 0, y: 0, width: 1, height: 1) }
        let filtered =
            context.options.pdfRemoveHeadersFooters
            ? PDFTextLayout.removingRepeatedMargins(original, bounds: pageBounds) : original
        let bodyFont = PDFStructuredLayout.bodyFont(in: filtered)
        let headingSizes = Set(
            filtered.flatMap { $0 }.compactMap { line -> CGFloat? in
                guard let bodyFont, let size = line.fontSize, size > bodyFont else { return nil }
                return size
            }
        ).sorted(by: >)
        var annotationRenderer = PDFiumAnnotations(pageCount: info.pageCount, selectedPages: Set(numbers))
        let needsAnchors = pages.contains { !$0.annotations.isEmpty }
        var configuration: WindowsOCR.Configuration?
        for (offset, page) in pages.enumerated() {
            let number = page.number
            try ConversionExecution.report(unit: .page, completed: offset, total: numbers.count)
            let location = ConversionLocation(page: number)
            let start = markdown.utf8.count
            let originalText = ExtractedText.normalized(page.text)
            let bounds = pageBounds[offset]
            var embedded = originalText
            var structuredMarkdown: String?
            var retainedSource: String?
            let cleanup = context.options.pdfRemoveHeadersFooters || context.options.pdfDehyphenate
            if verified[offset] != nil, context.options.pdfLayout == .automatic || cleanup {
                let lines = filtered[offset]
                let rendered = PDFStructuredLayout.render(
                    lines, pageBounds: bounds, bodyFont: bodyFont, headingSizes: headingSizes,
                    hardHyphens: context.options.pdfDehyphenate
                ) { height in
                    page.geometry?.grids(textHeight: height) ?? []
                }
                let automatic = context.options.pdfLayout == .automatic
                embedded = ExtractedText.normalized(
                    PDFTextLayout.text(lines, hardHyphens: context.options.pdfDehyphenate))
                if automatic { structuredMarkdown = rendered.markdown }
                if automatic && rendered.ambiguous {
                    diagnostics.append(
                        ConversionWarning(
                            code: "pdf.layoutAmbiguous",
                            message:
                                "Aligned text may be a table or parallel columns; row order was retained.",
                            location: location, kind: .approximation))
                }
                if lines.count != original[offset].count {
                    retainedSource = lines.map(\.text).joined(separator: "\n")
                    diagnostics.append(
                        ConversionWarning(
                            code: "pdf.repeatedMarginRemoved",
                            message: "Repeated text at the page margin was removed by request.",
                            location: location, kind: .information))
                }
            } else if verified[offset] == nil, !originalText.isEmpty, cleanup {
                diagnostics.append(
                    ConversionWarning(
                        code: "pdf.cleanupGeometryUnavailable",
                        message:
                            "Margin removal and dehyphenation require verified positions. The original page text was retained.",
                        location: location, kind: .approximation))
            }
            var ocrMarkdown = ""
            var keepEmbedded = true
            if page.unicodeMissing {
                diagnostics.append(
                    ConversionWarning(
                        code: "pdf.unmappedCharacters",
                        message:
                            "Characters with missing Unicode mappings are marked with replacement characters.",
                        location: location, kind: .contentLoss))
            }
            let recognize =
                context.options.pdfTextRecognition == .always
                || (context.options.pdfTextRecognition == .automatic
                    && (page.scanCandidate || originalText.count < 20))
            if recognize {
                if configuration == nil {
                    let settings = try WindowsOCR.configuration(context.options.ocrLanguages)
                    configuration = settings
                    for warning in WindowsOCR.diagnostics(settings, options: context.options) {
                        diagnostics.append(warning)
                    }
                    diagnostics.append(.pdfOCRApplied)
                }
                do {
                    let settings = configuration!
                    let result = try WindowsMediaBackend.withRaster(
                        snapshot, selection: .page(number), preview: false
                    ) {
                        raster, png in
                        guard raster.count == info.pageCount else {
                            throw WindowsMediaBackend.protocolFailure
                        }
                        let pixels = raster.width * raster.height
                        guard pixels <= remainingOCRPixels else {
                            throw failure(
                                context.inputURL, "the PDF OCR rasters exceed their total pixel limit")
                        }
                        remainingOCRPixels -= pixels
                        return try WindowsOCR.recognize(
                            png, raster: raster, using: settings, method: context.options.ocrMethod)
                    }
                    let digital =
                        verified[offset]
                        ?? (originalText.isEmpty
                            ? []
                            : [
                                PDFTextLine(text: originalText, bounds: bounds)
                            ])
                    if let structured = result.structured,
                        let merged = try PDFStructuredOCRMerge.merge(
                            structured, original: digital, bounds: bounds)
                    {
                        ocrMarkdown = merged
                        keepEmbedded = false
                        if cleanup {
                            diagnostics.append(
                                ConversionWarning(
                                    code: "pdf.structuredLayoutRetained",
                                    message:
                                        "Structured OCR retains its paragraphs and tables without margin cleanup or dehyphenation.",
                                    location: location, kind: .approximation))
                        }
                    } else {
                        if context.options.ocrMethod == .structured, !result.standard.text.isEmpty {
                            diagnostics.append(WindowsOCR.structuredFallback.at(location))
                        }
                        if context.options.ocrMethod == .structured || verified[offset] != nil {
                            let supplement = try PDFStructuredOCRMerge.supplementaryLines(
                                result.standard, original: digital, bounds: bounds)
                            if supplement.conflict {
                                diagnostics.append(PDFStructuredOCRMerge.conflictWarning.at(location))
                            }
                            ocrMarkdown = MarkdownEscaping.literalBlock(
                                supplement.lines.map(\.text).joined(separator: "\n"))
                        } else {
                            ocrMarkdown = MarkdownEscaping.literalBlock(
                                supplementaryText(result.standard, embedded: originalText))
                        }
                    }
                } catch is WindowsMediaBackend.InvalidMedia {
                    diagnostics.append(.pdfOCRFailed.at(location))
                }
            }

            if needsAnchors {
                markdown += "\n\n<a id=\"\(PDFiumAnnotations.anchor(number))\"></a>"
            }
            markdown += "\n\n## Page \(number)"
            // Nur die digitale Textebene darf Linkziel sein. OCR, Seitentitel
            // und Bildbeschriftungen können dieselben Zeichenfolgen enthalten.
            let body =
                keepEmbedded && !embedded.isEmpty
                ? (structuredMarkdown ?? MarkdownEscaping.literalBlock(embedded)) : ""
            let annotations = try annotationRenderer.render(
                page.annotations, pageNumber: number, source: page.text, retainedSource: retainedSource,
                body: body, diagnostics: &diagnostics
            )
            let bodyOffset = markdown.utf8.count + 2
            if !annotations.body.isEmpty {
                markdown += "\n\n" + annotations.body
            }
            if !ocrMarkdown.isEmpty {
                if keepEmbedded && !embedded.isEmpty { markdown += "\n\n### OCR text" }
                markdown += "\n\n" + ocrMarkdown
            }
            if embedded.isEmpty && ocrMarkdown.isEmpty {
                diagnostics.append(.pdfPageTextUnavailable.at(location))
                markdown += "\n\n_No text could be extracted from this PDF page._"
            }
            if page.hasGraphics {
                let relative = "images/page-\(number).png"
                let target = context.stagedOutputDirectory.appendingPathComponent(relative)
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                assetBytes += try WindowsMediaBackend.withRaster(
                    snapshot, selection: .page(number), preview: true
                ) {
                    raster, png in
                    guard raster.count == info.pageCount else { throw WindowsMediaBackend.protocolFailure }
                    let data = try VerifiedFileStaging.contents(
                        of: png, maximumBytes: SourcePreview.maximumPNGBytes,
                        describedAs: "the locally rendered PDF page", followSourceSymlink: false)
                    guard data.count <= CollectionLimits.maximumAssetBytes - assetBytes else {
                        throw failure(context.inputURL, "the PDF page images exceed their output limit")
                    }
                    try data.write(to: target, options: .withoutOverwriting)
                    return data.count
                }
                assets.append(relative)
                markdown += "\n\n![Page \(number)](\(relative))"
            }
            let annotationOffset = markdown.utf8.count
            markdown += annotations.markdown
            let end = markdown.utf8.count
            guard end <= 128 * 1024 * 1024 else {
                throw failure(context.inputURL, "PDF Markdown exceeds its size limit")
            }
            ConversionExecution.current?.recording?.record(location, offset: start, length: end - start)
            for mapping in annotations.inlineLinks {
                ConversionExecution.current?.recording?.record(
                    ConversionLocation(page: number, note: "Annotation \(mapping.entry + 1)"),
                    offset: bodyOffset + mapping.offset, length: mapping.length)
            }
            for mapping in annotations.mappings {
                ConversionExecution.current?.recording?.record(
                    mapping.location, offset: annotationOffset + mapping.offset, length: mapping.length)
            }
        }
        try ConversionExecution.report(unit: .page, completed: numbers.count, total: numbers.count)
        return StagedConversionResult(
            markdownRelativePath: try context.writeMarkdown(markdown + "\n"), assetRelativePaths: assets,
            warnings: diagnostics.result, metadata: info.metadata)
    }

    private func supplementaryText(_ recognition: TextRecognition, embedded: String) -> String {
        var digital: [String: Int] = [:]
        for line in embedded.split(whereSeparator: \.isNewline) {
            digital[Self.comparison(line), default: 0] += 1
        }
        var supplementary: [String] = []
        for line in recognition.lines {
            let key = Self.comparison(line.recognized)
            if let count = digital[key], count > 0 {
                digital[key] = count - 1
            } else {
                supplementary.append(line.text)
            }
        }
        return supplementary.joined(separator: "\n")
    }

    private static func comparison<T: StringProtocol>(_ text: T) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    private func failure(_ url: URL, _ reason: String) -> ConversionError {
        .invalidInput(url, format: .pdf, reason: reason)
    }
}

enum WindowsPDFAttachment {
    private struct Validation: Decodable { let valid: Bool }

    static func validate(_ data: Data) throws {
        guard data.count <= ENEXResources.maximumResourceBytes, data.starts(with: Data("%PDF-".utf8)) else {
            throw ImportFailure("an ENEX PDF attachment does not match its declared type")
        }
        try WindowsMediaBackend.withTemporaryDirectory { directory in
            let snapshot = directory.appendingPathComponent("attachment.pdf")
            try data.write(to: snapshot, options: .withoutOverwriting)
            do {
                let result: Validation = try WindowsMediaBackend.request(
                    ["pdf-attachment", WindowsMediaBackend.nativePath(snapshot)], in: directory,
                    inputs: [snapshot])
                guard result.valid else { throw WindowsMediaBackend.protocolFailure }
            } catch let error as WindowsMediaBackend.InvalidMedia {
                throw ImportFailure("an ENEX PDF attachment could not be validated: \(error.reason)")
            }
        }
    }
}
#endif
