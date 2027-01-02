#if os(macOS)
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import XCTest
@testable import PoorMansTextCore

final class ReceiptInvoiceTests: XCTestCase {
    func testMatchingPartnerNeedsAConfirmedRegionBeforeSuggestingATemplate() throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("regions.pdf")
        try fixture(source, id: "NW-4711", gross: "59.50", secondDate: false)
        let bytes = try Data(contentsOf: source)
        let document = try ReceiptPDF.read(at: source)
        for (name, y, expected) in [("empty", 120.0, false), ("number", 257.0, true)] {
            let path = directory.appendingPathComponent(name + ".json")
            let area = ReceiptRectangle(x: 61, y: y, width: 35, height: 9)
            let mask = ReceiptMask(partner: "Northwood Paper", documentType: "Invoice", fields: [
                ReceiptField(name: "Number", rule: .region(page: 0, rectangle: area))
            ])
            try mask.save(to: path)
            let result = try ReceiptExtractor.Prepared(document).evaluate(mask)
            XCTAssertEqual(result.fields.first?.value, expected ? "NW-4711" : nil)
            let proposal = try ReceiptBatch.suggestMask(for: document, candidates: [path])
            XCTAssertEqual(proposal?.matchedCount, expected ? 1 : nil)
        }
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testRealPDFsWithPositionsAndTotalsExportTogetherWithoutOverwriting() throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("Invoice-A.pdf")
        let second = directory.appendingPathComponent("Invoice-B.pdf")
        let damaged = directory.appendingPathComponent("damaged.pdf")
        try fixture(first, id: "NW-1001", gross: "59.50", secondDate: false)
        try fixture(second, id: "NW-1002", gross: "59.51", secondDate: true)
        try Data("Damaged fixture".utf8).write(to: damaged)
        let sources = try [first, second, damaged].map { try Data(contentsOf: $0) }
        let document = try ReceiptPDF.read(at: first)
        let prepared = try ReceiptExtractor.Prepared(document)
        let mask = ReceiptMask(
            partner: "Northwood Paper", documentType: "Invoice", fields: try prepared.suggestions())
        let extracted = try prepared.evaluate(mask)
        XCTAssertEqual(extracted.fields.map(\.value), ["NW-1001", "2026-12-29"])
        XCTAssertEqual(extracted.lineItems.map(\.description), ["Shipping box", "Packing tape"])
        XCTAssertEqual(extracted.lineItems.map(\.position), ["1", "2"])
        XCTAssertEqual(extracted.lineItems.map(\.quantity), ["2", "1"])
        XCTAssertEqual(extracted.lineItems.map(\.unitPrice), ["15.00", "20.00"])
        XCTAssertEqual(extracted.lineItems.map(\.amount), ["30.00", "20.00"])
        XCTAssertTrue(extracted.lineItems.allSatisfy {
            $0.sources.count == 6 && $0.sources.allSatisfy { $0.origin == .embeddedText && $0.page == 0 }
        })
        XCTAssertEqual(extracted.totals?.net?.text, "50.00 EUR")
        XCTAssertEqual(extracted.totals?.tax?.text, "9.50 EUR")
        XCTAssertEqual(extracted.totals?.gross?.text, "59.50 EUR")
        XCTAssertEqual(extracted.totals?.status, .matched)
        XCTAssertFalse(extracted.needsReview)

