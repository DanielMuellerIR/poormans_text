import Foundation
import PoorMansTextCore

private let receiptUsage =
    germanCLI
    ? """
    Aufruf: poormans-text extract --mask DATEI [--output-dir ORDNER] [--format json] EINGABE [EINGABE ...]
            poormans-text extract --mask DATEI --format csv --output DATEI.csv EINGABE [EINGABE ...]

    Belegfelder mit einer lokalen Maske auslesen. Ohne --output-dir liegen die
    Ergebnisse neben jeder Eingabe. Die JSON-Zusammenfassung erscheint auf der
    Standardausgabe, Fortschritt und Fehler auf der Standardfehlerausgabe.

    Rückgabewerte: 0 alle Eingaben erfolgreich, 1 Prüfung nötig oder Eingabefehler,
    2 ungültiger Aufruf, ungültige Maske oder ungültiger Zielordner, 130 Abbruch.
    """
    : """
    Usage: poormans-text extract --mask FILE [--output-dir DIRECTORY] [--format json] INPUT [INPUT ...]
           poormans-text extract --mask FILE --format csv --output FILE.csv INPUT [INPUT ...]

    Extract receipt fields using a local mask. Results are saved next to each
    input unless --output-dir specifies a destination.
    The JSON summary goes to stdout. Progress and errors go to stderr.

    Exit codes: 0 all inputs succeeded, 1 review required or an input failed,
    2 invalid command, mask, or output directory, 130 cancelled.
    """

private struct ReceiptCLIArguments {
    let maskURL: URL
    let outputDirectory: URL?
    let inputs: [URL]
    let csvOutput: URL?

    init(_ arguments: ArraySlice<String>) throws {
        var maskURL: URL?
        var outputDirectory: URL?
        var inputs: [URL] = []
        var output: URL?
        var csv = false
        var optionsEnded = false
        var specifiedOptions = Set<String>()
        var remaining = arguments

        while let argument = remaining.popFirst() {
            if optionsEnded || !argument.hasPrefix("-") {
                inputs.append(try fileURL(argument, option: "an input"))
                continue
            }
            if argument == "--" {
                optionsEnded = true
                continue
            }
            let parts = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let option = String(parts[0])
            guard ["--mask", "--output-dir", "--format", "--output"].contains(option) else {
                throw CLIArgumentError.unknownOption(option)
            }
            guard specifiedOptions.insert(option).inserted else {
                throw CLIArgumentError.invalidConversionOption("\(option) cannot be repeated")
            }
            guard let value = parts.count == 2 ? String(parts[1]) : remaining.popFirst() else {
                throw CLIArgumentError.missingValue(option)
            }
            switch option {
            case "--mask":
                maskURL = try fileURL(value, option: option)
            case "--output-dir":
                outputDirectory = try fileURL(value, option: option)
            case "--output":
                output = try fileURL(value, option: option)
            default:
                guard value == "json" || value == "csv" else {
                    throw CLIArgumentError.invalidConversionOption("--format requires json or csv")
                }
                csv = value == "csv"
            }
        }
        guard let maskURL else { throw CLIArgumentError.missingValue("--mask") }
        guard !inputs.isEmpty else { throw CLIArgumentError.missingValue("INPUT") }
        if csv {
            guard output != nil, outputDirectory == nil else {
                throw CLIArgumentError.invalidConversionOption("--format csv requires --output FILE.csv")
            }
        } else if output != nil {
            throw CLIArgumentError.invalidConversionOption("--output requires --format csv")
        }
        self.csvOutput = output
        self.maskURL = maskURL
        self.outputDirectory = outputDirectory
        self.inputs = inputs
    }
}

private struct ReceiptCLIHelp: Encodable {
    let help: String
}

private struct ReceiptCLIError: Encodable {
    let error: String
    let cancelled: Bool
    let items: [ReceiptBatchItem] = []
}

func runReceiptExtraction(_ arguments: ArraySlice<String>, cancellation: ConversionCancellationToken) throws
    -> Int32
{
    if arguments.count == 1 && (arguments.first == "--help" || arguments.first == "-h") {
        try writeJSON(ReceiptCLIHelp(help: receiptUsage))
        return 0
    }
    try cancellation.checkCancellation()
    let options = try ReceiptCLIArguments(arguments)
    let mask = try ReceiptMask.load(from: options.maskURL)
    let progress: @Sendable (Int, Int, ReceiptBatchItem) -> Void = { completed, total, item in
        let status: String
        switch item.status {
        case .success: status = "extracted"
        case .reviewRequired: status = "review required"
        case .failed: status = "failed"
        case .cancelled: status = "cancelled"
        }
        let diagnostic = item.diagnostic.map { " — \($0)" } ?? ""
        writeDiagnostic("[\(completed)/\(total)] \(item.source): \(status)\(diagnostic)\n")
    }
    let summary: ReceiptBatchSummary
    if let output = options.csvOutput {
        summary = try ReceiptBatch.runCSV(
            inputs: options.inputs, mask: mask, output: output, cancellation: cancellation, progress: progress
        )
    } else {
        summary = try ReceiptBatch.run(
            inputs: options.inputs, mask: mask, outputDirectory: options.outputDirectory,
            cancellation: cancellation, progress: progress)
    }
    try writeJSON(summary)
    if summary.cancelled { return CLIExitCode.cancelled.rawValue }
    return summary.items.allSatisfy { $0.status == .success } ? 0 : 1
}

func writeReceiptCLIError(_ error: Error, cancellation: ConversionCancellationToken) throws -> Int32 {
    let cancelled = cancellation.isCancelled || exitCode(for: error) == .cancelled
    let message = error.localizedDescription
    writeError(message)
    try writeJSON(ReceiptCLIError(error: message, cancelled: cancelled))
    return cancelled ? CLIExitCode.cancelled.rawValue : 2
}

#if os(Linux) || os(Windows)
func runReceiptEditor(_ arguments: ArraySlice<String>, cancellation: ConversionCancellationToken) throws
    -> Int32
{
    guard arguments.count == 2, arguments.first == "--request", let path = arguments.last else {
        throw CLIArgumentError.invalidConversionOption("receipt-editor requires --request FILE")
    }
    let response = try ReceiptEditorProtocol.run(
        requestFile: fileURL(path, option: "--request"),
        cancellation: cancellation)
    try writeOutput(response)
    return 0
}
#endif
