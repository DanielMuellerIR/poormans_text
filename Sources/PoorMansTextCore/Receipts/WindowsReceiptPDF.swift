#if os(Windows)
import Foundation

struct WindowsReceiptPDF {
    private struct Page: Decodable {
        let geometry: ReceiptPDFPageGeometry
        let pointsPerMillimeter: Double
        let characterCount: Int
        let words: [Word]
    }

    private struct Word: Decodable {
        let text: String
        let rectangle: ReceiptRectangle
        let line: Int
        let followsRotation: Bool?

        var receiptWord: ReceiptWord {
            ReceiptWord(
                text: text, rectangle: rectangle, line: line, origin: .embeddedText,
                isUncertain: false, followsRotation: followsRotation == true)
        }
    }

    let document: ReceiptDocument
    let pages: [ReceiptPDFPageGeometry]
    let sourceIdentity: ConversionSourceIdentity?
    let preview: SourcePreview?

    static func read(
        at url: URL, renderPage: Int? = nil, expectedIdentity: ReceiptEditorSourceIdentity? = nil,
        includeIdentity: Bool = false
    ) throws -> Self {
        try withSnapshot(
            url, expectedIdentity: expectedIdentity, includeIdentity: includeIdentity || renderPage != nil
        ) { snapshot, identity in
            let payloads = try readPages(snapshot)
            let embedded = payloads.map {
                ReceiptPage(
                    pointsPerMillimeter: $0.pointsPerMillimeter, words: $0.words.map(\.receiptWord),
                    displayRotation: $0.geometry.rotation)
            }
            let pages = try ReceiptOCR.complete(embedded) { index in
                let geometry = payloads[index].geometry
                return (try recognize(snapshot, page: index, geometry: geometry), geometry.rotation)
            }
            var preview: SourcePreview?
            if let renderPage, let identity {
                guard pages.indices.contains(renderPage) else {
                    throw ReceiptPDFError("The selected page does not exist in this PDF.")
                }
                preview = try WindowsSourcePreview.renderVerifiedSnapshot(
                    snapshot, identity: identity, selection: .page(renderPage + 1))
            }
            return Self(
                document: ReceiptDocument(pages: pages), pages: payloads.map(\.geometry),
                sourceIdentity: identity, preview: preview)
        }
    }

    static func previewPage(
        at url: URL, page: Int, expectedIdentity: ReceiptEditorSourceIdentity
    ) throws -> (words: [ReceiptWord], preview: SourcePreview) {
        guard (0..<ReceiptPDF.maximumPages).contains(page) else {
            throw ReceiptPDFError("The selected page does not exist in this PDF.")
        }
        return try withSnapshot(url, expectedIdentity: expectedIdentity, includeIdentity: true) {
            snapshot, identity in
            guard let identity, let payload = try readPages(snapshot, page: page + 1).first else {
                throw ReceiptPDFError("The selected page does not exist in this PDF.")
            }
            let preview = try WindowsSourcePreview.renderVerifiedSnapshot(
                snapshot, identity: identity, selection: .page(page + 1))
            let words: [ReceiptWord]
            if payload.words.isEmpty, preview.count <= ReceiptOCR.maximumPages,
                try readPages(snapshot).allSatisfy({ $0.words.isEmpty })
            {
                words = try recognize(snapshot, page: page, geometry: payload.geometry)
            } else {
                words = payload.words.map(\.receiptWord)
            }
            return (words, preview)
        }
    }

    private static func recognize(_ snapshot: URL, page: Int, geometry: ReceiptPDFPageGeometry) throws
        -> [ReceiptWord]
    {
        let available = try WindowsOCR.availableLanguages()
        let requested = ["deu", "eng"].filter(available.contains)
        let configuration = WindowsOCR.Configuration(
            languages: try TesseractOCR.resolveLanguages(requested, available: available),
            automaticOrientation: false)
        return try WindowsMediaBackend.withRaster(snapshot, selection: .page(page + 1), preview: false) {
            raster, url in
            let recognition = try WindowsOCR.recognize(
                url, raster: raster, using: configuration, method: .standard, captureWords: true)
            return try ReceiptOCR.pageWords(
                recognition.standard, bounds: geometry.bounds.cgRect, rotation: geometry.rotation)
        }
    }

