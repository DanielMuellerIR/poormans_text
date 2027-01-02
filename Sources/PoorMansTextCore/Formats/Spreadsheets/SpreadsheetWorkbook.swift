import Foundation

enum SpreadsheetCellValue: Equatable, Sendable {
    case empty
    case string(String)
    case number(String)
    case boolean(Bool)
    case date(String)
}

struct SpreadsheetCell: Equatable, Sendable {
    let value: SpreadsheetCellValue
    let displayText: String
    let formula: String?
    /// Linkziel der Zelle. Der sichtbare Text bleibt getrennt, damit der
    /// Renderer ihn für die jeweilige Markdown-Darstellung sicher maskieren
    /// kann.
    let linkTarget: String?

    init(
        value: SpreadsheetCellValue,
        displayText: String,
        formula: String?,
        linkTarget: String? = nil
    ) {
        self.value = value
        self.displayText = displayText
        self.formula = formula
        self.linkTarget = linkTarget
    }

    static let empty = SpreadsheetCell(
        value: .empty,
        displayText: "",
        formula: nil,
        linkTarget: nil
    )

    var isEmpty: Bool {
        displayText.isEmpty && formula == nil
    }
}

struct SpreadsheetSheet: Equatable, Sendable {
    let name: String
    var rows: SpreadsheetRows
    var sourceIndex: Int? = nil
    var visibility: SpreadsheetSheetVisibility = .visible
    var originRow = 0
    var originColumn = 0
    var selectionLabel: String? = nil

    init(
        name: String, rows: [[SpreadsheetCell]], sourceIndex: Int? = nil,
        visibility: SpreadsheetSheetVisibility = .visible, originRow: Int = 0,
        originColumn: Int = 0, selectionLabel: String? = nil
    ) {
        self.init(
            name: name, rowStorage: .dense(rows), sourceIndex: sourceIndex, visibility: visibility,
            originRow: originRow, originColumn: originColumn, selectionLabel: selectionLabel)
    }

    init(
        name: String, rowStorage: SpreadsheetRows, sourceIndex: Int? = nil,
        visibility: SpreadsheetSheetVisibility = .visible, originRow: Int = 0,
        originColumn: Int = 0, selectionLabel: String? = nil
    ) {
        self.name = name
        rows = rowStorage
        self.sourceIndex = sourceIndex
        self.visibility = visibility
        self.originRow = originRow
        self.originColumn = originColumn
        self.selectionLabel = selectionLabel
    }
}

struct SpreadsheetWorkbook: Equatable, Sendable {
    var sheets: [SpreadsheetSheet]
    var sheetSummaries: [SpreadsheetSheetSummary] = []
    var isSelection = false
    var packageDiagnostics = BoundedConversionDiagnostics()
    var locatedDiagnostics: [ConversionWarning] { packageDiagnostics.values }
    var omittedDiagnosticCount: Int { packageDiagnostics.omittedCount }
    var hasFlattenedMerges = false
    var hasFormulaWithoutResult = false
    var hasUnsupportedObjects = false
}

/// Gemeinsame Grenzen für CSV/TSV und alle Arbeitsmappen-Leser sowie den Renderer.
enum SpreadsheetLimits {
    /// Genug für große reale Tabellen, aber klein genug, damit wiederverwendete
    /// Zelltexte keine praktisch unbegrenzte Markdown-Ausgabe erzeugen können.
    static let maximumOutputBytes = 128 * 1_024 * 1_024
    static let maximumSheets = 256
    static let maximumRows = 1_000_000
    static let maximumColumns = 16_384
    static let maximumCells = 10_000_000
    static let maximumSharedStrings = 1_000_000
    static let maximumHyperlinkScans = 1_000_000

    static let rowBudgetMessage = "the table exceeds the row budget of \(maximumRows) rows per sheet"
    static let cellBudgetMessage =
        "the tables exceed the expanded-cell budget of \(maximumCells) cells across all sheets, including empty cells filled for rendering"
    static let columnBudgetMessage = "the table exceeds the column budget of \(maximumColumns) columns"

