import AppKit
import SwiftUI
import WebKit
import PoorMansTextCore
import PoorMansTextAppSupport

struct MarkdownPreviewPane: View {
    let preview: MarkdownPreview
    let result: ConversionResult
    let target: ConversionTextRange?
    let targetRequest: Int
    let onInvalidated: () -> Void
    @State private var section: MarkdownPreviewSection
    @State private var rendered: RenderedMarkdownPreview?
    @State private var assets: PreviewAssets?
    @State private var mode = 0
    @State private var query = ""
    @State private var searchRequest = 0
    @State private var backwards = false
    @State private var lastMatch: Range<Int>?
    @State private var sourceSelection: NSRange?
    @State private var selectionRequest = 0
    @State private var readTask: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var reading = false
    @State private var changed = false
    @State private var readError: LocalizedStringKey?
    @State private var confirmedTarget: ConversionTextRange?
    @State private var renderedAnchor: String?
    @State private var targetFailed = false
    @State private var targetPartial = false
    @State private var matchMissing = false
    @State private var imageFailed = false
    @State private var loading = true
    @State private var selectedFile: LocalFileSelection?
    @FocusState private var searchFocused: Bool

    init(
        preview: MarkdownPreview, result: ConversionResult, target: ConversionTextRange? = nil,
        targetRequest: Int = 0, onInvalidated: @escaping () -> Void = {}
    ) {
        self.preview = preview
        self.result = result
        self.target = target
        self.targetRequest = targetRequest
        self.onInvalidated = onInvalidated
        _section = State(initialValue: preview.firstSection)
    }

