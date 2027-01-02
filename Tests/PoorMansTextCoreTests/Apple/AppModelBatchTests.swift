import AppKit
import Foundation
import XCTest
@testable import PoorMansTextAppSupport

/// Die App nimmt mehrere Dateien und Ordner auf einmal an — per Drop, Dialog
/// oder Öffnen-Ereignis — und zeigt je Eingabe ein Ergebnis. Bilder ohne OCR
/// brauchen weder Pandoc noch Vision, deshalb laufen diese Tests überall.
final class AppModelBatchTests: XCTestCase {
    @MainActor
    func testPreviewLoadingCanBeClosedAndResultChangesDiscardOldText() async throws {
        let first = try copyImage(to: "First.png")
        let second = try copyImage(to: "Second.png")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled
        model.convert([first, second])
        let items = try await awaitBatch(model)
        model.selectResult(items[0])
        model.loadPreview()
        XCTAssertTrue(model.isLoadingPreview)
        model.closePreview()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNil(model.preview)
        XCTAssertFalse(model.isLoadingPreview)
        model.loadPreview()
        let deadline = Date().addingTimeInterval(3)
        while model.isLoadingPreview, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.preview?.text.contains("# First") == true)
        model.selectResult(items[1])
        XCTAssertNil(model.preview)
        model.loadPreview()
        while model.isLoadingPreview, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(model.preview?.text.contains("# Second") == true)
        XCTAssertFalse(model.preview?.text.contains("# First") == true)
    }
    @MainActor
    func testRetryAfterEnumerationShowsThePlanAndClipboardDropsOldRetry() async throws {
        let first = try copyImage(to: "First.png")
        let folder = root.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.showBatchPlan = true
        model.convert([first, folder])
        try await waitUntil { !model.isConverting }
        XCTAssertTrue(model.canRetryBatchPlanning)
        let second = try copyImage(to: "empty/Next.png")
        model.retryFailed()
        try await waitUntil { model.preflight != nil || !model.isConverting }
        XCTAssertEqual(model.preflight?.entries.map(\.request.inputURL), [first, second])
        model.decidePlan(.cancel)
        try await waitUntil { !model.isConverting }
        try FileManager.default.removeItem(at: second)
        model.convert([first, folder])
        try await waitUntil { !model.isConverting }
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        model.convertRichText(.init(kind: .rtf, data: Data()), to: pasteboard)
        try await waitUntil { !model.isConverting }
        XCTAssertFalse(model.canRetryBatchPlanning)
        model.retryFailed()
        XCTAssertFalse(model.isConverting)
    }

    @MainActor
    func testQueuedJobArchivesSharedPlanFailure() async throws {
        let first = try copyImage(to: "First.png"), second = try copyImage(to: "Second.png")
        let last = try copyImage(to: "Last.png")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled
        model.settings.values.showBatchPlan = true
        model.settings.values.destinationFolder = root.appendingPathComponent("missing/output")
        model.convert([first, second])
        model.settings.values.destinationFolder = nil
        XCTAssertTrue(model.enqueue([last]))
        try await waitUntil { !model.isConverting }
        let history = try XCTUnwrap(model.previousJobs.first)
        XCTAssertEqual(history.map(\.input), [first, second])
        XCTAssertTrue(history.allSatisfy { $0.error != nil })
    }

    @MainActor
    func testWaitingJobsRetainOptionsAndCanBePausedMovedAndRemoved() async throws {
        let first = try copyImage(to: "First.png"), last = try copyImage(to: "Last.png")
        let middle = try copyImage(to: "Middle.png"), discarded = try copyImage(to: "Discarded.png")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled
        model.convert(first)
        model.setQueuePaused(true)
        XCTAssertTrue(model.enqueue([last]))
        model.settings.values.outputLayout = .textbundle
        XCTAssertTrue(model.enqueue([middle]))
        XCTAssertTrue(model.enqueue([discarded]))
        model.moveJob(model.pendingJobs[1].id, by: -1)
        model.removeJob(model.pendingJobs[2].id)
        model.settings.values.outputLayout = .markdownFolder
        try await waitUntil { !model.isConverting }
        XCTAssertEqual(model.pendingJobs.map(\.inputs), [[middle], [last]])
        XCTAssertEqual(model.selectedResult?.inputURL, first)
        XCTAssertFalse(FileManager.default.fileExists(atPath: self.root.appendingPathComponent("Middle.textbundle").path))
        model.setQueuePaused(false)
        try await waitUntil { !model.isConverting }
        XCTAssertTrue(model.pendingJobs.isEmpty)
        XCTAssertEqual(model.previousJobs.flatMap { $0.map(\.input) }, [first, middle])
        XCTAssertEqual(model.previousJobs.last?.first?.markdownFile?.lastPathComponent, "text.md")
        XCTAssertEqual(model.selectedResult?.markdownFile.lastPathComponent, "Last.md")
        XCTAssertEqual(model.settings.values.outputLayout, .markdownFolder)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Discarded.textbundle").path))
    }

    @MainActor
    func testReadOnlyPlanCancelSkipAndRenameProtectExistingOutput() async throws {
        let first = try copyImage(to: "A.png"), second = try copyImage(to: "B.png")
        let original = root.appendingPathComponent("A-markdown")
        try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
        let marker = original.appendingPathComponent("keep")
        try Data("existing".utf8).write(to: marker)
        let defaults = UserDefaults.isolatedForAppTest()
        let model = AppModel(defaults: defaults)
        model.settings.values.imageTextRecognition = .disabled
        model.settings.values.showBatchPlan = true
        model.settings.values.automaticParallelism = true
        let restored = AppModel(defaults: defaults)
        XCTAssertTrue(restored.settings.values.showBatchPlan)
        XCTAssertTrue(restored.settings.values.automaticParallelism)
        for cancel in [true, false] {
            model.convert([first, second])
            try await waitUntil { model.preflight != nil }
            let plan = try XCTUnwrap(model.preflight)
            XCTAssertEqual(plan.entries.map(\.conflict), [true, false])
            XCTAssertEqual(plan.entries.first?.alternative?.lastPathComponent, "A-2-markdown")
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("B-markdown").path))
            if cancel { model.cancelConversion() } else { model.decidePlan(.skipConflicts) }
            try await waitUntil { !model.isConverting }
            XCTAssertNil(model.preflight)
        }
        let skipped = try await awaitBatch(model)
        XCTAssertNil(skipped.first?.result)
        XCTAssertNotNil(skipped.last?.result)
        model.convert([first, second])
        try await waitUntil { model.preflight != nil }
        model.decidePlan(.renameConflicts)
        let renamed = try await awaitBatch(model)
        XCTAssertEqual(renamed.compactMap { $0.result?.outputDirectory.lastPathComponent },
            ["A-2-markdown", "B-2-markdown"])
        XCTAssertEqual(try Data(contentsOf: marker), Data("existing".utf8))
    }

    @MainActor
    func testBackgroundCopyDoesNotTruncateOrOverwriteANewerClipboard() async throws {
        let input = try copyImage(to: "Copy.png")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled
        model.convert(input)
        try await waitUntil { !model.isConverting }
        let url = try XCTUnwrap(model.selectedOutput?.markdownFile)
        let text = String(repeating: "🙂ÄΩ\n", count: 250_000) + "EndOfDocument"
        try text.write(to: url, atomically: true, encoding: .utf8)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        await model.copyMarkdown(to: board)
        XCTAssertEqual(board.string(forType: .string), text)
        let copy = Task { await model.copyMarkdown(to: board) }
        for _ in 0..<1000 where !model.isCopying { await Task.yield() }
        XCTAssertTrue(model.isCopying)
        board.clearContents()
        board.setString("Newer data", forType: .string)
        await copy.value
        XCTAssertEqual(board.string(forType: .string), "Newer data")
        XCTAssertFalse(model.isCopying)
    }

    @MainActor
    func testOCRRetryPreservesTheFirstOutputAndOtherBatchItems() async throws {
        let input = try copyImage(to: "Scan.png"), other = try copyImage(to: "Other.png")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled
        model.convert([input, other])
        let first = try await awaitBatch(model)
        model.selectResult(first[0])
        let original = try XCTUnwrap(first.first?.result?.markdownFile)
        let data = try Data(contentsOf: original)
        XCTAssertTrue(model.canRetryWithOCR)
        model.retryWithOCR()
        let second = try await awaitBatch(model)
        XCTAssertEqual(second.first?.result?.outputDirectory.lastPathComponent, "Scan-2-markdown")
        XCTAssertEqual(second.last?.result?.markdownFile, first.last?.result?.markdownFile)
        XCTAssertEqual(try Data(contentsOf: original), data)
        XCTAssertEqual(model.settings.values.imageTextRecognition, .disabled)
    }

    @MainActor private func waitUntil(_ done: () -> Bool) async throws {
        for _ in 0..<500 {
            if done() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CocoaError(.userCancelled)
    }

    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "PoorMansTextAppBatchTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @MainActor
    func testSeveralFilesFinishAsAListWithOneEntryPerInput() async throws {
        let first = try copyImage(to: "Eins.png")
        let broken = root.appendingPathComponent("Kaputt.png")
        try Data("not a png".utf8).write(to: broken)
        let second = try copyImage(to: "Zwei.png")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled

        model.convert([first, broken, second])
        XCTAssertTrue(model.isConverting)
        XCTAssertFalse(model.acceptsNewDocuments)

        let items = try await awaitBatch(model)
        XCTAssertEqual(items.map { $0.input.lastPathComponent }, ["Eins.png", "Kaputt.png", "Zwei.png"])
        XCTAssertEqual(items.map { $0.result != nil }, [true, false, true])
        if case .failed(let message) = items[1].outcome {
            XCTAssertTrue(message.hasPrefix("Invalid IMAGE input"), message)
        } else {
            XCTFail("The broken image did not fail.")
        }
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: root.appendingPathComponent("Zwei-markdown/Zwei.md").path
            )
        )
        XCTAssertTrue(model.acceptsNewDocuments)
        model.selectResult(items[0])
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        await model.copyMarkdown(to: pasteboard)
        XCTAssertTrue(model.actionMessage?.contains("not copied") == true)
        let result = try XCTUnwrap(items[0].result)
        XCTAssertEqual(pasteboard.string(forType: .string), try String(contentsOf: result.markdownFile, encoding: .utf8))
    }

    @MainActor
    func testADroppedFolderIsSearchedLikeInTheCLI() async throws {
        try copyImage(to: "Ordner/Deckblatt.png")
        try copyImage(to: "Ordner/Anhang/Foto.jpg")
        try Data("plain".utf8).write(to: root.appendingPathComponent("Ordner/Notiz.txt"))
        let folder = root.appendingPathComponent("Ordner")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled

        // Ein einzelner Ordner nimmt ebenfalls den Mehrfachweg.
        model.convert(folder)

        let items = try await awaitBatch(model)
        XCTAssertEqual(items.map { $0.input.lastPathComponent }, ["Foto.jpg", "Deckblatt.png"])
        XCTAssertTrue(items.allSatisfy { $0.result != nil })
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: folder.appendingPathComponent("Anhang/Foto-markdown/Foto.md").path
            )
        )
    }

    @MainActor
    func testAnEmptyFolderFailsVisiblyInsteadOfFinishingSilently() async throws {
        let empty = root.appendingPathComponent("Leer", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        let model = AppModel(defaults: .isolatedForAppTest())

        model.convert([empty])

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if case .failed(let input, let message) = model.state {
                XCTAssertEqual(input, empty)
                XCTAssertTrue(message.contains("no supported documents"), message)
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("The empty folder did not fail within five seconds.")
    }

    /// Dateien aus Dock oder Doppelklick treffen auf eine laufende Umwandlung:
    /// Der Weg meldet die Ablehnung im Fenster, statt zu schweigen, und der
    /// nächste angenommene Auftrag räumt die Meldung wieder weg.
    @MainActor
    func testOpeningDocumentsWhileBusyIsReportedInTheWindow() async throws {
        let first = try copyImage(to: "A.png")
        let second = try copyImage(to: "B.png")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled

        XCTAssertTrue(model.openDocuments([first, second]))
        XCTAssertTrue(model.isConverting)
        XCTAssertFalse(model.openDocuments([first]), "Das Öffnen wurde trotz laufender Umwandlung angenommen.")
        XCTAssertEqual(model.openRejectionMessage, "Poor Man's Text is busy with another conversion.")

        let items = try await awaitBatch(model)
        XCTAssertEqual(items.map { $0.input.lastPathComponent }, ["A.png", "B.png"])
        XCTAssertEqual(model.openRejectionMessage, "Poor Man's Text is busy with another conversion.",
            "Die Meldung bleibt stehen, bis ein neuer Auftrag angenommen wird.")

        model.reset()
        XCTAssertNil(model.openRejectionMessage)
    }

    @MainActor
    func testDroppingSeveralProvidersConvertsAllOfThem() async throws {
        let first = try copyImage(to: "A.png")
        let second = try copyImage(to: "B.png")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled

        XCTAssertTrue(
            model.acceptDrop([
                NSItemProvider(object: first as NSURL),
                NSItemProvider(object: second as NSURL),
            ])
        )

        let items = try await awaitBatch(model)
        XCTAssertEqual(items.map { $0.input.lastPathComponent }, ["A.png", "B.png"])
        XCTAssertTrue(items.allSatisfy { $0.result != nil })
    }

    @MainActor
    func testOneChosenFileStillUsesTheSingleResultView() async throws {
        let image = try copyImage(to: "Solo.png")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled

        model.chooseDocument(selectDocuments: { [image] })

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            switch model.state {
            case .succeeded(let result):
                XCTAssertEqual(result.inputURL, image)
                return
            case .batchFinished:
                return XCTFail("A single file must not use the list view.")
            case .failed(_, let message):
                return XCTFail(message)
            case .idle, .converting, .convertingBatch, .copiedToClipboard:
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        XCTFail("The single conversion did not finish within five seconds.")
    }

    /// Der gemerkte Zielordner geht als Zielwurzel an den Stapel, genau wie
    /// `--output` in der CLI. Zeigt er auf eine Datei, scheitert der ganze Lauf
    /// mit derselben Meldung wie dort; vorher bekam jede Eingabe einen rohen
    /// Dateisystemfehler (Roadmap-Punkt, 2026-09-10).
    @MainActor
    func testADestinationThatIsAFileFailsLikeTheCLI() async throws {
        let first = try copyImage(to: "Eins.png")
        let second = try copyImage(to: "Zwei.png")
        let fileAsDestination = root.appendingPathComponent("Ziel")
        try Data("not a folder".utf8).write(to: fileAsDestination)
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled
        model.settings.values.destinationFolder = fileAsDestination

        model.convert([first, second])

        let items = try await awaitBatch(model)
        XCTAssertEqual(items.count, 2)
        for item in items {
            guard case .failed(let message) = item.outcome else { return XCTFail("\(item.input.lastPathComponent) succeeded") }
            XCTAssertTrue(message.hasPrefix("Output already exists"), message)
        }
        XCTAssertEqual(try Data(contentsOf: fileAsDestination), Data("not a folder".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Eins-markdown").path))
    }

    /// Ein gelöschter Zielordner wird wie in der CLI genau eine Ebene tief neu
    /// angelegt; fehlt auch sein Elternordner, endet der Lauf mit „parent
    /// directory does not exist", statt die Pfadkette still anzulegen.
    @MainActor
    func testAMissingDestinationIsRecreatedOneLevelDeepLikeTheCLI() async throws {
        let first = try copyImage(to: "Bild.png")
        let second = try copyImage(to: "Foto.png")
        let model = AppModel(defaults: .isolatedForAppTest())
        model.settings.values.imageTextRecognition = .disabled

        model.settings.values.destinationFolder = root.appendingPathComponent("fehlt/Ergebnis")
        model.convert([first, second])
        let failed = try await awaitBatch(model)
        XCTAssertEqual(failed.count, 2)
        for item in failed {
            guard case .failed(let message) = item.outcome else { return XCTFail("\(item.input.lastPathComponent) succeeded") }
            XCTAssertTrue(message.hasPrefix("The output parent directory does not exist"), message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("fehlt").path))

        model.reset()
        model.settings.values.destinationFolder = root.appendingPathComponent("Ergebnis")
        model.convert([first, second])
        let items = try await awaitBatch(model)
        XCTAssertEqual(items.map { $0.result != nil }, [true, true])
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Ergebnis/Bild-markdown/Bild.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("Ergebnis/Foto-markdown/Foto.md").path))
    }

    @MainActor
    private func awaitBatch(_ model: AppModel) async throws -> [BatchItem] {
        let deadline = Date().addingTimeInterval(10)
        while Date() < deadline {
            switch model.state {
            case .batchFinished(let items):
                return items
            case .failed(_, let message):
                throw XCTSkip("unexpected failure: \(message)")
            case .succeeded:
                XCTFail("A batch finished as a single result.")
                return []
            case .idle, .converting, .convertingBatch, .copiedToClipboard:
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        XCTFail("The batch did not finish within ten seconds.")
        return []
    }

    @discardableResult
    private func copyImage(to relativePath: String) throws -> URL {
        let target = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try FileManager.default.copyItem(
            at: Bundle.module.resourceURL!.appendingPathComponent("Fixtures/WordProcessing/fixture.png"),
            to: target
        )
        return target
    }
}
