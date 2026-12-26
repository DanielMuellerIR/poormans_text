#if os(Windows)
import Foundation
import XCTest
@testable import PoorMansTextCore

final class WindowsFileSystemTests: XCTestCase {
    func testDistinctWindowsNamesSurviveEnumerationAndHandleReads() throws {
        try withRoot { root in
            let parent = try WindowsFileSystem.Directory.open(at: root, writable: true)
            let names = ["\u{0130}.csv", "i\u{0307}.csv", "\u{0301}datei.csv", "datei.csv"]
            for (index, name) in names.enumerated() {
                try parent.writeNewFile(Data("Name,Value\nRow,\(index)\n".utf8), named: name)
            }
            let inputs = try InputEnumerator().enumerate([root, root.appendingPathComponent("DATEI.csv")])
            XCTAssertEqual(inputs.count, names.count)
            for (index, name) in names.enumerated() {
                let file = try XCTUnwrap(inputs.first { $0.url.lastPathComponent.utf16.elementsEqual(name.utf16) })
                let bytes = try VerifiedFileStaging.contents(of: file.url, maximumBytes: 64, describedAs: "fixture")
                XCTAssertEqual(bytes, Data("Name,Value\nRow,\(index)\n".utf8))
            }
            XCTAssertTrue(FileSystemPath.equal("C:/Büro/a", "c:\\BÜRO\\A"))
            XCTAssertFalse(FileSystemPath.equal("ß.csv", "ss.csv"))
        }
    }

