import Foundation
import Metal
import Synchronization

/// Thread-safe shared/private scratch `MTLBuffer` pool backing `MetalBufferLease`.
/// Extracted as a standalone type so `MetalEngine` owns the production pool while unit tests
/// can exercise isolated pool instances without racing against global `purgeScratchPool()` calls.
package final class MetalBufferPool: @unchecked Sendable {
    private struct UncheckedBox<T>: @unchecked Sendable {
        let value: T
        init(_ value: T) { self.value = value }
    }

    private struct Bucket: @unchecked Sendable {
        var buffers: [MTLBuffer] = []
        let cap: Int

        init(cap: Int) {
            self.cap = max(0, cap)
        }

        mutating func take(minLength: Int, maxLength: Int) -> MTLBuffer? {
            guard let idx = buffers.firstIndex(where: { $0.length >= minLength && $0.length <= maxLength }) else {
                return nil
            }
            return buffers.remove(at: idx)
        }

        mutating func insert(_ buf: MTLBuffer) {
            guard cap > 0, !buffers.contains(where: { $0 === buf }) else { return }
            if buffers.count < cap {
                buffers.append(buf)
                return
            }
            if let minIdx = buffers.indices.min(by: { buffers[$0].length < buffers[$1].length }),
               buf.length > buffers[minIdx].length {
                buffers.remove(at: minIdx)
                buffers.append(buf)
            }
        }
    }

    private struct Pools: @unchecked Sendable {
        var shared: Bucket
        var priv: Bucket

        mutating func withBucket<R>(privateStorage: Bool, _ body: (inout Bucket) -> R) -> R {
            if privateStorage {
                return body(&priv)
            } else {
                return body(&shared)
            }
        }
    }

    package let device: MTLDevice
    private let pools: Mutex<Pools>

    package init(device: MTLDevice, sharedCap: Int = 4, privateCap: Int = 12) {
        self.device = device
        self.pools = Mutex(Pools(shared: Bucket(cap: sharedCap), priv: Bucket(cap: privateCap)))
    }

    package func acquire(minLength: Int, privateStorage: Bool) -> MTLBuffer? {
        let unit = 256 * 1024
        guard minLength > 0, minLength <= Int.max / 2, minLength <= Int.max - unit + 1 else { return nil }
        let rounded = ((minLength + unit - 1) / unit) * unit
        let maxLen = max(minLength * 2, 2 * 1024 * 1024)
        if let pooled = pools.withLock({
            $0.withBucket(privateStorage: privateStorage) {
                $0.take(minLength: minLength, maxLength: maxLen).map(UncheckedBox.init)
            }
        })?.value {
            return pooled
        }
        return device.makeBuffer(length: rounded, options: privateStorage ? .storageModePrivate : .storageModeShared)
    }

    package func release(_ buf: MTLBuffer, privateStorage: Bool) {
        let expectedMode: MTLStorageMode = privateStorage ? .private : .shared
        guard buf.storageMode == expectedMode, buf.device.registryID == device.registryID else { return }
        let box = UncheckedBox(buf)
        pools.withLock { $0.withBucket(privateStorage: privateStorage) { $0.insert(box.value) } }
    }

    package func purge() {
        pools.withLock { state in
            state.shared.buffers.removeAll()
            state.priv.buffers.removeAll()
        }
    }

    package func leaseBuffer(minLength: Int, privateStorage: Bool) -> MetalBufferLease? {
        guard let buf = acquire(minLength: minLength, privateStorage: privateStorage) else {
            return nil
        }
        return MetalBufferLease(pool: self, buffer: buf, privateStorage: privateStorage)
    }

    package func leaseSharedBuffer<T: BitwiseCopyable>(uploading values: [T]) -> MetalBufferLease? {
        let byteLen = values.count * MemoryLayout<T>.stride
        guard let lease = leaseBuffer(minLength: byteLen, privateStorage: false) else {
            return nil
        }
        lease.upload(values)
        return lease
    }
}

/// RAII lease over a pooled `MTLBuffer`. Automatically returns the buffer to its
/// `MetalBufferPool` (shared or private scratch pool) when the lease goes out of scope.
package struct MetalBufferLease: ~Copyable {
    private let pool: MetalBufferPool
    package let buffer: MTLBuffer
    package let privateStorage: Bool

    internal init(pool: MetalBufferPool, buffer: MTLBuffer, privateStorage: Bool) {
        self.pool = pool
        self.buffer = buffer
        self.privateStorage = privateStorage
    }

    deinit {
        pool.release(buffer, privateStorage: privateStorage)
    }

    /// Copies all elements of `source` into this shared-storage buffer.
    @discardableResult
    package func upload<T: BitwiseCopyable>(_ source: [T]) -> Int {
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
    package func download<T: BitwiseCopyable>(into destination: inout [T]) {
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
    package func downloadArray<T: BitwiseCopyable>(count: Int, as _: T.Type = T.self) -> [T] {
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

package extension Optional where Wrapped == MetalBufferLease {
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
package struct IceScratchLease: ~Copyable {
    private let engine: MetalEngine
    package let scratch: MetalEngine.IceScratch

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
    private struct Entry: @unchecked Sendable {
        let key: Key
        let value: Value
    }

    private struct ValueBox: @unchecked Sendable {
        let value: Value
    }

    private let capacity: Int
    private let entries: Mutex<[Entry]>

    internal init(capacity: Int) {
        self.capacity = max(1, capacity)
        self.entries = Mutex([])
    }

    internal func getOrCreate(_ key: Key, create: () -> Value?) -> Value? {
        if let hit = entries.withLock({ list -> ValueBox? in
            guard let idx = list.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = list.remove(at: idx)
            list.append(entry)
            return ValueBox(value: entry.value)
        }) {
            return hit.value
        }
        guard let created = create() else { return nil }
        let createdBox = ValueBox(value: created)
        return entries.withLock { list -> ValueBox in
            if let idx = list.firstIndex(where: { $0.key == key }) {
                let entry = list.remove(at: idx)
                list.append(entry)
                return ValueBox(value: entry.value)
            }
            if list.count >= capacity {
                list.removeFirst()
            }
            list.append(Entry(key: key, value: createdBox.value))
            return createdBox
        }.value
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
