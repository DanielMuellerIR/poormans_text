import Foundation
import PoorMansTextCore

public struct AppProfileOption: Identifiable {
    public let id: String
    public let title: String
    public let display: (ConversionProfileOptions) -> String
    public let differs: (ConversionProfileOptions, ConversionProfileOptions) -> Bool
    let restore: (inout ConversionSettings.Values, ConversionProfileOptions) -> Void

    @MainActor public static let all: [Self] = [
        choice("Output", \.outputLayout, \.outputLayout) {
            $0 == .textbundle ? "Textbundle" : "Markdown folder"
        },
        toggle("Add YAML frontmatter", \.frontmatter, \.frontmatter),
        toggle("Write conversion report", \.conversionReport, \.conversionReport),
        toggle("Record source locations", \.sourceMapping, \.sourceMapping),
        choice("Tables", \.spreadsheetRendering, \.spreadsheetRendering) {
            $0 == .markdownTable ? "Markdown tables" : "Tab-separated text"
        },
        choice("DOCX text changes", \.docxChangeMode, \.docxChangeMode) {
            switch $0 {
            case .accept: "Accept changes"
            case .reject: "Reject changes"
            case .mark: "Mark changes visibly"
            }
        },
        toggle("Include presentation notes", \.presentationIncludeNotes, \.presentationIncludeNotes),
        choice("Images", \.imageTextRecognition, \.imageTextRecognition) {
            $0 == .enabled ? "Add local OCR text" : "Keep only the image"
        },
        choice("PDF OCR", \.pdfTextRecognition, \.pdfTextRecognition) {
            switch $0 {
            case .automatic: "Automatic"
            case .always: "Always"
            case .disabled: "Off"
            }
        },
        choice("OCR method", \.ocrMethod, \.ocrMethod) {
            $0 == .structured ? "Structured OCR (macOS 26+)" : "Standard OCR"
        },
        .init(
            id: "OCR Languages",
            title: NSLocalizedString("OCR Languages", comment: ""),
            display: {
                $0.ocrLanguages.isEmpty
                    ? NSLocalizedString("Automatic", comment: "") : $0.ocrLanguages.joined(separator: ", ")
            },
            differs: { $0.ocrLanguages != $1.ocrLanguages },
            restore: { $0.ocrLanguageCodes = $1.ocrLanguages.joined(separator: ",") }
        ),
        choice("PDF text order", \.pdfLayout, \.pdfLayout) {
            $0 == .automatic ? "Automatic layout" : "Legacy extraction"
        },
        toggle(
            "Remove repeated PDF headers and footers", \.pdfRemoveHeadersFooters, \.pdfRemoveHeadersFooters),
        toggle("Join conservative PDF word breaks", \.pdfDehyphenate, \.pdfDehyphenate),
    ]

    private static func choice<Value: Equatable>(
        _ title: String,
        _ preference: KeyPath<ConversionProfileOptions, Value>,
        _ setting: WritableKeyPath<ConversionSettings.Values, Value>,
        label: @escaping (Value) -> String
    ) -> Self {
        .init(
            id: title, title: NSLocalizedString(title, comment: ""),
            display: { NSLocalizedString(label($0[keyPath: preference]), comment: "") },
            differs: { $0[keyPath: preference] != $1[keyPath: preference] },
            restore: { $0[keyPath: setting] = $1[keyPath: preference] }
        )
    }

    private static func toggle(
        _ title: String,
        _ preference: KeyPath<ConversionProfileOptions, Bool>,
        _ setting: WritableKeyPath<ConversionSettings.Values, Bool>
    ) -> Self {
        choice(title, preference, setting) { $0 ? "On" : "Off" }
    }
}
