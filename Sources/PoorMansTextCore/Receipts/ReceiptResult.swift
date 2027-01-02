import Foundation

public enum ReceiptOrigin: String, Codable, Sendable {
    case embeddedText, ocr
}

public struct ReceiptWord: Sendable {
    public let text: String
    public let rectangle: ReceiptRectangle
    public let line: Int
    public let origin: ReceiptOrigin

    let isUncertain: Bool
    let followsRotation: Bool

    public init(text: String, rectangle: ReceiptRectangle, line: Int, origin: ReceiptOrigin = .embeddedText) {
        self.init(text: text, rectangle: rectangle, line: line, origin: origin, isUncertain: false)
    }

    init(
        text: String, rectangle: ReceiptRectangle, line: Int, origin: ReceiptOrigin, isUncertain: Bool,
        followsRotation: Bool = false
    ) {
        self.text = text
        self.rectangle = rectangle
        self.line = line
        self.origin = origin
        self.isUncertain = isUncertain
        self.followsRotation = followsRotation
    }
}

public struct ReceiptPage: Sendable {
    public let pointsPerMillimeter: Double
    public let words: [ReceiptWord]
    let displayRotation: Int

    public init(pointsPerMillimeter: Double, words: [ReceiptWord]) {
        self.init(pointsPerMillimeter: pointsPerMillimeter, words: words, displayRotation: 0)
    }

    init(pointsPerMillimeter: Double, words: [ReceiptWord], displayRotation: Int) {
        self.pointsPerMillimeter = pointsPerMillimeter
        self.words = words
        self.displayRotation = displayRotation
    }

    /// Ein gemeinsamer Bezugsrahmen für die ganze Seite hält auch
    /// einstellige Werte ohne erkennbare Schreibrichtung in ihrer Zeile.
    /// Bei PDFs mit bloß gedrehter Anzeige bleibt die ursprüngliche
    /// Lesereihenfolge der eingebetteten Schrift maßgeblich.
    var pageFollowsRotation: Bool {
        let directional = words.filter { $0.text.count > 1 }
        let rotated = directional.filter(\.followsRotation).count
        return words.contains { $0.origin == .ocr }
            || (rotated > 0 && rotated * 2 > directional.count)
    }

    /// Erkennt gedrehte Seiten mit gemischter Textausrichtung (z. B. ein
    /// horizontales Hauptlayout mit senkrechtem Randwort).
    var hasMixedTextOrientation: Bool {
        guard displayRotation != 0, !words.contains(where: { $0.origin == .ocr }) else { return false }
        let directional = words.filter { $0.text.count > 1 }
        let rotated = directional.filter(\.followsRotation).count
        return rotated > 0 && rotated < directional.count
    }

    func positionedWords(followsRotation: Bool) -> [ReceiptPositionedWord] {
        let rotation = followsRotation ? displayRotation : 0
        return words.map { ReceiptPositionedWord($0, rotation: rotation) }
    }

    var readingOrderWords: [ReceiptPositionedWord] {
        positionedWords(followsRotation: pageFollowsRotation)
    }
}

struct ReceiptPositionedWord: Sendable {
    let source: ReceiptWord
    let bounds: CGRect

    init(_ word: ReceiptWord, rotation: Int) {
        source = word
        let box = word.rectangle.cgRect
        // Für Zeilen und Spalten genügt eine Drehung um den Ursprung. Fundstellen
        // und Masken behalten die ursprünglichen PDF-Koordinaten.
        switch rotation {
        case 90: bounds = CGRect(x: box.minY, y: -box.maxX, width: box.height, height: box.width)
        case 180: bounds = CGRect(x: -box.maxX, y: -box.maxY, width: box.width, height: box.height)
        case 270: bounds = CGRect(x: -box.maxY, y: box.minX, width: box.height, height: box.width)
        default: bounds = box
        }
    }

    var text: String { source.text }
}

public struct ReceiptDocument: Sendable {
    public let pages: [ReceiptPage]

    public init(pages: [ReceiptPage]) { self.pages = pages }
}

public struct ReceiptEvidence: Codable, Sendable {
    public let page: Int
    public let rectangle: ReceiptRectangle
    public let text: String
    public let origin: ReceiptOrigin
    let uncertain: Bool?

    init(
        page: Int, rectangle: ReceiptRectangle, text: String, origin: ReceiptOrigin, isUncertain: Bool = false
    ) {
        self.page = page
        self.rectangle = rectangle
        self.text = text
        self.origin = origin
        self.uncertain = isUncertain ? true : nil
    }
}

public enum ReceiptValueStatus: String, Codable, Sendable {
    case confirmed, corrected, missing, ambiguous

    public var needsReview: Bool { self == .missing || self == .ambiguous }
}

public struct ReceiptValue: Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public fileprivate(set) var value: String?
    public fileprivate(set) var status: ReceiptValueStatus
    public let sources: [ReceiptEvidence]
    public fileprivate(set) var selectedSource: Int?
    public fileprivate(set) var diagnostic: String?

    init(
        id: UUID, name: String, value: String?, status: ReceiptValueStatus,
        sources: [ReceiptEvidence], diagnostic: String?, selectedSource: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.value = value
        self.status = status
        self.sources = sources
        self.selectedSource = selectedSource
        self.diagnostic = diagnostic
    }
}

