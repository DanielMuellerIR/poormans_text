import Foundation
#if os(Windows)
import CPMTWindows
#elseif os(Linux)
import Glibc
#else
import Darwin
#endif
#if canImport(Crypto)
import Crypto
#else
import CryptoKit
#endif

/// Eine Quelldatei, die GENAU EINMAL geöffnet wurde und über denselben
/// Deskriptor beschrieben ist.
///
/// Der Kern öffnet fremde Dateien an mehreren Stellen: beim Staging, beim Lesen
/// eines ZIP-Pakets, bei der RTF-Kopfprüfung und bei der PDF-Signatur. Jede
/// dieser Stellen braucht dieselben zwei Dinge, und sie hatten sie zuletzt
/// jeweils eigenhändig:
///
/// - `O_NONBLOCK` beim Öffnen. Ohne das Flag kehrt ein `open` auf eine FIFO
///   ohne Schreiber NIE zurück, und die Umwandlung steht ohne Zeitgrenze. Über
///   ein Masterdokument, ein RTFD-Paket oder eine untergeschobene Eingabe war
///   das erreichbar.
/// - `fstat` auf DEMSELBEN Deskriptor. Diese Auskunft gehört garantiert zu den
///   Bytes, die gleich gelesen werden — anders als eine Abfrage über den Pfad,
///   der inzwischen auf etwas anderes zeigen kann.
///
/// Was ein unerwarteter Objekttyp oder eine zu große Datei bedeutet,
/// entscheidet weiterhin der Aufrufer: Die ZIP-Signaturprüfung meldet dann
/// „kein Paket", das Staging einen ungültigen Eingabefehler. Auch die
/// Fehlertexte bleiben beim Aufrufer — er übergibt sie als `failure`.
struct VerifiedFile {
    /// Was beim Öffnen oder Lesen schiefgehen kann. Der Aufrufer macht daraus
    /// seinen eigenen Fehlertyp mit seinem eigenen Betreff („the package", „the
    /// PDF source").
    enum Failure {
        /// Das Öffnen scheiterte; der Text ist die `strerror`-Auskunft.
        case couldNotOpen(String)
        case couldNotInspect
        case couldNotRead
    }

    #if os(Windows)
    typealias Descriptor = UnsafeMutableRawPointer
    let handle: WindowsFileSystem.Handle
    private let cursor = Cursor()
    var descriptor: Descriptor { handle.raw }
    let info: PMTFileInfo
    #else
    typealias Descriptor = Int32
    let descriptor: Descriptor
    /// Die Auskunft von `fstat` — Objekttyp und Größe des geöffneten Objekts.
    let info: stat
    #endif
    let sourceURL: URL
    private let failure: (Failure) -> Error

    /// Öffnet `url`, prüft sie mit `fstat` und übergibt beides an `body`. Der
    /// Deskriptor gilt nur innerhalb von `body`; danach ist er geschlossen.
    static func open<T>(
        at url: URL,
        failure: @escaping (Failure) -> Error,
        body: (VerifiedFile) throws -> T
    ) throws -> T {
        #if os(Windows)
        let owned = try openRetained(at: url, failure: failure)
        return try withExtendedLifetime(owned) { try body(owned.file) }
        #else
        return try open(at: url, flags: O_RDONLY | O_NONBLOCK, failure: failure, body: body)
        #endif
    }

    /// Öffnet ein Paketmitglied, ohne einen symbolischen Verweis am letzten
    /// Pfadbestandteil zu verfolgen. Der äußere, vom Nutzer gewählte Verweis
    /// wird vorher bewusst einmal aufgelöst; innerhalb eines Dokumentpakets
    /// darf ein Verweis dagegen niemals aus dessen Baum herausführen.
    static func openWithoutFollowing<T>(
        at url: URL,
        failure: @escaping (Failure) -> Error,
        body: (VerifiedFile) throws -> T
    ) throws -> T {
        #if os(Windows)
        return try open(at: url, failure: failure, body: body)
        #else
        return try open(
            at: url,
            flags: O_RDONLY | O_NONBLOCK | O_NOFOLLOW,
            failure: failure,
            body: body
        )
        #endif
    }

