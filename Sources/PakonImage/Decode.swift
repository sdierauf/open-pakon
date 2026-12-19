import Foundation
import Accelerate

public struct RowLayout: Equatable, Hashable, Sendable {
    public let rowSamples: Int
    public let irLane: Bool

    public init(rowSamples: Int, irLane: Bool) {
        self.rowSamples = rowSamples
        self.irLane = irLane
    }

    public var width: Int {
        irLane ? rowSamples / 4 : rowSamples / 3
    }
}

public struct Leads: Equatable, Hashable, Sendable {
    public var g: Int
    public var b: Int

    public init(g: Int, b: Int) {
        self.g = g
        self.b = b
    }

    @inline(__always)
    public func of(_ c: Int) -> Int {
        switch c {
        case 1: return g
        case 2: return b
        default: return 0
        }
    }
}

public struct RowOffsets: Equatable, Sendable {
    public let offsets: [Int]
    public let resyncs: Int
    public let glitches: Int
}

public enum Decode {
    public static let knownRowLayouts: [(Int, Bool)] = [
        (3000, false),
        (4000, true),
        (4500, false),
        (6000, false),
        (8000, true),
    ]

    public static func detectRowLayout(_ raw: UnsafeBufferPointer<UInt16>) -> RowLayout? {
        let total = raw.count
        let windowLen = min(total / 2, 2_000_000)
        guard windowLen >= 200_000 else { return nil }
        let start = (total - windowLen) / 2

        // Convert UInt16 slice to Float and subtract mean using vDSP
        var win = [Float](unsafeUninitializedCapacity: windowLen) { _, initializedCount in
            initializedCount = windowLen
        }
        vDSP_vfltu16(raw.baseAddress!.advanced(by: start), 1, &win, 1, vDSP_Length(windowLen))
        var mean: Float = 0.0
        vDSP_meanv(win, 1, &mean, vDSP_Length(windowLen))
        var negMean = -mean
        vDSP_vsadd(win, 1, &negMean, &win, 1, vDSP_Length(windowLen))

        var totalSqF: Float = 0.0
        vDSP_svesq(win, 1, &totalSqF, vDSP_Length(windowLen))
        let totalSq = Double(totalSqF)

        var scores: [(Int, Double)] = []
        scores.reserveCapacity(knownRowLayouts.count)
        win.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            for (lag, _) in knownRowLayouts where lag * 4 <= windowLen {
                let count = vDSP_Length(windowLen - lag)
                var headSqF: Float = 0.0
                var tailSqF: Float = 0.0
                var htF: Float = 0.0
                vDSP_svesq(base, 1, &headSqF, vDSP_Length(lag))
                vDSP_svesq(base.advanced(by: windowLen - lag), 1, &tailSqF, vDSP_Length(lag))
                vDSP_dotpr(base, 1, base.advanced(by: lag), 1, &htF, count)
                let hh = max(0.0, totalSq - Double(tailSqF))
                let tt = max(0.0, totalSq - Double(headSqF))
                let den = sqrt(hh) * sqrt(tt)
                if den != 0.0 {
                    scores.append((lag, Double(htF) / den))
                }
            }
        }
        guard !scores.isEmpty else { return nil }
        let best = scores.map(\.1).max() ?? -.infinity
        guard best >= 0.6 else { return nil }
        guard let picked = scores.first(where: { $0.1 >= best - 0.02 }) else { return nil }
        let ir = picked.0 == 6000
            ? prefer4chIROn6000WordCollision(raw)
            : (knownRowLayouts.first(where: { $0.0 == picked.0 })?.1 ?? false)
        return RowLayout(rowSamples: picked.0, irLane: ir)
    }

    public static func prefer4chIROn6000WordCollision(_ raw: UnsafeBufferPointer<UInt16>) -> Bool {
        let rowSamples = 6000
        let totalRows = raw.count / rowSamples
        guard totalRows > 0 else { return false }
        let (start, end) = totalRows < 8 ? (0, totalRows) : (totalRows / 4, (3 * totalRows) / 4)
        let span = end - start
        guard span > 0 else { return false }
        let nSample = min(span, 64)
        let sampled = (0..<nSample).map { start + ($0 * span) / nSample }

        var globalHits = [Int](repeating: 0, count: rowSamples)
        for r in sampled {
            let base = r * rowSamples
            for i in 0..<rowSamples {
                globalHits[i] += Int(raw[base + i] & 1)
            }
        }
        var gCol = 0
        var gMax = 0
        for i in 0..<rowSamples where globalHits[i] > gMax {
            gMax = globalHits[i]
            gCol = i
        }
        let globalMarker: Int? = Double(gMax) / Double(sampled.count) >= 0.6 ? gCol : nil

        var localHits = [UInt16](repeating: 0, count: rowSamples)
        var adj1: UInt64 = 0, mod1: UInt64 = 0, adj2: UInt64 = 0, mod2: UInt64 = 0
        var nAdj1 = 0, nMod1 = 0, nAdj2 = 0, nMod2 = 0

        for r in sampled {
            let w0 = max(0, r - 4)
            let w1 = min(totalRows, r + 5)
            let wLen = w1 - w0
            localHits.withUnsafeMutableBufferPointer { $0.initialize(repeating: 0) }
            for wr in w0..<w1 {
                let base = wr * rowSamples
                for i in 0..<rowSamples {
                    localHits[i] &+= (raw[base + i] & 1)
                }
            }
            var cm = 0
            var best: UInt16 = 0
            for i in 0..<rowSamples where localHits[i] > best {
                best = localHits[i]
                cm = i
            }
            let m = Double(best) / Double(wLen) >= 0.6 ? cm : (globalMarker ?? 0)
            let rowBase = r * rowSamples
            @inline(__always) func at(_ i: Int) -> Int32 {
                Int32(raw[rowBase + ((i + m) % rowSamples)])
            }
            for i in 0..<4499 {
                adj1 += UInt64(abs(at(i + 1) - at(i)))
            }
            for i in 0..<4497 {
                mod1 += UInt64(abs(at(i + 3) - at(i)))
            }
            for i in 4500..<5999 {
                adj2 += UInt64(abs(at(i + 1) - at(i)))
            }
            for i in 4500..<5997 {
                mod2 += UInt64(abs(at(i + 3) - at(i)))
            }
            nAdj1 += 4499
            nMod1 += 4497
            nAdj2 += 1499
            nMod2 += 1497
        }

        let mAdj1 = Double(adj1) / Double(nAdj1)
        let mMod1 = Double(mod1) / Double(nMod1)
        let mAdj2 = Double(adj2) / Double(nAdj2)
        let mMod2 = Double(mod2) / Double(nMod2)
        let r1 = mAdj1 / max(mMod1, 1.0)
        let r2 = mAdj2 / max(mMod2, 1.0)
        return mAdj1 > mMod1 * 1.15 && mAdj1 > 20.0 && mAdj2 <= mMod2 * 1.05 && r1 > r2 * 1.2
    }

    public static func markerColumn(samples: UnsafeBufferPointer<UInt16>, lines: Int, rowSamples: Int, minFrac: Double = 0.6, sampleRows: Int = 500) -> Int? {
        guard lines > 0, rowSamples > 0 else { return nil }
        let k = max(sampleRows / 3, 1)
        let blocks: [(Int, Int)] = lines <= 3 * k
            ? [(0, lines)]
            : [(0, k), ((lines - k) / 2, k), (lines - k, k)]
        var hits = [UInt32](repeating: 0, count: rowSamples)
        var rowsCount = 0
        for (s0, len) in blocks {
            for r in s0..<(s0 + len) {
                let base = r * rowSamples
                for i in 0..<rowSamples {
                    hits[i] += UInt32(samples[base + i] & 1)
                }
                rowsCount += 1
            }
        }
        var cm = 0
        for i in 0..<rowSamples where hits[i] > hits[cm] {
            cm = i
        }
        return (rowsCount > 0 && Double(hits[cm]) / Double(rowsCount) >= minFrac) ? cm : nil
    }

    public static func deinterleave(samples: UnsafeBufferPointer<UInt16>, rowRange: Range<Int>, rowSamples: Int, width: Int, marker: Int) -> [PlaneU16] {
        let count = max(0, rowRange.count)
        var planes = (0..<3).map { _ in PlaneU16(rows: count, cols: width) }
        for c in 0..<3 {
            planes[c].data.withUnsafeMutableBufferPointer { outBuf in
                guard let dstBase = outBuf.baseAddress else { return }
                parallelRows(count) { r in
                    let srcBase = (rowRange.lowerBound + r) * rowSamples
                    let dstRow = r * width
                    for px in 0..<width {
                        dstBase[dstRow + px] = samples[srcBase + ((3 * px + c + marker) % rowSamples)]
                    }
                }
            }
        }
        return planes
    }

    public static func leadBand(_ n: Int) -> Range<Int> {
        Int(Double(n) * 0.35)..<Int(Double(n) * 0.65)
    }

    private struct RefGradStats {
        let grad: [Float]
        let prefSum: [Double]
        let prefSq: [Double]
        let gRows: Int
        let nCols: Int
    }

    private static func buildGradFromRowLoader(
        nRows: Int,
        nCols: Int,
        outGrad: inout [Float],
        loadRow: (_ row: Int, _ dst: UnsafeMutablePointer<Float>) -> Void
    ) {
        let gRows = nRows - 1
        guard gRows > 0, nCols > 0 else { return }
        outGrad.withUnsafeMutableBufferPointer { gradBuf in
            guard let gradBase = gradBuf.baseAddress else { return }
            parallelRowRanges(gRows) { range in
                var prevLog = [Float](unsafeUninitializedCapacity: nCols) { _, initializedCount in
                    initializedCount = nCols
                }
                var currLog = [Float](unsafeUninitializedCapacity: nCols) { _, initializedCount in
                    initializedCount = nCols
                }
                var count32 = Int32(nCols)
                prevLog.withUnsafeMutableBufferPointer { pBuf in
                    currLog.withUnsafeMutableBufferPointer { cBuf in
                        var prevPtr = pBuf.baseAddress!
                        var currPtr = cBuf.baseAddress!
                        loadRow(range.lowerBound, prevPtr)
                        vvlogf(prevPtr, prevPtr, &count32)
                        for r in range {
                            loadRow(r + 1, currPtr)
                            vvlogf(currPtr, currPtr, &count32)
                            // vDSP_vsub(B, 1, A, 1, C, 1, N) computes C = A - B = currLog - prevLog
                            vDSP_vsub(prevPtr, 1, currPtr, 1, gradBase.advanced(by: r * nCols), 1, vDSP_Length(nCols))
                            swap(&prevPtr, &currPtr)
                        }
                    }
                }
            }
        }
    }

    private static func makeRefGradStats(grad: [Float], gRows: Int, nCols: Int) -> RefGradStats {
        var rowSums = [Double](unsafeUninitializedCapacity: gRows) { _, initializedCount in
            initializedCount = gRows
        }
        var rowSqs = [Double](unsafeUninitializedCapacity: gRows) { _, initializedCount in
            initializedCount = gRows
        }
        grad.withUnsafeBufferPointer { gBuf in
            guard let gBase = gBuf.baseAddress else { return }
            rowSums.withUnsafeMutableBufferPointer { sBuf in
                rowSqs.withUnsafeMutableBufferPointer { qBuf in
                    let sBase = sBuf.baseAddress!
                    let qBase = qBuf.baseAddress!
                    parallelRows(gRows) { r in
                        let rowPtr = gBase.advanced(by: r * nCols)
                        var s: Float = 0
                        var q: Float = 0
                        vDSP_sve(rowPtr, 1, &s, vDSP_Length(nCols))
                        vDSP_svesq(rowPtr, 1, &q, vDSP_Length(nCols))
                        sBase[r] = Double(s)
                        qBase[r] = Double(q)
                    }
                }
            }
        }
        var prefSum = [Double](unsafeUninitializedCapacity: gRows + 1) { _, initializedCount in
            initializedCount = gRows + 1
        }
        var prefSq = [Double](unsafeUninitializedCapacity: gRows + 1) { _, initializedCount in
            initializedCount = gRows + 1
        }
        prefSum[0] = 0.0
        prefSq[0] = 0.0
        var accS = 0.0
        var accQ = 0.0
        for r in 0..<gRows {
            accS += rowSums[r]
            accQ += rowSqs[r]
            prefSum[r + 1] = accS
            prefSq[r + 1] = accQ
        }
        return RefGradStats(grad: grad, prefSum: prefSum, prefSq: prefSq, gRows: gRows, nCols: nCols)
    }

    private static func bestLeadFromGrads(ga: [Float], ref: RefGradStats, range rngIn: Int) -> Int {
        let gRows = ref.gRows
        let nCols = ref.nCols
        let rng = min(rngIn, gRows / 4)
        guard gRows > 2 * rng, nCols > 0 else { return 0 }

        let winRows = gRows - 2 * rng
        let len = winRows * nCols
        let baseStart = rng * nCols

        var bMean: Float = 0.0
        ga.withUnsafeBufferPointer { buf in
            vDSP_meanv(buf.baseAddress!.advanced(by: baseStart), 1, &bMean, vDSP_Length(len))
        }
        var bCentered = [Float](unsafeUninitializedCapacity: len) { _, initializedCount in
            initializedCount = len
        }
        var negBMean = -bMean
        ga.withUnsafeBufferPointer { buf in
            vDSP_vsadd(buf.baseAddress!.advanced(by: baseStart), 1, &negBMean, &bCentered, 1, vDSP_Length(len))
        }
        var bSqF: Float = 0.0
        var bCenteredSumF: Float = 0.0
        vDSP_svesq(bCentered, 1, &bSqF, vDSP_Length(len))
        vDSP_sve(bCentered, 1, &bCenteredSumF, vDSP_Length(len))
        let bNorm = sqrt(Double(bSqF))
        if bNorm == 0.0 { return 0 }
        let bCenteredSum = Double(bCenteredSumF)

        let nLags = 2 * rng + 1
        let invLen = 1.0 / Double(len)
        var scores = [Double](repeating: -2.0, count: nLags)

        bCentered.withUnsafeBufferPointer { bBuf in
            ref.grad.withUnsafeBufferPointer { rBuf in
                ref.prefSum.withUnsafeBufferPointer { psBuf in
                    ref.prefSq.withUnsafeBufferPointer { pqBuf in
                        scores.withUnsafeMutableBufferPointer { scBuf in
                            guard let bBase = bBuf.baseAddress,
                                  let rBase = rBuf.baseAddress,
                                  let ps = psBuf.baseAddress,
                                  let pq = pqBuf.baseAddress,
                                  let sc = scBuf.baseAddress else { return }
                            parallelRows(nLags, minChunk: 1) { idx in
                                let dy = idx - rng
                                let r0 = rng + dy
                                let r1 = r0 + winRows
                                let sumC = ps[r1] - ps[r0]
                                let sumSqC = pq[r1] - pq[r0]
                                let cSq = sumSqC - (sumC * sumC) * invLen
                                if cSq > 1e-12 * max(sumSqC, 1e-30) {
                                    var dotF: Float = 0.0
                                    vDSP_dotpr(bBase, 1, rBase.advanced(by: r0 * nCols), 1, &dotF, vDSP_Length(len))
                                    let cMean = sumC * invLen
                                    let dot = Double(dotF) - cMean * bCenteredSum
                                    let den = bNorm * sqrt(cSq)
                                    if den != 0.0 {
                                        sc[idx] = dot / den
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        var bestDy = 0
        var bestScore = -2.0
        for idx in 0..<nLags {
            if scores[idx] > bestScore {
                bestScore = scores[idx]
                bestDy = idx - rng
            }
        }
        return bestDy
    }

    public static func vlead(ch: PlaneU16, ref: PlaneU16, range rngIn: Int = 40) -> Int {
        let nRows = ch.rows
        guard nRows > 1, ch.cols > 0 else { return 0 }
        let gRows = nRows - 1
        let nCols = (ch.cols + 2) / 3
        let rng = min(rngIn, gRows / 4)
        guard gRows > 2 * rng else { return 0 }

        var gr = [Float](unsafeUninitializedCapacity: gRows * nCols) { _, initializedCount in
            initializedCount = gRows * nCols
        }
        ref.data.withUnsafeBufferPointer { pBuf in
            let pBase = pBuf.baseAddress!
            let pCols = ref.cols
            buildGradFromRowLoader(nRows: nRows, nCols: nCols, outGrad: &gr) { row, dst in
                let rowBase = pBase.advanced(by: row * pCols)
                for k in 0..<nCols {
                    dst[k] = Float(rowBase[3 * k]) + 50.0
                }
            }
        }
        let refStats = makeRefGradStats(grad: gr, gRows: gRows, nCols: nCols)

        var ga = [Float](unsafeUninitializedCapacity: gRows * nCols) { _, initializedCount in
            initializedCount = gRows * nCols
        }
        ch.data.withUnsafeBufferPointer { pBuf in
            let pBase = pBuf.baseAddress!
            let pCols = ch.cols
            buildGradFromRowLoader(nRows: nRows, nCols: nCols, outGrad: &ga) { row, dst in
                let rowBase = pBase.advanced(by: row * pCols)
                for k in 0..<nCols {
                    dst[k] = Float(rowBase[3 * k]) + 50.0
                }
            }
        }
        return bestLeadFromGrads(ga: ga, ref: refStats, range: rngIn)
    }

    public static func measureLeads(samples: UnsafeBufferPointer<UInt16>, lines: Int, rowSamples: Int, width: Int, marker: Int) -> Leads {
        let band = leadBand(lines)
        let nRows = max(0, band.count)
        guard nRows > 1, width > 0, rowSamples > 0, let sampleBase = samples.baseAddress else {
            return Leads(g: 0, b: 0)
        }
        let gRows = nRows - 1
        let nCols = (width + 2) / 3
        let rng = min(40, gRows / 4)
        guard gRows > 2 * rng else { return Leads(g: 0, b: 0) }
        let rowStart = band.lowerBound

        @inline(__always)
        func fillGrad(_ outGrad: inout [Float], channel c: Int) {
            let startCol = posMod(c + marker, rowSamples)
            buildGradFromRowLoader(nRows: nRows, nCols: nCols, outGrad: &outGrad) { row, dst in
                let srcRow = sampleBase.advanced(by: (rowStart + row) * rowSamples)
                if rowSamples > 9 {
                    var idx = startCol
                    for k in 0..<nCols {
                        dst[k] = Float(srcRow[idx]) + 50.0
                        idx += 9
                        if idx >= rowSamples { idx -= rowSamples }
                    }
                } else {
                    for k in 0..<nCols {
                        dst[k] = Float(srcRow[(9 * k + c + marker) % rowSamples]) + 50.0
                    }
                }
            }
        }

        var gr = [Float](unsafeUninitializedCapacity: gRows * nCols) { _, initializedCount in
            initializedCount = gRows * nCols
        }
        fillGrad(&gr, channel: 0)
        let refStats = makeRefGradStats(grad: gr, gRows: gRows, nCols: nCols)

        var ga = [Float](unsafeUninitializedCapacity: gRows * nCols) { _, initializedCount in
            initializedCount = gRows * nCols
        }
        fillGrad(&ga, channel: 1)
        let g = bestLeadFromGrads(ga: ga, ref: refStats, range: 40)

        fillGrad(&ga, channel: 2)
        let b = bestLeadFromGrads(ga: ga, ref: refStats, range: 40)
        return Leads(g: g, b: b)
    }

    public static func trilinearLeads(width: Int) -> Leads {
        let s = Double(width) / 2000.0
        return Leads(g: Int(roundTiesEven(-8.0 * s)), b: Int(roundTiesEven(-16.0 * s)))
    }

    public static func validatedLeads(_ m: Leads, width: Int) -> (Leads, Bool) {
        let s = Double(width) / 2000.0
        let g = Double(m.g)
        let b = Double(m.b)
        if -13.0 * s <= g && g <= -3.0 * s && -22.0 * s <= b && b <= -9.0 * s {
            return (m, true)
        }
        return (trilinearLeads(width: width), false)
    }

    public static func register(samples: UnsafeBufferPointer<UInt16>, lines: Int, rowSamples: Int, width: Int, marker: Int, leads: Leads) -> ImageU16 {
        let gm = max(0, max(leads.g, leads.b))
        let glo = min(0, min(leads.g, leads.b))
        let l = max(0, lines - (gm - glo))
        var out = ImageU16(rows: l, cols: width, channels: 3)
        let lag = [gm, gm - leads.g, gm - leads.b]
        out.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dstBase = dstBuf.baseAddress else { return }
            parallelRows(l) { i in
                let dstRow = i * width * 3
                let srcRow0 = (lag[0] + i) * rowSamples
                let srcRow1 = (lag[1] + i) * rowSamples
                let srcRow2 = (lag[2] + i) * rowSamples
                for px in 0..<width {
                    let colBase = 3 * px + marker
                    dstBase[dstRow + 3 * px] = samples[srcRow0 + (colBase % rowSamples)]
                    dstBase[dstRow + 3 * px + 1] = samples[srcRow1 + ((colBase + 1) % rowSamples)]
                    dstBase[dstRow + 3 * px + 2] = samples[srcRow2 + ((colBase + 2) % rowSamples)]
                }
            }
        }
        return out
    }

    @inline(__always)
    private static func hasMarker(_ bytes: UnsafeRawBufferPointer, _ off: Int) -> Bool {
        (bytes[off] & 1) != 0
    }

    @inline(__always)
    public static func readU16LE(_ bytes: UnsafeRawBufferPointer, _ byteOff: Int) -> UInt16 {
        guard byteOff >= 0, byteOff + 1 < bytes.count else { return 0 }
        return UInt16(bytes[byteOff]) | (UInt16(bytes[byteOff + 1]) << 8)
    }

    public static func buildRowOffsets(rawBytes: UnsafeRawBufferPointer, rowBytes: Int, initialMarkerCol: Int) -> RowOffsets {
        let nBytes = rawBytes.count
        if rowBytes < 2 || nBytes < rowBytes {
            return RowOffsets(offsets: [], resyncs: 0, glitches: 0)
        }
        var offsets: [Int] = []
        offsets.reserveCapacity(nBytes / rowBytes)
        var resyncs = 0
        var glitches = 0
        var cursor = ((initialMarkerCol % rowBytes) * 2) % rowBytes

        while cursor + rowBytes <= nBytes {
            if hasMarker(rawBytes, cursor) {
                offsets.append(cursor)
                cursor += rowBytes
                continue
            }

            var downstreamAvail = 0
            var downstreamHits = 0
            for k in 1...3 {
                let off = cursor + k * rowBytes
                if off + rowBytes <= nBytes {
                    downstreamAvail += 1
                    var highCount = 0
                    for j in 1...16 {
                        if off + 2 * j < nBytes && hasMarker(rawBytes, off + 2 * j) {
                            highCount += 1
                        }
                    }
                    if hasMarker(rawBytes, off) && highCount <= 12 {
                        downstreamHits += 1
                    }
                }
            }
            let needed = downstreamAvail == 1 ? 1 : 2
            if downstreamAvail > 0 && downstreamHits >= needed {
                glitches += 1
                offsets.append(cursor)
                cursor += rowBytes
                continue
            }

            let remaining = (nBytes - cursor) / rowBytes
            if remaining < 2 {
                offsets.append(cursor)
                cursor += rowBytes
                continue
            }
            let confirm = min(max(remaining, 2), 4)
            let prev = offsets.last

            func markersOK(_ cand: Int) -> Bool {
                guard cand + confirm * rowBytes <= nBytes else { return false }
                for k in 0..<confirm {
                    if !hasMarker(rawBytes, cand + k * rowBytes) { return false }
                }
                return true
            }

            func lowByteSane(_ cand: Int) -> Bool {
                var cnt = 0
                for j in 1...16 where cand + 2 * j < nBytes && hasMarker(rawBytes, cand + 2 * j) {
                    cnt += 1
                }
                return cnt <= 4
            }

            func findSlip(checkSanity: Bool) -> Int? {
                for pass in 0..<2 {
                    var d = pass == 0 ? 2 : 1
                    while d < rowBytes {
                        let candPlus = cursor + d
                        if (prev == nil || candPlus > prev!) && markersOK(candPlus) && (!checkSanity || lowByteSane(candPlus)) {
                            return candPlus
                        }
                        if cursor >= d {
                            let candMinus = cursor - d
                            if (prev == nil || candMinus > prev!) && markersOK(candMinus) && (!checkSanity || lowByteSane(candMinus)) {
                                return candMinus
                            }
                        }
                        d += 2
                    }
                }
                return nil
            }

            if let cand = findSlip(checkSanity: true) ?? findSlip(checkSanity: false) {
                resyncs += 1
                offsets.append(cand)
                cursor = cand + rowBytes
            } else {
                offsets.append(cursor)
                cursor += rowBytes
            }
        }
        return RowOffsets(offsets: offsets, resyncs: resyncs, glitches: glitches)
    }

    public static func deinterleaveOffsets(rawBytes: UnsafeRawBufferPointer, offsets: ArraySlice<Int>, width: Int) -> [PlaneU16] {
        let offArr = Array(offsets)
        let n = offArr.count
        var planes = (0..<3).map { _ in PlaneU16(rows: n, cols: width) }
        for c in 0..<3 {
            planes[c].data.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstBase = dstBuf.baseAddress else { return }
                parallelRows(n) { r in
                    let base = offArr[r]
                    let dstRow = r * width
                    for px in 0..<width {
                        dstBase[dstRow + px] = readU16LE(rawBytes, base + 2 * (3 * px + c))
                    }
                }
            }
        }
        return planes
    }

    public static func measureLeadsOffsets(rawBytes: UnsafeRawBufferPointer, offsets: [Int], width: Int) -> Leads {
        let band = leadBand(offsets.count)
        let nRows = max(0, band.count)
        guard nRows > 1, width > 0, let rawBase = rawBytes.baseAddress else {
            return Leads(g: 0, b: 0)
        }
        let gRows = nRows - 1
        let nCols = (width + 2) / 3
        let rng = min(40, gRows / 4)
        guard gRows > 2 * rng else { return Leads(g: 0, b: 0) }
        let rowStart = band.lowerBound
        let byteCount = rawBytes.count

        @inline(__always)
        func fillGrad(_ outGrad: inout [Float], channel c: Int) {
            let maxOffRel = 2 * (9 * (nCols - 1) + c) + 1
            buildGradFromRowLoader(nRows: nRows, nCols: nCols, outGrad: &outGrad) { row, dst in
                let base = offsets[rowStart + row]
                if base >= 0 && base + maxOffRel < byteCount {
                    let rowPtr = rawBase.advanced(by: base + 2 * c)
                    for k in 0..<nCols {
                        let v = rowPtr.loadUnaligned(fromByteOffset: k &* 18, as: UInt16.self)
                        dst[k] = Float(v) + 50.0
                    }
                } else {
                    for k in 0..<nCols {
                        dst[k] = Float(readU16LE(rawBytes, base + 2 * (9 * k + c))) + 50.0
                    }
                }
            }
        }

        var gr = [Float](unsafeUninitializedCapacity: gRows * nCols) { _, initializedCount in
            initializedCount = gRows * nCols
        }
        fillGrad(&gr, channel: 0)
        let refStats = makeRefGradStats(grad: gr, gRows: gRows, nCols: nCols)

        var ga = [Float](unsafeUninitializedCapacity: gRows * nCols) { _, initializedCount in
            initializedCount = gRows * nCols
        }
        fillGrad(&ga, channel: 1)
        let g = bestLeadFromGrads(ga: ga, ref: refStats, range: 40)

        fillGrad(&ga, channel: 2)
        let b = bestLeadFromGrads(ga: ga, ref: refStats, range: 40)
        return Leads(g: g, b: b)
    }

    public static func registerOffsets(rawBytes: UnsafeRawBufferPointer, offsets: [Int], width: Int, leads: Leads) -> ImageU16 {
        let gm = max(0, max(leads.g, leads.b))
        let glo = min(0, min(leads.g, leads.b))
        let n = offsets.count
        let l = max(0, n - (gm - glo))
        var out = ImageU16(rows: l, cols: width, channels: 3)
        let lag = [gm, gm - leads.g, gm - leads.b]
        out.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dstBase = dstBuf.baseAddress else { return }
            parallelRows(l) { i in
                let dstRow = i * width * 3
                let base0 = offsets[lag[0] + i]
                let base1 = offsets[lag[1] + i]
                let base2 = offsets[lag[2] + i]
                for px in 0..<width {
                    dstBase[dstRow + 3 * px] = readU16LE(rawBytes, base0 + 2 * (3 * px))
                    dstBase[dstRow + 3 * px + 1] = readU16LE(rawBytes, base1 + 2 * (3 * px + 1))
                    dstBase[dstRow + 3 * px + 2] = readU16LE(rawBytes, base2 + 2 * (3 * px + 2))
                }
            }
        }
        return out
    }
}
