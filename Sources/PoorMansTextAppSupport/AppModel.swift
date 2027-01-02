import AppKit
import Foundation
import PoorMansTextCore
import UniformTypeIdentifiers

/// Ergebnis einer einzelnen Eingabe innerhalb eines Mehrfachlaufs.
public struct BatchItem: Sendable, Identifiable {
    public enum Outcome: Sendable {
        case succeeded(ConversionResult)
        case failed(String)
    }

    public let input: URL
    public let outcome: Outcome
    public let recovery: ConversionRecovery?

    public var id: String { input.path }

    public var result: ConversionResult? {
        if case .succeeded(let result) = outcome {
            return result
        }
        return nil
    }

    public init(input: URL, outcome: Outcome, recovery: ConversionRecovery? = nil) {
        self.recovery = recovery
        self.input = input
        self.outcome = outcome
    }
}

/// Zwischenstand eines Mehrfachlaufs: was fertig ist, was gerade läuft und
/// wie viele Eingaben es insgesamt sind. `total` ist erst nach dem Durchsuchen
/// der Ordner bekannt; solange steht dort die Zahl der abgelegten Pfade.
public struct BatchRunningJob: Sendable, Identifiable {
    public let id: Int
    public let input: URL
    public let progress: ConversionProgress?
}

public struct BatchProgress: Sendable {
    public let finished: [BatchItem]
    public let current: URL
    public let total: Int
    public let completed: Int

    public init(finished: [BatchItem], current: URL, total: Int, completed: Int? = nil) {
        self.finished = finished
        self.current = current
        self.total = total
        self.completed = completed ?? finished.count
    }
}

@MainActor
public final class AppModel: ObservableObject {
    public enum State {
        case idle
        case converting(URL)
        case succeeded(ConversionResult)
        case failed(input: URL?, message: String)
        case convertingBatch(BatchProgress)
        case batchFinished([BatchItem])
        /// Rich Text aus dem Dienst wurde umgewandelt und liegt als Markdown in
        /// der Zwischenablage.
        case copiedToClipboard(ClipboardOutcome)
    }

    @Published public private(set) var state: State = .idle
    @Published public private(set) var conversionProgress: ConversionProgress?
    @Published public private(set) var cancellationRequested = false
    @Published public private(set) var runningJobs: [BatchRunningJob] = []
    @Published public private(set) var recovery: ConversionRecovery?
    private var nextTimeout: TimeInterval?
    private var batchSequence = 0
    private var recentItems: [BatchItem] = []
    private var batchDocumentProgress: [Int: ConversionProgress] = [:]
    private var activeCancellation: ConversionCancellationToken?
    private var conversionTask: Task<Void, Never>?

    public struct PendingJob: Identifiable {
        public let id = UUID()
        public let inputs: [URL]
        public let values: ConversionSettings.Values
        let profile: AppProfileInvocation
    }

    /// Der Verlauf braucht weder Quellzuordnungen noch Anhänge und Prüfsummen
    /// alter Ergebnisse. Für den Finder reichen die beiden Pfade.
    public struct PreviousItem: Identifiable {
        public let input: URL
        public let markdownFile: URL?
        public let error: String?
        public var id: String { input.path }

        init(_ item: BatchItem) {
            input = item.input
            markdownFile = item.result?.markdownFile
            if case .failed(let reason) = item.outcome { error = reason } else { error = nil }
        }
    }

    /// Die Warteschlange bleibt im Fenster. Keine Dateipfade oder Ergebnisse
    /// zwischen Starts speichern und keine Einstellungen beim Abarbeiten umschalten.
    @Published public private(set) var pendingJobs: [PendingJob] = []
    @Published public private(set) var queuePaused = false
    @Published public private(set) var previousJobs: [[PreviousItem]] = []
    @Published public private(set) var preflight: BatchPreflight?
    public enum PlanChoice: Sendable { case original, skipConflicts, renameConflicts, cancel }
    private var decision: CheckedContinuation<PlanChoice, Never>?
    private var runningFileJob = false

    public func decidePlan(_ choice: PlanChoice) {
        let reply = decision
        decision = nil
        preflight = nil
        reply?.resume(returning: choice)
    }

    public var acceptsQueuedFiles: Bool {
        !isInstallingPandoc && pendingDrops == 0 && clipboardDraft == nil
            && (!isConverting || runningFileJob)
    }

    public func chooseQueuedFiles() {
        guard acceptsQueuedFiles else { return }
        enqueue(Self.presentOpenPanel())
    }

    @discardableResult
    public func enqueue(_ urls: [URL]) -> Bool {
        guard acceptsQueuedFiles, !urls.isEmpty else { return false }
        let job = PendingJob(inputs: urls, values: settings.values, profile: profileInvocation())
        pendingJobs.append(job)
        startNextJob()
        return true
    }

    public func setQueuePaused(_ pause: Bool) {
        queuePaused = pause
        activeCancellation?.setBatchPaused(pause)
        if !pause { startNextJob() }
    }

    public func removeJob(_ id: UUID) {
        pendingJobs.removeAll { $0.id == id }
        if pendingJobs.isEmpty && !isConverting { queuePaused = false }
    }

    public func moveJob(_ id: UUID, by offset: Int) {
        guard let index = pendingJobs.firstIndex(where: { $0.id == id }),
            pendingJobs.indices.contains(index + offset)
        else { return }
        pendingJobs.swapAt(index, index + offset)
    }

    public func clearPreviousJobs() { previousJobs = [] }

    private func startNextJob() {
        guard acceptsNewDocuments, clipboardDraft == nil, !queuePaused, !pendingJobs.isEmpty else { return }
        switch state {
        case .succeeded(let result):
            previousJobs.append([PreviousItem(BatchItem(input: result.inputURL, outcome: .succeeded(result)))]
            )
        case .batchFinished(let items): previousJobs.append(items.map(PreviousItem.init))
        case .failed(let input, let message):
            let sources = failedEnumerationInputs.isEmpty ? input.map { [$0] } ?? [] : failedEnumerationInputs
            if !sources.isEmpty {
                previousJobs.append(
                    sources.map { PreviousItem(BatchItem(input: $0, outcome: .failed(message))) })
            }
        default: break
        }
        let job = pendingJobs.removeFirst()
        convert(job.inputs, keepingDestinationOverrides: false, queued: job)
    }

