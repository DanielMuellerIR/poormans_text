import Foundation
#if os(Windows)
import WinSDK
private let STDOUT_FILENO: Int32 = 1
private let STDERR_FILENO: Int32 = 2
#elseif os(Linux)
import Glibc
#else
import Darwin
#endif

struct CLIOutputError: LocalizedError {
    let code: Int32

    var errorDescription: String? {
        #if os(Windows)
        return "Cannot write standard output (Windows error \(code))."
        #else
        let error = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        return "Cannot write standard output: \(error.localizedDescription)"
        #endif
    }
}

func writeOutput(_ data: Data) throws {
    try writeStream(data, to: STDOUT_FILENO)
}

func writeOutputLine(_ line: String) throws {
    try writeOutput(Data((line + "\n").utf8))
}

func writeDiagnostic(_ text: String) {
    try? writeStream(Data(text.utf8), to: STDERR_FILENO)
}

private func writeStream(_ data: Data, to descriptor: Int32) throws {
    #if os(Windows)
    let stream = descriptor == STDOUT_FILENO ? STD_OUTPUT_HANDLE : STD_ERROR_HANDLE
    guard let handle = GetStdHandle(DWORD(truncatingIfNeeded: stream)), handle != INVALID_HANDLE_VALUE else {
        throw CLIOutputError(code: Int32(bitPattern: GetLastError()))
    }
    // Pipes erhalten unveränderte UTF-8-Bytes. Beim Konsolenhandle vermeidet
    // WriteConsoleW die Abhängigkeit von der aktiven OEM-Codepage.
    var mode: DWORD = 0
    if GetConsoleMode(handle, &mode) {
        let units = Array(String(decoding: data, as: UTF8.self).utf16)
        try units.withUnsafeBufferPointer { buffer in
            guard let start = buffer.baseAddress else { return }
            var offset = 0
            while offset < buffer.count {
                var count: DWORD = 0
                guard
                    WriteConsoleW(
                        handle, start.advanced(by: offset), DWORD(min(8192, buffer.count - offset)), &count,
                        nil),
                    count > 0
                else { throw CLIOutputError(code: Int32(bitPattern: GetLastError())) }
                offset += Int(count)
            }
        }
        return
    }
    #endif
    try data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
        guard let start = buffer.baseAddress else { return }
        var offset = 0
        while offset < buffer.count {
            #if os(Windows)
            var written: DWORD = 0
            guard
                WriteFile(
                    handle, start.advanced(by: offset), DWORD(min(65536, buffer.count - offset)), &written,
                    nil),
                written > 0
            else { throw CLIOutputError(code: Int32(bitPattern: GetLastError())) }
            offset += Int(written)
            #else
            let count = write(descriptor, start.advanced(by: offset), buffer.count - offset)
            if count > 0 {
                offset += count
                continue
            }
            let code = count == 0 ? EIO : errno
            if code == EINTR { continue }
            throw CLIOutputError(code: code)
            #endif
        }
    }
}
