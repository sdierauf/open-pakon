import Foundation

public enum FrameFormat: String, Codable, CaseIterable, Sendable, Hashable {
    case full
    case half
    case pano

    public var fractions: (Double, Double) {
        switch self {
        case .full: return (1.0, 1.0)
        case .half: return (0.5, 0.5)
        case .pano: return (5530.0 / 3000.0, 5736.0 / 3206.0)
        }
    }

    public var name: String { rawValue }
}

public enum Framing {
    private static let geometries: [(Int, (Int, Int, Int))] = [
        (2000, (8, 3000, 3206)),
        (1500, (6, 2250, 2405)),
        (1000, (4, 1500, 1603)),
    ]

    public static func geometry(width: Int, format: FrameFormat) -> (block: Int, length: Int, pitch: Int) {
        let best = geometries.min(by: { abs($0.0 - width) < abs($1.0 - width) })!.1
        let (kl, kp) = format.fractions
        return (
            best.0,
            Int(roundTiesEven(Double(best.1) * kl)),
            Int(roundTiesEven(Double(best.2) * kp))
        )
    }

    @inline(__always)
    private static func rowMeanBinRaw(_ rowPtr: UnsafeRawPointer, count rowCount: Int, positive: Bool) -> Int {
        guard rowCount > 0 else { return positive ? 0 : 255 }
        var acc = SIMD8<UInt32>.zero
        var j = 0
        let limit = rowCount & ~7
        while j < limit {
            let raw = rowPtr.loadUnaligned(fromByteOffset: j &* 2, as: SIMD8<UInt16>.self)
            acc &+= SIMD8<UInt32>(truncatingIfNeeded: raw)
            j += 8
        }
        var sum: UInt64 = UInt64(acc[0]) + UInt64(acc[1]) + UInt64(acc[2]) + UInt64(acc[3])
            + UInt64(acc[4]) + UInt64(acc[5]) + UInt64(acc[6]) + UInt64(acc[7])
        while j < rowCount {
            sum &+= UInt64(rowPtr.loadUnaligned(fromByteOffset: j &* 2, as: UInt16.self))
            j += 1
        }
        let m = Float(Double(sum) / Double(rowCount) / 257.0)
        let clamped = Int(max(0.0, min(255.0, m)))
        return positive ? clamped : (255 - clamped)
    }

