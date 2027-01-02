import Foundation

public struct BatchConversionResult: Sendable {
    public let index: Int
    public let inputURL: URL
    public let outcome: Result<ConversionResult, any Error>
}

/// Index und Sequenz erlauben UI-Adaptern, parallel eintreffende Meldungen
/// eindeutig einem Dokument zuzuordnen.
///
/// Der Callback läuft auf Worker-Threads, und zwar auf bis zu vier ZUGLEICH.
/// `sequence` wird unter der Sperre vergeben, der Callback aber erst danach
/// gerufen — die Zustellreihenfolge entspricht deshalb NICHT der Reihenfolge
/// der Sequenznummern. Ein Adapter, der einen Zähler anzeigt, muss ein
/// Ereignis mit kleinerer `sequence` als das zuletzt gezeigte verwerfen, sonst
/// läuft die Anzeige gelegentlich rückwärts.
public struct BatchConversionProgress: Sendable {
    public let sequence: Int
    public let index: Int
    public let inputURL: URL
    public let completed: Int
    public let total: Int
    public let running: [Int]
    public let documentProgress: ConversionProgress?
    public let result: BatchConversionResult?
}
public typealias BatchConversionProgressHandler = @Sendable (BatchConversionProgress) -> Void

/// Gemeinsame Batchgrenze für App und CLI. Alle Ziele werden vor jeglichem
/// mkdir und Workerstart gegen alle Quellen geprüft und in Eingabereihenfolge
/// reserviert. Maximal vier synchrone Dokumentkonvertierungen laufen zugleich.
public struct BatchConverter: Sendable {
    private let converter: DocumentConverter
    public init(converter: DocumentConverter = DocumentConverter()) { self.converter = converter }

    public static func availableAlternative(to original: URL, layout: OutputLayout) -> URL? {
        availableAlternative(to: original, layout: layout, excluding: BatchOutputReservations())
    }

    static func availableAlternative(
        to original: URL, layout: OutputLayout, excluding reserved: BatchOutputReservations
    ) -> URL? {
        // Ein neuer Dateiname hilft nicht, wenn der Elternordner selbst
        // Teil eines anderen geplanten Ergebnisses ist.
        guard !reserved.hasReservedAncestor(BatchSourceProtection.reservationKey(original)) else {
            return nil
        }
        let parent = original.deletingLastPathComponent()
        let name = original.lastPathComponent
        let suffix = layout == .textbundle ? ".textbundle" : "-markdown"
        let base = name.hasSuffix(suffix) ? String(name.dropLast(suffix.count)) : name
        for number in 2...1_000 {
            let alternative = parent.appendingPathComponent("\(base)-\(number)\(suffix)", isDirectory: true)
            if !FileManager.default.fileExists(atPath: alternative.path),
                !reserved.conflicts(with: BatchSourceProtection.reservationKey(alternative))
            {
                return alternative
            }
        }
        return nil
    }

    public func convert(
        _ requests: [ConversionRequest],
        jobs: Int = 1,
        outputRoots: [URL] = [],
        protecting additionalInputs: [URL] = [],
        cancellation: ConversionCancellationToken = ConversionCancellationToken(),
        processTimeout: TimeInterval? = nil,
        progress: BatchConversionProgressHandler? = nil
    ) throws -> [BatchConversionResult] {
        guard (1...4).contains(jobs) else {
            throw ConversionError.fileSystemFailure("batch parallelism must be between 1 and 4")
        }
        try cancellation.checkCancellation()
        #if os(Linux) || os(Windows)
        var seenSources = Set<String>()
        let sources = (requests.map(\.inputURL) + additionalInputs).filter {
            seenSources.insert(FileSystemPath.key($0.standardizedFileURL.path)).inserted
        }
        #else
        var seenSources = Set<URL>()
        let sources = (requests.map(\.inputURL) + additionalInputs).filter {
            seenSources.insert($0.standardizedFileURL).inserted
        }
        #endif
        let plan = try BatchOutputPlan(
            requests: requests, roots: outputRoots, sources: sources, cancellation: cancellation)
        try cancellation.checkCancellation()
        try plan.checkRoots(cancellation, create: true)
        let state = State(count: requests.count)
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "PoorMansText.Batch", qos: .userInitiated, attributes: .concurrent)
        for _ in 0..<min(jobs, requests.count) {
            group.enter()
            queue.async {
                defer { group.leave() }
                while let index = state.next() {
                    let request = plan.requests[index]
                    let result: BatchConversionResult
                    do {
                        try cancellation.waitForBatchResume()
                        if let error = plan.errors[index] { throw error }
                        state.started(index)
                        progress?(state.event(index: index, input: request.inputURL))
                        try cancellation.checkCancellation()
                        try plan.prepareParent(at: index, cancellation: cancellation)
                        let context = ConversionExecution.Context(
                            cancellation: cancellation, progress: nil,
                            processTimeout: processTimeout, protectedInputs: plan.sources,
                            plannedSources: plan.sourceSnapshots)
                        let converted = try ConversionExecution.$current.withValue(context) {
                            try converter.convert(
                                request,
                                progress: { value in
                                    progress?(
                                        state.event(index: index, input: request.inputURL, document: value))
                                }, cancellation: cancellation, processTimeout: processTimeout)
                        }
                        result = BatchConversionResult(
                            index: index, inputURL: request.inputURL, outcome: .success(converted))
                    } catch {
                        result = BatchConversionResult(
                            index: index, inputURL: request.inputURL, outcome: .failure(error))
                    }
                    let finished = state.finished(result)
                    progress?(finished)
                }
            }
        }
        group.wait()
        return state.results()
    }

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        let count: Int
        var cursor = 0
        var sequence = 0
        var completed = 0
        var running = Set<Int>()
        var outcomes: [BatchConversionResult?]
        init(count: Int) {
            self.count = count
            outcomes = Array(repeating: nil, count: count)
        }
        func next() -> Int? {
            lock.withLock {
                guard cursor < count else { return nil }
                defer { cursor += 1 }
                return cursor
            }
        }
        func started(_ index: Int) { lock.withLock { _ = running.insert(index) } }
        func event(index: Int, input: URL, document: ConversionProgress? = nil) -> BatchConversionProgress {
            lock.withLock {
                sequence += 1
                return BatchConversionProgress(
                    sequence: sequence, index: index, inputURL: input, completed: completed,
                    total: count, running: running.sorted(), documentProgress: document, result: nil)
            }
        }
        func finished(_ result: BatchConversionResult) -> BatchConversionProgress {
            lock.withLock {
                outcomes[result.index] = result
                running.remove(result.index)
                completed += 1
                sequence += 1
                return BatchConversionProgress(
                    sequence: sequence, index: result.index, inputURL: result.inputURL, completed: completed,
                    total: count, running: running.sorted(), documentProgress: nil, result: result)
            }
        }
        func results() -> [BatchConversionResult] { lock.withLock { outcomes.compactMap { $0 } } }
    }
}