    private var firstSection: Bool {
        section.offset == 0 && section.endOffset == preview.firstSection.endOffset
    }
    private var showRendered: Bool { firstSection && mode == 0 }
    private var anchor: String? { firstSection && !changed ? renderedAnchor : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PreviewToolbarLayout {
                modePicker
                HStack(spacing: 10) { searchControls }
            }
            if preview.truncated { sectionControls }
            if let assets, !assets.localFiles.isEmpty {
                DisclosureGroup("Local files") {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(assets.localFiles, id: \.self) { path in
                                Button(path) { selectedFile = LocalFileSelection(path: path) }
                                    .accessibilityIdentifier("previewFile-" + path)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 100)
                    if assets.filesTruncated {
                        Text(
                            "The file list is limited to 1,024 entries. All files remain in the output folder."
                        ).font(.caption)
                    }
                }
            }
            ZStack {
                if !showRendered {
                    PreviewSourceView(
                        text: section.text, offset: section.offset, query: preview.truncated ? "" : query,
                        request: searchRequest, backwards: backwards,
                        target: sourceSelection, targetRequest: selectionRequest,
                        missing: { matchMissing = $0 })
                } else if let rendered {
                    PreviewWebView(
                        rendered: rendered, assets: assets, query: preview.truncated ? "" : query,
                        request: searchRequest, backwards: backwards,
                        anchor: anchor, anchorRequest: targetRequest,
                        missing: { absent in if !preview.truncated { matchMissing = absent } },
                        imageFailed: { imageFailed = true })
                }
                if loading && showRendered { ProgressView("Loading preview…") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.2)))
            VStack(alignment: .leading, spacing: 3) {
                if showRendered {
                    if rendered?.limited == true {
                        Text("Rendered preview limited. The Markdown file remains complete.")
                    }
                    if rendered?.hasLiteralHTML == true { Text("HTML is shown as text in the preview.") }
                    if rendered?.hasUnsupportedMarkup == true {
                        Text("Some Markdown extensions are shown as text.")
                    }
                    if rendered?.unavailableImageCount ?? 0 > 0 || imageFailed {
                        Text("Some images are unavailable in the preview.")
                    }
                }
                if changed {
                    Text("The Markdown file changed. Reopen the preview to read the current file.")
                        .foregroundStyle(.orange)
                } else if let readError {
                    Text(readError).foregroundStyle(.orange)
                } else if targetFailed
                    || (showRendered && rendered != nil && confirmedTarget != nil && anchor == nil)
                {
                    Text("The preview position cannot be verified or is outside this excerpt.")
                }
                if targetPartial { Text("Showing the start of this verified position.") }
                if matchMissing, !query.isEmpty {
                    Text(preview.truncated ? "No match in the Markdown file." : "No match in this preview.")
                }
                if showRendered { Text("Links are inactive in the preview.") }
            }.font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: query) { _ in
            if preview.truncated {
                cancelRead()
                lastMatch = nil
                sourceSelection = nil
                readError = nil
                matchMissing = false
            } else {
                find(backwards: false)
            }
        }
        .onChange(of: target) { _ in revealTarget() }
        .onChange(of: targetRequest) { _ in revealTarget() }
        .onDisappear { cancelRead() }
        .sheet(item: $selectedFile) { file in
            LocalFilePreviewPane(path: file.path, assets: assets)
        }
        .task(id: preview.id) {
            guard !Task.isCancelled else { return }
            cancelRead()
            section = preview.firstSection
            sourceSelection = nil
            rendered = nil
            assets = nil
            changed = false
            lastMatch = nil
            readError = nil
            loading = true
            imageFailed = false
            matchMissing = false
            revealTarget()
            let result = result, text = preview.text
            let unavailable = NSLocalizedString("Image unavailable in preview", comment: "")
            let limit = NSLocalizedString("Rendered preview limited", comment: "")
            let metadata = NSLocalizedString("Document metadata", comment: "")
            let language = Bundle.main.preferredLocalizations.first?.hasPrefix("de") == true ? "de" : "en"
            let render = Task.detached(priority: .userInitiated) {
                let assets = try? PreviewAssets(
                    outputDirectory: result.outputDirectory, assets: result.assets)
                return (
                    RenderedMarkdownPreview.render(
                        text, assets: assets, imageUnavailable: unavailable, limitMessage: limit,
                        metadataTitle: metadata, language: language), assets
                )
            }
            let prepared = await withTaskCancellationHandler(
                operation: { await render.value }, onCancel: { render.cancel() })
            guard !Task.isCancelled else { return }
            rendered = prepared.0
            updateRenderedAnchor()
            assets = prepared.1
            loading = false
        }
    }

    private var modePicker: some View {
        Picker(
            "Preview view", selection: Binding(get: { firstSection ? mode : 1 }, set: { mode = $0 })
        ) {
            Text("Rendered").tag(0)
            Text("Markdown").tag(1)
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 210)
        .disabled(!firstSection)
        .help(firstSection ? "Preview view" : "Later excerpts use Markdown source view.")
    }

    private var sectionControls: some View {
        HStack(spacing: 8) {
            Button {
                turn(backwards: true)
            } label: {
                Image(systemName: "chevron.left")
            }
            .help("Previous excerpt").accessibilityLabel("Previous excerpt")
            .disabled(section.offset == 0 || changed)
            Button {
                turn(backwards: false)
            } label: {
                Image(systemName: "chevron.right")
            }
            .help("Next excerpt").accessibilityLabel("Next excerpt")
            .disabled(section.endOffset >= preview.byteCount || changed)
            Text(
                verbatim: String(
                    format: NSLocalizedString("Bytes %@–%@ of %@", comment: ""),
                    (section.offset + 1).formatted(), section.endOffset.formatted(),
                    preview.byteCount.formatted())
            )
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            if reading { ProgressView().controlSize(.small).accessibilityLabel("Reading Markdown…") }
        }
        .controlSize(.small)
    }

    @ViewBuilder private var searchControls: some View {
        let label: LocalizedStringKey = preview.truncated ? "Find in Markdown file" : "Find in preview"
        Button {
            searchFocused = true
        } label: {
            Image(systemName: "magnifyingglass")
        }
        .keyboardShortcut("f", modifiers: .command).help(Text(label)).accessibilityLabel(Text(label))
        TextField(label, text: $query)
            .textFieldStyle(.roundedBorder).frame(minWidth: 130, maxWidth: 220)
            .focused($searchFocused)
            .onSubmit { find(backwards: false) }
            .disabled(changed)
        Button {
            find(backwards: true)
        } label: {
            Image(systemName: "chevron.up")
        }
        .help("Previous match").accessibilityLabel(Text("Previous match")).disabled(query.isEmpty || changed)
        Button {
            find(backwards: false)
        } label: {
            Image(systemName: "chevron.down")
        }
        .help("Next match").accessibilityLabel(Text("Next match")).disabled(query.isEmpty || changed)
    }

    private func turn(backwards: Bool) {
        let preview = preview, section = section
        read({ try preview.adjacent(to: section, backwards: backwards) }) { next in
            self.section = next
            sourceSelection = nil
            lastMatch = nil
            targetFailed = false
            targetPartial = false
        }
    }

    private func revealTarget() {
        targetFailed = false
        targetPartial = false
        confirmedTarget = nil
        renderedAnchor = nil
        guard let target else {
            if lastMatch == nil {
                cancelRead()
                sourceSelection = nil
            }
            return
        }
        guard !changed, let range = preview.verifiedByteRange(for: target) else {
            targetFailed = true
            return
        }
        let preview = preview
        read({ try preview.verifiedSection(for: target) }) { verified in
            guard let verified, let selection = verified.visibleSelection(for: range) else {
                targetFailed = true
                return
            }
            section = verified
            confirmedTarget = target
            targetPartial = range.upperBound > verified.endOffset
            updateRenderedAnchor()
            if targetPartial { mode = 1 }
            sourceSelection = selection
            selectionRequest += 1
            lastMatch = nil
        }
    }

    private func updateRenderedAnchor() {
        guard firstSection, !targetPartial, let confirmedTarget else {
            renderedAnchor = nil
            return
        }
        renderedAnchor = rendered?.anchor(for: confirmedTarget)?.id
    }

    private func find(backwards: Bool) {
        self.backwards = backwards
        guard preview.truncated else {
            searchRequest += 1
            return
        }
        let preview = preview, query = query
        guard !changed, !query.isEmpty else { return }
        let start =
            backwards
            ? lastMatch?.lowerBound ?? section.endOffset : lastMatch?.upperBound ?? section.offset
        read({ try preview.find(query, from: start, backwards: backwards) }) { match in
            matchMissing = match == nil
            guard let match else { return }
            section = match.section
            mode = 1
            lastMatch = match.bytes
            sourceSelection = match.section.selection(for: match.bytes)
            selectionRequest += 1
            targetFailed = false
            targetPartial = false
        }
    }

    private func read<Value: Sendable>(
        _ operation: @escaping @Sendable () throws -> Value, onValue: @escaping (Value) -> Void
    ) {
        cancelRead()
        let current = generation
        readError = nil
        matchMissing = false
        reading = true
        let work = Task.detached(priority: .userInitiated, operation: operation)
        readTask = Task {
            defer {
                if generation == current {
                    reading = false
                    readTask = nil
                }
            }
            do {
                let value = try await withTaskCancellationHandler(
                    operation: { try await work.value }, onCancel: { work.cancel() })
                guard generation == current, !Task.isCancelled else { return }
                onValue(value)
            } catch {
                guard generation == current, !Task.isCancelled else { return }
                switch error {
                case MarkdownPreview.ReadFailure.changed:
                    changed = true
                    sourceSelection = nil
                    targetPartial = false
                    onInvalidated()
                case MarkdownPreview.ReadFailure.queryTooLong:
                    readError = "Use a shorter search term (up to 2 KiB)."
                default:
                    readError = "This Markdown excerpt could not be read as UTF-8."
                }
            }
        }
    }

    private func cancelRead() {
        generation = UUID()
        readTask?.cancel()
        readTask = nil
        reading = false
    }
}

