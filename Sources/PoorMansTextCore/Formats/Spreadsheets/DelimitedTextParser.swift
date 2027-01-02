import Foundation

/// CSV-Steuerzeichen sind ASCII-Skalare. Im validierten UTF-8 können ihre Bytes
/// nie Teil eines anderen Skalars sein. So trennt auch ein Komma vor einem
/// Kombinationszeichen, und Puffergrenzen ändern weder Skalare noch Datensätze.
struct DelimitedTextParser {
    enum Mode { case dimensions, fence, rows }

    let separator: UInt8
    let mode: Mode
    private(set) var rowCount = 0
    private(set) var columnCount = 0
    private(set) var longestBackticks = 0

    private var field = [UInt8]()
    private var cells = [SpreadsheetCell]()
    private var fieldByteCount = 0
    private var textByteCount = 0
    private var containsBackticks = false
    private var column = 0
    private var quoted = false
    private var pendingQuote = false
    private var skipLF = false
    private var recordStarted = false

    init(separator: UInt8, mode: Mode) {
        self.separator = separator
        self.mode = mode
    }

    mutating func consume(
        _ bytes: UnsafeBufferPointer<UInt8>, row: ([SpreadsheetCell]) throws -> Void
    ) throws {
        for (index, byte) in bytes.enumerated() {
            if index & 4095 == 0 { try ConversionExecution.check() }
            if pendingQuote {
                pendingQuote = false
                if byte == 34 {
                    try append(byte)
                    continue
                }
                quoted = false
            }
            if quoted {
                if byte == 34 { pendingQuote = true } else { try append(byte) }
                continue
            }
            if skipLF {
                skipLF = false
                if byte == 10 { continue }
            }
            switch byte {
            case 34 where fieldByteCount == 0:
                quoted = true
                recordStarted = true
            case separator:
                try finishField()
                recordStarted = true
            case 10, 13:
                try finishRow(row)
                skipLF = byte == 13
            default:
                try append(byte)
                recordStarted = true
            }
        }
    }

    mutating func finish(row: ([SpreadsheetCell]) throws -> Void) throws {
        try ConversionExecution.check()
        guard !quoted || pendingQuote else {
            throw DelimitedTextError("the file ends inside a quoted field")
        }
        if recordStarted { try finishRow(row) }
    }

    private mutating func append(_ byte: UInt8) throws {
        // Kein einzelner Zelltext kann mehr Bytes als die ganze Ausgabe belegen.
        guard fieldByteCount < SpreadsheetLimits.maximumOutputBytes - textByteCount else {
            throw SpreadsheetRenderError("the spreadsheet output exceeds the supported size limit")
        }
        fieldByteCount += 1
        if mode != .dimensions { field.append(byte) }
        containsBackticks = containsBackticks || byte == 96
    }

    private mutating func finishField() throws {
        guard column < DelimitedTextLimits.maximumColumns else {
            throw DelimitedTextError(SpreadsheetLimits.columnBudgetMessage)
        }
        if mode == .rows {
            let text = String(decoding: field, as: UTF8.self)
            cells.append(
                text.isEmpty ? .empty : SpreadsheetCell(value: .string(text), displayText: text, formula: nil)
            )
        } else if mode == .fence, containsBackticks {
            longestBackticks = max(
                longestBackticks,
                SpreadsheetMarkdownRenderer.longestBacktickRun(in: String(decoding: field, as: UTF8.self)))
        }
        column += 1
        textByteCount += fieldByteCount
        fieldByteCount = 0
        containsBackticks = false
        field.removeAll(keepingCapacity: true)
    }

    private mutating func finishRow(_ row: ([SpreadsheetCell]) throws -> Void) throws {
        guard rowCount < DelimitedTextLimits.maximumRows else {
            throw DelimitedTextError(SpreadsheetLimits.rowBudgetMessage)
        }
        try finishField()
        rowCount += 1
        columnCount = max(columnCount, column)
        guard rowCount <= DelimitedTextLimits.maximumCells / columnCount else {
            throw DelimitedTextError(SpreadsheetLimits.cellBudgetMessage)
        }
        if mode == .rows { try row(cells) }
        cells.removeAll(keepingCapacity: true)
        column = 0
        recordStarted = false
    }
}
