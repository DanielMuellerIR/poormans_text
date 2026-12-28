#if os(Windows)
import CPMTWindows
import Foundation

enum WindowsProcessRunner {
    private static let maximumWorkspaceBytes = 2 * 1024 * 1024 * 1024
    // Enthält neben Eingaben auch eine vollständige private Writer-Laufzeit.
    private static let maximumToolBytes = 3 * 1024 * 1024 * 1024
    private static let maximumEntries = 50_000

    private final class Deadline {
        let token: ConversionCancellationToken
        let end: TimeInterval

        init(_ token: ConversionCancellationToken, timeout: TimeInterval) {
            self.token = token
            end = ProcessInfo.processInfo.systemUptime + timeout
        }

        func check() throws {
            if ProcessInfo.processInfo.systemUptime >= end { token.stop(.processTimedOut) }
            try token.checkCancellation()
        }
    }

    private struct Entry {
        let components: [String]
        let fileSize: Int?

        var folder: Bool { fileSize == nil }
    }

    private struct Workspace {
        let source: URL
        let destination: URL

        func map(_ argument: String) -> String? {
            guard let suffix = WindowsProcessRunner.relativePath(argument, below: nativePath(source)) else {
                return nil
            }
            return append(suffix, to: nativePath(destination))
        }
    }