    /// Der Renderer füllt jede Zeile auf die breiteste Zeile des Blattes auf.
    /// Auch diese leeren Ausgabezellen kosten Arbeit und zählen formatunabhängig.
    static func validate(_ workbook: SpreadsheetWorkbook) throws {
        let sheetCount =
            workbook.isSelection
            ? Set(workbook.sheets.compactMap(\.sourceIndex)).count : workbook.sheets.count
        guard sheetCount <= maximumSheets else {
            throw SpreadsheetRenderError("the workbook exceeds the sheet budget of \(maximumSheets) sheets")
        }
        var remainingCells = maximumCells
        for sheet in workbook.sheets {
            try ConversionExecution.check()
            guard sheet.rows.count <= maximumRows else { throw SpreadsheetRenderError(rowBudgetMessage) }
            let columns = sheet.rows.reduce(0) { max($0, $1.count) }
            guard columns <= maximumColumns else { throw SpreadsheetRenderError(columnBudgetMessage) }
            let width = sheet.rows.isEmpty ? 0 : max(1, columns)
            guard width == 0 || sheet.rows.count <= remainingCells / width else {
                throw SpreadsheetRenderError(cellBudgetMessage)
            }
            remainingCells -= sheet.rows.count * width
        }
    }
}

/// Entscheidet, ob ein Linkziel aus einer Quelldatei ins Ergebnis darf.
///
/// Poor Man's Text lädt selbst nichts nach, und ein Linkziel wird nie
/// geöffnet. Es steht danach aber als Markdown-Link im Ergebnis, und ein Klick
/// im Viewer des Nutzers führt aus, was in der Quelldatei stand — bei
/// `javascript:` und `data:` wäre das Code aus einer fremden Tabelle. Deshalb
/// kommt nur eine kurze Liste von Schemata durch.
enum SpreadsheetLinkTarget {
    private static let allowedSchemes: Set<String> = ["http", "https", "mailto", "file"]

    /// Das übernehmbare Ziel — `nil`, wenn es verworfen wird. Der Aufrufer
    /// meldet ein verworfenes Ziel als sichtbaren Verlust.
    ///
    /// Ohne Schema bleibt ein Ziel erlaubt: Ein relativer Pfad neben der
    /// Arbeitsmappe und ein blattinternes `#`-Ziel tragen keines.
    static func accepted(_ target: String) -> String? {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Steuerzeichen dienen in einem Linkziel keinem gültigen Zweck und
        // können ein Schema vor dieser Prüfung verstecken („java\nscript:").
        guard !trimmed.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else {
            return nil
        }
        guard let scheme = scheme(of: trimmed) else {
            return trimmed
        }
        return allowedSchemes.contains(scheme) ? trimmed : nil
    }

    /// Das Schema nach RFC 3986: ein Buchstabe, danach Buchstaben, Ziffern,
    /// `+`, `-` oder `.`, abgeschlossen mit `:`. Alles andere vor dem ersten
    /// Doppelpunkt heißt: Dieses Ziel trägt gar kein Schema.
    private static func scheme(of target: String) -> String? {
        var scheme = ""
        var index = target.startIndex
        while index < target.endIndex {
            let character = target[index]
            if character == ":" {
                guard !scheme.isEmpty else { return nil }
                return scheme.lowercased()
            }
            guard character.isASCII else { return nil }
            if scheme.isEmpty {
                guard character.isLetter else { return nil }
            } else {
                guard
                    character.isLetter || character.isNumber
                        || character == "+" || character == "-" || character == "."
                else {
                    return nil
                }
            }
            scheme.append(character)
            index = target.index(after: index)
        }
        return nil
    }
}

enum SpreadsheetMarkdownRenderer {
    static func render(
        _ workbook: SpreadsheetWorkbook,
        sourceURL: URL,
        style: SpreadsheetRendering,
        maximumOutputBytes: Int = SpreadsheetLimits.maximumOutputBytes
    ) throws -> String {
        var output = BoundedSpreadsheetOutput(maximumBytes: maximumOutputBytes)
        try render(workbook, sourceURL: sourceURL, style: style, to: &output)
        return output.value
    }

    static func write(_ workbook: SpreadsheetWorkbook, context: AdapterConversionContext) throws -> String {
        try withStagedOutput(context) { output in
            try render(
                workbook, sourceURL: context.inputURL, style: context.options.spreadsheetRendering,
                to: &output)
        }
    }

