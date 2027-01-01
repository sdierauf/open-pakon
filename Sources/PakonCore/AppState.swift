import Foundation
import Combine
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
public final class SpaceBarState: ObservableObject {
    @Published public var space: AppSpace = .home
    @Published public var scannerPresence: ScannerPresence = .disconnected
    @Published public var scannerBusy: Bool = false
    @Published public var rollHasMeta: Bool = false
    @Published public var rollHasOpenedURL: Bool = false
    @Published public var rollHasBoxes: Bool = false
    private var isSyncingRollPhase: Bool = false
    @Published public var rollActivityPhase: RollActivityPhase = .idle {
        didSet {
            guard !isSyncingRollPhase else { return }
            isSyncingRollPhase = true
            defer { isSyncingRollPhase = false }
            let busy = rollActivityPhase.isBusy
            if rollBusy != busy {
                rollBusy = busy
            }
            if busy {
                let title = rollActivityPhase.defaultTitle
                if rollBusyTitle != title {
                    rollBusyTitle = title
                }
            }
        }
    }
    @Published public var rollBusy: Bool = false {
        didSet {
            guard !isSyncingRollPhase else { return }
            isSyncingRollPhase = true
            defer { isSyncingRollPhase = false }
            if !rollBusy {
                if rollActivityPhase != .idle {
                    rollActivityPhase = .idle
                }
            } else {
                let inferred: RollActivityPhase = rollBusyTitle.localizedCaseInsensitiveContains("preview")
                    ? .preparingPreviews
                    : .prescanning
                if rollActivityPhase != inferred {
                    rollActivityPhase = inferred
                }
            }
        }
    }
    @Published public var rollBusyTitle: String = "" {
        didSet {
            guard !isSyncingRollPhase, rollBusy else { return }
            isSyncingRollPhase = true
            defer { isSyncingRollPhase = false }
            let inferred: RollActivityPhase = rollBusyTitle.localizedCaseInsensitiveContains("preview")
                ? .preparingPreviews
                : .prescanning
            if rollActivityPhase != inferred {
                rollActivityPhase = inferred
            }
        }
    }
    @Published public var rollAutoGrading: Bool = false
    @Published public var rollExporting: Bool = false
    @Published public var activeRollURL: URL? = nil
    @Published public var activeRollName: String? = nil
    @Published public var activeRollBadge: String = ""
    @Published public var activeRollIsPlanar: Bool = false

    public init() {}

    public func isSpaceBusy(_ s: AppSpace) -> Bool {
        switch s {
        case .scan: return scannerBusy
        case .frames: return rollActivityPhase.targetSpace == .frames
        case .adjust: return rollActivityPhase.targetSpace == .adjust || rollAutoGrading
        case .export: return rollExporting
        default: return false
        }
    }

    public func isSpaceAvailable(_ s: AppSpace) -> Bool {
        switch s {
        case .home, .scan, .frames, .settings:
            return true
        case .adjust, .export:
            return rollHasMeta && rollHasBoxes
        }
    }
}

@MainActor
public final class AppState: ObservableObject {
    @Published public var space: AppSpace = .home
    @Published public var settings: AppSettings
    @Published public var activeTheme: AppTheme
    @Published public private(set) var workDirExists: Bool = true
    @Published public var recentRaws: [RecentFileItem] = []
    @Published public var recentOrders: [RecentFileItem] = []
    @Published public var calCacheBytes: Int64 = 0
    @Published public var lastCompletedScanURL: URL? = nil
    @Published public var completedScanNotice: URL? = nil
    @Published public var isQuittingHardwareTeardown: Bool = false
    @Published public var showShortcutsSheet: Bool = false
    @Published public private(set) var eepromSummaries: [EepromArchiveSummary] = []
    @Published public private(set) var metalDeviceName: String = "Detecting..."

    public let paths: AppPaths
    public let settingsStore: SettingsStore
    public let settingsController: SettingsController
    private let configureSharedLogger: Bool
    public let scanner: ScannerManager
    public let roll: RollManager
    public let spaceBarState: SpaceBarState
    public let commandMenu: CommandMenuStore
    public var didBootstrap: Bool = false

    private var cancellables: Set<AnyCancellable> = []
    private let workQueue = DispatchQueue(label: "pakon.app.work", qos: .utility)
    private let diagnosticsQueue = DispatchQueue(label: "pakon.app.diagnostics", qos: .background)
    private var lastListedWorkDir: URL?
    private var lastListedExportDir: URL?
    private var lastWorkDirScanAt: Date?
    private var workDirScanInFlight: Bool = false
    internal private(set) var workDirScanCount: Int = 0
    private var workDirListingGen: UInt64 = 0
    private var eepromSummaryGen: UInt64 = 0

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
        self.spaceBarState = SpaceBarState()
        self.commandMenu = CommandMenuStore()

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

