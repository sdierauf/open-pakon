import Synchronization

/// Lock-free thread-safe boolean cancellation flag shared across hardware, decode, and roll pipelines.
public final class AtomicFlag: Sendable {
    private let storage: Atomic<Bool>

    public init(_ initial: Bool = false) {
        self.storage = Atomic(initial)
    }

    public var value: Bool {
        get { storage.load(ordering: .acquiring) }
        set { storage.store(newValue, ordering: .releasing) }
    }
}

/// Lock-free monotonic counter backed by `Synchronization.Atomic<UInt64>`.
package final class AtomicCounter: Sendable {
    private let storage: Atomic<UInt64>

    package init(_ initial: UInt64 = 0) {
        self.storage = Atomic(initial)
    }

    /// Atomically increments the counter by 1 and returns the new value.
    @discardableResult
    package func next() -> UInt64 {
        storage.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
    }

    /// Returns the current value of the counter.
    package var current: UInt64 {
        storage.load(ordering: .acquiring)
    }

    /// Resets the counter to the specified value (defaults to `0`).
    package func reset(to value: UInt64 = 0) {
        storage.store(value, ordering: .releasing)
    }
}
