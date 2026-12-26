#if os(Windows)
import Foundation

struct WindowsImageAdapter: DocumentConversionAdapter {
    let supportedFormatDescriptors = [PlatformFormatDescriptors.image]

    func unavailableReason(for format: InputFormat) -> String? {
        WindowsMediaBackend.unavailableReason(format)
    }

    func inspectInput(at inputURL: URL) throws -> AdapterInputDetection {
        let expected = PlatformFormatDescriptors.image.fileExtensions.contains(
            inputURL.pathExtension.lowercased())
        do {
            let prefix = try VerifiedFileStaging.prefix(
                of: inputURL, maximumBytes: WindowsMediaBackend.maximumSourceBytes, prefixBytes: 4096,
                describedAs: "the image source")
            guard Self.hasImageSignature(prefix) else {
                return expected
                    ? .invalid(format: .image, priority: 106, reason: "the image signature is missing")
                    : .noMatch
            }
            try WindowsMediaBackend.withTemporaryDirectory { directory in
                let snapshot = directory.appendingPathComponent("source")
                try WindowsMediaBackend.stage(inputURL, to: snapshot)
                _ = try WindowsMediaBackend.imageInfo(snapshot, in: directory)
            }
            return .match(.init(format: .image, priority: 106, expectedWarnings: []))
        } catch {
            try ConversionExecution.check()
            if case ConversionError.processTimedOut = error { throw error }
            if case ConversionError.fileSystemFailure = error { throw error }
            return expected
                ? .invalid(format: .image, priority: 106, reason: error.localizedDescription) : .noMatch
        }
    }

    func convert(_ context: AdapterConversionContext) throws -> StagedConversionResult {
        let snapshot = context.workDirectory.appendingPathComponent("verified-image-source")
        do {
            try WindowsMediaBackend.stage(context.resolvedInputURL, to: snapshot)
            let info = try WindowsMediaBackend.imageInfo(snapshot, in: context.workDirectory)
            return try writeResult(context, snapshot: snapshot, info: info)
        } catch let error as WindowsMediaBackend.InvalidMedia {
            throw ConversionError.invalidInput(context.inputURL, format: .image, reason: error.reason)
        } catch let error as VerifiedFileStaging.StagingError where error.kind == .source {
            throw ConversionError.invalidInput(context.inputURL, format: .image, reason: error.reason)
        }
    }

