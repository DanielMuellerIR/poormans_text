import Foundation
import PoorMansTextCore

/// `--stdout`: in ein temporäres Ziel umwandeln, den Text ausgeben, aufräumen.
/// Bilder haben auf der Standardausgabe keinen Platz; ihre Verweise bleiben im
/// Text stehen, und die Zahl der ausgelassenen Dateien geht an stderr.
func convertToStandardOutput(
    _ inputURL: URL, options: ConversionOptions, arguments: ParsedArguments,
    cancellation: ConversionCancellationToken
) throws {
    let converter = arguments.literalText ? DocumentConverter.literalText : DocumentConverter()
    let result = try converter.convert(
        ConversionRequest(
            inputURL: inputURL, destination: .temporary, options: options,
            expectedSourceIdentity: arguments.expectedSourceIdentity),
        progress: progressHandler(arguments, input: inputURL), cancellation: cancellation,
        processTimeout: arguments.timeout
    )
    defer { try? FileManager.default.removeItem(at: result.outputDirectory) }
    try writeToStandardOutput(result, cancellation: cancellation)
}

private func readMarkdownBlock(_ file: FileHandle) throws -> Data? {
    // Foundation hält sonst die temporären NSData-Objekte bis zum Ende
    // der Kommandozeilenanwendung und damit den gesamten Text im Speicher.
    #if canImport(ObjectiveC)
    return try autoreleasepool { try file.read(upToCount: 256 * 1024) }
    #else
    return try file.read(upToCount: 256 * 1024)
    #endif
}

func writeToStandardOutput(_ result: ConversionResult, cancellation: ConversionCancellationToken) throws {
    try cancellation.checkCancellation()
    guard !result.isCollection else {
        throw CLIArgumentError.invalidConversionOption(
            "--stdout cannot represent a document collection. Choose an output folder or Textbundle to retain its documents and links."
        )
    }
    do {
        let file = try FileHandle(forReadingFrom: result.markdownFile)
        defer { try? file.close() }
        var pending = Data()
        while let block = try readMarkdownBlock(file), !block.isEmpty {
            try cancellation.checkCancellation()
            pending.append(block)
            // Die Windows-Konsole dekodiert jeden Aufruf einzeln. Das letzte
            // Zeichen kann unvollständig sein und geht in den nächsten Block.
            var end = pending.endIndex - 1
            while end > pending.startIndex && pending[end] & 0xC0 == 0x80
                && pending.endIndex - end < 4
            { end -= 1 }
            if end > pending.startIndex {
                try writeOutput(pending[..<end])
                pending = Data(pending[end...])
            }
        }
        try cancellation.checkCancellation()
        if !pending.isEmpty { try writeOutput(pending) }
    } catch let error as CLIOutputError {
        throw error
    } catch let error as ConversionError {
        throw error
    } catch {
        throw ConversionError.fileSystemFailure(error.localizedDescription)
    }
    for warning in result.warnings {
        writeWarning(warning)
    }
    if !result.assets.isEmpty {
        writeWarning(
            germanCLI
                ? "Nicht gespeicherte Bilder: \(result.assets.count). --stdout gibt nur Text aus."
                : "\(result.assets.count) image asset(s) were not written; --stdout emits text only.")
    }
}

/// Die Planung bleibt ohne Dateisystemänderung. Der gemeinsame Core-Batchplan
/// prüft alle Quellen, bevor er Root oder gespiegelte Elternordner anlegt.
func batchDestination(for input: EnumeratedInput, outputRoot: URL?, options: ConversionOptions)
    -> ConversionDestination
{
    guard let outputRoot else { return .adjacentToInput }
    let parent = input.relativeDirectory.reduce(outputRoot) {
        $0.appendingPathComponent($1, isDirectory: true)
    }
    return .directory(
        parent.appendingPathComponent(
            DocumentConverter.outputDirectoryName(for: input.url, layout: options.outputLayout)))
}

