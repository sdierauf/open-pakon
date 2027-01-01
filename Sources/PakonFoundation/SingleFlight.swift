import Foundation

/// Coordinates concurrent callers computing the same keyed work so only one
/// caller executes `body` per key at a time while peers wait for it to finish
/// (and wake up to observe a cached result or retry if `body` throws).
public final class SingleFlight<Key: Hashable & Sendable>: @unchecked Sendable {
    private let condition = NSCondition()
    private var activeKeys = Set<Key>()

    public init() {}

    public func withClaim<T>(_ key: Key, _ body: () throws -> T) rethrows -> T {
        condition.lock()
        while activeKeys.contains(key) {
            condition.wait()
        }
        activeKeys.insert(key)
        condition.unlock()
        defer {
            condition.lock()
            activeKeys.remove(key)
            condition.broadcast()
            condition.unlock()
        }
        return try body()
    }
}
