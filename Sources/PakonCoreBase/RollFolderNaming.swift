import Foundation
#if canImport(Darwin)
import Darwin
#endif

public enum OrderError: Error, LocalizedError, Equatable, Sendable {
    case invalidName(String)
    case symlinkBlocked(String)

    public var errorDescription: String? {
        switch self {
        case .invalidName(let s): return s
        case .symlinkBlocked(let s): return s
        }
    }
}

public struct ScanRollFolderPreview: Equatable, Sendable {
    public let nextSequentialNumber: String
    public let folderURL: URL?
    public let folderName: String
    public let collidedFrom: String?
    public let validationError: String?

    public init(
        nextSequentialNumber: String,
        folderURL: URL?,
        folderName: String,
        collidedFrom: String? = nil,
        validationError: String? = nil
    ) {
        self.nextSequentialNumber = nextSequentialNumber
        self.folderURL = folderURL
        self.folderName = folderName
        self.collidedFrom = collidedFrom
        self.validationError = validationError
    }
}

public enum RollFolderNaming {
    public static let maxNameLength = 64
    public static let maxUTF8ByteLength = 255

    private static let reservedNames: Set<String> = [
        "CON", "PRN", "AUX", "NUL",
        "COM0", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
        "LPT0", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
    ]

    public static func assertNoSymlink(at url: URL) throws(OrderError) {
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

    public static func validateCustomName(
        _ raw: String,
        subject: String = "Order name",
        disallowSkippableWorkSubdirs: Bool = false
    ) throws(OrderError) -> String {
        let name = raw
            .precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw OrderError.invalidName("\(subject) cannot be empty.")
        }
        guard name.count <= maxNameLength else {
            throw OrderError.invalidName("\(subject) must be \(maxNameLength) characters or fewer.")
        }
        guard name.utf8.count <= maxUTF8ByteLength else {
            throw OrderError.invalidName("\(subject) exceeds the \(maxUTF8ByteLength)-byte filename limit.")
        }
        guard !name.hasPrefix(".") && !name.hasSuffix(".") else {
            throw OrderError.invalidName("\(subject) cannot start or end with '.'.")
        }
        for scalar in name.unicodeScalars {
            let isAlnum = CharacterSet.alphanumerics.contains(scalar)
            let isAllowedPunct = scalar == " " || scalar == "-" || scalar == "_" || scalar == "."
            guard isAlnum || isAllowedPunct else {
                throw OrderError.invalidName("\(subject) contains unsupported character '\(scalar)'.")
            }
        }
        let baseUpper = name
            .split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            .first
            .map { String($0).trimmingCharacters(in: .whitespaces).uppercased() } ?? name.uppercased()
        if reservedNames.contains(baseUpper) {
            throw OrderError.invalidName("'\(name)' is a reserved folder name.")
        }
        if disallowSkippableWorkSubdirs {
            let candidate = URL(fileURLWithPath: "/").appendingPathComponent(name)
            if WorkDirPaths.isSkippableWorkSubdir(candidate) {
                throw OrderError.invalidName("'\(name)' is reserved for export/system folders; choose another roll name.")
            }
        }
        return name
    }

    public static func validateScanRollName(_ raw: String) throws(OrderError) -> String {
        try validateCustomName(raw, subject: "Roll name", disallowSkippableWorkSubdirs: true)
    }

    /// Builds a collision-suffixed candidate name (`<base>-<suffix>`) that stays within
    /// `maxNameLength` characters and `maxUTF8ByteLength` UTF-8 bytes so it remains valid
    /// for both scan roll folders and downstream export order names.
    public static func collisionCandidateName(base: String, suffix: Int) -> String {
        let suffixPart = "-\(suffix)"
        let maxBaseChars = max(1, maxNameLength - suffixPart.count)
        let maxBaseBytes = max(1, maxUTF8ByteLength - suffixPart.utf8.count)
        var trimmed = String(base.prefix(maxBaseChars))
        while trimmed.utf8.count > maxBaseBytes && !trimmed.isEmpty {
            trimmed.removeLast()
        }
        trimmed = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r"))
        if trimmed.isEmpty {
            trimmed = "roll"
        }
        return "\(trimmed)\(suffixPart)"
    }

