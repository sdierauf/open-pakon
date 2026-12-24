import Foundation
import PakonImage
import PakonCoreBase

/// Thread-safe monotonically increasing generation counter for cancelling stale async tasks.
public final class AutoGradeGenCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0

    public init() {}

    @discardableResult
    public func next() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        value &+= 1
        return value
    }

    public func current() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// Instance-owned runtime state for Auto Grade V2 async operations.
/// Replaces the 5 process-global static coordinator enums so parallel `RollManager`
/// instances never cancel each other or leak `ObjectIdentifier`-keyed caches.
public final class AutoGradeRuntimeState: @unchecked Sendable {
    public struct CachedMetrics: Sendable {
        public var sessionGen: UInt64
        public var statsByFrame: [Int: AutoGrade.FrameStats]
        public var aestheticsByFrame: [Int: Double]
        public var faceFrameCount: Int

        public init(
            sessionGen: UInt64,
            statsByFrame: [Int: AutoGrade.FrameStats],
            aestheticsByFrame: [Int: Double],
            faceFrameCount: Int
        ) {
            self.sessionGen = sessionGen
            self.statsByFrame = statsByFrame
            self.aestheticsByFrame = aestheticsByFrame
            self.faceFrameCount = faceFrameCount
        }
    }

    public let tasteStore: TasteProfileStore
    public let ringAroundGen = AutoGradeGenCounter()
    public let labDirectorGen = AutoGradeGenCounter()
    public let tapSegmentGen = AutoGradeGenCounter()
    public let autoOrientGen = AutoGradeGenCounter()

    private let lock = NSLock()
    private var _ringAroundTargetIndex: Int?
    private var _labDirectorCache: CachedMetrics?
    private var _autoOrientedBoxIDs: Set<UUID> = []

    public init(tasteStore: TasteProfileStore) {
        self.tasteStore = tasteStore
    }

    public func setRingAroundTargetIndex(_ index: Int?) {
        lock.lock()
        _ringAroundTargetIndex = index
        lock.unlock()
    }

    public func ringAroundTargetIndex() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return _ringAroundTargetIndex
    }

    public func storeLabDirectorMetrics(_ metrics: CachedMetrics) {
        lock.lock()
        _labDirectorCache = metrics
        lock.unlock()
    }

    public func labDirectorMetrics(forSessionGen sessionGen: UInt64) -> CachedMetrics? {
        lock.lock()
        defer { lock.unlock() }
        guard let found = _labDirectorCache, found.sessionGen == sessionGen else {
            return nil
        }
        return found
    }

    public func markAutoOrientedBoxes(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        lock.lock()
        _autoOrientedBoxIDs.formUnion(ids)
        lock.unlock()
    }

    public func hasAutoOrientedBox(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return _autoOrientedBoxIDs.contains(id)
    }

    public func autoOrientedBoxIDsSnapshot() -> Set<UUID> {
        lock.lock()
        defer { lock.unlock() }
        return _autoOrientedBoxIDs
    }

    public func resetForNewSession() {
        _ = ringAroundGen.next()
        _ = labDirectorGen.next()
        _ = tapSegmentGen.next()
        _ = autoOrientGen.next()
        lock.lock()
        _ringAroundTargetIndex = nil
        _labDirectorCache = nil
        _autoOrientedBoxIDs.removeAll()
        lock.unlock()
    }

    public func remapIndices(_ oldToNew: [Int: Int]) {
        lock.lock()
        if let target = _ringAroundTargetIndex {
            _ringAroundTargetIndex = oldToNew[target]
        }
        _labDirectorCache = nil
        lock.unlock()
    }

    public func invalidateMetricsCache() {
        lock.lock()
        _labDirectorCache = nil
        lock.unlock()
    }
}