    static func run(
        executable: URL, arguments: [String], currentDirectory: URL,
        captureStandardOutput: Bool, timeout: TimeInterval?,
        cancellation: ConversionCancellationToken?, terminationGrace: TimeInterval,
        maximumCapturedBytes: Int, readOnlyPaths: [URL], writeScope: URL?,
        installedRuntime: URL? = nil,
        discardedOutputDirectories: [String] = [],
        toolRuntimeFiles: (root: URL, files: [String])? = nil
    ) throws -> ProcessResult {
        let token =
            cancellation.map { ConversionCancellationToken(parent: $0) }
            ?? ConversionExecution.current?.cancellation ?? ConversionCancellationToken()
        let timeout = timeout ?? ConversionExecution.current?.processTimeout ?? 120
        guard timeout.isFinite, timeout > 0, terminationGrace.isFinite, terminationGrace >= 0,
            maximumCapturedBytes > 0, maximumCapturedBytes < Int.max,
            arguments.allSatisfy({ !$0.utf16.contains(0) }),
            executable.isFileURL, currentDirectory.isFileURL,
            isLocalExecutable(executable)
        else {
            throw failure("invalid Windows conversion tool or process limits")
        }
        let deadline = Deadline(token, timeout: timeout)
        // Eine systemweit installierte Writer-Laufzeit besteht aus Tausenden
        // Dateien. Sie läuft nur mit den bereits vom Installer gewährten
        // Leserechten im AppContainer. Keine zusätzliche Freigabe am Original.
        // Die Handles halten Programm und Vorfahren bis zum Prozessende fest.
        let installedExecutable = try installedRuntime.map { directory in
            guard relativePath(nativePath(executable), below: nativePath(directory)) != nil else {
                throw failure("the executable does not belong to the installed runtime")
            }
            return try WindowsFileSystem.openRead(at: executable)
        }
        defer { withExtendedLifetime(installedExecutable) {} }
        try deadline.check()
        let scope = writeScope ?? ConversionExecution.current?.processWriteScope ?? currentDirectory
        guard scope.isFileURL, pathKind(scope) == 2, pathKind(currentDirectory) == 2,
            let relativeDirectory = relativePath(nativePath(currentDirectory), below: nativePath(scope))
        else {
            throw failure("the process working directory must belong to its local writable scope")
        }
        // Für inventarisierte Pakete zählen ausschließlich Laufzeitdateien.
        // Ein portables Programm darf sein TEMP unter dem Paketordner haben.
        let protectedPaths = try readOnlyPaths.flatMap { input -> [String] in
            if let inventory = toolRuntimeFiles, FileSystemPath.equal(inventory.root, input) {
                for name in inventory.files {
                    let path = append(nativePath(name), to: nativePath(input))
                    guard relativePath(path, below: nativePath(scope)) == nil,
                        relativePath(nativePath(scope), below: path) == nil
                    else { throw failure("the writable scope overlaps an inventoried runtime file") }
                }
                return []
            }
            let path = nativePath(input)
            guard relativePath(nativePath(currentDirectory), below: path) == nil else {
                throw failure("the working directory overlaps a read-only process input")
            }
            return relativePath(path, below: nativePath(scope)).map { [$0] } ?? []
        }
        let manager = FileManager.default
        let identifier = "PoorMansText-" + UUID().uuidString
        let staging = manager.temporaryDirectory.appendingPathComponent(identifier, isDirectory: true)
        let stagingParent = try WindowsFileSystem.Directory.open(
            at: manager.temporaryDirectory, writable: true)
        let pending = try? stagingParent.pendingImages()
        let images = try? pending.map { try Images(folder: $0, entries: $0.reapImages()) }
        var toolFolder: String?
        _ = try stagingParent.createPrivateDirectory(named: identifier)
        // Die Eingabekopien auch bei Abbruch vollständig entfernen.
        func removeRuntime() throws {
            for retry in 0...46 {
                do {
                    try stagingParent.removeRuntimeCopy(
                        named: identifier, pending: pending, toolFolder: toolFolder)
                    return
                } catch {
                    if !manager.fileExists(atPath: staging.path) { return }
                    if retry == 46 { throw failure("remove private runtime: " + error.localizedDescription) }
                    Thread.sleep(forTimeInterval: 0.01 * Double(1 << min(6, retry)))
                }
            }
        }
        var pendingRemoval = true
        defer { if pendingRemoval { try? removeRuntime() } }

        var error: UInt32 = 0
        guard
            let sandbox = identifier.withCString(
                encodedAs: UTF16.self,
                {
                    pmt_windows_sandbox_create($0, &error)
                })
        else {
            throw failure("create Windows AppContainer", code: error)
        }
        var pendingSandbox: OpaquePointer? = sandbox
        defer {
            if let pendingSandbox { _ = pmt_windows_sandbox_destroy(pendingSandbox) }
        }
        let profilePath = String(decodingCString: pmt_windows_sandbox_folder(sandbox), as: UTF16.self)
        let profile = URL(fileURLWithPath: profilePath, isDirectory: true)
        guard pathKind(profile) == 2 else { throw failure("the Windows AppContainer profile is unavailable") }
        let work = profile.appendingPathComponent("PMTWork", isDirectory: true)
        error = nativePath(work).withCString(encodedAs: UTF16.self) {
            pmt_windows_sandbox_create_work(sandbox, $0)
        }
        guard error == 0 else { throw failure("create Windows AppContainer work directory", code: error) }

        // Der AppContainer kann nur die Kopie ändern. Ausgaben werden erst
        // nach Ende des gesamten Jobs und vollständiger Prüfung übernommen.
        let workTree = try tree(
            at: scope, maximumBytes: maximumWorkspaceBytes, excluding: protectedPaths, deadline: deadline)
        try copy(workTree, from: scope, to: work, deadline: deadline)
        var mappings = [Workspace(source: scope, destination: work)]

        var bestExecutableMapping: (depth: Int, path: String, folder: String)?
        let runtime = staging.appendingPathComponent("Runtime", isDirectory: true)
        try manager.createDirectory(at: runtime, withIntermediateDirectories: false)
        guard pathKind(runtime) == 2 else { throw failure("the local runtime staging directory is unsafe") }
        var remainingToolBytes = maximumToolBytes
        var remainingEntries = maximumEntries
        for (index, input) in readOnlyPaths.enumerated() {
            try deadline.check()
            let kind = pathKind(input)
            guard input.isFileURL, kind > 0, remainingEntries > 0 else {
                throw failure("a required local read-only process input is unavailable")
            }
            remainingEntries -= 1
            let parent = runtime.appendingPathComponent("input-\(index)", isDirectory: true)
            try manager.createDirectory(at: parent, withIntermediateDirectories: false)
            let destination = parent.appendingPathComponent(input.lastPathComponent, isDirectory: kind == 2)
            if kind == 2 {
                try manager.createDirectory(at: destination, withIntermediateDirectories: false)
                let containsTool = relativePath(nativePath(executable), below: nativePath(input)) != nil
                if let inventory = toolRuntimeFiles, FileSystemPath.equal(inventory.root, input) {
                    try copyInventory(
                        inventory.files, from: input, to: destination, remainingBytes: &remainingToolBytes,
                        remainingEntries: &remainingEntries, deadline: deadline,
                        images: containsTool ? images : nil)
                } else {
                    let entries = try tree(
                        at: input, remainingBytes: &remainingToolBytes,
                        remainingEntries: &remainingEntries, deadline: deadline)
                    try copy(
                        entries, from: input, to: destination, deadline: deadline,
                        images: containsTool ? images : nil)
                }
            } else {
                remainingToolBytes -= try copyFile(
                    from: input, to: destination, maximumBytes: remainingToolBytes, check: deadline.check)
            }
            let mapping = Workspace(source: input, destination: destination)
            mappings.append(mapping)
            let depth = nativePath(input).utf16.count
            if (bestExecutableMapping?.depth ?? 0) < depth,
                let mapped = mapping.map(nativePath(executable))
            {
                bestExecutableMapping = (depth, mapped, parent.lastPathComponent)
            }
        }

        let tool: URL
        if installedExecutable != nil {
            tool = executable
        } else if let bestExecutableMapping {
            tool = URL(fileURLWithPath: bestExecutableMapping.path)
            toolFolder = bestExecutableMapping.folder
        } else {
            toolFolder = "bin"
            let bin = runtime.appendingPathComponent("bin", isDirectory: true)
            try manager.createDirectory(at: bin, withIntermediateDirectories: false)
            tool = bin.appendingPathComponent(executable.lastPathComponent)
            try copyFile(
                from: executable, to: tool, maximumBytes: remainingToolBytes, check: deadline.check,
                images: images)
        }
        error = nativePath(runtime).withCString(encodedAs: UTF16.self) {
            pmt_windows_sandbox_grant_read(sandbox, $0)
        }
        guard error == 0 else {
            throw failure("grant AppContainer read access to local runtime", code: error)
        }

        mappings.reverse()
        mappings.sort { nativePath($0.source).utf16.count > nativePath($1.source).utf16.count }
        func mapPath(_ path: String) -> String? {
            for mapping in mappings {
                if let mapped = mapping.map(path) { return mapped }
            }
            return nil
        }
        let mappedArguments = arguments.map { argument in
            if let replacement = mapPath(argument) { return replacement }
            if argument.hasPrefix("-"), let equals = argument.firstIndex(of: "="),
                let replacement = mapPath(String(argument[argument.index(after: equals)...]))
            {
                return String(argument[...equals]) + replacement
            }
            return argument
        }
        let toolPath = nativePath(tool)
        let command = ([toolPath] + mappedArguments).map(quoteArgument).joined(separator: " ")
        let workingDirectory = append(relativeDirectory, to: nativePath(work))
        // Der eingebettete Python-Interpreter von Writer liegt tiefer als
        // python3xx.dll und die UNO-Module im gemeinsamen Programmordner.
        let runtimePath = nativePath(installedRuntime ?? tool.deletingLastPathComponent())
        var result = PMTWindowsProcessResult()
        defer { pmt_windows_process_result_destroy(&result) }
        let retainedDeadline = Unmanaged.passUnretained(deadline).toOpaque()
        try deadline.check()
        let outcome = toolPath.withCString(encodedAs: UTF16.self) { exe in
            command.withCString(encodedAs: UTF16.self) { commandLine in
                workingDirectory.withCString(encodedAs: UTF16.self) { directory in
                    runtimePath.withCString(encodedAs: UTF16.self) { path in
                        pmt_windows_sandbox_run(
                            sandbox, exe, commandLine, directory, path, captureStandardOutput ? 1 : 0,
                            maximumCapturedBytes,
                            { context in
                                guard let context else { return 1 }
                                do {
                                    try Unmanaged<Deadline>.fromOpaque(context).takeUnretainedValue().check()
                                    return 0
                                } catch { return 1 }
                            }, retainedDeadline, &result)
                    }
                }
            }
        }
        switch outcome {
        case 0:
            try deadline.check()
        case 2:
            try deadline.check()
            throw failure("the Windows conversion tool was stopped")
        case 3:
            throw failure("the conversion tool exceeded its output limit")
        default:
            let stage = result.stage.map { String(cString: $0) } ?? "run Windows conversion tool"
            throw failure(stage, code: result.native_error)
        }

        if result.status == 0 {
            let outputs = try tree(
                at: work, maximumBytes: maximumWorkspaceBytes,
                excluding: protectedPaths + discardedOutputDirectories, deadline: deadline)
            try publish(outputs, from: work, to: scope, deadline: deadline)
        }
        error = pmt_windows_sandbox_destroy(sandbox)
        pendingSandbox = nil
        guard error == 0 else { throw failure("remove Windows AppContainer profile", code: error) }
        pendingRemoval = false
        try removeRuntime()
        return ProcessResult(
            status: Int32(bitPattern: result.status), standardOutput: decode(result.output),
            standardError: decode(result.error))
    }

