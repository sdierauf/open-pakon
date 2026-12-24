import Foundation
import simd
import PakonImageCore

/// Multi-illuminant color constancy combining Shades of Grey, Grey Edge, bright neutral specular anchor,
/// sky/skin exclusions, Planckian CCT/Duv estimation, and orthogonal `MoodMode` adaptation.
public enum ColorConstancy {
    public struct IlluminantEstimate: Equatable, Sendable {
        public var illuminantRGB: SIMD3<Float>
        public var logCastR, logCastG, logCastB: Double
        public var cctKelvin, tintDuv, confidence: Double
        public var shadesOfGreyWeight, greyEdgeWeight, specularAnchorWeight: Double
        public var shadowCast, highlightCast: SIMD3<Double>
        public var shadowConfidence, highlightConfidence, skinExcludedFraction: Double
        public var logCast: SIMD3<Double> { SIMD3(logCastR, logCastG, logCastB) }

        public init(
            illuminantRGB: SIMD3<Float> = SIMD3(1, 1, 1),
            logCastR: Double = 0, logCastG: Double = 0, logCastB: Double = 0,
            cctKelvin: Double = 5500, tintDuv: Double = 0, confidence: Double = 0.5,
            shadesOfGreyWeight: Double = 0.5, greyEdgeWeight: Double = 0.3, specularAnchorWeight: Double = 0.2,
            shadowCast: SIMD3<Double> = .zero, highlightCast: SIMD3<Double> = .zero,
            shadowConfidence: Double = 0, highlightConfidence: Double = 0, skinExcludedFraction: Double = 0
        ) {
            self.illuminantRGB = illuminantRGB
            self.logCastR = logCastR; self.logCastG = logCastG; self.logCastB = logCastB
            self.cctKelvin = cctKelvin; self.tintDuv = tintDuv; self.confidence = confidence
            self.shadesOfGreyWeight = shadesOfGreyWeight; self.greyEdgeWeight = greyEdgeWeight
            self.specularAnchorWeight = specularAnchorWeight
            self.shadowCast = shadowCast; self.highlightCast = highlightCast
            self.shadowConfidence = shadowConfidence; self.highlightConfidence = highlightConfidence
            self.skinExcludedFraction = skinExcludedFraction
        }
    }

    // Orthonormal basis for zero-sum log10 plane: CCT (R-B) and Tint (G-M).
    private static let cctBasis = SIMD3<Double>(1.0 / 2.0.squareRoot(), 0.0, -1.0 / 2.0.squareRoot())
    private static let tintBasis = SIMD3<Double>(-1.0 / 6.0.squareRoot(), 2.0 / 6.0.squareRoot(), -1.0 / 6.0.squareRoot())

    // Krystek (1985) CIE 1960 UCS Planckian locus (1667K–20000K, uniform in mireds).
    private static let planckianTable: [(u: Double, v: Double)] = {
        let mMin = 1_000_000.0 / 20_000.0, mMax = 1_000_000.0 / 1_667.0
        return (0...96).map { i in
            let t = 1_000_000.0 / (mMin + (mMax - mMin) * (Double(i) / 96.0)), tt = t * t
            return (
                (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * tt) / (1.0 + 8.42420235e-4 * t + 7.08145163e-7 * tt),
                (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * tt) / (1.0 - 2.89741816e-5 * t + 1.61456053e-7 * tt)
            )
        }
    }()

    @inline(__always) private static func zeroCenter(_ v: SIMD3<Double>) -> SIMD3<Double> { v - (v.x + v.y + v.z) / 3.0 }
    @inline(__always) private static func pow3(_ v: SIMD3<Double>, _ p: Double) -> SIMD3<Double> { SIMD3(pow(v.x, p), pow(v.y, p), pow(v.z, p)) }

    private static func chromaticity(_ rgb: SIMD3<Float>) -> (x: Double, y: Double, u: Double, v: Double) {
        let c = simd_max(SIMD3<Double>(rgb), SIMD3(repeating: 1e-6))
        let X = simd_dot(c, SIMD3(0.4124564, 0.3575761, 0.1804375))
        let Y = simd_dot(c, SIMD3(0.2126729, 0.7151522, 0.0721750))
        let Z = simd_dot(c, SIMD3(0.0193339, 0.1191920, 0.9503041))
        let s = max(X + Y + Z, 1e-9), d = max(X + 15.0 * Y + 3.0 * Z, 1e-9)
        return (X / s, Y / s, 4.0 * X / d, 6.0 * Y / d)
    }

