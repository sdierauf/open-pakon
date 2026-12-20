import Foundation

public struct EbpPlanes {
    public var w: Int
    public var h: Int
    public var p: [[UInt16]]

    public init(w: Int, h: Int) {
        self.w = w
        self.h = h
        self.p = (0..<3).map { _ in [UInt16](repeating: 0, count: w * h) }
    }

    public init(w: Int, h: Int, p: [[UInt16]]) {
        self.w = w
        self.h = h
        self.p = p
    }
}

public struct EbpFPlanes {
    public var w: Int
    public var h: Int
    public var p: [[Float]]

    public init(w: Int, h: Int) {
        self.w = w
        self.h = h
        self.p = (0..<3).map { _ in [Float](repeating: 0, count: w * h) }
    }

    public init(w: Int, h: Int, p: [[Float]]) {
        self.w = w
        self.h = h
        self.p = p
    }
}

public struct GainInfo: Equatable {
    public var lo: [Int32]
    public var hi: [Int32]
    public var lo2: Int32
    public var hi2: Int32
    public var k1: Double
    public var p: Double
    public var off: [Int32]
    public var s: [Double]
    public var knee: [Double]?
}

public enum EbpGamma {
    case auto(cap: Double)
    case fixed(Double)
}

public struct GammaEstimate {
    public var gamma: Double
    public var mean: Double
    public var median: Int32
}

public struct HqParams {
    public var gain: GainInfo
    public var gamma: Double
    public var nv: Double
    public var bpMean: Double
}

public struct HqOptions {
    public var lossModel: Bool
    public var noiseFilter: Bool

    public init(lossModel: Bool = true, noiseFilter: Bool = true) {
        self.lossModel = lossModel
        self.noiseFilter = noiseFilter
    }
}

public enum EBP {
    private static let maxV = 4095
    private static let blackPct = 0.10
    private static let whitePct = 0.15
    private static let meanLoPct = 39.06
    private static let meanHiPct = 48.82
    private static let citras = 0.5
    private static let shPct = 0.06
    private static let shadowThr: Int32 = 5
    private static let highlightThr: Int32 = 250
    private static let gLo = 0.7
    private static let gHi = 2.0
    private static let edgeThr = 0.75
    private static let bpLuma = 0.5
    private static let bpChroma = 0.25
    private static let bpLumaMax = 50.0
    private static let bpChromaMax = 20.0
    private static let bpRatio = 0.4

    private static let k5: [Int32] = [1, 4, 6, 4, 1]
    private static let k3: [Int32] = [1, 2, 1]

    @inline(__always)
    private static func blurLine(_ line: UnsafePointer<Int32>, w: Int, k: [Int32], shift: Int32, dst: UnsafeMutablePointer<Int32>) {
        let r = k.count / 2
        if k.count == 5 && k[0] == 1 && k[1] == 4 && k[2] == 6 && k[3] == 4 && k[4] == 1 {
            if w > 4 {
                for x in 2..<(w - 2) {
                    dst[x] = (line[x - 2] + 4 * line[x - 1] + 6 * line[x] + 4 * line[x + 1] + line[x + 2]) >> shift
                }
                for x in [0, 1, w - 2, w - 1] {
                    let s = line[max(x - 2, 0)] + 4 * line[max(x - 1, 0)] + 6 * line[x]
                        + 4 * line[min(x + 1, w - 1)] + line[min(x + 2, w - 1)]
                    dst[x] = s >> shift
                }
            } else {
                for x in 0..<w {
                    let s = line[max(x - 2, 0)] + 4 * line[max(x - 1, 0)] + 6 * line[x]
                        + 4 * line[min(x + 1, w - 1)] + line[min(x + 2, w - 1)]
                    dst[x] = s >> shift
                }
            }
            return
        }
        if k.count == 3 && k[0] == 1 && k[1] == 2 && k[2] == 1 {
            if w > 2 {
                for x in 1..<(w - 1) {
                    dst[x] = (line[x - 1] + 2 * line[x] + line[x + 1]) >> shift
                }
                dst[0] = (3 * line[0] + line[1]) >> shift
                dst[w - 1] = (line[w - 2] + 3 * line[w - 1]) >> shift
            } else {
                for x in 0..<w {
                    dst[x] = (line[max(x - 1, 0)] + 2 * line[x] + line[min(x + 1, w - 1)]) >> shift
                }
            }
            return
        }
        for x in 0..<w { dst[x] = 0 }
        if w > 2 * r {
            let limit = w - 2 * r
            for (i, wt) in k.enumerated() {
                for idx in 0..<limit {
                    dst[r + idx] += wt * line[i + idx]
                }
            }
        }
        for x in 0..<w where x < r || x + r >= w {
            var s: Int32 = 0
            for (i, wt) in k.enumerated() {
                let xx = min(max(x + i - r, 0), w - 1)
                s += wt * line[xx]
            }
            dst[x] = s
        }
        for x in 0..<w { dst[x] >>= shift }
    }

    private static func blurHInt(_ w: Int, _ h: Int, k: [Int32], shift: Int32, fill: (Int, inout [Int32]) -> Void) -> [Int32] {
        if w == 0 || h == 0 { return [] }
        let chunkH = max(32, (h + 15) / 16)
        let numChunks = (h + chunkH - 1) / chunkH
        return [Int32](unsafeUninitializedCapacity: w * h) { dstBuf, initializedCount in
            guard let dst = dstBuf.baseAddress else { initializedCount = 0; return }
            parallelRows(numChunks, minChunk: 1) { chunk in
                let y0 = chunk * chunkH
                let y1 = min(y0 + chunkH, h)
                var line = [Int32](repeating: 0, count: w)
                for y in y0..<y1 {
                    fill(y, &line)
                    line.withUnsafeBufferPointer { lBuf in
                        blurLine(lBuf.baseAddress!, w: w, k: k, shift: shift, dst: dst.advanced(by: y * w))
                    }
                }
            }
            initializedCount = w * h
        }
    }

    @inline(__always)
    private static func blurVRow(_ tmp: UnsafePointer<Int32>, w: Int, h: Int, k: [Int32], shift: Int32, y: Int, dst: UnsafeMutablePointer<Int32>) {
        if k.count == 5 && k[0] == 1 && k[1] == 4 && k[2] == 6 && k[3] == 4 && k[4] == 1 {
            let r0 = tmp.advanced(by: max(y - 2, 0) * w)
            let r1 = tmp.advanced(by: max(y - 1, 0) * w)
            let r2 = tmp.advanced(by: y * w)
            let r3 = tmp.advanced(by: min(y + 1, h - 1) * w)
            let r4 = tmp.advanced(by: min(y + 2, h - 1) * w)
            for x in 0..<w {
                dst[x] = (r0[x] + 4 * r1[x] + 6 * r2[x] + 4 * r3[x] + r4[x]) >> shift
            }
            return
        }
        if k.count == 3 && k[0] == 1 && k[1] == 2 && k[2] == 1 {
            let r0 = tmp.advanced(by: max(y - 1, 0) * w)
            let r1 = tmp.advanced(by: y * w)
            let r2 = tmp.advanced(by: min(y + 1, h - 1) * w)
            for x in 0..<w {
                dst[x] = (r0[x] + 2 * r1[x] + r2[x]) >> shift
            }
            return
        }
        let r = k.count / 2
        for x in 0..<w { dst[x] = 0 }
        for (i, wt) in k.enumerated() {
            let yy = min(max(y + i - r, 0), h - 1)
            let row = tmp.advanced(by: yy * w)
            for x in 0..<w {
                dst[x] += wt * row[x]
            }
        }
        for x in 0..<w { dst[x] >>= shift }
    }

