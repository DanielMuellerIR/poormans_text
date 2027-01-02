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

    func testLiteralModeNeedsOneValidUTF8FileAndNeverAutoDetectsIt() throws {
        let file = root.appendingPathComponent("words.txt")
        let bytes = Data("  漢字\n<img src=\"https://example.invalid/a\">\n".utf8)
        try bytes.write(to: file)
        let run = try runCLI(["--literal-text", "--stdout", file.path])
        let fence = String(repeating: "\u{60}", count: 3)
        XCTAssertEqual(run.status, 0, run.standardError)
        XCTAssertEqual(run.standardOutput, fence + "\n" + String(decoding: bytes, as: UTF8.self) + fence + "\n")
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertNotEqual(try runCLI(["--stdout", file.path]).status, 0)
        XCTAssertEqual(try runCLI(["--literal-text", file.path, file.path]).status, 64)
        for data in [Data(), Data([0xc3]), Data([65, 0, 66])] {
            try data.write(to: file)
            XCTAssertNotEqual(try runCLI(["--literal-text", file.path]).status, 0)
            XCTAssertEqual(try Data(contentsOf: file), data)
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("words-markdown").path))
        }
    }

    func testLiteralStandardOutputPreservesLongUTF8AcrossReadBoundaries() throws {
        let file = root.appendingPathComponent("unicode.txt")
        let segment = String(repeating: "🌻", count: 65_535) + "Ö東京🌿a"
        let text = (0..<5).map { String($0) + segment }.joined(separator: "\n") + "\n"
        try Data(text.utf8).write(to: file)
        let run = try runCLI(["--literal-text", "--stdout", file.path])
        let fence = String(repeating: "\u{60}", count: 3)
        XCTAssertEqual(run.status, 0, run.standardError)
        XCTAssertTrue(run.standardOutput.utf8.elementsEqual((fence + "\n" + text + fence + "\n").utf8))
        XCTAssertEqual(try Data(contentsOf: file), Data(text.utf8))
    }

    func testLargeMappingListsPreserveOffsetsAndMetadataInSingleAndBatchJSON() throws {
        let file = root.appendingPathComponent("Öl & 東京.csv")
        let small = root.appendingPathComponent("Small.csv")
        let csv = (1...2401).map { "a\($0),ä\($0)\n" }.joined()
        try Data(csv.utf8).write(to: file)
        try Data("a,b\n1,2\n".utf8).write(to: small)
        for batch in [false, true] {
            let output = root.appendingPathComponent(batch ? "many" : "one")
            let args = ["--json", "--source-map", "--output", output.path, file.path]
            let run = try runCLI(args + (batch ? [small.path] : []))
            XCTAssertEqual(run.status, 0, run.standardError)
            let json = try decodeJSON(run.standardOutput)
            XCTAssertEqual(json["ok"] as? Bool, true)
            XCTAssertEqual(json["version"] as? String, ProductInfo.version)
            let entries = batch ? try XCTUnwrap(json["results"] as? [[String: Any]]) : [json]
            XCTAssertEqual(entries.count, batch ? 2 : 1)
            if batch { XCTAssertEqual((entries[1]["sourceMappings"] as? [Any])?.count, 4) }
            let item = try XCTUnwrap(entries.first)
            let md = try Data(contentsOf: URL(fileURLWithPath: XCTUnwrap(item["markdownFile"] as? String)))
            let mappings = try XCTUnwrap(item["sourceMappings"] as? [[String: [String: Any]]])
            XCTAssertEqual(mappings.count, 4802)
            for (index, map) in mappings.enumerated() {
                let row = index / 2 + 1
                let even = index.isMultiple(of: 2)
                let offset = try XCTUnwrap(map["output"]?["utf8Offset"] as? Int)
                let count = try XCTUnwrap(map["output"]?["utf8Length"] as? Int)
                XCTAssertEqual(map["source"]?["cell"] as? String, (even ? "A" : "B") + String(row))
                XCTAssertEqual(md.subdata(in: offset..<(offset + count)), Data(((even ? "a" : "ä") + String(row)).utf8))
            }
        }
        XCTAssertEqual(try Data(contentsOf: file), Data(csv.utf8))
    }

    func testAutoJobsChoosesConservativeLimitForBatchesAndMissingInputs() throws {
        func requests(_ suffix: String) throws -> [ConversionRequest] {
            try (1...6).map { index in
                let url = root.appendingPathComponent("item-\(index).\(suffix)")
                try Data("a,b\n1,2".utf8).write(to: url)
                return ConversionRequest(inputURL: url)
            }
        }
        let csv = try requests("csv")
        XCTAssertGreaterThan(BatchPreflight.availableMemory, 0)
        XCTAssertLessThanOrEqual(BatchPreflight.availableMemory, ProcessInfo.processInfo.physicalMemory)
        XCTAssertEqual(BatchPreflight.parallelism(for: csv, memory: 0, cores: 8), 1)
        let bytes: UInt64 = 16 << 30
        XCTAssertEqual(BatchPreflight.parallelism(for: csv, memory: bytes, cores: 8), 4)
        XCTAssertEqual(BatchPreflight.parallelism(for: csv, memory: 8 << 30, cores: 8), 2)
        XCTAssertEqual(BatchPreflight.parallelism(for: csv, memory: bytes, cores: 1), 1)
        XCTAssertEqual(BatchPreflight.parallelism(for: csv, memory: 3 << 30, cores: 16), 1)
        XCTAssertEqual(BatchPreflight.parallelism(for: try requests("xlsx"), memory: bytes, cores: 8), 2)
        XCTAssertEqual(BatchPreflight.parallelism(for: try requests("pdf"), memory: bytes, cores: 8), 1)
        let handle = try FileHandle(forWritingTo: csv[1].inputURL)
        try handle.truncate(atOffset: 32 << 20)
        try handle.close()
        XCTAssertEqual(BatchPreflight.parallelism(for: csv, memory: bytes, cores: 8), 1)
        try FileManager.default.removeItem(at: csv[1].inputURL)
        XCTAssertEqual(BatchPreflight.parallelism(for: csv, memory: bytes, cores: 8), 1)
    }

    func testPlanningPreservesFilesAndRenamingReservesAllOriginalNames() throws {
        let sources = ["A.csv", "A.tsv", "A-2.csv"].map { root.appendingPathComponent($0) }
        let bytes = Data("a,b\n1,2\n".utf8)
        for url in sources { try bytes.write(to: url) }
        let out = root.appendingPathComponent("export")
        let args = ["--json", "--jobs", "auto", "-o", out.path] + sources.map(\.path)
        let plan = try runCLI(["--plan"] + args)
        XCTAssertEqual(plan.status, 0, plan.standardError)
        let rows = try XCTUnwrap(try decodeJSON(plan.standardOutput)["results"] as? [[String:Any]])
        XCTAssertEqual(rows.map { $0["conflict"] as? Bool }, [false,true,false])
        XCTAssertEqual(rows.map { $0["format"] as? String }, ["csv","csv","csv"])
        XCTAssertTrue((rows[1]["suggestedOutputDirectory"] as? String)?.hasSuffix("/A-3-markdown") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        let conversion = try runCLI(["--rename-conflicts"] + args)
        XCTAssertEqual(conversion.status, 0, conversion.standardError)
        let names = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
        XCTAssertEqual(names, ["A-2-markdown", "A-3-markdown", "A-markdown"])
        let collision = try runCLI(args, display: "de")
        let errors = try XCTUnwrap(try decodeJSON(collision.standardOutput)["results"] as? [[String:Any]])
        XCTAssertEqual(errors.compactMap { $0["recovery"] as? String }, Array(repeating: "destination", count: 3))
        for url in sources { XCTAssertEqual(try Data(contentsOf: url), bytes) }
        let illegal = try runCLI(["--plan","--json",sources[0].path])
        XCTAssertEqual(illegal.status, 64)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("A-markdown").path))
    }

    func testConfirmedPlanDoesNotPickUpAFileAddedToTheSourceFolder() throws {
        let folder = root.appendingPathComponent("sources")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let original = folder.appendingPathComponent("confirmed.csv")
        let added = folder.appendingPathComponent("unconfirmed.csv")
        let csv = Data("Name,Value\nAlpha,42\n".utf8)
        try csv.write(to: original)
        let destination = root.appendingPathComponent("out")
        let arguments = ["--json", "--output", destination.path, folder.path]
        let plan = try runCLI(["--plan"] + arguments)
        XCTAssertEqual(plan.status, 0, plan.standardError)
        let json = try decodeJSON(plan.standardOutput)
        let entries = try XCTUnwrap(json["results"] as? [[String: Any]])
        let inputs = entries.compactMap { $0["input"] as? String }
        XCTAssertEqual(inputs, [original.resolvingSymlinksInPath().path])
        let confirmed = root.appendingPathComponent("confirmed.json")
        try JSONEncoder().encode(inputs).write(to: confirmed)
        try csv.write(to: added)

        let conversion = try runCLI(["--retry-inputs", confirmed.path] + arguments)
        XCTAssertEqual(conversion.status, 0, conversion.standardError)
        let results = try XCTUnwrap(try decodeJSON(conversion.standardOutput)["results"] as? [[String: Any]])
        XCTAssertEqual(results.compactMap { $0["input"] as? String }, inputs)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: destination.path), ["confirmed-markdown"])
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

        let plan = try runCLI(["--plan", "--json", alias.path, target.path])
        let rows = try XCTUnwrap(decodeJSON(plan.standardOutput)["results"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["enumeratedInput"] as? String, alias.path)
        let ids = rows.compactMap { $0["inputID"] as? String }
        XCTAssertEqual(Set(ids).count, 2)
        for selection in [[ids[1]], ids] {
            try JSONEncoder().encode(["inputIDs": selection]).write(to: list)
            let confirmed = try EnumeratedInput.retrySubset([.init(url: alias), .init(url: target)], matching: list)
            XCTAssertEqual(confirmed.map(\.url), selection.count == 1 ? [target] : [alias, target])
        }
        XCTAssertThrowsError(try EnumeratedInput.retrySubset([.init(url: target)], matching: list))
    }

    func testPlanSelectionRejectsRetargetedDirectAndParentSymlinks() throws {
        let firstTarget = root.appendingPathComponent("A.csv")
        let secondTarget = root.appendingPathComponent("B.csv")
        let other = root.appendingPathComponent("Other.csv")
        try Data("Name,Value\nAlpha,1\n".utf8).write(to: firstTarget)
        try Data("Name,Value\nBravo,2\n".utf8).write(to: secondTarget)
        try Data("Name,Value\nOther,3\n".utf8).write(to: other)

        // Relativer Symlink auf A.csv, der nach der Vorprüfung auf B.csv umgebogen wird.
        let alias = root.appendingPathComponent("Link.csv")
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: "A.csv")
        let plan = try runCLI(["--plan", "--json", alias.path, other.path])
        XCTAssertEqual(plan.status, 0, plan.standardError)
        let rows = try XCTUnwrap(decodeJSON(plan.standardOutput)["results"] as? [[String: Any]])
        let linkID = try XCTUnwrap(rows.first?["inputID"] as? String)
        let list = root.appendingPathComponent("plan-selection.json")
        try JSONEncoder().encode(["inputIDs": [linkID]]).write(to: list)

        // Unveränderter Link wird über den vollständigen CLI-Lauf akzeptiert.
        let confirmedOutput = root.appendingPathComponent("Confirmed")
        let confirmed = try runCLI([
            "--json", "--retry-inputs", list.path, "-o", confirmedOutput.path, alias.path, other.path,
        ])
        XCTAssertEqual(confirmed.status, 0, confirmed.standardOutput)
        let confirmedEntries = try XCTUnwrap(decodeJSON(confirmed.standardOutput)["results"] as? [[String: Any]])
        let markdown = try XCTUnwrap(confirmedEntries.first?["markdownFile"] as? String)
        XCTAssertTrue(try String(contentsOfFile: markdown, encoding: .utf8).contains("Alpha"))

        // Nach Umbiegen des Links auf B.csv lehnt die CLI die bestätigte ID ab.
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: "B.csv")
        let rejectedOutput = root.appendingPathComponent("RejectedRetarget")
        let rejected = try runCLI([
            "--json", "--retry-inputs", list.path, "-o", rejectedOutput.path, alias.path, other.path,
        ])
        XCTAssertNotEqual(rejected.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rejectedOutput.path))

        // Symlink im Elternordner: Zielwechsel vor dem Start muss ebenfalls abgewiesen werden.
        let dirA = root.appendingPathComponent("DirA")
        let dirB = root.appendingPathComponent("DirB")
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try Data("Name,Value\nFromDirA,10\n".utf8).write(to: dirA.appendingPathComponent("Item.csv"))
        try Data("Name,Value\nFromDirB,20\n".utf8).write(to: dirB.appendingPathComponent("Item.csv"))
        let linkedDir = root.appendingPathComponent("LinkedDir")
        try FileManager.default.createSymbolicLink(atPath: linkedDir.path, withDestinationPath: "DirA")
        let nestedItem = linkedDir.appendingPathComponent("Item.csv")

        let parentPlan = try runCLI(["--plan", "--json", nestedItem.path, other.path])
        XCTAssertEqual(parentPlan.status, 0, parentPlan.standardError)
        let parentRows = try XCTUnwrap(decodeJSON(parentPlan.standardOutput)["results"] as? [[String: Any]])
        let parentID = try XCTUnwrap(parentRows.first?["inputID"] as? String)
        try JSONEncoder().encode(["inputIDs": [parentID]]).write(to: list)

        try FileManager.default.removeItem(at: linkedDir)
        try FileManager.default.createSymbolicLink(atPath: linkedDir.path, withDestinationPath: "DirB")
        let parentRejectedOutput = root.appendingPathComponent("RejectedParentRetarget")
        let parentRejected = try runCLI([
            "--json", "--retry-inputs", list.path, "-o", parentRejectedOutput.path, nestedItem.path, other.path,
        ])
        XCTAssertNotEqual(parentRejected.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: parentRejectedOutput.path))
    }

    func testRetrySelectionEnforcesExact16MiBByteLimit() throws {
        let sample = root.appendingPathComponent("Sample.csv")
        try Data("Name,Value\nLimit,1\n".utf8).write(to: sample)
        let id = EnumeratedInput.planInputID(sample)
        let prefix = Data("{\"inputIDs\":[\"\(id)\"]}".utf8)
        let limit = 16 * 1024 * 1024
        let list = root.appendingPathComponent("selection-limit.json")

        // Exakt 16 MiB (mit abschließendem JSON-Whitespace) wird noch eingelesen.
        var atLimit = prefix
        atLimit.append(Data(repeating: 0x20, count: limit - prefix.count))
        XCTAssertEqual(atLimit.count, limit)
        try atLimit.write(to: list)
        let accepted = try EnumeratedInput.retrySubset([.init(url: sample)], matching: list)
        XCTAssertEqual(accepted.map(\.url), [sample])

        // Bereits ein Byte über 16 MiB wird von der CLI-Lesegrenze abgewiesen.
        atLimit.append(0x20)
        XCTAssertEqual(atLimit.count, limit + 1)
        try atLimit.write(to: list)
        XCTAssertThrowsError(try EnumeratedInput.retrySubset([.init(url: sample)], matching: list))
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

        let occupied = root.appendingPathComponent("occupied")
        try Data("existing".utf8).write(to: occupied)
        let second = root.appendingPathComponent("table.csv")
        try Data("Name,Value\nAlpha,42\n".utf8).write(to: second)
        for output in [missingParent, occupied] {
            let result = try runCLI(["--plan", "--json", "--output", output.path, image.path, second.path])
            XCTAssertEqual(result.status, 73, result.standardError)
            XCTAssertEqual(try decodeJSON(result.standardOutput)["ok"] as? Bool, false)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missingParent.deletingLastPathComponent().path))
        XCTAssertEqual(try Data(contentsOf: occupied), Data("existing".utf8))
    }

    func testJSONParserErrorUsesExplicitDisplayLanguage() throws {
        let cases = [
            ("--unknown", "Unknown option: --unknown", "Unbekannte Option: --unknown"),
            ("--jobs=0", "--jobs requires an integer from 1 through 4", "--jobs erwartet eine ganze Zahl von 1 bis 4."),
            ("--spreadsheet-format=csv", "Unknown spreadsheet format: csv. Use table or tsv.",
             "Unbekanntes Tabellenformat: csv. Verwende table oder tsv."),
            ("--pdf-pages=0", "--pdf-pages: selection positions must be positive integers",
             "--pdf-pages: Ungültige Auswahl 0. Verwende positive Positionen oder Bereiche wie 1,3-5."),
        ]
        for (argument, error, displayError) in cases {
            let result = try runCLI(["--json", argument], language: "en", display: "de")
            XCTAssertEqual(result.status, 64)
            let json = try decodeJSON(result.standardOutput)
            XCTAssertEqual(json["error"] as? String, error)
            XCTAssertEqual(json["displayError"] as? String, displayError)
        }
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