    static func writeDelimited(
        rowCount: Int, columnCount: Int, longestBackticks: Int,
        context: AdapterConversionContext, rows: (([SpreadsheetCell]) throws -> Void) throws -> Void
    ) throws -> String {
        try withStagedOutput(context) { output in
            let sheet = SpreadsheetSheet(
                name: context.inputURL.deletingPathExtension().lastPathComponent, rows: [])
            let heading = MarkdownEscaping.heading(sheet.name)
            try output.append("# " + heading)
            try ConversionExecution.report(unit: .sheet, completed: 0, total: 1)
            try output.append("\n\n## Sheet: " + heading + "\n\n")
            guard rowCount > 0 else {
                try output.append("_Empty sheet._\n")
                return
            }
            switch context.options.spreadsheetRendering {
            case .markdownTable:
                var index = 0
                try rows { row in
                    if index > 0 { try output.append("\n") }
                    try appendTableRow(
                        SpreadsheetRow(row), sheet: sheet, rowIndex: index, columnCount: columnCount,
                        to: &output)
                    if index == 0 { try appendTableSeparator(columnCount: columnCount, to: &output) }
                    index += 1
                }
            case .tabSeparated:
                // Ein extrem langer Fence muss ins gesamte Restbudget passen,
                // bevor sein String angelegt wird.
                let fenceLength = max(3, longestBackticks + 1)
                guard fenceLength <= output.remainingBytes / 2 else {
                    throw SpreadsheetRenderError("the spreadsheet output exceeds the supported size limit")
                }
                let fence = String(repeating: "`", count: fenceLength)
                try output.append(fence + "tsv\n")
                var index = 0
                try rows { row in
                    try appendTSVRow(
                        SpreadsheetRow(row), sheet: sheet, rowIndex: index, columnCount: columnCount,
                        to: &output)
                    index += 1
                }
                try output.append("\n" + fence)
            }
            try output.append("\n")
        }
    }

    private static func withStagedOutput(
        _ context: AdapterConversionContext, body: (inout BoundedSpreadsheetOutput) throws -> Void
    ) throws -> String {
        let name = context.inputURL.deletingPathExtension().lastPathComponent + ".md"
        let url = context.stagedOutputDirectory.appendingPathComponent(name)
        let handle: FileHandle
        do {
            try Data().write(to: url, options: .withoutOverwriting)
            handle = try FileHandle(forWritingTo: url)
        } catch {
            throw ConversionError.fileSystemFailure(error.localizedDescription)
        }
        defer { try? handle.close() }
        var output = BoundedSpreadsheetOutput(
            maximumBytes: SpreadsheetLimits.maximumOutputBytes, handle: handle)
        try body(&output)
        try output.flush()
        do { try handle.close() } catch {
            throw ConversionError.fileSystemFailure(error.localizedDescription)
        }
        return name
    }

    private static func render(
        _ workbook: SpreadsheetWorkbook, sourceURL: URL, style: SpreadsheetRendering,
        to output: inout BoundedSpreadsheetOutput
    ) throws {
        try SpreadsheetLimits.validate(workbook)
        try output.append(
            "# \(MarkdownEscaping.heading(sourceURL.deletingPathExtension().lastPathComponent))"
        )
        let sourceSheetCount =
            workbook.isSelection
            ? Set(workbook.sheets.compactMap(\.sourceIndex)).count : workbook.sheets.count
        var reportedSheets = Set<Int>()
        for (index, sheet) in workbook.sheets.enumerated() {
            try ConversionExecution.check()
            if reportedSheets.insert(sheet.sourceIndex ?? index + 1).inserted {
                try ConversionExecution.report(
                    unit: .sheet, completed: reportedSheets.count - 1, total: sourceSheetCount)
            }
            try output.append("\n\n## Sheet: \(MarkdownEscaping.heading(sheet.name))\n\n")
            if let label = sheet.selectionLabel { try output.append("### \(label)\n\n") }
            guard !sheet.rows.isEmpty else {
                try output.append("_Empty sheet._")
                continue
            }
            switch style {
            case .markdownTable:
                try appendMarkdownTable(sheet.rows, sheet: sheet, to: &output)
            case .tabSeparated:
                try appendTabSeparatedBlock(sheet.rows, sheet: sheet, to: &output)
            }
        }
        try output.append("\n")
    }

    private static func appendMarkdownTable(
        _ rows: SpreadsheetRows,
        sheet: SpreadsheetSheet,
        to output: inout BoundedSpreadsheetOutput
    ) throws {
        let columnCount = max(1, rows.reduce(0) { max($0, $1.count) })
        try appendTableRow(rows[0], sheet: sheet, rowIndex: 0, columnCount: columnCount, to: &output)
        try appendTableSeparator(columnCount: columnCount, to: &output)
        for (rowIndex, row) in rows.enumerated().dropFirst() {
            try ConversionExecution.check()
            try output.append("\n")
            try appendTableRow(row, sheet: sheet, rowIndex: rowIndex, columnCount: columnCount, to: &output)
        }
    }

    private static func appendTableSeparator(columnCount: Int, to output: inout BoundedSpreadsheetOutput)
        throws
    {
        try output.append("\n| ")
        for column in 0..<columnCount {
            if column > 0 {
                try output.append(" | ")
            }
            try output.append("---")
        }
        try output.append(" |")
    }

