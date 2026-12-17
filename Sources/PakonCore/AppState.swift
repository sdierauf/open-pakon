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

@MainActor
public final class AppState: ObservableObject {
    @Published public var space: AppSpace = .home
    @Published public var settings: AppSettings
    @Published public var recentRaws: [RecentFileItem] = []
    @Published public var recentOrders: [RecentFileItem] = []
    @Published public var calCacheBytes: Int64 = 0

    public let paths: AppPaths
    public let settingsStore: SettingsStore
    public let scanner: ScannerManager
    public let roll: RollManager

    private var cancellables: Set<AnyCancellable> = []

    public init(paths: AppPaths = .live()) {
        self.paths = paths
        self.paths.ensureDirectories()
        let store = SettingsStore(paths: paths)
        let loaded = store.loadSettings()
        self.settingsStore = store
        self.settings = loaded

        AppLogger.shared.configure(logFileURL: paths.logFileURL, level: loaded.parsedLogLevel)
        Self.syncScanLogger(level: loaded.parsedLogLevel)

        self.scanner = ScannerManager(paths: paths, settingsStore: store)
        self.roll = RollManager(paths: paths, settingsStore: store)

        // Forward nested objectWillChange signals cleanly so SwiftUI views re-render
        scanner.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        roll.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        $space
            .dropFirst()
            .removeDuplicates()
            .sink { newSpace in
                AppLogger.shared.info("space -> \(newSpace.rawValue)", category: "ui")
            }
            .store(in: &cancellables)

        self.roll.onExportComplete = { [weak self] in
            self?.refreshWorkDirListings()
        }

        logStartupDiagnostics()
        refreshWorkDirListings()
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

    private func logStartupDiagnostics() {
        let fm = FileManager.default
        let pi = ProcessInfo.processInfo
        let metalName = MetalEngine.shared?.device.name ?? "CPU fallback (Metal unavailable)"
        let ldrExists = fm.fileExists(atPath: paths.firmwareURL("PknLdr.hex").path)
        let mainExists = fm.fileExists(atPath: paths.firmwareURL("Pakon7.hex").path)
        let archives = RollEnv.archives(in: paths.eepromDir).count
        AppLogger.shared.info(
            "startup pid=\(pi.processIdentifier) macOS=\"\(pi.operatingSystemVersionString)\" logLevel=\(settings.parsedLogLevel.name)",
            category: "app"
        )
        AppLogger.shared.info(
            "paths resourceRoot=\(paths.resourceRoot.path) workDir=\(settings.resolvedWorkDir.path) eepromDir=\(paths.eepromDir.path) (\(archives) archive(s)) tempDir=\(paths.tempDir.path) log=\(paths.logFileURL.path)",
            category: "app"
        )
        AppLogger.shared.info(
            "capabilities metal=\"\(metalName)\" firmwareHex=(PknLdr:\(ldrExists), Pakon7:\(mainExists))",
            category: "app"
        )
    }

    public func saveSettings() {
        try? settingsStore.saveSettings(settings)
        Self.syncScanLogger(level: settings.parsedLogLevel)
        AppLogger.shared.info("settings saved (workDir=\(settings.resolvedWorkDir.path) logLevel=\(settings.parsedLogLevel.name))", category: "app")
        refreshWorkDirListings()
    }

    public func refreshWorkDirListings() {
        let fm = FileManager.default
        let workDir = settings.resolvedWorkDir
        var raws: [RecentFileItem] = []
        var orders: [RecentFileItem] = []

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
                        orders.append(RecentFileItem(id: u.path, url: u, name: u.lastPathComponent, modified: mod, sizeBytes: sz, isPlanarFolder: false))
                    }
                }
            }
        }
        recentRaws = raws.sorted { $0.modified > $1.modified }
        recentOrders = orders.sorted { $0.modified > $1.modified }

        var cacheSz: Int64 = 0
        if let calItems = try? fm.contentsOfDirectory(at: paths.calCacheDir, includingPropertiesForKeys: [.fileSizeKey]) {
            for u in calItems {
                let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                cacheSz += Int64(sz)
            }
        }
        for dir in RollEnv.archives(in: paths.eepromDir) {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
                for u in items where u.lastPathComponent.hasPrefix("calibration-") && u.pathExtension == "bin" {
                    let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                    cacheSz += Int64(sz)
                }
            }
        }
        calCacheBytes = cacheSz
    }

    public func clearCalCache() {
        let fm = FileManager.default
        var removed = 0
        if let items = try? fm.contentsOfDirectory(at: paths.calCacheDir, includingPropertiesForKeys: nil) {
            for u in items {
                if (try? fm.removeItem(at: u)) != nil { removed += 1 }
            }
        }
        for dir in RollEnv.archives(in: paths.eepromDir) {
            if let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for u in items where u.lastPathComponent.hasPrefix("calibration-") && u.pathExtension == "bin" {
                    if (try? fm.removeItem(at: u)) != nil { removed += 1 }
                }
            }
        }
        AppLogger.shared.info("cleared calibration cache (\(removed) file(s))", category: "app")
        refreshWorkDirListings()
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
