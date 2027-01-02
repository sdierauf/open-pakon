import Foundation
import simd
import PakonImageCore

extension AutoGrade {
    public struct FrameStats: Equatable, Sendable {
        public var y01, y02, y05, y10, y25, y50, y75, y90, y95, y98, y99: Double
        public var r50, g50, b50, r98, g98, b98, c50, c85: Double
        /// Estimated zero-centered log10 color cast (positive = channel is currently too strong).
        public var castR, castG, castB: Double
        /// Confidence in `[0.15, 1.0]` proportional to neutral midtone & highlight coverage.
        public var wbConfidence: Double
        /// Shadow- and highlight-zone neutral color casts and confidences.
        public var shadowCastR, shadowCastG, shadowCastB, shadowWbConfidence: Double
        public var highlightCastR, highlightCastG, highlightCastB, highlightWbConfidence: Double
        /// Scene composition fractions and spatial luma means.
        public var brightNeutralFrac, darkFrac, skyCoolFrac, warmSubjectFrac, foliageFrac: Double
        public var upperHalfMeanY, lowerHalfMeanY, centerMeanY: Double

        public init(
            y01: Double = 0, y02: Double = 0, y05: Double = 0, y10: Double = 0, y25: Double = 0,
            y50: Double = 128, y75: Double = 128, y90: Double = 255, y95: Double = 255, y98: Double = 255, y99: Double = 255,
            r50: Double = 128, g50: Double = 128, b50: Double = 128, r98: Double = 255, g98: Double = 255, b98: Double = 255,
            c50: Double = 0, c85: Double = 0,
            castR: Double = 0, castG: Double = 0, castB: Double = 0, wbConfidence: Double = 0.15,
            shadowCastR: Double = 0, shadowCastG: Double = 0, shadowCastB: Double = 0, shadowWbConfidence: Double = 0,
            highlightCastR: Double = 0, highlightCastG: Double = 0, highlightCastB: Double = 0, highlightWbConfidence: Double = 0,
            brightNeutralFrac: Double = 0, darkFrac: Double = 0, skyCoolFrac: Double = 0,
            warmSubjectFrac: Double = 0, foliageFrac: Double = 0,
            upperHalfMeanY: Double = 128, lowerHalfMeanY: Double = 128, centerMeanY: Double = 128
        ) {
            self.y01 = y01; self.y02 = y02; self.y05 = y05; self.y10 = y10; self.y25 = y25
            self.y50 = y50; self.y75 = y75; self.y90 = y90; self.y95 = y95; self.y98 = y98; self.y99 = y99
            self.r50 = r50; self.g50 = g50; self.b50 = b50; self.r98 = r98; self.g98 = g98; self.b98 = b98
            self.c50 = c50; self.c85 = c85
            self.castR = castR; self.castG = castG; self.castB = castB; self.wbConfidence = wbConfidence
            self.shadowCastR = shadowCastR; self.shadowCastG = shadowCastG; self.shadowCastB = shadowCastB; self.shadowWbConfidence = shadowWbConfidence
            self.highlightCastR = highlightCastR; self.highlightCastG = highlightCastG; self.highlightCastB = highlightCastB; self.highlightWbConfidence = highlightWbConfidence
            self.brightNeutralFrac = brightNeutralFrac; self.darkFrac = darkFrac; self.skyCoolFrac = skyCoolFrac
            self.warmSubjectFrac = warmSubjectFrac; self.foliageFrac = foliageFrac
            self.upperHalfMeanY = upperHalfMeanY; self.lowerHalfMeanY = lowerHalfMeanY; self.centerMeanY = centerMeanY
        }
    }

    public static func understandScene(_ s: FrameStats) -> SceneProfile { analyzeScene(s) }

