#if os(Linux)
import Foundation
import CPMTLinux

/// Lokale Standard-OCR. Eingaben werden vor Tesseract vollständig als begrenzte
/// PNGs geprüft; Sprachmodelle stammen ausschließlich aus der Hostinstallation.
enum LinuxOCR {
    static let executable = URL(fileURLWithPath: "/usr/bin/tesseract")

    static func availableLanguages() throws -> [String] {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw PlatformBackendUnavailable("local Tesseract OCR")
        }
        return try LinuxBackendWorkDirectory.withTemporaryDirectory { directory in
            let result = try ProcessRunner.run(
                executable: executable, arguments: ["--list-langs"],
                currentDirectory: directory, captureStandardOutput: true,
                timeout: min(10, ConversionExecution.current?.processTimeout ?? 10),
                maximumCapturedBytes: 65_536, writeScope: directory)
            guard result.status == 0 else {
                throw PlatformBackendUnavailable("installed Tesseract language data")
            }
            return result.standardOutput.split(whereSeparator: \.isNewline).dropFirst().map(String.init)
                .filter {
                    !$0.isEmpty
                        && $0.utf8.allSatisfy {
                            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                                || $0 == 95 || $0 == 45
                        }
                }.sorted()
        }
    }

    static func resolveLanguages(_ languages: [String], available: [String]) throws -> [String] {
        try TesseractOCR.resolveLanguages(languages, available: available)
    }

    static func recognize(pngURL: URL, languages: [String] = [], receiptGeometry: Bool = false) throws
        -> TextRecognition
    {
        try ConversionExecution.check()
        let available = try availableLanguages()
        let receiptLanguages = ["deu", "eng"].filter(available.contains)
        let requested = receiptGeometry && languages.isEmpty ? receiptLanguages : languages
        let selected = try resolveLanguages(requested, available: available)
        return try OCRConcurrencyGate.shared.withPermit {
            try LinuxBackendWorkDirectory.withTemporaryDirectory { directory in
                let source = directory.appendingPathComponent("source.png")
                try VerifiedFileStaging.stage(
                    from: pngURL, to: source, maximumBytes: 256 * 1024 * 1024,
                    describedAs: "the local OCR raster")
                let bytes = try Data(contentsOf: source)
                let dimensions = try validatedDimensions(bytes)
                let result = try ProcessRunner.run(
                    executable: executable,
                    arguments: [
                        source.path, "stdout", "-l", selected.joined(separator: "+"),
                        "--psm", !receiptGeometry && available.contains("osd") ? "1" : "3", "tsv",
                    ],
                    currentDirectory: directory, captureStandardOutput: true,
                    timeout: ConversionExecution.current?.processTimeout ?? 30,
                    maximumCapturedBytes: 16 * 1024 * 1024, writeScope: directory)
                guard result.status == 0 else {
                    throw ConversionError.fileSystemFailure(
                        "local Tesseract OCR failed: \(result.standardError)")
                }
                return try TesseractOCR.parseTSV(
                    result.standardOutput, width: dimensions.width, height: dimensions.height,
                    captureWords: receiptGeometry)
            }
        }
    }

    private static func validatedDimensions(_ data: Data) throws -> (width: Int, height: Int) {
        guard data.count >= 24, data.prefix(8) == Data([137, 80, 78, 71, 13, 10, 26, 10]) else {
            throw RasterImageValidationError.invalid
        }
        func number(_ offset: Int) -> Int { data[offset..<(offset + 4)].reduce(0) { $0 * 256 + Int($1) } }
        let width = number(16), height = number(20)
        guard width > 0, height > 0, height <= 16_000_000, width <= 16_000_000 / height else {
            throw RasterImageValidationError.exceedsLimits
        }
        var info = pmt_image_info()
        let status = data.withUnsafeBytes {
            pmt_validate_png($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &info)
        }
        guard status == PMT_IMAGE_OK, Int(info.width) == width, Int(info.height) == height else {
            throw RasterImageValidationError.invalid
        }
        return (width, height)
    }

    static func parseTSV(_ text: String, width: Int, height: Int) throws -> TextRecognition {
        try TesseractOCR.parseTSV(text, width: width, height: height)
    }
}
#endif
