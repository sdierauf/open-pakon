import Foundation

public struct AppPaths: Equatable, Sendable {
    public let appSupportDir: URL
    public let settingsURL: URL
    public let firmwareLoadsURL: URL
    public let eepromDir: URL
    public let calCacheDir: URL
    public let logFileURL: URL
    public let defaultWorkDir: URL
    public let tempDir: URL
    public let resourceRoot: URL

    public init(
        appSupportDir: URL,
        logFileURL: URL,
        defaultWorkDir: URL,
        tempDir: URL,
        resourceRoot: URL
    ) {
        self.appSupportDir = appSupportDir
        self.settingsURL = appSupportDir.appendingPathComponent("settings.json")
        self.firmwareLoadsURL = appSupportDir.appendingPathComponent("firmware-loads.json")
        self.eepromDir = appSupportDir.appendingPathComponent("eeprom")
        self.calCacheDir = appSupportDir.appendingPathComponent("calcache")
        self.logFileURL = logFileURL
        self.defaultWorkDir = defaultWorkDir
        self.tempDir = tempDir
        self.resourceRoot = resourceRoot
    }

    public static func live(
        bundle: Bundle = .main,
        fileManager fm: FileManager = .default,
        environment env: [String: String] = ProcessInfo.processInfo.environment
    ) -> AppPaths {
        let home = fm.homeDirectoryForCurrentUser
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first ?? home.appendingPathComponent("Library")
        let defaultAppSupport = library.appendingPathComponent("Application Support/Pakon")
        let defaultLogs = library.appendingPathComponent("Logs/Pakon/pakon.log")
        let defaultWork = home.appendingPathComponent("pakon")
        let tempBase = fm.temporaryDirectory

        func envPath(_ key: String) -> String? {
            guard let raw = env[key], !raw.isEmpty else { return nil }
            return (raw as NSString).expandingTildeInPath
        }

        let replayDir = envPath("PAKON_REPLAY_DIR")
        let recordDir = envPath("PAKON_RECORD_DIR")
        let explicitAppSupport = envPath("PAKON_APP_SUPPORT_DIR")
        let explicitWorkDir = envPath("PAKON_WORK_DIR")
        let useLiveStateForRecord = env["PAKON_RECORD_USE_LIVE_STATE"] == "1"

        let appSupport: URL
        let logs: URL
        let workDir: URL
        let tempDir: URL

        if let explicitAppSupport {
            appSupport = URL(fileURLWithPath: explicitAppSupport, isDirectory: true)
            logs = appSupport.appendingPathComponent("pakon.log")
            workDir = explicitWorkDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? (replayDir != nil ? appSupport.appendingPathComponent("rolls", isDirectory: true) : defaultWork)
            tempDir = appSupport.appendingPathComponent("tmp", isDirectory: true)
        } else if replayDir != nil {
            // Replay must start from clean EEPROM/CalCache/settings state so it matches the recorded wire trace.
            let isolated = tempBase.appendingPathComponent("pakon-replay-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            appSupport = isolated
            logs = isolated.appendingPathComponent("pakon.log")
            workDir = explicitWorkDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? isolated.appendingPathComponent("rolls", isDirectory: true)
            tempDir = isolated.appendingPathComponent("tmp", isDirectory: true)
        } else if recordDir != nil && !useLiveStateForRecord {
            // Live capture defaults to clean app support state so full EEPROM read + calibration are captured in the trace,
            // while keeping the user's normal roll destination unless PAKON_WORK_DIR is set.
            let isolated = tempBase.appendingPathComponent("pakon-record-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
            appSupport = isolated
            logs = isolated.appendingPathComponent("pakon.log")
            workDir = explicitWorkDir.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultWork
            tempDir = isolated.appendingPathComponent("tmp", isDirectory: true)
        } else {
            appSupport = defaultAppSupport
            logs = defaultLogs
            workDir = explicitWorkDir.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultWork
            tempDir = tempBase.appendingPathComponent("pakon", isDirectory: true)
        }

        let root = discoverResourceRoot(bundle: bundle, fileManager: fm)
        return AppPaths(
            appSupportDir: appSupport,
            logFileURL: logs,
            defaultWorkDir: workDir,
            tempDir: tempDir,
            resourceRoot: root
        )
    }

    public func ensureDirectories(fileManager fm: FileManager = .default) {
        for dir in [appSupportDir, eepromDir, calCacheDir, logFileURL.deletingLastPathComponent(), defaultWorkDir, tempDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    public static func discoverResourceRoot(bundle: Bundle = .main, fileManager fm: FileManager = .default) -> URL {
        func isValidRoot(_ dir: URL) -> Bool {
            fm.fileExists(atPath: dir.appendingPathComponent("profiles").path) &&
                fm.fileExists(atPath: dir.appendingPathComponent("firmware").path)
        }

        if let envRoot = ProcessInfo.processInfo.environment["PAKON_ROOT"], !envRoot.isEmpty {
            let u = URL(fileURLWithPath: envRoot)
            if isValidRoot(u) { return u }
        }

        if let resURL = bundle.resourceURL, isValidRoot(resURL) {
            return resURL
        }

        var candidates: [URL] = []
        candidates.append(URL(fileURLWithPath: fm.currentDirectoryPath))
        if let execURL = bundle.executableURL {
            candidates.append(execURL.deletingLastPathComponent())
        }
        candidates.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent())

        for start in candidates {
            var cur = start.standardizedFileURL
            for _ in 0..<10 {
                if isValidRoot(cur) { return cur }
                let parent = cur.deletingLastPathComponent()
                if parent.path == cur.path { break }
                cur = parent
            }
        }
        return bundle.resourceURL ?? URL(fileURLWithPath: fm.currentDirectoryPath)
    }

    public static func clearTempDir(_ tempDir: URL, full: Bool, fileManager fm: FileManager = .default) {
        let keepNames: Set<String> = ["ribbon.npy", "ir_ribbon.npy", "ir_noise.npy"]
        guard fm.fileExists(atPath: tempDir.path) else { return }
        if full {
            guard let items = try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) else { return }
            for item in items { try? fm.removeItem(at: item) }
            return
        }
        guard let items = try? fm.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil) else { return }
        for item in items where !keepNames.contains(item.lastPathComponent) {
            try? fm.removeItem(at: item)
        }
    }

    public func firmwareURL(_ name: String) -> URL {
        resourceRoot.appendingPathComponent("firmware").appendingPathComponent(name)
    }
}

public enum WorkDirPaths {
    /// Single source of truth for per-format export subdirectory names shared by
    /// work-directory scanning (`WorkDirPaths`, `WorkDirIndexStore`) and export staging (`OrderManager`).
    public enum ExportFormatSubdir: String, CaseIterable, Sendable {
        case jpeg = "jpeg"
        case tiff = "tiff"
        case raw = "raw"
        case nlp = "nlp"
        case rawTiff = "raw_tiff"
        case planar = "planar"
    }

    public static let exportFormatSubdirs: [String] = ExportFormatSubdir.allCases.map(\.rawValue)
    public static let exportFormatSubdirSet: Set<String> = Set(exportFormatSubdirs)

    public static func isSkippableWorkSubdir(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        return name.hasPrefix(".") ||
            lower == "calcache" ||
            url.pathExtension.lowercased() == "app" ||
            exportFormatSubdirSet.contains(lower)
    }

    public static func nestedRollFolder(for rawURL: URL, in workDir: URL) -> URL? {
        let workPath = workDir.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedParent = rawURL.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent()
        let grandParentPath = resolvedParent.deletingLastPathComponent().path
        guard resolvedParent.path != workPath, grandParentPath == workPath else { return nil }
        let parent = rawURL.standardizedFileURL.deletingLastPathComponent()
        guard !isSkippableWorkSubdir(parent) else { return nil }
        return parent
    }
}
