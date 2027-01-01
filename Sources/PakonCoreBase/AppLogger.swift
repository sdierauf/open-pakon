import Foundation
import os
import Synchronization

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

public final class AppLogger: Sendable {
    public static let shared = AppLogger()
    public static let subsystem = "com.pakon.scanner"
    public static let maxFileBytes: UInt64 = 10 * 1024 * 1024
    public static let maxRingLines = 500
    private static let errorSyncIntervalNs: UInt64 = 250_000_000

    private struct LogState {
        var logFileURL: URL?
        var minLevel: LogLevel = .debug
        var ring: [String?] = Array(repeating: nil, count: AppLogger.maxRingLines)
        var ringHead: Int = 0
        var ringCount: Int = 0
        var loggersByCategory: [String: Logger] = [:]
        let isoFormatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()

        mutating func clearRing() {
            ring = Array(repeating: nil, count: AppLogger.maxRingLines)
            ringHead = 0
            ringCount = 0
        }
    }

    private struct IOState {
        var fileURL: URL?
        var fileHandle: FileHandle?
        var writtenBytes: UInt64 = 0
        var lastSyncNs: UInt64 = 0
        var pendingSync = false
        var syncWorkItem: DispatchWorkItem?

        mutating func closeHandle() {
            syncWorkItem?.cancel()
            syncWorkItem = nil
            pendingSync = false
            if let fh = fileHandle {
                try? fh.close()
                fileHandle = nil
            }
            writtenBytes = 0
        }

