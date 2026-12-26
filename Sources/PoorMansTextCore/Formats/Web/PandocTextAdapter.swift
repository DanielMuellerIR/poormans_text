import Foundation
#if os(Linux) || os(Windows)
import FoundationXML
#endif

/// Formate, die Pandoc liest und die keinen eigenen nativen Leser brauchen:
/// HTML und Webarchive, EPUB sowie die Textformate LaTeX, DocBook, Org,
/// MediaWiki, Textile, reStructuredText und FictionBook.
///
/// Der Weg ist für alle gleich: geprüfte Kopie im Arbeitsordner, Pandoc im
/// Sandbox-Modus nach HTML, Bildverweise über `HTMLImageSourceResolver`
/// bereinigen, dann die gemeinsame HTML-Schlussstrecke. Entfernte Ressourcen
/// werden nie geladen; Pandocs `--sandbox` verhindert zusätzlich, dass etwa
/// `\input{}` in LaTeX fremde Dateien liest.
struct PandocTextAdapter: DocumentConversionAdapter {
    /// Ein Format mit Endungen, Pandoc-Leser und Erkennungsregel.
    struct Kind: Sendable {
        enum Detection: Sendable {
            /// Text mit dieser Endung genügt.
            case textWithExtension
            /// Die Endung UND eine Signatur im Dateikopf (kleingeschrieben).
            case textWithSignature([String])
            /// Die Signatur genügt auch ohne Endung.
            case signatureAlone([String])
            case epub
            case webArchive
            case fictionBook
        }

        let format: InputFormat
        let extensions: [String]
        let reader: String
        let detection: Detection
        let expectedWarnings: [ConversionWarning]
    }

    static let kinds: [Kind] = [
        Kind(
            format: .html, extensions: ["html", "htm", "xhtml"], reader: "html",
            detection: .signatureAlone(["<html", "<!doctype html", "<body", "<head"]),
            expectedWarnings: [.htmlStructureSimplified]),
        Kind(
            format: .webarchive, extensions: ["webarchive"], reader: "html",
            detection: .webArchive, expectedWarnings: [.htmlStructureSimplified]),
        Kind(
            format: .epub, extensions: ["epub"], reader: "epub",
            detection: .epub, expectedWarnings: [.epubFlattened]),
        Kind(
            format: .latex, extensions: ["tex", "latex"], reader: "latex",
            detection: .textWithSignature(["\\"]), expectedWarnings: [.latexSimplified]),
        // `.xml` steht bewusst nicht in den Endungen: Die Ordnersuche würde
        // sonst jede XML-Datei einsammeln. Eine `.xml`-Datei mit
        // DocBook-Namensraum wird trotzdem erkannt (siehe `inspectInput`).
        Kind(
            format: .docbook, extensions: ["dbk", "docbook"], reader: "docbook",
            detection: .textWithSignature(["docbook", "<book", "<article", "<chapter"]),
            expectedWarnings: []),
        Kind(
            format: .org, extensions: ["org"], reader: "org",
            detection: .textWithExtension, expectedWarnings: []),
        Kind(
            format: .mediawiki, extensions: ["wiki", "mediawiki"], reader: "mediawiki",
            detection: .textWithExtension, expectedWarnings: []),
        Kind(
            format: .textile, extensions: ["textile"], reader: "textile",
            detection: .textWithExtension, expectedWarnings: []),
        Kind(
            format: .rst, extensions: ["rst"], reader: "rst",
            detection: .textWithExtension, expectedWarnings: []),
        Kind(
            format: .fb2, extensions: ["fb2"], reader: "fb2",
            detection: .fictionBook, expectedWarnings: []),
    ]

    var supportedFormatDescriptors: [SupportedFormat] {
        Self.kinds.map {
            SupportedFormat(
                format: $0.format,
                fileExtensions: $0.extensions,
                containerKind: .file,
                requiredTools: [.pandoc]
            )
        }
    }

    private static let detectionPriority = 105
    static let maximumTextBytes = 64 * 1_024 * 1_024
    private static let inspectionBytes = 16_384

    func inspectInput(at inputURL: URL) throws -> AdapterInputDetection {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: inputURL.path, isDirectory: &isDirectory),
            !isDirectory.boolValue
        else {
            return .noMatch
        }
        let fileExtension = inputURL.pathExtension.lowercased()
        // HTML im Mailkörper ist keine eigenständige HTML-Quelle, auch bei defekten Mailheadern.
        if ["eml", "emlx", "msg"].contains(fileExtension) { return .noMatch }
        let byExtension = Self.kinds.first { $0.extensions.contains(fileExtension) }

