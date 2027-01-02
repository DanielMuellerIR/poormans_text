import Foundation

enum DelimitedTextEncoding: Equatable {
    case utf8(bomBytes: Int)
    case utf16LittleEndian, utf16BigEndian
    case windows1252

    func read(
        _ snapshot: VerifiedFile, byteCount: Int64,
        consuming consume: (UnsafeBufferPointer<UInt8>) throws -> Void
    ) throws {
        var offset: Int64
        switch self {
        case .utf8(let bomBytes): offset = Int64(bomBytes)
        case .utf16LittleEndian, .utf16BigEndian: offset = 2
        case .windows1252: offset = 0
        }
        let blockSize = 262_144
        var buffer = [UInt8](repeating: 0, count: min(blockSize, Int(byteCount)))
        var utf16 = DelimitedUTF16Chunks(littleEndian: self == .utf16LittleEndian)
        while offset < byteCount {
            try ConversionExecution.check()
            let count = min(blockSize, Int(byteCount - offset))
            try buffer.withUnsafeMutableBytes { raw in
                let block = UnsafeMutableRawBufferPointer(rebasing: raw.prefix(count))
                guard try snapshot.readFully(into: block, at: offset) == count else {
                    throw DelimitedTextError("the verified delimited text snapshot ended unexpectedly")
                }
                let bytes = UnsafeBufferPointer(block.bindMemory(to: UInt8.self))
                try autoreleasepool {
                    switch self {
                    case .utf8:
                        try consume(bytes)
                    case .utf16LittleEndian, .utf16BigEndian:
                        var text = try utf16.decode(bytes)
                        try text.withUTF8(consume)
                    case .windows1252:
                        var text = try DelimitedWindows1252.decode(bytes)
                        try text.withUTF8(consume)
                    }
                }
            }
            offset += Int64(count)
        }
        if self == .utf16LittleEndian || self == .utf16BigEndian { try utf16.finish() }
    }
}

/// Prüft die Kodierung beim Kopieren und ermittelt das Trennzeichen. In UTF-8
/// und Windows-1252 stehen die vier Kandidaten, Anführungszeichen und CR/LF
/// jeweils für dieselben ASCII-Bytes. Der Fallback ändert daher keinen Zähler.
struct DelimitedTextProbe {
    private var prefix = [UInt8]()
    private var encoding: DelimitedTextEncoding?
    private var utf16: DelimitedUTF16Chunks?
    private var utf8Tail = [UInt8]()
    private var validUTF8 = true
    private var validWindows1252 = true
    private var sniffer: DelimitedTextSniffer?

    init(sniffDelimiter: Bool) { sniffer = sniffDelimiter ? DelimitedTextSniffer() : nil }
    var delimiter: UInt8 { sniffer?.delimiter ?? UInt8(ascii: ",") }

    mutating func consume(_ raw: UnsafeRawBufferPointer) throws {
        let bytes = raw.bindMemory(to: UInt8.self)
        guard encoding == nil else { return try inspect(bytes) }
        let count = min(6 - prefix.count, bytes.count)
        prefix.append(contentsOf: bytes.prefix(count))
        if prefix.count == 6 {
            try inspectPrefix()
            try inspect(UnsafeBufferPointer(rebasing: bytes.dropFirst(count)))
        }
    }

    mutating func finish() throws -> DelimitedTextEncoding {
        if encoding == nil { try inspectPrefix() }
        sniffer?.finish()
        switch encoding! {
        case .utf16LittleEndian, .utf16BigEndian:
            try utf16?.finish()
            return encoding!
        case .utf8(let bomBytes):
            if validUTF8, utf8Tail.isEmpty { return encoding! }
            guard bomBytes == 0, validWindows1252 else { throw Self.encodingError }
            return .windows1252
        case .windows1252:
            return .windows1252
        }
    }

