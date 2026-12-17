import Foundation

public struct SceneBalanceResult {
    public var shifts: [[Float]]?
    public var scpLuts: [[UInt16]]?
    public var tones: [[Float]]?
    public var aggr: [UInt8]?

    public init(shifts: [[Float]]? = nil, scpLuts: [[UInt16]]? = nil, tones: [[Float]]? = nil, aggr: [UInt8]? = nil) {
        self.shifts = shifts
        self.scpLuts = scpLuts
        self.tones = tones
        self.aggr = aggr
    }
}

public enum BalanceEngine {
    public static let oemBalanceStrength: Float = 0.5

    public static func measureDmin(
        rgb: ImageU16,
        pct: Double = 99.5,
        sat: Float = 63000.0,
        nwin: Int = 12,
        winRows: Int = 1500
    ) -> [Float] {
        let n = rgb.rows
        guard n > 0, rgb.cols > 0 else { return [1, 1, 1] }
        let w = rgb.cols
        var bands = [[Float]](repeating: [0, 0, 0], count: nwin)
        for bw in 0..<nwin {
            let r0 = min(n - 1, Int((Double(bw) + 0.5) / Double(nwin) * Double(n)))
            let r1 = min(n, r0 + winRows)
            for c in 0..<3 {
                var all: [Float] = []
                var below: [Float] = []
                all.reserveCapacity((r1 - r0) * w)
                below.reserveCapacity((r1 - r0) * w)
                for r in r0..<r1 {
                    let rowOff = r * w * 3 + c
                    for x in 0..<w {
                        let v = Float(rgb.data[rowOff + 3 * x])
                        all.append(v)
                        if v < sat { below.append(v) }
                    }
                }
                if below.isEmpty {
                    bands[bw][c] = Stats.percentile(&all, pct)
                } else {
                    bands[bw][c] = Stats.percentile(&below, pct)
                }
            }
        }
        return (0..<3).map { c in
            var col = bands.map { $0[c] }
            return max(Stats.median(&col), 1.0)
        }
    }

    public static func dmin(rgb: ImageU16) -> [Float] {
        measureDmin(rgb: rgb)
    }

