import Foundation

public struct ReceiptFieldCoverage: Encodable, Sendable {
    public let field: String
    public internal(set) var confirmed = 0
    public internal(set) var missing = 0
    public internal(set) var ambiguous = 0
}

public struct ReceiptDocumentCoverage: Encodable, Sendable {
    public let source: String
    public let status: ReceiptBatchStatus
    public let confirmed: Int
    public let missing: Int
    public let ambiguous: Int
    public let diagnostic: String?
}

public struct ReceiptBatchEvaluation: Encodable, Sendable {
    public let documents: [ReceiptDocumentCoverage]
    public let fields: [ReceiptFieldCoverage]
}

public struct ReceiptMaskSuggestion: Encodable, Sendable {
    public let path: String
    public let mask: ReceiptMask
    public let matchedCount: Int
    public let fieldCount: Int
}

extension ReceiptBatch {
    public static let maximumTestDocuments = 50
    public static let maximumCandidateMasks = 50

    /// Die Übersicht misst die Treffer der Maskenregeln ohne manuelle Korrekturen.
    public static func evaluate(
        inputs: [URL], mask: ReceiptMask,
        cancellation: ConversionCancellationToken = ConversionCancellationToken()
    ) throws -> ReceiptBatchEvaluation {
        guard (1...maximumTestDocuments).contains(inputs.count) else {
            throw ReceiptError.invalidDocument("Select between one and 50 receipt test PDFs.")
        }
        guard (1...ReceiptMask.maximumFields).contains(mask.fields.count),
            Set(mask.fields.map(\.id)).count == mask.fields.count
        else {
            throw ReceiptError.invalidMask("Testing requires between one and 500 distinct fields.")
        }
        let context = ConversionExecution.Context(
            cancellation: cancellation, progress: nil, processTimeout: nil)
        return try ConversionExecution.$current.withValue(context) {
            var fields = mask.fields.map { ReceiptFieldCoverage(field: $0.name) }
            let documents = try inputs.map { source in
                try checkCancellation()
                do {
                    let result = try ReceiptExtractor.evaluateForExport(mask, in: ReceiptPDF.read(at: source))
                    var confirmed = 0
                    var missing = 0
                    var ambiguous = 0
                    for (index, field) in result.fields.enumerated() {
                        switch field.status {
                        case .confirmed, .corrected:
                            confirmed += 1
                            fields[index].confirmed += 1
                        case .missing:
                            missing += 1
                            fields[index].missing += 1
                        case .ambiguous:
                            ambiguous += 1
                            fields[index].ambiguous += 1
                        }
                    }
                    return ReceiptDocumentCoverage(
                        source: source.path, status: result.needsReview ? .reviewRequired : .success,
                        confirmed: confirmed, missing: missing, ambiguous: ambiguous,
                        diagnostic: result.reviewDiagnostic)
                } catch {
                    try checkCancellation()
                    return ReceiptDocumentCoverage(
                        source: source.path, status: .failed, confirmed: 0, missing: 0, ambiguous: 0,
                        diagnostic: error.localizedDescription)
                }
            }
            return ReceiptBatchEvaluation(documents: documents, fields: fields)
        }
    }

    /// Masken werden nur vorgeschlagen, wenn die Partnerbezeichnung im Beleg vorkommt.
    /// Bei Gleichstand wird keine Maske gewählt.
    public static func suggestMask(
        for document: ReceiptDocument, candidates: [URL]
    ) throws -> ReceiptMaskSuggestion? {
        guard candidates.count <= maximumCandidateMasks else {
            throw ReceiptError.invalidMask("Select at most 50 saved masks.")
        }
        let prepared = try ReceiptExtractor.Prepared(document)
        let lines = document.pages.flatMap { page in
            Dictionary(grouping: page.readingOrderWords, by: \.source.line).values.map {
                tokens($0.sorted { $0.bounds.minX < $1.bounds.minX }.map(\.text).joined(separator: " "))
            }
        }
        let firstTokens = Set(lines.flatMap { $0 })
        let candidates = Set(candidates.map { $0.standardizedFileURL.resolvingSymlinksInPath() })
        var matches: [(suggestion: ReceiptMaskSuggestion, score: Int)] = []
        for url in candidates.sorted(by: { $0.path < $1.path }) {
            try checkCancellation()
            let mask = try ReceiptMask.load(from: url)
            guard contains(tokens(mask.partner), in: lines, firstTokens: firstTokens) else { continue }
            let result = try prepared.evaluate(mask)
            let confirmed = result.fields.filter { $0.status == .confirmed }.count
            guard confirmed > 0 else { continue }
            let documentTypeMatches = contains(tokens(mask.documentType), in: lines, firstTokens: firstTokens)
            // Wortbeleg für die Belegart und vollständige Regeln wiegen stärker als Feldanzahl.
            let score = (documentTypeMatches ? 1_000_000 : 0) + confirmed * 1_000 / result.fields.count
            matches.append(
                (
                    ReceiptMaskSuggestion(
                        path: url.path, mask: mask, matchedCount: confirmed, fieldCount: result.fields.count),
                    score
                ))
        }
        let sorted = matches.sorted { $0.score > $1.score }
        guard let best = sorted.first, sorted.dropFirst().first?.score != best.score else { return nil }
        return best.suggestion
    }

    private static func tokens(_ text: String) -> [String] {
        ReceiptInvoice.normalized(text).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(
            String.init)
    }

    private static func contains(_ phrase: [String], in lines: [[String]], firstTokens: Set<String>) -> Bool {
        guard let first = phrase.first, firstTokens.contains(first) else { return false }
        return lines.contains { line in
            guard line.count >= phrase.count else { return false }
            return line.indices.prefix(line.count - phrase.count + 1).contains { offset in
                line[offset] == first && line[offset..<(offset + phrase.count)].elementsEqual(phrase)
            }
        }
    }

    static func checkCancellation() throws {
        try ConversionExecution.check()
        try Task.checkCancellation()
    }
}
