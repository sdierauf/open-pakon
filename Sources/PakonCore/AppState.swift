import Foundation
import Observation
#if canImport(OSLog)
import OSLog
#endif
import PakonProto
import PakonScan
import PakonImage
import PakonSidecar

public enum AppSpace: String, CaseIterable, Identifiable, Sendable {
    case home
    case scan
    case frames
    case adjust
    case export
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Home"
        case .scan: return "Scan"
        case .frames: return "Frames"
        case .adjust: return "Adjust"
        case .export: return "Export"
        case .settings: return "Settings"
        }
    }
}

public struct RecentFileItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL
    public let name: String
    public let modified: Date
    public let sizeBytes: Int64
    public let isPlanarFolder: Bool
    public var subtitle: String?
    public var filmBadge: String?
    public var frameCount: Int?
    public var contactSheetURL: URL?
    public var containerURL: URL?
    public var exportedFormats: [String]
    public var exportedOrderURL: URL?
    public var exportedFrameCount: Int?

    public var rollSource: RollSource {
        isPlanarFolder ? .planarFolder(url) : .rawFile(url)
    }

    public init(
        id: String,
        url: URL,
        name: String,
        modified: Date,
        sizeBytes: Int64,
        isPlanarFolder: Bool,
        subtitle: String? = nil,
        filmBadge: String? = nil,
        frameCount: Int? = nil,
        contactSheetURL: URL? = nil,
        containerURL: URL? = nil,
        exportedFormats: [String] = [],
        exportedOrderURL: URL? = nil,
        exportedFrameCount: Int? = nil
    ) {
        self.id = id
        self.url = url
        self.name = name
        self.modified = modified
        self.sizeBytes = sizeBytes
        self.isPlanarFolder = isPlanarFolder
        self.subtitle = subtitle
        self.filmBadge = filmBadge
        self.frameCount = frameCount
        self.contactSheetURL = contactSheetURL
        self.containerURL = containerURL
        self.exportedFormats = exportedFormats
        self.exportedOrderURL = exportedOrderURL
        self.exportedFrameCount = exportedFrameCount
    }
}

public enum RollOpenResult: Equatable, Sendable {
    case openedRaw(URL)
    case openedPlanar(URL)
    case needsChoice(folder: URL, raws: [URL])
    case unsupported(URL)
}

public struct ExportOrderInfo: Equatable, Sendable {
    public let contactSheetURL: URL?
    public let frameCount: Int?
    public let formats: [String]

    public init(contactSheetURL: URL? = nil, frameCount: Int? = nil, formats: [String] = []) {
        self.contactSheetURL = contactSheetURL
        self.frameCount = frameCount
        self.formats = formats
    }
}

public struct EepromArchiveSummary: Equatable, Identifiable, Sendable {
    public let id: String
    public let dir: URL
    public let name: String
    public let decodable: Bool
    public let modelName: String
    public let serial: UInt32

    public init(dir: URL, decodable: Bool, modelName: String, serial: UInt32) {
        self.id = dir.path
        self.dir = dir
        self.name = dir.lastPathComponent
        self.decodable = decodable
        self.modelName = modelName
        self.serial = serial
    }
}

@MainActor
@Observable
public final class AppState {
    public var space: AppSpace = .home {
        didSet {
            if oldValue != space {
                AppLogger.shared.info("space -> \(space.rawValue)", category: "ui")
            }
        }
    }
    public var settings: AppSettings
    public var activeTheme: AppTheme
    public private(set) var workDirExists: Bool = true
    public var recentRaws: [RecentFileItem] = []
    public var recentOrders: [RecentFileItem] = []
    public var calCacheBytes: Int64 = 0
    public var lastCompletedScanURL: URL? = nil
    public var completedScanNotice: URL? = nil
    public var isQuittingHardwareTeardown: Bool = false
    public var showShortcutsSheet: Bool = false
    public var isEditingText: Bool = false
    public private(set) var eepromSummaries: [EepromArchiveSummary] = []
    public private(set) var metalDeviceName: String = "Detecting..."

