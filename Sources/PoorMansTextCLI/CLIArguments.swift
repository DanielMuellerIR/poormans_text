import Foundation
import PoorMansTextCore

struct ParsedArguments {
    var profileName: String?
    var saveProfileName: String?
    var showProfileName: String?
    var deleteProfileName: String?
    var expectedProfileURL: URL?
    var replaceProfileURL: URL?
    var listPages = false
    var importProfileURL: URL?
    var exportProfileURL: URL?
    var profileDirectory: URL?
    var profileSource: URL?
    var listProfiles = false
    var allowLocalProfile = false
    var clearProfileSelection = false
    var profileExplicit = Set<ConversionProfileOptionKey>()
    var expectedSourceURL: URL?
    var retryInputsURL: URL?
    var expectedSourceIdentity: ConversionSourceIdentity?
    var presentationIncludeNotes = true
    var presentationNotesOnly = false
    var inputURLs = [URL]()
    var outputURL: URL?
    var pandocURL: URL?
    var pdfOptions = ConversionOptions()
    var setsPDFOptions = false
    var docxChangeMode: DOCXChangeMode = .accept
    var setsDOCXChangeMode = false
    var json = false
    var progress = false
    var timeout: TimeInterval?
    var literalText = false
    var plan = false
    var renameConflicts = false
    var automaticJobs = false
    var jobs = 1
    var setsJobs = false
    var showHelp = false
    var showVersion = false
    var listFormats = false
    var sourcePreview: SourcePreviewSelection?
    var listChapters = false
    var epubChapters: IndexSelection?
    var listSlides = false
    var presentationSelection: PresentationSelection?
    var listSheets = false
    var sheetSelection: SpreadsheetSheetSelection = .all
    var cellRanges: [SpreadsheetCellRange] = []
    var setsSheetSelection = false
    var setsSpreadsheetSelection: Bool { setsSheetSelection || !cellRanges.isEmpty }
    var spreadsheetRendering: SpreadsheetRendering = .markdownTable
    var imageTextRecognition: ImageTextRecognition = .enabled
    var writeToStandardOutput = false
    var frontmatter = false
    var sourceMapping = false
    var conversionReport = false
    var outputLayout: OutputLayout = .markdownFolder
    /// Wurde `--spreadsheet-format` wirklich angegeben? Der Standardwert allein
    /// verrät das nicht, im Katalogmodus ist aber genau die Angabe der Fehler.
    var setsSpreadsheetRendering = false
    /// Wie bei Tabellen ist die explizite Angabe im Katalogmodus ein Fehler.
    var setsImageTextRecognition = false

    func validateBatchAndLiteralInput() throws {
        if self.literalText {
            guard self.inputURLs.count == 1, let file = self.inputURLs.first,
                file.pathExtension.lowercased() == "txt", !InputEnumerator().isSearchableDirectory(file),
                !self.listFormats, !self.listProfiles, !self.listPages, !self.listSlides, !self.listChapters,
                !self.listSheets, self.sourcePreview == nil, !self.plan, !self.renameConflicts,
                self.retryInputsURL == nil,
                self.showProfileName == nil, self.importProfileURL == nil, self.exportProfileURL == nil,
                self.deleteProfileName == nil, self.saveProfileName == nil, self.replaceProfileURL == nil
            else {
                throw CLIArgumentError.invalidConversionOption(
                    "--literal-text requires a single UTF-8 .txt input.",
                    german: "--literal-text erwartet eine einzelne UTF-8-Datei mit der Endung .txt.")
            }
        }

        if self.plan || self.renameConflicts {
            guard let first = self.inputURLs.first,
                self.inputURLs.count > 1 || InputEnumerator().isSearchableDirectory(first),
                !self.writeToStandardOutput, !self.listFormats, !self.listProfiles, !self.listPages,
                !self.listSlides,
                !self.listChapters, !self.listSheets, self.sourcePreview == nil, self.showProfileName == nil,
                self.importProfileURL == nil, self.exportProfileURL == nil, self.deleteProfileName == nil,
                self.saveProfileName == nil, self.replaceProfileURL == nil,
                !self.plan || (self.json && !self.renameConflicts)
            else {
                throw CLIArgumentError.invalidConversionOption(
                    "Use --plan --json or --rename-conflicts with multiple inputs or a folder.",
                    german:
                        "Verwende --plan --json oder --rename-conflicts mit mehreren Eingaben oder einem Ordner."
                )
            }
        }
    }
}

