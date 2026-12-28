#if os(Windows)
import Foundation

enum WindowsMediaBackend {
    static let maximumSourceBytes = 1_073_741_824
    static let maximumPages = 1_000
    static let maximumRasterBytes = 64 * 1024 * 1024
    static let maximumJSONBytes = 16 * 1024 * 1024

    private static var bundleDirectory: URL {
        let executable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        return executable.deletingLastPathComponent()
    }

    static var toolsDirectory: URL {
        bundleDirectory.appendingPathComponent("Media", isDirectory: true)
    }

    private static let mediaExecutableName = "pmt-media.exe"

    static func mediaExecutable(fileManager: FileManager = .default) -> URL {
        let shared = bundleDirectory.appendingPathComponent(mediaExecutableName)
        if fileManager.fileExists(atPath: shared.path) {
            return shared
        }
        // Entwicklungsbuilds und ältere Pakete führen die .NET-Laufzeit in Media.
        return toolsDirectory.appendingPathComponent(mediaExecutableName)
    }

    private static func sharedRuntimeFiles() throws -> [String] {
        let inventory = bundleDirectory.appendingPathComponent("pmt-media.runtime-files.json")
        let data = try VerifiedFileStaging.contents(
            of: inventory, maximumBytes: 512 * 1024,
            describedAs: "the local media runtime inventory", followSourceSymlink: false)
        guard let paths = try? JSONDecoder().decode([String].self, from: data),
            paths.count <= 4_096, paths.contains(mediaExecutableName), paths.contains("Media/pdfium.dll"),
            paths.allSatisfy({ path in
                path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { name in
                    !name.isEmpty && name.last != "."
                        && name.utf8.allSatisfy {
                            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                                || [45, 46, 95].contains($0)
                        }
                }
            })
        else { throw protocolFailure }
        let names = Set(paths.map(FileSystemPath.key))
        guard names.count == paths.count else { throw protocolFailure }
        return paths
    }

    struct InvalidMedia: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    struct ImageInfo: Decodable {
        let fileExtension: String
        let width: Int
        let height: Int
        let frameCount: Int

        var valid: Bool {
            ["png", "jpg", "gif", "tiff", "bmp", "webp", "heic"].contains(fileExtension)
                && width > 0 && height > 0 && width <= 64_000_000 / height
                && (1...maximumPages).contains(frameCount)
        }
    }

    struct PDFInfo: Decodable {
        let pageCount: Int
        let pages: [PDFPageSummary]
        let metadata: DocumentMetadata
        let hasAttachments: Bool
    }

    struct Manifest: Decodable {
        let pageCount: Int
        let indices: [Int]
    }

    struct Raster: Decodable {
        let index: Int
        let count: Int
        let width: Int
        let height: Int
        let downscaled: Bool
    }

    private struct Probe: Decodable {
        let version: Int
        let optionalImageFormats: [String]?
    }

    static func capabilities(_ format: InputFormat) throws -> Set<String> {
        try withTemporaryDirectory { directory in
            let probe: Probe = try request(["probe", format == .pdf ? "pdf" : "image"], in: directory)
            guard probe.version == 1 else {
                throw PlatformBackendUnavailable("compatible Windows media helper")
            }
            return Set(probe.optionalImageFormats ?? []).intersection(["webp", "heic"])
        }
    }

