import Foundation
import simd
import PakonImageCore

/// Multi-illuminant color constancy combining Shades of Grey (Minkowski p-norm),
/// Grey Edge (1st-order spatial gradients), bright neutral specular anchor,
/// skin/sky exclusion, Planckian/daylight CCT & Duv tint estimation, and `MoodMode` adaptation.
public enum ColorConstancy {
    public struct IlluminantEstimate: Equatable, Sendable {
        /// Estimated scene illuminant in linear sRGB (geometric mean normalized to 1.0).
        public var illuminantRGB: SIMD3<Float>
        /// Zero-centered `log10(illuminantRGB)` (positive = channel is currently too strong).
        public var logCastR: Double
        public var logCastG: Double
        public var logCastB: Double
        /// Correlated Color Temperature in Kelvin, clamped `[1800, 15000]`.
        public var cctKelvin: Double
        /// Signed Duv tint distance from the Planckian locus (positive = green, negative = magenta).
        public var tintDuv: Double
        /// Confidence in `[0.15, 1.0]`.
        public var confidence: Double
        /// Effective fusion weights used across the three estimators.
        public var shadesOfGreyWeight: Double
        public var greyEdgeWeight: Double
        public var specularAnchorWeight: Double
        /// Zone-separated zero-centered log10 casts for crossover estimation.
        public var shadowCast: SIMD3<Double>
        public var highlightCast: SIMD3<Double>
        public var shadowConfidence: Double
        public var highlightConfidence: Double
        /// Fraction of sampled pixels excluded as skin locus or Vision skin mask.
        public var skinExcludedFraction: Double

        public var logCast: SIMD3<Double> {
            SIMD3<Double>(logCastR, logCastG, logCastB)
        }

        public init(
            illuminantRGB: SIMD3<Float> = SIMD3<Float>(1, 1, 1),
            logCastR: Double = 0,
            logCastG: Double = 0,
            logCastB: Double = 0,
            cctKelvin: Double = 5500,
            tintDuv: Double = 0,
            confidence: Double = 0.5,
            shadesOfGreyWeight: Double = 0.5,
            greyEdgeWeight: Double = 0.3,
            specularAnchorWeight: Double = 0.2,
            shadowCast: SIMD3<Double> = .zero,
            highlightCast: SIMD3<Double> = .zero,
            shadowConfidence: Double = 0,
            highlightConfidence: Double = 0,
            skinExcludedFraction: Double = 0
        ) {
            self.illuminantRGB = illuminantRGB
            self.logCastR = logCastR
            self.logCastG = logCastG
            self.logCastB = logCastB
            self.cctKelvin = cctKelvin
            self.tintDuv = tintDuv
            self.confidence = confidence
            self.shadesOfGreyWeight = shadesOfGreyWeight
            self.greyEdgeWeight = greyEdgeWeight
            self.specularAnchorWeight = specularAnchorWeight
            self.shadowCast = shadowCast
            self.highlightCast = highlightCast
            self.shadowConfidence = shadowConfidence
            self.highlightConfidence = highlightConfidence
            self.skinExcludedFraction = skinExcludedFraction
        }
    }

    // Orthogonal unit basis vectors spanning the zero-sum plane r + g + b == 0.
    // Temperature (warm-cool): R vs B.
    private static let cctBasis = SIMD3<Double>(1.0 / 2.0.squareRoot(), 0.0, -1.0 / 2.0.squareRoot())
    // Tint (green-magenta): G vs (R + B) / 2.
    private static let tintBasis = SIMD3<Double>(
        -1.0 / 6.0.squareRoot(),
        2.0 / 6.0.squareRoot(),
        -1.0 / 6.0.squareRoot()
    )

    // Precomputed CIE 1960 UCS Planckian locus table from 1667K to 25000K for fast Duv tint lookup.
    private static let planckianTable: [(t: Double, u: Double, v: Double)] = {
        var pts: [(Double, Double, Double)] = []
        let miredMin = 1_000_000.0 / 20_000.0
        let miredMax = 1_000_000.0 / 1_667.0
        let steps = 96
        pts.reserveCapacity(steps + 1)
        for i in 0...steps {
            let mired = miredMin + (miredMax - miredMin) * (Double(i) / Double(steps))
            let t = 1_000_000.0 / mired
            let (u, v) = planckianUV(kelvin: t)
            pts.append((t, u, v))
        }
        return pts
    }()

    /// Krystek (1985) CIE 1960 UCS `(u, v)` coordinates of a Planckian radiator at `kelvin`.
    private static func planckianUV(kelvin t: Double) -> (Double, Double) {
        let tt = t * t
        let u = (0.860117757 + 1.54118254e-4 * t + 1.28641212e-7 * tt)
            / (1.0 + 8.42420235e-4 * t + 7.08145163e-7 * tt)
        let v = (0.317398726 + 4.22806245e-5 * t + 4.20481691e-8 * tt)
            / (1.0 - 2.89741816e-5 * t + 1.61456053e-7 * tt)
        return (u, v)
    }

