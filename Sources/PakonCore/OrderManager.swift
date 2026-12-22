import Foundation
import PakonImageCore

public enum OrderError: Error, LocalizedError, Equatable {
    case invalidName(String)
    case symlinkBlocked(String)

    public var errorDescription: String? {
        switch self {
        case .invalidName(let s): return s
        case .symlinkBlocked(let s): return s
        }
    }
}

public enum OrderManager {
    private static let reservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM0", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT0", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    public static func assertNoSymlink(at url: URL) throws {
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        var st = stat()
        if lstat(path, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                throw OrderError.symlinkBlocked("Refusing to follow symbolic link at '\(url.lastPathComponent)'.")
            }
        }
    }

    public static func isExportedFrameFilename(_ name: String) -> Bool {
        guard name.hasPrefix("frame_") else { return false }
        let rest = name.dropFirst("frame_".count)
        guard let dotIndex = rest.firstIndex(of: ".") else { return false }
        let digits = rest[..<dotIndex]
        let ext = rest[rest.index(after: dotIndex)...]
        return !digits.isEmpty
            && digits.allSatisfy({ $0.isASCII && $0.isNumber })
            && !ext.isEmpty
            && !ext.contains(".")
    }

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
        let baseUpper = name.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map { String($0).trimmingCharacters(in: .whitespaces).uppercased() } ?? name.uppercased()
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

    private static let orderedFormats: [ExportFormat] = [.jpeg, .tiff, .raw, .contact, .nlp, .rawTiff, .planar]

    public static func subdirName(for format: ExportFormat) -> String? {
        switch format {
        case .jpeg: return "jpeg"
        case .tiff: return "tiff"
        case .raw: return "raw"
        case .nlp: return "nlp"
        case .rawTiff: return "raw_tiff"
        case .planar: return "planar"
        case .contact: return nil
        }
    }

    public static func displayName(for format: ExportFormat) -> String {
        switch format {
        case .jpeg: return "JPEG"
        case .tiff: return "TIFF"
        case .raw: return "Raw DNG"
        case .nlp: return "NLP TIFF"
        case .rawTiff: return "Raw TIFF"
        case .planar: return "Planar RAW"
        case .contact: return "Contact Sheet"
        }
    }

    public static func formatListDescription(_ formats: Set<ExportFormat>) -> String {
        orderedFormats
            .filter { formats.contains($0) }
            .map(displayName(for:))
            .joined(separator: ", ")
    }

    public static func existingExportFormats(in outDir: URL, fileManager fm: FileManager = .default) -> Set<ExportFormat> {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: outDir.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }
        var found: Set<ExportFormat> = []
        for format in orderedFormats {
            guard let sub = subdirName(for: format) else { continue }
            let dir = outDir.appendingPathComponent(sub)
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            if items.contains(where: { isExportedFrameFilename($0.lastPathComponent) }) {
                found.insert(format)
            }
        }
        let cs = outDir.appendingPathComponent("contact_sheet.jpg")
        var csIsDir: ObjCBool = false
        if fm.fileExists(atPath: cs.path, isDirectory: &csIsDir), !csIsDir.boolValue {
            found.insert(.contact)
        }
        return found
    }

    public static func validateExportTarget(outDir: URL, formats: Set<ExportFormat>) throws {
        try assertNoSymlink(at: outDir.deletingLastPathComponent())
        try assertNoSymlink(at: outDir)
        for format in orderedFormats where formats.contains(format) {
            if let sub = subdirName(for: format) {
                try assertNoSymlink(at: outDir.appendingPathComponent(sub))
            } else if format == .contact {
                try assertNoSymlink(at: outDir.appendingPathComponent("contact_sheet.jpg"))
            }
        }
    }

    public static func resolveOrderDirectory(
        in workDir: URL,
        requestedName: String?,
        overwriteExisting: Bool = true,
        fileManager fm: FileManager = .default
    ) throws -> URL {
        try assertNoSymlink(at: workDir)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        guard let raw = requestedName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nextSequentialOrderURL(in: workDir, fileManager: fm)
        }
        let baseName = try validateCustomName(raw)
        let direct = workDir.appendingPathComponent(baseName)
        try assertNoSymlink(at: direct)
        if overwriteExisting {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: direct.path, isDirectory: &isDir), !isDir.boolValue {
                throw OrderError.invalidName("A file named '\(baseName)' already exists in the export folder.")
            }
            return direct
        }
        if !fm.fileExists(atPath: direct.path) {
            return direct
        }
        var suffix = 2
        while true {
            let candidate = workDir.appendingPathComponent("\(baseName)-\(suffix)")
            try assertNoSymlink(at: candidate)
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    public static func createStagingDirectory(
        beside outDir: URL,
        fileManager fm: FileManager = .default
    ) throws -> URL {
        let parent = outDir.deletingLastPathComponent()
        try assertNoSymlink(at: parent)
        try assertNoSymlink(at: outDir)
        let staging = parent.appendingPathComponent(".\(outDir.lastPathComponent).staging.\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        return staging
    }

    private static func preserveNonExportedEntries(
        from existingDir: URL,
        into stagedDir: URL,
        fileManager fm: FileManager
    ) throws {
        let items = try fm.contentsOfDirectory(at: existingDir, includingPropertiesForKeys: nil)
        for item in items {
            let name = item.lastPathComponent
            if isExportedFrameFilename(name) { continue }
            let dest = stagedDir.appendingPathComponent(name)
            if fm.fileExists(atPath: dest.path) { continue }
            try fm.copyItem(at: item, to: dest)
        }
    }

    public static func commitStagedExport(
        from stagingDir: URL,
        to outDir: URL,
        formats: Set<ExportFormat>,
        fileManager fm: FileManager = .default
    ) throws {
        try commitStagedExport(
            from: stagingDir,
            to: outDir,
            formats: formats,
            fileManager: fm,
            moveItem: { src, dst in try fm.moveItem(at: src, to: dst) }
        )
    }

    internal static func commitStagedExport(
        from stagingDir: URL,
        to outDir: URL,
        formats: Set<ExportFormat>,
        fileManager fm: FileManager = .default,
        moveItem: (URL, URL) throws -> Void
    ) throws {
        var swapped: [(dst: URL, backup: URL?)] = []
        var rollbackSucceeded = true
        do {
            try validateExportTarget(outDir: outDir, formats: formats)
            try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

            for format in orderedFormats where formats.contains(format) {
                let staged: URL
                let dst: URL
                let backup: URL
                let isSubdir: Bool
                if let sub = subdirName(for: format) {
                    staged = stagingDir.appendingPathComponent(sub)
                    dst = outDir.appendingPathComponent(sub)
                    backup = stagingDir.appendingPathComponent(".backup-\(sub)")
                    isSubdir = true
                } else if format == .contact {
                    staged = stagingDir.appendingPathComponent("contact_sheet.jpg")
                    dst = outDir.appendingPathComponent("contact_sheet.jpg")
                    backup = stagingDir.appendingPathComponent(".backup-contact_sheet.jpg")
                    isSubdir = false
                } else {
                    continue
                }
                guard fm.fileExists(atPath: staged.path) else { continue }
                if isSubdir, fm.fileExists(atPath: dst.path) {
                    try preserveNonExportedEntries(from: dst, into: staged, fileManager: fm)
                }
                var backupUsed: URL? = nil
                if fm.fileExists(atPath: dst.path) {
                    try moveItem(dst, backup)
                    backupUsed = backup
                }
                do {
                    try moveItem(staged, dst)
                    swapped.append((dst: dst, backup: backupUsed))
                } catch {
                    if let b = backupUsed {
                        do {
                            try fm.moveItem(at: b, to: dst)
                        } catch {
                            rollbackSucceeded = false
                            AppLogger.shared.error(
                                "export rollback failed restoring \(b.path) -> \(dst.path): \(error.localizedDescription); backups retained in \(stagingDir.path)",
                                category: "image"
                            )
                        }
                    }
                    throw error
                }
            }
        } catch {
            for entry in swapped.reversed() {
                var displaced: URL? = nil
                if fm.fileExists(atPath: entry.dst.path) {
                    let tmp = stagingDir.appendingPathComponent(".rollback-\(UUID().uuidString)")
                    do {
                        try fm.moveItem(at: entry.dst, to: tmp)
                        displaced = tmp
                    } catch {
                        rollbackSucceeded = false
                        AppLogger.shared.error(
                            "export rollback failed moving aside \(entry.dst.path): \(error.localizedDescription); backups retained in \(stagingDir.path)",
                            category: "image"
                        )
                        continue
                    }
                }
                if let b = entry.backup {
                    do {
                        try fm.moveItem(at: b, to: entry.dst)
                        if let d = displaced {
                            try? fm.removeItem(at: d)
                        }
                    } catch {
                        rollbackSucceeded = false
                        if let d = displaced {
                            try? fm.moveItem(at: d, to: entry.dst)
                        }
                        AppLogger.shared.error(
                            "export rollback failed restoring \(b.path) -> \(entry.dst.path): \(error.localizedDescription); backups retained in \(stagingDir.path)",
                            category: "image"
                        )
                    }
                } else if let d = displaced {
                    try? fm.removeItem(at: d)
                }
            }
            if rollbackSucceeded {
                try? fm.removeItem(at: stagingDir)
            } else {
                AppLogger.shared.error(
                    "export rollback incomplete; preserving staging directory at \(stagingDir.path) to protect backups",
                    category: "image"
                )
            }
            throw error
        }
        try? fm.removeItem(at: stagingDir)
    }

    public static func cleanupStaleFrames(
        in outDir: URL,
        formats: Set<ExportFormat>? = nil,
        fileManager fm: FileManager = .default
    ) throws {
        let targetFormats = formats ?? Set(orderedFormats)
        try validateExportTarget(outDir: outDir, formats: targetFormats)
        for format in orderedFormats where targetFormats.contains(format) {
            guard let sub = subdirName(for: format) else { continue }
            let dir = outDir.appendingPathComponent(sub)
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for item in items where isExportedFrameFilename(item.lastPathComponent) {
                try assertNoSymlink(at: item)
                try? fm.removeItem(at: item)
            }
        }
        if targetFormats.contains(.contact) {
            let cs = outDir.appendingPathComponent("contact_sheet.jpg")
            if fm.fileExists(atPath: cs.path) {
                try assertNoSymlink(at: cs)
                try? fm.removeItem(at: cs)
            }
        }
    }
}
