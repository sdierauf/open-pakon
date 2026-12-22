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

/// Byte-budgeted LRU cache. Evicts oldest entries until `currentBytes + newCost <= maxBytes`,
/// while keeping at least the newest single item even if its cost exceeds `maxBytes`.
/// Callers sharing an instance across threads must synchronize externally.
public final class ByteLruCache<Key: Hashable, Value> {
    private let maxBytes: Int
    private var currentBytes: Int = 0
    private var dict: [Key: (value: Value, cost: Int)] = [:]
    private var order: [Key] = []

    public init(maxBytes: Int) {
        self.maxBytes = max(1, maxBytes)
    }

    public var count: Int { dict.count }
    public var bytes: Int { currentBytes }
    public var budgetBytes: Int { maxBytes }

    public func get(_ key: Key) -> Value? {
        guard let entry = dict[key] else { return nil }
        order.removeAll { $0 == key }
        order.append(key)
        return entry.value
    }

    public func put(_ key: Key, _ value: Value, cost: Int) {
        let safeCost = max(0, cost)
        if let existing = dict[key] {
            currentBytes -= existing.cost
            order.removeAll { $0 == key }
        }
        while !order.isEmpty && currentBytes + safeCost > maxBytes {
            let oldest = order.removeFirst()
            if let removed = dict.removeValue(forKey: oldest) {
                currentBytes -= removed.cost
            }
        }
        dict[key] = (value: value, cost: safeCost)
        order.append(key)
        currentBytes += safeCost
    }

    public func removeAll() {
        dict.removeAll()
        order.removeAll()
        currentBytes = 0
    }
}
