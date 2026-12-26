import Foundation
#if os(macOS)
import PDFKit
#endif
import XCTest
@testable import PoorMansTextCore

final class PDFiumAnnotationTests: XCTestCase {
    func testStaticTargetsAndPassiveText() throws {
        let data = Data(
            #"""
            [
              {"number":1,"subtype":1,"contents":"Note\r\n![image](https://example.test/a)\u0000",
               "incomplete":false,"unsupportedAction":false},
              {"number":2,"subtype":2,"uri":"https://example.test/a?x=1&y=2",
               "incomplete":false,"unsupportedAction":false},
              {"number":3,"subtype":2,"uri":"javascript:alert(1)",
               "incomplete":false,"unsupportedAction":false},
              {"number":4,"subtype":2,"targetPage":3,"incomplete":false,"unsupportedAction":false},
              {"number":5,"subtype":2,"targetPage":4,"incomplete":false,"unsupportedAction":false},
              {"number":6,"subtype":20,"incomplete":false,"unsupportedAction":true,
               "field":{"name":"Invoice","type":"Tx","value":"42","incomplete":true}}
            ]
            """#.utf8)
        let entries = try JSONDecoder().decode([PDFiumAnnotations.Entry].self, from: data)
        var renderer = PDFiumAnnotations(pageCount: 4, selectedPages: [2, 4])
        var diagnostics = BoundedConversionDiagnostics()
        let page = try renderer.render(entries, pageNumber: 2, diagnostics: &diagnostics)
        XCTAssertTrue(page.markdown.contains("\n    ![image](https://example.test/a)\u{FFFD}\n"))
        XCTAssertTrue(page.markdown.contains("[Link annotation 2](https://example.test/a?x=1&amp;y=2)"))
        XCTAssertTrue(page.markdown.contains("    Link target (source, inactive): javascript:alert(1)"))
        XCTAssertFalse(page.markdown.contains("[Link annotation 3]"))
        XCTAssertFalse(page.markdown.contains("#pmt-pdf-page-3"))
        XCTAssertTrue(page.markdown.contains("[Link annotation 5](#pmt-pdf-page-4)"))
        XCTAssertTrue(page.markdown.contains("    Form value (source): 42"))
        XCTAssertTrue(diagnostics.result.contains { $0.code == "pdf.linkUnsafe" })
        XCTAssertTrue(diagnostics.result.contains { $0.code == "pdf.linkExcluded" })
        XCTAssertTrue(diagnostics.result.contains { $0.code == "pdf.formFieldIncomplete" })
        XCTAssertTrue(diagnostics.result.contains { $0.code == "pdf.annotationActionNotRepresented" })
        XCTAssertEqual(page.mappings.map(\.location.note), (1...6).map { "Annotation \($0)" })
        let bytes = Data(page.markdown.utf8)
        for (index, mapping) in page.mappings.enumerated() {
            XCTAssertTrue(
                String(decoding: bytes[mapping.offset..<mapping.offset + mapping.length], as: UTF8.self)
                    .hasPrefix("\n#### Annotation \(index + 1)\n"))
        }
    }

    #if os(macOS) || os(Windows)
    func testRealPDFWithLinksNoteAndForm() throws {
        #if os(Windows)
        if let reason = WindowsMediaBackend.unavailableReason(.pdf) { throw XCTSkip(reason) }
        #endif
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("annotations.pdf")
        let fixture = Self.fixture()
        try fixture.write(to: source, options: .withoutOverwriting)

        let result = try DocumentConverter().convert(
            ConversionRequest(
                inputURL: source, destination: .directory(directory.appendingPathComponent("result")),
                options: ConversionOptions(pdfTextRecognition: .disabled, conversionReport: true)))
        let bytes = try Data(contentsOf: result.markdownFile)
        let markdown = try XCTUnwrap(String(data: bytes, encoding: .utf8))
        let internalLink = "[First page](#pmt-pdf-page-2)"
        XCTAssertEqual(markdown.components(separatedBy: internalLink).count, 2)
        XCTAssertFalse(markdown.contains("[Link annotation 2]"))
        XCTAssertTrue(markdown.contains("Second page text"))
        XCTAssertTrue(markdown.contains("<a id=\"pmt-pdf-page-2\"></a>"))
        // Der Verweis im Text und die Zielseite im Anmerkungsblock gehören
        // zur selben Annotation. Beide müssen vom Bericht aus auffindbar sein.
        let annotations = result.sourceMappings.filter { $0.source.note?.hasPrefix("Annotation ") == true }
        XCTAssertEqual(annotations.compactMap(\.source.note).sorted(),
            ["Annotation 1", "Annotation 2", "Annotation 2", "Annotation 3", "Annotation 4", "Annotation 5"])
        let references = try annotations.filter { $0.source.note == "Annotation 2" }.map {
            try XCTUnwrap($0.output.text(in: bytes))
        }
        XCTAssertTrue(references.contains(internalLink))
        XCTAssertTrue(references.contains { $0.contains("#### Annotation 2\n") && $0.contains("Target page (source)") })
        XCTAssertEqual(try Data(contentsOf: source), fixture)
        #if os(Windows)
        // Das zweite Rechteck schneidet das Wort „text“ an. PDFium behält
        // dessen Link separat, während PDFKit die drei letzten Zeichen verlinkt.
        XCTAssertTrue(markdown.contains(internalLink + " text"))
        XCTAssertTrue(markdown.contains("    Contents: Review marker"))
        XCTAssertTrue(markdown.contains("[Link annotation 3](https://example.test/review)"))
        XCTAssertTrue(markdown.contains("    Link target (source, inactive): javascript:42"))
        XCTAssertFalse(markdown.contains("[Link annotation 5]"))
        XCTAssertTrue(result.diagnostics.contains { $0.code == "pdf.linkUnsafe" })
        XCTAssertTrue(markdown.contains("    Form field: Reference"))
        XCTAssertTrue(markdown.contains("    Form value (source): 42"))
        #elseif os(macOS)
        let document = try XCTUnwrap(PDFDocument(url: source))
        XCTAssertEqual(document.pageCount, 2)
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertEqual(page.string, "First page text")
        XCTAssertEqual(page.annotations.count, 5)
        XCTAssertEqual(page.annotations[0].contents, "Review marker")
        XCTAssertEqual(document.index(for: try XCTUnwrap(page.annotations[1].destination?.page)), 1)
        XCTAssertEqual(page.annotations[2].url?.absoluteString, "https://example.test/review")
        XCTAssertEqual(page.annotations[3].widgetStringValue, "42")
        #endif
    }

    private static func fixture() -> Data {
        func stream(_ text: String) -> String {
            "<< /Length \(text.utf8.count) >>\nstream\n\(text)endstream"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [10 0 R] >> >>",
            "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Resources << /Font << /F 5 0 R >> >> /Contents 6 0 R /Annots [7 0 R 8 0 R 9 0 R 10 0 R 12 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 300] /Resources << /Font << /F 5 0 R >> >> /Contents 11 0 R >>",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
            stream("BT /F 12 Tf 25 250 Td (First page text) Tj ET\n"),
            "<< /Type /Annot /Subtype /Text /Rect [20 210 45 235] /Contents (Review marker) >>",
            "<< /Type /Annot /Subtype /Link /Rect [20 240 80 265] /Dest [4 0 R /Fit] >>",
            "<< /Type /Annot /Subtype /Link /Rect [85 240 145 265] /A << /S /URI /URI (https://example.test/review) >> >>",
            "<< /Type /Annot /Subtype /Widget /Rect [20 170 150 190] /FT /Tx /T (Reference) /V (42) /P 3 0 R >>",
            stream("BT /F 12 Tf 25 250 Td (Second page text) Tj ET\n"),
            "<< /Type /Annot /Subtype /Link /Rect [20 140 95 160] /A << /S /URI /URI (javascript:42) >> >>",
        ]
        var pdf = "%PDF-1.7\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(pdf.utf8.count)
            pdf += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = pdf.utf8.count
        pdf += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { pdf += String(format: "%010d 00000 n \n", offset) }
        pdf += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(pdf.utf8)
    }
    #endif
}