        // EPUB ist ein ZIP: der Paketweg entscheidet, nicht der Textkopf.
        if try ZIPArchiveInspector.looksLikeZIP(at: inputURL) {
            guard let epub = Self.kinds.first(where: { $0.format == .epub }) else { return .noMatch }
            do {
                if try Self.isEPUB(at: inputURL) {
                    return .match(
                        AdapterInputInspection(
                            format: .epub, priority: Self.detectionPriority,
                            expectedWarnings: epub.expectedWarnings))
                }
            } catch {
                if byExtension?.format == .epub {
                    return .invalid(
                        format: .epub, priority: Self.detectionPriority, reason: error.localizedDescription)
                }
            }
            return byExtension?.format == .epub
                ? .invalid(
                    format: .epub, priority: Self.detectionPriority,
                    reason: "the file is a ZIP archive but not an EPUB package")
                : .noMatch
        }

        let prefix: Data
        do {
            prefix = try VerifiedFileStaging.prefix(
                of: inputURL,
                maximumBytes: max(Self.maximumTextBytes, WebArchiveReader.maximumSourceBytes),
                prefixBytes: Self.inspectionBytes,
                describedAs: "the text source"
            )
        } catch {
            guard let byExtension else { return .noMatch }
            return .invalid(
                format: byExtension.format, priority: Self.detectionPriority,
                reason: error.localizedDescription)
        }

        if let byExtension, case .webArchive = byExtension.detection {
            return WebArchiveReader.looksLikeWebArchive(prefix: prefix)
                ? .match(
                    AdapterInputInspection(
                        format: .webarchive, priority: Self.detectionPriority,
                        expectedWarnings: byExtension.expectedWarnings))
                : .invalid(
                    format: .webarchive, priority: Self.detectionPriority,
                    reason: "the file is not a web archive property list")
        }

        guard !prefix.contains(0) else {
            guard let byExtension else { return .noMatch }
            return .invalid(
                format: byExtension.format, priority: Self.detectionPriority,
                reason: "the file contains binary data, not text")
        }
        let head = String(decoding: prefix, as: UTF8.self).lowercased()

        if let byExtension {
            switch byExtension.detection {
            case .textWithExtension:
                return .match(
                    AdapterInputInspection(
                        format: byExtension.format, priority: Self.detectionPriority,
                        expectedWarnings: byExtension.expectedWarnings))
            case .fictionBook:
                let probe = FictionBookRootProbe()
                _ = ImportXMLParser.make(prefix, delegate: probe).parse()
                return probe.matches
                    ? .match(
                        AdapterInputInspection(
                            format: .fb2, priority: Self.detectionPriority, expectedWarnings: []))
                    : .invalid(
                        format: .fb2, priority: Self.detectionPriority,
                        reason: "the file carries no FictionBook root element")
            case .textWithSignature(let signatures), .signatureAlone(let signatures):
                if signatures.contains(where: { head.contains($0) }) || byExtension.format == .html {
                    return .match(
                        AdapterInputInspection(
                            format: byExtension.format, priority: Self.detectionPriority,
                            expectedWarnings: byExtension.expectedWarnings))
                }
                return .invalid(
                    format: byExtension.format, priority: Self.detectionPriority,
                    reason: "the file carries no \(byExtension.format.rawValue) content")
            case .epub, .webArchive:
                return .noMatch
            }
        }

        // Eine `.xml`-Datei ist nur mit DocBook-Namensraum ein DocBook.
        if fileExtension == "xml", head.contains("docbook.org/ns/docbook") || head.contains("docbook xml"),
            let docbook = Self.kinds.first(where: { $0.format == .docbook })
        {
            return .match(
                AdapterInputInspection(
                    format: .docbook, priority: Self.detectionPriority,
                    expectedWarnings: docbook.expectedWarnings))
        }