    /// Correlated Color Temperature in Kelvin (McCamy approximation), clamped `[1800, 15000]`.
    public static func estimateCCTKelvin(fromLinearRGB rgb: SIMD3<Float>) -> Double {
        let (x, y, _, _) = chromaticity(rgb)
        guard abs(0.1858 - y) > 1e-6 else { return 6500.0 }
        let n = (x - 0.3320) / (0.1858 - y)
        let cct = ((449.0 * n + 3525.0) * n + 6823.3) * n + 5520.33
        return cct.isFinite ? min(max(cct, 1800.0), 15000.0) : 6500.0
    }

    /// Signed Duv tint distance from the Planckian locus (positive = green, negative = magenta).
    public static func estimateDuv(fromLinearRGB rgb: SIMD3<Float>) -> Double {
        let (_, _, u, v) = chromaticity(rgb)
        let best = planckianTable.min {
            (u - $0.u) * (u - $0.u) + (v - $0.v) * (v - $0.v) < (u - $1.u) * (u - $1.u) + (v - $1.v) * (v - $1.v)
        }!
        let d = ((u - best.u) * (u - best.u) + (v - best.v) * (v - best.v)).squareRoot()
        return v >= best.v ? d : -d
    }

    private static func normalizeIlluminant(_ raw: SIMD3<Double>) -> (rgb: SIMD3<Float>, logCast: SIMD3<Double>) {
        let c = simd_max(raw, SIMD3(repeating: 1e-5))
        let z = zeroCenter(SIMD3(log10(c.x), log10(c.y), log10(c.z)))
        return (SIMD3(Float(pow(10.0, z.x)), Float(pow(10.0, z.y)), Float(pow(10.0, z.z))), z)
    }

    private static func linearFromGammaLog(_ logCast: SIMD3<Double>) -> SIMD3<Float> {
        let l = logCast * 2.2
        return normalizeIlluminant(SIMD3(pow(10.0, l.x), pow(10.0, l.y), pow(10.0, l.z))).rgb
    }

    /// Applies `MoodMode` adaptation independently along orthogonal CCT (R-B) and Tint (G-M) axes.
    public static func applyMoodAdaptation(logCast: SIMD3<Double>, moodMode: AutoGrade.MoodMode) -> SIMD3<Double> {
        let z = zeroCenter(logCast)
        return zeroCenter(cctBasis * (simd_dot(z, cctBasis) * moodMode.cctAdaptationFactor)
            + tintBasis * (simd_dot(z, tintBasis) * moodMode.tintAdaptationFactor))
    }

    @inline(__always)
    private static func sampleMask(_ mask: [Float]?, w: Int, h: Int, x: Int, y: Int, cols: Int, rows: Int) -> Float {
        guard let mask, w > 0, h > 0, mask.count >= w * h else { return 0 }
        return mask[min(h - 1, max(0, (y * h) / max(rows, 1))) * w + min(w - 1, max(0, (x * w) / max(cols, 1)))]
    }

    private struct Pool {
        var sum = SIMD3<Double>.zero, count = 0
        @inline(__always) mutating func add(_ v: SIMD3<Double>) { sum += v; count += 1 }
        func logCast(invP: Double) -> SIMD3<Double> {
            normalizeIlluminant(pow3(simd_max(sum / Double(count), SIMD3(repeating: 1e-18)), invP)).logCast
        }
    }

    // Three pools: all, neutral non-sky, and clean (also excluding skin when trusted).
    private struct PoolBank {
        var all = Pool(), noSkyNeutral = Pool(), clean = Pool()
        @inline(__always)
        mutating func record(_ v: SIMD3<Double>, isNeutralNoSky: Bool, isSkin: Bool) {
            all.add(v)
            if isNeutralNoSky {
                noSkyNeutral.add(v)
                if !isSkin { clean.add(v) }
            }
        }
        func select(trustSkin: Bool, enough: (Int) -> Bool) -> Pool {
            if trustSkin && enough(clean.count) { return clean }
            return enough(noSkyNeutral.count) ? noSkyNeutral : all
        }
    }