    private mutating func inspectPrefix() throws {
        let signature = [UInt8](arrayLiteral: 0xEF, 0xBB, 0xBF)
        let skip: Int
        if prefix.starts(with: signature) {
            // Foundation übersprang nach dem äußeren BOM gegebenenfalls noch
            // das BOM am Beginn der UTF-8-Nutzdaten.
            skip = prefix.dropFirst(3).starts(with: signature) ? 6 : 3
            encoding = .utf8(bomBytes: skip)
        } else if prefix.starts(with: [0xFF, 0xFE]) {
            skip = 2
            encoding = .utf16LittleEndian
            utf16 = DelimitedUTF16Chunks(littleEndian: true)
        } else if prefix.starts(with: [0xFE, 0xFF]) {
            skip = 2
            encoding = .utf16BigEndian
            utf16 = DelimitedUTF16Chunks(littleEndian: false)
        } else {
            skip = 0
            encoding = .utf8(bomBytes: 0)
        }
        let header = prefix
        prefix.removeAll()
        try header.withUnsafeBufferPointer { try inspect(UnsafeBufferPointer(rebasing: $0.dropFirst(skip))) }
    }

    private mutating func inspect(_ bytes: UnsafeBufferPointer<UInt8>) throws {
        guard !bytes.isEmpty else { return }
        if utf16 != nil {
            var text = try utf16!.decode(bytes)
            text.withUTF8 { sniffer?.consume($0) }
            return
        }
        guard !bytes.contains(0) else {
            throw DelimitedTextError("the file contains binary data, not delimited text")
        }
        sniffer?.consume(bytes)
        if validWindows1252 { validWindows1252 = !bytes.contains(where: DelimitedWindows1252.isUndefined) }
        guard validUTF8 else { return }
        var start = 0
        if let lead = utf8Tail.first {
            let length = Self.utf8Length(lead)
            start = min(length - utf8Tail.count, bytes.count)
            utf8Tail.append(contentsOf: bytes.prefix(start))
            if utf8Tail.count < length { return }
            validUTF8 = String(bytes: utf8Tail, encoding: .utf8) != nil
            utf8Tail.removeAll(keepingCapacity: true)
            guard validUTF8 else { return }
        }
        guard start < bytes.count else { return }
        // Eine unvollständige Folge am Pufferende wird mit dem Anfang
        // des nächsten Puffers geprüft. Foundation prüft auch Überlängen,
        // ungültige Fortsetzungsbytes und reservierte Werte.
        var end = bytes.count
        var lead = end - 1
        while lead > start, end - lead < 4, bytes[lead] & 0xC0 == 0x80 { lead -= 1 }
        if Self.utf8Length(bytes[lead]) > end - lead { end = lead }
        validUTF8 = String(bytes: bytes[start..<end], encoding: .utf8) != nil
        utf8Tail.append(contentsOf: bytes.dropFirst(end))
    }

    private static func utf8Length(_ first: UInt8) -> Int {
        switch first {
        case 0xC0...0xDF: 2
        case 0xE0...0xEF: 3
        case 0xF0...0xF7: 4
        default: 1
        }
    }

    private static let encodingError = DelimitedTextError(
        "the file is neither valid UTF-8 nor Windows-1252 text")
}

private struct DelimitedUTF16Chunks {
    let littleEndian: Bool
    var pendingByte: UInt8?
    var pendingLead: UInt16?

    mutating func decode(_ bytes: UnsafeBufferPointer<UInt8>) throws -> String {
        var units = [UInt16]()
        units.reserveCapacity(bytes.count / 2 + 2)
        if let pendingLead { units.append(pendingLead) }
        var index = 0
        if let pendingByte, let first = bytes.first {
            units.append(unit(pendingByte, first))
            index = 1
        }
        while index + 1 < bytes.count {
            units.append(unit(bytes[index], bytes[index + 1]))
            index += 2
        }
        pendingByte = index < bytes.count ? bytes[index] : nil
        pendingLead = nil
        if let last = units.last, (0xd800...0xdbff).contains(last) {
            pendingLead = units.removeLast()
        }
        guard !units.contains(0) else {
            throw DelimitedTextError("the file contains binary data, not delimited text")
        }
        let text = units.withUnsafeBytes {
            String(bytes: $0, encoding: UInt16(littleEndian: 1) == 1 ? .utf16LittleEndian : .utf16BigEndian)
        }
        guard let text else { throw Self.encodingError }
        return text
    }

