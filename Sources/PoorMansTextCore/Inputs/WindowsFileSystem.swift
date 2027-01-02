#if os(Windows)
import CPMTWindows
import Foundation
import WinSDK

/// Windows-Pfade werden ab dem lokalen Laufwerk komponentenweise geöffnet.
/// Vorfahren bleiben während eines Zugriffs gehalten. Paketmitglieder und
/// Ziele werden relativ zum geöffneten Verzeichnis adressiert.
enum WindowsFileSystem {
    struct Failure: LocalizedError {
        let operation: String
        let code: UInt32

        var isAlreadyExists: Bool { pmt_error_exists(code) }
        var isMissing: Bool { pmt_error_missing(code) }
        var errorDescription: String? {
            code == 0 ? operation : "\(operation) (Windows error \(code))"
        }
    }

    private struct Path {
        let drive: UInt16
        let components: [String]

        init(_ url: URL) throws {
            let invalid = Failure(
                operation: "the path must be an absolute local Windows path with safe names", code: 0)
            // Foundation kann einen kodierten NUL beim Ableiten des
            // Dateisystempfads abschneiden. Vor der Dekodierung prüfen.
            let encoded = url.path(percentEncoded: true).lowercased()
            guard url.isFileURL, url.host?.isEmpty != false,
                !encoded.contains("%00"), !encoded.contains("%2f"), !encoded.contains("%5c")
            else {
                throw invalid
            }
            var path = url.path.utf16.map { $0 == 92 ? UInt16(47) : $0 }[...]
            // File-URLs liefern je nach Foundation-Pfad-API C:/… oder /C:/….
            if path.first == 47 { path.removeFirst() }
            let prefix = Array(path.prefix(3))
            guard prefix.count == 3,
                (65...90).contains(prefix[0]) || (97...122).contains(prefix[0]),
                prefix[1] == 58, prefix[2] == 47
            else { throw invalid }
            drive = prefix[0]
            var tail = path.dropFirst(3)
            // Ein kombinierendes Zeichen nach dem Trenner gehört zum Namen.
            // Swift.Character würde es andernfalls zusammen mit dem Slash lesen.
            guard tail.first != 47 else { throw invalid }
            if tail.last == 47 { tail.removeLast() }
            components =
                tail.isEmpty
                ? []
                : tail.split(separator: 47, omittingEmptySubsequences: false)
                    .map { String(decoding: $0, as: UTF16.self) }
            guard components.count <= 256, components.allSatisfy(WindowsFileSystem.isSafeComponent) else {
                throw invalid
            }
        }
    }

    static func validate(_ url: URL) throws {
        // Auch vor der ersten Foundation-Abfrage bestehende Komponenten
        // prüfen. Ein künftiger Ausgabepfad darf noch nicht existieren.
        do {
            _ = try openRead(at: url)
        } catch let failure as Failure where failure.isMissing {
            return
        }
    }

    private static func isSafeComponent(_ name: String) -> Bool {
        !name.utf16.contains(0)
            && (Array(name.utf16) + [0]).withUnsafeBufferPointer {
                pmt_valid_component($0.baseAddress)
            }
    }

    final class Handle {
        let raw: UnsafeMutableRawPointer
        private let parent: Directory?

        init(_ raw: UnsafeMutableRawPointer, parent: Directory?) {
            self.raw = raw
            self.parent = parent
        }

        deinit { pmt_close_file(raw) }

        func inspect() throws -> PMTFileInfo {
            var info = PMTFileInfo()
            var code: UInt32 = 0
            guard pmt_file_info(raw, &info, &code) else {
                throw Failure(operation: "the opened object could not be inspected", code: code)
            }
            return info
        }
    }

    final class Directory {
        let handle: Handle

        fileprivate init(handle: Handle) {
            self.handle = handle
        }

        static func open(at url: URL, writable: Bool = false) throws -> Directory {
            let path = try Path(url)
            return try open(path.drive, components: path.components[...], writable: writable)
        }

