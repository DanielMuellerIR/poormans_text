// Separater Einstiegspunkt für die unveränderten Ansichten des Referenzstands.
// Das Testprogramm startet weder Sparkle noch Finder-Dienste.
import AppKit
import PoorMansTextAppSupport
import PoorMansTextCore
import SwiftUI

@main @MainActor
enum MacReference {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        Task { @MainActor in
            do {
                try await run()
                exit(0)
            } catch {
                print("Reference capture failed: \(error)")
                exit(1)
            }
        }
        app.run()
    }

    static func run() async throws {
        let env = ProcessInfo.processInfo.environment
        let root = URL(fileURLWithPath: env["PMT_CAPTURE"]!, isDirectory: true)
        let token = env["PMT_VARIANT"]!
        let name = "org.poormanstext.reference." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let profileStore = ConversionProfileStore(directory: root.appendingPathComponent("Profiles-" + token))
        let model = AppModel(defaults: defaults, profileStore: profileStore)
        let dark = token.hasSuffix("dark")
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let state = root.appendingPathComponent(token, isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false)
        let csv = state.appendingPathComponent("desktop-smoke.csv")
        try "Name,Value\r\nDeskSmokeNeedle,42\r\nOther row,17\r\n".write(to: csv, atomically: true, encoding: .utf8)
        let pdf = state.appendingPathComponent("receipt.pdf")
        let sharedPDF = root.appendingPathComponent("receipt.pdf")
        if !FileManager.default.fileExists(atPath: sharedPDF.path) {
            try createReceipt(at: sharedPDF)
        }
        try FileManager.default.copyItem(at: sharedPDF, to: pdf)
        func createReceipt(at pdf: URL) throws {
            var box = CGRect(x: 0, y: 0, width: 595, height: 842)
            guard let context = CGContext(pdf as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
            context.beginPDFPage(nil)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            ("Receipt 12345" as NSString).draw(at: CGPoint(x: 50, y: 720), withAttributes: [.font: NSFont.systemFont(ofSize: 22)])
            NSGraphicsContext.restoreGraphicsState()
            context.endPDFPage()
            context.closePDF()
        }
        func show<V: View>(_ view: V, _ title: String, _ width: Int, _ height: Int) async throws {
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isExcludedFromWindowsMenu = true
            window.ignoresMouseEvents = true
            window.title = title
            let host = NSHostingView(rootView: view.environmentObject(model)
                .environment(\.locale, Locale(identifier: String(token.prefix(2))))
                .environment(\.colorScheme, dark ? .dark : .light))
            host.sizingOptions = []
            window.contentView = host
            window.setContentSize(frame.size)
            window.center()
            window.orderBack(nil)
            defer { window.orderOut(nil); window.close() }
            try await Task.sleep(for: .milliseconds(title == "preview" || title == "comparison" ? 1200 : 550))
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            let request = root.appendingPathComponent("capture")
            try "\(window.windowNumber) \(token)-\(title)\n".write(to: request, atomically: true, encoding: .utf8)
            for _ in 0..<300 {
                if !FileManager.default.fileExists(atPath: request.path) { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw CocoaError(.fileReadUnknown)
        }
        if let inputs = env["PMT_SELECTION_INPUTS"] {
            let directory = URL(fileURLWithPath: inputs, isDirectory: true)
            for (name, filename) in [
                ("pages", "pages.pdf"), ("sheets", "sheets.xlsx"), ("notes", "slides.pptx"),
                ("slides", "slides.pptx"), ("book", "book.epub"), ("large", "large.epub"),
            ] {
                var selection = ContentSelectionView(input: directory.appendingPathComponent(filename))
                selection.referenceCase = name
                try await show(selection, name, 680, 640)
            }
            if env["PMT_CAPTURE_ALL"] != "1" { return }
        }
        try await show(ContentView(), "start", 620, 452)
        #if PMT_CURRENT_CAPTURE
        try await show(ContentView(), "minimum", 560, 430)
        try await show(FormatCatalogView(pandoc: {}, commandLine: {}), "formats", 560, 440)
        #endif
        try await show(ContentView(referenceExpanded: true), "options", 620, 452)
        try await show(ReceiptBatchView(), "batch", 810, 580)
        try await show(ReceiptEditorView(input: .init(pdf: pdf)), "receipt", 1100, 720)
        try await show(ContentSelectionView(input: pdf), "selection", 680, 640)
        model.convert(csv)
        for _ in 0..<150 where model.selectedResult == nil { try await Task.sleep(for: .milliseconds(50)) }
        guard model.selectedResult != nil else { throw CocoaError(.fileReadCorruptFile) }
        try await show(ContentView(), "result", 620, 452)
        model.loadPreview()
        for _ in 0..<150 where model.preview == nil { try await Task.sleep(for: .milliseconds(50)) }
        guard model.preview != nil else { throw CocoaError(.fileReadCorruptFile) }
        try await show(ContentView(referenceComparison: false), "preview", 800, 560)
        try await show(ContentView(referenceComparison: true), "comparison", 1080, 760)
        model.closePreview()
        model.reset()
        let broken = state.appendingPathComponent("broken.xlsx")
        try Data("not-a-zip".utf8).write(to: broken)
        model.convert(broken)
        for _ in 0..<150 where model.isConverting { try await Task.sleep(for: .milliseconds(50)) }
        guard case .failed = model.state else { throw CocoaError(.fileReadCorruptFile) }
        try await show(ContentView(), "failure", 620, 452)
        model.reset()
        let first = state.appendingPathComponent("Stapel A.csv")
        let second = state.appendingPathComponent("Stapel B.csv")
        try Data("Key,Value\r\nAlpha,711".utf8).write(to: first)
        try Data("Key,Value\r\nBeta,842".utf8).write(to: second)
        model.convert([first, second])
        for _ in 0..<150 where model.isConverting { try await Task.sleep(for: .milliseconds(50)) }
        guard case .batchFinished(let items) = model.state, items.count == 2,
            items.allSatisfy({ $0.result != nil }) else { throw CocoaError(.fileReadCorruptFile) }
        try await show(ContentView(), "documents", 620, 452)
        if env["PMT_CAPTURE_CURRENT"] == "1" {
            try await show(ContentView(), "wide", 1100, 660)
        }
        model.reset()
        try model.saveProfile(named: "Büro PMT")
        try await show(ProfileControls(model: model).manager, "profiles", 600, 520)
        #if PMT_CURRENT_CAPTURE
        let plan = try BatchPreflight([first, second].map { model.request(for: $0, options: model.conversionOptions) })
        try await show(BatchPlanView(plan: plan, decide: { _ in }), "plan", 570, 405)
        model.setQueuePaused(true)
        guard model.enqueue([first, second]), model.enqueue([pdf]) else { throw CocoaError(.fileReadUnknown) }
        try await show(ConversionQueueView(), "queue", 570, 405)
        for job in model.pendingJobs { model.removeJob(job.id) }
        #endif
    }
}
