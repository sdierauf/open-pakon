import Foundation
import Accelerate

package let rawBlack: Float = 300.0

public enum PakonImageError: Error, LocalizedError, CustomStringConvertible, Sendable {
    case message(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .message(let s): return s
        case .cancelled: return "Cancelled"
        }
    }

    public var description: String {
        errorDescription ?? "PakonImageError"
    }
}

package enum PakonImageResources {
    package static func url(for name: String) -> URL? {
        if let u = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources") {
            return u
        }
        if let u = Bundle.module.url(forResource: name, withExtension: nil) {
            return u
        }
        if let resURL = Bundle.main.resourceURL {
            let candidates = [
                resURL.appendingPathComponent("OpenPakon_PakonImageCore.bundle/Contents/Resources/Resources/\(name)"),
                resURL.appendingPathComponent("OpenPakon_PakonImageCore.bundle/Resources/\(name)"),
                resURL.appendingPathComponent("Resources/\(name)"),
                resURL.appendingPathComponent(name),
            ]
            for c in candidates where FileManager.default.fileExists(atPath: c.path) {
                return c
            }
        }
        return nil
    }

    package static func loadData(_ name: String) throws -> Data {
        guard let u = url(for: name) else {
            throw PakonImageError.message("missing resource: \(name)")
        }
        return try Data(contentsOf: u)
    }
}

public struct ImageU16: Equatable, Sendable {
    public var rows: Int
    public var cols: Int
    public var channels: Int
    public var data: [UInt16]

    public init(rows: Int, cols: Int, channels: Int = 3, data: [UInt16]? = nil) {
        self.rows = rows
        self.cols = cols
        self.channels = channels
        if let d = data {
            precondition(d.count == rows * cols * channels)
            self.data = d
        } else {
            self.data = [UInt16](repeating: 0, count: rows * cols * channels)
        }
    }

    public init(uninitializedRows rows: Int, cols: Int, channels: Int = 3) {
        self.rows = rows
        self.cols = cols
        self.channels = channels
        let count = max(0, rows * cols * channels)
        self.data = [UInt16](unsafeUninitializedCapacity: count) { _, initializedCount in
            initializedCount = count
        }
    }

    public static func filled(rows: Int, cols: Int, channels: Int = 3, value: UInt16) -> ImageU16 {
        ImageU16(rows: rows, cols: cols, channels: channels, data: [UInt16](repeating: value, count: rows * cols * channels))
    }

    @inline(__always)
    public subscript(y: Int, x: Int, c: Int) -> UInt16 {
        get { data[(y * cols + x) * channels + c] }
        set { data[(y * cols + x) * channels + c] = newValue }
    }

    public func sliceRows(_ range: Range<Int>) -> ImageU16 {
        let y0 = max(0, min(range.lowerBound, rows))
        let y1 = max(y0, min(range.upperBound, rows))
        let h = y1 - y0
        guard h > 0, cols > 0, channels > 0 else {
            return ImageU16(rows: 0, cols: cols, channels: channels)
        }
        let stride = cols * channels
        let start = y0 * stride
        let end = y1 * stride
        return ImageU16(rows: h, cols: cols, channels: channels, data: Array(data[start..<end]))
    }

    public func slice(yRange: Range<Int>, xRange: Range<Int>) -> ImageU16 {
        let y0 = max(0, min(yRange.lowerBound, rows))
        let y1 = max(y0, min(yRange.upperBound, rows))
        let x0 = max(0, min(xRange.lowerBound, cols))
        let x1 = max(x0, min(xRange.upperBound, cols))
        let nh = y1 - y0
        let nw = x1 - x0
        if nh == 0 || nw == 0 { return ImageU16(rows: nh, cols: nw, channels: channels) }
        var out = ImageU16(uninitializedRows: nh, cols: nw, channels: channels)
        let rowWords = nw * channels
        let srcStride = cols * channels
        data.withUnsafeBufferPointer { src in
            out.data.withUnsafeMutableBufferPointer { dst in
                guard let sBase = src.baseAddress, let dBase = dst.baseAddress else { return }
                if nw == cols && x0 == 0 {
                    memcpy(dBase, sBase.advanced(by: y0 * srcStride), nh * rowWords * MemoryLayout<UInt16>.stride)
                } else {
                    let rowBytes = rowWords * MemoryLayout<UInt16>.stride
                    for dy in 0..<nh {
                        let srcOff = (y0 + dy) * srcStride + x0 * channels
                        let dstOff = dy * rowWords
                        memcpy(dBase.advanced(by: dstOff), sBase.advanced(by: srcOff), rowBytes)
                    }
                }
            }
        }
        return out
    }
}