    static func isLocalExecutable(_ url: URL) -> Bool {
        guard url.isFileURL, (url.host ?? "").isEmpty, (try? WindowsFileSystem.validate(url)) != nil else {
            return false
        }
        return nativePath(url).withCString(encodedAs: UTF16.self) {
            pmt_windows_is_native_executable($0) != 0
        }
    }

    static func nativePath(_ url: URL) -> String { nativePath(url.path) }

    private static func nativePath(_ path: String) -> String {
        var path = path.replacingOccurrences(of: "/", with: "\\")
        let bytes = path.utf16
        if bytes.count >= 4, path.hasPrefix("\\"), bytes.dropFirst(2).first == 58,
            bytes.dropFirst(3).first == 92
        {
            path.removeFirst()
        }
        while path.count > 3 && path.hasSuffix("\\") { path.removeLast() }
        return path
    }

    private static func relativePath(_ path: String, below base: String) -> String? {
        let parts = nativePath(path).split(separator: "\\", omittingEmptySubsequences: false)
        let roots = base.split(separator: "\\", omittingEmptySubsequences: false)
        guard parts.count >= roots.count,
            zip(parts, roots).allSatisfy({ FileSystemPath.equal(String($0), String($1)) })
        else { return nil }
        return parts.dropFirst(roots.count).joined(separator: "\\")
    }