    /// Estimates scene illuminant from an `ImageU8` using Shades of Grey, Grey Edge,
    /// bright neutral specular anchor, and sky/skin/saturation exclusions.
    public static func estimate(
        image: ImageU8,
        stats: AutoGrade.FrameStats? = nil,
        semantic: AutoGrade.SemanticFrameContext? = nil,
        minkowskiP: Double = 2.0,
        greyEdgeP: Double = 4.0
    ) -> IlluminantEstimate {
        let rows = image.rows, cols = image.cols, ch = image.channels
        guard rows >= 4, cols >= 4, ch >= 3, image.data.count >= rows * cols * ch else {
            return estimate(from: stats ?? AutoGrade.FrameStats())
        }
        let roi = AutoGrade.detectActiveROI(image: image)
        let x0 = min(roi.x0, cols - 2), x1 = min(cols, max(x0 + 2, roi.x1))
        let y0 = min(roi.y0, rows - 2), y1 = min(rows, max(y0 + 2, roi.y1))
        let step = ((x1 - x0) * (y1 - y0) > 80_000) ? 2 : 1

        let lut = Oklab.srgbU8ToLinearLUT
        let skinMask = semantic?.skinMask, skyMask = semantic?.skyMask
        let maskW = semantic?.maskWidth ?? 0, maskH = semantic?.maskHeight ?? 0
        let hasNoVisionSkin = semantic.map { !$0.hasFaces || $0.skinFraction < 0.005 } ?? false
        let hasVisionSkinMask = skinMask != nil && maskW > 0 && maskH > 0
        // Exclude vivid surfaces (sky, foliage, signs) while keeping neutral surfaces under strong global casts (up to ~2700K tungsten).
        let maxNeutralRelChroma = 0.55

        @inline(__always)
        func flags(_ ri: Int, _ gi: Int, _ bi: Int, _ x: Int, _ y: Int) -> (skin: Bool, sky: Bool) {
            let luma = (54 * ri + 183 * gi + 19 * bi) >> 8
            let isSkin = hasNoVisionSkin ? false : hasVisionSkinMask
                ? sampleMask(skinMask, w: maskW, h: maskH, x: x, y: y, cols: cols, rows: rows) > 0.35
                : Oklab.skinLocusWeight(Oklab.linearToOklab(SIMD3(lut[ri], lut[gi], lut[bi]))) > 0.45
            let extSky = sampleMask(skyMask, w: maskW, h: maskH, x: x, y: y, cols: cols, rows: rows)
            let isSky = extSky > 0.35 || (bi > ri + 25 && bi > gi + 6 && luma >= 90)
            return (isSkin, isSky)
        }

        var sog = PoolBank(), ge = PoolBank()
        var specSum = SIMD3<Double>.zero, specW = 0.0
        var hiCands: [(log: SIMD3<Double>, isNeutralNoSky: Bool)] = [], shCands: [SIMD3<Double>] = []
        let cap = min(4096, max(64, ((x1 - x0) / step) * ((y1 - y0) / step) / 3))
        hiCands.reserveCapacity(cap); shCands.reserveCapacity(cap)
        var skinExcluded = 0, totalSamples = 0, neutralMidCount = 0
        let inv255 = 1.0 / 255.0

        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            let rowStride = cols * ch
            for y in stride(from: y0, to: y1, by: step) {
                let rOff = y * rowStride, rOffY = min(y + step, rows - 1) * rowStride
                for x in stride(from: x0, to: x1, by: step) {
                    let off = rOff + x * ch
                    let ri = Int(ptr[off]), gi = Int(ptr[off + 1]), bi = Int(ptr[off + 2])
                    totalSamples += 1
                    let mx = max(ri, max(gi, bi)), mn = min(ri, min(gi, bi))
                    if mx >= 254 || mx < 8 { continue }

                    let luma = (54 * ri + 183 * gi + 19 * bi) >> 8
                    let lin = SIMD3<Double>(Double(lut[ri]), Double(lut[gi]), Double(lut[bi]))
                    let relChroma = Double(mx - mn) / Double(max(mx, 24))
                    let isNeutral = relChroma <= maxNeutralRelChroma
                    let f = flags(ri, gi, bi, x, y)
                    let isNeutralNoSky = isNeutral && !f.sky

                    if f.skin { skinExcluded += 1 }
                    if relChroma < 0.18 && luma >= 45 && luma <= 215 && !f.sky && !f.skin { neutralMidCount += 1 }

                    sog.record(pow3(simd_max(lin, SIMD3(repeating: 1e-6)), minkowskiP),
                               isNeutralNoSky: isNeutralNoSky, isSkin: f.skin)

                    let xN = min(x + step, cols - 1), yN = min(y + step, rows - 1)
                    let ox = rOff + xN * ch, oy = rOffY + x * ch
                    let rx = Int(ptr[ox]), gxB = Int(ptr[ox + 1]), bx = Int(ptr[ox + 2])
                    let ry = Int(ptr[oy]), gyB = Int(ptr[oy + 1]), by = Int(ptr[oy + 2])
                    if rx < 254 && gxB < 254 && bx < 254 && ry < 254 && gyB < 254 && by < 254 {
                        let gx = SIMD3<Double>(Double(lut[rx]), Double(lut[gxB]), Double(lut[bx])) - lin
                        let gy = SIMD3<Double>(Double(lut[ry]), Double(lut[gyB]), Double(lut[by])) - lin
                        let e2 = gx * gx + gy * gy, maxE2 = e2.max()
                        if maxE2 > 0.008 * 0.008 && maxE2 < 0.75 * 0.75 {
                            let rcX = Double(max(rx, max(gxB, bx)) - min(rx, min(gxB, bx))) / Double(max(max(rx, max(gxB, bx)), 24))
                            let rcY = Double(max(ry, max(gyB, by)) - min(ry, min(gyB, by))) / Double(max(max(ry, max(gyB, by)), 24))
                            let fx = f.sky ? f : flags(rx, gxB, bx, xN, y)
                            let fy = f.sky ? f : flags(ry, gyB, by, x, yN)
                            ge.record(pow3(e2, 0.5 * greyEdgeP),
                                      isNeutralNoSky: isNeutralNoSky && !fx.sky && !fy.sky
                                          && rcX <= maxNeutralRelChroma && rcY <= maxNeutralRelChroma,
                                      isSkin: f.skin || fx.skin || fy.skin)
                        }
                    }

                    if luma >= 182 && luma <= 248 && relChroma < 0.24 && !f.skin && !f.sky {
                        let t = relChroma / 0.24, w = exp(-(t * t)) * (Double(luma) * inv255)
                        specSum += w * lin; specW += w
                    }
                    let inSh = luma >= 28 && luma <= 95 && !f.sky, inHi = luma >= 160 && luma <= 248
                    if (inSh || inHi) && !f.skin {
                        let lg = SIMD3(log10(max(Double(ri), 2.0) * inv255),
                                       log10(max(Double(gi), 2.0) * inv255),
                                       log10(max(Double(bi), 2.0) * inv255))
                        if inSh { shCands.append(lg) }
                        if inHi { hiCands.append((lg, isNeutralNoSky)) }
                    }
                }
            }
        }

