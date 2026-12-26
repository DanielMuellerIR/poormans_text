import Foundation

/// Die TSV-Wortgeometrie liefert Layout-Indizien. Die separat gelesene
/// Standard-OCR bleibt der Beleg für Inhalt und Reihenfolge.
enum TesseractStructuredOCR {
    private struct Key: Hashable {
        let block: Int
        let paragraph: Int
        let line: Int
    }

    private struct Word {
        let text: String
        let bounds: CGRect
        let confidence: Double
    }

    private struct Line {
        let key: Key
        var words: [Word]

        var text: String { words.map(\.text).joined(separator: " ") }
        var bounds: CGRect { words.reduce(.null) { $0.union($1.bounds) } }
    }

    private struct Row {
        var lines: [Line]
        var words: [Word] { lines.flatMap(\.words) }
        var bounds: CGRect { lines.reduce(.null) { $0.union($1.bounds) } }
        var text: String { lines.map(\.text).joined(separator: " ") }

        var cells: [Cell] {
            var cells: [Cell] = []
            let gap = max(12, bounds.height * 1.65)
            for word in words {
                if let previous = cells.last, word.bounds.minX - previous.bounds.maxX < gap {
                    cells[cells.count - 1].words.append(word)
                } else {
                    cells.append(Cell(words: [word]))
                }
            }
            return cells
        }
    }