    private static func withSnapshot<T>(
        _ url: URL, expectedIdentity: ReceiptEditorSourceIdentity?, includeIdentity: Bool,
        _ use: (URL, ConversionSourceIdentity?) throws -> T
    ) throws -> T {
        try WindowsMediaBackend.withTemporaryDirectory { directory in
            let snapshot = directory.appendingPathComponent("source.pdf")
            do {
                try WindowsMediaBackend.stage(url, to: snapshot, maximumBytes: ReceiptPDF.maximumSourceBytes)
                var identity: ConversionSourceIdentity?
                if includeIdentity || expectedIdentity != nil {
                    let actual = try WindowsMediaBackend.identity(of: snapshot, original: url)
                    if let expectedIdentity,
                        expectedIdentity.sha256 != actual.sha256
                            || expectedIdentity.byteCount != actual.byteCount
                    {
                        throw ReceiptPDFError("The PDF source has changed. Open it again to continue.")
                    }
                    identity = actual
                }
                return try use(snapshot, identity)
            } catch let error as WindowsMediaBackend.InvalidMedia {
                throw ReceiptPDFError(error.reason)
            } catch let error as VerifiedFileStaging.StagingError where error.kind == .source {
                throw ReceiptPDFError(error.reason)
            }
        }
    }

    private static func readPages(_ snapshot: URL, page: Int? = nil) throws -> [Page] {
        try WindowsMediaBackend.withTemporaryDirectory { directory in
            let attributes = try WindowsReceiptAttributes.read(snapshot, in: directory)
            var arguments = ["pdf-receipt", try WindowsMediaBackend.nativePath(snapshot)]
            if let page { arguments.append(String(page)) }
            let manifest: WindowsMediaBackend.Manifest = try WindowsMediaBackend.request(
                arguments, in: directory, inputs: [snapshot])
            guard manifest.pageCount == attributes.count,
                manifest.indices == (page.map { [$0] } ?? Array(1...manifest.pageCount)),
                manifest.indices.allSatisfy({ (1...manifest.pageCount).contains($0) })
            else { throw WindowsMediaBackend.protocolFailure }
            var remaining = ReceiptPDF.maximumDocumentCharacters
            return try manifest.indices.map { number in
                try ConversionExecution.check()
                let result: Page = try WindowsMediaBackend.pageResult("receipt-\(number).json", in: directory)
                guard (0...min(ReceiptPDF.maximumPageCharacters, remaining)).contains(result.characterCount),
                    result.geometry.bounds.isValid, [0, 90, 180, 270].contains(result.geometry.rotation),
                    result.pointsPerMillimeter.isFinite, result.pointsPerMillimeter > 0,
                    result.words.count <= result.characterCount,
                    result.words.allSatisfy({
                        !$0.text.isEmpty && $0.rectangle.isValid
                            && (0...result.characterCount).contains($0.line)
                    })
                else { throw WindowsMediaBackend.protocolFailure }
                remaining -= result.characterCount
                let page = attributes[number - 1]
                let geometry = try page.geometry(
                    matching: result.geometry, reportedPointsPerMillimeter: result.pointsPerMillimeter)
                let words = try result.words.map {
                    let scaled = try page.scale(
                        $0.rectangle, reportedPointsPerMillimeter: result.pointsPerMillimeter)
                    return Word(
                        text: $0.text, rectangle: scaled, line: $0.line,
                        followsRotation: $0.followsRotation)
                }
                return Page(
                    geometry: geometry, pointsPerMillimeter: page.pointsPerMillimeter,
                    characterCount: result.characterCount, words: words)
            }
        }
    }
}
#endif