    public static func profile(ribbon: ImageU16, rowRange: Range<Int>? = nil, block: Int, positive: Bool) -> [Int] {
        guard block > 0 else { return [] }
        let r0 = max(0, min(rowRange?.lowerBound ?? 0, ribbon.rows))
        let r1 = max(r0, min(rowRange?.upperBound ?? ribbon.rows, ribbon.rows))
        let availRows = r1 - r0
        let n = availRows / block
        guard n > 0 else { return [] }
        let rowCount = ribbon.cols * ribbon.channels
        guard rowCount > 0 else { return [] }
        let rowStrideBytes = rowCount * 2
        var out = [Int](unsafeUninitializedCapacity: n) { _, initializedCount in
            initializedCount = n
        }
        ribbon.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            out.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                parallelRows(n) { i in
                    let rowIdx = r0 + i * block
                    dstBase[i] = rowMeanBinRaw(base.advanced(by: rowIdx * rowStrideBytes), count: rowCount, positive: positive)
                }
            }
        }
        return out
    }

    public static func profile(mapped: NpyArray, rowRange: Range<Int>? = nil, block: Int, positive: Bool) -> [Int] {
        guard block > 0,
              mapped.shape.count == 3,
              mapped.descr == "<u2" || mapped.descr == "|u2" else { return [] }
        let rows = mapped.shape[0]
        let cols = mapped.shape[1]
        let ch = mapped.shape[2]
        let rowCount = cols * ch
        guard rows > 0, rowCount > 0 else { return [] }
        let rowStrideBytes = rowCount * 2
        let maxAvailRows = max(0, mapped.payloadCountBytes / rowStrideBytes)
        let safeRows = min(rows, maxAvailRows)
        let r0 = max(0, min(rowRange?.lowerBound ?? 0, safeRows))
        let r1 = max(r0, min(rowRange?.upperBound ?? safeRows, safeRows))
        let availRows = r1 - r0
        let n = availRows / block
        guard n > 0 else { return [] }
        var out = [Int](unsafeUninitializedCapacity: n) { _, initializedCount in
            initializedCount = n
        }
        mapped.data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            let base = rawBase.advanced(by: mapped.payloadOffset)
            out.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                parallelRows(n) { i in
                    let rowIdx = r0 + i * block
                    dstBase[i] = rowMeanBinRaw(base.advanced(by: rowIdx * rowStrideBytes), count: rowCount, positive: positive)
                }
            }
        }
        return out
    }

    public static func profile(mapped: NpyArray, positive: Bool, block: Int, rowRange: Range<Int>? = nil) -> [Int] {
        profile(mapped: mapped, rowRange: rowRange, block: block, positive: positive)
    }

    public static func threshold(_ prof: [Int]) -> Int {
        var h = [Int64](repeating: 0, count: 256)
        for v in prof where v >= 0 && v < 256 {
            h[v] += 1
        }
        let floorCnt = Int64(prof.count / 150)
        var peak = 0
        var pk: Int64 = 0
        for i in 0..<min(h.count, 0xFA + 2) {
            let hv = h[i]
            if pk > floorCnt && hv < pk * 3 / 5 {
                break
            }
            if hv > pk {
                pk = hv
                peak = i
            }
        }
        var lo = peak
        while lo > 0 && h[lo] >= pk / 20 {
            lo -= 1
        }
        var hi = peak
        let top = min(peak + 50, 255)
        while hi < top && h[hi] >= pk / 10 {
            hi += 1
        }
        if (peak - lo) * 4 < (hi - peak) {
            var t = peak
            while t < 255 && h[t] >= pk / 2 {
                t += 1
            }
            return t
        }
        return hi + (hi - peak) / 2
    }

    private static func runs(_ ones: [Bool]) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        var i = 0
        while i < ones.count {
            if ones[i] {
                let s = i
                while i < ones.count && ones[i] { i += 1 }
                out.append((s, i - s))
            } else {
                i += 1
            }
        }
        return out
    }

    public static func place(_ prof: [Int], plen: Int, pitch: Int) -> [Int] {
        let lo = plen * 95 / 100
        let hi = plen * 115 / 100
        func good(_ t: Int) -> Int {
            var count = 0
            var runLen = 0
            for v in prof {
                if v > t {
                    runLen += 1
                } else if runLen > 0 {
                    if runLen > lo && runLen < hi { count += 1 }
                    runLen = 0
                }
            }
            if runLen > lo && runLen < hi { count += 1 }
            return count
        }

        let t0 = threshold(prof)
        var bestN = good(t0)
        var bestT = t0
        for step in [2, -2] {
            var t = t0
            while 1 <= t + step && t + step <= 0xFF {
                t += step
                let g = good(t)
                if g < bestN { break }
                if g > bestN {
                    bestN = g
                    bestT = t
                }
            }
        }

        let ones = prof.map { $0 > bestT }
        let n = ones.count
        var pics: [Int: Int] = [:]
        func put(_ p: Int) {
            let key = floorDiv(p * 2, pitch)
            if pics[key] == nil {
                pics[key] = p
            }
        }

        for (s, l) in runs(ones) {
            if lo < l && l < hi {
                put(s + floorDiv(l - plen, 3))
            } else if lo + pitch < l && l < hi + pitch {
                put(s + floorDiv(l - pitch - plen, 3))
                put(s + pitch)
            }
        }

        if pics.isEmpty {
            let off = floorDiv(pitch - plen, 2)
            let count = max(0, floorDiv(n - 4, pitch))
            return (0..<count).map { off + $0 * pitch }
        }

        let found = pics.values.sorted()
        if found.count >= 2 {
            for idx in 0..<(found.count - 1) {
                let a = found[idx]
                let b = found[idx + 1]
                let span = b - a
                var k = floorDiv(span, pitch)
                if span - k * pitch < floorDiv(pitch, 4) {
                    k -= 1
                }
                if k >= 1 {
                    for j in 1...k {
                        put(a + floorDiv(j * span, k + 1))
                    }
                }
            }
        }

        let gap = max(pitch - plen, 1)
        var cum = [Int](repeating: 0, count: ones.count + 1)
        for (i, o) in ones.enumerated() {
            cum[i + 1] = cum[i] + (o ? 1 : 0)
        }

        func estimate(_ start: Int) -> Int? {
            var bestKey: (Int, Int)?
            var bestP: Int?
            for k in 0..<gap {
                let p = start + k
                if p < 0 || p + plen > n { continue }
                let key = (cum[p + plen] - cum[p], -abs(k - floorDiv(gap, 2)))
                if let bk = bestKey {
                    if key.0 > bk.0 || (key.0 == bk.0 && key.1 > bk.1) {
                        bestKey = key
                        bestP = p
                    }
                } else {
                    bestKey = key
                    bestP = p
                }
            }
            if let bk = bestKey, let bp = bestP, bk.0 >= floorDiv(plen, 2) {
                return bp
            }
            return nil
        }

        var last = pics.values.max()!
        while let q = estimate(last + plen + floorDiv(gap, 2)), q > last {
            put(q)
            last = q
        }
        var first = pics.values.min()!
        while let q = estimate(first - pitch - floorDiv(gap, 2)), q < first {
            put(q)
            first = q
        }

        var out = Array(Set(pics.values))
        out.sort()
        return out
    }

    public static func frameGrid(ribbon: ImageU16, rowRange: Range<Int>? = nil, positive: Bool, format: FrameFormat) -> (starts: [Int], length: Int, pitch: Int) {
        let (block, length, pitch) = geometry(width: ribbon.cols, format: format)
        let starts = place(profile(ribbon: ribbon, rowRange: rowRange, block: block, positive: positive), plen: length / block, pitch: pitch / block)
        let r0 = max(0, min(rowRange?.lowerBound ?? 0, ribbon.rows))
        let r1 = max(r0, min(rowRange?.upperBound ?? ribbon.rows, ribbon.rows))
        let rows = r1 - r0
        let maxStart = max(0, rows - length)
        var s = starts.map { min(max($0 * block, 0), maxStart) }
        s = Array(Set(s)).sorted()
        return (s, length, pitch)
    }

    public static func frameGrid(mapped: NpyArray, rowRange: Range<Int>? = nil, positive: Bool, format: FrameFormat) -> (starts: [Int], length: Int, pitch: Int) {
        let rowsTotal = mapped.shape.count >= 1 ? mapped.shape[0] : 0
        let cols = mapped.shape.count >= 2 ? mapped.shape[1] : 0
        let (block, length, pitch) = geometry(width: cols, format: format)
        let starts = place(profile(mapped: mapped, rowRange: rowRange, block: block, positive: positive), plen: length / block, pitch: pitch / block)
        let r0 = max(0, min(rowRange?.lowerBound ?? 0, rowsTotal))
        let r1 = max(r0, min(rowRange?.upperBound ?? rowsTotal, rowsTotal))
        let rows = r1 - r0
        let maxStart = max(0, rows - length)
        var s = starts.map { min(max($0 * block, 0), maxStart) }
        s = Array(Set(s)).sorted()
        return (s, length, pitch)
    }
}
