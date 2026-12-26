import Foundation
#if os(Linux) || os(Windows)
import FoundationXML
#endif

/// Beschreibende Angaben aus dem Quelldokument, soweit das Format sie kennt.
///
/// Jeder Adapter füllt nur, was er sicher lesen kann; alles andere bleibt
/// `nil`. Leere Zeichenketten gelten als „nicht vorhanden“, damit ein
/// Word-Dokument mit leerem Titelfeld keinen leeren Frontmatter-Eintrag erzeugt.
public struct DocumentMetadata: Codable, Equatable, Sendable {
    public var title: String?
    public var author: String?
    public var subject: String?
    public var description: String?
    public var keywords: [String]
    public var created: Date?
    public var modified: Date?

    public init(
        title: String? = nil,
        author: String? = nil,
        subject: String? = nil,
        description: String? = nil,
        keywords: [String] = [],
        created: Date? = nil,
        modified: Date? = nil
    ) {
        self.title = Self.cleaned(title)
        self.author = Self.cleaned(author)
        self.subject = Self.cleaned(subject)
        self.description = Self.cleaned(description)
        self.keywords = keywords.compactMap(Self.cleaned)
        self.created = created
        self.modified = modified
    }

    public var isEmpty: Bool {
        title == nil && author == nil && subject == nil && description == nil
            && keywords.isEmpty && created == nil && modified == nil
    }

    /// YAML-Frontmatter für den Anfang der Markdown-Datei; `nil` ohne Angaben.
    /// Alle Werte stehen in doppelten Anführungszeichen, damit ein Titel wie
    /// `Bericht: Q3` oder `#1` kein YAML-Konstrukt auslöst.
    public var frontmatter: String? {
        guard !isEmpty else {
            return nil
        }
        var lines = ["---"]
        if let title { lines.append("title: \(Self.yamlString(title))") }
        if let author { lines.append("author: \(Self.yamlString(author))") }
        if let subject { lines.append("subject: \(Self.yamlString(subject))") }
        if let description { lines.append("description: \(Self.yamlString(description))") }
        if !keywords.isEmpty {
            lines.append("keywords: [" + keywords.map(Self.yamlString).joined(separator: ", ") + "]")
        }
        if let created { lines.append("created: \(Self.iso8601(created))") }
        if let modified { lines.append("modified: \(Self.iso8601(modified))") }
        lines.append("---")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Nur die vorhandenen Felder als Wörterbuch, für die JSON-Ausgabe der CLI.
    public var jsonFields: [String: Any] {
        var fields = [String: Any]()
        if let title { fields["title"] = title }
        if let author { fields["author"] = author }
        if let subject { fields["subject"] = subject }
        if let description { fields["description"] = description }
        if !keywords.isEmpty { fields["keywords"] = keywords }
        if let created { fields["created"] = Self.iso8601(created) }
        if let modified { fields["modified"] = Self.iso8601(modified) }
        return fields
    }

    public static func iso8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    /// Die Schleife läuft über Unicode-Skalare, NICHT über `Character`: In Swift
    /// ist ein CRLF-Paar EIN `Character`, das weder auf `"\n"` noch auf `"\r"`
    /// passt. Über `Character` blieb ein CRLF im Titel eines fremden Dokuments
    /// deshalb komplett unmaskiert stehen und konnte den YAML-Kopf aufbrechen.
    ///
    /// Maskiert werden alle Zeichen, die ein YAML- oder Markdown-Leser als
    /// Zeilenende versteht: CR, LF, NEL (U+0085), LS (U+2028), PS (U+2029) —
    /// dazu jedes weitere Steuerzeichen, damit kein NUL in die Datei gerät.
    static func yamlString(_ value: String) -> String {
        var escaped = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default:
                if isYAMLControl(scalar) {
                    escaped += String(format: "\\u%04X", scalar.value)
                } else {
                    escaped.unicodeScalars.append(scalar)
                }
            }
        }
        return "\"\(escaped)\""
    }

    /// C0- und C1-Steuerzeichen sowie die beiden Unicode-Zeilentrenner.
    private static func isYAMLControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || scalar.value == 0x7F
            || (0x80...0x9F).contains(scalar.value)
            || scalar.value == 0x2028 || scalar.value == 0x2029
    }

    /// Whitespace kürzen; ein Wert, der danach leer ist, existiert nicht.
    static func cleaned(_ value: String?) -> String? {
        guard let value else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Schlüsselwörter, wie Office sie schreibt: durch Komma oder Semikolon
    /// getrennt in einem Feld.
    static func splitKeywords(_ value: String) -> [String] {
        value.split(whereSeparator: { $0 == "," || $0 == ";" })
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// W3CDTF/ISO-8601 mit und ohne Zeitzone; ohne Zone gilt UTC, denn die
    /// Quelle verrät die Zone nicht und ein Datum ist besser als keines.
    static func parseDate(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        let withTime = ISO8601DateFormatter()
        withTime.formatOptions = [.withInternetDateTime]
        if let date = withTime.date(from: trimmed) {
            return date
        }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: trimmed) {
            return date
        }
        // Ohne Zone: als UTC lesen.
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX")
        local.timeZone = TimeZone(identifier: "UTC")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
            local.dateFormat = format
            if let date = local.date(from: trimmed) {
                return date
            }
        }
        return nil
    }
}

