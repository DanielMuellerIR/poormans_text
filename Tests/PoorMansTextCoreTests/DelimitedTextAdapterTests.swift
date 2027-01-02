import Foundation
import XCTest
@testable import PoorMansTextCore

/// CSV und TSV laufen als Ein-Blatt-Mappe durch den Tabellen-Renderer. Die
/// Endung entscheidet über die Erkennung, der Inhalt über Trennzeichen,
/// Kodierung und Gültigkeit.
final class DelimitedTextAdapterTests: XCTestCase {
    func testUTF16SurrogateAtInspectionBoundarySurvivesRealConversion() throws {
        let text = String(repeating: "a", count: 32_766) + "😀,ENDTOKEN\n"
        for (index, encoding) in [String.Encoding.utf16LittleEndian, .utf16BigEndian].enumerated() {
            let source = root.appendingPathComponent("utf16-\(index).csv")
            let bom = encoding == .utf16LittleEndian ? Data([0xff, 0xfe]) : Data([0xfe, 0xff])
            let bytes = bom + (try XCTUnwrap(text.data(using: encoding)))
            try bytes.write(to: source)
            let result = try DocumentConverter().convert(ConversionRequest(inputURL: source))
            let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)
            XCTAssertTrue(markdown.contains(String(repeating: "a", count: 32_766) + "😀"))
            XCTAssertEqual(markdown.components(separatedBy: "ENDTOKEN").count - 1, 1)
            XCTAssertEqual(try Data(contentsOf: source), bytes)
        }
    }
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "PoorMansTextCSVTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testSemicolonCSVWithQuotesAndEmbeddedNewlinesBecomesATable() throws {
        let csv = "Name;Preis;Notiz\r\n\"Müller, Anna\";12,50;\"Zeile 1\nZeile 2\"\r\nSchmidt;7;\"Er sagte \"\"Hallo\"\"\"\r\n"
        let sourceURL = root.appendingPathComponent("Preise.csv")
        try Data(csv.utf8).write(to: sourceURL)

        let result = try DocumentConverter().convert(ConversionRequest(inputURL: sourceURL))

        XCTAssertEqual(result.format, .csv)
        XCTAssertTrue(result.diagnostics.isEmpty, result.warnings.joined())
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)
        XCTAssertTrue(markdown.contains("## Sheet: Preise"), markdown)
        XCTAssertTrue(markdown.contains("| Name | Preis | Notiz |"), markdown)
        XCTAssertTrue(markdown.contains("| Müller, Anna | 12,50 | Zeile 1<br>Zeile 2 |"), markdown)
        XCTAssertTrue(markdown.contains("Er sagte \"Hallo\""), markdown)
    }

    func testSemicolonHeaderKeepsBothColumnsWhenTheLastRowIsShort() throws {
        let source = root.appendingPathComponent("short.csv")
        let bytes = Data("Name;Ort\nAlice\n".utf8)
        try bytes.write(to: source)
        let result = try DocumentConverter().convert(ConversionRequest(inputURL: source))
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)
        XCTAssertTrue(markdown.contains("| Name | Ort |"), markdown)
        XCTAssertTrue(markdown.contains("| Alice |  |"), markdown)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testTSVUsesTabsEvenWhenCellsContainCommas() throws {
        let tsv = "A\tB\n1,5\t2,5\n"
        let sourceURL = root.appendingPathComponent("Werte.tsv")
        try Data(tsv.utf8).write(to: sourceURL)

        let result = try DocumentConverter().convert(ConversionRequest(inputURL: sourceURL))

        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)
        XCTAssertTrue(markdown.contains("| 1,5 | 2,5 |"), markdown)
    }

    func testWindows1252IsReadWithAWarningAndBOMsAreHonored() throws {
        let latin = root.appendingPathComponent("Latin.csv")
        try Data("Ort,Größe\nKöln,groß\n".data(using: .windowsCP1252)!).write(to: latin)
        let latinResult = try DocumentConverter().convert(ConversionRequest(inputURL: latin))
        XCTAssertTrue(latinResult.diagnostics.contains(.delimitedTextEncodingAssumed))
        XCTAssertTrue(try String(contentsOf: latinResult.markdownFile, encoding: .utf8).contains("| Köln | groß |"))
        XCTAssertTrue(try DocumentConverter().inspect(latin).expectedWarnings.contains(.delimitedTextEncodingAssumed))

        let utf16 = root.appendingPathComponent("Utf16.csv")
        var bytes = Data([0xFF, 0xFE])
        bytes.append("x,y\nä,ö\n".data(using: .utf16LittleEndian)!)
        try bytes.write(to: utf16)
        let utf16Result = try DocumentConverter().convert(ConversionRequest(inputURL: utf16))
        XCTAssertTrue(utf16Result.diagnostics.isEmpty)
        XCTAssertTrue(try String(contentsOf: utf16Result.markdownFile, encoding: .utf8).contains("| ä | ö |"))

        let bom = root.appendingPathComponent("Bom.csv")
        try (Data([0xEF, 0xBB, 0xBF]) + Data("k,v\n1,2\n".utf8)).write(to: bom)
        let bomResult = try DocumentConverter().convert(ConversionRequest(inputURL: bom))
        XCTAssertTrue(try String(contentsOf: bomResult.markdownFile, encoding: .utf8).contains("| k | v |"))
    }

    func testBinaryContentAndForeignExtensionsAreRejected() throws {
        let binary = root.appendingPathComponent("Bild.csv")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: binary)
        XCTAssertThrowsError(try DocumentConverter().convert(ConversionRequest(inputURL: binary))) { error in
            guard case ConversionError.invalidInput(_, let format, let reason) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertEqual(format, .csv)
            XCTAssertTrue(reason.contains("binary"), reason)
        }

        // Ohne die Endung ist reiner Text keine Tabelle; er bleibt unbekannt.
        let text = root.appendingPathComponent("Notiz.txt")
        try Data("a,b\n1,2\n".utf8).write(to: text)
        XCTAssertThrowsError(try DocumentConverter().convert(ConversionRequest(inputURL: text))) { error in
            guard case ConversionError.unsupportedInput = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    /// Ein Komma mit folgendem Kombinationszeichen ist als Graphem ein anderes
    /// Zeichen; der Parser trennte dort nicht. Auf Skalaren trennt es, und das
    /// Kombinationszeichen beginnt das nächste Feld. CR+LF bleibt ein
    /// Zeilenende, in Anführungszeichen bleibt es Text.
    func testDelimitersAreComparedAsUnicodeScalars() throws {
        let rows = try DelimitedTextParser.parse("a,\u{0301}b\r\nc,\"x\r\ny\"\rd\n", delimiter: ",")
        XCTAssertEqual(rows.map { $0.map(\.displayText) }, [["a", "\u{0301}b"], ["c", "x\r\ny"], ["d"]])
        XCTAssertThrowsError(try DelimitedTextParser.parse("a", delimiter: "\u{0301}\u{0301}"))
    }

    func testDelimiterSniffingPrefersTheConsistentSeparator() throws {
        XCTAssertEqual(try sniffDelimiter(in: "a;b;c\n1;2;3\n"), ";")
        XCTAssertEqual(try sniffDelimiter(in: "a,b\n1,2\n"), ",")
        XCTAssertEqual(try sniffDelimiter(in: "a|b\n1|2\n"), "|")
        // Kommas im Text, Semikolons als Struktur: das gleichmäßige Zeichen gewinnt.
        XCTAssertEqual(try sniffDelimiter(in: "Name;Ort\nMüller, A.;Köln\nB;C, D, E\n"), ";")
        XCTAssertEqual(try sniffDelimiter(in: "nur text\nohne trenner\n"), ",")
        // Nur die ersten zwanzig Datensätze zählen; der Rest der Datei wird nicht
        // mehr zerlegt und darf das Ergebnis nicht ändern.
        let head = String(repeating: "a;b;c\n", count: 20)
        XCTAssertEqual(try sniffDelimiter(in: head), ";")
        XCTAssertEqual(try sniffDelimiter(in: head + String(repeating: "x,y,z\n", count: 100)), ";")
    }

    func testQuotedSeparatorsAndNewlinesDoNotChangeCSVColumns() throws {
        let csv = "\"a,b,c\";d\n\"e,f,g\";\"h\ni\"\n"
        XCTAssertEqual(try sniffDelimiter(in: csv), ";")
        XCTAssertEqual(try sniffDelimiter(in: "a;\u{0301}b\nc;\u{0301}d\n"), ";")
        let source = root.appendingPathComponent("quoted.csv")
        let bytes = Data(csv.utf8)
        try bytes.write(to: source)
        let result = try DocumentConverter().convert(ConversionRequest(inputURL: source))
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)
        XCTAssertTrue(markdown.contains("| a,b,c | d |"), markdown)
        XCTAssertTrue(markdown.contains("| e,f,g | h<br>i |"), markdown)
        XCTAssertEqual(markdown.components(separatedBy: "\n").filter { $0.hasPrefix("|") }.count, 3)
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testFinalQuotedEmptyCellIsARecord() throws {
        XCTAssertEqual(try DelimitedTextParser.parse("\"\"", delimiter: ",").map { $0.map(\.displayText) }, [[""]])
        XCTAssertEqual(try DelimitedTextParser.parse("x\n\"\"", delimiter: ",").map { $0.map(\.displayText) }, [["x"], [""]])
        XCTAssertEqual(try DelimitedTextParser.parse("\"\"\n", delimiter: ",").count, 1)
    }

    func testTheLastLineWithoutANewlineCountsAndAnEmptyFileHasNoRows() throws {
        XCTAssertEqual(try DelimitedTextParser.parse("a,b\n1,2", delimiter: ",").count, 2)
        XCTAssertEqual(try DelimitedTextParser.parse("", delimiter: ",").count, 0)
        XCTAssertEqual(try DelimitedTextParser.parse("x\r\n", delimiter: ",").count, 1)
    }
    func testQuotedRecordSurvivesUTF8QuoteAndCRLFChunkBoundaries() throws {
        let block = 262_144
        var csv = "A;B\r\n\""
        let first = String(repeating: "x", count: block - 1 - csv.utf8.count)
        csv += first + "😀\r\n"
        let second = String(repeating: "y", count: 2 * block - 1 - csv.utf8.count)
        csv += second + "\"\"quote\";"
        let third = String(repeating: "z", count: 3 * block - 1 - csv.utf8.count)
        csv += third + "\r\nLAST;2"
        let source = root.appendingPathComponent("Chunk.csv")
        let bytes = Data(csv.utf8)
        try bytes.write(to: source)
        let result = try DocumentConverter().convert(ConversionRequest(inputURL: source))
        let expected = "# Chunk\n\n## Sheet: Chunk\n\n| A | B |\n| --- | --- |\n| "
            + first + "😀<br>" + second + "\"quote | " + third + " |\n| LAST | 2 |\n"
        XCTAssertEqual(try Data(contentsOf: result.markdownFile), Data(expected.utf8))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testLateWindows1252FallbackDecodesTheEarlierBytesWithTheSameEncoding() throws {
        let source = root.appendingPathComponent("Latin.csv")
        var bytes = Data("A;B\n".utf8)
        bytes.append(contentsOf: [0xC3, 0xA9])
        let padding = String(repeating: "x", count: 262_144)
        bytes.append(contentsOf: (";" + padding + "\nC;").utf8)
        bytes.append(0x80)
        try bytes.write(to: source)
        XCTAssertFalse(
            try DocumentConverter().inspect(source).expectedWarnings.contains(.delimitedTextEncodingAssumed))
        let result = try DocumentConverter().convert(ConversionRequest(inputURL: source))
        XCTAssertTrue(result.diagnostics.contains(.delimitedTextEncodingAssumed))
        let expected = "# Latin\n\n## Sheet: Latin\n\n| A | B |\n| --- | --- |\n| Ã© | "
            + padding + " |\n| C | € |\n"
        XCTAssertEqual(try Data(contentsOf: result.markdownFile), Data(expected.utf8))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testRaggedRowsAndBacktickFencePreserveTextbundleSourceRanges() throws {
        let source = root.appendingPathComponent("Text.csv")
        let tick = String(UnicodeScalar(96))
        let tail = tick + "\u{0301}" + String(repeating: tick, count: 3)
        let bytes = Data(("A;B\r\n1;\"before\t🌊\r\nafter\"\r\nnext;\"\";" + tail).utf8)
        try bytes.write(to: source)
        let options = ConversionOptions(spreadsheetRendering: .tabSeparated, outputLayout: .textbundle, sourceMapping: true)
        let result = try DocumentConverter().convert(ConversionRequest(inputURL: source, options: options))
        let fence = String(repeating: tick, count: 4)
        let expected = "# Text\n\n## Sheet: Text\n\n" + fence + "tsv\nA\tB\t\n1\tbefore\\t🌊\\nafter\t\nnext\t\t"
            + tail + "\n" + fence + "\n"
        let markdown = try Data(contentsOf: result.markdownFile)
        XCTAssertEqual(markdown, Data(expected.utf8))
        XCTAssertEqual(result.markdownFile.lastPathComponent, "text.md")
        XCTAssertEqual(result.sourceMappings.map(\.source.cell), ["A1", "B1", "A2", "B2", "A3", "B3", "C3"])
        XCTAssertTrue(result.sourceMappings.allSatisfy { $0.output.file == "text.md" })
        XCTAssertEqual(
            result.sourceMappings.map { $0.output.text(in: markdown) },
            ["A", "B", "1", "before\\t🌊\\nafter", "next", "", tail])
        XCTAssertTrue(try XCTUnwrap(result.sourceIdentity).matchesFile(at: source))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testLateWiderRowFailsTheExpandedBudgetBeforePublication() throws {
        let source = root.appendingPathComponent("Ragged.tsv")
        let destination = root.appendingPathComponent("output")
        let columns = SpreadsheetLimits.maximumColumns
        let height = SpreadsheetLimits.maximumCells / columns
        let bytes = Data((String(repeating: "x\n", count: height) + String(repeating: "\t", count: columns - 1)).utf8)
        try bytes.write(to: source)
        XCTAssertThrowsError(
            try DocumentConverter().convert(ConversionRequest(inputURL: source, destination: .directory(destination)))
        ) { error in
            guard case ConversionError.invalidInput(_, .csv, let reason) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertEqual(reason, SpreadsheetLimits.cellBudgetMessage)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

}


extension DelimitedTextParser {
    static func parse(_ text: String, delimiter: Character) throws -> [[SpreadsheetCell]] {
        guard let separator = delimiter.asciiValue else {
            throw DelimitedTextError("the delimiter must be a single ASCII Unicode scalar")
        }
        var copy = text
        var parser = DelimitedTextParser(separator: separator, mode: .rows)
        var rows = [[SpreadsheetCell]]()
        try copy.withUTF8 { bytes in try parser.consume(bytes) { rows.append($0) } }
        try parser.finish { rows.append($0) }
        return rows
    }
}

private func sniffDelimiter(in text: String) throws -> Character {
    let bytes = Array(text.utf8)
    var detected: Character = ","
    for chunkSize in [1, 5, 6, 13, 262_144] {
        var probe = DelimitedTextProbe(sniffDelimiter: true)
        try bytes.withUnsafeBytes { buffer in
            for start in stride(from: 0, to: buffer.count, by: chunkSize) {
                let end = min(start + chunkSize, buffer.count)
                try probe.consume(UnsafeRawBufferPointer(rebasing: buffer[start..<end]))
            }
        }
        _ = try probe.finish()
        let current = Character(UnicodeScalar(probe.delimiter))
        if chunkSize == 1 { detected = current }
        XCTAssertEqual(current, detected, "Chunk size \(chunkSize)")
    }
    return detected
}
