import Foundation

struct ReceiptCSV {
    private static let maximumBytes = 64 * 1024 * 1024
    private(set) var data: Data

    init(mask: ReceiptMask) {
        data = Self.row(
            [
                "source", "partner", "documentType", "needsReview", "net", "tax", "gross", "totalsStatus",
                "position", "description", "quantity", "unitPrice", "amount",
            ] + mask.fields.map { "field:" + $0.name })
    }

    mutating func append(_ result: ReceiptResult, source: URL) throws {
        let start = data.count
        let prefix: [String] = [
            source.path, result.partner, result.documentType, String(result.needsReview),
            result.totals?.net?.text ?? "", result.totals?.tax?.text ?? "", result.totals?.gross?.text ?? "",
            result.totals?.status.rawValue ?? "",
        ]
        let suffix = result.fields.map { $0.value ?? "" }
        do {
            if result.lineItems.isEmpty {
                try append(prefix + Array(repeating: "", count: 5) + suffix)
            } else {
                for item in result.lineItems {
                    try ReceiptBatch.checkCancellation()
                    try append(
                        prefix + [
                            item.position ?? "", item.description, item.quantity ?? "",
                            item.unitPrice ?? "", item.amount,
                        ] + suffix)
                }
            }
        } catch {
            data.removeSubrange(start..<data.count)
            throw error
        }
    }

    private mutating func append(_ fields: [String]) throws {
        let row = Self.row(fields)
        guard row.count <= Self.maximumBytes - data.count else {
            throw ReceiptError.invalidDocument("The combined receipt CSV exceeds 64 MiB.")
        }
        data.append(row)
    }

    private static func row(_ fields: [String]) -> Data {
        Data((fields.map(cell).joined(separator: ",") + "\r\n").utf8)
    }

    private static func cell(_ text: String) -> String {
        let first = text.unicodeScalars.first {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
        }
        let trigger: Bool
        switch first {
        case "=", "@":
            trigger = true
        case "+", "-":
            // Eindeutige vorzeichenbehaftete Beträge bleiben numerisch importierbar.
            trigger = text.range(of: #"^[+-][0-9]+(?:[.,][0-9]+)?$"#, options: .regularExpression) == nil
        default:
            trigger = false
        }
        let leadingControl = text.unicodeScalars.first.map(CharacterSet.controlCharacters.contains) ?? false
        let prefix = trigger || leadingControl ? "'" : ""
        return "\"" + prefix + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