    func finish() throws {
        guard pendingByte == nil else {
            throw DelimitedTextError("the file has a UTF-16 byte-order mark but ends in half a character")
        }
        guard pendingLead == nil else { throw Self.encodingError }
    }

    private func unit(_ first: UInt8, _ second: UInt8) -> UInt16 {
        littleEndian ? UInt16(first) | UInt16(second) << 8 : UInt16(first) << 8 | UInt16(second)
    }

    private static let encodingError = DelimitedTextError(
        "the file has a UTF-16 byte-order mark but invalid UTF-16 text")
}

/// Foundation stellt diese Kodierung nicht auf allen unterstützten Plattformen
/// bereit. Die fünf nicht zugeordneten Bytes waren schon unter macOS ungültig.
enum DelimitedWindows1252 {
    private static let controls: [UInt32] = [
        0x20AC, 0, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
        0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0, 0x017D, 0,
        0, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
        0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0, 0x017E, 0x0178,
    ]

    static func isUndefined(_ byte: UInt8) -> Bool {
        (0x80...0x9F).contains(byte) && controls[Int(byte) - 0x80] == 0
    }

    static func decode(_ bytes: some Sequence<UInt8>) throws -> String {
        var text = ""
        for byte in bytes {
            let code = (0x80...0x9F).contains(byte) ? controls[Int(byte) - 0x80] : UInt32(byte)
            guard code != 0 else {
                throw DelimitedTextError("the file is neither valid UTF-8 nor Windows-1252 text")
            }
            text.unicodeScalars.append(UnicodeScalar(code)!)
        }
        return text
    }
}

struct DelimitedTextSniffer {
    private var candidates = [UInt8(ascii: ","), UInt8(ascii: ";"), UInt8(ascii: "\t"), UInt8(ascii: "|")]
        .map { Candidate(separator: $0) }

    var delimiter: UInt8 {
        var best = UInt8(ascii: ",")
        var score = -1
        for candidate in candidates {
            guard let candidateScore = candidate.score, candidateScore > score else { continue }
            score = candidateScore
            best = candidate.separator
        }
        return best
    }

    mutating func consume(_ bytes: UnsafeBufferPointer<UInt8>) {
        for index in candidates.indices where !candidates[index].done {
            candidates[index].consume(bytes)
        }
    }

    mutating func finish() {
        for index in candidates.indices { candidates[index].finish() }
    }

    private struct Candidate {
        let separator: UInt8
        var counts = [Int]()
        var count = 0
        var quoted = false
        var pendingQuote = false
        var skipLF = false
        var fieldStarted = false
        var recordStarted = false

        var done: Bool { counts.count == 20 || counts.first == 0 }
        var score: Int? {
            guard let first = counts.first, first > 0 else { return nil }
            return counts.allSatisfy { $0 == first } ? first * 1_000 : counts.min() ?? 0
        }

        mutating func consume(_ bytes: UnsafeBufferPointer<UInt8>) {
            for byte in bytes {
                if pendingQuote {
                    pendingQuote = false
                    if byte == 34 { continue }
                    quoted = false
                }
                if quoted {
                    pendingQuote = byte == 34
                    continue
                }
                if skipLF {
                    skipLF = false
                    if byte == 10 { continue }
                }
                switch byte {
                case 10, 13:
                    finish()
                    count = 0
                    fieldStarted = false
                    recordStarted = false
                    skipLF = byte == 13
                    if done { return }
                case separator:
                    recordStarted = true
                    count += 1
                    fieldStarted = false
                default:
                    recordStarted = true
                    if byte == 34, !fieldStarted { quoted = true }
                    fieldStarted = true
                }
            }
        }

        mutating func finish() {
            if recordStarted, !done { counts.append(count) }
        }
    }
}