/// Prüft auch den Fall, dass ein Ziel neben einer Datei INNERHALB eines anderen
/// Quelldokuments liegt. Unbekannte Volume-Eigenschaften werden konservativ wie
/// ein Dateisystem ohne Groß-/Kleinschreibungsunterscheidung behandelt.
enum BatchSourceProtection {
    static func validate(
        _ outputs: [URL], sources: [URL],
        cancellation: ConversionCancellationToken? = ConversionExecution.current?.cancellation
    ) throws {
        guard !outputs.isEmpty, !sources.isEmpty else { return }
        var exact = Set<String>()
        var folded = Set<String>()
        for source in sources {
            try cancellation?.checkCancellation()
            let resolved = source.standardizedFileURL.resolvingSymlinksInPath()
            let sensitive =
                (try? resolved.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
                .volumeSupportsCaseSensitiveNames == true
            if sensitive {
                exact.insert(FileSystemPath.key(resolved.path))
            } else {
                folded.insert(FileSystemPath.key(resolved.path.lowercased()))
            }
        }
        for output in outputs {
            try cancellation?.checkCancellation()
            let path = output.standardizedFileURL.resolvingSymlinksInPath().path
            if contains(path, in: exact) || contains(path.lowercased(), in: folded) {
                throw ConversionError.outputInsideInput(output)
            }
        }
    }

    private static func contains(_ path: String, in sources: Set<String>) -> Bool {
        guard !sources.isEmpty else { return false }
        let key = FileSystemPath.key(path)
        return sources.contains(key) || FileSystemPath.ancestors(of: key).contains(where: sources.contains)
    }

    static func reservationKey(_ url: URL) -> String {
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        #if os(Linux) || os(Windows)
        // Foundation meldet die Volume-Eigenschaft hier nicht zuverlässig. Die
        // tatsächliche atomare Publikation bleibt für Zielkollisionen maßgeblich.
        return FileSystemPath.key(resolved.path)
        #else
        var existing = resolved
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            existing.deleteLastPathComponent()
        }
        let sensitive =
            (try? existing.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames == true
        return FileSystemPath.key(sensitive ? resolved.path : resolved.path.lowercased())
        #endif
    }
}

/// Ausgabeordner dürfen weder gleich noch ineinander verschachtelt sein.
/// Die getrennten Mengen vermeiden einen Vergleich jedes neuen Ziels mit
/// sämtlichen bisherigen Zielen und gelten auch für vorgeschlagene Namen.
struct BatchOutputReservations {
    private var outputs = Set<String>()
    private var parents = Set<String>()

    func hasReservedAncestor(_ key: String) -> Bool {
        !outputs.isEmpty && FileSystemPath.ancestors(of: key).contains(where: outputs.contains)
    }

    func conflicts(with key: String) -> Bool {
        outputs.contains(key) || parents.contains(key) || hasReservedAncestor(key)
    }

