#if os(Windows)
import Foundation

typealias WindowsLegacyWordAdapter = LibreOfficeLegacyWordAdapter<WindowsDOCBackend>

extension LibreOfficeLegacyWordAdapter where Backend == WindowsDOCBackend {
    static var isAvailable: Bool { WindowsDOCBackend.unavailableReason() == nil }
}

enum WindowsDOCBackend: LibreOfficeDOCBackend {
    private struct Runtime {
        let office: URL
        let python: URL
        let script: URL
    }

    private struct ProbeReceipt: Decodable {
        let writer: Bool
    }

    final class AvailabilityProbe: @unchecked Sendable {
        private let lock = NSLock()
        private var cached: Bool?

        func evaluate(_ probe: () throws -> Bool) throws -> Bool {
            if let cached = lock.withLock({ cached }) { return cached }
            // Abgebrochene oder fehlgeschlagene Läufe liefern keinen Befund.
            // Andere Aufträge müssen während der Writer-Probe nicht warten.
            let result = try probe()
            return lock.withLock {
                if let cached { return cached }
                cached = result
                return result
            }
        }
    }

    private static let availability = AvailabilityProbe()

    static func unavailableReason() -> String? {
        let unavailable = PlatformBackendUnavailable("isolated LibreOffice DOC")
        do {
            let available = try availability.evaluate {
                guard let runtime = findRuntime() else {
                    throw PlatformBackendUnavailable("LibreOffice with Python UNO DOC")
                }
                return try withTemporaryDirectory { directory in
                    // Der explizite Eltern-Token hält den Probe-Timeout lokal.
                    let result = try run(
                        runtime, arguments: ["--probe"], in: directory,
                        cancellation: ConversionExecution.current?.cancellation, timeout: 45)
                    if result.status == 124 { throw ConversionError.processTimedOut }
                    guard result.status == 0 else { throw unavailable }
                    return try JSONDecoder().decode(ProbeReceipt.self, from: Data(result.standardOutput.utf8))
                        .writer
                }
            }
            return available ? nil : unavailable.localizedDescription
        } catch {
            return error.localizedDescription
        }
    }

    static func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        let parent = ConversionExecution.current?.processWriteScope ?? FileManager.default.temporaryDirectory
        let directory = parent.appendingPathComponent(".pmt-doc-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        } catch {
            throw ConversionError.fileSystemFailure(error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    static func export(snapshot: URL, in directory: URL) throws -> ProcessResult {
        guard let runtime = findRuntime() else {
            throw PlatformBackendUnavailable("LibreOffice with Python UNO DOC")
        }
        return try run(
            runtime, arguments: [snapshot.path], in: directory,
            readOnlyPaths: [snapshot], timeout: ConversionExecution.current?.processTimeout ?? 30)
    }

    private static func run(
        _ runtime: Runtime, arguments: [String], in directory: URL,
        readOnlyPaths: [URL] = [], cancellation: ConversionCancellationToken? = nil, timeout: TimeInterval
    ) throws -> ProcessResult {
        try WindowsProcessRunner.run(
            executable: runtime.python,
            arguments: ["-I", "-B", "-X", "utf8", runtime.script.path] + arguments,
            currentDirectory: directory, captureStandardOutput: true, timeout: timeout,
            cancellation: cancellation, terminationGrace: 0.25, maximumCapturedBytes: 16 * 1024 * 1024,
            readOnlyPaths: [runtime.script] + readOnlyPaths, writeScope: directory,
            installedRuntime: runtime.office.appendingPathComponent("program", isDirectory: true),
            // Interne Writer-Caches niemals in den Konvertierungsordner kopieren.
            discardedOutputDirectories: ["home", "profile", "tmp"])
    }

    private static func findRuntime() -> Runtime? {
        guard let host = Bundle.main.executableURL else { return nil }
        let script = host.deletingLastPathComponent().appendingPathComponent("Word", isDirectory: true)
            .appendingPathComponent("legacy_doc.py")
        let manager = FileManager.default
        guard isRegularFile(script) else { return nil }

        // Der Standardinstaller bündelt Python und PyUNO in derselben Office-Version.
        // Der äußere python.exe-Starter legt PYTHONPATH fest, das -I ignoriert.
        // Deshalb direkt die gebündelte Laufzeit nutzen und PyUNO im Skript binden.
        let environment = ProcessInfo.processInfo.environment
        for key in ["ProgramW6432", "ProgramFiles", "ProgramFiles(x86)"] {
            guard let path = environment[key], !path.isEmpty else { continue }
            let office = URL(fileURLWithPath: path, isDirectory: true)
                .appendingPathComponent("LibreOffice", isDirectory: true).standardizedFileURL
            let program = office.appendingPathComponent("program", isDirectory: true)
            guard isRegularFile(program.appendingPathComponent("soffice.exe")),
                isRegularFile(program.appendingPathComponent("uno.py")),
                let entries = try? manager.contentsOfDirectory(
                    at: program, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            else { continue }
            let interpreters = entries.filter { $0.lastPathComponent.hasPrefix("python-core-") }
                .map {
                    $0.appendingPathComponent("bin", isDirectory: true).appendingPathComponent("python.exe")
                }
                .filter { isRegularFile($0) }
            guard interpreters.count == 1, let python = interpreters.first else { continue }
            return Runtime(office: office, python: python, script: script)
        }
        return nil
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }
}
#endif