    private static func blurVInt(_ tmp: [Int32], w: Int, h: Int, k: [Int32], shift: Int32) -> [Int32] {
        if w == 0 || h == 0 { return [] }
        let chunkH = max(32, (h + 15) / 16)
        let numChunks = (h + chunkH - 1) / chunkH
        return [Int32](unsafeUninitializedCapacity: w * h) { dstBuf, initializedCount in
            tmp.withUnsafeBufferPointer { srcBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                parallelRows(numChunks, minChunk: 1) { chunk in
                    let y0 = chunk * chunkH
                    let y1 = min(y0 + chunkH, h)
                    for y in y0..<y1 {
                        blurVRow(src, w: w, h: h, k: k, shift: shift, y: y, dst: dst.advanced(by: y * w))
                    }
                }
            }
            initializedCount = w * h
        }
    }

    private static func blurVHist(_ tmp: [Int32], w: Int, h: Int, k: [Int32], shift: Int32) -> [UInt64] {
        var hist = [UInt64](repeating: 0, count: 256)
        if w == 0 || h == 0 { return hist }
        let chunkH = max(32, (h + 15) / 16)
        let numChunks = (h + chunkH - 1) / chunkH
        var chunkHists = [UInt64](repeating: 0, count: numChunks * 256)
        tmp.withUnsafeBufferPointer { srcBuf in
            chunkHists.withUnsafeMutableBufferPointer { chBuf in
                guard let src = srcBuf.baseAddress, let chBase = chBuf.baseAddress else { return }
                parallelRows(numChunks, minChunk: 1) { chunk in
                    let y0 = chunk * chunkH
                    let y1 = min(y0 + chunkH, h)
                    var acc = [Int32](repeating: 0, count: w)
                    let localHist = chBase.advanced(by: chunk * 256)
                    acc.withUnsafeMutableBufferPointer { aBuf in
                        guard let aPtr = aBuf.baseAddress else { return }
                        for y in y0..<y1 {
                            blurVRow(src, w: w, h: h, k: k, shift: shift, y: y, dst: aPtr)
                            for x in 0..<w {
                                let b = min(max(Int(aPtr[x]), 0), 255)
                                localHist[b] &+= 1
                            }
                        }
                    }
                }
            }
        }
        for chunk in 0..<numChunks {
            let base = chunk * 256
            for i in 0..<256 { hist[i] &+= chunkHists[base + i] }
        }
        return hist
    }

    public static func gainAndOffset(_ img: inout EbpPlanes) -> GainInfo {
        let w = img.w, h = img.h
        let n = w * h
        var hist = [[UInt64]](repeating: [UInt64](repeating: 0, count: 256), count: 3)
        for c in 0..<3 {
            let p = img.p[c]
            let tmp = blurHInt(w, h, k: k5, shift: 4) { y, line in
                let off = y * w
                for x in 0..<w { line[x] = Int32(p[off + x] >> 4) }
            }
            hist[c] = blurVHist(tmp, w: w, h: h, k: k5, shift: 4)
        }

        let nb = UInt64(Double(n) * blackPct * 0.01 + 0.5)
        let nw = UInt64(Double(n) * whitePct * 0.01 + 0.5)
        var lo = [Int32](repeating: 0, count: 3)
        var hi = [Int32](repeating: 0, count: 3)
        var valid = [Bool](repeating: false, count: 3)

        for c in 0..<3 {
            if nb > 0 {
                var acc: UInt64 = 0
                var found: Int32 = 256
                for i in 0..<256 {
                    acc += hist[c][i]
                    if acc >= nb { found = Int32(i); break }
                }
                lo[c] = found
            } else {
                lo[c] = 0
            }
            if nw > 0 {
                var acc: UInt64 = 0
                var found: Int32 = 256
                for k in 0..<256 {
                    acc += hist[c][255 - k]
                    if acc >= nw { found = Int32(k); break }
                }
                hi[c] = 255 - found
            } else {
                hi[c] = 255
            }
            valid[c] = hi[c] > lo[c]
        }

        let avgHi = (hi[0] + hi[1] + hi[2]) / 3
        var bvar2 = false
        if hi[0] <= avgHi {
            for c in 0..<3 where valid[c] {
                hi[c] = (hi[c] + avgHi) / 2
            }
        } else {
            bvar2 = true
            let h0 = hi[0]
            for c in 0..<3 where valid[c] {
                hi[c] = ((hi[c] + h0) / 2 + 255) / 2
            }
        }
        let tVal = ((lo[0] + lo[2]) >> 1) & 0xFF
        if tVal < lo[1] && valid[1] {
            lo[1] = tVal
        }

        let r: [Int32] = (0..<3).map { c in hi[c] <= lo[c] ? 0 : (hi[c] - lo[c]) }
        let tot = r[0] + r[1] + r[2]
        let gainAvg = tot > 0 ? (3.0 * 255.0 / Double(tot)) : 1.0
        let minr = r.min()!
        let r2: [Int32]
        if minr < 128 {
            if minr <= 0 {
                r2 = [0, 0, 0]
            } else {
                r2 = (0..<3).map { c in min((r[c] * 128 + (minr >> 1)) / minr, 255) }
            }
        } else {
            r2 = r
        }

        let s: [Double] = (0..<3).map { c in r2[c] > 0 ? 255.0 / Double(r2[c]) : 1.0 }
        let off: [Int32] = (0..<3).map { c in r2[c] > 0 ? lo[c] : 0 }
        let lut8: [[Int32]] = (0..<3).map { c in
            (0..<256).map { v in
                let y = Int32(floor((Double(Int32(v) - off[c]) * s[c]) + 0.5))
                return min(max(y, 0), 255)
            }
        }

        var h2 = [UInt64](repeating: 0, count: 256)
        for i in 0..<n {
            let m = lut8[0][Int(img.p[0][i] >> 4)] + lut8[1][Int(img.p[1][i] >> 4)] + lut8[2][Int(img.p[2][i] >> 4)]
            h2[Int((3 + 2 * m) / 6)] += 1
        }

        let cnt2 = UInt64(Double(n) * shPct * 0.03 + 0.5)
        var b = 3
        var acc = h2[2] + h2[3] + h2[4]
        while acc < cnt2 && b < 255 {
            b += 1
            if b < 255 {
                acc = h2[b - 1] + h2[b] + h2[b + 1]
            }
        }
        let lo2 = Int32(b)
        let cnt2h = bvar2 ? cnt2 / 2 : cnt2
        var u = 0xFC
        acc = h2[0xFB] + h2[0xFC] + h2[0xFD]
        while acc < cnt2h && u > 3 {
            u -= 1
            acc = h2[u - 1] + h2[u] + h2[u + 1]
        }
        let hi2 = Int32(u)

        var k1 = 1.0
        var knee: [Double]?
        var luts = [[UInt16]](repeating: [], count: 3)
        let stage1Only = (lo2 <= shadowThr && highlightThr <= hi2) || (Double(hi2) < Double(lo2) + 63.75)
        if stage1Only {
            for c in 0..<3 {
                luts[c] = (0...maxV).map { x in
                    let v = floor((Double(x) - Double(off[c] << 4)) * s[c])
                    return UInt16(min(max(v, 0.0), Double(maxV)))
                }
            }
        } else {
            let tgtLo = lo2 > shadowThr ? (lo2 * 2 / 3) : lo2
            let tgtHi = bvar2 ? ((hi2 * 3 + 255) >> 2) : ((hi2 + 255) / 2)
            let l2 = Double(lo2 << 4), h2f = Double(hi2 << 4)
            let tl = Double(tgtLo << 4), th = Double(tgtHi << 4)
            k1 = h2f > l2 ? (th - tl) / (h2f - l2) : 1.0
            let top = 4080.0
            let k2 = top > h2f ? (top - th) / (top - h2f) : 1.0
            knee = [l2, h2f, tl, th, k1, k2]

            let l2s = Double(lo2), h2s = Double(hi2), tls = Double(tgtLo), ths = Double(tgtHi)
            let k2s = 255.0 > h2s ? (255.0 - ths) / (255.0 - h2s) : 1.0
            for c in 0..<3 {
                luts[c] = (0...maxV).map { x in
                    let y1 = (Double(x) / 16.0 - Double(off[c])) * s[c]
                    let y: Double
                    if y1 < l2s {
                        y = y1 * (l2s != 0.0 ? tls / l2s : 1.0)
                    } else if y1 <= h2s {
                        y = tls + (y1 - l2s) * k1
                    } else {
                        y = ths + (y1 - h2s) * k2s
                    }
                    let q = UInt16(min(max(floor(y + 0.5), 0.0), 255.0))
                    return q << 4
                }
            }
        }

        for c in 0..<3 {
            let finalLut: [UInt16] = luts[c].map { UInt16(min((UInt32($0) + 8) >> 4, 255) << 4) }
            img.p[c].withUnsafeMutableBufferPointer { buf in
                parallelRows(h) { y in
                    let offRow = y * w
                    for x in 0..<w {
                        buf[offRow + x] = finalLut[min(Int(buf[offRow + x]), maxV)]
                    }
                }
            }
        }
        return GainInfo(lo: lo, hi: hi, lo2: lo2, hi2: hi2, k1: k1, p: k1 * gainAvg, off: off, s: s, knee: knee)
    }