    mutating func insert(_ key: String) {
        if outputs.insert(key).inserted { parents.formUnion(FileSystemPath.ancestors(of: key)) }
    }
}

struct BatchOutputPlan: Sendable {
    let requests: [ConversionRequest]
    let roots: [URL]
    let sources: [URL]
    let sourceSnapshots: [String: URL]
    let outputs: [URL?]
    let resolvedOutputs: [URL?]
    let errors: [Int: ConversionError]
    init(
        requests: [ConversionRequest], roots: [URL], sources: [URL],
        cancellation: ConversionCancellationToken
    ) throws {
        self.requests = requests
        self.roots = roots
        #if os(Windows)
        for source in sources { try WindowsFileSystem.validate(source) }
        // Eine ungültige Wurzel vor ihren abhängigen, noch nicht existierenden
        // Unterpfaden melden. Der Dateisystem-Check öffnet jede Komponente.
        for root in roots {
            try cancellation.checkCancellation()
            try WindowsFileSystem.ensureDirectory(at: root, intermediates: false, create: false)
        }
        #endif
        var snapshots: [String: URL] = [:]
        for source in sources {
            try cancellation.checkCancellation()
            snapshots[FileSystemPath.key(source.standardizedFileURL.path)] = source.standardizedFileURL
                .resolvingSymlinksInPath()
        }
        sourceSnapshots = snapshots
        #if os(Linux) || os(Windows)
        var seen = Set<String>()
        self.sources = (sources + Array(snapshots.values)).filter {
            seen.insert(FileSystemPath.key($0.standardizedFileURL.path)).inserted
        }
        #else
        var seen = Set<URL>()
        self.sources = (sources + Array(snapshots.values)).filter {
            seen.insert($0.standardizedFileURL).inserted
        }
        #endif
        outputs = requests.map { request in
            switch request.destination {
            case .adjacentToInput:
                return DocumentConverter.defaultOutputDirectory(
                    for: request.inputURL.standardizedFileURL, layout: request.options.outputLayout)
            case .directory(let url): return url.standardizedFileURL
            case .temporary: return nil
            }
        }
        #if os(Windows)
        for output in outputs.compactMap({ $0 }) { try WindowsFileSystem.validate(output) }
        #endif
        resolvedOutputs = outputs.map { $0?.resolvingSymlinksInPath() }
        try BatchSourceProtection.validate(
            outputs.compactMap { $0 } + roots, sources: sources, cancellation: cancellation)
        var reserved = BatchOutputReservations()
        var errors: [Int: ConversionError] = [:]
        for (index, output) in outputs.enumerated() {
            try cancellation.checkCancellation()
            guard let output else { continue }
            let key = BatchSourceProtection.reservationKey(output)
            if reserved.conflicts(with: key) {
                errors[index] = .outputAlreadyExists(output)
            } else {
                reserved.insert(key)
            }
        }
        self.errors = errors
    }
    func checkRoots(_ cancellation: ConversionCancellationToken, create: Bool = false) throws {
        if create {
            try BatchSourceProtection.validate(
                outputs.compactMap { $0 } + roots, sources: sources, cancellation: cancellation)
        }
        for root in roots {
            try cancellation.checkCancellation()
            #if os(Windows)
            try WindowsFileSystem.ensureDirectory(at: root, intermediates: false, create: create)
            #else
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: root.path, isDirectory: &directory) {
                guard directory.boolValue else { throw ConversionError.outputAlreadyExists(root) }
            } else {
                let parent = root.deletingLastPathComponent()
                guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &directory),
                    directory.boolValue
                else { throw ConversionError.outputParentDoesNotExist(root) }
                if create {
                    try BatchSourceProtection.validate([root], sources: sources, cancellation: cancellation)
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                }
            }
            #endif
        }
    }
    func prepareParent(at index: Int, cancellation: ConversionCancellationToken) throws {
        #if os(Linux) || os(Windows)
        for source in sources {
            guard let snapshot = sourceSnapshots[FileSystemPath.key(source.standardizedFileURL.path)] else {
                continue
            }
            guard FileSystemPath.equal(source.standardizedFileURL.resolvingSymlinksInPath(), snapshot) else {
                throw ConversionError.fileSystemFailure("a batch source changed after output planning")
            }
        }
        #else
        for (path, snapshot) in sourceSnapshots {
            guard URL(fileURLWithPath: path).resolvingSymlinksInPath() == snapshot else {
                throw ConversionError.fileSystemFailure("a batch source changed after output planning")
            }
        }
        #endif
        guard let output = outputs[index] else { return }
        guard let resolved = resolvedOutputs[index],
            FileSystemPath.equal(output.resolvingSymlinksInPath(), resolved)
        else { throw ConversionError.fileSystemFailure("the planned batch output location changed") }
        try BatchSourceProtection.validate(
            [output, output.deletingLastPathComponent()], sources: sources, cancellation: cancellation)
        #if os(Windows)
        try WindowsFileSystem.ensureDirectory(at: output.deletingLastPathComponent(), intermediates: true)
        #else
        try FileManager.default.createDirectory(
            at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        #endif
    }
}
