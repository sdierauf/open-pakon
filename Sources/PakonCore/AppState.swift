import Foundation
import Combine
import PakonProto
import PakonScan
import PakonImage

public enum AppSpace: String, CaseIterable, Identifiable, Sendable {
    case home
    case scan
    case process
    case frames
    case adjust
    case export
    case settings

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .home: return "Home"
        case .scan: return "Scan"
        case .process: return "Process"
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
    @Published public var rollBusy: Bool = false
    @Published public var rollExporting: Bool = false

    public init() {}

    public func isSpaceBusy(_ s: AppSpace) -> Bool {
        switch s {
        case .scan: return scannerBusy
        case .process, .frames, .adjust: return rollBusy
        case .export: return rollExporting
        default: return false
        }
    }

    public func isSpaceAvailable(_ s: AppSpace) -> Bool {
        switch s {
        case .home, .scan, .process, .settings:
            return true
        case .frames, .adjust, .export:
            return rollHasMeta
        }
    }
}

private struct WorkDirSnapshot: Sendable {
    let recentRaws: [RecentFileItem]
    let recentOrders: [RecentFileItem]
    let calCacheBytes: Int64
}

@MainActor
public final class AppState: ObservableObject {
    @Published public var space: AppSpace = .home
    @Published public var settings: AppSettings
    @Published public var recentRaws: [RecentFileItem] = []
    @Published public var recentOrders: [RecentFileItem] = []
    @Published public var calCacheBytes: Int64 = 0
    @Published public private(set) var eepromSummaries: [EepromArchiveSummary] = []
    @Published public private(set) var metalDeviceName: String = "Detecting..."

    public let paths: AppPaths
    public let settingsStore: SettingsStore
    public let scanner: ScannerManager
    public let roll: RollManager
    public let spaceBarState: SpaceBarState
    public var didBootstrap: Bool = false

    private var cancellables: Set<AnyCancellable> = []
    private let workQueue = DispatchQueue(label: "pakon.app.work", qos: .utility)
    private var lastListedWorkDir: URL?
    private var lastListedExportDir: URL?
    private var workDirListingGen: UInt64 = 0
    private var eepromSummaryGen: UInt64 = 0