    private static func appendTableRow(
        _ row: SpreadsheetRow,
        sheet: SpreadsheetSheet,
        rowIndex: Int,
        columnCount: Int,
        to output: inout BoundedSpreadsheetOutput
    ) throws {
        try output.append("| ")
        for column in 0..<columnCount {
            if column > 0 {
                try output.append(" | ")
            }
            if row.indices.contains(column) {
                let offset = output.byteCount
                try output.append(markdownCell(row[column]))
                recordCell(
                    sheet: sheet, row: rowIndex, column: column, offset: offset,
                    length: output.byteCount - offset)
            }
        }
        try output.append(" |")
    }

    private static func markdownCell(_ cell: SpreadsheetCell) -> String {
        guard let target = cell.linkTarget, !target.isEmpty else {
            return escapedMarkdownText(cell.displayText)
        }
        return "[\(escapedMarkdownLinkText(cell.displayText))](\(escapedMarkdownLinkTarget(target)))"
    }

    private static func escapedMarkdownText(_ text: String) -> String {
        // Häufige Zellwerte wie Zahlen brauchen weder Foundation-Ersetzungen
        // noch eine Graphem-Zerlegung. Enthält der Wert ein Escape-Zeichen,
        // behalten wir die bisherige Zeichen- und Zeilenbehandlung bei.
        guard
            text.utf8.contains(where: {
                switch $0 {
                case 10, 13, 33, 38, 40, 41, 42, 60, 62, 91...93, 95...96, 124, 126: true
                default: false
                }
            })
        else { return text }
        return text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map(MarkdownEscaping.inlineLiteral)
            .joined(separator: "<br>")
    }

    /// Ein Linktext braucht zusätzlich maskierte Klammern. Ohne sie könnte
    /// Text aus der Quelldatei den erzeugten Link schließen oder eine neue
    /// Tabellenspalte beginnen.
    private static func escapedMarkdownLinkText(_ text: String) -> String {
        escapedMarkdownText(text)
    }

    /// Markdown akzeptiert in einer Linkadresse weder Leer- noch Steuerzeichen
    /// oder unmaskierte Klammern zuverlässig. Die Ersetzung bewahrt den Wert
    /// als URL und verhindert zugleich, dass ein Quellwert die Linksyntax
    /// verlassen kann.
    private static func escapedMarkdownLinkTarget(_ target: String) -> String {
        MarkdownEscaping.linkDestination(target)
    }

    private static func appendTabSeparatedBlock(
        _ rows: SpreadsheetRows,
        sheet: SpreadsheetSheet,
        to output: inout BoundedSpreadsheetOutput
    ) throws {
        let columnCount = max(1, rows.reduce(0) { max($0, $1.count) })
        let longestTicks = try longestBacktickRunWithinBudget(
            rows,
            columnCount: columnCount,
            budget: output.remainingBytes
        )
        let fence = String(repeating: "`", count: max(3, longestTicks + 1))
        try output.append("\(fence)tsv\n")
        for (rowIndex, row) in rows.enumerated() {
            try ConversionExecution.check()
            try appendTSVRow(row, sheet: sheet, rowIndex: rowIndex, columnCount: columnCount, to: &output)
        }
        try output.append("\n\(fence)")
    }

    private static func appendTSVRow(
        _ row: SpreadsheetRow,
        sheet: SpreadsheetSheet,
        rowIndex: Int,
        columnCount: Int,
        to output: inout BoundedSpreadsheetOutput
    ) throws {
        if rowIndex > 0 { try output.append("\n") }
        for column in 0..<columnCount {
            if column > 0 { try output.append("\t") }
            if row.indices.contains(column) {
                let offset = output.byteCount
                try output.append(tsvCell(row[column]))
                recordCell(
                    sheet: sheet, row: rowIndex, column: column, offset: offset,
                    length: output.byteCount - offset)
            }
        }
    }

    private static func tsvCell(_ cell: SpreadsheetCell) -> String {
        let text: String
        if let target = cell.linkTarget, !target.isEmpty {
            // Ein TSV-Codeblock kann keinen anklickbaren Markdown-Link
            // enthalten. Seine reversible Zellrepräsentation bewahrt aber
            // Linktext und -ziel als Markdown-Quelltext statt das Ziel still
            // zu verwerfen.
            text = "[\(escapedMarkdownLinkText(cell.displayText))](\(escapedMarkdownLinkTarget(target)))"
        } else {
            text = cell.displayText
        }
        return escapedTSVText(text)
    }

