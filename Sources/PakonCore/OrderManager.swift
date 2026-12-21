import Foundation
import PakonImageCore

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
            if items.contains(where: { $0.lastPathComponent.hasPrefix("frame_") }) {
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

    public static func resolveOrderDirectory(
        in workDir: URL,
        requestedName: String?,
        overwriteExisting: Bool = true,
        fileManager fm: FileManager = .default
    ) throws -> URL {
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        guard let raw = requestedName?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nextSequentialOrderURL(in: workDir, fileManager: fm)
        }
        let baseName = try validateCustomName(raw)
        let direct = workDir.appendingPathComponent(baseName)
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
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    public static func cleanupStaleFrames(
        in outDir: URL,
        formats: Set<ExportFormat>? = nil,
        fileManager fm: FileManager = .default
    ) {
        let targetFormats = formats ?? Set(orderedFormats)
        for format in orderedFormats where targetFormats.contains(format) {
            guard let sub = subdirName(for: format) else { continue }
            let dir = outDir.appendingPathComponent(sub)
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for item in items where item.lastPathComponent.hasPrefix("frame_") {
                try? fm.removeItem(at: item)
            }
        }
        if targetFormats.contains(.contact) {
            let cs = outDir.appendingPathComponent("contact_sheet.jpg")
            if fm.fileExists(atPath: cs.path) {
                try? fm.removeItem(at: cs)
            }
        }
    }
}
