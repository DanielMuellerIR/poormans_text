import Foundation

/// PDFKit und PDFium liefern nur die geometrisch markierten Zeilen.
/// Ein Link wird erst im endgültigen digitalen Seitentext eingesetzt.
struct PDFAnnotationLinks {
    struct Candidate {
        let entry: Int
        let labels: [String]
        let target: String
    }
    struct Mapping {
        let entry: Int
        let offset: Int
        let length: Int
    }
    private struct Replacement {
        let entry: Int
        let range: Range<String.Index>
        let label: String
        let target: String
    }

    private var searchBytes = 0

    mutating func bind(
        _ candidates: [Candidate], source: String, retainedSource: String? = nil, markdown: String
    ) throws
        -> (markdown: String, mappings: [Mapping])
    {
        guard !candidates.isEmpty, !markdown.isEmpty else { return (markdown, []) }
        var replacements: [Replacement] = []
        for candidate in candidates {
            try ConversionExecution.check()
            var proposals: [Replacement] = []
            for label in candidate.labels {
                guard
                    let range = try matchedRange(
                        label, source: source, retainedSource: retainedSource, markdown: markdown)
                else { break }
                proposals.append(
                    .init(entry: candidate.entry, range: range, label: label, target: candidate.target))
            }
            if proposals.count == candidate.labels.count { replacements += proposals }
        }
        // Überlappende Linkrechtecke werden nicht in eine erfundene Priorität
        // gezwungen. Beide Ziele bleiben als getrennte Anmerkungen erhalten.
        let ordered = replacements.sorted { $0.range.lowerBound < $1.range.lowerBound }
        var conflicts = Set<Int>()
        var active: Replacement?
        for replacement in ordered {
            if let previous = active, replacement.range.lowerBound < previous.range.upperBound {
                conflicts.insert(previous.entry)
                conflicts.insert(replacement.entry)
            }
            if active == nil || replacement.range.upperBound > active!.range.upperBound {
                active = replacement
            }
        }
        var output = ImportTextBuilder(maximumBytes: 128 * 1_024 * 1_024)
        var mappings: [Mapping] = []
        var cursor = markdown.startIndex
        for replacement in ordered where !conflicts.contains(replacement.entry) {
            try ConversionExecution.check()
            try output.append(String(markdown[cursor..<replacement.range.lowerBound]))
            let text =
                "[" + MarkdownEscaping.inlineLiteral(replacement.label) + "]("
                + MarkdownEscaping.linkDestination(replacement.target) + ")"
            let offset = output.bytes
            try output.append(text)
            mappings.append(
                .init(entry: replacement.entry, offset: offset, length: text.utf8.count))
            cursor = replacement.range.upperBound
        }
        try output.append(String(markdown[cursor...]))
        return (output.value, mappings)
    }

    private mutating func matchedRange(
        _ label: String, source: String, retainedSource: String? = nil, markdown: String
    ) throws -> Range<
        String.Index
    >? {
        var candidates = Set([MarkdownEscaping.inlineLiteral(label), MarkdownEscaping.literalBlock(label)])
        if label.split(whereSeparator: \.isWhitespace).joined(separator: " ") == label {
            candidates.insert(MarkdownEscaping.heading(label))
        }
        let needed =
            source.utf8.count + (retainedSource?.utf8.count ?? 0) + markdown.utf8.count * candidates.count
        // Nach dem Suchbudget bleibt das Ziel separat erhalten; wiederholte
        // Fundstellensuche darf nicht quadratisch über große Seiten laufen.
        guard needed <= 512 * 1_024 * 1_024 - searchBytes else { return nil }
        searchBytes += needed
        guard uniqueRange(label, in: source) != nil else { return nil }
        // Eine entfernte Randzeile darf nicht auf einen erst durch die
        // Silbentrennung entstandenen Treffer im Fließtext umgebogen werden.
        if let retainedSource, uniqueRange(label, in: retainedSource) == nil { return nil }
        let ranges = Set(candidates.compactMap { uniqueRange($0, in: markdown) })
        guard ranges.count == 1, let range = ranges.first else { return nil }
        // Ein Ausrufezeichen unmittelbar vor dem Ersatz erzeugt ein Bild.
        // Ein Escape vor der öffnenden Klammer kann die Linksyntax auflösen.
        if range.lowerBound != markdown.startIndex {
            let previous = markdown[markdown.index(before: range.lowerBound)]
            if previous == "!" || previous == "\\" { return nil }
        }
        return range
    }

    private func uniqueRange(_ label: String, in text: String) -> Range<String.Index>? {
        guard !label.isEmpty, let first = text.range(of: label) else { return nil }
        let next = text.index(after: first.lowerBound)
        return text.range(of: label, range: next..<text.endIndex) == nil ? first : nil
    }
}
