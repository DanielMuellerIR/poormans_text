import AppKit
import Foundation
import PoorMansTextCore

public enum ContentOverview: Sendable {
    case pdf(PDFContentSummary)
    case spreadsheet(SpreadsheetContentSummary)
    case presentation(PresentationContentSummary)
    case epub(EPUBContentSummary)
    case complete(InputFormat)

    public var identity: ConversionSourceIdentity? {
        switch self {
        case .pdf(let value): value.sourceIdentity
        case .spreadsheet(let value): value.sourceIdentity
        case .presentation(let value): value.sourceIdentity
        case .epub(let value): value.sourceIdentity
        case .complete: nil
        }
    }

    public var positionCount: Int {
        switch self {
        case .pdf(let value): value.pageCount
        case .spreadsheet(let value): value.sheets.count
        case .presentation(let value): value.slideCount
        case .epub(let value): value.chapterCount
        case .complete: 0
        }
    }

    public var allSelectablePositions: String {
        let choices = ContentSelectionChoices(self)
        return (try? choices.expression(for: choices.available)) ?? ""
    }

    public static func read(_ input: URL, cancellation: ConversionCancellationToken) throws -> Self {
        let converter = DocumentConverter()
        let format = try converter.detectFormat(at: input, cancellation: cancellation, processTimeout: 120)
        switch format {
        case .pdf:
            return .pdf(
                try converter.inspectPDFContents(input, cancellation: cancellation, processTimeout: 120))
        case .xlsx, .xls, .ods:
            return .spreadsheet(
                try converter.inspectSpreadsheetContents(
                    input, cancellation: cancellation, processTimeout: 120))
        case .pptx, .odp:
            return .presentation(
                try converter.inspectPresentationContents(
                    input, cancellation: cancellation, processTimeout: 120))
        case .epub:
            return .epub(
                try converter.inspectEPUBContents(input, cancellation: cancellation, processTimeout: 120))
        default: return .complete(format)
        }
    }
}

public enum DocumentContentSelection: Equatable, Sendable {
    case pdf(IndexSelection)
    case spreadsheet(SpreadsheetSelection)
    case presentation(PresentationSelection)
    case epub(IndexSelection)

    public func applying(to options: ConversionOptions) -> ConversionOptions {
        var options = options
        options.pdfPages = nil
        options.spreadsheetSelection = nil
        options.presentationSelection = nil
        options.epubChapters = nil
        switch self {
        case .pdf(let value): options.pdfPages = value
        case .spreadsheet(let value): options.spreadsheetSelection = value
        case .presentation(let value): options.presentationSelection = value
        case .epub(let value): options.epubChapters = value
        }
        return options
    }
}

/// Fensterlokal; ein spätes Ergebnis darf eine neue Auswahl nicht ersetzen.
@MainActor
public final class ContentSelectionModel: ObservableObject {
    @Published public private(set) var overview: ContentOverview?
    @Published public private(set) var error: String?
    @Published public private(set) var isLoading = false
    package private(set) var thumbnails: ContentSelectionThumbnails?
    public let input: URL
    private var task: Task<Void, Never>?
    private var cancellation: ConversionCancellationToken?
    private var generation = UUID()

    public init(input: URL) { self.input = input }
    public func load() {
        cancel()
        let token = ConversionCancellationToken(), current = UUID(), input = input
        cancellation = token
        generation = current
        overview = nil
        error = nil
        isLoading = true
        task = Task {
            do {
                let value = try await Task.detached(priority: .userInitiated) {
                    try ContentOverview.read(input, cancellation: token)
                }.value
                guard generation == current, !token.isCancelled else { return }
                if case .pdf(let pdf) = value, pdf.sourceIdentity.sha256 != nil,
                    let bytes = pdf.sourceIdentity.byteCount,
                    bytes <= ComparisonSourceSnapshot.maximumPreviewBytes
                {
                    thumbnails = ContentSelectionThumbnails(input: input, identity: pdf.sourceIdentity)
                }
                overview = value
                isLoading = false
                task = nil
                cancellation = nil
            } catch {
                guard generation == current, !token.isCancelled else { return }
                self.error = AppErrorMessage.describe(error)
                isLoading = false
                task = nil
                cancellation = nil
            }
        }
    }
    public func cancel() {
        generation = UUID()
        cancellation?.cancel()
        cancellation = nil
        task?.cancel()
        task = nil
        if let thumbnails { Task { await thumbnails.stop() } }
        thumbnails = nil
        isLoading = false
        overview = nil
        error = nil
    }
}

package struct ContentSelectionChoices {
    package let available: IndexSet
    package let visible: IndexSet?
    private let count: Int

    package init(_ overview: ContentOverview) {
        count = overview.positionCount
        switch overview {
        case .spreadsheet(let value):
            let readable = value.sheets.filter(\.isReadable)
            available = IndexSet(readable.map(\.index))
            visible =
                readable.contains { $0.visibility == .unknown }
                ? nil : IndexSet(readable.filter { $0.visibility == .visible }.map(\.index))
        case .epub(let value):
            available = IndexSet(value.selectableChapterNumbers)
            visible = nil
        default:
            available = count > 0 ? IndexSet(integersIn: 1..<(count + 1)) : []
            visible = nil
        }
    }

    package func parse(_ text: String) throws -> (indices: IndexSelection, positions: IndexSet) {
        let indices = try ContentSelectionParsing.requiredIndices(text, count: count)
        var positions = IndexSet()
        for range in indices.ranges {
            let positionsInRange = range.lowerBound..<(range.upperBound + 1)
            guard available.contains(integersIn: positionsInRange) else {
                throw ContentSelectionFailure("The selection includes an unavailable item.")
            }
            positions.insert(integersIn: positionsInRange)
        }
        return (indices, positions)
    }

    package func expression(for positions: IndexSet) throws -> String {
        guard !positions.isEmpty else { return "" }
        guard positions.rangeView.count <= IndexSelection.maximumRangeCount else {
            throw ContentSelectionFailure("The selection exceeds the number of supported ranges.")
        }
        return try IndexSelection(
            ranges: positions.rangeView.map {
                $0.lowerBound...($0.upperBound - 1)
            }
        ).description
    }

    package func parity(even: Bool) throws -> IndexSet {
        guard count / 2 + (even ? 0 : count % 2) <= IndexSelection.maximumRangeCount else {
            throw ContentSelectionFailure("This document has too many pages for that selection.")
        }
        return IndexSet(available.filter { $0.isMultiple(of: 2) == even })
    }
}

public struct ContentSelectionFailure: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = NSLocalizedString(message, comment: "") }
    public var errorDescription: String? { message }
}

/// Gemeinsame Syntax für Oberflächen; keine implizite Format- oder Blattauswahl.
public enum ContentSelectionParsing {
    public static func indices(_ text: String) throws -> IndexSelection? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : try IndexSelection(value)
    }
    public static func ranges(_ text: String) throws -> [SpreadsheetCellRange] {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [] }
        let fields = text.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count <= 64 else { throw ContentSelectionFailure("Select at most 64 cell ranges.") }
        return try fields.map { try SpreadsheetCellRange($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
    public static func requiredIndices(_ text: String, count: Int) throws -> IndexSelection {
        guard let value = try indices(text) else {
            throw ContentSelectionFailure("Select at least one item.")
        }
        _ = try value.zeroBasedIndices(itemCount: count)
        return value
    }
}
