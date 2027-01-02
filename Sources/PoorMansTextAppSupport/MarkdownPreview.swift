import Foundation
import Darwin
import CryptoKit
import PoorMansTextCore

public struct MarkdownPreview: Sendable {
    public let id = UUID()
    public var text: String { firstSection.text }
    public var truncated: Bool { firstSection.endOffset < byteCount }
    public let matchesExpectedOutput: Bool?
    public static let byteLimit = RenderedMarkdownPreview.byteLimit
    package static let searchLimit = 2048

    package let firstSection: MarkdownPreviewSection
    package var byteCount: Int { revision.size }

    private let url: URL
    private let revision: FileRevision
    private let expectedPath: String?
    private let verifiedBlocks: [SHA256.Digest]?

    package enum ReadFailure: Error {
        case changed
        case queryTooLong
    }

    public static func read(_ url: URL, limit: Int = byteLimit, expected: ConversionOutputFile? = nil) throws
        -> Self
    {
        precondition(limit >= 0 && limit < Int.max)
        let (handle, revision) = try openRegularFile(url)
        defer { try? handle.close() }
        let section = try readForward(handle, start: 0, end: revision.size, limit: limit)
        var matches: Bool?
        var verifiedBlocks: [SHA256.Digest]?
        if let expected {
            // Der Ausschnitt und die Blöcke für spätere Positionssprünge
            // müssen zu demselben, vollständig belegten Dateistand gehören.
            let maximumVerifiedBytes = 1_073_741_824
            if (0...maximumVerifiedBytes).contains(expected.byteCount), expected.byteCount == revision.size {
                var hash = SHA256(), count = 0, blocks = [SHA256.Digest]()
                let shown = Data(section.text.utf8)
                var sameExcerpt = true
                while count < expected.byteCount {
                    let chunk = try readBytes(
                        handle, count, count: min(byteLimit, expected.byteCount - count))
                    hash.update(data: chunk)
                    blocks.append(SHA256.hash(data: chunk))
                    if count < shown.count {
                        let comparedEnd = min(shown.count, count + chunk.count)
                        sameExcerpt =
                            sameExcerpt
                            && shown[count..<comparedEnd] == chunk.prefix(comparedEnd - count)
                    }
                    count += chunk.count
                }
                matches =
                    sameExcerpt
                    && hash.finalize().map { String(format: "%02x", $0) }.joined() == expected.sha256
                if matches == true { verifiedBlocks = blocks }
            } else {
                matches = false
            }
        }
        try revision.check(handle, at: url)
        return Self(
            matchesExpectedOutput: matches, firstSection: section,
            url: url, revision: revision, expectedPath: expected?.path, verifiedBlocks: verifiedBlocks)
    }

    package func adjacent(to section: MarkdownPreviewSection, backwards: Bool) throws
        -> MarkdownPreviewSection
    {
        try withCurrentFile { handle in
            if backwards {
                if section.offset == firstSection.endOffset { return firstSection }
                let lower = section.offset > firstSection.endOffset ? firstSection.endOffset : 0
                return try Self.readBackward(handle, start: lower, end: section.offset)
            }
            return try Self.readForward(handle, start: section.endOffset, end: byteCount)
        }
    }

    package func verifiedSection(for target: ConversionTextRange) throws -> MarkdownPreviewSection? {
        guard let range = verifiedByteRange(for: target) else { return nil }
        return try withCurrentFile { handle in
            if firstSection.selection(for: range) != nil { return firstSection }
            let section = try Self.readForward(
                start: excerptStart(containing: range), end: byteCount, limit: Self.byteLimit,
                read: { try verifiedBytes(handle, $0, count: $1) })
            if range.upperBound > section.endOffset, range.upperBound < byteCount {
                let end = try verifiedBytes(handle, range.upperBound, count: 1)
                guard let byte = end.first, byte & 0xC0 != 0x80 else { return nil }
            }
            return section.visibleSelection(for: range) == nil ? nil : section
        }
    }

    package func verifiedByteRange(for target: ConversionTextRange) -> Range<Int>? {
        guard matchesExpectedOutput == true, target.file == expectedPath,
            target.utf8Offset >= 0, target.utf8Offset <= byteCount,
            target.utf8Length >= 0, target.utf8Length <= byteCount - target.utf8Offset
        else { return nil }
        return target.utf8Offset..<(target.utf8Offset + target.utf8Length)
    }