    static func unavailableReason(_ format: InputFormat) -> String? {
        do {
            _ = try capabilities(format)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    static func nativePath(_ url: URL) throws -> String {
        try url.withUnsafeFileSystemRepresentation { path in
            guard let path, let value = String(validatingCString: path) else {
                throw ConversionError.fileSystemFailure("the local media path cannot be represented")
            }
            return value
        }
    }

    static func withTemporaryDirectory<T>(_ body: (URL) throws -> T) throws -> T {
        try ConversionExecution.check()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            ".poormans-text-media-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        return try body(directory)
    }

    static func stage(_ source: URL, to snapshot: URL, maximumBytes: Int = maximumSourceBytes) throws {
        try FileSystemPath.validate(source)
        try VerifiedFileStaging.stage(
            from: source, to: snapshot, maximumBytes: maximumBytes, describedAs: "the media source")
    }

    static func identity(of snapshot: URL, original: URL) throws -> ConversionSourceIdentity {
        let fingerprint = try ConversionFileFingerprint.read(snapshot)
        return ConversionSourceIdentity(
            name: original.lastPathComponent, sha256: fingerprint.sha256,
            byteCount: fingerprint.byteCount, unavailableReason: nil)
    }

    static func imageInfo(_ snapshot: URL, in directory: URL) throws -> ImageInfo {
        let info: ImageInfo = try request(
            ["image-info", nativePath(snapshot)], in: directory, inputs: [snapshot])
        guard info.valid else { throw protocolFailure }
        return info
    }

    static func pdfInfo(_ snapshot: URL, maximumPages limit: Int, in directory: URL) throws -> PDFInfo {
        let info: PDFInfo = try request(
            ["pdf-info", nativePath(snapshot), String(limit)], in: directory, inputs: [snapshot])
        guard (1...maximumPages).contains(info.pageCount), info.pages.count == min(limit, info.pageCount),
            info.pages.enumerated().allSatisfy({ offset, page in
                guard let width = page.width, let height = page.height else { return false }
                return page.number == offset + 1 && width.isFinite && height.isFinite
                    && width > 0 && height > 0 && width <= 1_000_000 && height <= 1_000_000
                    && (page.label?.utf8.count ?? 0) <= 16_384
            })
        else { throw protocolFailure }
        return info
    }

    static func withRaster<T>(
        _ snapshot: URL, selection: SourcePreviewSelection, preview: Bool,
        _ use: (Raster, URL) throws -> T
    ) throws -> T {
        guard (1...maximumPages).contains(selection.index) else {
            throw InvalidMedia(reason: "the source raster index must be between 1 and 1000")
        }
        let edgeLimit = preview ? 1024 : 4000
        return try withTemporaryDirectory { directory in
            let manifest: Raster = try request(
                [
                    selection.kind == "page" ? "pdf-render" : "image-render",
                    nativePath(snapshot), String(selection.index), preview ? "preview" : "ocr",
                ], in: directory, inputs: [snapshot])
            guard (1...maximumPages).contains(manifest.count), manifest.index == selection.index,
                manifest.index <= manifest.count, (1...edgeLimit).contains(manifest.width),
                (1...edgeLimit).contains(manifest.height)
            else { throw protocolFailure }
            let png = directory.appendingPathComponent("raster.png")
            let header = try VerifiedFileStaging.withVerifiedSource(
                at: png, maximumBytes: preview ? SourcePreview.maximumPNGBytes : maximumRasterBytes,
                describedAs: "the locally rendered PNG", followSourceSymlink: false
            ) { file, _ in
                var prefix = Data()
                _ = try file.readChunks(
                    maximumBytes: maximumRasterBytes, chunkSize: 33, budgetExceeded: { protocolFailure }
                ) {
                    prefix.append(contentsOf: $0)
                    return false
                }
                return prefix
            }
            guard header.count == 33,
                header.prefix(16) == Data([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82]),
                header[16..<20].reduce(0, { ($0 << 8) | Int($1) }) == manifest.width,
                header[20..<24].reduce(0, { ($0 << 8) | Int($1) }) == manifest.height
            else { throw protocolFailure }
            return try use(manifest, png)
        }
    }

    static var protocolFailure: ConversionError {
        .fileSystemFailure("the local Windows media helper returned an invalid response")
    }

    static func run(
        _ name: String, arguments: [String], in directory: URL, inputs: [URL] = [],
        maximumCapturedBytes: Int = 16 * 1024 * 1024, timeout defaultTimeout: TimeInterval = 30
    ) throws -> ProcessResult {
        let executable =
            name == mediaExecutableName ? mediaExecutable() : toolsDirectory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: try nativePath(executable)) else {
            throw PlatformBackendUnavailable("Windows media helper \(name)")
        }
        let shared = name == mediaExecutableName && executable.deletingLastPathComponent() == bundleDirectory
        let runtime = shared ? bundleDirectory : toolsDirectory
        return try WindowsProcessRunner.run(
            executable: executable, arguments: arguments, currentDirectory: directory,
            captureStandardOutput: true,
            timeout: min(defaultTimeout, ConversionExecution.current?.processTimeout ?? defaultTimeout),
            cancellation: nil, terminationGrace: 0.25, maximumCapturedBytes: maximumCapturedBytes,
            readOnlyPaths: [runtime] + inputs, writeScope: directory,
            toolRuntimeFiles: shared ? (runtime, try sharedRuntimeFiles()) : nil)
    }

    static func request<T: Decodable>(
        _ arguments: [String], in directory: URL, inputs: [URL] = []
    ) throws -> T {
        let result = try run(
            mediaExecutableName, arguments: arguments, in: directory, inputs: inputs, timeout: 120)
        let detail = result.standardError.trimmingCharacters(in: .whitespacesAndNewlines)
        switch result.status {
        case 0:
            guard detail.isEmpty,
                let response = try? JSONDecoder().decode(T.self, from: Data(result.standardOutput.utf8))
            else { throw protocolFailure }
            return response
        case 65: throw InvalidMedia(reason: detail.isEmpty ? "the local media decoder failed" : detail)
        case 69: throw PlatformBackendUnavailable(detail.isEmpty ? "local Windows media decoder" : detail)
        case 74: throw ConversionError.fileSystemFailure(detail)
        default:
            throw ConversionError.fileSystemFailure(
                "the local Windows media helper exited with status \(result.status)")
        }
    }

    static func pageResult<T: Decodable>(_ name: String, in directory: URL) throws -> T {
        let data = try VerifiedFileStaging.contents(
            of: directory.appendingPathComponent(name), maximumBytes: maximumJSONBytes,
            describedAs: "the local PDF extraction result", followSourceSymlink: false)
        guard let decoded = try? JSONDecoder().decode(T.self, from: data) else { throw protocolFailure }
        return decoded
    }
}
#endif
