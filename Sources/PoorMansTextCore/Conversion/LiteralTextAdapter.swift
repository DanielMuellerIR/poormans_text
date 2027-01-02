import Foundation

extension DocumentConverter {
    /// Nur für ausdrücklich als Klartext übergebene Eingaben. Die normale
    /// Formaterkennung und die rekursive Ordnersuche bleiben unverändert.
    public static var literalText: Self { Self(adapters: [LiteralTextAdapter()]) }
}

private struct LiteralTextAdapter: DocumentConversionAdapter {
    private let format = InputFormat(rawValue: "txt")
    var supportedFormatDescriptors: [SupportedFormat] {
        [.init(format: format, fileExtensions: ["txt"], containerKind: .file, requiredTools: [])]
    }

    func inspectInput(at inputURL: URL) throws -> AdapterInputDetection {
        guard inputURL.pathExtension.lowercased() == "txt" else { return .noMatch }
        return .match(.init(format: format, priority: 1, expectedWarnings: []))
    }

    func convert(_ context: AdapterConversionContext) throws -> StagedConversionResult {
        let invalid = ConversionError.invalidInput(
            context.inputURL, format: format,
            reason: "Expected nonempty UTF-8 plain text without NUL bytes, up to 64 MiB.")
        let text = try VerifiedFile.openWithoutFollowing(
            at: context.resolvedInputURL, failure: { _ in invalid }
        ) { source in
            guard source.isRegularFile else { throw invalid }
            var data = Data()
            _ = try source.readChunks(
                maximumBytes: 64 * 1024 * 1024, chunkSize: 131072, budgetExceeded: { invalid }
            ) {
                guard !$0.contains(0) else { throw invalid }
                data.append(contentsOf: $0)
                return true
            }
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { throw invalid }
            return text
        }
        // Eine längere Begrenzung als jeder enthaltene Backtick-Lauf hält
        // auch HTML, Bildlinks und vollständige Markdown-Beispiele wörtlich.
        var longest = 2
        var run = 0
        for (index, byte) in text.utf8.enumerated() {
            if index % 131072 == 0 { try ConversionExecution.check() }
            run = byte == 96 ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "\u{60}", count: longest + 1)
        let newline = text.utf8.last == 10 ? "" : "\n"
        let path = try context.writeMarkdown(fence + "\n" + text + newline + fence + "\n")
        return .init(markdownRelativePath: path, assetRelativePaths: [], warnings: [])
    }
}