        fileprivate static func open(
            _ drive: UInt16, components: ArraySlice<String>, writable: Bool
        ) throws -> Directory {
            var code: UInt32 = 0
            guard let root = pmt_open_drive(drive, writable && components.isEmpty, &code) else {
                throw Failure(operation: "the local drive could not be opened", code: code)
            }
            var directory = Directory(handle: Handle(root, parent: nil))
            for (index, name) in components.enumerated() {
                directory = try directory.openDirectory(
                    named: name, writable: writable && index == components.count - 1)
            }
            return directory
        }

        func openDirectory(named name: String, writable: Bool = false) throws -> Directory {
            let child = try openChild(named: name, operation: "the directory could not be opened safely") {
                pmt_open_directory(handle.raw, $0, writable, &$1)
            }
            return Directory(handle: child)
        }

        func createPrivateDirectory(named name: String) throws -> Directory {
            let child = try openChild(named: name, operation: "the private directory could not be created") {
                pmt_create_directory(handle.raw, $0, &$1)
            }
            return Directory(handle: child)
        }

        func openRead(named name: String, allowReplacement: Bool = false) throws -> Handle {
            try openChild(named: name, operation: "the file could not be opened safely") {
                pmt_open_read(handle.raw, $0, allowReplacement, &$1)
            }
        }

        func createFile(named name: String) throws -> Handle {
            try openChild(named: name, operation: "the staging file could not be created") {
                pmt_create_file(handle.raw, $0, &$1)
            }
        }

        func createLock(named name: String) throws -> Handle {
            try openChild(named: name, operation: "the exclusive lock could not be created") {
                pmt_create_lock(handle.raw, $0, &$1)
            }
        }

        func deleteFile(named name: String) throws {
            var code: UInt32 = 0
            guard isSafeComponent(name),
                name.withCString(
                    encodedAs: UTF16.self,
                    {
                        pmt_delete_file(handle.raw, $0, &code)
                    })
            else { throw Failure(operation: "the file could not be deleted safely", code: code) }
        }

        // Die x64-Emulation hält unter Umständen Abbildungen von EXE und DLL
        // nach Prozessende offen. Ausschließlich solche Programmdateien im
        // Werkzeugordner dürfen auf die nächste Bereinigung warten. Der Name
        // enthält die NTFS-Dateikennung. Fremde Einträge bleiben unangetastet.
        func pendingImages() throws -> Directory {
            let name = "PoorMansText-PendingImages"
            do { return try createPrivateDirectory(named: name) } catch let failure as Failure
                where failure.isAlreadyExists
            {
                let child = try openChild(named: name, operation: "unsafe runtime cleanup directory") {
                    pmt_open_private_directory(handle.raw, $0, &$1)
                }
                return Directory(handle: child)
            }
        }

        private func openImage(_ entry: Entry, shareDelete: Bool = false) throws -> Handle {
            let image = try openChild(named: entry.name, operation: "cannot open private runtime copy") {
                pmt_open_image(handle.raw, $0, shareDelete, &$1)
            }
            guard try entry.matches(image), try image.inspect().st_nlink == 1 else {
                throw Failure(operation: "the runtime copy changed", code: 0)
            }
            return image
        }

        private func moveImage(_ image: Handle, named name: String) throws {
            var code: UInt32 = 0
            guard isSafeComponent(name),
                name.withCString(
                    encodedAs: UTF16.self,
                    {
                        pmt_move_image(image.raw, handle.raw, $0, &code)
                    })
            else { throw Failure(operation: "cannot move private runtime copy", code: code) }
        }

        @discardableResult
        func reapImages() throws -> [Int64: [Entry]] {
            let items = try listing()
            var locked = [Int64: [Entry]]()
            while let entry = try items.next() {
                guard !entry.isReparsePoint, !entry.isDirectory, entry.name == entry.pendingImageName,
                    let file = try? openImage(entry), let info = try? file.inspect()
                else { continue }
                if !pmt_remove_image(file.raw) { locked[info.st_size, default: []].append(entry) }
            }
            return locked
        }

