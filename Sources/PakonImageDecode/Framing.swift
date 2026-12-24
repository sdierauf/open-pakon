import Foundation
import PakonImageCore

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
    private static func bandCount(forCols cols: Int) -> Int {
        min(20, max(1, cols / 32))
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

    @inline(__always)
    private static func fillRowBandMeansRaw(
        _ rowPtr: UnsafeRawPointer,
        cols: Int,
        channels: Int,
        bands: Int,
        positive: Bool,
        dst: UnsafeMutablePointer<Float>
    ) {
        guard cols > 0, channels > 0, bands > 0 else { return }
        for b in 0..<bands {
            let c0 = (b * cols) / bands
            let c1 = ((b + 1) * cols) / bands
            let elemStart = c0 * channels
            let elemCount = (c1 - c0) * channels
            guard elemCount > 0 else {
                dst[b] = positive ? 0.0 : 255.0
                continue
            }
            let ptr = rowPtr.advanced(by: elemStart &* 2)
            var acc = SIMD8<UInt32>.zero
            var j = 0
            let limit = elemCount & ~7
            while j < limit {
                let raw = ptr.loadUnaligned(fromByteOffset: j &* 2, as: SIMD8<UInt16>.self)
                acc &+= SIMD8<UInt32>(truncatingIfNeeded: raw)
                j += 8
            }
            var sum: UInt64 = UInt64(acc[0]) + UInt64(acc[1]) + UInt64(acc[2]) + UInt64(acc[3])
                + UInt64(acc[4]) + UInt64(acc[5]) + UInt64(acc[6]) + UInt64(acc[7])
            while j < elemCount {
                sum &+= UInt64(ptr.loadUnaligned(fromByteOffset: j &* 2, as: UInt16.self))
                j += 1
            }
            let m = Float(Double(sum) / Double(elemCount) / 257.0)
            let clamped = max(0.0, min(255.0, m))
            dst[b] = positive ? clamped : (255.0 - clamped)
        }
    }

    private static func readBandMatrix(
        ribbon: ImageU16,
        rowRange: Range<Int>,
        bands: Int,
        positive: Bool
    ) -> [Float] {
        let count = max(0, rowRange.count)
        guard count > 0, bands > 0 else { return [] }
        let rowStrideBytes = ribbon.cols * ribbon.channels * 2
        var out = [Float](repeating: positive ? 0.0 : 255.0, count: count * bands)
        ribbon.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            out.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                for i in 0..<count {
                    let y = rowRange.lowerBound + i
                    if y >= 0 && y < ribbon.rows {
                        fillRowBandMeansRaw(
                            base.advanced(by: y * rowStrideBytes),
                            cols: ribbon.cols,
                            channels: ribbon.channels,
                            bands: bands,
                            positive: positive,
                            dst: dstBase.advanced(by: i * bands)
                        )
                    }
                }
            }
        }
        return out
    }

    private static func readBandMatrix(
        mapped: NpyArray,
        rowRange: Range<Int>,
        bands: Int,
        positive: Bool
    ) -> [Float] {
        let count = max(0, rowRange.count)
        guard count > 0, bands > 0,
              mapped.shape.count == 3,
              mapped.descr == "<u2" || mapped.descr == "|u2" else { return [] }
        let rows = mapped.shape[0]
        let cols = mapped.shape[1]
        let ch = mapped.shape[2]
        let rowCount = cols * ch
        guard rows > 0, rowCount > 0 else { return [] }
        let rowStrideBytes = rowCount * 2
        let safeRows = min(rows, max(0, mapped.payloadCountBytes / rowStrideBytes))
        var out = [Float](repeating: positive ? 0.0 : 255.0, count: count * bands)
        mapped.data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return }
            let base = rawBase.advanced(by: mapped.payloadOffset)
            out.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                for i in 0..<count {
                    let y = rowRange.lowerBound + i
                    if y >= 0 && y < safeRows {
                        fillRowBandMeansRaw(
                            base.advanced(by: y * rowStrideBytes),
                            cols: cols,
                            channels: ch,
                            bands: bands,
                            positive: positive,
                            dst: dstBase.advanced(by: i * bands)
                        )
                    }
                }
            }
        }
        return out
    }

    public static func rowMeanBin(ribbon: ImageU16, row: Int, positive: Bool) -> Int {
        guard row >= 0, row < ribbon.rows else { return positive ? 0 : 255 }
        let rowCount = ribbon.cols * ribbon.channels
        guard rowCount > 0 else { return positive ? 0 : 255 }
        let rowStrideBytes = rowCount * 2
        return ribbon.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return positive ? 0 : 255 }
            return rowMeanBinRaw(base.advanced(by: row * rowStrideBytes), count: rowCount, positive: positive)
        }
    }

    public static func rowMeanBin(mapped: NpyArray, row: Int, positive: Bool) -> Int {
        guard mapped.shape.count == 3,
              mapped.descr == "<u2" || mapped.descr == "|u2" else { return positive ? 0 : 255 }
        let rows = mapped.shape[0]
        let cols = mapped.shape[1]
        let ch = mapped.shape[2]
        let rowCount = cols * ch
        guard rows > 0, rowCount > 0 else { return positive ? 0 : 255 }
        let rowStrideBytes = rowCount * 2
        let maxAvailRows = max(0, mapped.payloadCountBytes / rowStrideBytes)
        let safeRows = min(rows, maxAvailRows)
        guard row >= 0, row < safeRows else { return positive ? 0 : 255 }
        return mapped.data.withUnsafeBytes { raw in
            guard let rawBase = raw.baseAddress else { return positive ? 0 : 255 }
            let base = rawBase.advanced(by: mapped.payloadOffset)
            return rowMeanBinRaw(base.advanced(by: row * rowStrideBytes), count: rowCount, positive: positive)
        }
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

    private static func placeWithThreshold(_ prof: [Int], plen: Int, pitch: Int) -> (starts: [Int], bestT: Int) {
        let lo = plen * 88 / 100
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
                put(s + floorDiv(l - plen, 2))
            } else if lo + pitch < l && l < hi + pitch {
                put(s + floorDiv(l - pitch - plen, 2))
                put(s + pitch)
            }
        }

        if pics.isEmpty {
            let off = floorDiv(pitch - plen, 2)
            let count = max(0, floorDiv(n - 4, pitch))
            return ((0..<count).map { off + $0 * pitch }, bestT)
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
        return (out, bestT)
    }

    public static func place(_ prof: [Int], plen: Int, pitch: Int) -> [Int] {
        placeWithThreshold(prof, plen: plen, pitch: pitch).starts
    }

    public static func refineRunEdges(
        rowMean: (Int) -> Int,
        approxL: Int,
        approxR: Int,
        rows: Int,
        block: Int,
        thresh: Int
    ) -> (exactL: Int, exactR: Int, leftContrast: Int, rightContrast: Int) {
        func pct(_ vals: [Int], _ p: Double) -> Int {
            var s = vals
            s.sort()
            let idx = max(0, min(s.count - 1, Int(Double(s.count - 1) * p)))
            return s[idx]
        }

        let rad = max(1, 2 * block)
        var exactL = max(0, min(rows, approxL))
        var leftContrast = 0

        let wL0 = max(0, approxL - rad)
        let wL1 = min(rows, approxL + rad + 1)
        if wL0 < wL1 {
            var outerVals: [Int] = []
            var innerVals: [Int] = []
            var windowVals: [Int] = []
            windowVals.reserveCapacity(wL1 - wL0)
            for y in wL0..<wL1 {
                let v = rowMean(y)
                windowVals.append(v)
                if y <= approxL { outerVals.append(v) }
                if y >= approxL { innerVals.append(v) }
            }
            if !outerVals.isEmpty && !innerVals.isEmpty {
                let rebateL = pct(outerVals, 0.15)
                let insideL = pct(innerVals, 0.85)
                let contrast = insideL - rebateL
                if contrast >= 12 {
                    let t75 = max(thresh, rebateL + (contrast * 3) / 4)
                    if let off = windowVals.firstIndex(where: { $0 >= t75 }) {
                        exactL = wL0 + off
                        leftContrast = contrast
                    }
                }
            }
        }

        var exactR = max(0, min(rows, approxR))
        var rightContrast = 0

        let wR0 = max(0, approxR - rad)
        let wR1 = min(rows, approxR + rad + 1)
        if wR0 < wR1 {
            var innerVals: [Int] = []
            var outerVals: [Int] = []
            var windowVals: [Int] = []
            windowVals.reserveCapacity(wR1 - wR0)
            for y in wR0..<wR1 {
                let v = rowMean(y)
                windowVals.append(v)
                if y < approxR { innerVals.append(v) }
                if y >= approxR { outerVals.append(v) }
            }
            if !outerVals.isEmpty && !innerVals.isEmpty {
                let insideR = pct(innerVals, 0.85)
                let rebateR = pct(outerVals, 0.15)
                let contrast = insideR - rebateR
                if contrast >= 12 {
                    let t75 = max(thresh, rebateR + (contrast * 3) / 4)
                    if let off = windowVals.lastIndex(where: { $0 >= t75 }) {
                        exactR = wR0 + off + 1
                        rightContrast = contrast
                    }
                }
            }
        }

        return (exactL, exactR, leftContrast, rightContrast)
    }

    // MARK: - 2D Band-Aware Edge Measurement & Roll-Wide Mask Shape

    private static func percentileFloat(_ values: [Float], _ p: Double) -> Float {
        guard !values.isEmpty else { return 0.0 }
        var s = values
        s.sort()
        let idx = max(0, min(s.count - 1, Int(Double(s.count - 1) * p)))
        return s[idx]
    }

    private static func percentileDouble(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return 0.0 }
        var s = values
        s.sort()
        let idx = max(0, min(s.count - 1, Int(Double(s.count - 1) * p)))
        return s[idx]
    }

    private static func medianDouble(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0.0 }
        var s = values
        s.sort()
        let mid = s.count / 2
        if s.count % 2 == 1 { return s[mid] }
        return 0.5 * (s[mid - 1] + s[mid])
    }

    private static func medianInt(_ values: [Int]) -> Int {
        guard !values.isEmpty else { return 0 }
        var s = values
        s.sort()
        let mid = s.count / 2
        if s.count % 2 == 1 { return s[mid] }
        return (s[mid - 1] + s[mid]) / 2
    }

    /// Detects the clean left transition (rebate -> exposed image) in a single column band,
    /// walking to 90% of the local immediate-inside plateau so optical penumbra is cleared
    /// without being dragged inward by brighter image content deeper in the frame.
    private static func detectBandEdgeLeft(
        _ vals: [Float],
        w0: Int,
        approxL: Int,
        block: Int,
        bestT: Int
    ) -> Int? {
        let n = vals.count
        guard n >= 8 else { return nil }
        let relApprox = max(0, min(n - 1, approxL - w0))
        let outerEnd = max(4, min(n - 4, max(relApprox + 1, n / 4)))
        let outerSlice = Array(vals[0..<outerEnd])
        let rebate = percentileFloat(outerSlice, 0.15)
        guard rebate <= Float(bestT) + 18.0 else { return nil }

        // Anchor scan at the deepest gap point in the outer portion so an adjacent frame
        // entering vals[0] on a tight gap cannot trigger a false early crossing.
        var gapMinIdx = 0
        var gapMinVal = vals[0]
        for i in 1..<outerEnd {
            if vals[i] < gapMinVal {
                gapMinVal = vals[i]
                gapMinIdx = i
            }
        }
        guard gapMinVal <= Float(bestT) + 18.0 else { return nil }

        let innerStart = max(gapMinIdx + 1, min(n - 4, min(relApprox, (n * 3) / 4)))
        guard innerStart < n else { return nil }
        let coarseInside = percentileFloat(Array(vals[innerStart..<n]), 0.80)
        let coarseContrast = coarseInside - rebate
        guard coarseContrast >= 14.0 else { return nil }

        let t50 = rebate + 0.50 * coarseContrast
        var idx50: Int?
        for i in gapMinIdx..<n {
            if vals[i] >= t50 {
                idx50 = i
                break
            }
        }
        guard let midIdx = idx50, midIdx > gapMinIdx else { return nil }

        let localWin = max(8, 2 * block)
        let platLo = min(n - 1, midIdx + max(2, block / 2))
        let platHi = min(n, platLo + localWin)
        let localInside: Float
        if platHi > platLo {
            localInside = percentileFloat(Array(vals[platLo..<platHi]), 0.70)
        } else {
            localInside = coarseInside
        }
        let localContrast = localInside - rebate
        guard localContrast >= 14.0 else { return nil }

        let t90 = rebate + 0.90 * localContrast
        let scanLo = max(gapMinIdx, midIdx - max(4, block))
        let scanHi = min(n, platLo + max(4, block))
        var hit: Int?
        if scanLo < scanHi {
            for i in scanLo..<scanHi {
                if vals[i] >= t90 {
                    hit = i
                    break
                }
            }
        }
        return w0 + (hit ?? midIdx)
    }

    /// Symmetric right edge (exposed image -> rebate) in a single column band.
    /// Returns the exclusive end row of the exposed frame.
    private static func detectBandEdgeRight(
        _ vals: [Float],
        w0: Int,
        approxR: Int,
        block: Int,
        bestT: Int
    ) -> Int? {
        let n = vals.count
        guard n >= 8 else { return nil }
        let relApprox = max(0, min(n - 1, approxR - w0))
        let outerStart = max(4, min(n - 4, min(relApprox, (n * 3) / 4)))
        let outerSlice = Array(vals[outerStart..<n])
        let rebate = percentileFloat(outerSlice, 0.15)
        guard rebate <= Float(bestT) + 18.0 else { return nil }

        var gapMinIdx = n - 1
        var gapMinVal = vals[n - 1]
        for i in stride(from: n - 2, through: outerStart, by: -1) {
            if vals[i] < gapMinVal {
                gapMinVal = vals[i]
                gapMinIdx = i
            }
        }
        guard gapMinVal <= Float(bestT) + 18.0 else { return nil }

        let innerEnd = min(gapMinIdx, max(4, max(relApprox, n / 4)))
        guard innerEnd > 0 else { return nil }
        let coarseInside = percentileFloat(Array(vals[0..<innerEnd]), 0.80)
        let coarseContrast = coarseInside - rebate
        guard coarseContrast >= 14.0 else { return nil }

        let t50 = rebate + 0.50 * coarseContrast
        var idx50: Int?
        for i in stride(from: gapMinIdx, through: 0, by: -1) {
            if vals[i] >= t50 {
                idx50 = i
                break
            }
        }
        guard let midIdx = idx50, midIdx < gapMinIdx else { return nil }

        let localWin = max(8, 2 * block)
        let platHi = max(1, midIdx + 1 - max(2, block / 2))
        let platLo = max(0, platHi - localWin)
        let localInside: Float
        if platHi > platLo {
            localInside = percentileFloat(Array(vals[platLo..<platHi]), 0.70)
        } else {
            localInside = coarseInside
        }
        let localContrast = localInside - rebate
        guard localContrast >= 14.0 else { return nil }

        let t90 = rebate + 0.90 * localContrast
        let scanHi = min(gapMinIdx + 1, midIdx + 1 + max(4, block))
        let scanLo = max(0, platHi - max(4, block))
        var hit: Int?
        if scanLo < scanHi {
            for i in stride(from: scanHi - 1, through: scanLo, by: -1) {
                if vals[i] >= t90 {
                    hit = i + 1
                    break
                }
            }
        }
        return w0 + (hit ?? (midIdx + 1))
    }

    private static func measureFrameBandEdges(
        approxL: Int,
        approxR: Int,
        rows: Int,
        block: Int,
        bands: Int,
        bestT: Int,
        winOut: Int,
        winIn: Int,
        readBands: (Range<Int>) -> [Float]
    ) -> (left: [Int?], right: [Int?]) {
        let wL0 = max(0, approxL - winOut)
        let wL1 = min(rows, approxL + winIn + 1)
        let wR0 = max(0, approxR - winIn)
        let wR1 = min(rows, approxR + winOut + 1)

        var leftEdges = [Int?](repeating: nil, count: bands)
        var rightEdges = [Int?](repeating: nil, count: bands)

        if wL1 > wL0 {
            let matL = readBands(wL0..<wL1)
            let nL = wL1 - wL0
            var colBuf = [Float](repeating: 0, count: nL)
            for b in 0..<bands {
                for i in 0..<nL {
                    colBuf[i] = matL[i * bands + b]
                }
                leftEdges[b] = detectBandEdgeLeft(colBuf, w0: wL0, approxL: approxL, block: block, bestT: bestT)
            }
        }

        if wR1 > wR0 {
            let matR = readBands(wR0..<wR1)
            let nR = wR1 - wR0
            var colBuf = [Float](repeating: 0, count: nR)
            for b in 0..<bands {
                for i in 0..<nR {
                    colBuf[i] = matR[i * bands + b]
                }
                rightEdges[b] = detectBandEdgeRight(colBuf, w0: wR0, approxR: approxR, block: block, bestT: bestT)
            }
        }

        return (leftEdges, rightEdges)
    }

    /// Spatially despikes sudden inward dark-content outliers when too few frames (< 3)
    /// are available to learn the mask shape by cross-roll consensus, while preserving
    /// smooth slants and curved/bowed edges.
    private static func rejectSpatialInwardSpikes(
        _ shape: [Double],
        validMask: [Bool],
        isLeft: Bool
    ) -> [Double] {
        let bCount = shape.count
        guard bCount >= 5 else { return shape }
        var pts: [(Int, Double)] = []
        for b in 0..<bCount where validMask[b] {
            pts.append((b, shape[b]))
        }
        guard pts.count >= 4 else { return shape }

        let minDx = max(2, bCount / 4)
        var slopes: [Double] = []
        for i in 0..<pts.count {
            for j in (i + 1)..<pts.count {
                let dx = pts[j].0 - pts[i].0
                if dx >= minDx {
                    slopes.append((pts[j].1 - pts[i].1) / Double(dx))
                }
            }
        }
        guard !slopes.isEmpty else { return shape }
        let slope = medianDouble(slopes)

        var out = shape
        for b in 0..<bCount where validMask[b] {
            var nb: [Double] = []
            for d in [-2, -1, 1, 2] {
                let k = b + d
                if k >= 0 && k < bCount && validMask[k] {
                    nb.append(shape[k] + slope * Double(b - k))
                }
            }
            if nb.count >= 2 {
                let pred = medianDouble(nb)
                let inwardErr = isLeft ? (shape[b] - pred) : (pred - shape[b])
                if inwardErr > 6.0 {
                    out[b] = pred
                }
            }
        }
        return out
    }

    /// Learns the roll-wide 2D mask edge profile (capturing slant, bow, film-flatness curve,
    /// and rounded corners) across all measured frames while rejecting dark-image-edge outliers.
    static func learnRollShape(
        _ frameEdgesList: [[Int?]],
        isLeft: Bool,
        bands: Int
    ) -> [Double] {
        guard bands > 0 else { return [] }
        var shape = [Double](repeating: 0.0, count: bands)
        let minBandsForFrame = min(bands, max(1, min(3, bands / 4)))

        for _ in 0..<2 {
            var perBandRel = [[Double]](repeating: [], count: bands)
            for edges in frameEdgesList {
                guard edges.count == bands else { continue }
                var ests: [Double] = []
                ests.reserveCapacity(bands)
                for b in 0..<bands {
                    if let e = edges[b] {
                        ests.append(Double(e) - shape[b])
                    }
                }
                guard ests.count >= minBandsForFrame else { continue }
                // Dark image content only pushes L positive (+) and R negative (-),
                // so a slightly outward quantile resists dark-edge bias.
                let anchor = percentileDouble(ests, isLeft ? 0.35 : 0.65)
                for b in 0..<bands {
                    if let e = edges[b] {
                        perBandRel[b].append(Double(e) - anchor)
                    }
                }
            }

            var newShape = shape
            var validMask = [Bool](repeating: false, count: bands)
            var maxCount = 0
            for b in 0..<bands {
                let vals = perBandRel[b]
                maxCount = max(maxCount, vals.count)
                if vals.count >= 3 {
                    newShape[b] = percentileDouble(vals, isLeft ? 0.35 : 0.65)
                    validMask[b] = true
                } else if !vals.isEmpty {
                    newShape[b] = medianDouble(vals)
                    validMask[b] = true
                }
            }

            if maxCount > 0 && maxCount < 3 {
                newShape = rejectSpatialInwardSpikes(newShape, validMask: validMask, isLeft: isLeft)
            }

            if validMask.contains(true) && validMask.contains(false) {
                for b in 0..<bands where !validMask[b] {
                    var bestK = b
                    var bestDist = Int.max
                    for k in 0..<bands where validMask[k] {
                        let d = abs(k - b)
                        if d < bestDist {
                            bestDist = d
                            bestK = k
                        }
                    }
                    newShape[b] = newShape[bestK]
                }
            }

            let med = medianDouble(newShape)
            for b in 0..<bands {
                shape[b] = newShape[b] - med
            }
        }
        return shape
    }

    private struct EdgeSummary {
        let anchor: Double
        let innermost: Double
        let inlierCount: Int
    }

    /// Computes a frame's anchor and innermost clean edge coordinate using the learned roll mask
    /// shape plus a bounded robust Theil-Sen residual tilt (captures slight per-frame film-feed
    /// weave while staying immune to dark-image-edge bands).
    private static func frameEdgeSummary(
        _ edges: [Int?],
        shape: [Double],
        isLeft: Bool
    ) -> EdgeSummary? {
        let bCount = edges.count
        guard bCount > 0, shape.count == bCount else { return nil }
        var ests: [(band: Int, edge: Int, residual: Double)] = []
        ests.reserveCapacity(bCount)
        for b in 0..<bCount {
            if let e = edges[b] {
                ests.append((b, e, Double(e) - shape[b]))
            }
        }
        guard !ests.isEmpty else { return nil }

        let sortedRes = ests.map(\.residual).sorted()
        var anchor0: Double
        if sortedRes.count >= 4 {
            anchor0 = percentileDouble(sortedRes, isLeft ? 0.25 : 0.75)
        } else if sortedRes.count >= 2 {
            anchor0 = percentileDouble(sortedRes, isLeft ? 0.35 : 0.65)
        } else {
            anchor0 = sortedRes[0]
        }

        let tol = 6.0
        var inliers = ests.filter { abs($0.residual - anchor0) <= tol }
        if inliers.count < max(1, min(3, ests.count)) {
            anchor0 = medianDouble(sortedRes)
            inliers = ests.filter { abs($0.residual - anchor0) <= tol }
        }
        guard !inliers.isEmpty else { return nil }

        let centerB = 0.5 * Double(bCount - 1)
        var slope = 0.0
        if bCount >= 4 && inliers.count >= max(4, bCount / 3) {
            let minDx = max(2, bCount / 4)
            var slopes: [Double] = []
            for i in 0..<inliers.count {
                for j in (i + 1)..<inliers.count {
                    let dx = inliers[j].band - inliers[i].band
                    if dx >= minDx {
                        slopes.append((inliers[j].residual - inliers[i].residual) / Double(dx))
                    }
                }
            }
            if !slopes.isEmpty {
                let rawSlope = medianDouble(slopes)
                let maxSlope = 8.0 / max(1.0, Double(bCount - 1))
                slope = max(-maxSlope, min(maxSlope, rawSlope))
            }
        }

        let detrended = inliers.map { $0.residual - slope * (Double($0.band) - centerB) }
        let anchor = medianDouble(detrended)

        var curve = [Double](repeating: 0, count: bCount)
        for b in 0..<bCount {
            curve[b] = anchor + slope * (Double(b) - centerB) + shape[b]
        }
        var innermost = isLeft ? curve.max()! : curve.min()!
        if bCount >= 4 {
            let d0 = curve[0] - curve[1]
            let d1 = curve[bCount - 1] - curve[bCount - 2]
            let corner0 = curve[0] + max(-3.0, min(3.0, 0.5 * d0))
            let corner1 = curve[bCount - 1] + max(-3.0, min(3.0, 0.5 * d1))
            if isLeft {
                innermost = max(innermost, max(corner0, corner1))
            } else {
                innermost = min(innermost, min(corner0, corner1))
            }
        }

        return EdgeSummary(anchor: anchor, innermost: innermost, inlierCount: inliers.count)
    }

    struct SegmentMeasurement {
        var widths: [Int]
        var pitches: [Int]
        var runLeftEdges: [[Int?]]
        var runRightEdges: [[Int?]]
        var bands: Int
        var bestT: Int
    }

    private static func measureCleanRuns(
        prof: [Int],
        rows: Int,
        block: Int,
        bands: Int,
        nomLength: Int,
        nomPitch: Int,
        readBands: (Range<Int>) -> [Float]
    ) -> (runL: [[Int?]], runR: [[Int?]], bestT: Int) {
        guard !prof.isEmpty, block > 0, rows > 0, bands > 0 else { return ([], [], 0) }
        let plen = max(1, nomLength / block)
        let pitchBlocks = max(plen + 1, nomPitch / block)
        let (_, bestT) = placeWithThreshold(prof, plen: plen, pitch: pitchBlocks)
        let ones = prof.map { $0 > bestT }
        let n = ones.count
        let lo = plen * 88 / 100
        let hi = plen * 115 / 100

        let radOut = max(24, block * 6)
        let radIn = max(32, block * 8)

        var validRuns: [(Int, Int)] = []
        for (s, l) in runs(ones) {
            if s > 0 && s + l < n && lo < l && l < hi {
                validRuns.append((s, l))
            }
        }
        guard !validRuns.isEmpty else { return ([], [], bestT) }

        var runL = [[Int?]](repeating: [], count: validRuns.count)
        var runR = [[Int?]](repeating: [], count: validRuns.count)
        runL.withUnsafeMutableBufferPointer { lBuf in
            runR.withUnsafeMutableBufferPointer { rBuf in
                guard let lPtr = lBuf.baseAddress, let rPtr = rBuf.baseAddress else { return }
                parallelRows(validRuns.count, minChunk: 1) { idx in
                    let (s, l) = validRuns[idx]
                    let measured = measureFrameBandEdges(
                        approxL: s * block,
                        approxR: (s + l) * block,
                        rows: rows,
                        block: block,
                        bands: bands,
                        bestT: bestT,
                        winOut: radOut,
                        winIn: radIn,
                        readBands: readBands
                    )
                    lPtr[idx] = measured.left
                    rPtr[idx] = measured.right
                }
            }
        }
        return (runL, runR, bestT)
    }

    static func summarizeRuns(
        runLeftEdges: [[Int?]],
        runRightEdges: [[Int?]],
        shapeL: [Double],
        shapeR: [Double],
        bands: Int,
        nomLength: Int,
        nomPitch: Int
    ) -> (widths: [Int], pitches: [Int]) {
        let lenLo = nomLength * 88 / 100
        let lenHi = nomLength * 115 / 100
        let pitchLo = nomPitch * 88 / 100
        let pitchHi = nomPitch * 115 / 100
        let minSummaryInliers = min(bands, max(1, min(3, bands / 4)))

        var widths: [Int] = []
        var pitches: [Int] = []
        var prevAnchorL: Double?

        for i in 0..<min(runLeftEdges.count, runRightEdges.count) {
            guard let sL = frameEdgeSummary(runLeftEdges[i], shape: shapeL, isLeft: true),
                  let sR = frameEdgeSummary(runRightEdges[i], shape: shapeR, isLeft: false),
                  sL.inlierCount >= minSummaryInliers,
                  sR.inlierCount >= minSummaryInliers else {
                continue
            }
            let innerLen = Int(floor(sR.innermost)) - Int(ceil(sL.innermost))
            guard innerLen >= lenLo && innerLen <= lenHi else { continue }
            widths.append(innerLen)
            if let prev = prevAnchorL {
                let p = Int((sL.anchor - prev).rounded())
                if p >= pitchLo && p <= pitchHi {
                    pitches.append(p)
                }
            }
            prevAnchorL = sL.anchor
        }
        return (widths, pitches)
    }

    static func measureSegment(
        ribbon: ImageU16,
        rowRange: Range<Int>? = nil,
        positive: Bool,
        format: FrameFormat
    ) -> SegmentMeasurement {
        let (block, nomLength, nomPitch) = geometry(width: ribbon.cols, format: format)
        let bands = bandCount(forCols: ribbon.cols)
        let r0 = max(0, min(rowRange?.lowerBound ?? 0, ribbon.rows))
        let r1 = max(r0, min(rowRange?.upperBound ?? ribbon.rows, ribbon.rows))
        let rows = r1 - r0
        guard rows > 0 else {
            return SegmentMeasurement(widths: [], pitches: [], runLeftEdges: [], runRightEdges: [], bands: bands, bestT: 0)
        }
        let prof = profile(ribbon: ribbon, rowRange: r0..<r1, block: block, positive: positive)
        let measured = measureCleanRuns(
            prof: prof,
            rows: rows,
            block: block,
            bands: bands,
            nomLength: nomLength,
            nomPitch: nomPitch,
            readBands: { localRange in
                readBandMatrix(
                    ribbon: ribbon,
                    rowRange: (r0 + localRange.lowerBound)..<(r0 + localRange.upperBound),
                    bands: bands,
                    positive: positive
                )
            }
        )
        let shapeL = learnRollShape(measured.runL, isLeft: true, bands: bands)
        let shapeR = learnRollShape(measured.runR, isLeft: false, bands: bands)
        let (widths, pitches) = summarizeRuns(
            runLeftEdges: measured.runL,
            runRightEdges: measured.runR,
            shapeL: shapeL,
            shapeR: shapeR,
            bands: bands,
            nomLength: nomLength,
            nomPitch: nomPitch
        )
        return SegmentMeasurement(
            widths: widths,
            pitches: pitches,
            runLeftEdges: measured.runL,
            runRightEdges: measured.runR,
            bands: bands,
            bestT: measured.bestT
        )
    }

    static func measureSegment(
        mapped: NpyArray,
        rowRange: Range<Int>? = nil,
        positive: Bool,
        format: FrameFormat
    ) -> SegmentMeasurement {
        let rowsTotal = mapped.shape.count >= 1 ? mapped.shape[0] : 0
        let cols = mapped.shape.count >= 2 ? mapped.shape[1] : 0
        let (block, nomLength, nomPitch) = geometry(width: cols, format: format)
        let bands = bandCount(forCols: cols)
        let r0 = max(0, min(rowRange?.lowerBound ?? 0, rowsTotal))
        let r1 = max(r0, min(rowRange?.upperBound ?? rowsTotal, rowsTotal))
        let rows = r1 - r0
        guard rows > 0 else {
            return SegmentMeasurement(widths: [], pitches: [], runLeftEdges: [], runRightEdges: [], bands: bands, bestT: 0)
        }
        let prof = profile(mapped: mapped, rowRange: r0..<r1, block: block, positive: positive)
        let measured = measureCleanRuns(
            prof: prof,
            rows: rows,
            block: block,
            bands: bands,
            nomLength: nomLength,
            nomPitch: nomPitch,
            readBands: { localRange in
                readBandMatrix(
                    mapped: mapped,
                    rowRange: (r0 + localRange.lowerBound)..<(r0 + localRange.upperBound),
                    bands: bands,
                    positive: positive
                )
            }
        )
        let shapeL = learnRollShape(measured.runL, isLeft: true, bands: bands)
        let shapeR = learnRollShape(measured.runR, isLeft: false, bands: bands)
        let (widths, pitches) = summarizeRuns(
            runLeftEdges: measured.runL,
            runRightEdges: measured.runR,
            shapeL: shapeL,
            shapeR: shapeR,
            bands: bands,
            nomLength: nomLength,
            nomPitch: nomPitch
        )
        return SegmentMeasurement(
            widths: widths,
            pitches: pitches,
            runLeftEdges: measured.runL,
            runRightEdges: measured.runR,
            bands: bands,
            bestT: measured.bestT
        )
    }

    static func consistentGeometry(
        widths: [Int],
        pitches: [Int],
        nomLength: Int,
        nomPitch: Int,
        block: Int
    ) -> (length: Int, pitch: Int) {
        guard !widths.isEmpty else {
            return (nomLength, nomPitch)
        }

        // Reject anomalous low/high width outliers (e.g., dark-edged frames) before choosing
        // a slightly conservative innermost quantile across clean frames on the roll.
        let med = medianInt(widths)
        let devs = widths.map { Double(abs($0 - med)) }
        let mad = medianDouble(devs)
        let maxDev = min(max(24, nomLength / 80), max(18, Int((3.0 * mad).rounded())))
        let inlierWidths = widths.filter { abs($0 - med) <= maxDev }
        let active = inlierWidths.isEmpty ? widths : inlierWidths

        var effLength: Int
        if active.count >= 5 {
            effLength = Int(percentileDouble(active.map(Double.init), 0.15).rounded())
        } else if active.count >= 3 {
            effLength = Int(percentileDouble(active.map(Double.init), 0.25).rounded())
        } else {
            effLength = medianInt(active)
        }

        let effPitch = pitches.isEmpty ? nomPitch : medianInt(pitches)
        if !pitches.isEmpty {
            let maxSafeLength = max(nomLength * 88 / 100, effPitch - max(16, block * 2))
            effLength = min(effLength, maxSafeLength)
        }
        return (effLength, effPitch)
    }

    private static func frameGridImpl(
        rowsTotal: Int,
        cols: Int,
        rowRange: Range<Int>?,
        block: Int,
        nomLength: Int,
        nomPitch: Int,
        forcedLength: Int?,
        forcedPitch: Int?,
        forcedShapeL: [Double]?,
        forcedShapeR: [Double]?,
        makeProfile: (Range<Int>, Int) -> [Int],
        makeReadBands: (Int, Int) -> (Range<Int>) -> [Float]
    ) -> (starts: [Int], length: Int, pitch: Int) {
        let r0 = max(0, min(rowRange?.lowerBound ?? 0, rowsTotal))
        let r1 = max(r0, min(rowRange?.upperBound ?? rowsTotal, rowsTotal))
        let rows = r1 - r0
        guard rows > 0, block > 0 else {
            return ([], forcedLength ?? nomLength, forcedPitch ?? nomPitch)
        }
        let bands = bandCount(forCols: cols)
        let prof = makeProfile(r0..<r1, block)
        let readBands = makeReadBands(r0, bands)

        let effLength: Int
        let effPitch: Int
        var initialShapeL: [Double]? = forcedShapeL
        var initialShapeR: [Double]? = forcedShapeR

        if let fl = forcedLength {
            effLength = fl
            effPitch = forcedPitch ?? nomPitch
        } else {
            let measured = measureCleanRuns(
                prof: prof,
                rows: rows,
                block: block,
                bands: bands,
                nomLength: nomLength,
                nomPitch: nomPitch,
                readBands: readBands
            )
            let sL = learnRollShape(measured.runL, isLeft: true, bands: bands)
            let sR = learnRollShape(measured.runR, isLeft: false, bands: bands)
            initialShapeL = sL
            initialShapeR = sR
            let (widths, pitches) = summarizeRuns(
                runLeftEdges: measured.runL,
                runRightEdges: measured.runR,
                shapeL: sL,
                shapeR: sR,
                bands: bands,
                nomLength: nomLength,
                nomPitch: nomPitch
            )
            (effLength, effPitch) = consistentGeometry(
                widths: widths,
                pitches: pitches,
                nomLength: nomLength,
                nomPitch: nomPitch,
                block: block
            )
        }

        let effPlen = max(1, Int((Double(effLength) / Double(block)).rounded()))
        let effPitchBlocks = max(effPlen + 1, Int((Double(effPitch) / Double(block)).rounded()))
        let (coarseBlocks, bestT) = placeWithThreshold(prof, plen: effPlen, pitch: effPitchBlocks)
        guard !coarseBlocks.isEmpty else {
            return ([], effLength, effPitch)
        }
        let coarseStarts = coarseBlocks.map { $0 * block }

        let radOut = max(24, block * 6)
        let radIn = max(32, block * 8)
        let halfGap = max(16, (effPitch - effLength) / 2)
        let winOut = min(radOut, max(16, halfGap + block))
        let winIn = radIn

        var allL = [[Int?]](repeating: [], count: coarseStarts.count)
        var allR = [[Int?]](repeating: [], count: coarseStarts.count)
        allL.withUnsafeMutableBufferPointer { lBuf in
            allR.withUnsafeMutableBufferPointer { rBuf in
                guard let lPtr = lBuf.baseAddress, let rPtr = rBuf.baseAddress else { return }
                parallelRows(coarseStarts.count, minChunk: 1) { i in
                    let aL = coarseStarts[i]
                    let measured = measureFrameBandEdges(
                        approxL: aL,
                        approxR: aL + effLength,
                        rows: rows,
                        block: block,
                        bands: bands,
                        bestT: bestT,
                        winOut: winOut,
                        winIn: winIn,
                        readBands: readBands
                    )
                    lPtr[i] = measured.left
                    rPtr[i] = measured.right
                }
            }
        }

        let shapeL: [Double]
        let shapeR: [Double]
        if let fL = forcedShapeL, fL.count == bands, let fR = forcedShapeR, fR.count == bands {
            shapeL = fL
            shapeR = fR
        } else {
            let learnedL = learnRollShape(allL, isLeft: true, bands: bands)
            let learnedR = learnRollShape(allR, isLeft: false, bands: bands)
            shapeL = learnedL.count == bands ? learnedL : (initialShapeL ?? [Double](repeating: 0, count: bands))
            shapeR = learnedR.count == bands ? learnedR : (initialShapeR ?? [Double](repeating: 0, count: bands))
        }

        let maxEdgeShift = max(48, block * 8)
        let widthMatchTol = max(12, block * 2)
        let minInliers = min(bands, max(2, bands / 6))
        let maxStart = max(0, rows - effLength)

        var refinedStarts = [Int](repeating: 0, count: coarseStarts.count)
        var confs = [Int](repeating: 0, count: coarseStarts.count)

        for i in 0..<coarseStarts.count {
            let aL = coarseStarts[i]
            let aR = aL + effLength
            let sL = frameEdgeSummary(allL[i], shape: shapeL, isLeft: true)
            let sR = frameEdgeSummary(allR[i], shape: shapeR, isLeft: false)
            let acceptL = sL != nil && sL!.inlierCount >= minInliers && abs(sL!.innermost - Double(aL)) <= Double(maxEdgeShift)
            let acceptR = sR != nil && sR!.inlierCount >= minInliers && abs(sR!.innermost - Double(aR)) <= Double(maxEdgeShift)

            let start: Int
            let conf: Int
            if acceptL && acceptR, let l = sL, let r = sR {
                if abs((r.innermost - l.innermost) - Double(effLength)) <= Double(widthMatchTol) {
                    start = Int((0.5 * (l.innermost + r.innermost - Double(effLength))).rounded())
                    conf = 2
                } else if l.inlierCount >= r.inlierCount {
                    start = Int(ceil(l.innermost))
                    conf = 1
                } else {
                    start = Int(floor(r.innermost)) - effLength
                    conf = 1
                }
            } else if acceptL, let l = sL {
                start = Int(ceil(l.innermost))
                conf = 1
            } else if acceptR, let r = sR {
                start = Int(floor(r.innermost)) - effLength
                conf = 1
            } else {
                start = aL
                conf = 0
            }
            refinedStarts[i] = min(max(start, 0), maxStart)
            confs[i] = conf
        }

        // Pitch-grid regularization for dark / low-confidence frames whose coarse run drifted
        // or whose apparent width disagreed with the roll's effLength (e.g. one or both edges
        // are dark image content). Prefer conf == 2 anchors so adjacent dark frames do not
        // corrupt each other's pitch prediction.
        let pitchTol = max(40, effPitch / 20)
        let pitchAnchorTol = max(16, block * 3)
        let origConfs = confs
        let origStarts = refinedStarts

        func nearestAnchor(from i: Int, step: Int, minConf: Int) -> Int? {
            var j = i + step
            while j >= 0 && j < origStarts.count {
                if origConfs[j] >= minConf { return j }
                j += step
            }
            return nil
        }

        for i in 0..<refinedStarts.count where origConfs[i] < 2 {
            let prevI = nearestAnchor(from: i, step: -1, minConf: 2) ?? nearestAnchor(from: i, step: -1, minConf: 1)
            let nextI = nearestAnchor(from: i, step: 1, minConf: 2) ?? nearestAnchor(from: i, step: 1, minConf: 1)

            var pred: Int?
            if let p = prevI, let q = nextI {
                let span = origStarts[q] - origStarts[p]
                let steps = q - p
                if abs(span - steps * effPitch) <= pitchTol * steps {
                    pred = origStarts[p] + Int((Double(i - p) * Double(span) / Double(steps)).rounded())
                }
            } else if let p = prevI {
                pred = origStarts[p] + (i - p) * effPitch
            } else if let q = nextI {
                pred = origStarts[q] - (q - i) * effPitch
            }

            if let rawPred = pred {
                let clampedPred = min(max(rawPred, 0), maxStart)
                let measured = measureFrameBandEdges(
                    approxL: clampedPred,
                    approxR: clampedPred + effLength,
                    rows: rows,
                    block: block,
                    bands: bands,
                    bestT: bestT,
                    winOut: winOut,
                    winIn: winIn,
                    readBands: readBands
                )
                let sL = frameEdgeSummary(measured.left, shape: shapeL, isLeft: true)
                let sR = frameEdgeSummary(measured.right, shape: shapeR, isLeft: false)
                let acceptL = sL != nil && sL!.inlierCount >= minInliers && abs(sL!.innermost - Double(clampedPred)) <= Double(maxEdgeShift)
                let acceptR = sR != nil && sR!.inlierCount >= minInliers && abs(sR!.innermost - Double(clampedPred + effLength)) <= Double(maxEdgeShift)

                let candL = sL.map { Int(ceil($0.innermost)) }
                let candR = sR.map { Int(floor($0.innermost)) - effLength }

                let refined: Int
                if acceptL && acceptR, let l = sL, let r = sR,
                   abs((r.innermost - l.innermost) - Double(effLength)) <= Double(widthMatchTol) {
                    refined = Int((0.5 * (l.innermost + r.innermost - Double(effLength))).rounded())
                    confs[i] = 2
                } else {
                    var bestCand: Int?
                    var bestErr = Int.max
                    if acceptL, let cL = candL {
                        let err = abs(cL - clampedPred)
                        if err <= pitchAnchorTol && err < bestErr {
                            bestErr = err
                            bestCand = cL
                        }
                    }
                    if acceptR, let cR = candR {
                        let err = abs(cR - clampedPred)
                        if err <= pitchAnchorTol && err < bestErr {
                            bestErr = err
                            bestCand = cR
                        }
                    }
                    if let chosen = bestCand {
                        refined = chosen
                        confs[i] = 1
                    } else {
                        refined = clampedPred
                    }
                }
                refinedStarts[i] = min(max(refined, 0), maxStart)
            }
        }

        refinedStarts.sort()
        var deduped: [Int] = []
        deduped.reserveCapacity(refinedStarts.count)
        let minGap = effLength / 2
        for st in refinedStarts {
            if let last = deduped.last, st - last < minGap {
                continue
            }
            deduped.append(st)
        }
        return (deduped, effLength, effPitch)
    }

    public static func frameGrid(
        ribbon: ImageU16,
        rowRange: Range<Int>? = nil,
        positive: Bool,
        format: FrameFormat,
        forcedLength: Int? = nil,
        forcedPitch: Int? = nil
    ) -> (starts: [Int], length: Int, pitch: Int) {
        frameGrid(
            ribbon: ribbon,
            rowRange: rowRange,
            positive: positive,
            format: format,
            forcedLength: forcedLength,
            forcedPitch: forcedPitch,
            forcedShapeL: nil,
            forcedShapeR: nil
        )
    }

    static func frameGrid(
        ribbon: ImageU16,
        rowRange: Range<Int>? = nil,
        positive: Bool,
        format: FrameFormat,
        forcedLength: Int? = nil,
        forcedPitch: Int? = nil,
        forcedShapeL: [Double]? = nil,
        forcedShapeR: [Double]? = nil
    ) -> (starts: [Int], length: Int, pitch: Int) {
        let (block, nomLength, nomPitch) = geometry(width: ribbon.cols, format: format)
        return frameGridImpl(
            rowsTotal: ribbon.rows,
            cols: ribbon.cols,
            rowRange: rowRange,
            block: block,
            nomLength: nomLength,
            nomPitch: nomPitch,
            forcedLength: forcedLength,
            forcedPitch: forcedPitch,
            forcedShapeL: forcedShapeL,
            forcedShapeR: forcedShapeR,
            makeProfile: { range, b in profile(ribbon: ribbon, rowRange: range, block: b, positive: positive) },
            makeReadBands: { r0, bands in
                { localRange in
                    readBandMatrix(
                        ribbon: ribbon,
                        rowRange: (r0 + localRange.lowerBound)..<(r0 + localRange.upperBound),
                        bands: bands,
                        positive: positive
                    )
                }
            }
        )
    }

    public static func frameGrid(
        mapped: NpyArray,
        rowRange: Range<Int>? = nil,
        positive: Bool,
        format: FrameFormat,
        forcedLength: Int? = nil,
        forcedPitch: Int? = nil
    ) -> (starts: [Int], length: Int, pitch: Int) {
        frameGrid(
            mapped: mapped,
            rowRange: rowRange,
            positive: positive,
            format: format,
            forcedLength: forcedLength,
            forcedPitch: forcedPitch,
            forcedShapeL: nil,
            forcedShapeR: nil
        )
    }

    static func frameGrid(
        mapped: NpyArray,
        rowRange: Range<Int>? = nil,
        positive: Bool,
        format: FrameFormat,
        forcedLength: Int? = nil,
        forcedPitch: Int? = nil,
        forcedShapeL: [Double]? = nil,
        forcedShapeR: [Double]? = nil
    ) -> (starts: [Int], length: Int, pitch: Int) {
        let rowsTotal = mapped.shape.count >= 1 ? mapped.shape[0] : 0
        let cols = mapped.shape.count >= 2 ? mapped.shape[1] : 0
        let (block, nomLength, nomPitch) = geometry(width: cols, format: format)
        return frameGridImpl(
            rowsTotal: rowsTotal,
            cols: cols,
            rowRange: rowRange,
            block: block,
            nomLength: nomLength,
            nomPitch: nomPitch,
            forcedLength: forcedLength,
            forcedPitch: forcedPitch,
            forcedShapeL: forcedShapeL,
            forcedShapeR: forcedShapeR,
            makeProfile: { range, b in profile(mapped: mapped, rowRange: range, block: b, positive: positive) },
            makeReadBands: { r0, bands in
                { localRange in
                    readBandMatrix(
                        mapped: mapped,
                        rowRange: (r0 + localRange.lowerBound)..<(r0 + localRange.upperBound),
                        bands: bands,
                        positive: positive
                    )
                }
            }
        )
    }
}