/// Liest `docProps/core.xml` (OOXML: DOCX, XLSX, PPTX) und `meta.xml`
/// (OpenDocument: ODT, ODS, ODM). Beide nutzen Dublin Core für Titel, Autor,
/// Thema und Beschreibung; nur Daten und Schlüsselwörter heißen anders.
enum PackageMetadataParser {
    static let dublinCore = "http://purl.org/dc/elements/1.1/"
    static let dcTerms = "http://purl.org/dc/terms/"
    static let coreProperties = "http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
    static let odfMeta = "urn:oasis:names:tc:opendocument:xmlns:meta:1.0"

    /// Liest den Metadaten-Eintrag aus einem bereits geprüften Paket. Fehlt er
    /// oder ist er unlesbar, gibt es keine Angaben — nie einen Fehler.
    static func read(fromPackageAt url: URL, entryName: String) -> DocumentMetadata {
        guard let package = try? ZIPArchiveInspector.packageContents(at: url, entryNames: [entryName]),
            let xml = package.entries[entryName]
        else {
            return DocumentMetadata()
        }
        return parse(xml)
    }

    static func read(from reader: ZIPPackageReader, entryName: String) -> DocumentMetadata {
        guard let xml = try? reader.dataIfPresent(named: entryName) else { return DocumentMetadata() }
        return parse(xml)
    }

