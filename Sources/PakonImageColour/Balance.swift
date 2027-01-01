import Foundation
import PakonImageCore

package struct SceneBalanceResult: Sendable {
    package var shifts: [[Float]]?
    package var scpLuts: [[UInt16]]?
    package var tones: [[Float]]?
    package var aggr: [UInt8]?

    package init(shifts: [[Float]]? = nil, scpLuts: [[UInt16]]? = nil, tones: [[Float]]? = nil, aggr: [UInt8]? = nil) {
        self.shifts = shifts
        self.scpLuts = scpLuts
        self.tones = tones
        self.aggr = aggr
    }
}

package enum BalanceEngine {
    package static let oemBalanceStrength: Float = 0.5

    package static func histogramPercentile(_ hist: UnsafePointer<UInt32>, limit: Int, count: Int, pct: Double) -> Float {
        guard count > 0, limit > 0 else { return .nan }
        let vi = Double(count - 1) * (pct / 100.0)
        let idx = Int(floor(vi))
        let g = vi - Double(idx)
        let needHi = idx + 1 < count

        var loVal = 0
        var hiVal = 0

        if idx >= count / 2 {
            // Walk down from limit - 1 (fast path for high percentiles like 99.5%)
            let targetHi = needHi ? (count - (idx + 1)) : 0
            let targetLo = count - idx
            var acc = 0
            var gotHi = !needHi
            var v = limit - 1
            while v >= 0 {
                let c = Int(hist[v])
                if c > 0 {
                    acc += c
                    if !gotHi && acc >= targetHi {
                        hiVal = v
                        gotHi = true
                    }
                    if acc >= targetLo {
                        loVal = v
                        if !needHi { hiVal = v }
                        break
                    }
                }
                v -= 1
            }
        } else {
            // Walk up from 0 (fast path for low percentiles)
            let targetLo = idx + 1
            let targetHi = needHi ? (idx + 2) : targetLo
            var acc = 0
            var gotLo = false
            var v = 0
            while v < limit {
                let c = Int(hist[v])
                if c > 0 {
                    acc += c
                    if !gotLo && acc >= targetLo {
                        loVal = v
                        gotLo = true
                        if !needHi {
                            hiVal = v
                            break
                        }
                    }
                    if gotLo && acc >= targetHi {
                        hiVal = v
                        break
                    }
                }
                v += 1
            }
        }

        let lo = Float(loVal)
        let hi = Float(hiVal)
        let d = hi - lo
        return g >= 0.5 ? hi - d * Float(1.0 - g) : lo + d * Float(g)
    }

    package static func measureDmin<S: RibbonU16Source>(
        _ source: S,
        pct: Double = 99.5,
        sat: Float = 63000.0,
        nwin: Int = 12,
        winRows: Int = 1500
    ) -> [Float] {
        let n = source.rows
        let w = source.cols
        guard n > 0, w > 0, source.channels == 3, nwin > 0 else { return [1, 1, 1] }
        let (rowStrideBytes, ovRow) = w.multipliedReportingOverflow(by: 6)
        let (needBytes, ovNeed) = n.multipliedReportingOverflow(by: rowStrideBytes)
        guard !ovRow, !ovNeed else { return [1, 1, 1] }

        let satCut: Int
        if sat <= 0.0 {
            satCut = 0
        } else if sat > 65535.0 {
            satCut = 65536
        } else {
            satCut = Int(ceil(sat))
        }

        var bands = [Float](repeating: 0, count: nwin * 3)
        source.withU16PayloadBytes { raw in
            guard let srcBase = raw.baseAddress, raw.count >= needBytes else { return }
            bands.withUnsafeMutableBufferPointer { bandBuf in
                guard let outBands = bandBuf.baseAddress else { return }
                parallelRows(nwin, minChunk: 1) { bw in
                    let r0 = min(n - 1, Int((Double(bw) + 0.5) / Double(nwin) * Double(n)))
                    let r1 = min(n, r0 + winRows)
                    let total = (r1 - r0) * w
                    var h0 = [UInt32](repeating: 0, count: 65536)
                    var h1 = [UInt32](repeating: 0, count: 65536)
                    var h2 = [UInt32](repeating: 0, count: 65536)
                    h0.withUnsafeMutableBufferPointer { b0 in
                        h1.withUnsafeMutableBufferPointer { b1 in
                            h2.withUnsafeMutableBufferPointer { b2 in
                                let p0 = b0.baseAddress!
                                let p1 = b1.baseAddress!
                                let p2 = b2.baseAddress!
                                for y in r0..<r1 {
                                    let rowPtr = srcBase.advanced(by: y * rowStrideBytes)
                                    var byteOff = 0
                                    for _ in 0..<w {
                                        let v0 = Int(UInt16(littleEndian: rowPtr.loadUnaligned(fromByteOffset: byteOff, as: UInt16.self)))
                                        let v1 = Int(UInt16(littleEndian: rowPtr.loadUnaligned(fromByteOffset: byteOff &+ 2, as: UInt16.self)))
                                        let v2 = Int(UInt16(littleEndian: rowPtr.loadUnaligned(fromByteOffset: byteOff &+ 4, as: UInt16.self)))
                                        p0[v0] &+= 1
                                        p1[v1] &+= 1
                                        p2[v2] &+= 1
                                        byteOff &+= 6
                                    }
                                }
                                let ptrs = (p0, p1, p2)
                                for c in 0..<3 {
                                    let hp = c == 0 ? ptrs.0 : (c == 1 ? ptrs.1 : ptrs.2)
                                    var above = 0
                                    if satCut < 65536 {
                                        var v = satCut
                                        while v < 65536 {
                                            above += Int(hp[v])
                                            v += 1
                                        }
                                    }
                                    let belowCount = total - above
                                    if belowCount > 0 {
                                        outBands[bw * 3 + c] = histogramPercentile(hp, limit: satCut, count: belowCount, pct: pct)
                                    } else {
                                        outBands[bw * 3 + c] = histogramPercentile(hp, limit: 65536, count: total, pct: pct)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return (0..<3).map { c in
            var col = [Float](unsafeUninitializedCapacity: nwin) { buf, initializedCount in
                for bw in 0..<nwin { buf[bw] = bands[bw * 3 + c] }
                initializedCount = nwin
            }
            return max(Stats.median(&col), 1.0)
        }
    }

    package static func measureDmin(
        rgb: ImageU16,
        pct: Double = 99.5,
        sat: Float = 63000.0,
        nwin: Int = 12,
        winRows: Int = 1500
    ) -> [Float] {
        measureDmin(rgb, pct: pct, sat: sat, nwin: nwin, winRows: winRows)
    }

    package static func dmin(rgb: ImageU16) -> [Float] {
        measureDmin(rgb: rgb)
    }

    package static func rollBalance(rgb: ImageU16, matrix: Matrix3x10, lut: [Float], strength: Float) -> Balance {
        let h = rgb.rows
        let w = rgb.cols
        guard h > 0, w > 0 else { return Balance() }
        let step = (h >= 64 && w >= 64) ? 4 : 1
        let ny = (h + step - 1) / step
        let nx = (w + step - 1) / step
        let count = ny * nx
        var r0 = [Float](unsafeUninitializedCapacity: count) { _, initializedCount in initializedCount = count }
        var r1 = [Float](unsafeUninitializedCapacity: count) { _, initializedCount in initializedCount = count }
        var r2 = [Float](unsafeUninitializedCapacity: count) { _, initializedCount in initializedCount = count }
        var lums = [Float](unsafeUninitializedCapacity: count) { _, initializedCount in initializedCount = count }

        let fm = Colour.FastMatrix3x10(matrix)
        rgb.data.withUnsafeBufferPointer { buf in
            lut.withUnsafeBufferPointer { lutBuf in
                r0.withUnsafeMutableBufferPointer { r0Buf in
                    r1.withUnsafeMutableBufferPointer { r1Buf in
                        r2.withUnsafeMutableBufferPointer { r2Buf in
                            lums.withUnsafeMutableBufferPointer { lumBuf in
                                guard let base = buf.baseAddress,
                                      let lutPtr = lutBuf.baseAddress,
                                      let p0 = r0Buf.baseAddress,
                                      let p1 = r1Buf.baseAddress,
                                      let p2 = r2Buf.baseAddress,
                                      let pl = lumBuf.baseAddress else { return }
                                let fastLut = lutBuf.count >= 16384
                                parallelRowRanges(ny) { yrRange in
                                    for yr in yrRange {
                                        let rowOff = (yr * step) * w * 3
                                        var idx = yr * nx
                                        var x = 0
                                        while x < w {
                                            let o = rowOff + x * 3
                                            let v: (Float, Float, Float)
                                            if fastLut {
                                                let x0 = min(max((Float(base[o]) - rawBlack) * 0.25, 1.0), 16383.0)
                                                let x1 = min(max((Float(base[o + 1]) - rawBlack) * 0.25, 1.0), 16383.0)
                                                let x2 = min(max((Float(base[o + 2]) - rawBlack) * 0.25, 1.0), 16383.0)
                                                v = fm.eval(lutPtr[Int(UInt16(x0))], lutPtr[Int(UInt16(x1))], lutPtr[Int(UInt16(x2))])
                                            } else {
                                                v = Colour.rpd((Float(base[o]), Float(base[o + 1]), Float(base[o + 2])), matrix, lut)
                                            }
                                            p0[idx] = v.0
                                            p1[idx] = v.1
                                            p2[idx] = v.2
                                            pl[idx] = Stats.mean3(v.0, v.1, v.2)
                                            idx += 1
                                            x += step
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        var lumCopy = lums
        let cut = Stats.percentile(&lumCopy, 20.0)
        var k0: [Float] = [], k1: [Float] = [], k2: [Float] = []
        k0.reserveCapacity(count)
        k1.reserveCapacity(count)
        k2.reserveCapacity(count)
        for i in 0..<count {
            let v0 = r0[i], v1 = r1[i], v2 = r2[i]
            let mx = max(v0, max(v1, v2))
            if lums[i] > cut && mx < 4000.0 {
                k0.append(v0)
                k1.append(v1)
                k2.append(v2)
            }
        }
        if k0.count < 100 { return Balance() }
        let med = [Stats.median(&k0), Stats.median(&k1), Stats.median(&k2)]
        let d = dmin(rgb: rgb).map { Float(UInt16($0)) }
        let baseT = Colour.rpd((d[0], d[1], d[2]), matrix, lut)
        let base = [baseT.0, baseT.1, baseT.2]
        let mm = Stats.mean3(med[0], med[1], med[2])
        var gain = [Float](repeating: 0, count: 3)
        var offset = [Float](repeating: 0, count: 3)
        for c in 0..<3 {
            let target = med[c] + strength * (mm - med[c])
            gain[c] = (target - base[c]) / max(med[c] - base[c], 100.0)
            offset[c] = base[c] * (1.0 - gain[c])
        }
        return Balance(gain: gain, offset: offset)
    }

    /// Pure-Swift native scene balance inspired by Kodak Ansel FOS + SCP + SBA:
    /// 1. Computes roll-wide zero-pivot grey-axis SCP LUTs using iteratively reweighted
    ///    chroma-weighted regression across all frames (preserving the unbalanced film base
    ///    that `rpd.pf` expects while correcting per-channel emulsion slope/mask mismatch).
    /// 2. Computes highlight-safe, chroma-weighted per-frame RPD shifts so normal frames land
    ///    cleanly around middle grey (~1565 RPD), dark frames lift without clipping highlights,
    ///    and bright snow/sky scenes stay crisp white and blue instead of turning cyan/magenta.
    /// 3. Optionally builds post-SBA adaptive tone curves for PSI 3 Premium.
    package static func nativeSceneBalance(
        crops: [ImageU16],
        matrix: Matrix3x10,
        lut: [Float],
        sceneDmin: [Double]? = nil,
        premium: Bool = false,
        targetMidRpd: Float = 1565.0,
        baseTargetRpd: Float = 380.0
    ) -> SceneBalanceResult {
        guard !crops.isEmpty else { return SceneBalanceResult() }

        // Treat nil, invalid, or sentinel [1, 1, 1] sceneDmin as absent so output is bit-identical.
        let validSceneDmin: [Float]? = {
            guard let d = sceneDmin, d.count >= 3,
                  d[0].isFinite, d[1].isFinite, d[2].isFinite,
                  d[0] > 0.0, d[1] > 0.0, d[2] > 0.0 else {
                return nil
            }
            let isSentinel = abs(d[0] - 1.0) < 1e-4 && abs(d[1] - 1.0) < 1e-4 && abs(d[2] - 1.0) < 1e-4
            if isSentinel { return nil }
            let maxChan = max(d[0], max(d[1], d[2]))
            if maxChan <= 1.5 {
                return [Float(d[0] * 65535.0), Float(d[1] * 65535.0), Float(d[2] * 65535.0)]
            }
            return [Float(d[0]), Float(d[1]), Float(d[2])]
        }()

        // 1. Sample an inset ~64x96 RPD grid directly from each crop (avoiding full-image RPD allocation).
        var frameSamples: [[(Float, Float, Float)]] = []
        frameSamples.reserveCapacity(crops.count)
        var rollSamples: [(Float, Float, Float)] = []
        rollSamples.reserveCapacity(crops.count * 4096)

        for crop in crops {
            let h = crop.rows, w = crop.cols
            guard h > 0, w > 0 else {
                frameSamples.append([])
                continue
            }
            let dy = h / 20
            let dx = w / 20
            let y0 = dy, y1 = max(y0 + 1, h - dy)
            let x0 = dx, x1 = max(x0 + 1, w - dx)
            let yStep = max(1, (y1 - y0) / 64)
            let xStep = max(1, (x1 - x0) / 96)

            var samples: [(Float, Float, Float)] = []
            samples.reserveCapacity(((y1 - y0) / yStep + 1) * ((x1 - x0) / xStep + 1))
            var y = y0
            while y < y1 {
                let rowOff = y * w * 3
                var x = x0
                while x < x1 {
                    let p = rowOff + x * 3
                    let v = Colour.rpd((Float(crop.data[p]), Float(crop.data[p + 1]), Float(crop.data[p + 2])), matrix, lut)
                    if max(v.0, max(v.1, v.2)) < 4000.0 {
                        samples.append(v)
                    }
                    x += xStep
                }
                y += yStep
            }
            frameSamples.append(samples)
            rollSamples.append(contentsOf: samples)
        }

        // 2. Roll-level affine grey-axis SCP (IRLS chroma-weighted, slope geom-mean = 1).
        //    Fits n = a_c * x_c + b_c so the additive C-41 orange-mask intercepts in negMatrix
        //    are removed via rollOffset while scpGain corrects only per-channel slope mismatch
        //    (keeping scpLuts[c][0] == 0 strictly invariant).
        var scpGain: [Float] = [1.0, 1.0, 1.0]
        var rollOffset: [Float] = [0.0, 0.0, 0.0]
        if rollSamples.count >= 64 {
            var rollLums = rollSamples.map { Stats.mean3($0.0, $0.1, $0.2) }
            let lum20 = Stats.percentile(&rollLums, 20.0)
            var active: [(Float, Float, Float)] = []
            active.reserveCapacity(rollSamples.count)
            for s in rollSamples {
                if Stats.mean3(s.0, s.1, s.2) > lum20 {
                    active.append(s)
                }
            }
            if active.count >= 32 {
                var a0 = active.map(\.0)
                var a1 = active.map(\.1)
                var a2 = active.map(\.2)
                let med0 = [Stats.median(&a0), Stats.median(&a1), Stats.median(&a2)]
                let medMean = Stats.mean3(med0[0], med0[1], med0[2])
                var a: [Double] = [1.0, 1.0, 1.0]
                var b: [Double] = [
                    Double(medMean - med0[0]),
                    Double(medMean - med0[1]),
                    Double(medMean - med0[2]),
                ]

                let invSigmaSq: Double = 1.0 / (150.0 * 150.0)
                var lastMx0: Double = 0, lastMx1: Double = 0, lastMx2: Double = 0
                var lastMn: Double = 0
                var weights = [Double](repeating: 0, count: active.count)
                var targets = [Double](repeating: 0, count: active.count)

                for _ in 0..<4 {
                    var wSum: Double = 0
                    var sx0: Double = 0, sx1: Double = 0, sx2: Double = 0
                    var sn: Double = 0
                    for idx in 0..<active.count {
                        let s = active[idx]
                        let rD = Double(s.0), gD = Double(s.1), bD = Double(s.2)
                        let rr = a[0] * rD + b[0]
                        let gg = a[1] * gD + b[1]
                        let bb = a[2] * bD + b[2]
                        let n = (rr + gg + bb) / 3.0
                        let c1 = (rr - bb) * 0.70710678
                        let c2 = (2.0 * gg - rr - bb) * 0.40824829
                        let chromaSq = c1 * c1 + c2 * c2
                        let w = 1.0 / (1.0 + chromaSq * invSigmaSq)
                        weights[idx] = w
                        targets[idx] = n
                        wSum += w
                        sx0 += w * rD
                        sx1 += w * gD
                        sx2 += w * bD
                        sn += w * n
                    }
                    guard wSum > 1e-6 else { break }
                    let mx0 = sx0 / wSum, mx1 = sx1 / wSum, mx2 = sx2 / wSum
                    let mn = sn / wSum
                    lastMx0 = mx0; lastMx1 = mx1; lastMx2 = mx2; lastMn = mn

                    var cov0: Double = 0, cov1: Double = 0, cov2: Double = 0
                    var vx0: Double = 0, vx1: Double = 0, vx2: Double = 0
                    for idx in 0..<active.count {
                        let s = active[idx]
                        let w = weights[idx]
                        let dn = targets[idx] - mn
                        let dx0 = Double(s.0) - mx0
                        let dx1 = Double(s.1) - mx1
                        let dx2 = Double(s.2) - mx2
                        cov0 += w * dx0 * dn; vx0 += w * dx0 * dx0
                        cov1 += w * dx1 * dn; vx1 += w * dx1 * dx1
                        cov2 += w * dx2 * dn; vx2 += w * dx2 * dx2
                    }

                    let raw0 = vx0 >= 1e-6 ? max(cov0 / vx0, 1e-3) : 1.0
                    let raw1 = vx1 >= 1e-6 ? max(cov1 / vx1, 1e-3) : 1.0
                    let raw2 = vx2 >= 1e-6 ? max(cov2 / vx2, 1e-3) : 1.0
                    let gm = pow(max(raw0 * raw1 * raw2, 1e-6), 1.0 / 3.0)
                    a = [raw0 / gm, raw1 / gm, raw2 / gm]
                    b = [mn - a[0] * mx0, mn - a[1] * mx1, mn - a[2] * mx2]
                }

                // Full roll neutral slope correction (prop = 1.0) with safe optical bounds
                let prop: Float = 1.0
                for c in 0..<3 {
                    let g = 1.0 + prop * (Float(a[c]) - 1.0)
                    scpGain[c] = min(max(g, 0.72), 1.38)
                }

                // Zero-centered additive roll intercept removing orange-mask offset mismatch
                let b0 = lastMn - Double(scpGain[0]) * lastMx0
                let b1 = lastMn - Double(scpGain[1]) * lastMx1
                let b2 = lastMn - Double(scpGain[2]) * lastMx2
                let bMean = (b0 + b1 + b2) / 3.0
                rollOffset = [
                    min(max(Float(b0 - bMean), -500.0), 500.0),
                    min(max(Float(b1 - bMean), -500.0), 500.0),
                    min(max(Float(b2 - bMean), -500.0), 500.0),
                ]
            }
        }

        // Gentle emulsion-mask / base-fog compensation when non-sentinel sceneDmin is supplied.
        if let d = validSceneDmin {
            let bT = Colour.rpd((d[0], d[1], d[2]), matrix, lut)
            let bArr = [
                min(max(bT.0 * scpGain[0] + rollOffset[0], 0.0), 4095.0),
                min(max(bT.1 * scpGain[1] + rollOffset[1], 0.0), 4095.0),
                min(max(bT.2 * scpGain[2] + rollOffset[2], 0.0), 4095.0),
            ]
            let bMean = Stats.mean3(bArr[0], bArr[1], bArr[2])
            let maxSpread = max(abs(bArr[0] - bMean), max(abs(bArr[1] - bMean), abs(bArr[2] - bMean)))
            // Healthy C-41 film base sits around post-SCP mean 640-790 RPD and spread 115-245 RPD.
            // Only nudge genuinely fogged or severely mask-shifted/expired film beyond healthy C-41 bounds.
            let healthyBaseFloor = max(baseTargetRpd, 860.0)
            let fogOffset = max(0.0, bMean - healthyBaseFloor)
            let agingWeight = min(max(fogOffset / 450.0, 0.0), 1.0)
            let spreadWeight = min(max((maxSpread - 320.0) / 360.0, 0.0), 1.0)
            let compWeight = max(agingWeight, spreadWeight) * 0.22
            if compWeight > 1e-4 {
                let rawComp = [
                    Double((bMean + 800.0) / max(bArr[0] + 800.0, 100.0)),
                    Double((bMean + 800.0) / max(bArr[1] + 800.0, 100.0)),
                    Double((bMean + 800.0) / max(bArr[2] + 800.0, 100.0)),
                ]
                let gm = pow(max(rawComp[0] * rawComp[1] * rawComp[2], 1e-6), 1.0 / 3.0)
                let compWeightD = Double(compWeight)
                for c in 0..<3 {
                    let ratio = rawComp[c] / gm
                    let nudge = Float(1.0 + compWeightD * (ratio - 1.0))
                    let clampedNudge = min(max(nudge, 0.97), 1.03)
                    scpGain[c] = min(max(scpGain[c] * clampedNudge, 0.72), 1.38)
                }
            }
        }

        var scpLuts = [[UInt16]](repeating: [UInt16](repeating: 0, count: 4096), count: 3)
        for c in 0..<3 {
            let g = scpGain[c]
            for i in 0..<4096 {
                let y = Float(i) * g
                scpLuts[c][i] = UInt16(min(max(y + 0.5, 0.0), 4095.0))
            }
        }

        // 3. Highlight-safe, chroma-weighted per-frame SBA shifts (and optional Premium tone curves).
        var shifts: [[Float]] = []
        shifts.reserveCapacity(crops.count)
        var tones: [[Float]]? = premium ? [] : nil
        var aggr: [UInt8]? = premium ? [] : nil

        let hiCap: Float = 2090.0
        let expStrength: Float = 0.50
        let colStrength: Float = 0.45
        let invColSigmaSq: Float = 1.0 / (135.0 * 135.0)

        for samples in frameSamples {
            if samples.isEmpty {
                shifts.append([0, 0, 0])
                if premium {
                    tones?.append((0..<4096).map { Float($0) })
                    aggr?.append(2)
                }
                continue
            }

            var lums: [Float] = []
            lums.reserveCapacity(samples.count)
            var wSum: Double = 0
            var wR: Double = 0, wG: Double = 0, wB: Double = 0

            for s in samples {
                let ri = min(max(Int(s.0), 0), 4095)
                let gi = min(max(Int(s.1), 0), 4095)
                let bi = min(max(Int(s.2), 0), 4095)
                let rr = min(max(Float(scpLuts[0][ri]) + rollOffset[0], 0.0), 4095.0)
                let gg = min(max(Float(scpLuts[1][gi]) + rollOffset[1], 0.0), 4095.0)
                let bb = min(max(Float(scpLuts[2][bi]) + rollOffset[2], 0.0), 4095.0)
                let n = (rr + gg + bb) / 3.0
                lums.append(n)
                if n > 750.0 && max(rr, max(gg, bb)) < 3600.0 {
                    let c1 = (rr - bb) * 0.70710678
                    let c2 = (2.0 * gg - rr - bb) * 0.40824829
                    let chromaSq = c1 * c1 + c2 * c2
                    let w = Double(1.0 / (1.0 + chromaSq * invColSigmaSq))
                    wSum += w
                    wR += w * Double(rr)
                    wG += w * Double(gg)
                    wB += w * Double(bb)
                }
            }

            let lum50 = Stats.percentile(&lums, 50.0)
            let lum95 = Stats.percentile(&lums, 95.0)
            let lum10 = Stats.percentile(&lums, 10.0)
            let lum90 = Stats.percentile(&lums, 90.0)

            var expShift = expStrength * (targetMidRpd - lum50)
            if lum95 + expShift > hiCap {
                expShift = min(expShift, hiCap - lum95)
            }
            expShift = min(max(expShift, -260.0), 300.0)

            var colShift: [Float] = [0, 0, 0]
            if wSum > 10.0 {
                let mr = Float(wR / wSum)
                let mg = Float(wG / wSum)
                let mb = Float(wB / wSum)
                let mMean = Stats.mean3(mr, mg, mb)
                colShift = [
                    min(max(colStrength * (mMean - mr), -200.0), 200.0),
                    min(max(colStrength * (mMean - mg), -200.0), 200.0),
                    min(max(colStrength * (mMean - mb), -200.0), 200.0),
                ]
                let colMean = Stats.mean3(colShift[0], colShift[1], colShift[2])
                colShift[0] -= colMean
                colShift[1] -= colMean
                colShift[2] -= colMean
            }

            let shift = [
                expShift + rollOffset[0] + colShift[0],
                expShift + rollOffset[1] + colShift[1],
                expShift + rollOffset[2] + colShift[2],
            ]
            shifts.append(shift)

            if premium {
                let span = max(lum90 - lum10, 200.0)
                let lowContrast = span < 900.0
                let boost: Float = lowContrast ? 1.12 : 0.96
                let pivot = Colour.contrastPivot
                let curve: [Float] = (0..<4096).map { i in
                    let x = Float(i)
                    let y = pivot + (x - pivot) * boost
                    return min(max(y, 0.0), 4095.0)
                }
                tones?.append(curve)
                aggr?.append(lowContrast ? 1 : 2) // 1 -> AST, 2 -> Citras/PFD
            }
        }

        return SceneBalanceResult(shifts: shifts, scpLuts: scpLuts, tones: tones, aggr: aggr)
    }
}
