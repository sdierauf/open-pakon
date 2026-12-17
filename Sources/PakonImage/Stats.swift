import Foundation
import Accelerate

public let rawBlack: Float = 300.0

public enum PakonImageError: Error, LocalizedError, CustomStringConvertible {
    case message(String)

    public var errorDescription: String? {
        switch self { case .message(let s): return s }
    }

    public var description: String {
        errorDescription ?? "PakonImageError"
    }
}

public enum PakonImageResources {
    public static func url(for name: String) -> URL? {
        if let u = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources") {
            return u
        }
        if let u = Bundle.module.url(forResource: name, withExtension: nil) {
            return u
        }
        if let resURL = Bundle.main.resourceURL {
            let candidates = [
                resURL.appendingPathComponent("OpenPakon_PakonImage.bundle/Contents/Resources/Resources/\(name)"),
                resURL.appendingPathComponent("OpenPakon_PakonImage.bundle/Resources/\(name)"),
                resURL.appendingPathComponent("Resources/\(name)"),
                resURL.appendingPathComponent(name),
            ]
            for c in candidates where FileManager.default.fileExists(atPath: c.path) {
                return c
            }
        }
        return nil
    }

    public static func loadData(_ name: String) throws -> Data {
        guard let u = url(for: name) else {
            throw PakonImageError.message("missing resource: \(name)")
        }
        return try Data(contentsOf: u)
    }
}

public struct ImageU16: Equatable {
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

    public static func filled(rows: Int, cols: Int, channels: Int = 3, value: UInt16) -> ImageU16 {
        ImageU16(rows: rows, cols: cols, channels: channels, data: [UInt16](repeating: value, count: rows * cols * channels))
    }

    @inline(__always)
    public subscript(y: Int, x: Int, c: Int) -> UInt16 {
        get { data[(y * cols + x) * channels + c] }
        set { data[(y * cols + x) * channels + c] = newValue }
    }

    public func sliceRows(_ range: Range<Int>) -> ImageU16 {
        let clamped = max(0, range.lowerBound)..<min(rows, range.upperBound)
        let h = max(0, clamped.count)
        guard h > 0, cols > 0, channels > 0 else {
            return ImageU16(rows: 0, cols: cols, channels: channels)
        }
        let stride = cols * channels
        let start = clamped.lowerBound * stride
        let end = clamped.upperBound * stride
        return ImageU16(rows: h, cols: cols, channels: channels, data: Array(data[start..<end]))
    }

    public func slice(yRange: Range<Int>, xRange: Range<Int>) -> ImageU16 {
        let ys = max(0, yRange.lowerBound)..<min(rows, yRange.upperBound)
        let xs = max(0, xRange.lowerBound)..<min(cols, xRange.upperBound)
        let nh = max(0, ys.count)
        let nw = max(0, xs.count)
        var out = ImageU16(rows: nh, cols: nw, channels: channels)
        if nh == 0 || nw == 0 { return out }
        for (dy, sy) in ys.enumerated() {
            let srcOff = (sy * cols + xs.lowerBound) * channels
            let dstOff = dy * nw * channels
            out.data.replaceSubrange(dstOff..<(dstOff + nw * channels), with: data[srcOff..<(srcOff + nw * channels)])
        }
        return out
    }
}

public struct PlaneU16: Equatable {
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

    @inline(__always)
    public subscript(y: Int, x: Int) -> UInt16 {
        get { data[y * cols + x] }
        set { data[y * cols + x] = newValue }
    }
}

public struct PlaneF32: Equatable {
    public var rows: Int
    public var cols: Int
    public var data: [Float]

    public init(rows: Int, cols: Int, data: [Float]? = nil) {
        self.rows = rows
        self.cols = cols
        if let d = data {
            precondition(d.count == rows * cols)
            self.data = d
        } else {
            self.data = [Float](repeating: 0, count: rows * cols)
        }
    }

    @inline(__always)
    public subscript(y: Int, x: Int) -> Float {
        get { data[y * cols + x] }
        set { data[y * cols + x] = newValue }
    }
}

public struct ImageF32: Equatable {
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

    @inline(__always)
    public subscript(y: Int, x: Int, c: Int) -> Float {
        get { data[(y * cols + x) * channels + c] }
        set { data[(y * cols + x) * channels + c] = newValue }
    }
}

public struct ImageU8: Equatable {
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

    @inline(__always)
    public subscript(y: Int, x: Int, c: Int) -> UInt8 {
        get { data[(y * cols + x) * channels + c] }
        set { data[(y * cols + x) * channels + c] = newValue }
    }
}

public enum Picture16 {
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
            var out = ImageU16(rows: p.rows, cols: p.cols, channels: 3)
            for i in 0..<p.data.count {
                let v = p.data[i]
                out.data[3 * i] = v
                out.data[3 * i + 1] = v
                out.data[3 * i + 2] = v
            }
            return out
        }
    }
}

@inline(__always)
public func parallelRows(_ count: Int, minChunk: Int = 16, _ body: (Int) -> Void) {
    if count <= 0 { return }
    if count <= minChunk {
        for i in 0..<count { body(i) }
        return
    }
    DispatchQueue.concurrentPerform(iterations: count) { i in
        body(i)
    }
}

@inline(__always)
public func floorDiv(_ a: Int, _ b: Int) -> Int {
    let q = a / b
    let r = a % b
    return (r != 0 && ((r < 0) != (b < 0))) ? q - 1 : q
}

@inline(__always)
public func posMod(_ a: Int, _ b: Int) -> Int {
    let r = a % b
    return r >= 0 ? r : r + abs(b)
}

@inline(__always)
public func roundTiesEven(_ v: Double) -> Double {
    v.rounded(.toNearestOrEven)
}

/// numpy's percentile and median on Float data, matching Hyndman & Fan type 7.
public enum Stats {
    public static func kth(_ v: inout [Float], _ k: Int) -> Float {
        var lo = 0
        var hi = v.count - 1
        while lo < hi {
            if hi - lo <= 1 {
                if v[hi] < v[lo] { v.swapAt(lo, hi) }
                return v[k]
            }
            let mid = lo + (hi - lo) / 2
            if v[mid] < v[lo] { v.swapAt(mid, lo) }
            if v[hi] < v[lo] { v.swapAt(hi, lo) }
            if v[mid] < v[hi] { v.swapAt(mid, hi) }
            let pivot = v[hi]
            var i = lo
            var j = hi
            while true {
                repeat { i += 1 } while i < hi && v[i] < pivot
                repeat { j -= 1 } while j > lo && v[j] > pivot
                if i >= j { break }
                v.swapAt(i, j)
            }
            v.swapAt(i, hi)
            if i == k {
                return v[k]
            } else if i < k {
                lo = i + 1
            } else {
                hi = i - 1
            }
        }
        return v[k]
    }

    public static func percentile(_ v: inout [Float], _ q: Double) -> Float {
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

    public static func median(_ v: inout [Float]) -> Float {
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
    public static func mean3(_ a: Float, _ b: Float, _ c: Float) -> Float {
        (a + b + c) / 3.0
    }

    public static func pairwiseSum(_ a: UnsafeBufferPointer<Float>) -> Float {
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

    public static func pairwiseSum(_ a: [Float]) -> Float {
        a.withUnsafeBufferPointer { pairwiseSum($0) }
    }

    public static func pairwiseSumF64(_ a: UnsafeBufferPointer<Double>) -> Double {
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

    public static func pairwiseSumF64(_ a: [Double]) -> Double {
        a.withUnsafeBufferPointer { pairwiseSumF64($0) }
    }
}
