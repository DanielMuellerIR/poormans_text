#if os(Windows)
import Foundation
import XCTest
@testable import PoorMansTextCore

final class WindowsLegacyWordAdapterTests: XCTestCase {
    func testRealOLEWordIsDetectedUnderAnotherExtension() throws {
        try withFixture(named: "legacy.bin") { source, _ in
            let adapter = WindowsLegacyWordAdapter()
            guard case .match(let inspection) = try adapter.inspectInput(at: source) else {
                return XCTFail("the WordDocument stream was not detected")
            }
            XCTAssertEqual(inspection.format, .doc)
        }
    }

    func testChangedSourceIsRejectedBeforeOpeningLibreOffice() throws {
        try withFixture(named: "legacy.doc") { source, root in
            let adapter = WindowsLegacyWordAdapter()
            guard case .match = try adapter.inspectInput(at: source) else {
                return XCTFail("the WordDocument stream was not detected")
            }
            let changed = Data("replaced source".utf8)
            try changed.write(to: source)
            let work = root.appendingPathComponent("work", isDirectory: true)
            let output = root.appendingPathComponent("output", isDirectory: true)
            for directory in [work, output] {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            let context = AdapterConversionContext(
                inputURL: source, format: .doc, workDirectory: work,
                stagedOutputDirectory: output, options: .init())
            XCTAssertThrowsError(try adapter.convert(context)) {
                guard case ConversionError.invalidInput(_, .doc, _) = $0 else { return XCTFail("\($0)") }
            }
            XCTAssertEqual(try Data(contentsOf: source), changed)
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: output.path).isEmpty)
        }
    }

    private func withFixture(named name: String, _ body: (URL, URL) throws -> Void) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("PMTWindowsDOC-\(UUID().uuidString)")
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("PoorMansTextCoreTests/Fixtures/WordProcessing/libreoffice.doc")
        let source = root.appendingPathComponent(name)
        try manager.copyItem(at: fixture, to: source)
        try body(source, root)
    }
}
#endif
