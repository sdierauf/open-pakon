import Foundation

/// Thread-safe boolean cancellation flag shared across hardware, decode, and roll pipelines.
public final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool

    public init(_ initial: Bool = false) {
        self._value = initial
    }

    public var value: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }
        set {
            lock.lock()
            _value = newValue
            lock.unlock()
        }
    }
}
