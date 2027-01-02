import Foundation
#if os(macOS)
import Darwin
#elseif os(Windows)
import WinSDK
#endif

/// Unverbindlicher, rein lesender Plan. Die Veröffentlichung prüft alle
/// Ziele und Quellpfade erneut, auch nach einer Umbenennung oder Teilwahl.
public struct BatchPreflight: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let id: Int
        public let request: ConversionRequest
        public let destination: URL
        public let format: InputFormat?
        public let missingTools: [ExternalTool]
        public let conflict: Bool
        public let alternative: URL?

        public func resolved(rename: Bool) -> ConversionRequest {
            guard rename, let alternative else { return request }
            return ConversionRequest(
                inputURL: request.inputURL, destination: .directory(alternative),
                options: request.options, expectedSourceIdentity: request.expectedSourceIdentity)
        }
    }

    public let entries: [Entry]

    public init(
        _ requests: [ConversionRequest], outputRoots: [URL] = [], protecting additional: [URL] = [],
        inspect: Bool = true, cancellation: ConversionCancellationToken = ConversionCancellationToken(),
        processTimeout: TimeInterval? = nil
    ) throws {
        try cancellation.checkCancellation()
        let plan = try BatchOutputPlan(
            requests: requests, roots: outputRoots,
            sources: requests.map(\.inputURL) + additional, cancellation: cancellation)
        #if !os(Windows)
        // Windows hat bereits beim Aufbau des Plans jede Wurzel geöffnet.
        // Zur Ausführung prüft BatchConverter erneut mit create: true.
        try plan.checkRoots(cancellation)
        #endif
        let converter = DocumentConverter()
        let catalog = inspect ? converter.formatCatalog() : []
        var pandocAvailability: [Data: Bool] = [:]
        var reserved = BatchOutputReservations()
        for case let output? in plan.outputs {
            try cancellation.checkCancellation()
            reserved.insert(BatchSourceProtection.reservationKey(output))
        }
        var rows: [Entry] = []
        for (index, request) in requests.enumerated() {
            try cancellation.checkCancellation()
            guard let output = plan.outputs[index] else {
                throw ConversionError.fileSystemFailure("Batch planning needs persistent output folders.")
            }
            let conflict = plan.errors[index] != nil || FileManager.default.fileExists(atPath: output.path)
            let alternative =
                conflict
                ? BatchConverter.availableAlternative(
                    to: output, layout: request.options.outputLayout, excluding: reserved) : nil
            if let alternative { reserved.insert(BatchSourceProtection.reservationKey(alternative)) }
            let format: InputFormat?
            if inspect {
                do {
                    format = try converter.detectFormat(
                        at: request.inputURL, cancellation: cancellation,
                        processTimeout: processTimeout)
                } catch ConversionError.cancelled { throw ConversionError.cancelled } catch ConversionError
                    .processTimedOut
                { throw ConversionError.processTimedOut } catch { format = nil }
            } else {
                format = nil
            }
            let availability = catalog.first { $0.format.format == format }
            var tools = availability?.missingTools ?? []
            if let executable = request.options.pandocExecutable,
                let required = availability?.format.requiredTools, required.contains(.pandoc)
            {
                let key = Data(executable.path.utf8)
                let available =
                    pandocAvailability[key]
                    ?? ExternalToolResolver(pandocExecutable: executable).isAvailable(.pandoc)
                pandocAvailability[key] = available
                tools = required.filter { $0 == .pandoc ? !available : tools.contains($0) }
            }
            rows.append(
                Entry(
                    id: index, request: request, destination: output, format: format,
                    missingTools: tools, conflict: conflict, alternative: alternative))
        }
        try cancellation.checkCancellation()
        entries = rows
    }

    /// Die Anzahl ist eine vorsichtige Empfehlung, keine RAM-Garantie. Bei
    /// Bildverarbeitung, großen Medien oder fehlenden Dateigrößen seriell bleiben.
    public static func parallelism(
        for requests: [ConversionRequest],
        memory: UInt64? = nil,
        cores: Int = ProcessInfo.processInfo.activeProcessorCount
    ) -> Int {
        guard requests.count > 1, cores > 1 else { return 1 }
        let memory = memory ?? availableMemory
        guard memory >= 4 << 30 else { return 1 }
        var workers = min(4, requests.count, max(1, cores / 2), Int(memory >> 32))
        for request in requests {
            let url = request.inputURL
            // URL-Ressourcenwerte können bis zum nächsten Run-Loop-Durchlauf
            // veraltet bleiben, etwa wenn eine wartende Datei ersetzt wurde.
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                attributes[.type] as? FileAttributeType == .typeRegular,
                let size = (attributes[.size] as? NSNumber)?.int64Value, size >= 0, size < 32 << 20
            else { return 1 }
            switch url.pathExtension.lowercased() {
            case "csv", "tsv", "html", "htm", "tex", "org", "rst", "textile", "mediawiki":
                if size > 1 << 20 { workers = min(workers, 2) }
            case "xlsx", "xlsm", "ods", "xls", "docx", "odt", "pptx", "odp":
                if size >= 8 << 20 { return 1 }
                workers = min(workers, 2)
            default: return 1
            }
        }
        return max(1, workers)
    }

    /// Freier und kurzfristig wiederverwendbarer Speicher bei Stapelbeginn.
    /// Bei einer fehlenden Systemauskunft vorsichtshalber seriell arbeiten.
    static var availableMemory: UInt64 {
        #if os(macOS)
        var pages = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout.size(ofValue: pages) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &pages) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return (UInt64(pages.free_count) + UInt64(pages.inactive_count)) * UInt64(getpagesize())
        #elseif os(Windows)
        var info = MEMORYSTATUSEX()
        info.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
        guard GlobalMemoryStatusEx(&info) else { return 0 }
        return UInt64(info.ullAvailPhys)
        #elseif os(Linux)
        guard let status = try? String(contentsOfFile: "/proc/meminfo", encoding: .utf8),
            let row = status.split(separator: "\n").first(where: { $0.hasPrefix("MemAvailable:") }),
            let field = row.split(whereSeparator: { $0.isWhitespace }).dropFirst().first,
            let kibibytes = UInt64(field), kibibytes <= UInt64.max / 1024
        else { return 0 }
        return kibibytes * 1024
        #else
        return 0
        #endif
    }
}
