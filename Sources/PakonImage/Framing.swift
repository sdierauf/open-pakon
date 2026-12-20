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

    static func rowMeanBin(ribbon: ImageU16, row: Int, positive: Bool) -> Int {
        guard row >= 0, row < ribbon.rows else { return positive ? 0 : 255 }
        let rowCount = ribbon.cols * ribbon.channels
        guard rowCount > 0 else { return positive ? 0 : 255 }
        let rowStrideBytes = rowCount * 2
        return ribbon.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return positive ? 0 : 255 }
            return rowMeanBinRaw(base.advanced(by: row * rowStrideBytes), count: rowCount, positive: positive)
        }
    }

    static func rowMeanBin(mapped: NpyArray, row: Int, positive: Bool) -> Int {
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

    static func refineRunEdges(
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

    static func measureSegment(
        prof: [Int],
        rows: Int,
        block: Int,
        nomLength: Int,
        nomPitch: Int,
        rowMean: (Int) -> Int
    ) -> (widths: [Int], pitches: [Int], bestT: Int) {
        guard !prof.isEmpty, block > 0, rows > 0 else { return ([], [], 0) }
        let plen = max(1, nomLength / block)
        let pitchBlocks = max(plen + 1, nomPitch / block)
        let (_, bestT) = placeWithThreshold(prof, plen: plen, pitch: pitchBlocks)
        let ones = prof.map { $0 > bestT }
        let n = ones.count
        let lo = plen * 88 / 100
        let hi = plen * 115 / 100
        let lenLo = nomLength * 88 / 100
        let lenHi = nomLength * 115 / 100
        let pitchLo = nomPitch * 88 / 100
        let pitchHi = nomPitch * 115 / 100

        var widths: [Int] = []
        var pitches: [Int] = []
        var prevCleanL: Int?
        for (s, l) in runs(ones) {
            guard s > 0 && s + l < n && lo < l && l < hi else {
                continue
            }
            let refined = refineRunEdges(
                rowMean: rowMean,
                approxL: s * block,
                approxR: (s + l) * block,
                rows: rows,
                block: block,
                thresh: bestT
            )
            guard refined.leftContrast >= 12 && refined.rightContrast >= 12 else {
                continue
            }
            let exactLen = refined.exactR - refined.exactL
            guard exactLen >= lenLo && exactLen <= lenHi else {
                continue
            }
            widths.append(exactLen)
            if let prev = prevCleanL {
                let p = refined.exactL - prev
                if p >= pitchLo && p <= pitchHi {
                    pitches.append(p)
                }
            }
            prevCleanL = refined.exactL
        }
        return (widths, pitches, bestT)
    }

    static func measureSegment(
        ribbon: ImageU16,
        rowRange: Range<Int>? = nil,
        positive: Bool,
        format: FrameFormat
    ) -> (widths: [Int], pitches: [Int]) {
        let (block, nomLength, nomPitch) = geometry(width: ribbon.cols, format: format)
        let r0 = max(0, min(rowRange?.lowerBound ?? 0, ribbon.rows))
        let r1 = max(r0, min(rowRange?.upperBound ?? ribbon.rows, ribbon.rows))
        let rows = r1 - r0
        guard rows > 0 else { return ([], []) }
        let prof = profile(ribbon: ribbon, rowRange: r0..<r1, block: block, positive: positive)
        let m = measureSegment(
            prof: prof,
            rows: rows,
            block: block,
            nomLength: nomLength,
            nomPitch: nomPitch,
            rowMean: { rowMeanBin(ribbon: ribbon, row: r0 + $0, positive: positive) }
        )
        return (m.widths, m.pitches)
    }

    static func measureSegment(
        mapped: NpyArray,
        rowRange: Range<Int>? = nil,
        positive: Bool,
        format: FrameFormat
    ) -> (widths: [Int], pitches: [Int]) {
        let rowsTotal = mapped.shape.count >= 1 ? mapped.shape[0] : 0
        let cols = mapped.shape.count >= 2 ? mapped.shape[1] : 0
        let (block, nomLength, nomPitch) = geometry(width: cols, format: format)
        let r0 = max(0, min(rowRange?.lowerBound ?? 0, rowsTotal))
        let r1 = max(r0, min(rowRange?.upperBound ?? rowsTotal, rowsTotal))
        let rows = r1 - r0
        guard rows > 0 else { return ([], []) }
        let prof = profile(mapped: mapped, rowRange: r0..<r1, block: block, positive: positive)
        let m = measureSegment(
            prof: prof,
            rows: rows,
            block: block,
            nomLength: nomLength,
            nomPitch: nomPitch,
            rowMean: { rowMeanBin(mapped: mapped, row: r0 + $0, positive: positive) }
        )
        return (m.widths, m.pitches)
    }

    static func consistentGeometry(
        widths: [Int],
        pitches: [Int],
        nomLength: Int,
        nomPitch: Int,
        block: Int
    ) -> (length: Int, pitch: Int) {
        func median(_ values: [Int]) -> Int {
            let s = values.sorted()
            let mid = s.count / 2
            if s.count % 2 == 1 {
                return s[mid]
            }
            return (s[mid - 1] + s[mid]) / 2
        }
        guard !widths.isEmpty else {
            return (nomLength, nomPitch)
        }
        var effLength = median(widths)
        let effPitch = pitches.isEmpty ? nomPitch : median(pitches)
        if !pitches.isEmpty {
            let maxSafeLength = max(nomLength * 88 / 100, effPitch - max(16, block * 2))
            effLength = min(effLength, maxSafeLength)
        }
        return (effLength, effPitch)
    }

    private static func frameGridImpl(
        rowsTotal: Int,
        rowRange: Range<Int>?,
        block: Int,
        nomLength: Int,
        nomPitch: Int,
        forcedLength: Int?,
        forcedPitch: Int?,
        makeProfile: (Range<Int>, Int) -> [Int],
        makeRowMean: (Int) -> (Int) -> Int
    ) -> (starts: [Int], length: Int, pitch: Int) {
        let r0 = max(0, min(rowRange?.lowerBound ?? 0, rowsTotal))
        let r1 = max(r0, min(rowRange?.upperBound ?? rowsTotal, rowsTotal))
        let rows = r1 - r0
        guard rows > 0, block > 0 else {
            return ([], forcedLength ?? nomLength, forcedPitch ?? nomPitch)
        }
        let prof = makeProfile(r0..<r1, block)
        let rowMean = makeRowMean(r0)

        let effLength: Int
        let effPitch: Int
        if let fl = forcedLength {
            effLength = fl
            effPitch = forcedPitch ?? nomPitch
        } else {
            let measured = measureSegment(
                prof: prof,
                rows: rows,
                block: block,
                nomLength: nomLength,
                nomPitch: nomPitch,
                rowMean: rowMean
            )
            (effLength, effPitch) = consistentGeometry(
                widths: measured.widths,
                pitches: measured.pitches,
                nomLength: nomLength,
                nomPitch: nomPitch,
                block: block
            )
        }

        let effPlen = max(1, Int((Double(effLength) / Double(block)).rounded()))
        let effPitchBlocks = max(effPlen + 1, Int((Double(effPitch) / Double(block)).rounded()))
        let (coarseBlocks, bestT) = placeWithThreshold(prof, plen: effPlen, pitch: effPitchBlocks)

        let maxEdgeShift = max(24, block * 4)
        let maxWidthDiff = max(48, effLength / 25)
        let maxStart = max(0, rows - effLength)

        var refinedStarts: [Int] = []
        refinedStarts.reserveCapacity(coarseBlocks.count)
        for sb in coarseBlocks {
            let approxL = sb * block
            let approxR = approxL + effLength
            let ref = refineRunEdges(
                rowMean: rowMean,
                approxL: approxL,
                approxR: approxR,
                rows: rows,
                block: block,
                thresh: bestT
            )
            let acceptL = ref.leftContrast >= 12 && abs(ref.exactL - approxL) <= maxEdgeShift
            let acceptR = ref.rightContrast >= 12 && abs(ref.exactR - approxR) <= maxEdgeShift

            var start: Int
            if acceptL && acceptR && abs((ref.exactR - ref.exactL) - effLength) <= maxWidthDiff {
                start = (ref.exactL + ref.exactR - effLength) / 2
            } else if acceptL {
                start = ref.exactL
            } else if acceptR {
                start = ref.exactR - effLength
            } else {
                start = approxL
            }
            start = min(max(start, 0), maxStart)
            refinedStarts.append(start)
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
        let (block, nomLength, nomPitch) = geometry(width: ribbon.cols, format: format)
        return frameGridImpl(
            rowsTotal: ribbon.rows,
            rowRange: rowRange,
            block: block,
            nomLength: nomLength,
            nomPitch: nomPitch,
            forcedLength: forcedLength,
            forcedPitch: forcedPitch,
            makeProfile: { range, b in profile(ribbon: ribbon, rowRange: range, block: b, positive: positive) },
            makeRowMean: { r0 in { rowMeanBin(ribbon: ribbon, row: r0 + $0, positive: positive) } }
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
        let rowsTotal = mapped.shape.count >= 1 ? mapped.shape[0] : 0
        let cols = mapped.shape.count >= 2 ? mapped.shape[1] : 0
        let (block, nomLength, nomPitch) = geometry(width: cols, format: format)
        return frameGridImpl(
            rowsTotal: rowsTotal,
            rowRange: rowRange,
            block: block,
            nomLength: nomLength,
            nomPitch: nomPitch,
            forcedLength: forcedLength,
            forcedPitch: forcedPitch,
            makeProfile: { range, b in profile(mapped: mapped, rowRange: range, block: b, positive: positive) },
            makeRowMean: { r0 in { rowMeanBin(mapped: mapped, row: r0 + $0, positive: positive) } }
        )
    }
}