        // Keep SpaceBarState narrowly synchronized with only the low-frequency status values it displays
        $space
            .removeDuplicates()
            .sink { [weak self] newSpace in
                self?.spaceBarState.space = newSpace
            }
            .store(in: &cancellables)
        scanner.$presence
            .removeDuplicates()
            .sink { [weak self] presence in
                self?.spaceBarState.scannerPresence = presence
            }
            .store(in: &cancellables)
        scanner.$operation
            .map { $0 != .idle }
            .removeDuplicates()
            .sink { [weak self] busy in
                self?.spaceBarState.scannerBusy = busy
            }
            .store(in: &cancellables)
        roll.$meta
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] hasMeta in
                self?.spaceBarState.rollHasMeta = hasMeta
            }
            .store(in: &cancellables)
        roll.$openedURL
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak self] hasURL in
                self?.spaceBarState.rollHasOpenedURL = hasURL
            }
            .store(in: &cancellables)
        roll.$boxes
            .map { !$0.isEmpty }
            .removeDuplicates()
            .sink { [weak self] hasBoxes in
                self?.spaceBarState.rollHasBoxes = hasBoxes
            }
            .store(in: &cancellables)
        roll.$activityPhase
            .removeDuplicates()
            .sink { [weak self] phase in
                self?.spaceBarState.rollActivityPhase = phase
            }
            .store(in: &cancellables)
        roll.$busyTitle
            .removeDuplicates()
            .sink { [weak self] title in
                if self?.spaceBarState.rollBusyTitle != title {
                    self?.spaceBarState.rollBusyTitle = title
                }
            }
            .store(in: &cancellables)
        roll.autoGrade.$isAutoGrading
            .removeDuplicates()
            .sink { [weak self] grading in
                self?.spaceBarState.rollAutoGrading = grading
            }
            .store(in: &cancellables)
        roll.export.$isExporting
            .removeDuplicates()
            .sink { [weak self] exporting in
                self?.spaceBarState.rollExporting = exporting
            }
            .store(in: &cancellables)
        let syncActiveRollPill: () -> Void = { [weak self] in
            self?.syncSpaceBarActiveRoll()
        }
        roll.$openedURL.removeDuplicates().sink { _ in syncActiveRollPill() }.store(in: &cancellables)
        roll.$isPlanarRoll.removeDuplicates().sink { _ in syncActiveRollPill() }.store(in: &cancellables)
        roll.$film.removeDuplicates().sink { _ in syncActiveRollPill() }.store(in: &cancellables)
        roll.$dxFilmOverride.removeDuplicates().sink { _ in syncActiveRollPill() }.store(in: &cancellables)
        roll.$meta.removeDuplicates().sink { _ in syncActiveRollPill() }.store(in: &cancellables)
        $settings.map(\.workDir).removeDuplicates().sink { _ in syncActiveRollPill() }.store(in: &cancellables)
        syncSpaceBarActiveRoll()

        // Pre-decode EEPROM archive summaries off the main thread whenever archives change
        scanner.$eepromArchives
            .removeDuplicates()
            .sink { [weak self] dirs in
                self?.refreshEepromSummariesAsync(for: dirs)
            }
            .store(in: &cancellables)

        $space
            .dropFirst()
            .removeDuplicates()
            .sink { newSpace in
                AppLogger.shared.info("space -> \(newSpace.rawValue)", category: "ui")
            }
            .store(in: &cancellables)

        // Keep CommandMenuStore narrowly synchronized with only menu-bar-relevant booleans/enums
        $space.removeDuplicates().sink { [weak self] v in self?.commandMenu.space = v }.store(in: &cancellables)
        $activeTheme.removeDuplicates().sink { [weak self] v in self?.commandMenu.activeTheme = v }.store(in: &cancellables)
        roll.$isBusy.removeDuplicates().sink { [weak self] v in self?.commandMenu.isBusy = v }.store(in: &cancellables)
        roll.export.$isExporting.removeDuplicates().sink { [weak self] v in self?.commandMenu.isExporting = v }.store(in: &cancellables)
        roll.$canUndoFrames.removeDuplicates().sink { [weak self] v in self?.commandMenu.canUndoFrames = v }.store(in: &cancellables)
        roll.$canRedoFrames.removeDuplicates().sink { [weak self] v in self?.commandMenu.canRedoFrames = v }.store(in: &cancellables)
        roll.$canUndoAdjust.removeDuplicates().sink { [weak self] v in self?.commandMenu.canUndoAdjust = v }.store(in: &cancellables)
        roll.$canRedoAdjust.removeDuplicates().sink { [weak self] v in self?.commandMenu.canRedoAdjust = v }.store(in: &cancellables)
        roll.$boxes.map { !$0.isEmpty }.removeDuplicates().sink { [weak self] v in self?.commandMenu.hasBoxes = v }.store(in: &cancellables)
        roll.$selectedFrameIndices.map { !$0.isEmpty }.removeDuplicates().sink { [weak self] v in self?.commandMenu.hasSelectedFrames = v }.store(in: &cancellables)
        roll.$frameEdits.map { !$0.isEmpty }.removeDuplicates().sink { [weak self] v in self?.commandMenu.hasFrameEdits = v }.store(in: &cancellables)
        roll.$selectedFrameIndices.combineLatest(roll.$frameEdits)
            .map { indices, edits in
                let def = FrameEdit()
                return indices.contains { idx in idx < edits.count && edits[idx] != def }
            }
            .removeDuplicates()
            .sink { [weak self] v in self?.commandMenu.hasSelectedEditsToReset = v }
            .store(in: &cancellables)
        roll.$copiedGrade.map { $0 != nil }.removeDuplicates().sink { [weak self] v in self?.commandMenu.hasCopiedGrade = v }.store(in: &cancellables)
        roll.autoGrade.$labDirectorBarVisible.removeDuplicates().sink { [weak self] v in self?.commandMenu.labDirectorBarVisible = v }.store(in: &cancellables)
        roll.$openedURL.map { $0 != nil }.removeDuplicates().sink { [weak self] v in self?.commandMenu.hasOpenedRoll = v }.store(in: &cancellables)
        roll.autoGrade.$isAutoGrading.combineLatest(roll.$isBusy, roll.$hasPreviewer, roll.$boxes.map { !$0.isEmpty })
            .map { isGrading, busy, hasPrev, hasBoxes in !isGrading && !busy && hasPrev && hasBoxes }
            .removeDuplicates()
            .sink { [weak self] v in self?.commandMenu.canAutoGradeRoll = v }
            .store(in: &cancellables)
        spaceBarState.$rollHasMeta.combineLatest(spaceBarState.$rollHasBoxes)
            .map { $0 && $1 }
            .removeDuplicates()
            .sink { [weak self] hasRoll in
                self?.commandMenu.canAccessAdjust = hasRoll
                self?.commandMenu.canAccessExport = hasRoll
            }
            .store(in: &cancellables)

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

    private func syncSpaceBarActiveRoll() {
        let url = roll.openedURL
        let isPlanar = roll.isPlanarRoll
        if spaceBarState.activeRollURL != url {
            spaceBarState.activeRollURL = url
        }
        if spaceBarState.activeRollIsPlanar != isPlanar {
            spaceBarState.activeRollIsPlanar = isPlanar
        }
        let nextName = url.map { rollDisplayName(for: $0, isPlanar: isPlanar) }
        if spaceBarState.activeRollName != nextName {
            spaceBarState.activeRollName = nextName
        }
        let filmLabel = roll.film.shortBadge
        let ovrFilm = roll.dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let dxName = !ovrFilm.isEmpty
            ? ovrFilm
            : (roll.meta?.dx?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        let nextBadge = dxName.isEmpty ? filmLabel : "\(filmLabel) · \(dxName)"
        if spaceBarState.activeRollBadge != nextBadge {
            spaceBarState.activeRollBadge = nextBadge
        }
    }

    nonisolated private static func isSkippableWorkSubdir(_ url: URL) -> Bool {
        WorkDirPaths.isSkippableWorkSubdir(url)
    }

    nonisolated static func nestedRollFolder(for rawURL: URL, in workDir: URL) -> URL? {
        WorkDirPaths.nestedRollFolder(for: rawURL, in: workDir)
    }

    public func rollDisplayName(for url: URL, isPlanar: Bool = false) -> String {
        if isPlanar {
            return url.lastPathComponent
        }
        if let folder = Self.nestedRollFolder(for: url, in: settings.resolvedWorkDir) {
            return folder.lastPathComponent
        }
        return url.lastPathComponent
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
                return roll.openedURL == url ? .openedPlanar(url) : .unsupported(url)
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
        guard roll.openedURL == dir else { return }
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
        spaceBarState.isSpaceBusy(s)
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