public struct PlaneU16: Equatable, Sendable {
    public var rows: Int
    public var cols: Int
    public var data: [UInt16]

    public init(rows: Int, cols: Int, data: [UInt16]? = nil) {
        self.rows = rows
        self.cols = cols
        if let d = data {
            precondition(d.count == rows * cols)
            self.data = d
        } else {
            self.data = [UInt16](repeating: 0, count: rows * cols)
        }
    }

    public init(uninitializedRows rows: Int, cols: Int) {
        self.rows = rows
        self.cols = cols
        let count = max(0, rows * cols)
        self.data = [UInt16](unsafeUninitializedCapacity: count) { _, initializedCount in
            initializedCount = count
        }
    }

    @inline(__always)
    public subscript(y: Int, x: Int) -> UInt16 {
        get { data[y * cols + x] }
        set { data[y * cols + x] = newValue }
    }
}

package struct PlaneF32: Equatable, Sendable {
    package var rows: Int
    package var cols: Int
    package var data: [Float]

    package init(rows: Int, cols: Int, data: [Float]? = nil) {
        self.rows = rows
        self.cols = cols
        if let d = data {
            precondition(d.count == rows * cols)
            self.data = d
        } else {
            self.data = [Float](repeating: 0, count: rows * cols)
        }
    }

    package init(uninitializedRows rows: Int, cols: Int) {
        self.rows = rows
        self.cols = cols
        let count = max(0, rows * cols)
        self.data = [Float](unsafeUninitializedCapacity: count) { _, initializedCount in
            initializedCount = count
        }
    }

    @inline(__always)
    package subscript(y: Int, x: Int) -> Float {
        get { data[y * cols + x] }
        set { data[y * cols + x] = newValue }
    }
}

public struct ImageF32: Equatable, Sendable {
    public var rows: Int
    public var cols: Int
    public var channels: Int
    public var data: [Float]

    public init(rows: Int, cols: Int, channels: Int = 3, data: [Float]? = nil) {
        self.rows = rows
        self.cols = cols
        self.channels = channels
        if let d = data {
            precondition(d.count == rows * cols * channels)
            self.data = d
        } else {
            self.data = [Float](repeating: 0, count: rows * cols * channels)
        }
    }

    public init(uninitializedRows rows: Int, cols: Int, channels: Int = 3) {
        self.rows = rows
        self.cols = cols
        self.channels = channels
        let count = max(0, rows * cols * channels)
        self.data = [Float](unsafeUninitializedCapacity: count) { _, initializedCount in
            initializedCount = count
        }
    }

    @inline(__always)
    public subscript(y: Int, x: Int, c: Int) -> Float {
        get { data[(y * cols + x) * channels + c] }
        set { data[(y * cols + x) * channels + c] = newValue }
    }
}

public struct ImageU8: Equatable, Sendable {
    public var rows: Int
    public var cols: Int
    public var channels: Int
    public var data: [UInt8]

    public init(rows: Int, cols: Int, channels: Int = 3, data: [UInt8]? = nil) {
        self.rows = rows
        self.cols = cols
        self.channels = channels
        if let d = data {
            precondition(d.count == rows * cols * channels)
            self.data = d
        } else {
            self.data = [UInt8](repeating: 0, count: rows * cols * channels)
        }
    }

    public init(uninitializedRows rows: Int, cols: Int, channels: Int = 3) {
        self.rows = rows
        self.cols = cols
        self.channels = channels
        let count = max(0, rows * cols * channels)
        self.data = [UInt8](unsafeUninitializedCapacity: count) { _, initializedCount in
            initializedCount = count
        }
    }

    @inline(__always)
    public subscript(y: Int, x: Int, c: Int) -> UInt8 {
        get { data[(y * cols + x) * channels + c] }
        set { data[(y * cols + x) * channels + c] = newValue }
    }
}

public enum Picture16: Sendable {
    case rgb(ImageU16)
    case grey(PlaneU16)

    public var rows: Int {
        switch self {
        case .rgb(let im): return im.rows
        case .grey(let p): return p.rows
        }
    }

    public var cols: Int {
        switch self {
        case .rgb(let im): return im.cols
        case .grey(let p): return p.cols
        }
    }

