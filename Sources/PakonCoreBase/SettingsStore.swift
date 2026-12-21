import Foundation
import PakonProto
import PakonImageCore
import PakonImageAutoGrade

public enum AppTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case kodak = "kodak"
    case fuji = "fuji"
    case noritsu = "noritsu"
    case windowsXP = "windows_xp"
    case ilford = "ilford"
    case cinestill = "cinestill"

    public static let defaultTheme: AppTheme = .kodak

    public init(storedValue: String) {
        if let exact = AppTheme(rawValue: storedValue) {
            self = exact
            return
        }
        switch storedValue {
        case "kodak_paper": self = .kodak
        case "neutral_lab": self = .fuji
        case "darkroom_slate": self = .ilford
        case "safelight_red": self = .cinestill
        case "cyanotype": self = .noritsu
        default: self = .kodak
        }
    }

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .kodak: return "Kodak"
        case .fuji: return "Fuji"
        case .noritsu: return "Noritsu"
        case .windowsXP: return "Windows XP"
        case .ilford: return "Ilford"
        case .cinestill: return "CineStill"
        }
    }

    public var subtitle: String {
        switch self {
        case .kodak: return "Warm proof paper"
        case .fuji: return "Frontier lab green"
        case .noritsu: return "QSS dark console"
        case .windowsXP: return "Luna PSI classic"
        case .ilford: return "HP5+ silver darkroom"
        case .cinestill: return "800T halation night"
        }
    }

    public var isDark: Bool {
        switch self {
        case .kodak, .fuji, .windowsXP:
            return false
        case .noritsu, .ilford, .cinestill:
            return true
        }
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public var workDir: String
    public var exportDir: String?
    public var lastFilm: String
    public var lastFormat: String
    public var lastEngine: String
    public var lastBase: Int
    public var lastIce: Bool
    public var lastExportFormats: [String]
    public var rawBorders: Bool
    public var colourLock: Bool
    public var logLevel: String
    public var jpegQuality: Int
    public var audioCuesEnabled: Bool
    public var batchScanStayInScan: Bool
    public var theme: String
    public var autoGradeFlavor: String
    public var autoGradeMoodMode: String
    public var autoGradeBWGrade: String
    public var autoGradeUseVision: Bool
    public var autoGradeUseLabDirector: Bool
    public var autoGradeEnableLabLookDNA: Bool
    public var autoGradePersonalTasteEnabled: Bool

    public init(
        workDir: String = "",
        exportDir: String? = nil,
        lastFilm: String = "c41",
        lastFormat: String = "full",
        lastEngine: String = "psi3",
        lastBase: Int = 16,
        lastIce: Bool = true,
        lastExportFormats: [String] = ["jpeg", "contact"],
        rawBorders: Bool = false,
        colourLock: Bool = false,
        logLevel: String = "info",
        jpegQuality: Int = 95,
        audioCuesEnabled: Bool = true,
        batchScanStayInScan: Bool = false,
        theme: String = AppTheme.defaultTheme.rawValue,
        autoGradeFlavor: String = AutoGrade.Flavor.pakon.rawValue,
        autoGradeMoodMode: String = AutoGrade.MoodMode.natural.rawValue,
        autoGradeBWGrade: String = BWGrade.classic25.rawValue,
        autoGradeUseVision: Bool = true,
        autoGradeUseLabDirector: Bool = true,
        autoGradeEnableLabLookDNA: Bool = false,
        autoGradePersonalTasteEnabled: Bool = true
    ) {
        self.workDir = workDir
        self.exportDir = exportDir
        self.lastFilm = lastFilm
        self.lastFormat = lastFormat
        self.lastEngine = lastEngine
        self.lastBase = lastBase
        self.lastIce = lastIce
        self.lastExportFormats = lastExportFormats
        self.rawBorders = rawBorders
        self.colourLock = colourLock
        self.logLevel = logLevel
        self.jpegQuality = jpegQuality
        self.audioCuesEnabled = audioCuesEnabled
        self.batchScanStayInScan = batchScanStayInScan
        self.theme = theme
        self.autoGradeFlavor = autoGradeFlavor
        self.autoGradeMoodMode = autoGradeMoodMode
        self.autoGradeBWGrade = autoGradeBWGrade
        self.autoGradeUseVision = autoGradeUseVision
        self.autoGradeUseLabDirector = autoGradeUseLabDirector
        self.autoGradeEnableLabLookDNA = autoGradeEnableLabLookDNA
        self.autoGradePersonalTasteEnabled = autoGradePersonalTasteEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workDir = try c.decodeIfPresent(String.self, forKey: .workDir) ?? ""
        self.exportDir = try c.decodeIfPresent(String.self, forKey: .exportDir)
        self.lastFilm = try c.decodeIfPresent(String.self, forKey: .lastFilm) ?? "c41"
        self.lastFormat = try c.decodeIfPresent(String.self, forKey: .lastFormat) ?? "full"
        self.lastEngine = try c.decodeIfPresent(String.self, forKey: .lastEngine) ?? "psi3"
        self.lastBase = try c.decodeIfPresent(Int.self, forKey: .lastBase) ?? 16
        self.lastIce = try c.decodeIfPresent(Bool.self, forKey: .lastIce) ?? true
        self.lastExportFormats = try c.decodeIfPresent([String].self, forKey: .lastExportFormats) ?? ["jpeg", "contact"]
        self.rawBorders = try c.decodeIfPresent(Bool.self, forKey: .rawBorders) ?? false
        self.colourLock = try c.decodeIfPresent(Bool.self, forKey: .colourLock) ?? false
        self.logLevel = try c.decodeIfPresent(String.self, forKey: .logLevel) ?? "info"
        self.jpegQuality = try c.decodeIfPresent(Int.self, forKey: .jpegQuality) ?? 95
        self.audioCuesEnabled = try c.decodeIfPresent(Bool.self, forKey: .audioCuesEnabled) ?? true
        self.batchScanStayInScan = try c.decodeIfPresent(Bool.self, forKey: .batchScanStayInScan) ?? false
        self.theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? AppTheme.defaultTheme.rawValue
        self.autoGradeFlavor = try c.decodeIfPresent(String.self, forKey: .autoGradeFlavor) ?? AutoGrade.Flavor.pakon.rawValue
        self.autoGradeMoodMode = try c.decodeIfPresent(String.self, forKey: .autoGradeMoodMode) ?? AutoGrade.MoodMode.natural.rawValue
        self.autoGradeBWGrade = try c.decodeIfPresent(String.self, forKey: .autoGradeBWGrade) ?? BWGrade.classic25.rawValue
        self.autoGradeUseVision = try c.decodeIfPresent(Bool.self, forKey: .autoGradeUseVision) ?? true
        self.autoGradeUseLabDirector = try c.decodeIfPresent(Bool.self, forKey: .autoGradeUseLabDirector) ?? true
        self.autoGradeEnableLabLookDNA = try c.decodeIfPresent(Bool.self, forKey: .autoGradeEnableLabLookDNA) ?? false
        self.autoGradePersonalTasteEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoGradePersonalTasteEnabled) ?? true
    }

    public var resolvedAutoGradeFlavor: AutoGrade.Flavor {
        AutoGrade.Flavor.fromStored(autoGradeFlavor)
    }

    public var resolvedAutoGradeMoodMode: AutoGrade.MoodMode {
        AutoGrade.MoodMode.fromStored(autoGradeMoodMode)
    }

    public var resolvedAutoGradeBWGrade: BWGrade {
        BWGrade.fromStored(autoGradeBWGrade)
    }

    private static func resolvePath(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return (trimmed as NSString).expandingTildeInPath
    }

    public var resolvedWorkDir: URL {
        if let path = Self.resolvePath(workDir) {
            return URL(fileURLWithPath: path)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("pakon")
    }

    public var resolvedExportDir: URL {
        if let path = Self.resolvePath(exportDir) {
            return URL(fileURLWithPath: path)
        }
        return resolvedWorkDir
    }

    public var hasCustomExportDir: Bool {
        guard let path = Self.resolvePath(exportDir) else { return false }
        return URL(fileURLWithPath: path).standardizedFileURL != resolvedWorkDir.standardizedFileURL
    }

    public var filmKind: FilmKind {
        FilmKind(name: lastFilm) ?? .c41
    }

    public var frameFormat: FrameFormat {
        FrameFormat(rawValue: lastFormat) ?? .full
    }

    public var colorEngine: ColorEngineKind {
        ColorEngineKind(rawValue: lastEngine) ?? .psi3
    }

    public var exportFormatSet: Set<ExportFormat> {
        let s = Set(lastExportFormats.compactMap(ExportFormat.init(rawValue:)))
        return s.isEmpty ? [.jpeg] : s
    }

    public var effectiveBase: UInt32 {
        16
    }

    public var parsedLogLevel: LogLevel {
        LogLevel(name: logLevel) ?? .info
    }

    public var appTheme: AppTheme {
        AppTheme(storedValue: theme)
    }
}

