#if os(Windows) || os(macOS)
import Foundation
#if os(Windows)
import WinSDK
#endif
import PoorMansTextCore
import PoorMansTextPreview

private struct PreviewRequest: Decodable {
    let outputDirectory: String
    let markdownFile: String
    let assets: [String]
    let language: String
    let expectedHash: String?
}

private struct SourceCheck: Decodable {
    let input: String
    let expected: ConversionSourceIdentity
}

private struct SourceCheckResponse: Encodable {
    let ok = true
    let matches: Bool
    let state: String
}

private struct PreviewResponse: Encodable {
    let ok = true
    let html: String
    let text: String
    let limited: Bool
    let matchesExpectedOutput: Bool
    let anchors: [PreviewAnchor]
    let images: [PreviewImage]
}

private struct PreviewImage: Encodable {
    let url: URL
    let path: String
    let sha256: String
    let byteCount: Int
}

private final class ImageRegistry: PreviewImageResolver {
    #if os(Windows)
    // NTFS unterscheidet kanonisch äquivalente Unicode-Folgen. Assetnamen
    // werden weiterhin exakt mit dem dekodierten Markdown-Ziel abgeglichen.
    private typealias AssetKey = Data
    #else
    private typealias AssetKey = String
    #endif

    private let token = UUID().uuidString.lowercased()
    private let cancellation: ConversionCancellationToken
    private var registered = [AssetKey: URL]()
    private var resolved = [AssetKey: URL]()
    private var attempted = Set<AssetKey>()
    private var remainingBytes = 64 * 1024 * 1024
    private(set) var images = [PreviewImage]()

    init(_ request: PreviewRequest, root: URL, cancellation: ConversionCancellationToken) {
        self.cancellation = cancellation
        for path in request.assets.prefix(1024) where !cancellation.isCancelled {
            guard let url = try? fileURL(path, option: "asset") else { continue }
            guard let relative = Self.relative(url, to: root) else { continue }
            registered[Self.assetKey(relative)] = url
        }
    }

    static func relative(_ url: URL, to root: URL) -> String? {
        #if os(Windows)
        // Die Foundation-Pfadformen können sich durch einen führenden Slash,
        // den Trenner oder die Großschreibung des Laufwerks unterscheiden.
        let directory = root.path.replacingOccurrences(of: "\\", with: "/").split(separator: "/")
        let path = url.path.replacingOccurrences(of: "\\", with: "/").split(separator: "/")
        guard path.count > directory.count,
            zip(path, directory).allSatisfy({ Self.sameWindowsComponent($0.0, $0.1) }),
            !path.contains(".."), !path.contains(".")
        else { return nil }
        #else
        let directory = root.pathComponents
        let path = url.pathComponents
        guard path.count > directory.count, path.starts(with: directory),
            !path.contains(".."), !path.contains(".")
        else { return nil }
        #endif
        return path.dropFirst(directory.count).joined(separator: "/")
    }

    #if os(Windows)
    private static func sameWindowsComponent(_ left: Substring, _ right: Substring) -> Bool {
        Array(left.utf16).withUnsafeBufferPointer { lhs in
            Array(right.utf16).withUnsafeBufferPointer { rhs in
                CompareStringOrdinal(
                    lhs.baseAddress, Int32(lhs.count), rhs.baseAddress, Int32(rhs.count), true)
                    == CSTR_EQUAL
            }
        }
    }
    #endif

    private static func assetKey(_ path: String) -> AssetKey {
        #if os(Windows)
        Data(path.utf8)
        #else
        path
        #endif
    }

    func url(for target: String) -> URL? {
        guard !cancellation.isCancelled,
            !target.hasPrefix("/"), !target.contains("?"), !target.contains("#"),
            let path = target.removingPercentEncoding, !path.contains("\\"), !path.contains(":"),
            !path.contains("\0")
        else { return nil }
        let key = Self.assetKey(path)
        guard let local = registered[key] else { return nil }
        if let existing = resolved[key] { return existing }
        guard images.count < 64, attempted.count < 128, attempted.insert(key).inserted, remainingBytes > 0,
            let result = try? PreviewSnapshot.read(
                local, limit: min(16 * 1024 * 1024, remainingBytes), prefixLength: 0),
            let url = URL(string: "https://pmt.invalid/\(token)/\(images.count)")
        else { return nil }
        remainingBytes -= result.byteCount
        images.append(
            .init(url: url, path: canonicalPath(local), sha256: result.sha256, byteCount: result.byteCount))
        resolved[key] = url
        return url
    }
}