#if os(Windows)
private let ocrMethodHelp = "Local OCR method (structured requires a compatible runtime)."
#elseif os(Linux)
private let ocrMethodHelp =
    "Local OCR method (Linux structured: separately verified local model runtime required)."
#else
private let ocrMethodHelp = "Local OCR method (structured: macOS 26+, with fallback)."
#endif

let usage =
    germanCLI
    ? germanUsage
    : """
    Usage: poormans-text [options] INPUT [INPUT ...]
           poormans-text --formats [--json] [--pandoc PATH]
           poormans-text extract --mask FILE [--output-dir DIRECTORY] [--format json] INPUT [INPUT ...]

    Convert documents, spreadsheets, presentations, notebooks, mail archives, ENEX notes, PDFs, or images into new Markdown folders.

    Run poormans-text extract --help for receipt extraction options and exit codes.

    Options:
      -o, --output DIRECTORY  Set the new output directory.
          --retry-inputs FILE  Restrict a batch to a JSON array of absolute input paths.
          --profile NAME      Apply a saved profile; explicit options take precedence.
          --save-profile NAME Save options without converting an input.
          --show-profile NAME Return the complete profile as JSON.
          --replace-profile FILE  With --save-profile, require the previous profile from FILE.
          --delete-profile NAME --expected-profile FILE  Remove only an unchanged profile.
          --list-profiles     List profile names and scopes.
          --import-profile FILE  Import a versioned profile without overwriting names.
          --export-profile FILE  Export --profile NAME to a new file.
          --profiles-directory DIR  Use another local profile store.
          --profile-source FILE  Bind saved content selections to this exact document.
          --profile-local     Explicitly permit local targets in profile operations.
          --clear-profile-selection  Discard a chosen profile's bound content selection.
          --no-frontmatter, --markdown-folder, --no-source-map, --no-report
                              Explicitly disable profile output preferences.
          --no-pdf-remove-headers-footers, --no-pdf-dehyphenate
                              Explicitly disable profile PDF cleanup preferences.
          --pandoc PATH       Use a specific Pandoc executable.
          --formats           List the supported input formats instead of converting.
          --spreadsheet-format table|tsv
                              Render spreadsheets as a GFM table (default) or escaped TSV.
          --sheets all|visible|RANGES  Select source sheet indices, e.g. 1,3-5.
          --sheet-name NAME   Select an exact sheet name (repeatable; excludes --sheets).
          --cell-range A1:B8  Select a cell rectangle on each selected sheet (repeatable).
          --expected-source FILE  Check the input or profile source against a previously inspected identity.
          --list-pages        Inspect PDF page count, labels and dimensions.
          --list-sheets       Inspect sheet names, indices and visibility without output folders.
          --slides RANGES    Select source slides, e.g. 1,3-5 (PPTX/PPTM/POTX/ODP).
          --notes on|off     Include presentation notes (default: on).
          --default-notes on|off  Set the notes preference without restricting inputs to presentations.
          --list-slides      Inspect ordered slide titles and local notes references.
          --epub-chapters RANGES  Select EPUB spine entries, e.g. 1,3-5.
          --list-chapters     Inspect EPUB reading order and navigation without conversion.
          --docx-changes accept|reject|mark  Choose tracked DOCX text (default: accept); comments are retained.
          --image-ocr on|off  Add local OCR text for images (default) or preserve only the image asset.
          --preview-page N / --preview-frame N  Return one bounded passive source PNG as JSON (Linux and Windows; requires --json).
          --pdf-ocr auto|always|off  Choose local PDF OCR (default: auto).
          --pdf-pages RANGES  Select source pages, e.g. 1,3-5 (PDF inputs only).
          --ocr-method standard|structured  \(ocrMethodHelp)
          --ocr-language CODES Local OCR languages, e.g. de,en. Use --ocr-language= to reset.
          --pdf-layout auto|legacy  Reconstruct PDF structure or keep the previous extraction.
          --pdf-remove-headers-footers  Remove repeated text at page margins.
          --pdf-dehyphenate    Join conservative lowercase word breaks.
          --frontmatter       Start the Markdown with a YAML header (title, author, dates) from the source.
          --textbundle        Write INPUT.textbundle (text.md, assets/, info.json) instead of INPUT-markdown.
          --source-map        Include verified source-to-Markdown byte ranges (requires --json or --report).
          --report            Save conversion-report.json with source/output hashes, options and source mappings.
          --stdout            Print the Markdown to standard output instead of writing a folder.
          --progress          Report phases and page/sheet/slide/cell/message/note progress on stderr.
          --literal-text      Preserve one UTF-8 .txt file as literal text (up to 64 MiB).
          --plan --json       Inspect a batch and its proposed outputs without writing files.
          --rename-conflicts  Choose unused names for occupied batch destinations.
          --jobs auto         Choose concurrency based on file type, size and memory.
          --jobs 1..4         Convert up to four batch documents concurrently (default: 1); OCR stays serial.
          --timeout SECONDS   Limit each external tool process (positive seconds).
          --json              Write a machine-readable result to stdout.
      -h, --help              Show this help text.
      -V, --version           Show the product version.

    The default output directory is INPUT-markdown next to the source. Existing
    output directories are never overwritten. Exit codes follow sysexits values:
    64 usage, 65 invalid data, 66 missing input, 69 missing dependency,
    70 conversion failure, 73 output collision, 74 file-system failure,
    124 tool timeout, and 130 cancelled (SIGINT/SIGTERM).

    With several inputs, or with a folder as input, every document is converted in
    turn by default; --jobs 2 through 4 runs documents concurrently. Failures do not stop the others. A folder is searched recursively
    for supported file extensions; packages such as .rtfd count as one document,
    and hidden entries, symbolic links, and earlier *-markdown results are skipped.
    --output then names a parent directory that receives one INPUT-markdown folder
    per document, mirroring the folder structure. Results retain input order, and
    the first input reserves a colliding target. OCR runs one image at a time.
    --json reports a list under
    "results", and the exit code is that of the first failed input. Text mode prints
    one result path per line; a path that itself contains a line break spans two
    lines, so scripts that parse the output should use --json.

    --frontmatter reads title, author, subject, keywords, and dates from OOXML
    core properties, OpenDocument meta.xml, the RTF info group, the PDF
    information dictionary, the OPF of an EPUB, the title-info of a FictionBook,
    mail headers, ENEX note fields, or the HTML head; a source without any of them gets a warning instead of
    an empty header. --stdout converts exactly one document into a temporary place,
    prints its Markdown, and removes that place again; image assets are not kept and
    are reported on standard error. It cannot be combined with --json, --output,
    --textbundle, --jobs, several inputs, or a folder.

    MBOX and ENEX produce a complete collection folder: an overview, ordered documents,
    local assets and an optional report. --stdout cannot represent a collection.
    ENEX requires Pandoc, reads only local exports (up to 16 MiB), and never logs
    into Evernote or downloads resources. Internal note links need unique identities
    in the export; missing identities or resources produce diagnostics.

    --formats reports every format this build can read, its file extensions, whether
    it is a single file or a folder package, which external tools it needs, and
    whether those tools are installed right now. It never inspects a document, and
    a valid call always exits 0 — even when no format is currently available.
    Combining --formats with an input document, an output directory, or a
    conversion option such as --spreadsheet-format or --image-ocr is a usage error
    and exits 64.
    """