        // Pro emulierter Pandoc-Instanz können sonst weitere 240 MiB
        // minutenlang gesperrt bleiben. Nur bytegleiche Abbilder in einen
        // neuen privaten Werkzeugordner übernehmen. Der geprüfte Handle
        // verhindert einen Austausch während Vergleich und Umbenennung.
        func claimImage(
            matching source: Handle, candidates: [Entry], to target: URL, check: () throws -> Void
        ) throws -> Bool {
            let size = try source.inspect().st_size
            guard size > 0 else { return false }
            let length = 256 * 1024
            var left = [UInt8](repeating: 0, count: length)
            var right = left
            for entry in candidates.prefix(8) {
                guard entry.name == entry.pendingImageName, let image = try? openImage(entry),
                    (try? image.inspect().st_size) == size
                else { continue }
                var offset: Int64 = 0
                while offset < size {
                    try check()
                    let amount = UInt32(min(Int64(length), size - offset))
                    var a: UInt32 = 0, b: UInt32 = 0, code: UInt32 = 0
                    guard pmt_read_at(source.raw, &left, amount, offset, &a, &code),
                        pmt_read_at(image.raw, &right, amount, offset, &b, &code),
                        a == amount, b == amount, left == right
                    else { break }
                    offset += Int64(amount)
                }
                if offset == size {
                    let (folder, name) = try WindowsFileSystem.openParent(of: target, writable: true)
                    try folder.moveImage(image, named: name)
                    return true
                }
            }
            return false
        }

        // Nur für einen selbst erstellten, nicht für den Hilfsprozess
        // beschreibbaren Ordner. Keine Pfadauflösung über Reparse Points.
        func removeRuntimeCopy(
            named name: String, pending: Directory? = nil, toolFolder: String? = nil,
            depth: Int = 0, inToolFolder: Bool = false
        ) throws {
            guard depth < 70 else { throw Failure(operation: "runtime tree too deep", code: 0) }
            func clear() throws {
                let folder = try openDirectory(named: name)
                let listing = try folder.listing()
                var entries: [Entry] = []
                while let entry = try listing.next() {
                    guard !entry.isReparsePoint, entries.count < 100_000 else {
                        throw Failure(operation: "unsafe runtime entry", code: 0)
                    }
                    entries.append(entry)
                }
                for entry in entries {
                    if entry.isDirectory {
                        try folder.removeRuntimeCopy(
                            named: entry.name, pending: pending, toolFolder: toolFolder, depth: depth + 1,
                            inToolFolder: inToolFolder || (depth == 1 && entry.name == toolFolder))
                    } else {
                        do {
                            try folder.unlinkCopy(named: entry.name, directory: false)
                        } catch let failure as Failure {
                            let lower = entry.name.lowercased()
                            guard let pending, inToolFolder,
                                lower.hasSuffix(".dll") || lower.hasSuffix(".exe"),
                                failure.code == 5 || failure.code == 32
                            else { throw failure }
                            let image = try folder.openImage(entry, shareDelete: true)
                            try pending.moveImage(image, named: entry.pendingImageName)
                        }
                    }
                }
            }
            try clear()
            try unlinkCopy(named: name, directory: true)
        }

        private func unlinkCopy(named name: String, directory: Bool) throws {
            var code: UInt32 = 0
            guard isSafeComponent(name),
                name.withCString(
                    encodedAs: UTF16.self,
                    {
                        pmt_unlink_copy(handle.raw, $0, directory, &code)
                    })
            else { throw Failure(operation: "could not remove a runtime copy", code: code) }
        }

