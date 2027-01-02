import Foundation
#if os(Windows)
import CPMTWindows
#endif

/// Swift-Strings vergleichen Unicode-kanonisch; Linux-Dateinamen dagegen als Bytes.
enum FileSystemPath {
    static func validate(_ url: URL) throws {
        #if os(Linux)
        try LinuxPathValidation.validate(url)
        #elseif os(Windows)
        try WindowsFileSystem.validate(url)
        #endif
    }

    static func key(_ path: String) -> String {
        #if os(Linux) || os(Windows)
        #if os(Windows)
        // NTFS unterscheidet kanonisch äquivalente UTF-16-Folgen. Ein reiner
        // String-Schlüssel würde z.B. NFC- und NFD-Dateien zusammenlegen.
        var units = Array(path.utf16)
        units.withUnsafeMutableBufferPointer { pmt_path_key($0.baseAddress, UInt($0.count)) }
        let path = String(decoding: units, as: UTF16.self)
        #endif
        let hex = Array("0123456789ABCDEF".utf8)
        var result = [UInt8]()
        result.reserveCapacity(path.utf8.count)
        for byte in path.utf8 {
            if byte < 128 && byte != 37 {
                result.append(byte)
            } else {
                result.append(contentsOf: [37, hex[Int(byte >> 4)], hex[Int(byte & 15)]])
            }
        }
        // Slash bleibt erhalten, damit Schlüssel weiterhin echte Pfadgrenzen besitzen.
        return String(decoding: result, as: UTF8.self)
        #else
        return path
        #endif
    }

    static func equal(_ left: String, _ right: String) -> Bool {
        #if os(Linux)
        return left.utf8.elementsEqual(right.utf8)
        #elseif os(Windows)
        return key(left) == key(right)
        #else
        return left == right
        #endif
    }

    static func equal(_ left: URL, _ right: URL) -> Bool {
        #if os(Linux) || os(Windows)
        return equal(left.path, right.path)
        #else
        return left == right
        #endif
    }

    static func ancestors(of key: String) -> [String] {
        // Ein führendes Kombinationszeichen kann mit dem Slash ein einziges
        // Swift-Character bilden. Pfadgrenzen liegen trotzdem am Slash-Byte.
        let bytes = key.utf8
        return bytes.indices.compactMap { index in
            guard bytes[index] == 47 else { return nil }
            if index == bytes.startIndex { return key == "/" ? nil : "/" }
            return String(decoding: bytes[..<index], as: UTF8.self)
        }
    }

    static func hasPrefix(_ path: String, _ prefix: String) -> Bool {
        #if os(Linux)
        return path.utf8.starts(with: prefix.utf8)
        #elseif os(Windows)
        return key(path).hasPrefix(key(prefix))
        #else
        return path.hasPrefix(prefix)
        #endif
    }
}
