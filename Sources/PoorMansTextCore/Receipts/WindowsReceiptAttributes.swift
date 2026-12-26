#if os(Windows)
import Foundation

/// PDFium liefert Geometrie in PDF-Benutzereinheiten. qpdf liest /UserUnit
/// und die geerbten Seitenattribute aus demselben privaten Snapshot.
struct WindowsReceiptAttributes {
    private struct Encryption: Decodable { let encrypted: Bool }
    private struct Page: Decodable { let object: String }
    private struct Payload: Decodable {
        let version: Int
        let encrypt: Encryption
        let pages: [Page]
        let qpdf: [[String: Value]]
    }

    private enum Value: Decodable {
        case number(Double)
        case string(String)
        case array([Value])
        case dictionary([String: Value])
        case null
        case other

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() {
                self = .null
            } else if let number = try? value.decode(Double.self) {
                self = .number(number)
            } else if let string = try? value.decode(String.self) {
                self = .string(string)
            } else if let array = try? value.decode([Value].self) {
                self = .array(array)
            } else if let dictionary = try? value.decode([String: Value].self) {
                self = .dictionary(dictionary)
            } else {
                self = .other
            }
        }
    }

    private let media: CGRect
    private let crop: CGRect
    let rotation: Int
    let pointsPerMillimeter: Double

    static func read(_ snapshot: URL, in directory: URL) throws -> [Self] {
        let output = try WindowsMediaBackend.run(
            "qpdf.exe",
            arguments: [
                "--json=2", "--json-key=pages", "--json-key=qpdf", "--json-key=encrypt",
                "--json-stream-data=none", WindowsMediaBackend.nativePath(snapshot),
            ], in: directory, inputs: [snapshot])
        guard output.status == 0, output.standardError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw ReceiptPDFError("The PDF page attributes are damaged, encrypted or unreadable.")
        }
        let bytes = Data(output.standardOutput.utf8)
        try JSONStructurePreflight.validate(
            bytes, limits: .init(depth: 128, nodes: 1_000_000, keyBytes: 16_384),
            documentName: "receipt PDF attributes")
        let payload = try JSONDecoder().decode(Payload.self, from: bytes)
        guard !payload.encrypt.encrypted else {
            throw ReceiptPDFError("Password-protected PDFs are unsupported.")
        }
        guard payload.version == 2, payload.qpdf.count == 2,
            (1...ReceiptPDF.maximumPages).contains(payload.pages.count)
        else {
            throw failure
        }
        let objects = payload.qpdf[1]
        return try payload.pages.map { page in
            try ConversionExecution.check()
            let leaf = try dictionary(resolve(.string(page.object), objects: objects))
            let unit = try number(resolve(leaf["/UserUnit"] ?? .number(1), objects: objects))
            let pointsPerMillimeter = 72 / (25.4 * unit)
            guard unit > 0, unit <= 75_000, pointsPerMillimeter.isFinite, pointsPerMillimeter > 0 else {
                throw failure
            }
            var inherited: [String: Value] = [:]
            var node = leaf
            var finished = false
            for _ in 0..<64 {
                for key in ["/MediaBox", "/CropBox", "/Rotate"] where inherited[key] == nil {
                    if let value = node[key] {
                        let value = try resolve(value, objects: objects)
                        if case .null = value { continue }
                        inherited[key] = value
                    }
                }
                guard let parent = node["/Parent"] else {
                    finished = true
                    break
                }
                node = try dictionary(resolve(parent, objects: objects))
            }
            guard finished, let mediaValue = inherited["/MediaBox"] else { throw failure }
            let media = try box(mediaValue, objects: objects)
            let crop =
                try inherited["/CropBox"].map { try box($0, objects: objects).intersection(media) } ?? media
            let angle = try number(inherited["/Rotate"] ?? .number(0))
            guard !crop.isNull, !crop.isEmpty, let rotation = Int(exactly: angle), rotation.isMultiple(of: 90)
            else { throw failure }
            return Self(
                media: media, crop: crop, rotation: ((rotation % 360) + 360) % 360,
                pointsPerMillimeter: pointsPerMillimeter)
        }
    }

    func geometry(
        matching geometry: ReceiptPDFPageGeometry, reportedPointsPerMillimeter: Double
    ) throws -> ReceiptPDFPageGeometry {
        let actual = geometry.bounds.cgRect
        guard geometry.rotation == rotation, reportedPointsPerMillimeter.isFinite,
            reportedPointsPerMillimeter > 0,
            [
                (actual.minX, crop.minX), (actual.minY, crop.minY),
                (actual.width, crop.width), (actual.height, crop.height),
            ].allSatisfy({
                abs($0.0 * reportedPointsPerMillimeter - $0.1) <= max(0.001, abs($0.1) * 0.000001)
            })
        else { throw Self.failure }
        return ReceiptPDFPageGeometry(
            bounds: ReceiptRectangle(
                x: crop.minX / pointsPerMillimeter, y: crop.minY / pointsPerMillimeter,
                width: crop.width / pointsPerMillimeter, height: crop.height / pointsPerMillimeter),
            rotation: rotation)
    }

    func scale(_ rect: ReceiptRectangle, reportedPointsPerMillimeter: Double) throws -> ReceiptRectangle {
        let raw = CGRect(
            x: rect.x * reportedPointsPerMillimeter, y: rect.y * reportedPointsPerMillimeter,
            width: rect.width * reportedPointsPerMillimeter, height: rect.height * reportedPointsPerMillimeter
        )
        let horizontalMargin = max(12, raw.height * 1.5)
        let verticalMargin = raw.height * 0.75
        guard raw.minX >= crop.minX - 0.001, raw.maxX <= crop.maxX + 0.001,
            raw.minY >= crop.minY - 0.001, raw.maxY <= crop.maxY + 0.001,
            !(crop.minX > media.minX && raw.minX - crop.minX < horizontalMargin),
            !(crop.maxX < media.maxX && crop.maxX - raw.maxX < horizontalMargin),
            !(crop.minY > media.minY && raw.minY - crop.minY < verticalMargin),
            !(crop.maxY < media.maxY && crop.maxY - raw.maxY < verticalMargin)
        else {
            throw ReceiptPDFError(
                "The PDF crop boundary is too close to embedded text for reliable extraction.")
        }
        let factor = reportedPointsPerMillimeter / pointsPerMillimeter
        let scaled = ReceiptRectangle(
            x: rect.x * factor, y: rect.y * factor,
            width: rect.width * factor, height: rect.height * factor)
        guard scaled.isValid else { throw Self.failure }
        return scaled
    }

    private static func resolve(_ value: Value, objects: [String: Value]) throws -> Value {
        var current = value
        for _ in 0..<64 {
            guard case .string(let reference) = current, reference.hasSuffix(" R") else { return current }
            let object = try dictionary(objects["obj:" + reference] ?? .other)
            guard let next = object["value"] else { throw failure }
            current = next
        }
        throw failure
    }

    private static func dictionary(_ value: Value) throws -> [String: Value] {
        guard case .dictionary(let result) = value else { throw failure }
        return result
    }

    private static func number(_ value: Value) throws -> Double {
        guard case .number(let result) = value, result.isFinite else { throw failure }
        return result
    }

    private static func box(_ value: Value, objects: [String: Value]) throws -> CGRect {
        guard case .array(let array) = value, array.count == 4 else { throw failure }
        let coordinates = try array.map { try number(resolve($0, objects: objects)) }
        let x = min(coordinates[0], coordinates[2])
        let y = min(coordinates[1], coordinates[3])
        let w = abs(coordinates[2] - coordinates[0])
        let h = abs(coordinates[3] - coordinates[1])
        guard w.isFinite, h.isFinite, w > 0, h > 0 else { throw failure }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private static var failure: ReceiptPDFError {
        ReceiptPDFError("The PDF tools returned inconsistent or unusable receipt page coordinates.")
    }
}
#endif
