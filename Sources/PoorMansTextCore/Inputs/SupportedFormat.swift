import Foundation

/// Wie eine Quelle auf der Platte liegt.
///
/// Ein Host muss das wissen, bevor er eine Auswahl anbietet: `.package` sieht im
/// Finder wie ein Ordner aus (`.rtfd`), ist aber ein Dokument. Ein Editor, der
/// Ordner sonst als Projekt öffnet, braucht genau diese Unterscheidung.
public enum InputContainerKind: String, Codable, Sendable {
    case file
    case package
}

/// Ein Quellformat mit allem, was ein aufrufender Host braucht, um ohne eigenes
/// Formatwissen zu entscheiden, ob er eine Datei zur Umwandlung anbieten darf.
///
/// Die Endungen sind bewusst Teil des veröffentlichten Vertrags. Die eigentliche
/// Erkennung bleibt inhaltsbasiert; ein Host darf die Endung nur als schnellen
/// Vorfilter benutzen und muss den ehrlichen Fehler aus `convert` akzeptieren,
/// wenn der Inhalt doch nicht passt.
public struct SupportedFormat: Sendable, Equatable {
    public let format: InputFormat
    /// Kleingeschriebene Dateiendungen ohne Punkt, Hauptendung zuerst.
    public let fileExtensions: [String]
    public let containerKind: InputContainerKind
    /// Alle zulässigen Formen; `containerKind` bleibt die bisherige Hauptform.
    public let containerKinds: [InputContainerKind]
    /// Externe Werkzeuge, ohne die dieses Format nicht konvertierbar ist.
    public let requiredTools: [ExternalTool]

    public init(
        format: InputFormat,
        fileExtensions: [String],
        containerKind: InputContainerKind,
        requiredTools: [ExternalTool],
        additionalContainerKinds: [InputContainerKind] = []
    ) {
        self.format = format
        self.fileExtensions = fileExtensions
        self.containerKind = containerKind
        self.containerKinds = [containerKind] + additionalContainerKinds.filter { $0 != containerKind }
        #if os(Linux)
        self.requiredTools =
            requiredTools.contains(.pandoc)
            ? requiredTools + [.bubblewrap, .processGuard].filter { !requiredTools.contains($0) }
            : requiredTools
        #else
        self.requiredTools = requiredTools
        #endif
    }
}

/// Ein externes Programm, das ein Adapter zur Laufzeit benötigt.
///
/// Der Kern lädt nichts nach und installiert nichts; fehlt ein Werkzeug, ist das
/// betroffene Format ehrlich nicht verfügbar.
public struct ExternalTool: RawRepresentable, Codable, Hashable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        precondition(!rawValue.isEmpty, "An external tool identifier must not be empty")
        self.rawValue = rawValue
    }

    public static let pandoc = ExternalTool(rawValue: "pandoc")
    #if os(Windows)
    public static let windowsMedia = ExternalTool(rawValue: "pmt-media")
    public static let windowsWord = ExternalTool(rawValue: "pmt-word")
    #endif
    public static let textutil = ExternalTool(rawValue: "textutil")
    public static let bubblewrap = ExternalTool(rawValue: "bwrap")
    public static let processGuard = ExternalTool(rawValue: "poormans-text-process-guard")
    public static let libreOffice = ExternalTool(rawValue: "libreoffice")
    public static let pythonUNO = ExternalTool(rawValue: "python3-uno")
    public static let pythonPillow = ExternalTool(rawValue: "python3-pillow")
    public static let pythonPoppler = ExternalTool(rawValue: "python3-gi-poppler")
}

/// Ein Format samt aktueller Verfügbarkeit auf DIESEM Rechner.
///
/// `isAvailable == false` heißt nicht „kennt das Format nicht", sondern „das
/// nötige Werkzeug fehlt gerade". Der Grund ist für Nutzertexte gedacht.
public struct FormatAvailability: Sendable, Equatable {
    public let format: SupportedFormat
    public let isAvailable: Bool
    /// Nur gesetzt, wenn `isAvailable == false`.
    public let unavailableReason: String?
    /// Werkzeuge, die für dieses Format fehlen — Teilmenge von `requiredTools`.
    public let missingTools: [ExternalTool]

    public init(
        format: SupportedFormat,
        isAvailable: Bool,
        unavailableReason: String?,
        missingTools: [ExternalTool]
    ) {
        self.format = format
        self.isAvailable = isAvailable
        self.unavailableReason = unavailableReason
        self.missingTools = missingTools
    }
}

/// Prüft lokal bereitgestellte Werkzeuge. Pandoc benötigt nur einen Dateisystemtest;
/// Python-Backends prüfen ihre tatsächlichen Module mit begrenzten Hilfsprozessen.
/// Ein `pandoc --version` je Formatabfrage würde die Erkennung unnötig ausbremsen.
/// Nicht `Sendable`: `FileManager` ist es nicht, und der Resolver wird immer
/// synchron dort benutzt, wo er erzeugt wurde.
public struct ExternalToolResolver {
    private let pandocExecutable: URL?
    private let fileManager: FileManager

    public init(pandocExecutable: URL? = nil, fileManager: FileManager = .default) {
        self.pandocExecutable = pandocExecutable
        self.fileManager = fileManager
    }

    public func isAvailable(_ tool: ExternalTool) -> Bool {
        switch tool {
        case .pandoc:
            return (try? PandocTool.resolve(pandocExecutable, fileManager: fileManager)) != nil
        #if os(Windows)
        case .windowsMedia:
            return fileManager.fileExists(
                atPath: WindowsMediaBackend.toolsDirectory.appendingPathComponent("pmt-media.exe").path)
        case .windowsWord: return WindowsLegacyWordAdapter.isAvailable
        #else
        case .textutil:
            return fileManager.isExecutableFile(atPath: LegacyWordAdapter.textutilPath)
        #endif
        #if os(Linux)
        case .libreOffice:
            return fileManager.isExecutableFile(atPath: "/usr/bin/libreoffice")
        case .pythonUNO:
            return LinuxLegacyWordAdapter.isPythonUNOAvailable()
        case .pythonPillow:
            return LinuxRasterBackend.isAvailable()
        case .pythonPoppler:
            return LinuxPDFAdapter().unavailableReason(for: .pdf) == nil
        case .bubblewrap:
            return fileManager.isExecutableFile(atPath: "/usr/bin/bwrap")
        case .processGuard:
            guard let host = Bundle.main.executableURL else { return false }
            let path = host.resolvingSymlinksInPath().deletingLastPathComponent()
                .appendingPathComponent(ExternalTool.processGuard.rawValue).path
            return fileManager.isExecutableFile(atPath: path)
        #endif
        default:
            // Ein neues Werkzeug ohne Prüfweg gilt als NICHT verfügbar. Das ist
            // die sichere Richtung: lieber ein Format zu wenig anbieten als eine
            // Umwandlung anbieten, die verlässlich scheitert.
            return false
        }
    }
}
