import PoorMansTextCore
import PoorMansTextAppSupport
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var activeSheet: Sheet?
    @State private var previewPresentationID: UUID?
    @State private var activeOffer: InstallOffer?
    @State private var activeAlert: InstallAlert?
    @State private var isDropTargeted = false
    @State private var collectionQuery = ""
    @State var showsOptions = false
    @State private var showsQueue = false
    @State private var pendingInstall: ToolRequest?
    private enum ToolRequest { case commandLine, pandoc }
    @State private var showsFormats = false
    @State private var showsReceipts = false
    @State private var initialDiagnostic: Int?
    @State private var selectedBatchIDs: Set<String> = []
    @State private var showDetails = false

    private enum PreviewMode {
        case preview
        case comparison
    }

    private enum Sheet: Identifiable {
        case preview(PreviewMode, UUID)
        case contentSelection(ContentSelectionTicket)

        var id: UUID {
            switch self {
            case .preview(_, let id): id
            case .contentSelection(let ticket): ticket.id
            }
        }
    }

    private enum InstallOffer {
        case pandoc(PandocInstaller.Offer)
        case commandLine

        var title: LocalizedStringKey {
            switch self {
            case .pandoc(.manualGuidance): "Pandoc Required"
            case .pandoc(.homebrewInstall): "Install Pandoc?"
            case .commandLine: "Install Command-Line Tool?"
            }
        }
    }

    private enum InstallAlert {
        case pandocInstalled
        case pandocFailed(String)
        case commandLineInstalled
        case commandLineFailed(String)

        var title: LocalizedStringKey {
            switch self {
            case .pandocInstalled: "Pandoc Installed"
            case .pandocFailed: "Pandoc Installation Failed"
            case .commandLineInstalled: "Command-Line Tool Installed"
            case .commandLineFailed: "Command-Line Installation Failed"
            }
        }
    }

    private var previewAvailable: Bool { model.preview != nil || model.isLoadingPreview }

    private var isShowingInstallOffer: Binding<Bool> {
        Binding(get: { activeOffer != nil }, set: { if !$0 { activeOffer = nil } })
    }

    private var isShowingInstallAlert: Binding<Bool> {
        Binding(get: { activeAlert != nil }, set: { if !$0 { activeAlert = nil } })
    }

    var body: some View {
        GeometryReader { area in
            VStack(spacing: 12) {
                if (model.isConverting && model.acceptsQueuedFiles) || !model.pendingJobs.isEmpty
                    || !model.previousJobs.isEmpty
                {
                    HStack {
                        if model.acceptsQueuedFiles {
                            Button("Add Files…") { model.chooseQueuedFiles() }
                                .help(
                                    "Add files or folders with the current settings. You can also drop files here."
                                )
                        }
                        Spacer()
                        if model.queuePaused { Text("Paused").foregroundStyle(.secondary) }
                        Button {
                            showsQueue = true
                        } label: {
                            Label(
                                String(
                                    format: NSLocalizedString("Queue (%d)", comment: ""),
                                    model.pendingJobs.count),
                                systemImage: "list.bullet")
                        }.help("Reorder, pause or remove waiting jobs and inspect earlier results.")
                    }
                }
                if showsOptions, case .idle = model.state {
                    ConversionOptionsView(
                        settings: model.settings,
                        acceptsNewDocuments: model.acceptsNewDocuments,
                        chooseDestinationFolder: model.chooseDestinationFolder,
                        done: { showsOptions = false })
                } else {
                    if case .batchFinished(let items) = model.state {
                        finishedBatch(items, wide: area.size.width >= 1_000)
                    } else if case .idle = model.state {
                        ViewThatFits(in: .vertical) {
                            startPane
                            ScrollView { startPane }
                        }
                    } else {
                        ScrollView {
                            dropArea.frame(minHeight: max(0, area.size.height - 44))
                        }
                    }
                }
            }
            .padding(18)
            .frame(width: area.size.width, height: area.size.height)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(minWidth: 560, minHeight: 430)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Task", selection: $showsReceipts) {
                    Text("Convert").tag(false)
                    Text("Receipts").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .disabled(!idle || showsOptions)
                .accessibilityIdentifier("documentTask")
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showsFormats = true
                } label: {
                    Label("Formats and Tools", systemImage: "info.circle")
                }
                .help("Check which formats are available and install optional tools.")
                .disabled(!idle || showsOptions)
                .accessibilityIdentifier("formatCatalog")
            }
        }
        .onChange(of: model.isConverting) { started in
            if started {
                selectedBatchIDs = []
                showsOptions = false
                showsReceipts = false
                showDetails = false
            }
        }
        .onChange(of: model.preflight != nil) { if $0 { showsQueue = false } }
        .sheet(isPresented: $showsQueue) { ConversionQueueView().environmentObject(model) }
        .sheet(
            isPresented: Binding(
                get: { model.preflight != nil && !showsQueue },
                set: {
                    if !$0 && !showsQueue { model.decidePlan(.cancel) }
                })
        ) {
            if let plan = model.preflight {
                BatchPlanView(plan: plan, decide: model.decidePlan)
            }
        }
        .sheet(
            isPresented: $showsFormats,
            onDismiss: {
                switch pendingInstall {
                case .commandLine: prepareCLIInstallationOffer()
                case .pandoc: preparePandocOffer()
                case nil: break
                }
                pendingInstall = nil
            }
        ) {
            FormatCatalogView(
                pandoc: {
                    pendingInstall = .pandoc
                    showsFormats = false
                },
                commandLine: {
                    pendingInstall = .commandLine
                    showsFormats = false
                })
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .preview(let mode, let id):
                previewSheet(mode, id: id)
                    .onDisappear { closePreview(id: id) }
            case .contentSelection(let ticket):
                ContentSelectionView(input: ticket.input).environmentObject(model).id(ticket.id)
            }
        }
        .onChange(of: previewAvailable) { available in
            if !available, !previewAvailable, case .preview = activeSheet { activeSheet = nil }
        }
        .confirmationDialog(
            activeOffer?.title ?? "",
            isPresented: isShowingInstallOffer,
            titleVisibility: .visible,
            presenting: activeOffer
        ) { offer in
            switch offer {
            case .pandoc(.homebrewInstall(let brewExecutable)):
                Button("Install with Homebrew") { installPandoc(brewExecutable: brewExecutable) }
            case .pandoc(.manualGuidance):
                Button("Show Install Help") {
                    NSWorkspace.shared.open(PandocInstaller.installationHelpURL)
                }
            case .commandLine:
                Button("Install") { installCLI() }
            }
            Button("Cancel", role: .cancel) { activeOffer = nil }
        } message: { offer in
            switch offer {
            case .pandoc(let installation):
                Text(verbatim: pandocOfferMessage(installation))
            case .commandLine:
                Text(
                    "Make poormans-text available in Terminal by linking it to the copy embedded in this app."
                )
            }
        }
        .alert(activeAlert?.title ?? "", isPresented: isShowingInstallAlert, presenting: activeAlert) {
            alert in
            switch alert {
            case .commandLineInstalled, .pandocInstalled: Button("OK") { activeAlert = nil }
            case .pandocFailed, .commandLineFailed: Button("OK", role: .cancel) { activeAlert = nil }
            }
        } message: { alert in
            switch alert {
            case .pandocInstalled:
                Text("Pandoc is ready to use.")
            case .commandLineInstalled:
                Text("You can use poormans-text in Terminal.")
            case .pandocFailed(let message), .commandLineFailed(let message):
                Text(message)
            }
        }
    }

    private func pandocOfferMessage(_ installation: PandocInstaller.Offer) -> String {
        let formats = String(
            localized:
                "Pandoc is required for word-processing documents, HTML, e-books, text markups, ODM master documents, ENEX, and the HTML parts of email. Spreadsheets, CSV, PDF, and images work without it."
        )
        let guidance: String
        switch installation {
        case .homebrewInstall:
            guidance = String(localized: "Installing with Homebrew can take a few minutes.")
        case .manualGuidance:
            guidance = String(localized: "The Pandoc website offers an official installer.")
        }
        return formats + "\n\n" + guidance
    }

    private func previewSheet(_ mode: PreviewMode, id: UUID) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(mode == .comparison ? "Compare source and result" : "Preview").font(.headline)
                if let result = model.selectedResult {
                    Text(verbatim: result.inputURL.lastPathComponent)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            if let preview = model.preview, let result = model.selectedOutput {
                switch mode {
                case .preview: MarkdownPreviewPane(preview: preview, result: result)
                case .comparison:
                    ConversionComparisonPane(
                        preview: preview, result: result, initialDiagnostic: initialDiagnostic)
                }
            } else {
                ProgressView("Loading preview…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Spacer()
                Button("Done") {
                    dismissPreview(id: id)
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(
            minWidth: 760, idealWidth: mode == .comparison ? 1080 : 800,
            minHeight: 560, idealHeight: mode == .comparison ? 760 : 560
        )
    }

    private func presentPreview(_ mode: PreviewMode, diagnostic: Int? = nil) {
        initialDiagnostic = diagnostic
        model.loadPreview()
        guard previewAvailable else { return }
        let id = UUID()
        previewPresentationID = id
        activeSheet = .preview(mode, id)
    }

    private func closePreview(id: UUID) {
        // Das Ende einer älteren Sheet-Animation darf eine neue Vorschau nicht schließen.
        guard previewPresentationID == id else { return }
        previewPresentationID = nil
        model.closePreview()
    }

    private func dismissPreview(id: UUID) {
        guard activeSheet?.id == id else { return }
        activeSheet = nil
        closePreview(id: id)
    }

    private var startPane: some View {
        VStack(spacing: 12) {
            if showsReceipts && !model.isInstallingPandoc {
                Spacer()
                Image(systemName: "doc.viewfinder").font(.system(size: 38)).foregroundStyle(.tint)
                Text("Read fields from PDF receipts").font(.title2.bold())
                Text("Mark fields on a sample PDF or use a saved template for several receipts.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                HStack {
                    Button("Create Template…") { chooseReceiptPDF(openWindow: openWindow) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    Button("Apply Template…") { openWindow(id: "receipt-batch") }
                }.controlSize(.large)
                Spacer()
            } else {
                dropArea
                if !model.isInstallingPandoc {
                    HStack(spacing: 22) {
                        Button {
                            guard model.acceptsNewDocuments, let input = AppModel.chooseSelectionDocument()
                            else { return }
                            activeSheet = .contentSelection(ContentSelectionTicket(input: input))
                        } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text("Select Parts…").fontWeight(.medium)
                                    Text("Pages, sheets, slides, chapters").font(.caption).foregroundStyle(
                                        .secondary)
                                }
                            } icon: {
                                Image(systemName: "checklist").foregroundStyle(.tint).font(.title2)
                            }
                        }.accessibilityIdentifier("selectionChoose")
                        Button {
                            model.pasteRichText()
                        } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text("Paste  ⌘V").fontWeight(.medium)
                                    Text("Text or image").font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "doc.on.clipboard").foregroundStyle(.tint).font(.title2)
                            }
                        }.accessibilityIdentifier("clipboardPaste")
                    }.buttonStyle(.plain).disabled(!model.acceptsNewDocuments)
                    if let message = model.actionMessage {
                        Text(message).font(.callout).textSelection(.enabled)
                    }
                    Divider()
                    DestinationControls(
                        settings: model.settings, chooseDestinationFolder: model.chooseDestinationFolder)
                    HStack {
                        ProfileControls(model: model)
                        Spacer(minLength: 4)
                        Button {
                            showsOptions = true
                        } label: {
                            Label("Options…", systemImage: "slider.horizontal.3")
                        }.accessibilityIdentifier("conversionOptions")
                    }.disabled(!model.acceptsNewDocuments)
                }
            }
        }
    }

    private var idle: Bool {
        if case .idle = model.state { return !model.isInstallingPandoc }
        return false
    }

    private var dropArea: some View {
        VStack(spacing: 11) {
            stateContent
            // Dateien aus Dock oder Doppelklick, die wegen laufender Arbeit
            // nicht angenommen wurden: sichtbar in jedem Zustand, nicht nur
            // bei einem Ergebnis.
            if let message = model.openRejectionMessage {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }
            if model.isConverting {
                if let progress = model.conversionProgress {
                    if let completed = progress.completed, let total = progress.total,
                        let unit = progress.unit
                    {
                        ProgressView(value: Double(completed), total: Double(max(total, 1)))
                        Text(
                            String(
                                format: NSLocalizedString("%@ %d of %d", comment: ""),
                                NSLocalizedString(unit.rawValue, comment: ""), min(completed + 1, total),
                                total))
                    } else {
                        Text(LocalizedStringKey(progress.phase.rawValue))
                    }
                }
                Button(model.cancellationRequested ? "Cancelling…" : "Cancel Conversion") {
                    model.cancelConversion()
                }
                .disabled(model.cancellationRequested)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(idle ? 17 : 6)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(
                    isDropTargeted ? Color.accentColor.opacity(0.13) : Color.primary.opacity(idle ? 0.025 : 0)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color.accentColor.opacity(idle ? 0.48 : 0),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 5])
                )
        )
        .animation(.easeInOut(duration: 0.16), value: isDropTargeted)
        .onDrop(
            of: [UTType.fileURL.identifier],
            isTargeted: $isDropTargeted
        ) { providers in
            model.acceptDrop(providers)
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch model.state {
        case .idle:
            // Während der Pandoc-Installation nimmt das Modell keine Dokumente
            // an. Das muss man sehen, sonst wirkt die Drop-Zone nur kaputt.
            if model.isInstallingPandoc {
                ProgressView()
                    .controlSize(.large)
                Text("Installing Pandoc…")
                    .font(.title3.bold())
                Text("Files are accepted again once the installation has finished.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 390)
                // Derselbe Weg wie beim Abbruch einer Umwandlung: Der Knopf
                // fordert den Abbruch an und sperrt sich, bis Homebrew weg ist.
                Button(model.isCancellingPandocInstallation ? "Cancelling…" : "Cancel Installation") {
                    model.cancelPandocInstallation()
                }
                .disabled(model.isCancellingPandocInstallation)
            } else {
                Image(systemName: "arrow.down.doc.fill")
                    .font(.system(size: 38, weight: .medium)).foregroundStyle(.tint).accessibilityHidden(true)
                Text("Drop files or a folder here").font(.title2.bold())
                Text(
                    LocalizedStringKey(
                        model.settings.values.showBatchPlan
                            ? "Review batches before converting. Originals are preserved."
                            : "Conversion starts immediately. Originals are preserved.")
                )
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("Choose Files…") { model.chooseDocument() }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    .disabled(!model.acceptsNewDocuments).keyboardShortcut(.defaultAction)
            }

        case .converting(let inputURL):
            ProgressView()
                .controlSize(.large)
            Text("Converting \(inputURL.lastPathComponent)…")
                .font(.title3.bold())
                .lineLimit(2)
            Text("The source document is left unchanged.")
                .foregroundStyle(.secondary)

        case .succeeded(let result):
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text(
                LocalizedStringKey(
                    model.clipboardDraft == nil
                        ? "Markdown created"
                        : model.clipboardDraft?.source.isImage == true
                            ? "Image ready to preview"
                            : model.clipboardDraft?.source.kind == .plainText
                                ? "Text ready to preview" : "Rich text ready to preview")
            )
            .font(.title3.bold())
            Text(
                model.clipboardDraft == nil
                    ? result.outputDirectory.lastPathComponent
                    : NSLocalizedString("Temporary result — choose how to keep it", comment: "")
            )
            .font(.body.monospaced())
            .lineLimit(2)
            .textSelection(.enabled)
            Text(assetSummary(result))
                .foregroundStyle(.secondary)
            if !result.warnings.isEmpty { warnings(result) }
            if model.clipboardDraft != nil {
                Button("Preview") { presentPreview(.preview) }
                    .accessibilityIdentifier("clipboardPreview")
                HStack(spacing: 12) {
                    Button("Save Markdown and Assets…") { model.chooseClipboardDestination() }
                        .keyboardShortcut(.defaultAction)
                    Button(
                        LocalizedStringKey(
                            model.clipboardDraft?.source.isImage == true
                                ? "Copy Recognized Text" : "Copy Markdown Only")
                    ) { Task { await model.copyMarkdown() } }.disabled(model.isCopying)
                }.controlSize(.large)
                Text(
                    LocalizedStringKey(
                        model.clipboardDraft?.source.isImage == true
                            ? "Copying keeps recognized text only and omits the image."
                            : "Copying keeps text only. Image links need a saved result with its assets.")
                )
                .font(.callout).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                Button("Discard") { model.reset() }.keyboardShortcut(.cancelAction)
                if let message = model.actionMessage { Text(message).font(.callout).textSelection(.enabled) }
            } else {
                resultActions
                HStack {
                    Button("Show in Finder") { model.revealResult() }
                        .keyboardShortcut(.defaultAction)
                    Button("Convert Another") { model.reset() }
                }.controlSize(.large)
            }

        case .convertingBatch(let progress):
            ProgressView(
                value: Double(progress.completed),
                total: Double(max(progress.total, 1))
            )
            .frame(maxWidth: 320)
            Text(
                String(
                    format: NSLocalizedString("Completed %d of %d documents", comment: ""),
                    progress.completed, progress.total))
            ForEach(model.runningJobs) { job in
                HStack {
                    Text(job.input.lastPathComponent).lineLimit(1)
                    if let value = job.progress, let unit = value.unit, let completed = value.completed,
                        let total = value.total
                    {
                        Text(
                            String(
                                format: NSLocalizedString("%@ %d of %d", comment: ""),
                                NSLocalizedString(unit.rawValue, comment: ""), min(completed + 1, total),
                                total))
                    } else if let value = job.progress {
                        Text(LocalizedStringKey(value.phase.rawValue))
                    }
                }
                .font(.caption)
            }
            Text(progress.current.lastPathComponent)
                .font(.title3.bold())
                .lineLimit(2)
            Text("The source documents are left unchanged.")
                .foregroundStyle(.secondary)
            if !progress.finished.isEmpty {
                // Im Fortschritt nur die letzten Einträge aufbauen. Nach Abschluss
                // ist die gesamte Liste mit Suche und Aktionen verfügbar.
                ForEach(progress.finished.suffix(4)) { item in
                    Label(
                        item.input.lastPathComponent,
                        systemImage: item.result == nil ? "exclamationmark.triangle" : "checkmark"
                    )
                    .lineLimit(1).font(.callout)
                }
            }

        case .batchFinished:
            EmptyView()

        case .copiedToClipboard(let outcome):
            Image(systemName: "doc.on.clipboard.fill")
                .font(.system(size: 48))
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text("Markdown copied to the clipboard")
                .font(.title3.bold())
            Text(clipboardSummary(outcome))
                .foregroundStyle(.secondary)
            if !outcome.warnings.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(outcome.warnings.enumerated()), id: \.offset) { _, warning in
                            Label(
                                ConversionWarning.displayText(
                                    warning, german: Bundle.main.preferredLocalizations.first == "de"),
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
            }
            Button("Done") {
                model.reset()
            }
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            pasteControls

        case .failed(let input, let message):
            Image(systemName: "xmark.octagon.fill")
                .font(.system(size: 32)).foregroundStyle(.red).accessibilityHidden(true)
            Text("Conversion failed").font(.title3.bold())
            if let input { Text(input.lastPathComponent).fontWeight(.medium).textSelection(.enabled) }
            failureDetail(message, input: input, recovery: model.recovery)
            if model.canRetryBatchPlanning {
                HStack {
                    if let input {
                        Button("Show Original") { NSWorkspace.shared.activateFileViewerSelecting([input]) }
                    }
                    Button("Retry") { model.retryFailed() }
                }.disabled(!model.acceptsNewDocuments)
            } else if let input {
                recoveryActions(input, model.recovery)
            }
            HStack {
                Button("Choose Files…") { model.chooseDocument() }.disabled(!model.acceptsNewDocuments)
                Button("Back") { model.reset() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private func failureDetail(_ message: String, input: URL?, recovery: ConversionRecovery?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(
                input.map { message.replacingOccurrences(of: $0.path, with: $0.lastPathComponent) } ?? message
            )
            .lineLimit(showDetails ? nil : 2).textSelection(.enabled)
            if input != nil {
                DisclosureGroup("Technical details", isExpanded: $showDetails) {
                    Text(verbatim: message).font(.caption.monospaced()).textSelection(.enabled)
                }
            }
        }.frame(maxWidth: 540)
    }

    @ViewBuilder private func recoveryActions(_ input: URL, _ category: ConversionRecovery?) -> some View {
        HStack {
            switch category {
            case .destination:
                Button("Use Free Name") { model.retryWithFreeName(input) }
                    .help("Retries this file without replacing an existing folder.")
                Button("Choose Another Name or Destination…") {
                    model.chooseAlternativeDestination(for: input)
                }
            case .source:
                Button("Show Original") { NSWorkspace.shared.activateFileViewerSelecting([input]) }
            case .pandoc:
                Button("Install Pandoc?") { preparePandocOffer() }
            case .timeout:
                Button("Retry with 30-Minute Limit") { model.retryWithExtendedTimeout(input) }
            case .retry, nil:
                EmptyView()
            }
            if category != .source {
                Button("Retry") { model.retryFailed(only: input) }
            }
        }.disabled(!model.acceptsNewDocuments)
    }

    private var pasteControls: some View {
        VStack(spacing: 6) {
            Button("Paste Text or Image") { model.pasteRichText() }
                .help("Imports text, rich text, or an image from the clipboard for conversion.")
                .disabled(!model.acceptsNewDocuments)
                .accessibilityIdentifier("clipboardPaste")
            Text("⌘V · Rich text, images and screenshots")
                .font(.caption).foregroundStyle(.secondary)
            if let message = model.actionMessage, model.clipboardDraft == nil {
                Text(message).font(.callout).textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private var resultActions: some View {
        if let result = model.selectedResult {
            if result.isCollection { collectionSelection(result).id(result.outputDirectory) }
            ViewThatFits(in: .horizontal) {
                HStack {
                    openResultButtons
                    inspectResultButtons
                }
                VStack(spacing: 8) {
                    HStack { openResultButtons }
                    HStack { inspectResultButtons }
                }
            }
        }
        if model.canRetryWithOCR {
            Button("Try OCR in a New Folder") { model.retryWithOCR() }
                .help("Recognize text locally in a separate result and keep the original conversion.")
        }
        if model.isCopying {
            ProgressView("Copying Markdown…").controlSize(.small)
        } else if let message = model.actionMessage {
            Text(message).font(.callout).textSelection(.enabled)
        }
    }

    private func collectionSelection(_ result: ConversionResult) -> some View {
        let documents = result.documents.filter {
            collectionQuery.isEmpty || $0.title.localizedCaseInsensitiveContains(collectionQuery)
                || String($0.sourceIndex) == collectionQuery
        }
        let countText =
            result.format == .enex && result.documents.count == 1
            ? NSLocalizedString("1 note", comment: "")
            : String(
                format: NSLocalizedString(
                    result.format == .mbox
                        ? "%d messages" : result.format == .enex ? "%d notes" : "%d documents", comment: ""),
                result.documents.count)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(countText).font(.headline)
                Spacer()
                Button("Overview") { model.selectCollectionDocument(nil) }
                    .accessibilityIdentifier("collectionOverview")
            }
            TextField(
                LocalizedStringKey(
                    result.format == .mbox
                        ? "Find a message" : result.format == .enex ? "Find a note" : "Find a document"),
                text: $collectionQuery
            )
            .textFieldStyle(.roundedBorder)
            .accessibilityIdentifier("collectionSearch")
            .help("Press Return to select the first match.")
            .onSubmit {
                if !collectionQuery.isEmpty, let document = documents.first {
                    model.selectCollectionDocument(document.sourceIndex)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(documents, id: \.sourceIndex) { document in
                        Button {
                            model.selectCollectionDocument(document.sourceIndex)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text("\(document.sourceIndex).").monospacedDigit().foregroundStyle(.secondary)
                                Text(verbatim: document.title).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                                if model.selectedDocumentIndex == document.sourceIndex {
                                    Image(systemName: "checkmark")
                                }
                            }.padding(6).frame(maxWidth: .infinity, alignment: .leading).contentShape(
                                Rectangle())
                        }
                        .buttonStyle(.plain)
                        .background(
                            model.selectedDocumentIndex == document.sourceIndex
                                ? Color.accentColor.opacity(0.15) : Color.clear
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .accessibilityIdentifier("collectionDocument-\(document.sourceIndex)")
                    }
                    if documents.isEmpty { Text("No matching documents.").foregroundStyle(.secondary) }
                }
            }.frame(height: 110)
            Text(
                model.selectedDocument.map { "\($0.sourceIndex). \($0.title)" }
                    ?? NSLocalizedString("Overview", comment: "")
            )
            .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            .accessibilityIdentifier("collectionSelected")
        }
        .frame(maxWidth: 520)
        .onAppear { collectionQuery = "" }
    }

    @ViewBuilder private var openResultButtons: some View {
        Button("Open Markdown") { model.openResult() }
        Button("Open in Fastra") { model.openResultInFastra() }
    }
    @ViewBuilder private var inspectResultButtons: some View {
        Button("Copy Markdown") { Task { await model.copyMarkdown() } }.disabled(model.isCopying)
            .help("Copies the entire selected Markdown file to the clipboard.")
        Button("Preview") { presentPreview(.preview) }
        if !model.isClipboardResult, model.selectedResult?.isCollection != true {
            Button("Compare") { presentPreview(.comparison) }
                .help("Opens the selected Markdown output beside its source.")
        }
        if model.selectedResult?.reportFile != nil { Button("Open Report") { model.openReport() } }
    }

    private func finishedBatch(_ items: [BatchItem], wide: Bool) -> some View {
        let selected = items.first { $0.id == model.selectedInput }
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text(batchSummary(succeeded: items.filter { $0.result != nil }.count, total: items.count))
                    .font(.title2.bold())
                BatchResultsView(items: items, selection: $selectedBatchIDs)
                    .environmentObject(model)
                if selectedBatchIDs.count > 1 {
                    Button("Show Selected in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(
                            items.filter { selectedBatchIDs.contains($0.id) }.compactMap {
                                $0.result?.markdownFile
                            })
                    }.disabled(!items.contains { selectedBatchIDs.contains($0.id) && $0.result != nil })
                } else if let selected, case .failed(let message) = selected.outcome {
                    ScrollView { failureDetail(message, input: selected.input, recovery: selected.recovery) }
                        .frame(maxHeight: showDetails ? 100 : 55)
                    recoveryActions(selected.input, selected.recovery)
                } else if let result = model.selectedResult {
                    Text(result.outputDirectory.path).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).font(.caption).foregroundStyle(.secondary)
                    if !result.warnings.isEmpty { warnings(result) }
                    if result.isCollection {
                        ScrollView { resultActions }.frame(maxHeight: 170)
                    } else {
                        resultActions
                    }
                }
                Divider()
                HStack {
                    Button("Convert More") { model.reset() }
                    if !model.failedInputs.isEmpty {
                        Button("Retry Failed Inputs") { model.retryFailed() }
                    }
                    Spacer()
                    Button("Show in Finder") { model.revealResult() }
                        .disabled(model.selectedResult == nil).keyboardShortcut(.defaultAction)
                }
            }.frame(minWidth: 518)
            if wide, let output = model.selectedOutput {
                Divider()
                Group {
                    if let preview = model.preview {
                        MarkdownPreviewPane(preview: preview, result: output)
                    } else if model.isLoadingPreview {
                        ProgressView()
                    } else {
                        Text("Preview").foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                .task(id: output.markdownFile) { if activeSheet == nil { model.loadPreview() } }
                .onChange(of: activeSheet?.id) { if $0 == nil { model.loadPreview() } }
            }
        }
    }

    private func warnings(_ result: ConversionResult) -> some View {
        let messages = result.warnings
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(result.diagnostics.indices, id: \.self) { index in
                    let warning = result.diagnostics[index]
                    let text = ConversionWarning.displayText(
                        messages[index],
                        german: Bundle.main.preferredLocalizations.first == "de")
                    if warning.location != nil && !result.isCollection && !model.isClipboardResult {
                        Button {
                            presentPreview(.comparison, diagnostic: index)
                        } label: {
                            Label(text, systemImage: "scope")
                        }.buttonStyle(.link).help("Compare this location with the original.")
                    } else {
                        Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                }
            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 68)
    }

    private func clipboardSummary(_ outcome: ClipboardOutcome) -> String {
        let lines = outcome.markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .count
        return lines == 1
            ? NSLocalizedString("1 line, ready to paste", comment: "")
            : String(format: NSLocalizedString("%d lines, ready to paste", comment: ""), lines)
    }

    private func batchSummary(succeeded: Int, total: Int) -> String {
        if succeeded == total {
            return total == 1
                ? NSLocalizedString("Markdown created", comment: "")
                : String(format: NSLocalizedString("%d documents converted", comment: ""), total)
        }
        return String(
            format: NSLocalizedString("%d of %d documents converted", comment: ""), succeeded, total)
    }

    private func assetSummary(_ result: ConversionResult) -> String {
        switch result.assets.count {
        case 0:
            NSLocalizedString("No asset files", comment: "")
        case 1:
            NSLocalizedString("1 asset file", comment: "")
        default:
            String(format: NSLocalizedString("%d asset files", comment: ""), result.assets.count)
        }
    }

    private func preparePandocOffer() {
        let offer = PandocInstaller.offer(
            pandocIsAvailable: ExternalToolResolver().isAvailable(.pandoc),
            installDeclined: false,
            brewExecutable: PandocInstaller.resolveHomebrew()
        )
        activeOffer = offer.map(InstallOffer.pandoc)
        if offer == nil { activeAlert = .pandocInstalled }
    }

    private func installPandoc(brewExecutable: URL) {
        activeOffer = nil

        // Der Installationszustand gehört ins Modell: nur dort können Drop-Zone,
        // Dateiauswahl und `onOpenURL` gemeinsam gesperrt werden.
        Task {
            do {
                // Nur der Aufruf, der die Installation wirklich ausgeführt hat,
                // darf Erfolg melden. Ein paralleler zweiter Aufruf läuft in die
                // Sperre des Modells und kehrt ohne Ergebnis zurück.
                if try await model.installPandoc(brewExecutable: brewExecutable) {
                    activeAlert = .pandocInstalled
                }
            } catch {
                activeAlert = .pandocFailed(AppErrorMessage.describe(error))
            }
        }
    }

    private func prepareCLIInstallationOffer() {
        guard
            Bundle.main.bundleURL.deletingLastPathComponent().standardizedFileURL.path
                == "/Applications"
        else {
            activeAlert = .commandLineFailed(
                NSLocalizedString("Move the app to Applications first.", comment: ""))
            return
        }

        let sourceURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/poormans-text")
        let statuses = CLIInstaller.standardTargetURLs.map {
            CLIInstaller.status(sourceURL: sourceURL, targetURL: $0)
        }
        if statuses.contains(.installed) {
            activeAlert = .commandLineInstalled
            return
        }
        if statuses.contains(.conflict) {
            activeAlert = .commandLineFailed(
                NSLocalizedString(
                    "The command-line tool is already installed or its destination is occupied.", comment: "")
            )
            return
        }

        guard
            CLIInstaller.status(
                sourceURL: sourceURL,
                targetURL: CLIInstaller.defaultTargetURL
            ) == .available
        else {
            return
        }
        activeOffer = .commandLine
    }

    private func installCLI() {
        activeOffer = nil
        let sourceURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/poormans-text")
        let targetURL = CLIInstaller.defaultTargetURL

        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    try CLIInstaller.install(sourceURL: sourceURL, targetURL: targetURL)
                }.value
                activeAlert = .commandLineInstalled
            } catch {
                activeAlert = .commandLineFailed(AppErrorMessage.describe(error))
            }
        }
    }
}