private struct LocalFileSelection: Identifiable {
    let path: String
    var id: String { path }
}

private struct LocalFilePreviewPane: View {
    let path: String
    let assets: PreviewAssets?
    @Environment(\.dismiss) private var dismiss
    @State private var content: LocalFilePreview?
    @State private var failed = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: path).font(.headline).textSelection(.enabled).lineLimit(2)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if failed {
                Text("This local file is unavailable or exceeds the preview limit.")
            } else if let content {
                switch content {
                case .image(let data), .pdf(let data, _):
                    if let image = NSImage(data: data) {
                        Image(nsImage: image).resizable().scaledToFit().frame(
                            maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if case .pdf(_, let count) = content {
                        Text(
                            String(
                                format: NSLocalizedString(
                                    "PDF preview: page 1 of %d. Links and actions are inactive.", comment: ""),
                                count)
                        )
                        .font(.caption).foregroundStyle(.secondary)
                    }
                case .text(let text, let truncated):
                    ScrollView([.horizontal, .vertical]) {
                        Text(verbatim: text).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    }
                    if truncated {
                        Text("Preview limited to 256 KiB. Open the file to read all text.").font(.caption)
                    }
                case .unsupported:
                    Text(
                        "No safe preview is available for this file type. The original attachment remains in the output folder."
                    )
                }
            } else {
                ProgressView("Loading preview…")
            }
        }
        .padding(20).frame(
            minWidth: 440, idealWidth: 620, minHeight: 340, idealHeight: 500, alignment: .topLeading
        )
        .task(id: path) {
            let assets = assets, path = path
            let result = await Task.detached(priority: .userInitiated) { try? assets?.previewFile(path) }
                .value
            guard !Task.isCancelled else { return }
            content = result
            failed = result == nil
        }
    }
}

