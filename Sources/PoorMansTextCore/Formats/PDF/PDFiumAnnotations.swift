import Foundation

struct PDFiumAnnotations {
    struct Entry: Decodable {
        struct Rectangle: Decodable {
            let x: Double
            let y: Double
            let width: Double
            let height: Double

            var description: String? {
                let coordinates = [x, y, width, height]
                guard coordinates.allSatisfy({ $0.isFinite && abs($0) <= 1_000_000 }),
                    width > 0, height > 0
                else { return nil }
                let locale = Locale(identifier: "en_US_POSIX")
                return coordinates.map { String(format: "%.8g", locale: locale, $0) }
                    .joined(separator: ", ")
            }
        }

        struct Field: Decodable {
            let name: String?
            let type: String?
            let value: String?
            let state: String?
            let incomplete: Bool
        }

        let number: Int
        let subtype: Int
        let rectangle: Rectangle?
        let contents: String?
        let richText: String?
        let id: String?
        let author: String?
        let created: String?
        let modified: String?
        let field: Field?
        let uri: String?
        let targetPage: Int?
        let textLines: [String]?
        let unsupportedAction: Bool
        let incomplete: Bool
    }

    struct Page {
        let body: String
        let inlineLinks: [PDFAnnotationLinks.Mapping]
        let markdown: String
        let mappings: [(location: ConversionLocation, offset: Int, length: Int)]
    }

    let pageCount: Int
    let selectedPages: Set<Int>
    private var links = PDFAnnotationLinks()
    private var remainingExcerptBytes = 8 * 1024 * 1024
    private var remainingEntries = 8192
    private var remainingBytes = 8 * 1024 * 1024

    init(pageCount: Int, selectedPages: Set<Int>) {
        self.pageCount = pageCount
        self.selectedPages = selectedPages
    }

    static func anchor(_ page: Int) -> String { "pmt-pdf-page-\(page)" }

