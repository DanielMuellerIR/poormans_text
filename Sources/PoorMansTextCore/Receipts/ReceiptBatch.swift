import Foundation
#if os(macOS)
import Darwin
#elseif os(Linux)
import Glibc
#endif

public enum ReceiptBatchStatus: String, Codable, Sendable {
    case success, reviewRequired, failed, cancelled
}

public struct ReceiptBatchItem: Codable, Sendable {
    public let source: String
    public let output: String?
    public let status: ReceiptBatchStatus
    public let diagnostic: String?
}

public struct ReceiptBatchSummary: Codable, Sendable {
    public let items: [ReceiptBatchItem]
    public let cancelled: Bool
    public let output: String?

    public init(items: [ReceiptBatchItem], cancelled: Bool, output: String? = nil) {
        self.items = items
        self.cancelled = cancelled
        self.output = output
    }
}

public enum ReceiptBatch {
    public static func destination(for source: URL, outputDirectory: URL? = nil) -> URL {
        (outputDirectory ?? source.deletingLastPathComponent())
            .appendingPathComponent(source.lastPathComponent + ".json")
    }

    public static func run(
        inputs: [URL], mask: ReceiptMask, outputDirectory: URL? = nil,
        cancellation: ConversionCancellationToken = ConversionCancellationToken(),
        progress: (@Sendable (Int, Int, ReceiptBatchItem) -> Void)? = nil
    ) throws -> ReceiptBatchSummary {
        try mask.validate()
        if let outputDirectory { try validateDirectory(outputDirectory) }
        let outputs = inputs.map { destination(for: $0, outputDirectory: outputDirectory) }
        let keys = outputs.map(pathKey)
        let targetCounts = Dictionary(keys.map { ($0, 1) }, uniquingKeysWith: +)
        let inputPaths = Set(inputs.map(pathKey))
        let context = ConversionExecution.Context(
            cancellation: cancellation, progress: nil, processTimeout: nil)
        let items = ConversionExecution.$current.withValue(context) {
            var items: [ReceiptBatchItem] = []
            for (index, input) in inputs.enumerated() {
                let output = outputs[index]
                let key = keys[index]
                let conflict = (targetCounts[key] ?? 0) > 1 || inputPaths.contains(key)
                let item = process(input, output: output, mask: mask, conflict: conflict)
                items.append(item)
                progress?(index + 1, inputs.count, item)
            }
            return items
        }
        return ReceiptBatchSummary(items: items, cancelled: items.contains { $0.status == .cancelled })
    }

    public static func runCSV(
        inputs: [URL], mask: ReceiptMask, output: URL,
        cancellation: ConversionCancellationToken = ConversionCancellationToken(),
        progress: (@Sendable (Int, Int, ReceiptBatchItem) -> Void)? = nil
    ) throws -> ReceiptBatchSummary {
        try mask.validate()
        guard output.isFileURL, output.pathExtension.lowercased() == "csv" else {
            throw ReceiptError.invalidDocument("Choose a local .csv output file.")
        }
        try validateDirectory(output.deletingLastPathComponent())
        #if os(Windows)
        try WindowsFileSystem.validate(output)
        #elseif os(Linux)
        try LinuxPathValidation.validate(output)
        #endif
        let key = pathKey(output)
        guard !inputs.contains(where: { pathKey($0) == key }), !ReceiptJSON.destinationExists(output) else {
            throw ReceiptError.outputConflict(output)
        }
        let context = ConversionExecution.Context(
            cancellation: cancellation, progress: nil, processTimeout: nil)
        return try ConversionExecution.$current.withValue(context) {
            var csv = ReceiptCSV(mask: mask)
            var items: [ReceiptBatchItem] = []
            for (index, input) in inputs.enumerated() {
                let item: ReceiptBatchItem
                do {
                    try checkCancellation()
                    let result = try ReceiptExtractor.evaluateForExport(mask, in: ReceiptPDF.read(at: input))
                    try csv.append(result, source: input)
                    item = ReceiptBatchItem(
                        source: input.path, output: nil,
                        status: result.needsReview ? .reviewRequired : .success,
                        diagnostic: result.reviewDiagnostic)
                } catch {
                    item = ReceiptBatchItem(
                        source: input.path, output: nil,
                        status: ConversionExecution.isCancelled || Task.isCancelled ? .cancelled : .failed,
                        diagnostic: error.localizedDescription)
                }
                items.append(item)
                progress?(index + 1, inputs.count, item)
            }
            if ConversionExecution.isCancelled || Task.isCancelled {
                return cancelledCSV(items)
            }
            guard items.contains(where: { $0.status == .success || $0.status == .reviewRequired }) else {
                return ReceiptBatchSummary(items: items, cancelled: false)
            }
            do {
                try ReceiptJSON.write(csv.data, to: output)
            } catch {
                if ConversionExecution.isCancelled || Task.isCancelled {
                    return cancelledCSV(items)
                }
                throw error
            }
            return ReceiptBatchSummary(items: items, cancelled: false, output: output.path)
        }
    }