    private static func recordCell(sheet: SpreadsheetSheet, row: Int, column: Int, offset: Int, length: Int) {
        guard let recording = ConversionExecution.current?.recording else { return }
        var column = column + sheet.originColumn + 1, address = ""
        while column > 0 {
            column -= 1
            address = String(UnicodeScalar(65 + column % 26)!) + address
            column /= 26
        }
        recording.record(
            ConversionLocation(
                sheet: sheet.name, cell: address + String(row + sheet.originRow + 1),
                sheetIndex: sheet.selectionLabel == nil ? nil : sheet.sourceIndex), offset: offset,
            length: length)
    }

    private static func escapedTSVText(_ text: String) -> String {
        guard text.utf8.contains(where: { $0 == 9 || $0 == 10 || $0 == 13 || $0 == 92 }) else { return text }
        return text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\t", with: "\\t")
    }

    /// Längste Backtick-Folge aller Zellen — aber nur, solange die spätere
    /// Ausgabe überhaupt noch ins Budget passt.
    ///
    /// Der frühere Vorlauf las ALLE Zelltexte, bevor der erste begrenzte Append
    /// lief. Der ODS-Parser darf denselben Zelltext über Zeilen- und
    /// Spaltenwiederholungen bis zu eine Million Mal referenzieren; ein kleines,
    /// stark komprimiertes ODS erzwang damit Zeichenarbeit im Terabyte-Bereich
    /// für eine Ausgabe, die schon nach 128 MiB abgelehnt wird — das
    /// Ausgabelimit schützte diesen Vorlauf nicht.
    /// Derselbe Durchlauf zählt deshalb eine UNTERGRENZE der TSV-Bytes mit und
    /// bricht ab, sobald sie das Restbudget übersteigt. Untergrenze heißt: das
    /// Escaping vergrößert jeden Zelltext nur, die rohe UTF-8-Länge wird also
    /// nie überschätzt.
    private static func longestBacktickRunWithinBudget(
        _ rows: SpreadsheetRows,
        columnCount: Int,
        budget: Int
    ) throws -> Int {
        var longest = 0
        // Wächst pro Zelle um höchstens die Länge dieser einen Zelle und wird
        // danach sofort geprüft — ein Überlauf ist damit ausgeschlossen.
        var lowerBoundBytes = 0
        for (rowIndex, row) in rows.enumerated() {
            try ConversionExecution.check()
            if rowIndex > 0 {
                lowerBoundBytes += 1  // Zeilentrenner
            }
            lowerBoundBytes += max(0, columnCount - 1)  // Spaltentrenner
            guard lowerBoundBytes <= budget else {
                throw SpreadsheetRenderError(
                    "the spreadsheet output exceeds the supported size limit"
                )
            }
            let columns = row.storedColumns
            for index in 0..<(columns?.count ?? row.count) {
                let text = row[columns?[index] ?? index].displayText
                lowerBoundBytes += text.utf8.count
                guard lowerBoundBytes <= budget else {
                    throw SpreadsheetRenderError(
                        "the spreadsheet output exceeds the supported size limit"
                    )
                }
                longest = max(longest, longestBacktickRun(in: text))
            }
        }
        return longest
    }

    static func longestBacktickRun(in text: String) -> Int {
        var longest = 0
        var current = 0
        for character in text {
            if character == "`" {
                current += 1
                longest = max(longest, current)
            } else {
                current = 0
            }
        }
        return longest
    }
}

private struct BoundedSpreadsheetOutput {
    private(set) var value = ""
    private(set) var byteCount = 0
    private let maximumBytes: Int
    private let handle: FileHandle?

    init(maximumBytes: Int, handle: FileHandle? = nil) {
        self.maximumBytes = max(0, maximumBytes)
        self.handle = handle
    }

    /// Wie viele Bytes noch geschrieben werden dürfen. Ein Vorlauf, der Arbeit
    /// über die gesamte Eingabe leisten würde, braucht diese Zahl, um vorzeitig
    /// abzubrechen (siehe longestBacktickRunWithinBudget).
    var remainingBytes: Int { maximumBytes - byteCount }

    mutating func append(_ fragment: String) throws {
        let addedBytes = fragment.utf8.count
        guard addedBytes <= maximumBytes - byteCount else {
            throw SpreadsheetRenderError("the spreadsheet output exceeds the supported size limit")
        }
        value.append(fragment)
        byteCount += addedBytes
        if handle != nil, value.utf8.count >= 65_536 { try flush() }
    }

    mutating func flush() throws {
        guard let handle, !value.isEmpty else { return }
        do {
            try autoreleasepool { try handle.write(contentsOf: Data(value.utf8)) }
        } catch {
            throw ConversionError.fileSystemFailure(error.localizedDescription)
        }
        value.removeAll(keepingCapacity: true)
    }
}

struct SpreadsheetRenderError: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}
