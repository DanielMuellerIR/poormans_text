import Foundation
#if os(Linux)
import Glibc
#elseif !os(Windows)
import Darwin
#endif

/// Kopiert ein Verzeichnispaket ohne symbolische Verweise oder Sonderdateien in
/// einen privaten Arbeitsbaum. Jeder Quellknoten wird relativ zum bereits
/// geöffneten Elternverzeichnis mit `openat(..., O_NOFOLLOW)` gebunden; ein
/// paralleler Austausch eines Pfadbestandteils kann dadurch nicht unbemerkt aus
/// dem gewählten Paket herausführen.
enum VerifiedDirectoryStaging {
    struct StagingError: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    #if !os(Windows)
    private static let chunkSize = 262_144
    #endif

    static func stage(
        from sourceURL: URL,
        to destinationURL: URL,
        maximumFileBytes: Int,
        maximumTotalBytes: Int,
        maximumEntries: Int,
        describedAs subject: String
    ) throws {
        #if os(Windows)
        try stageWindows(
            from: sourceURL, to: destinationURL, maximumFileBytes: maximumFileBytes,
            maximumTotalBytes: maximumTotalBytes, maximumEntries: maximumEntries, describedAs: subject)
        #else
        let sourceDescriptor = open(
            sourceURL.path,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK
        )
        guard sourceDescriptor >= 0 else {
            throw StagingError(reason: "\(subject) could not be opened as a directory")
        }
        defer { close(sourceDescriptor) }

        var sourceInfo = stat()
        guard fstat(sourceDescriptor, &sourceInfo) == 0,
            sourceInfo.st_mode & S_IFMT == S_IFDIR
        else {
            throw StagingError(reason: "\(subject) is not a regular directory")
        }
        guard mkdir(destinationURL.path, 0o700) == 0 else {
            throw StagingError(reason: "the private package snapshot could not be created")
        }

        var succeeded = false
        defer {
            if !succeeded {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }
        var totalBytes = 0
        var entryCount = 0
        try copyDirectory(
            sourceDescriptor: sourceDescriptor,
            destinationURL: destinationURL,
            maximumFileBytes: maximumFileBytes,
            maximumTotalBytes: maximumTotalBytes,
            maximumEntries: maximumEntries,
            subject: subject,
            totalBytes: &totalBytes,
            entryCount: &entryCount
        )
        succeeded = true
        #endif
    }

    static func withTemporarySnapshot<T>(
        of sourceURL: URL,
        maximumFileBytes: Int,
        maximumTotalBytes: Int,
        maximumEntries: Int,
        describedAs subject: String,
        body: (URL) throws -> T
    ) throws -> T {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(
            ".poormans-text-package-inspection-\(UUID().uuidString)",
            isDirectory: true
        )
        do {
            #if os(Windows)
            try WindowsFileSystem.createPrivateDirectory(at: root)
            #else
            try FileManager.default.createDirectory(
                at: root,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
            #endif
        } catch {
            throw StagingError(reason: "the private inspection directory could not be created")
        }
        defer { try? FileManager.default.removeItem(at: root) }

        let snapshot = root.appendingPathComponent("source.rtfd", isDirectory: true)
        try stage(
            from: sourceURL,
            to: snapshot,
            maximumFileBytes: maximumFileBytes,
            maximumTotalBytes: maximumTotalBytes,
            maximumEntries: maximumEntries,
            describedAs: subject
        )
        return try body(snapshot)
    }

    #if os(Windows)
    private static func stageWindows(
        from sourceURL: URL, to destinationURL: URL, maximumFileBytes: Int,
        maximumTotalBytes: Int, maximumEntries: Int, describedAs subject: String
    ) throws {
        let source: WindowsFileSystem.Directory
        do {
            source = try WindowsFileSystem.Directory.open(at: sourceURL)
        } catch {
            throw StagingError(
                reason: "\(subject) could not be opened as a directory: \(error.localizedDescription)")
        }
        var created = false
        var succeeded = false
        defer {
            if created && !succeeded { try? FileManager.default.removeItem(at: destinationURL) }
        }
        var totalBytes = 0
        var entryCount = 0

        func copy(
            _ source: WindowsFileSystem.Directory, at url: URL,
            into destination: WindowsFileSystem.Directory, depth: Int
        ) throws {
            guard depth <= 256 else {
                throw StagingError(reason: "\(subject) contains too many nested directories")
            }
            let listing = try source.listing()
            while let entry = try listing.next() {
                try ConversionExecution.check()
                entryCount += 1
                guard entryCount <= maximumEntries else {
                    throw StagingError(reason: "\(subject) contains too many entries")
                }
                guard !entry.isReparsePoint else {
                    throw StagingError(reason: "\(subject) contains a reparse point")
                }
                let location = url.appendingPathComponent(entry.name, isDirectory: entry.isDirectory)
                if entry.isDirectory {
                    let child = try source.openDirectory(named: entry.name)
                    guard try entry.matches(child.handle) else {
                        throw StagingError(reason: "a directory in \(subject) changed during inspection")
                    }
                    let snapshot = try destination.createPrivateDirectory(named: entry.name)
                    try copy(child, at: location, into: snapshot, depth: depth + 1)
                } else {
                    let handle = try source.openRead(named: entry.name)
                    guard try entry.matches(handle) else {
                        throw StagingError(reason: "a file in \(subject) changed during inspection")
                    }
                    let file = try VerifiedFile.inspected(handle, at: location) { _ in
                        StagingError(reason: "a file in \(subject) could not be read")
                    }
                    let snapshot = try destination.createFile(named: entry.name)
                    let copied = try VerifiedFileStaging.stage(
                        from: file, into: snapshot,
                        maximumBytes: min(maximumFileBytes, maximumTotalBytes - totalBytes),
                        describedAs: subject)
                    totalBytes += copied
                }
            }
        }

        do {
            try WindowsFileSystem.withPrivateDirectory(at: destinationURL) { destination in
                created = true
                try copy(source, at: sourceURL, into: destination, depth: 0)
            }
            succeeded = true
        } catch let error as WindowsFileSystem.Failure {
            throw StagingError(reason: error.localizedDescription)
        } catch let error as VerifiedFileStaging.StagingError {
            throw StagingError(reason: error.reason)
        }
    }
    #else
    private static func copyDirectory(
        sourceDescriptor: Int32,
        destinationURL: URL,
        maximumFileBytes: Int,
        maximumTotalBytes: Int,
        maximumEntries: Int,
        subject: String,
        totalBytes: inout Int,
        entryCount: inout Int
    ) throws {
        let listingDescriptor = dup(sourceDescriptor)
        guard listingDescriptor >= 0, let directory = fdopendir(listingDescriptor) else {
            if listingDescriptor >= 0 { close(listingDescriptor) }
            throw StagingError(reason: "\(subject) could not be enumerated")
        }
        defer { closedir(directory) }

        while true {
            try ConversionExecution.check()
            // `readdir` liefert `nil` sowohl am Ende der Liste als auch bei einem
            // Lesefehler; nur `errno` unterscheidet beides. Ohne die Prüfung galt
            // ein halb gelesenes Paket als vollständiger Snapshot.
            errno = 0
            guard let entry = readdir(directory) else {
                guard errno == 0 else {
                    throw StagingError(reason: "\(subject) could not be enumerated completely")
                }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) {
                    String(validatingCString: $0)
                }
            }
            guard let name else {
                throw StagingError(reason: "\(subject) contains an entry name that is not valid UTF-8")
            }
            guard name != ".", name != ".." else { continue }
            guard !name.isEmpty, !name.contains("/"), !name.contains("\0") else {
                throw StagingError(reason: "\(subject) contains an unsafe entry name")
            }

            entryCount += 1
            guard entryCount <= maximumEntries else {
                throw StagingError(reason: "\(subject) contains too many entries")
            }

            var pathInfo = stat()
            guard fstatat(sourceDescriptor, name, &pathInfo, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw StagingError(reason: "an entry in \(subject) could not be inspected")
            }
            let destination = destinationURL.appendingPathComponent(name)
            switch pathInfo.st_mode & S_IFMT {
            case S_IFDIR:
                let childDescriptor = openat(
                    sourceDescriptor,
                    name,
                    O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK
                )
                guard childDescriptor >= 0 else {
                    throw StagingError(reason: "a directory in \(subject) changed during inspection")
                }
                defer { close(childDescriptor) }
                var openedInfo = stat()
                guard fstat(childDescriptor, &openedInfo) == 0,
                    openedInfo.st_mode & S_IFMT == S_IFDIR,
                    openedInfo.st_dev == pathInfo.st_dev,
                    openedInfo.st_ino == pathInfo.st_ino
                else {
                    throw StagingError(reason: "a directory in \(subject) changed during inspection")
                }
                guard mkdir(destination.path, 0o700) == 0 else {
                    throw StagingError(reason: "the private package snapshot could not be created")
                }
                try copyDirectory(
                    sourceDescriptor: childDescriptor,
                    destinationURL: destination,
                    maximumFileBytes: maximumFileBytes,
                    maximumTotalBytes: maximumTotalBytes,
                    maximumEntries: maximumEntries,
                    subject: subject,
                    totalBytes: &totalBytes,
                    entryCount: &entryCount
                )
            case S_IFREG:
                try copyFile(
                    sourceDirectoryDescriptor: sourceDescriptor,
                    name: name,
                    expectedInfo: pathInfo,
                    destinationURL: destination,
                    maximumFileBytes: maximumFileBytes,
                    maximumTotalBytes: maximumTotalBytes,
                    subject: subject,
                    totalBytes: &totalBytes
                )
            case S_IFLNK:
                throw StagingError(reason: "\(subject) contains a symbolic link")
            default:
                // Den betroffenen Namen mit Swift-Escaping ausgeben: Das
                // erklärt etwa eine FIFO anstelle von `TXT.rtf`, ohne dass
                // Steuerzeichen aus einem fremden Paket die Meldung umbrechen.
                throw StagingError(
                    reason: "\(subject) contains a non-regular entry named \(name.debugDescription)"
                )
            }
        }
    }

    private static func copyFile(
        sourceDirectoryDescriptor: Int32,
        name: String,
        expectedInfo: stat,
        destinationURL: URL,
        maximumFileBytes: Int,
        maximumTotalBytes: Int,
        subject: String,
        totalBytes: inout Int
    ) throws {
        let source = openat(
            sourceDirectoryDescriptor,
            name,
            O_RDONLY | O_NOFOLLOW | O_NONBLOCK
        )
        guard source >= 0 else {
            throw StagingError(reason: "a file in \(subject) changed during inspection")
        }
        defer { close(source) }
        var openedInfo = stat()
        guard fstat(source, &openedInfo) == 0,
            openedInfo.st_mode & S_IFMT == S_IFREG,
            openedInfo.st_dev == expectedInfo.st_dev,
            openedInfo.st_ino == expectedInfo.st_ino
        else {
            throw StagingError(reason: "a file in \(subject) changed during inspection")
        }
        guard openedInfo.st_size <= Int64(maximumFileBytes),
            openedInfo.st_size <= Int64(maximumTotalBytes - totalBytes)
        else {
            throw StagingError(reason: "\(subject) exceeds the supported size limit")
        }

        let destination = open(
            destinationURL.path,
            O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,
            0o600
        )
        guard destination >= 0 else {
            throw StagingError(reason: "the private package snapshot could not be written")
        }
        defer { close(destination) }

        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var fileBytes = 0
        while true {
            try ConversionExecution.check()
            let readBytes = buffer.withUnsafeMutableBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return read(source, base, raw.count)
            }
            if readBytes == 0 { break }
            if readBytes < 0, errno == EINTR { continue }
            guard readBytes > 0 else {
                throw StagingError(reason: "a file in \(subject) could not be read")
            }
            fileBytes += readBytes
            totalBytes += readBytes
            guard fileBytes <= maximumFileBytes, totalBytes <= maximumTotalBytes else {
                throw StagingError(reason: "\(subject) exceeds the supported size limit")
            }
            try buffer.withUnsafeBytes { raw in
                guard var position = raw.baseAddress else { return }
                var remaining = readBytes
                while remaining > 0 {
                    try ConversionExecution.check()
                    let written = write(destination, position, remaining)
                    if written < 0, errno == EINTR { continue }
                    guard written > 0 else {
                        throw StagingError(reason: "the private package snapshot could not be written")
                    }
                    position += written
                    remaining -= written
                }
            }
        }
    }
    #endif
}