    public var imageU16RGB: ImageU16 {
        switch self {
        case .rgb(let im): return im
        case .grey(let p):
            var out = ImageU16(uninitializedRows: p.rows, cols: p.cols, channels: 3)
            p.data.withUnsafeBufferPointer { src in
                out.data.withUnsafeMutableBufferPointer { dst in
                    guard let s = src.baseAddress, let d = dst.baseAddress else { return }
                    for i in 0..<src.count {
                        let v = s[i]
                        d[3 * i] = v
                        d[3 * i + 1] = v
                        d[3 * i + 2] = v
                    }
                }
            }
            return out
        }
    }
}

package enum ParallelContext {
    private static let key: pthread_key_t = {
        var k = pthread_key_t()
        pthread_key_create(&k, nil)
        return k
    }()

    package static let defaultChunks: Int = max(1, ProcessInfo.processInfo.activeProcessorCount * 2)

    @inline(__always)
    package static var isInOuterParallelism: Bool {
        pthread_getspecific(key) != nil
    }

    @inline(__always)
    package static func withOuterParallelism<R>(_ body: () throws -> R) rethrows -> R {
        let prev = pthread_getspecific(key)
        pthread_setspecific(key, UnsafeRawPointer(bitPattern: 1))
        defer { pthread_setspecific(key, prev) }
        return try body()
    }

    @inline(__always)
    package static func withSerialInnerParallelism<R>(_ body: () throws -> R) rethrows -> R {
        try withOuterParallelism(body)
    }
}

@inline(__always)
package func parallelRowRanges(_ count: Int, minChunk: Int = 16, _ body: (Range<Int>) -> Void) {
    if count <= 0 { return }
    if count <= minChunk || ParallelContext.isInOuterParallelism {
        body(0..<count)
        return
    }
    let chunks = min(count, ParallelContext.defaultChunks)
    let base = count / chunks
    let rem = count % chunks
    withoutActuallyEscaping(body) { escapingBody in
        nonisolated(unsafe) let fn = escapingBody
        DispatchQueue.concurrentPerform(iterations: chunks) { c in
            let start = c * base + min(c, rem)
            let end = start + base + (c < rem ? 1 : 0)
            ParallelContext.withOuterParallelism {
                fn(start..<end)
            }
        }
    }
}

@inline(__always)
package func parallelRows(_ count: Int, minChunk: Int = 16, _ body: (Int) -> Void) {
    if count <= 0 { return }
    if count <= minChunk || ParallelContext.isInOuterParallelism {
        for i in 0..<count { body(i) }
        return
    }
    parallelRowRanges(count, minChunk: minChunk) { range in
        for i in range {
            body(i)
        }
    }
}

@inline(__always)
package func floorDiv(_ a: Int, _ b: Int) -> Int {
    let q = a / b
    let r = a % b
    return (r != 0 && ((r < 0) != (b < 0))) ? q - 1 : q
}

@inline(__always)
package func posMod(_ a: Int, _ b: Int) -> Int {
    let r = a % b
    return r >= 0 ? r : r + abs(b)
}

@inline(__always)
package func roundTiesEven(_ v: Double) -> Double {
    v.rounded(.toNearestOrEven)
}