    public let paths: AppPaths
    public let settingsStore: SettingsStore
    public let settingsController: SettingsController
    private let configureSharedLogger: Bool
    public let scanner: ScannerManager
    public let roll: RollManager
    @ObservationIgnored public var didBootstrap: Bool = false

    private let workQueue = DispatchQueue(label: "pakon.app.work", qos: .utility)
    private let diagnosticsQueue = DispatchQueue(label: "pakon.app.diagnostics", qos: .background)
    @ObservationIgnored private var lastListedWorkDir: URL?
    @ObservationIgnored private var lastListedExportDir: URL?
    @ObservationIgnored private var lastWorkDirScanAt: Date?
    @ObservationIgnored private var workDirScanInFlight: Bool = false
    @ObservationIgnored internal private(set) var workDirScanCount: Int = 0
    @ObservationIgnored private var workDirListingGen: UInt64 = 0
    @ObservationIgnored private var eepromSummaryGen: UInt64 = 0

    #if canImport(OSLog)
    @available(macOS 12.0, *)
    nonisolated private static let signposter = OSSignposter(subsystem: "com.openpakon.app", category: "startup")
    #endif

    public init(
        paths: AppPaths = .live(),
        configureSharedLogger: Bool = true,
        transport: ScannerTransport = LiveUSBTransport.fromEnvironment(),
        audioCuePlayer: AudioCuePlaying = NoopAudioCuePlayer()
    ) {
        self.paths = paths
        self.paths.ensureDirectories()
        let store = SettingsStore(paths: paths)
        self.settingsStore = store
        let controller = SettingsController(store: store)
        self.settingsController = controller
        let loaded = controller.settings
        self.settings = loaded
        self.activeTheme = loaded.appTheme
        self.configureSharedLogger = configureSharedLogger

        if configureSharedLogger {
            AppLogger.shared.configure(logFileURL: paths.logFileURL, level: loaded.parsedLogLevel)
            Self.syncScanLogger(level: loaded.parsedLogLevel)
        }

        self.scanner = ScannerManager(
            paths: paths,
            transport: transport,
            initialFilm: loaded.filmKind,
            initialIr: loaded.lastIce,
            audioCuePlayer: audioCuePlayer,
            audioCuesEnabledProvider: { controller.settings.audioCuesEnabled },
            workDirProvider: { controller.settings.resolvedWorkDir },
            onFirmwareLoadRecorded: { rec in
                controller.appendFirmwareLoad(rec)
            },
            loadArchivesSynchronously: false
        )
        self.roll = RollManager(paths: paths, settingsStore: store, settingsController: controller)

        controller.onSettingsSaved = { [weak self] saved in
            guard let self else { return }
            if self.settings != saved {
                self.settings = saved
            }
            if self.activeTheme != saved.appTheme {
                self.activeTheme = saved.appTheme
            }
            if self.configureSharedLogger {
                Self.syncScanLogger(level: saved.parsedLogLevel)
            }
        }

        // Pre-decode EEPROM archive summaries off the main thread whenever archives change
        self.scanner.onEepromArchivesChanged = { [weak self] dirs in
            self?.refreshEepromSummariesAsync(for: dirs)
        }
        if !self.scanner.eepromArchives.isEmpty {
            self.refreshEepromSummariesAsync(for: self.scanner.eepromArchives)
        }

        self.roll.workDirProvider = { [weak self] in
            guard let self else { return store.loadSettings().resolvedWorkDir }
            return self.settings.resolvedWorkDir
        }
        self.roll.onExportComplete = { [weak self] in
            self?.refreshWorkDirListingsAsync()
        }

        #if canImport(OSLog)
        let bootstrapState: OSSignpostIntervalState?
        if #available(macOS 12.0, *) {
            bootstrapState = Self.signposter.beginInterval("ColdLaunchBootstrap")
        } else {
            bootstrapState = nil
        }
        defer {
            if #available(macOS 12.0, *), let bootstrapState {
                Self.signposter.endInterval("ColdLaunchBootstrap", bootstrapState)
            }
        }
        #endif
        logStartupDiagnosticsAsync()
        refreshWorkDirListingsAsync()
    }

    private static func syncScanLogger(level: LogLevel) {
        AppLogger.shared.setLevel(level)
        ScanLogger.setSink { msg in
            AppLogger.shared.debug(msg, category: "scan")
        }
        let scanLevel: UInt8
        switch level {
        case .debug: scanLevel = 2
        case .info: scanLevel = 1
        case .warn, .error: scanLevel = 0
        }
        ScanLogger.setDebugLevel(scanLevel)
    }

    private func logStartupDiagnosticsAsync() {
        let paths = self.paths
        let workDir = self.settings.resolvedWorkDir
        let logLevelName = self.settings.parsedLogLevel.name
        diagnosticsQueue.async { [weak self] in
            #if canImport(OSLog)
            let diagState: OSSignpostIntervalState?
            if #available(macOS 12.0, *) {
                diagState = Self.signposter.beginInterval("StartupDiagnostics")
            } else {
                diagState = nil
            }
            defer {
                if #available(macOS 12.0, *), let diagState {
                    Self.signposter.endInterval("StartupDiagnostics", diagState)
                }
            }
            #endif
            let fm = FileManager.default
            let pi = ProcessInfo.processInfo
            let metalName = MetalEngine.shared?.device.name ?? "CPU fallback (Metal unavailable)"
            let ldrExists = fm.fileExists(atPath: paths.firmwareURL("PknLdr.hex").path)
            let mainExists = fm.fileExists(atPath: paths.firmwareURL("Pakon7.hex").path)
            let archives = RollEnv.archives(in: paths.eepromDir).count
            AppLogger.shared.info(
                "startup pid=\(pi.processIdentifier) macOS=\"\(pi.operatingSystemVersionString)\" logLevel=\(logLevelName)",
                category: "app"
            )
            AppLogger.shared.info(
                "paths resourceRoot=\(paths.resourceRoot.path) workDir=\(workDir.path) eepromDir=\(paths.eepromDir.path) (\(archives) archive(s)) tempDir=\(paths.tempDir.path) log=\(paths.logFileURL.path)",
                category: "app"
            )
            AppLogger.shared.info(
                "capabilities metal=\"\(metalName)\" firmwareHex=(PknLdr:\(ldrExists), Pakon7:\(mainExists))",
                category: "app"
            )
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.metalDeviceName != metalName {
                    self.metalDeviceName = metalName
                }
            }
        }
    }

    private func refreshEepromSummariesAsync(for dirs: [URL]) {
        eepromSummaryGen &+= 1
        let gen = eepromSummaryGen
        if dirs.isEmpty {
            if !eepromSummaries.isEmpty {
                eepromSummaries = []
            }
            return
        }
        workQueue.async { [weak self] in
            let summaries: [EepromArchiveSummary] = dirs.map { dir in
                let eep = EepromLayout.decode(EepromLayout.loadDir(dir))
                return EepromArchiveSummary(
                    dir: dir,
                    decodable: eep.decodable,
                    modelName: eep.modelName,
                    serial: eep.serial
                )
            }
            Task { @MainActor [weak self] in
                guard let self, self.eepromSummaryGen == gen else { return }
                if self.eepromSummaries != summaries {
                    self.eepromSummaries = summaries
                }
            }
        }
    }

    public func saveSettings() {
        saveSettings(refreshWorkDir: true)
    }

    private func saveSettings(refreshWorkDir: Bool) {
        settingsController.replace(settings, persist: true)
        AppLogger.shared.info("settings saved (workDir=\(settings.resolvedWorkDir.path) exportDir=\(settings.resolvedExportDir.path) logLevel=\(settings.parsedLogLevel.name))", category: "app")
        guard refreshWorkDir else { return }
        let nextWorkDir = settings.resolvedWorkDir.standardizedFileURL
        let nextExportDir = settings.resolvedExportDir.standardizedFileURL
        if lastListedWorkDir != nextWorkDir || lastListedExportDir != nextExportDir {
            refreshWorkDirListingsAsync()
        }
    }

    public func setTheme(_ theme: AppTheme) {
        activeTheme = theme
        settings.theme = theme.rawValue
        saveSettings(refreshWorkDir: false)
    }

    public func setWorkDir(_ url: URL) {
        settings.workDir = url.standardizedFileURL.path
        saveSettings(refreshWorkDir: false)
        refreshWorkDirListingsAsync()
    }

    public func setExportDir(_ url: URL?) {
        if let url, url.standardizedFileURL != settings.resolvedWorkDir.standardizedFileURL {
            settings.exportDir = url.standardizedFileURL.path
        } else {
            settings.exportDir = nil
        }
        saveSettings()
    }

    public var activeRollURL: URL? {
        roll.openedURL
    }

    public var activeRollIsPlanar: Bool {
        roll.isPlanarRoll
    }

    public var activeRollName: String? {
        roll.rollSource?.displayName(in: settings.resolvedWorkDir)
    }

    public var activeRollBadge: String {
        let filmLabel = roll.film.shortBadge
        let ovrFilm = roll.dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let dxName = !ovrFilm.isEmpty
            ? ovrFilm
            : (roll.meta?.dx?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        return dxName.isEmpty ? filmLabel : "\(filmLabel) · \(dxName)"
    }

    public var rollBusyTitle: String {
        roll.activityPhase.defaultTitle
    }

    public var commandMenuState: CommandMenuState {
        commandMenuState(isEditingText: isEditingText)
    }

    public func commandMenuState(isEditingText: Bool) -> CommandMenuState {
        let def = FrameEdit()
        let hasSelectedEditsToReset = roll.selectedFrameIndices.contains { idx in
            idx < roll.frameEdits.count && roll.frameEdits[idx] != def
        }
        let canAutoGradeRoll = !roll.autoGrade.isAutoGrading
            && !roll.isBusy
            && roll.hasPreviewer
            && !roll.boxes.isEmpty
        return CommandMenuState(
            space: space,
            isEditingText: isEditingText,
            isBusy: roll.isBusy,
            canUndoFrames: roll.canUndoFrames,
            canRedoFrames: roll.canRedoFrames,
            canUndoAdjust: roll.canUndoAdjust,
            canRedoAdjust: roll.canRedoAdjust,
            canAutoGradeRoll: canAutoGradeRoll,
            hasBoxes: !roll.boxes.isEmpty,
            hasSelectedFrames: !roll.selectedFrameIndices.isEmpty,
            hasFrameEdits: !roll.frameEdits.isEmpty,
            hasSelectedEditsToReset: hasSelectedEditsToReset,
            hasCopiedGrade: roll.hasCopiedGrade,
            hasOpenedRoll: roll.rollSource != nil
        )
    }

    nonisolated private static func isSkippableWorkSubdir(_ url: URL) -> Bool {
        WorkDirPaths.isSkippableWorkSubdir(url)
    }

    nonisolated static func nestedRollFolder(for rawURL: URL, in workDir: URL) -> URL? {
        WorkDirPaths.nestedRollFolder(for: rawURL, in: workDir)
    }

    public func rollDisplayName(for url: URL, isPlanar: Bool = false) -> String {
        let source: RollSource = isPlanar ? .planarFolder(url) : .rawFile(url)
        return source.displayName(in: settings.resolvedWorkDir)
    }

    /// Inspects a candidate export order directory and returns metadata if it contains
    /// `contact_sheet.jpg` or at least one recognized export format subfolder.
    nonisolated public static func inspectExportOrder(_ url: URL) -> ExportOrderInfo? {
        WorkDirIndexStore.inspectExportOrder(url)
    }

    /// Returns `true` when `url` is a non-hidden export order directory containing
    /// `contact_sheet.jpg` or any export format subfolder.
    nonisolated public static func isExportOrderDirectory(_ url: URL) -> Bool {
        WorkDirIndexStore.isExportOrderDirectory(url)
    }

    public func refreshWorkDirListings() {
        workDirListingGen &+= 1
        let loadedSettings = settingsController.settings
        let workDir = loadedSettings.resolvedWorkDir
        let exportDir = loadedSettings.resolvedExportDir
        lastListedWorkDir = workDir.standardizedFileURL
        lastListedExportDir = exportDir.standardizedFileURL
        workDirScanInFlight = false
        workDirScanCount &+= 1
        let snap = WorkDirIndexStore.scan(
            workDir: workDir,
            exportDir: exportDir,
            calCacheDir: paths.calCacheDir,
            eepromDir: paths.eepromDir,
            resourceRoot: paths.resourceRoot,
            sidecarStore: roll.sidecarStore
        )
        lastWorkDirScanAt = Date()
        workDirExists = snap.workDirExists
        recentRaws = snap.recentRaws
        recentOrders = snap.recentOrders
        calCacheBytes = snap.calCacheBytes
    }

    public func refreshWorkDirListingsAsync(force: Bool = true) {
        let loadedSettings = settingsController.settings
        let workDir = loadedSettings.resolvedWorkDir
        let exportDir = loadedSettings.resolvedExportDir
        let workStd = workDir.standardizedFileURL
        let exportStd = exportDir.standardizedFileURL
        let sameDirs = (lastListedWorkDir == workStd && lastListedExportDir == exportStd)
        if !force && sameDirs {
            if workDirScanInFlight {
                return
            }
            if let last = lastWorkDirScanAt, Date().timeIntervalSince(last) < 1.0 {
                return
            }
        }
        workDirListingGen &+= 1
        let gen = workDirListingGen
        let calCacheDir = paths.calCacheDir
        let eepromDir = paths.eepromDir
        let resourceRoot = paths.resourceRoot
        let sidecarStore = roll.sidecarStore
        lastListedWorkDir = workStd
        lastListedExportDir = exportStd
        workDirScanInFlight = true
        workDirScanCount &+= 1
        workQueue.async { [weak self] in
            let snap = WorkDirIndexStore.scan(
                workDir: workDir,
                exportDir: exportDir,
                calCacheDir: calCacheDir,
                eepromDir: eepromDir,
                resourceRoot: resourceRoot,
                sidecarStore: sidecarStore
            )
            Task { @MainActor [weak self] in
                guard let self, self.workDirListingGen == gen else { return }
                self.workDirScanInFlight = false
                self.lastWorkDirScanAt = Date()
                if self.workDirExists != snap.workDirExists {
                    self.workDirExists = snap.workDirExists
                }
                if self.recentRaws != snap.recentRaws {
                    self.recentRaws = snap.recentRaws
                }
                if self.recentOrders != snap.recentOrders {
                    self.recentOrders = snap.recentOrders
                }
                if self.calCacheBytes != snap.calCacheBytes {
                    self.calCacheBytes = snap.calCacheBytes
                }
            }
        }
    }

    public func clearCalCache() {
        let removed = WorkDirIndexStore.removeCalCacheFiles(calCacheDir: paths.calCacheDir, eepromDir: paths.eepromDir)
        AppLogger.shared.info("cleared calibration cache (\(removed) file(s))", category: "app")
        refreshWorkDirListings()
    }

    public func clearCalCacheAsync() {
        let calCacheDir = paths.calCacheDir
        let eepromDir = paths.eepromDir
        workQueue.async { [weak self] in
            let removed = WorkDirIndexStore.removeCalCacheFiles(calCacheDir: calCacheDir, eepromDir: eepromDir)
            AppLogger.shared.info("cleared calibration cache (\(removed) file(s))", category: "app")
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.scanner.refreshCalibrationStatus()
                self.refreshWorkDirListingsAsync()
            }
        }
    }

    public func openRawAndProcess(_ url: URL, startPrescan: Bool = true) {
        AppLogger.shared.info("opening raw file \(url.path)", category: "ui")
        lastCompletedScanURL = nil
        completedScanNotice = nil
        roll.openRaw(url)
        space = .frames
        if startPrescan {
            roll.runPrescan()
        }
    }

    @discardableResult
    public func openRollOrFolder(_ url: URL, startPrescan: Bool = true) -> RollOpenResult {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return .unsupported(url)
        }
        if isDir.boolValue {
            if !PlanarFolder.planarFiles(in: url).isEmpty {
                openPlanarAndProcess(url, startPrescan: startPrescan)
                return roll.rollSource == .planarFolder(url) ? .openedPlanar(url) : .unsupported(url)
            }
            let raws = WorkDirIndexStore.directNonPlanarRawFiles(in: url)
            if raws.count == 1, let only = raws.first {
                openRawAndProcess(only, startPrescan: startPrescan)
                return .openedRaw(only)
            }
            if raws.count > 1 {
                return .needsChoice(folder: url, raws: raws)
            }
            return .unsupported(url)
        }
        if url.pathExtension.lowercased() == "raw" && !PlanarFolder.isPlanar(url) {
            openRawAndProcess(url, startPrescan: startPrescan)
            return .openedRaw(url)
        }
        return .unsupported(url)
    }

    public func openPlanarAndProcess(_ dir: URL, startPrescan: Bool = true) {
        AppLogger.shared.info("opening planar folder \(dir.path)", category: "ui")
        lastCompletedScanURL = nil
        completedScanNotice = nil
        roll.openPlanarFolder(dir)
        guard roll.rollSource == .planarFolder(dir) else { return }
        space = .frames
        if startPrescan {
            roll.runPrescan()
        }
    }

    public func closeActiveRoll() {
        guard !roll.export.isExporting, !roll.isBusy else { return }
        roll.closeRoll()
        if space == .adjust || space == .export || space == .frames {
            space = .home
        }
    }

    /// Handles post-scan routing without hijacking active work or aborting exports:
    /// opens immediately only when actively waiting on `.scan` with `batchScanStayInScan == false`
    /// and no loaded roll/export in flight.
    public func completeScan(_ url: URL) {
        refreshWorkDirListingsAsync()
        let shouldStayNonInterrupting =
            settingsController.settings.batchScanStayInScan
            || space != .scan
            || roll.export.isExporting
            || roll.meta != nil
        if shouldStayNonInterrupting {
            lastCompletedScanURL = url
            completedScanNotice = url
            AppLogger.shared.info("scan complete (non-interrupting): \(url.lastPathComponent)", category: "ui")
        } else {
            lastCompletedScanURL = nil
            completedScanNotice = nil
            openRawAndProcess(url)
        }
    }

    public func dismissCompletedScanNotice() {
        completedScanNotice = nil
    }

    public func isSpaceBusy(_ s: AppSpace) -> Bool {
        switch s {
        case .scan: return scanner.hasActiveHardwareOperation
        case .frames: return roll.activityPhase.targetSpace == .frames
        case .adjust: return roll.activityPhase.targetSpace == .adjust || roll.autoGrade.isAutoGrading
        case .export: return roll.export.isExporting
        default: return false
        }
    }

    public func isSpaceAvailable(_ s: AppSpace) -> Bool {
        switch s {
        case .home, .scan, .frames, .settings:
            return true
        case .adjust, .export:
            return roll.meta != nil && !roll.boxes.isEmpty
        }
    }
}