public struct FirmwareLoadRecord: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var scannerModel: String?
    public var serial: UInt32?
    public var source: String
    public var kind: String // "hex" or "pakfw"
    public var sha256: String

    public init(timestamp: Date = Date(), scannerModel: String? = nil, serial: UInt32? = nil, source: String, kind: String, sha256: String) {
        self.timestamp = timestamp
        self.scannerModel = scannerModel
        self.serial = serial
        self.source = source
        self.kind = kind
        self.sha256 = sha256
    }
}

public final class SettingsStore: @unchecked Sendable {
    public let paths: AppPaths
    private let fm: FileManager
    private let lock = NSLock()

    public init(paths: AppPaths = .live(), fileManager: FileManager = .default) {
        self.paths = paths
        self.fm = fileManager
    }

    public func loadSettings() -> AppSettings {
        lock.lock()
        defer { lock.unlock() }
        return loadSettingsUnlocked()
    }

    private func loadSettingsUnlocked() -> AppSettings {
        guard let data = try? Data(contentsOf: paths.settingsURL),
              var s = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            var def = AppSettings()
            def.workDir = paths.defaultWorkDir.path
            return def
        }
        if s.workDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            s.workDir = paths.defaultWorkDir.path
        }
        s.lastBase = 16
        return s
    }

    public func saveSettings(_ settings: AppSettings) throws {
        lock.lock()
        defer { lock.unlock() }
        try fm.createDirectory(at: paths.settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(settings)
        try data.write(to: paths.settingsURL, options: .atomic)
    }

    public func loadFirmwareHistory() -> [FirmwareLoadRecord] {
        lock.lock()
        defer { lock.unlock() }
        return loadFirmwareHistoryUnlocked()
    }

    private func loadFirmwareHistoryUnlocked() -> [FirmwareLoadRecord] {
        guard let data = try? Data(contentsOf: paths.firmwareLoadsURL) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([FirmwareLoadRecord].self, from: data)) ?? []
    }

    public func appendFirmwareLoad(_ rec: FirmwareLoadRecord) throws {
        lock.lock()
        defer { lock.unlock() }
        var list = loadFirmwareHistoryUnlocked()
        list.insert(rec, at: 0)
        if list.count > 50 { list.removeLast(list.count - 50) }
        try fm.createDirectory(at: paths.firmwareLoadsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try enc.encode(list)
        try data.write(to: paths.firmwareLoadsURL, options: .atomic)
    }

    public func appendLog(_ message: String) {
        AppLogger.shared.info(message, category: "hw")
    }
}
