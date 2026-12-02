import AppKit
import Foundation
import XCTest
@testable import PoorMansTextCore

final class RichTextConverterTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "PoorMansTextTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: temporaryDirectory,
            withIntermediateDirectories: false
        )
    }

    override func tearDownWithError() throws {
        if let temporaryDirectory {
            try? FileManager.default.removeItem(at: temporaryDirectory)
        }
    }

    func testConvertsRealRTFDWithFormattingLinksListsAndImages() throws {
        try requirePandoc()
        let fixture = try FixtureFactory.createRichRTFD(in: temporaryDirectory)

        let result = try RTFDConverter().convert(inputURL: fixture.packageURL)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)

        XCTAssertEqual(result.outputDirectory.lastPathComponent, "Example ä-markdown")
        XCTAssertEqual(result.markdownFile.lastPathComponent, "Example ä.md")
        XCTAssertEqual(result.assets.count, 2)
        XCTAssertEqual(result.assets.map(\.lastPathComponent), ["image01.png", "image02.png"])
        XCTAssertTrue(result.warnings.isEmpty)
        XCTAssertTrue(markdown.contains("**bold**"))
        XCTAssertTrue(markdown.contains("*italic*"))
        XCTAssertTrue(markdown.contains("[example](https://example.com/path)"))
        XCTAssertTrue(markdown.contains("-   First item") || markdown.contains("- First item"))
        XCTAssertTrue(markdown.contains("-   Second item") || markdown.contains("- Second item"))
        XCTAssertEqual(markdown.components(separatedBy: "![").count - 1, 2)
        XCTAssertTrue(markdown.contains("images/"))
        XCTAssertFalse(markdown.contains("file:///"))

        let boldRange = try XCTUnwrap(markdown.range(of: "**bold**"))
        let firstImageRange = try XCTUnwrap(markdown.range(of: "![", range: boldRange.upperBound..<markdown.endIndex))
        let italicRange = try XCTUnwrap(markdown.range(of: "*italic*"))
        XCTAssertLessThan(firstImageRange.lowerBound, italicRange.lowerBound)

        let outputEntries = try FileManager.default.contentsOfDirectory(
            at: result.outputDirectory,
            includingPropertiesForKeys: nil
        ).map(\.lastPathComponent).sorted()
        XCTAssertEqual(outputEntries, ["Example ä.md", "images"])

        let convertedImageData = try result.assets.map { try Data(contentsOf: $0) }
        XCTAssertEqual(Set(convertedImageData), Set(fixture.imageData))
    }

    func testBareRTFDAttachmentPreservesFollowingTextAndImage() throws {
        try requirePandoc()
        let fixture = try FixtureFactory.createRichRTFD(in: temporaryDirectory)
        let image = try XCTUnwrap(fixture.imageData.first)
        let package = temporaryDirectory.appendingPathComponent("Bare.rtfd", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        let source = package.appendingPathComponent("TXT.rtf")
        let imageURL = package.appendingPathComponent("image.png")
        let rtf = Data(#"{\rtf1\ansi\ansicpg1252\deff0{\fonttbl{\f0 Arial;}}\f0\fs24 Before {\NeXTGraphic image.png \width16 \height12} After\par}"#.utf8)
        try rtf.write(to: source)
        try image.write(to: imageURL)

        let result = try RTFDConverter().convert(inputURL: package)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)
        let before = try XCTUnwrap(markdown.range(of: "Before"))
        let link = try XCTUnwrap(markdown.range(of: "](images/image01.png)"))
        let after = try XCTUnwrap(markdown.range(of: "After"))
        XCTAssertLessThan(before.upperBound, link.lowerBound)
        XCTAssertLessThan(link.upperBound, after.lowerBound)
        XCTAssertEqual(try result.assets.map { try Data(contentsOf: $0) }, [image])
        XCTAssertEqual(try Data(contentsOf: source), rtf)
        XCTAssertEqual(try Data(contentsOf: imageURL), image)
    }

    func testRTFDRejectsInvalidAttachmentsBeforePublishing() throws {
        try requirePandoc()
        let fileManager = FileManager.default
        for (reference, controls, reason) in [
            ("https://example.invalid/image.png", #"\width16 \height12"#, "local package file"),
            ("missing.png", #"\appleextra1 \width16 \height12"#, "attachment is missing"),
            (#"image\'QZ.png"#, "", "invalid byte escape"),
            (String(repeating: "x", count: 4097) + ".png", "", "name exceeds its limit"),
            (#"image\u233?.png"#, "", "unsupported RTFD attachment-name control"),
            ("{nested.png}", "", "nested RTFD attachment names are unsupported"),
        ] {
            let package = temporaryDirectory.appendingPathComponent("Attachment.rtfd", isDirectory: true)
            try fileManager.createDirectory(at: package, withIntermediateDirectories: false)
            defer { try? fileManager.removeItem(at: package) }
            let text = package.appendingPathComponent("TXT.rtf")
            let source = Data(#"{\rtf1\ansi Before {\NeXTGraphic \#(reference) \#(controls)} After}"#.utf8)
            try source.write(to: text)
            let output = temporaryDirectory.appendingPathComponent("result")

            XCTAssertThrowsError(try RichTextConverter().convert(inputURL: package, outputDirectory: output)) {
                guard case ConversionError.invalidRichText(let original, let message) = $0 else {
                    return XCTFail("Unexpected error: \($0)")
                }
                XCTAssertEqual(original, package)
                XCTAssertTrue(message.contains(reason), message)
            }
            XCTAssertEqual(try Data(contentsOf: text), source)
            XCTAssertEqual(try fileManager.contentsOfDirectory(atPath: temporaryDirectory.path), ["Attachment.rtfd"])
        }
    }

    func testCocoaRTFDResolvesAnAccentedAttachmentDespiteTheDeclaredCodePage() throws {
        try requirePandoc()
        let fixture = try FixtureFactory.createRichRTFD(in: temporaryDirectory)
        let image = try XCTUnwrap(fixture.imageData.first)
        let attachment = FileWrapper(regularFileWithContents: image)
        attachment.preferredFilename = "í.png"
        let document = NSMutableAttributedString(string: "Before ")
        document.append(NSAttributedString(attachment: NSTextAttachment(fileWrapper: attachment)))
        document.append(NSAttributedString(string: " After"))
        let wrapper = try document.fileWrapper(
            from: NSRange(location: 0, length: document.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]
        )
        let package = temporaryDirectory.appendingPathComponent("Accented.rtfd", isDirectory: true)
        try wrapper.write(to: package, options: .atomic, originalContentsURL: nil)
        let rtf = package.appendingPathComponent("TXT.rtf")
        let original = try Data(contentsOf: rtf)
        XCTAssertNotNil(original.range(of: Data("í.png".utf8)))

        let result = try RichTextConverter().convert(inputURL: package)

        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)
        XCTAssertEqual(markdown.components(separatedBy: "Before").count, 2)
        XCTAssertEqual(markdown.components(separatedBy: "After").count, 2)
        XCTAssertEqual(try result.assets.map { try Data(contentsOf: $0) }, [image])
        XCTAssertEqual(try Data(contentsOf: rtf), original)
    }

    func testConvertsRealRTFWithoutChangingTextOrEmbeddedImage() throws {
        try requirePandoc()
        let fixture = try FixtureFactory.createRichRTF(in: temporaryDirectory)
        let sourceBefore = try Data(contentsOf: fixture.fileURL)

        let result = try RichTextConverter().convert(inputURL: fixture.fileURL)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)

        XCTAssertEqual(try Data(contentsOf: fixture.fileURL), sourceBefore)
        XCTAssertEqual(result.outputDirectory.lastPathComponent, "Example ä-markdown")
        XCTAssertEqual(result.markdownFile.lastPathComponent, "Example ä.md")
        XCTAssertEqual(result.assets.count, 1)
        XCTAssertEqual(result.assets.first?.lastPathComponent, "image01.png")
        XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(result.assets.first)), fixture.imageData)
        XCTAssertEqual(
            result.warnings,
            ["Chromatic text colors in RTF cannot be represented and were not preserved."]
        )
        XCTAssertTrue(markdown.contains("**bold**"))
        XCTAssertTrue(markdown.contains("*italic*"))
        XCTAssertTrue(markdown.contains("[example](https://example.com/path)"))
        XCTAssertTrue(
            markdown.contains("Purple text remains readable.\n\nAfter the blank line."),
            markdown
        )
        XCTAssertFalse(markdown.contains("\n  \n"), markdown)
        XCTAssertTrue(markdown.contains("-   First item") || markdown.contains("- First item"))
        XCTAssertTrue(markdown.contains("-   Second item") || markdown.contains("- Second item"))
        XCTAssertEqual(markdown.components(separatedBy: "Purple text").count - 1, 1)
        XCTAssertEqual(markdown.components(separatedBy: "![").count - 1, 1)
        XCTAssertTrue(markdown.contains("images/"))
        XCTAssertFalse(markdown.contains("file:///"))

        let boldRange = try XCTUnwrap(markdown.range(of: "**bold**"))
        let imageRange = try XCTUnwrap(markdown.range(of: "![", range: boldRange.upperBound..<markdown.endIndex))
        let italicRange = try XCTUnwrap(markdown.range(of: "*italic*"))
        XCTAssertLessThan(imageRange.lowerBound, italicRange.lowerBound)
    }

    func testRefusesExistingOutputWithoutChangingIt() throws {
        let inputURL = try FixtureFactory.createMinimalRTFD(in: temporaryDirectory)
        let outputURL = temporaryDirectory.appendingPathComponent("Existing", isDirectory: true)
        try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: false)
        let markerURL = outputURL.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: markerURL)

        XCTAssertThrowsError(
            try RTFDConverter().convert(inputURL: inputURL, outputDirectory: outputURL)
        ) { error in
            guard case ConversionError.outputAlreadyExists = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try String(contentsOf: markerURL, encoding: .utf8), "keep")
    }

    func testKeepsImagesThatRequestedTheSameAttachmentName() throws {
        try requirePandoc()
        let fixture = try FixtureFactory.createDuplicateImageNameRTFD(in: temporaryDirectory)

        let result = try RTFDConverter().convert(inputURL: fixture.packageURL)

        XCTAssertEqual(result.assets.count, 2)
        XCTAssertEqual(result.assets.map(\.lastPathComponent), ["image01.png", "image02.png"])
        let convertedImageData = try result.assets.map { try Data(contentsOf: $0) }
        XCTAssertEqual(Set(convertedImageData), Set(fixture.imageData))
    }

    func testWarnsAboutEveryAttachmentMissingFromGeneratedHTML() throws {
        try requirePandoc()
        let inputURL = try FixtureFactory.createMinimalRTFD(in: temporaryDirectory)
        try Data("first".utf8).write(to: inputURL.appendingPathComponent("first.bin"))
        try Data("second".utf8).write(to: inputURL.appendingPathComponent("second.dat"))

        let result = try RTFDConverter().convert(inputURL: inputURL)

        XCTAssertEqual(
            result.warnings,
            [
                "Attachment was not represented in the generated Markdown: first.bin",
                "Attachment was not represented in the generated Markdown: second.dat",
            ]
        )
    }

    func testMarksChromaticTextAndUsesWhitespaceHardBreaks() throws {
        try requirePandoc()
        let inputURL = try FixtureFactory.createColoredRTFD(in: temporaryDirectory)

        let result = try RTFDConverter().convert(inputURL: inputURL)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)

        XCTAssertTrue(markdown.contains("**Plain** ==**Purple one**=="))
        XCTAssertTrue(markdown.contains("==**Purple two**=="))
        XCTAssertTrue(markdown.contains("**Gray**"))
        XCTAssertFalse(markdown.contains("==**Gray**=="))
        XCTAssertTrue(markdown.components(separatedBy: "\n").contains("  "))
    }

    /// Review-Fund 2026-08-19: Der RTFD-Weg löste den Eingabe-Symlink zweimal
    /// auf — einmal implizit beim Lesen für die Farbmarker, einmal ausdrücklich
    /// für `textutil` —, und die Anhangswarnung las noch ein drittes Mal über den
    /// Verweis. Jetzt erfasst `convert` den echten Pfad genau einmal. Der Test
    /// belegt, dass alle drei Stufen dabei dasselbe Paket sehen: Farbmarker im
    /// Text, Anhangswarnung aus demselben Ordner.
    func testMarksColorsAndReportsAttachmentsForAnRTFDBehindASymbolicLink() throws {
        try requirePandoc()
        let original = try FixtureFactory.createColoredRTFD(in: temporaryDirectory)
        try Data("beilage".utf8).write(to: original.appendingPathComponent("extra.bin"))
        let linkURL = temporaryDirectory.appendingPathComponent("Verweis.rtfd")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: original)

        let result = try RTFDConverter().convert(inputURL: linkURL)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)

        XCTAssertTrue(markdown.contains("==**Purple one**=="), markdown)
        XCTAssertEqual(
            result.warnings,
            ["Attachment was not represented in the generated Markdown: extra.bin"]
        )
        // Der Nutzer hat den Verweis ausgewählt: Die Ausgabe trägt dessen Namen.
        XCTAssertEqual(result.markdownFile.lastPathComponent, "Verweis.md")
    }

    func testRejectsOutputInsideInputPackage() throws {
        let inputURL = try FixtureFactory.createMinimalRTFD(in: temporaryDirectory)
        let outputURL = inputURL.appendingPathComponent("Converted", isDirectory: true)

        XCTAssertThrowsError(
            try RTFDConverter().convert(inputURL: inputURL, outputDirectory: outputURL)
        ) { error in
            guard case ConversionError.outputInsideInput = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputURL.path))
    }

    func testRejectsPackageWithoutTXTRTF() throws {
        let inputURL = temporaryDirectory.appendingPathComponent("Broken.rtfd", isDirectory: true)
        try FileManager.default.createDirectory(at: inputURL, withIntermediateDirectories: false)

        XCTAssertThrowsError(try RTFDConverter().convert(inputURL: inputURL)) { error in
            guard case ConversionError.invalidInput = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    /// Die Größengrenze aus dem Fund vom 2026-08-20 galt nur für die einzelne
    /// RTF-Datei. Über ein RTFD-Paket war derselbe Weg offen: Eine beliebig
    /// große `TXT.rtf` wird von `NSAttributedString` und `textutil` vollständig
    /// geladen.
    func testRejectsAnRTFDWhoseTXTRTFExceedsTheSizeLimit() throws {
        let packageURL = temporaryDirectory.appendingPathComponent("Riesig.rtfd", isDirectory: true)
        try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: false)
        let textURL = packageURL.appendingPathComponent("TXT.rtf")
        try Data(#"{\rtf1\ansi Hallo}"#.utf8).write(to: textURL)
        let handle = try FileHandle(forWritingTo: textURL)
        try handle.truncate(atOffset: UInt64(RichTextLimits.maximumSourceSize) + 1)
        try handle.close()

        XCTAssertThrowsError(try DocumentConverter().detectFormat(at: packageURL)) { error in
            guard case ConversionError.invalidInput(_, let format, let reason) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(format, .rtfd)
            XCTAssertTrue(reason.contains("size limit"), reason)
        }
    }

    func testRejectsRTFWithoutRTFHeader() throws {
        let inputURL = temporaryDirectory.appendingPathComponent("Broken.rtf")
        try Data("plain text".utf8).write(to: inputURL)

        XCTAssertThrowsError(try RichTextConverter().convert(inputURL: inputURL)) { error in
            guard case ConversionError.invalidInput = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testKeepsRTFParagraphsSeparate() throws {
        try requirePandoc()
        let inputURL = temporaryDirectory.appendingPathComponent("Paragraphs.rtf")
        try Data(#"{\rtf1\ansi First paragraph\par Second paragraph\par}"#.utf8)
            .write(to: inputURL)

        let result = try RichTextConverter().convert(inputURL: inputURL)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)

        XCTAssertTrue(markdown.contains("First paragraph\n\nSecond paragraph"))
        XCTAssertFalse(markdown.contains("First paragraph  \nSecond paragraph"))
    }

    func testRepairsEscapedNewlineParagraphsAndKeepsRTFListsTight() throws {
        try requirePandoc()
        let inputURL = temporaryDirectory.appendingPathComponent("Escaped newlines.rtf")
        let rtf = #"""
        {\rtf1\ansi
        First paragraph\
        Second paragraph\
        \pard\tx220\tx720\li720\fi-720
        \ls1\ilvl0{\listtext\u8226  }First item\
        \ls1\ilvl0{\listtext\u8226  }Second item\
        }
        """#
        try Data(rtf.utf8).write(to: inputURL)

        let result = try RichTextConverter().convert(inputURL: inputURL)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)

        XCTAssertTrue(
            markdown.contains("First paragraph\n\nSecond paragraph"),
            "Escaped RTF paragraph boundaries were lost:\n\(markdown)"
        )
        XCTAssertFalse(
            markdown.contains("First item\n\n") || markdown.contains("First item\n  \n"),
            "Pandoc produced a loose list:\n\(markdown)"
        )
        XCTAssertTrue(markdown.contains("First item"))
        XCTAssertTrue(markdown.contains("Second item"))
    }

    func testRTFPreparationDoesNotTreatEscapedBackslashAsParagraphControl() {
        let source = Data(#"{\rtf1 literal \\par trailing \par}"#.utf8)

        let prepared = RichTextAdapter().preservingEmptyRTFParagraphs(
            in: source,
            marker: "EMPTY"
        )

        XCTAssertEqual(prepared, source)
    }

    func testRTFPreparationSkipsBinaryPayloadContainingParagraphBytes() {
        let prefix = Data(#"{\rtf1\bin8 "#.utf8)
        let binaryPayload = Data(#"\par\par"#.utf8)
        let suffix = Data(#"\par\par}"#.utf8)
        var source = prefix
        source.append(binaryPayload)
        source.append(suffix)

        let prepared = RichTextAdapter().preservingEmptyRTFParagraphs(
            in: source,
            marker: "EMPTY"
        )
        let text = String(decoding: prepared, as: UTF8.self)

        XCTAssertTrue(prepared.starts(with: prefix + binaryPayload))
        XCTAssertEqual(text.components(separatedBy: "EMPTY").count - 1, 1)
    }

    func testRTFPreparationHandlesControlsAtDataBoundaries() {
        let adapter = RichTextAdapter()
        let trailingBackslash = Data([0x7B, 0x5C])
        let trailingControl = Data(#"{\rtf1\par"#.utf8)

        XCTAssertEqual(
            adapter.preservingEmptyRTFParagraphs(in: trailingBackslash, marker: "EMPTY"),
            trailingBackslash
        )
        XCTAssertEqual(
            adapter.preservingEmptyRTFParagraphs(in: trailingControl, marker: "EMPTY"),
            trailingControl
        )
    }

    func testListParagraphUnwrapIsLimitedToSinglePlainParagraph() {
        let adapter = RichTextAdapter()

        XCTAssertEqual(
            adapter.unwrappingListParagraphs(in: "<ul><li class=\"x\"><p>Item</p></li></ul>"),
            "<ul><li class=\"x\">Item</li></ul>"
        )
        XCTAssertEqual(
            adapter.unwrappingListParagraphs(in: "<li><p>First</p><p>Second</p></li>"),
            "<li><p>First</p><p>Second</p></li>"
        )
        // Ein formatierter Eintrag ist der Normalfall echter RTF-Listen und
        // muss genauso ausgepackt werden wie reiner Text.
        XCTAssertEqual(
            adapter.unwrappingListParagraphs(
                in: "<li><p>First <strong>bold</strong> and <em>italic</em></p></li>"
            ),
            "<li>First <strong>bold</strong> and <em>italic</em></li>"
        )
        // Eine verschachtelte Liste ist kein einfacher Eintrag und bleibt.
        XCTAssertEqual(
            adapter.unwrappingListParagraphs(in: "<li><p>Item</p><ul><li>Sub</li></ul></li>"),
            "<li><p>Item</p><ul><li>Sub</li></ul></li>"
        )
    }

    func testKeepsRealRTFDParagraphsSeparate() throws {
        try requirePandoc()
        let inputURL = try FixtureFactory.createTwoParagraphRTFD(in: temporaryDirectory)
        let sourceBefore = try Data(contentsOf: inputURL.appendingPathComponent("TXT.rtf"))

        let result = try RTFDConverter().convert(inputURL: inputURL)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)

        XCTAssertEqual(markdown, "First paragraph\n\nSecond paragraph\n")
        XCTAssertEqual(
            try Data(contentsOf: inputURL.appendingPathComponent("TXT.rtf")),
            sourceBefore
        )
    }

    func testKeepsRealRTFDManualLineBreakDistinctFromParagraph() throws {
        try requirePandoc()
        let inputURL = try FixtureFactory.createManualLineBreakRTFD(in: temporaryDirectory)
        let sourceBefore = try Data(contentsOf: inputURL.appendingPathComponent("TXT.rtf"))

        let result = try RTFDConverter().convert(inputURL: inputURL)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)

        XCTAssertEqual(markdown, "First line  \nSecond line\n\nThird paragraph\n")
        XCTAssertEqual(
            try Data(contentsOf: inputURL.appendingPathComponent("TXT.rtf")),
            sourceBefore
        )
    }

    func testPreservesEmptyRTFParagraph() throws {
        try requirePandoc()
        let inputURL = temporaryDirectory.appendingPathComponent("Empty paragraph.rtf")
        try Data(#"{\rtf1\ansi First\par\par Third\par}"#.utf8).write(to: inputURL)

        let result = try RichTextConverter().convert(inputURL: inputURL)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)

        XCTAssertEqual(markdown.components(separatedBy: "\n").filter { $0 == "  " }.count, 1)
        XCTAssertTrue(markdown.contains("First\n  \nThird"))
    }

    func testWarnsWhenRTFHighlightColorCannotBePreserved() throws {
        try requirePandoc()
        let inputURL = try FixtureFactory.createHighlightedRTF(in: temporaryDirectory)

        let result = try RichTextConverter().convert(inputURL: inputURL)
        let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)

        XCTAssertTrue(markdown.contains("==Highlighted=="))
        XCTAssertEqual(Set(result.diagnostics.map(\.code)), ["richText.colorNotPreserved", "richText.highlightColorApproximation"])
    }

    func testAchromaticRTFHighlightKeepsMarkerWithoutChromaticLossWarning() throws {
        try requirePandoc()
        let inputURL = temporaryDirectory.appendingPathComponent("Gray highlight.rtf")
        let rtf = #"{\rtf1\ansi{\colortbl;\red128\green128\blue128;}\highlight1 Gray\highlight0}"#
        try Data(rtf.utf8).write(to: inputURL)

        let result = try RichTextConverter().convert(inputURL: inputURL)

        XCTAssertEqual(try String(contentsOf: result.markdownFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), "==Gray==")
        XCTAssertEqual(result.diagnostics.map(\.code), ["richText.highlightColorApproximation"])
    }

    func testReportsUnreadableRTFAsFileSystemFailure() throws {
        let inputURL = try FixtureFactory.createMinimalRTF(in: temporaryDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: inputURL.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: inputURL.path)
        }

        XCTAssertThrowsError(try RichTextConverter().convert(inputURL: inputURL)) { error in
            guard case ConversionError.fileSystemFailure = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testCleansTemporaryOutputWhenPandocFails() throws {
        let inputURL = try FixtureFactory.createMinimalRTF(in: temporaryDirectory)
        let sourceBefore = try Data(contentsOf: inputURL)
        let outputURL = temporaryDirectory.appendingPathComponent("Failed output", isDirectory: true)
        let fakePandoc = temporaryDirectory.appendingPathComponent("fake-pandoc")
        try Data("#!/bin/sh\nexit 42\n".utf8).write(to: fakePandoc)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakePandoc.path)

        XCTAssertThrowsError(
            try RichTextConverter().convert(
                inputURL: inputURL,
                outputDirectory: outputURL,
                pandocExecutable: fakePandoc
            )
        ) { error in
            guard case ConversionError.pandocFailed(status: 42, message: _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        XCTAssertEqual(try Data(contentsOf: inputURL), sourceBefore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: outputURL.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: temporaryDirectory.path)
            .filter { $0.hasPrefix(".poormans-text-") }
        XCTAssertTrue(leftovers.isEmpty, "Temporary conversion directories remain: \(leftovers)")
    }

    func testRefusesExistingRTFOutputWithoutChangingSourceOrTarget() throws {
        let inputURL = try FixtureFactory.createMinimalRTF(in: temporaryDirectory)
        let sourceBefore = try Data(contentsOf: inputURL)
        let outputURL = temporaryDirectory.appendingPathComponent("Existing RTF", isDirectory: true)
        try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: false)
        let markerURL = outputURL.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: markerURL)

        XCTAssertThrowsError(
            try RichTextConverter().convert(inputURL: inputURL, outputDirectory: outputURL)
        ) { error in
            guard case ConversionError.outputAlreadyExists = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: inputURL), sourceBefore)
        XCTAssertEqual(try String(contentsOf: markerURL, encoding: .utf8), "keep")
    }

    func testRejectsMissingRequestedPandoc() throws {
        let inputURL = try FixtureFactory.createMinimalRTFD(in: temporaryDirectory)
        let missingPandoc = temporaryDirectory.appendingPathComponent("missing-pandoc")

        XCTAssertThrowsError(
            try RTFDConverter().convert(
                inputURL: inputURL,
                pandocExecutable: missingPandoc
            )
        ) { error in
            guard case ConversionError.pandocNotFound = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    private func requirePandoc() throws {
        let candidates = ["/opt/homebrew/bin/pandoc", "/usr/local/bin/pandoc"]
        try XCTSkipUnless(
            candidates.contains(where: FileManager.default.isExecutableFile),
            "Pandoc is required for the RTFD integration test."
        )
    }
}
