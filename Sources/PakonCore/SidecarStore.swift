import Foundation
import PakonSidecar

/// Single-read decoded snapshot of all sections in a `.raw.json` sidecar (and any legacy files).
public struct SidecarSnapshot: @unchecked Sendable {
    public let rawURL: URL
    public let sections: [SidecarSection: Any]

    public init(rawURL: URL, sections: [SidecarSection: Any]) {
        self.rawURL = rawURL
        self.sections = sections
    }

    public func string(for section: SidecarSection) -> String? {
        sections[section] as? String
    }

    public func dict(for section: SidecarSection) -> [String: Any]? {
        sections[section] as? [String: Any]
    }
}

/// Serialized sidecar persistence coordinator owning all `.pakon.json` reads and writes.
/// Unifies debounced `.edits` writes and coalesced `.crops` writes behind a single queue
/// so `openRaw`, `runPrescan`, and `applicationShouldTerminate` can deterministically flush.
public final class SidecarStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "pakon.sidecar.store", qos: .utility)
    private let lock = NSLock()
    private var pendingEditsTimer: DispatchWorkItem?
    private var pendingEdits: [URL: (url: URL, payload: PersistedRollEdits)] = [:]
    private var pendingEditsFirstDirtyAt: [URL: Date] = [:]
    private var pendingCrops: [URL: (url: URL, rows: Int, cols: Int, boxes: [[Int]])] = [:]
    private var _onWriteError: (@Sendable (URL, SidecarSection, Error) -> Void)?

    /// Invoked on a background thread (outside internal locks) whenever a sidecar write or encoding fails.
    public var onWriteError: (@Sendable (URL, SidecarSection, Error) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onWriteError
        }
        set {
            lock.lock()
            _onWriteError = newValue
            lock.unlock()
        }
    }

    public init() {}

    /// Flushes any pending writes on the serialized queue, then reads the entire sidecar in one locked pass.
    public func readSnapshot(for rawURL: URL) -> SidecarSnapshot {
        queue.sync {
            writePendingEditsOnQueue()
            writePendingCropsOnQueue()
            return SidecarSnapshot(rawURL: rawURL, sections: Sidecar.readAll(rawURL))
        }
    }

    /// Flushes any pending writes on the serialized queue, then consolidates any legacy section files.
    @discardableResult
    public func consolidate(_ rawURL: URL) throws -> Int {
        try queue.sync {
            writePendingEditsOnQueue()
            writePendingCropsOnQueue()
            return try Sidecar.consolidate(rawURL)
        }
    }

    /// Synchronously writes a single sidecar section on the serialized queue.
    public func writeSection(_ rawURL: URL, section: SidecarSection, value: Any) {
        queue.sync {
            do {
                try Sidecar.set(rawURL, section: section, value: value)
            } catch {
                notifyWriteError(url: rawURL, section: section, error: error)
            }
        }
    }

    /// Asynchronously enqueues a single string section write (e.g. `.film`, `.format`) on the serialized queue
    /// so `readSnapshot`, `drain`, and `flushAndWait` serialize deterministically behind it.
    public func enqueueSection(_ rawURL: URL, section: SidecarSection, value: String) {
        queue.async { [weak self] in
            do {
                try Sidecar.set(rawURL, section: section, value: value)
            } catch {
                self?.notifyWriteError(url: rawURL, section: section, error: error)
            }
        }
    }

    /// Schedules a debounced `.edits` write for `url` (replacing any previous pending payload for that URL).
    /// Continuous bursts are bounded by `maxDebounceSeconds` so edits still flush without waiting for idle.
    public func scheduleEdits(
        url: URL,
        payload: PersistedRollEdits,
        debounceSeconds: TimeInterval = 0.3,
        maxDebounceSeconds: TimeInterval = 1.5
    ) {
        let now = Date()
        let key = url.standardizedFileURL
        lock.lock()
        pendingEdits[key] = (url: url, payload: payload)
        let firstDirty = pendingEditsFirstDirtyAt[key] ?? now
        pendingEditsFirstDirtyAt[key] = firstDirty
        let oldestDirty = pendingEditsFirstDirtyAt.values.min() ?? firstDirty
        let elapsed = now.timeIntervalSince(oldestDirty)

        if elapsed >= maxDebounceSeconds {
            pendingEditsTimer?.cancel()
            pendingEditsTimer = nil
            lock.unlock()
            queue.async { [weak self] in
                self?.writePendingEditsOnQueue()
            }
            return
        }

        let delay = min(debounceSeconds, max(0, maxDebounceSeconds - elapsed))
        pendingEditsTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.drainPendingEditsAsync()
        }
        pendingEditsTimer = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Queues a coalesced `.crops` write on the serialized queue.
    public func enqueueCrops(url: URL, rows: Int, cols: Int, boxes: [[Int]]) {
        let key = url.standardizedFileURL
        lock.lock()
        pendingCrops[key] = (url: url, rows: rows, cols: cols, boxes: boxes)
        lock.unlock()
        queue.async { [weak self] in
            self?.writePendingCropsOnQueue()
        }
    }

    /// Immediately cancels pending debounce timers, enqueues any dirty `.edits`/`.crops`,
    /// and returns without waiting (safe for `@MainActor` callers that do not need to block).
    public func flushAsync() {
        lock.lock()
        pendingEditsTimer?.cancel()
        pendingEditsTimer = nil
        let hasWork = !pendingEdits.isEmpty || !pendingCrops.isEmpty
        lock.unlock()
        guard hasWork else { return }
        queue.async { [weak self] in
            self?.writePendingEditsOnQueue()
            self?.writePendingCropsOnQueue()
        }
    }

    /// Synchronously flushes all pending `.edits` and `.crops` writes and waits up to `timeout` seconds.
    /// Safe to call from `applicationShouldTerminate` or background jobs before `consolidate`.
    @discardableResult
    public func flushAndWait(timeout: TimeInterval = 2.0) -> Bool {
        lock.lock()
        pendingEditsTimer?.cancel()
        pendingEditsTimer = nil
        lock.unlock()

        let sem = DispatchSemaphore(value: 0)
        queue.async { [weak self] in
            self?.writePendingEditsOnQueue()
            self?.writePendingCropsOnQueue()
            sem.signal()
        }
        return sem.wait(timeout: .now() + timeout) == .success
    }

    /// Drains all pending writes across all URLs before switching rolls.
    public func drain() {
        _ = flushAndWait(timeout: 5.0)
    }

    private func notifyWriteError(url: URL, section: SidecarSection, error: Error) {
        AppLogger.shared.error("sidecar write failed url=\(url.lastPathComponent) section=\(section.key): \(error.localizedDescription)", category: "sidecar")
        lock.lock()
        let handler = _onWriteError
        lock.unlock()
        handler?(url, section, error)
    }

    private func drainPendingEditsAsync() {
        lock.lock()
        pendingEditsTimer = nil
        lock.unlock()
        writePendingEditsOnQueue()
    }

    private func writePendingEditsOnQueue() {
        while true {
            lock.lock()
            guard !pendingEdits.isEmpty else {
                lock.unlock()
                return
            }
            let sortedKeys = pendingEdits.keys.sorted { $0.path < $1.path }
            var batch: [(url: URL, payload: PersistedRollEdits)] = []
            batch.reserveCapacity(sortedKeys.count)
            for key in sortedKeys {
                if let snap = pendingEdits.removeValue(forKey: key) {
                    batch.append(snap)
                }
                pendingEditsFirstDirtyAt.removeValue(forKey: key)
            }
            lock.unlock()

            for snap in batch {
                do {
                    let jsonData = try JSONEncoder().encode(snap.payload)
                    guard let dict = try JSONSerialization.jsonObject(with: jsonData, options: []) as? [String: Any] else {
                        throw SidecarError.invalidFormat("Encoded edits payload is not a JSON object")
                    }
                    try Sidecar.set(snap.url, section: .edits, value: dict)
                } catch {
                    notifyWriteError(url: snap.url, section: .edits, error: error)
                }
            }
        }
    }

    private func writePendingCropsOnQueue() {
        while true {
            lock.lock()
            guard !pendingCrops.isEmpty else {
                lock.unlock()
                return
            }
            let sortedKeys = pendingCrops.keys.sorted { $0.path < $1.path }
            var batch: [(url: URL, rows: Int, cols: Int, boxes: [[Int]])] = []
            batch.reserveCapacity(sortedKeys.count)
            for key in sortedKeys {
                if let snap = pendingCrops.removeValue(forKey: key) {
                    batch.append(snap)
                }
            }
            lock.unlock()

            for snap in batch {
                let payload: [String: Any] = [
                    "rows": snap.rows,
                    "cols": snap.cols,
                    "boxes": snap.boxes,
                ]
                do {
                    try Sidecar.set(snap.url, section: .crops, value: payload)
                } catch {
                    notifyWriteError(url: snap.url, section: .crops, error: error)
                }
            }
        }
    }
}