    func testDeletedProfileNameCanImmediatelyBeReused() throws {
        try withRoot { root in
            let parent = try WindowsFileSystem.Directory.open(at: root, writable: true)
            try parent.writeNewFile(Data([1]), named: "profile.json")
            try parent.deleteFile(named: "profile.json")
            try parent.writeNewFile(Data([2]), named: "profile.json")
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("profile.json")), Data([2]))
        }
    }

    func testPendingImagesOnlyRemoveMatchingIdentities() throws {
        try withRoot { root in
            let parent = try WindowsFileSystem.Directory.open(at: root, writable: true)
            let pending = try parent.pendingImages()
            try parent.writeNewFile(Data([1]), named: "tool.dll")
            let items = try parent.listing()
            var target: String?
            while let entry = try items.next() {
                if entry.name == "tool.dll" { target = entry.pendingImageName }
            }
            let name = try XCTUnwrap(target)
            try parent.renameWithoutReplacing("tool.dll", to: pending, named: name)
            let other = "image-" + String(repeating: "f", count: 32) + ".pmt-pending"
            try pending.writeNewFile(Data([2]), named: other)
            try pending.reapImages()
            XCTAssertThrowsError(try pending.openRead(named: name))
            XCTAssertNoThrow(try pending.openRead(named: other))
        }
    }

    func testPendingImageMustMatchEveryByteAndCannotReplaceTarget() throws {
        try withRoot { root in
            let parent = try WindowsFileSystem.Directory.open(at: root, writable: true)
            let pending = try parent.pendingImages()
            XCTAssertTrue(try parent.pendingImages().matches(pending))
            let bytes = Data(repeating: 42, count: 300_003)
            try parent.writeNewFile(bytes, named: "original.dll")
            try parent.writeNewFile(bytes, named: "copy.dll")
            var modified = bytes
            modified[modified.count - 1] = 43
            try parent.writeNewFile(modified, named: "other.dll")
            let items = try parent.listing()
            while let entry = try items.next() {
                if entry.name == "copy.dll" {
                    try parent.renameWithoutReplacing(entry.name, to: pending, named: entry.pendingImageName)
                }
            }
            let candidate = try XCTUnwrap(try pending.listing().next())
            let destination = root.appendingPathComponent("fresh.dll")
            func claim(_ source: String, _ target: URL) throws -> Bool {
                try pending.claimImage(
                    matching: parent.openRead(named: source), candidates: [candidate], to: target, check: {})
            }
            XCTAssertFalse(try claim("other.dll", destination))
            XCTAssertThrowsError(try claim("original.dll", root.appendingPathComponent("other.dll")))
            XCTAssertTrue(try claim("original.dll", destination))
            XCTAssertEqual(try Data(contentsOf: destination), bytes)
            XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("other.dll")), modified)
        }
    }

    func testUntrustedPendingDirectoryIsRefused() throws {
        try withRoot { root in
            let parent = try WindowsFileSystem.Directory.open(at: root, writable: true)
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("PoorMansText-PendingImages"), withIntermediateDirectories: false)
            XCTAssertThrowsError(try parent.pendingImages())
        }
    }

    func testModelInventorySkipsEmptyFilesDirectoriesAndInvalidCodes() throws {
        try withRoot { root in
            try Data().write(to: root.appendingPathComponent("empty.traineddata"))
            XCTAssertThrowsError(try WindowsOCR.modelLanguages(in: root))
            for name in ["eng.traineddata", "deu.traineddata", "bad.code.traineddata", "osd.traineddata.tmp"] {
                try Data([42]).write(to: root.appendingPathComponent(name))
            }
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("fra.traineddata"), withIntermediateDirectories: false)
            XCTAssertEqual(try WindowsOCR.modelLanguages(in: root), ["deu", "eng"])
        }
    }

    func testUnsafeWindowsPathComponentsAreRejected() throws {
        for value in [
            "file://server/share/document.docx",
            "file:///C:/data/report.docx:secret",
            "file:///C:/data/LPT%C2%B9.txt",
            "file:///C:/data/Report.",
            "file:///C:/data/Report%20",
            "file:///C:/data/../report.docx",
            "file:///C:/data/report%00.docx",
            "file:///C:/data/sub%2Fdocument.docx",
            "file:///C:/data/sub%5cdocument.docx",
        ] {
            let url = try XCTUnwrap(URL(string: value))
            XCTAssertThrowsError(try WindowsFileSystem.validate(url), value)
        }
        try WindowsFileSystem.validate(XCTUnwrap(URL(string: "file:///C:/data/Caf%C3%A9.docx")))
    }

    func testExistingOutputFolderIsPreservedAndPublicationIsAtomic() throws {
        try withRoot { root in
            let parent = try WindowsFileSystem.Directory.open(at: root, writable: true)
            let staged = root.appendingPathComponent("staged", isDirectory: true)
            let existing = root.appendingPathComponent("result", isDirectory: true)
            _ = try parent.createPrivateDirectory(named: "staged")
            _ = try parent.createPrivateDirectory(named: "result")
            try Data("new".utf8).write(to: staged.appendingPathComponent("document.md"))
            try Data("old".utf8).write(to: existing.appendingPathComponent("document.md"))

            XCTAssertThrowsError(try parent.renameWithoutReplacing("staged", to: parent, named: "result"))
            XCTAssertEqual(try Data(contentsOf: existing.appendingPathComponent("document.md")), Data("old".utf8))
            XCTAssertEqual(try Data(contentsOf: staged.appendingPathComponent("document.md")), Data("new".utf8))

            try parent.renameWithoutReplacing("staged", to: parent, named: "published")
            XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
            let published = root.appendingPathComponent("published").appendingPathComponent("document.md")
            XCTAssertEqual(try Data(contentsOf: published), Data("new".utf8))
        }
    }

    func testOpenDirectoryPinsAncestorsAndReportsFileIdentity() throws {
        try withRoot { root in
            let parent = try WindowsFileSystem.Directory.open(at: root, writable: true)
            let child = try parent.createPrivateDirectory(named: "branch").createPrivateDirectory(named: "nested")
            let sameChild = try WindowsFileSystem.Directory.open(
                at: root.appendingPathComponent("branch").appendingPathComponent("nested"))
            XCTAssertTrue(try child.matches(sameChild))
            XCTAssertFalse(try child.matches(parent))
            try withExtendedLifetime(child) {
                XCTAssertThrowsError(try parent.renameWithoutReplacing("branch", to: parent, named: "elsewhere"))
            }
        }
    }

    func testStagingRefusesToReplaceExistingFileAndEnforcesByteBudget() throws {
        try withRoot { root in
            let source = root.appendingPathComponent("source.txt")
            let destination = root.appendingPathComponent("staged.txt")
            let original = Data(repeating: 0x61, count: 300_000)
            try original.write(to: source)
            let existing = Data("existing".utf8)
            try existing.write(to: destination)
            XCTAssertThrowsError(try VerifiedFileStaging.stage(
                from: source, to: destination, maximumBytes: original.count, describedAs: "fixture"))
            XCTAssertEqual(try Data(contentsOf: destination), existing)
            try FileManager.default.removeItem(at: destination)
            XCTAssertThrowsError(try VerifiedFileStaging.stage(
                from: source, to: destination, maximumBytes: original.count - 1, describedAs: "fixture"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            XCTAssertEqual(try VerifiedFileStaging.stage(
                from: source, to: destination, maximumBytes: original.count, describedAs: "fixture"), original.count)
            XCTAssertEqual(try Data(contentsOf: destination), original)
        }
    }

    func testPositionalReadLeavesTheSequentialReaderAtItsPreviousOffset() throws {
        try withRoot { root in
            let path = root.appendingPathComponent("positions.bin")
            try Data("abcdefghijk".utf8).write(to: path)
            try VerifiedFile.open(at: path, failure: { _ in CocoaError(.fileReadUnknown) }) { source in
                var bytes = Data(count: 3)
                for (offset, expected) in [(nil, "abc"), (Int64(8), "ijk"), (nil, "def")] {
                    XCTAssertEqual(try bytes.withUnsafeMutableBytes { try source.readFully(into: $0, at: offset) }, 3)
                    XCTAssertEqual(bytes, Data(expected.utf8))
                }
            }
        }
    }

    func testPackageSnapshotCopiesNestedFilesAndEnforcesTheAggregateBudget() throws {
        try withRoot { root in
            let source = root.appendingPathComponent("source.rtfd", isDirectory: true)
            let attachments = source.appendingPathComponent("attachments", isDirectory: true)
            let snapshot = root.appendingPathComponent("snapshot.rtfd", isDirectory: true)
            try FileManager.default.createDirectory(at: attachments, withIntermediateDirectories: true)
            let rtf = Data("{\\rtf1 Original document}".utf8)
            let attachment = Data("attachment".utf8)
            try rtf.write(to: source.appendingPathComponent("TXT.rtf"))
            try attachment.write(to: attachments.appendingPathComponent("attachment.txt"))

            let size = rtf.count + attachment.count
            func stage(maximumBytes: Int) throws {
                try VerifiedDirectoryStaging.stage(
                    from: source, to: snapshot, maximumFileBytes: size, maximumTotalBytes: maximumBytes,
                    maximumEntries: 3, describedAs: "RTFD fixture")
            }
            XCTAssertThrowsError(try stage(maximumBytes: size - 1))
            XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.path))
            try stage(maximumBytes: size)
            XCTAssertEqual(try Data(contentsOf: snapshot.appendingPathComponent("TXT.rtf")), rtf)
            XCTAssertEqual(try Data(contentsOf: snapshot.appendingPathComponent("attachments/attachment.txt")), attachment)
        }
    }

    func testReparsePointsCannotRedirectSourceTraversalOrPackageStaging() throws {
        try withRoot { root in
            let source = root.appendingPathComponent("folder", isDirectory: true)
            let outside = root.appendingPathComponent("outside", isDirectory: true)
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            let link = source.appendingPathComponent("redirect")
            do {
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
            } catch {
                // Junctions brauchen im normalen Benutzerkonto keinen
                // Entwicklermodus. Nur konstante Namen an cmd übergeben.
                let process = Process()
                let system = try XCTUnwrap(ProcessInfo.processInfo.environment["SystemRoot"]
                    ?? ProcessInfo.processInfo.environment["SYSTEMROOT"])
                process.executableURL = URL(fileURLWithPath: system).appendingPathComponent("System32/cmd.exe")
                process.currentDirectoryURL = root
                process.arguments = ["/d", "/c", "mklink", "/J", "folder\\redirect", "outside"]
                try process.run()
                process.waitUntilExit()
                XCTAssertEqual(process.terminationStatus, 0)
            }
            defer { try? FileManager.default.removeItem(at: link) }
            try Data("outside".utf8).write(to: outside.appendingPathComponent("external.csv"))
            let local = source.appendingPathComponent("local.csv")
            try Data("local".utf8).write(to: local)
            let redirectedRoot = link.appendingPathComponent("batch", isDirectory: true)
            XCTAssertThrowsError(try BatchConverter().convert(
                [ConversionRequest(inputURL: local)], outputRoots: [redirectedRoot]))
            XCTAssertThrowsError(try WindowsFileSystem.ensureDirectory(
                at: redirectedRoot.appendingPathComponent("nested"), intermediates: true))
            XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("batch").path))
            XCTAssertThrowsError(try VerifiedFileStaging.contents(
                of: link.appendingPathComponent("external.csv"), maximumBytes: 64, describedAs: "fixture"))
            let inputs = try InputEnumerator().enumerate([source])
            XCTAssertEqual(inputs.map { $0.url.lastPathComponent }, ["local.csv"])
            let snapshot = root.appendingPathComponent("snapshot", isDirectory: true)
            XCTAssertThrowsError(try VerifiedDirectoryStaging.stage(
                from: source, to: snapshot, maximumFileBytes: 64, maximumTotalBytes: 64,
                maximumEntries: 10, describedAs: "fixture"))
            XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.path))
        }
    }

    func testZIPUpdateKeepsExistingReaderAndPreservesUntouchedLocalRecord() throws {
        try withRoot { root in
            let archive = try XCTUnwrap(Data(base64Encoded: """
                UEsDBBQAAAAIAIRamV1sCcmFLwAAADgAAAARAAAAd29yZC9kb2N1bWVudC54bWyzSclPLs1N
                zSuxs0nKT6m0symwC8/MS8kvL1ZIy6woKS1KtdEvsLPRh0jqw1UDAFBLAwQUAAAACACEWpld
                uUFzVRIAAAAQAAAAFwAAAHdvcmQvbWVkaWEvcmV0YWluZWQuYmluC0otSczMS01RKEiszMlP
                TAEAUEsBAhQDFAAAAAgAhFqZXWwJyYUvAAAAOAAAABEAAAAAAAAAAAAAAIABAAAAAHdvcmQv
                ZG9jdW1lbnQueG1sUEsBAhQDFAAAAAgAhFqZXblBc1USAAAAEAAAABcAAAAAAAAAAAAAAIAB
                XgAAAHdvcmQvbWVkaWEvcmV0YWluZWQuYmluUEsFBgAAAAACAAIAhAAAAKUAAAAAAA==
                """, options: [.ignoreUnknownCharacters]))
            let retainedRecord = try XCTUnwrap(Data(base64Encoded:
                "UEsDBBQAAAAIAIRamV25QXNVEgAAABAAAAAXAAAAd29yZC9tZWRpYS9yZXRhaW5lZC5iaW4LSi1JzMxLTVEoSKzMyU9MAQA="))
            let source = root.appendingPathComponent("source.zip")
            try archive.write(to: source)
            let original = Data("<document><body><p>Windows fixture</p></body></document>".utf8)
            let reader = try ZIPArchiveInspector.openVerifiedPackage(from: source, into: root, named: "verified.zip")
            let document = "word/document.xml"
            let added = "word/footnotes.xml"
            XCTAssertEqual(try reader.data(named: document), original)
            XCTAssertEqual(try Data(contentsOf: reader.url), archive)

            let patches = root.appendingPathComponent("patches", isDirectory: true)
            try FileManager.default.createDirectory(
                at: patches.appendingPathComponent("word", isDirectory: true), withIntermediateDirectories: true)
            let replacement = Data("<document><body><p>Edited</p></body></document>".utf8)
            let footnotes = Data("<footnotes/>".utf8)
            try replacement.write(to: patches.appendingPathComponent(document))
            try footnotes.write(to: patches.appendingPathComponent(added))
            try WindowsZIPUpdate.replace(in: reader.url, members: [document, added], from: patches)

            XCTAssertEqual(try reader.data(named: document), original)
            let updated = try ZIPArchiveInspector.packageContents(at: reader.url, entryNames: [document, added])
            XCTAssertEqual(updated.entryNames, [document, added, "word/media/retained.bin"])
            XCTAssertEqual(updated.entries[document], replacement)
            XCTAssertEqual(updated.entries[added], footnotes)
            XCTAssertNotNil(try Data(contentsOf: reader.url).range(of: retainedRecord))
            XCTAssertEqual(try Data(contentsOf: source), archive)
        }
    }

    private func withRoot(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            "PoorMansTextWindowsFileSystemTests-\(UUID())", isDirectory: true)
        try WindowsFileSystem.createPrivateDirectory(at: root)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }
}
#endif