    public static func nextSequentialNumber(
        in workDir: URL,
        fileManager fm: FileManager = .default
    ) -> UInt64 {
        var maxNum: UInt64 = 0
        if let items = try? fm.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil) {
            for item in items {
                let name = item.lastPathComponent
                if name.count == 6, name.allSatisfy({ $0.isASCII && $0.isNumber }), let n = UInt64(name) {
                    if n > maxNum { maxNum = n }
                }
            }
        }
        var next = maxNum &+ 1
        while entryExists(at: workDir.appendingPathComponent(formatSequentialNumber(next))) {
            next &+= 1
        }
        return next
    }

    public static func formatSequentialNumber(_ n: UInt64) -> String {
        String(format: "%06llu", n)
    }

    public static func nextSequentialOrderURL(
        in workDir: URL,
        fileManager fm: FileManager = .default
    ) -> URL {
        let next = nextSequentialNumber(in: workDir, fileManager: fm)
        return workDir.appendingPathComponent(formatSequentialNumber(next))
    }

    /// Returns `true` if any filesystem entry (including a broken symlink) exists at `url`.
    public static func entryExists(at url: URL) -> Bool {
        var path = url.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        var st = stat()
        return lstat(path, &st) == 0
    }

    private static func validateWorkDirForPreview(_ workDir: URL) -> String? {
        var path = workDir.path
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        var st = stat()
        if lstat(path, &st) == 0 {
            let mode = st.st_mode & S_IFMT
            if mode == S_IFLNK {
                return "Refusing to follow symbolic link at '\(workDir.lastPathComponent)'."
            }
            if mode != S_IFDIR {
                return "Work folder '\(workDir.lastPathComponent)' is not a directory."
            }
        }
        return nil
    }

    /// Side-effect-free preview of the roll folder that will be created for the next scan.
    public static func previewScanRollFolder(
        in workDir: URL,
        requestedName: String?,
        fileManager fm: FileManager = .default
    ) -> ScanRollFolderPreview {
        if let workDirErr = validateWorkDirForPreview(workDir) {
            return ScanRollFolderPreview(
                nextSequentialNumber: formatSequentialNumber(1),
                folderURL: nil,
                folderName: "",
                collidedFrom: nil,
                validationError: workDirErr
            )
        }
        let seqStr = formatSequentialNumber(nextSequentialNumber(in: workDir, fileManager: fm))
        let trimmed = requestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            return ScanRollFolderPreview(
                nextSequentialNumber: seqStr,
                folderURL: workDir.appendingPathComponent(seqStr),
                folderName: seqStr,
                collidedFrom: nil,
                validationError: nil
            )
        }
        let baseName: String
        do {
            baseName = try validateScanRollName(trimmed)
        } catch {
            return ScanRollFolderPreview(
                nextSequentialNumber: seqStr,
                folderURL: nil,
                folderName: "",
                collidedFrom: nil,
                validationError: error.localizedDescription
            )
        }
        let direct = workDir.appendingPathComponent(baseName)
        if !entryExists(at: direct) {
            return ScanRollFolderPreview(
                nextSequentialNumber: seqStr,
                folderURL: direct,
                folderName: baseName,
                collidedFrom: nil,
                validationError: nil
            )
        }
        var suffix = 2
        while true {
            let candidateName = collisionCandidateName(base: baseName, suffix: suffix)
            let candidate = workDir.appendingPathComponent(candidateName)
            if !entryExists(at: candidate) {
                return ScanRollFolderPreview(
                    nextSequentialNumber: seqStr,
                    folderURL: candidate,
                    folderName: candidateName,
                    collidedFrom: baseName,
                    validationError: nil
                )
            }
            suffix += 1
        }
    }

    /// Atomically creates and returns a fresh roll directory inside `workDir`.
    /// Opens `workDir` with `O_DIRECTORY | O_NOFOLLOW` and calls POSIX `mkdirat`
    /// so symlinks at `workDir` are blocked atomically, symlinks at collided child
    /// names yield `EEXIST` without being followed, and concurrent writers never collide.
    public static func allocateScanRollDirectory(
        in workDir: URL,
        requestedName: String?,
        fileManager fm: FileManager = .default
    ) throws -> (directory: URL, collidedFrom: String?) {
        let trimmed = requestedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let validatedCustom: String? = trimmed.isEmpty ? nil : try validateScanRollName(trimmed)

        try assertNoSymlink(at: workDir)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

        let dirfd = workDir.path.withCString { cPath in
            open(cPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        if dirfd < 0 {
            let err = errno
            if err == ELOOP {
                throw OrderError.symlinkBlocked("Refusing to follow symbolic link at '\(workDir.lastPathComponent)'.")
            }
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(err),
                userInfo: [
                    NSLocalizedDescriptionKey: "Could not open work folder '\(workDir.lastPathComponent)': \(String(cString: strerror(err)))"
                ]
            )
        }
        defer { close(dirfd) }

        func tryCreateExclusive(_ name: String) throws -> Bool {
            let result = name.withCString { cName in
                mkdirat(dirfd, cName, 0o755)
            }
            if result == 0 {
                return true
            }
            let err = errno
            if err == EEXIST {
                return false
            }
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(err),
                userInfo: [
                    NSLocalizedDescriptionKey: "Could not create roll folder '\(name)': \(String(cString: strerror(err)))"
                ]
            )
        }

        if let baseName = validatedCustom {
            if try tryCreateExclusive(baseName) {
                return (workDir.appendingPathComponent(baseName), nil)
            }
            var suffix = 2
            while true {
                let candidateName = collisionCandidateName(base: baseName, suffix: suffix)
                if try tryCreateExclusive(candidateName) {
                    return (workDir.appendingPathComponent(candidateName), baseName)
                }
                suffix += 1
            }
        }

        var seq = nextSequentialNumber(in: workDir, fileManager: fm)
        while true {
            let candidateName = formatSequentialNumber(seq)
            if try tryCreateExclusive(candidateName) {
                return (workDir.appendingPathComponent(candidateName), nil)
            }
            seq &+= 1
        }
    }
}