    private static func append(_ suffix: String, to path: String) -> String {
        suffix.isEmpty ? path : path + "\\" + suffix
    }

    private static func pathKind(_ url: URL) -> Int32 {
        guard url.isFileURL, (url.host ?? "").isEmpty else { return -1 }
        return nativePath(url).withCString(encodedAs: UTF16.self) { pmt_windows_path_kind($0) }
    }

    // CreateProcessW erhält eine einzige Befehlszeile. Die Windows-C-Runtime
    // interpretiert Backslashes nur besonders, wenn Anführungszeichen folgen.
    static func quoteArgument(_ argument: String) -> String {
        var quoted = "\""
        var slashes = 0
        for scalar in argument.unicodeScalars {
            if scalar == "\\" {
                slashes += 1
                continue
            }
            if scalar == "\"" {
                quoted += String(repeating: "\\", count: slashes * 2 + 1)
            } else {
                quoted += String(repeating: "\\", count: slashes)
            }
            slashes = 0
            quoted.unicodeScalars.append(scalar)
        }
        return quoted + String(repeating: "\\", count: slashes * 2) + "\""
    }

    private static func tree(
        at root: URL, maximumBytes: Int, excluding: [String], deadline: Deadline
    ) throws -> [Entry] {
        var remainingBytes = maximumBytes
        var remainingEntries = maximumEntries
        return try tree(
            at: root, remainingBytes: &remainingBytes, remainingEntries: &remainingEntries,
            excluding: excluding, deadline: deadline)
    }

