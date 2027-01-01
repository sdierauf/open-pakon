import Foundation
import simd
import PakonImageContracts

/// Deterministically builds the `Modern` (open lower-midtone, concave soft-shoulder, skin-safe
/// warm-separation) 52^3 RPD->sRGB `Table3D` from a bundled OEM base RPD table (`rpd.srgb52.u8`
/// or `rpd_24.srgb52.u8`), and computes exact per-table highlight clip knees for `ClosedLoopSolver`.
package enum PrintLutBuilder {
    /// Fritsch-Carlson monotone cubic Hermite spline (PCHIP) over RPD `[0, 4095] -> [0, 4095]`.
    private struct MonotoneSpline {
        let xs: [Double]
        let ys: [Double]
        let m: [Double]

        init(knots: [(Double, Double)]) {
            let xs = knots.map(\.0)
            let ys = knots.map(\.1)
            let n = xs.count
            var m = [Double](repeating: 0, count: n)
            if n == 2 {
                let s = (ys[1] - ys[0]) / max(xs[1] - xs[0], 1e-12)
                m = [s, s]
            } else {
                let h = (0..<(n - 1)).map { xs[$0 + 1] - xs[$0] }
                let d = (0..<(n - 1)).map { (ys[$0 + 1] - ys[$0]) / max(h[$0], 1e-12) }
                for k in 1..<(n - 1) where d[k - 1] > 0 && d[k] > 0 {
                    let w1 = 2 * h[k] + h[k - 1]
                    let w2 = h[k] + 2 * h[k - 1]
                    m[k] = (w1 + w2) / (w1 / d[k - 1] + w2 / d[k])
                }
                let d0 = ((2 * h[0] + h[1]) * d[0] - h[0] * d[1]) / max(h[0] + h[1], 1e-12)
                m[0] = (d0 <= 0 || d[0] <= 0) ? 0 : min(d0, 3 * d[0])
                let e = n - 2
                let dn = ((2 * h[e] + h[e - 1]) * d[e] - h[e] * d[e - 1]) / max(h[e] + h[e - 1], 1e-12)
                m[n - 1] = (dn <= 0 || d[e] <= 0) ? 0 : min(dn, 3 * d[e])
                for k in 0..<(n - 1) {
                    if d[k] <= 0 {
                        m[k] = 0
                        m[k + 1] = 0
                        continue
                    }
                    let a = m[k] / d[k]
                    let b = m[k + 1] / d[k]
                    let magSq = a * a + b * b
                    if magSq > 9.0 {
                        let tau = 3.0 / magSq.squareRoot()
                        m[k] = tau * a * d[k]
                        m[k + 1] = tau * b * d[k]
                    }
                }
            }
            self.xs = xs
            self.ys = ys
            self.m = m
        }

        @inline(__always)
        func eval(_ x: Double) -> Double {
            if x <= xs[0] { return ys[0] }
            let last = xs.count - 1
            if x >= xs[last] { return ys[last] }
            var lo = 0, hi = last - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if xs[mid] <= x { lo = mid } else { hi = mid - 1 }
            }
            let h = xs[lo + 1] - xs[lo]
            guard h > 0 else { return ys[lo] }
            let t = (x - xs[lo]) / h
            let t2 = t * t
            let t3 = t2 * t
            let y = (2 * t3 - 3 * t2 + 1) * ys[lo]
                + (t3 - 2 * t2 + t) * h * m[lo]
                + (-2 * t3 + 3 * t2) * ys[lo + 1]
                + (t3 - t2) * h * m[lo + 1]
            return min(max(y, ys[lo]), ys[lo + 1])
        }
    }

    /// Strictly monotonic RPD density curve with true deep anchored blacks (`RPD 642 -> 480`,
    /// `RPD 964 -> 835`), open lower midtones (`RPD 1285 -> 1390`, `RPD 1606 -> 1690`),
    /// crisp bright highlights (`RPD 1927 -> 1965`, `RPD 2248 -> 2135`), and a strictly concave
    /// sRGB shoulder out to `(4095, 2435)`.
    private static let modernRpdSpline = MonotoneSpline(knots: [
        (0.0, 0.0),
        (642.0, 480.0),
        (964.0, 835.0),
        (1285.0, 1390.0),
        (1606.0, 1690.0),
        (1927.0, 1965.0),
        (2248.0, 2135.0),
        (2650.0, 2230.0),
        (3200.0, 2325.0),
        (4095.0, 2435.0),
    ])

    /// Builds the `Modern` 52^3 `Table3D` derived from `base` (`rpd.srgb52.u8` or `rpd_24.srgb52.u8`).
    ///
    /// Two-stage analytic transform (zero lookup hacks):
    /// 1. Strictly monotonic per-channel RPD density curve `(f(r), f(g), f(b))`: guarantees zero
    ///    Stage A per-channel inversions across the entire 52^3 cube while opening lower-midtone
    ///    channels and keeping dark opposing channels anchored near black (like NLP's per-channel curves).
    /// 2. Full-diagonal achromatic neutralization (`R == G == B` everywhere on the neutral diagonal),
    ///    paired with skin-safe warm clarity and airy `248°` alpine-blue luminosity lift clamped via
    ///    exact closed-form convex ray intersection in linear sRGB `[0, 1]^3` (zero bisection traps,
    ///    zero gamut-wall pull-inward, and zero boundary cliffs).
    package static func buildModernTable(from base: Table3D) -> Table3D {
        let n = base.n
        guard n >= 2 else { return base }

        // Precompute the base table's neutral-diagonal Oklab bias `(L, a, b)` so we can cleanly
        // neutralize both deep-black `(2,0,0)` red residual and highlight paper tint across [0, 1].
        let diagSteps = 256
        var diagL = [Float](repeating: 0, count: diagSteps)
        var diagA = [Float](repeating: 0, count: diagSteps)
        var diagB = [Float](repeating: 0, count: diagSteps)
        for k in 0..<diagSteps {
            let t = Float(k) / Float(diagSteps - 1)
            let s = base.lookupTetra(t, t, t)
            let ok = SaturationModel.srgbToOklab(SIMD3<Float>(s.0, s.1, s.2))
            diagL[k] = k > 0 ? max(diagL[k - 1], ok.L) : ok.L
            diagA[k] = ok.a
            diagB[k] = ok.b
        }

        @inline(__always)
        func neutralBias(atL L: Float) -> (a: Float, b: Float) {
            if L <= diagL[0] { return (diagA[0], diagB[0]) }
            let last = diagSteps - 1
            if L >= diagL[last] { return (diagA[last], diagB[last]) }
            var lo = 0, hi = last - 1
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if diagL[mid] <= L { lo = mid } else { hi = mid - 1 }
            }
            let span = diagL[lo + 1] - diagL[lo]
            let frac: Float = span > 1e-6 ? min(max((L - diagL[lo]) / span, 0.0), 1.0) : 0.0
            return (
                diagA[lo] + frac * (diagA[lo + 1] - diagA[lo]),
                diagB[lo] + frac * (diagB[lo + 1] - diagB[lo])
            )
        }

        let invNm1 = 1.0 / Double(n - 1)
        let inv4095: Float = 1.0 / 4095.0
        // Precompute 1D spline values at the 52 grid nodes for fast inner-loop lookup.
        var nodeF = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let rpd = i == n - 1 ? 4095.0 : Double(i) * invNm1 * 4095.0
            nodeF[i] = min(max(Float(modernRpdSpline.eval(rpd)) * inv4095, 0.0), 1.0)
        }

        // Precompute angular unit vectors for smooth warm-orange (42°) and alpine-blue (248°) bells.
        let cosWarm: Float = 0.7431448   // cos(42°)
        let sinWarm: Float = 0.6691306   // sin(42°)
        let cosBlue: Float = -0.3746066  // cos(248°)
        let sinBlue: Float = -0.9271839  // sin(248°)

        var data = [Float](repeating: 0, count: n * n * n * 3)
        data.withUnsafeMutableBufferPointer { buf in
            parallelRows(n) { rIdx in
                let fR = nodeF[rIdx]
                for gIdx in 0..<n {
                    let fG = nodeF[gIdx]
                    for bIdx in 0..<n {
                        let fB = nodeF[bIdx]
                        let outIdx = 3 * ((rIdx * n + gIdx) * n + bIdx)

                        // Stage A: Strictly monotonic per-channel RPD density curve.
                        let baseSrgb = base.lookupTetra(fR, fG, fB)
                        let ok = SaturationModel.srgbToOklab(SIMD3<Float>(baseSrgb.0, baseSrgb.1, baseSrgb.2))

                        // Exact neutral diagonal stays strictly achromatic (R == G == B) for clean snow & B&W.
                        if rIdx == gIdx && gIdx == bIdx {
                            let grey = SaturationModel.linearToSrgb(
                                SaturationModel.oklabToLinear(OklabTriplet(L: min(max(ok.L, 0.0), 1.0), a: 0.0, b: 0.0))
                            )
                            let v = min(max((grey.x + grey.y + grey.z) * (1.0 / 3.0), 0.0), 1.0)
                            buf[outIdx] = v
                            buf[outIdx + 1] = v
                            buf[outIdx + 2] = v
                            continue
                        }

                        // Stage B: Full-diagonal neutralization + constant-hue skin-safe separation.
                        let bias = neutralBias(atL: ok.L)
                        let a0 = ok.a - bias.a
                        let b0 = ok.b - bias.b
                        let c0 = hypotf(a0, b0)

                        guard c0 > 1e-4 else {
                            let neutralSrgb = SaturationModel.linearToSrgb(
                                SaturationModel.oklabToLinear(OklabTriplet(L: min(max(ok.L, 0.0), 1.0), a: a0, b: b0))
                            )
                            buf[outIdx] = neutralSrgb.x
                            buf[outIdx + 1] = neutralSrgb.y
                            buf[outIdx + 2] = neutralSrgb.z
                            continue
                        }

                        let ok0 = OklabTriplet(L: min(max(ok.L, 0.0), 1.0), a: a0, b: b0)
                        let invC = 1.0 / c0
                        let uA = a0 * invC
                        let uB = b0 * invC

                        let linBase = simd_clamp(
                            SaturationModel.oklabToLinear(ok0),
                            SIMD3<Float>(repeating: 0.0),
                            SIMD3<Float>(repeating: 1.0)
                        )
                        let maxLin = max(linBase.x, max(linBase.y, linBase.z))
                        let wChroma = SaturationModel.smoothstepRange(0.015, 0.055, c0)
                        // Damp Stage B boosts gently over a broad [0.45, 0.98] linear headroom
                        // ramp so d(L + lift)/d(maxLin) stays strictly positive everywhere with
                        // zero highlight-wall inversion.
                        let wHi = 1.0 - SaturationModel.smoothstepRange(0.45, 0.98, maxLin)
                        let wWarm = SaturationModel.smoothstepRange(0.70, 0.96, uA * cosWarm + uB * sinWarm)
                        let wBlue = SaturationModel.smoothstepRange(0.80, 0.97, uA * cosBlue + uB * sinBlue)

                        // Smooth skin-locus protection (constant hue, zero skin yellowing).
                        // Attenuate warm clarity across the full skin hue window so Fitzpatrick I-VI
                        // stay natural while non-skin warm accents (orange jackets, terracotta) get
                        // clean separation.
                        let skinW = SaturationModel.skinLocusWeight(ok0)
                        let rawGain = 1.0 + (0.10 * (1.0 - 0.50 * skinW) + 0.16 * wWarm * (1.0 - 0.75 * skinW)) * wChroma * wHi
                        let proposedC = c0 * rawGain
                        let reinedC = SaturationModel.applySkinChromaRein(
                            chroma: proposedC,
                            baseChroma: c0,
                            skinWeight: skinW
                        )

                        // Gentle midtone luminosity lift for warm accents & airy alpine blue skies.
                        let wMidL = SaturationModel.smoothstepRange(0.20, 0.42, ok0.L) * wHi
                        let warmLift = 0.016 * wWarm * (1.0 - 0.75 * skinW) * wChroma * wMidL
                        let blueLift = 0.024 * wBlue * SaturationModel.smoothstepRange(0.03, 0.08, c0) * wMidL
                        let targetL = min(max(ok0.L + warmLift + blueLift, 0.0), 1.0)

                        // Decoupled 2-step linear-sRGB gamut-safe application (zero boundary cliffs):
                        // 1. Apply the gentle positive luminosity lift first (`linMid`), so hitting a
                        //    0-wall on an opposing channel never abruptly shuts off `blueLift`/`warmLift`.
                        // 2. Apply the chroma expansion along the exact convex linear-sRGB ray from
                        //    `linMid` to `linProp` with a smooth tanh knee above 80% of `tMax`.
                        let linMid = simd_clamp(
                            SaturationModel.oklabToLinear(OklabTriplet(L: targetL, a: a0, b: b0)),
                            SIMD3<Float>(repeating: 0.0),
                            SIMD3<Float>(repeating: 1.0)
                        )
                        let linProp = SaturationModel.oklabToLinear(
                            OklabTriplet(L: targetL, a: uA * reinedC, b: uB * reinedC)
                        )
                        let d = linProp - linMid
                        var tMax: Float = 1e6
                        if d.x > 1e-7 { tMax = min(tMax, (1.0 - linMid.x) / d.x) }
                        else if d.x < -1e-7 { tMax = min(tMax, -linMid.x / d.x) }
                        if d.y > 1e-7 { tMax = min(tMax, (1.0 - linMid.y) / d.y) }
                        else if d.y < -1e-7 { tMax = min(tMax, -linMid.y / d.y) }
                        if d.z > 1e-7 { tMax = min(tMax, (1.0 - linMid.z) / d.z) }
                        else if d.z < -1e-7 { tMax = min(tMax, -linMid.z / d.z) }
                        tMax = max(tMax, 0.0)

                        let tSoft: Float
                        if tMax <= 1e-6 {
                            tSoft = 0.0
                        } else {
                            let kneeT = 0.80 * tMax
                            if 1.0 <= kneeT {
                                tSoft = 1.0
                            } else {
                                let head = max(tMax - kneeT, 1e-6)
                                tSoft = kneeT + head * tanhf((1.0 - kneeT) / head)
                            }
                        }
                        let outLin = simd_clamp(
                            linMid + d * tSoft,
                            SIMD3<Float>(repeating: 0.0),
                            SIMD3<Float>(repeating: 1.0)
                        )
                        let outSrgb = SaturationModel.linearToSrgb(outLin)
                        buf[outIdx] = outSrgb.x
                        buf[outIdx + 1] = outSrgb.y
                        buf[outIdx + 2] = outSrgb.z
                    }
                }
            }
        }
        return Table3D(n: n, data: data)
    }

    /// Computes the highlight clip knee (in RPD units `[0, 4095]`) where `table`'s neutral diagonal
    /// first reaches sRGB `>= 0.992`. Returns `~2207` for Kodak `rpd.srgb52.u8` and `~2703` for Modern.
    package static func rpdClipKnee(for table: Table3D) -> Float {
        let steps = 256
        for k in 0...steps {
            let t = Float(k) / Float(steps)
            let s = table.lookupTetra(t, t, t)
            let mx = max(s.0, max(s.1, s.2))
            if mx >= 0.992 {
                return max(1800.0, t * 4095.0)
            }
        }
        return 4095.0
    }
}
