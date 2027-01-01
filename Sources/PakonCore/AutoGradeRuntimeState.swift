import Foundation
import Synchronization
import PakonFoundation
import PakonImage
import PakonCoreBase

/// Thread-safe monotonically increasing generation counter backed by `PakonFoundation.AtomicCounter`.
public struct AutoGradeGenCounter: Sendable {
    private let counter = AtomicCounter()

    public init() {}

    @discardableResult
    public func next() -> UInt64 {
        counter.next()
    }

    public func current() -> UInt64 {
        counter.current
    }
}

/// Instance-owned runtime state for Auto Grade V2 async operations.
/// Replaces the 5 process-global static coordinator enums so parallel `RollManager`
/// instances never cancel each other or leak `ObjectIdentifier`-keyed caches.
public final class AutoGradeRuntimeState: Sendable {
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

    private struct MutableState {
        var labDirectorCache: CachedMetrics?
        var autoOrientedBoxIDs: Set<UUID> = []
    }

    public let tasteStore: TasteProfileStore
    public let labDirectorGen = AutoGradeGenCounter()
    public let tapSegmentGen = AutoGradeGenCounter()
    public let autoOrientGen = AutoGradeGenCounter()

    private let state = Mutex(MutableState())

    public init(tasteStore: TasteProfileStore) {
        self.tasteStore = tasteStore
    }

    public func storeLabDirectorMetrics(_ metrics: CachedMetrics) {
        state.withLock { $0.labDirectorCache = metrics }
    }

    public func labDirectorMetrics(forSessionGen sessionGen: UInt64) -> CachedMetrics? {
        state.withLock { st in
            guard let found = st.labDirectorCache, found.sessionGen == sessionGen else {
                return nil
            }
            return found
        }
    }

    public func markAutoOrientedBoxes(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        state.withLock { $0.autoOrientedBoxIDs.formUnion(ids) }
    }

    public func hasAutoOrientedBox(_ id: UUID) -> Bool {
        state.withLock { $0.autoOrientedBoxIDs.contains(id) }
    }

    public func autoOrientedBoxIDsSnapshot() -> Set<UUID> {
        state.withLock { $0.autoOrientedBoxIDs }
    }

    public func resetForNewSession() {
        _ = labDirectorGen.next()
        _ = tapSegmentGen.next()
        _ = autoOrientGen.next()
        state.withLock { st in
            st.labDirectorCache = nil
            st.autoOrientedBoxIDs.removeAll()
        }
    }

    public func remapIndices(_ oldToNew: [Int: Int]) {
        state.withLock { $0.labDirectorCache = nil }
    }

    public func invalidateMetricsCache() {
        state.withLock { $0.labDirectorCache = nil }
    }
}