    /// Converts linear sRGB to CIE 1931 XYZ (D65) and returns chromaticity `(x, y)` and UCS `(u, v)`.
    private static func linearRGBToChromaticity(_ rgb: SIMD3<Float>) -> (x: Double, y: Double, u: Double, v: Double) {
        let r = max(Double(rgb.x), 1e-6)
        let g = max(Double(rgb.y), 1e-6)
        let b = max(Double(rgb.z), 1e-6)
        let X = 0.4124564 * r + 0.3575761 * g + 0.1804375 * b
        let Y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
        let Z = 0.0193339 * r + 0.1191920 * g + 0.9503041 * b
        let sum = max(X + Y + Z, 1e-9)
        let x = X / sum
        let y = Y / sum
        let denom = max(X + 15.0 * Y + 3.0 * Z, 1e-9)
        let u = (4.0 * X) / denom
        let v = (6.0 * Y) / denom
        return (x, y, u, v)
    }

    /// Estimates Correlated Color Temperature in Kelvin from linear sRGB using McCamy's approximation.
    public static func estimateCCTKelvin(fromLinearRGB rgb: SIMD3<Float>) -> Double {
        let (x, y, _, _) = linearRGBToChromaticity(rgb)
        let denom = 0.1858 - y
        guard abs(denom) > 1e-6 else { return 6500.0 }
        let n = (x - 0.3320) / denom
        let cct = 449.0 * n * n * n + 3525.0 * n * n + 6823.3 * n + 5520.33
        if !cct.isFinite { return 6500.0 }
        return min(max(cct, 1800.0), 15000.0)
    }

    /// Estimates signed Duv tint distance from the Planckian locus (positive = green, negative = magenta).
    public static func estimateDuv(fromLinearRGB rgb: SIMD3<Float>) -> Double {
        let (_, _, u, v) = linearRGBToChromaticity(rgb)
        var bestDistSq = Double.infinity
        var bestV = v
        for pt in planckianTable {
            let du = u - pt.u
            let dv = v - pt.v
            let dSq = du * du + dv * dv
            if dSq < bestDistSq {
                bestDistSq = dSq
                bestV = pt.v
            }
        }
        let dist = bestDistSq.squareRoot()
        return (v >= bestV ? dist : -dist)
    }

    /// Normalizes a positive RGB illuminant vector so its geometric mean is 1.0, returning `(rgb, zeroCenteredLog10)`.
    private static func normalizeIlluminant(_ raw: SIMD3<Double>) -> (rgb: SIMD3<Float>, logCast: SIMD3<Double>) {
        let r = max(raw.x, 1e-5)
        let g = max(raw.y, 1e-5)
        let b = max(raw.z, 1e-5)
        let lr = log10(r)
        let lg = log10(g)
        let lb = log10(b)
        let meanLog = (lr + lg + lb) / 3.0
        let cr = lr - meanLog
        let cg = lg - meanLog
        let cb = lb - meanLog
        let normRGB = SIMD3<Float>(
            Float(pow(10.0, cr)),
            Float(pow(10.0, cg)),
            Float(pow(10.0, cb))
        )
        return (normRGB, SIMD3<Double>(cr, cg, cb))
    }

    /// Applies `MoodMode` adaptation independently along orthogonal CCT (R-B) and Tint (G-M) axes.
    public static func applyMoodAdaptation(
        logCast: SIMD3<Double>,
        moodMode: AutoGrade.MoodMode
    ) -> SIMD3<Double> {
        let mean = (logCast.x + logCast.y + logCast.z) / 3.0
        let z = SIMD3<Double>(logCast.x - mean, logCast.y - mean, logCast.z - mean)
        let cctComp = simd_dot(z, cctBasis)
        let tintComp = simd_dot(z, tintBasis)
        let adapted = cctBasis * (cctComp * moodMode.cctAdaptationFactor)
            + tintBasis * (tintComp * moodMode.tintAdaptationFactor)
        // Re-center tiny floating residuals
        let m2 = (adapted.x + adapted.y + adapted.z) / 3.0
        return SIMD3<Double>(adapted.x - m2, adapted.y - m2, adapted.z - m2)
    }

    /// Samples a normalized single-channel mask `[Float]` at pixel `(x, y)` inside an image of `(cols, rows)`.
    @inline(__always)
    private static func sampleMask(
        _ mask: [Float]?,
        maskWidth: Int,
        maskHeight: Int,
        x: Int,
        y: Int,
        cols: Int,
        rows: Int
    ) -> Float {
        guard let mask, maskWidth > 0, maskHeight > 0, mask.count >= maskWidth * maskHeight else {
            return 0.0
        }
        let mx = min(maskWidth - 1, max(0, (x * maskWidth) / max(cols, 1)))
        let my = min(maskHeight - 1, max(0, (y * maskHeight) / max(rows, 1)))
        return mask[my * maskWidth + mx]
    }