/// Optionen, die einen Wert erwarten — als nächstes Argument oder, bei langen
/// Optionen, als `--name=Wert`. Die Liste ist die einzige Stelle, die das
/// weiß: Parser und Vorabscan lesen sie beide, sonst könnten sie `--pandoc
/// --json` verschieden deuten.
let valueOptions: Set<String> = [
    "--profile", "--save-profile", "--import-profile", "--export-profile", "--profiles-directory",
    "--expected-source", "--retry-inputs", "--profile-source", "--show-profile", "--delete-profile",
    "--replace-profile", "--expected-profile",
    "-o", "--output", "--pandoc", "--timeout", "--jobs", "--spreadsheet-format",
    "--preview-page", "--preview-frame", "--docx-changes", "--image-ocr", "--ocr-method", "--pdf-ocr",
    "--pdf-layout", "--ocr-language", "--pdf-pages", "--sheets", "--sheet-name", "--cell-range", "--slides",
    "--notes", "--default-notes", "--epub-chapters",
]

/// Sagt VOR dem Parsen, ob `--json` als Option vorkommt, damit auch ein
/// Argumentfehler vor `--json` als JSON gemeldet wird. Vorher galt nur das
/// bereits gelesene `--json`; ein Wrapper, der es anhängt, bekam bei einem
/// Fehler Text. Der Scan ist wertbewusst: Nach
/// einer Option mit Wert wird das nächste Argument übersprungen, sodass
/// `--pandoc --json` ein Werkzeugpfad bleibt; nach `--` sind alle Argumente
/// Eingaben.
func requestsJSONOutput(_ rawArguments: [String]) -> Bool {
    var index = 0
    while index < rawArguments.count {
        let argument = rawArguments[index]
        if argument == "--" { return false }
        if argument == "--json" { return true }
        if valueOptions.contains(argument) { index += 1 }
        index += 1
    }
    return false
}