    static func parse(_ xml: Data) -> DocumentMetadata {
        let delegate = Delegate()
        let parser = ImportXMLParser.make(xml, delegate: delegate)
        // Ein kaputtes Metadaten-XML ist kein Grund, das Dokument abzulehnen:
        // Dann gibt es eben keine Angaben.
        _ = parser.parse()
        return delegate.result()
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        private var current: (namespace: String, name: String)?
        private var text = ""
        private var values = [String: String]()
        private var keywords = [String]()

        /// Ein leeres Element zählt nicht als vorhandener Wert. Sonst belegte
        /// ein `<dc:creator/>` den Schlüssel mit `""`, und der Rückfallschlüssel
        /// `meta:initial-creator` kam in `result()` nie zum Zug — das Dokument
        /// nannte seinen Autor, der Frontmatter blieb ohne.
        private func store(_ key: String, _ value: String) {
            guard DocumentMetadata.cleaned(value) != nil else {
                return
            }
            values[key] = value
        }

        func result() -> DocumentMetadata {
            var allKeywords = keywords
            if let combined = values["keywords"] {
                allKeywords.append(contentsOf: DocumentMetadata.splitKeywords(combined))
            }
            return DocumentMetadata(
                title: values["title"],
                author: values["creator"] ?? values["initial-creator"],
                subject: values["subject"],
                description: values["description"],
                keywords: allKeywords,
                created: firstDate("created", "creation-date"),
                modified: firstDate("modified", "date")
            )
        }

        /// Der erste Schlüssel, der ein LESBARES Datum trägt. Ein `??` auf den
        /// Rohwerten hätte beim ersten, unlesbaren Wert aufgehört und den
        /// zweiten Schlüssel nie versucht.
        private func firstDate(_ keys: String...) -> Date? {
            for key in keys {
                if let date = values[key].flatMap(DocumentMetadata.parseDate) {
                    return date
                }
            }
            return nil
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            if ConversionExecution.isCancelled {
                parser.abortParsing()
                return
            }
            current = (namespaceURI ?? "", elementName)
            text = ""
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if ConversionExecution.isCancelled {
                parser.abortParsing()
                return
            }
            text += string
        }

        /// Ohne diesen Weg fiel ein `<dc:title><![CDATA[Bericht]]></dc:title>`
        /// still auf den leeren Wert zurück: `foundCharacters` meldet CDATA
        /// nicht.
        func parser(_ parser: XMLParser, foundCDATA cdata: Data) {
            if ConversionExecution.isCancelled {
                parser.abortParsing()
                return
            }
            guard let string = String(data: cdata, encoding: .utf8) else {
                return
            }
            text += string
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            if ConversionExecution.isCancelled {
                parser.abortParsing()
                return
            }
            defer { current = nil }
            guard let current, current.name == elementName else {
                return
            }
            let value = text
            switch (current.namespace, current.name) {
            case (PackageMetadataParser.dublinCore, "title"), (PackageMetadataParser.dublinCore, "creator"),
                (PackageMetadataParser.dublinCore, "subject"),
                (PackageMetadataParser.dublinCore, "description"):
                // Erster Wert gewinnt; ODF erlaubt mehrere `dc:creator`, dann
                // ist der erste der Verfasser der letzten Änderung, und der
                // eigentliche Autor steht in `meta:initial-creator`.
                if values[current.name] == nil {
                    store(current.name, value)
                }
            case (PackageMetadataParser.dublinCore, "date"):
                store("date", value)
            case (PackageMetadataParser.dcTerms, "created"), (PackageMetadataParser.dcTerms, "modified"):
                store(current.name, value)
            case (PackageMetadataParser.coreProperties, "keywords"):
                store("keywords", value)
            case (PackageMetadataParser.odfMeta, "initial-creator"),
                (PackageMetadataParser.odfMeta, "creation-date"):
                store(current.name, value)
            case (PackageMetadataParser.odfMeta, "keyword"):
                if let keyword = DocumentMetadata.cleaned(value) {
                    keywords.append(keyword)
                }
            default:
                break
            }
        }
    }
}

/// Liest die Metadaten eines EPUB: `META-INF/container.xml` nennt die
/// OPF-Datei, deren `<metadata>` Dublin Core trägt — dieselben Elemente wie
/// `meta.xml`, deshalb derselbe Parser. `dc:date` ist im OPF das
/// Veröffentlichungsdatum und wird als Erstelldatum geführt. Vorher lieferte
/// EPUB nie Metadaten, `--frontmatter` warnte trotz `dc:title` im Buch. Fehlt etwas oder ist es unlesbar, gibt es
/// keine Angaben — nie einen Fehler.
enum EPUBMetadataReader {
    static let containerNamespace = "urn:oasis:names:tc:opendocument:xmlns:container"

    static func read(fromPackageAt url: URL) -> DocumentMetadata {
        guard let reader = try? ZIPArchiveInspector.inspectionSnapshot(at: url),
            let container = try? reader.dataIfPresent(named: "META-INF/container.xml"),
            let rootFile = rootFilePath(in: container),
            let opf = try? reader.dataIfPresent(named: rootFile)
        else {
            return DocumentMetadata()
        }
        let parsed = PackageMetadataParser.parse(opf)
        return DocumentMetadata(
            title: parsed.title,
            author: parsed.author,
            subject: parsed.subject,
            description: parsed.description,
            keywords: parsed.keywords,
            created: parsed.modified,
            modified: nil
        )
    }

    /// Der `full-path` des ersten `<rootfile>`, relativ zur Paketwurzel.
    static func rootFilePath(in containerXML: Data) -> String? {
        let delegate = ContainerDelegate()
        let parser = ImportXMLParser.make(containerXML, delegate: delegate)
        _ = parser.parse()
        guard let path = delegate.path else { return nil }
        return path.hasPrefix("/") ? String(path.dropFirst()) : path
    }