        let invTotal = 1.0 / Double(max(totalSamples, 1))
        let skinFrac = Double(skinExcluded) * invTotal
        let trustSkin = hasVisionSkinMask || skinFrac <= 0.35
        let sogEnough: (Int) -> Bool = { Double($0) * invTotal >= 0.08 }
        let invP = 1.0 / minkowskiP

        let sogPool = sog.select(trustSkin: trustSkin, enough: sogEnough)
        let gePool = ge.select(trustSkin: trustSkin, enough: { $0 >= 24 })
        let sogValid = sogPool.count >= 16, geValid = gePool.count >= 16
        let sogVec = sogValid ? sogPool.logCast(invP: invP) : .zero
        let geVec = geValid ? gePool.logCast(invP: 1.0 / greyEdgeP) : .zero
        let specValid = specW * invTotal >= 0.012
        let specVec = specValid ? normalizeIlluminant(specSum / specW).logCast : .zero

        var wSOG = sogValid ? 0.62 : 0.0, wGE = geValid ? 0.20 : 0.0
        var wSpec = (specValid && (!sogValid || simd_length(specVec - sogVec) < 0.22)) ? 0.18 : 0.0
        if wSpec > 0 && neutralMidCount == 0 && (stats?.wbConfidence ?? 0) < 0.32 { wSpec = 0.40 }
        let wSum = wSOG + wGE + wSpec
        guard wSum > 1e-6 else { return estimate(from: stats ?? AutoGrade.FrameStats()) }
        wSOG /= wSum; wGE /= wSum; wSpec /= wSum