    public func cancelConversion() {
        guard isConverting else { return }
        cancellationRequested = true
        activeCancellation?.cancel()
        decidePlan(.cancel)
    }

    private func beginConversion(keepingClipboardDraft: Bool = false) -> ConversionCancellationToken {
        failedEnumerationInputs = []
        selectedDocumentIndex = nil
        if !keepingClipboardDraft {
            clipboardDraft = nil
            clipboardProfile = nil
            isClipboardResult = false
        }
        let token = ConversionCancellationToken()
        activeCancellation = token
        cancellationRequested = false
        recovery = nil
        openRejectionMessage = nil
        conversionProgress = nil
        runningJobs = []
        batchSequence = 0
        recentItems = []
        batchDocumentProgress = [:]
        return token
    }

    private func finishConversion(_ token: ConversionCancellationToken) {
        guard activeCancellation === token else { return }
        activeCancellation = nil
        conversionTask = nil
        conversionProgress = nil
        cancellationRequested = false
        runningJobs = []
        runningFileJob = false
        if pendingJobs.isEmpty { queuePaused = false }
        startNextJob()
    }

    private func progressHandler(_ token: ConversionCancellationToken) -> ConversionProgressHandler {
        { [weak self] value in
            Task { @MainActor in
                guard let self, self.activeCancellation === token else { return }
                self.conversionProgress = value
            }
        }
    }

    public let settings: ConversionSettings
    @Published public internal(set) var profiles: [ConversionProfile] = []
    @Published public internal(set) var selectedProfile: ConversionProfile?
    @Published public internal(set) var selectedProfileName: String?
    @Published public internal(set) var profileMessage: String?
    @Published public internal(set) var profileAllowsLocalTargets = false
    @Published public internal(set) var profileNeedsReload = false
    var selectedProfileRevision: String?
    let profileStore: ConversionProfileStore
    @Published public var selectedInput: String? {
        didSet { if selectedInput != oldValue { selectCollectionDocument(nil) } }
    }
    @Published public private(set) var selectedDocumentIndex: Int?
    @Published public private(set) var actionMessage: String?
    @Published public private(set) var clipboardDraft: RichTextClipboard.Draft?
    @Published public private(set) var isClipboardResult = false
    private var clipboardProfile: AppProfileInvocation?
    /// Warum die zuletzt über Dock, Doppelklick oder `open -a` übergebenen
    /// Dateien nicht angenommen wurden. Drop meldet `false` (Cursor), der
    /// Dienst meldet Text an das rufende Programm — dieser Weg hatte bisher
    /// keinen Kanal und schwieg. Der nächste
    /// angenommene Auftrag löscht die Meldung wieder.
    @Published public private(set) var openRejectionMessage: String?
    @Published public private(set) var preview: MarkdownPreview?
    @Published public private(set) var isCopying = false
    private var copyGeneration = UUID()
    @Published public private(set) var isLoadingPreview = false
    private var previewTask: Task<Void, Never>?
    private var previewGeneration = UUID()
    private var destinationOverrides: [String: URL] = [:]
    private var failedEnumerationInputs: [URL] = []
    private struct BoundSelection {
        let input: URL
        let selection: DocumentContentSelection
        let identity: ConversionSourceIdentity
    }
    private var retrySelection: BoundSelection?
    private var completedSelection: BoundSelection?
    private var lastFileJob: PendingJob?
    private var relativeDirectories: [String: [String]] = [:]

    public var conversionOptions: ConversionOptions { settings.values.conversionOptions }

    public var selectedResult: ConversionResult? {
        switch state {
        case .succeeded(let result): return result
        case .batchFinished(let items): return items.first { $0.id == selectedInput }?.result
        default: return nil
        }
    }

    public var selectedDocument: ConversionDocument? {
        guard let index = selectedDocumentIndex else { return nil }
        return selectedResult?.documents.first { $0.sourceIndex == index }
    }

    /// Die Vorschau löst Ressourcen relativ zum gewählten Sammlungsdokument auf.
    public var selectedOutput: ConversionResult? {
        guard let result = selectedResult, let document = selectedDocument else { return selectedResult }
        return ConversionResult(
            inputURL: result.inputURL, format: result.format,
            outputDirectory: document.markdownFile.deletingLastPathComponent(),
            markdownFile: document.markdownFile,
            assets: document.assets, outputLifetime: result.outputLifetime,
            diagnostics: result.diagnostics.filter {
                $0.location?.message == String(document.sourceIndex)
                    || $0.location?.note == String(document.sourceIndex)
            }, metadata: document.metadata, sourceIdentity: result.sourceIdentity,
            reportFile: result.reportFile)
    }

    public func selectCollectionDocument(_ index: Int?) {
        selectedDocumentIndex = index.flatMap { candidate in
            selectedResult?.documents.contains { $0.sourceIndex == candidate } == true ? candidate : nil
        }
        closePreview()
        actionMessage = nil
    }

    public func openReport() {
        guard let file = selectedResult?.reportFile else { return }
        actionMessage = nil
        if !NSWorkspace.shared.open(file) {
            actionMessage = NSLocalizedString("The conversion report could not be opened.", comment: "")
        }
    }

    public var failedInputs: [URL] {
        switch state {
        case .failed(let input, _): return input.map { [$0] } ?? []
        case .batchFinished(let items): return items.filter { $0.result == nil }.map(\.input)
        default: return []
        }
    }
    /// Wahr, solange die App Pandoc über Homebrew nachinstalliert.
    @Published public private(set) var isInstallingPandoc = false
    /// Wahr, sobald der Nutzer die laufende Installation abgebrochen hat und
    /// Homebrew noch beendet wird; der Abbruchknopf sperrt sich damit.
    @Published public private(set) var isCancellingPandocInstallation = false
    /// Der Token der laufenden Installation. Er gehört dem Modell, damit
    /// `cancelPandocInstallation` Homebrew von der Oberfläche aus beenden kann.
    private var pandocInstallation: ConversionCancellationToken?

    public var isConverting: Bool {
        switch state {
        case .converting, .convertingBatch:
            return true
        case .idle, .succeeded, .failed, .batchFinished, .copiedToClipboard:
            return false
        }
    }

