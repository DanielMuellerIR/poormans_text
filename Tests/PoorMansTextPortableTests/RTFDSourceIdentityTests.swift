import Foundation
import XCTest
@testable import PoorMansTextCore

final class RTFDSourceIdentityTests: XCTestCase {
    private let original = Data(#"{\rtf1\ansi ORIGINALTEXT \u945? AFTERTEXT}"#.utf8)
    private let expectedHash = "55af1a36037904fd5c1c7d49aa17b7b0ed7f150e5bfe94888b73f33ba48aeb3a"

    #if os(macOS) || os(Windows)
    func testAttachmentFilenameRemainsLiteralInImageLabel() throws {
        try withPackage { root, package, text in
            let name = "A&B.png"
            let png = try XCTUnwrap(Data(base64Encoded:
                "iVBORw0KGgoAAAANSUhEUgAAABAAAAAMCAIAAADkharWAAAAGElEQVR4nGP8z0AaYCJRPcOoBmLAcAglAGavARduQJjLAAAAAElFTkSuQmCC"))
            let image = package.appendingPathComponent(name)
            try png.write(to: image, options: .withoutOverwriting)
            let rtf = Data(#"{\rtf1\ansi BEFORE {\NeXTGraphic \#(name) \width16 \height12} AFTER}"#.utf8)
            try rtf.write(to: text)
            let result = try DocumentConverter().convert(.init(inputURL: package,
                destination: .directory(root.appendingPathComponent("result"))))
            let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)
            XCTAssertEqual(markdown.trimmingCharacters(in: .whitespacesAndNewlines),
                "BEFORE ![A&B.png](images/image01.png) AFTER")
            XCTAssertEqual(try result.assets.map { try Data(contentsOf: $0) }, [png])
            XCTAssertEqual(try Data(contentsOf: image), png)
            XCTAssertEqual(try Data(contentsOf: text), rtf)
        }
    }
    #endif

    func testAttachmentLabelEscapesMarkupAndLiteralEntities() {
        XCTAssertEqual(HTMLImageSourceResolver.escaped(#"A&amp;B "x" <tag>.png"#),
            "A&amp;amp;B &quot;x&quot; &lt;tag&gt;.png")
    }

    func testConversionReportsOriginalTextBeforeRichTextRewriting() throws {
        try withPackage { root, package, text in
            let result = try DocumentConverter().convert(.init(inputURL: package,
                destination: .directory(root.appendingPathComponent("result")),
                options: .init(conversionReport: true)))
            let identity = try XCTUnwrap(result.sourceIdentity)
            XCTAssertEqual(identity.memberPath, "TXT.rtf")
            XCTAssertEqual(identity.sha256, expectedHash)
            XCTAssertEqual(identity.byteCount, original.count)
            XCTAssertNil(identity.unavailableReason)
            XCTAssertTrue(try identity.matchesFile(at: package))
            XCTAssertEqual(try Data(contentsOf: text), original)
            let markdown = try String(contentsOf: result.markdownFile, encoding: .utf8)
            XCTAssertTrue(markdown.contains("ORIGINALTEXT"))
            XCTAssertTrue(markdown.contains("α"))
            XCTAssertTrue(markdown.contains("AFTERTEXT"))
            let report = try JSONDecoder().decode(ConversionReport.self,
                from: Data(contentsOf: XCTUnwrap(result.reportFile)))
            XCTAssertEqual(report.source, identity)
            try Data("changed original text".utf8).write(to: text)
            XCTAssertFalse(try identity.matchesFile(at: package))
        }
    }

    func testMemberHashDoesNotClaimToBindPackageAttachments() throws {
        try withPackage { _, package, _ in
            let identity = try decodedIdentity(member: "TXT.rtf")
            let attachment = package.appendingPathComponent("unreferenced.txt")
            try Data("first attachment".utf8).write(to: attachment)
            XCTAssertTrue(try identity.matchesFile(at: package))
            try Data("changed attachment".utf8).write(to: attachment)
            XCTAssertTrue(try identity.matchesFile(at: package))
        }
    }

    func testLinkAndUnknownMemberCannotEscapeThePackage() throws {
        try withPackage { root, package, text in
            let identity = try decodedIdentity(member: "TXT.rtf")
            let outside = root.appendingPathComponent("outside.rtf")
            try original.write(to: outside)
            try FileManager.default.removeItem(at: text)
            #if os(Windows)
            // Ein normales Windows-Konto darf ohne Entwicklermodus keine
            // Dateisymlinks erstellen. Auch eine Junction mit dem Namen
            // TXT.rtf darf nicht als reguläres Paketmitglied gelten.
            let command = Process()
            let system = try XCTUnwrap(ProcessInfo.processInfo.environment.first {
                $0.key.caseInsensitiveCompare("SystemRoot") == .orderedSame
            }?.value)
            command.executableURL = URL(fileURLWithPath: system).appendingPathComponent("System32/cmd.exe")
            command.currentDirectoryURL = root
            try FileManager.default.createDirectory(at: root.appendingPathComponent("other"), withIntermediateDirectories: false)
            command.arguments = ["/d", "/c", "mklink", "/J", "Original.rtfd\\TXT.rtf", "other"]
            try command.run()
            command.waitUntilExit()
            XCTAssertEqual(command.terminationStatus, 0)
            defer { try? FileManager.default.removeItem(at: text) }
            #else
            try FileManager.default.createSymbolicLink(at: text, withDestinationURL: outside)
            #endif
            XCTAssertThrowsError(try identity.matchesFile(at: package))
            XCTAssertFalse(try decodedIdentity(member: "../outside.rtf").matchesFile(at: package))
        }
    }

    private func decodedIdentity(member: String) throws -> ConversionSourceIdentity {
        let data = try JSONSerialization.data(withJSONObject: ["name": "Original.rtfd",
            "memberPath": member, "sha256": expectedHash, "byteCount": original.count])
        return try JSONDecoder().decode(ConversionSourceIdentity.self, from: data)
    }

    private func withPackage(_ body: (URL, URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PMT-RTFD-Identity-\(UUID())")
        let package = root.appendingPathComponent("Original.rtfd")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = package.appendingPathComponent("TXT.rtf")
        try original.write(to: text)
        try body(root, package, text)
    }
}