    private static func tree(
        at root: URL, remainingBytes: inout Int, remainingEntries: inout Int,
        excluding: [String] = [], deadline: Deadline
    ) throws -> [Entry] {
        var entries: [Entry] = []
        func visit(_ directory: WindowsFileSystem.Directory, components: [String]) throws {
            guard components.count < 64 else { throw failure("the process directory tree is too deep") }
            try deadline.check()
            let listing = try directory.listing()
            while let item = try listing.next() {
                try deadline.check()
                guard remainingEntries > 0 else {
                    throw failure("the process directory has too many entries")
                }
                remainingEntries -= 1
                let relative = components + [item.name]
                let joined = relative.joined(separator: "\\")
                guard !item.isReparsePoint else {
                    throw failure("the process directory contains an unsafe path")
                }
                if excluding.contains(where: { FileSystemPath.equal(joined, $0) }) { continue }
                if item.isDirectory {
                    entries.append(Entry(components: relative, fileSize: nil))
                    let child = try directory.openDirectory(named: item.name)
                    guard try item.matches(child.handle) else {
                        throw failure("the process directory changed")
                    }
                    try visit(child, components: relative)
                } else {
                    let child = try directory.openRead(named: item.name)
                    guard try item.matches(child) else { throw failure("the process file changed") }
                    let size = try fileSize(child.inspect(), within: remainingBytes)
                    remainingBytes -= size
                    entries.append(Entry(components: relative, fileSize: size))
                }
            }
        }
        try visit(WindowsFileSystem.Directory.open(at: root), components: [])
        return entries
    }

    private static func copyInventory(
        _ paths: [String], from source: URL, to destination: URL, remainingBytes: inout Int,
        remainingEntries: inout Int, deadline: Deadline, images: Images?
    ) throws {
        let root = try WindowsFileSystem.Directory.open(at: source)
        var directories: [String: (WindowsFileSystem.Directory, URL)] = [:]
        func reserveEntry() throws {
            guard remainingEntries > 0 else { throw failure("the process directory has too many entries") }
            remainingEntries -= 1
        }
        for path in paths {
            try deadline.check()
            let components = path.utf8.split(separator: 47, omittingEmptySubsequences: false)
                .map { String(decoding: $0, as: UTF8.self) }
            guard let name = components.last, !name.isEmpty, components.count <= 64 else {
                throw failure("the local runtime inventory has an invalid path")
            }
            var directory = root
            var target = destination
            var sourceURL = source
            var directoryKey = ""
            for component in components.dropLast() {
                directoryKey += "/" + FileSystemPath.key(component)
                sourceURL.appendPathComponent(component, isDirectory: true)
                if let cached = directories[directoryKey] {
                    (directory, target) = cached
                } else {
                    try deadline.check()
                    try reserveEntry()
                    directory = try directory.openDirectory(named: component)
                    target.appendPathComponent(component, isDirectory: true)
                    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                    directories[directoryKey] = (directory, target)
                }
            }
            try reserveEntry()
            sourceURL.appendPathComponent(name, isDirectory: false)
            let written = try VerifiedFile.openMember(
                named: name, in: directory.handle.raw, sourceURL: sourceURL,
                failure: { _ in failure("the local runtime inventory is incomplete or unsafe") }
            ) { file in
                try copyFile(
                    file, to: target.appendingPathComponent(name), maximumBytes: remainingBytes,
                    check: deadline.check, images: images)
            }
            remainingBytes -= written
        }
    }

    private static func item(_ entry: Entry, in root: URL) -> URL {
        entry.components.enumerated().reduce(root) { directory, child in
            directory.appendingPathComponent(
                child.element, isDirectory: child.offset < entry.components.count - 1 || entry.folder)
        }
    }

    private static func fileSize(_ info: PMTFileInfo, within maximumBytes: Int) throws -> Int {
        guard !pmt_info_is_directory(info), let size = Int(exactly: info.st_size),
            size >= 0, size <= maximumBytes
        else {
            throw failure("the process directory exceeded its size limit")
        }
        return size
    }

    struct Images {
        let folder: WindowsFileSystem.Directory
        let entries: [Int64: [WindowsFileSystem.Entry]]
    }