        mutating func openHandleIfNeeded() {
            guard fileHandle == nil, let url = fileURL else { return }
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil)
            }
            if let fh = try? FileHandle(forWritingTo: url) {
                let offset = (try? fh.seekToEnd()) ?? 0
                fileHandle = fh
                writtenBytes = offset
            }
        }
    }

    private let state = Mutex(LogState())
    private let ioState = Mutex(IOState())
    private let ioQueue = DispatchQueue(label: "com.pakon.scanner.logger.io", qos: .utility)

    private static let stderrEchoEnabled: Bool = {
        isatty(STDERR_FILENO) != 0 || ProcessInfo.processInfo.environment["PAKON_LOG_STDERR"] == "1"
    }()

    public init() {}

    deinit {
        ioState.withLock { io in
            try? io.fileHandle?.close()
        }
    }

    public func configure(logFileURL: URL, level: LogLevel) {
        let fm = FileManager.default
        try? fm.createDirectory(at: logFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let effective = Self.effectiveLevel(requested: level)
        state.withLock { st in
            st.logFileURL = logFileURL
            st.minLevel = effective
        }

        ioQueue.sync {
            self.ioState.withLock { io in
                io.closeHandle()
                io.fileURL = logFileURL
                if !fm.fileExists(atPath: logFileURL.path) {
                    fm.createFile(atPath: logFileURL.path, contents: nil)
                }
                io.openHandleIfNeeded()
            }
        }
    }

    public func setLevel(_ level: LogLevel) {
        let effective = Self.effectiveLevel(requested: level)
        state.withLock { st in
            st.minLevel = effective
        }
    }

    public var level: LogLevel {
        state.withLock { $0.minLevel }
    }

    public var currentLogFileURL: URL? {
        state.withLock { $0.logFileURL }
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

        let prepared: (line: String, osLog: Logger, hasLogFile: Bool)? = state.withLock { st in
            guard level >= st.minLevel else { return nil }
            let stamp = st.isoFormatter.string(from: Date())
            let line = "[\(stamp)] [\(level.label)] [\(category)] \(cleaned)"

            if st.ringCount < Self.maxRingLines {
                let idx = (st.ringHead + st.ringCount) % Self.maxRingLines
                st.ring[idx] = line
                st.ringCount += 1
            } else {
                st.ring[st.ringHead] = line
                st.ringHead = (st.ringHead + 1) % Self.maxRingLines
            }

            let osLog = st.loggersByCategory[category] ?? {
                let l = Logger(subsystem: Self.subsystem, category: category)
                st.loggersByCategory[category] = l
                return l
            }()

            return (line, osLog, st.logFileURL != nil)
        }
        guard let prepared else { return }

        let echoStderr = Self.stderrEchoEnabled
        if prepared.hasLogFile || echoStderr {
            let payload = prepared.hasLogFile ? Data((prepared.line + "\n").utf8) : Data()
            let syncAfterWrite = (level == .error)
            let line = prepared.line
            let hasLogFile = prepared.hasLogFile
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
            prepared.osLog.debug("\(cleaned, privacy: .public)")
        case .info:
            prepared.osLog.info("\(cleaned, privacy: .public)")
        case .warn:
            prepared.osLog.warning("\(cleaned, privacy: .public)")
        case .error:
            prepared.osLog.error("\(cleaned, privacy: .public)")
        }
    }

    public func recentLines(limit: Int = 200) -> [String] {
        state.withLock { st in
            let count = min(max(0, limit), st.ringCount)
            guard count > 0 else { return [] }
            let startOffset = st.ringCount - count
            var out: [String] = []
            out.reserveCapacity(count)
            for i in 0..<count {
                let idx = (st.ringHead + startOffset + i) % Self.maxRingLines
                if let s = st.ring[idx] {
                    out.append(s)
                }
            }
            return out
        }
    }

    public func flush() {
        ioQueue.sync {
            self.ioState.withLock { io in
                io.syncWorkItem?.cancel()
                io.syncWorkItem = nil
                io.pendingSync = false
                try? io.fileHandle?.synchronize()
                io.lastSyncNs = DispatchTime.now().uptimeNanoseconds
            }
        }
    }

    public func readFileTailAsync(maxBytes: Int = 65536, completion: @escaping @Sendable (String) -> Void) {
        ioQueue.async { [weak self] in
            guard let self else {
                completion("")
                return
            }
            let url = self.ioState.withLock { $0.fileURL }
            guard let url, let fh = try? FileHandle(forReadingFrom: url) else {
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
            let url = self.ioState.withLock { $0.fileURL }
            guard let url, let fh = try? FileHandle(forReadingFrom: url) else { return "" }
            defer { try? fh.close() }
            let end = (try? fh.seekToEnd()) ?? 0
            let start = end > UInt64(maxBytes) ? end - UInt64(maxBytes) : 0
            try? fh.seek(toOffset: start)
            let data = (try? fh.readToEnd()) ?? Data()
            return String(decoding: data, as: UTF8.self)
        }
    }

    public func clearLogFile() {
        state.withLock { $0.clearRing() }

        ioQueue.sync {
            self.clearLogFileOnIOQueue()
        }
    }

    public func clearLogFileAsync() {
        state.withLock { $0.clearRing() }

        ioQueue.async {
            self.clearLogFileOnIOQueue()
        }
    }

    private func clearLogFileOnIOQueue() {
        ioState.withLock { io in
            io.closeHandle()
            guard let url = io.fileURL else { return }
            try? Data().write(to: url, options: .atomic)
            io.openHandleIfNeeded()
            try? io.fileHandle?.synchronize()
            io.lastSyncNs = DispatchTime.now().uptimeNanoseconds
        }
    }

    private func writeToFileOnIOQueue(_ data: Data, sync: Bool) {
        let scheduledSync: (delayNs: Int, item: DispatchWorkItem)? = ioState.withLock { io in
            guard let url = io.fileURL else { return nil }
            if io.fileHandle == nil {
                io.openHandleIfNeeded()
            }
            if io.writtenBytes > Self.maxFileBytes {
                io.closeHandle()
                let fm = FileManager.default
                let rotated = url.deletingLastPathComponent().appendingPathComponent(url.lastPathComponent + ".1")
                if rename(url.path, rotated.path) == 0 {
                    fm.createFile(atPath: url.path, contents: nil)
                }
                io.openHandleIfNeeded()
            }
            guard let fh = io.fileHandle else { return nil }
            do {
                try fh.write(contentsOf: data)
                io.writtenBytes += UInt64(data.count)
                if sync {
                    let now = DispatchTime.now().uptimeNanoseconds
                    let elapsed = (io.lastSyncNs > 0 && now >= io.lastSyncNs) ? (now - io.lastSyncNs) : Self.errorSyncIntervalNs
                    if elapsed >= Self.errorSyncIntervalNs {
                        io.syncWorkItem?.cancel()
                        io.syncWorkItem = nil
                        io.pendingSync = false
                        try fh.synchronize()
                        io.lastSyncNs = now
                    } else {
                        io.pendingSync = true
                        if io.syncWorkItem == nil {
                            let remainingNs = Self.errorSyncIntervalNs - elapsed
                            let item = DispatchWorkItem { [weak self] in
                                guard let self else { return }
                                self.ioState.withLock { io in
                                    io.syncWorkItem = nil
                                    guard io.pendingSync, let fh = io.fileHandle else { return }
                                    io.pendingSync = false
                                    try? fh.synchronize()
                                    io.lastSyncNs = DispatchTime.now().uptimeNanoseconds
                                }
                            }
                            io.syncWorkItem = item
                            return (Int(min(remainingNs, UInt64(Int.max))), item)
                        }
                    }
                }
            } catch {
                io.closeHandle()
            }
            return nil
        }
        if let scheduledSync {
            ioQueue.asyncAfter(
                deadline: .now() + .nanoseconds(scheduledSync.delayNs),
                execute: scheduledSync.item
            )
        }
    }
}
