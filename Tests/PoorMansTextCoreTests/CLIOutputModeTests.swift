import Foundation
import XCTest
@testable import PoorMansTextCore

/// Die Ausgabewege der CLI jenseits des Ergebnisordners: `--stdout`,
/// `--frontmatter` und `--textbundle`. Bilder ohne OCR brauchen weder Pandoc
/// noch Vision, deshalb laufen diese Tests überall.
final class CLIOutputModeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "PoorMansTextCLIOutputTests-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testPDFAndLanguageOptionsValidateBeforeConverting() throws {
        for arguments in [
            ["--docx-changes", "invalid"], ["--docx-changes="], ["--ocr-method", "invalid"], ["--ocr-method="], ["--pdf-ocr", "never"], ["--pdf-layout=bad"], ["--ocr-language", "zz-no-such-language"],
            ["--ocr-language="], ["--formats", "--pdf-ocr", "auto"],
            ["--formats", "--pdf-remove-headers-footers"], ["--formats", "--pdf-dehyphenate"],
            ["--formats", "--ocr-language", "en"],
        ] {
            let result = try runCLI(arguments)
            XCTAssertEqual(result.status, 64, result.standardError)
        }
        let image = try copyImage(to: "languages.png")
        let result = try runCLI(["--stdout", "--image-ocr=off", "--ocr-language=de,en", "--pdf-ocr=off", "--pdf-layout=legacy", image.path])
        XCTAssertEqual(result.status, 0, result.standardError)
        XCTAssertTrue(result.standardOutput.contains("images/image01.png"))
    }

    func testAdditiveDocumentJSONRetainsThePrimarySingleFileContract() throws {
        let source = root.appendingPathComponent("single.csv")
        try Data("Name,Value\nJSONBODY,42\n".utf8).write(to: source)
        let run = try runCLI(["--json", "--report", source.path])
        XCTAssertEqual(run.status, 0, run.standardError)
        let response = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(run.standardOutput.utf8)) as? [String: Any])
        let documents = try XCTUnwrap(response["documents"] as? [[String: Any]])
        XCTAssertEqual(documents.count, 1)
        XCTAssertEqual(documents[0]["sourceIndex"] as? Int, 1)
        XCTAssertEqual(documents[0]["markdownFile"] as? String, response["markdownFile"] as? String)
        XCTAssertEqual(documents[0]["assets"] as? [String], response["assets"] as? [String])
        XCTAssertEqual(response["ok"] as? Bool, true)
        XCTAssertNotNil(response["outputFiles"])
        XCTAssertNotNil(response["reportFile"])
        let path = try XCTUnwrap(response["markdownFile"] as? String)
        XCTAssertEqual(try String(contentsOfFile: path, encoding: .utf8).components(separatedBy: "JSONBODY").count - 1, 1)
    }

    func testDOCXChangeModesReachTheConverterAndCatalogRejectsTheOption() throws {
        let source = try DOCXReviewFixture.make(in: root)
        for mode in ["accept", "reject", "mark"] {
            let result = try runCLI(["--stdout", "--docx-changes=" + mode, source.path])
            XCTAssertEqual(result.status, 0, result.standardError)
            let body = result.standardOutput.components(separatedBy: "## Document comments")[0]
            XCTAssertEqual(body.components(separatedBy: "INSERTONLY").count - 1, mode == "reject" ? 0 : 1)
            XCTAssertEqual(body.components(separatedBy: "DELETEONLY").count - 1, mode == "accept" ? 0 : 1)
            XCTAssertTrue(result.standardOutput.contains("### Comment 6"))
        }
        let catalog = try runCLI(["--formats", "--docx-changes", "accept"])
        XCTAssertEqual(catalog.status, 64)
    }

    func testStandardOutputPrintsTheMarkdownAndLeavesNoFolderBehind() throws {
        let image = try copyImage(to: "Bild.png")
        let temporaryRoot = FileManager.default.temporaryDirectory
        let existing = Set(try FileManager.default.contentsOfDirectory(atPath: temporaryRoot.path))

        let result = try runCLI(["--stdout", "--image-ocr", "off", image.path])

        XCTAssertEqual(result.status, 0, result.standardError)
        XCTAssertTrue(result.standardOutput.hasPrefix("# Bild"), result.standardOutput)
        XCTAssertTrue(result.standardOutput.contains("](images/image01.png)"), result.standardOutput)
        XCTAssertTrue(
            result.standardError.contains("1 image asset(s) were not written; --stdout emits text only."),
            result.standardError
        )
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["Bild.png"])
        let leftovers = try FileManager.default.contentsOfDirectory(
            atPath: temporaryRoot.path
        ).filter { $0.hasPrefix("PoorMansTextImport-") && !existing.contains($0) }
        XCTAssertTrue(leftovers.isEmpty, "temporary output was not removed: \(leftovers)")
    }

    func testStandardOutputRejectsConflictingOptionsBeforeConverting() throws {
        let image = try copyImage(to: "Bild.png")
        let second = try copyImage(to: "Zwei.png")
        let folder = root.appendingPathComponent("Ordner", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)

        // Im JSON-Modus kommt auch der Aufruffehler als JSON auf stdout.
        let jsonConflict = try runCLI(["--stdout", "--json", image.path])
        XCTAssertEqual(jsonConflict.status, 64)
        XCTAssertEqual(try decodeJSON(jsonConflict.standardOutput)["ok"] as? Bool, false)

        for arguments in [
            ["--stdout", "--output", root.appendingPathComponent("out").path, image.path],
            ["--stdout", "--textbundle", image.path],
            // Wirkungslos, deshalb wie im Katalogmodus ein Aufruffehler
            // (Roadmap-Punkt, 2026-09-10).
            ["--stdout", "--jobs", "2", image.path],
            ["--stdout", "--jobs=4", image.path],
            ["--stdout", image.path, second.path],
            ["--stdout", folder.path],
            ["--formats", "--stdout"],
            ["--formats", "--frontmatter"],
            ["--formats", "--textbundle"],
        ] {
            let result = try runCLI(arguments)
            XCTAssertEqual(result.status, 64, arguments.joined(separator: " "))
            XCTAssertTrue(result.standardOutput.isEmpty, arguments.joined(separator: " "))
            XCTAssertTrue(result.standardError.hasPrefix("Error: "), result.standardError)
        }
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: root.path)),
            ["Bild.png", "Zwei.png", "Ordner"]
        )
    }

    func testTextbundleIsWrittenNextToTheSourceAndReportedInJSON() throws {
        let image = try copyImage(to: "Bild.png")

        let result = try runCLI(["--json", "--textbundle", "--image-ocr", "off", image.path])

        XCTAssertEqual(result.status, 0, result.standardError)
        let json = try decodeJSON(result.standardOutput)
        let bundle = root.appendingPathComponent("Bild.textbundle")
        XCTAssertEqual(json["outputDirectory"] as? String, bundle.resolvingSymlinksInPath().path)
        XCTAssertEqual(
            json["markdownFile"] as? String,
            bundle.appendingPathComponent("text.md").resolvingSymlinksInPath().path
        )
        XCTAssertEqual(
            json["assets"] as? [String],
            [bundle.appendingPathComponent("assets/image01.png").resolvingSymlinksInPath().path]
        )
        XCTAssertEqual(json["metadata"] as? [String: String], [:])

        // Ein Zielname ohne die Endung ist ein Aufruffehler, kein Dateisystemfehler.
        let named = try runCLI([
            "--textbundle", "--image-ocr", "off", "--output", root.appendingPathComponent("Ziel").path, image.path,
        ])
        XCTAssertEqual(named.status, 64, named.standardError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("Ziel").path))
    }

    func testFrontmatterOptionIsAcceptedAndReportsMissingMetadata() throws {
        let image = try copyImage(to: "Bild.png")

        let result = try runCLI(["--json", "--frontmatter", "--image-ocr", "off", image.path])

        XCTAssertEqual(result.status, 0, result.standardError)
        let json = try decodeJSON(result.standardOutput)
        let warnings = try XCTUnwrap(json["warnings"] as? [String])
        XCTAssertTrue(warnings.contains { $0.contains("no frontmatter was written") }, warnings.joined())
    }

    @discardableResult
    private func copyImage(to relativePath: String) throws -> URL {
        let target = root.appendingPathComponent(relativePath)
        try FileManager.default.copyItem(
            at: Bundle.module.resourceURL!.appendingPathComponent("Fixtures/WordProcessing/fixture.png"),
            to: target
        )
        return target
    }

    private func runCLI(
        _ arguments: [String],
        currentDirectory: URL? = nil
    ) throws -> (status: Int32, standardOutput: String, standardError: String) {
        let executable = try cliExecutable(for: Self.self)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable.path))

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PMT_LANGUAGE"] = "en"
        process.environment = environment
        process.currentDirectoryURL = currentDirectory
        let standardOutput = Pipe()
        let standardError = Pipe()
        process.standardOutput = standardOutput
        process.standardError = standardError
        try process.run()
        let outputData = standardOutput.fileHandleForReading.readDataToEndOfFile()
        let errorData = standardError.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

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
    /// `URL(fileURLWithPath: "")` ergibt das Arbeitsverzeichnis. Damit wandelte
    /// `poormans-text "$FILE"` mit leerer Variable den GANZEN Arbeitsordner
    /// rekursiv um, und `--output ""` schrieb kommentarlos dorthin — beides
    /// ohne Rückfrage und ohne Fehler (Review-Fund 2026-09-10).
    func testAnEmptyPathArgumentIsAUsageErrorInsteadOfTheWorkingDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PMTCLIEmpty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("unter", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        for url in [root.appendingPathComponent("a.png"), nested.appendingPathComponent("b.png")] {
            try Self.pngBytes.write(to: url)
        }

        for arguments in [[""], ["a.png", "--output", ""], ["a.png", "--pandoc", ""]] {
            let result = try runCLI(arguments, currentDirectory: root)
            XCTAssertEqual(result.status, 64, "\(arguments): \(result.standardError)")
            XCTAssertTrue(result.standardError.contains("empty"), result.standardError)
        }

        let created = try FileManager.default
            .subpathsOfDirectory(atPath: root.path)
            .filter { $0.hasSuffix("-markdown") }
        XCTAssertEqual(created, [], "kein Ergebnisordner darf entstanden sein")
    }

    /// Bereichs- und Formatfehler des Zeitlimits meldeten sich als fehlender
    /// Wert: „Missing value for --timeout requires positive finite seconds."
    func testAnInvalidTimeoutReportsTheRangeInsteadOfAMissingValue() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PMTCLIEmpty-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Self.pngBytes.write(to: root.appendingPathComponent("a.png"))

        for value in ["abc", "0", "-1"] {
            let result = try runCLI(["a.png", "--timeout", value], currentDirectory: root)
            XCTAssertEqual(result.status, 64, result.standardError)
            XCTAssertFalse(result.standardError.contains("Missing value"), result.standardError)
            XCTAssertTrue(result.standardError.contains("positive finite seconds"), result.standardError)
        }
    }

    private static let pngBytes = Data([
        0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D,
        0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
        0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
        0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
        0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
        0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ])

}
