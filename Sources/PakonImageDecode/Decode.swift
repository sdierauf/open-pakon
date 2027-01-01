import Foundation
import Accelerate
import PakonImageCore

package struct Leads: Equatable, Hashable, Sendable {
    package var g: Int
    package var b: Int

    package init(g: Int, b: Int) {
        self.g = g
        self.b = b
    }

    @inline(__always)
    package func of(_ c: Int) -> Int {
        switch c {
        case 1: return g
        case 2: return b
        default: return 0
        }
    }
}

package struct RowOffsets: Equatable, Sendable {
    package let offsets: [Int]
    package let resyncs: Int
    package let glitches: Int
}

package enum Decode {
    package static let knownRowLayouts: [(Int, Bool)] = [
        (3000, false),
        (4000, true),
        (4500, false),
        (6000, false),
        (8000, true),
    ]

    package static func detectRowLayout(_ raw: UnsafeBufferPointer<UInt16>) -> RowLayout? {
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

    package static func prefer4chIROn6000WordCollision(_ raw: UnsafeBufferPointer<UInt16>) -> Bool {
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

    package static func markerColumn(samples: UnsafeBufferPointer<UInt16>, lines: Int, rowSamples: Int, minFrac: Double = 0.6, sampleRows: Int = 500) -> Int? {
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

    package static func deinterleave(samples: UnsafeBufferPointer<UInt16>, rowRange: Range<Int>, rowSamples: Int, width: Int, marker: Int) -> [PlaneU16] {
        let count = max(0, rowRange.count)
        guard count > 0, width > 0, rowSamples > 0, let sBase = samples.baseAddress else {
            return (0..<3).map { _ in PlaneU16(rows: count, cols: width) }
        }
        let m = posMod(marker, rowSamples)
        let fastNoMod = 3 * width <= rowSamples
        let splitPx = fastNoMod ? min(width, max(0, (rowSamples - m) / 3)) : 0
        var planes = (0..<3).map { _ in PlaneU16(uninitializedRows: count, cols: width) }
        for c in 0..<3 {
            planes[c].data.withUnsafeMutableBufferPointer { outBuf in
                guard let dstBase = outBuf.baseAddress else { return }
                parallelRows(count) { r in
                    let srcRow = sBase.advanced(by: (rowRange.lowerBound + r) * rowSamples)
                    let dstRow = dstBase.advanced(by: r * width)
                    if fastNoMod {
                        var col = m + c
                        for px in 0..<splitPx {
                            dstRow[px] = srcRow[col]
                            col += 3
                        }
                        if splitPx < width {
                            let cCol = 3 * splitPx + m + c
                            dstRow[splitPx] = srcRow[cCol >= rowSamples ? cCol - rowSamples : cCol]
                            var wrapCol = 3 * (splitPx + 1) + m + c - rowSamples
                            for px in (splitPx + 1)..<width {
                                dstRow[px] = srcRow[wrapCol]
                                wrapCol += 3
                            }
                        }
                    } else {
                        for px in 0..<width {
                            dstRow[px] = srcRow[(3 * px + c + m) % rowSamples]
                        }
                    }
                }
            }
        }
        return planes
    }

    package static func leadBand(_ n: Int) -> Range<Int> {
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
        let rng = max(0, min(rngIn, gRows / 4))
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

    package static func vlead(ch: PlaneU16, ref: PlaneU16, range rngIn: Int = 40) -> Int {
        let nRows = ch.rows
        guard nRows > 1, ch.cols > 0, ref.rows >= nRows, ref.cols >= ch.cols else { return 0 }
        let gRows = nRows - 1
        let nCols = (ch.cols + 2) / 3
        let rng = max(0, min(rngIn, gRows / 4))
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

    package static func measureLeads(samples: UnsafeBufferPointer<UInt16>, lines: Int, rowSamples: Int, width: Int, marker: Int) -> Leads {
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
                        dst[k] = Float(srcRow[(9 * k + startCol) % rowSamples]) + 50.0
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

    package static func trilinearLeads(width: Int) -> Leads {
        let s = Double(width) / 2000.0
        return Leads(g: Int(roundTiesEven(-8.0 * s)), b: Int(roundTiesEven(-16.0 * s)))
    }

    package static func validatedLeads(_ m: Leads, width: Int) -> (Leads, Bool) {
        let s = Double(width) / 2000.0
        let g = Double(m.g)
        let b = Double(m.b)
        if -13.0 * s <= g && g <= -3.0 * s && -22.0 * s <= b && b <= -9.0 * s {
            return (m, true)
        }
        return (trilinearLeads(width: width), false)
    }

    package static func register(samples: UnsafeBufferPointer<UInt16>, lines: Int, rowSamples: Int, width: Int, marker: Int, leads: Leads) -> ImageU16 {
        let gm = max(0, max(leads.g, leads.b))
        let glo = min(0, min(leads.g, leads.b))
        let l = max(0, lines - (gm - glo))
        guard l > 0, width > 0, rowSamples > 0, let sBase = samples.baseAddress else {
            return ImageU16(rows: l, cols: width, channels: 3)
        }
        var out = ImageU16(uninitializedRows: l, cols: width, channels: 3)
        let lag0 = gm
        let lag1 = gm - leads.g
        let lag2 = gm - leads.b
        let m = posMod(marker, rowSamples)
        let fastNoMod = 3 * width <= rowSamples
        let splitPx = fastNoMod ? min(width, max(0, (rowSamples - m) / 3)) : 0
        out.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dstBase = dstBuf.baseAddress else { return }
            parallelRows(l) { i in
                let dstRow = dstBase.advanced(by: i * width * 3)
                let srcRow0 = sBase.advanced(by: (lag0 + i) * rowSamples)
                let srcRow1 = sBase.advanced(by: (lag1 + i) * rowSamples)
                let srcRow2 = sBase.advanced(by: (lag2 + i) * rowSamples)
                if fastNoMod {
                    var col = m
                    var d = 0
                    for _ in 0..<splitPx {
                        dstRow[d] = srcRow0[col]
                        dstRow[d + 1] = srcRow1[col + 1]
                        dstRow[d + 2] = srcRow2[col + 2]
                        col += 3
                        d += 3
                    }
                    if splitPx < width {
                        let c0 = col >= rowSamples ? col - rowSamples : col
                        let c1 = (col + 1) >= rowSamples ? (col + 1 - rowSamples) : (col + 1)
                        let c2 = (col + 2) >= rowSamples ? (col + 2 - rowSamples) : (col + 2)
                        dstRow[d] = srcRow0[c0]
                        dstRow[d + 1] = srcRow1[c1]
                        dstRow[d + 2] = srcRow2[c2]
                        d += 3
                        var wCol = 3 * (splitPx + 1) + m - rowSamples
                        for _ in (splitPx + 1)..<width {
                            dstRow[d] = srcRow0[wCol]
                            dstRow[d + 1] = srcRow1[wCol + 1]
                            dstRow[d + 2] = srcRow2[wCol + 2]
                            wCol += 3
                            d += 3
                        }
                    }
                } else {
                    for px in 0..<width {
                        let colBase = 3 * px + m
                        dstRow[3 * px] = srcRow0[colBase % rowSamples]
                        dstRow[3 * px + 1] = srcRow1[(colBase + 1) % rowSamples]
                        dstRow[3 * px + 2] = srcRow2[(colBase + 2) % rowSamples]
                    }
                }
            }
        }
        return out
    }

    @inline(__always)
    private static func emitFusedRGBRun(
        src0: UnsafePointer<UInt16>,
        src1: UnsafePointer<UInt16>,
        src2: UnsafePointer<UInt16>,
        dst: UnsafeMutablePointer<UInt16>,
        gain: UnsafePointer<Float>,
        bias: UnsafePointer<Float>,
        pxCount: Int
    ) {
        let zero4 = SIMD4<Float>.zero
        let max4 = SIMD4<Float>(repeating: 65535.0)
        var px = 0
        var off = 0
        let limit4 = pxCount & ~3
        while px < limit4 {
            let v0 = SIMD4<Float>(Float(src0[off]), Float(src1[off + 1]), Float(src2[off + 2]), Float(src0[off + 3]))
            let v1 = SIMD4<Float>(Float(src1[off + 4]), Float(src2[off + 5]), Float(src0[off + 6]), Float(src1[off + 7]))
            let v2 = SIMD4<Float>(Float(src2[off + 8]), Float(src0[off + 9]), Float(src1[off + 10]), Float(src2[off + 11]))
            let g0 = UnsafeRawPointer(gain.advanced(by: off)).loadUnaligned(as: SIMD4<Float>.self)
            let b0 = UnsafeRawPointer(bias.advanced(by: off)).loadUnaligned(as: SIMD4<Float>.self)
            let g1 = UnsafeRawPointer(gain.advanced(by: off + 4)).loadUnaligned(as: SIMD4<Float>.self)
            let b1 = UnsafeRawPointer(bias.advanced(by: off + 4)).loadUnaligned(as: SIMD4<Float>.self)
            let g2 = UnsafeRawPointer(gain.advanced(by: off + 8)).loadUnaligned(as: SIMD4<Float>.self)
            let b2 = UnsafeRawPointer(bias.advanced(by: off + 8)).loadUnaligned(as: SIMD4<Float>.self)
            let o0 = SIMD4<UInt16>(b0.addingProduct(v0, g0).clamped(lowerBound: zero4, upperBound: max4))
            let o1 = SIMD4<UInt16>(b1.addingProduct(v1, g1).clamped(lowerBound: zero4, upperBound: max4))
            let o2 = SIMD4<UInt16>(b2.addingProduct(v2, g2).clamped(lowerBound: zero4, upperBound: max4))
            UnsafeMutableRawPointer(dst.advanced(by: off)).storeBytes(of: o0, as: SIMD4<UInt16>.self)
            UnsafeMutableRawPointer(dst.advanced(by: off + 4)).storeBytes(of: o1, as: SIMD4<UInt16>.self)
            UnsafeMutableRawPointer(dst.advanced(by: off + 8)).storeBytes(of: o2, as: SIMD4<UInt16>.self)
            px += 4
            off += 12
        }
        while px < pxCount {
            dst[off] = UInt16(min(max(bias[off].addingProduct(Float(src0[off]), gain[off]), 0.0), 65535.0))
            dst[off + 1] = UInt16(min(max(bias[off + 1].addingProduct(Float(src1[off + 1]), gain[off + 1]), 0.0), 65535.0))
            dst[off + 2] = UInt16(min(max(bias[off + 2].addingProduct(Float(src2[off + 2]), gain[off + 2]), 0.0), 65535.0))
            px += 1
            off += 3
        }
    }

    @inline(__always)
    private static func emitFusedIRRunRaw(
        srcRaw: UnsafeRawPointer,
        dst: UnsafeMutablePointer<UInt16>,
        gain: UnsafePointer<Float>,
        bias: UnsafePointer<Float>,
        count: Int
    ) {
        let zero4 = SIMD4<Float>.zero
        let max4 = SIMD4<Float>(repeating: 65535.0)
        var x = 0
        let limit4 = count & ~3
        while x < limit4 {
            let raw4 = srcRaw.loadUnaligned(fromByteOffset: x &* 2, as: SIMD4<UInt16>.self)
            let vf = SIMD4<Float>(raw4)
            let g4 = UnsafeRawPointer(gain.advanced(by: x)).loadUnaligned(as: SIMD4<Float>.self)
            let b4 = UnsafeRawPointer(bias.advanced(by: x)).loadUnaligned(as: SIMD4<Float>.self)
            let o4 = SIMD4<UInt16>(b4.addingProduct(vf, g4).clamped(lowerBound: zero4, upperBound: max4))
            UnsafeMutableRawPointer(dst.advanced(by: x)).storeBytes(of: o4, as: SIMD4<UInt16>.self)
            x += 4
        }
        while x < count {
            let v = srcRaw.loadUnaligned(fromByteOffset: x &* 2, as: UInt16.self)
            dst[x] = UInt16(min(max(bias[x].addingProduct(Float(v), gain[x]), 0.0), 65535.0))
            x += 1
        }
    }

    /// Writes a chunk (`rowRange`) of fused RGB register + optional FlatField (SIMD4 FMA) + optional direct U16 IR extraction
    /// directly into caller-provided output buffers.
    internal static func registerFusedChunk(
        samples: UnsafeBufferPointer<UInt16>,
        lines: Int,
        rowSamples: Int,
        width: Int,
        marker: Int,
        leads: Leads,
        flat: FlatField?,
        irGain: [Float]?,
        irBias: [Float]?,
        rowRange: Range<Int>,
        rgbDst: UnsafeMutablePointer<UInt16>,
        irDst: UnsafeMutablePointer<UInt16>?
    ) {
        let count = rowRange.count
        guard count > 0, width > 0, rowSamples > 0, lines > 0, let sBase = samples.baseAddress else { return }
        let gm = max(0, max(leads.g, leads.b))
        let lag0 = gm
        let lag1 = gm - leads.g
        let lag2 = gm - leads.b
        let m = posMod(marker, rowSamples)
        let fastNoMod = 3 * width <= rowSamples
        let splitPx = fastNoMod ? min(width, max(0, (rowSamples - m) / 3)) : 0
        let irStart = (3 * width + m) % rowSamples
        let irSplit = min(width, rowSamples - irStart)
        let irFastNoMod = width <= rowSamples

        let flatGain = flat?.gain ?? []
        let flatBias = flat?.bias ?? []
        let hasFlat = flat != nil
        let irG = irGain ?? []
        let irB = irBias ?? []
        let rowBase = rowRange.lowerBound

        flatGain.withUnsafeBufferPointer { fgBuf in
            flatBias.withUnsafeBufferPointer { fbBuf in
                irG.withUnsafeBufferPointer { igBuf in
                    irB.withUnsafeBufferPointer { ibBuf in
                        let fgBase = fgBuf.baseAddress
                        let fbBase = fbBuf.baseAddress
                        let igBase = igBuf.baseAddress
                        let ibBase = ibBuf.baseAddress

                        parallelRows(count) { localIdx in
                            let i = rowBase + localIdx
                            let dstRow = rgbDst.advanced(by: localIdx * width * 3)
                            let srcRow0 = sBase.advanced(by: (lag0 + i) * rowSamples)
                            let srcRow1 = sBase.advanced(by: (lag1 + i) * rowSamples)
                            let srcRow2 = sBase.advanced(by: (lag2 + i) * rowSamples)

                            if hasFlat, let gp = fgBase, let bp = fbBase {
                                if fastNoMod {
                                    if splitPx > 0 {
                                        emitFusedRGBRun(
                                            src0: srcRow0.advanced(by: m),
                                            src1: srcRow1.advanced(by: m),
                                            src2: srcRow2.advanced(by: m),
                                            dst: dstRow,
                                            gain: gp,
                                            bias: bp,
                                            pxCount: splitPx
                                        )
                                    }
                                    if splitPx < width {
                                        let d = splitPx * 3
                                        let col = 3 * splitPx + m
                                        let c0 = col >= rowSamples ? col - rowSamples : col
                                        let c1 = (col + 1) >= rowSamples ? (col + 1 - rowSamples) : (col + 1)
                                        let c2 = (col + 2) >= rowSamples ? (col + 2 - rowSamples) : (col + 2)
                                        dstRow[d] = UInt16(min(max(bp[d].addingProduct(Float(srcRow0[c0]), gp[d]), 0.0), 65535.0))
                                        dstRow[d + 1] = UInt16(min(max(bp[d + 1].addingProduct(Float(srcRow1[c1]), gp[d + 1]), 0.0), 65535.0))
                                        dstRow[d + 2] = UInt16(min(max(bp[d + 2].addingProduct(Float(srcRow2[c2]), gp[d + 2]), 0.0), 65535.0))
                                        let remPx = width - (splitPx + 1)
                                        if remPx > 0 {
                                            let wCol = 3 * (splitPx + 1) + m - rowSamples
                                            let nextOff = d + 3
                                            emitFusedRGBRun(
                                                src0: srcRow0.advanced(by: wCol),
                                                src1: srcRow1.advanced(by: wCol),
                                                src2: srcRow2.advanced(by: wCol),
                                                dst: dstRow.advanced(by: nextOff),
                                                gain: gp.advanced(by: nextOff),
                                                bias: bp.advanced(by: nextOff),
                                                pxCount: remPx
                                            )
                                        }
                                    }
                                } else {
                                    for px in 0..<width {
                                        let colBase = 3 * px + m
                                        let d = 3 * px
                                        dstRow[d] = UInt16(min(max(bp[d].addingProduct(Float(srcRow0[colBase % rowSamples]), gp[d]), 0.0), 65535.0))
                                        dstRow[d + 1] = UInt16(min(max(bp[d + 1].addingProduct(Float(srcRow1[(colBase + 1) % rowSamples]), gp[d + 1]), 0.0), 65535.0))
                                        dstRow[d + 2] = UInt16(min(max(bp[d + 2].addingProduct(Float(srcRow2[(colBase + 2) % rowSamples]), gp[d + 2]), 0.0), 65535.0))
                                    }
                                }
                            } else {
                                if fastNoMod {
                                    var col = m
                                    var d = 0
                                    for _ in 0..<splitPx {
                                        dstRow[d] = srcRow0[col]
                                        dstRow[d + 1] = srcRow1[col + 1]
                                        dstRow[d + 2] = srcRow2[col + 2]
                                        col += 3
                                        d += 3
                                    }
                                    if splitPx < width {
                                        let c0 = col >= rowSamples ? col - rowSamples : col
                                        let c1 = (col + 1) >= rowSamples ? (col + 1 - rowSamples) : (col + 1)
                                        let c2 = (col + 2) >= rowSamples ? (col + 2 - rowSamples) : (col + 2)
                                        dstRow[d] = srcRow0[c0]
                                        dstRow[d + 1] = srcRow1[c1]
                                        dstRow[d + 2] = srcRow2[c2]
                                        d += 3
                                        var wCol = 3 * (splitPx + 1) + m - rowSamples
                                        for _ in (splitPx + 1)..<width {
                                            dstRow[d] = srcRow0[wCol]
                                            dstRow[d + 1] = srcRow1[wCol + 1]
                                            dstRow[d + 2] = srcRow2[wCol + 2]
                                            wCol += 3
                                            d += 3
                                        }
                                    }
                                } else {
                                    for px in 0..<width {
                                        let colBase = 3 * px + m
                                        dstRow[3 * px] = srcRow0[colBase % rowSamples]
                                        dstRow[3 * px + 1] = srcRow1[(colBase + 1) % rowSamples]
                                        dstRow[3 * px + 2] = srcRow2[(colBase + 2) % rowSamples]
                                    }
                                }
                            }

                            if let irDstBase = irDst, let ig = igBase, let ib = ibBase {
                                // Vertically align IR with RGB red channel at lag0 + i
                                let sy = min(max(lag0 + i, 0), lines - 1)
                                let irSrcRow = UnsafeRawPointer(sBase.advanced(by: sy * rowSamples))
                                let irDstRow = irDstBase.advanced(by: localIdx * width)
                                if irFastNoMod {
                                    if irSplit > 0 {
                                        emitFusedIRRunRaw(
                                            srcRaw: irSrcRow.advanced(by: irStart * 2),
                                            dst: irDstRow,
                                            gain: ig,
                                            bias: ib,
                                            count: irSplit
                                        )
                                    }
                                    let remIR = width - irSplit
                                    if remIR > 0 {
                                        emitFusedIRRunRaw(
                                            srcRaw: irSrcRow,
                                            dst: irDstRow.advanced(by: irSplit),
                                            gain: ig.advanced(by: irSplit),
                                            bias: ib.advanced(by: irSplit),
                                            count: remIR
                                        )
                                    }
                                } else {
                                    let sRow = sBase.advanced(by: sy * rowSamples)
                                    for x in 0..<width {
                                        let v = sRow[(3 * width + x + m) % rowSamples]
                                        irDstRow[x] = UInt16(min(max(ib[x].addingProduct(Float(v), ig[x]), 0.0), 65535.0))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Single-pass fused RGB register + optional FlatField (SIMD4 FMA) + optional direct U16 IR extraction.
    internal static func registerFused(
        samples: UnsafeBufferPointer<UInt16>,
        lines: Int,
        rowSamples: Int,
        width: Int,
        marker: Int,
        leads: Leads,
        flat: FlatField?,
        irGain: [Float]?,
        irBias: [Float]?
    ) -> (ImageU16, PlaneU16?) {
        let gm = max(0, max(leads.g, leads.b))
        let glo = min(0, min(leads.g, leads.b))
        let l = max(0, lines - (gm - glo))
        let wantIR = irGain != nil && irBias != nil
        guard l > 0, width > 0, rowSamples > 0, samples.baseAddress != nil else {
            return (ImageU16(rows: l, cols: width, channels: 3), wantIR ? PlaneU16(rows: l, cols: width) : nil)
        }
        var rgbOut = ImageU16(uninitializedRows: l, cols: width, channels: 3)
        var irOut: PlaneU16? = wantIR ? PlaneU16(uninitializedRows: l, cols: width) : nil

        rgbOut.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dstBase = dstBuf.baseAddress else { return }
            if irOut != nil {
                irOut!.data.withUnsafeMutableBufferPointer { irBuf in
                    registerFusedChunk(
                        samples: samples,
                        lines: lines,
                        rowSamples: rowSamples,
                        width: width,
                        marker: marker,
                        leads: leads,
                        flat: flat,
                        irGain: irGain,
                        irBias: irBias,
                        rowRange: 0..<l,
                        rgbDst: dstBase,
                        irDst: irBuf.baseAddress
                    )
                }
            } else {
                registerFusedChunk(
                    samples: samples,
                    lines: lines,
                    rowSamples: rowSamples,
                    width: width,
                    marker: marker,
                    leads: leads,
                    flat: flat,
                    irGain: irGain,
                    irBias: irBias,
                    rowRange: 0..<l,
                    rgbDst: dstBase,
                    irDst: nil
                )
            }
        }
        return (rgbOut, irOut)
    }

    @inline(__always)
    private static func hasMarker(_ bytes: UnsafeRawBufferPointer, _ off: Int) -> Bool {
        (bytes[off] & 1) != 0
    }

    @inline(__always)
    package static func readU16LE(_ bytes: UnsafeRawBufferPointer, _ byteOff: Int) -> UInt16 {
        guard byteOff >= 0, byteOff + 1 < bytes.count else { return 0 }
        return UInt16(bytes[byteOff]) | (UInt16(bytes[byteOff + 1]) << 8)
    }

    package static func buildRowOffsets(rawBytes: UnsafeRawBufferPointer, rowBytes: Int, initialMarkerCol: Int) -> RowOffsets {
        let nBytes = rawBytes.count
        if rowBytes < 2 || nBytes < rowBytes {
            return RowOffsets(offsets: [], resyncs: 0, glitches: 0)
        }
        var offsets: [Int] = []
        offsets.reserveCapacity(nBytes / rowBytes)
        var resyncs = 0
        var glitches = 0
        var cursor = posMod(initialMarkerCol * 2, rowBytes)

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

            func findSlip() -> Int? {
                var fallback: Int?
                for pass in 0..<2 {
                    var d = pass == 0 ? 2 : 1
                    while d < rowBytes {
                        let candPlus = cursor + d
                        if (prev == nil || candPlus > prev!) && markersOK(candPlus) {
                            if lowByteSane(candPlus) { return candPlus }
                            if fallback == nil { fallback = candPlus }
                        }
                        if cursor >= d {
                            let candMinus = cursor - d
                            if (prev == nil || candMinus > prev!) && markersOK(candMinus) {
                                if lowByteSane(candMinus) { return candMinus }
                                if fallback == nil { fallback = candMinus }
                            }
                        }
                        d += 2
                    }
                }
                return fallback
            }

            if let cand = findSlip() {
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

    package static func deinterleaveOffsets(rawBytes: UnsafeRawBufferPointer, offsets: ArraySlice<Int>, width: Int) -> [PlaneU16] {
        let offArr = Array(offsets)
        let n = offArr.count
        guard n > 0, width > 0, let rawBase = rawBytes.baseAddress else {
            return (0..<3).map { _ in PlaneU16(rows: n, cols: width) }
        }
        let byteCount = rawBytes.count
        let needRowBytes = width * 6
        var planes = (0..<3).map { _ in PlaneU16(uninitializedRows: n, cols: width) }
        for c in 0..<3 {
            planes[c].data.withUnsafeMutableBufferPointer { dstBuf in
                guard let dstBase = dstBuf.baseAddress else { return }
                parallelRows(n) { r in
                    let base = offArr[r]
                    let dstRow = dstBase.advanced(by: r * width)
                    if base >= 0 && base + needRowBytes <= byteCount {
                        let p = rawBase.advanced(by: base + 2 * c)
                        for px in 0..<width {
                            dstRow[px] = p.loadUnaligned(fromByteOffset: px &* 6, as: UInt16.self)
                        }
                    } else {
                        for px in 0..<width {
                            dstRow[px] = readU16LE(rawBytes, base + 2 * (3 * px + c))
                        }
                    }
                }
            }
        }
        return planes
    }

    package static func measureLeadsOffsets(rawBytes: UnsafeRawBufferPointer, offsets: [Int], width: Int) -> Leads {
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

    package static func registerOffsets(rawBytes: UnsafeRawBufferPointer, offsets: [Int], width: Int, leads: Leads) -> ImageU16 {
        let gm = max(0, max(leads.g, leads.b))
        let glo = min(0, min(leads.g, leads.b))
        let n = offsets.count
        let l = max(0, n - (gm - glo))
        guard l > 0, width > 0, let rawBase = rawBytes.baseAddress else {
            return ImageU16(rows: l, cols: width, channels: 3)
        }
        var out = ImageU16(uninitializedRows: l, cols: width, channels: 3)
        let lag0 = gm
        let lag1 = gm - leads.g
        let lag2 = gm - leads.b
        let byteCount = rawBytes.count
        let needRowBytes = width * 6
        out.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dstBase = dstBuf.baseAddress else { return }
            parallelRows(l) { i in
                let dstRow = dstBase.advanced(by: i * width * 3)
                let base0 = offsets[lag0 + i]
                let base1 = offsets[lag1 + i]
                let base2 = offsets[lag2 + i]
                if base0 >= 0 && base0 + needRowBytes <= byteCount
                    && base1 >= 0 && base1 + needRowBytes <= byteCount
                    && base2 >= 0 && base2 + needRowBytes <= byteCount {
                    let p0 = rawBase.advanced(by: base0)
                    let p1 = rawBase.advanced(by: base1 + 2)
                    let p2 = rawBase.advanced(by: base2 + 4)
                    var d = 0
                    for px in 0..<width {
                        let bOff = px &* 6
                        dstRow[d] = p0.loadUnaligned(fromByteOffset: bOff, as: UInt16.self)
                        dstRow[d + 1] = p1.loadUnaligned(fromByteOffset: bOff, as: UInt16.self)
                        dstRow[d + 2] = p2.loadUnaligned(fromByteOffset: bOff, as: UInt16.self)
                        d += 3
                    }
                } else {
                    for px in 0..<width {
                        dstRow[3 * px] = readU16LE(rawBytes, base0 + 2 * (3 * px))
                        dstRow[3 * px + 1] = readU16LE(rawBytes, base1 + 2 * (3 * px + 1))
                        dstRow[3 * px + 2] = readU16LE(rawBytes, base2 + 2 * (3 * px + 2))
                    }
                }
            }
        }
        return out
    }

    /// Writes a chunk (`rowRange`) of fused RGB register (with byte offsets) + optional FlatField (SIMD4 FMA)
    /// + optional direct U16 IR extraction directly into caller-provided output buffers.
    internal static func registerOffsetsFusedChunk(
        rawBytes: UnsafeRawBufferPointer,
        offsets: [Int],
        width: Int,
        leads: Leads,
        flat: FlatField?,
        irGain: [Float]?,
        irBias: [Float]?,
        rowRange: Range<Int>,
        rgbDst: UnsafeMutablePointer<UInt16>,
        irDst: UnsafeMutablePointer<UInt16>?
    ) {
        let count = rowRange.count
        let n = offsets.count
        guard count > 0, n > 0, width > 0, let rawBase = rawBytes.baseAddress else { return }
        let gm = max(0, max(leads.g, leads.b))
        let lag0 = gm
        let lag1 = gm - leads.g
        let lag2 = gm - leads.b
        let byteCount = rawBytes.count
        let needRGBBytes = width * 6
        let irRowOffsetBytes = width * 6
        let flatGain = flat?.gain ?? []
        let flatBias = flat?.bias ?? []
        let hasFlat = flat != nil
        let irG = irGain ?? []
        let irB = irBias ?? []
        let zero4 = SIMD4<Float>.zero
        let max4 = SIMD4<Float>(repeating: 65535.0)
        let limit4 = width & ~3
        let rowBase = rowRange.lowerBound

        flatGain.withUnsafeBufferPointer { fgBuf in
            flatBias.withUnsafeBufferPointer { fbBuf in
                irG.withUnsafeBufferPointer { igBuf in
                    irB.withUnsafeBufferPointer { ibBuf in
                        let fgBase = fgBuf.baseAddress
                        let fbBase = fbBuf.baseAddress
                        let igBase = igBuf.baseAddress
                        let ibBase = ibBuf.baseAddress

                        parallelRows(count) { localIdx in
                            let i = rowBase + localIdx
                            let dstRow = rgbDst.advanced(by: localIdx * width * 3)
                            let base0 = offsets[lag0 + i]
                            let base1 = offsets[lag1 + i]
                            let base2 = offsets[lag2 + i]
                            let inBounds = base0 >= 0 && base0 + needRGBBytes <= byteCount
                                && base1 >= 0 && base1 + needRGBBytes <= byteCount
                                && base2 >= 0 && base2 + needRGBBytes <= byteCount

                            if hasFlat, let gp = fgBase, let bp = fbBase {
                                if inBounds {
                                    let p0 = rawBase.advanced(by: base0)
                                    let p1 = rawBase.advanced(by: base1 + 2)
                                    let p2 = rawBase.advanced(by: base2 + 4)
                                    var px = 0
                                    var off = 0
                                    while px < limit4 {
                                        let bo = px &* 6
                                        let v0 = SIMD4<Float>(
                                            Float(p0.loadUnaligned(fromByteOffset: bo, as: UInt16.self)),
                                            Float(p1.loadUnaligned(fromByteOffset: bo, as: UInt16.self)),
                                            Float(p2.loadUnaligned(fromByteOffset: bo, as: UInt16.self)),
                                            Float(p0.loadUnaligned(fromByteOffset: bo &+ 6, as: UInt16.self))
                                        )
                                        let v1 = SIMD4<Float>(
                                            Float(p1.loadUnaligned(fromByteOffset: bo &+ 6, as: UInt16.self)),
                                            Float(p2.loadUnaligned(fromByteOffset: bo &+ 6, as: UInt16.self)),
                                            Float(p0.loadUnaligned(fromByteOffset: bo &+ 12, as: UInt16.self)),
                                            Float(p1.loadUnaligned(fromByteOffset: bo &+ 12, as: UInt16.self))
                                        )
                                        let v2 = SIMD4<Float>(
                                            Float(p2.loadUnaligned(fromByteOffset: bo &+ 12, as: UInt16.self)),
                                            Float(p0.loadUnaligned(fromByteOffset: bo &+ 18, as: UInt16.self)),
                                            Float(p1.loadUnaligned(fromByteOffset: bo &+ 18, as: UInt16.self)),
                                            Float(p2.loadUnaligned(fromByteOffset: bo &+ 18, as: UInt16.self))
                                        )
                                        let g0 = UnsafeRawPointer(gp.advanced(by: off)).loadUnaligned(as: SIMD4<Float>.self)
                                        let b0 = UnsafeRawPointer(bp.advanced(by: off)).loadUnaligned(as: SIMD4<Float>.self)
                                        let g1 = UnsafeRawPointer(gp.advanced(by: off + 4)).loadUnaligned(as: SIMD4<Float>.self)
                                        let b1 = UnsafeRawPointer(bp.advanced(by: off + 4)).loadUnaligned(as: SIMD4<Float>.self)
                                        let g2 = UnsafeRawPointer(gp.advanced(by: off + 8)).loadUnaligned(as: SIMD4<Float>.self)
                                        let b2 = UnsafeRawPointer(bp.advanced(by: off + 8)).loadUnaligned(as: SIMD4<Float>.self)
                                        let o0 = SIMD4<UInt16>(b0.addingProduct(v0, g0).clamped(lowerBound: zero4, upperBound: max4))
                                        let o1 = SIMD4<UInt16>(b1.addingProduct(v1, g1).clamped(lowerBound: zero4, upperBound: max4))
                                        let o2 = SIMD4<UInt16>(b2.addingProduct(v2, g2).clamped(lowerBound: zero4, upperBound: max4))
                                        UnsafeMutableRawPointer(dstRow.advanced(by: off)).storeBytes(of: o0, as: SIMD4<UInt16>.self)
                                        UnsafeMutableRawPointer(dstRow.advanced(by: off + 4)).storeBytes(of: o1, as: SIMD4<UInt16>.self)
                                        UnsafeMutableRawPointer(dstRow.advanced(by: off + 8)).storeBytes(of: o2, as: SIMD4<UInt16>.self)
                                        px += 4
                                        off += 12
                                    }
                                    while px < width {
                                        let bo = px &* 6
                                        dstRow[off] = UInt16(min(max(bp[off].addingProduct(Float(p0.loadUnaligned(fromByteOffset: bo, as: UInt16.self)), gp[off]), 0.0), 65535.0))
                                        dstRow[off + 1] = UInt16(min(max(bp[off + 1].addingProduct(Float(p1.loadUnaligned(fromByteOffset: bo, as: UInt16.self)), gp[off + 1]), 0.0), 65535.0))
                                        dstRow[off + 2] = UInt16(min(max(bp[off + 2].addingProduct(Float(p2.loadUnaligned(fromByteOffset: bo, as: UInt16.self)), gp[off + 2]), 0.0), 65535.0))
                                        px += 1
                                        off += 3
                                    }
                                } else {
                                    for px in 0..<width {
                                        let d = 3 * px
                                        let r = readU16LE(rawBytes, base0 + 2 * (3 * px))
                                        let g = readU16LE(rawBytes, base1 + 2 * (3 * px + 1))
                                        let b = readU16LE(rawBytes, base2 + 2 * (3 * px + 2))
                                        dstRow[d] = UInt16(min(max(bp[d].addingProduct(Float(r), gp[d]), 0.0), 65535.0))
                                        dstRow[d + 1] = UInt16(min(max(bp[d + 1].addingProduct(Float(g), gp[d + 1]), 0.0), 65535.0))
                                        dstRow[d + 2] = UInt16(min(max(bp[d + 2].addingProduct(Float(b), gp[d + 2]), 0.0), 65535.0))
                                    }
                                }
                            } else {
                                if inBounds {
                                    let p0 = rawBase.advanced(by: base0)
                                    let p1 = rawBase.advanced(by: base1 + 2)
                                    let p2 = rawBase.advanced(by: base2 + 4)
                                    var d = 0
                                    for px in 0..<width {
                                        let bo = px &* 6
                                        dstRow[d] = p0.loadUnaligned(fromByteOffset: bo, as: UInt16.self)
                                        dstRow[d + 1] = p1.loadUnaligned(fromByteOffset: bo, as: UInt16.self)
                                        dstRow[d + 2] = p2.loadUnaligned(fromByteOffset: bo, as: UInt16.self)
                                        d += 3
                                    }
                                } else {
                                    for px in 0..<width {
                                        dstRow[3 * px] = readU16LE(rawBytes, base0 + 2 * (3 * px))
                                        dstRow[3 * px + 1] = readU16LE(rawBytes, base1 + 2 * (3 * px + 1))
                                        dstRow[3 * px + 2] = readU16LE(rawBytes, base2 + 2 * (3 * px + 2))
                                    }
                                }
                            }

                            if let irDstBase = irDst, let ig = igBase, let ib = ibBase {
                                // Vertically align IR with RGB red channel at lag0 + i
                                let irBase = offsets[min(max(lag0 + i, 0), n - 1)]
                                let irDstRow = irDstBase.advanced(by: localIdx * width)
                                emitFusedIRRunRaw(
                                    srcRaw: rawBase.advanced(by: irBase + irRowOffsetBytes),
                                    dst: irDstRow,
                                    gain: ig,
                                    bias: ib,
                                    count: width
                                )
                            }
                        }
                    }
                }
            }
        }
    }

    /// Single-pass fused RGB register (with byte offsets) + optional FlatField (SIMD4 FMA) + optional direct U16 IR extraction.
    internal static func registerOffsetsFused(
        rawBytes: UnsafeRawBufferPointer,
        offsets: [Int],
        width: Int,
        leads: Leads,
        flat: FlatField?,
        irGain: [Float]?,
        irBias: [Float]?
    ) -> (ImageU16, PlaneU16?) {
        let gm = max(0, max(leads.g, leads.b))
        let glo = min(0, min(leads.g, leads.b))
        let n = offsets.count
        let l = max(0, n - (gm - glo))
        let wantIR = irGain != nil && irBias != nil
        guard l > 0, width > 0, rawBytes.baseAddress != nil else {
            return (ImageU16(rows: l, cols: width, channels: 3), wantIR ? PlaneU16(rows: l, cols: width) : nil)
        }
        var rgbOut = ImageU16(uninitializedRows: l, cols: width, channels: 3)
        var irOut: PlaneU16? = wantIR ? PlaneU16(uninitializedRows: l, cols: width) : nil

        rgbOut.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dstBase = dstBuf.baseAddress else { return }
            if irOut != nil {
                irOut!.data.withUnsafeMutableBufferPointer { irBuf in
                    registerOffsetsFusedChunk(
                        rawBytes: rawBytes,
                        offsets: offsets,
                        width: width,
                        leads: leads,
                        flat: flat,
                        irGain: irGain,
                        irBias: irBias,
                        rowRange: 0..<l,
                        rgbDst: dstBase,
                        irDst: irBuf.baseAddress
                    )
                }
            } else {
                registerOffsetsFusedChunk(
                    rawBytes: rawBytes,
                    offsets: offsets,
                    width: width,
                    leads: leads,
                    flat: flat,
                    irGain: irGain,
                    irBias: irBias,
                    rowRange: 0..<l,
                    rgbDst: dstBase,
                    irDst: nil
                )
            }
        }
        return (rgbOut, irOut)
    }
}