public struct ReceiptResult: Encodable, Sendable {
    public let partner: String
    public let documentType: String
    public private(set) var fields: [ReceiptValue]
    public let lineItems: [ReceiptLineItem]
    public let lineItemsMayBeIncomplete: Bool
    public let totals: ReceiptTotals?

    init(
        mask: ReceiptMask, fields: [ReceiptValue],
        lineItems: [ReceiptLineItem] = [], lineItemsMayBeIncomplete: Bool = false,
        totals: ReceiptTotals? = nil
    ) {
        self.partner = mask.partner
        self.documentType = mask.documentType
        self.fields = fields
        self.lineItems = lineItems
        self.lineItemsMayBeIncomplete = lineItemsMayBeIncomplete
        self.totals = totals
    }

    public var needsReview: Bool {
        fields.contains { $0.status.needsReview } || lineItemsMayBeIncomplete
            || totals?.status == .mismatch || totals?.status == .ambiguous
    }

    var reviewDiagnostic: String? {
        var reasons = fields.filter { $0.status.needsReview }.map(\.name)
        if totals?.status == .mismatch { reasons.append("Net plus tax differs from gross") }
        if totals?.status == .ambiguous { reasons.append("Printed invoice totals are ambiguous") }
        if lineItemsMayBeIncomplete { reasons.append("An invoice table may be incomplete") }
        return reasons.isEmpty ? nil : "Review required: " + reasons.joined(separator: ", ")
    }

    /// Aktualisiert die Beschriftungen eines bereits mit denselben Regeln ausgewerteten Entwurfs.
    public func withMetadata(from mask: ReceiptMask) -> Self {
        let names = Dictionary(mask.fields.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let renamed = fields.map { field in
            ReceiptValue(
                id: field.id, name: names[field.id] ?? field.name, value: field.value,
                status: field.status, sources: field.sources, diagnostic: field.diagnostic,
                selectedSource: field.selectedSource)
        }
        return Self(
            mask: mask, fields: renamed, lineItems: lineItems,
            lineItemsMayBeIncomplete: lineItemsMayBeIncomplete, totals: totals)
    }

    public mutating func correct(field: UUID, value: String) {
        guard let index = fields.firstIndex(where: { $0.id == field }) else { return }
        fields[index].value = value
        fields[index].status = .corrected
        fields[index].diagnostic = nil
        fields[index].selectedSource = nil
    }

    /// Die gewählte Fundstelle bleibt zusammen mit den anderen Vorschlägen nachvollziehbar.
    @discardableResult
    public mutating func selectCandidate(field: UUID, index: Int) -> Bool {
        guard let fieldIndex = fields.firstIndex(where: { $0.id == field }),
            fields[fieldIndex].status == .ambiguous, fields[fieldIndex].value == nil,
            fields[fieldIndex].sources.indices.contains(index)
        else { return false }
        let text = fields[fieldIndex].sources[index].text
        correct(field: field, value: text)
        fields[fieldIndex].selectedSource = index
        return true
    }

    public func write(to url: URL) throws {
        try ReceiptJSON.write(jsonData(), to: url)
    }

    public func jsonData() throws -> Data {
        var names = Set<String>()
        guard fields.allSatisfy({ names.insert($0.name).inserted }) else {
            throw ReceiptError.invalidMask("Field names must be unique before exporting.")
        }
        return try ReceiptJSON.encode(self)
    }

    public func encode(to encoder: Encoder) throws {
        var root = encoder.container(keyedBy: CodingKeys.self)
        try root.encode(1, forKey: .version)
        try root.encode(partner, forKey: .partner)
        try root.encode(documentType, forKey: .documentType)
        try root.encode(needsReview, forKey: .needsReview)
        if !lineItems.isEmpty { try root.encode(lineItems, forKey: .lineItems) }
        if lineItemsMayBeIncomplete { try root.encode(true, forKey: .lineItemsMayBeIncomplete) }
        try root.encodeIfPresent(totals, forKey: .totals)
        var data = root.nestedContainer(keyedBy: FieldKey.self, forKey: .data)
        var sources = root.nestedContainer(keyedBy: FieldKey.self, forKey: .sources)
        var review = root.nestedContainer(keyedBy: FieldKey.self, forKey: .review)
        for field in fields {
            let key = FieldKey(stringValue: field.name)
            if let value = field.value {
                try data.encode(value, forKey: key)
            } else {
                try data.encodeNil(forKey: key)
            }
            try sources.encode(field.sources, forKey: key)
            try review.encode(
                Review(
                    status: field.status, diagnostic: field.diagnostic, selectedSource: field.selectedSource),
                forKey: key)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case version, partner, documentType, needsReview, data, sources, review, lineItems,
            lineItemsMayBeIncomplete, totals
    }

    private struct FieldKey: CodingKey {
        let stringValue: String
        let intValue: Int? = nil
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    private struct Review: Encodable {
        let status: ReceiptValueStatus
        let diagnostic: String?
        let selectedSource: Int?
    }
}