    /// Ein festes Paketmitglied relativ zum bereits gebundenen Paket öffnen.
    static func openMember<T>(
        named name: String, in directory: Descriptor, sourceURL: URL,
        failure: @escaping (Failure) -> Error, body: (VerifiedFile) throws -> T
    ) throws -> T {
        #if os(Windows)
        var code: UInt32 = 0
        guard !name.utf16.contains(0),
            let raw = (Array(name.utf16) + [0]).withUnsafeBufferPointer({
                pmt_open_read(directory, $0.baseAddress, false, &code)
            })
        else {
            throw failure(
                .couldNotOpen("the package member could not be opened safely (Windows error \(code))"))
        }
        let handle = WindowsFileSystem.Handle(raw, parent: nil)
        return try body(inspected(handle, at: sourceURL, failure: failure))
        #else
        let descriptor = openat(directory, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { throw failure(.couldNotOpen(String(cString: strerror(errno)))) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw failure(.couldNotInspect) }
        return try body(
            VerifiedFile(descriptor: descriptor, info: info, sourceURL: sourceURL, failure: failure))
        #endif
    }

    /// Hält denselben geprüften Deskriptor für bedarfsgerechte spätere Zugriffe
    /// offen. Die letzte Referenz schließt ihn, auch nach einem Parserfehler.
    final class Owned {
        let file: VerifiedFile
        fileprivate init(file: VerifiedFile) { self.file = file }
        #if !os(Windows)
        deinit { close(file.descriptor) }
        #endif
    }

    static func openRetained(
        at url: URL, allowReplacement: Bool = false, failure: @escaping (Failure) -> Error
    ) throws -> Owned {
        #if os(Windows)
        let handle: WindowsFileSystem.Handle
        do {
            handle = try WindowsFileSystem.openRead(at: url, allowReplacement: allowReplacement)
        } catch {
            throw failure(.couldNotOpen(error.localizedDescription))
        }
        return try Owned(file: inspected(handle, at: url, failure: failure))
        #else
        return try openRetained(at: url, flags: O_RDONLY | O_NONBLOCK, failure: failure)
        #endif
    }

    #if os(Windows)
    static func inspected(
        _ handle: WindowsFileSystem.Handle, at url: URL, failure: @escaping (Failure) -> Error
    ) throws -> VerifiedFile {
        guard let info = try? handle.inspect() else { throw failure(.couldNotInspect) }
        return VerifiedFile(handle: handle, info: info, sourceURL: url, failure: failure)
    }

    private final class Cursor {
        let lock = NSLock()
        var offset: Int64 = 0
    }
    #else
    private static func open<T>(
        at url: URL,
        flags: Int32,
        failure: @escaping (Failure) -> Error,
        body: (VerifiedFile) throws -> T
    ) throws -> T {
        let owned = try openRetained(at: url, flags: flags, failure: failure)
        return try withExtendedLifetime(owned) { try body(owned.file) }
    }

    private static func openRetained(
        at url: URL,
        flags: Int32,
        failure: @escaping (Failure) -> Error
    ) throws -> Owned {
        #if os(Linux)
        let descriptor = Glibc.open(url.path, flags)
        #else
        let descriptor = Darwin.open(url.path, flags)
        #endif
        guard descriptor >= 0 else {
            throw failure(.couldNotOpen(String(cString: strerror(errno))))
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else {
            close(descriptor)
            throw failure(.couldNotInspect)
        }
        return Owned(file: VerifiedFile(descriptor: descriptor, info: info, sourceURL: url, failure: failure))
    }

    #endif

    var isRegularFile: Bool {
        #if os(Windows)
        !isDirectory
        #else
        info.st_mode & S_IFMT == S_IFREG
        #endif
    }

    var isDirectory: Bool {
        #if os(Windows)
        pmt_info_is_directory(info)
        #else
        info.st_mode & S_IFMT == S_IFDIR
        #endif
    }

    private var isAtStart: Bool {
        #if os(Windows)
        cursor.lock.lock()
        defer { cursor.lock.unlock() }
        return cursor.offset == 0
        #else
        return lseek(descriptor, 0, SEEK_CUR) == 0
        #endif
    }

    private func readPart(into base: UnsafeMutableRawPointer, length: Int, at position: Int64?) throws -> Int
    {
        #if os(Windows)
        if position == nil { cursor.lock.lock() }
        defer {
            if position == nil { cursor.lock.unlock() }
        }
        let offset = position ?? cursor.offset
        var amount: UInt32 = 0
        var code: UInt32 = 0
        guard pmt_read_at(descriptor, base, UInt32(clamping: length), offset, &amount, &code) else {
            throw failure(.couldNotRead)
        }
        if position == nil { cursor.offset += Int64(amount) }
        return Int(amount)
        #else
        while true {
            let amount: Int
            if let position {
                amount = pread(descriptor, base, length, off_t(position))
            } else {
                amount = read(descriptor, base, length)
            }
            if amount >= 0 { return amount }
            guard errno == EINTR else { throw failure(.couldNotRead) }
            try ConversionExecution.check()
        }
        #endif
    }

    /// Füllt `buffer` und gibt zurück, wie viele Bytes wirklich kamen. Weniger
    /// heißt: Die Datei war kürzer oder wurde inzwischen gekürzt — was das
    /// bedeutet, entscheidet der Aufrufer.
    ///
    /// Ein durch ein Signal unterbrochener Lesevorgang wird wiederholt; für die
    /// reguläre Datei, die nach `isRegularFile` als Einzige übrig bleibt, hat
    /// `O_NONBLOCK` keine Wirkung.
    func readFully(into buffer: UnsafeMutableRawBufferPointer, at position: Int64? = nil) throws -> Int {
        guard let base = buffer.baseAddress else { return 0 }
        var offset = 0
        while offset < buffer.count {
            try ConversionExecution.check()
            let readBytes = try readPart(
                into: base + offset, length: buffer.count - offset, at: position.map { $0 + Int64(offset) })
            if readBytes == 0 { break }
            offset += readBytes
        }
        return offset
    }

    /// Liest blockweise weiter und reicht jeden gelesenen Block an `consume`.
    /// Rückgabe ist die Gesamtzahl gelesener Bytes; gibt `consume` `false`
    /// zurück, bleibt der Rest der Datei ungelesen.
    ///
    /// `maximumBytes` wird VOR dem Übernehmen geprüft: Eine Quelle, die während
    /// des Lesens wächst, darf das Budget weder auf der Platte noch im Speicher
    /// überziehen — deshalb entscheidet nicht die anfangs gemeldete Größe,
    /// sondern die tatsächlich gelesene Menge.
    func readChunks(
        maximumBytes: Int,
        chunkSize: Int,
        budgetExceeded: () -> Error,
        check: () throws -> Void = {},
        consume: (UnsafeRawBufferPointer) throws -> Bool
    ) throws -> Int {
        var readTotal = 0
        let recording = ConversionExecution.current?.recording
        let captures = recording?.captures(sourceURL) == true && isAtStart
        var hash: SHA256? = captures ? SHA256() : nil
        var reachedEnd = false
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while true {
            try ConversionExecution.check()
            try check()
            let readBytes = try buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { throw failure(.couldNotRead) }
                return try readPart(into: base, length: raw.count, at: nil)
            }
            if readBytes == 0 {
                reachedEnd = true
                break
            }
            readTotal += readBytes
            guard readTotal <= maximumBytes else {
                throw budgetExceeded()
            }
            let wantsMore = try buffer.withUnsafeBytes { raw in
                let chunk = UnsafeRawBufferPointer(rebasing: raw[0..<readBytes])
                hash?.update(bufferPointer: chunk)
                return try consume(chunk)
            }
            guard wantsMore else { break }
        }
        if reachedEnd, let hash {
            recording?.capture(hash.finalize().map { String(format: "%02x", $0) }.joined(), count: readTotal)
        }
        return readTotal
    }
}
