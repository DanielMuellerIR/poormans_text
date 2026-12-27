import Foundation
import XCTest
@testable import PoorMansTextCore

final class PDFAnnotationLinkTests: XCTestCase {
    private func render(_ json: String, source: String, retainedSource: String? = nil, body: String) throws
        -> (PDFiumAnnotations.Page, [String])
    {
        let entries = try JSONDecoder().decode([PDFiumAnnotations.Entry].self, from: Data(json.utf8))
        var renderer = PDFiumAnnotations(pageCount: 3, selectedPages: [1, 3])
        var diagnostics = BoundedConversionDiagnostics()
        let result = try renderer.render(
            entries, pageNumber: 1, source: source, retainedSource: retainedSource, body: body, diagnostics: &diagnostics)
        return (result, diagnostics.result.map(\.code))
    }

    func testRemovedHeaderCannotLinkNewlyDehyphenatedBody() throws {
        let bounds = CGRect(x: 0, y: 0, width: 300, height: 500)
        let lines = zip(["datenbank", "daten-", "bank", "Beleg"], [475, 280, 265, 250]).map {
            PDFTextLine(text: $0.0, bounds: CGRect(x: 20, y: $0.1, width: 80, height: 12))
        }
        let filtered = PDFTextLayout.removingRepeatedMargins([lines, lines], bounds: [bounds, bounds])
        let source = lines.map(\.text).joined(separator: "\n")
        for pageLines in filtered {
            let body = PDFTextLayout.text(pageLines, hardHyphens: true)
            XCTAssertEqual(body, "datenbank\nBeleg")
            let (page, codes) = try render(#"""
                [{"number":1,"subtype":2,"uri":"https://example.test/header","textLines":["datenbank"],
                  "rectangle":{"x":20,"y":475,"width":80,"height":12},"unsupportedAction":false,"incomplete":false},
                 {"number":2,"subtype":2,"uri":"https://example.test/body","textLines":["Beleg"],
                  "rectangle":{"x":20,"y":250,"width":80,"height":12},"unsupportedAction":false,"incomplete":false}]
                """#, source: source, retainedSource: pageLines.map(\.text).joined(separator: "\n"), body: body)
            XCTAssertEqual(page.body, "datenbank\n[Beleg](https://example.test/body)")
            XCTAssertTrue(page.markdown.contains("https://example.test/header"))
            XCTAssertEqual(codes.filter { $0 == "pdf.linkPreserved" }.count, 1)
        }
    }

    func testInlineLinkAndPassiveMetadataHaveIndependentUTF8Mappings() throws {
        let (page, codes) = try render(
            #"""
            [
             {"number":1,"subtype":2,"uri":"https://example.test/a?x=1&y=2","contents":"Text [x]",
              "rectangle":{"x":1,"y":1,"width":20,"height":10},
              "textLines":["Hôtel_1"],"unsupportedAction":false,"incomplete":false},
             {"number":2,"subtype":2,"targetPage":3,"textLines":["Seite drei"],
              "rectangle":{"x":18,"y":23,"width":40,"height":10},"unsupportedAction":false,"incomplete":false}
            ]
            """#, source: "Ä Hôtel_1 und Seite drei", body: #"Ä Hôtel\_1 und Seite drei"#)
        let external = #"[Hôtel\_1](https://example.test/a?x=1&amp;y=2)"#
        let local = "[Seite drei](#pmt-pdf-page-3)"
        XCTAssertEqual(page.body, "Ä \(external) und \(local)")
        XCTAssertEqual(codes.filter { $0 == "pdf.linkPreserved" }.count, 2)
        XCTAssertFalse(page.markdown.contains("[Link annotation"))
        XCTAssertEqual(page.inlineLinks.map(\.entry), [0, 1])
        let data = Data(page.body.utf8)
        XCTAssertEqual(page.inlineLinks.map {
            String(decoding: data[$0.offset..<($0.offset + $0.length)], as: UTF8.self)
        }, [external, local])
        XCTAssertTrue(page.markdown.contains("    Contents: Text [x]"))
        XCTAssertTrue(page.markdown.contains("    Target page (source): 3"))
        XCTAssertEqual(page.mappings.count, 2)
    }

    func testOnlyUniqueAndCompleteLinksCanChangeDigitalText() throws {
        let json = #"""
            [
              {"number":1,"subtype":2,"uri":"https://example.test/1","textLines":["Alpha Beta","Title"],
               "rectangle":{"x":1,"y":1,"width":10,"height":10},"unsupportedAction":false,"incomplete":false},
              {"number":2,"subtype":2,"uri":"https://example.test/2","textLines":["Beta Gamma"],
               "rectangle":{"x":1,"y":1,"width":10,"height":10},"unsupportedAction":false,"incomplete":false},
              {"number":3,"subtype":2,"uri":"https://example.test/3","textLines":["Repeat"],
               "rectangle":{"x":1,"y":1,"width":10,"height":10},"unsupportedAction":false,"incomplete":false},
              {"number":4,"subtype":2,"targetPage":2,"textLines":["Hidden"],
               "rectangle":{"x":1,"y":1,"width":10,"height":10},"unsupportedAction":false,"incomplete":false},
              {"number":5,"subtype":2,"uri":"javascript:unsafe","textLines":["Unsafe"],
               "rectangle":{"x":1,"y":1,"width":10,"height":10},"unsupportedAction":false,"incomplete":false}
            ]
            """#
        let body = "Title\nAlpha Beta Gamma\nRepeat\nHidden Unsafe"
        let (page, codes) = try render(json, source: body + "\nRepeat", body: body)
        XCTAssertEqual(page.body, body)
        XCTAssertTrue(page.inlineLinks.isEmpty)
        XCTAssertEqual(codes.filter { $0 == "pdf.linkTextUnavailable" }.count, 3)
        XCTAssertTrue(codes.contains("pdf.linkExcluded"))
        XCTAssertTrue(codes.contains("pdf.linkUnsafe"))
        XCTAssertFalse(page.markdown.contains("](javascript:"))
        XCTAssertFalse(page.markdown.contains("#pmt-pdf-page-2"))
        for index in 1...3 {
            XCTAssertTrue(page.markdown.contains("[Link annotation \(index)](https://example.test/\(index))"))
        }
    }

    func testMissingGeometryAndImageSyntaxNeverCreateInlineLinks() throws {
        let source = "!Image Reference"
        let (page, _) = try render(
            #"""
            [
              {"number":1,"subtype":2,"uri":"https://example.test/image","textLines":["Image"],
               "rectangle":{"x":1,"y":1,"width":10,"height":10},"unsupportedAction":false,"incomplete":false},
              {"number":2,"subtype":2,"uri":"https://example.test/missing","textLines":["Reference"],
               "unsupportedAction":false,"incomplete":false}
            ]
            """#, source: source, body: source)
        XCTAssertEqual(page.body, source)
        XCTAssertTrue(page.inlineLinks.isEmpty)
        XCTAssertFalse(page.markdown.contains("!["))
    }
}
