#if os(Windows)
import Foundation
import WinSDK
import XCTest
@testable import PoorMansTextCore

final class WindowsProcessRunnerTests: XCTestCase {
    private var workspace: URL!
    private var runDirectory: URL!
    private var fixture: URL!

    override func setUpWithError() throws {
        let binaries = try XCTUnwrap(Bundle.main.executableURL).deletingLastPathComponent()
        fixture = binaries.appendingPathComponent("PMTWindowsRunnerFixture.exe")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.path))
        workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("PMT-Runnertest-" + UUID().uuidString, isDirectory: true)
        runDirectory = workspace.appendingPathComponent("Grüße aus Köln", isDirectory: true)
        try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let workspace { try FileManager.default.removeItem(at: workspace) }
    }

    func testUnicodeArgumentsEmptyArgumentsAndCapture() throws {
        let arguments = ["", "Ärger 東京 📝", "zwei Wörter", "a\"b", #"c\d\"e"#, "Schluss\\"]
        let result = try ProcessRunner.run(
            executable: fixture, arguments: ["args"] + arguments, currentDirectory: runDirectory,
            captureStandardOutput: true, timeout: 15)
        XCTAssertEqual(result.status, 23)
        XCTAssertEqual(result.standardOutput, arguments.map { "\($0.utf8.count):\($0)" }.joined())
        XCTAssertEqual(result.standardError, "stderr")
    }

    func testWritesStayInWorkspaceAndDeclaredInputsAreReadOnly() throws {
        let output = runDirectory.appendingPathComponent("Notiz mit Umlaut ä.md")
        let privateFile = workspace.appendingPathComponent("privat.txt")
        let declaredInput = runDirectory.appendingPathComponent("freigegeben.txt")
        try Data("privater Inhalt".utf8).write(to: privateFile)
        try Data("ursprüngliche Ausgabe".utf8).write(to: output)
        try Data("freigegebener Inhalt".utf8).write(to: declaredInput)
        let result = try ProcessRunner.run(
            executable: fixture, arguments: ["files", output.path, privateFile.path, declaredInput.path],
            currentDirectory: runDirectory, timeout: 15, readOnlyPaths: [declaredInput])
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "isolated output")
        XCTAssertEqual(try String(contentsOf: privateFile, encoding: .utf8), "privater Inhalt")
        XCTAssertEqual(try String(contentsOf: declaredInput, encoding: .utf8), "freigegebener Inhalt")
    }

    func testSharedRuntimeCopiesOnlyDeclaredFiles() throws {
        // Ein portables Programm kann seinen Arbeitsordner im Paketbaum haben.
        let runtime = workspace!
        let native = runtime.appendingPathComponent("Media", isDirectory: true)
        try FileManager.default.createDirectory(at: native, withIntermediateDirectories: true)
        let tool = runtime.appendingPathComponent(fixture.lastPathComponent)
        let declaredInput = native.appendingPathComponent("include.txt")
        let privateFile = native.appendingPathComponent("omit.txt")
        let output = runDirectory.appendingPathComponent("result.txt")
        try FileManager.default.copyItem(at: fixture, to: tool)
        try Data("freigegeben".utf8).write(to: declaredInput)
        try Data("privat".utf8).write(to: privateFile)

        let files = [tool.lastPathComponent, "Media/include.txt"]
        let result = try WindowsProcessRunner.run(
            executable: tool, arguments: ["files", output.path, privateFile.path, declaredInput.path],
            currentDirectory: runDirectory, captureStandardOutput: true, timeout: 15,
            cancellation: nil, terminationGrace: 0.25, maximumCapturedBytes: 1024,
            readOnlyPaths: [runtime], writeScope: runDirectory, toolRuntimeFiles: (runtime, files))
        XCTAssertEqual(result.status, 0, result.standardError)
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "isolated output")
        XCTAssertEqual(try String(contentsOf: privateFile, encoding: .utf8), "privat")
    }

    func testCaptureLimitTimeoutAndPreCancelledRequest() throws {
        XCTAssertThrowsError(try ProcessRunner.run(
            executable: fixture, arguments: ["overflow"], currentDirectory: runDirectory,
            captureStandardOutput: true, timeout: 15, maximumCapturedBytes: 1024)) {
                XCTAssertTrue($0.localizedDescription.contains("output limit"), $0.localizedDescription)
            }
        XCTAssertThrowsError(try ProcessRunner.run(
            executable: fixture, arguments: ["sleep"], currentDirectory: runDirectory, timeout: 1)) {
                guard case ConversionError.processTimedOut = $0 else { return XCTFail("\($0)") }
            }
        let cancellation = ConversionCancellationToken()
        cancellation.cancel()
        XCTAssertThrowsError(try ProcessRunner.run(
            executable: fixture, arguments: ["sleep"], currentDirectory: runDirectory,
            cancellation: cancellation)) {
                guard case ConversionError.cancelled = $0 else { return XCTFail("\($0)") }
            }
    }

    func testCancellationStopsLongRunningTool() throws {
        let cancellation = ConversionCancellationToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { cancellation.cancel() }
        XCTAssertThrowsError(try ProcessRunner.run(
            executable: fixture, arguments: ["sleep"], currentDirectory: runDirectory, timeout: 15,
            cancellation: cancellation)) {
                guard case ConversionError.cancelled = $0 else { return XCTFail("\($0)") }
            }
    }

    func testBatchScriptIsNotALocalExecutable() throws {
        let script = runDirectory.appendingPathComponent("tool.cmd")
        try Data("@exit 7".utf8).write(to: script)
        let fake = runDirectory.appendingPathComponent("tool.exe")
        try Data("MZ not a real program".utf8).write(to: fake)
        XCTAssertFalse(WindowsProcessRunner.isLocalExecutable(fake))
        XCTAssertThrowsError(try PandocTool.resolve(script))
        XCTAssertThrowsError(try ProcessRunner.run(executable: script, arguments: [], currentDirectory: runDirectory))
    }

    func testJobEndsChildWhenParentReturns() throws {
        let result = try ProcessRunner.run(
            executable: fixture, arguments: ["spawn"], currentDirectory: runDirectory,
            captureStandardOutput: true, timeout: 15)
        XCTAssertEqual(result.status, 0, result.standardError)
        let child = try XCTUnwrap(DWORD(result.standardOutput))
        let process = OpenProcess(DWORD(SYNCHRONIZE), false, child)
        if let process {
            defer { CloseHandle(process) }
            XCTAssertEqual(WaitForSingleObject(process, 0), DWORD(WAIT_OBJECT_0))
        } else {
            XCTAssertEqual(GetLastError(), DWORD(ERROR_INVALID_PARAMETER))
        }
    }

    func testWriterTimeoutSurvivesConversionAndRunsOncePerCatalog() throws {
        final class Writer: LibreOfficeDOCBackend {
            static let calls = NSLock()
            nonisolated(unsafe) static var count = 0
            static func requireAvailable() throws {
                calls.withLock { count += 1 }
                throw ConversionError.processTimedOut
            }
            static func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
                fatalError("Probe must fail before staging")
            }
            static func export(snapshot: URL, in directory: URL) throws -> ProcessResult {
                fatalError("Probe must fail before export")
            }
        }
        let converter = DocumentConverter(adapters: [LibreOfficeLegacyWordAdapter<Writer>()])
        for expected in 1...2 {
            let item = try XCTUnwrap(converter.formatCatalog().first)
            XCTAssertTrue(item.missingTools.contains(.windowsWord))
            XCTAssertEqual(item.unavailableReason, ConversionError.processTimedOut.localizedDescription)
            XCTAssertEqual(Writer.calls.withLock { Writer.count }, expected)
        }
        let source = workspace.appendingPathComponent("Probe.doc")
        try Data("invalid".utf8).write(to: source)
        XCTAssertThrowsError(try converter.convert(.init(inputURL: source))) { error in
            guard case ConversionError.processTimedOut = error else { return XCTFail("\(error)") }
        }
    }

    func testInterruptedDOCProbeCanBeRetried() throws {
        let probe = WindowsDOCBackend.AvailabilityProbe()
        XCTAssertThrowsError(try probe.evaluate { throw ConversionError.cancelled }) {
            guard case ConversionError.cancelled = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try probe.evaluate { throw ConversionError.processTimedOut }) {
            guard case ConversionError.processTimedOut = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertTrue(try probe.evaluate { true })
        XCTAssertTrue(try probe.evaluate {
            XCTFail("A completed probe should be reused")
            return false
        })
    }

    func testProcessCopyRejectsGrowthAfterInventory() throws {
        let source = runDirectory.appendingPathComponent("source.txt")
        let target = runDirectory.appendingPathComponent("staged.txt")
        try Data("a".utf8).write(to: source)
        let reservedSize = try Data(contentsOf: source).count
        let changed = Data("ab".utf8)
        try changed.write(to: source)

        XCTAssertThrowsError(try WindowsProcessRunner.copyFile(
            from: source, to: target, maximumBytes: reservedSize, check: {})) {
            XCTAssertTrue($0.localizedDescription.contains("size limit"), "\($0)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        XCTAssertEqual(try WindowsProcessRunner.copyFile(
            from: source, to: target, maximumBytes: changed.count, check: {}), changed.count)
        XCTAssertEqual(try Data(contentsOf: target), changed)
    }

    func testProcessCopyRejectsGrowthAfterOpeningTheSource() throws {
        let source = runDirectory.appendingPathComponent("source.txt")
        let target = runDirectory.appendingPathComponent("staged.txt")
        let original = Data(repeating: 0x61, count: 300_000)
        try original.write(to: source)
        let writer = try FileHandle(forWritingTo: source)
        defer { try? writer.close() }
        try writer.seekToEnd()
        var checks = 0

        XCTAssertThrowsError(try WindowsProcessRunner.copyFile(
            from: source, to: target, maximumBytes: original.count, check: {
                checks += 1
                // Die zweite Prüfung erfolgt am gebundenen Handle vor dem ersten Lesen.
                if checks == 2 { try writer.write(contentsOf: Data([0x62])) }
            })) {
            XCTAssertTrue($0.localizedDescription.contains("size limit"), "\($0)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
    }

    func testProcessCopyChecksItsOwnCancellationAndDeadlineBetweenBlocks() throws {
        let source = runDirectory.appendingPathComponent("source.txt")
        let target = runDirectory.appendingPathComponent("staged.txt")
        let original = Data(repeating: 0x61, count: 600_000)
        try original.write(to: source)

        for reason in [ConversionError.cancelled, .processTimedOut] {
            let token = ConversionCancellationToken()
            var checks = 0
            XCTAssertThrowsError(try WindowsProcessRunner.copyFile(
                from: source, to: target, maximumBytes: original.count, check: {
                    checks += 1
                    // Nach der Prüfung vor dem ersten Schreiben beginnt der nächste Block.
                    if checks == 4 { token.stop(reason) }
                    try token.checkCancellation()
                })) {
                switch (reason, $0 as? ConversionError) {
                case (.cancelled, .cancelled?), (.processTimedOut, .processTimedOut?): break
                default: XCTFail("\($0)")
                }
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: target.path))
        }
    }

    func testAppContainerCannotConnectToLoopbackListener() throws {
        var data = WSADATA()
        XCTAssertEqual(WSAStartup(WORD(0x0202), &data), 0)
        defer { WSACleanup() }
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertNotEqual(listener, SOCKET.max)
        defer { closesocket(listener) }
        var endpoint = SOCKADDR_IN()
        endpoint.sin_family = ADDRESS_FAMILY(AF_INET)
        endpoint.sin_addr.S_un.S_addr = htonl(0x7f000001)
        let size = MemoryLayout<SOCKADDR_IN>.size
        let bound = withUnsafePointer(to: &endpoint) {
            $0.withMemoryRebound(to: SOCKADDR.self, capacity: 1) { bind(listener, $0, Int32(size)) }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listener, 1), 0)
        var endpointLength = Int32(size)
        let queried = withUnsafeMutablePointer(to: &endpoint) {
            $0.withMemoryRebound(to: SOCKADDR.self, capacity: 1) {
                getsockname(listener, $0, &endpointLength)
            }
        }
        XCTAssertEqual(queried, 0)
        let port = UInt16(bigEndian: endpoint.sin_port)
        XCTAssertNotEqual(port, 0)
        // Zuerst sicherstellen, dass der Listener ohne Isolation tatsächlich
        // erreichbar ist. Die Windows-Firewall darf anschließend Pakete auch
        // still verwerfen, statt sofort WSAEACCES zu liefern.
        let control = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertNotEqual(control, SOCKET.max)
        defer { closesocket(control) }
        let connected = withUnsafePointer(to: &endpoint) {
            $0.withMemoryRebound(to: SOCKADDR.self, capacity: 1) { connect(control, $0, Int32(size)) }
        }
        guard connected == 0 else { return XCTFail("Unrestricted loopback connection failed") }
        let accepted = accept(listener, nil, nil)
        XCTAssertNotEqual(accepted, SOCKET.max)
        closesocket(accepted)
        let result = try ProcessRunner.run(
            executable: fixture, arguments: ["network", String(port)], currentDirectory: runDirectory,
            captureStandardOutput: true, timeout: 45)
        XCTAssertEqual(result.status, 0, result.standardError)
        XCTAssertTrue([String(WSAEACCES), String(WSAETIMEDOUT)].contains(result.standardOutput),
            result.standardOutput)
    }

    func testPandocMarkdownFixture() throws {
        let pandoc = try PandocTool.resolve(nil)
        let source = runDirectory.appendingPathComponent("Prüfung 東京.md")
        let output = runDirectory.appendingPathComponent("Prüfung 東京.html")
        let lines = ["# Grüße aus Köln", "Eins **hervorgehoben**.", "Zwei mit [Link](https://example.invalid/)."]
        let original = Data(lines.joined(separator: "\n\n").utf8)
        try original.write(to: source)
        let result = try ProcessRunner.run(
            executable: pandoc, arguments: [
                "--sandbox", "--from=gfm", "--to=html5", "--output", output.path, source.path,
            ], currentDirectory: runDirectory, timeout: 30)
        XCTAssertEqual(result.status, 0, result.standardError)
        let expected = [
            "<h1 id=\"grüße-aus-köln\">Grüße aus Köln</h1>",
            "<p>Eins <strong>hervorgehoben</strong>.</p>",
            "<p>Zwei mit <a href=\"https://example.invalid/\">Link</a>.</p>",
        ].joined(separator: "\n")
        let html = try String(contentsOf: output, encoding: .utf8)
        XCTAssertEqual(html.replacingOccurrences(of: "\r\n", with: "\n").trimmingCharacters(in: .newlines), expected)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }
}
#endif