func handlePreviewCommand(_ arguments: [String], cancellation: ConversionCancellationToken) throws -> Bool {
    guard arguments.count >= 2, arguments[0] == "--json",
        ["render-preview", "verify-source"].contains(arguments[1])
    else { return false }
    guard arguments.count == 4, arguments[2] == "--request" else {
        throw CLIArgumentError.invalidConversionOption(
            "Expected --request FILE for preview or source verification.")
    }
    let data = try cancellation.withCancellationChecks {
        let file = try fileURL(arguments[3], option: "--request")
        return try PreviewSnapshot.read(file, limit: 1_048_576, prefixLength: 1_048_576).prefix
    }
    if arguments[1] == "verify-source" {
        let response = try cancellation.withCancellationChecks {
            let check = try JSONDecoder().decode(SourceCheck.self, from: data)
            let input = try fileURL(check.input, option: "input")
            do {
                let matches = try check.expected.matchesFile(at: input)
                return SourceCheckResponse(matches: matches, state: matches ? "verified" : "changed")
            } catch {
                // Ein nicht lesbarer Quellstand ist ein Vergleichsbefund.
                // Ein Abbruch wird dagegen vom CLI mit Status 130 gemeldet.
                try cancellation.checkCancellation()
                return SourceCheckResponse(matches: false, state: "unavailable")
            }
        }
        try writeJSON(response)
    } else {
        let response = try cancellation.withCancellationChecks {
            try renderPreview(data, cancellation: cancellation)
        }
        try writeJSON(response)
    }
    return true
}

private func renderPreview(_ data: Data, cancellation: ConversionCancellationToken) throws -> PreviewResponse
{
    let request = try JSONDecoder().decode(PreviewRequest.self, from: data)
    let root = try fileURL(request.outputDirectory, option: "outputDirectory")
    let markdown = try fileURL(request.markdownFile, option: "markdownFile")
    guard ImageRegistry.relative(markdown, to: root) != nil else {
        throw CLIArgumentError.invalidConversionOption("The preview must belong to the result folder.")
    }
    let limit = RenderedMarkdownPreview.byteLimit
    let snapshot = try PreviewSnapshot.read(markdown, limit: 1_073_741_824, prefixLength: limit + 4)
    var bytes = snapshot.prefix
    if bytes.count < snapshot.byteCount {
        for _ in 0..<3 where String(data: bytes, encoding: .utf8) == nil { bytes.removeLast() }
    }
    guard let source = String(data: bytes, encoding: .utf8) else {
        throw CLIArgumentError.invalidConversionOption("The Markdown result is not UTF-8.")
    }
    let registry = ImageRegistry(
        request, root: markdown.deletingLastPathComponent(), cancellation: cancellation)
    try cancellation.checkCancellation()
    let german = request.language == "de"
    let preview = RenderedMarkdownPreview.render(
        source, assets: registry,
        imageUnavailable: german ? "Bild in der Vorschau nicht verfügbar" : "Image unavailable in preview",
        limitMessage: german ? "Vorschau begrenzt" : "Rendered preview limited",
        metadataTitle: german ? "Dokumentmetadaten" : "Document metadata", language: request.language)
    var prefix = Data(bytes.prefix(limit))
    for _ in 0..<3 where String(data: prefix, encoding: .utf8) == nil { prefix.removeLast() }
    return PreviewResponse(
        html: preview.html, text: String(decoding: prefix, as: UTF8.self),
        limited: preview.limited || snapshot.byteCount > limit,
        matchesExpectedOutput: request.expectedHash == snapshot.sha256,
        anchors: preview.anchors, images: registry.images)
}
#endif
