import Foundation
import PoorMansTextCore

/// Seiten werden erst beim Hinblättern gerastert. Die Rasterung verwendet
/// dieselben verifizierten Bytes wie die Auswahlübersicht, auch bei Dateiwechseln.
package actor ContentSelectionThumbnails {
    private let input: URL
    private let identity: ConversionSourceIdentity
    private let images = NSCache<NSNumber, NSData>()
    private var prepared: Task<ComparisonSourceRenderer?, Never>?
    private var stopped = false

    package init(input: URL, identity: ConversionSourceIdentity) {
        self.input = input
        self.identity = identity
        images.totalCostLimit = 12 * 1_048_576
        images.countLimit = PDFContentSummary.maximumSummaryPages
    }

    package func image(for page: Int) async -> Data? {
        guard !stopped, !Task.isCancelled else { return nil }
        if let cached = images.object(forKey: NSNumber(value: page)) { return cached as Data }
        if prepared == nil {
            let input = input, identity = identity
            prepared = Task.detached(priority: .utility) {
                guard let count = identity.byteCount, count <= ComparisonSourceSnapshot.maximumPreviewBytes,
                    let snapshot = try? ComparisonSourceSnapshot.read(
                        url: input.resolvingSymlinksInPath(), format: .pdf, expected: identity)
                else { return nil }
                let renderer = ComparisonSourceRenderer(snapshot)
                guard (try? await renderer.prepare()) != nil else { return nil }
                return renderer
            }
        }
        guard let renderer = await prepared?.value, !stopped, !Task.isCancelled else { return nil }
        if let cached = images.object(forKey: NSNumber(value: page)) { return cached as Data }
        guard let data = try? await renderer.render(page, maximumPixelSize: 256),
            !stopped, !Task.isCancelled
        else { return nil }
        images.setObject(data as NSData, forKey: NSNumber(value: page), cost: data.count)
        return data
    }

    package func stop() {
        stopped = true
        prepared?.cancel()
        prepared = nil
        images.removeAllObjects()
    }
}
