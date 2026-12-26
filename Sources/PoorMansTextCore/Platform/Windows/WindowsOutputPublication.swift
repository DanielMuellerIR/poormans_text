#if os(Windows)
import Foundation

/// Die geöffneten Vorfahren verhindern einen Verzeichnistausch zwischen
/// Vorbereitung und exklusiver Umbenennung. Quelle und Ziel liegen im selben Volume.
final class WindowsOutputPublication {
    let temporaryRoot: URL
    private let outputURL: URL
    private let parent: WindowsFileSystem.Directory
    private var staging: WindowsFileSystem.Directory?

    init(outputURL: URL) throws {
        try WindowsFileSystem.validate(outputURL)
        self.outputURL = outputURL
        let parentURL = outputURL.deletingLastPathComponent()
        parent = try WindowsFileSystem.Directory.open(at: parentURL, writable: true)
        let name = ".poormans-text-\(UUID().uuidString).tmp"
        temporaryRoot = parentURL.appendingPathComponent(name, isDirectory: true)
        staging = try parent.createPrivateDirectory(named: name)
    }

    deinit {
        staging = nil
        try? FileManager.default.removeItem(at: temporaryRoot)
        withExtendedLifetime(parent) {}
    }

    func publish() throws {
        guard let staging else { throw ConversionError.fileSystemFailure("Missing staging directory.") }
        try ConversionExecution.check()
        do {
            try staging.renameWithoutReplacing("result", to: parent, named: outputURL.lastPathComponent)
        } catch let failure as WindowsFileSystem.Failure where failure.isAlreadyExists {
            throw ConversionError.outputAlreadyExists(outputURL)
        } catch {
            throw ConversionError.fileSystemFailure(error.localizedDescription)
        }
    }
}
#endif
