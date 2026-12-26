import Foundation
import XCTest

@testable import PoorMansTextCore

final class TesseractStructuredOCRTests: XCTestCase {
    private let header =
        "level\tpage_num\tblock_num\tpar_num\tline_num\tword_num\tleft\ttop\twidth\theight\tconf\ttext"
    private let page = "1\t1\t0\t0\t0\t0\t0\t0\t800\t900\t-1\t"

    private func render(_ rows: String, reference: [String]) throws -> StructuredOCRPage? {
        try TesseractStructuredOCR.render(
            [header, page, rows].joined(separator: "\n"), referenceLines: reference,
            width: 800, height: 900, languages: ["eng"])
    }

    func testProjectsParagraphListAndAlignedTableWithoutLosingRepeatedWords() throws {
        let tsv = """
            5\t1\t1\t1\t1\t1\t30\t60\t43\t15\t98\tPacking
            5\t1\t1\t1\t1\t2\t78\t60\t23\t15\t99\tthe
            5\t1\t1\t1\t1\t3\t106\t60\t28\t15\t99\tbox
            5\t1\t1\t1\t2\t1\t30\t82\t22\t15\t98\tfor
            5\t1\t1\t1\t2\t2\t57\t82\t46\t15\t97\tMonday
            5\t1\t2\t1\t1\t1\t34\t140\t7\t13\t88\t•
            5\t1\t2\t1\t1\t2\t53\t140\t21\t15\t99\tNut
            5\t1\t2\t1\t2\t1\t34\t163\t7\t13\t89\t•
            5\t1\t2\t1\t2\t2\t53\t163\t21\t15\t97\tNut
            5\t1\t3\t1\t1\t1\t35\t230\t26\t15\t98\tItem
            5\t1\t4\t1\t1\t1\t240\t230\t49\t15\t97\tAmount
            5\t1\t5\t1\t1\t1\t35\t257\t28\t15\t97\tBolt
            5\t1\t6\t1\t1\t1\t240\t257\t14\t15\t99\t12
            5\t1\t7\t1\t1\t1\t35\t284\t21\t15\t97\tNut
            5\t1\t8\t1\t1\t1\t240\t284\t7\t15\t98\t4
            """
        let reference = [
            "Packing the box", "for Monday", "• Nut", "• Nut", "Item", "Amount", "Bolt", "12", "Nut", "4",
        ]
        let result = try XCTUnwrap(render(tsv, reference: reference))
        XCTAssertEqual(
            result.blocks.map(\.markdown),
            [
                "Packing the box for Monday",
                "- Nut\n- Nut",
                "|  |  |\n| --- | --- |\n| Item | Amount |\n| Bolt | 12 |\n| Nut | 4 |",
            ])
        XCTAssertEqual(
            result.blocks.flatMap { $0.text.split(whereSeparator: \.isWhitespace).map(String.init) },
            [
                "Packing", "the", "box", "for", "Monday", "•", "Nut", "•", "Nut", "Item", "Amount", "Bolt",
                "12", "Nut", "4",
            ])
    }

    func testRecognizesOnlySequentialNumberedItemsWithSharedIndentation() throws {
        let rows = """
            5\t1\t1\t1\t1\t1\t30\t30\t14\t14\t99\t1.
            5\t1\t1\t1\t1\t2\t54\t30\t34\t14\t98\tAlpha
            5\t1\t1\t1\t2\t1\t30\t51\t14\t14\t98\t2.
            5\t1\t1\t1\t2\t2\t54\t51\t30\t14\t98\tBeta
            """
        let list = try XCTUnwrap(render(rows, reference: ["1. Alpha", "2. Beta"]))
        XCTAssertEqual(list.markdown, "1. Alpha\n2. Beta")
        let ambiguous = rows.replacingOccurrences(of: "\t2.", with: "\t4.")
        XCTAssertNil(try render(ambiguous, reference: ["1. Alpha", "4. Beta"]))
    }

    func testMultipleIndependentTextColumnsFallBack() throws {
        let rows = """
            5\t1\t1\t1\t1\t1\t30\t35\t29\t14\t98\tLeft
            5\t1\t2\t1\t1\t1\t230\t35\t40\t14\t98\tRight
            5\t1\t3\t1\t1\t1\t30\t56\t34\t14\t98\tText
            5\t1\t4\t1\t1\t1\t230\t56\t30\t14\t98\tMore
            5\t1\t5\t1\t1\t1\t30\t77\t31\t14\t98\tHere
            5\t1\t6\t1\t1\t1\t230\t77\t35\t14\t98\tThere
            """
        XCTAssertNil(try render(rows, reference: ["Left", "Right", "Text", "More", "Here", "There"]))
    }

    func testDoesNotAcceptChangedTranscriptOrReorderedRepeatedText() throws {
        let rows = """
            5\t1\t1\t1\t1\t1\t30\t35\t30\t14\t98\tBread
            5\t1\t1\t1\t2\t1\t30\t56\t38\t14\t98\tBread
            """
        XCTAssertNil(try render(rows, reference: ["Bread", "Jam"]))
        XCTAssertNil(try render(rows, reference: ["Bread", "[OCR uncertain: Bread]"]))
        XCTAssertTrue(TesseractStructuredOCR.matches(["Bread Bread", "Jam"], ["Bread", "Bread Jam"]))
        XCTAssertFalse(TesseractStructuredOCR.matches(["Bread", "Jam Bread"], ["Bread Bread", "Jam"]))
        XCTAssertFalse(TesseractStructuredOCR.matches(["Bread", "Bread Jam"], ["Bread", "Jam"]))
        XCTAssertFalse(TesseractStructuredOCR.matches(["Café"], ["Cafe\u{301}"]))
    }

}
