#if os(Linux) || os(Windows)
import Foundation

/// Sprachwahl und TSV-Geometrie sind für alle lokalen Tesseract-Backends identisch.
enum TesseractOCR {
    static func resolveLanguages(_ languages: [String], available: [String]) throws -> [String] {
        guard languages.count <= 8 else {
            throw OCRLanguageSelection.SelectionError("Choose at most eight OCR languages.")
        }
        let installed = available.filter { $0 != "osd" }
        guard !installed.isEmpty else {
            throw PlatformBackendUnavailable("installed Tesseract recognition language data")
        }
        if languages.isEmpty { return installed.contains("eng") ? ["eng"] : [installed[0]] }
        let aliases = [
            "de": "deu", "en": "eng", "fr": "fra", "es": "spa", "it": "ita", "pt": "por", "nl": "nld",
            "ru": "rus", "uk": "ukr", "pl": "pol", "tr": "tur", "cs": "ces", "sv": "swe", "da": "dan",
            "fi": "fin", "no": "nor", "ja": "jpn", "ko": "kor", "ar": "ara", "zh": "chi_sim",
        ]
        var resolved = [String]()
        for language in languages {
            let key = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty,
                key.utf8.allSatisfy({
                    (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
                })
            else {
                throw OCRLanguageSelection.SelectionError("Invalid OCR language: \(language)")
            }
            let parts = key.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.allSatisfy({ !$0.isEmpty }), let first = parts.first else {
                throw OCRLanguageSelection.SelectionError("Invalid OCR language: \(language)")
            }
            let base = String(first)
            let candidate: String
            if base == "zh" {
                if parts.contains("hant") {
                    candidate = "chi_tra"
                } else if parts.contains("hans") {
                    candidate = "chi_sim"
                } else {
                    candidate = parts.contains("tw") || parts.contains("hk") ? "chi_tra" : "chi_sim"
                }
            } else {
                candidate = aliases[key] ?? aliases[base] ?? key
            }
            guard installed.contains(candidate) else {
                throw OCRLanguageSelection.SelectionError(
                    "OCR language \(language) is not installed. Available: \(installed.joined(separator: ", "))"
                )
            }
            if !resolved.contains(candidate) { resolved.append(candidate) }
        }
        return resolved
    }

    static func parseTSV(_ text: String, width: Int, height: Int, captureWords: Bool = false) throws
        -> TextRecognition
    {
        guard width > 0, height > 0 else { throw RasterImageValidationError.invalid }
        var lines = [RecognizedTextLine]()
        var words = [String]()
        var bounds = CGRect.null
        var confidence = 0.0
        var count = 0
        var previousKey: String?
        var sawPage = false
        var totalWords = 0
        var recognizedWords: [RecognizedTextWord] = []
        func finish() {
            guard !words.isEmpty else { return }
            let recognized = words.joined(separator: " ")
            let uncertain = confidence / Double(count) < 55
            lines.append(
                RecognizedTextLine(
                    text: uncertain ? "[OCR uncertain: \(recognized)]" : recognized,
                    recognized: recognized,
                    bounds: CGRect(
                        x: bounds.minX / Double(width),
                        y: 1 - bounds.maxY / Double(height), width: bounds.width / Double(width),
                        height: bounds.height / Double(height))))
            words = []
            bounds = .null
            confidence = 0
            count = 0
        }
        let rows = text.split(whereSeparator: \.isNewline)
        guard rows.first?.hasPrefix("level\tpage_num\t") == true else {
            throw ConversionError.fileSystemFailure("the OCR TSV header is invalid")
        }
        for row in rows.dropFirst() {
            try ConversionExecution.check()
            let columns = row.split(separator: "\t", maxSplits: 11, omittingEmptySubsequences: false)
            guard columns.count == 12, let level = Int(columns[0]),
                let x = Int(columns[6]), let y = Int(columns[7]), let w = Int(columns[8]),
                let h = Int(columns[9]),
                x >= 0, y >= 0, w >= 0, h >= 0, x <= width, y <= height, w <= width - x, h <= height - y
            else {
                throw ConversionError.fileSystemFailure("the OCR TSV geometry is invalid")
            }
            if level == 1 {
                guard !sawPage, x == 0, y == 0, w == width, h == height else {
                    throw ConversionError.fileSystemFailure("the OCR TSV page does not match its raster")
                }
                sawPage = true
            }
            guard level == 5 else { continue }
            guard sawPage, let score = Double(columns[10]), score.isFinite, score >= 0, score <= 100 else {
                throw ConversionError.fileSystemFailure("the OCR TSV word confidence is invalid")
            }
            let word = ExtractedText.normalized(String(columns[11]))
            guard !word.isEmpty else { continue }
            guard w > 0, h > 0, totalWords < 100_000 else {
                throw ConversionError.fileSystemFailure("the OCR TSV word count exceeds its limit")
            }
            let key = columns[1...4].joined(separator: ":")
            if previousKey != key {
                finish()
                previousKey = key
            }
            words.append(word)
            if captureWords {
                recognizedWords.append(
                    RecognizedTextWord(
                        text: word,
                        bounds: CGRect(
                            x: Double(x) / Double(width), y: 1 - Double(y + h) / Double(height),
                            width: Double(w) / Double(width), height: Double(h) / Double(height)),
                        line: lines.count, isUncertain: score < 55))
            }
            bounds = bounds.union(CGRect(x: x, y: y, width: w, height: h))
            confidence += score
            count += 1
            totalWords += 1
        }
        finish()
        guard sawPage else { throw ConversionError.fileSystemFailure("the OCR TSV page is missing") }
        return TextRecognition(
            text: ExtractedText.normalized(lines.map(\.text).joined(separator: "\n")), lines: lines,
            words: recognizedWords)
    }
}
#endif
