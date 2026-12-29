import Foundation
import simd
import PakonImageCore
// Intentional re-export so callers of `PakonImageAutoGrade` receive the shared contract types directly.
@_exported import PakonImageContracts

extension AutoGrade {
    /// Creative colour-negative profile. Tone controls use neutral display codes,
    /// warmth and skin warmth use `[-1, 1]`, and chroma is Oklab C85.
    public struct PrintProfile: Sendable, Equatable {
        public let blackPoint, shadowOpenness, midtoneBrightness: Double
        public let midtoneContrast: Int32
        public let highlightRolloff, whitePoint: Double
        public let warmth, chroma, skinWarmth: Double
        public var saturationSeed: Int32 { Int32(min(max(((chroma - 0.110) / 0.020).rounded(), 0), 3)) }

        public init(
            blackPoint: Double, shadowOpenness: Double, midtoneBrightness: Double, midtoneContrast: Int32,
            highlightRolloff: Double, whitePoint: Double, warmth: Double, chroma: Double, skinWarmth: Double
        ) {
            self.blackPoint = blackPoint.isFinite ? min(max(blackPoint, 0), 24) : 6
            self.shadowOpenness = shadowOpenness.isFinite ? min(max(shadowOpenness, 0), 20) : 0
            self.midtoneBrightness = midtoneBrightness.isFinite ? min(max(midtoneBrightness, 90), 190) : 139
            self.midtoneContrast = min(max(midtoneContrast, -100), 100)
            self.highlightRolloff = highlightRolloff.isFinite ? min(max(highlightRolloff, 0), 40) : 10
            self.whitePoint = whitePoint.isFinite ? min(max(whitePoint, 200), 255) : 235
            self.warmth = warmth.isFinite ? min(max(warmth, -1), 1) : 0
            self.chroma = chroma.isFinite ? min(max(chroma, 0.02), 0.32) : 0.158
            self.skinWarmth = skinWarmth.isFinite ? min(max(skinWarmth, -1), 1) : 0
        }

        public static func == (l: PrintProfile, r: PrintProfile) -> Bool {
            l.blackPoint == r.blackPoint && l.shadowOpenness == r.shadowOpenness
                && l.midtoneBrightness == r.midtoneBrightness && l.midtoneContrast == r.midtoneContrast
                && l.highlightRolloff == r.highlightRolloff && l.whitePoint == r.whitePoint
                && l.warmth == r.warmth && l.chroma == r.chroma && l.skinWarmth == r.skinWarmth
        }
    }

    public static let defaultProfile = PrintProfile(
        blackPoint: 6.0, shadowOpenness: 0.0, midtoneBrightness: 139.0, midtoneContrast: 15,
        highlightRolloff: 10.0, whitePoint: 235.0, warmth: 4.0 / 14.0, chroma: 0.168, skinWarmth: 0.10
    )

    /// Fritsch-Carlson monotone cubic Hermite spline (PCHIP) over `[0, 1] -> [0, 1]`.
    struct PrintToneCurve: Sendable, Equatable {
        let xs: [Double], ys: [Double], tangents: [Double]