    /// Estimates scene illuminant from an `ImageU8` using Shades of Grey, Grey Edge,
    /// bright neutral specular anchor, and skin/sky exclusion.
    public static func estimate(
        image: ImageU8,
        stats: AutoGrade.FrameStats? = nil,
        semantic: AutoGrade.SemanticFrameContext? = nil,
        minkowskiP: Double = 6.0,
        greyEdgeP: Double = 4.0
    ) -> IlluminantEstimate {
        let rows = image.rows
        let cols = image.cols
        let ch = image.channels
        guard rows >= 4, cols >= 4, ch >= 3, image.data.count >= rows * cols * ch else {
            return estimate(from: stats ?? AutoGrade.FrameStats())
        }

        let roi = AutoGrade.detectActiveROI(image: image)
        let x0 = min(roi.x0, cols - 2)
        let x1 = min(cols, max(x0 + 2, roi.x1))
        let y0 = min(roi.y0, rows - 2)
        let y1 = min(rows, max(y0 + 2, roi.y1))
        let roiW = x1 - x0
        let roiH = y1 - y0
        let step = (roiW * roiH > 80_000) ? 2 : 1

        let lut = Oklab.srgbU8ToLinearLUT
        let skinMask = semantic?.skinMask
        let skyMask = semantic?.skyMask
        let maskW = semantic?.maskWidth ?? 0
        let maskH = semantic?.maskHeight ?? 0

        // Minkowski p-norm accumulators (Shades of Grey: balanced non-warm when sky/bright-neutral present, non-sky, and unfiltered fallback)
        var sogR = 0.0, sogG = 0.0, sogB = 0.0, sogCount = 0
        var sogBalR = 0.0, sogBalG = 0.0, sogBalB = 0.0, sogBalCount = 0
        var sogBalNoCyanR = 0.0, sogBalNoCyanG = 0.0, sogBalNoCyanB = 0.0, sogBalNoCyanCount = 0
        var sogNoSkyR = 0.0, sogNoSkyG = 0.0, sogNoSkyB = 0.0, sogNoSkyCount = 0
        var sogNoSkyBalR = 0.0, sogNoSkyBalG = 0.0, sogNoSkyBalB = 0.0, sogNoSkyBalCount = 0
        var sogNoSkyBalNoCyanR = 0.0, sogNoSkyBalNoCyanG = 0.0, sogNoSkyBalNoCyanB = 0.0, sogNoSkyBalNoCyanCount = 0
        var sogAllR = 0.0, sogAllG = 0.0, sogAllB = 0.0, sogAllCount = 0

        // Grey Edge (1st-order spatial gradient) accumulators
        var geR = 0.0, geG = 0.0, geB = 0.0, geCount = 0
        var geBalR = 0.0, geBalG = 0.0, geBalB = 0.0, geBalCount = 0
        var geBalNoCyanR = 0.0, geBalNoCyanG = 0.0, geBalNoCyanB = 0.0, geBalNoCyanCount = 0
        var geNoSkyR = 0.0, geNoSkyG = 0.0, geNoSkyB = 0.0, geNoSkyCount = 0
        var geNoSkyBalR = 0.0, geNoSkyBalG = 0.0, geNoSkyBalB = 0.0, geNoSkyBalCount = 0
        var geNoSkyBalNoCyanR = 0.0, geNoSkyBalNoCyanG = 0.0, geNoSkyBalNoCyanB = 0.0, geNoSkyBalNoCyanCount = 0
        var geAllR = 0.0, geAllG = 0.0, geAllB = 0.0, geAllCount = 0

        var skyCount = 0

        // Bright neutral specular anchor accumulators (linear RGB)
        var specR = 0.0, specG = 0.0, specB = 0.0, specW = 0.0

        // Zone-separated low-chroma log10 accumulators
        var shLogR = 0.0, shLogG = 0.0, shLogB = 0.0, shW = 0.0
        var hiLogR = 0.0, hiLogG = 0.0, hiLogB = 0.0, hiW = 0.0
        var hiAllLogR = 0.0, hiAllLogG = 0.0, hiAllLogB = 0.0, hiAllW = 0.0

        // Collect zone-cast candidate pixels so neutral gating can be evaluated relative to the estimated global illuminant.
        // (Under heavy tungsten, blue sky shifts to raw-grey while real neutral highlights have high raw relChroma.)
        var hiCandidates: [(lr: Double, lg: Double, lb: Double, isSky: Bool)] = []
        var shCandidates: [(lr: Double, lg: Double, lb: Double)] = []
        let estCap = min(4096, max(64, (roiW / step) * (roiH / step) / 3))
        hiCandidates.reserveCapacity(estCap)
        shCandidates.reserveCapacity(estCap)

        var skinExcluded = 0
        var totalSamples = 0
        var neutralMidCount = 0

        let hasNoVisionSkin: Bool
        if let sem = semantic, (!sem.hasFaces || sem.skinFraction < 0.005) {
            hasNoVisionSkin = true
        } else {
            hasNoVisionSkin = false
        }
        let hasVisionSkinMask = (skinMask != nil && maskW > 0 && maskH > 0)

        @inline(__always)
        func pixelIsSkyOrSkin(
            r ri: Int,
            g gi: Int,
            b bi: Int,
            x: Int,
            y: Int
        ) -> (isSkin: Bool, isSky: Bool) {
            let luma = (54 * ri + 183 * gi + 19 * bi) >> 8
            let lr = Double(lut[ri])
            let lg = Double(lut[gi])
            let lb = Double(lut[bi])
            let lab = Oklab.linearToOklab(SIMD3<Float>(Float(lr), Float(lg), Float(lb)))
            let extSkin = sampleMask(skinMask, maskWidth: maskW, maskHeight: maskH, x: x, y: y, cols: cols, rows: rows)
            let extSky = sampleMask(skyMask, maskWidth: maskW, maskHeight: maskH, x: x, y: y, cols: cols, rows: rows)
            let isSkin: Bool
            if hasNoVisionSkin {
                isSkin = false
            } else if hasVisionSkinMask {
                isSkin = extSkin > 0.35
            } else {
                isSkin = Oklab.skinLocusWeight(lab) > 0.45
            }
            let isSky = extSky > 0.35 || (bi > ri + 20 && gi > ri + 10 && luma >= 60)
            return (isSkin, isSky)
        }

        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            let rowStride = cols * ch

            var y = y0
            while y < y1 {
                let rowOff = y * rowStride
                let yNext = min(y + step, rows - 1)
                let rowOffY = yNext * rowStride

                var x = x0
                while x < x1 {
                    let off = rowOff + x * ch
                    let ri = Int(ptr[off])
                    let gi = Int(ptr[off + 1])
                    let bi = Int(ptr[off + 2])
                    totalSamples += 1

                    let mx = max(ri, max(gi, bi))
                    let mn = min(ri, min(gi, bi))
                    let luma = (54 * ri + 183 * gi + 19 * bi) >> 8

                    if mx >= 254 || mx < 8 {
                        x += step
                        continue
                    }

                    let lr = Double(lut[ri])
                    let lg = Double(lut[gi])
                    let lb = Double(lut[bi])
                    let relChroma = Double(mx - mn) / Double(max(mx, 24))

                    let flags = pixelIsSkyOrSkin(r: ri, g: gi, b: bi, x: x, y: y)
                    let isSkin = flags.isSkin
                    let isSky = flags.isSky
                    // Track warm chromatic subjects separately so we only exclude them when daylight cues
                    // (cool blue sky or neutral bright clouds/snow) confirm this is not a heavy-tungsten scene.
                    // Match AutoGradeWarmStart (`relChroma > 0.36`, `r > b + 28`) so mild-tungsten
                    // neutral walls (~0.27 relChroma) are never misclassified as warm chromatic subjects.
                    let isWarmSubject = (ri > bi + 28 && ri > gi + 8 && relChroma > 0.36 && luma >= 45)
                    let isPaleCyanWater = !isSky && (bi > ri + 8 && gi > ri + 6 && luma >= 90 && relChroma >= 0.08)

                    if isSkin { skinExcluded += 1 }
                    if isSky { skyCount += 1 }
                    if relChroma < 0.18 && luma >= 45 && luma <= 215 && !isSky && !isSkin {
                        neutralMidCount += 1
                    }

                    // 1. Shades of Grey
                    let pr = pow(max(lr, 1e-6), minkowskiP)
                    let pg = pow(max(lg, 1e-6), minkowskiP)
                    let pb = pow(max(lb, 1e-6), minkowskiP)
                    sogAllR += pr; sogAllG += pg; sogAllB += pb; sogAllCount += 1
                    if !isSky {
                        sogNoSkyR += pr; sogNoSkyG += pg; sogNoSkyB += pb; sogNoSkyCount += 1
                        if !isWarmSubject {
                            sogNoSkyBalR += pr; sogNoSkyBalG += pg; sogNoSkyBalB += pb; sogNoSkyBalCount += 1
                            if !isPaleCyanWater {
                                sogNoSkyBalNoCyanR += pr; sogNoSkyBalNoCyanG += pg; sogNoSkyBalNoCyanB += pb; sogNoSkyBalNoCyanCount += 1
                            }
                        }
                        if !isSkin {
                            sogR += pr; sogG += pg; sogB += pb; sogCount += 1
                            if !isWarmSubject {
                                sogBalR += pr; sogBalG += pg; sogBalB += pb; sogBalCount += 1
                                if !isPaleCyanWater {
                                    sogBalNoCyanR += pr; sogBalNoCyanG += pg; sogBalNoCyanB += pb; sogBalNoCyanCount += 1
                                }
                            }
                        }
                    }

                    // 2. Grey Edge (finite-difference gradient magnitude in linear RGB, excluding sky/skin boundaries)
                    let xNext = min(x + step, cols - 1)
                    let offX = rowOff + xNext * ch
                    let offY = rowOffY + x * ch
                    if ptr[offX] < 254 && ptr[offX + 1] < 254 && ptr[offX + 2] < 254
                        && ptr[offY] < 254 && ptr[offY + 1] < 254 && ptr[offY + 2] < 254 {
                        let gxR = Double(lut[Int(ptr[offX])]) - lr
                        let gxG = Double(lut[Int(ptr[offX + 1])]) - lg
                        let gxB = Double(lut[Int(ptr[offX + 2])]) - lb
                        let gyR = Double(lut[Int(ptr[offY])]) - lr
                        let gyG = Double(lut[Int(ptr[offY + 1])]) - lg
                        let gyB = Double(lut[Int(ptr[offY + 2])]) - lb
                        let eR = (gxR * gxR + gyR * gyR).squareRoot()
                        let eG = (gxG * gxG + gyG * gyG).squareRoot()
                        let eB = (gxB * gxB + gyB * gyB).squareRoot()
                        let maxE = max(eR, max(eG, eB))
                        if maxE > 0.008 && maxE < 0.75 {
                            let erp = pow(eR, greyEdgeP)
                            let egp = pow(eG, greyEdgeP)
                            let ebp = pow(eB, greyEdgeP)
                            geAllR += erp; geAllG += egp; geAllB += ebp; geAllCount += 1
                            if !isSky {
                                let fx = pixelIsSkyOrSkin(r: Int(ptr[offX]), g: Int(ptr[offX + 1]), b: Int(ptr[offX + 2]), x: xNext, y: y)
                                let fy = pixelIsSkyOrSkin(r: Int(ptr[offY]), g: Int(ptr[offY + 1]), b: Int(ptr[offY + 2]), x: x, y: yNext)
                                if !fx.isSky && !fy.isSky {
                                    geNoSkyR += erp; geNoSkyG += egp; geNoSkyB += ebp; geNoSkyCount += 1
                                    if !isWarmSubject {
                                        geNoSkyBalR += erp; geNoSkyBalG += egp; geNoSkyBalB += ebp; geNoSkyBalCount += 1
                                        if !isPaleCyanWater {
                                            geNoSkyBalNoCyanR += erp; geNoSkyBalNoCyanG += egp; geNoSkyBalNoCyanB += ebp; geNoSkyBalNoCyanCount += 1
                                        }
                                    }
                                    if !isSkin && !fx.isSkin && !fy.isSkin {
                                        geR += erp; geG += egp; geB += ebp; geCount += 1
                                        if !isWarmSubject {
                                            geBalR += erp; geBalG += egp; geBalB += ebp; geBalCount += 1
                                            if !isPaleCyanWater {
                                                geBalNoCyanR += erp; geBalNoCyanG += egp; geBalNoCyanB += ebp; geBalNoCyanCount += 1
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // 3. Bright neutral specular anchor
                    if luma >= 182 && luma <= 248 && relChroma < 0.24 && !isSkin && !isSky {
                        let t = relChroma / 0.24
                        let w = exp(-(t * t)) * (Double(luma) / 255.0)
                        specR += w * lr
                        specG += w * lg
                        specB += w * lb
                        specW += w
                    }

                    // 4. Collect highlight/shadow candidates for illuminant-relative zone crossover estimation
                    // Exclude deep near-black water/sunset shadows (luma < 28) and sky reflections from shadow pool.
                    let inSh = (luma >= 28 && luma <= 95) && !isSky
                    let inHi = (luma >= 160 && luma <= 248)
                    if (inSh || inHi) && !isSkin {
                        let inv255 = 1.0 / 255.0
                        let lgR = log10(max(Double(ri), 2.0) * inv255)
                        let lgG = log10(max(Double(gi), 2.0) * inv255)
                        let lgB = log10(max(Double(bi), 2.0) * inv255)
                        if inSh {
                            shCandidates.append((lgR, lgG, lgB))
                        }
                        if inHi {
                            hiCandidates.append((lgR, lgG, lgB, isSky))
                        }
                    }

                    x += step
                }
                y += step
            }
        }

        let invTotal = 1.0 / Double(max(totalSamples, 1))
        let skinFrac = Double(skinExcluded) * invTotal
        let skyFrac = Double(skyCount) * invTotal
        let hasCoolSky = skyFrac >= 0.03 || (stats?.skyCoolFrac ?? 0.0) >= 0.04
        let trustSkinExclusion = hasVisionSkinMask || skinFrac <= 0.35

        // First measure unfiltered non-sky SoG magnitude so shifted blue sky under heavy tungsten
        // cannot masquerade as a neutral cloud/snow daylight cue.
        let hasFilteredSoG = Double(sogCount) * invTotal >= 0.08
        let hasNoSkySoG = Double(sogNoSkyCount) * invTotal >= 0.08
        let sogPreCount: Int
        let sogPreR: Double
        let sogPreG: Double
        let sogPreB: Double
        if trustSkinExclusion && hasFilteredSoG {
            sogPreCount = sogCount; sogPreR = sogR; sogPreG = sogG; sogPreB = sogB
        } else if hasNoSkySoG {
            sogPreCount = sogNoSkyCount; sogPreR = sogNoSkyR; sogPreG = sogNoSkyG; sogPreB = sogNoSkyB
        } else {
            sogPreCount = sogAllCount; sogPreR = sogAllR; sogPreG = sogAllG; sogPreB = sogAllB
        }
        let invP = 1.0 / minkowskiP
        let sogPreLogMag: Double
        if sogPreCount >= 16 {
            let preVec = normalizeIlluminant(SIMD3<Double>(
                pow(max(sogPreR / Double(sogPreCount), 1e-18), invP),
                pow(max(sogPreG / Double(sogPreCount), 1e-18), invP),
                pow(max(sogPreB / Double(sogPreCount), 1e-18), invP)
            )).logCast * (1.0 / 2.2)
            sogPreLogMag = simd_length(preVec)
        } else {
            sogPreLogMag = 0.0
        }
        let hasBrightNeutral = (stats?.brightNeutralFrac ?? 0.0) >= 0.05
            && simd_length(SIMD3<Double>(stats?.castR ?? 1, stats?.castG ?? 1, stats?.castB ?? 1)) < 0.035
            && sogPreLogMag < 0.095
        let useBalancedPool = hasCoolSky || hasBrightNeutral

        // Resolve Shades of Grey
        let effSoGR: Double
        let effSoGG: Double
        let effSoGB: Double
        let effSoGC: Int
        if trustSkinExclusion {
            if hasCoolSky && (Double(sogBalNoCyanCount) * invTotal >= 0.08) {
                effSoGR = sogBalNoCyanR; effSoGG = sogBalNoCyanG; effSoGB = sogBalNoCyanB; effSoGC = sogBalNoCyanCount
            } else if useBalancedPool && (Double(sogBalCount) * invTotal >= 0.08) {
                effSoGR = sogBalR; effSoGG = sogBalG; effSoGB = sogBalB; effSoGC = sogBalCount
            } else if hasFilteredSoG {
                effSoGR = sogR; effSoGG = sogG; effSoGB = sogB; effSoGC = sogCount
            } else if hasNoSkySoG {
                effSoGR = sogNoSkyR; effSoGG = sogNoSkyG; effSoGB = sogNoSkyB; effSoGC = sogNoSkyCount
            } else {
                effSoGR = sogAllR; effSoGG = sogAllG; effSoGB = sogAllB; effSoGC = sogAllCount
            }
        } else {
            if hasCoolSky && (Double(sogNoSkyBalNoCyanCount) * invTotal >= 0.08) {
                effSoGR = sogNoSkyBalNoCyanR; effSoGG = sogNoSkyBalNoCyanG; effSoGB = sogNoSkyBalNoCyanB; effSoGC = sogNoSkyBalNoCyanCount
            } else if useBalancedPool && (Double(sogNoSkyBalCount) * invTotal >= 0.08) {
                effSoGR = sogNoSkyBalR; effSoGG = sogNoSkyBalG; effSoGB = sogNoSkyBalB; effSoGC = sogNoSkyBalCount
            } else if hasNoSkySoG {
                effSoGR = sogNoSkyR; effSoGG = sogNoSkyG; effSoGB = sogNoSkyB; effSoGC = sogNoSkyCount
            } else {
                effSoGR = sogAllR; effSoGG = sogAllG; effSoGB = sogAllB; effSoGC = sogAllCount
            }
        }
        let sogValid = effSoGC >= 16
        let sogVec = sogValid
            ? normalizeIlluminant(SIMD3<Double>(
                pow(max(effSoGR / Double(effSoGC), 1e-18), invP),
                pow(max(effSoGG / Double(effSoGC), 1e-18), invP),
                pow(max(effSoGB / Double(effSoGC), 1e-18), invP)
            )).logCast
            : .zero

        // Resolve Grey Edge
        let hasFilteredGE = geCount >= 24
        let hasNoSkyGE = geNoSkyCount >= 24
        let effGER: Double
        let effGEG: Double
        let effGEB: Double
        let effGEC: Int
        if trustSkinExclusion {
            if hasCoolSky && geBalNoCyanCount >= 24 {
                effGER = geBalNoCyanR; effGEG = geBalNoCyanG; effGEB = geBalNoCyanB; effGEC = geBalNoCyanCount
            } else if useBalancedPool && geBalCount >= 24 {
                effGER = geBalR; effGEG = geBalG; effGEB = geBalB; effGEC = geBalCount
            } else if hasFilteredGE {
                effGER = geR; effGEG = geG; effGEB = geB; effGEC = geCount
            } else if hasNoSkyGE {
                effGER = geNoSkyR; effGEG = geNoSkyG; effGEB = geNoSkyB; effGEC = geNoSkyCount
            } else {
                effGER = geAllR; effGEG = geAllG; effGEB = geAllB; effGEC = geAllCount
            }
        } else {
            if hasCoolSky && geNoSkyBalNoCyanCount >= 24 {
                effGER = geNoSkyBalNoCyanR; effGEG = geNoSkyBalNoCyanG; effGEB = geNoSkyBalNoCyanB; effGEC = geNoSkyBalNoCyanCount
            } else if useBalancedPool && geNoSkyBalCount >= 24 {
                effGER = geNoSkyBalR; effGEG = geNoSkyBalG; effGEB = geNoSkyBalB; effGEC = geNoSkyBalCount
            } else if hasNoSkyGE {
                effGER = geNoSkyR; effGEG = geNoSkyG; effGEB = geNoSkyB; effGEC = geNoSkyCount
            } else {
                effGER = geAllR; effGEG = geAllG; effGEB = geAllB; effGEC = geAllCount
            }
        }
        let geValid = effGEC >= 16
        let invGEP = 1.0 / greyEdgeP
        let geVec = geValid
            ? normalizeIlluminant(SIMD3<Double>(
                pow(max(effGER / Double(effGEC), 1e-18), invGEP),
                pow(max(effGEG / Double(effGEC), 1e-18), invGEP),
                pow(max(effGEB / Double(effGEC), 1e-18), invGEP)
            )).logCast
            : .zero

        // Resolve specular anchor
        let specValid = (specW * invTotal) >= 0.012
        let specVec = specValid
            ? normalizeIlluminant(SIMD3<Double>(specR / specW, specG / specW, specB / specW)).logCast
            : .zero

        // Adaptive estimator fusion
        var wSOG = sogValid ? 0.62 : 0.0
        var wGE = geValid ? 0.20 : 0.0
        // Only trust the raw-low-chroma specular anchor when it doesn't strongly contradict Shades of Grey
        // (under heavy tungsten, a blue sky can appear raw-grey while Shades of Grey captures the true warm cast).
        let specDisagree = (sogValid && specValid) ? simd_length(specVec - sogVec) : 0.0
        var wSpec = (specValid && specDisagree < 0.22) ? 0.18 : 0.0
        if wSpec > 0 && neutralMidCount == 0 && (stats?.wbConfidence ?? 0.0) < 0.32 {
            wSpec = 0.40
        }
        let wSum = wSOG + wGE + wSpec
        var fusedLog: SIMD3<Double>
        if wSum > 1e-6 {
            wSOG /= wSum
            wGE /= wSum
            wSpec /= wSum
            // Convert linear-domain Minkowski log10 casts to gamma-2.2/sRGB-compatible log10 scale
            // matching `AutoGrade.FrameStats.castR/G/B` (`~1 / 2.2` factor).
            let rawLinLog = sogVec * wSOG + geVec * wGE + specVec * wSpec
            let gammaScaled = rawLinLog * (1.0 / 2.2)
            let mean = (gammaScaled.x + gammaScaled.y + gammaScaled.z) / 3.0
            fusedLog = SIMD3<Double>(gammaScaled.x - mean, gammaScaled.y - mean, gammaScaled.z - mean)
        } else {
            return estimate(from: stats ?? AutoGrade.FrameStats())
        }

        // When genuine low-chroma neutral midtone/highlight pixels exist in `stats`, trust them directly
        // on daylight / golden-hour / autumn outdoor scenes so Minkowski Shades of Grey (`p = 6`) cannot
        // pull warm foliage or sunsets cold blue. Under heavy artificial illuminants (where `sogLog` is
        // strongly chromatic and raw-grey boxes capture shifted blue/cyan objects), let Shades of Grey
        // + Grey Edge lead unless `stats` agrees.
        if let st = stats, st.wbConfidence >= 0.32 {
            let stCast = SIMD3<Double>(st.castR, st.castG, st.castB)
            let sogLog = sogValid ? (sogVec * (1.0 / 2.2)) : fusedLog
            let dist = simd_length(sogLog - stCast)
            let hasDaylightCues = hasCoolSky
            let isStrongIlluminant = simd_length(sogLog) >= 0.095 && !hasDaylightCues
            let agree = isStrongIlluminant
                ? max(0.0, 1.0 - max(0.0, dist - 0.025) / 0.045)
                : 1.0
            let stWeight = min(0.90, max(0.0, (st.wbConfidence - 0.18) / 0.48)) * agree
            if stWeight > 1e-4 {
                let blended = fusedLog * (1.0 - stWeight) + stCast * stWeight
                let bm = (blended.x + blended.y + blended.z) / 3.0
                fusedLog = SIMD3<Double>(blended.x - bm, blended.y - bm, blended.z - bm)
            }
            let sogTint = simd_dot(sogLog, tintBasis)
            let stTint = simd_dot(stCast, tintBasis)
            if !isStrongIlluminant && agree > 0.0 && stTint < -0.003 && sogTint > 0.001 {
                let fusedCct = simd_dot(fusedLog, cctBasis)
                let recombined = cctBasis * fusedCct + tintBasis * stTint
                let rm = (recombined.x + recombined.y + recombined.z) / 3.0
                fusedLog = SIMD3<Double>(recombined.x - rm, recombined.y - rm, recombined.z - rm)
            }
        }

        // For CCT/Duv, reconstruct linear illuminant RGB from fused log10.
        let linLog = fusedLog * 2.2
        let linIllum = normalizeIlluminant(SIMD3<Double>(
            pow(10.0, linLog.x),
            pow(10.0, linLog.y),
            pow(10.0, linLog.z)
        )).rgb
        let cct = estimateCCTKelvin(fromLinearRGB: linIllum)
        let duv = estimateDuv(fromLinearRGB: linIllum)

        // Zone casts evaluated relative to the estimated global illuminant so heavy casts
        // (e.g. tungsten) measure true highlight/shadow neutral surfaces instead of blue sky shifted to grey.
        for c in shCandidates {
            let m = (c.lr + c.lg + c.lb) / 3.0
            let dr = (c.lr - m) - fusedLog.x
            let dg = (c.lg - m) - fusedLog.y
            let db = (c.lb - m) - fusedLog.z
            let relDist = max(abs(dr), max(abs(dg), abs(db)))
            let ts = relDist / 0.050
            let ws = exp(-(ts * ts))
            shLogR += ws * c.lr; shLogG += ws * c.lg; shLogB += ws * c.lb; shW += ws
        }
        for c in hiCandidates {
            let m = (c.lr + c.lg + c.lb) / 3.0
            let dr = (c.lr - m) - fusedLog.x
            let dg = (c.lg - m) - fusedLog.y
            let db = (c.lb - m) - fusedLog.z
            let relDist = max(abs(dr), max(abs(dg), abs(db)))
            let th = relDist / 0.060
            let wh = exp(-(th * th))
            hiAllLogR += wh * c.lr; hiAllLogG += wh * c.lg; hiAllLogB += wh * c.lb; hiAllW += wh
            if !c.isSky {
                hiLogR += wh * c.lr; hiLogG += wh * c.lg; hiLogB += wh * c.lb; hiW += wh
            }
        }

        // Zone casts (prefer non-sky highlight pool when populated)
        let useNonSkyHi = (hiW * invTotal) >= 0.015
        let effHiR = useNonSkyHi ? hiLogR : hiAllLogR
        let effHiG = useNonSkyHi ? hiLogG : hiAllLogG
        let effHiB = useNonSkyHi ? hiLogB : hiAllLogB
        let effHiW = useNonSkyHi ? hiW : hiAllW

        var shCast = SIMD3<Double>.zero
        var shConf = 0.0
        if (shW * invTotal) >= 0.015 {
            let sr = shLogR / shW, sg = shLogG / shW, sb = shLogB / shW
            let sm = (sr + sg + sb) / 3.0
            shCast = SIMD3<Double>(sr - sm, sg - sm, sb - sm)
            shConf = min(1.0, (shW * invTotal) / 0.12)
        }

        var hiCast = SIMD3<Double>.zero
        var hiConf = 0.0
        if (effHiW * invTotal) >= 0.008 {
            let hr = effHiR / effHiW, hg = effHiG / effHiW, hb = effHiB / effHiW
            let hm = (hr + hg + hb) / 3.0
            hiCast = SIMD3<Double>(hr - hm, hg - hm, hb - hm)
            hiConf = min(1.0, (effHiW * invTotal) / 0.08)
        }

        // Confidence combines neutral coverage, specular support, and cross-estimator agreement.
        let neutralFrac = Double(neutralMidCount) * invTotal
        let baseConf = min(1.0, neutralFrac / 0.22) * 0.55 + min(1.0, (specW * invTotal) / 0.05) * 0.25 + (geValid ? 0.20 : 0.0)
        var agreement = 1.0
        if sogValid && geValid {
            let diff = simd_length(sogVec - geVec)
            agreement = max(0.35, 1.0 - diff * 1.4)
        }
        let confidence = min(1.0, max(0.15, baseConf * (0.55 + 0.45 * agreement)))

        return IlluminantEstimate(
            illuminantRGB: linIllum,
            logCastR: fusedLog.x,
            logCastG: fusedLog.y,
            logCastB: fusedLog.z,
            cctKelvin: cct,
            tintDuv: duv,
            confidence: confidence,
            shadesOfGreyWeight: wSOG,
            greyEdgeWeight: wGE,
            specularAnchorWeight: wSpec,
            shadowCast: shCast,
            highlightCast: hiCast,
            shadowConfidence: shConf,
            highlightConfidence: hiConf,
            skinExcludedFraction: skinFrac
        )
    }

    /// Fallback estimator when only `AutoGrade.FrameStats` are available (no pixel thumbnail).
    public static func estimate(from stats: AutoGrade.FrameStats) -> IlluminantEstimate {
        let logCast = SIMD3<Double>(stats.castR, stats.castG, stats.castB)
        let linLog = logCast * 2.2
        let linIllum = normalizeIlluminant(SIMD3<Double>(
            pow(10.0, linLog.x),
            pow(10.0, linLog.y),
            pow(10.0, linLog.z)
        )).rgb
        let cct = estimateCCTKelvin(fromLinearRGB: linIllum)
        let duv = estimateDuv(fromLinearRGB: linIllum)
        return IlluminantEstimate(
            illuminantRGB: linIllum,
            logCastR: stats.castR,
            logCastG: stats.castG,
            logCastB: stats.castB,
            cctKelvin: cct,
            tintDuv: duv,
            confidence: min(1.0, max(0.15, stats.wbConfidence)),
            shadesOfGreyWeight: 1.0,
            greyEdgeWeight: 0.0,
            specularAnchorWeight: 0.0,
            shadowCast: SIMD3<Double>(stats.shadowCastR, stats.shadowCastG, stats.shadowCastB),
            highlightCast: SIMD3<Double>(stats.highlightCastR, stats.highlightCastG, stats.highlightCastB),
            shadowConfidence: stats.shadowWbConfidence,
            highlightConfidence: stats.highlightWbConfidence,
            skinExcludedFraction: 0.0
        )
    }
}