    private final class ContainerDelegate: NSObject, XMLParserDelegate {
        var path: String?

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            if ConversionExecution.isCancelled {
                parser.abortParsing()
                return
            }
            guard path == nil, elementName == "rootfile",
                namespaceURI == EPUBMetadataReader.containerNamespace,
                let fullPath = attributes["full-path"], !fullPath.isEmpty
            else {
                return
            }
            path = fullPath
        }
    }
}

/// Liest `<description><title-info>` eines FictionBook: Buchtitel, erster
/// Autor (Vor-, Zweit- und Nachname, sonst Spitzname), Genres als
/// Schlüsselwörter, Annotation als Beschreibung, `date` als Erstelldatum —
/// bevorzugt aus dem maschinenlesbaren Attribut `value`. `document-info`
/// beschreibt die Datei, nicht das Buch, und zählt nicht. Vorher lieferte FB2
/// nie Metadaten.
enum FB2MetadataParser {
    static let namespace = "http://www.gribuser.ru/xml/fictionbook/2.0"

    static func parse(_ xml: Data) -> DocumentMetadata {
        let delegate = Delegate()
        let parser = ImportXMLParser.make(xml, delegate: delegate)
        // Ein defekter Kopf ist kein Grund, das Buch abzulehnen; das
        // entscheidet Pandoc beim Lesen des Textes.
        _ = parser.parse()
        return delegate.result()
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        /// Elementnamen im FB2-Namensraum von der Wurzel bis zum aktuellen.
        private var path = [String]()
        private var text = ""
        private var title: String?
        private var nameParts = [String]()
        private var nickname: String?
        private var authorsSeen = 0
        private var genres = [String]()
        private var annotation = ""
        private var date: String?

        private var inTitleInfo: Bool {
            path.count >= 3 && path[1] == "description" && path[2] == "title-info"
        }
        private var inFirstAuthor: Bool {
            inTitleInfo && authorsSeen == 0 && path.contains("author")
        }

        func result() -> DocumentMetadata {
            let name = nameParts.joined(separator: " ")
            return DocumentMetadata(
                title: title,
                author: DocumentMetadata.cleaned(name) ?? nickname,
                description: annotation,
                keywords: genres,
                created: date.flatMap(DocumentMetadata.parseDate)
            )
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            if ConversionExecution.isCancelled {
                parser.abortParsing()
                return
            }
            guard namespaceURI == FB2MetadataParser.namespace else { return }
            path.append(elementName)
            text = ""
            if inTitleInfo, elementName == "date", date == nil,
                let value = attributes["value"], DocumentMetadata.cleaned(value) != nil
            {
                date = value
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            if ConversionExecution.isCancelled {
                parser.abortParsing()
                return
            }
            text += string
            if inTitleInfo, path.contains("annotation") { annotation += string }
        }

        func parser(_ parser: XMLParser, foundCDATA cdata: Data) {
            if ConversionExecution.isCancelled {
                parser.abortParsing()
                return
            }
            guard let string = String(data: cdata, encoding: .utf8) else { return }
            text += string
            if inTitleInfo, path.contains("annotation") { annotation += string }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName: String?
        ) {
            if ConversionExecution.isCancelled {
                parser.abortParsing()
                return
            }
            guard namespaceURI == FB2MetadataParser.namespace, path.last == elementName else { return }
            defer { path.removeLast() }
            guard inTitleInfo else { return }
            switch elementName {
            case "book-title":
                if title == nil { title = text }
            case "first-name", "middle-name", "last-name":
                if inFirstAuthor, let part = DocumentMetadata.cleaned(text) { nameParts.append(part) }
            case "nickname":
                if inFirstAuthor, nickname == nil { nickname = text }
            case "author":
                authorsSeen += 1
            case "genre":
                if let genre = DocumentMetadata.cleaned(text) { genres.append(genre) }
            case "p" where path.contains("annotation"):
                annotation += " "
            case "date":
                if date == nil { date = text }
            default:
                break
            }
        }
    }
}

/// Liest die `\info`-Gruppe eines RTF-Dokuments: `{\info{\title …}{\author …}
/// {\subject …}{\keywords …}{\doccomm …}{\creatim\yr…\mo…\dy…\hr…\min…}}`.
/// Der Leser folgt nur der Gruppenklammerung und kennt die Escapes `\'hh`,
/// `\uN?` und `\{ \} \\`; mehr braucht der Info-Block nicht.
enum RTFInfoParser {
    /// Höchstens so viele Bytes werden nach `\info` durchsucht. Die Gruppe
    /// steht im Kopf, weit vor dem Text; ein 200-MB-Dokument bleibt so billig.
    static let searchLimit = 262_144