    package func find(_ query: String, from offset: Int, backwards: Bool) throws -> MarkdownPreviewMatch? {
        guard !query.isEmpty else { return nil }
        guard query.utf8.count <= Self.searchLimit else { throw ReadFailure.queryTooLong }
        return try withCurrentFile { handle in
            // Bei wörtlicher Suche mit ignorierter Großschreibung überdeckt
            // dieser Überhang auch UTF-8-Zeichen mit längerer Groß-/Kleinform.
            let overlap = query.utf8.count * 4 + 8
            let start = min(byteCount, max(0, offset))
            let wrapLower = max(0, start - overlap)
            let wrapUpper = start + min(overlap, byteCount - start)
            let spans = backwards ? [0..<start, wrapLower..<byteCount] : [start..<byteCount, 0..<wrapUpper]
            for (index, span) in spans.enumerated() {
                var cursor = backwards ? span.upperBound : span.lowerBound
                while backwards ? cursor > span.lowerBound : cursor < span.upperBound {
                    try Task.checkCancellation()
                    let section =
                        try backwards
                        ? Self.readBackward(handle, start: span.lowerBound, end: cursor)
                        : Self.readForward(
                            handle, start: cursor, end: byteCount,
                            // Das Ende des Suchumlaufs kann mitten in einem UTF-8-Zeichen liegen.
                            // readForward braucht dann ein Prüfbyte hinter dem Ausschnitt.
                            limit: min(Self.byteLimit, span.upperBound - cursor))
                    if let range = section.match(query, backwards: backwards) {
                        // Der Suchanfang kann mitten in einem Treffer liegen.
                        // Beim Umlauf wird dieser Treffer durch den Überhang sichtbar.
                        if index == 1, backwards ? range.upperBound <= start : range.lowerBound >= start {
                            break
                        }
                        return try MarkdownPreviewMatch(
                            section: self.section(containing: range, with: handle), bytes: range)
                    }
                    guard !section.text.isEmpty else { break }
                    if backwards {
                        guard section.offset > span.lowerBound, section.offset + overlap < cursor else {
                            break
                        }
                        cursor = section.offset + overlap
                    } else {
                        guard section.endOffset < span.upperBound, section.endOffset - overlap > cursor else {
                            break
                        }
                        cursor = section.endOffset - overlap
                    }
                }
            }
            return nil
        }
    }

    private func section(containing range: Range<Int>, with handle: FileHandle) throws
        -> MarkdownPreviewSection
    {
        if firstSection.selection(for: range) != nil { return firstSection }
        return try Self.readForward(handle, start: excerptStart(containing: range), end: byteCount)
    }

    private func excerptStart(containing range: Range<Int>) -> Int {
        let leftMargin = min(Self.byteLimit / 4, max(0, Self.byteLimit - range.count))
        return max(0, range.lowerBound - leftMargin)
    }

    private func verifiedBytes(_ handle: FileHandle, _ offset: Int, count: Int) throws -> Data {
        guard let verifiedBlocks else { throw ReadFailure.changed }
        guard count > 0 else { return Data() }
        var result = Data()
        let end = offset + count
        let first = offset / Self.byteLimit, last = (end - 1) / Self.byteLimit
        for index in first...last {
            let start = index * Self.byteLimit
            let data = try Self.readBytes(handle, start, count: min(Self.byteLimit, byteCount - start))
            guard index < verifiedBlocks.count, SHA256.hash(data: data) == verifiedBlocks[index] else {
                throw ReadFailure.changed
            }
            result.append(data[max(offset - start, 0)..<min(end - start, data.count)])
        }
        return result
    }

    private func withCurrentFile<T>(_ operation: (FileHandle) throws -> T) throws -> T {
        try Task.checkCancellation()
        guard let (handle, openedRevision) = try? Self.openRegularFile(url) else { throw ReadFailure.changed }
        defer { try? handle.close() }
        guard openedRevision == revision else { throw ReadFailure.changed }
        let value = try operation(handle)
        try revision.check(handle, at: url)
        return value
    }

    private static func openRegularFile(_ url: URL) throws -> (FileHandle, FileRevision) {
        let descriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0, let revision = FileRevision(metadata) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        return (handle, revision)
    }

    private static func readForward(_ handle: FileHandle, start: Int, end: Int, limit: Int = byteLimit)
        throws -> MarkdownPreviewSection
    {
        try readForward(
            start: start, end: end, limit: limit,
            read: { try readBytes(handle, $0, count: $1) })
    }

    private static func readForward(start: Int, end: Int, limit: Int, read: (Int, Int) throws -> Data)
        throws -> MarkdownPreviewSection
    {
        let length = min(limit, end - start)
        let bytes = try read(start, length + (start + length < end ? 1 : 0))
        var lower = 0, upper = length
        while lower < upper, start > 0, bytes[lower] & 0xC0 == 0x80, lower < 3 { lower += 1 }
        if upper < bytes.count {
            while upper > lower, bytes[upper] & 0xC0 == 0x80, length - upper < 3 { upper -= 1 }
        }
        return try MarkdownPreviewSection(bytes: bytes[lower..<upper], offset: start + lower)
    }

