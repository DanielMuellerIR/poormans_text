import Foundation

/// Die unabhängige Volltextspur bleibt maßgeblich. Eine unvollständige oder
/// unplausible Geometrie darf weder Text löschen noch OCR-Dubletten verdecken.
struct PDFiumTextGeometry: Decodable {
    struct Line: Decodable {
        let text: String
        let bounds: Rectangle
        var fontSize: Double?
        var isBold: Bool?
    }

    struct Rectangle: Decodable {
        let x, y, width, height: Double
        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    let width: Double
    let height: Double
    let lines: [Line]
    var ink: [Rectangle]?

    func grids(textHeight: CGFloat) -> [PDFTableGeometry.Grid] {
        guard let ink, ink.count <= 1_024,
            ink.allSatisfy({
                $0.width > 0 && $0.height > 0 && bounds.insetBy(dx: -10, dy: -10).contains($0.rect)
            })
        else { return [] }
        return PDFTableGeometry.grids(ink: ink.map(\.rect), textHeight: textHeight)
    }

    var bounds: CGRect { CGRect(x: 0, y: 0, width: width, height: height) }

    func verifiedLines(matching text: String) -> [PDFTextLine]? {
        guard width.isFinite, height.isFinite, width > 0, height > 0,
            width <= 1_000_000, height <= 1_000_000, lines.count <= 10_000
        else { return nil }
        // Auch wenn eine im Volltext verbundene Tabellenzeile in mehrere
        // Zellen fällt, müssen alle sichtbaren Zeichen in Reihenfolge vorliegen.
        let originals = text.unicodeScalars.lazy.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
        let actual = lines.lazy.flatMap { $0.text.unicodeScalars }.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0)
        }
        guard actual.elementsEqual(originals) else { return nil }
        var result: [PDFTextLine] = []
        let page = bounds.insetBy(dx: -0.02, dy: -0.02)
        for (index, line) in lines.enumerated() {
            let frame = line.bounds.rect
            guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                line.bounds.width > 0, line.bounds.height > 0, page.contains(frame)
            else { return nil }
            let size = line.fontSize.flatMap { $0.isFinite && $0 > 0 && $0 <= 1_000 ? CGFloat($0) : nil }
            result.append(
                PDFTextLine(
                    text: line.text, bounds: frame, fontSize: size,
                    isBold: line.isBold == true, sourceLine: index))
        }
        return result
    }
}
