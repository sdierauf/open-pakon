import Foundation
import Metal
import Synchronization

/// RAII lease over a pooled `MTLBuffer`. Automatically returns the buffer to
/// `MetalEngine`'s shared or private scratch pool when the lease goes out of scope.
public struct MetalBufferLease: ~Copyable {
    private let engine: MetalEngine
    public let buffer: MTLBuffer
    public let privateStorage: Bool

    internal init(engine: MetalEngine, buffer: MTLBuffer, privateStorage: Bool) {
        self.engine = engine
        self.buffer = buffer
        self.privateStorage = privateStorage
    }

    deinit {
        engine.releaseBuffer(buffer, privateStorage: privateStorage)
    }

    /// Copies all elements of `source` into this shared-storage buffer.
    @discardableResult
    public func upload<T: BitwiseCopyable>(_ source: [T]) -> Int {
        let byteCount = source.count * MemoryLayout<T>.stride
        precondition(!privateStorage, "Cannot upload directly to a private-storage MTLBuffer")
        precondition(byteCount <= buffer.length, "Upload byte count \(byteCount) exceeds buffer length \(buffer.length)")
        guard byteCount > 0 else { return 0 }
        source.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                _ = memcpy(buffer.contents(), base, byteCount)
            }
        }
        return byteCount
    }

    /// Copies `destination.count` elements from this shared-storage buffer into `destination`.
    public func download<T: BitwiseCopyable>(into destination: inout [T]) {
        let byteCount = destination.count * MemoryLayout<T>.stride
        precondition(!privateStorage, "Cannot download directly from a private-storage MTLBuffer")
        precondition(byteCount <= buffer.length, "Download byte count \(byteCount) exceeds buffer length \(buffer.length)")
        guard byteCount > 0 else { return }
        destination.withUnsafeMutableBytes { dst in
            if let base = dst.baseAddress {
                _ = memcpy(base, buffer.contents(), byteCount)
            }
        }
    }

    /// Allocates an array of `count` elements populated via `memcpy` from this shared-storage buffer.
    public func downloadArray<T: BitwiseCopyable>(count: Int, as _: T.Type = T.self) -> [T] {
        let byteCount = count * MemoryLayout<T>.stride
        precondition(!privateStorage, "Cannot download directly from a private-storage MTLBuffer")
        precondition(byteCount <= buffer.length, "Download byte count \(byteCount) exceeds buffer length \(buffer.length)")
        guard count > 0 else { return [] }
        return [T](unsafeUninitializedCapacity: count) { dst, initializedCount in
            _ = memcpy(dst.baseAddress!, buffer.contents(), byteCount)
            initializedCount = count
        }
    }
}

public extension Optional where Wrapped == MetalBufferLease {
    /// Borrows the underlying `MTLBuffer` without consuming the optional lease.
    var borrowedBuffer: MTLBuffer? {
        borrowing get {
            switch self {
            case .some(let lease):
                return lease.buffer
            case .none:
                return nil
            }
        }
    }

    /// Returns whether a lease is currently held without consuming the optional.
    var hasLease: Bool {
        borrowing get {
            switch self {
            case .some: return true
            case .none: return false
            }
        }
    }

    /// Downloads an array from the leased shared buffer without consuming the optional lease.
    func downloadArray<T: BitwiseCopyable>(count: Int, as type: T.Type = T.self) -> [T]? {
        switch self {
        case .some(let lease):
            return lease.downloadArray(count: count, as: type)
        case .none:
            return nil
        }
    }
}

/// RAII lease over a pooled `MetalEngine.IceScratch` buffer set.
public struct IceScratchLease: ~Copyable {
    private let engine: MetalEngine
    public let scratch: MetalEngine.IceScratch

    internal init(engine: MetalEngine, scratch: MetalEngine.IceScratch) {
        self.engine = engine
        self.scratch = scratch
    }

    deinit {
        engine.releaseIceScratch(scratch)
    }
}

/// Thread-safe, `Mutex`-backed bounded LRU cache for GPU resources (`MTLBuffer`,
/// `MTLTexture`, or composite buffer structs). Creation runs outside the lock and
/// double-checks on insert to avoid redundant retention under concurrent misses.
internal final class MetalResourceCache<Key: Equatable, Value>: @unchecked Sendable {
    private let capacity: Int
    private let entries: Mutex<[(key: Key, value: Value)]>

    internal init(capacity: Int) {
        self.capacity = max(1, capacity)
        self.entries = Mutex([])
    }

    internal func getOrCreate(_ key: Key, create: () -> Value?) -> Value? {
        if let hit = entries.withLock({ list -> Value? in
            guard let idx = list.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = list.remove(at: idx)
            list.append(entry)
            return entry.value
        }) {
            return hit
        }
        guard let created = create() else { return nil }
        return entries.withLock { list in
            if let idx = list.firstIndex(where: { $0.key == key }) {
                let entry = list.remove(at: idx)
                list.append(entry)
                return entry.value
            }
            if list.count >= capacity {
                list.removeFirst()
            }
            list.append((key: key, value: created))
            return created
        }
    }

    internal func removeAll() {
        entries.withLock { $0.removeAll() }
    }
}

/// Content-verified byte-array key (`digest` fast path + `memcmp` exact check).
internal struct MetalBytesCacheKey<Element: BitwiseCopyable>: Equatable {
    let digest: UInt64
    let storage: [Element]

    init(digest: UInt64, storage: [Element]) {
        self.digest = digest
        self.storage = storage
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.digest == rhs.digest && MetalEngine.bytesEqual(lhs.storage, rhs.storage)
    }
}

/// Cache key for 3-channel NRA sigma tables (`digest` fast path + value equality).
internal struct MetalNraSigmaKey: Equatable {
    let digest: UInt64
    let storage: [[Int16]]

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.digest == rhs.digest && lhs.storage == rhs.storage
    }
}