    public static func estimateGamma(_ img: EbpPlanes) -> GammaEstimate {
        let w = img.w, h = img.h, n = w * h
        let tLo = ceil(meanLoPct * 2.56)
        let tHi = ceil(meanHiPct * 2.56)

        let tmp = blurHInt(w, h, k: k5, shift: 4) { y, line in
            let off = y * w
            for x in 0..<w {
                let i = off + x
                let l8 = (Int32(img.p[0][i] >> 4) + Int32(img.p[1][i] >> 4) + Int32(img.p[2][i] >> 4) + 1) / 3
                line[x] = l8 << 7
            }
        }
        let b5 = blurVInt(tmp, w: w, h: h, k: k5, shift: 4)

        var hist = [Int64](repeating: 0, count: 256)
        for i in 0..<n {
            let bin = min(max(Int((b5[i] + 64) >> 7), 0), 255)
            hist[bin] += 1
        }

        var i = 0, seen = 0, cntLo: Int64 = 0, sumLo: Int64 = 0
        while i < 255 && seen < 2 {
            if hist[i] > 0 {
                cntLo += hist[i]
                seen += 1
                sumLo += hist[i] * Int64(i)
            }
            i += 1
        }
        let loEnd = Int64(i)

        var j: Int64 = 255, seenHi = 0, cntHi: Int64 = 0, sumHi: Int64 = 0
        while j >= 0 && seenHi < 2 {
            if hist[Int(j)] > 0 {
                cntHi += hist[Int(j)]
                seenHi += 1
                sumHi += hist[Int(j)] * j
            }
            j -= 1
        }

        let inner = Int64(n) - cntHi - cntLo
        let half = Int64(ceil(Double(inner) * 0.5))
        var est = GammaEstimate(gamma: 1.0, mean: 0.0, median: 0)
        if half >= 1 && Double(j - (loEnd - 1) - 1) > 63.75 {
            var cum: Int64 = 0
            var k = 0
            while cum - cntLo < half && k < 256 {
                cum += hist[k]
                k += 1
            }
            let med = Int32(k - 1)
            var tot: Int64 = 0
            for idx in 0..<256 { tot += hist[idx] * Int64(idx) }
            let mean = Double(tot - sumLo - sumHi) / Double(max(inner, 1))

            var g1 = 1.0
            if mean >= tLo {
                let tmp3 = blurHInt(w, h, k: k3, shift: 2) { y, line in
                    let off = y * w
                    for x in 0..<w { line[x] = b5[off + x] }
                }
                let b35 = blurVInt(tmp3, w: w, h: h, k: k3, shift: 2)
                var ss: UInt64 = 0
                for idx in 0..<n {
                    let d = Int64(b35[idx]) - Int64(b5[idx])
                    ss += UInt64(d * d)
                }
                let sig = sqrt(Double(ss) / Double(max(n, 2) - 1))
                let thr = Int32(sig * edgeThr + 0.5)
                var sum: UInt64 = 0, cnt: UInt64 = 0
                for idx in 0..<n where abs(b35[idx] - b5[idx]) > thr {
                    sum += UInt64((b5[idx] + 64) >> 7)
                    cnt += 1
                }
                if cnt > 0 {
                    let e = Double(sum) / Double(cnt) / 255.0
                    let le = log(e)
                    if le != 0.0 {
                        g1 = log((meanHiPct * 0.01 + e) * 0.5) / le
                    }
                }
            }

            let g2: Double? = mean < tHi
                ? log(((Double(med) * 3.0 + tHi) * mean / (Double(med) * 3.0 + mean)) / 255.0) / log(mean / 255.0)
                : nil
            let g: Double
            if let g2 = g2 {
                if mean <= tLo { g = g2 } else { g = ((mean - tLo) * g1 + (tHi - mean) * g2) / (tHi - tLo) }
            } else {
                g = g1
            }
            est = GammaEstimate(gamma: min(max(g, gLo), gHi), mean: mean, median: med)
        }
        return est
    }

