#if os(Linux)
import Foundation

typealias LinuxLegacyWordAdapter = LibreOfficeLegacyWordAdapter<LinuxDOCBackend>

extension LibreOfficeLegacyWordAdapter where Backend == LinuxDOCBackend {
    static func isPythonUNOAvailable() -> Bool { LinuxDOCBackend.isPythonUNOAvailable() }
}

enum LinuxDOCBackend: LibreOfficeDOCBackend {
    static func isPythonUNOAvailable() -> Bool {
        (try? LinuxBackendWorkDirectory.withTemporaryDirectory { directory in
            let result = try LinuxBackendResources.runPython(
                script: "legacy_doc",
                arguments: ["--capabilities"], in: directory, timeout: 10)
            return result.status == 0
        }) == true
    }

    static func unavailableReason() -> String? {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/libreoffice") else {
            return PlatformBackendUnavailable("LibreOffice DOC").localizedDescription
        }
        return isPythonUNOAvailable()
            ? nil : PlatformBackendUnavailable("Python UNO DOC").localizedDescription
    }

    static func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        try LinuxBackendWorkDirectory.withTemporaryDirectory(body)
    }

    static func export(snapshot: URL, in directory: URL) throws -> ProcessResult {
        try LinuxBackendResources.runPython(
            script: "legacy_doc", arguments: [snapshot.path],
            in: directory, readOnlyPaths: [snapshot])
    }
}
#endif
