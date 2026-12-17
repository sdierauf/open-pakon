import Foundation
import os

public enum LogLevel: Int, CaseIterable, Codable, Sendable, Comparable, Identifiable {
    case debug = 0
    case info = 1
    case warn = 2
    case error = 3

    public var id: Int { rawValue }

    public var name: String {
        switch self {
        case .debug: return "debug"
        case .info: return "info"
        case .warn: return "warn"
        case .error: return "error"
        }
    }

    public var label: String {
        switch self {
        case .debug: return "DEBUG"
        case .info: return "INFO"
        case .warn: return "WARN"
        case .error: return "ERROR"
        }
    }

    public init?(name: String) {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "debug": self = .debug
        case "info": self = .info
        case "warn", "warning": self = .warn
        case "error": self = .error
        default: return nil
        }
    }

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public final class AppLogger: @unchecked Sendable {
    public static let shared = AppLogger()
    public static let subsystem = "com.pakon.scanner"
    public static let maxFileBytes: UInt64 = 10 * 1024 * 1024
    public static let maxRingLines = 500

    private let lock = NSLock()
    private var logFileURL: URL?
    private var minLevel: LogLevel = .debug
    private var ring: [String] = []
    private var loggersByCategory: [String: Logger] = [:]
    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    public init() {}

    public func configure(logFileURL: URL, level: LogLevel) {
        let fm = FileManager.default
        try? fm.createDirectory(at: logFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        lock.lock()
        self.logFileURL = logFileURL
        self.minLevel = Self.effectiveLevel(requested: level)
        if !fm.fileExists(atPath: logFileURL.path) {
            fm.createFile(atPath: logFileURL.path, contents: nil)
        }
        lock.unlock()
    }

    public func setLevel(_ level: LogLevel) {
        lock.lock()
        self.minLevel = Self.effectiveLevel(requested: level)
        lock.unlock()
    }

    public var level: LogLevel {
        lock.lock()
        defer { lock.unlock() }
        return minLevel
    }

    public var currentLogFileURL: URL? {
        lock.lock()
        defer { lock.unlock() }
        return logFileURL
    }

    private static func effectiveLevel(requested: LogLevel) -> LogLevel {
        if let env = ProcessInfo.processInfo.environment["PAKON_DEBUG"],
           let v = Int(env), v >= 1 {
            return .debug
        }
        return requested
    }

    public func debug(_ message: String, category: String = "app") {
        log(.debug, category: category, message)
    }

    public func info(_ message: String, category: String = "app") {
        log(.info, category: category, message)
    }

    public func warn(_ message: String, category: String = "app") {
        log(.warn, category: category, message)
    }

    public func error(_ message: String, category: String = "app") {
        log(.error, category: category, message)
    }

    public func log(_ level: LogLevel, category: String = "app", _ message: String) {
        let cleaned = message.replacingOccurrences(of: "\r", with: "")
            .trimmingCharacters(in: .newlines)
        guard !cleaned.isEmpty else { return }

        lock.lock()
        let allowed = level >= minLevel
        let url = logFileURL
        let stamp = isoFormatter.string(from: Date())
        let line = "[\(stamp)] [\(level.label)] [\(category)] \(cleaned)"

        if allowed {
            ring.append(line)
            if ring.count > Self.maxRingLines {
                ring.removeFirst(ring.count - Self.maxRingLines)
            }
        }

        let osLog = loggersByCategory[category] ?? {
            let l = Logger(subsystem: Self.subsystem, category: category)
            loggersByCategory[category] = l
            return l
        }()

        if allowed, let url {
            appendLineToFile(line + "\n", url: url)
        }
        let echoStderr = allowed && (isatty(STDERR_FILENO) != 0 || ProcessInfo.processInfo.environment["PAKON_LOG_STDERR"] == "1")
        lock.unlock()

        guard allowed else { return }

        switch level {
        case .debug:
            osLog.debug("\(cleaned, privacy: .public)")
        case .info:
            osLog.info("\(cleaned, privacy: .public)")
        case .warn:
            osLog.warning("\(cleaned, privacy: .public)")
        case .error:
            osLog.error("\(cleaned, privacy: .public)")
        }

        if echoStderr {
            fputs(line + "\n", stderr)
            fflush(stderr)
        }
    }

    public func recentLines(limit: Int = 200) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        if limit >= ring.count { return ring }
        return Array(ring.suffix(limit))
    }

    public func clearLogFile() {
        lock.lock()
        defer { lock.unlock() }
        ring.removeAll()
        guard let url = logFileURL else { return }
        try? Data().write(to: url, options: .atomic)
    }

    private func appendLineToFile(_ line: String, url: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: Data(line.utf8))
            return
        }
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let sz = attrs[.size] as? UInt64,
           sz > Self.maxFileBytes {
            let rotated = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".1")
            try? fm.removeItem(at: rotated)
            try? fm.moveItem(at: url, to: rotated)
            fm.createFile(atPath: url.path, contents: Data(line.utf8))
            return
        }
        if let fh = try? FileHandle(forWritingTo: url) {
            defer { try? fh.close() }
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: Data(line.utf8))
            try? fh.synchronize()
        }
    }
}
