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
    private static let errorSyncIntervalNs: UInt64 = 250_000_000

    private let lock = NSLock()
    private let ioQueue = DispatchQueue(label: "com.pakon.scanner.logger.io", qos: .utility)
    private var logFileURL: URL?
    private var minLevel: LogLevel = .debug
    private var ring: [String?] = Array(repeating: nil, count: maxRingLines)
    private var ringHead: Int = 0
    private var ringCount: Int = 0
    private var loggersByCategory: [String: Logger] = [:]
    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let stderrEchoEnabled: Bool = {
        isatty(STDERR_FILENO) != 0 || ProcessInfo.processInfo.environment["PAKON_LOG_STDERR"] == "1"
    }()

    // Owned exclusively by ioQueue:
    private var ioFileURL: URL?
    private var ioFileHandle: FileHandle?
    private var ioWrittenBytes: UInt64 = 0
    private var ioLastSyncNs: UInt64 = 0
    private var ioPendingSync = false
    private var ioSyncWorkItem: DispatchWorkItem?

    public init() {}

    deinit {
        try? ioFileHandle?.close()
    }

    public func configure(logFileURL: URL, level: LogLevel) {
        let fm = FileManager.default
        try? fm.createDirectory(at: logFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        lock.lock()
        self.logFileURL = logFileURL
        self.minLevel = Self.effectiveLevel(requested: level)
        lock.unlock()

        ioQueue.sync {
            self.closeHandleOnIOQueue()
            self.ioFileURL = logFileURL
            if !fm.fileExists(atPath: logFileURL.path) {
                fm.createFile(atPath: logFileURL.path, contents: nil)
            }
            self.openHandleIfNeededOnIOQueue()
        }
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
        guard level >= minLevel else {
            lock.unlock()
            return
        }
        let stamp = isoFormatter.string(from: Date())
        let line = "[\(stamp)] [\(level.label)] [\(category)] \(cleaned)"

        if ringCount < Self.maxRingLines {
            let idx = (ringHead + ringCount) % Self.maxRingLines
            ring[idx] = line
            ringCount += 1
        } else {
            ring[ringHead] = line
            ringHead = (ringHead + 1) % Self.maxRingLines
        }

        let osLog = loggersByCategory[category] ?? {
            let l = Logger(subsystem: Self.subsystem, category: category)
            loggersByCategory[category] = l
            return l
        }()

        let hasLogFile = logFileURL != nil
        lock.unlock()

        let echoStderr = Self.stderrEchoEnabled
        if hasLogFile || echoStderr {
            let payload = hasLogFile ? Data((line + "\n").utf8) : Data()
            let syncAfterWrite = (level == .error)
            ioQueue.async {
                if hasLogFile {
                    self.writeToFileOnIOQueue(payload, sync: syncAfterWrite)
                }
                if echoStderr {
                    fputs(line + "\n", stderr)
                    fflush(stderr)
                }
            }
        }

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
    }

    public func recentLines(limit: Int = 200) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        let count = min(max(0, limit), ringCount)
        guard count > 0 else { return [] }
        let startOffset = ringCount - count
        var out: [String] = []
        out.reserveCapacity(count)
        for i in 0..<count {
            let idx = (ringHead + startOffset + i) % Self.maxRingLines
            if let s = ring[idx] {
                out.append(s)
            }
        }
        return out
    }

    public func flush() {
        ioQueue.sync {
            self.ioSyncWorkItem?.cancel()
            self.ioSyncWorkItem = nil
            self.ioPendingSync = false
            try? self.ioFileHandle?.synchronize()
            self.ioLastSyncNs = DispatchTime.now().uptimeNanoseconds
        }
    }

    public func readFileTailAsync(maxBytes: Int = 65536, completion: @escaping @Sendable (String) -> Void) {
        ioQueue.async { [weak self] in
            guard let self, let url = self.ioFileURL, let fh = try? FileHandle(forReadingFrom: url) else {
                completion("")
                return
            }
            defer { try? fh.close() }
            let end = (try? fh.seekToEnd()) ?? 0
            let take = UInt64(max(0, maxBytes))
            if end > take {
                try? fh.seek(toOffset: end - take)
            } else {
                try? fh.seek(toOffset: 0)
            }
            let data = (try? fh.readToEnd()) ?? Data()
            completion(String(decoding: data, as: UTF8.self))
        }
    }

    public func readFileTail(maxBytes: Int = 65536) -> String {
        ioQueue.sync {
            guard let url = self.ioFileURL else { return "" }
            guard let fh = try? FileHandle(forReadingFrom: url) else { return "" }
            defer { try? fh.close() }
            let end = (try? fh.seekToEnd()) ?? 0
            let start = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
            try? fh.seek(toOffset: start)
            let data = (try? fh.readToEnd()) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }

    private func clearRingUnlocked() {
        ring = Array(repeating: nil, count: Self.maxRingLines)
        ringHead = 0
        ringCount = 0
    }

    public func clearLogFile() {
        lock.lock()
        clearRingUnlocked()
        lock.unlock()

        ioQueue.sync {
            self.closeHandleOnIOQueue()
            guard let url = self.ioFileURL else { return }
            try? Data().write(to: url, options: .atomic)
            self.openHandleIfNeededOnIOQueue()
            try? self.ioFileHandle?.synchronize()
            self.ioLastSyncNs = DispatchTime.now().uptimeNanoseconds
        }
    }

    public func clearLogFileAsync() {
        lock.lock()
        clearRingUnlocked()
        lock.unlock()

        ioQueue.async {
            self.closeHandleOnIOQueue()
            guard let url = self.ioFileURL else { return }
            try? Data().write(to: url, options: .atomic)
            self.openHandleIfNeededOnIOQueue()
            try? self.ioFileHandle?.synchronize()
            self.ioLastSyncNs = DispatchTime.now().uptimeNanoseconds
        }
    }

    private func closeHandleOnIOQueue() {
        ioSyncWorkItem?.cancel()
        ioSyncWorkItem = nil
        ioPendingSync = false
        if let fh = ioFileHandle {
            try? fh.close()
            ioFileHandle = nil
        }
        ioWrittenBytes = 0
    }

    private func openHandleIfNeededOnIOQueue() {
        guard ioFileHandle == nil, let url = ioFileURL else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        if let fh = try? FileHandle(forWritingTo: url) {
            let offset = (try? fh.seekToEnd()) ?? 0
            ioFileHandle = fh
            ioWrittenBytes = offset
        }
    }

    private func writeToFileOnIOQueue(_ data: Data, sync: Bool) {
        guard let url = ioFileURL else { return }
        if ioFileHandle == nil {
            openHandleIfNeededOnIOQueue()
        }
        if ioWrittenBytes > Self.maxFileBytes {
            closeHandleOnIOQueue()
            let fm = FileManager.default
            let rotated = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".1")
            if rename(url.path, rotated.path) == 0 {
                fm.createFile(atPath: url.path, contents: nil)
            }
            openHandleIfNeededOnIOQueue()
        }
        guard let fh = ioFileHandle else { return }
        do {
            try fh.write(contentsOf: data)
            ioWrittenBytes += UInt64(data.count)
            if sync {
                let now = DispatchTime.now().uptimeNanoseconds
                let elapsed = (ioLastSyncNs > 0 && now >= ioLastSyncNs) ? (now - ioLastSyncNs) : Self.errorSyncIntervalNs
                if elapsed >= Self.errorSyncIntervalNs {
                    ioSyncWorkItem?.cancel()
                    ioSyncWorkItem = nil
                    ioPendingSync = false
                    try fh.synchronize()
                    ioLastSyncNs = now
                } else {
                    ioPendingSync = true
                    if ioSyncWorkItem == nil {
                        let remainingNs = Self.errorSyncIntervalNs - elapsed
                        let item = DispatchWorkItem { [weak self] in
                            guard let self else { return }
                            self.ioSyncWorkItem = nil
                            guard self.ioPendingSync, let fh = self.ioFileHandle else { return }
                            self.ioPendingSync = false
                            try? fh.synchronize()
                            self.ioLastSyncNs = DispatchTime.now().uptimeNanoseconds
                        }
                        ioSyncWorkItem = item
                        ioQueue.asyncAfter(
                            deadline: .now() + .nanoseconds(Int(min(remainingNs, UInt64(Int.max)))),
                            execute: item
                        )
                    }
                }
            }
        } catch {
            closeHandleOnIOQueue()
        }
    }
}