    public init(paths: AppPaths = .live(), configureSharedLogger: Bool = true) {
        self.paths = paths
        self.paths.ensureDirectories()
        let store = SettingsStore(paths: paths)
        let loaded = store.loadSettings()
        self.settingsStore = store
        self.settings = loaded

        if configureSharedLogger {
            AppLogger.shared.configure(logFileURL: paths.logFileURL, level: loaded.parsedLogLevel)
            Self.syncScanLogger(level: loaded.parsedLogLevel)
        }

        self.scanner = ScannerManager(paths: paths, settingsStore: store)
        self.roll = RollManager(paths: paths, settingsStore: store)
        self.spaceBarState = SpaceBarState()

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
        roll.$isBusy
            .removeDuplicates()
            .sink { [weak self] busy in
                self?.spaceBarState.rollBusy = busy
            }
            .store(in: &cancellables)
        roll.$isExporting
            .removeDuplicates()
            .sink { [weak self] exporting in
                self?.spaceBarState.rollExporting = exporting
            }
            .store(in: &cancellables)

        // Pre-decode EEPROM archive summaries off the main thread whenever archives change
        scanner.$eepromArchives
            .removeDuplicates()
            .sink { [weak self] dirs in
                self?.refreshEepromSummariesAsync(for: dirs)
            }
            .store(in: &cancellables)

        // Forward nested objectWillChange only to spaces whose views observe AppState directly
        // (Home/Scan observe scanner via AppState; Process observes roll via AppState).
        // Frames, Adjust, Export, Settings, and SpaceBar observe their specific models directly.
        scanner.objectWillChange
            .sink { [weak self] _ in
                guard let self else { return }
                if self.space == .scan || self.space == .home {
                    self.objectWillChange.send()
                }
            }
            .store(in: &cancellables)
        roll.objectWillChange
            .sink { [weak self] _ in
                guard let self else { return }
                if self.space == .process {
                    self.objectWillChange.send()
                }
            }
            .store(in: &cancellables)
        $space
            .dropFirst()
            .removeDuplicates()
            .sink { newSpace in
                AppLogger.shared.info("space -> \(newSpace.rawValue)", category: "ui")
            }
            .store(in: &cancellables)

        self.roll.onExportComplete = { [weak self] in
            self?.refreshWorkDirListingsAsync()
        }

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
        workQueue.async { [weak self] in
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
        do {
            try settingsStore.saveSettings(settings)
        } catch {
            AppLogger.shared.error("failed to save settings: \(error.localizedDescription)", category: "app")
        }
        Self.syncScanLogger(level: settings.parsedLogLevel)
        AppLogger.shared.info("settings saved (workDir=\(settings.resolvedWorkDir.path) exportDir=\(settings.resolvedExportDir.path) logLevel=\(settings.parsedLogLevel.name))", category: "app")
        let nextWorkDir = settings.resolvedWorkDir.standardizedFileURL
        let nextExportDir = settings.resolvedExportDir.standardizedFileURL
        if lastListedWorkDir != nextWorkDir || lastListedExportDir != nextExportDir {
            refreshWorkDirListingsAsync()
        }
    }

    nonisolated private static func scanWorkDir(workDir: URL, exportDir: URL, calCacheDir: URL, eepromDir: URL) -> WorkDirSnapshot {
        let fm = FileManager.default
        var raws: [RecentFileItem] = []
        var orders: [RecentFileItem] = []
        var seenOrderPaths: Set<String> = []

        if let items = try? fm.contentsOfDirectory(at: workDir, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
            for u in items {
                let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
                let isDir = rv?.isDirectory ?? false
                let mod = rv?.contentModificationDate ?? .distantPast
                let sz = Int64(rv?.fileSize ?? 0)
                if !isDir && u.pathExtension.lowercased() == "raw" {
                    raws.append(RecentFileItem(id: u.path, url: u, name: u.lastPathComponent, modified: mod, sizeBytes: sz, isPlanarFolder: false))
                } else if isDir {
                    if !PlanarFolder.planarFiles(in: u).isEmpty {
                        raws.append(RecentFileItem(id: u.path, url: u, name: u.lastPathComponent, modified: mod, sizeBytes: sz, isPlanarFolder: true))
                    } else if u.lastPathComponent != "calcache" {
                        let key = u.standardizedFileURL.path
                        if seenOrderPaths.insert(key).inserted {
                            orders.append(RecentFileItem(id: u.path, url: u, name: u.lastPathComponent, modified: mod, sizeBytes: sz, isPlanarFolder: false))
                        }
                    }
                }
            }
        }

        if exportDir.standardizedFileURL != workDir.standardizedFileURL,
           let items = try? fm.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
            for u in items {
                let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
                let isDir = rv?.isDirectory ?? false
                guard isDir, u.lastPathComponent != "calcache", PlanarFolder.planarFiles(in: u).isEmpty else { continue }
                let key = u.standardizedFileURL.path
                guard seenOrderPaths.insert(key).inserted else { continue }
                let mod = rv?.contentModificationDate ?? .distantPast
                let sz = Int64(rv?.fileSize ?? 0)
                orders.append(RecentFileItem(id: u.path, url: u, name: u.lastPathComponent, modified: mod, sizeBytes: sz, isPlanarFolder: false))
            }
        }

        var cacheSz: Int64 = 0
        if let calItems = try? fm.contentsOfDirectory(at: calCacheDir, includingPropertiesForKeys: [.fileSizeKey]) {
            for u in calItems {
                let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                cacheSz += Int64(sz)
            }
        }
        for dir in RollEnv.archives(in: eepromDir) {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
                for u in items where u.lastPathComponent.hasPrefix("calibration-") && u.pathExtension == "bin" {
                    let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    cacheSz += Int64(sz)
                }
            }
        }
        return WorkDirSnapshot(
            recentRaws: raws.sorted { $0.modified > $1.modified },
            recentOrders: orders.sorted { $0.modified > $1.modified },
            calCacheBytes: cacheSz
        )
    }

    public func refreshWorkDirListings() {
        workDirListingGen &+= 1
        let workDir = settings.resolvedWorkDir
        let exportDir = settings.resolvedExportDir
        lastListedWorkDir = workDir.standardizedFileURL
        lastListedExportDir = exportDir.standardizedFileURL
        let snap = Self.scanWorkDir(workDir: workDir, exportDir: exportDir, calCacheDir: paths.calCacheDir, eepromDir: paths.eepromDir)
        recentRaws = snap.recentRaws
        recentOrders = snap.recentOrders
        calCacheBytes = snap.calCacheBytes
    }

    public func refreshWorkDirListingsAsync() {
        workDirListingGen &+= 1
        let gen = workDirListingGen
        let workDir = settings.resolvedWorkDir
        let exportDir = settings.resolvedExportDir
        let calCacheDir = paths.calCacheDir
        let eepromDir = paths.eepromDir
        lastListedWorkDir = workDir.standardizedFileURL
        lastListedExportDir = exportDir.standardizedFileURL
        workQueue.async { [weak self] in
            let snap = Self.scanWorkDir(workDir: workDir, exportDir: exportDir, calCacheDir: calCacheDir, eepromDir: eepromDir)
            Task { @MainActor [weak self] in
                guard let self, self.workDirListingGen == gen else { return }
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

    nonisolated private static func removeCalCacheFiles(calCacheDir: URL, eepromDir: URL) -> Int {
        let fm = FileManager.default
        var removed = 0
        if let items = try? fm.contentsOfDirectory(at: calCacheDir, includingPropertiesForKeys: nil) {
            for u in items {
                if (try? fm.removeItem(at: u)) != nil { removed += 1 }
            }
        }
        for dir in RollEnv.archives(in: eepromDir) {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for u in items where u.lastPathComponent.hasPrefix("calibration-") && u.pathExtension == "bin" {
                    if (try? fm.removeItem(at: u)) != nil { removed += 1 }
                }
            }
        }
        return removed
    }

    public func clearCalCache() {
        let removed = Self.removeCalCacheFiles(calCacheDir: paths.calCacheDir, eepromDir: paths.eepromDir)
        AppLogger.shared.info("cleared calibration cache (\(removed) file(s))", category: "app")
        refreshWorkDirListings()
    }

    public func clearCalCacheAsync() {
        let calCacheDir = paths.calCacheDir
        let eepromDir = paths.eepromDir
        workQueue.async { [weak self] in
            let removed = Self.removeCalCacheFiles(calCacheDir: calCacheDir, eepromDir: eepromDir)
            AppLogger.shared.info("cleared calibration cache (\(removed) file(s))", category: "app")
            Task { @MainActor [weak self] in
                self?.refreshWorkDirListingsAsync()
            }
        }
    }

    public func openRawAndProcess(_ url: URL) {
        AppLogger.shared.info("opening raw file \(url.path)", category: "ui")
        roll.openRaw(url)
        space = .process
    }

    public func openPlanarAndProcess(_ dir: URL) {
        AppLogger.shared.info("opening planar folder \(dir.path)", category: "ui")
        roll.openPlanarFolder(dir)
        space = .process
    }

    public func isSpaceBusy(_ s: AppSpace) -> Bool {
        switch s {
        case .scan: return scanner.hasActiveHardwareOperation
        case .process, .frames, .adjust: return roll.isBusy
        case .export: return roll.isExporting
        default: return false
        }
    }

    public func isSpaceAvailable(_ s: AppSpace) -> Bool {
        switch s {
        case .home, .scan, .process, .settings:
            return true
        case .frames, .adjust, .export:
            return roll.meta != nil
        }
    }
}
