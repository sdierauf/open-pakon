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
    private var pendingEdits: (url: URL, payload: PersistedRollEdits)?
    private var pendingCrops: (url: URL, rows: Int, cols: Int, boxes: [[Int]])?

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
            try? Sidecar.set(rawURL, section: section, value: value)
        }
    }

    /// Asynchronously enqueues a single string section write (e.g. `.film`, `.format`) on the serialized queue
    /// so `readSnapshot`, `drain`, and `flushAndWait` serialize deterministically behind it.
    public func enqueueSection(_ rawURL: URL, section: SidecarSection, value: String) {
        queue.async {
            try? Sidecar.set(rawURL, section: section, value: value)
        }
    }

    /// Schedules a debounced `.edits` write (replacing any previous pending edits payload).
    public func scheduleEdits(url: URL, payload: PersistedRollEdits, debounceSeconds: TimeInterval = 0.3) {
        lock.lock()
        pendingEdits = (url: url, payload: payload)
        pendingEditsTimer?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.drainPendingEditsAsync()
        }
        pendingEditsTimer = item
        lock.unlock()
        queue.asyncAfter(deadline: .now() + debounceSeconds, execute: item)
    }

    /// Queues a coalesced `.crops` write on the serialized queue.
    public func enqueueCrops(url: URL, rows: Int, cols: Int, boxes: [[Int]]) {
        lock.lock()
        pendingCrops = (url: url, rows: rows, cols: cols, boxes: boxes)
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
        let hasEdits = pendingEdits != nil
        let hasCrops = pendingCrops != nil
        lock.unlock()
        guard hasEdits || hasCrops else { return }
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

    /// Cancels any pending writes for a given URL? No — simply drains pending writes before switching rolls.
    public func drain() {
        _ = flushAndWait(timeout: 5.0)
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
            guard let snap = pendingEdits else {
                lock.unlock()
                return
            }
            pendingEdits = nil
            lock.unlock()

            if let jsonData = try? JSONEncoder().encode(snap.payload),
               let dict = (try? JSONSerialization.jsonObject(with: jsonData, options: [])) as? [String: Any] {
                try? Sidecar.set(snap.url, section: .edits, value: dict)
            }
        }
    }

    private func writePendingCropsOnQueue() {
        while true {
            lock.lock()
            guard let snap = pendingCrops else {
                lock.unlock()
                return
            }
            pendingCrops = nil
            lock.unlock()

            let payload: [String: Any] = [
                "rows": snap.rows,
                "cols": snap.cols,
                "boxes": snap.boxes,
            ]
            try? Sidecar.set(snap.url, section: .crops, value: payload)
        }
    }
}