/// Ein einziges Suchfeld behält den Fokus auch beim Umbruch. Zwei gleichzeitig
/// vermessene FocusState-Bindungen in ViewThatFits können ältere SwiftUI-
/// Bedienungshilfen in einen zyklischen Präferenzgraphen führen.
private struct PreviewToolbarLayout: Layout {
    private let gap: CGFloat = 10
    private func metrics(_ width: CGFloat?, _ subviews: Subviews) -> (
        width: CGFloat, mode: CGSize, search: CGSize, stacked: Bool
    ) {
        let mode = subviews[0].sizeThatFits(.unspecified)
        let minimum = subviews[1].sizeThatFits(.zero)
        let ideal = subviews[1].sizeThatFits(.unspecified)
        let proposed = width.flatMap { $0.isFinite ? $0 : nil }
        let width = max(max(mode.width, minimum.width), proposed ?? (mode.width + gap + ideal.width))
        let stacked = mode.width + gap + minimum.width > width
        let searchWidth = max(minimum.width, stacked ? width : width - mode.width - gap)
        let search = subviews[1].sizeThatFits(ProposedViewSize(width: searchWidth, height: nil))
        return (width, mode, search, stacked)
    }
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let value = metrics(proposal.width, subviews)
        return CGSize(
            width: value.width,
            height: value.stacked
                ? value.mode.height + gap + value.search.height : max(value.mode.height, value.search.height))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let value = metrics(bounds.width, subviews)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(value.mode))
        let point = CGPoint(
            x: value.stacked ? bounds.minX : bounds.maxX - value.search.width,
            y: value.stacked ? bounds.minY + value.mode.height + gap : bounds.minY)
        subviews[1].place(at: point, anchor: .topLeading, proposal: ProposedViewSize(value.search))
    }
}

private struct PreviewSourceView: NSViewRepresentable {
    let text: String
    let offset: Int
    let query: String
    let request: Int
    let backwards: Bool
    let target: NSRange?
    let targetRequest: Int
    let missing: (Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let view = NSTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textColor = .textColor
        view.backgroundColor = .textBackgroundColor
        view.textContainerInset = NSSize(width: 12, height: 12)
        view.isHorizontallyResizable = true
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let scroll = NSScrollView()
        scroll.documentView = view
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let newText = !view.string.utf8.elementsEqual(text.utf8)
        let changed = newText || context.coordinator.offset != offset
        if changed {
            if newText { view.string = text }
            context.coordinator.offset = offset
            context.coordinator.lastRequest = -1
        }
        if changed || context.coordinator.target != target
            || context.coordinator.targetRequest != targetRequest,
            let target
        {
            view.setSelectedRange(target)
            view.scrollRangeToVisible(target)
        } else if changed {
            let beginning = NSRange(location: 0, length: 0)
            view.setSelectedRange(beginning)
            view.scrollRangeToVisible(beginning)
        } else if target == nil, context.coordinator.target != nil {
            let current = min(view.selectedRange().location, (text as NSString).length)
            view.setSelectedRange(NSRange(location: current, length: 0))
        }
        context.coordinator.target = target
        context.coordinator.targetRequest = targetRequest
        guard context.coordinator.lastRequest != request else { return }
        context.coordinator.lastRequest = request
        guard !query.isEmpty else { return }
        let source = text as NSString
        let actual = view.selectedRange()
        let selection =
            actual.location != NSNotFound && actual.location <= source.length
                && actual.length <= source.length - actual.location ? actual : NSRange(location: 0, length: 0)
        let start = backwards ? selection.location : min(source.length, NSMaxRange(selection))
        let options: NSString.CompareOptions =
            backwards ? [.caseInsensitive, .backwards] : [.caseInsensitive]
        let range =
            backwards
            ? NSRange(location: 0, length: start) : NSRange(location: start, length: source.length - start)
        var found = source.range(of: query, options: options, range: range)
        if found.location == NSNotFound { found = source.range(of: query, options: options) }
        if found.location != NSNotFound, NSMaxRange(found) <= source.length {
            view.setSelectedRange(found)
            view.scrollRangeToVisible(found)
        }
        let absent = found.location == NSNotFound
        DispatchQueue.main.async { missing(absent) }
    }
    final class Coordinator {
        var offset = -1
        var lastRequest = -1
        var target: NSRange?
        var targetRequest = -1
    }
}

private struct PreviewWebView: NSViewRepresentable {
    let rendered: RenderedMarkdownPreview
    let assets: PreviewAssets?
    let query: String
    let request: Int
    let backwards: Bool
    let anchor: String?
    let anchorRequest: Int
    let missing: (Bool) -> Void
    let imageFailed: () -> Void
    func makeCoordinator() -> PreviewWebCoordinator { PreviewWebCoordinator() }
    func makeNSView(context: Context) -> WKWebView { context.coordinator.makeWebView() }
    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.onMissing = missing
        context.coordinator.onImageFailed = imageFailed
        context.coordinator.update(
            view, rendered: rendered, assets: assets, query: query, request: request, backwards: backwards,
            anchor: anchor, anchorRequest: anchorRequest)
    }
}