    public static func rollBalance(rgb: ImageU16, matrix: Matrix3x10, lut: [Float], strength: Float) -> Balance {
        let p = Colour.rpdImage(rgb, matrix, lut)
        let count = p.rows * p.cols
        var lums = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let o = 3 * i
            lums[i] = Stats.mean3(p.data[o], p.data[o + 1], p.data[o + 2])
        }
        var lumCopy = lums
        let cut = Stats.percentile(&lumCopy, 20.0)
        var k0: [Float] = [], k1: [Float] = [], k2: [Float] = []
        for i in 0..<count {
            let o = 3 * i
            let mx = max(p.data[o], max(p.data[o + 1], p.data[o + 2]))
            if lums[i] > cut && mx < 4000.0 {
                k0.append(p.data[o])
                k1.append(p.data[o + 1])
                k2.append(p.data[o + 2])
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

    /// Pure-Swift native scene balance replacing external Windows/Unicorn x86 emulation:
    /// computes smooth roll-level SCP mapping tables (pinning film-base black to target black RPD
    /// and gently normalizing channel contrast), plus damped per-frame opponent-space neutral shifts,
    /// optional adaptive frame tone curves (for PSI 3 Premium), and PFD/AST aggressiveness flags.
    public static func nativeSceneBalance(
        crops: [ImageU16],
        matrix: Matrix3x10,
        lut: [Float],
        sceneDmin: [Double]? = nil,
        premium: Bool = false,
        targetMidRpd: Float = 1650.0,
        baseTargetRpd: Float = 380.0
    ) -> SceneBalanceResult {
        guard !crops.isEmpty else { return SceneBalanceResult() }

        var rollC0: [Float] = [], rollC1: [Float] = [], rollC2: [Float] = []
        var frameMeds: [[Float]] = []
        var frameSpans: [(p10: Float, p50: Float, p90: Float)] = []

        for crop in crops {
            let rpd = Colour.rpdImage(crop, matrix, lut)
            let count = rpd.rows * rpd.cols
            var lums = [Float](repeating: 0, count: count)
            var c0: [Float] = [], c1: [Float] = [], c2: [Float] = []
            c0.reserveCapacity(count); c1.reserveCapacity(count); c2.reserveCapacity(count)

            let yStep = max(1, rpd.rows / 64)
            let xStep = max(1, rpd.cols / 96)
            for y in stride(from: 0, to: rpd.rows, by: yStep) {
                for x in stride(from: 0, to: rpd.cols, by: xStep) {
                    let p = (y * rpd.cols + x) * 3
                    let r = rpd.data[p], g = rpd.data[p + 1], b = rpd.data[p + 2]
                    if max(r, max(g, b)) < 4050 {
                        c0.append(r); c1.append(g); c2.append(b)
                        lums.append(Stats.mean3(r, g, b))
                    }
                }
            }
            if c0.isEmpty {
                frameMeds.append([targetMidRpd, targetMidRpd, targetMidRpd])
                frameSpans.append((1000, targetMidRpd, 2300))
                continue
            }
            rollC0.append(contentsOf: c0)
            rollC1.append(contentsOf: c1)
            rollC2.append(contentsOf: c2)

            var s0 = c0, s1 = c1, s2 = c2
            frameMeds.append([Stats.median(&s0), Stats.median(&s1), Stats.median(&s2)])
            var nl = (0..<c0.count).map { Stats.mean3(c0[$0], c1[$0], c2[$0]) }
            let p10 = Stats.percentile(&nl, 10.0)
            let p50 = Stats.percentile(&nl, 50.0)
            let p90 = Stats.percentile(&nl, 90.0)
            frameSpans.append((p10, p50, p90))
        }

        // Roll SCP LUTs: align per-channel Dmin / median linearly with soft roll highlight roll-off
        let baseRpd: [Float]
        if let dm = sceneDmin, dm.count == 3 {
            let t = Colour.rpd((Float(dm[0]), Float(dm[1]), Float(dm[2])), matrix, lut)
            baseRpd = [t.0, t.1, t.2]
        } else if !rollC0.isEmpty {
            var r0 = rollC0, r1 = rollC1, r2 = rollC2
            baseRpd = [Stats.percentile(&r0, 1.0), Stats.percentile(&r1, 1.0), Stats.percentile(&r2, 1.0)]
        } else {
            baseRpd = [300, 300, 300]
        }

        var scpLuts = [[UInt16]](repeating: [UInt16](repeating: 0, count: 4096), count: 3)
        let rollMeds: [Float]
        if !rollC0.isEmpty {
            var r0 = rollC0, r1 = rollC1, r2 = rollC2
            rollMeds = [Stats.median(&r0), Stats.median(&r1), Stats.median(&r2)]
        } else {
            rollMeds = [targetMidRpd, targetMidRpd, targetMidRpd]
        }
        let rollMeanMed = Stats.mean3(rollMeds[0], rollMeds[1], rollMeds[2])
        for c in 0..<3 {
            let inLo = baseRpd[c]
            let inMid = max(rollMeds[c], inLo + 150.0)
            let tgtMid = rollMeanMed + (1.0 - 0.65) * (rollMeds[c] - rollMeanMed)
            let slope = min(max((tgtMid - baseTargetRpd) / (inMid - inLo), 0.5), 1.8)
            for i in 0..<4096 {
                let y = baseTargetRpd + (Float(i) - inLo) * slope
                scpLuts[c][i] = UInt16(min(max(y + 0.5, 0.0), 4095.0))
            }
        }

        // Per-frame shifts in RPD after SCP
        @inline(__always) func applyScp(_ v: Float, _ c: Int) -> Float {
            Float(scpLuts[c][min(max(Int(v), 0), 4095)])
        }

        var shifts: [[Float]] = []
        var tones: [[Float]]? = premium ? [] : nil
        var aggr: [UInt8]? = premium ? [] : nil

        let clampedTargetMid = min(max(rollMeanMed, 1350.0), 1850.0)
        for (idx, med) in frameMeds.enumerated() {
            let sm = [applyScp(med[0], 0), applyScp(med[1], 1), applyScp(med[2], 2)]
            let meanNeutral = Stats.mean3(sm[0], sm[1], sm[2])
            // Keep 35% of genuine scene warmth/cast so sunset or tungsten mood survives
            let s = (0..<3).map { c in
                let targetCh = clampedTargetMid + 0.35 * (sm[c] - meanNeutral)
                return min(max(targetCh - sm[c], -550.0), 550.0)
            }
            shifts.append(s)

            if premium {
                let sp = frameSpans[idx]
                let span = max(sp.p90 - sp.p10, 200.0)
                // Adaptive S-curve strength based on frame contrast
                let lowContrast = span < 1200.0
                let boost: Float = lowContrast ? 1.18 : 0.94
                let pivot: Float = min(max(sp.p50, 1200.0), 2000.0)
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
