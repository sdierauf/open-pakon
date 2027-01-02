import Foundation
import Synchronization
import PakonProto
import PakonImageCore
import PakonImageContracts
import PakonCoreBase

public struct AppSettings: Codable, Equatable, Sendable {
    public var workDir: String
    public var exportDir: String?
    public var lastFilm: String
    public var lastFormat: String
    public var lastEngine: String
    public var lastPrintLut: String
    public var lastBase: Int
    public var lastIce: Bool
    public var lastExportFormats: [String]
    public var logLevel: String
    public var jpegQuality: Int
    public var audioCuesEnabled: Bool
    public var batchScanStayInScan: Bool
    public var theme: String
    public var autoGradeMoodMode: String
    public var autoGradeBWGrade: String
    public var autoGradeUseVision: Bool
    public var autoGradeUseLabDirector: Bool
    public var autoGradePersonalTasteEnabled: Bool
    public var autoOrientOnAdjust: Bool
    public var autoGradeFrontierProDITone: Bool

    public init(
        workDir: String = "",
        exportDir: String? = nil,
        lastFilm: String = "c41",
        lastFormat: String = "full",
        lastEngine: String = "psi3",
        lastPrintLut: String = PrintLutKind.modern.rawValue,
        lastBase: Int = 16,
        lastIce: Bool = true,
        lastExportFormats: [String] = ["jpeg", "contact"],
        logLevel: String = "info",
        jpegQuality: Int = 95,
        audioCuesEnabled: Bool = true,
        batchScanStayInScan: Bool = false,
        theme: String = AppTheme.defaultTheme.rawValue,
        autoGradeMoodMode: String = AutoGrade.MoodMode.natural.rawValue,
        autoGradeBWGrade: String = BWGrade.classic25.rawValue,
        autoGradeUseVision: Bool = true,
        autoGradeUseLabDirector: Bool = true,
        autoGradePersonalTasteEnabled: Bool = true,
        autoOrientOnAdjust: Bool = true,
        autoGradeFrontierProDITone: Bool = true
    ) {
        self.workDir = workDir
        self.exportDir = exportDir
        self.lastFilm = lastFilm
        self.lastFormat = lastFormat
        self.lastEngine = lastEngine
        self.lastPrintLut = lastPrintLut
        self.lastBase = lastBase
        self.lastIce = lastIce
        self.lastExportFormats = lastExportFormats
        self.logLevel = logLevel
        self.jpegQuality = jpegQuality
        self.audioCuesEnabled = audioCuesEnabled
        self.batchScanStayInScan = batchScanStayInScan
        self.theme = theme
        self.autoGradeMoodMode = autoGradeMoodMode
        self.autoGradeBWGrade = autoGradeBWGrade
        self.autoGradeUseVision = autoGradeUseVision
        self.autoGradeUseLabDirector = autoGradeUseLabDirector
        self.autoGradePersonalTasteEnabled = autoGradePersonalTasteEnabled
        self.autoOrientOnAdjust = autoOrientOnAdjust
        self.autoGradeFrontierProDITone = autoGradeFrontierProDITone
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.workDir = try c.decodeIfPresent(String.self, forKey: .workDir) ?? ""
        self.exportDir = try c.decodeIfPresent(String.self, forKey: .exportDir)
        self.lastFilm = try c.decodeIfPresent(String.self, forKey: .lastFilm) ?? "c41"
        self.lastFormat = try c.decodeIfPresent(String.self, forKey: .lastFormat) ?? "full"
        self.lastEngine = try c.decodeIfPresent(String.self, forKey: .lastEngine) ?? "psi3"
        self.lastPrintLut = try c.decodeIfPresent(String.self, forKey: .lastPrintLut) ?? PrintLutKind.modern.rawValue
        self.lastBase = try c.decodeIfPresent(Int.self, forKey: .lastBase) ?? 16
        self.lastIce = try c.decodeIfPresent(Bool.self, forKey: .lastIce) ?? true
        self.lastExportFormats = try c.decodeIfPresent([String].self, forKey: .lastExportFormats) ?? ["jpeg", "contact"]
        self.logLevel = try c.decodeIfPresent(String.self, forKey: .logLevel) ?? "info"
        self.jpegQuality = try c.decodeIfPresent(Int.self, forKey: .jpegQuality) ?? 95
        self.audioCuesEnabled = try c.decodeIfPresent(Bool.self, forKey: .audioCuesEnabled) ?? true
        self.batchScanStayInScan = try c.decodeIfPresent(Bool.self, forKey: .batchScanStayInScan) ?? false
        self.theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? AppTheme.defaultTheme.rawValue
        self.autoGradeMoodMode = try c.decodeIfPresent(String.self, forKey: .autoGradeMoodMode) ?? AutoGrade.MoodMode.natural.rawValue
        self.autoGradeBWGrade = try c.decodeIfPresent(String.self, forKey: .autoGradeBWGrade) ?? BWGrade.classic25.rawValue
        self.autoGradeUseVision = try c.decodeIfPresent(Bool.self, forKey: .autoGradeUseVision) ?? true
        self.autoGradeUseLabDirector = try c.decodeIfPresent(Bool.self, forKey: .autoGradeUseLabDirector) ?? true
        self.autoGradePersonalTasteEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoGradePersonalTasteEnabled) ?? true
        self.autoOrientOnAdjust = try c.decodeIfPresent(Bool.self, forKey: .autoOrientOnAdjust) ?? true
        self.autoGradeFrontierProDITone = try c.decodeIfPresent(Bool.self, forKey: .autoGradeFrontierProDITone) ?? true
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

    public var printLut: PrintLutKind {
        PrintLutKind(rawValue: lastPrintLut) ?? .modern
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

public final class SettingsStore: Sendable {
    public let paths: AppPaths
    private let fm: Mutex<FileManager>

    public init(paths: AppPaths = .live(), fileManager: sending FileManager = FileManager()) {
        self.paths = paths
        self.fm = Mutex(fileManager)
    }

    public func loadSettings() -> AppSettings {
        fm.withLock { _ in
            loadSettingsUnlocked()
        }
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
        try fm.withLock { fm in
            try fm.createDirectory(at: paths.settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(settings)
            try AtomicFileWriter.write(data, to: paths.settingsURL, createParentDirectory: true, sync: true)
        }
    }

    public func loadFirmwareHistory() -> [FirmwareLoadRecord] {
        fm.withLock { _ in
            loadFirmwareHistoryUnlocked()
        }
    }

    private func loadFirmwareHistoryUnlocked() -> [FirmwareLoadRecord] {
        guard let data = try? Data(contentsOf: paths.firmwareLoadsURL) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode([FirmwareLoadRecord].self, from: data)) ?? []
    }

    public func appendFirmwareLoad(_ rec: FirmwareLoadRecord) throws {
        try fm.withLock { fm in
            var list = loadFirmwareHistoryUnlocked()
            list.insert(rec, at: 0)
            if list.count > 50 { list.removeLast(list.count - 50) }
            try fm.createDirectory(at: paths.firmwareLoadsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.dateEncodingStrategy = .iso8601
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try enc.encode(list)
            try AtomicFileWriter.write(data, to: paths.firmwareLoadsURL, createParentDirectory: true, sync: true)
        }
    }
}