    public static func gammaCorrection(_ img: inout EbpPlanes, p: Double, mode: EbpGamma) -> Double {
        let g: Double
        switch mode {
        case .fixed(let v): g = v
        case .auto(let cap): g = min(estimateGamma(img).gamma, cap)
        }
        let m8 = 255
        let lut8: [Int32] = (0...m8).map { i in
            let v = Int32(floor(Double(m8) * pow(Double(i) / Double(m8), g) + 0.5))
            return min(max(v, 0), Int32(m8))
        }
        let gain8: [Int32] = (0...m8).map { (i: Int) -> Int32 in
            let t: Double = Double(i) / (Double(m8) * p)
            var slope: Double = pow(t, g - 1.0) * pow(p, g) * g
            if !slope.isFinite { slope = 1.0 }
            let scaled: Double = ((slope - 1.0) * citras + 1.0) * (1.0 / p)
            return Int32(floor(scaled * 4096.0 + 0.5))
        }
        @inline(__always)
        func gammaCh(_ v8: Int32, _ l: Int32, _ ln: Int32, _ gk: Int32) -> UInt16 {
            let delta: Int32 = ((v8 - l) * gk) / 4096
            let clamped: Int32 = min(max(ln + delta, 0), 255)
            return UInt16(clamped) << 4
        }

        let h = img.h, w = img.w
        var p0 = img.p[0], p1 = img.p[1], p2 = img.p[2]
        img.p = [[], [], []]
        p0.withUnsafeMutableBufferPointer { (b0: inout UnsafeMutableBufferPointer<UInt16>) in
            p1.withUnsafeMutableBufferPointer { (b1: inout UnsafeMutableBufferPointer<UInt16>) in
                p2.withUnsafeMutableBufferPointer { (b2: inout UnsafeMutableBufferPointer<UInt16>) in
                    parallelRows(h) { y in
                        let off = y * w
                        for x in 0..<w {
                            let i = off + x
                            let r8 = Int32(b0[i] >> 4)
                            let g8 = Int32(b1[i] >> 4)
                            let b8 = Int32(b2[i] >> 4)
                            let l: Int32 = (r8 + g8 + b8 + 1) / 3
                            let ln: Int32 = lut8[Int(l)]
                            let gk: Int32 = gain8[Int(l)]
                            b0[i] = gammaCh(r8, l, ln, gk)
                            b1[i] = gammaCh(g8, l, ln, gk)
                            b2[i] = gammaCh(b8, l, ln, gk)
                        }
                    }
                }
            }
        }
        img.p = [p0, p1, p2]
        return g
    }

