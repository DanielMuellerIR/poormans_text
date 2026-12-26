import Foundation
#if os(Windows)
import CPMTWindows
#elseif os(Linux)
import Glibc
#else
import Darwin
#endif

/// Benannte Profile liegen lokal. Die exklusive Veröffentlichung schützt vor
/// konkurrierenden Schreibern, auch wenn sie nicht unsere Sperre verwenden.
public struct ConversionProfileStore: Sendable {
    public let directory: URL
    public static var defaultDirectory: URL {
        #if os(Windows)
        if let local = ProcessInfo.processInfo.environment["LOCALAPPDATA"], !local.isEmpty {
            return URL(fileURLWithPath: local, isDirectory: true)
                .appendingPathComponent("PoorMansText/Profiles", isDirectory: true)
        }
        #endif
        return
            (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser)
            .appendingPathComponent("PoorMansText/Profiles", isDirectory: true)
    }
    public init(directory: URL = Self.defaultDirectory) { self.directory = directory }
    private func filename(_ name: String) throws -> String {
        _ = try ConversionProfile(name: name)
        let canonical = name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
        return ConversionFileFingerprint.digest(Data(canonical.utf8)) + ".json"
    }
    #if os(Windows)
    private typealias Directory = WindowsFileSystem.Directory

    private func withDirectory<T>(create: Bool, _ body: (Directory) throws -> T) throws -> T {
        try WindowsFileSystem.validate(directory)
        func ensure(_ url: URL) throws -> Directory {
            do {
                return try Directory.open(at: url, writable: true)
            } catch let failure as WindowsFileSystem.Failure where failure.isMissing && create {
                let parent = url.deletingLastPathComponent()
                guard parent.path != url.path, !url.lastPathComponent.isEmpty else { throw failure }
                let base = try ensure(parent)
                do {
                    return try base.createPrivateDirectory(named: url.lastPathComponent)
                } catch let collision as WindowsFileSystem.Failure where collision.isAlreadyExists {
                    return try base.openDirectory(named: url.lastPathComponent, writable: true)
                }
            }
        }
        let handle: Directory
        do {
            handle = try ensure(directory)
        } catch {
            let missing = (error as? WindowsFileSystem.Failure)?.isMissing == true
            throw ConversionProfileError(
                "The profile directory could not be opened.", kind: missing ? .missing : .fileSystem)
        }
        return try withExtendedLifetime(handle) { try body(handle) }
    }
    #else
    private typealias Directory = Int32
    private func withDirectory<T>(create: Bool, _ body: (Directory) throws -> T) throws -> T {
        guard directory.isFileURL else {
            throw ConversionProfileError("The profile store must be a local directory.", kind: .fileSystem)
        }
        if create {
            var info = stat()
            if lstat(directory.path, &info) == 0, info.st_mode & S_IFMT != S_IFDIR {
                throw ConversionProfileError(
                    "The profile store path is not a regular directory.", kind: .fileSystem)
            }
            do {
                try FileManager.default.createDirectory(
                    at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            } catch {
                throw ConversionProfileError("The profile directory could not be created.", kind: .fileSystem)
            }
        }
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            throw ConversionProfileError(
                "The profile directory could not be opened.", kind: errno == ENOENT ? .missing : .fileSystem)
        }
        defer { close(fd) }
        return try body(fd)
    }
    #endif
    private func storedNames(_ fd: Directory) throws -> [String] {
        #if os(Windows)
        let listing = try fd.listing()
        var names = [String]()
        while let entry = try listing.next() {
            names.append(entry.name)
            if names.count > 2_048 { break }
        }
        #else
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        #endif
        guard names.count <= 2_048 else {
            throw ConversionProfileError("The profile directory exceeds 2048 entries.")
        }
        let files = names.filter {
            $0.range(of: #"^[a-f0-9]{64}\.json$"#, options: .regularExpression) != nil
        }
        guard files.count <= 256 else {
            throw ConversionProfileError("The profile store exceeds 256 profiles.")
        }
        return files.sorted()
    }
    #if os(Windows)
    private func load(_ name: String, directoryFD: Directory) throws -> ConversionProfile {
        let profile = try Self.readProfile(at: directory.appendingPathComponent(name))
        guard try filename(profile.name) == name else {
            throw ConversionProfileError("The stored profile name does not match its file.")
        }
        return profile
    }
    #else
    private func read(_ fd: Int32) throws -> Data {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
            info.st_size >= 0, info.st_size <= ConversionProfile.maximumBytes
        else {
            throw ConversionProfileError("A profile must be a regular file of at most 256 KiB.")
        }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 16_384)
        while true {
            try ConversionExecution.check()
            #if os(Linux)
            let count = Glibc.read(fd, &buffer, buffer.count)
            #else
            let count = Darwin.read(fd, &buffer, buffer.count)
            #endif
            if count == 0 { break }
            if count < 0, errno == EINTR { continue }
            guard count > 0 else {
                throw ConversionProfileError("A profile could not be read.", kind: .fileSystem)
            }
            guard count <= ConversionProfile.maximumBytes - data.count else {
                throw ConversionProfileError("The profile exceeds 256 KiB.")
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }
    private func load(_ name: String, directoryFD: Int32) throws -> ConversionProfile {
        let fd = openat(directoryFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            throw ConversionProfileError(
                "The profile could not be opened.", kind: errno == ENOENT ? .missing : .fileSystem)
        }
        defer { close(fd) }
        let profile = try ConversionProfile.decode(read(fd))
        guard try filename(profile.name) == name else {
            throw ConversionProfileError("The stored profile name does not match its file.")
        }
        return profile
    }
    #endif
    public func load(named name: String) throws -> ConversionProfile {
        let path = try filename(name)
        return try withDirectory(create: false) { try load(path, directoryFD: $0) }
    }
    public func profiles() throws -> [ConversionProfile] {
        #if os(Windows)
        try WindowsFileSystem.validate(directory)
        #endif
        if !FileManager.default.fileExists(atPath: directory.path) { return [] }
        return try withDirectory(create: false) { fd in
            try storedNames(fd).map { try load($0, directoryFD: fd) }.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }
    public func save(_ profile: ConversionProfile, allowLocalTargets: Bool = false) throws {
        try profile.requireLocalPermission(allowLocalTargets)
        let data = try profile.encoded(), name = try filename(profile.name)
        try withDirectory(create: true) { fd in
            try withEditLock(fd) {
                guard try storedNames(fd).count < 256 else {
                    throw ConversionProfileError("The profile store is limited to 256 profiles.")
                }
                try publish(data, named: name, directoryFD: fd)
            }
        }
    }
    /// Explizite Bearbeitung erfordert den zuvor gelesenen Stand. Alle eigenen
    /// Schreiber verwenden dieselbe Sperre; veraltete Fenster ersetzen nichts.
    public func update(
        _ profile: ConversionProfile, replacing expected: ConversionProfile, allowLocalTargets: Bool = false
    ) throws {
        try profile.requireLocalPermission(allowLocalTargets)
        let data = try profile.encoded(), name = try filename(expected.name)
        guard try filename(profile.name) == name else {
            throw ConversionProfileError("Use a new profile to change its name.")
        }
        try withDirectory(create: false) { fd in
            try withEditLock(fd) {
                guard try load(name, directoryFD: fd) == expected else {
                    throw ConversionProfileError(
                        "The saved profile changed. Reload it before editing.", kind: .fileSystem)
                }
                try publish(data, named: name, directoryFD: fd, replacing: true)
            }
        }
    }
    public func delete(_ expected: ConversionProfile) throws {
        let name = try filename(expected.name)
        try withDirectory(create: false) { fd in
            try withEditLock(fd) {
                guard try load(name, directoryFD: fd) == expected else {
                    throw ConversionProfileError(
                        "The saved profile changed. Reload it before deleting.", kind: .fileSystem)
                }
                #if os(Windows)
                try fd.deleteFile(named: name)
                #else
                guard unlinkat(fd, name, 0) == 0 else {
                    throw ConversionProfileError("The profile could not be deleted.", kind: .fileSystem)
                }
                #endif
            }
        }
    }
    private func withEditLock<T>(_ fd: Directory, _ body: () throws -> T) throws -> T {
        #if os(Windows)
        guard let lock = try? fd.createLock(named: ".profiles.lock") else {
            throw ConversionProfileError("The profile store is busy; try again.", kind: .fileSystem)
        }
        defer { withExtendedLifetime(lock) {} }
        #else
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw ConversionProfileError("The profile store is busy; try again.", kind: .fileSystem)
        }
        defer { flock(fd, LOCK_UN) }
        #endif
        return try body()
    }
    public static func readProfile(at url: URL) throws -> ConversionProfile {
        do {
            let data = try VerifiedFileStaging.withVerifiedSource(
                at: url, maximumBytes: ConversionProfile.maximumBytes, describedAs: "the imported profile"
            ) { source, _ in
                var data = Data()
                _ = try source.readChunks(
                    maximumBytes: ConversionProfile.maximumBytes, chunkSize: 16_384,
                    budgetExceeded: { ConversionProfileError("The profile exceeds 256 KiB.") }
                ) {
                    data.append(contentsOf: $0)
                    return true
                }
                return data
            }
            return try .decode(data)
        } catch let error as ConversionProfileError { throw error } catch {
            try ConversionExecution.check()
            #if os(Windows)
            try WindowsFileSystem.validate(url)
            #endif
            throw ConversionProfileError(
                "The imported profile could not be read as a regular file within its size limit.",
                kind: FileManager.default.fileExists(atPath: url.path) ? .invalid : .missing)
        }
    }

    public static func export(_ profile: ConversionProfile, to url: URL, allowLocalTargets: Bool = false)
        throws
    {
        try profile.requireLocalPermission(allowLocalTargets)
        let data = try profile.encoded()
        guard url.isFileURL, !url.lastPathComponent.isEmpty, ![".", ".."].contains(url.lastPathComponent)
        else { throw ConversionProfileError("The profile export needs a local file path.") }
        let store = Self(directory: url.deletingLastPathComponent())
        try store.withDirectory(create: false) {
            try store.publish(data, named: url.lastPathComponent, directoryFD: $0)
        }
    }
    #if os(Windows)
    private func publish(_ data: Data, named name: String, directoryFD: Directory, replacing: Bool = false)
        throws
    {
        let destination = directory.appendingPathComponent(name)
        try WindowsFileSystem.validate(destination)
        let temporary = ".pmt-profile-" + UUID().uuidString
        do {
            try directoryFD.writeNewFile(data, named: temporary)
            defer { try? directoryFD.deleteFile(named: temporary) }
            try ConversionExecution.check()
            if replacing {
                try directoryFD.renameReplacing(temporary, to: directoryFD, named: name)
            } else {
                try directoryFD.renameWithoutReplacing(temporary, to: directoryFD, named: name)
            }
        } catch let error as WindowsFileSystem.Failure where error.isAlreadyExists {
            throw ConversionProfileError("The profile already exists.", kind: .collision)
        }
    }
    #else
    private func publish(_ data: Data, named name: String, directoryFD: Int32, replacing: Bool = false)
        throws
    {
        let temporary = ".profile-\(UUID().uuidString).tmp"
        let fd = openat(directoryFD, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            throw ConversionProfileError("The profile staging file could not be created.", kind: .fileSystem)
        }
        defer {
            close(fd)
            unlinkat(directoryFD, temporary, 0)
        }
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                try ConversionExecution.check()
                let count = write(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else {
                    throw ConversionProfileError("The profile could not be written.", kind: .fileSystem)
                }
                offset += count
            }
        }
        guard fsync(fd) == 0 else {
            throw ConversionProfileError(
                "The profile staging file could not be synchronized.", kind: .fileSystem)
        }
        if replacing {
            guard renameat(directoryFD, temporary, directoryFD, name) == 0 else {
                throw ConversionProfileError("The profile could not be updated.", kind: .fileSystem)
            }
            return
        }
        guard linkat(directoryFD, temporary, directoryFD, name, 0) == 0 else {
            throw ConversionProfileError(
                errno == EEXIST
                    ? "The profile name or export target already exists; nothing was overwritten."
                    : "The profile could not be published.", kind: errno == EEXIST ? .collision : .fileSystem)
        }
    }
    #endif
}
