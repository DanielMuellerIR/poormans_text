import Foundation

/// Ein Auftrag besitzt einen Token; alle synchron aufgerufenen Adapter teilen
/// ihn. `cancel` darf von jedem Thread kommen, auch während ein Werkzeug läuft.
public final class ConversionCancellationToken: @unchecked Sendable {
    private let lock = NSCondition()
    private var reason: ConversionError?
    private var batchPaused = false
    private let parent: ConversionCancellationToken?
    private let externalPause: (@Sendable () -> Bool)?

    public init() {
        parent = nil
        externalPause = nil
    }
    init(parent: ConversionCancellationToken?) {
        self.parent = parent
        externalPause = nil
    }
    package init(batchPause: @escaping @Sendable () -> Bool) {
        parent = nil
        externalPause = batchPause
    }
    public var isCancelled: Bool { lock.withLock { reason != nil } || parent?.isCancelled == true }
    public func cancel() { stop(.cancelled) }
    func stop(_ error: ConversionError) {
        lock.withLock {
            if reason == nil { reason = error }
            lock.broadcast()
        }
    }

    /// Bereits begonnene Dokumente laufen einschließlich der atomaren
    /// Veröffentlichung weiter. Erst das nächste Dokument wartet.
    public func setBatchPaused(_ paused: Bool) {
        lock.withLock {
            batchPaused = paused
            if !paused { lock.broadcast() }
        }
    }

    func waitForBatchResume() throws {
        while true {
            try checkCancellation()
            // Die externe Abfrage kann das Dateisystem berühren. Sie darf
            // weder einen Abbruch blockieren noch unter der Sperre laufen.
            let external = externalPause?() == true
            let ready = lock.withLock {
                if reason != nil || (!batchPaused && !external) { return true }
                if external || parent != nil {
                    _ = lock.wait(until: Date(timeIntervalSinceNow: 0.1))
                } else {
                    lock.wait()
                }
                return false
            }
            if ready { return try checkCancellation() }
        }
    }
    public func checkCancellation() throws {
        try parent?.checkCancellation()
        if let reason = lock.withLock({ reason }) { throw reason }
    }

    /// Bindet passive CLI-Lesevorgänge an die Abbruchprüfungen der Kernleser.
    package func withCancellationChecks<T>(_ body: () throws -> T) throws -> T {
        let context = ConversionExecution.Context(cancellation: self, progress: nil, processTimeout: nil)
        return try ConversionExecution.$current.withValue(context) {
            do {
                try checkCancellation()
                let result = try body()
                try checkCancellation()
                return result
            } catch {
                try checkCancellation()
                throw error
            }
        }
    }
}

/// Nur innerhalb einer synchronen Konvertierung gebunden. Verschachtelte ODM-
/// Importe erben den Kontext; parallele Aufträge bekommen getrennte Bindungen.
enum ConversionExecution {
    struct Context: Sendable {
        let cancellation: ConversionCancellationToken
        let progress: ConversionProgressHandler?
        let processTimeout: TimeInterval?
        var protectedInputs: [URL] = []
        // Schlüssel stammen aus FileSystemPath.key; sie sind keine erneut lesbaren URL-Pfade.
        var plannedSources: [String: URL] = [:]
        var recording: ConversionRecording? = nil
        var processWriteScope: URL? = nil
    }
    @TaskLocal static var current: Context?

    static func check() throws { try current?.cancellation.checkCancellation() }
    static var isCancelled: Bool { current?.cancellation.isCancelled ?? false }
    static func report(_ progress: ConversionProgress) throws {
        try check()
        current?.progress?(progress)
        try check()
    }
    static func report(unit: ConversionProgress.Unit, completed: Int, total: Int) throws {
        try report(ConversionProgress(phase: .converting, unit: unit, completed: completed, total: total))
    }
}