        func writeNewFile(_ data: Data, named name: String) throws {
            let file = try createFile(named: name)
            do {
                var code: UInt32 = 0
                try data.withUnsafeBytes { bytes in
                    var offset = 0
                    while offset < bytes.count {
                        try ConversionExecution.check()
                        var written: UInt32 = 0
                        let length = UInt32(min(bytes.count - offset, 65_536))
                        guard let start = bytes.baseAddress,
                            pmt_write(file.raw, start.advanced(by: offset), length, &written, &code),
                            written > 0
                        else { throw Failure(operation: "the file could not be written", code: code) }
                        offset += Int(written)
                    }
                }
                guard pmt_flush_file(file.raw, &code) else {
                    throw Failure(operation: "the file could not be flushed", code: code)
                }
            } catch {
                pmt_discard_file(file.raw)
                throw error
            }
        }

        private func openChild(
            named name: String, operation: String,
            open: (UnsafePointer<UInt16>?, inout UInt32) -> UnsafeMutableRawPointer?
        ) throws -> Handle {
            guard isSafeComponent(name) else { throw Failure(operation: operation, code: 0) }
            return try (Array(name.utf16) + [0]).withUnsafeBufferPointer { wide in
                var code: UInt32 = 0
                guard let child = open(wide.baseAddress, &code) else {
                    throw Failure(operation: operation, code: code)
                }
                return Handle(child, parent: self)
            }
        }

        func matches(_ other: Directory) throws -> Bool {
            try pmt_same_file(handle.inspect(), other.handle.inspect())
        }

        func renameWithoutReplacing(_ sourceName: String, to target: Directory, named targetName: String)
            throws
        {
            try rename(sourceName, to: target, named: targetName, replace: false)
        }

        func renameReplacing(_ sourceName: String, to target: Directory, named targetName: String) throws {
            try rename(sourceName, to: target, named: targetName, replace: true)
        }

        private func rename(_ source: String, to target: Directory, named name: String, replace: Bool) throws
        {
            let operation = "the staged output could not be renamed"
            guard isSafeComponent(source), isSafeComponent(name) else {
                throw Failure(operation: operation, code: 0)
            }
            try (Array(source.utf16) + [0]).withUnsafeBufferPointer { oldName in
                try (Array(name.utf16) + [0]).withUnsafeBufferPointer { newName in
                    var code: UInt32 = 0
                    guard
                        pmt_rename(
                            handle.raw, oldName.baseAddress, target.handle.raw, newName.baseAddress, replace,
                            &code)
                    else { throw Failure(operation: operation, code: code) }
                }
            }
        }

        func listing() throws -> Listing {
            guard let state = pmt_directory_listing(handle.raw) else {
                throw Failure(operation: "the directory listing could not be created", code: 0)
            }
            return Listing(directory: self, state: state)
        }
    }

    struct Entry {
        let name: String
        fileprivate let attributes: UInt32
        fileprivate let identifier: [UInt8]

        var pendingImageName: String {
            "image-" + identifier.map { String(format: "%02x", $0) }.joined() + ".pmt-pending"
        }

        var isDirectory: Bool { pmt_entry_is_directory(attributes) }
        var isReparsePoint: Bool { pmt_entry_is_reparse(attributes) }
        var isIgnored: Bool { name.hasPrefix(".") || pmt_entry_is_ignored(attributes) }

        func matches(_ handle: Handle) throws -> Bool {
            let info = try handle.inspect()
            return identifier.withUnsafeBufferPointer { pmt_matches_entry(info, $0.baseAddress) }
        }
    }

    final class Listing {
        private let directory: Directory
        private let state: OpaquePointer

        fileprivate init(directory: Directory, state: OpaquePointer) {
            self.directory = directory
            self.state = state
        }

        deinit { pmt_close_directory_listing(state) }

