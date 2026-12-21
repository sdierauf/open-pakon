import Foundation

/// Simple bounded LRU cache. Callers sharing an instance across threads must synchronize externally.
public final class LruCache<Key: Hashable, Value> {
    private let capacity: Int
    private var dict: [Key: Value] = [:]
    private var order: [Key] = []

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { dict.count }

    public func get(_ key: Key) -> Value? {
        guard let v = dict[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return v
    }

    public func put(_ key: Key, _ value: Value) {
        if dict[key] != nil {
            order.removeAll { $0 == key }
        } else if order.count >= capacity, let oldest = order.first {
            order.removeFirst()
            dict.removeValue(forKey: oldest)
        }
        dict[key] = value
        order.append(key)
    }

    public func removeAll() {
        dict.removeAll()
        order.removeAll()
    }
}
