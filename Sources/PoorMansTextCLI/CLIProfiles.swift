import Foundation
import PoorMansTextCore

func recordProfileOverride(_ option: String, in parsed: inout ParsedArguments) {
    let keys: [String: ConversionProfileOptionKey] = [
        "--spreadsheet-format": .spreadsheetRendering, "--image-ocr": .imageTextRecognition,
        "--frontmatter": .frontmatter, "--no-frontmatter": .frontmatter,
        "--textbundle": .outputLayout, "--markdown-folder": .outputLayout,
        "--pdf-ocr": .pdfTextRecognition, "--ocr-language": .ocrLanguages, "--ocr-method": .ocrMethod,
        "--docx-changes": .docxChangeMode, "--pdf-layout": .pdfLayout,
        "--pdf-remove-headers-footers": .pdfRemoveHeadersFooters,
        "--no-pdf-remove-headers-footers": .pdfRemoveHeadersFooters,
        "--pdf-dehyphenate": .pdfDehyphenate, "--no-pdf-dehyphenate": .pdfDehyphenate,
        "--source-map": .sourceMapping, "--no-source-map": .sourceMapping,
        "--report": .conversionReport, "--no-report": .conversionReport,
        "--notes": .presentationIncludeNotes, "--default-notes": .presentationIncludeNotes,
        "--pandoc": .pandocExecutable,
        "--pdf-pages": .pdfPages, "--epub-chapters": .epubChapters, "--slides": .presentationSlides,
        "--sheets": .spreadsheetSheets, "--sheet-name": .spreadsheetSheets,
        "--cell-range": .spreadsheetRanges,
    ]
    if let key = keys[option] { parsed.profileExplicit.insert(key) }
}

extension ParsedArguments {
    var usesProfiles: Bool {
        profileName != nil || saveProfileName != nil || importProfileURL != nil || exportProfileURL != nil
            || profileDirectory != nil || profileSource != nil || listProfiles || allowLocalProfile
            || clearProfileSelection || showProfileName != nil || deleteProfileName != nil
            || expectedProfileURL != nil || replaceProfileURL != nil
    }
    var conversionOptions: ConversionOptions {
        get throws {
            .init(
                pandocExecutable: pandocURL, spreadsheetRendering: spreadsheetRendering,
                imageTextRecognition: imageTextRecognition, frontmatter: frontmatter,
                outputLayout: outputLayout,
                pdfTextRecognition: pdfOptions.pdfTextRecognition, ocrLanguages: pdfOptions.ocrLanguages,
                ocrMethod: pdfOptions.ocrMethod, docxChangeMode: docxChangeMode,
                pdfLayout: pdfOptions.pdfLayout,
                pdfRemoveHeadersFooters: pdfOptions.pdfRemoveHeadersFooters,
                pdfDehyphenate: pdfOptions.pdfDehyphenate,
                presentationIncludeNotes: presentationIncludeNotes,
                pdfPages: pdfOptions.pdfPages, epubChapters: epubChapters,
                presentationSelection: presentationSelection,
                spreadsheetSelection: setsSpreadsheetSelection
                    ? try SpreadsheetSelection(sheets: sheetSelection, ranges: cellRanges) : nil,
                sourceMapping: sourceMapping, conversionReport: conversionReport)
        }
    }
    mutating func applyProfileOptions(_ options: ConversionOptions) {
        pandocURL = options.pandocExecutable
        spreadsheetRendering = options.spreadsheetRendering
        imageTextRecognition = options.imageTextRecognition
        frontmatter = options.frontmatter
        outputLayout = options.outputLayout
        pdfOptions = options
        docxChangeMode = options.docxChangeMode
        presentationIncludeNotes = options.presentationIncludeNotes
        presentationSelection = options.presentationSelection
        if presentationNotesOnly, presentationSelection == nil {
            presentationSelection = .init(includeNotes: presentationIncludeNotes)
        }
        epubChapters = options.epubChapters
        sheetSelection = options.spreadsheetSelection?.sheets ?? .all
        cellRanges = options.spreadsheetSelection?.ranges ?? []
        setsSheetSelection = options.spreadsheetSelection != nil
        sourceMapping = options.sourceMapping
        conversionReport = options.conversionReport
    }
}

private struct CLIProfileSummary: Encodable {
    let name: String
    let scope: String
    init(_ profile: ConversionProfile) {
        name = profile.name
        scope = profile.scope
    }
}
private struct CLIProfileDetails: Encodable {
    let ok = true
    let version = ProductInfo.version
    let profile: ConversionProfile
}
private struct CLIProfileResponse: Encodable {
    let ok = true
    let version = ProductInfo.version
    let profiles: [CLIProfileSummary]
    let path: String?
}