func parseArguments(
    _ rawArguments: [String],
    into parsed: inout ParsedArguments
) throws {
    var index = 0
    var optionsEnded = false

    while index < rawArguments.count {
        let argument = rawArguments[index]
        index += 1

        if optionsEnded || !argument.hasPrefix("-") {
            parsed.inputURLs.append(try fileURL(argument, option: "an input"))
            continue
        }
        if argument == "--" {
            optionsEnded = true
            continue
        }

        // `--name=Wert` nur bei langen Optionen trennen; `-o=x` bleibt eine
        // unbekannte Option, wie bisher.
        var name = argument
        var inlineValue: String?
        if argument.hasPrefix("--"), let separator = argument.firstIndex(of: "=") {
            name = String(argument[..<separator])
            inlineValue = String(argument[argument.index(after: separator)...])
        }

        if valueOptions.contains(name) {
            let value: String
            if let inlineValue {
                value = inlineValue
            } else {
                guard index < rawArguments.count else { throw CLIArgumentError.missingValue(name) }
                value = rawArguments[index]
                index += 1
            }
            try apply(option: name, value: value, to: &parsed)
        } else {
            // Ein Schalter trägt keinen Wert: `--json=1` ist unbekannt.
            guard inlineValue == nil else { throw CLIArgumentError.unknownOption(argument) }
            try apply(flag: name, to: &parsed)
        }
    }
}

private func apply(flag: String, to parsed: inout ParsedArguments) throws {
    recordProfileOverride(flag, in: &parsed)
    switch flag {
    case "--list-profiles": parsed.listProfiles = true
    case "--profile-local": parsed.allowLocalProfile = true
    case "--clear-profile-selection": parsed.clearProfileSelection = true
    case "--no-frontmatter": parsed.frontmatter = false
    case "--markdown-folder": parsed.outputLayout = .markdownFolder
    case "--no-source-map": parsed.sourceMapping = false
    case "--no-report": parsed.conversionReport = false
    case "--no-pdf-remove-headers-footers":
        parsed.setsPDFOptions = true
        parsed.pdfOptions.pdfRemoveHeadersFooters = false
    case "--no-pdf-dehyphenate":
        parsed.setsPDFOptions = true
        parsed.pdfOptions.pdfDehyphenate = false
    case "-h", "--help": parsed.showHelp = true
    case "-V", "--version": parsed.showVersion = true
    case "--progress": parsed.progress = true
    case "--pdf-remove-headers-footers":
        parsed.setsPDFOptions = true
        parsed.pdfOptions.pdfRemoveHeadersFooters = true
    case "--pdf-dehyphenate":
        parsed.setsPDFOptions = true
        parsed.pdfOptions.pdfDehyphenate = true
    case "--json": parsed.json = true
    case "--formats": parsed.listFormats = true
    case "--literal-text": parsed.literalText = true
    case "--plan": parsed.plan = true
    case "--rename-conflicts": parsed.renameConflicts = true
    case "--list-pages": parsed.listPages = true
    case "--list-sheets": parsed.listSheets = true
    case "--list-slides": parsed.listSlides = true
    case "--list-chapters": parsed.listChapters = true
    case "--stdout": parsed.writeToStandardOutput = true
    case "--frontmatter": parsed.frontmatter = true
    case "--textbundle": parsed.outputLayout = .textbundle
    case "--source-map": parsed.sourceMapping = true
    case "--report": parsed.conversionReport = true
    default: throw CLIArgumentError.unknownOption(flag)
    }
}

