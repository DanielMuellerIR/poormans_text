#if os(Windows)
import Foundation
import XCTest
@testable import PoorMansTextCore

final class WindowsEncodingRegressionTests: XCTestCase {
    func testMIMECharsetsDecodeSubjectsAndBodies() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("message.eml")
        let fixtures = [
            (charsets: ["ISO-2022-JP", "csISO2022JP", "cp50221"],
                subject: "日本語", body: "こんにちは",
                subjectBytes: "GyRCRnxLXDhsGyhC", bodyBytes: "GyRCJDMkcyRLJEEkTxsoQg=="),
            (charsets: ["UTF-32LE"], subject: "Betreff 🌍", body: "Größe 🐱",
                subjectBytes: "QgAAAGUAAAB0AAAAcgAAAGUAAABmAAAAZgAAACAAAAAN8wEA",
                bodyBytes: "RwAAAHIAAAD2AAAA3wAAAGUAAAAgAAAAMfQBAA=="),
            (charsets: ["UTF-32BE"], subject: "Betreff 🌍", body: "Größe 🐱",
                subjectBytes: "AAAAQgAAAGUAAAB0AAAAcgAAAGUAAABmAAAAZgAAACAAAfMN",
                bodyBytes: "AAAARwAAAHIAAAD2AAAA3wAAAGUAAAAgAAH0MQ=="),
        ]
        XCTAssertEqual(String.Encoding(codepage: 50221), .iso2022JP)
        for fixture in fixtures {
            for charset in fixture.charsets {
                let message = [
                    "Subject: =?\(charset)?B?\(fixture.subjectBytes)?=",
                    "Content-Type: text/plain; charset=\(charset)",
                    "Content-Transfer-Encoding: base64", "", fixture.bodyBytes,
                ].joined(separator: "\r\n")
                try Data(message.utf8).write(to: source)
                let mail = try MIMEMessage.read(Data(contentsOf: source))
                let subject = try XCTUnwrap(mail.header("subject"))
                XCTAssertEqual(try MIMEMessage.decodedHeader(subject), fixture.subject, charset)
                XCTAssertEqual(try mail.text(), fixture.body, charset)
            }
        }
    }

    func testLongXMLDeclarationsPreserveTextAndRejectInternalSubsets() throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("content.xml")
        let padding = String(repeating: " ", count: 5_000)
        let internalSubset = "<!DOCTYPE root [<!ENTITY text 'EXPANDED'>]><root>&text;</root>"
        let cp1252Declaration = Data("<?xml version='1.0'\(padding)encoding='WINDOWS-1252'?>".utf8)
        let cp1252Body = Data("<root>Gr".utf8) + Data([0xF6, 0xDF, 0x65, 0x20, 0x80]) + Data("</root>".utf8)
        let utf32Declaration = "<?xml version='1.0' encoding='UTF-32BE'\(padding)?>"
        let utf32Document = try XCTUnwrap((utf32Declaration + "<root>Größe 🐱</root>").data(using: .utf32BigEndian))
        let utf32WithSubset = try XCTUnwrap((utf32Declaration + internalSubset).data(using: .utf32BigEndian))
        let bigEndianBOM = Data([0, 0, 0xFE, 0xFF])
        let fixtures = [
            (valid: cp1252Declaration + cp1252Body, invalid: cp1252Declaration + Data(internalSubset.utf8), text: "Größe €"),
            (valid: utf32Document, invalid: utf32WithSubset, text: "Größe 🐱"),
            (valid: bigEndianBOM + utf32Document, invalid: bigEndianBOM + utf32WithSubset, text: "Größe 🐱"),
        ]

        for fixture in fixtures {
            try fixture.valid.write(to: source)
            XCTAssertEqual(try ImportXML.parse(Data(contentsOf: source)).text, fixture.text)
            try fixture.invalid.write(to: source)
            XCTAssertThrowsError(try ImportXML.parse(Data(contentsOf: source))) { error in
                XCTAssertEqual(error.localizedDescription, "XML internal subsets are not supported")
            }
        }
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("PMTEncodings-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }
}
#endif
