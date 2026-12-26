import Foundation
import XCTest
@testable import PoorMansTextCore

final class PDFiumGeometryTests: XCTestCase {
    func testSharedHeadingAndGridRequireVerifiedTextAndClosedBorders() throws {
        typealias Frame = PDFiumTextGeometry.Rectangle
        let rows = [10.0, 40, 70].map { Frame(x: 10, y: $0 - 0.5, width: 140, height: 1) }
        let columns = [10.0, 80, 150].map { Frame(x: $0 - 0.5, y: 10, width: 1, height: 60) }
        var geometry = PDFiumTextGeometry(width: 170, height: 150, lines: [
            .init(text: "Invoice", bounds: .init(x: 20, y: 100, width: 90, height: 20), fontSize: 22, isBold: true),
            .init(text: "Description", bounds: .init(x: 16, y: 50, width: 60, height: 11), fontSize: 12),
            .init(text: "Price", bounds: .init(x: 90, y: 50, width: 25, height: 11), fontSize: 12),
            .init(text: "Paper", bounds: .init(x: 16, y: 20, width: 25, height: 11), fontSize: 12),
            .init(text: "42", bounds: .init(x: 90, y: 20, width: 12, height: 11), fontSize: 12),
        ], ink: rows + columns)
        let lines = try XCTUnwrap(geometry.verifiedLines(matching: "Invoice\nDescription\nPrice\nPaper\n42"))
        let font = PDFStructuredLayout.bodyFont(in: [lines])
        XCTAssertEqual(font, 12)
        let rendered = PDFStructuredLayout.render(lines, pageBounds: geometry.bounds, bodyFont: font,
            headingSizes: [22], hardHyphens: false, tableGrids: geometry.grids)
        XCTAssertTrue(rendered.markdown.contains("### Invoice"))
        XCTAssertTrue(rendered.markdown.contains("| Description | Price |\n| --- | --- |\n| Paper | 42 |"))
        geometry.ink?.removeLast()
        XCTAssertTrue(geometry.grids(textHeight: 11).isEmpty)
    }

    func testInventoryAndMargins() throws {
        let first = PDFiumTextGeometry(width: 300, height: 500, lines: [
            .init(text: "Invoice", bounds: .init(x: 20, y: 476, width: 50, height: 12)),
            .init(text: "Item 42", bounds: .init(x: 30, y: 200, width: 44, height: 11)),
        ])
        let lines = try XCTUnwrap(first.verifiedLines(matching: "Invoice\r\nItem 42"))
        XCTAssertNil(first.verifiedLines(matching: "Invoice\nItem 42\nItem 42"))
        XCTAssertNil(first.verifiedLines(matching: "Invoice\nItem 41"))
        let pages = PDFTextLayout.removingRepeatedMargins([lines, lines], bounds: [first.bounds, first.bounds])
        XCTAssertEqual(pages.map { $0.map(\.text) }, [["Item 42"], ["Item 42"]])
    }

    func testGeometryCannotEscapePageOrReorderText() {
        let first = PDFiumTextGeometry.Line(text: "A", bounds: .init(x: 2, y: 1, width: 10, height: 2))
        let second = PDFiumTextGeometry.Line(text: "B", bounds: .init(x: 2, y: 6, width: 10, height: 2))
        XCTAssertNil(PDFiumTextGeometry(width: 11, height: 20, lines: [first]).verifiedLines(matching: "A"))
        XCTAssertNil(PDFiumTextGeometry(width: 20, height: 20, lines: [first, second]).verifiedLines(matching: "B\nA"))
    }
}
