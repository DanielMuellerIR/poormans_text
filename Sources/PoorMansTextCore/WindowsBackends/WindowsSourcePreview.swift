#if os(Windows)
import Foundation

enum WindowsSourcePreview {
    static func render(_ inputURL: URL, selection: SourcePreviewSelection) throws -> SourcePreview {
        try WindowsMediaBackend.withTemporaryDirectory { directory in
            let snapshot = directory.appendingPathComponent("source")
            do {
                try WindowsMediaBackend.stage(
                    inputURL, to: snapshot, maximumBytes: SourcePreview.maximumSourceBytes)
                return try renderVerifiedSnapshot(
                    snapshot, identity: WindowsMediaBackend.identity(of: snapshot, original: inputURL),
                    selection: selection)
            } catch let error as WindowsMediaBackend.InvalidMedia {
                throw ConversionError.invalidInput(
                    inputURL, format: selection.kind == "page" ? .pdf : .image, reason: error.reason)
            } catch let error as VerifiedFileStaging.StagingError {
                if error.kind == .source {
                    throw ConversionError.invalidInput(
                        inputURL, format: selection.kind == "page" ? .pdf : .image, reason: error.reason)
                }
                throw ConversionError.fileSystemFailure(error.reason)
            }
        }
    }

    static func renderVerifiedSnapshot(
        _ snapshot: URL, identity: ConversionSourceIdentity, selection: SourcePreviewSelection
    ) throws -> SourcePreview {
        try WindowsMediaBackend.withRaster(snapshot, selection: selection, preview: true) { raster, url in
            let png = try VerifiedFileStaging.contents(
                of: url, maximumBytes: SourcePreview.maximumPNGBytes,
                describedAs: "the local source preview", followSourceSymlink: false)
            var diagnostics = [
                ConversionWarning(
                    code: "preview.passiveRaster",
                    message:
                        "This bounded source raster is passive. Source metadata is removed and transparent pixels appear on white.",
                    kind: .information)
            ]
            if selection.kind == "page" {
                diagnostics.append(
                    ConversionWarning(
                        code: "preview.annotationsOmitted",
                        message:
                            "The source preview omits annotation appearances and may differ from a full PDF viewer.",
                        kind: .approximation))
            }
            if raster.downscaled {
                diagnostics.append(
                    ConversionWarning(
                        code: "preview.downscaled",
                        message: "The source preview was downscaled to at most 1024 pixels per edge.",
                        kind: .approximation))
            }
            return SourcePreview(
                sourceIdentity: identity, kind: selection.kind, index: raster.index, count: raster.count,
                width: raster.width, height: raster.height, png: png, byteCount: png.count,
                sha256: ConversionFileFingerprint.digest(png), diagnostics: diagnostics)
        }
    }
}
#endif
