import Foundation
#if os(macOS)
import CoreGraphics
import PDFKit
#endif

enum ReceiptOCR {
    static let maximumPages = 20

    static func complete(
        _ pages: [ReceiptPage], readPage: (Int) throws -> (words: [ReceiptWord], rotation: Int)
    ) throws -> [ReceiptPage] {
        if pages.contains(where: { !$0.words.isEmpty }) { return pages }
        guard pages.count <= maximumPages else {
            throw ReceiptPDFError("Local OCR for scanned receipts supports at most 20 pages per PDF.")
        }
        var characterCount = 0
        let recognized = try pages.enumerated().map { index, page in
            try ReceiptBatch.checkCancellation()
            let words: [ReceiptWord]
            let rotation: Int
            do {
                (words, rotation) = try readPage(index)
            } catch {
                try ReceiptBatch.checkCancellation()
                throw ReceiptPDFError(
                    "Local OCR could not read scanned page \(index + 1): \(error.localizedDescription)")
            }
            characterCount += words.reduce(0) { $0 + $1.text.utf16.count }
            guard characterCount <= ReceiptPDF.maximumDocumentCharacters else {
                throw ReceiptPDFError("The PDF exceeds the receipt OCR text limit.")
            }
            return ReceiptPage(
                pointsPerMillimeter: page.pointsPerMillimeter, words: words, displayRotation: rotation)
        }
        guard recognized.contains(where: { !$0.words.isEmpty }) else {
            throw ReceiptPDFError("Local OCR found no usable text in the scanned PDF.")
        }
        return recognized
    }

    static func pageWords(
        _ recognition: TextRecognition, bounds: CGRect, rotation: Int
    ) throws -> [ReceiptWord] {
        guard [0, 90, 180, 270].contains(rotation), ReceiptRectangle(bounds).isValid else {
            throw ReceiptPDFError("The scanned PDF page has unusable coordinates.")
        }
        var characters = 0
        var result: [ReceiptWord] = []
        for word in recognition.words {
            characters += word.text.utf16.count
            if result.count.isMultiple(of: 512) { try ReceiptBatch.checkCancellation() }
            guard characters <= ReceiptPDF.maximumPageCharacters else {
                throw ReceiptPDFError("The scanned PDF page exceeds the receipt OCR text limit.")
            }
            // OCR verwendet die aufrecht gerenderte CropBox. Die Maske verwendet das
            // ungedrehte PDF-Koordinatensystem in Millimetern.
            let raster = word.bounds.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            guard !raster.isEmpty else { continue }
            let unrotated: CGRect
            switch rotation {
            case 90:
                unrotated = CGRect(
                    x: 1 - raster.maxY, y: raster.minX, width: raster.height, height: raster.width)
            case 180:
                unrotated = CGRect(
                    x: 1 - raster.maxX, y: 1 - raster.maxY, width: raster.width, height: raster.height)
            case 270:
                unrotated = CGRect(
                    x: raster.minY, y: 1 - raster.maxX, width: raster.height, height: raster.width)
            default:
                unrotated = raster
            }
            let rectangle = ReceiptRectangle(
                x: bounds.minX + unrotated.minX * bounds.width,
                y: bounds.minY + unrotated.minY * bounds.height,
                width: unrotated.width * bounds.width, height: unrotated.height * bounds.height)
            guard rectangle.isValid, !word.text.isEmpty else { continue }
            result.append(
                ReceiptWord(
                    text: word.text, rectangle: rectangle, line: word.line, origin: .ocr,
                    isUncertain: word.isUncertain))
        }
        return result
    }

    #if os(macOS)
    static func recognize(_ page: PDFPage, bounds: CGRect, rotation: Int) throws -> [ReceiptWord] {
        guard let source = page.pageRef else {
            throw ReceiptPDFError("The scanned PDF page cannot be rendered for local OCR.")
        }
        let crop = page.bounds(for: .cropBox).intersection(page.bounds(for: .mediaBox))
        let rotated = rotation == 90 || rotation == 270
        let width = rotated ? crop.height : crop.width
        let height = rotated ? crop.width : crop.height
        // Etwa 180 dpi, mit fester Obergrenze von 16 Millionen Pixeln.
        let scale = min(2.5, 4000 / max(width, height))
        let rasterWidth = max(1, Int((width * scale).rounded(.down)))
        let rasterHeight = max(1, Int((height * scale).rounded(.down)))
        guard
            let context = CGContext(
                data: nil, width: rasterWidth, height: rasterHeight,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw ReceiptPDFError("The scanned PDF page cannot be rendered for local OCR.") }

        let target = CGRect(x: 0, y: 0, width: rasterWidth, height: rasterHeight)
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(target)
        // Zeichne die CropBox pixelgenau. CGPDFPage.getDrawingTransform kann
        // kleine Seiten im größeren OCR-Raster zentrieren, ohne sie zu vergrößern.
        context.scaleBy(x: target.width / width, y: target.height / height)
        switch rotation {
        case 90:
            context.translateBy(x: 0, y: crop.width)
            context.rotate(by: -.pi / 2)
        case 180:
            context.translateBy(x: crop.width, y: crop.height)
            context.rotate(by: .pi)
        case 270:
            context.translateBy(x: crop.height, y: 0)
            context.rotate(by: .pi / 2)
        default:
            break
        }
        context.translateBy(x: -crop.minX, y: -crop.minY)
        context.drawPDFPage(source)
        guard let image = context.makeImage() else {
            throw ReceiptPDFError("The scanned PDF page cannot be rendered for local OCR.")
        }
        try ReceiptBatch.checkCancellation()
        return try pageWords(
            VisionTextRecognizer.recognize(in: image, captureWords: true), bounds: bounds, rotation: rotation)
    }
    #endif
}