    /// Nimmt die App gerade eine neue Datei an? Während einer laufenden
    /// Umwandlung oder Pandoc-Installation bleibt nur ein Auftrag aktiv.
    public var acceptsNewDocuments: Bool {
        !isConverting && !isInstallingPandoc && pendingDrops == 0
    }

    /// Angenommene Drops, deren Datei-URLs noch geladen werden. Solange einer
    /// aussteht, ist die App belegt: Vorher konnte ein zweiter Drop, ein
    /// Finder-Dienst oder ein Öffnen in diesem Fenster ebenfalls angenommen
    /// werden, und `convert(_:)` verwarf den späteren Auftrag stumm.
    @Published private var pendingDrops = 0

    public init(defaults: UserDefaults = .standard, profileStore: ConversionProfileStore = .init()) {
        settings = ConversionSettings(defaults: defaults)
        self.profileStore = profileStore
        let selection = settings.loadProfileSelection()
        selectedProfileName = selection.name
        selectedProfileRevision = selection.revision
        profileAllowsLocalTargets = selection.allowsLocalTargets
        refreshProfiles()
    }

    public func request(for input: URL, options: ConversionOptions) -> ConversionRequest {
        request(
            for: input, options: options, root: settings.values.destinationFolder,
            exact: usesExactProfileDestination)
    }

    private func request(for input: URL, options: ConversionOptions, root outputRoot: URL?, exact: Bool)
        -> ConversionRequest
    {
        let destination =
            destinationOverrides[input.path]
            ?? (exact
                ? outputRoot
                : outputRoot.map {
                    let parent = (relativeDirectories[input.path] ?? []).reduce($0) {
                        $0.appendingPathComponent($1, isDirectory: true)
                    }
                    return parent.appendingPathComponent(
                        DocumentConverter.outputDirectoryName(for: input, layout: options.outputLayout))
                })
        return ConversionRequest(
            inputURL: input,
            destination: destination.map(ConversionDestination.directory) ?? .adjacentToInput,
            options: options)
    }

    /// Alle Teilaufträge laufen durch dieselbe Core-Planung wie CLI-Batches.
    /// Ein Retry ersetzt nur seine Slots; Erfolge und übrige Fehler bleiben stehen.
    ///
    /// `outputRoot` ist der gemerkte Zielordner. Er geht wie `--output` in der
    /// CLI als Zielwurzel an den Stapel: Der prüft sie vor dem ersten Worker
    /// gegen alle Quellen, legt sie höchstens eine Ebene tief an und meldet
    /// eine Datei an dieser Stelle als „output already exists", einen fehlenden
    /// Elternordner als „output parent directory does not exist". Vorher
    /// übergab die App keine Wurzel, legte einen gelöschten Zielordner samt
    /// Pfadkette still neu an und zeigte bei einer Datei je Eingabe einen rohen
    /// Dateisystemfehler — gleiche Option, zwei Verhalten.
    private func executeBatch(
        _ requests: [ConversionRequest], original: [BatchItem], slots: [Int], jobs: Int,
        outputRoot: URL?, cancellation: ConversionCancellationToken, profile: AppProfileInvocation
    ) async -> [BatchItem] {
        let timeout = nextTimeout
        nextTimeout = nil
        let attempted = Set(slots)
        do { try await Task.detached { try profile.validateBatch() }.value } catch {
            return original.enumerated().map { index, item in
                attempted.contains(index)
                    ? BatchItem(
                        input: item.input, outcome: .failed(AppErrorMessage.describe(error)),
                        recovery: ConversionRecovery(error: error)) : item
            }
        }
        // Für den Fortschritt vier letzte Ergebnisse behalten. Die endgültige
        // Liste kommt in Eingabereihenfolge direkt aus dem Konvertierungskern.
        recentItems = original.enumerated().filter { !attempted.contains($0.offset) }.suffix(4).map(\.element)
        let baseCompleted = original.count - slots.count
        let handler: BatchConversionProgressHandler = { [weak self] event in
            Task { @MainActor in
                guard let self, self.activeCancellation === cancellation else { return }
                if let result = event.result {
                    if self.recentItems.count == 4 { self.recentItems.removeFirst() }
                    self.recentItems.append(Self.batchItem(result))
                    self.batchDocumentProgress.removeValue(forKey: result.index)
                }
                guard event.sequence > self.batchSequence else { return }
                self.batchSequence = event.sequence
                if let document = event.documentProgress {
                    self.batchDocumentProgress[event.index] = document
                }
                self.runningJobs = event.running.map {
                    BatchRunningJob(
                        id: slots[$0], input: requests[$0].inputURL, progress: self.batchDocumentProgress[$0])
                }
                let finished = self.recentItems
                self.state = .convertingBatch(
                    BatchProgress(
                        finished: finished, current: self.runningJobs.first?.input ?? event.inputURL,
                        total: original.count, completed: baseCompleted + event.completed))
            }
        }
        var updated = original
        do {
            let protectedInputs = original.map(\.input)
            let outputRoots = outputRoot.map { [$0] } ?? []
            let results = try await Task.detached(priority: .userInitiated) {
                try BatchConverter().convert(
                    requests, jobs: jobs == 0 ? BatchPreflight.parallelism(for: requests) : jobs,
                    outputRoots: outputRoots, protecting: protectedInputs,
                    cancellation: cancellation, processTimeout: timeout, progress: handler)
            }.value
            for result in results { updated[slots[result.index]] = Self.batchItem(result) }
        } catch {
            for (index, request) in requests.enumerated() {
                updated[slots[index]] = BatchItem(
                    input: request.inputURL, outcome: .failed(AppErrorMessage.describe(error)),
                    recovery: ConversionRecovery(error: error))
            }
        }
        return updated
    }

    nonisolated private static func batchItem(_ result: BatchConversionResult) -> BatchItem {
        switch result.outcome {
        case .success(let value): return BatchItem(input: result.inputURL, outcome: .succeeded(value))
        case .failure(let error):
            return BatchItem(
                input: result.inputURL, outcome: .failed(AppErrorMessage.describe(error)),
                recovery: ConversionRecovery(error: error))
        }
    }

    public func chooseDestinationFolder() {
        guard acceptsNewDocuments else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK { settings.values.destinationFolder = panel.url }
    }