/// Verwaltung schreibt ausschließlich Profile; Konvertierung bekommt danach
/// denselben aufgelösten Optionsstand wie die bestehenden CLI-Schalter.
func prepareProfiles(_ arguments: inout ParsedArguments, cancellation: ConversionCancellationToken? = nil)
    throws -> Bool
{
    guard arguments.usesProfiles else { return false }
    guard !arguments.listFormats, !arguments.listPages, !arguments.listSheets, !arguments.listSlides,
        !arguments.listChapters
    else {
        throw CLIArgumentError.invalidConversionOption(
            "Profile operations cannot be combined with format or content overviews.")
    }
    let managementCount = [
        arguments.saveProfileName != nil, arguments.importProfileURL != nil,
        arguments.exportProfileURL != nil, arguments.listProfiles,
        arguments.showProfileName != nil, arguments.deleteProfileName != nil,
    ].filter { $0 }.count
    guard arguments.deleteProfileName == nil || arguments.expectedProfileURL != nil,
        arguments.expectedProfileURL == nil || arguments.deleteProfileName != nil
            || arguments.profileName != nil,
        arguments.replaceProfileURL == nil || arguments.saveProfileName != nil
    else {
        throw CLIArgumentError.invalidConversionOption(
            "Use --delete-profile with --expected-profile, and --replace-profile only with --save-profile.")
    }
    guard managementCount <= 1 else {
        throw CLIArgumentError.invalidConversionOption("Choose one profile management operation.")
    }
    guard arguments.profileSource == nil || arguments.saveProfileName != nil else {
        throw CLIArgumentError.invalidConversionOption("--profile-source is only valid with --save-profile.")
    }
    guard !arguments.clearProfileSelection || arguments.profileName != nil else {
        throw CLIArgumentError.invalidConversionOption("--clear-profile-selection requires --profile.")
    }
    guard managementCount != 0 || arguments.profileName != nil else {
        throw CLIArgumentError.invalidConversionOption(
            "Profile modifiers require a profile selection or management operation.")
    }
    let store = ConversionProfileStore(
        directory: arguments.profileDirectory ?? ConversionProfileStore.defaultDirectory)
    if managementCount == 1 {
        guard arguments.inputURLs.isEmpty, !arguments.writeToStandardOutput, !arguments.progress,
            !arguments.setsJobs, arguments.timeout == nil
        else {
            throw CLIArgumentError.invalidConversionOption(
                "Profile management takes no INPUT, --stdout, --progress, --jobs or --timeout.")
        }
        if arguments.saveProfileName == nil {
            guard arguments.profileExplicit.isEmpty, arguments.outputURL == nil,
                arguments.profileSource == nil, !arguments.clearProfileSelection
            else {
                throw CLIArgumentError.invalidConversionOption(
                    "Import, export and listing cannot change conversion options.")
            }
        }
        if let name = arguments.showProfileName ?? arguments.deleteProfileName {
            guard arguments.profileName == nil, arguments.json else {
                throw CLIArgumentError.invalidConversionOption(
                    "Profile details and deletion require --json and cannot be combined with --profile.")
            }
            let profile = try store.load(named: name)
            try profile.requireLocalPermission(arguments.allowLocalProfile)
            if let url = arguments.expectedProfileURL {
                let expected = try ConversionProfileStore.readProfile(at: url)
                guard profile == expected else {
                    throw CLIArgumentError.invalidConversionOption(
                        "The saved profile changed. Reload it before deleting.")
                }
                try store.delete(expected)
                try writeJSON(CLIProfileResponse(profiles: [.init(profile)], path: nil))
            } else {
                try writeJSON(CLIProfileDetails(profile: profile))
            }
            return true
        }
        if arguments.listProfiles {
            guard arguments.profileName == nil, !arguments.allowLocalProfile else {
                throw CLIArgumentError.invalidConversionOption(
                    "Profile listing takes only --json and --profiles-directory.")
            }
            let profiles = try store.profiles().map(CLIProfileSummary.init)
            if arguments.json {
                try writeJSON(CLIProfileResponse(profiles: profiles, path: nil))
            } else {
                for profile in profiles { try writeOutputLine("\(profile.name)\t\(profile.scope)") }
            }
            return true
        }
        if let url = arguments.importProfileURL {
            guard arguments.profileName == nil else {
                throw CLIArgumentError.invalidConversionOption(
                    "--import-profile cannot be combined with --profile.")
            }
            let profile = try ConversionProfileStore.readProfile(at: url)
            try store.save(profile, allowLocalTargets: arguments.allowLocalProfile)
            if arguments.json {
                try writeJSON(CLIProfileResponse(profiles: [.init(profile)], path: nil))
            } else {
                try writeOutputLine(profile.name)
            }
            return true
        }
        if let url = arguments.exportProfileURL {
            guard let name = arguments.profileName else {
                throw CLIArgumentError.invalidConversionOption("--export-profile requires --profile NAME.")
            }
            let profile = try store.load(named: name)
            if let expected = arguments.expectedProfileURL,
                try ConversionProfileStore.readProfile(at: expected) != profile
            {
                throw CLIArgumentError.invalidConversionOption(
                    "The saved profile changed. Reload it before exporting.")
            }
            try ConversionProfileStore.export(
                profile, to: url, allowLocalTargets: arguments.allowLocalProfile)
            if arguments.json {
                try writeJSON(CLIProfileResponse(profiles: [.init(profile)], path: url.path))
            } else {
                try writeOutputLine(url.path)
            }
            return true
        }
    }
    let explicit = try arguments.conversionOptions
    var resolved = explicit, output = arguments.outputURL
    var preservedBinding: ConversionProfileDocumentBinding?
    if let name = arguments.profileName {
        let profile = try store.load(named: name)
        if let url = arguments.expectedProfileURL, try ConversionProfileStore.readProfile(at: url) != profile
        {
            throw CLIArgumentError.invalidConversionOption(
                "The saved profile changed. Reload it before applying it.")
        }
        let source = arguments.saveProfileName != nil ? arguments.profileSource : arguments.inputURLs.first
        if profile.documentBinding != nil, !arguments.clearProfileSelection, arguments.saveProfileName == nil
        {
            guard arguments.inputURLs.count == 1, let source, !InputEnumerator().isSearchableDirectory(source)
            else {
                throw CLIArgumentError.invalidConversionOption(
                    "A document-bound profile takes exactly one source file; clear its selection explicitly for batch conversion."
                )
            }
        }
        // Beim Aktualisieren und Duplizieren mit geprüftem Profilstand
        // bleibt die ursprüngliche Bindung samt Dokumentidentität erhalten.
        let updating = arguments.replaceProfileURL != nil && arguments.saveProfileName == profile.name
        let copying = arguments.expectedProfileURL != nil && arguments.saveProfileName != nil
        if updating || copying,
            arguments.profileSource == nil, !arguments.clearProfileSelection,
            arguments.profileExplicit.isDisjoint(with: [
                .pdfPages, .epubChapters, .presentationSlides, .spreadsheetSheets, .spreadsheetRanges,
            ])
        {
            preservedBinding = profile.documentBinding
        }
        let result = try profile.resolve(
            for: source, overriding: explicit, explicit: arguments.profileExplicit,
            discardBoundSelection: arguments.clearProfileSelection || preservedBinding != nil,
            allowLocalTargets: arguments.allowLocalProfile, cancellation: cancellation)
        resolved = result.options
        output = output ?? result.outputDirectory
        arguments.expectedSourceIdentity = result.expectedSourceIdentity
    }
    if let name = arguments.saveProfileName {
        var profile = try ConversionProfile(
            name: name, options: resolved, boundSource: arguments.profileSource,
            outputDirectory: output, allowLocalTargets: arguments.allowLocalProfile,
            cancellation: cancellation)
        if let preservedBinding { profile.documentBinding = preservedBinding }
        if let snapshot = arguments.expectedSourceURL {
            // Gegen genau die Bytes prüfen, an die das Profil gebunden wurde.
            // Ein erneutes Öffnen des Pfads könnte schon eine andere Datei lesen.
            let identity = try ConversionSourceIdentity.readSnapshot(at: snapshot)
            guard let binding = profile.documentBinding, identity.memberPath == nil,
                binding.sha256 == identity.sha256, binding.byteCount == identity.byteCount
            else {
                throw ConversionProfileError(
                    "The source changed after content selection. Read the document again.")
            }
        }
        if let previous = arguments.replaceProfileURL {
            let expected = try ConversionProfileStore.readProfile(at: previous)
            try expected.requireLocalPermission(arguments.allowLocalProfile)
            try store.update(profile, replacing: expected, allowLocalTargets: arguments.allowLocalProfile)
        } else {
            try store.save(profile, allowLocalTargets: arguments.allowLocalProfile)
        }
        if arguments.json {
            try writeJSON(CLIProfileResponse(profiles: [.init(profile)], path: nil))
        } else {
            try writeOutputLine(profile.name)
        }
        return true
    }
    arguments.applyProfileOptions(resolved)
    arguments.outputURL = output
    return false
}