    private func writeResult(
        _ context: AdapterConversionContext, snapshot: URL, info: WindowsMediaBackend.ImageInfo
    ) throws -> StagedConversionResult {
        let asset = "images/image01.\(info.fileExtension)"
        let assetURL = context.stagedOutputDirectory.appendingPathComponent(asset)
        try FileManager.default.createDirectory(
            at: assetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: snapshot, to: assetURL)
        let stem = context.inputURL.deletingPathExtension().lastPathComponent
        let heading = MarkdownEscaping.heading(stem.isEmpty ? "Image" : stem)
        let fallbackRaster = ["heic", "tiff"].contains(info.fileExtension)
        var markdown =
            fallbackRaster
            ? "# \(heading)\n\n[Original image](\(asset))"
            : "# \(heading)\n\n![\(heading)](\(asset))"
        var diagnostics = BoundedConversionDiagnostics()
        var assets = [asset]
        if fallbackRaster {
            let sourceBytes = try snapshot.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            var previewBytes = 0
            for index in 1...info.frameCount {
                let relative = "images/frame-\(index).png"
                let target = context.stagedOutputDirectory.appendingPathComponent(relative)
                previewBytes += try WindowsMediaBackend.withRaster(
                    snapshot, selection: .frame(index), preview: true
                ) {
                    raster, png in
                    guard raster.count == info.frameCount else { throw WindowsMediaBackend.protocolFailure }
                    let data = try VerifiedFileStaging.contents(
                        of: png, maximumBytes: SourcePreview.maximumPNGBytes,
                        describedAs: "the local image preview", followSourceSymlink: false)
                    guard sourceBytes <= CollectionLimits.maximumAssetBytes - previewBytes,
                        data.count <= CollectionLimits.maximumAssetBytes - previewBytes - sourceBytes
                    else {
                        throw ConversionError.fileSystemFailure(
                            "the image previews exceed their output limit")
                    }
                    try data.write(to: target, options: .withoutOverwriting)
                    return data.count
                }
                assets.append(relative)
                markdown += "\n\n![\(heading), frame \(index)](\(relative))"
            }
            diagnostics.append(
                ConversionWarning(
                    code: "image.windowsRasterPreview",
                    message:
                        "The original image is retained with bounded 8-bit PNG previews of its available frames.",
                    kind: .approximation))
        }
        if context.options.imageTextRecognition == .enabled {
            let settings = try WindowsOCR.configuration(context.options.ocrLanguages)
            for warning in WindowsOCR.diagnostics(settings, options: context.options) {
                diagnostics.append(warning)
            }
            var recognized = false
            var remainingOCRPixels = 128_000_000
            markdown += "\n\n## OCR text"
            for index in 1...info.frameCount {
                try ConversionExecution.report(unit: .frame, completed: index - 1, total: info.frameCount)
                let location = ConversionLocation(frame: index)
                var text = ""
                var structuredMarkdown: String?
                do {
                    let result = try WindowsMediaBackend.withRaster(
                        snapshot, selection: .frame(index), preview: false
                    ) {
                        raster, png in
                        guard raster.count == info.frameCount else {
                            throw WindowsMediaBackend.protocolFailure
                        }
                        let pixels = raster.width * raster.height
                        guard pixels <= remainingOCRPixels else {
                            throw ConversionError.fileSystemFailure(
                                "the image OCR rasters exceed their total pixel limit")
                        }
                        remainingOCRPixels -= pixels
                        if raster.downscaled { diagnostics.append(.imageOCRDownscaled.at(location)) }
                        return try WindowsOCR.recognize(
                            png, raster: raster, using: settings, method: context.options.ocrMethod)
                    }
                    text = result.standard.text
                    structuredMarkdown = result.structured?.markdown
                    if context.options.ocrMethod == .structured, structuredMarkdown == nil, !text.isEmpty {
                        diagnostics.append(WindowsOCR.structuredFallback.at(location))
                    }
                } catch is WindowsMediaBackend.InvalidMedia {
                    diagnostics.append(.imageOCRFailed.at(location))
                }
                if text.isEmpty {
                    diagnostics.append(.imageTextUnavailable.at(location))
                } else {
                    recognized = true
                }
                let offset = markdown.utf8.count
                if info.frameCount > 1 { markdown += "\n\n### Frame \(index)" }
                markdown +=
                    "\n\n"
                    + (text.isEmpty
                        ? "_No text could be extracted from this image frame._"
                        : (structuredMarkdown ?? MarkdownEscaping.literalBlock(text)))
                let end = markdown.utf8.count
                guard end <= 128 * 1024 * 1024 else {
                    throw ConversionError.fileSystemFailure("the image Markdown exceeds its size limit")
                }
                ConversionExecution.current?.recording?.record(location, offset: offset, length: end - offset)
            }
            try ConversionExecution.report(unit: .frame, completed: info.frameCount, total: info.frameCount)
            if recognized { diagnostics.append(.imageOCRApplied) }
        }
        return StagedConversionResult(
            markdownRelativePath: try context.writeMarkdown(markdown + "\n"),
            assetRelativePaths: assets, warnings: diagnostics.result)
    }

    private static func hasImageSignature(_ data: Data) -> Bool {
        if data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) || data.starts(with: [255, 216, 255])
            || data.starts(with: [73, 73, 42, 0]) || data.starts(with: [77, 77, 0, 42])
            || data.starts(with: "GIF87a".utf8) || data.starts(with: "GIF89a".utf8)
            || data.starts(with: "BM".utf8)
        {
            return true
        }
        if data.starts(with: "RIFF".utf8), data.count >= 12, data[8..<12].elementsEqual("WEBP".utf8) {
            return true
        }
        guard data.count >= 16, data[4..<8].elementsEqual("ftyp".utf8) else { return false }
        let limit = min(data.count, data.prefix(4).reduce(0, { ($0 << 8) | Int($1) }))
        guard limit >= 16 else { return false }
        let brands = [8] + Array(stride(from: 16, through: limit - 4, by: 4))
        return brands.contains {
            ["heic", "heix", "hevc", "hevx", "heim", "heis", "hevm", "hevs"].contains(
                String(decoding: data[$0..<$0 + 4], as: UTF8.self))
        }
    }
}
#endif