    private struct Cell {
        var words: [Word]
        var text: String { words.map(\.text).joined(separator: " ") }
        var bounds: CGRect { words.reduce(.null) { $0.union($1.bounds) } }
        var numeric: Bool {
            let digits = text.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) }.count
            return digits > 0
                && !text.unicodeScalars.contains {
                    CharacterSet.letters.contains($0)
                }
        }
        var reliable: Bool { words.allSatisfy { $0.confidence >= 65 } }
    }

    private enum Marker: Equatable {
        case bullet(String)
        case decimal(Int)
    }

    private typealias Text = StructuredDocumentRecognition.Text
    private typealias Table = StructuredDocumentRecognition.Table
    private typealias List = StructuredDocumentRecognition.List

    static func render(
        _ tsv: String, referenceLines: [String], width: Int, height: Int, languages: [String] = []
    ) throws -> StructuredOCRPage? {
        guard width > 0, height > 0, (2...2_000).contains(referenceLines.count),
            let lines = try readLines(tsv, width: width, height: height),
            lines.count == referenceLines.count,
            zip(lines, referenceLines).allSatisfy({ $0.text.utf8.elementsEqual($1.utf8) }),
            let rows = try makeRows(lines)
        else { return nil }

        func text(_ string: String, _ rectangle: CGRect) -> Text {
            Text(
                text: string,
                bounds: CGRect(
                    x: rectangle.minX / Double(width), y: rectangle.minY / Double(height),
                    width: rectangle.width / Double(width), height: rectangle.height / Double(height)))
        }

        var paragraphs: [Text] = []
        var tables: [Table] = []
        var lists: [List] = []
        var index = 0
        while index < rows.count {
            try ConversionExecution.check()
            let row = rows[index]
            let table = tableRows(rows[index...])
            if !table.isEmpty {
                let rectangle = bounds(rows[index..<(index + table.count)])
                tables.append(
                    Table(
                        bounds: text("", rectangle).bounds,
                        cells: table.enumerated().flatMap { r, cells in
                            cells.enumerated().map { c, cell in
                                Table.Cell(rows: r...r, columns: c...c, text: text(cell.text, cell.bounds))
                            }
                        }))
                for covered in rows[index..<(index + table.count)] {
                    paragraphs.append(text(covered.text, covered.bounds))
                }
                index += table.count
                continue
            }
            let items = listRows(rows[index...])
            if !items.isEmpty {
                let rectangle = bounds(rows[index..<(index + items.count)])
                lists.append(
                    List(
                        bounds: text("", rectangle).bounds,
                        items: items.map { itemRow in
                            let words = itemRow.words
                            let marker = words[0].text
                            let itemText = words.dropFirst().map(\.text).joined(separator: " ")
                            let kind: List.MarkerKind =
                                marker == "-"
                                ? .hyphen
                                : (marker.last == "." ? .decimal : .bullet)
                            return List.Item(
                                text: text(itemText, itemRow.bounds), marker: marker + " ", markerKind: kind)
                        }))
                for covered in rows[index..<(index + items.count)] {
                    paragraphs.append(text(covered.text, covered.bounds))
                }
                index += items.count
                continue
            }

            // Uneindeutige Listenmarker und auf gleicher Höhe getrennte
            // OCR-Blöcke nur im unveränderten Standardtext ausgeben. Das gilt
            // auch für wiederholt breite Wortabstände ohne belegbare Tabelle.
            guard row.lines.count == 1, marker(row) == nil else { return nil }
            if row.cells.count > 1, rows.indices.contains(index + 1),
                adjacent(row, rows[index + 1]), rows[index + 1].cells.count > 1
            {
                return nil
            }
            let end = paragraphEnd(rows, at: index)
            let covered = rows[index..<end]
            paragraphs.append(text(covered.map(\.text).joined(separator: " "), bounds(covered)))
            index = end
        }

        let full = text(referenceLines.joined(separator: "\n"), bounds(rows[...]))
        let recognition = StructuredDocumentRecognition(
            documents: [.init(text: full, paragraphs: paragraphs, lists: lists, tables: tables)],
            languages: languages)
        do {
            let rendered = try StructuredOCRRendering.render(recognition)
            // Exakte Reihenfolge und Wiederholungen prüfen, zusätzlich zur
            // Inventarprüfung des Renderers. Keine lexikalische Deduplikation.
            guard matches(rendered.blocks.map(\.text), referenceLines) else { return nil }
            return rendered
        } catch is StructuredOCRRendering.Failure {
            return nil
        }
    }

    static func matches(_ first: [String], _ second: [String]) -> Bool {
        let left = tokens(first), right = tokens(second)
        return left.count == right.count
            && zip(left, right).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
    }

    private static func tokens(_ strings: [String]) -> [Substring] {
        strings.flatMap { $0.split(whereSeparator: \.isWhitespace) }
    }

    private static func readLines(_ tsv: String, width: Int, height: Int) throws -> [Line]? {
        let rows = tsv.split(whereSeparator: \.isNewline)
        guard rows.first?.hasPrefix("level\tpage_num\t") == true, rows.count <= 30_000 else { return nil }
        var lines: [Line] = []
        var seen = Set<Key>()
        var previousWord = 0
        for row in rows.dropFirst() {
            try ConversionExecution.check()
            let columns = row.split(separator: "\t", maxSplits: 11, omittingEmptySubsequences: false)
            guard columns.count == 12 else { return nil }
            guard columns[0] == "5" else { continue }
            let text = ExtractedText.normalized(String(columns[11]))
            if text.isEmpty { continue }
            guard columns[1] == "1", let block = Int(columns[2]), let paragraph = Int(columns[3]),
                let line = Int(columns[4]), let ordinal = Int(columns[5]),
                let x = Int(columns[6]), let y = Int(columns[7]), let w = Int(columns[8]),
                let h = Int(columns[9]), let score = Double(columns[10]),
                block > 0, paragraph > 0, line > 0, ordinal > 0,
                x >= 0, y >= 0, x < width, y < height, w > 0, h > 0,
                w <= width - x, h <= height - y, score.isFinite, (0...100).contains(score),
                !text.contains(where: \.isWhitespace)
            else { return nil }
            let key = Key(block: block, paragraph: paragraph, line: line)
            if lines.last?.key != key {
                guard lines.count < 2_000, seen.insert(key).inserted else { return nil }
                lines.append(Line(key: key, words: []))
                previousWord = 0
            }
            let rectangle = CGRect(x: x, y: height - y - h, width: w, height: h)
            let last = lines.count - 1
            if let previous = lines[last].words.last {
                guard rectangle.midX > previous.bounds.midX,
                    rectangle.minX >= previous.bounds.maxX - min(3, previous.bounds.width * 0.2)
                else { return nil }
            }
            guard ordinal > previousWord, lines[last].words.count < 256 else { return nil }
            lines[last].words.append(.init(text: text, bounds: rectangle, confidence: score))
            previousWord = ordinal
        }
        return lines
    }

    private static func makeRows(_ lines: [Line]) throws -> [Row]? {
        var rows: [Row] = []
        for line in lines {
            try ConversionExecution.check()
            let rectangle = line.bounds
            guard let previous = rows.last else {
                rows.append(Row(lines: [line]))
                continue
            }
            let bounds = previous.bounds
            let tolerance = max(2, min(bounds.height, rectangle.height) * 0.4)
            if abs(bounds.midY - rectangle.midY) <= tolerance {
                guard rectangle.minX > bounds.maxX, previous.lines.count < 16 else { return nil }
                rows[rows.count - 1].lines.append(line)
            } else {
                guard rectangle.midY < bounds.midY else { return nil }
                rows.append(Row(lines: [line]))
            }
        }
        return rows
    }

    private static func bounds(_ rows: ArraySlice<Row>) -> CGRect {
        rows.reduce(.null) { $0.union($1.bounds) }
    }

    private static func adjacent(_ upper: Row, _ lower: Row) -> Bool {
        let height = max(upper.bounds.height, lower.bounds.height)
        let advance = upper.bounds.midY - lower.bounds.midY
        return advance >= height * 0.65 && advance <= height * 2.4
    }

    private static func tableRows(_ rows: ArraySlice<Row>) -> [[Cell]] {
        guard rows.count >= 3, let first = rows.first else { return [] }
        let columns = first.cells
        guard (2...6).contains(columns.count), columns.allSatisfy(\.reliable), marker(first) == nil
        else { return [] }
        var result = [columns]
        var previous = first
        for row in rows.dropFirst().prefix(127) {
            guard adjacent(previous, row), marker(row) == nil else { break }
            let cells = row.cells
            guard cells.count == columns.count, cells.allSatisfy(\.reliable) else { break }
            let tolerance = max(3, min(first.bounds.height, row.bounds.height) * 0.45)
            guard
                zip(columns, cells).allSatisfy({ anchor, cell in
                    abs(anchor.bounds.minX - cell.bounds.minX) <= tolerance
                        || (cell.numeric && abs(anchor.bounds.maxX - cell.bounds.maxX) <= tolerance)
                })
            else { break }
            result.append(cells)
            previous = row
        }
        guard result.count >= 3 else { return [] }
        if rows.count > result.count {
            let next = rows[rows.startIndex + result.count]
            if adjacent(previous, next) && next.cells.count > 1 && marker(next) == nil {
                return []  // Keine wahrscheinlich zusammengehörige Tabelle teilen.
            }
        }
        // Zwei reine Textspalten mit ähnlichen Zeilenumbrüchen können Fließtext
        // sein. Eine wiederholt numerische Datenspalte ist stärkere Evidenz.
        let numericColumn = columns.indices.dropFirst().contains { column in
            result.dropFirst().allSatisfy { $0[column].numeric }
        }
        guard
            numericColumn
                || (columns.count >= 3
                    && result.allSatisfy({
                        $0.allSatisfy { $0.words.count <= 4 }
                    }))
        else { return [] }
        return result
    }

    private static func marker(_ row: Row) -> Marker? {
        guard row.lines.count == 1, row.words.count >= 2,
            let word = row.words.first, word.confidence >= 65
        else { return nil }
        if ["-", "•", "◦", "▪", "‣"].contains(word.text) { return .bullet(word.text) }
        let digits = word.text.dropLast()
        guard word.text.last == ".", !digits.isEmpty, digits.count <= 9,
            digits.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(digits), number > 0,
            String(number) == digits
        else { return nil }
        return .decimal(number)
    }

    private static func listRows(_ rows: ArraySlice<Row>) -> [Row] {
        guard let first = rows.first, var lastMarker = marker(first) else { return [] }
        var result = [first]
        for row in rows.dropFirst() {
            guard let previous = result.last, adjacent(previous, row), let current = marker(row) else {
                break
            }
            let tolerance = max(3, min(first.bounds.height, row.bounds.height) * 0.4)
            guard abs(first.words[0].bounds.minX - row.words[0].bounds.minX) <= tolerance,
                abs(first.words[1].bounds.minX - row.words[1].bounds.minX) <= tolerance
            else { break }
            switch (lastMarker, current) {
            case (.bullet(let previous), .bullet(let next)) where previous == next: break
            case (.decimal(let previous), .decimal(let next)) where previous + 1 == next: break
            default: return []
            }
            result.append(row)
            lastMarker = current
        }
        guard result.count >= 2 else { return [] }
        if rows.count > result.count {
            let next = rows[rows.startIndex + result.count]
            if let last = result.last, adjacent(last, next),
                next.bounds.minX > first.bounds.minX + first.bounds.height * 0.5
            {
                return []  // Ein möglicher mehrzeiliger Listenpunkt bleibt Fließtext.
            }
        }
        return result
    }

    private static func paragraphEnd(_ rows: [Row], at index: Int) -> Int {
        let first = rows[index]
        let key = first.lines[0].key
        var end = index + 1
        while end < rows.count {
            let row = rows[end]
            let other = row.lines[0].key
            guard row.lines.count == 1, marker(row) == nil, row.cells.count == 1,
                key.block == other.block, key.paragraph == other.paragraph,
                adjacent(rows[end - 1], row),
                abs(first.bounds.minX - row.bounds.minX) <= max(4, first.bounds.height * 0.8)
            else { break }
            end += 1
        }
        return end
    }
}
