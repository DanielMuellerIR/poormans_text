import XCTest
@testable import PoorMansTextCore

final class WarningTextTests: XCTestCase {
    func testGermanDisplayPreservesWarningAndLocation() {
        let source = ConversionWarning.legacyWordPotentialLoss.at(ConversionLocation(page: 2))
        let shown = source.forDisplay(german: true)
        XCTAssertTrue(shown.message.contains("Beim DOC-Import"))
        XCTAssertEqual(source.forDisplay(german: false), source)
        XCTAssertEqual(shown.location, source.location)
        XCTAssertEqual(shown.kind, source.kind)
        XCTAssertEqual(shown.code, source.code)
        XCTAssertTrue(source.message.hasPrefix("Legacy DOC"))
        XCTAssertEqual(ConversionWarning.displayText("tool: 123", german: true), "tool: 123")
        XCTAssertTrue(ConversionWarning.remoteImagesKeptAsLinks(3).forDisplay(german: true).message.contains("3"))
    }
}