private func apply(option: String, value: String, to parsed: inout ParsedArguments) throws {
    recordProfileOverride(option, in: &parsed)
    switch option {
    case "--profile": parsed.profileName = value
    case "--save-profile": parsed.saveProfileName = value
    case "--show-profile": parsed.showProfileName = value
    case "--delete-profile": parsed.deleteProfileName = value
    case "--expected-profile": parsed.expectedProfileURL = try fileURL(value, option: option)
    case "--replace-profile": parsed.replaceProfileURL = try fileURL(value, option: option)
    case "--import-profile": parsed.importProfileURL = try fileURL(value, option: option)
    case "--export-profile": parsed.exportProfileURL = try fileURL(value, option: option)
    case "--profiles-directory": parsed.profileDirectory = try fileURL(value, option: option)
    case "--expected-source": parsed.expectedSourceURL = try fileURL(value, option: option)
    case "--retry-inputs": parsed.retryInputsURL = try fileURL(value, option: option)
    case "--profile-source": parsed.profileSource = try fileURL(value, option: option)
    case "--timeout":
        guard let seconds = Double(value), seconds.isFinite, seconds > 0 else {
            throw CLIArgumentError.invalidConversionOption(
                "--timeout requires positive finite seconds",
                german: "--timeout erwartet eine positive, endliche Anzahl Sekunden."
            )
        }
        parsed.timeout = seconds
    case "--docx-changes":
        guard let mode = DOCXChangeMode(rawValue: value) else {
            throw CLIArgumentError.invalidConversionOption(
                "--docx-changes requires accept, reject, or mark",
                german: "--docx-changes erwartet accept, reject oder mark.")
        }
        parsed.docxChangeMode = mode
        parsed.setsDOCXChangeMode = true
    case "--preview-page", "--preview-frame":
        guard parsed.sourcePreview == nil, let index = Int(value), (1...1000).contains(index) else {
            throw CLIArgumentError.invalidConversionOption(
                "a source preview requires exactly one page or frame index between 1 and 1000",
                german: "Für die Vorschau ist genau eine Seiten- oder Bildnummer von 1 bis 1000 erforderlich."
            )
        }
        parsed.sourcePreview = option == "--preview-page" ? .page(index) : .frame(index)
    case "--pdf-ocr":
        parsed.setsPDFOptions = true
        guard let mode = PDFTextRecognition(rawValue: value) else {
            throw CLIArgumentError.invalidConversionOption(
                "--pdf-ocr requires auto, always, or off",
                german: "--pdf-ocr erwartet auto, always oder off.")
        }
        parsed.pdfOptions.pdfTextRecognition = mode
    case "--pdf-pages":
        parsed.setsPDFOptions = true
        do { parsed.pdfOptions.pdfPages = try IndexSelection(value) } catch {
            throw CLIArgumentError.invalidSelection(option: "--pdf-pages", value: value, cause: error)
        }
    case "--pdf-layout":
        parsed.setsPDFOptions = true
        guard let layout = PDFLayout(rawValue: value) else {
            throw CLIArgumentError.invalidConversionOption(
                "--pdf-layout requires auto or legacy",
                german: "--pdf-layout erwartet auto oder legacy.")
        }
        parsed.pdfOptions.pdfLayout = layout
    case "--ocr-method":
        guard let method = OCRMethod(rawValue: value) else {
            throw CLIArgumentError.invalidConversionOption(
                "--ocr-method requires standard or structured",
                german: "--ocr-method erwartet standard oder structured.")
        }
        parsed.pdfOptions.ocrMethod = method
        parsed.setsPDFOptions = true
    case "--ocr-language":
        parsed.setsPDFOptions = true
        do {
            parsed.pdfOptions.ocrLanguages =
                value.isEmpty
                ? []
                : try OCRLanguageSelection.resolve(
                    value.components(separatedBy: ","))
        } catch {
            throw CLIArgumentError.invalidConversionOption(
                error.localizedDescription,
                german:
                    "--ocr-language: Die Auswahl \(value) ist ungültig oder wird auf diesem System nicht unterstützt."
            )
        }
    case "--jobs":
        parsed.automaticJobs = value == "auto"
        if parsed.automaticJobs {
            parsed.setsJobs = true
            return
        }
        guard let jobs = Int(value), (1...4).contains(jobs) else {
            throw CLIArgumentError.invalidConversionOption(
                "--jobs requires an integer from 1 through 4",
                german: "--jobs erwartet eine ganze Zahl von 1 bis 4.")
        }
        parsed.jobs = jobs
        parsed.setsJobs = true
    case "--epub-chapters":
        do { parsed.epubChapters = try IndexSelection(value) } catch {
            throw CLIArgumentError.invalidSelection(option: "--epub-chapters", value: value, cause: error)
        }
    case "--slides":
        do {
            parsed.presentationSelection = PresentationSelection(
                slides: try IndexSelection(value),
                includeNotes: parsed.presentationIncludeNotes)
        } catch { throw CLIArgumentError.invalidSelection(option: "--slides", value: value, cause: error) }
    case "--notes", "--default-notes":
        guard ["on", "off"].contains(value) else {
            throw CLIArgumentError.invalidConversionOption(
                "\(option) requires on or off",
                german: "\(option) erwartet on oder off.")
        }
        parsed.presentationIncludeNotes = value == "on"
        if option == "--notes" { parsed.presentationNotesOnly = true }
        if parsed.presentationNotesOnly || parsed.presentationSelection != nil {
            parsed.presentationSelection = PresentationSelection(
                slides: parsed.presentationSelection?.slides, includeNotes: value == "on")
        }
    case "--sheets":
        guard !parsed.setsSheetSelection else {
            throw CLIArgumentError.invalidConversionOption(
                "--sheets cannot be repeated or combined with --sheet-name",
                german: "--sheets ist nur einmal zulässig und kann nicht mit --sheet-name kombiniert werden.")
        }
        do {
            parsed.sheetSelection =
                value == "all" ? .all : value == "visible" ? .visible : .indices(try IndexSelection(value))
        } catch { throw CLIArgumentError.invalidSelection(option: "--sheets", value: value, cause: error) }
        parsed.setsSheetSelection = true
    case "--sheet-name":
        guard !value.isEmpty, value.utf8.count <= 1_024 else {
            throw CLIArgumentError.invalidConversionOption(
                "--sheet-name requires 1 through 1024 UTF-8 bytes",
                german: "--sheet-name erwartet 1 bis 1024 UTF-8-Bytes.")
        }
        if parsed.setsSheetSelection {
            guard case .names(let names) = parsed.sheetSelection else {
                throw CLIArgumentError.invalidConversionOption(
                    "--sheet-name cannot be combined with --sheets",
                    german: "--sheet-name kann nicht mit --sheets kombiniert werden.")
            }
            guard names.count < 256 else {
                throw CLIArgumentError.invalidConversionOption(
                    "at most 256 sheet names may be selected",
                    german: "Es können höchstens 256 Blattnamen ausgewählt werden.")
            }
            parsed.sheetSelection = .names(names + [value])
        } else {
            parsed.sheetSelection = .names([value])
        }
        parsed.setsSheetSelection = true
    case "--cell-range":
        do {
            guard parsed.cellRanges.count < 64 else {
                throw CLIArgumentError.invalidConversionOption(
                    "at most 64 cell ranges may be selected",
                    german: "Es können höchstens 64 Zellbereiche ausgewählt werden.")
            }
            parsed.cellRanges.append(try SpreadsheetCellRange(value))
        } catch {
            throw CLIArgumentError.invalidSelection(option: "--cell-range", value: value, cause: error)
        }
    case "--spreadsheet-format":
        parsed.spreadsheetRendering = try spreadsheetRendering(value)
        parsed.setsSpreadsheetRendering = true
    case "--image-ocr":
        parsed.imageTextRecognition = try imageTextRecognition(value)
        parsed.setsImageTextRecognition = true
    case "-o", "--output":
        parsed.outputURL = try fileURL(value, option: "--output")
    case "--pandoc":
        parsed.pandocURL = try fileURL(value, option: "--pandoc")
    default:
        // `valueOptions` und dieser Switch müssen zusammenpassen; ein Test
        // prüft jede Option der Liste einmal durch.
        throw CLIArgumentError.unknownOption(option)
    }
}