        // Ohne passende Endung zählt nur eine eindeutige Signatur (HTML).
        for kind in Self.kinds {
            if case .signatureAlone(let signatures) = kind.detection,
                signatures.contains(where: { head.contains($0) })
            {
                return .match(
                    AdapterInputInspection(
                        format: kind.format, priority: Self.detectionPriority,
                        expectedWarnings: kind.expectedWarnings))
            }
        }
        return .noMatch
    }

    private final class FictionBookRootProbe: NSObject, XMLParserDelegate {
        var matches = false

        func parser(
            _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
            qualifiedName qName: String?, attributes attributeDict: [String: String]
        ) {
            matches =
                elementName == "FictionBook"
                && (namespaceURI == "http://www.gribuser.ru/xml/fictionbook/2.0"
                    || namespaceURI == nil || namespaceURI == "")
            parser.abortParsing()
        }
    }

    func convert(_ context: AdapterConversionContext) throws -> StagedConversionResult {
        guard let kind = Self.kinds.first(where: { $0.format == context.format }) else {
            throw ConversionError.unsupportedInput(context.inputURL)
        }
        let pandocExecutable = try PandocTool.resolve(context.options.pandocExecutable)
        let workDirectory = context.workDirectory
        let sourceDirectory = context.resolvedInputURL.deletingLastPathComponent()
        var epubSelection: EPUBSelectionPackage?
        var warnings = kind.expectedWarnings
        var metadata = DocumentMetadata()

        let html: String
        var baseURL: URL?
        var subresources = [String: HTMLImageSourceResolver.Subresource]()
        var baseDirectory: URL? = sourceDirectory

        switch kind.detection {
        case .webArchive:
            let staged = try Self.stageFile(
                context, named: "verified-source.webarchive",
                maximumBytes: WebArchiveReader.maximumSourceBytes)
            let archive: WebArchiveReader.Archive
            do {
                archive = try WebArchiveReader.read(try Data(contentsOf: staged, options: [.mappedIfSafe]))
            } catch {
                throw ConversionError.invalidInput(
                    context.inputURL, format: context.format, reason: error.localizedDescription)
            }
            html = archive.html
            baseURL = archive.baseURL
            subresources = archive.subresources
            baseDirectory = nil
            if archive.assumedEncoding {
                warnings.append(.textEncodingAssumed)
            }
            metadata = Self.htmlMetadata(in: html)

        case .signatureAlone where context.format == .html:
            let staged = try Self.stageFile(
                context, named: "verified-source.html", maximumBytes: Self.maximumTextBytes)
            // Ein Lesefehler der eigenen Arbeitskopie ist ein Fehler, kein
            // leeres Dokument: Mit `?? Data()` „gelang" die Umwandlung vorher
            // mit leerem Markdown.
            let data: Data
            do {
                data = try Data(contentsOf: staged, options: [.mappedIfSafe])
            } catch {
                throw ConversionError.fileSystemFailure(error.localizedDescription)
            }
            // UTF-8 zuerst: Viele Seiten deklarieren einen Latin-1-Zeichensatz
            // und liefern trotzdem UTF-8, und gültiges UTF-8 ist so gut wie nie
            // Zufall. Danach der deklarierte Zeichensatz (`<meta charset>`,
            // `http-equiv`, XML-Deklaration), wie ihn der Webarchiv-Weg längst
            // nutzt; vorher fiel der Rückfall direkt auf Windows-1252, und eine
            // Seite in windows-1251 oder shift_jis wurde vollständig Mojibake. Erst zuletzt die Annahme mit Warnung.
            if let text = String(data: data, encoding: .utf8) {
                html = text
            } else if let charset = Self.declaredCharset(in: data),
                let encoding = String.Encoding(ianaCharSetName: charset),
                let text = String(data: data, encoding: encoding)
            {
                html = text
            } else if let text = String(data: data, encoding: .windowsCP1252) {
                html = text
                warnings.append(.textEncodingAssumed)
            } else {
                throw ConversionError.invalidInput(
                    context.inputURL, format: context.format, reason: "the HTML could not be decoded as text")
            }
            metadata = Self.htmlMetadata(in: html)

        case .epub:
            // Der geprüfte Reader hält die private Kopie unter Windows mit
            // Löschfreigabe offen. Die Auswahl ersetzt nur diese Arbeitskopie.
            let reader: ZIPPackageReader
            let staged: URL
            do {
                reader = try ZIPArchiveInspector.openVerifiedPackage(
                    from: context.resolvedInputURL, into: workDirectory, named: "verified-source.epub")
                staged = reader.url
                guard try Self.isEPUB(at: staged) else {
                    throw WebArchiveReader.WebArchiveError(
                        "the verified EPUB package changed after inspection")
                }
            } catch let error as ConversionError {
                throw error
            } catch {
                throw ConversionError.invalidInput(
                    context.inputURL, format: context.format, reason: error.localizedDescription)
            }
            metadata = EPUBMetadataReader.read(fromPackageAt: staged)
            if let selection = context.options.epubChapters {
                let package: EPUBSelectionPackage
                do {
                    package = try EPUBSelectionPackage(reader: reader)
                    try package.prepare(selection: selection, archive: staged, workDirectory: workDirectory)
                } catch {
                    try ConversionExecution.check()
                    if let error = error as? ConversionError { throw error }
                    throw ConversionError.invalidInput(
                        context.inputURL, format: .epub, reason: error.localizedDescription)
                }
                epubSelection = package
                warnings += package.diagnostics
            }
            html = try Self.pandocHTML(
                from: staged, reader: kind.reader, context: context, pandocExecutable: pandocExecutable)
            baseDirectory = nil

        default:
            let staged = try Self.stageFile(
                context, named: "verified-source.\(context.inputURL.pathExtension.lowercased())",
                maximumBytes: Self.maximumTextBytes)
            guard let data = try? Data(contentsOf: staged, options: [.mappedIfSafe]),
                String(data: data, encoding: .utf8) != nil
            else {
                throw ConversionError.invalidInput(
                    context.inputURL, format: context.format, reason: "the file is not valid UTF-8 text")
            }
            if context.format == .fb2 {
                metadata = FB2MetadataParser.parse(data)
            }
            html = try Self.pandocHTML(
                from: staged, reader: kind.reader, context: context, pandocExecutable: pandocExecutable)
            if context.format == .docbook { metadata = Self.htmlMetadata(in: html) }
        }

        let resolution = try HTMLImageSourceResolver.resolve(
            html: html,
            baseDirectory: baseDirectory,
            baseURL: baseURL,
            subresources: subresources,
            workDirectory: workDirectory
        )
        if resolution.remoteImagesKeptAsLinks > 0 {
            warnings.append(.remoteImagesKeptAsLinks(resolution.remoteImagesKeptAsLinks))
        }
        if resolution.missingImagesDropped > 0 {
            warnings.append(.missingImagesDropped(resolution.missingImagesDropped))
        }

        let converted = try HTMLDocumentConverter.convert(
            html: resolution.html,
            inputURL: context.inputURL,
            format: context.format,
            resourceDirectory: workDirectory,
            stagedOutputDirectory: context.stagedOutputDirectory,
            pandocExecutable: pandocExecutable
        )
        if let epubSelection {
            let markdownURL = context.stagedOutputDirectory.appendingPathComponent(
                converted.markdownRelativePath)
            let text = try String(contentsOf: markdownURL, encoding: .utf8)
            let selected: String
            do { selected = try epubSelection.finishMarkdown(text) } catch {
                try ConversionExecution.check()
                throw ConversionError.invalidInput(
                    context.inputURL, format: .epub, reason: error.localizedDescription)
            }
            do { try Data(selected.utf8).write(to: markdownURL, options: .atomic) } catch {
                throw ConversionError.fileSystemFailure(
                    "could not save selected EPUB Markdown: " + error.localizedDescription)
            }
        }
        return StagedConversionResult(
            markdownRelativePath: converted.markdownRelativePath,
            assetRelativePaths: converted.assetRelativePaths,
            warnings: warnings,
            metadata: metadata
        )
    }

    // MARK: - Hilfsfunktionen

    private static func stageFile(_ context: AdapterConversionContext, named name: String, maximumBytes: Int)
        throws -> URL
    {
        let staged = context.workDirectory.appendingPathComponent(name)
        do {
            try VerifiedFileStaging.stage(
                from: context.resolvedInputURL,
                to: staged,
                maximumBytes: maximumBytes,
                describedAs: "the \(context.format.rawValue) source"
            )
        } catch let error as VerifiedFileStaging.StagingError where error.kind == .source {
            throw ConversionError.invalidInput(context.inputURL, format: context.format, reason: error.reason)
        } catch let error as VerifiedFileStaging.StagingError {
            throw ConversionError.fileSystemFailure(error.reason)
        }
        return staged
    }

    static func isEPUB(at url: URL) throws -> Bool {
        let package = try ZIPArchiveInspector.packageContents(at: url, entryNames: ["mimetype"])
        guard let mimetype = package.entries["mimetype"] else {
            return false
        }
        return String(decoding: mimetype, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines) == "application/epub+zip"
    }

    /// Pandoc liest die Quelle im Sandbox-Modus und schreibt HTML in den
    /// Arbeitsordner; eingebettete Medien (EPUB, FB2) landen daneben.
    private static func pandocHTML(
        from source: URL, reader: String, context: AdapterConversionContext, pandocExecutable: URL
    ) throws -> String {
        let htmlURL = context.workDirectory.appendingPathComponent("document.html")
        let result: ProcessResult
        do {
            result = try ProcessRunner.run(
                executable: pandocExecutable,
                arguments: [
                    "--sandbox",
                    "--from=\(reader)",
                    "--to=html5",
                    "--extract-media=.",
                    "--wrap=preserve",
                    "--output", htmlURL.path,
                    source.path,
                ] + (reader == "docbook" ? ["--standalone"] : []),
                currentDirectory: context.workDirectory
            )
        } catch {
            throw ConversionError.pandocFailed(status: -1, message: error.localizedDescription)
        }
        guard result.status == 0 else {
            throw ConversionError.pandocFailed(status: result.status, message: result.standardError)
        }
        do {
            return try String(contentsOf: htmlURL, encoding: .utf8)
        } catch {
            throw ConversionError.fileSystemFailure(
                "conversion produced no readable HTML: \(error.localizedDescription)")
        }
    }

    /// Der im Dateikopf deklarierte Zeichensatz: `<meta charset="…">`,
    /// `<meta http-equiv="Content-Type" content="…; charset=…">` oder die
    /// `encoding` einer XML-Deklaration. Gelesen werden nur die ersten 4 KiB,
    /// byteweise als Latin-1, damit die Suche selbst keine Kodierung braucht.
    static func declaredCharset(in data: Data) -> String? {
        let head = String(data: data.prefix(4096), encoding: .isoLatin1) ?? ""
        func first(_ pattern: String, in text: String) -> String? {
            guard
                let expression = try? NSRegularExpression(
                    pattern: pattern,
                    options: [.caseInsensitive, .dotMatchesLineSeparators]
                ),
                let match = expression.firstMatch(
                    in: text,
                    range: NSRange(location: 0, length: (text as NSString).length)
                ),
                match.numberOfRanges > 1
            else {
                return nil
            }
            return (text as NSString).substring(with: match.range(at: 1))
        }
        if let xml = first(#"^\s*<\?xml\b[^>]*\bencoding\s*=\s*["']([^"']+)["']"#, in: head) {
            return xml
        }

        // Kommentare sowie Script-/Style-Inhalte sind Text und keine echten
        // Meta-Tags. Auch ein nicht geschlossener Block reicht bis zum Ende.
        var markup = head.replacingOccurrences(
            of: #"(?is)<!--.*?(?:-->|$)"#,
            with: "",
            options: .regularExpression
        )
        markup = markup.replacingOccurrences(
            of: #"(?is)<(script|style)\b[^>]*>.*?(?:</\1\s*>|$)"#,
            with: "",
            options: .regularExpression
        )
        guard
            let metaExpression = try? NSRegularExpression(
                pattern: #"<meta\b(?:[^\"'>]|\"[^\"]*\"|'[^']*')*>"#,
                options: [.caseInsensitive]
            )
        else { return nil }
        for match in metaExpression.matches(
            in: markup,
            range: NSRange(location: 0, length: (markup as NSString).length)
        ) {
            let tag = (markup as NSString).substring(with: match.range)
            guard
                let attributes = try? NSRegularExpression(
                    pattern: #"\s+([^\s=/>]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
                )
            else { continue }
            var values = [String: String]()
            let source = tag as NSString
            for attribute in attributes.matches(in: tag, range: NSRange(location: 0, length: source.length)) {
                let name = source.substring(with: attribute.range(at: 1)).lowercased()
                let valueRange = (2...4).map { attribute.range(at: $0) }.first { $0.location != NSNotFound }!
                if values[name] == nil { values[name] = source.substring(with: valueRange) }
            }
            if let charset = values["charset"], !charset.isEmpty { return charset }
            if values["http-equiv"]?.lowercased() == "content-type",
                let content = values["content"],
                let charset = first(#"(?:^|;)\s*charset\s*=\s*["']?\s*([A-Za-z0-9._:-]+)"#, in: content)
            {
                return charset
            }
        }
        return nil
    }

    /// `<title>` und `<meta name="author">` aus dem HTML-Kopf.
    static func htmlMetadata(in html: String) -> DocumentMetadata {
        func first(_ pattern: String) -> String? {
            guard
                let expression = try? NSRegularExpression(
                    pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
                let match = expression.firstMatch(
                    in: html, range: NSRange(location: 0, length: (html as NSString).length)),
                match.numberOfRanges > 1
            else {
                return nil
            }
            let value = (html as NSString).substring(with: match.range(at: 1))
            return
                value
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        }
        return DocumentMetadata(
            title: first(#"<title[^>]*>(.*?)</title>"#),
            author: first(#"<meta\s+[^>]*name\s*=\s*["']author["'][^>]*content\s*=\s*["']([^"']*)["']"#)
                ?? first(#"<meta\s+[^>]*content\s*=\s*["']([^"']*)["'][^>]*name\s*=\s*["']author["']"#),
            description: first(
                #"<meta\s+[^>]*name\s*=\s*["']description["'][^>]*content\s*=\s*["']([^"']*)["']"#)
        )
    }
}