/// numpy's percentile and median on Float data, matching Hyndman & Fan type 7.
package enum Stats {
    package static func kth(_ v: inout [Float], _ k: Int) -> Float {
        let count = v.count
        precondition(k >= 0 && k < count)
        return v.withUnsafeMutableBufferPointer { buf in
            guard let p = buf.baseAddress else { return .nan }
            var lo = 0
            var hi = count - 1
            while lo < hi {
                if hi - lo <= 1 {
                    if p[hi] < p[lo] {
                        let tmp = p[lo]; p[lo] = p[hi]; p[hi] = tmp
                    }
                    return p[k]
                }
                let mid = lo + ((hi - lo) >> 1)
                if p[mid] < p[lo] { let t = p[mid]; p[mid] = p[lo]; p[lo] = t }
                if p[hi] < p[lo] { let t = p[hi]; p[hi] = p[lo]; p[lo] = t }
                if p[mid] < p[hi] { let t = p[mid]; p[mid] = p[hi]; p[hi] = t }
                let pivot = p[hi]

                // 3-way Dutch National Flag partitioning:
                // [lo..<lt] < pivot, [lt..<i] == pivot, [i...gt] unclassified, [(gt+1)...hi] > pivot
                var lt = lo
                var i = lo
                var gt = hi
                while i <= gt {
                    let x = p[i]
                    if x < pivot {
                        p[i] = p[lt]
                        p[lt] = x
                        lt += 1
                        i += 1
                    } else if x > pivot {
                        p[i] = p[gt]
                        p[gt] = x
                        gt -= 1
                    } else {
                        i += 1
                    }
                }
                if k < lt {
                    hi = lt - 1
                } else if k > gt {
                    lo = gt + 1
                } else {
                    return p[k]
                }
            }
            return p[k]
        }
    }

    package static func percentile(_ v: inout [Float], _ q: Double) -> Float {
        let n = v.count
        if n == 0 { return .nan }
        let vi = Double(n - 1) * (q / 100.0)
        let i = Int(floor(vi))
        let g = vi - Double(i)
        let lo = kth(&v, i)
        let hi: Float
        if i + 1 < n {
            var minVal = Float.infinity
            for j in (i + 1)..<n {
                if v[j] < minVal { minVal = v[j] }
            }
            hi = minVal
        } else {
            hi = lo
        }
        let d = hi - lo
        return g >= 0.5 ? hi - d * Float(1.0 - g) : lo + d * Float(g)
    }

    package static func median(_ v: inout [Float]) -> Float {
        let n = v.count
        if n == 0 { return .nan }
        let hi = kth(&v, n / 2)
        if n % 2 == 1 { return hi }
        var lo = -Float.infinity
        for j in 0..<(n / 2) {
            if v[j] > lo { lo = v[j] }
        }
        return (lo + hi) * 0.5
    }

    @inline(__always)
    package static func mean3(_ a: Float, _ b: Float, _ c: Float) -> Float {
        (a + b + c) / 3.0
    }

    package static func pairwiseSum(_ a: UnsafeBufferPointer<Float>) -> Float {
        let n = a.count
        if n < 8 {
            var r: Float = 0
            for i in 0..<n { r += a[i] }
            return r
        } else if n <= 128 {
            var r0 = a[0], r1 = a[1], r2 = a[2], r3 = a[3]
            var r4 = a[4], r5 = a[5], r6 = a[6], r7 = a[7]
            var i = 8
            let limit = n - (n % 8)
            while i < limit {
                r0 += a[i]
                r1 += a[i + 1]
                r2 += a[i + 2]
                r3 += a[i + 3]
                r4 += a[i + 4]
                r5 += a[i + 5]
                r6 += a[i + 6]
                r7 += a[i + 7]
                i += 8
            }
            var res = ((r0 + r1) + (r2 + r3)) + ((r4 + r5) + (r6 + r7))
            while i < n {
                res += a[i]
                i += 1
            }
            return res
        } else {
            var n2 = n / 2
            n2 -= n2 % 8
            let left = UnsafeBufferPointer(start: a.baseAddress, count: n2)
            let right = UnsafeBufferPointer(start: a.baseAddress?.advanced(by: n2), count: n - n2)
            return pairwiseSum(left) + pairwiseSum(right)
        }
    }

    package static func pairwiseSum(_ a: [Float]) -> Float {
        a.withUnsafeBufferPointer { pairwiseSum($0) }
    }

    package static func pairwiseSumF64(_ a: UnsafeBufferPointer<Double>) -> Double {
        let n = a.count
        if n < 8 {
            var r = 0.0
            for i in 0..<n { r += a[i] }
            return r
        } else if n <= 128 {
            var r0 = a[0], r1 = a[1], r2 = a[2], r3 = a[3]
            var r4 = a[4], r5 = a[5], r6 = a[6], r7 = a[7]
            var i = 8
            let limit = n - (n % 8)
            while i < limit {
                r0 += a[i]
                r1 += a[i + 1]
                r2 += a[i + 2]
                r3 += a[i + 3]
                r4 += a[i + 4]
                r5 += a[i + 5]
                r6 += a[i + 6]
                r7 += a[i + 7]
                i += 8
            }
            var res = ((r0 + r1) + (r2 + r3)) + ((r4 + r5) + (r6 + r7))
            while i < n {
                res += a[i]
                i += 1
            }
            return res
        } else {
            var n2 = n / 2
            n2 -= n2 % 8
            let left = UnsafeBufferPointer(start: a.baseAddress, count: n2)
            let right = UnsafeBufferPointer(start: a.baseAddress?.advanced(by: n2), count: n - n2)
            return pairwiseSumF64(left) + pairwiseSumF64(right)
        }
    }

    package static func pairwiseSumF64(_ a: [Double]) -> Double {
        a.withUnsafeBufferPointer { pairwiseSumF64($0) }
    }
}