/// Ein LEERER Pfad ist kein Pfad.
///
/// `URL(fileURLWithPath: "")` ergibt das Arbeitsverzeichnis. Damit wandelte
/// `poormans-text "$FILE"` mit leerer Variable den gesamten Arbeitsordner
/// rekursiv um, und `--output ""` schrieb kommentarlos dorthin — beides ohne
/// Rückfrage und ohne Fehler.
func fileURL(_ path: String, option: String) throws -> URL {
    guard !path.isEmpty else {
        throw CLIArgumentError.invalidConversionOption(
            "\(option) needs a path, but the value is empty",
            german: "\(option) erwartet einen Pfad. Der Wert ist leer.")
    }
    #if os(Windows)
    // Vor URL-Initialisierung und Verzeichniserkennung keine UNC-, Geräte-
    // oder laufwerksrelativen Pfade an Foundation weiterreichen.
    let normalized = path.replacingOccurrences(of: "\\", with: "/")
    guard !normalized.hasPrefix("//"),
        !normalized.contains(":")
            || normalized.range(of: #"^[a-zA-Z]:/[^:]*$"#, options: .regularExpression) != nil
    else {
        throw CLIArgumentError.invalidConversionOption(
            "\(option) requires a local file path",
            german: "\(option) erwartet einen lokalen Dateipfad.")
    }
    let base = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    return URL(fileURLWithPath: path, isDirectory: false, relativeTo: base).standardizedFileURL
    #else
    return fileURL(path)
    #endif
}

func fileURL(_ path: String) -> URL {
    URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
        .standardizedFileURL
}

func spreadsheetRendering(_ value: String) throws -> SpreadsheetRendering {
    switch value {
    case "table": .markdownTable
    case "tsv": .tabSeparated
    default: throw CLIArgumentError.invalidSpreadsheetFormat(value)
    }
}

func imageTextRecognition(_ value: String) throws -> ImageTextRecognition {
    switch value {
    case "on": .enabled
    case "off": .disabled
    default: throw CLIArgumentError.invalidImageOCROption(value)
    }
}

enum CLIArgumentError: LocalizedError {
    case invalidConversionOption(String, german: String? = nil)
    case invalidSelection(option: String, value: String, cause: Error)
    case missingValue(String)
    case unknownOption(String)
    case formatsTakesNoInput
    case standardOutputConflict(String, german: String)
    case invalidSpreadsheetFormat(String)
    case invalidImageOCROption(String)

    var errorDescription: String? {
        switch self {
        case .invalidConversionOption(let reason, _): reason
        case .invalidSelection(let option, _, let cause): "\(option): \(cause.localizedDescription)"
        case .missingValue(let option):
            "Missing value for \(option)."
        case .unknownOption(let option):
            "Unknown option: \(option)"
        case .formatsTakesNoInput:
            // Streng statt tolerant: Sonst bliebe unklar, ob der Aufruf gelistet
            // oder konvertiert hat — und ein Skript würde das erst am Ergebnis merken.
            // Dasselbe gilt für eine Umwandlungsoption: Sie wirkt im Katalogmodus
            // nicht und wäre still ein Tippfehler ohne Folgen.
            """
            --formats lists formats only; it takes no input document, output \
            directory, or conversion option.
            """
        case .standardOutputConflict(let reason, _):
            "--stdout \(reason)."
        case .invalidSpreadsheetFormat(let value):
            "Unknown spreadsheet format: \(value). Use table or tsv."
        case .invalidImageOCROption(let value):
            "Unknown image OCR option: \(value). Use on or off."
        }
    }

    var germanDescription: String {
        switch self {
        case .invalidConversionOption(let reason, let translated):
            translated ?? diagnosticText(reason, german: true)
        case .invalidSelection(let option, let value, _):
            option == "--cell-range"
                ? "\(option): Ungültiger Zellbereich \(value). Verwende eine Adresse oder einen Bereich wie B2:D8."
                : "\(option): Ungültige Auswahl \(value). Verwende positive Positionen oder Bereiche wie 1,3-5."
        case .missingValue(let option): "Fehlender Wert für \(option)."
        case .unknownOption(let option): "Unbekannte Option: \(option)"
        case .formatsTakesNoInput:
            "--formats erwartet keine Eingaben, Ausgabeordner oder Konvertierungsoptionen."
        case .standardOutputConflict(_, let translated):
            "--stdout " + translated
        case .invalidSpreadsheetFormat(let value):
            "Unbekanntes Tabellenformat: \(value). Verwende table oder tsv."
        case .invalidImageOCROption(let value):
            "Unbekannte Bild-OCR-Option: \(value). Verwende on oder off."
        }
    }

}

/// Baut die Katalogantwort. Ausgelagert, damit Text- und JSON-Ausgabe
/// garantiert denselben Katalog beschreiben.
