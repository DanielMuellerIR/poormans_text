#if os(macOS) || os(Windows)
import Foundation
#if os(Windows)
import Crypto
#else
import CryptoKit
#endif

/// Bindet den angezeigten Präfix und den vollständigen Fingerabdruck an
/// denselben geöffneten Datenstrom. Der Aufrufer bestimmt die Speichergrenze.
package struct PreviewSnapshot {
    package let prefix: Data
    package let byteCount: Int
    package let sha256: String

    package static func read(_ url: URL, limit: Int, prefixLength: Int) throws -> Self {
        try FileSystemPath.validate(url)
        let invalid = ImportFailure("The local preview input is missing, unsafe or too large.")
        return try VerifiedFile.openWithoutFollowing(at: url, failure: { _ in invalid }) { source in
            guard source.isRegularFile, source.info.st_nlink == 1, source.info.st_size >= 0,
                source.info.st_size <= limit
            else { throw invalid }
            var hash = SHA256()
            var data = Data()
            let count = try source.readChunks(
                maximumBytes: limit, chunkSize: 131_072, budgetExceeded: { invalid }
            ) { chunk in
                hash.update(bufferPointer: chunk)
                if data.count < prefixLength {
                    data.append(contentsOf: chunk.prefix(prefixLength - data.count))
                }
                return true
            }
            guard count == source.info.st_size else { throw invalid }
            return Self(
                prefix: data, byteCount: count,
                sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
        }
    }
}
#endif
