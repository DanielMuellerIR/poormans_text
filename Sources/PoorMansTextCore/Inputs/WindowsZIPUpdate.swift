#if os(Windows)
import CPMTWindows
import Foundation

/// Aktualisiert ausschließlich temporäre Arbeitskopien. Das Originalarchiv bleibt
/// bis zur vollständigen Prüfung des neuen Archivs unter dem bisherigen Namen.
enum WindowsZIPUpdate {
    static func replace(in archive: URL, members: [String], from patch: URL) throws {
        guard !members.isEmpty else { return }
        let parent = archive.deletingLastPathComponent()
        let temporaryName = ".poormans-text-zip-\(UUID()).tmp"
        let temporary = parent.appendingPathComponent(temporaryName)
        let directory = try WindowsFileSystem.Directory.open(at: parent, writable: true)

        func writeTemporaryArchive() throws {
            let file = try directory.createFile(named: temporaryName)
            var succeeded = false
            defer {
                if !succeeded { pmt_discard_file(file.raw) }
            }
            try ZIPArchiveInspector.writeWindowsUpdate(of: archive, members: members, from: patch) { data in
                try data.withUnsafeBytes { bytes in
                    guard var base = bytes.baseAddress else { return }
                    var remaining = bytes.count
                    while remaining > 0 {
                        try ConversionExecution.check()
                        var amount: UInt32 = 0
                        var code: UInt32 = 0
                        guard pmt_write(file.raw, base, UInt32(remaining), &amount, &code), amount > 0 else {
                            throw WindowsFileSystem.Failure(
                                operation: "the updated package could not be written", code: code)
                        }
                        base += Int(amount)
                        remaining -= Int(amount)
                    }
                }
            }
            var code: UInt32 = 0
            guard pmt_flush_file(file.raw, &code) else {
                throw WindowsFileSystem.Failure(
                    operation: "the updated package could not be saved", code: code)
            }
            succeeded = true
        }

        try writeTemporaryArchive()
        defer { try? FileManager.default.removeItem(at: temporary) }
        try ZIPArchiveInspector.validateWindowsUpdate(at: temporary)
        try directory.renameReplacing(temporaryName, to: directory, named: archive.lastPathComponent)
    }
}
#endif