        init(knots: [(x: Double, y: Double)], fixedTangents: [(x: Double, value: Double)] = []) {
            let cleaned = knots.compactMap { k -> (x: Double, y: Double)? in
                (k.x.isFinite && k.y.isFinite) ? (min(max(k.x, 0), 1), min(max(k.y, 0), 1)) : nil
            }.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
            var merged: [(x: Double, y: Double)] = [(0, 0)]
            for k in cleaned where k.x > 1e-4 && k.x < 1 - 1e-4 {
                let last = merged[merged.count - 1]
                if k.x - last.x < 1e-4 {
                    if merged.count > 1 { merged[merged.count - 1] = (k.x, max(last.y, k.y)) }
                } else { merged.append((k.x, max(last.y, k.y))) }
            }
            merged.append((1, 1))
            let xs = merged.map(\.x)
            var ys = merged.map(\.y)
            for i in 1..<ys.count where ys[i] < ys[i - 1] { ys[i] = ys[i - 1] }
            ys[0] = 0; ys[ys.count - 1] = 1
            let n = xs.count
            var m = [Double](repeating: 0, count: n)
            if n == 2 {
                let s = (ys[1] - ys[0]) / max(xs[1] - xs[0], 1e-12)
                m = [s, s]
            } else {
                let h = (0..<(n - 1)).map { xs[$0 + 1] - xs[$0] }
                let d = (0..<(n - 1)).map { (ys[$0 + 1] - ys[$0]) / max(h[$0], 1e-12) }
                for k in 1..<(n - 1) where d[k - 1] > 0 && d[k] > 0 {
                    let w1 = 2 * h[k] + h[k - 1], w2 = h[k] + 2 * h[k - 1]
                    m[k] = (w1 + w2) / (w1 / d[k - 1] + w2 / d[k])
                }
                let d0 = ((2 * h[0] + h[1]) * d[0] - h[0] * d[1]) / max(h[0] + h[1], 1e-12)
                m[0] = (d0 <= 0 || d[0] <= 0) ? 0 : min(d0, 3 * d[0])
                let e = n - 2
                let dn = ((2 * h[e] + h[e - 1]) * d[e] - h[e] * d[e - 1]) / max(h[e] + h[e - 1], 1e-12)
                m[n - 1] = (dn <= 0 || d[e] <= 0) ? 0 : min(dn, 3 * d[e])
                for k in 0..<(n - 1) {
                    if d[k] <= 0 { m[k] = 0; m[k + 1] = 0; continue }
                    let a = m[k] / d[k], b = m[k + 1] / d[k], magSq = a * a + b * b
                    if magSq > 9 {
                        let tau = 3 / magSq.squareRoot()
                        m[k] = tau * a * d[k]; m[k + 1] = tau * b * d[k]
                    }
                }
            }
            for fixed in fixedTangents {
                if let i = xs.indices.min(by: { abs(xs[$0] - fixed.x) < abs(xs[$1] - fixed.x) }),
                   abs(xs[i] - fixed.x) < 1e-4, fixed.value.isFinite {
                    m[i] = max(0, fixed.value)
                }
            }
            self.xs = xs; self.ys = ys; self.tangents = m
        }

        func evaluate(_ x: Double) -> Double {
            guard x.isFinite else { return 0 }
            if x <= xs[0] { return ys[0] }
            let last = xs.count - 1
            if x >= xs[last] { return ys[last] }
            var lo = 0, hi = last - 1
            while lo < hi { let mid = (lo + hi + 1) / 2; if xs[mid] <= x { lo = mid } else { hi = mid - 1 } }
            let h = xs[lo + 1] - xs[lo]
            guard h > 0 else { return ys[lo] }
            let t = (x - xs[lo]) / h, t2 = t * t, t3 = t2 * t
            let y = (2 * t3 - 3 * t2 + 1) * ys[lo] + (t3 - 2 * t2 + t) * h * tangents[lo]
                + (-2 * t3 + 3 * t2) * ys[lo + 1] + (t3 - t2) * h * tangents[lo + 1]
            return min(max(y, ys[lo]), ys[lo + 1])
        }

        func evaluateCode(_ code: Double) -> Double { evaluate(code / 255.0) * 255.0 }
    }

    /// Smooth monotonic print response sampled at scene percentiles and fit with RPD sliders.
    struct PrintTone: Sendable {
        let curve: PrintToneCurve
        let black, shadow, mid, high, white: Float
        let upperMid: Float?
        let toeSeparationScale, shadowSeparationScale: Float
        let initial: Result

        static func lightness(_ code: Double) -> Float {
            Oklab.srgbToOklab(SIMD3(repeating: Float(code / 255))).L
        }

        init(stats s: FrameStats, scene: SceneProfile, profile p: PrintProfile, shadowOpenness: Double? = nil) {
            self.init(stats: s, scene: scene, print: p, shadowOpenness: shadowOpenness)
        }

