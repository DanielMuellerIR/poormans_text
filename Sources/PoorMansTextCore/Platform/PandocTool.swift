import Foundation

enum PandocTool {
    static func resolve(
        _ requestedURL: URL?,
        fileManager: FileManager = .default
    ) throws -> URL {
        if let requestedURL {
            let standardizedURL = requestedURL.standardizedFileURL
            guard isRunnableFile(standardizedURL, fileManager: fileManager) else {
                throw ConversionError.pandocNotFound
            }
            return standardizedURL
        }

        #if os(Windows)
        guard let executable = resolveExecutable(named: "pandoc.exe", fileManager: fileManager) else {
            throw ConversionError.pandocNotFound
        }
        return executable
        #else
        var candidates = [
            URL(fileURLWithPath: "/opt/homebrew/bin/pandoc"),
            URL(fileURLWithPath: "/usr/local/bin/pandoc"),
        ]

        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates.append(
                contentsOf: path.split(separator: ":").map {
                    URL(fileURLWithPath: String($0)).appendingPathComponent("pandoc")
                })
        }

        if let executable = candidates.first(where: {
            isRunnableFile($0, fileManager: fileManager)
        }) {
            return executable
        }
        throw ConversionError.pandocNotFound
        #endif
    }

    #if os(Windows)
    static func resolveExecutable(named name: String, fileManager: FileManager = .default) -> URL? {
        let environment = ProcessInfo.processInfo.environment
        func value(_ name: String) -> String? {
            environment.first { $0.key.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        var directories: [String] = []
        if name == "pandoc.exe" {
            if let host = Bundle.main.executableURL {
                let portable = host.deletingLastPathComponent().appendingPathComponent(
                    "Pandoc", isDirectory: true)
                directories.append(WindowsProcessRunner.nativePath(portable))
            }
            // Der Pandoc-MSI kann benutzerbezogen oder systemweit installiert sein.
            for variable in ["ProgramFiles", "ProgramW6432", "ProgramFiles(x86)", "LOCALAPPDATA"] {
                if let root = value(variable) { directories.append(root + "\\Pandoc") }
            }
        }
        if let path = value("PATH") {
            directories += path.split(separator: ";").map {
                $0.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            }
        }
        return directories.lazy.compactMap { directory -> URL? in
            let prefix = Array(directory.utf16.prefix(3))
            guard prefix.count == 3, prefix[1] == 58, prefix[2] == 92 || prefix[2] == 47 else { return nil }
            let candidate = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(
                name, isDirectory: false)
            return isRunnableFile(candidate, fileManager: fileManager) ? candidate : nil
        }.first
    }
    #endif

    /// `isExecutableFile` prüft unter POSIX nur das Ausführ- beziehungsweise
    /// Durchsuchrecht und hält deshalb auch ein durchsuchbares Verzeichnis wie
    /// `/tmp` für ausführbar. Dann meldet `--formats` das Format als verfügbar,
    /// und erst der Prozessstart scheitert als Softwarefehler.
    ///
    /// Symlinks werden vorher aufgelöst, weil Homebrew `pandoc` genau so verlinkt.
    private static func isRunnableFile(_ url: URL, fileManager: FileManager) -> Bool {
        #if os(Windows)
        return WindowsProcessRunner.isLocalExecutable(url)
        #else
        guard fileManager.isExecutableFile(atPath: url.path) else {
            return false
        }
        let values = try? url.resolvingSymlinksInPath()
            .resourceValues(forKeys: [.isRegularFileKey])
        return values?.isRegularFile == true
        #endif
    }
}