    static func histogramPercentile(_ hist: [Int], total: Int, pct: Double) -> Double {
        guard total > 0 else { return 0 }
        let target = min(max(pct, 0), 100) / 100.0 * Double(total - 1)
        let loRank = Int(floor(target)), hiRank = min(total - 1, loRank + 1)
        var cum = 0, loVal = 0, hiVal = 0, gotLo = false
        for (v, c) in hist.enumerated() where c > 0 {
            cum += c
            if !gotLo && cum > loRank { loVal = v; gotLo = true }
            if cum > hiRank { hiVal = v; break }
        }
        return Double(loVal) + (target - Double(loRank)) * Double(hiVal - loVal)
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted(), m = s.count / 2
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) * 0.5
    }

    static func weightedMedian(_ pairs: [(value: Double, weight: Double)]) -> Double {
        let s = pairs.filter { $0.value.isFinite && $0.weight > 0 }.sorted { $0.value < $1.value }
        let total = s.reduce(0.0) { $0 + $1.weight }
        guard total > 0 else { return 0 }
        var cum = 0.0
        for p in s {
            cum += p.weight
            if cum >= total * 0.5 { return p.value }
        }
        return s.last!.value
    }

    static func snapTo5(_ value: Double, deadzone: Double = 8.0, range: ClosedRange<Int32>) -> Int32 {
        abs(value) < deadzone ? 0 : min(max(Int32((value / 5.0).rounded()) * 5, range.lowerBound), range.upperBound)
    }

    static func snapZeroCenteredRGB(
        _ r: Double, _ g: Double, _ b: Double,
        limit: Int32 = 200, deadzone: Double = 8.0, step: Int32 = 5
    ) -> (Int32, Int32, Int32) {
        let lim = Double(limit)
        let v0 = SIMD3<Double>(r, g, b)
        let c1 = simd_clamp(v0 - (v0.x + v0.y + v0.z) / 3, SIMD3(repeating: -lim), SIMD3(repeating: lim))
        let c2 = c1 - (c1.x + c1.y + c1.z) / 3
        return simd_abs(c2).max() < deadzone ? (0, 0, 0) : zeroSumQuantize(c2.x, c2.y, c2.z, limit: limit, step: step)
    }

    /// Quantizes already-centered RGB values to multiples of `step` within `-limit...limit`, preserving zero sum.
    static func zeroSumQuantize(
        _ r: Double, _ g: Double, _ b: Double, limit: Int32 = 500, step: Int32 = 1
    ) -> (Int32, Int32, Int32) {
        let safeStep = max(step, 1)
        let safeLimit = max(limit, 0)
        guard safeLimit > 0 else { return (0, 0, 0) }
        let s = Double(safeStep), lim = Double(safeLimit)
        func safeClamp(_ v: Double) -> Double {
            guard v.isFinite else { return 0 }
            return min(max(v, -lim), lim)
        }
        let raw = [safeClamp(r), safeClamp(g), safeClamp(b)]
        var ints = raw.map { min(max(Int32(($0 / s).rounded()) * safeStep, -safeLimit), safeLimit) }
        var sum = ints[0] + ints[1] + ints[2]
        for _ in 0..<24 where sum != 0 {
            let delta: Int32 = sum > 0 ? -safeStep : safeStep
            var bestIdx = -1, bestScore = -Double.infinity
            for i in 0..<3 where ints[i] + delta >= -safeLimit && ints[i] + delta <= safeLimit {
                let res = Double(ints[i]) - raw[i]
                let score = delta < 0 ? res : -res
                if score > bestScore { bestScore = score; bestIdx = i }
            }
            guard bestIdx >= 0 else { break }
            ints[bestIdx] += delta; sum += delta
        }
        return (ints[0], ints[1], ints[2])
    }

    private struct LogCastPool {
        var sum: SIMD3<Double> = .zero
        var w = 0.0
        mutating func add(_ logRGB: SIMD3<Double>, _ weight: Double) { sum += logRGB * weight; w += weight }
        var centeredCast: SIMD3<Double> {
            let m = sum / w
            return m - (m.x + m.y + m.z) / 3
        }
    }

    public static func analyze(image: ImageU8) -> FrameStats {
        let rows = image.rows, cols = image.cols, ch = image.channels
        guard rows > 0, cols > 0, ch > 0, image.data.count >= rows * cols * ch else { return FrameStats() }

        let roi = detectActiveROI(image: image)
        let roiW = roi.x1 - roi.x0, roiH = roi.y1 - roi.y0
        let step = (roiW * roiH > 120_000) ? 2 : 1
        let upperEnd = roi.y0 + Int((Double(roiH) * 0.45).rounded())
        let skyEnd = roi.y0 + (roiH * 6) / 10
        let lowerStart = roi.y1 - Int((Double(roiH) * 0.45).rounded())
        let cx0 = roi.x0 + roiW / 4, cx1 = roi.x1 - roiW / 4
        let cy0 = roi.y0 + roiH / 4, cy1 = roi.y1 - roiH / 4

        var yH = [Int](repeating: 0, count: 256), rH = yH, gH = yH, bH = yH, cH = yH
        var shPool = LogCastPool(), midPool = LogCastPool(), midAll = LogCastPool()
        var hiPool = LogCastPool(), hiAll = LogCastPool()
        var brightNeutral = 0, dark = 0, skyCool = 0, warmSubj = 0, foliage = 0
        var upperY = 0.0, lowerY = 0.0, centerY = 0.0
        var upperN = 0, lowerN = 0, centerN = 0, samples = 0
        let inv255 = 1.0 / 255.0

        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var y = roi.y0
            while y < roi.y1 {
                let rowOff = y * cols * ch
                let inUp = y < upperEnd, inSkyZone = y < skyEnd, inLo = y >= lowerStart, inCY = y >= cy0 && y < cy1
                var x = roi.x0
                while x < roi.x1 {
                    let off = rowOff + x * ch
                    let r: Int, g: Int, b: Int, luma: Int, chroma: Int
                    if ch >= 3 {
                        r = Int(ptr[off]); g = Int(ptr[off + 1]); b = Int(ptr[off + 2])
                        luma = min(255, (54 * r + 183 * g + 19 * b) >> 8)
                        let mx = max(r, max(g, b)), mn = min(r, min(g, b))
                        chroma = mx - mn
                        let relC = Double(chroma) / Double(max(mx, 24))
                        let isSky = inSkyZone && b > r + 25 && b > g + 6 && luma >= 90
                        if luma >= 148 && relC < 0.11 && abs(r - b) <= 18 && abs(g - r) <= 14 { brightNeutral += 1 }
                        if luma < 45 { dark += 1 }
                        if isSky { skyCool += 1 }
                        else if r > g + 12 && r > b + 20 && luma >= 50 && luma <= 230 { warmSubj += 1 }
                        else if g > r + 8 && g > b + 12 && luma >= 35 && luma <= 200 { foliage += 1 }

                        let inSh = luma >= 18 && luma <= 95
                        let inMid = luma >= 45 && luma <= 215
                        let inHi = luma >= 160 && luma <= 248 && mx < 253
                        if inSh || inMid || inHi {
                            let lr = SIMD3<Double>(
                                log10(max(Double(r), 2) * inv255),
                                log10(max(Double(g), 2) * inv255),
                                log10(max(Double(b), 2) * inv255)
                            )
                            let t18 = relC / 0.18, w18 = exp(-(t18 * t18))
                            if inSh { shPool.add(lr, w18) }
                            if inMid {
                                midAll.add(lr, w18)
                                if !isSky { midPool.add(lr, w18) }
                            }
                            if inHi {
                                let t20 = relC / 0.20, w20 = exp(-(t20 * t20))
                                hiAll.add(lr, w20)
                                if !isSky { hiPool.add(lr, w20) }
                            }
                        }
                    } else {
                        let v = Int(ptr[off])
                        r = v; g = v; b = v; luma = v; chroma = 0
                        if luma >= 145 { brightNeutral += 1 }
                        if luma < 45 { dark += 1 }
                    }
                    if inUp { upperY += Double(luma); upperN += 1 }
                    if inLo { lowerY += Double(luma); lowerN += 1 }
                    if inCY && x >= cx0 && x < cx1 { centerY += Double(luma); centerN += 1 }
                    yH[luma] += 1; rH[r] += 1; gH[g] += 1; bH[b] += 1; cH[chroma] += 1
                    samples += 1; x += step
                }
                y += step
            }
        }
        guard samples > 0 else { return FrameStats() }

        func yp(_ p: Double) -> Double { histogramPercentile(yH, total: samples, pct: p) }
        let y50 = yp(50)
        let r50 = histogramPercentile(rH, total: samples, pct: 50)
        let g50 = histogramPercentile(gH, total: samples, pct: 50)
        let b50 = histogramPercentile(bH, total: samples, pct: 50)
        let r98 = histogramPercentile(rH, total: samples, pct: 98)
        let g98 = histogramPercentile(gH, total: samples, pct: 98)
        let b98 = histogramPercentile(bH, total: samples, pct: 98)
        let c50 = histogramPercentile(cH, total: samples, pct: 50) * inv255
        let c85 = histogramPercentile(cH, total: samples, pct: 85) * inv255
        let invN = 1.0 / Double(samples)
        let skyFrac = Double(skyCool) * invN

        var cast = SIMD3<Double>.zero, shCast = SIMD3<Double>.zero, hiCast = SIMD3<Double>.zero
        var wbConf = 0.15, shConf = 0.0, hiConf = 0.0
        if ch >= 3 {
            let effMid = midPool.w * invN >= 0.04 ? midPool : midAll
            let effHi = hiPool.w * invN >= 0.02 ? hiPool : hiAll
            let shF = shPool.w * invN, midF = effMid.w * invN, hiF = effHi.w * invN
            if shF >= 0.015 { shCast = shPool.centeredCast; shConf = min(1, shF / 0.12) }
            if hiF >= 0.008 { hiCast = effHi.centeredCast; hiConf = min(1, hiF / 0.08) }
            let midValid = midF >= 0.02, hiValid = hiF >= 0.008
            if midValid || hiValid {
                wbConf = min(1, max(0.15, min(1, midF / 0.22) * 0.70 + min(1, hiF / 0.05) * 0.30))
                if midValid && hiValid {
                    cast = 0.80 * effMid.centeredCast + 0.20 * hiCast
                } else {
                    cast = midValid ? effMid.centeredCast : hiCast
                }
            } else {
                let lv = SIMD3<Double>(log10(max(r50, 4) * inv255), log10(max(g50, 4) * inv255), log10(max(b50, 4) * inv255))
                cast = (lv - (lv.x + lv.y + lv.z) / 3) * 0.5
            }
        }

        return FrameStats(
            y01: yp(1), y02: yp(2), y05: yp(5), y10: yp(10), y25: yp(25),
            y50: y50, y75: yp(75), y90: yp(90), y95: yp(95), y98: yp(98), y99: yp(99),
            r50: r50, g50: g50, b50: b50, r98: r98, g98: g98, b98: b98, c50: c50, c85: c85,
            castR: cast.x, castG: cast.y, castB: cast.z, wbConfidence: wbConf,
            shadowCastR: shCast.x, shadowCastG: shCast.y, shadowCastB: shCast.z, shadowWbConfidence: shConf,
            highlightCastR: hiCast.x, highlightCastG: hiCast.y, highlightCastB: hiCast.z, highlightWbConfidence: hiConf,
            brightNeutralFrac: Double(brightNeutral) * invN, darkFrac: Double(dark) * invN,
            skyCoolFrac: skyFrac, warmSubjectFrac: Double(warmSubj) * invN, foliageFrac: Double(foliage) * invN,
            upperHalfMeanY: upperN > 0 ? upperY / Double(upperN) : y50,
            lowerHalfMeanY: lowerN > 0 ? lowerY / Double(lowerN) : y50,
            centerMeanY: centerN > 0 ? centerY / Double(centerN) : y50
        )
    }

    public static func solve(
        frames: [(index: Int, stats: FrameStats)],
        isGrey: Bool
    ) -> [Int: Result] {
        guard !frames.isEmpty else { return [:] }
        let p = defaultProfile, scenes = frames.map { understandScene($0.stats) }
        return isGrey ? greyEstimates(frames: frames, scenes: scenes, profile: p)
            : colorEstimates(frames: frames, scenes: scenes, profile: p)
    }

    private static func greyEstimates(
        frames: [(index: Int, stats: FrameStats)], scenes: [SceneProfile], profile p: PrintProfile
    ) -> [Int: Result] {
        let seeds = frames.indices.map { PrintTone(stats: frames[$0].stats, scene: scenes[$0], profile: p).initial }
        let n = frames.count
        let pooledB = n > 1 ? median(seeds.map { Double($0.brightness) }) : 0
        let pooledC = n > 1 ? median(seeds.map { Double($0.contrast) }) : 0
        var out: [Int: Result] = [:]
        out.reserveCapacity(n)
        for i in 0..<n {
            let s = seeds[i], kw = max(scenes[i].highKeyWeight, scenes[i].backlitWeight)
            let bW = 0.30 - 0.20 * kw, cW = 0.38 - 0.23 * kw
            out[frames[i].index] = Result(
                brightness: n > 1 ? snapTo5(bW * pooledB + (1 - bW) * Double(s.brightness), range: -180...240) : s.brightness,
                contrast: n > 1 ? snapTo5(cW * pooledC + (1 - cW) * Double(s.contrast), range: -120...220) : s.contrast,
                saturation: 0, lights: s.lights, darks: s.darks, whites: s.whites, blacks: s.blacks
            )
        }
        return out
    }

    /// Lightweight public stats-only API. Roll Auto uses the richer illuminant model in solveV2 directly.
    private static func colorEstimates(
        frames: [(index: Int, stats: FrameStats)], scenes: [SceneProfile], profile p: PrintProfile
    ) -> [Int: Result] {
        typealias RGB = SIMD3<Double>
        func pooled(_ vals: [RGB], _ ws: [Double]) -> RGB {
            let rgb = RGB(
                weightedMedian(vals.indices.map { (vals[$0].x, ws[$0]) }),
                weightedMedian(vals.indices.map { (vals[$0].y, ws[$0]) }),
                weightedMedian(vals.indices.map { (vals[$0].z, ws[$0]) })
            )
            return rgb - (rgb.x + rgb.y + rgb.z) / 3
        }
        let stats = frames.map(\.stats)
        let casts = stats.map { RGB($0.castR, $0.castG, $0.castB) }
        let shared = pooled(casts, stats.map(\.wbConfidence))
        let base = min(0.76, 0.48 + 0.056 * Double(min(frames.count - 1, 5)))
        let adapted: [RGB] = stats.indices.map { i in
            let conf = stats[i].wbConfidence
            if frames.count == 1 { return casts[i] * (0.8 * (0.45 + 0.55 * conf)) }
            let relax = min(0.32, max(0, (simd_abs(casts[i] - shared).max() - 0.035) * 2.6))
            let w = min(0.92, max(0.38, base + (1 - conf) * 0.22 - relax * conf))
            return (shared * w + casts[i] * (1 - w)) * 0.8
        }
        let res = stats.indices.map { RGB(stats[$0].highlightCastR, stats[$0].highlightCastG, stats[$0].highlightCastB) - adapted[$0] }
        let ws = stats.map(\.highlightWbConfidence)
        let poolHi = frames.count > 1 && ws.contains { $0 > 0.05 }
        let hiPool = pooled(res, ws), c85 = median(stats.map(\.c85))
        let warmth = p.warmth * 14
        var out: [Int: Result] = [:]
        for i in frames.indices {
            let s = stats[i]
            var r = PrintTone(stats: s, scene: scenes[i], profile: p).initial
            let wb = adapted[i] * -1100 + RGB(warmth, 0, -warmth)
            (r.red, r.green, r.blue) = snapZeroCenteredRGB(wb.x, wb.y, wb.z, limit: 200)
            let w = 0.55 + (1 - ws[i]) * 0.35
            let hi = poolHi ? (hiPool * w + res[i] * (1 - w)) * (0.5 + 0.5 * ws[i]) : res[i] * (0.85 * ws[i])
            let h = hi * -2800
            (r.highlightRed, r.highlightGreen, r.highlightBlue) = snapZeroCenteredRGB(h.x, h.y, h.z, limit: 120, deadzone: 6)
            let sh = RGB(s.shadowCastR, s.shadowCastG, s.shadowCastB) - adapted[i]
            let d = sh * (-650 * 0.55 * s.shadowWbConfidence)
            (r.shadowRed, r.shadowGreen, r.shadowBlue) = snapZeroCenteredRGB(d.x, d.y, d.z, limit: 100, deadzone: 6)
            let chroma = (s.c85 + c85) / 2
            if chroma < 0.26 { r.saturation = min(3, r.saturation + 1) }
            if chroma > 0.45 { r.saturation = max(1, r.saturation - 1) }
            out[frames[i].index] = r
        }
        return out
    }
}