        func next() throws -> Entry? {
            while true {
                var name: UnsafePointer<UInt16>?
                var length: Int32 = 0
                var attributes: UInt32 = 0
                var identifier: UnsafePointer<UInt8>?
                var code: UInt32 = 0
                let result = pmt_next_directory_entry(state, &name, &length, &attributes, &identifier, &code)
                if result == 0 { return nil }
                guard result == 1, let name, let identifier else {
                    throw Failure(operation: "the directory could not be enumerated completely", code: code)
                }
                let units = UnsafeBufferPointer(start: name, count: Int(length))
                let decoded = String(decoding: units, as: UTF16.self)
                if decoded == "." || decoded == ".." { continue }
                guard decoded.utf16.elementsEqual(units), isSafeComponent(decoded) else {
                    throw Failure(operation: "the directory contains an unsafe entry name", code: 0)
                }
                return Entry(
                    name: decoded, attributes: attributes,
                    identifier: Array(UnsafeBufferPointer(start: identifier, count: 16)))
            }
        }
    }

    static func openRead(at url: URL, allowReplacement: Bool = false) throws -> Handle {
        let path = try Path(url)
        guard let name = path.components.last else {
            return try Directory.open(path.drive, components: [], writable: false).handle
        }
        let parent = try Directory.open(path.drive, components: path.components.dropLast(), writable: false)
        return try parent.openRead(named: name, allowReplacement: allowReplacement)
    }

    // Stapelziele können mehrere neue Ebenen benötigen. Jede Ebene relativ
    // zum festgehaltenen Elternverzeichnis anlegen. Ein konkurrierendes mkdir
    // darf nur durch erneutes, sicheres Öffnen akzeptiert werden.
    static func ensureDirectory(at url: URL, intermediates: Bool, create: Bool = true) throws {
        let path = try Path(url)
        var directory = try Directory.open(path.drive, components: [], writable: false)
        for (index, name) in path.components.enumerated() {
            do {
                directory = try directory.openDirectory(named: name)
            } catch let failure as Failure where failure.isMissing {
                guard intermediates || index + 1 == path.components.count else {
                    throw ConversionError.outputParentDoesNotExist(url)
                }
                guard create else { return }
                do {
                    directory = try directory.createPrivateDirectory(named: name)
                } catch let collision as Failure where collision.isAlreadyExists {
                    directory = try directory.openDirectory(named: name)
                }
            } catch let failure as Failure where failure.code == ERROR_DIRECTORY {
                if index + 1 == path.components.count {
                    throw ConversionError.outputAlreadyExists(url)
                }
                throw ConversionError.outputParentDoesNotExist(url)
            }
        }
        withExtendedLifetime(directory) {}
    }

    static func createPrivateDirectory(at url: URL) throws {
        try withPrivateDirectory(at: url) { _ in }
    }

    static func withPrivateDirectory<T>(at url: URL, body: (Directory) throws -> T) throws -> T {
        let (parent, name) = try openParent(of: url, writable: true)
        let directory = try parent.createPrivateDirectory(named: name)
        return try withExtendedLifetime(directory) { try body(directory) }
    }

    static func createFile(at url: URL) throws -> Handle {
        let (parent, name) = try openParent(of: url, writable: true)
        return try parent.createFile(named: name)
    }

    static func renameWithoutReplacing(from source: URL, to destination: URL) throws {
        let (sourceParent, sourceName) = try openParent(of: source, writable: false)
        let (destinationParent, destinationName) = try openParent(of: destination, writable: true)
        try sourceParent.renameWithoutReplacing(sourceName, to: destinationParent, named: destinationName)
    }

    static func renameReplacing(from source: URL, to destination: URL) throws {
        let (sourceParent, sourceName) = try openParent(of: source, writable: false)
        let (destinationParent, destinationName) = try openParent(of: destination, writable: true)
        try sourceParent.renameReplacing(sourceName, to: destinationParent, named: destinationName)
    }

    private static func openParent(of url: URL, writable: Bool) throws -> (Directory, String) {
        let path = try Path(url)
        guard let name = path.components.last else {
            throw Failure(operation: "a drive root cannot be used as the target", code: 0)
        }
        return (
            try Directory.open(path.drive, components: path.components.dropLast(), writable: writable), name
        )
    }
}
#endif