    /// Der Dialog wählt einen neuen Ergebnisordner; die Engine prüft weiterhin
    /// atomar auf Kollisionen, auch wenn nach dem Dialog jemand das Ziel anlegt.
    public func chooseAlternativeDestination(for input: URL) {
        chooseAlternativeDestination(for: input) {
            let panel = NSSavePanel()
            panel.title = NSLocalizedString("Choose a new output folder name", comment: "")
            panel.nameFieldStringValue = DocumentConverter.outputDirectoryName(
                for: input, layout: settings.values.outputLayout)
            panel.directoryURL = settings.values.destinationFolder ?? input.deletingLastPathComponent()
            panel.canCreateDirectories = true
            return panel.runModal() == .OK ? panel.url : nil
        }
    }

    func chooseAlternativeDestination(for input: URL, selectDestination: () -> URL?) {
        guard acceptsNewDocuments, let url = selectDestination() else { return }
        let needsBundleExtension =
            settings.values.outputLayout == .textbundle && url.pathExtension.lowercased() != "textbundle"
        destinationOverrides[input.path] =
            needsBundleExtension ? url.appendingPathExtension("textbundle") : url
        retryFailed(only: input)
    }

    public func selectResult(_ item: BatchItem) {
        selectedInput = item.id
        closePreview()
        actionMessage = nil
    }

    public func openResult() {
        guard let result = selectedOutput else { return }
        actionMessage = nil
        if !NSWorkspace.shared.open(result.markdownFile) {
            actionMessage = NSLocalizedString("The Markdown file could not be opened.", comment: "")
        }
    }