    /// Liest höchstens `searchLimit` Bytes vom Anfang der Datei.
    static func read(from url: URL) -> DocumentMetadata {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return DocumentMetadata()
        }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: searchLimit) else {
            return DocumentMetadata()
        }
        return parse(data)
    }

    static func parse(_ data: Data) -> DocumentMetadata {
        let bytes = [UInt8](data.prefix(searchLimit))
        var index = 0
        var fallbackCount = 1
        var groupFallbacks = [Int]()
        var infoDepth: Int?
        var field: (name: String, start: Int, fallbackCount: Int)?
        var groups = [(name: String, start: Int, end: Int, fallbackCount: Int)]()
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == UInt8(ascii: "{") {
                groupFallbacks.append(fallbackCount)
                if let infoDepth, groupFallbacks.count == infoDepth + 1 {
                    let nameEnd = controlWordEnd(in: bytes, from: index)
                    field = (String(decoding: bytes[index..<nameEnd], as: UTF8.self), nameEnd, fallbackCount)
                }
            } else if byte == UInt8(ascii: "}") {
                if let infoDepth, groupFallbacks.count == infoDepth + 1, let current = field {
                    groups.append((current.name, current.start, index - 1, current.fallbackCount))
                    field = nil
                }
                if groupFallbacks.count == infoDepth { break }
                guard let parent = groupFallbacks.popLast() else { break }
                fallbackCount = parent
            } else if byte == UInt8(ascii: "\\"), index < bytes.count {
                let start = index
                guard isAlpha(bytes[index]) else {
                    // Escapes sind keine Klammern oder Steuerwort-Anfänge.
                    index += bytes[index] == UInt8(ascii: "'") ? min(3, bytes.count - index) : 1
                    continue
                }
                while index < bytes.count, isAlpha(bytes[index]) { index += 1 }
                let word = String(decoding: bytes[start..<index], as: UTF8.self)
                let numberStart = index
                if index < bytes.count, bytes[index] == UInt8(ascii: "-") { index += 1 }
                while index < bytes.count, isDigit(bytes[index]) { index += 1 }
                let number = Int(String(decoding: bytes[numberStart..<index], as: UTF8.self))
                if index < bytes.count, bytes[index] == UInt8(ascii: " ") { index += 1 }
                if word == "uc", let number, number >= 0 { fallbackCount = number }
                if word == "info", infoDepth == nil { infoDepth = groupFallbacks.count }
                if word == "bin", let number, number >= 0 { index += min(number, bytes.count - index) }
            }
        }

        var metadata = DocumentMetadata()
        for group in groups {
            let body = Array(bytes[group.start..<group.end])
            switch group.name {
            case "\\title":
                metadata.title = DocumentMetadata.cleaned(
                    decodeText(body, fallbackCount: group.fallbackCount))
            case "\\author":
                metadata.author = DocumentMetadata.cleaned(
                    decodeText(body, fallbackCount: group.fallbackCount))
            case "\\subject":
                metadata.subject = DocumentMetadata.cleaned(
                    decodeText(body, fallbackCount: group.fallbackCount))
            case "\\doccomm":
                metadata.description = DocumentMetadata.cleaned(
                    decodeText(body, fallbackCount: group.fallbackCount))
            case "\\keywords":
                metadata.keywords = DocumentMetadata.splitKeywords(
                    decodeText(body, fallbackCount: group.fallbackCount))
            case "\\creatim": metadata.created = decodeDate(body)
            case "\\revtim": metadata.modified = decodeDate(body)
            default: break
            }
        }
        return metadata
    }

    private static func controlWordEnd(in bytes: [UInt8], from start: Int) -> Int {
        guard start < bytes.count, bytes[start] == UInt8(ascii: "\\") else {
            return start
        }
        var index = start + 1
        while index < bytes.count, isAlpha(bytes[index]) {
            index += 1
        }
        return index
    }

    private static func isAlpha(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    /// Text einer Gruppe: Steuerwörter überspringen, Escapes auflösen.
    /// Den geerbten `\uc`-Wert aus dem Dokumentkopf als Anfangszustand übernehmen.
    ///
    /// `\uN` liefert UTF-16-Codeeinheiten, keine Unicode-Skalare: Ein Zeichen
    /// außerhalb der BMP (etwa ein Emoji) kommt als zwei `\uN` mit negativen
    /// Zahlen. Die Einheiten werden gesammelt und erst als Paar dekodiert.
    /// `\ucN` legt fest, wie viele Ersatzzeichen nach jedem `\uN` zu
    /// überspringen sind (Standard 1, `\uc0` keins); vorher galt immer 1 und
    /// Surrogate gingen verloren.
    static func decodeText(_ body: [UInt8], fallbackCount inheritedFallbackCount: Int = 1) -> String {
        var scalars = [UInt8]()
        var utf16Units = [UInt16]()
        var result = ""
        var index = 0
        var fallbackCount = inheritedFallbackCount
        var groupFallbacks = [Int]()
        var skipAfterUnicode = 0
        func flushBytes() {
            guard !scalars.isEmpty else {
                return
            }
            result += String(decoding: scalars, as: UTF8.self)
            scalars.removeAll()
        }
        func flushUTF16() {
            guard !utf16Units.isEmpty else {
                return
            }
            result += decodeUTF16(utf16Units)
            utf16Units.removeAll()
        }
        /// Verbraucht ein Ersatzzeichen nach `\uN`; `true`, wenn es wegfällt.
        func consumeFallback() -> Bool {
            guard skipAfterUnicode > 0 else {
                return false
            }
            skipAfterUnicode -= 1
            return true
        }
        while index < body.count {
            let byte = body[index]
            if byte == UInt8(ascii: "\\"), index + 1 < body.count {
                let next = body[index + 1]
                if next == UInt8(ascii: "'"), index + 3 < body.count,
                    let value = UInt8(
                        String(decoding: body[(index + 2)...(index + 3)], as: UTF8.self), radix: 16)
                {
                    if !consumeFallback() {
                        flushBytes()
                        flushUTF16()
                        result += windows1252Character(value)
                    }
                    index += 4
                    continue
                }
                if next == UInt8(ascii: "{") || next == UInt8(ascii: "}") || next == UInt8(ascii: "\\") {
                    if !consumeFallback() {
                        flushUTF16()
                        scalars.append(next)
                    }
                    index += 2
                    continue
                }
                if next == UInt8(ascii: "u"), index + 2 < body.count,
                    body[index + 2] == UInt8(ascii: "-") || isDigit(body[index + 2])
                {
                    var end = index + 2
                    var negative = false
                    if body[end] == UInt8(ascii: "-") {
                        negative = true
                        end += 1
                    }
                    let digitsStart = end
                    while end < body.count, isDigit(body[end]) {
                        end += 1
                    }
                    if end > digitsStart,
                        let number = Int(String(decoding: body[digitsStart..<end], as: UTF8.self))
                    {
                        flushBytes()
                        // RTF schreibt Einheiten ab 32768 als negative Zahl:
                        // `\u-10180` ist 65536 − 10180 = 0xD83C. Vorher wurde
                        // addiert, was für jedes negative `\uN` ein falsches
                        // Zeichen ergab.
                        let unit = negative ? 65_536 - number : number
                        if (0...0xFFFF).contains(unit) {
                            utf16Units.append(UInt16(unit))
                        }
                        skipAfterUnicode = fallbackCount
                        if end < body.count, body[end] == UInt8(ascii: " ") {
                            end += 1
                        }
                        index = end
                        continue
                    }
                }
                if isAlpha(next) {
                    // Sonstiges Steuerwort samt Zahl und einem Leerzeichen;
                    // nur `\ucN` verändert den Zustand des Dekoders.
                    var end = index + 1
                    while end < body.count, isAlpha(body[end]) {
                        end += 1
                    }
                    let word = String(decoding: body[(index + 1)..<end], as: UTF8.self)
                    let numberStart = end
                    if end < body.count, body[end] == UInt8(ascii: "-") {
                        end += 1
                    }
                    while end < body.count, isDigit(body[end]) {
                        end += 1
                    }
                    if word == "uc",
                        let count = Int(String(decoding: body[numberStart..<end], as: UTF8.self)), count >= 0
                    {
                        fallbackCount = count
                    }
                    if end < body.count, body[end] == UInt8(ascii: " ") {
                        end += 1
                    }
                    index = end
                    continue
                }
                index += 2
                continue
            }
            if byte == UInt8(ascii: "{") || byte == UInt8(ascii: "}") {
                if byte == UInt8(ascii: "{") {
                    groupFallbacks.append(fallbackCount)
                } else if let parent = groupFallbacks.popLast() {
                    fallbackCount = parent
                }
                skipAfterUnicode = 0
                index += 1
                continue
            }
            if byte == UInt8(ascii: "\r") || byte == UInt8(ascii: "\n") {
                index += 1
                continue
            }
            if consumeFallback() {
                index += 1
                continue
            }
            flushUTF16()
            scalars.append(byte)
            index += 1
        }
        flushBytes()
        flushUTF16()
        return result
    }

    /// UTF-16-Einheiten zu Text; ein Surrogat ohne Partner fällt weg.
    private static func decodeUTF16(_ units: [UInt16]) -> String {
        var scalars = String.UnicodeScalarView()
        var index = 0
        while index < units.count {
            let unit = units[index]
            if UTF16.isLeadSurrogate(unit), index + 1 < units.count, UTF16.isTrailSurrogate(units[index + 1])
            {
                let value = 0x10000 + ((UInt32(unit) - 0xD800) << 10) + (UInt32(units[index + 1]) - 0xDC00)
                if let scalar = Unicode.Scalar(value) {
                    scalars.append(scalar)
                }
                index += 2
                continue
            }
            if let scalar = Unicode.Scalar(unit) {
                scalars.append(scalar)
            }
            index += 1
        }
        return String(scalars)
    }

    private static func windows1252Character(_ value: UInt8) -> String {
        String(data: Data([value]), encoding: .windowsCP1252) ?? ""
    }

    /// `\yr2026\mo9\dy2\hr10\min5` → Datum in UTC; RTF kennt keine Zone.
    static func decodeDate(_ body: [UInt8]) -> Date? {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = TimeZone(identifier: "UTC")
        let text = String(decoding: body, as: UTF8.self)
        var found = false
        for (word, keyPath) in [
            ("\\yr", \DateComponents.year), ("\\mo", \DateComponents.month),
            ("\\dy", \DateComponents.day), ("\\hr", \DateComponents.hour),
            ("\\min", \DateComponents.minute), ("\\sec", \DateComponents.second),
        ] as [(String, WritableKeyPath<DateComponents, Int?>)] {
            guard let range = text.range(of: word) else {
                continue
            }
            let digits = text[range.upperBound...].prefix { $0.isNumber }
            guard let number = Int(digits) else {
                continue
            }
            components[keyPath: keyPath] = number
            found = true
        }
        // `Calendar.date(from:)` rechnet Unsinn still weiter, statt `nil` zu
        // liefern: `\yr0\mo0\dy0` (schreiben Generatoren für „Zeitpunkt
        // unbekannt") ergäbe den 30.11. des Jahres 2, `\mo99` rollte acht Jahre
        // vor. Solche Werte gehören nicht in den Frontmatter, also werden sie
        // vorher abgewiesen.
        guard found,
            let year = components.year, (1601...9999).contains(year),
            let month = components.month, (1...12).contains(month),
            let day = components.day, (1...31).contains(day),
            (0...23).contains(components.hour ?? 0),
            (0...59).contains(components.minute ?? 0),
            (0...60).contains(components.second ?? 0)
        else {
            return nil
        }
        return components.date
    }
}
