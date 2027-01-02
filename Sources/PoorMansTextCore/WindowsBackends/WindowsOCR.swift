#if os(Windows)
import Foundation

enum WindowsOCR {
    struct Configuration {
        let languages: [String]
        let automaticOrientation: Bool
    }

    struct Recognition {
        let standard: TextRecognition
        let structured: StructuredOCRPage?
    }

    static let structuredFallback = ConversionWarning(
        code: "ocr.structuredFallback",
        message:
            "Tesseract did not establish reliable structure for all recognized text. Standard local OCR was retained.",
        kind: .approximation)

    private static let executable = "tesseract.exe"

    static func availableLanguages() throws -> [String] {
        let tools = WindowsMediaBackend.toolsDirectory
        guard WindowsProcessRunner.isLocalExecutable(tools.appendingPathComponent(executable)) else {
            throw PlatformBackendUnavailable("Tesseract")
        }
        return try modelLanguages(in: tools.appendingPathComponent("tessdata", isDirectory: true))
    }

    // Auch das Lesen eines Profils prüft die verfügbaren Sprachkürzel.
    // Ein kompletter Tesseract-Start pro Abfrage konnte unter Emulation
    // das Zeitlimit erreichen und intakte Profile als ungültig melden.
    // Wie --list-langs prüfen wir die Namen. Die Erkennung selbst lädt
    // die ausgewählten Modelle anschließend im AppContainer.
    static func modelLanguages(in directory: URL) throws -> [String] {
        let folder = try WindowsFileSystem.Directory.open(at: directory)
        let listing = try folder.listing()
        let suffix = ".traineddata"
        var languages = [String]()
        while let entry = try listing.next() {
            try ConversionExecution.check()
            guard !entry.isDirectory, !entry.isReparsePoint, entry.name.hasSuffix(suffix) else { continue }
            let name = String(entry.name.dropLast(suffix.count))
            guard !name.isEmpty,
                name.utf8.allSatisfy({
                    (65...90).contains($0) || (97...122).contains($0)
                        || (48...57).contains($0) || $0 == 95 || $0 == 45
                })
            else { continue }
            let file = try folder.openRead(named: entry.name)
            guard try entry.matches(file), try file.inspect().st_size > 0 else { continue }
            languages.append(name)
        }
        guard !languages.isEmpty else {
            throw PlatformBackendUnavailable("installed Tesseract language data")
        }
        return languages.sorted()
    }

    static func configuration(_ requested: [String]) throws -> Configuration {
        let available = try availableLanguages()
        return Configuration(
            languages: try TesseractOCR.resolveLanguages(requested, available: available),
            automaticOrientation: available.contains("osd"))
    }

    static func diagnostics(_ settings: Configuration, options: ConversionOptions) -> [ConversionWarning] {
        var warnings: [ConversionWarning] = []
        if options.ocrLanguages.isEmpty {
            warnings.append(
                ConversionWarning(
                    code: "ocr.languageDefault",
                    message:
                        "Windows OCR uses local language data: \(settings.languages.joined(separator: ", ")).",
                    kind: .information))
        }
        return warnings
    }

    static func recognize(
        _ url: URL, raster: WindowsMediaBackend.Raster, using configuration: Configuration, method: OCRMethod,
        captureWords: Bool = false
    ) throws -> Recognition {
        try OCRConcurrencyGate.shared.withPermit {
            let models = WindowsMediaBackend.toolsDirectory.appendingPathComponent(
                "tessdata", isDirectory: true)
            return try WindowsMediaBackend.withTemporaryDirectory { directory in
                let result = try WindowsMediaBackend.run(
                    executable,
                    arguments: [
                        WindowsMediaBackend.nativePath(url), "stdout", "--tessdata-dir",
                        WindowsMediaBackend.nativePath(models), "-l",
                        configuration.languages.joined(separator: "+"),
                        "--psm", configuration.automaticOrientation ? "1" : "3", "tsv",
                    ], in: directory, inputs: [url])
                guard result.status == 0 else {
                    throw WindowsMediaBackend.InvalidMedia(reason: "local Tesseract OCR failed")
                }
                let standard = try TesseractOCR.parseTSV(
                    result.standardOutput, width: raster.width, height: raster.height,
                    captureWords: captureWords)
                let structured: StructuredOCRPage?
                if method == .structured {
                    // Konfidenzhinweise sind Teil der sichtbaren Standardausgabe.
                    // Die Strukturprojektion darf diese Hinweise nicht entfernen.
                    structured = try TesseractStructuredOCR.render(
                        result.standardOutput, referenceLines: standard.lines.map(\.text),
                        width: raster.width, height: raster.height, languages: configuration.languages)
                } else {
                    structured = nil
                }
                return Recognition(standard: standard, structured: structured)
            }
        }
    }
}
#endif