    mutating func render(
        _ entries: [Entry], pageNumber: Int, source: String = "", retainedSource: String? = nil,
        body: String = "",
        diagnostics: inout BoundedConversionDiagnostics
    ) throws -> Page {
        guard entries.count <= remainingEntries else {
            throw ImportFailure("PDF exceeds 8192 annotations")
        }
        remainingEntries -= entries.count
        guard !entries.isEmpty else { return Page(body: body, inlineLinks: [], markdown: "", mappings: []) }

        var candidates: [PDFAnnotationLinks.Candidate] = []
        var labels = [[String]]()
        for (index, entry) in entries.enumerated() {
            try ConversionExecution.check()
            let lines = entry.textLines ?? []
            let size = lines.reduce(0) { $0 + $1.utf8.count }
            guard lines.count <= 1024, size <= min(65_536, remainingExcerptBytes) else {
                throw ImportFailure("PDF annotation text references exceed their limit")
            }
            remainingExcerptBytes -= size
            let valid =
                !lines.isEmpty && entry.rectangle?.description != nil
                && lines.allSatisfy {
                    !$0.isEmpty && Self.clean($0) == $0 && !$0.contains("\n")
                }
            labels.append(valid ? lines : [])
            if valid, !entry.incomplete, entry.subtype == 2, let target = safeTarget(entry) {
                candidates.append(.init(entry: index, labels: lines, target: target))
            }
        }
        let linked = try links.bind(
            candidates, source: source, retainedSource: retainedSource, markdown: body)
        let bound = Set(linked.mappings.map(\.entry))
        var output = ImportTextBuilder(maximumBytes: remainingBytes)
        var mappings: [(location: ConversionLocation, offset: Int, length: Int)] = []
        for (index, entry) in entries.enumerated() {
            try ConversionExecution.check()
            let number = index + 1
            guard entry.number == number else {
                throw ImportFailure("PDF annotation number does not match the page")
            }
            let location = ConversionLocation(page: pageNumber, note: "Annotation \(number)")
            func warn(_ code: String, _ message: String, kind: ConversionDiagnosticKind = .contentLoss) {
                diagnostics.append(.init(code: code, message: message, location: location, kind: kind))
            }
            let subtype = Self.subtypes[entry.subtype] ?? "Unknown"
            var fields = ["Type: " + subtype]
            func field(_ label: String, _ value: String?) {
                guard let value else { return }
                let text = Self.clean(value)
                if !text.isEmpty { fields.append(label + ": " + text) }
            }
            field("Source annotation ID", entry.id)
            field("Author", entry.author)
            field("Created (source)", entry.created)
            field("Modified (source)", entry.modified)
            let hasDetails =
                fields.count > 1 || entry.contents?.isEmpty == false || entry.richText?.isEmpty == false
                || entry.unsupportedAction || entry.targetPage != nil
            if !labels[index].isEmpty {
                let excerpt = labels[index].joined(separator: "\n")
                field(
                    excerpt.count > 4096 ? "Source excerpt (first 4096 characters)" : "Source excerpt",
                    String(excerpt.prefix(4096)))
            }
            if let rectangle = entry.rectangle?.description {
                field("Page rectangle", rectangle)
            } else {
                warn(
                    "pdf.annotationGeometryUnavailable",
                    "The annotation rectangle could not be read. The page reference was retained.",
                    kind: .approximation)
            }

            var target: String?
            switch subtype {
            case "Widget":
                if let form = entry.field {
                    field("Form field", form.name)
                    field("Form field type", form.type)
                    if form.value == "" {
                        fields.append("Form value (source): (empty)")
                    } else {
                        field("Form value (source)", form.value)
                    }
                    field("Widget appearance state (source)", form.state)
                }
                if entry.field?.incomplete != false {
                    warn(
                        "pdf.formFieldIncomplete",
                        "Some form field data is inherited or has no readable static text value. Available values were retained."
                    )
                }
            case "Link":
                if let raw = entry.uri {
                    if let safe = safeTarget(entry) {
                        target = safe
                    } else {
                        field("Link target (source, inactive)", raw)
                        warn(
                            "pdf.linkUnsafe",
                            "An unsafe or unsupported PDF link target was retained as text only.")
                    }
                } else if let page = entry.targetPage, (1...pageCount).contains(page) {
                    fields.append("Target page (source): \(page)")
                    if selectedPages.contains(page) {
                        target = "#" + Self.anchor(page)
                    } else {
                        warn(
                            "pdf.linkExcluded",
                            "A PDF link points to an excluded page. Its page number was retained as text.")
                    }
                } else if !entry.unsupportedAction {
                    warn("pdf.linkUnavailable", "The PDF link has no readable target.")
                }
                if bound.contains(index) {
                    warn(
                        "pdf.linkPreserved", "A PDF hyperlink was retained at its unambiguous text range.",
                        kind: .information)
                    target = nil
                    if !hasDetails { continue }
                } else if target != nil {
                    warn(
                        "pdf.linkTextUnavailable",
                        "The PDF link target was retained alongside the page text because its text range could not be verified.",
                        kind: .approximation)
                }
            case "Text", "FreeText", "Highlight", "Underline", "StrikeOut", "Squiggly":
                break
            default:
                warn(
                    "pdf.annotationTypeNotRepresented",
                    "The \(subtype) annotation’s appearance or behavior could not be represented. Available text and metadata were retained."
                )
            }
            if entry.unsupportedAction {
                warn(
                    "pdf.annotationActionNotRepresented",
                    "An annotation contains an action that has no static representation.")
            }
            if entry.incomplete {
                warn(
                    "pdf.annotationIncomplete",
                    "Part of the annotation was unreadable or exceeded its text limit. Available text and metadata were retained."
                )
            }
            if let rich = entry.richText, entry.contents?.isEmpty != false {
                field("Rich-text source (literal)", rich)
                warn(
                    "pdf.annotationRichTextLiteral",
                    "The annotation's rich-text source was retained as literal text.",
                    kind: .information)
            } else {
                field("Contents", entry.contents)
            }
            if output.bytes == 0 { try output.append("\n\n### Annotations\n") }
            let offset = output.bytes
            try output.append("\n#### Annotation \(number)\n\n")
            // Ein eingerückter Codeblock hält auch HTML, URLs und beliebige
            // Markdown-Marker aus Kommentaren und Feldwerten passiv.
            for line in fields.joined(separator: "\n").split(
                separator: "\n", omittingEmptySubsequences: false)
            {
                try output.append("    " + line + "\n")
            }
            if let target {
                try output.append(
                    "\n[Link annotation \(number)](" + MarkdownEscaping.linkDestination(target) + ")\n")
            }
            mappings.append((location, offset, output.bytes - offset))
        }
        remainingBytes -= output.bytes
        return Page(
            body: linked.markdown, inlineLinks: linked.mappings, markdown: output.value, mappings: mappings)
    }

    private func safeTarget(_ entry: Entry) -> String? {
        if let raw = entry.uri {
            guard
                !raw.unicodeScalars.contains(where: {
                    $0.properties.generalCategory == .control || $0.properties.generalCategory == .format
                        || CharacterSet.whitespacesAndNewlines.contains($0)
                })
            else { return nil }
            return DocumentLinkTarget.external(raw)
        }
        guard let page = entry.targetPage, (1...pageCount).contains(page), selectedPages.contains(page)
        else { return nil }
        return "#" + Self.anchor(page)
    }

    private static func clean(_ value: String) -> String {
        var result = ""
        let normalized = value.replacingOccurrences(of: "\r\n", with: "\n")
        for scalar in normalized.unicodeScalars {
            switch scalar {
            case "\n", "\r", "\u{0085}", "\u{2028}", "\u{2029}":
                result.append("\n")
            case "\t":
                result.append(" ")
            default:
                if scalar.properties.generalCategory == .control
                    || scalar.properties.generalCategory == .format
                {
                    result.append("\u{FFFD}")
                } else {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }

    private static let subtypes = [
        1: "Text", 2: "Link", 3: "FreeText", 4: "Line", 5: "Square", 6: "Circle",
        7: "Polygon", 8: "Polyline", 9: "Highlight", 10: "Underline", 11: "Squiggly",
        12: "StrikeOut", 13: "Stamp", 14: "Caret", 15: "Ink", 16: "Popup",
        17: "FileAttachment", 18: "Sound", 19: "Movie", 20: "Widget", 21: "Screen",
        22: "PrinterMark", 23: "TrapNet", 24: "Watermark", 25: "3D", 26: "RichMedia",
        27: "XFAWidget", 28: "Redact",
    ]
}
