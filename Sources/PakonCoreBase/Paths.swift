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

    public static func live(bundle: Bundle = .main, fileManager fm: FileManager = .default) -> AppPaths {
        let home = fm.homeDirectoryForCurrentUser
        let library = fm.urls(for: .libraryDirectory, in: .userDomainMask).first ?? home.appendingPathComponent("Library")
        let appSupport = library.appendingPathComponent("Application Support/Pakon")
        let logs = library.appendingPathComponent("Logs/Pakon/pakon.log")
        let workDir = home.appendingPathComponent("pakon")
        let tempDir = fm.temporaryDirectory.appendingPathComponent("pakon", isDirectory: true)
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

public enum OrderError: Error, LocalizedError, Equatable {
    case invalidName(String)

    public var errorDescription: String? {
        switch self {
        case .invalidName(let s): return s
        }
    }
}

public enum OrderManager {
    private static let reservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    public static func validateCustomName(_ raw: String) throws -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw OrderError.invalidName("Order name cannot be empty.")
        }
        guard name.count <= 64 else {
            throw OrderError.invalidName("Order name must be 64 characters or fewer.")
        }
        guard !name.hasPrefix(".") && !name.hasSuffix(".") else {
            throw OrderError.invalidName("Order name cannot start or end with '.'.")
        }
        for scalar in name.unicodeScalars {
            let isAlnum = CharacterSet.alphanumerics.contains(scalar)
            let isAllowedPunct = scalar == " " || scalar == "-" || scalar == "_" || scalar == "."
            guard isAlnum || isAllowedPunct else {
                throw OrderError.invalidName("Order name contains unsupported character '\(scalar)'.")
            }
        }
        let baseUpper = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map { String($0).uppercased() } ?? name.uppercased()
        if reservedNames.contains(baseUpper) {
            throw OrderError.invalidName("'\(name)' is a reserved folder name.")
        }
        return name
    }

    public static func nextSequentialOrderURL(in workDir: URL, fileManager fm: FileManager = .default) -> URL {
        var maxNum: UInt64 = 0
        if let items = try? fm.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil) {
            for item in items {
                let name = item.lastPathComponent
                if name.count == 6, name.allSatisfy({ $0.isASCII && $0.isNumber }), let n = UInt64(name) {
                    if n > maxNum { maxNum = n }
                }
            }
        }
        let next = String(format: "%06llu", maxNum + 1)
        return workDir.appendingPathComponent(next)
    }

    public static func resolveOrderDirectory(in workDir: URL, requestedName: String?, fileManager fm: FileManager = .default) throws -> URL {
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        guard let raw = requestedName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nextSequentialOrderURL(in: workDir, fileManager: fm)
        }
        let baseName = try validateCustomName(raw)
        var candidate = workDir.appendingPathComponent(baseName)
        if !fm.fileExists(atPath: candidate.path) {
            return candidate
        }
        var suffix = 2
        while true {
            candidate = workDir.appendingPathComponent("\(baseName)-\(suffix)")
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    public static func cleanupStaleFrames(in outDir: URL, fileManager fm: FileManager = .default) {
        let subDirs = ["jpeg", "tiff", "raw", "nlp", "raw_tiff", "planar"]
        for sub in subDirs {
            let dir = outDir.appendingPathComponent(sub)
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for item in items where item.lastPathComponent.hasPrefix("frame_") {
                try? fm.removeItem(at: item)
            }
        }
        let cs = outDir.appendingPathComponent("contact_sheet.jpg")
        if fm.fileExists(atPath: cs.path) {
            try? fm.removeItem(at: cs)
        }
    }
}

public enum WorkDirPaths {
    public static let exportFormatSubdirs = ["jpeg", "tiff", "raw", "nlp", "raw_tiff", "planar"]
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