        init(stats s: FrameStats, scene: SceneProfile, print style: PrintProfile, shadowOpenness: Double? = nil) {
            func c(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 255) : 0 }
            let x02 = c(s.y02), x25 = max(x02, c(s.y25)), x50 = max(x25, c(s.y50))
            let x95 = max(x50, c(s.y95)), x98 = max(x95, c(s.y98))
            let r05 = c(s.y05), r10 = c(s.y10), r75 = c(s.y75)
            let x05 = (r05 > x02 + 1e-3 && r05 < x25 - 1e-3) ? r05 : nil
            let x10 = (r10 > max(x02, r05) + 1e-3 && r10 < x25 - 1e-3) ? r10 : nil
            let x75 = (r75 > x50 + 1e-3 && r75 < x95 - 1e-3) ? r75 : nil
            let mood = max(scene.lowKeyWeight, scene.backlitWeight), key = scene.highKeyWeight
            let lowMid = min(style.midtoneBrightness, x50 + 10.0), brightMid = max(style.midtoneBrightness + 40, min(198, x50 + 6))
            let desired = style.midtoneBrightness + mood * (lowMid - style.midtoneBrightness) + key * (brightMid - style.midtoneBrightness)
            let yMid = min(desired, x50 + max(6, x50 * 1.5)), yBlk = min(yMid, style.blackPoint, x02)
            let hasSpan = (x25 - x02) > 1e-3, t = min(1, max(0, x25 / 110))
            let referenceOpenness = 0.0
            let effectiveOpenness = shadowOpenness ?? style.shadowOpenness
            let opennessDelta = effectiveOpenness - referenceOpenness
            let open = hasSpan ? referenceOpenness * (1 - t * t * (3 - 2 * t)) * (1 - 0.5 * mood) : 0
            let haze = min(12, max(0, x02 - style.blackPoint) * 0.35)
            let cd = min(6, max(-6, Double(style.midtoneContrast) * 0.20))
            let yShd = hasSpan ? min(yMid, max(yBlk, x25 + open - haze - cd * 0.5)) : yBlk
            let yWht = min(252, max(yMid, style.whitePoint + key * 6))
            let yHi = max(yMid, min(yWht - 4, yWht - max(4, style.highlightRolloff)))
            var knots: [(x: Double, y: Double)] = [(0, 0), (x02 / 255, yBlk / 255)]
            var y05Value: Double?
            var y10Value: Double?
            if let x05 {
                let rawToe = max(0, x05 - x02)
                y05Value = min(yShd, max(yBlk, yBlk + rawToe + open * 0.28 * min(1, rawToe / 6)))
            }
            if let x05, let x10, x10 < x25 - 1e-3 {
                let y05 = y05Value ?? yBlk
                let fraction = (x10 - x05) / max(x25 - x05, 1e-6)
                y10Value = y05 + (yShd - y05) * fraction
            }
            let nominalY05 = y05Value, nominalY10 = y10Value
            if let x05, let y05 = y05Value {
                knots.append((x05 / 255, y05 / 255))
            }
            if let x10, let y10 = y10Value, x10 < x25 - 1e-3 {
                knots.append((x10 / 255, y10 / 255))
            }
            knots += [(x25 / 255, yShd / 255), (x50 / 255, yMid / 255)]
            if let x75 {
                let base75 = yMid + ((x75 - x50) / max(x95 - x50, 1e-6)) * (yHi - yMid)
                let lo = min(yHi, yMid + 1), hi = max(yMid, yHi - 1)
                let existing = lo <= hi ? min(hi, max(lo, base75 + cd * 0.85)) : (yMid + yHi) * 0.5
                let positiveContrast = max(0, Double(style.midtoneContrast))
                let moodDamping = 1 - 0.35 * mood
                let centralSpanTarget = yShd + (x75 - x25) * (1 + positiveContrast * 0.006 * moodDamping)
                // Only expand the central [x25..x75] span upward when highlights have headroom below yHi;
                // when x95 already exceeds yHi (e.g. bright sun flare), keep upperMid proportional (`existing`)
                // so ClosedLoopSolver doesn't push positive `lights` into already-hot highlights.
                let highlightHeadroom = min(1.0, max(0.0, (yHi - x95 + 12.0) / 12.0))
                let blendedSpan = existing + (max(existing, centralSpanTarget) - existing) * highlightHeadroom
                let shoulderCap = max(yMid + 1, yHi - 2)
                let upperMidTarget = min(shoulderCap, blendedSpan)
                knots.append((x75 / 255, upperMidTarget / 255))
            }
            knots += [(x95 / 255, yHi / 255), (x98 / 255, yWht / 255), (1, 1)]
            let referenceCurve = PrintToneCurve(knots: knots)
            let fixedTangents = zip(referenceCurve.xs, referenceCurve.tangents).map { (x: $0.0, value: $0.1) }
            var sweptKnots = knots
            var hasToeChange = false
            if let x05, let x10, let y05Base = nominalY05, let y10Base = nominalY10,
               opennessDelta.isFinite, x25 - x02 >= 8, yShd - yBlk >= 4 {
                let inputQuality = min(1, max(0, min((x05 - x02) / 5, (x10 - x05) / 6)))
                let span = min(1, max(0, (yShd - yBlk) / 12)) * inputQuality
                let delta = min(max(opennessDelta, -12), 12) * span
                func tangent(_ code: Double) -> Double {
                    fixedTangents.first(where: { abs($0.x - code / 255) < 1e-6 })?.value ?? 0
                }
                let rises = [y05Base - yBlk, y10Base - y05Base, yShd - y10Base]
                let riseDeltas = [delta * 0.28, delta * 0.34, -delta * 0.62]
                let widths = [x05 - x02, x10 - x05, x25 - x10]
                let codes = [x02, x05, x10, x25]
                var fraction = 1.0
                if delta > 0 {
                    fraction = min(fraction, (yShd - y10Base) / max(delta * 0.62, 1e-12))
                } else if delta < 0 {
                    fraction = min(fraction, (y05Base - yBlk) / max(-delta * 0.28, 1e-12))
                }
                for i in 0..<3 where riseDeltas[i] < 0 {
                    let m0 = tangent(codes[i]), m1 = tangent(codes[i + 1])
                    let minRise = widths[i] * (m0 * m0 + m1 * m1).squareRoot() / 3
                    fraction = min(fraction, min(1, max(0, (rises[i] - minRise) / -riseDeltas[i])))
                }
                fraction = min(max(fraction, 0), 1)
                let safeY05 = y05Base + delta * 0.28 * fraction
                let safeY10 = y10Base + delta * 0.62 * fraction
                hasToeChange = abs(safeY05 - y05Base) > 1e-9 || abs(safeY10 - y10Base) > 1e-9
                for i in sweptKnots.indices {
                    if abs(sweptKnots[i].x - x05 / 255) < 1e-6 { sweptKnots[i].y = safeY05 / 255 }
                    if abs(sweptKnots[i].x - x10 / 255) < 1e-6 { sweptKnots[i].y = safeY10 / 255 }
                }
            }
            let built = hasToeChange ? PrintToneCurve(knots: sweptKnots, fixedTangents: fixedTangents) : referenceCurve
            self.curve = built
            let eBlk = built.evaluateCode(x02), eShd = built.evaluateCode(x25)
            let eMid = built.evaluateCode(x50), eHi = built.evaluateCode(x95), eWht = built.evaluateCode(x98)
            self.black = Self.lightness(eBlk); self.shadow = Self.lightness(eShd)
            self.mid = Self.lightness(eMid); self.high = Self.lightness(eHi); self.white = Self.lightness(eWht)
            self.upperMid = x75.flatMap { x in
                guard scene.highKeyWeight < 0.55, x - x50 >= 6, x95 - x >= 8 else { return nil }
                return Self.lightness(built.evaluateCode(x))
            }
            func sep(_ a: Double, _ b: Double, _ outA: Float) -> Float {
                let inL = Self.lightness(b) - Self.lightness(a), outL = Self.lightness(built.evaluateCode(b)) - outA
                return Float(min(1.15, max(0.90, inL > 1e-5 ? Double(outL / inL) : 0.90)))
            }
            if let x05, x05 - x02 > 1e-3 {
                self.toeSeparationScale = sep(x02, x05, self.black)
                self.shadowSeparationScale = (x10.map { $0 - x05 > 1e-3 } ?? false)
                    ? max(0.95, sep(x05, x10!, Self.lightness(built.evaluateCode(x05)))) : 0.90
            } else { self.toeSeparationScale = 0.90; self.shadowSeparationScale = 0.90 }
            self.initial = Result(
                brightness: snapTo5(min((eMid - x50) * 2, max(0, 250 - x98) * 2), range: -130...155),
                contrast: style.midtoneContrast, saturation: style.saturationSeed,
                lights: snapTo5(eHi - x95, range: -55...40),
                darks: snapTo5((eShd - x25) * 2, deadzone: 4, range: -25...20),
                whites: snapTo5(eWht - x98, range: -60...40),
                blacks: snapTo5(min(eBlk - x02, -haze) * 2.5, deadzone: 4, range: -55...0)
            )
        }
    }
}