    private static func copy(
        _ entries: [Entry], from source: URL, to destination: URL, deadline: Deadline, images: Images? = nil
    ) throws {
        for entry in entries {
            try deadline.check()
            let target = item(entry, in: destination)
            if let size = entry.fileSize {
                // Das Inventar reserviert den Betrag für jede Datei. Späteres
                // Wachstum darf weder dieses noch das Gesamtbudget überziehen.
                try copyFile(
                    from: item(entry, in: source), to: target, maximumBytes: size,
                    check: deadline.check, images: images)
            } else {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            }
        }
    }

    @discardableResult
    static func copyFile(
        from source: URL, to target: URL, maximumBytes: Int, check: () throws -> Void, images: Images? = nil
    ) throws -> Int {
        try check()
        return try VerifiedFile.openWithoutFollowing(
            at: source,
            failure: { _ in
                failure("a regular process file could not be staged")
            }
        ) { file in
            try copyFile(file, to: target, maximumBytes: maximumBytes, check: check, images: images)
        }
    }

    private static func copyFile(
        _ file: VerifiedFile, to target: URL, maximumBytes: Int, check: () throws -> Void, images: Images?
    ) throws -> Int {
        let size = try fileSize(file.info, within: maximumBytes)
        if let images, ["exe", "dll"].contains(file.sourceURL.pathExtension.lowercased()) {
            guard size > 0 else { throw failure("invalid tool image size") }
            if let candidates = images.entries[Int64(size)],
                try images.folder.claimImage(
                    matching: file.handle, candidates: candidates, to: target, check: check)
            {
                try check()
                return size
            }
        }
        // Nur den Inhalt übernehmen, ohne ACLs, Attribute oder alternative Datenströme.
        let written = try VerifiedFileStaging.stage(
            from: file, to: target, maximumBytes: size, describedAs: "the process file", check: check)
        guard written == size else { throw failure("the staged process file changed") }
        return written
    }

    private static func sameContent(_ first: URL, _ second: URL, deadline: Deadline) throws -> Bool {
        let left = try FileHandle(forReadingFrom: first)
        defer { try? left.close() }
        let right = try FileHandle(forReadingFrom: second)
        defer { try? right.close() }
        while true {
            try deadline.check()
            let leftBytes = try left.read(upToCount: 1024 * 1024) ?? Data()
            let rightBytes = try right.read(upToCount: 1024 * 1024) ?? Data()
            if leftBytes != rightBytes { return false }
            if leftBytes.isEmpty { return true }
        }
    }

    private static func publish(_ entries: [Entry], from source: URL, to destination: URL, deadline: Deadline)
        throws
    {
        let manager = FileManager.default
        for entry in entries {
            try deadline.check()
            let target = item(entry, in: destination)
            guard let size = entry.fileSize else {
                if pathKind(target) != 2 {
                    try manager.createDirectory(at: target, withIntermediateDirectories: false)
                }
                continue
            }
            let result = item(entry, in: source)
            let exists = manager.fileExists(atPath: target.path)
            if exists {
                guard pathKind(target) == 1 else { throw failure("an unsafe process output path exists") }
                if try sameContent(result, target, deadline: deadline) { continue }
            }
            let scratch = target.deletingLastPathComponent()
                .appendingPathComponent(".pmt-result-" + UUID().uuidString)
            defer { try? manager.removeItem(at: scratch) }
            try copyFile(from: result, to: scratch, maximumBytes: size, check: deadline.check)
            if exists {
                try WindowsFileSystem.renameReplacing(from: scratch, to: target)
            } else {
                try WindowsFileSystem.renameWithoutReplacing(from: scratch, to: target)
            }
        }
    }

    private static func decode(_ capture: PMTWindowsProcessCapture) -> String {
        String(decoding: UnsafeBufferPointer(start: capture.bytes, count: capture.count), as: UTF8.self)
    }

    private static func failure(_ message: String, code: UInt32? = nil) -> ConversionError {
        .fileSystemFailure(code.map { "\(message) (Windows error \($0))" } ?? message)
    }
}
#endif
