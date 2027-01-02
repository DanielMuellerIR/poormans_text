import Foundation
import Dispatch
#if os(Windows)
import WinSDK
import ucrt
#elseif os(Linux)
import Glibc
#else
import Darwin
#endif
import PoorMansTextCore

#if os(Linux)
// Der Prozesswächter besitzt die Eingabepipe. GTK kann die Pause stattdessen
// über eine leere Datei in seinem privaten Auftragsverzeichnis steuern.
private let cancellation: ConversionCancellationToken = {
    guard let path = ProcessInfo.processInfo.environment["PMT_BATCH_PAUSE_FILE"],
        path.hasPrefix("/")
    else { return ConversionCancellationToken() }
    return ConversionCancellationToken(batchPause: { FileManager.default.fileExists(atPath: path) })
}()
#else
private let cancellation = ConversionCancellationToken()
#endif
#if os(Windows)
// Die Desktop-App hält die Eingabepipe bis zum Abbruch offen. Normale
// Konsolenaufrufe sollen bei umgeleiteter/geschlossener Eingabe weiterlaufen.
private func installCancellation(_ token: ConversionCancellationToken) {
    if ProcessInfo.processInfo.environment["PMT_CANCEL_ON_STDIN_EOF"] == "1" {
        DispatchQueue.global(qos: .userInitiated).async {
            let input = FileHandle.standardInput
            // Nur die WPF-App hält diese Pipe offen. EOF bleibt der Abbruch,
            // P und R steuern die Freigabe des jeweils nächsten Dokuments.
            while let chunk = try? input.read(upToCount: 1), let command = chunk.first {
                switch command {
                case 80: token.setBatchPaused(true)
                case 82: token.setBatchPaused(false)
                default: continue
                }
            }
            token.cancel()
        }
    }
    SetConsoleCtrlHandler(
        { event in
            if event == CTRL_C_EVENT || event == CTRL_BREAK_EVENT {
                cancellation.cancel()
                return true
            }
            return false
        }, true)
}
#else
// Dispatch verarbeitet Signale abseits des blockierten Hauptthreads. Im
// Signalhandler selbst laufen keine Swift-Allokationen oder Dateizugriffe.
private let signalSources: [DispatchSourceSignal] = [SIGINT, SIGTERM].map { number in
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
    let token = cancellation
    source.setEventHandler { @Sendable in token.cancel() }
    source.resume()
    return source
}
#endif
private var parsedArguments = ParsedArguments()
private let rawArguments = Array(CommandLine.arguments.dropFirst())
private let isReceiptExtraction = rawArguments.first == "extract"
#if os(Linux) || os(Windows)
private let receiptEditorArguments =
    rawArguments.first == "--json" ? rawArguments.dropFirst() : rawArguments[...]
private let isReceiptEditor = receiptEditorArguments.first == "receipt-editor"
#endif