    public func openResultInFastra() {
        guard let result = selectedOutput else { return }
        actionMessage = nil
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "de.dm0.fastra")
        else {
            actionMessage = NSLocalizedString(
                "Fastra is not installed. Install Fastra or use Open Markdown.", comment: "")
            return
        }
        NSWorkspace.shared.open(
            [result.markdownFile], withApplicationAt: application,
            configuration: NSWorkspace.OpenConfiguration()
        ) { [weak self] _, error in
            guard error != nil else { return }
            Task { @MainActor in
                self?.actionMessage = NSLocalizedString(
                    "The Markdown file could not be opened in Fastra.", comment: "")
            }
        }
    }

    public func loadPreview() {
        guard let result = selectedOutput, let collection = selectedResult else { return }
        closePreview()
        let prefix = collection.outputDirectory.path + "/"
        let relative = String(result.markdownFile.path.dropFirst(prefix.count))
        let expected = collection.outputFiles.first { $0.path == relative }
        let generation = UUID()
        previewGeneration = generation
        isLoadingPreview = true
        actionMessage = nil
        let read = Task.detached(priority: .userInitiated) {
            try MarkdownPreview.read(result.markdownFile, expected: expected)
        }
        previewTask = Task { [weak self] in
            do {
                let prepared = try await withTaskCancellationHandler(
                    operation: { try await read.value }, onCancel: { read.cancel() })
                guard !Task.isCancelled, let self, self.previewGeneration == generation else { return }
                self.preview = prepared
                self.isLoadingPreview = false
                self.previewTask = nil
            } catch {
                guard !Task.isCancelled, let self, self.previewGeneration == generation else { return }
                self.actionMessage = AppErrorMessage.describe(error)
                self.isLoadingPreview = false
                self.previewTask = nil
            }
        }
    }

    public func closePreview() {
        copyGeneration = UUID()
        previewTask?.cancel()
        previewTask = nil
        previewGeneration = UUID()
        preview = nil
        isLoadingPreview = false
    }

    public func copyMarkdown(to pasteboard: NSPasteboard = .general) async {
        guard let result = selectedOutput, !isCopying else { return }
        let revision = pasteboard.changeCount
        let generation = copyGeneration
        let draft = clipboardDraft
        isCopying = true
        defer { isCopying = false }
        do {
            // Der temporäre Entwurf muss bis zum Ende des Lesens leben.
            let task = Task.detached(priority: .userInitiated) {
                if draft != nil { return try RichTextClipboard.clipboardOutcome(from: result) }
                let complete = try MarkdownPreview.read(result.markdownFile, limit: Int.max - 1)
                return ClipboardOutcome(markdown: complete.text, warnings: [])
            }
            let outcome = try await withTaskCancellationHandler(
                operation: { try await task.value },
                onCancel: { task.cancel() })
            guard !Task.isCancelled, generation == copyGeneration,
                result.markdownFile == selectedOutput?.markdownFile
            else { return }
            guard pasteboard.changeCount == revision else {
                actionMessage = NSLocalizedString(
                    "The clipboard changed. Copy again to replace its contents.", comment: "")
                return
            }
            pasteboard.clearContents()
            guard pasteboard.setString(outcome.markdown, forType: .string) else {
                throw AppClipboardWriteError()
            }
            if draft != nil {
                closePreview()
                clipboardDraft = nil
                state = .copiedToClipboard(outcome)
                startNextJob()
                return
            }
            actionMessage =
                result.assets.isEmpty
                ? NSLocalizedString("Markdown copied to the clipboard", comment: "")
                : NSLocalizedString(
                    "Markdown copied. Image and attachment files were not copied; relative links require the output folder.",
                    comment: "")
        } catch {
            if generation == copyGeneration { actionMessage = AppErrorMessage.describe(error) }
        }
    }

    public var canRetryWithOCR: Bool {
        guard !isClipboardResult, let result = selectedResult, let values = lastFileJob?.values,
            result.format == .image || result.format == .pdf
        else { return false }
        let inactive =
            result.format == .pdf
            ? values.pdfTextRecognition == .disabled : values.imageTextRecognition == .disabled
        return inactive
            || result.diagnostics.contains {
                ["pdf.pageTextUnavailable", "pdf.ocrFailed", "image.textUnavailable", "image.ocrFailed"]
                    .contains($0.code)
            }
    }

    /// Erzeugt ein zweites Ergebnis. Eine Bereichsauswahl bleibt an ihre
    /// Originaldatei gebunden, die gespeicherten OCR-Optionen bleiben bestehen.
    public func retryWithOCR() {
        guard acceptsNewDocuments, canRetryWithOCR, let result = selectedResult,
            let job = lastFileJob
        else { return }
        let input = result.inputURL
        guard
            let output = BatchConverter.availableAlternative(
                to: result.outputDirectory,
                layout: job.values.outputLayout)
        else {
            actionMessage = NSLocalizedString("No free output name was found.", comment: "")
            return
        }
        var values = job.values
        values.imageTextRecognition = .enabled
        values.pdfTextRecognition = .always
        let retry = PendingJob(inputs: [input], values: values, profile: job.profile)
        destinationOverrides[input.path] = output
        previousJobs.append([PreviousItem(BatchItem(input: input, outcome: .succeeded(result)))])
        if case .batchFinished(let items) = state, let slot = items.firstIndex(where: { $0.input == input }) {
            closePreview()
            let request = ConversionRequest(
                inputURL: input, destination: .directory(output),
                options: values.conversionOptions, expectedSourceIdentity: result.sourceIdentity)
            state = .convertingBatch(BatchProgress(finished: [], current: input, total: items.count))
            runningFileJob = true
            let cancellation = beginConversion()
            conversionTask = Task {
                defer { finishConversion(cancellation) }
                let updated = await executeBatch(
                    [request], original: items, slots: [slot], jobs: 1,
                    outputRoot: values.destinationFolder, cancellation: cancellation, profile: job.profile)
                state = .batchFinished(updated)
            }
        } else {
            convertSingle(input, isRetry: true, selection: completedSelection, queued: retry)
        }
    }

    public func retryWithExtendedTimeout(_ input: URL) {
        guard acceptsNewDocuments, failedInputs.contains(input) else { return }
        nextTimeout = 1_800
        retryFailed(only: input)
        if !isConverting { nextTimeout = nil }
    }

    /// Die vorgeschlagene Alternative wird beim Schreiben erneut atomar geprüft.
    public func retryWithFreeName(_ input: URL) {
        guard acceptsNewDocuments, failedInputs.contains(input) else { return }
        let request = request(for: input, options: conversionOptions)
        let current: URL
        switch request.destination {
        case .adjacentToInput:
            current = DocumentConverter.defaultOutputDirectory(
                for: input, layout: request.options.outputLayout)
        case .directory(let url): current = url
        case .temporary: return
        }
        guard
            let candidate = BatchConverter.availableAlternative(
                to: current, layout: request.options.outputLayout)
        else {
            chooseAlternativeDestination(for: input)
            return
        }
        chooseAlternativeDestination(for: input) { candidate }
    }

    public var canRetryBatchPlanning: Bool { !failedEnumerationInputs.isEmpty }

    public func retryFailed(only input: URL? = nil) {
        guard acceptsNewDocuments else { return }
        if !failedEnumerationInputs.isEmpty {
            // Ein Filter steht für eine gezielte Wiederholung, etwa nachdem
            // für eine einzelne Datei ein anderes Ziel gewählt wurde.
            let retry =
                input.map { url in failedEnumerationInputs.filter { $0 == url } }
                ?? failedEnumerationInputs
            guard !retry.isEmpty else { return }
            convert(retry, keepingDestinationOverrides: true)
            return
        }
        if case .batchFinished(let items) = state {
            let retry = items.filter { $0.result == nil && (input == nil || $0.input == input) }
            guard let first = retry.first else { return }
            let options = conversionOptions
            let requests = retry.map { request(for: $0.input, options: options) }
            state = .convertingBatch(
                BatchProgress(
                    finished: items.filter { $0.result != nil }, current: first.input, total: items.count))
            let cancellation = beginConversion()
            let jobs = settings.values.automaticParallelism ? 0 : settings.values.batchParallelism
            runningFileJob = true
            let outputRoot = settings.values.destinationFolder
            let profile = profileInvocation()
            let slots = retry.compactMap { item in items.firstIndex { $0.id == item.id } }
            conversionTask = Task {
                defer { finishConversion(cancellation) }
                let updated = await executeBatch(
                    requests, original: items, slots: slots, jobs: jobs,
                    outputRoot: outputRoot, cancellation: cancellation, profile: profile)
                state = .batchFinished(updated)
            }
        } else if let first = failedInputs.first {
            convertSingle(first, isRetry: true)
        }
    }

    /// Wandelt eine einzelne Datei oder ein Paket um. Ein durchsuchbarer Ordner
    /// läuft über den Mehrfachweg, damit beide Einstiege gleich reagieren.
    public func convert(_ inputURL: URL) {
        convertSingle(inputURL, isRetry: false)
    }

    public func convertSelection(
        _ input: URL, selection: DocumentContentSelection, identity: ConversionSourceIdentity
    ) {
        convertSingle(
            input, isRetry: false,
            selection: BoundSelection(
                input: input.standardizedFileURL, selection: selection, identity: identity))
    }

    private func convertSingle(
        _ inputURL: URL, isRetry: Bool, selection: BoundSelection? = nil, queued: PendingJob? = nil
    ) {
        guard acceptsNewDocuments else {
            return
        }
        // Ein Dateitausch kann die Verzeichniskennzeichnung der URL ändern.
        // Für denselben Pfad muss die alte Quellbindung trotzdem gelten.
        let bound =
            selection
            ?? (isRetry && retrySelection?.input.path == inputURL.standardizedFileURL.path
                ? retrySelection : nil)
        if bound == nil && InputEnumerator().isSearchableDirectory(inputURL) {
            convert([inputURL], keepingDestinationOverrides: false, queued: queued)
            return
        }

        if !isRetry {
            destinationOverrides = [:]
            relativeDirectories = [:]
        }
        state = .converting(inputURL)
        closePreview()
        actionMessage = nil
        retrySelection = bound
        runningFileJob = true
        let values = queued?.values ?? settings.values
        let profile = queued?.profile ?? profileInvocation()
        lastFileJob = PendingJob(inputs: [inputURL], values: values, profile: profile)
        let options = values.conversionOptions
        let base = request(
            for: inputURL, options: bound?.selection.applying(to: options) ?? options,
            root: values.destinationFolder, exact: profile.exactDestination)
        let request = ConversionRequest(
            inputURL: base.inputURL, destination: base.destination, options: base.options,
            expectedSourceIdentity: bound?.identity)

        // Die Dateikonvertierung läuft außerhalb des Main Actors, damit das Fenster
        // während textutil und Pandoc weiterhin reagiert.
        let cancellation = beginConversion()
        let timeout = nextTimeout
        nextTimeout = nil
        let progress = progressHandler(cancellation)
        conversionTask = Task {
            defer { finishConversion(cancellation) }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let resolved = try profile.prepare(request, cancellation: cancellation)
                    return try DocumentConverter().convert(
                        resolved, progress: progress, cancellation: cancellation, processTimeout: timeout)
                }.value
                completedSelection = bound
                retrySelection = nil
                state = .succeeded(result)
            } catch {
                if case ConversionError.cancelled = error { retrySelection = nil }
                recovery = ConversionRecovery(error: error)
                state = .failed(input: inputURL, message: AppErrorMessage.describe(error))
            }
        }
    }

    /// Wandelt mehrere Pfade nacheinander um; Ordner werden dabei nach denselben
    /// Regeln wie in der CLI durchsucht. Genau eine Datei nimmt weiterhin den
    /// Einzelweg mit seiner gewohnten Ergebnisansicht.
    /// - Parameter keepingDestinationOverrides: `true` für einen erneuten
    ///   Versuch. Eine NEUE Auswahl beginnt ohne die Zielvorgaben des letzten
    ///   Laufs; ein Wiederholen muss sie dagegen behalten, sonst löschte
    ///   `convert` genau die Vorgabe, die `chooseAlternativeDestination` gerade
    ///   gesetzt hat, und „Anderen Namen oder Zielordner wählen…" blieb ohne
    ///   Wirkung.
    public func convert(_ inputURLs: [URL], keepingDestinationOverrides: Bool = false) {
        convert(inputURLs, keepingDestinationOverrides: keepingDestinationOverrides, queued: nil)
    }

    private func convert(_ inputURLs: [URL], keepingDestinationOverrides: Bool, queued: PendingJob?) {
        guard acceptsNewDocuments, let first = inputURLs.first else {
            return
        }
        let enumerator = InputEnumerator()
        if inputURLs.count == 1, !enumerator.isSearchableDirectory(first) {
            convertSingle(first, isRetry: keepingDestinationOverrides, queued: queued)
            return
        }

        retrySelection = nil
        if !keepingDestinationOverrides { destinationOverrides = [:] }
        relativeDirectories = [:]
        state = .convertingBatch(BatchProgress(finished: [], current: first, total: inputURLs.count))
        runningFileJob = true
        let values = queued?.values ?? settings.values
        let options = values.conversionOptions
        let outputRoot = values.destinationFolder
        let overrides = destinationOverrides
        let profile = queued?.profile ?? profileInvocation()
        completedSelection = nil
        lastFileJob = PendingJob(inputs: inputURLs, values: values, profile: profile)
        closePreview()
        actionMessage = nil

        let cancellation = beginConversion()
        let jobs = values.automaticParallelism ? 0 : values.batchParallelism
        conversionTask = Task {
            defer { finishConversion(cancellation) }
            let inputs: [EnumeratedInput]
            do {
                inputs = try await Task.detached(priority: .userInitiated) {
                    try enumerator.enumerate(inputURLs, cancellation: cancellation)
                }.value
            } catch {
                failedEnumerationInputs = inputURLs
                recovery = ConversionRecovery(error: error)
                state = .failed(
                    input: (error as? InputEnumerationError)?.inputURL,
                    message: AppErrorMessage.describe(error))
                return
            }

            relativeDirectories = Dictionary(
                uniqueKeysWithValues: inputs.map { ($0.url.path, $0.relativeDirectory) })
            var requests = inputs.map { input in
                let parent = outputRoot.map { root in
                    input.relativeDirectory.reduce(root) { $0.appendingPathComponent($1, isDirectory: true) }
                }
                let destination =
                    overrides[input.url.path]
                    ?? parent.map {
                        $0.appendingPathComponent(
                            DocumentConverter.outputDirectoryName(
                                for: input.url, layout: options.outputLayout))
                    }
                return ConversionRequest(
                    inputURL: input.url,
                    destination: destination.map(ConversionDestination.directory) ?? .adjacentToInput,
                    options: options)
            }
            var original = inputs.map {
                BatchItem(
                    input: $0.url, outcome: .failed(AppErrorMessage.describe(ConversionError.cancelled)))
            }
            var slots = Array(original.indices)
            // Auch nach einem fehlgeschlagenen Einlesen muss der neu
            // ermittelte Stapel vor dem ersten Start bestätigt werden.
            if values.showBatchPlan {
                do {
                    let candidates = requests
                    let plan = try await Task.detached(priority: .userInitiated) {
                        try profile.validateBatch()
                        return try BatchPreflight(
                            candidates, outputRoots: outputRoot.map { [$0] } ?? [],
                            cancellation: cancellation)
                    }.value
                    try cancellation.checkCancellation()
                    let choice = await withCheckedContinuation { reply in
                        decision = reply
                        preflight = plan
                    }
                    switch choice {
                    case .cancel:
                        state = .idle
                        return
                    case .original: break
                    case .renameConflicts:
                        requests = plan.entries.map { $0.resolved(rename: true) }
                        for row in plan.entries where row.conflict {
                            destinationOverrides[row.request.inputURL.path] = row.alternative
                        }
                    case .skipConflicts:
                        slots = plan.entries.filter { !$0.conflict }.map(\.id)
                        requests = slots.map { requests[$0] }
                        for row in plan.entries where row.conflict {
                            original[row.id] = BatchItem(
                                input: row.request.inputURL,
                                outcome: .failed(
                                    NSLocalizedString(
                                        "Skipped because the output folder is already taken.", comment: "")),
                                recovery: .destination)
                        }
                        if slots.isEmpty {
                            state = .batchFinished(original)
                            return
                        }
                    }
                } catch {
                    failedEnumerationInputs = inputURLs
                    recovery = ConversionRecovery(error: error)
                    state = .failed(
                        input: (error as? InputEnumerationError)?.inputURL,
                        message: AppErrorMessage.describe(error))
                    return
                }
            }
            let finished = await executeBatch(
                requests, original: original, slots: slots, jobs: jobs,
                outputRoot: outputRoot, cancellation: cancellation, profile: profile)
            selectedInput = finished.first(where: { $0.result != nil })?.id
            state = .batchFinished(finished)
        }
    }

    public func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard acceptsNewDocuments || acceptsQueuedFiles else {
            return false
        }
        let fileProviders = providers.filter {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }
        guard !fileProviders.isEmpty else {
            return false
        }

        // Alle abgelegten Einträge einsammeln, erst dann einmal umwandeln. Die
        // Reihenfolge bleibt die des Drops, weil jeder Eintrag nacheinander
        // abgewartet wird. Die Reservierung gilt ab jetzt, noch vor dem ersten
        // `await`, und endet unmittelbar vor `convert`.
        let shouldQueue = isConverting || !pendingJobs.isEmpty
        pendingDrops += 1
        Task { @MainActor in
            var urls = [URL]()
            for provider in fileProviders {
                if let url = await Self.loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            pendingDrops -= 1
            if shouldQueue {
                if !enqueue(urls) { startNextJob() }
            } else {
                convert(urls)
            }
        }
        return true
    }

    /// Finder liefert Pakete als explizite Datei-URL. Diese Darstellung ist
    /// auf macOS verlässlicher als die allgemeine SwiftUI-URL-Übertragung.
    private static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadObject(ofClass: NSURL.self) { object, _ in
                continuation.resume(returning: (object as? NSURL).map { $0 as URL })
            }
        }
    }

    /// Nimmt Dateien an, die macOS der App zum Öffnen übergibt (Dock,
    /// Doppelklick, `open -a`). Ist die App beschäftigt, bleibt der Auftrag
    /// unbearbeitet und das Fenster sagt warum; der Rückgabewert ist derselbe
    /// wie bei `acceptDrop`.
    @discardableResult
    public func openDocuments(_ urls: [URL]) -> Bool {
        guard acceptsNewDocuments else {
            openRejectionMessage =
                isInstallingPandoc
                ? NSLocalizedString(
                    "Files are accepted again once the installation has finished.", comment: "")
                : NSLocalizedString("Poor Man's Text is busy with another conversion.", comment: "")
            return false
        }
        openRejectionMessage = nil
        convert(urls)
        return true
    }

    /// Der Einstieg der App: Öffnen-Dialog anzeigen und die Auswahl umwandeln.
    public func chooseDocument() {
        chooseDocument(selectDocuments: { AppModel.presentOpenPanel() })
    }

    /// Dieselbe Auswahl mit austauschbarem Dialog, damit Tests die Sperre prüfen
    /// können, ohne ein echtes Fenster zu öffnen.
    public func chooseDocument(selectDocuments: () -> [URL]) {
        guard acceptsNewDocuments else {
            return
        }
        let urls = selectDocuments()
        guard !urls.isEmpty else {
            return
        }
        convert(urls)
    }

    public static func chooseSelectionDocument() -> URL? {
        let panel = NSOpenPanel()
        panel.title = NSLocalizedString("Select Content", comment: "")
        panel.prompt = NSLocalizedString("Read Content", comment: "")
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Der echte Öffnen-Dialog von macOS. Mehrfachauswahl und Ordner sind
    /// erlaubt; ein Ordner wird wie beim Drop rekursiv durchsucht.
    private static func presentOpenPanel() -> [URL] {
        let panel = NSOpenPanel()
        panel.title = NSLocalizedString(
            "Choose Documents, Spreadsheets, PDFs, Images, or a Folder", comment: "")
        panel.prompt = NSLocalizedString("Convert", comment: "")
        let extensions = DocumentConverter().supportedFormatDescriptors
            .flatMap(\.fileExtensions)
        panel.allowedContentTypes =
            Array(Set(extensions)).sorted().compactMap {
                UTType(filenameExtension: $0)
            } + [.folder]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true

        guard panel.runModal() == .OK else {
            return []
        }
        return panel.urls
    }

    /// Installiert Pandoc über Homebrew und sperrt für die Dauer des Laufs alle
    /// Einstiege: Drop-Zone, „Choose Document…" und per `onOpenURL` geöffnete
    /// Dateien. So überlagert kein zweiter Auftrag die laufende Installation.
    ///
    /// Die eigentliche Installation ist ein Parameter, damit Tests die Sperre
    /// ohne Homebrew nachstellen können.
    ///
    /// Der Rückgabewert sagt, ob dieser Aufruf die Installation wirklich
    /// durchgeführt hat. Ein zweiter, paralleler Aufruf läuft in die Sperre und
    /// meldet `false`: Er darf keinen Erfolg anzeigen, während der erste
    /// Homebrew-Lauf noch läuft oder später scheitert.
    ///
    /// Die Installation bekommt wie eine Umwandlung einen Abbruch-Token und ein
    /// Zeitlimit (`PandocInstaller.installationTimeout`). Vorher lief
    /// `brew install` ohne beides: Hing Homebrew, blieb die Sperre bis zum
    /// Neustart der App bestehen. Ein Abbruch
    /// durch den Nutzer ist kein Fehler und endet wie der parallele Aufruf mit
    /// `false`: Es wurde nichts installiert, aber auch nichts ist schiefgegangen.
    @discardableResult
    public func installPandoc(
        brewExecutable: URL,
        using install: @escaping @Sendable (URL, ConversionCancellationToken) async throws -> Void = {
            try PandocInstaller.installPandoc(brewExecutable: $0, cancellation: $1)
        }
    ) async throws -> Bool {
        guard acceptsNewDocuments else {
            return false
        }
        let cancellation = ConversionCancellationToken()
        pandocInstallation = cancellation
        isInstallingPandoc = true
        isCancellingPandocInstallation = false
        defer {
            isInstallingPandoc = false
            isCancellingPandocInstallation = false
            pandocInstallation = nil
        }

        // Wie die Dateikonvertierung läuft der Homebrew-Aufruf außerhalb des
        // Main Actors; `brew install` kann mehrere Minuten dauern.
        do {
            try await Task.detached(priority: .userInitiated) {
                try await install(brewExecutable, cancellation)
            }.value
        } catch PandocInstaller.InstallError.cancelled {
            return false
        }
        return true
    }

    /// Beendet die laufende Homebrew-Installation. Ohne laufende Installation
    /// passiert nichts.
    public func cancelPandocInstallation() {
        guard isInstallingPandoc, let pandocInstallation else { return }
        isCancellingPandocInstallation = true
        pandocInstallation.cancel()
    }

    /// Zeigt das Ergebnis im Finder: die Markdown-Datei eines Einzellaufs oder
    /// alle gelungenen Markdown-Dateien eines Mehrfachlaufs.
    public func revealResult() {
        switch state {
        case .succeeded:
            if let result = selectedOutput {
                NSWorkspace.shared.activateFileViewerSelecting([result.markdownFile])
            }
        case .batchFinished(let items):
            if let result = selectedOutput {
                NSWorkspace.shared.activateFileViewerSelecting([result.markdownFile])
                return
            }
            let files = items.filter { selectedInput == nil || $0.id == selectedInput }.compactMap {
                $0.result?.markdownFile
            }
            guard !files.isEmpty else {
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting(files)
        case .idle, .converting, .failed, .convertingBatch, .copiedToClipboard:
            return
        }
    }

    /// Wandelt markierten Rich Text um (Dienst „Convert Text to Markdown“) und
    /// legt das Markdown als Text auf `outputPasteboard`. Die Zwischenablage
    /// wird erst nach gelungener Umwandlung angefasst.
    public func convertRichText(_ source: RichTextClipboard.Source, to outputPasteboard: NSPasteboard) {
        guard acceptsNewDocuments else {
            return
        }
        retrySelection = nil
        closePreview()
        state = .converting(URL(fileURLWithPath: source.fileName))
        let options = conversionOptions

        let cancellation = beginConversion()
        let profile = profileInvocation()
        let progress = progressHandler(cancellation)
        conversionTask = Task {
            defer { finishConversion(cancellation) }
            do {
                let outcome = try await Task.detached(priority: .userInitiated) {
                    try profile.validateClipboard()
                    return try RichTextClipboard.convert(
                        source, options: options, progress: progress, cancellation: cancellation)
                }.value
                try cancellation.checkCancellation()
                // `setString` meldet `false`, wenn inzwischen ein anderer
                // Prozess die Zwischenablage übernommen hat; dann wäre
                // „copied" eine Falschmeldung.
                outputPasteboard.clearContents()
                guard outputPasteboard.setString(outcome.markdown, forType: .string) else {
                    state = .failed(
                        input: nil,
                        message: NSLocalizedString(
                            "The Markdown could not be placed on the clipboard.", comment: "")
                    )
                    return
                }
                state = .copiedToClipboard(outcome)
            } catch {
                state = .failed(input: nil, message: AppErrorMessage.describe(error))
            }
        }
    }

    /// Ausschließlich Menü, Tastatur oder Einfügeknopf rufen diesen Einstieg
    /// auf. Start, Aktivierung und Menüvalidierung lesen keine Inhalte.
    public func pasteRichText(from pasteboard: NSPasteboard = .general) {
        guard acceptsNewDocuments else { return }
        do {
            let source = try RichTextClipboard.Source.read(from: pasteboard, includingPlainText: true)
            let options = conversionOptions
            let profile = profileInvocation()
            closePreview()
            actionMessage = nil
            retrySelection = nil
            let cancellation = beginConversion()
            state = .converting(URL(fileURLWithPath: source.fileName))
            let progress = progressHandler(cancellation)
            conversionTask = Task {
                defer { finishConversion(cancellation) }
                do {
                    let draft = try await Task.detached(priority: .userInitiated) {
                        try profile.validateClipboard()
                        let result = try RichTextClipboard.convertDocument(
                            source, options: options, progress: progress, cancellation: cancellation)
                        return RichTextClipboard.Draft(source: source, options: options, result: result)
                    }.value
                    try cancellation.checkCancellation()
                    clipboardDraft = draft
                    clipboardProfile = profile
                    isClipboardResult = true
                    state = .succeeded(draft.result)
                } catch {
                    state = .failed(input: nil, message: AppErrorMessage.describe(error))
                }
            }
        } catch {
            // Eine ungeeignete Zwischenablage verwirft keine fertige Vorschau.
            actionMessage = AppErrorMessage.describe(error)
        }
    }

    public func chooseClipboardDestination() {
        guard acceptsNewDocuments, let draft = clipboardDraft else { return }
        let panel = NSSavePanel()
        panel.title = NSLocalizedString("Save Markdown and Assets", comment: "")
        panel.prompt = NSLocalizedString("Save Result", comment: "")
        panel.nameFieldStringValue = DocumentConverter.outputDirectoryName(
            for: URL(fileURLWithPath: draft.source.fileName), layout: draft.options.outputLayout)
        panel.directoryURL = settings.values.destinationFolder
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            saveClipboardResult(
                to: draft.options.outputLayout == .textbundle
                    && url.pathExtension.lowercased() != "textbundle"
                    ? url.appendingPathExtension("textbundle") : url)
        }
    }

    public func saveClipboardResult(to destination: URL) {
        guard acceptsNewDocuments, let draft = clipboardDraft else { return }
        closePreview()
        actionMessage = nil
        let profile = clipboardProfile ?? profileInvocation()
        let cancellation = beginConversion(keepingClipboardDraft: true)
        let progress = progressHandler(cancellation)
        state = .converting(URL(fileURLWithPath: draft.source.fileName))
        conversionTask = Task {
            defer { finishConversion(cancellation) }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try profile.validateClipboard()
                    // Derselbe gelesene Snapshot und dieselben Optionen wie in
                    // der Vorschau, mit atomarer Veröffentlichung im Kern.
                    return try RichTextClipboard.convertDocument(
                        draft.source, destination: .directory(destination), options: draft.options,
                        progress: progress, cancellation: cancellation)
                }.value
                clipboardDraft = nil
                state = .succeeded(result)
            } catch {
                state = .succeeded(draft.result)
                actionMessage = AppErrorMessage.describe(error)
            }
        }
    }

    public func prepareToTerminate() {
        pendingJobs = []
        decidePlan(.cancel)
        activeCancellation?.cancel()
        closePreview()
        clipboardDraft?.discard()
        clipboardDraft = nil
    }

    public func reset() {
        guard !isConverting else {
            return
        }
        closePreview()
        clipboardDraft = nil
        clipboardProfile = nil
        isClipboardResult = false
        actionMessage = nil
        openRejectionMessage = nil
        selectedInput = nil
        selectedDocumentIndex = nil
        retrySelection = nil
        destinationOverrides = [:]
        relativeDirectories = [:]
        failedEnumerationInputs = []
        lastFileJob = nil
        completedSelection = nil
        state = .idle
        startNextJob()
    }
}

private struct AppClipboardWriteError: LocalizedError {
    var errorDescription: String? {
        NSLocalizedString("The Markdown could not be placed on the clipboard.", comment: "")
    }
}
