import Foundation
import Combine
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
    @Published public var rollBusy: Bool = false
    @Published public var rollExporting: Bool = false

    public init() {}

    public func isSpaceBusy(_ s: AppSpace) -> Bool {
        switch s {
        case .scan: return scannerBusy
        case .frames, .adjust: return rollBusy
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

private struct WorkDirSnapshot: Sendable {
    let workDirExists: Bool
    let recentRaws: [RecentFileItem]
    let recentOrders: [RecentFileItem]
    let calCacheBytes: Int64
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

    public init(
        paths: AppPaths = .live(),
        configureSharedLogger: Bool = true,
        transport: ScannerTransport = LiveUSBTransport.fromEnvironment()
    ) {
        self.paths = paths
        self.paths.ensureDirectories()
        let store = SettingsStore(paths: paths)
        let loaded = store.loadSettings()
        self.settingsStore = store
        self.settings = loaded
        self.activeTheme = loaded.appTheme

        if configureSharedLogger {
            AppLogger.shared.configure(logFileURL: paths.logFileURL, level: loaded.parsedLogLevel)
            Self.syncScanLogger(level: loaded.parsedLogLevel)
        }

        self.scanner = ScannerManager(paths: paths, settingsStore: store, transport: transport)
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

        $space
            .dropFirst()
            .removeDuplicates()
            .sink { newSpace in
                AppLogger.shared.info("space -> \(newSpace.rawValue)", category: "ui")
            }
            .store(in: &cancellables)

        self.roll.workDirProvider = { [weak self] in
            guard let self else { return store.loadSettings().resolvedWorkDir }
            return self.settings.resolvedWorkDir
        }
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
        saveSettings(refreshWorkDir: true)
    }

    private func saveSettings(refreshWorkDir: Bool) {
        do {
            try settingsStore.saveSettings(settings)
        } catch {
            AppLogger.shared.error("failed to save settings: \(error.localizedDescription)", category: "app")
        }
        Self.syncScanLogger(level: settings.parsedLogLevel)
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
        refreshWorkDirListings()
    }

    public func setExportDir(_ url: URL?) {
        if let url, url.standardizedFileURL != settings.resolvedWorkDir.standardizedFileURL {
            settings.exportDir = url.standardizedFileURL.path
        } else {
            settings.exportDir = nil
        }
        saveSettings()
    }

    nonisolated private static let exportFormatSubdirs = ["jpeg", "tiff", "raw", "nlp", "raw_tiff", "planar"]
    nonisolated private static let exportFormatSubdirSet: Set<String> = Set(exportFormatSubdirs)

    nonisolated private static func isSkippableWorkSubdir(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        return name.hasPrefix(".") ||
            lower == "calcache" ||
            url.pathExtension.lowercased() == "app" ||
            exportFormatSubdirSet.contains(lower)
    }

    nonisolated static func nestedRollFolder(for rawURL: URL, in workDir: URL) -> URL? {
        let workPath = workDir.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedParent = rawURL.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
        let grandParentPath = resolvedParent.deletingLastPathComponent().path
        guard resolvedParent.path != workPath, grandParentPath == workPath else { return nil }
        let parent = rawURL.standardizedFileURL.deletingLastPathComponent()
        guard !isSkippableWorkSubdir(parent) else { return nil }
        return parent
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

    nonisolated private static func directNonPlanarRawFiles(in dir: URL) -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items.filter { u in
            let isFile = (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            guard isFile, u.pathExtension.lowercased() == "raw" else { return false }
            let stemUpper = u.deletingPathExtension().lastPathComponent.uppercased()
            guard !stemUpper.hasSuffix("_IR") else { return false }
            return !PlanarFolder.isPlanar(u)
        }.sorted {
            $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased()
        }
    }

    /// Inspects a candidate export order directory and returns metadata if it contains
    /// `contact_sheet.jpg` or at least one recognized export format subfolder.
    nonisolated public static func inspectExportOrder(_ url: URL) -> ExportOrderInfo? {
        guard !url.lastPathComponent.hasPrefix(".") else { return nil }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }

        let csURL = url.appendingPathComponent("contact_sheet.jpg")
        var csIsDir: ObjCBool = false
        let hasContactSheet = fm.fileExists(atPath: csURL.path, isDirectory: &csIsDir) && !csIsDir.boolValue

        var presentSubdirs: [(name: String, url: URL)] = []
        for sub in exportFormatSubdirs {
            let subURL = url.appendingPathComponent(sub)
            var subIsDir: ObjCBool = false
            if fm.fileExists(atPath: subURL.path, isDirectory: &subIsDir), subIsDir.boolValue {
                presentSubdirs.append((sub, subURL))
            }
        }

        guard hasContactSheet || !presentSubdirs.isEmpty else { return nil }

        let frameCount: Int? = presentSubdirs.first.flatMap { _, dirURL in
            guard let contents = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                return nil
            }
            return contents.reduce(into: 0) { count, item in
                let isRegular = (try? item.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
                if isRegular { count += 1 }
            }
        }

        return ExportOrderInfo(
            contactSheetURL: hasContactSheet ? csURL : nil,
            frameCount: frameCount,
            formats: presentSubdirs.map(\.name)
        )
    }

    /// Returns `true` when `url` is a non-hidden export order directory containing
    /// `contact_sheet.jpg` or any export format subfolder.
    nonisolated public static func isExportOrderDirectory(_ url: URL) -> Bool {
        inspectExportOrder(url) != nil
    }

    nonisolated private static func formatFilmBadge(_ rawFilm: String?) -> String? {
        guard let raw = rawFilm?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        switch raw.lowercased() {
        case "c41": return "C-41"
        case "bw", "bwc41": return "B&W"
        case "slide": return "Slide"
        default: return raw.uppercased()
        }
    }

    nonisolated private static func inspectRawSidecar(
        _ url: URL,
        prodTable: ProdTable
    ) -> (filmBadge: String?, subtitle: String?, frameCount: Int?) {
        let rawFilm = Sidecar.getString(url, section: .film)
            ?? (Sidecar.getDict(url, section: .flat)?["film"] as? String)
        let filmBadge = formatFilmBadge(rawFilm)

        let editsOverride = (Sidecar.getDict(url, section: .edits)?["dxFilmOverride"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle: String? = {
            if let editsOverride, !editsOverride.isEmpty {
                return editsOverride
            }
            guard let (prod, gen) = FilmMetadata.codeForRaw(url) else { return nil }
            return prodTable.lookup(product: prod, generation: gen)?.name
        }()

        let cropsDict = Sidecar.getDict(url, section: .crops)
        let frameCount: Int? = {
            if let boxes = cropsDict?["boxes"] as? [[Any]], !boxes.isEmpty {
                return boxes.count
            }
            if let centres = cropsDict?["centres"] as? [Any], !centres.isEmpty {
                return centres.count
            }
            return nil
        }()

        return (filmBadge, subtitle, frameCount)
    }

    nonisolated private static func scanWorkDir(
        workDir: URL,
        exportDir: URL,
        calCacheDir: URL,
        eepromDir: URL,
        resourceRoot: URL
    ) -> WorkDirSnapshot {
        let fm = FileManager.default
        var isWorkDir: ObjCBool = false
        let workDirExists = fm.fileExists(atPath: workDir.path, isDirectory: &isWorkDir) && isWorkDir.boolValue
        let prodTable = ProdTable.read(url: ProdTable.path(repoRoot: resourceRoot))
        var raws: [RecentFileItem] = []
        var orders: [RecentFileItem] = []
        var seenOrderPaths: Set<String> = []
        var rollContainerDirs: Set<String> = []
        var attachedOrders: [String: (url: URL, info: ExportOrderInfo)] = [:]

        if workDirExists,
           let items = try? fm.contentsOfDirectory(
               at: workDir,
               includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
               options: [.skipsHiddenFiles]
           ) {
            for u in items {
                let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey, .fileSizeKey])
                let isDir = rv?.isDirectory ?? false
                let mod = rv?.contentModificationDate ?? .distantPast
                let sz = Int64(rv?.fileSize ?? 0)
                if !isDir && (rv?.isRegularFile ?? false) && u.pathExtension.lowercased() == "raw" {
                    let stemUpper = u.deletingPathExtension().lastPathComponent.uppercased()
                    guard !stemUpper.hasSuffix("_IR"), !PlanarFolder.isPlanar(u) else { continue }
                    let meta = inspectRawSidecar(u, prodTable: prodTable)
                    raws.append(RecentFileItem(
                        id: u.path,
                        url: u,
                        name: u.lastPathComponent,
                        modified: mod,
                        sizeBytes: sz,
                        isPlanarFolder: false,
                        subtitle: meta.subtitle,
                        filmBadge: meta.filmBadge,
                        frameCount: meta.frameCount
                    ))
                } else if isDir, !isSkippableWorkSubdir(u) {
                    let containerKey = u.resolvingSymlinksInPath().standardizedFileURL.path
                    let planarFiles = PlanarFolder.planarFiles(in: u)
                    if !planarFiles.isEmpty {
                        rollContainerDirs.insert(containerKey)
                        let orderInfo = inspectExportOrder(u)
                        if let orderInfo {
                            attachedOrders[containerKey] = (u, orderInfo)
                        }
                        raws.append(RecentFileItem(
                            id: u.path,
                            url: u,
                            name: u.lastPathComponent,
                            modified: mod,
                            sizeBytes: sz,
                            isPlanarFolder: true,
                            filmBadge: "Planar",
                            frameCount: planarFiles.count,
                            contactSheetURL: orderInfo?.contactSheetURL,
                            containerURL: u,
                            exportedFormats: orderInfo?.formats ?? [],
                            exportedOrderURL: orderInfo != nil ? u : nil,
                            exportedFrameCount: orderInfo?.frameCount
                        ))
                        continue
                    }

                    let nestedRaws = directNonPlanarRawFiles(in: u)
                    guard !nestedRaws.isEmpty else { continue }
                    rollContainerDirs.insert(containerKey)
                    let orderInfo = inspectExportOrder(u)
                    if let orderInfo {
                        attachedOrders[containerKey] = (u, orderInfo)
                    }
                    let isSingle = nestedRaws.count == 1
                    for f in nestedRaws {
                        let frv = try? f.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                        let fMod = frv?.contentModificationDate ?? .distantPast
                        let fSz = Int64(frv?.fileSize ?? 0)
                        let meta = inspectRawSidecar(f, prodTable: prodTable)
                        let displayName = isSingle
                            ? u.lastPathComponent
                            : "\(u.lastPathComponent) / \(f.lastPathComponent)"
                        let subtitle: String? = isSingle
                            ? (meta.subtitle.map { "\(f.lastPathComponent) · \($0)" } ?? f.lastPathComponent)
                            : meta.subtitle
                        raws.append(RecentFileItem(
                            id: f.path,
                            url: f,
                            name: displayName,
                            modified: fMod,
                            sizeBytes: fSz,
                            isPlanarFolder: false,
                            subtitle: subtitle,
                            filmBadge: meta.filmBadge,
                            frameCount: meta.frameCount,
                            contactSheetURL: orderInfo?.contactSheetURL,
                            containerURL: u,
                            exportedFormats: orderInfo?.formats ?? [],
                            exportedOrderURL: orderInfo != nil ? u : nil,
                            exportedFrameCount: orderInfo?.frameCount
                        ))
                    }
                }
            }
        }

        if let items = try? fm.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles]) {
            for u in items {
                let name = u.lastPathComponent
                guard !name.hasPrefix("."), name.lowercased() != "calcache", u.pathExtension.lowercased() != "app" else { continue }
                let rv = try? u.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey, .fileSizeKey])
                let isDir = rv?.isDirectory ?? false
                guard isDir, let orderInfo = inspectExportOrder(u) else { continue }
                let key = u.resolvingSymlinksInPath().standardizedFileURL.path
                if rollContainerDirs.contains(key) {
                    if attachedOrders[key] == nil {
                        attachedOrders[key] = (u, orderInfo)
                        for idx in raws.indices where raws[idx].containerURL?.resolvingSymlinksInPath().standardizedFileURL.path == key {
                            raws[idx].exportedFormats = orderInfo.formats
                            raws[idx].exportedOrderURL = u
                            raws[idx].contactSheetURL = orderInfo.contactSheetURL
                            raws[idx].exportedFrameCount = orderInfo.frameCount
                        }
                    }
                    continue
                }
                guard seenOrderPaths.insert(key).inserted else { continue }
                let mod = rv?.contentModificationDate ?? .distantPast
                let sz = Int64(rv?.fileSize ?? 0)
                let subtitle = orderInfo.formats.isEmpty
                    ? nil
                    : orderInfo.formats.map { $0.uppercased().replacingOccurrences(of: "_", with: " ") }.joined(separator: " · ")
                orders.append(RecentFileItem(
                    id: u.path,
                    url: u,
                    name: name,
                    modified: mod,
                    sizeBytes: sz,
                    isPlanarFolder: false,
                    subtitle: subtitle,
                    frameCount: orderInfo.frameCount,
                    contactSheetURL: orderInfo.contactSheetURL,
                    containerURL: u,
                    exportedFormats: orderInfo.formats,
                    exportedOrderURL: u,
                    exportedFrameCount: orderInfo.frameCount
                ))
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
            workDirExists: workDirExists,
            recentRaws: raws.sorted { $0.modified > $1.modified },
            recentOrders: orders.sorted { $0.modified > $1.modified },
            calCacheBytes: cacheSz
        )
    }

    public func refreshWorkDirListings() {
        workDirListingGen &+= 1
        let loadedSettings = settingsStore.loadSettings()
        let workDir = loadedSettings.resolvedWorkDir
        let exportDir = loadedSettings.resolvedExportDir
        lastListedWorkDir = workDir.standardizedFileURL
        lastListedExportDir = exportDir.standardizedFileURL
        let snap = Self.scanWorkDir(
            workDir: workDir,
            exportDir: exportDir,
            calCacheDir: paths.calCacheDir,
            eepromDir: paths.eepromDir,
            resourceRoot: paths.resourceRoot
        )
        workDirExists = snap.workDirExists
        recentRaws = snap.recentRaws
        recentOrders = snap.recentOrders
        calCacheBytes = snap.calCacheBytes
    }

    public func refreshWorkDirListingsAsync() {
        workDirListingGen &+= 1
        let gen = workDirListingGen
        let loadedSettings = settingsStore.loadSettings()
        let workDir = loadedSettings.resolvedWorkDir
        let exportDir = loadedSettings.resolvedExportDir
        let calCacheDir = paths.calCacheDir
        let eepromDir = paths.eepromDir
        let resourceRoot = paths.resourceRoot
        lastListedWorkDir = workDir.standardizedFileURL
        lastListedExportDir = exportDir.standardizedFileURL
        workQueue.async { [weak self] in
            let snap = Self.scanWorkDir(
                workDir: workDir,
                exportDir: exportDir,
                calCacheDir: calCacheDir,
                eepromDir: eepromDir,
                resourceRoot: resourceRoot
            )
            Task { @MainActor [weak self] in
                guard let self, self.workDirListingGen == gen else { return }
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

    public func openRawAndProcess(_ url: URL, startPrescan: Bool = true) {
        AppLogger.shared.info("opening raw file \(url.path)", category: "ui")
        lastCompletedScanURL = nil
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
            let raws = Self.directNonPlanarRawFiles(in: url)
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
        roll.openPlanarFolder(dir)
        guard roll.openedURL == dir else { return }
        space = .frames
        if startPrescan {
            roll.runPrescan()
        }
    }

    /// Handles post-scan routing based on `batchScanStayInScan`: either stays in `.scan`
    /// publishing `lastCompletedScanURL`, or immediately opens the scan in `.frames`.
    public func completeScan(_ url: URL) {
        refreshWorkDirListingsAsync()
        if settingsStore.loadSettings().batchScanStayInScan {
            lastCompletedScanURL = url
            AppLogger.shared.info("scan complete (staying in scan): \(url.lastPathComponent)", category: "ui")
        } else {
            lastCompletedScanURL = nil
            openRawAndProcess(url)
        }
    }

    public func isSpaceBusy(_ s: AppSpace) -> Bool {
        switch s {
        case .scan: return scanner.hasActiveHardwareOperation
        case .frames, .adjust: return roll.isBusy
        case .export: return roll.isExporting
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