do {
    #if os(Windows)
    installCancellation(cancellation)
    #else
    // Ein gefangenes SIGPIPE lässt write() mit EPIPE zurückkehren.
    // Bei exec beginnt ein Kind wieder mit der Standardbehandlung.
    signal(SIGPIPE) { _ in }
    _ = signalSources
    #endif
    // Der wertbewusste Vorabscan legt den Ausgabemodus fest, bevor der Parser
    // an einem früheren Argument scheitern kann.
    parsedArguments.json = requestsJSONOutput(rawArguments)
    #if os(Linux)
    // CommandLine.arguments würde ungültige UTF-8-Bytes bereits ersetzen.
    for index in 1..<Int(CommandLine.argc) {
        guard let value = CommandLine.unsafeArgv[index], String(validatingCString: value) != nil else {
            throw CLIArgumentError.invalidConversionOption(
                "Paths and arguments must contain valid UTF-8 bytes.")
        }
    }
    #endif
    #if os(Windows) || os(macOS)
    if try handlePreviewCommand(rawArguments, cancellation: cancellation) {
        exit(CLIExitCode.success.rawValue)
    }
    #endif
    if isReceiptExtraction {
        exit(try runReceiptExtraction(rawArguments.dropFirst(), cancellation: cancellation))
    }
    #if os(Linux) || os(Windows)
    if isReceiptEditor {
        exit(try runReceiptEditor(receiptEditorArguments.dropFirst(), cancellation: cancellation))
    }
    #endif
    try parseArguments(rawArguments, into: &parsedArguments)

    if parsedArguments.showHelp {
        try writeOutputLine(usage)
        exit(CLIExitCode.success.rawValue)
    }

    if parsedArguments.showVersion {
        try writeOutputLine("\(ProductInfo.name) \(ProductInfo.version)")
        exit(CLIExitCode.success.rawValue)
    }

    try parsedArguments.validateBatchAndLiteralInput()

    if parsedArguments.retryInputsURL != nil {
        let inputs = parsedArguments.inputURLs
        guard !inputs.isEmpty, inputs.count > 1 || InputEnumerator().isSearchableDirectory(inputs[0]),
            !parsedArguments.writeToStandardOutput, !parsedArguments.listFormats, !parsedArguments.listPages,
            !parsedArguments.listSheets, !parsedArguments.listSlides, !parsedArguments.listChapters,
            parsedArguments.sourcePreview == nil, parsedArguments.expectedSourceURL == nil
        else { throw CLIArgumentError.invalidConversionOption("--retry-inputs requires a batch conversion.") }
    }

    if parsedArguments.expectedSourceURL != nil {
        let binding =
            parsedArguments.saveProfileName != nil && parsedArguments.profileSource != nil
            && parsedArguments.inputURLs.isEmpty
        let single =
            parsedArguments.inputURLs.count == 1
            && !InputEnumerator().isSearchableDirectory(parsedArguments.inputURLs[0])
        guard binding || single, !parsedArguments.listFormats,
            !parsedArguments.listPages, !parsedArguments.listSheets, !parsedArguments.listSlides,
            !parsedArguments.listChapters, parsedArguments.sourcePreview == nil
        else {
            throw CLIArgumentError.invalidConversionOption(
                "--expected-source requires one input or a profile source.")
        }
    }

    if let selection = parsedArguments.sourcePreview {
        let arguments = parsedArguments
        guard arguments.json, arguments.inputURLs.count == 1, arguments.outputURL == nil,
            arguments.profileExplicit.isEmpty, !arguments.usesProfiles,
            arguments.epubChapters == nil, arguments.presentationSelection == nil,
            !arguments.listFormats, !arguments.listPages, !arguments.listSheets, !arguments.listSlides,
            !arguments.listChapters,
            !arguments.setsSpreadsheetSelection, !arguments.setsSpreadsheetRendering,
            !arguments.setsImageTextRecognition,
            !arguments.setsPDFOptions, !arguments.setsDOCXChangeMode, !arguments.setsJobs,
            arguments.pandocURL == nil,
            !arguments.writeToStandardOutput, !arguments.frontmatter, !arguments.sourceMapping,
            !arguments.conversionReport, !arguments.progress, arguments.outputLayout == .markdownFolder
        else {
            throw CLIArgumentError.invalidConversionOption(
                "a source preview requires --json and one source, without output, profile or conversion options"
            )
        }
        let preview = try DocumentConverter().renderSourcePreview(
            arguments.inputURLs[0], selection: selection,
            cancellation: cancellation, processTimeout: arguments.timeout)
        try writeJSON(JSONSourcePreview(preview: preview))
        exit(CLIExitCode.success.rawValue)
    }

    if try prepareProfiles(&parsedArguments, cancellation: cancellation) {
        exit(CLIExitCode.success.rawValue)
    }
    if let expected = parsedArguments.expectedSourceURL {
        let identity = try ConversionSourceIdentity.readSnapshot(at: expected)
        if let bound = parsedArguments.expectedSourceIdentity, bound != identity {
            throw CLIArgumentError.invalidConversionOption(
                "Profile and selection refer to different documents.")
        }
        parsedArguments.expectedSourceIdentity = identity
    }
    let arguments = parsedArguments

    if arguments.listFormats {
        guard arguments.profileExplicit.subtracting([.pandocExecutable]).isEmpty, arguments.inputURLs.isEmpty,
            arguments.outputURL == nil,
            !arguments.listPages, !arguments.listSheets, !arguments.listSlides, !arguments.listChapters,
            arguments.epubChapters == nil, arguments.presentationSelection == nil,
            !arguments.setsSpreadsheetSelection, !arguments.setsJobs, !arguments.setsPDFOptions,
            !arguments.setsDOCXChangeMode, !arguments.setsSpreadsheetRendering,
            !arguments.setsImageTextRecognition,
            !arguments.writeToStandardOutput, !arguments.frontmatter, !arguments.sourceMapping,
            !arguments.conversionReport,
            arguments.outputLayout == .markdownFolder, !arguments.progress, arguments.timeout == nil
        else {
            throw CLIArgumentError.formatsTakesNoInput
        }
        try writeFormats(formatCatalog(pandocURL: arguments.pandocURL), json: arguments.json)
        exit(CLIExitCode.success.rawValue)
    }

    guard let firstInputURL = arguments.inputURLs.first else {
        throw CLIArgumentError.missingValue("INPUT")
    }
    if arguments.sourceMapping && !arguments.json && !arguments.conversionReport {
        throw CLIArgumentError.invalidConversionOption("--source-map requires --json or --report.")
    }

    if arguments.listPages || arguments.listSheets || arguments.listSlides || arguments.listChapters {
        guard arguments.profileExplicit.isEmpty,
            [arguments.listPages, arguments.listSheets, arguments.listSlides, arguments.listChapters].filter({
                $0
            }).count == 1,
            arguments.epubChapters == nil, arguments.presentationSelection == nil,
            arguments.inputURLs.count == 1, arguments.outputURL == nil, !arguments.writeToStandardOutput,
            !arguments.setsSpreadsheetSelection, !arguments.setsSpreadsheetRendering,
            !arguments.setsImageTextRecognition,
            !arguments.setsPDFOptions, !arguments.setsDOCXChangeMode, !arguments.setsJobs,
            arguments.pandocURL == nil,
            !arguments.frontmatter, !arguments.sourceMapping, !arguments.conversionReport,
            !arguments.progress, arguments.outputLayout == .markdownFolder
        else {
            throw CLIArgumentError.invalidConversionOption(
                "a content overview requires one matching document and cannot be combined with conversion options"
            )
        }
        if arguments.listPages {
            let summary = try DocumentConverter().inspectPDFContents(
                firstInputURL, cancellation: cancellation, processTimeout: arguments.timeout)
            if arguments.json {
                try writeJSON(PDFOverviewResponse(pdf: summary))
            } else {
                try writeOutputLine("Pages: \(summary.pageCount)")
                for page in summary.pages { try writeOutputLine("\(page.number)\t\(page.label ?? "")") }
            }
        } else if arguments.listChapters {
            let summary = try DocumentConverter().inspectEPUBContents(
                arguments.inputURLs[0], cancellation: cancellation, processTimeout: arguments.timeout)
            if arguments.json {
                try writeJSON(summary)
            } else {
                for chapter in summary.chapters {
                    try writeOutputLine(
                        "\(chapter.number)\t\(chapter.isLinear ? "primary" : "auxiliary")\t\(chapter.isReadable ? "XHTML" : "unavailable")\t\(chapter.title ?? chapter.path)"
                    )
                }
                if summary.chaptersTruncated {
                    writeDiagnostic(
                        "Chapter overview limited to the first \(summary.chapters.count) of \(summary.chapterCount) chapters.\n"
                    )
                }
                for warning in summary.diagnostics { writeWarning(warning.message) }
            }
        } else if arguments.listSlides {
            let summary = try DocumentConverter().inspectPresentationContents(
                arguments.inputURLs[0], cancellation: cancellation, processTimeout: arguments.timeout)
            if arguments.json {
                try writeJSON(summary)
            } else {
                for slide in summary.slides {
                    try writeOutputLine(
                        "\(slide.number)\t\(slide.hasNotes ? "notes" : "no notes")\t\(slide.title ?? "")")
                }
                if summary.slidesTruncated {
                    writeDiagnostic(
                        "Slide overview limited to the first \(summary.slides.count) of \(summary.slideCount) slides.\n"
                    )
                }
            }
        } else {
            let summary = try DocumentConverter().inspectSpreadsheetContents(
                arguments.inputURLs[0], cancellation: cancellation, processTimeout: arguments.timeout)
            if arguments.json {
                try writeJSON(summary)
            } else {
                for sheet in summary.sheets {
                    try writeOutputLine(
                        "\(sheet.index)\t\(sheet.visibility.rawValue)\t\(sheet.isReadable ? "worksheet" : "unsupported")\t\(sheet.name)"
                    )
                }
            }
        }
        exit(0)
    }
    let options = try arguments.conversionOptions
    let enumerator = InputEnumerator()

    if arguments.writeToStandardOutput {
        if arguments.sourceMapping || arguments.conversionReport {
            throw CLIArgumentError.standardOutputConflict(
                "cannot be combined with --source-map or --report",
                german: "kann nicht mit --source-map oder --report kombiniert werden.")
        }
        if arguments.json {
            throw CLIArgumentError.standardOutputConflict(
                "cannot be combined with --json",
                german: "kann nicht mit --json kombiniert werden.")
        }
        if arguments.outputURL != nil {
            throw CLIArgumentError.standardOutputConflict(
                "cannot be combined with --output",
                german: "kann nicht mit --output kombiniert werden.")
        }
        if arguments.outputLayout == .textbundle {
            throw CLIArgumentError.standardOutputConflict(
                "cannot be combined with --textbundle",
                german: "kann nicht mit --textbundle kombiniert werden.")
        }
        // Wie im Katalogmodus: Eine wirkungslose Angabe ist ein Aufruffehler,
        // kein stilles Schlucken.
        if arguments.setsJobs {
            throw CLIArgumentError.standardOutputConflict(
                "cannot be combined with --jobs",
                german: "kann nicht mit --jobs kombiniert werden.")
        }
        if arguments.inputURLs.count > 1 || enumerator.isSearchableDirectory(firstInputURL) {
            throw CLIArgumentError.standardOutputConflict(
                "takes exactly one document, not several or a folder",
                german: "erwartet genau ein Dokument. Mehrere Dokumente und Ordner sind nicht zulässig.")
        }
        try convertToStandardOutput(
            firstInputURL, options: options, arguments: arguments, cancellation: cancellation)
        exit(CLIExitCode.success.rawValue)
    }

    // Genau eine Eingabe, die kein durchsuchbarer Ordner ist, bleibt der
    // bisherige Einzelweg mit unveränderter Antwort — darauf verlässt sich
    // Fastra. Alles andere ist ein Mehrfachlauf mit Listenantwort.
    if arguments.inputURLs.count > 1 || enumerator.isSearchableDirectory(firstInputURL) {
        let inputs = try enumerator.enumerate(arguments.inputURLs, cancellation: cancellation)
        let selected = try arguments.retryInputsURL.map {
            try EnumeratedInput.retrySubset(inputs, matching: $0)
        }
        exit(
            try convertBatch(
                selected ?? inputs, protecting: selected == nil ? [] : inputs.map(\.url),
                arguments: arguments, options: options, cancellation: cancellation
            )
            .rawValue)
    }

    let destination =
        arguments.outputURL.map(ConversionDestination.directory)
        ?? .adjacentToInput
    let converter = arguments.literalText ? DocumentConverter.literalText : DocumentConverter()
    let result = try converter.convert(
        ConversionRequest(
            inputURL: firstInputURL,
            destination: destination,
            options: options, expectedSourceIdentity: arguments.expectedSourceIdentity
        ),
        progress: progressHandler(arguments, input: firstInputURL), cancellation: cancellation,
        processTimeout: arguments.timeout
    )

    if arguments.json {
        try writeJSON(JSONResponse.success(result))
    } else {
        try writeOutputLine(result.outputDirectory.path)
        for warning in result.warnings {
            writeWarning(warning)
        }
    }

    exit(CLIExitCode.success.rawValue)
} catch let error as CLIOutputError {
    writeError(error.localizedDescription)
    exit(CLIExitCode.inputOutput.rawValue)
} catch {
    do {
        #if os(Linux) || os(Windows)
        if isReceiptEditor {
            exit(try writeReceiptCLIError(error, cancellation: cancellation))
        }
        #endif
        if isReceiptExtraction {
            exit(try writeReceiptCLIError(error, cancellation: cancellation))
        }
        // Der Vorabscan kennt den Ausgabemodus auch bei einem Parserfehler.
        if parsedArguments.json {
            try writeJSON(JSONResponse.failure(error))
        } else {
            writeError(diagnosticText(error, german: germanCLI))
            if error is CLIArgumentError {
                writeDiagnostic("\n\(usage)\n")
            }
        }
        exit(exitCode(for: error).rawValue)
    } catch {
        writeError(error.localizedDescription)
        exit(error is CLIOutputError ? CLIExitCode.inputOutput.rawValue : CLIExitCode.software.rawValue)
    }
}