        var unresolved = try ReceiptExtractor.Prepared(ReceiptPDF.read(at: second)).evaluate(mask)
        XCTAssertEqual(unresolved.totals?.status, .mismatch)
        let date = try XCTUnwrap(mask.fields.last)
        XCTAssertEqual(unresolved.fields.last?.status, .ambiguous)
        XCTAssertTrue(unresolved.selectCandidate(field: date.id, index: 1))
        XCTAssertEqual(unresolved.fields.last?.selectedSource, 1)
        XCTAssertEqual(unresolved.fields.last?.value, "2026-12-30")
        XCTAssertEqual(unresolved.fields.last?.sources.map(\.text), ["2026-12-29", "2026-12-30"])
        XCTAssertTrue(unresolved.needsReview)
        let corrected = unresolved.withMetadata(from: mask)
        XCTAssertEqual(corrected.fields.last?.selectedSource, 1)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: corrected.jsonData()) as? [String: Any])
        let review = try XCTUnwrap(json["review"] as? [String: [String: Any]])
        XCTAssertEqual(review[date.name]?["selectedSource"] as? Int, 1)
        unresolved.correct(field: date.id, value: "2026-12-31")
        XCTAssertNil(unresolved.fields.last?.selectedSource)
        XCTAssertEqual(unresolved.fields.last?.value, "2026-12-31")

        let coverage = try ReceiptBatch.evaluate(inputs: [first, second, damaged], mask: mask)
        XCTAssertEqual(coverage.documents.map(\.status), [.success, .reviewRequired, .failed])
        XCTAssertEqual(coverage.fields.map(\.confirmed), [2, 1])
        XCTAssertEqual(coverage.fields.map(\.ambiguous), [0, 1])
        XCTAssertEqual(coverage.fields.map(\.missing), [0, 0])

        let maskURL = directory.appendingPathComponent("northwood.json")
        try mask.save(to: maskURL)
        let otherMaskURL = directory.appendingPathComponent("other.json")
        let otherMask = ReceiptMask(partner: "Northwood Paperware", documentType: "Invoice", fields: mask.fields)
        try otherMask.save(to: otherMaskURL)
        let proposal = try ReceiptBatch.suggestMask(for: document, candidates: [otherMaskURL, maskURL])
        XCTAssertEqual(proposal?.mask, mask)
        XCTAssertEqual(proposal?.matchedCount, 2)
        let tie = directory.appendingPathComponent("another-copy.json")
        try mask.save(to: tie)
        XCTAssertNil(try ReceiptBatch.suggestMask(for: document, candidates: [tie, maskURL]))

        let output = directory.appendingPathComponent("All Invoices.csv")
        let executable = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("poormans-text")
        let extraction = try ProcessRunner.run(
            executable: executable,
            arguments: ["extract", "--mask", maskURL.path, "--format", "csv", "--output", output.path]
                + [first.path, second.path, damaged.path],
            currentDirectory: directory, captureStandardOutput: true, timeout: 30)
        XCTAssertEqual(extraction.status, 1, extraction.standardError)
        let summary = try JSONDecoder().decode(ReceiptBatchSummary.self, from: Data(extraction.standardOutput.utf8))
        XCTAssertEqual(summary.output, output.path)
        XCTAssertEqual(summary.items.map(\.status), [.success, .reviewRequired, .failed])
        let csv = try String(contentsOf: output, encoding: .utf8).components(separatedBy: "\r\n")
        XCTAssertEqual(csv.count, 6)
        XCTAssertTrue(csv[1].contains("\"Shipping box\",\"2\",\"15.00\",\"30.00\",\"NW-1001\",\"2026-12-29\""))
        XCTAssertTrue(csv[4].contains("\"Packing tape\",\"1\",\"20.00\",\"20.00\",\"NW-1002\",\"\""))
        XCTAssertEqual(try [first, second, damaged].map { try Data(contentsOf: $0) }, sources)
        XCTAssertThrowsError(try ReceiptBatch.runCSV(inputs: [second], mask: mask, output: output))
        XCTAssertThrowsError(try ReceiptBatch.runCSV(inputs: [first], mask: mask, output: first))
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8).components(separatedBy: "\r\n"), csv)
        XCTAssertFalse(FileManager.default.fileExists(atPath: ReceiptBatch.destination(for: first).path))

        let cancelled = directory.appendingPathComponent("cancelled.csv")
        let token = ConversionCancellationToken()
        let partial = try ReceiptBatch.runCSV(
            inputs: [first, second], mask: mask, output: cancelled, cancellation: token) { count, _, _ in
                if count == 1 { token.cancel() }
            }
        XCTAssertTrue(partial.cancelled)
        XCTAssertNil(partial.output)
        XCTAssertEqual(partial.items.map(\.status), [.cancelled, .cancelled])
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelled.path))
    }

    func testImageOnlyPDFUsesOCRWithWordEvidenceAndPreservesSource() throws {
        let directory = try testDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("scanned-invoice.pdf")
        let bitmap = try XCTUnwrap(CGContext(
            data: nil, width: 1400, height: 1000, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        bitmap.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 1400, height: 1000))
        draw("Northwood Paper", at: CGPoint(x: 110, y: 850), fontSize: 64, in: bitmap)
        draw("Invoice number:", at: CGPoint(x: 110, y: 650), fontSize: 54, in: bitmap)
        draw("NW-1042", at: CGPoint(x: 570, y: 650), fontSize: 54, in: bitmap)
        draw("Invoice date:", at: CGPoint(x: 110, y: 450), fontSize: 54, in: bitmap)
        draw("2026-12-29", at: CGPoint(x: 570, y: 450), fontSize: 54, in: bitmap)
        let image = try XCTUnwrap(bitmap.makeImage())
        var media = CGRect(x: 0, y: 0, width: 560, height: 400)
        let context = try XCTUnwrap(CGContext(output as CFURL, mediaBox: &media, nil))
        context.beginPDFPage(nil)
        context.draw(image, in: media)
        context.endPDFPage()
        context.closePDF()
        let bytes = try Data(contentsOf: output)
        let pdf = try ReceiptPDF.open(at: output)
        XCTAssertEqual(pdf.page(at: 0)?.numberOfCharacters, 0)
        let document = try ReceiptPDF.read(pdf)
        let mask = ReceiptMask(partner: "Northwood Paper", documentType: "Invoice", fields: [
            ReceiptField(name: "Number", rule: .rightOf(label: "Invoice number", kind: .identifier)),
            ReceiptField(name: "Date", rule: .rightOf(label: "Invoice date", kind: .date)),
            ReceiptField(name: "Header", rule: .region(page: 0, rectangle: ReceiptRectangle(x: 12, y: 110, width: 100, height: 24))),
        ])
        let result = try ReceiptExtractor.Prepared(document).evaluate(mask)
        XCTAssertEqual(result.fields.map(\.value), ["NW-1042", "2026-12-29", "Northwood Paper"])
        let evidence = try XCTUnwrap(result.fields[0].sources.first)
        XCTAssertEqual(evidence.origin, .ocr)
        XCTAssertEqual(evidence.page, 0)
        XCTAssertEqual(evidence.rectangle.x, 570 * 0.4 * 25.4 / 72, accuracy: 3)
        XCTAssertEqual(evidence.rectangle.y, 650 * 0.4 * 25.4 / 72, accuracy: 3)
        XCTAssertTrue(result.fields.allSatisfy { !$0.sources.isEmpty && $0.sources.allSatisfy { $0.origin == .ocr } })
        XCTAssertEqual(try Data(contentsOf: output), bytes)

        let rotatedOutput = directory.appendingPathComponent("rotated-image.pdf")
        var rotatedMedia = CGRect(x: 0, y: 0, width: media.height, height: media.width)
        let rotatedContext = try XCTUnwrap(CGContext(rotatedOutput as CFURL, mediaBox: &rotatedMedia, nil))
        rotatedContext.beginPDFPage(nil)
        rotatedContext.translateBy(x: rotatedMedia.width, y: 0)
        rotatedContext.rotate(by: .pi / 2)
        rotatedContext.draw(image, in: media)
        rotatedContext.endPDFPage()
        rotatedContext.closePDF()
        let rotatedPDF = try ReceiptPDF.open(at: rotatedOutput)
        let rotatedPage = try XCTUnwrap(rotatedPDF.page(at: 0))
        rotatedPage.rotation = 90
        let rotatedData = try XCTUnwrap(rotatedPDF.dataRepresentation())
        try rotatedData.write(to: rotatedOutput)
        let readRotated = try ReceiptPDF.read(at: rotatedOutput)
        let rotatedResult = try ReceiptExtractor.Prepared(readRotated).evaluate(
            ReceiptMask(partner: mask.partner, documentType: mask.documentType, fields: Array(mask.fields.prefix(2))))
        XCTAssertEqual(rotatedResult.fields.map(\.value), ["NW-1042", "2026-12-29"])
        let rotatedEvidence = try XCTUnwrap(rotatedResult.fields[0].sources.first)
        XCTAssertEqual(rotatedEvidence.origin, .ocr)
        XCTAssertEqual(rotatedEvidence.rectangle.y, evidence.rectangle.x, accuracy: 3)
        XCTAssertEqual(rotatedEvidence.rectangle.x + rotatedEvidence.rectangle.width,
                       400 * 25.4 / 72 - evidence.rectangle.y, accuracy: 3)
        XCTAssertEqual(try Data(contentsOf: rotatedOutput), rotatedData)
    }

    private func testDirectory() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        return path
    }

    private func fixture(_ output: URL, id: String, gross: String, secondDate: Bool) throws {
        var media = CGRect(x: 0, y: 0, width: 595, height: 842)
        let context = try XCTUnwrap(CGContext(output as CFURL, mediaBox: &media, nil))
        context.beginPDFPage(nil)
        let rows: [(String, CGFloat, CGFloat)] = [
            ("Northwood Paper", 40, 780), ("Invoice number:", 40, 736), (id, 180, 736),
            ("Invoice date:", 40, 710), ("2026-12-29", 180, 710),
            ("Pos", 40, 640), ("Description", 115, 640), ("Quantity", 305, 640),
            ("Unit price", 380, 640), ("Amount", 480, 640),
            ("1", 40, 613), ("Shipping box", 115, 613), ("2", 305, 613),
            ("15.00", 380, 613), ("30.00", 480, 613),
            ("2", 40, 586), ("Packing tape", 115, 586), ("1", 305, 586),
            ("20.00", 380, 586), ("20.00", 480, 586),
            ("Subtotal", 380, 530), ("50.00 EUR", 480, 530),
            ("VAT (19 %)", 380, 503), ("9.50 EUR", 480, 503),
            ("Invoice total", 380, 476), (gross + " EUR", 480, 476),
        ]
        for (text, x, y) in rows { draw(text, at: CGPoint(x: x, y: y), fontSize: 14, in: context) }
        if secondDate { draw("2026-12-30", at: CGPoint(x: 282, y: 710), fontSize: 14, in: context) }
        context.endPDFPage()
        context.closePDF()
    }

    private func draw(_ text: String, at point: CGPoint, fontSize: CGFloat, in context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        context.textPosition = point
        CTLineDraw(line, context)
    }
}
#endif
