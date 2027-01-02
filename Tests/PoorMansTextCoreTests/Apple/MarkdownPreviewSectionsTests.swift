import Foundation
import XCTest
@testable import PoorMansTextAppSupport
@testable import PoorMansTextCore

final class MarkdownPreviewSectionsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PMTPreview-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

    func testPagingPreservesEveryByteAcrossSplitScalars() throws {
        let limit = MarkdownPreview.byteLimit
        let text = "\u{FEFF}" + String(repeating: "a", count: limit - 5) + "🌻"
            + String(repeating: "あ", count: limit / 2) + "\n# Ende\n"
        let file = directory.appendingPathComponent("paging.md")
        try Data(text.utf8).write(to: file)
        let preview = try MarkdownPreview.read(file)
        XCTAssertTrue(preview.truncated)
        let complete = try MarkdownPreview.read(file, limit: Int.max - 1)
        XCTAssertFalse(complete.truncated)
        XCTAssertEqual(complete.text, text)
        XCTAssertEqual(preview.firstSection.endOffset, limit - 2)
        var section = preview.firstSection
        var forward = Data(), backward = Data()
        while true {
            XCTAssertLessThanOrEqual(section.text.utf8.count, limit)
            forward.append(Data(section.text.utf8))
            if section.endOffset == preview.byteCount { break }
            let next = try preview.adjacent(to: section, backwards: false)
            XCTAssertEqual(next.offset, section.endOffset)
            section = next
        }
        while true {
            XCTAssertLessThanOrEqual(section.text.utf8.count, limit)
            backward.insert(contentsOf: section.text.utf8, at: 0)
            if section.offset == 0 { break }
            let previous = try preview.adjacent(to: section, backwards: true)
            XCTAssertEqual(previous.endOffset, section.offset)
            section = previous
        }
        XCTAssertEqual(forward, Data(text.utf8))
        XCTAssertEqual(backward, forward)
    }

    func testSearchCrossesBoundariesInBothDirectionsAndWraps() throws {
        let boundary = MarkdownPreview.byteLimit - 2
        let marker = "FInd-🌿-Ä"
        let prefix = String(repeating: "x", count: boundary)
        let padding = String(repeating: "ä", count: MarkdownPreview.byteLimit / 2)
        let text = prefix + marker + padding + marker
        let file = directory.appendingPathComponent("search.md")
        try Data(text.utf8).write(to: file)
        let preview = try MarkdownPreview.read(file)
        let first = try XCTUnwrap(preview.find("find-🌿-ä", from: 0, backwards: false))
        XCTAssertEqual(first.bytes, boundary..<(boundary + marker.utf8.count))
        let second = try XCTUnwrap(preview.find(marker, from: first.bytes.upperBound, backwards: false))
        XCTAssertEqual(second.bytes.upperBound, text.utf8.count)
        XCTAssertEqual(try preview.find(marker, from: second.bytes.upperBound, backwards: false)?.bytes,
            first.bytes)
        XCTAssertEqual(try preview.find(marker, from: second.bytes.lowerBound, backwards: true)?.bytes,
            first.bytes)
        XCTAssertEqual(try preview.find(marker, from: first.bytes.lowerBound, backwards: true)?.bytes,
            second.bytes)
        let range = try XCTUnwrap(first.section.selection(for: first.bytes))
        XCTAssertEqual((first.section.text as NSString).substring(with: range), marker)
        XCTAssertNil(try preview.find("Unauffindbar", from: 0, backwards: false))
        XCTAssertThrowsError(
            try preview.find(
                String(repeating: "a", count: MarkdownPreview.searchLimit + 1), from: 0, backwards: false))
        let wrappedFile = directory.appendingPathComponent("wrap.md")
        try Data((prefix + marker + padding).utf8).write(to: wrappedFile)
        let wrapped = try MarkdownPreview.read(wrappedFile)
        XCTAssertEqual(try wrapped.find(marker, from: boundary + 2, backwards: false)?.bytes, first.bytes)
        XCTAssertEqual(try wrapped.find(marker, from: boundary + 2, backwards: true)?.bytes, first.bytes)
    }

    func testSearchWrapCanEndInsideUTF8Scalar() throws {
        let file = directory.appendingPathComponent("wrap-scalar.md")
        try Data(("Z" + String(repeating: "🌻", count: 32)).utf8).write(to: file)
        let preview = try MarkdownPreview.read(file)
        for offset in 1...4 {
            XCTAssertEqual(try preview.find("Z", from: offset, backwards: false)?.bytes, 0..<1)
            XCTAssertNil(try preview.find("X", from: offset, backwards: false))
        }
    }

    func testOnlyVerifiedUnchangedMarkdownCanRevealLateSourceRanges() throws {
        let file = directory.appendingPathComponent("verified.md")
        let prefix = String(repeating: "Zeile 🎶\n", count: 40_000)
        let sentence = "Ausgewählte Zelle 🌻"
        let data = Data((prefix + sentence + "\n").utf8)
        try data.write(to: file)
        let expected = ConversionOutputFile(
            path: "chapter/verified.md", sha256: ConversionFileFingerprint.digest(data), byteCount: data.count)
        let target = ConversionTextRange(
            file: expected.path, utf8Offset: prefix.utf8.count, utf8Length: sentence.utf8.count)
        let early = try MarkdownPreview.read(file)
        XCTAssertNil(try early.verifiedSection(for: target))
        let preview = try MarkdownPreview.read(file, expected: expected)
        XCTAssertEqual(preview.matchesExpectedOutput, true)
        let section = try XCTUnwrap(preview.verifiedSection(for: target))
        let bytes = try XCTUnwrap(preview.verifiedByteRange(for: target))
        let selection = try XCTUnwrap(section.selection(for: bytes))
        XCTAssertEqual((section.text as NSString).substring(with: selection), sentence)
        let largeTarget = ConversionTextRange(file: expected.path, utf8Offset: 0, utf8Length: data.count)
        let start = try XCTUnwrap(preview.verifiedSection(for: largeTarget))
        let largeRange = try XCTUnwrap(preview.verifiedByteRange(for: largeTarget))
        XCTAssertNil(start.selection(for: largeRange))
        XCTAssertNotNil(start.visibleSelection(for: largeRange))
        XCTAssertEqual(start.offset, 0)
        XCTAssertNil(try preview.verifiedSection(for: .init(
            file: "verified.md", utf8Offset: target.utf8Offset, utf8Length: target.utf8Length)))
        XCTAssertNil(try preview.verifiedSection(for: .init(
            file: expected.path, utf8Offset: bytes.upperBound - 1, utf8Length: 1)))
        // Gleiche Länge genügt weder bei ausgetauschtem Inode noch geänderten Bytes.
        try Data((prefix + sentence + "!").utf8).write(to: file, options: .atomic)
        XCTAssertThrowsError(try preview.verifiedSection(for: target))
        XCTAssertThrowsError(try preview.find(sentence, from: 0, backwards: false))
        XCTAssertEqual(try MarkdownPreview.read(file, expected: expected).matchesExpectedOutput, false)
    }
}
