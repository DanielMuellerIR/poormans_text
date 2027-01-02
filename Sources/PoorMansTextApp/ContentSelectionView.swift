import AppKit
import PoorMansTextCore
import PoorMansTextAppSupport
import SwiftUI

struct ContentSelectionTicket: Identifiable {
    let id = UUID()
    let input: URL
}

struct ContentSelectionView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ContentSelectionModel
    @State private var display: Display?
    @State private var positions = ""
    @State private var parsed: Result<(indices: IndexSelection, positions: IndexSet), Error>?
    @State private var quickError: String?
    @State private var cells = ""
    @State private var includeNotes = true
    @State private var contentsExpanded = true
    @FocusState private var positionsFocused: Bool

    init(input: URL) { _model = StateObject(wrappedValue: ContentSelectionModel(input: input)) }

    private struct Display {
        struct NavigationItem: Identifiable {
            let id: Int
            let entry: EPUBNavigationEntry
        }

        let choices: ContentSelectionChoices
        let sheetPreviews: [Int: [[String]]]
        let navigation: [NavigationItem]
        let positionsLabel: LocalizedStringKey
        let overviewLimited: Bool
        let canChoose: Bool

        init(_ overview: ContentOverview) {
            choices = ContentSelectionChoices(overview)
            if case .spreadsheet(let value) = overview {
                sheetPreviews = (value.previews ?? []).reduce(into: [:]) { $0[$1.sheetIndex] = $1.rows }
            } else {
                sheetPreviews = [:]
            }
            if case .epub(let value) = overview {
                navigation = value.navigation.enumerated().map {
                    NavigationItem(id: $0.offset, entry: $0.element)
                }
            } else {
                navigation = []
            }
            switch overview {
            case .pdf(let value):
                positionsLabel = "Page numbers"
                overviewLimited = value.pagesTruncated
                canChoose = true
            case .spreadsheet:
                positionsLabel = "Sheet numbers"
                overviewLimited = false
                canChoose = true
            case .presentation(let value):
                positionsLabel = "Slide numbers"
                overviewLimited = value.slidesTruncated
                canChoose = true
            case .epub(let value):
                positionsLabel = "Chapter numbers"
                overviewLimited = value.chaptersTruncated
                canChoose = true
            case .complete:
                positionsLabel = ""
                overviewLimited = false
                canChoose = false
            }
        }
    }

    private var selected: IndexSet { (try? parsed?.get().positions) ?? [] }
    private var selection: Result<DocumentContentSelection, Error> {
        Result {
            guard let parsed else { throw ContentSelectionFailure("Select at least one item.") }
            let indices = try parsed.get().indices
            switch model.overview {
            case .pdf: return .pdf(indices)
            case .spreadsheet:
                return .spreadsheet(
                    try SpreadsheetSelection(
                        sheets: .indices(indices), ranges: ContentSelectionParsing.ranges(cells)))
            case .presentation:
                return .presentation(PresentationSelection(slides: indices, includeNotes: includeNotes))
            case .epub: return .epub(indices)
            default: throw ContentSelectionFailure("This format supports complete import only.")
            }
        }
    }

    private var isVerified: Bool {
        guard let identity = model.overview?.identity else { return false }
        return identity.sha256 != nil && identity.byteCount != nil
    }
    private var canConvert: Bool {
        guard app.acceptsNewDocuments, isVerified, quickError == nil else { return false }
        if case .success = selection { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Select Content").font(.headline)
            Text(verbatim: model.input.lastPathComponent).foregroundStyle(.secondary).lineLimit(2)
                .textSelection(.enabled)
            if model.isLoading {
                ProgressView("Reading content overview…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.error {
                Text(verbatim: error).textSelection(.enabled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let overview = model.overview, let display, display.canChoose {
                selectionControls(display)
                ScrollView {
                    overviewList(overview, display: display)
                        .padding(1).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 80)
                selectionStatus(display)
            } else if model.overview != nil {
                Text("This format supports complete import only.").frame(
                    maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Button("Read Again") { model.load() }
                    .accessibilityLabel("Read Again").accessibilityIdentifier("selectionReadAgain")
                    .disabled(model.isLoading)
                Spacer()
                Button("Import Complete Document") {
                    model.cancel()
                    app.convert(model.input)
                    dismiss()
                }
                .accessibilityLabel("Import Complete Document").accessibilityIdentifier("selectionComplete")
                .disabled(model.overview == nil || !app.acceptsNewDocuments)
            }
            HStack {
                Button("Cancel") {
                    model.cancel()
                    dismiss()
                }
                .accessibilityLabel("Cancel").accessibilityIdentifier("selectionCancel")
                .keyboardShortcut(.cancelAction)
                Spacer()
                if display?.canChoose == true {
                    Button("Convert Selection") {
                        guard case .success(let selection) = selection,
                            let identity = model.overview?.identity, canConvert
                        else { return }
                        app.convertSelection(model.input, selection: selection, identity: identity)
                        model.cancel()
                        dismiss()
                    }
                    .accessibilityLabel("Convert Selection").accessibilityIdentifier("selectionConvert")
                    .keyboardShortcut(.defaultAction).disabled(!canConvert)
                }
            }
        }
        .padding(20).frame(minWidth: 560, idealWidth: 680, minHeight: 470, idealHeight: 640)
        .task { model.load() }
        .onReceive(model.$overview) { value in
            guard let value else {
                display = nil
                return
            }
            let current = Display(value)
            display = current
            apply(current.choices, positions: { current.choices.available })
            cells = ""
            includeNotes = app.settings.values.presentationIncludeNotes
        }
        .onDisappear { model.cancel() }
        .onChange(of: app.isConverting) { active in
            if active {
                model.cancel()
                dismiss()
            }
        }
    }

    private func selectionControls(_ display: Display) -> some View {
        let choices = display.choices
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(display.positionsLabel).font(.callout).fontWeight(.medium)
                TextField(
                    display.positionsLabel,
                    text: Binding(get: { positions }, set: { updatePositions($0, choices: choices) }),
                    prompt: Text(verbatim: "1,3-5")
                )
                .textFieldStyle(.roundedBorder).focused($positionsFocused)
                .help("Enter individual numbers and ranges, separated by commas.")
                .accessibilityLabel(Text(display.positionsLabel)).accessibilityIdentifier(
                    "selectionPositions")
            }
            HStack {
                Button("All") { apply(choices, positions: { choices.available }) }
                    .accessibilityLabel("All").accessibilityIdentifier("selectionAll")
                Button("None") { updatePositions("", choices: choices) }
                    .accessibilityLabel("None").accessibilityIdentifier("selectionNone")
                Button("Invert Selection") {
                    apply(choices, positions: { choices.available.subtracting(selected) })
                }
                .help("Select every available item that is currently unchecked.")
                if case .pdf = model.overview {
                    Button("Odd Pages") { apply(choices, positions: { try choices.parity(even: false) }) }
                        .help("Select pages 1, 3, 5, and so on.")
                    Button("Even Pages") { apply(choices, positions: { try choices.parity(even: true) }) }
                        .help("Select pages 2, 4, 6, and so on.")
                }
                if case .spreadsheet = model.overview {
                    Button("Visible Sheets") {
                        if let visible = choices.visible { apply(choices, positions: { visible }) }
                    }
                    .accessibilityLabel("Visible Sheets").accessibilityIdentifier("selectionVisibleSheets")
                    .disabled(choices.visible == nil)
                }
                Spacer(minLength: 0)
            }
            if case .spreadsheet = model.overview {
                Text("Cell ranges").font(.callout).fontWeight(.medium)
                TextField("Cell ranges (for example A1:C8,E2; empty means whole sheets)", text: $cells)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Cell ranges").accessibilityIdentifier("selectionCells")
                Text(
                    "Ranges apply to every selected sheet. Merged cells and formulas keep the converter's existing limits."
                ).font(.caption).foregroundStyle(.secondary)
            }
            if case .presentation = model.overview {
                Toggle("Include presentation notes", isOn: $includeNotes)
                    .accessibilityLabel("Include presentation notes").accessibilityIdentifier(
                        "selectionNotes")
            }
        }
    }

    @ViewBuilder private func overviewList(_ overview: ContentOverview, display: Display) -> some View {
        switch overview {
        case .pdf(let pdf):
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 125), spacing: 8)], spacing: 8) {
                ForEach(pdf.pages, id: \.number) { page in
                    VStack(alignment: .leading, spacing: 6) {
                        if let thumbnails = model.thumbnails {
                            ContentSelectionPDFThumbnail(page: page.number, thumbnails: thumbnails)
                                .onTapGesture {
                                    toggle(page.number, checked: !selected.contains(page.number))
                                }
                        }
                        check(
                            page.number, title: numbered("Page %d", page.number), detail: page.label ?? "")
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(rowBackground)
                }
            }
        case .spreadsheet(let sheets):
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(sheets.sheets, id: \.index) { sheet in
                    let visibility = NSLocalizedString(sheet.visibility.rawValue, comment: "")
                    let availability =
                        sheet.isReadable
                        ? visibility
                        : visibility + " · " + NSLocalizedString("Unavailable sheet type", comment: "")
                    VStack(alignment: .leading, spacing: 6) {
                        check(sheet.index, title: "\(sheet.index) · \(sheet.name)", detail: availability)
                        if let rows = display.sheetPreviews[sheet.index] {
                            sheetSample(rows)
                        }
                    }
                    .padding(8).background(rowBackground).disabled(!sheet.isReadable)
                }
            }
        case .presentation(let presentation):
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 8, alignment: .top)], spacing: 8) {
                ForEach(presentation.slides, id: \.number) { slide in
                    VStack(alignment: .leading, spacing: 6) {
                        check(
                            slide.number,
                            title:
                                "\(slide.number) · \(slide.title ?? NSLocalizedString("Untitled slide", comment: ""))",
                            detail: slide.hasNotes
                                ? NSLocalizedString("Notes container present (may be empty)", comment: "")
                                : "")
                        if let sample = slide.bodyPreview, !sample.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(sample.indices, id: \.self) { index in
                                    Text(verbatim: sample[index]).lineLimit(2)
                                }
                            }.font(.caption).foregroundStyle(.secondary)
                                .padding(.leading, 20)
                                .accessibilityElement(children: .contain).accessibilityLabel("Slide text")
                        }
                    }
                    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(rowBackground)
                }
            }
        case .epub(let epub):
            epubList(epub, display: display)
        case .complete:
            EmptyView()
        }
    }

    private func epubList(_ epub: EPUBContentSummary, display: Display) -> some View {
        LazyVStack(alignment: .leading, spacing: 8) {
            if !display.navigation.isEmpty {
                DisclosureGroup("Table of Contents", isExpanded: $contentsExpanded) {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(display.navigation) { item in
                            let entry = item.entry
                            let chapter = numbered("Chapter %d", entry.chapter)
                            check(
                                entry.chapter, title: entry.title.isEmpty ? chapter : entry.title,
                                detail: entry.title.isEmpty ? "" : chapter
                            )
                            .padding(.leading, CGFloat(min(10, max(0, entry.depth ?? 0))) * 12)
                            .disabled(!display.choices.available.contains(entry.chapter))
                        }
                    }.padding(.vertical, 4)
                }
            }
            Text("Chapters").font(.callout).fontWeight(.medium)
            ForEach(epub.chapters, id: \.number) { chapter in
                let kind = NSLocalizedString(
                    chapter.isLinear ? "Primary content" : "Supplementary content", comment: "")
                check(
                    chapter.number, title: "\(chapter.number) · \(chapter.title ?? chapter.path)",
                    detail: kind + (chapter.title == nil ? "" : " · " + chapter.path)
                )
                .padding(8).background(rowBackground).disabled(!chapter.isReadable)
            }
            Text("Chapters select whole spine files. Navigation fragments are for orientation only.")
                .font(.caption).foregroundStyle(.secondary)
            if epub.navigationTruncated {
                Text("Navigation overview limited.").font(.caption).foregroundStyle(.secondary)
            }
            if !epub.diagnostics.isEmpty {
                Text(
                    verbatim: epub.diagnostics.map {
                        $0.forDisplay(german: Bundle.main.preferredLocalizations.first == "de").message
                    }.joined(separator: "\n")
                ).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }
        }
    }

    private func sheetSample(_ rows: [[String]]) -> some View {
        let columns = rows.map(\.count).max() ?? 0
        return Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                cellSample("")
                ForEach(0..<columns, id: \.self) { index in
                    cellSample(String(UnicodeScalar(65 + index)!), header: true)
                }
            }
            ForEach(rows.indices, id: \.self) { index in
                GridRow {
                    cellSample(String(index + 1), header: true)
                    ForEach(0..<columns, id: \.self) { column in
                        cellSample(column < rows[index].count ? rows[index][column] : "")
                    }
                }
            }
        }
        .font(.caption).clipShape(RoundedRectangle(cornerRadius: 4))
        .padding(.leading, 20)
        .accessibilityElement(children: .contain).accessibilityLabel("Cell preview")
    }

    private func cellSample(_ value: String, header: Bool = false) -> some View {
        Text(verbatim: value).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 3)
            .frame(maxWidth: 145, alignment: .leading)
            .background(header ? Color.primary.opacity(0.06) : Color(nsColor: .textBackgroundColor))
            .border(Color.primary.opacity(0.08), width: 0.5)
            .help(value)
    }

    private func check(_ number: Int, title: String, detail: String) -> some View {
        Toggle(
            isOn: Binding(get: { selected.contains(number) }, set: { toggle(number, checked: $0) })
        ) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).fontWeight(.medium)
                if !detail.isEmpty {
                    Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.checkbox)
        .accessibilityLabel(Text(verbatim: title + (detail.isEmpty ? "" : " · " + detail)))
    }

    @ViewBuilder private func selectionStatus(_ display: Display) -> some View {
        if display.overviewLimited {
            Text("The list shows only the first items. Enter numbers to select later items.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if !isVerified {
            Text("The source could not be verified. Read the content overview again.").foregroundStyle(.red)
        } else if let quickError {
            Text(verbatim: quickError).font(.callout).foregroundStyle(.red)
                .accessibilityIdentifier("selectionValidation")
        } else if case .failure(let error) = selection {
            Text(verbatim: error.localizedDescription).font(.callout).foregroundStyle(.red)
                .accessibilityIdentifier("selectionValidation")
        } else {
            Text(
                verbatim: String(
                    format: NSLocalizedString("%d of %d selected", comment: ""), selected.count,
                    display.choices.available.count)
            )
            .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var rowBackground: some View {
        RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.035))
    }

    private func numbered(_ key: String, _ number: Int) -> String {
        String(format: NSLocalizedString(key, comment: ""), number)
    }
    private func updatePositions(_ text: String, choices: ContentSelectionChoices) {
        quickError = nil
        positions = text
        parsed = Result { try choices.parse(text) }
    }
    private func apply(_ choices: ContentSelectionChoices, positions: () throws -> IndexSet) {
        do {
            updatePositions(try choices.expression(for: positions()), choices: choices)
        } catch {
            quickError = error.localizedDescription
        }
    }
    private func toggle(_ number: Int, checked: Bool) {
        guard let choices = display?.choices, choices.available.contains(number) else { return }
        var values = selected
        if checked { values.insert(number) } else { values.remove(number) }
        apply(choices, positions: { values })
    }
}

private struct ContentSelectionPDFThumbnail: View {
    let page: Int
    let thumbnails: ContentSelectionThumbnails
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .textBackgroundColor))
            if let image {
                Image(nsImage: image).resizable().scaledToFit().padding(4)
            } else {
                Image(systemName: "doc").font(.title2).foregroundStyle(.secondary)
            }
        }
        .frame(height: 95)
        .contentShape(Rectangle())
        .accessibilityHidden(true)
        .task(id: ObjectIdentifier(thumbnails)) {
            image = nil
            if let data = await thumbnails.image(for: page), !Task.isCancelled {
                image = NSImage(data: data)
            }
        }
    }
}
