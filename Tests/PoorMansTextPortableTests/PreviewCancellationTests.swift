#if os(macOS) || os(Windows)
import Foundation
import XCTest
@testable import PoorMansTextCore

final class PreviewCancellationTests: XCTestCase {
    func testBoundCancellationReachesBothPreviewFileReaders() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("PMTPreview-\(UUID())", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: root) }
        let source = root.appendingPathComponent("source.md")
        let bytes = Data("# Local preview fixture\n".utf8)
        try bytes.write(to: source)
        let identity = ConversionSourceIdentity(
            name: source.lastPathComponent, sha256: ConversionFileFingerprint.digest(bytes),
            byteCount: bytes.count, unavailableReason: nil)
        let cancellation = ConversionCancellationToken()

        XCTAssertEqual(try PreviewSnapshot.read(source, limit: 1024, prefixLength: 1024).prefix, bytes)
        XCTAssertTrue(try identity.matchesFile(at: source))
        XCTAssertThrowsError(try cancellation.withCancellationChecks {
            // Der Abbruch erfolgt in der Bindung, damit die Leser selbst geprüft werden.
            cancellation.cancel()
            XCTAssertThrowsError(try PreviewSnapshot.read(source, limit: 1024, prefixLength: 1024)) {
                guard case ConversionError.cancelled = $0 else { return XCTFail("\($0)") }
            }
            XCTAssertThrowsError(try identity.matchesFile(at: source)) {
                guard case ConversionError.cancelled = $0 else { return XCTFail("\($0)") }
            }
        }) {
            guard case ConversionError.cancelled = $0 else { return XCTFail("\($0)") }
        }
    }
}
#endif