    private static func readBackward(_ handle: FileHandle, start: Int, end: Int) throws
        -> MarkdownPreviewSection
    {
        let lower = max(start, end - byteLimit)
        let bytes = try readBytes(handle, lower, count: end - lower)
        var leading = 0, upper = bytes.count
        while leading < upper, lower > 0, bytes[leading] & 0xC0 == 0x80, leading < 3 { leading += 1 }
        // Rückwärtssuche beginnt den nächsten Block ggf. mitten in einem
        // UTF-8-Zeichen. Die dabei verbleibenden Bytes wurden schon durchsucht.
        if upper > leading {
            let tail = try handle.read(upToCount: 1)
            if let byte = tail?.first, byte & 0xC0 == 0x80 {
                upper -= 1
                while upper > leading, bytes[upper] & 0xC0 == 0x80, bytes.count - upper < 3 { upper -= 1 }
            }
        }
        return try MarkdownPreviewSection(bytes: bytes[leading..<upper], offset: lower + leading)
    }

    private static func readBytes(_ handle: FileHandle, _ offset: Int, count: Int) throws -> Data {
        try handle.seek(toOffset: UInt64(offset))
        var data = Data()
        while data.count < count {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: min(byteLimit, count - data.count)), !chunk.isEmpty
            else {
                throw ReadFailure.changed
            }
            data.append(chunk)
        }
        return data
    }

    private struct FileRevision: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: Int
        let mtime: timespec
        let ctime: timespec

        init?(_ status: stat) {
            guard status.st_mode & S_IFMT == S_IFREG, let size = Int(exactly: status.st_size), size >= 0
            else { return nil }
            device = status.st_dev
            inode = status.st_ino
            self.size = size
            mtime = status.st_mtimespec
            ctime = status.st_ctimespec
        }

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size
                && lhs.mtime.tv_sec == rhs.mtime.tv_sec && lhs.mtime.tv_nsec == rhs.mtime.tv_nsec
                && lhs.ctime.tv_sec == rhs.ctime.tv_sec && lhs.ctime.tv_nsec == rhs.ctime.tv_nsec
        }

        func check(_ handle: FileHandle, at url: URL) throws {
            var status = stat()
            guard fstat(handle.fileDescriptor, &status) == 0, Self(status) == self,
                lstat(url.path, &status) == 0, Self(status) == self
            else { throw ReadFailure.changed }
        }
    }
}

package struct MarkdownPreviewSection: Sendable {
    package let text: String
    package let offset: Int
    package var endOffset: Int { offset + text.utf8.count }

    fileprivate init(bytes: Data, offset: Int) throws {
        // Foundation entfernt bei UTF-8 einen führenden BOM. Der
        // Ausschnitt muss ihn für spätere Byte-Zuordnungen behalten.
        var text = String(decoding: bytes, as: UTF8.self)
        let intact = text.withUTF8 { decoded in
            guard decoded.count == bytes.count else { return false }
            guard !decoded.isEmpty else { return true }
            return bytes.withUnsafeBytes { raw in
                guard let decodedBytes = decoded.baseAddress, let originalBytes = raw.baseAddress else {
                    return false
                }
                return memcmp(decodedBytes, originalBytes, decoded.count) == 0
            }
        }
        guard intact else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        self.text = text
        self.offset = offset
    }

    package func visibleSelection(for bytes: Range<Int>) -> NSRange? {
        guard bytes.lowerBound <= endOffset else { return nil }
        return selection(for: bytes.lowerBound..<min(bytes.upperBound, endOffset))
    }

    package func selection(for bytes: Range<Int>) -> NSRange? {
        guard offset <= bytes.lowerBound, bytes.upperBound <= endOffset else { return nil }
        let utf8 = text.utf8
        let lower = utf8.index(utf8.startIndex, offsetBy: bytes.lowerBound - offset)
        let upper = utf8.index(utf8.startIndex, offsetBy: bytes.upperBound - offset)
        // Ein Unicode-Skalar kann mitten in einem zusammengesetzten
        // Schriftzeichen stehen. NSTextView markiert UTF-16 statt Grapheme.
        let utf16 = text.utf16
        guard let start = lower.samePosition(in: utf16), let end = upper.samePosition(in: utf16) else {
            return nil
        }
        return NSRange(
            location: utf16.distance(from: utf16.startIndex, to: start),
            length: utf16.distance(from: start, to: end))
    }

    fileprivate func match(_ query: String, backwards: Bool) -> Range<Int>? {
        let options: NSString.CompareOptions =
            backwards
            ? [.literal, .caseInsensitive, .backwards] : [.literal, .caseInsensitive]
        let found = (text as NSString).range(of: query, options: options)
        guard found.location != NSNotFound else { return nil }
        let utf16 = text.utf16, utf8 = text.utf8
        let start = utf16.index(utf16.startIndex, offsetBy: found.location)
        let end = utf16.index(start, offsetBy: found.length)
        guard let lower = start.samePosition(in: utf8), let upper = end.samePosition(in: utf8) else {
            return nil
        }
        let first = offset + utf8.distance(from: utf8.startIndex, to: lower)
        let endOffset = offset + utf8.distance(from: utf8.startIndex, to: upper)
        return first..<endOffset
    }
}

package struct MarkdownPreviewMatch: Sendable {
    package let section: MarkdownPreviewSection
    package let bytes: Range<Int>
}