func convertBatch(
    _ inputs: [EnumeratedInput], protecting sources: [URL], arguments: ParsedArguments,
    options: ConversionOptions,
    cancellation: ConversionCancellationToken
) throws -> CLIExitCode {
    var requests = inputs.map {
        ConversionRequest(
            inputURL: $0.url,
            destination: batchDestination(for: $0, outputRoot: arguments.outputURL, options: options),
            options: options)
    }
    if arguments.plan || arguments.renameConflicts {
        let plan = try BatchPreflight(
            requests, outputRoots: arguments.outputURL.map { [$0] } ?? [],
            protecting: sources, inspect: arguments.plan, cancellation: cancellation,
            processTimeout: arguments.timeout)
        if arguments.plan {
            try writeJSON(JSONBatchPlan(results: plan.entries.map(JSONBatchPlan.Entry.init)))
            return .success
        }
        requests = plan.entries.map { $0.resolved(rename: true) }
    }
    let jobs = arguments.automaticJobs ? BatchPreflight.parallelism(for: requests) : arguments.jobs
    let handler: BatchConversionProgressHandler?
    if arguments.progress {
        let output = BatchProgressOutput()
        handler = { event in
            let value = event.documentProgress
            let detail = conversionProgressDetail(value)
            output.write(
                "Progress: \(event.inputURL.lastPathComponent): \(value?.phase.rawValue ?? "batch")\(detail); "
                    + "files \(event.completed)/\(event.total), running \(event.running.count)\n",
                sequence: event.sequence
            )
        }
    } else {
        handler = nil
    }
    let results = try BatchConverter().convert(
        requests, jobs: jobs,
        outputRoots: arguments.outputURL.map { [$0] } ?? [], protecting: sources, cancellation: cancellation,
        processTimeout: arguments.timeout, progress: handler)
    var entries: [JSONBatchEntry] = []
    var firstFailure: CLIExitCode?
    var failures = 0
    for item in results {
        switch item.outcome {
        case .success(let result):
            if arguments.json {
                entries.append(.success(result))
            } else {
                try writeOutputLine(result.outputDirectory.path)
                for warning in result.warnings {
                    writeWarning("\(item.inputURL.lastPathComponent): \(diagnosticText(warning))")
                }
            }
        case .failure(let error):
            failures += 1
            if firstFailure == nil { firstFailure = exitCode(for: error) }
            if arguments.json {
                entries.append(.failure(item.inputURL, error))
            } else {
                writeError("\(item.inputURL.path): \(diagnosticText(error, german: germanCLI))")
            }
        }
    }
    if arguments.json {
        try writeJSON(JSONBatchResponse(ok: failures == 0, version: ProductInfo.version, results: entries))
    } else if failures > 0 {
        writeError(
            germanCLI
                ? "\(failures) von \(inputs.count) Eingaben fehlgeschlagen."
                : "\(failures) of \(inputs.count) inputs failed.")
    }
    return cancellation.isCancelled ? .cancelled : firstFailure ?? .success
}

private final class BatchProgressOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var lastSequence = 0

    // Der Batch ruft Fortschrittshandler außerhalb seiner Sperre auf.
    // Reihenfolgeprüfung und Ausgabe müssen daher hier zusammenbleiben.
    func write(_ message: String, sequence: Int) {
        lock.withLock {
            guard sequence > lastSequence else { return }
            lastSequence = sequence
            writeDiagnostic(message)
        }
    }
}

private func conversionProgressDetail(_ value: ConversionProgress?) -> String {
    guard let value, let unit = value.unit, let completed = value.completed else { return "" }
    return " \(unit.rawValue) \(completed)" + (value.total.map { "/\($0)" } ?? "")
}

func progressHandler(_ arguments: ParsedArguments, input: URL) -> ConversionProgressHandler? {
    guard arguments.progress else { return nil }
    return { value in
        let detail = conversionProgressDetail(value)
        writeDiagnostic("Progress: \(input.lastPathComponent): \(value.phase.rawValue)\(detail)\n")
    }
}

private struct JSONBatchPlan: Encodable {
    let ok = true
    let version = ProductInfo.version
    let results: [Entry]
    struct Entry: Encodable {
        let input: String
        let enumeratedInput: String?
        let inputID: String
        let outputDirectory: String
        let format: String
        let missingTools: [String]
        let conflict: Bool
        let suggestedOutputDirectory: String?
        init(_ value: BatchPreflight.Entry) {
            let url = value.request.inputURL
            input = canonicalPath(url)
            inputID = EnumeratedInput.planInputID(url, resolvedTarget: input)
            #if os(Windows)
            enumeratedInput = nil  // reportedPath behält unter Windows den aufgezählten Pfad.
            #else
            enumeratedInput = input.utf8.elementsEqual(url.path.utf8) ? nil : url.path
            #endif
            outputDirectory = canonicalPath(value.destination)
            format = value.format?.rawValue ?? "unknown"
            missingTools = value.missingTools.map(\.rawValue)
            conflict = value.conflict
            suggestedOutputDirectory = value.alternative.map(canonicalPath)
        }
    }
}