    private static func convSepV(_ src: [Int32], w: Int, h: Int, co: [Int32], cv: [Int32], norm: (Int32) -> Int32) -> [Int32] {
        let l = (co.count - 1) / 2
        var tmp = [Int32](repeating: 0, count: w * h)
        tmp.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let rOff = y * w
                for x in 0..<w {
                    var acc: Int32 = 0
                    for (i, c) in co.enumerated() {
                        let xx = min(max(x + i - l, 0), w - 1)
                        acc += c * src[rOff + xx]
                    }
                    dst[rOff + x] = norm(acc)
                }
            }
        }
        var out = [Int32](repeating: 0, count: w * h)
        out.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let rOff = y * w
                for x in 0..<w {
                    var acc: Int32 = 0
                    for (i, c) in cv.enumerated() {
                        let yy = min(max(y + i - l, 0), h - 1)
                        acc += c * tmp[yy * w + x]
                    }
                    dst[rOff + x] = norm(acc)
                }
            }
        }
        return out
    }

    private static func binomRow(_ k: Int) -> [Int32] {
        var r: [Int32] = [1]
        if k <= 1 { return r }
        for _ in 1..<k {
            var n = [Int32](repeating: 1, count: r.count + 1)
            for i in 1..<r.count { n[i] = r[i - 1] + r[i] }
            r = n
        }
        return r
    }

    private static func blurBpTrunc(_ src: [Int32], w: Int, h: Int) -> [Int32] {
        var o = [Int32](repeating: 0, count: w * h)
        o.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let ya = max(0, y - 1), yb = min(h - 1, y + 1)
                let rOff = y * w
                for x in 0..<w {
                    let xa = max(0, x - 1), xb = min(w - 1, x + 1)
                    let s = src[ya * w + xa] + src[ya * w + x] + src[ya * w + xb]
                        + src[y * w + xa] + src[y * w + xb]
                        + src[yb * w + xa] + src[yb * w + x] + src[yb * w + xb]
                    dst[rOff + x] = (s + 8 * src[rOff + x]) >> 4
                }
            }
        }
        return o
    }

    public static func noiseLevelOfDiff(_ d: [Int32], w: Int, h: Int) -> Float {
        if w < 3 || h < 3 || (w - 2) * (h - 2) < 2 { return 0.0 }
        var sum: Int64 = 0
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let nb = d[i - w - 1] + d[i - w] + d[i - w + 1]
                    + d[i - 1] + d[i + 1]
                    + d[i + w - 1] + d[i + w] + d[i + w + 1]
                let v = 8 * d[i] - nb
                sum += Int64((v * v + 32) >> 6)
            }
        }
        return Float(Double(sum) / (Double((w - 2) * (h - 2)) * 64.0 - 64.0))
    }

    public static func noiseFilter(_ img: inout EbpPlanes) {
        let w = img.w, h = img.h
        if w < 3 || h < 3 { return }
        let n = w * h
        let raw: [[Int32]] = (0..<3).map { c in img.p[c].map { min(Int32($0 >> 4), 255) } }
        let diff = (0..<n).map { raw[0][$0] - raw[2][$0] }
        let nv = Double(noiseLevelOfDiff(diff, w: w, h: h))
        let xThr = min(Int32(20.0 * nv + 0.5), 10)
        let m = Int32(10.0 * nv + 0.5)
        let a = min(0.4 + 2.0 * nv, 1.5)
        let b = min(0.2 + 2.0 * nv, 1.0)

        var y: [Int32] = (0..<n).map { (i: Int) -> Int32 in
            let sum: Int32 = raw[0][i] + raw[1][i] + raw[2][i]
            return sum / 3
        }
        let c1: [Int32] = (0..<n).map { (i: Int) -> Int32 in
            let diff: Int32 = 2 * raw[1][i] - raw[2][i] - raw[0][i]
            return (diff / 4 + 128) & 255
        }
        let c2: [Int32] = (0..<n).map { (i: Int) -> Int32 in
            let diff: Int32 = raw[2][i] - raw[0][i]
            return (diff / 2 + 128) & 255
        }
        if nv > 0.25 {
            y = blurBpTrunc(y, w: w, h: h)
        }
        let lp3 = convSepV(y, w: w, h: h, co: [1, 3, 1], cv: [1, 2, 2]) { $0 / 5 }
        let lp5 = convSepV(y, w: w, h: h, co: [1, 4, 6, 4, 1], cv: [1, 4, 6, 4, 1]) { $0 >> 4 }
        func nfTable(_ x: Int32, _ gain: Double) -> [Int32] {
            (0..<256).map { k in
                let d = Int32(k) - 128
                let v = d >= x ? d - x : (d < -x ? d + x : 0)
                return v == 0 ? 0 : Int32(Double(v) * gain + 0.5)
            }
        }
        let ta = nfTable(xThr, a), tb = nfTable(xThr, b)
        for i in 0..<n {
            let h3 = (y[i] - lp3[i] + 128) & 255
            let h5 = (y[i] - lp5[i] + 128) & 255
            y[i] = min(max(y[i] + ta[Int(h3)] + tb[Int(h5)], 0), 255)
        }

        func smooth(_ src: [Int32]) -> [Int32] {
            let p = blurBpTrunc(src, w: w, h: h)
            switch m {
            case ...2:
                return convSepV(p, w: w, h: h, co: [1, 3, 1], cv: [1, 3, 1]) { $0 / 5 }
            case 3:
                let k = binomRow(3)
                return convSepV(p, w: w, h: h, co: k, cv: k) { $0 >> 2 }
            case 4, 5:
                let k = binomRow(5)
                return convSepV(p, w: w, h: h, co: k, cv: k) { $0 >> 4 }
            default:
                let k = binomRow(9)
                return convSepV(p, w: w, h: h, co: k, cv: k) { $0 >> 8 }
            }
        }
        let sc1 = smooth(c1), sc2 = smooth(c2)
        var p0 = img.p[0], p1 = img.p[1], p2 = img.p[2]
        img.p = [[], [], []]
        p0.withUnsafeMutableBufferPointer { b0 in
            p1.withUnsafeMutableBufferPointer { b1 in
                p2.withUnsafeMutableBufferPointer { b2 in
                    parallelRows(h) { ry in
                        let off = ry * w
                        for rx in 0..<w {
                            let i = off + rx
                            let u = sc1[i] - 128
                            let v = sc2[i] - 128
                            let t = (u * 4 + 3) / 6
                            b0[i] = UInt16(min(max(y[i] - t - v, 0), 255)) << 4
                            b1[i] = UInt16(min(max(y[i] + (u * 8 + 3) / 6, 0), 255)) << 4
                            b2[i] = UInt16(min(max(y[i] - t + v, 0), 255)) << 4
                        }
                    }
                }
            }
        }
        img.p = [p0, p1, p2]
    }

    public static func blackPrint(_ img: inout EbpPlanes) {
        let w = img.w, h = img.h
        if w < 2 || h < 2 { return }
        let raw: [[Int32]] = (0..<3).map { c in img.p[c].map { min((Int32($0) + 8) >> 4, 255) } }
        var totalSum: Int64 = 0
        for c in 0..<3 {
            for v in raw[c] { totalSum += Int64(v) }
        }
        let m = Double(totalSum) / Double(3 * w * h)
        let lt = Double(min(max(Int32(m * bpLuma + 0.5), 1), Int32(bpLumaMax)))
        let ct = Double(min(max(Int32(m * bpChroma + 0.5), 1), Int32(bpChromaMax)))
        let lut1: [Int32] = (0..<256).map { v in
            min(max(Int32(floor((lt - Double(v)) * 4096.0 / (lt * bpRatio) + 0.5)), 0), 4096)
        }
        let n2 = Int(255.0 * 1.5) + 1
        let lut2: [Int32] = (0..<n2).map { v in
            min(max(Int32(floor((ct - Double(v)) * 4096.0 / (ct * bpRatio) + 0.5)), 0), 4096)
        }
        let blur: [[Int32]] = (0..<3).map { c in
            let p = raw[c]
            var o = [Int32](repeating: 0, count: w * h)
            o.withUnsafeMutableBufferPointer { dst in
                parallelRows(h) { y in
                    let ya = max(0, y - 1), yb = min(h - 1, y + 1)
                    let off = y * w
                    for x in 0..<w {
                        let xa = max(0, x - 1), xb = min(w - 1, x + 1)
                        let s = p[ya * w + xa] + p[ya * w + x] + p[ya * w + xb]
                            + p[y * w + xa] + p[y * w + xb]
                            + p[yb * w + xa] + p[yb * w + x] + p[yb * w + xb]
                        dst[off + x] = (s + 8 * p[off + x] + 8) >> 4
                    }
                }
            }
            return o
        }

        @inline(__always)
        func blendCh(_ rawVal: Int32, _ blurVal: Int32, _ invWgt: Int32, _ s2: Int32, _ i13: Int32) -> UInt16 {
            let t0: Int32 = (rawVal * invWgt + 0x800) >> 12
            let t1: Int32 = (blurVal * i13 + 0x800) >> 12
            let clamped: Int32 = min(max(t0 + s2 + t1, 0), 255)
            return UInt16(clamped) << 4
        }

        let raw0 = raw[0], raw1 = raw[1], raw2 = raw[2]
        let blur0 = blur[0], blur1 = blur[1], blur2 = blur[2]
        var p0 = img.p[0], p1 = img.p[1], p2 = img.p[2]
        img.p = [[], [], []]
        p0.withUnsafeMutableBufferPointer { (b0: inout UnsafeMutableBufferPointer<UInt16>) in
            p1.withUnsafeMutableBufferPointer { (b1: inout UnsafeMutableBufferPointer<UInt16>) in
                p2.withUnsafeMutableBufferPointer { (b2: inout UnsafeMutableBufferPointer<UInt16>) in
                    parallelRows(h) { y in
                        let off = y * w
                        for x in 0..<w {
                            let i = off + x
                            let l: Int32 = (blur0[i] + blur1[i] + blur2[i]) / 3
                            let wgt: Int32 = lut1[min(max(Int(l), 0), 255)]
                            if wgt == 0 { continue }
                            let invWgt: Int32 = 4096 - wgt
                            let e: Int32 = abs(l - raw0[i]) + abs(l - raw1[i]) + abs(l - raw2[i])
                            let q: Int32 = lut2[min(Int(e), n2 - 1)]
                            let i13: Int32 = ((4096 - q) * wgt + 0x800) >> 12
                            let qShift: Int32 = (q * l + 0x800) >> 12
                            let s2: Int32 = (qShift * wgt + 0x800) >> 12
                            b0[i] = blendCh(raw0[i], blur0[i], invWgt, s2, i13)
                            b1[i] = blendCh(raw1[i], blur1[i], invWgt, s2, i13)
                            b2[i] = blendCh(raw2[i], blur2[i], invWgt, s2, i13)
                        }
                    }
                }
            }
        }
        img.p = [p0, p1, p2]
    }

    public static func enhancedBlackPrinting(_ img: inout EbpPlanes, gamma: EbpGamma) -> (GainInfo, Double) {
        let gi = gainAndOffset(&img)
        let g = gammaCorrection(&img, p: gi.p, mode: gamma)
        noiseFilter(&img)
        blackPrint(&img)
        return (gi, g)
    }

    private static func hqGainGammaNoise(_ q8: inout EbpPlanes, gamma: EbpGamma) -> (GainInfo, Double, Double) {
        let gain = gainAndOffset(&q8)
        let g = gammaCorrection(&q8, p: gain.p, mode: gamma)
        let w = q8.w, h = q8.h
        let nv: Double
        if w >= 3 && h >= 3 {
            let n = w * h
            var d = [Int32](repeating: 0, count: n)
            for i in 0..<n {
                d[i] = min(Int32(q8.p[0][i] >> 4), 255) - min(Int32(q8.p[2][i] >> 4), 255)
            }
            nv = Double(noiseLevelOfDiff(d, w: w, h: h))
        } else {
            nv = 0.0
        }
        return (gain, g, nv)
    }

    private static func mean8(_ q8: EbpPlanes) -> Double {
        var tot: Int64 = 0
        for p in q8.p {
            for v in p { tot += Int64(min((Int32(v) + 8) >> 4, 255)) }
        }
        return Double(tot) / Double(max(3 * q8.w * q8.h, 1))
    }

    public static func hqParams(_ q8: inout EbpPlanes, gamma: EbpGamma) -> HqParams {
        let (gain, g, nv) = hqGainGammaNoise(&q8, gamma: gamma)
        noiseFilter(&q8)
        return HqParams(gain: gain, gamma: g, nv: nv, bpMean: mean8(q8))
    }

    public static func hqParamsFast(_ q8: inout EbpPlanes, gamma: EbpGamma) -> HqParams {
        let (gain, g, nv) = hqGainGammaNoise(&q8, gamma: gamma)
        return HqParams(gain: gain, gamma: g, nv: nv, bpMean: mean8(q8))
    }

    private static func convSepF(_ src: [Float], w: Int, h: Int, co: [Float]) -> [Float] {
        let l = (co.count - 1) / 2
        let norm = 1.0 / co.reduce(0, +)
        let kNorm = co.map { $0 * norm }
        let kn = kNorm.count
        let tmp = [Float](unsafeUninitializedCapacity: w * h) { dstBuf, initializedCount in
            src.withUnsafeBufferPointer { srcBuf in
                kNorm.withUnsafeBufferPointer { kBuf in
                    guard let sPtr = srcBuf.baseAddress, let kPtr = kBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let off = y * w
                        let sRow = sPtr.advanced(by: off)
                        let dRow = dst.advanced(by: off)
                        if w > 2 * l {
                            for x in 0..<l {
                                var a: Float = 0
                                for i in 0..<kn { a += kPtr[i] * sRow[min(max(x + i - l, 0), w - 1)] }
                                dRow[x] = a
                            }
                            for x in l..<(w - l) {
                                var a: Float = 0
                                let base = x - l
                                for i in 0..<kn { a += kPtr[i] * sRow[base + i] }
                                dRow[x] = a
                            }
                            for x in (w - l)..<w {
                                var a: Float = 0
                                for i in 0..<kn { a += kPtr[i] * sRow[min(max(x + i - l, 0), w - 1)] }
                                dRow[x] = a
                            }
                        } else {
                            for x in 0..<w {
                                var a: Float = 0
                                for i in 0..<kn { a += kPtr[i] * sRow[min(max(x + i - l, 0), w - 1)] }
                                dRow[x] = a
                            }
                        }
                    }
                }
            }
            initializedCount = w * h
        }
        return [Float](unsafeUninitializedCapacity: w * h) { dstBuf, initializedCount in
            tmp.withUnsafeBufferPointer { tmpBuf in
                kNorm.withUnsafeBufferPointer { kBuf in
                    guard let tPtr = tmpBuf.baseAddress, let kPtr = kBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let dRow = dst.advanced(by: y * w)
                        let c0 = kPtr[0]
                        let r0 = tPtr.advanced(by: min(max(y - l, 0), h - 1) * w)
                        for x in 0..<w { dRow[x] = c0 * r0[x] }
                        for i in 1..<kn {
                            let ci = kPtr[i]
                            let ri = tPtr.advanced(by: min(max(y + i - l, 0), h - 1) * w)
                            for x in 0..<w { dRow[x] += ci * ri[x] }
                        }
                    }
                }
            }
            initializedCount = w * h
        }
    }

    private static func blurBpF(_ src: [Float], w: Int, h: Int) -> [Float] {
        return [Float](unsafeUninitializedCapacity: w * h) { dstBuf, initializedCount in
            src.withUnsafeBufferPointer { srcBuf in
                guard let sPtr = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                let inv16: Float = 1.0 / 16.0
                parallelRows(h) { y in
                    let rA = sPtr.advanced(by: max(0, y - 1) * w)
                    let rM = sPtr.advanced(by: y * w)
                    let rB = sPtr.advanced(by: min(h - 1, y + 1) * w)
                    let dRow = dst.advanced(by: y * w)
                    if w > 2 {
                        do {
                            let s = rA[0] + rA[0] + rA[1] + rM[0] + rM[1] + rB[0] + rB[0] + rB[1]
                            dRow[0] = (s + 8.0 * rM[0]) * inv16
                        }
                        for x in 1..<(w - 1) {
                            let s = rA[x - 1] + rA[x] + rA[x + 1]
                                + rM[x - 1] + rM[x + 1]
                                + rB[x - 1] + rB[x] + rB[x + 1]
                            dRow[x] = (s + 8.0 * rM[x]) * inv16
                        }
                        do {
                            let x = w - 1
                            let s = rA[x - 1] + rA[x] + rA[x] + rM[x - 1] + rM[x] + rB[x - 1] + rB[x] + rB[x]
                            dRow[x] = (s + 8.0 * rM[x]) * inv16
                        }
                    } else {
                        for x in 0..<w {
                            let xa = max(0, x - 1), xb = min(w - 1, x + 1)
                            let s = rA[xa] + rA[x] + rA[xb] + rM[xa] + rM[xb] + rB[xa] + rB[x] + rB[xb]
                            dRow[x] = (s + 8.0 * rM[x]) * inv16
                        }
                    }
                }
            }
            initializedCount = w * h
        }
    }

    public static func hqApply(_ f: inout EbpFPlanes, params p: HqParams, opts: HqOptions = HqOptions()) {
        let w = f.w, h = f.h
        if w == 0 || h == 0 { return }
        let n = w * h

        // 1+2. Fused Gain, Offset, and Gamma (Metal on large frames, single parallel CPU pass otherwise)
        let useGpu = n >= 500_000 && (MetalEngine.shared?.applyEbpGainGamma(f: &f, params: p, lossModel: opts.lossModel) ?? false)
        if !useGpu {
        let hasKnee = p.gain.knee != nil
        let l2 = p.gain.knee?[0] ?? 0
        let h2 = p.gain.knee?[1] ?? 0
        let tl = p.gain.knee?[2] ?? 0
        let th = p.gain.knee?[3] ?? 0
        let k1 = p.gain.knee?[4] ?? 1
        let k2 = p.gain.knee?[5] ?? 1
        let kLo = l2 != 0.0 ? tl / l2 : 1.0
        let off0 = Double(p.gain.off[0]), s0 = p.gain.s[0]
        let off1 = Double(p.gain.off[1]), s1 = p.gain.s[1]
        let off2 = Double(p.gain.off[2]), s2 = p.gain.s[2]

        @inline(__always)
        func applyGainOffset(_ v: Float, off: Double, s: Double) -> Float {
            if hasKnee {
                let y1 = (Double(v) - off) * s * 16.0
                let y: Double
                if y1 < l2 {
                    y = y1 * kLo
                } else if y1 <= h2 {
                    y = tl + (y1 - l2) * k1
                } else {
                    y = th + (y1 - h2) * k2
                }
                return Float(min(max(y * 0.0625, 0.0), 255.0))
            } else {
                let y1 = (Double(v) - off) * s
                return Float(min(max(y1, 0.0), 255.0))
            }
        }

        let pv = p.gain.p
        let g = p.gamma
        let shrink = opts.lossModel
        let lutN = 4096
        let pvPowG = pow(pv, g)
        let inv255Pv = 1.0 / (255.0 * pv)
        let invLutMax = 1.0 / Double(lutN - 1)
        var lnLut = [Float](repeating: 0, count: lutN)
        var gkLut = [Float](repeating: 0, count: lutN)
        for k in 0..<lutN {
            let t = Double(k) * invLutMax
            let l = t * 255.0
            lnLut[k] = Float(255.0 * pow(t, g))
            var slope = pow(max(l, 1.0) * inv255Pv, g - 1.0) * pvPowG * g
            if !slope.isFinite { slope = 1.0 }
            gkLut[k] = Float(((slope - 1.0) * citras + 1.0) / pv)
        }
        let lutScale = Float(lutN - 1) / 255.0
        var gp0 = f.p[0], gp1 = f.p[1], gp2 = f.p[2]
        f.p = [[], [], []]
        lnLut.withUnsafeBufferPointer { lnBuf in
            gkLut.withUnsafeBufferPointer { gkBuf in
                gp0.withUnsafeMutableBufferPointer { b0 in
                    gp1.withUnsafeMutableBufferPointer { b1 in
                        gp2.withUnsafeMutableBufferPointer { b2 in
                            guard let lnPtr = lnBuf.baseAddress, let gkPtr = gkBuf.baseAddress,
                                  let p0 = b0.baseAddress, let p1 = b1.baseAddress, let p2 = b2.baseAddress else { return }
                            parallelRows(h) { rowY in
                                let off = rowY * w
                                for x in 0..<w {
                                    let i = off + x
                                    let r = applyGainOffset(p0[i], off: off0, s: s0)
                                    let gg = applyGainOffset(p1[i], off: off1, s: s1)
                                    let b = applyGainOffset(p2[i], off: off2, s: s2)
                                    let l = min(max((r + gg + b) * (1.0 / 3.0), 0.0), 255.0)
                                    let pos = l * lutScale
                                    let idx = min(Int(pos), lutN - 2)
                                    let frac = pos - Float(idx)
                                    let ln = lnPtr[idx] + frac * (lnPtr[idx + 1] - lnPtr[idx])
                                    let gk = gkPtr[idx] + frac * (gkPtr[idx + 1] - gkPtr[idx])
                                    var ch0 = (r - l) * gk, ch1 = (gg - l) * gk, ch2 = (b - l) * gk
                                    if shrink {
                                        ch0 -= 0.5 * min(max(ch0, -1.0), 1.0)
                                        ch1 -= 0.5 * min(max(ch1, -1.0), 1.0)
                                        ch2 -= 0.5 * min(max(ch2, -1.0), 1.0)
                                    }
                                    p0[i] = min(max(ln + ch0, 0.0), 255.0)
                                    p1[i] = min(max(ln + ch1, 0.0), 255.0)
                                    p2[i] = min(max(ln + ch2, 0.0), 255.0)
                                }
                            }
                        }
                    }
                }
            }
        }
        f.p = [gp0, gp1, gp2]
        }

        // 3. Noise Filter
        if opts.noiseFilter && w >= 3 && h >= 3 {
            let nv = p.nv
            let xThr = Float(min(Int32(20.0 * nv + 0.5), 10))
            let m = Int32(10.0 * nv + 0.5)
            let a = Float(min(0.4 + 2.0 * nv, 1.5))
            let b = Float(min(0.2 + 2.0 * nv, 1.0))
            let lossModel = opts.lossModel
            var y = [Float](unsafeUninitializedCapacity: n) { _, count in count = n }
            var c1: [Float]? = [Float](unsafeUninitializedCapacity: n) { _, count in count = n }
            var c2: [Float]? = [Float](unsafeUninitializedCapacity: n) { _, count in count = n }
            f.p[0].withUnsafeBufferPointer { rBuf in
                f.p[1].withUnsafeBufferPointer { gBuf in
                    f.p[2].withUnsafeBufferPointer { bBuf in
                        y.withUnsafeMutableBufferPointer { yBuf in
                            c1!.withUnsafeMutableBufferPointer { c1Buf in
                                c2!.withUnsafeMutableBufferPointer { c2Buf in
                                    guard let rp = rBuf.baseAddress, let gp = gBuf.baseAddress, let bp = bBuf.baseAddress,
                                          let yp = yBuf.baseAddress, let c1p = c1Buf.baseAddress, let c2p = c2Buf.baseAddress else { return }
                                    parallelRows(h) { rowY in
                                        let off = rowY * w
                                        for x in 0..<w {
                                            let i = off + x
                                            let rv = rp[i], gv = gp[i], bv = bp[i]
                                            yp[i] = (rv + gv + bv) * (1.0 / 3.0)
                                            var v1 = (2.0 * gv - bv - rv) * 0.25
                                            var v2 = (bv - rv) * 0.5
                                            if lossModel {
                                                v1 -= min(max(v1, -1.0), 1.0) * 0.375
                                                v2 -= min(max(v2, -1.0), 1.0) * 0.25
                                            }
                                            c1p[i] = v1
                                            c2p[i] = v2
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            if nv > 0.25 { y = blurBpF(y, w: w, h: h) }
            do {
                let lp3 = convSepF(y, w: w, h: h, co: [1, 3, 1])
                let lp5 = convSepF(y, w: w, h: h, co: [1, 4, 6, 4, 1])
                @inline(__always) func core(_ d: Float) -> Float {
                    d >= xThr ? d - xThr : (d < -xThr ? d + xThr : 0)
                }
                y.withUnsafeMutableBufferPointer { yBuf in
                    lp3.withUnsafeBufferPointer { l3Buf in
                        lp5.withUnsafeBufferPointer { l5Buf in
                            guard let yp = yBuf.baseAddress, let l3p = l3Buf.baseAddress, let l5p = l5Buf.baseAddress else { return }
                            parallelRows(h) { rowY in
                                let off = rowY * w
                                for x in 0..<w {
                                    let i = off + x
                                    let yv = yp[i]
                                    yp[i] = min(max(yv + core(yv - l3p[i]) * a + core(yv - l5p[i]) * b, 0), 255)
                                }
                            }
                        }
                    }
                }
            }
            func sm(_ src: [Float]) -> [Float] {
                let bp = blurBpF(src, w: w, h: h)
                let co: [Float]
                switch m {
                case ...2: co = [1, 3, 1]
                case 3: co = binomRow(3).map(Float.init)
                case 4, 5: co = binomRow(5).map(Float.init)
                default: co = binomRow(9).map(Float.init)
                }
                return convSepF(bp, w: w, h: h, co: co)
            }
            let u = sm(c1!), v = sm(c2!)
            var tw: [Float]
            do {
                let diff = [Float](unsafeUninitializedCapacity: n) { dBuf, initializedCount in
                    c1!.withUnsafeBufferPointer { c1B in
                        c2!.withUnsafeBufferPointer { c2B in
                            u.withUnsafeBufferPointer { uB in
                                v.withUnsafeBufferPointer { vB in
                                    guard let c1p = c1B.baseAddress, let c2p = c2B.baseAddress,
                                          let up = uB.baseAddress, let vp = vB.baseAddress,
                                          let dp = dBuf.baseAddress else { return }
                                    parallelRows(h) { rowY in
                                        let off = rowY * w
                                        for x in 0..<w {
                                            let i = off + x
                                            dp[i] = abs(c1p[i] - up[i]) + abs(c2p[i] - vp[i])
                                        }
                                    }
                                }
                            }
                        }
                    }
                    initializedCount = n
                }
                c1 = nil
                c2 = nil
                tw = blurBpF(diff, w: w, h: h)
            }
            tw.withUnsafeMutableBufferPointer { twB in
                guard let twp = twB.baseAddress else { return }
                let inv075: Float = 1.0 / 0.75
                parallelRows(h) { rowY in
                    let off = rowY * w
                    for x in 0..<w {
                        let i = off + x
                        twp[i] = min(max(twp[i] * inv075, 0.0), 1.0)
                    }
                }
            }
            let wt = Float(min(nv / 0.1, 1.0))
            let kLoss: Float
            switch m {
            case ...2: kLoss = 0.4
            case 3: kLoss = 3.0 / 8.0
            case 4, 5: kLoss = 15.0 / 32.0
            default: kLoss = 255.0 / 512.0
            }
            let yFlat = lossModel ? wt / 3.0 : 0.0
            let yBlur = lossModel ? (wt * (nv > 0.25 ? Float(15.0 / 32.0) : 0.0)) : 0.0
            let uvBlur = lossModel ? wt * (Float(15.0 / 32.0) + 2.0 * kLoss) : 0.0
            var np0 = f.p[0], np1 = f.p[1], np2 = f.p[2]
            f.p = [[], [], []]
            y.withUnsafeBufferPointer { yB in
                u.withUnsafeBufferPointer { uB in
                    v.withUnsafeBufferPointer { vB in
                        tw.withUnsafeBufferPointer { twB in
                            np0.withUnsafeMutableBufferPointer { b0 in
                                np1.withUnsafeMutableBufferPointer { b1 in
                                    np2.withUnsafeMutableBufferPointer { b2 in
                                        guard let yp = yB.baseAddress, let up = uB.baseAddress,
                                              let vp = vB.baseAddress, let twp = twB.baseAddress,
                                              let p0 = b0.baseAddress, let p1 = b1.baseAddress, let p2 = b2.baseAddress else { return }
                                        parallelRows(h) { ry in
                                            let off = ry * w
                                            for rx in 0..<w {
                                                let i = off + rx
                                                let twv = twp[i]
                                                let yy = yp[i] - yFlat - yBlur * twv
                                                let uu = up[i] - uvBlur * twv
                                                let vv = vp[i] - uvBlur * twv
                                                let sn: Float = lossModel ? min(max(-uu, 0.0), 1.0) : 0.0
                                                let t = uu * (4.0 / 6.0) + sn
                                                p0[i] = min(max(yy - t - vv, 0.0), 255.0)
                                                p1[i] = min(max(yy + uu * (8.0 / 6.0) + sn, 0.0), 255.0)
                                                p2[i] = min(max(yy - t + vv, 0.0), 255.0)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            f.p = [np0, np1, np2]
        }

        // 4. Black Print (in-place without 72 MB COW copy)
        if w >= 2 && h >= 2 {
            let m = p.bpMean
            let lt = Float(min(max(Int32(m * bpLuma + 0.5), 1), Int32(bpLumaMax)))
            let ct = Float(min(max(Int32(m * bpChroma + 0.5), 1), Int32(bpChromaMax)))
            let invLtRatio: Float = 1.0 / (lt * Float(bpRatio))
            let invCtRatio: Float = 1.0 / (ct * Float(bpRatio))
            let blur0 = blurBpF(f.p[0], w: w, h: h)
            let blur1 = blurBpF(f.p[1], w: w, h: h)
            let blur2 = blurBpF(f.p[2], w: w, h: h)
            var bp0 = f.p[0], bp1 = f.p[1], bp2 = f.p[2]
            f.p = [[], [], []]
            blur0.withUnsafeBufferPointer { bl0B in
                blur1.withUnsafeBufferPointer { bl1B in
                    blur2.withUnsafeBufferPointer { bl2B in
                        bp0.withUnsafeMutableBufferPointer { b0 in
                            bp1.withUnsafeMutableBufferPointer { b1 in
                                bp2.withUnsafeMutableBufferPointer { b2 in
                                    guard let bl0 = bl0B.baseAddress, let bl1 = bl1B.baseAddress, let bl2 = bl2B.baseAddress,
                                          let p0 = b0.baseAddress, let p1 = b1.baseAddress, let p2 = b2.baseAddress else { return }
                                    parallelRows(h) { y in
                                        let off = y * w
                                        for x in 0..<w {
                                            let i = off + x
                                            let bv0 = bl0[i], bv1 = bl1[i], bv2 = bl2[i]
                                            let l = (bv0 + bv1 + bv2) * (1.0 / 3.0)
                                            let wgt = min(max((lt - l) * invLtRatio, 0.0), 1.0)
                                            if wgt == 0.0 { continue }
                                            let r0 = p0[i], r1 = p1[i], r2 = p2[i]
                                            let e = abs(l - r0) + abs(l - r1) + abs(l - r2)
                                            let q = min(max((ct - e) * invCtRatio, 0.0), 1.0)
                                            let i13 = (1.0 - q) * wgt
                                            let s2 = q * l * wgt
                                            let keep = 1.0 - wgt
                                            p0[i] = min(max(r0 * keep + s2 + bv0 * i13, 0.0), 255.0)
                                            p1[i] = min(max(r1 * keep + s2 + bv1 * i13, 0.0), 255.0)
                                            p2[i] = min(max(r2 * keep + s2 + bv2 * i13, 0.0), 255.0)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            f.p = [bp0, bp1, bp2]
        }
    }

    public static func applyToSrgb16(_ img: inout ImageU16, gamma: EbpGamma) -> HqParams {
        let w = img.cols, h = img.rows
        let n = w * h
        var qp0 = [UInt16](repeating: 0, count: n)
        var qp1 = [UInt16](repeating: 0, count: n)
        var qp2 = [UInt16](repeating: 0, count: n)
        var fp0 = [Float](repeating: 0, count: n)
        var fp1 = [Float](repeating: 0, count: n)
        var fp2 = [Float](repeating: 0, count: n)
        let inv257: Float = 1.0 / 257.0
        img.data.withUnsafeBufferPointer { srcBuf in
            qp0.withUnsafeMutableBufferPointer { q0B in
                qp1.withUnsafeMutableBufferPointer { q1B in
                    qp2.withUnsafeMutableBufferPointer { q2B in
                        fp0.withUnsafeMutableBufferPointer { f0B in
                            fp1.withUnsafeMutableBufferPointer { f1B in
                                fp2.withUnsafeMutableBufferPointer { f2B in
                                    guard let src = srcBuf.baseAddress,
                                          let q0 = q0B.baseAddress, let q1 = q1B.baseAddress, let q2 = q2B.baseAddress,
                                          let f0 = f0B.baseAddress, let f1 = f1B.baseAddress, let f2 = f2B.baseAddress else { return }
                                    parallelRows(h) { y in
                                        let off = y * w
                                        for x in 0..<w {
                                            let i = off + x
                                            let s = 3 * i
                                            let v0 = src[s], v1 = src[s + 1], v2 = src[s + 2]
                                            q0[i] = UInt16(min((UInt32(v0) + 128) / 257, 255)) << 4
                                            q1[i] = UInt16(min((UInt32(v1) + 128) / 257, 255)) << 4
                                            q2[i] = UInt16(min((UInt32(v2) + 128) / 257, 255)) << 4
                                            f0[i] = Float(v0) * inv257
                                            f1[i] = Float(v1) * inv257
                                            f2[i] = Float(v2) * inv257
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        var q = EbpPlanes(w: w, h: h, p: [qp0, qp1, qp2])
        var f = EbpFPlanes(w: w, h: h, p: [fp0, fp1, fp2])
        let params = hqParams(&q, gamma: gamma)
        hqApply(&f, params: params, opts: HqOptions())
        img.data.withUnsafeMutableBufferPointer { dst in
            f.p[0].withUnsafeBufferPointer { f0B in
                f.p[1].withUnsafeBufferPointer { f1B in
                    f.p[2].withUnsafeBufferPointer { f2B in
                        guard let dstPtr = dst.baseAddress,
                              let f0 = f0B.baseAddress, let f1 = f1B.baseAddress, let f2 = f2B.baseAddress else { return }
                        parallelRows(h) { y in
                            let off = y * w
                            for x in 0..<w {
                                let i = off + x
                                let s = 3 * i
                                dstPtr[s] = UInt16(min(max(f0[i] * 257.0 + 0.5, 0.0), 65535.0))
                                dstPtr[s + 1] = UInt16(min(max(f1[i] * 257.0 + 0.5, 0.0), 65535.0))
                                dstPtr[s + 2] = UInt16(min(max(f2[i] * 257.0 + 0.5, 0.0), 65535.0))
                            }
                        }
                    }
                }
            }
        }
        return params
    }
}