        // Scale linear Minkowski log10 cast to gamma-2.2/sRGB scale matching FrameStats.castR/G/B.
        var fusedLog = zeroCenter((sogVec * wSOG + geVec * wGE + specVec * wSpec) / 2.2)

        if let st = stats, st.wbConfidence >= 0.32 {
            let stCast = SIMD3(st.castR, st.castG, st.castB)
            // Under strong global casts, AutoGrade.analyze's narrow chroma Gaussian can lock onto opposite-colored surfaces.
            let agree = simd_length(fusedLog) >= 0.095 ? max(0.0, 1.0 - max(0.0, simd_length(fusedLog - stCast) - 0.025) / 0.045) : 1.0
            let stWeight = min(0.60, max(0.0, (st.wbConfidence - 0.18) / 0.48)) * agree
            if stWeight > 1e-4 { fusedLog = zeroCenter(fusedLog * (1.0 - stWeight) + stCast * stWeight) }
        }

        let linIllum = linearFromGammaLog(fusedLog)

        func zoneCast(_ cands: [SIMD3<Double>], sigma: Double, minFrac: Double, confScale: Double) -> (SIMD3<Double>, Double) {
            var sum = SIMD3<Double>.zero, wSum = 0.0
            for c in cands {
                let d = simd_abs(zeroCenter(c) - fusedLog).max() / sigma, w = exp(-(d * d))
                sum += w * c; wSum += w
            }
            let frac = wSum * invTotal
            return frac >= minFrac ? (zeroCenter(sum / wSum), min(1.0, frac / confScale)) : (.zero, 0.0)
        }
        let (shCast, shConf) = zoneCast(shCands, sigma: 0.050, minFrac: 0.015, confScale: 0.12)
        let hiNS = zoneCast(hiCands.compactMap { $0.isNeutralNoSky ? $0.log : nil }, sigma: 0.060, minFrac: 0.015, confScale: 0.08)
        let (hiCast, hiConf) = hiNS.1 > 0 ? hiNS : zoneCast(hiCands.map(\.log), sigma: 0.060, minFrac: 0.008, confScale: 0.08)

        let baseConf = min(1.0, Double(neutralMidCount) * invTotal / 0.22) * 0.55
            + min(1.0, (specW * invTotal) / 0.05) * 0.25 + (geValid ? 0.20 : 0.0)
        let agree = (sogValid && geValid) ? max(0.35, 1.0 - simd_length(sogVec - geVec) * 1.4) : 1.0
        return IlluminantEstimate(
            illuminantRGB: linIllum, logCastR: fusedLog.x, logCastG: fusedLog.y, logCastB: fusedLog.z,
            cctKelvin: estimateCCTKelvin(fromLinearRGB: linIllum), tintDuv: estimateDuv(fromLinearRGB: linIllum),
            confidence: min(1.0, max(0.15, baseConf * (0.55 + 0.45 * agree))),
            shadesOfGreyWeight: wSOG, greyEdgeWeight: wGE, specularAnchorWeight: wSpec,
            shadowCast: shCast, highlightCast: hiCast,
            shadowConfidence: shConf, highlightConfidence: hiConf, skinExcludedFraction: skinFrac
        )
    }

    /// Fallback estimator when only `AutoGrade.FrameStats` are available.
    public static func estimate(from stats: AutoGrade.FrameStats) -> IlluminantEstimate {
        let linIllum = linearFromGammaLog(SIMD3(stats.castR, stats.castG, stats.castB))
        return IlluminantEstimate(
            illuminantRGB: linIllum, logCastR: stats.castR, logCastG: stats.castG, logCastB: stats.castB,
            cctKelvin: estimateCCTKelvin(fromLinearRGB: linIllum), tintDuv: estimateDuv(fromLinearRGB: linIllum),
            confidence: min(1.0, max(0.15, stats.wbConfidence)),
            shadesOfGreyWeight: 1.0, greyEdgeWeight: 0.0, specularAnchorWeight: 0.0,
            shadowCast: SIMD3(stats.shadowCastR, stats.shadowCastG, stats.shadowCastB),
            highlightCast: SIMD3(stats.highlightCastR, stats.highlightCastG, stats.highlightCastB),
            shadowConfidence: stats.shadowWbConfidence, highlightConfidence: stats.highlightWbConfidence
        )
    }
}
