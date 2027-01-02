import Foundation
import XCTest
@testable import PoorMansTextCore

final class ReceiptParityTests: XCTestCase {
    func testMaskRejectsUnsupportedPagesAndDoesNotPublishOversizedJSON() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("mask.json")
        let rectangle = ReceiptRectangle(x: 1, y: 1, width: 2, height: 2)
        for page in [999, 1_000, Int.max] {
            let mask = ReceiptMask(partner: "Partner", documentType: "Invoice", fields: [
                ReceiptField(name: "Field", rule: .region(page: page, rectangle: rectangle)),
            ])
            if page == 999 {
                try mask.save(to: output)
                XCTAssertEqual(try ReceiptMask.load(from: output), mask)
                try FileManager.default.removeItem(at: output)
            } else {
                XCTAssertThrowsError(try mask.save(to: output))
                try JSONEncoder().encode(mask).write(to: output)
                XCTAssertThrowsError(try ReceiptMask.load(from: output))
                try FileManager.default.removeItem(at: output)
            }
        }

        let quote = String(repeating: "\"", count: 512)
        let fields = (0..<500).map { index in
            ReceiptField(name: String(quote.prefix(509)) + "\(index)", rule: .rightOf(label: quote, kind: .identifier))
        }
        let oversized = ReceiptMask(partner: "Partner", documentType: "Invoice", fields: fields)
        XCTAssertThrowsError(try oversized.save(to: output)) { error in
            XCTAssertTrue(error.localizedDescription.contains("1 MB"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testPreparedEvaluationKeepsRepeatedAnchorsOnTheirRowsAndBoundsEvidence() throws {
        let rows = (0..<1_000).flatMap { index -> [ReceiptWord] in
            let y = Double(1_000 - index) * 5
            return [ReceiptWord(text: "Number:", rectangle: .init(x: 0, y: y, width: 14, height: 3), line: index),
                    ReceiptWord(text: "N-\(index)", rectangle: .init(x: 30, y: y, width: 16, height: 3), line: index + 1_000)]
        }
        let document = ReceiptDocument(pages: [ReceiptPage(pointsPerMillimeter: 1, words: rows)])
        let prepared = try ReceiptExtractor.Prepared(document)
        let rule = ReceiptRule.rightOf(label: "Number", kind: .identifier)
        let value = try XCTUnwrap(prepared.evaluate(ReceiptMask(fields: [.init(name: "Number", rule: rule)])).fields.first)
        XCTAssertEqual(value.status, .ambiguous)
        XCTAssertEqual(value.sources.map(\.text), (0..<1_000).map { "N-\($0)" })

        let overlapping = ReceiptMask(fields: (0..<16).map { index in
            ReceiptField(name: "Field \(index)", rule: .region(page: 0, rectangle: .init(x: 0, y: 0, width: 50, height: 5_010)))
        })
        XCTAssertThrowsError(try prepared.evaluate(overlapping)) { error in
            XCTAssertTrue(error.localizedDescription.contains("evidence limit"))
        }
    }

    func testSharedMaskExtractsTheSameFieldsFromRotatedAndScaledRealPDFs() throws {
        try requireReceiptBackend()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let documents = try [0, 90, 180, 270].enumerated().map { index, rotation in
            try makePDF(in: directory, name: "receipt-\(rotation)", rotation: rotation, unit: index.isMultiple(of: 2) ? 1 : 2)
        }
        let blank = try makePDF(in: directory, name: "scan", drawsText: false)
        let damaged = directory.appendingPathComponent("damaged.pdf")
        try Data("%PDF-1.7\nInvalid.".utf8).write(to: damaged)
        let occupied = directory.appendingPathComponent("occupied.pdf")
        try FileManager.default.copyItem(at: documents[0], to: occupied)
        let sentinel = Data("Existing result".utf8)
        try sentinel.write(to: ReceiptBatch.destination(for: occupied))
        let expectedBytes = try documents.map { try Data(contentsOf: $0) }

        let url = directory.appendingPathComponent("shared-mask.json")
        let mask = Self.mask()
        try mask.save(to: url)
        let inputs = documents + [blank, damaged, occupied]
        let summary = try ReceiptBatch.run(inputs: inputs, mask: ReceiptMask.load(from: url))
        XCTAssertEqual(summary.items.map(\.status), Array(repeating: .reviewRequired, count: documents.count)
                       + [.failed, .failed, .failed], summary.items.compactMap(\.diagnostic).joined(separator: "\n"))
        let blankDiagnostic = try XCTUnwrap(summary.items[4].diagnostic)
        XCTAssertTrue(blankDiagnostic.contains("OCR") || blankDiagnostic.contains("Tesseract"), blankDiagnostic)
        XCTAssertTrue(summary.items[6].diagnostic?.contains("already in use") == true)
        XCTAssertEqual(try Data(contentsOf: ReceiptBatch.destination(for: occupied)), sentinel)
        XCTAssertEqual(try documents.map { try Data(contentsOf: $0) }, expectedBytes)

        for source in documents {
            let result = try object(Data(contentsOf: ReceiptBatch.destination(for: source)))
            let data = try XCTUnwrap(result["data"] as? [String: Any])
            let review = try XCTUnwrap(result["review"] as? [String: [String: String]])
            let sources = try XCTUnwrap(result["sources"] as? [String: [[String: Any]]])
            XCTAssertEqual(data["Column"] as? String, "LEFT ALPHA\nLEFT BRAVO")
            XCTAssertEqual(data["Number"] as? String, "NW-4711")
            XCTAssertTrue(data["Date"] is NSNull)
            XCTAssertTrue(data["Missing"] is NSNull)
            XCTAssertEqual(review.compactMapValues { $0["status"] }, ["Column": "confirmed", "Number": "confirmed",
                                                                      "Date": "ambiguous", "Missing": "missing"])
            XCTAssertEqual(sources["Date"]?.compactMap { $0["text"] as? String }, ["2026-10-13", "2026-10-16"])
            XCTAssertEqual(sources["Column"]?.compactMap { $0["text"] as? String }, ["LEFT", "ALPHA", "LEFT", "BRAVO"])
            let evidence = try XCTUnwrap(sources["Column"]?.first)
            XCTAssertEqual(evidence["page"] as? Int, 0)
            XCTAssertEqual(evidence["origin"] as? String, "embeddedText")
            let rect = try XCTUnwrap(evidence["rectangle"] as? [String: Double])
            XCTAssertEqual(try XCTUnwrap(rect["x"]), 100 * 25.4 / 72, accuracy: 0.1)
        }
    }

    #if os(Linux) || os(Windows)
    func testEditorUsesTheBoundSourceForSelectionsAndCorrections() throws {
        try requireReceiptBackend()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try makePDF(in: directory, name: "rotated", rotation: 90, unit: 2)
        let requestFile = directory.appendingPathComponent("request.json")
        func request(_ message: [String: Any]) throws -> [String: Any] {
            try JSONSerialization.data(withJSONObject: message).write(to: requestFile)
            return try object(ReceiptEditorProtocol.run(requestFile: requestFile))
        }

        let mask = Self.mask()
        let maskObject = try object(JSONEncoder().encode(mask))
        let inspection = try request(["action": "inspect", "source": source.path, "page": 0, "mask": maskObject])
        let sourceIdentity = try XCTUnwrap(inspection["sourceIdentity"] as? [String: Any])
        let pages = try XCTUnwrap(inspection["pages"] as? [[String: Any]])
        XCTAssertEqual(pages.first?["rotation"] as? Int, 90)
        let bounds = try XCTUnwrap(pages.first?["bounds"] as? [String: Double])
        XCTAssertEqual(try XCTUnwrap(bounds["x"]), 50 * 25.4 / 72, accuracy: 0.1)
        let preview = try XCTUnwrap(inspection["preview"] as? [String: Any])
        XCTAssertEqual(preview["index"] as? Int, 1)
        XCTAssertEqual((preview["sourceIdentity"] as? [String: Any])?["sha256"] as? String,
                       (sourceIdentity["sha256"] as? String))
        XCTAssertEqual((inspection["suggestions"] as? [[String: Any]])?.compactMap { $0["name"] as? String },
                       ["Invoice number", "Invoice date"])

        let evaluated = try request(["action": "evaluate", "source": source.path, "sourceIdentity": sourceIdentity,
                                     "mask": maskObject])
        let previewResult = try XCTUnwrap(inspection["result"] as? NSDictionary)
        XCTAssertEqual(previewResult, evaluated["result"] as? NSDictionary)
        XCTAssertEqual((previewResult["data"] as? [String: Any])?["Number"] as? String, "NW-4711")
        XCTAssertNil(evaluated["fields"])

        let pageRequest: [String: Any] = ["action": "previewPage", "source": source.path, "page": 1,
                                          "sourceIdentity": sourceIdentity]
        let secondPage = try request(pageRequest)
        XCTAssertEqual((secondPage["preview"] as? [String: Any])?["index"] as? Int, 2)
        XCTAssertEqual((secondPage["words"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(secondPage["wordsTruncated"] as? Bool, false)
        XCTAssertNil(secondPage["suggestions"])
        XCTAssertNil(secondPage["result"])

        var selection = try request(["action": "evaluate", "source": source.path, "sourceIdentity": sourceIdentity,
                                     "mask": maskObject, "candidateSelections": [mask.fields[2].id.uuidString: 1]])
        let picked = try XCTUnwrap(selection["result"] as? [String: Any])
        XCTAssertEqual((picked["data"] as? [String: Any])?["Date"] as? String, "2026-10-16")
        let pickReview = try XCTUnwrap(picked["review"] as? [String: [String: Any]])
        XCTAssertEqual(pickReview["Date"]?["selectedSource"] as? Int, 1)
        XCTAssertEqual((picked["sources"] as? [String: [[String: Any]]])?["Date"]?.count, 2)

        let maskFile = directory.appendingPathComponent("supplier.json")
        try mask.save(to: maskFile)
        // Partnername fehlt in dieser Vorlage absichtlich im PDF.
        selection = try request(["action": "suggestMask", "source": source.path, "sourceIdentity": sourceIdentity,
                                 "maskPaths": [maskFile.path]])
        XCTAssertNil(selection["maskSuggestion"])
        let batch = try request(["action": "evaluateBatch", "sources": [source.path], "mask": maskObject])
        let coverage = try XCTUnwrap(batch["batchEvaluation"] as? [String: Any])
        let documents = try XCTUnwrap(coverage["documents"] as? [[String: Any]])
        XCTAssertEqual(documents.first?["confirmed"] as? Int, 2)
        XCTAssertEqual(documents.first?["missing"] as? Int, 1)
        XCTAssertEqual(documents.first?["ambiguous"] as? Int, 1)

        let destination = directory.appendingPathComponent("corrected.json")
        let export: [String: Any] = ["action": "export", "source": source.path, "sourceIdentity": sourceIdentity,
                                     "path": destination.path, "mask": maskObject,
                                     "corrections": [mask.fields[2].id.uuidString: "2026-10-16"]]
        let exported = try request(export)
        let result = try object(Data(contentsOf: destination))
        XCTAssertEqual((result["data"] as? [String: Any])?["Date"] as? String, "2026-10-16")
        XCTAssertEqual((result["review"] as? [String: [String: String]])?["Date"]?["status"], "corrected")
        XCTAssertEqual(Set(exported.keys), ["ok", "version", "operation"])
        XCTAssertEqual((result["sources"] as? [String: [[String: Any]]])?["Date"]?.count, 2)
        XCTAssertThrowsError(try request(export))
        _ = try makePDF(in: directory, name: "rotated", rotation: 180)
        XCTAssertThrowsError(try request(pageRequest)) { error in
            XCTAssertTrue(error.localizedDescription.contains("source has changed"))
        }
        let stale = directory.appendingPathComponent("stale.json")
        var afterChange = export
        afterChange["path"] = stale.path
        XCTAssertThrowsError(try request(afterChange)) { error in
            XCTAssertTrue(error.localizedDescription.contains("source has changed"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: stale.path))
    }
    #endif

    func testSharedInvoiceExtractionKeepsTableRowsAndReportsAnUnsupportedContinuation() throws {
        try requireReceiptBackend()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rows: [(Int, Int, String)] = [
            (100, 610, "Northwood Paper"), (100, 570, "Invoice number:"), (265, 570, "NW-4711"),
            (100, 510, "Pos"), (170, 510, "Description"), (370, 510, "Quantity"), (470, 510, "Amount"),
            (100, 481, "1"), (170, 481, "Shipping box"), (370, 481, "2"), (470, 481, "30.00"),
            (100, 452, "2"), (170, 452, "Packing tape"), (370, 452, "1"), (470, 452, "20.00"),
            (370, 390, "Net"), (470, 390, "50.00"),
            (370, 360, "VAT"), (470, 360, "9.50"),
            (370, 330, "Total"), (470, 330, "59.50"),
        ]
        let regular = try makePDF(in: directory, name: "text-invoice", rows: rows)
        var wrapped = rows
        wrapped.insert((170, 464, "Large format"), at: 9)
        let continuation = try makePDF(in: directory, name: "wrapped-invoice", rows: wrapped)
        let field = ReceiptField(name: "Number", rule: .rightOf(label: "Invoice number", kind: .identifier))
        let mask = ReceiptMask(partner: "Northwood Paper", documentType: "Invoice", fields: [field])
        let first = try ReceiptExtractor.Prepared(ReceiptPDF.read(at: regular)).evaluate(mask)
        XCTAssertEqual(first.fields.first?.value, "NW-4711")
        XCTAssertEqual(first.lineItems.map(\.description), ["Shipping box", "Packing tape"])
        XCTAssertEqual(first.lineItems.map(\.amount), ["30.00", "20.00"])
        XCTAssertEqual(first.totals?.status, .matched)
        XCTAssertFalse(first.lineItemsMayBeIncomplete)
        let second = try ReceiptExtractor.Prepared(ReceiptPDF.read(at: continuation)).evaluate(mask)
        XCTAssertTrue(second.lineItemsMayBeIncomplete)
        XCTAssertTrue(second.needsReview)
        XCTAssertEqual(second.totals?.status, .matched)
    }

    func testUprightEmbeddedAnchorOnRotatedCroppedPage() throws {
        try requireReceiptBackend()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try makePDF(in: directory, name: "vertical", rotation: 90,
            rows: [(100, 590, "Number"), (200, 590, "A-42"), (100, 610, "Description")],
            uprightText: true, cropped: true)
        let field = ReceiptField(name: "Number", rule: .rightOf(label: "Number", kind: .identifier))
        let result = try ReceiptExtractor.Prepared(ReceiptPDF.read(at: source)).evaluate(.init(fields: [field]))
        XCTAssertEqual(result.fields.first?.value, "A-42")
    }

    func testSingleGlyphSharesTheRotatedPageFrame() throws {
        try requireReceiptBackend()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        for rotation in [90, 180] {
            let source = try makePDF(in: directory, name: "one-\(rotation)", rotation: rotation,
                rows: [(100, 490, "Number"), (200, 490, "7")], uprightText: true)
            let page = try XCTUnwrap(ReceiptPDF.read(at: source).pages.first)
            let label = try XCTUnwrap(page.readingOrderWords.first { $0.text == "Number" })
            let digit = try XCTUnwrap(page.readingOrderWords.first { $0.text == "7" })
            XCTAssertGreaterThan(digit.bounds.minX, label.bounds.maxX)
            XCTAssertEqual(digit.bounds.midY, label.bounds.midY, accuracy: 3)
        }
    }

    func testMixedOrientationPageUsesAnchorFrameAndFlagsAmbiguousSingleCharacterAnchors() throws {
        let baseWords: [ReceiptWord] = [
            .init(text: "Number", rectangle: .init(x: 10, y: 20, width: 20, height: 4), line: 0,
                  origin: .embeddedText, isUncertain: false, followsRotation: false),
            .init(text: "7", rectangle: .init(x: 40, y: 20, width: 3, height: 4), line: 0,
                  origin: .embeddedText, isUncertain: false, followsRotation: false),
            .init(text: "8", rectangle: .init(x: 18.5, y: 32, width: 3, height: 4), line: 1,
                  origin: .embeddedText, isUncertain: false, followsRotation: false),
        ]
        let marginWords: [ReceiptWord] = [
            .init(text: "Copy", rectangle: .init(x: 90, y: 10, width: 4, height: 18), line: 2,
                  origin: .embeddedText, isUncertain: false, followsRotation: true),
            .init(text: "Draft", rectangle: .init(x: 90, y: 40, width: 4, height: 18), line: 3,
                  origin: .embeddedText, isUncertain: false, followsRotation: true),
            .init(text: "Stamp", rectangle: .init(x: 90, y: 70, width: 4, height: 18), line: 4,
                  origin: .embeddedText, isUncertain: false, followsRotation: true),
        ]
        let mask = ReceiptMask(fields: [
            ReceiptField(name: "Number", rule: .rightOf(label: "Number", kind: .identifier)),
        ])
        // Sowohl bei Gleichstand (1 Randwort) als auch bei vertikaler Mehrheit (3 Randwörter)
        // muss der horizontal gesetzte Anker seinen Wert rechts im eigenen Rahmen lesen.
        for marginCount in [1, 3] {
            let page = ReceiptPage(
                pointsPerMillimeter: 1, words: baseWords + Array(marginWords.prefix(marginCount)),
                displayRotation: 90)
            let result = try ReceiptExtractor.Prepared(ReceiptDocument(pages: [page])).evaluate(mask)
            let field = try XCTUnwrap(result.fields.first)
            XCTAssertEqual(field.status, .confirmed, "marginCount=\(marginCount)")
            XCTAssertEqual(field.value, "7", "marginCount=\(marginCount)")
        }

        // Ein einstelliger Anker ohne eigene Schreibrichtung auf einer gemischten Seite
        // darf bei widersprüchlichen Treffern in beiden Rahmen nicht still bestätigt werden.
        let singleGlyphAnchorWords: [ReceiptWord] = [
            .init(text: "#", rectangle: .init(x: 20, y: 20, width: 4, height: 4), line: 0,
                  origin: .embeddedText, isUncertain: false, followsRotation: false),
            .init(text: "7", rectangle: .init(x: 32, y: 20, width: 3, height: 4), line: 0,
                  origin: .embeddedText, isUncertain: false, followsRotation: false),
            .init(text: "8", rectangle: .init(x: 20, y: 32, width: 3, height: 4), line: 1,
                  origin: .embeddedText, isUncertain: false, followsRotation: false),
            .init(text: "Label", rectangle: .init(x: 10, y: 60, width: 20, height: 4), line: 2,
                  origin: .embeddedText, isUncertain: false, followsRotation: false),
            marginWords[0],
        ]
        let ambiguousMask = ReceiptMask(fields: [
            ReceiptField(name: "Ref", rule: .rightOf(label: "#", kind: .identifier)),
        ])
        let ambiguousPage = ReceiptPage(
            pointsPerMillimeter: 1, words: singleGlyphAnchorWords, displayRotation: 90)
        let ambiguousResult = try ReceiptExtractor.Prepared(ReceiptDocument(pages: [ambiguousPage]))
            .evaluate(ambiguousMask)
        let ref = try XCTUnwrap(ambiguousResult.fields.first)
        XCTAssertEqual(ref.status, .ambiguous)
        XCTAssertNil(ref.value)
        XCTAssertEqual(Set(ref.sources.map(\.text)), ["7", "8"])

        // Ein querstehendes Wort in derselben PDF-Zeile zwischen zwei horizontalen Anker-Tokens
        // darf den gültigen Mehrwortanker nicht zerreißen.
        let interleavedWords: [ReceiptWord] = [
            .init(text: "Invoice", rectangle: .init(x: 10, y: 20, width: 14, height: 4), line: 0,
                  origin: .embeddedText, isUncertain: false, followsRotation: false),
            .init(text: "STAMP", rectangle: .init(x: 24.5, y: 12, width: 2, height: 20), line: 0,
                  origin: .embeddedText, isUncertain: false, followsRotation: true),
            .init(text: "number", rectangle: .init(x: 27, y: 20, width: 14, height: 4), line: 0,
                  origin: .embeddedText, isUncertain: false, followsRotation: false),
            .init(text: "A-99", rectangle: .init(x: 50, y: 20, width: 12, height: 4), line: 0,
                  origin: .embeddedText, isUncertain: false, followsRotation: false),
        ]
        let multiMask = ReceiptMask(fields: [
            ReceiptField(name: "Number", rule: .rightOf(label: "Invoice number", kind: .identifier)),
        ])
        let interleaved = try ReceiptExtractor.Prepared(
            ReceiptDocument(pages: [.init(pointsPerMillimeter: 1, words: interleavedWords, displayRotation: 90)])
        ).evaluate(multiMask)
        XCTAssertEqual(interleaved.fields.first?.status, .confirmed)
        XCTAssertEqual(interleaved.fields.first?.value, "A-99")
    }

    func testFullTotalsBlockBeforePaymentAndUncertainHeading() throws {
        let rows = [("Description", "Amount"), ("Service", "100.00"), ("Subtotal", "100.00"),
                    ("Tax", "19.00"), ("Total", "119.00"), ("Amount paid", "0.00")]
        for uncertain in [false, true] {
            var words: [ReceiptWord] = []
            for (index, row) in rows.enumerated() {
                let y = Double(100 - index * 10)
                words.append(.init(text: row.0, rectangle: .init(x: 10, y: y, width: 35, height: 4), line: index))
                words.append(.init(text: row.1, rectangle: .init(x: 75, y: y, width: 15, height: 4),
                                   line: index, origin: .ocr, isUncertain: uncertain && index == 0))
            }
            let document = ReceiptDocument(pages: [.init(pointsPerMillimeter: 1, words: words)])
            let result = try ReceiptExtractor.Prepared(document).evaluate(.init())
            XCTAssertEqual(result.lineItems.map(\.description), ["Service"])
            XCTAssertEqual(result.lineItemsMayBeIncomplete, uncertain)
            XCTAssertEqual(result.totals?.status, .matched)
        }
    }

    func testTotalsBlockMarksUnexpectedFollowingLineItemIncomplete() throws {
        func evaluate(_ rows: [(String, String)]) throws -> ReceiptResult {
            var words: [ReceiptWord] = []
            for (index, row) in rows.enumerated() {
                let y = Double(120 - index * 10)
                words.append(.init(text: row.0, rectangle: .init(x: 10, y: y, width: 35, height: 4), line: index))
                words.append(.init(text: row.1, rectangle: .init(x: 75, y: y, width: 15, height: 4), line: index))
            }
            return try ReceiptExtractor.Prepared(ReceiptDocument(pages: [.init(pointsPerMillimeter: 1, words: words)]))
                .evaluate(.init())
        }

        let paymentOnly = try evaluate([
            ("Description", "Amount"), ("Service", "100.00"),
            ("Subtotal", "100.00"), ("Tax", "19.00"), ("Total", "119.00"), ("Amount paid", "0.00"),
        ])
        XCTAssertEqual(paymentOnly.lineItems.map(\.description), ["Service"])
        XCTAssertEqual(paymentOnly.totals?.status, .matched)
        XCTAssertFalse(paymentOnly.lineItemsMayBeIncomplete)
        XCTAssertFalse(paymentOnly.needsReview)

        let trailingShipping = try evaluate([
            ("Description", "Amount"), ("Service", "100.00"),
            ("Subtotal", "100.00"), ("Tax", "19.00"), ("Total", "119.00"), ("Shipping", "5.00"),
        ])
        XCTAssertEqual(trailingShipping.lineItems.map(\.description), ["Service"])
        XCTAssertEqual(trailingShipping.totals?.status, .matched)
        XCTAssertTrue(trailingShipping.lineItemsMayBeIncomplete)
        XCTAssertTrue(trailingShipping.needsReview)

        let paymentThenShipping = try evaluate([
            ("Description", "Amount"), ("Service", "100.00"),
            ("Subtotal", "100.00"), ("Tax", "19.00"), ("Total", "119.00"),
            ("Amount paid", "0.00"), ("Shipping", "5.00"),
        ])
        XCTAssertEqual(paymentThenShipping.totals?.status, .matched)
        XCTAssertTrue(paymentThenShipping.lineItemsMayBeIncomplete)
        XCTAssertTrue(paymentThenShipping.needsReview)

        // Auch eine zweizeilige Summengruppe vor Zahlung und Versand darf Summen und Zahlung
        // nicht als Positionen verschlucken, muss die unvollständige Tabelle aber melden.
        let twoTotalsPaymentShipping = try evaluate([
            ("Description", "Amount"), ("Service", "100.00"),
            ("Subtotal", "100.00"), ("Total", "100.00"),
            ("Amount paid", "0.00"), ("Shipping", "5.00"),
        ])
        XCTAssertEqual(twoTotalsPaymentShipping.lineItems.map(\.description), ["Service"])
        XCTAssertEqual(twoTotalsPaymentShipping.totals?.net?.text, "100.00")
        XCTAssertEqual(twoTotalsPaymentShipping.totals?.gross?.text, "100.00")
        XCTAssertEqual(twoTotalsPaymentShipping.totals?.status, .incomplete)
        XCTAssertTrue(twoTotalsPaymentShipping.lineItemsMayBeIncomplete)
        XCTAssertTrue(twoTotalsPaymentShipping.needsReview)

        // Auch wenn Summenzeilen nicht in die Positionsspalten passen (z. B. dreispaltige Tabelle
        // mit numerischer Positions-Spalte), muss eine nachfolgende Position als unvollständig auffallen.
        let threeColumnWords: [ReceiptWord] = [
            .init(text: "Pos", rectangle: .init(x: 10, y: 120, width: 12, height: 4), line: 0),
            .init(text: "Description", rectangle: .init(x: 30, y: 120, width: 35, height: 4), line: 0),
            .init(text: "Amount", rectangle: .init(x: 80, y: 120, width: 18, height: 4), line: 0),
            .init(text: "1", rectangle: .init(x: 10, y: 110, width: 5, height: 4), line: 1),
            .init(text: "Service", rectangle: .init(x: 30, y: 110, width: 25, height: 4), line: 1),
            .init(text: "100.00", rectangle: .init(x: 80, y: 110, width: 18, height: 4), line: 1),
            .init(text: "Subtotal", rectangle: .init(x: 10, y: 100, width: 25, height: 4), line: 2),
            .init(text: "100.00", rectangle: .init(x: 80, y: 100, width: 18, height: 4), line: 2),
            .init(text: "Tax", rectangle: .init(x: 10, y: 90, width: 15, height: 4), line: 3),
            .init(text: "19.00", rectangle: .init(x: 80, y: 90, width: 18, height: 4), line: 3),
            .init(text: "Total", rectangle: .init(x: 10, y: 80, width: 18, height: 4), line: 4),
            .init(text: "119.00", rectangle: .init(x: 80, y: 80, width: 18, height: 4), line: 4),
            .init(text: "2", rectangle: .init(x: 10, y: 70, width: 5, height: 4), line: 5),
            .init(text: "Shipping", rectangle: .init(x: 30, y: 70, width: 25, height: 4), line: 5),
            .init(text: "5.00", rectangle: .init(x: 80, y: 70, width: 18, height: 4), line: 5),
        ]
        let threeColumn = try ReceiptExtractor.Prepared(
            ReceiptDocument(pages: [.init(pointsPerMillimeter: 1, words: threeColumnWords)])
        ).evaluate(.init())
        XCTAssertEqual(threeColumn.lineItems.map(\.description), ["Service"])
        XCTAssertEqual(threeColumn.totals?.status, .matched)
        XCTAssertTrue(threeColumn.lineItemsMayBeIncomplete)
        XCTAssertTrue(threeColumn.needsReview)
    }

    func testDisplayOnlyRotationMatchesUnrotatedInvoiceTableAndTotals() throws {
        try requireReceiptBackend()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rows: [(Int, Int, String)] = [
            (100, 620, "Invoice number:"), (260, 620, "NW-4711"),
            (100, 560, "Description"), (450, 560, "Amount"),
            (100, 530, "Shipping box"), (450, 530, "30.00"),
            (100, 500, "Packing tape"), (450, 500, "20.00"),
            (100, 460, "Subtotal"), (450, 460, "50.00"),
            (100, 430, "Tax"), (450, 430, "9.50"),
            (100, 400, "Total"), (450, 400, "59.50"),
        ]
        let unrotated = try makePDF(
            in: directory, name: "display-0", rotation: 0, rows: rows, uprightText: false)
        let displayRotated = try makePDF(
            in: directory, name: "display-90", rotation: 90, rows: rows, uprightText: false)
        let mask = ReceiptMask(fields: [
            ReceiptField(name: "Number", rule: .rightOf(label: "Invoice number", kind: .identifier)),
        ])
        let baseline = try ReceiptExtractor.Prepared(ReceiptPDF.read(at: unrotated)).evaluate(mask)
        let rotated = try ReceiptExtractor.Prepared(ReceiptPDF.read(at: displayRotated)).evaluate(mask)

        XCTAssertEqual(baseline.fields.first?.value, "NW-4711")
        XCTAssertEqual(rotated.fields.first?.value, baseline.fields.first?.value)
        XCTAssertEqual(rotated.lineItems.map(\.description), ["Shipping box", "Packing tape"])
        XCTAssertEqual(rotated.lineItems.map(\.amount), ["30.00", "20.00"])
        XCTAssertEqual(rotated.lineItems.map(\.description), baseline.lineItems.map(\.description))
        XCTAssertEqual(rotated.lineItems.map(\.amount), baseline.lineItems.map(\.amount))
        XCTAssertFalse(rotated.lineItemsMayBeIncomplete)
        XCTAssertEqual(rotated.totals?.status, .matched)
        XCTAssertEqual(rotated.totals?.net?.text, "50.00")
        XCTAssertEqual(rotated.totals?.tax?.text, "9.50")
        XCTAssertEqual(rotated.totals?.gross?.text, "59.50")
        XCTAssertEqual(rotated.fields.first?.sources.first?.rectangle, baseline.fields.first?.sources.first?.rectangle)
        XCTAssertEqual(
            rotated.lineItems.first?.sources.first?.rectangle,
            baseline.lineItems.first?.sources.first?.rectangle)
    }

    func testRotatedInvoiceKeepsTheWholeTableWithAnAmbiguousTaxLabel() throws {
        try requireReceiptBackend()
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let rows: [(Int, Int, String)] = [
            (100, 510, "Description"), (470, 510, "Amount"),
            (100, 481, "Service"), (470, 481, "20.00"),
            (100, 452, "Tax"), (470, 452, "10.00"),
            (100, 423, "Shipping"), (470, 423, "5.00"),
        ]
        for rotation in [0, 90] {
            let source = try makePDF(
                in: directory, name: "invoice-\(rotation)", rotation: rotation, rows: rows,
                uprightText: rotation == 90)
            let original = try Data(contentsOf: source)
            let document = try ReceiptPDF.read(at: source)
            let result = try ReceiptExtractor.Prepared(document).evaluate(.init())
            XCTAssertEqual(
                result.lineItems.map(\.description), ["Service", "Tax", "Shipping"],
                "Rotation \(rotation): \(document.pages[0].words.map(\.text))")
            XCTAssertEqual(result.lineItems.map(\.amount), ["20.00", "10.00", "5.00"])
            XCTAssertTrue(result.lineItemsMayBeIncomplete)
            XCTAssertTrue(result.needsReview)
            XCTAssertNil(result.totals)
            if let first = result.lineItems.first {
                let evidence = try XCTUnwrap(first.sources.first)
                let expectedX = rotation == 90 ? 700 - 481 : 100
                let baselineEdge = rotation == 90 ? evidence.rectangle.cgRect.maxX : evidence.rectangle.x
                XCTAssertEqual(baselineEdge, Double(expectedX) * 25.4 / 72, accuracy: 3)
                XCTAssertEqual(evidence.origin, .embeddedText)
            }
            XCTAssertEqual(try Data(contentsOf: source), original)
        }
    }

    func testUncertainOCRRegionKeepsTextAndMarksTheCSVForReview() throws {
        #if os(Linux) || os(Windows)
        let tsv = [
            "level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext",
            "1\t1\t0\t0\t0\t0\t0\t0\t100\t100\t-1\t",
            "5\t1\t1\t1\t1\t1\t10\t20\t15\t8\t0\tA-42",
        ].joined(separator: "\n")
        let recognition = try TesseractOCR.parseTSV(tsv, width: 100, height: 100, captureWords: true)
        #else
        let recognition = TextRecognition(text: "", lines: [], words: [
            RecognizedTextWord(
                text: "A-42", bounds: CGRect(x: 0.1, y: 0.72, width: 0.15, height: 0.08), line: 0,
                isUncertain: true)
        ])
        #endif
        let words = try ReceiptOCR.pageWords(
            recognition, bounds: CGRect(x: 0, y: 0, width: 100, height: 100), rotation: 0)
        let field = ReceiptField(
            name: "Number", rule: .region(page: 0, rectangle: ReceiptRectangle(x: 0, y: 50, width: 50, height: 45)))
        let mask = ReceiptMask(fields: [field])
        let document = ReceiptDocument(pages: [.init(pointsPerMillimeter: 1, words: words)])
        let result = try ReceiptExtractor.Prepared(document).evaluate(mask)
        XCTAssertEqual(result.fields.first?.value, "A-42")
        XCTAssertEqual(result.fields.first?.status, .ambiguous)
        XCTAssertEqual(result.fields.first?.sources.count, 1)
        XCTAssertTrue(result.needsReview)
        var csv = ReceiptCSV(mask: mask)
        try csv.append(result, source: URL(fileURLWithPath: "/source.pdf"))
        let row = String(decoding: csv.data, as: UTF8.self).components(separatedBy: "\r\n")[1]
        XCTAssertTrue(row.split(separator: ",")[3] == "\"true\"")
        XCTAssertTrue(row.hasSuffix(",\"A-42\""))
    }

    func testRotatedOCREvidenceKeepsPDFCoordinatesAndMatchesTheVisibleRow() throws {
        let recognition = TextRecognition(text: "", lines: [], words: [
            RecognizedTextWord(text: "Invoice", bounds: CGRect(x: 0.1, y: 0.7, width: 0.1, height: 0.05), line: 0),
            RecognizedTextWord(text: "number:", bounds: CGRect(x: 0.21, y: 0.7, width: 0.1, height: 0.05), line: 0),
            RecognizedTextWord(text: "A-42", bounds: CGRect(x: 0.5, y: 0.7, width: 0.12, height: 0.05), line: 0),
        ])
        let bounds = CGRect(x: 5, y: 10, width: 100, height: 160)
        for rotation in [0, 90, 180, 270] {
            let words = try ReceiptOCR.pageWords(recognition, bounds: bounds, rotation: rotation)
            let document = ReceiptDocument(pages: [ReceiptPage(
                pointsPerMillimeter: 1, words: words, displayRotation: rotation)])
            let fields = [ReceiptField(name: "Number", rule: .rightOf(label: "Invoice number", kind: .identifier))]
            let result = try ReceiptExtractor.Prepared(document).evaluate(ReceiptMask(fields: fields))
            XCTAssertEqual(result.fields.first?.value, "A-42")
            let source = try XCTUnwrap(result.fields.first?.sources.first)
            XCTAssertEqual(source.origin, .ocr)
            XCTAssertTrue(bounds.contains(source.rectangle.cgRect))
            if rotation == 90 {
                XCTAssertEqual(source.rectangle.x, 30, accuracy: 1e-8)
                XCTAssertEqual(source.rectangle.y, 90, accuracy: 1e-8)
            }
        }
    }

    func testCSVQuotesCellsAndProtectsSpreadsheetFormulaPrefixes() throws {
        let field = ReceiptField(
            name: "Text", rule: .region(page: 0, rectangle: ReceiptRectangle(x: 0, y: 0, width: 20, height: 20)))
        let mask = ReceiptMask(partner: "Supplier", documentType: "Invoice", fields: [field])
        var result = ReceiptExtractor.evaluate(mask, in: ReceiptDocument(pages: []))
        let corrected = " =SUM(1,2), \"quoted\"" + "\nMore text"
        result.correct(field: field.id, value: corrected)
        var csv = ReceiptCSV(mask: mask)
        try csv.append(result, source: URL(fileURLWithPath: "/source.pdf"))
        let text = String(decoding: csv.data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"' =SUM(1,2), \"\"quoted\"\"\nMore text\"\r\n"))
        XCTAssertEqual(result.fields.first?.value, corrected)
    }

    #if os(Linux) || os(Windows)
    func testTesseractWordGeometryUsesTheRasterAndPreservesSeparateCandidates() throws {
        let tsv = [
            "level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext",
            "1\t1\t0\t0\t0\t0\t0\t0\t100\t200\t-1\t",
            "5\t1\t1\t1\t1\t1\t10\t20\t15\t8\t92\tInvoice",
            "5\t1\t1\t1\t1\t2\t30\t20\t15\t8\t93\tdate",
            "5\t1\t1\t1\t2\t1\t10\t40\t40\t8\t91\t2026-12-29",
        ].joined(separator: "\n")
        let recognition = try TesseractOCR.parseTSV(tsv, width: 100, height: 200, captureWords: true)
        XCTAssertEqual(recognition.words.map(\.text), ["Invoice", "date", "2026-12-29"])
        XCTAssertEqual(recognition.words.map(\.line), [0, 0, 1])
        let first = try XCTUnwrap(recognition.words.first?.bounds)
        XCTAssertEqual(first.minX, 0.1, accuracy: 1e-8)
        XCTAssertEqual(first.minY, 0.86, accuracy: 1e-8)
    }
    #endif

    private func requireReceiptBackend() throws {
        #if os(Linux)
        guard ExternalToolResolver().isAvailable(.pythonPoppler), FileManager.default.isExecutableFile(atPath: "/usr/bin/qpdf")
        else { throw XCTSkip("Local Poppler and qpdf are required for the receipt fixture") }
        #endif
    }

    private func object(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ReceiptParity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }

    private static func mask() -> ReceiptMask {
        let millimeters = 25.4 / 72
        return ReceiptMask(partner: "Northwood Paper", documentType: "Invoice", fields: [
            ReceiptField(name: "Column", rule: .region(page: 0, rectangle: ReceiptRectangle(
                x: 85 * millimeters, y: 570 * millimeters, width: 150 * millimeters, height: 88 * millimeters))),
            ReceiptField(name: "Number", rule: .rightOf(label: "Invoice number", kind: .identifier)),
            ReceiptField(name: "Date", rule: .rightOf(label: "Invoice date", kind: .date)),
            ReceiptField(name: "Missing", rule: .rightOf(label: "Delivery note date", kind: .date)),
        ])
    }

    private func makePDF(
        in directory: URL, name: String, rotation: Int = 0, unit: Int = 1, drawsText: Bool = true,
        rows fixtureRows: [(Int, Int, String)]? = nil, uprightText: Bool = false, cropped: Bool = false
    ) throws -> URL {
        let scale = Double(unit)
        func dimensions(_ points: [Int]) -> String { points.map { String(Double($0) / scale) }.joined(separator: " ") }
        let rows = fixtureRows ?? [(100, 630, "LEFT ALPHA"), (350, 630, "RIGHT OMEGA"), (100, 595, "LEFT BRAVO"),
                    (350, 595, "RIGHT DELTA"), (100, 540, "Invoice number:"), (250, 540, "NW-4711"),
                    (100, 500, "Invoice date:"), (250, 500, "2026-10-13"), (380, 500, "2026-10-16"),
                    (25, 685, "HIDDEN")]
        let content = drawsText ? "BT /F1 \(18 / scale) Tf\n" + rows.map { x, y, text in
            if uprightText && rotation == 180 {
                return "-1 0 0 -1 \(dimensions([600 - x, 700 - y])) Tm (\(text)) Tj"
            }
            return uprightText
                ? "0 1 -1 0 \(dimensions([700 - y, x])) Tm (\(text)) Tj"
                : "1 0 0 1 \(dimensions([x, y])) Tm (\(text)) Tj"
        }.joined(separator: "\n") + "\nET" : ""
        let cropBox = fixtureRows == nil || cropped ? [50, 70, 570, 670] : [10, 20, 610, 720]
        let pdfObjects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R 6 0 R] /Count 2 /Rotate \(rotation) /MediaBox [\(dimensions([10, 20, 610, 720]))] >>",
            "<< /Type /Page /Parent 2 0 R /CropBox [\(dimensions(cropBox))] /UserUnit \(unit) /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /Page /Parent 2 0 R /Resources << >> >>",
        ]
        var data = Data("%PDF-1.7\n".utf8)
        var offsets: [Int] = []
        for (index, object) in pdfObjects.enumerated() {
            offsets.append(data.count)
            data.append(contentsOf: "\(index + 1) 0 obj\n\(object)\nendobj\n".utf8)
        }
        let xref = data.count
        let entries = offsets.map { String(format: "%010d 00000 n \n", $0) }.joined()
        data.append(contentsOf: "xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n\(entries)".utf8)
        data.append(contentsOf: "trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n".utf8)
        let source = directory.appendingPathComponent(name + ".pdf")
        try data.write(to: source)
        return source
    }
}
