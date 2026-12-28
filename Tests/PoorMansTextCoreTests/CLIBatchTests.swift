import Foundation
import XCTest
@testable import PoorMansTextCore

/// Mehrere Eingaben oder ein Ordner: Die CLI wandelt alles nacheinander um,
/// hält bei einem Fehler nicht an und meldet eine Liste. Der bisherige
/// Einzelweg bleibt dabei unverändert, weil Fastra sich auf ihn verlässt.
/// Bilder mit abgeschalteter OCR brauchen weder Pandoc noch Vision, deshalb
/// laufen diese Tests überall.
final class CLIBatchTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "PoorMansTextCLIBatchTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testSeveralInputsProduceAListAndTheFirstFailureSetsTheExitCode() throws {
        let first = try copyImage(to: "Eins.png")
        let broken = root.appendingPathComponent("Kaputt.png")
        try Data("not a png".utf8).write(to: broken)
        let second = try copyImage(to: "Zwei.png")

        let result = try runCLI([
            "--json", "--image-ocr", "off", first.path, broken.path, second.path,
        ])

        XCTAssertEqual(result.status, 65, result.standardError)
        XCTAssertTrue(result.standardError.isEmpty)
        let json = try decodeJSON(result.standardOutput)
        XCTAssertEqual(Set(json.keys), ["ok", "results", "version"])
        XCTAssertEqual(json["ok"] as? Bool, false)
        XCTAssertEqual(json["version"] as? String, ProductInfo.version)
        let results = try XCTUnwrap(json["results"] as? [[String: Any]])
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(results.map { $0["ok"] as? Bool }, [true, false, true])
        XCTAssertEqual(
            Set(results[0].keys),
            ["assets", "documents", "input", "markdownFile", "metadata", "ok", "outputDirectory", "warnings"]
        )
        let documents = try XCTUnwrap(results[0]["documents"] as? [[String: Any]])
        XCTAssertEqual(documents.count, 1)
        XCTAssertEqual(documents[0]["markdownFile"] as? String, results[0]["markdownFile"] as? String)
        XCTAssertEqual(Set(results[1].keys), ["error", "input", "ok"])
        XCTAssertEqual(results[1]["input"] as? String, broken.resolvingSymlinksInPath().path)
        // Der Fehler in der Mitte hat die dritte Eingabe nicht verhindert.
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: root.appendingPathComponent("Zwei-markdown/Zwei.md").path
            )
        )
    }

    func testRetryProtectsSkippedPackageBeforeCreatingOutputRoot() throws {
        let package = root.appendingPathComponent("A.rtfd", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        try Data(#"{\rtf1 Original}"#.utf8).write(to: package.appendingPathComponent("TXT.rtf"))
        let table = root.appendingPathComponent("B.csv")
        try Data("Name,Value\nSelected,42\n".utf8).write(to: table)
        let list = root.appendingPathComponent("retry.json")
        try JSONEncoder().encode([table.path]).write(to: list)
        let output = package.appendingPathComponent("Export")
        let args = ["--retry-inputs", list.path, "-o", output.path, package.path, table.path]
        let response = try runCLI(["--json"] + args)
        XCTAssertNotEqual(response.status, 0)
        let raw = try decodeJSON(response.standardOutput)
        XCTAssertNil(raw["displayError"])
        let desktop = try decodeJSON(runCLI(["--json"] + args, display: "de").standardOutput)
        XCTAssertEqual(raw["error"] as? String, desktop["error"] as? String)
        let translated = try XCTUnwrap(desktop["displayError"] as? String)
        XCTAssertTrue(translated.contains("nicht im Quelldokument liegen"), translated)
        XCTAssertTrue(try runCLI(args, language: "de").standardError.contains(translated))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: package.path), ["TXT.rtf"])
    }

    #if !os(Windows)
    func testRetryAcceptsReportedSymlinkTargetButRejectsAmbiguousAliases() throws {
        let target = root.appendingPathComponent("Target.csv")
        let alias = root.appendingPathComponent("Link.csv")
        let second = root.appendingPathComponent("Other.csv")
        try Data("Name,Value\nLinkTest,42\n".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        try Data("Name,Value\nOther,23\n".utf8).write(to: second)
        let blocked = root.appendingPathComponent("Blocked")
        try FileManager.default.createDirectory(at: blocked.appendingPathComponent("Link-markdown"),
            withIntermediateDirectories: true)
        let first = try runCLI(["--json", "-o", blocked.path, alias.path, second.path])
        let results = try XCTUnwrap(decodeJSON(first.standardOutput)["results"] as? [[String: Any]])
        XCTAssertEqual(results.first?["ok"] as? Bool, false)
        let reported = try XCTUnwrap(results.first?["input"] as? String)
        XCTAssertEqual(reported, target.resolvingSymlinksInPath().path)
        let list = root.appendingPathComponent("retry.json")
        try JSONEncoder().encode([reported]).write(to: list)
        let output = root.appendingPathComponent("Retry")
        let args = ["--json", "--retry-inputs", list.path, "-o", output.path, alias.path]
        let ambiguous = try runCLI(args + [target.path])
        XCTAssertNotEqual(ambiguous.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
        let retry = try runCLI(args + [second.path])
        XCTAssertEqual(retry.status, 0, retry.standardOutput)
        let entries = try XCTUnwrap(decodeJSON(retry.standardOutput)["results"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 1)
        let markdown = try XCTUnwrap(entries.first?["markdownFile"] as? String)
        XCTAssertTrue(try String(contentsOfFile: markdown, encoding: .utf8).contains("LinkTest"))
        try JSONEncoder().encode([alias.path, target.path]).write(to: list)
        let both = try EnumeratedInput.retrySubset([.init(url: alias), .init(url: target)], matching: list)
        XCTAssertEqual(both.map(\.url), [alias, target])
    }
    #endif

    func testRetryPreservesFirstOccurrenceAndCreatesMissingAncestors() throws {
        let folder = root.appendingPathComponent("Input")
        let file = folder.appendingPathComponent("First/Second/Table.csv")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("Name,Value\nSelected,42\n".utf8).write(to: file)
        try Data("Name,Value\nIgnored,23\n".utf8).write(to: folder.appendingPathComponent("Other.csv"))
        let list = root.appendingPathComponent("retry.json")
        try JSONEncoder().encode([file.resolvingSymlinksInPath().path]).write(to: list)
        for direct in [true, false] {
            let output = root.appendingPathComponent(direct ? "Direct" : "Nested")
            let inputs = direct ? [file.path, folder.path] : [folder.path]
            let response = try runCLI(["--json", "--retry-inputs", list.path,
                "--output", output.path] + inputs)
            XCTAssertEqual(response.status, 0, response.standardOutput)
            let entries = try XCTUnwrap(decodeJSON(response.standardOutput)["results"] as? [[String: Any]])
            XCTAssertEqual(entries.count, 1)
            let parent = direct ? output : output.appendingPathComponent("First/Second")
            let markdown = try String(contentsOf: parent.appendingPathComponent("Table-markdown/Table.md"), encoding: .utf8)
            XCTAssertTrue(markdown.contains("Selected") && markdown.contains("42"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.appendingPathComponent("Other-markdown").path))
        }
        try JSONEncoder().encode([file.path, list.path]).write(to: list)
        let destination = root.appendingPathComponent("Rejected")
        let rejected = try runCLI(["--json", "--retry-inputs", list.path, "-o", destination.path, folder.path])
        XCTAssertNotEqual(rejected.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testAFolderIsConvertedRecursivelyAndOutputMirrorsItsStructure() throws {
        try copyImage(to: "Eingang/Deckblatt.png")
        try copyImage(to: "Eingang/Anhang/Foto.jpg")
        try Data("plain".utf8).write(to: root.appendingPathComponent("Eingang/Notiz.txt"))
        let output = root.appendingPathComponent("Ergebnis")

        let result = try runCLI([
            "--image-ocr", "off", "--output", output.path, root.appendingPathComponent("Eingang").path,
        ])

        XCTAssertEqual(result.status, 0, result.standardError)
        XCTAssertTrue(result.standardError.isEmpty)
        XCTAssertEqual(
            result.standardOutput.split(separator: "\n").map(String.init),
            [
                output.appendingPathComponent("Anhang/Foto-markdown").path,
                output.appendingPathComponent("Deckblatt-markdown").path,
            ]
        )
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: output.appendingPathComponent("Anhang/Foto-markdown/Foto.md").path
            )
        )

        // Ein zweiter Lauf in denselben Ordner darf nichts überschreiben: Beide
        // Ziele existieren schon, also beide scheitern mit Kollision (73).
        let second = try runCLI([
            "--json", "--image-ocr", "off", "--output", output.path,
            root.appendingPathComponent("Eingang").path,
        ])
        XCTAssertEqual(second.status, 73, second.standardError)
        let results = try XCTUnwrap(decodeJSON(second.standardOutput)["results"] as? [[String: Any]])
        XCTAssertEqual(results.map { $0["ok"] as? Bool }, [false, false])
    }

    func testBatchJobsValidateAndProtectEverySourceBeforeCreatingOutputParents() throws {
        for arguments in [["--jobs=0"], ["--jobs", "5"], ["--jobs=1.5"], ["--jobs"], ["--formats", "--jobs=1"]] {
            let result = try runCLI(arguments)
            XCTAssertEqual(result.status, 64, result.standardError)
        }
        let package = root.appendingPathComponent("source.rtfd")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: false)
        let inside = package.appendingPathComponent("TXT.rtf")
        let original = Data(#"{\rtf1\ansi Unchanged source document}"#.utf8)
        try original.write(to: inside)
        let csv = root.appendingPathComponent("table.csv")
        let csvBytes = Data("Name,Value\nAlpha,42\n".utf8)
        try csvBytes.write(to: csv)
        for arguments in [
            ["--json", "--jobs=2", "--output", package.appendingPathComponent("new").path, csv.path, package.path],
            ["--json", "--jobs", "2", inside.path, package.path]
        ] {
            let result = try runCLI(arguments)
            XCTAssertEqual(result.status, 73, result.standardError)
            XCTAssertEqual(try decodeJSON(result.standardOutput)["ok"] as? Bool, false)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: package.path), ["TXT.rtf"])
            XCTAssertEqual(try Data(contentsOf: inside), original)
            XCTAssertEqual(try Data(contentsOf: csv), csvBytes)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted(), ["source.rtfd", "table.csv"])
    }

    func testAFolderWithoutDocumentsAndAMissingOutputParentFailBeforeConverting() throws {
        let empty = root.appendingPathComponent("Leer", isDirectory: true)
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        let emptyResult = try runCLI(["--json", empty.path])
        XCTAssertEqual(emptyResult.status, 66, emptyResult.standardError)
        let emptyJSON = try decodeJSON(emptyResult.standardOutput)
        XCTAssertEqual(Set(emptyJSON.keys), ["error", "ok", "version"])

        let image = try copyImage(to: "Bild.png")
        let missingParent = root.appendingPathComponent("fehlt/Ergebnis")
        let parentResult = try runCLI([
            "--image-ocr", "off", "--output", missingParent.path, image.path, image.path,
        ])
        XCTAssertEqual(parentResult.status, 73, parentResult.standardError)
        XCTAssertTrue(parentResult.standardOutput.isEmpty)
        XCTAssertTrue(parentResult.standardError.hasPrefix("Error: "))
    }

    func testJSONParserErrorUsesExplicitDisplayLanguage() throws {
        let result = try runCLI(["--json", "--unknown"], language: "en", display: "de")
        XCTAssertEqual(result.status, 64)
        let json = try decodeJSON(result.standardOutput)
        XCTAssertEqual(json["error"] as? String, "Unknown option: --unknown")
        XCTAssertEqual(json["displayError"] as? String, "Unbekannte Option: --unknown")
    }

    func testTextModeReportsEachFailureAndASummaryOnStandardError() throws {
        let image = try copyImage(to: "Bild.png")
        let broken = root.appendingPathComponent("Kaputt.png")
        try Data("not a png".utf8).write(to: broken)

        let result = try runCLI(["--image-ocr", "off", image.path, broken.path])

        XCTAssertEqual(result.status, 65)
        XCTAssertEqual(
            result.standardOutput.trimmingCharacters(in: .newlines),
            root.appendingPathComponent("Bild-markdown").path
        )
        XCTAssertTrue(result.standardError.contains("Error: \(broken.path): "), result.standardError)
        XCTAssertTrue(result.standardError.hasSuffix("Error: 1 of 2 inputs failed.\n"), result.standardError)
    }

    func testParallelProgressNeverMovesTheCompletedCountBackwards() throws {
        let sources = try (0..<16).map { index in
            let source = root.appendingPathComponent("input-\(index).csv")
            try Data("Name,Value\nAlpha,42\n".utf8).write(to: source)
            return source
        }
        let result = try runCLI(["--jobs=4", "--progress", "--json"] + sources.map(\.path))
        XCTAssertEqual(result.status, 0, result.standardError)
        let pattern = try NSRegularExpression(pattern: #"; files (\d+)/16, running"#)
        let output = result.standardError as NSString
        let counts = pattern.matches(in: result.standardError, range: NSRange(location: 0, length: output.length))
            .compactMap { Int(output.substring(with: $0.range(at: 1))) }
        XCTAssertFalse(counts.isEmpty)
        XCTAssertEqual(counts, counts.sorted())
        XCTAssertEqual(counts.last, 16)
        XCTAssertEqual(try XCTUnwrap(decodeJSON(result.standardOutput)["results"] as? [[String: Any]]).count, 16)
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

    private func runCLI(_ arguments: [String], language: String = "en", display: String? = nil) throws -> (status: Int32, standardOutput: String, standardError: String) {
        let executable = try cliExecutable(for: Self.self)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable.path))

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PMT_LANGUAGE"] = language
        environment["PMT_DISPLAY_LANGUAGE"] = display
        process.environment = environment
        let standardOutput = Pipe()
        let diagnosticURL = root.appendingPathComponent(UUID().uuidString)
        try Data().write(to: diagnosticURL)
        let diagnostic = try FileHandle(forWritingTo: diagnosticURL)
        defer { try? FileManager.default.removeItem(at: diagnosticURL) }
        defer { try? diagnostic.close() }
        process.standardOutput = standardOutput
        process.standardError = diagnostic
        try process.run()
        let outputData = standardOutput.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let errorData = try Data(contentsOf: diagnosticURL)

        return (
            process.terminationStatus,
            String(data: outputData, encoding: .utf8) ?? "",
            String(data: errorData, encoding: .utf8) ?? ""
        )
    }

    private func decodeJSON(_ string: String) throws -> [String: Any] {
        try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(string.utf8)) as? [String: Any]
        )
    }
}