    private static func cancelledCSV(_ items: [ReceiptBatchItem]) -> ReceiptBatchSummary {
        let cancelled = items.map { item in
            guard item.status == .success || item.status == .reviewRequired else { return item }
            return ReceiptBatchItem(
                source: item.source, output: nil, status: .cancelled,
                diagnostic: "Combined CSV was cancelled.")
        }
        return ReceiptBatchSummary(items: cancelled, cancelled: true)
    }

    private static func validateDirectory(_ url: URL) throws {
        #if os(Windows)
        guard (try? WindowsFileSystem.Directory.open(at: url)) != nil else {
            throw ReceiptError.invalidOutputDirectory(url)
        }
        #else
        var isDirectory: ObjCBool = false
        guard url.isFileURL,
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
            isDirectory.boolValue
        else { throw ReceiptError.invalidOutputDirectory(url) }
        #endif
    }

    private static func process(_ input: URL, output: URL, mask: ReceiptMask, conflict: Bool)
        -> ReceiptBatchItem
    {
        do {
            try ConversionExecution.check()
            #if os(Windows)
            try WindowsFileSystem.validate(input)
            try WindowsFileSystem.validate(output)
            #endif
            guard !conflict, !ReceiptJSON.destinationExists(output) else {
                throw ReceiptError.outputConflict(output)
            }
            let document = try ReceiptPDF.read(at: input)
            let result = try ReceiptExtractor.evaluateForExport(mask, in: document)
            try result.write(to: output)
            return ReceiptBatchItem(
                source: input.path, output: output.path,
                status: result.needsReview ? .reviewRequired : .success, diagnostic: result.reviewDiagnostic)
        } catch {
            let cancelled = ConversionExecution.isCancelled
            return ReceiptBatchItem(
                source: input.path, output: nil,
                status: cancelled ? .cancelled : .failed, diagnostic: error.localizedDescription)
        }
    }

    private static func pathKey(_ url: URL) -> String {
        #if os(Windows)
        return FileSystemPath.key(url.standardizedFileURL.path)
        #else
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        #if os(macOS)
        let caseSensitive = try? parent.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames
        let name = caseSensitive == true ? url.lastPathComponent : url.lastPathComponent.lowercased()
        #else
        let name = url.lastPathComponent
        #endif
        return parent.path + "/" + name
        #endif
    }
}

enum ReceiptJSON {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func write(_ data: Data, to url: URL) throws {
        try ConversionExecution.check()
        #if os(Linux)
        try LinuxPathValidation.validate(url)
        guard !destinationExists(url) else { throw ReceiptError.outputConflict(url) }
        let publication = try LinuxOutputPublication(outputURL: url)
        try data.write(to: publication.temporaryRoot.appendingPathComponent("result"))
        do {
            try publication.publish(beforeRename: ConversionExecution.check)
        } catch ConversionError.outputAlreadyExists {
            throw ReceiptError.outputConflict(url)
        }
        #elseif os(Windows)
        let publication = try WindowsOutputPublication(outputURL: url)
        try data.write(
            to: publication.temporaryRoot.appendingPathComponent("result"), options: .withoutOverwriting)
        do {
            try publication.publish()
        } catch ConversionError.outputAlreadyExists {
            throw ReceiptError.outputConflict(url)
        }
        #else
        let parent = url.deletingLastPathComponent().resolvingSymlinksInPath()
        let staging = parent.appendingPathComponent(".pmt-receipt-" + UUID().uuidString, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(
            at: staging, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent("result")
        try data.write(to: temporary)
        try ConversionExecution.check()
        // Eine exklusive Umbenennung veröffentlicht die fertige Datei in einem Schritt.
        let status = renamex_np(temporary.path, url.path, UInt32(RENAME_EXCL))
        if status != 0 {
            let error = errno
            if error == EEXIST || destinationExists(url) { throw ReceiptError.outputConflict(url) }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        #endif
    }

    static func destinationExists(_ url: URL) -> Bool {
        #if os(Windows)
        return FileManager.default.fileExists(atPath: url.path)
        #else
        var info = stat()
        return lstat(url.path, &info) == 0
        #endif
    }
}
