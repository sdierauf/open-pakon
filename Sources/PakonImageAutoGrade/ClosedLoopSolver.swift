import Foundation
import simd
import PakonImageCore

/// Closed-loop coordinate-descent optimizer in Oklab predicting the actual effect of `Adjust`
/// (global RGB, brightness, contrast, saturation, lights, darks, whites, blacks, highlightRGB, shadowRGB)
/// using exact zone-weight parity with `Colour.applyZoneAdjust` and vibrance parity with `ICC.applyLabColorPunch`.
public enum ClosedLoopSolver {
    public struct SamplePixel: Sendable {
        public var srgb: SIMD3<Float>
        public var linear: SIMD3<Float>
        public var rpd: (Float, Float, Float)
        public var oklab: OklabColor
        public var weight: Float
        public var skinWeight: Float
        public var subjectWeight: Float
        public var skyWeight: Float
        public var isNeutralMid: Bool
        public var isNeutralHigh: Bool
        public var isNeutralShadow: Bool

        public init(
            srgb: SIMD3<Float>,
            weight: Float = 1.0,
            skinWeight: Float? = nil,
            subjectWeight: Float = 0.0,
            skyWeight: Float? = nil
        ) {
            let clamped = SIMD3<Float>(
                min(max(srgb.x, 0.0), 1.0),
                min(max(srgb.y, 0.0), 1.0),
                min(max(srgb.z, 0.0), 1.0)
            )
            let lin = Oklab.srgbToLinear(clamped)
            let lab = Oklab.linearToOklab(lin)
            self.srgb = clamped
            self.linear = lin
            self.rpd = Oklab.linearToPseudoRPD(lin)
            self.oklab = lab
            self.weight = max(weight, 0.05)
            let autoSkin = Oklab.skinLocusWeight(lab)
            let autoSky = Oklab.skyLocusWeight(lab)
            self.skinWeight = min(max(skinWeight ?? autoSkin, 0.0), 1.0)
            self.subjectWeight = min(max(subjectWeight, 0.0), 1.0)
            self.skyWeight = min(max(skyWeight ?? autoSky, 0.0), 1.0)

            let c = lab.chroma
            let notMasked = self.skinWeight < 0.35 && self.skyWeight < 0.35
            self.isNeutralMid = notMasked && c < 0.075 && lab.L >= 0.25 && lab.L <= 0.85
            self.isNeutralHigh = notMasked && c < 0.085 && lab.L >= 0.70 && lab.L <= 0.985
            self.isNeutralShadow = (self.skinWeight < 0.35) && c < 0.080 && lab.L >= 0.14 && lab.L <= 0.48
        }
    }

    public struct TargetSpec: Sendable {
        public var targetMidL: Float
        public var targetWhiteL: Float
        public var targetBlackL: Float
        public var targetHighL: Float
        public var targetShadowL: Float
        /// Desired shift in Oklab `(da, db)` for neutral midtones relative to unadjusted neutral mean.
        public var targetNeutralShiftAB: SIMD2<Float>
        /// Desired residual `(da, db)` for neutral highlights relative to global WB.
        public var targetHighlightShiftAB: SIMD2<Float>
        /// Desired residual `(da, db)` for neutral shadows relative to global WB.
        public var targetShadowShiftAB: SIMD2<Float>
        /// Target 85th percentile Oklab chroma.
        public var targetChroma85: Float
        /// Preferred saturation step for gentle regularization in the decoupled saturation solver.
        public var preferredSaturation: Int32
        /// Minimum saturation step allowed during automatic solving (explicit `TasteBias` can still go lower).
        public var minSaturation: Int32
        /// Maximum saturation step allowed during automatic solving.
        public var maxSaturation: Int32
        /// Preferred skin hue angle in radians (Oklab ~50°).
        public var preferredSkinHueRadians: Float
        public var protectSkin: Bool
        public var isGrey: Bool
        public var scope: AutoGrade.AutoGradeScope
        public var moodMode: AutoGrade.MoodMode
        public var wbConfidence: Float
        public var highlightConfidence: Float
        public var shadowConfidence: Float
        public var contrastRegularization: Float

        public init(
            targetMidL: Float = 0.57,
            targetWhiteL: Float = 0.93,
            targetBlackL: Float = 0.08,
            targetHighL: Float = 0.88,
            targetShadowL: Float = 0.36,
            targetNeutralShiftAB: SIMD2<Float> = .zero,
            targetHighlightShiftAB: SIMD2<Float> = .zero,
            targetShadowShiftAB: SIMD2<Float> = .zero,
            targetChroma85: Float = 0.15,
            preferredSaturation: Int32 = 2,
            minSaturation: Int32 = 0,
            maxSaturation: Int32 = 3,
            preferredSkinHueRadians: Float = Oklab.preferredSkinHueRadians,
            protectSkin: Bool = false,
            isGrey: Bool = false,
            scope: AutoGrade.AutoGradeScope = .all,
            moodMode: AutoGrade.MoodMode = .natural,
            wbConfidence: Float = 0.7,
            highlightConfidence: Float = 0.5,
            shadowConfidence: Float = 0.4,
            contrastRegularization: Float = 1.0
        ) {
            self.targetMidL = targetMidL
            self.targetWhiteL = targetWhiteL
            self.targetBlackL = targetBlackL
            self.targetHighL = targetHighL
            self.targetShadowL = targetShadowL
            self.targetNeutralShiftAB = targetNeutralShiftAB
            self.targetHighlightShiftAB = targetHighlightShiftAB
            self.targetShadowShiftAB = targetShadowShiftAB
            self.targetChroma85 = targetChroma85
            self.preferredSaturation = preferredSaturation
            self.minSaturation = min(minSaturation, maxSaturation)
            self.maxSaturation = max(minSaturation, maxSaturation)
            self.preferredSkinHueRadians = preferredSkinHueRadians
            self.protectSkin = protectSkin
            self.isGrey = isGrey
            self.scope = scope
            self.moodMode = moodMode
            self.wbConfidence = wbConfidence
            self.highlightConfidence = highlightConfidence
            self.shadowConfidence = shadowConfidence
            self.contrastRegularization = contrastRegularization
        }
    }

    public struct LossBreakdown: Equatable, Sendable {
        public var total: Double
        /// Mean perceptual Delta-E OK error relative to target goals (native Oklab units).
        public var residualDeltaE: Double
        public var toneError: Double
        public var colorError: Double
        public var crossoverError: Double
        public var skinError: Double
    }

    public struct Solution: Equatable, Sendable {
        public var result: AutoGrade.Result
        public var initialDeltaE: Double
        public var residualDeltaE: Double
        public var initialLoss: Double
        public var finalLoss: Double
        public var iterations: Int
        public var skinProtected: Bool
        public var crossoverCorrected: Bool
    }

    // Internal mutable parameter vector matching `AutoGrade.Result`.
    private struct Params: Equatable {
        var red: Int32 = 0
        var green: Int32 = 0
        var blue: Int32 = 0
        var brightness: Int32 = 0
        var contrast: Int32 = 0
        var saturation: Int32 = 0
        var lights: Int32 = 0
        var darks: Int32 = 0
        var whites: Int32 = 0
        var blacks: Int32 = 0
        var highlightRed: Int32 = 0
        var highlightGreen: Int32 = 0
        var highlightBlue: Int32 = 0
        var shadowRed: Int32 = 0
        var shadowGreen: Int32 = 0
        var shadowBlue: Int32 = 0

        init() {}

        init(_ r: AutoGrade.Result) {
            self.red = r.red
            self.green = r.green
            self.blue = r.blue
            self.brightness = r.brightness
            self.contrast = r.contrast
            self.saturation = r.saturation
            self.lights = r.lights
            self.darks = r.darks
            self.whites = r.whites
            self.blacks = r.blacks
            self.highlightRed = r.highlightRed
            self.highlightGreen = r.highlightGreen
            self.highlightBlue = r.highlightBlue
            self.shadowRed = r.shadowRed
            self.shadowGreen = r.shadowGreen
            self.shadowBlue = r.shadowBlue
        }

        func toAdjust() -> Adjust {
            Adjust(
                red: red, green: green, blue: blue,
                brightness: brightness, contrast: contrast, sharpness: 0,
                saturation: saturation, tone: .none, labLook: .none,
                lights: lights, darks: darks, whites: whites, blacks: blacks,
                highlightRed: highlightRed, highlightGreen: highlightGreen, highlightBlue: highlightBlue,
                shadowRed: shadowRed, shadowGreen: shadowGreen, shadowBlue: shadowBlue
            )
        }

        func toResult() -> AutoGrade.Result {
            AutoGrade.Result(
                red: red, green: green, blue: blue,
                brightness: brightness, contrast: contrast, saturation: saturation,
                lights: lights, darks: darks, whites: whites, blacks: blacks,
                highlightRed: highlightRed, highlightGreen: highlightGreen, highlightBlue: highlightBlue,
                shadowRed: shadowRed, shadowGreen: shadowGreen, shadowBlue: shadowBlue
            )
        }

        func isZero() -> Bool {
            red == 0 && green == 0 && blue == 0
                && brightness == 0 && contrast == 0 && saturation == 0
                && lights == 0 && darks == 0 && whites == 0 && blacks == 0
                && highlightRed == 0 && highlightGreen == 0 && highlightBlue == 0
                && shadowRed == 0 && shadowGreen == 0 && shadowBlue == 0
        }
    }

    // MARK: - Sampling

    /// Deterministically extracts up to `maxSamples` pixels from `image`, attaching optional Vision masks.
    public static func samplePixels(
        from image: ImageU8,
        semantic: AutoGrade.SemanticFrameContext? = nil,
        maxSamples: Int = 320
    ) -> [SamplePixel] {
        let rows = image.rows
        let cols = image.cols
        let ch = image.channels
        guard rows > 0, cols > 0, ch > 0, image.data.count >= rows * cols * ch else {
            return []
        }

        let insetX = min(cols / 4, Int((Double(cols) * 0.06).rounded()))
        let insetY = min(rows / 4, Int((Double(rows) * 0.06).rounded()))
        let x0 = insetX, x1 = max(x0 + 1, cols - insetX)
        let y0 = insetY, y1 = max(y0 + 1, rows - insetY)
        let roiW = x1 - x0
        let roiH = y1 - y0
        let totalROI = roiW * roiH
        let step = max(1, Int((Double(totalROI) / Double(max(maxSamples, 16))).squareRoot().rounded(.up)))

        let skinMask = semantic?.skinMask
        let subjMask = semantic?.subjectMask
        let skyMask = semantic?.skyMask
        let maskW = semantic?.maskWidth ?? 0
        let maskH = semantic?.maskHeight ?? 0
        let hasValidMasks = maskW > 0 && maskH > 0

        @inline(__always)
        func sampleMask(_ m: [Float]?, x: Int, y: Int) -> Float? {
            guard hasValidMasks, let m, m.count >= maskW * maskH else { return nil }
            let mx = min(maskW - 1, max(0, (x * maskW) / cols))
            let my = min(maskH - 1, max(0, (y * maskH) / rows))
            return m[my * maskW + mx]
        }

        var out: [SamplePixel] = []
        out.reserveCapacity(maxSamples + 32)
        let inv255: Float = 1.0 / 255.0

        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var y = y0
            while y < y1 {
                let rowOff = y * cols * ch
                var x = x0
                while x < x1 {
                    let off = rowOff + x * ch
                    let srgb: SIMD3<Float>
                    if ch >= 3 {
                        srgb = SIMD3<Float>(
                            Float(ptr[off]) * inv255,
                            Float(ptr[off + 1]) * inv255,
                            Float(ptr[off + 2]) * inv255
                        )
                    } else {
                        let v = Float(ptr[off]) * inv255
                        srgb = SIMD3<Float>(v, v, v)
                    }
                    let extSkin: Float?
                    if let sem = semantic, !sem.hasFaces && sem.skinFraction < 0.01 {
                        // Trust Vision when it ran and confirmed no faces/skin so golden foliage
                        // and dry grass are not misclassified as human skin.
                        extSkin = 0.0
                    } else {
                        extSkin = sampleMask(skinMask, x: x, y: y)
                    }
                    let extSubj = sampleMask(subjMask, x: x, y: y) ?? 0.0
                    let extSky = sampleMask(skyMask, x: x, y: y)
                    let weight: Float = 1.0 + 0.55 * min(max(extSubj, 0.0), 1.0)
                    out.append(SamplePixel(
                        srgb: srgb,
                        weight: weight,
                        skinWeight: extSkin,
                        subjectWeight: extSubj,
                        skyWeight: extSky
                    ))
                    x += step
                }
                y += step
            }
        }
        return out
    }

    /// Synthesizes a balanced set of representative `SamplePixel`s when only `FrameStats` are available.
    public static func samplePixels(fromStats s: AutoGrade.FrameStats) -> [SamplePixel] {
        let pcts: [Double] = [s.y01, s.y02, s.y05, s.y10, s.y25, s.y50, s.y75, s.y90, s.y95, s.y98, s.y99]
        var samples: [SamplePixel] = []
        samples.reserveCapacity(pcts.count * 3)
        let inv255: Float = 1.0 / 255.0

        func applyLogCast(_ base: Double, cast: (Double, Double, Double)) -> SIMD3<Float> {
            let b = max(base, 2.0) * Double(inv255)
            let r = min(max(b * pow(10.0, cast.0), 0.0), 1.0)
            let g = min(max(b * pow(10.0, cast.1), 0.0), 1.0)
            let bl = min(max(b * pow(10.0, cast.2), 0.0), 1.0)
            return SIMD3<Float>(Float(r), Float(g), Float(bl))
        }

        for (i, yVal) in pcts.enumerated() {
            let cast: (Double, Double, Double)
            if yVal <= 95 {
                cast = (s.shadowCastR, s.shadowCastG, s.shadowCastB)
            } else if yVal >= 170 {
                cast = (s.highlightCastR, s.highlightCastG, s.highlightCastB)
            } else {
                cast = (s.castR, s.castG, s.castB)
            }
            let neutral = applyLogCast(yVal, cast: cast)
            let weight: Float = (i == 1 || i == 5 || i == 8 || i == 9) ? 1.5 : 1.0
            samples.append(SamplePixel(srgb: neutral, weight: weight, skinWeight: 0.0, skyWeight: 0.0))

            // Add a chroma-carrying sibling pixel so saturation optimization has signal.
            let cMag = Float(max(0.02, (i >= 7 ? s.c85 : s.c50) * 0.45))
            let chromaRGB = SIMD3<Float>(
                min(max(neutral.x + cMag * 0.65, 0.0), 1.0),
                min(max(neutral.y + cMag * 0.05, 0.0), 1.0),
                min(max(neutral.z - cMag * 0.60, 0.0), 1.0)
            )
            samples.append(SamplePixel(srgb: chromaRGB, weight: 0.5, skinWeight: 0.0, skyWeight: 0.0))
        }
        return samples
    }

    // MARK: - Forward Prediction

    /// Predicts the post-`Adjust` Oklab color of a sampled pixel using the exact `Colour.rpdUser`
    /// and `Colour.applyZoneAdjust` math.
    @inline(__always)
    public static func predictOklab(_ sample: SamplePixel, adjust: Adjust) -> OklabColor {
        predictOklabDetailed(sample, adjust: adjust).labSat
    }

    @inline(__always)
    private static func predictOklabDetailed(
        _ sample: SamplePixel,
        adjust: Adjust
    ) -> (labBase: OklabColor, labSat: OklabColor, linOverflow: Float, linUnderflow: Float) {
        let contrastSlope = adjust.contrastSlope
        let offsets = adjust.offsets
        let zone = adjust.zoneAdjust
        let rpdOut = Oklab.applyRpdUser(sample.rpd, contrastSlope: contrastSlope, offsets: offsets, zone: zone)
        let dR = rpdOut.0 - sample.rpd.0
        let dG = rpdOut.1 - sample.rpd.1
        let dB = rpdOut.2 - sample.rpd.2

        let invRpdPerStop: Float = 1.0 / Oklab.rpdPerStop
        let linR = sample.linear.x > 1e-6 ? (rpdOut.0 <= 0.5 ? 0.0 : sample.linear.x * exp2f(dR * invRpdPerStop)) : 0.0
        let linG = sample.linear.y > 1e-6 ? (rpdOut.1 <= 0.5 ? 0.0 : sample.linear.y * exp2f(dG * invRpdPerStop)) : 0.0
        let linB = sample.linear.z > 1e-6 ? (rpdOut.2 <= 0.5 ? 0.0 : sample.linear.z * exp2f(dB * invRpdPerStop)) : 0.0

        let origMax = max(sample.linear.x, max(sample.linear.y, sample.linear.z))
        let origMin = min(sample.linear.x, min(sample.linear.y, sample.linear.z))
        let predMax = max(linR, max(linG, linB))
        let predMin = min(linR, min(linG, linB))
        let linOverflow: Float = (predMax > 0.96 && origMax < 0.96) ? (predMax - 0.96) : 0.0
        let linUnderflow: Float = (predMin < 0.004 && origMin > 0.010) ? (0.004 - predMin) : 0.0

        let clampedLin = SIMD3<Float>(
            min(max(linR, 0.0), 1.0),
            min(max(linG, 0.0), 1.0),
            min(max(linB, 0.0), 1.0)
        )
        let labBase = Oklab.linearToOklab(clampedLin)
        let labSat: OklabColor
        if adjust.saturation != 0 {
            labSat = Oklab.applyVibrancePunch(labBase, saturation: adjust.saturation, externalSkinWeight: sample.skinWeight)
        } else {
            labSat = labBase
        }
        return (labBase, labSat, linOverflow, linUnderflow)
    }

    private static let neutralMidProbe = SamplePixel(srgb: SIMD3<Float>(0.465, 0.465, 0.465), weight: 1.0, skinWeight: 0.0, skyWeight: 0.0)
    private static let neutralHighProbe = SamplePixel(srgb: SIMD3<Float>(0.80, 0.80, 0.80), weight: 1.0, skinWeight: 0.0, skyWeight: 0.0)
    private static let neutralShadowProbe = SamplePixel(srgb: SIMD3<Float>(0.24, 0.24, 0.24), weight: 1.0, skinWeight: 0.0, skyWeight: 0.0)

    // MARK: - Loss Evaluation

    private static func percentile(_ sorted: [Float], pct: Float) -> Float {
        guard !sorted.isEmpty else { return 0.0 }
        let idx = min(max(pct / 100.0, 0.0), 1.0) * Float(sorted.count - 1)
        let lo = Int(idx)
        let hi = min(sorted.count - 1, lo + 1)
        let f = idx - Float(lo)
        return sorted[lo] + f * (sorted[hi] - sorted[lo])
    }

    private struct ReferenceStats {
        var neutralMidAB: SIMD2<Float>
        var neutralHighAB: SIMD2<Float>
        var neutralShadowAB: SIMD2<Float>
        var hasNeutralMid: Bool
        var hasNeutralHigh: Bool
        var hasNeutralShadow: Bool
        var hasSkin: Bool
    }

    private static func buildReferenceStats(_ samples: [SamplePixel]) -> ReferenceStats {
        var mA: Float = 0, mB: Float = 0, mW: Float = 0
        var hA: Float = 0, hB: Float = 0, hW: Float = 0
        var sA: Float = 0, sB: Float = 0, sW: Float = 0
        var skinCount = 0

        for px in samples {
            if px.skinWeight > 0.35 { skinCount += 1 }
            if px.isNeutralMid {
                mA += px.oklab.a * px.weight; mB += px.oklab.b * px.weight; mW += px.weight
            }
            if px.isNeutralHigh {
                hA += px.oklab.a * px.weight; hB += px.oklab.b * px.weight; hW += px.weight
            }
            if px.isNeutralShadow {
                sA += px.oklab.a * px.weight; sB += px.oklab.b * px.weight; sW += px.weight
            }
        }
        return ReferenceStats(
            neutralMidAB: mW > 0 ? SIMD2<Float>(mA / mW, mB / mW) : .zero,
            neutralHighAB: hW > 0 ? SIMD2<Float>(hA / hW, hB / hW) : .zero,
            neutralShadowAB: sW > 0 ? SIMD2<Float>(sA / sW, sB / sW) : .zero,
            hasNeutralMid: mW > 0,
            hasNeutralHigh: hW > 0,
            hasNeutralShadow: sW > 0,
            hasSkin: skinCount > 0
        )
    }

    /// Evaluates perceptual Delta-E OK loss of `adjust` on `samples` relative to `target`.
    public static func evaluate(
        samples: [SamplePixel],
        adjust: Adjust,
        target: TargetSpec
    ) -> LossBreakdown {
        let ref = buildReferenceStats(samples)
        return evaluateInternal(samples: samples, adjust: adjust, target: target, ref: ref)
    }

    private static func evaluateInternal(
        samples: [SamplePixel],
        adjust: Adjust,
        target: TargetSpec,
        ref: ReferenceStats,
        includeSaturationTerm: Bool = true
    ) -> LossBreakdown {
        guard !samples.isEmpty else {
            return LossBreakdown(total: 0, residualDeltaE: 0, toneError: 0, colorError: 0, crossoverError: 0, skinError: 0)
        }

        let optimizeTone = (target.scope == .all || target.scope == .toneOnly)
        let optimizeWB = !target.isGrey && (target.scope == .all || target.scope == .colorOnly || target.scope == .wbOnly)
        let optimizeSat = includeSaturationTerm && !target.isGrey && (target.scope == .all || target.scope == .colorOnly)
        let optimizeCrossover = !target.isGrey && (target.scope == .all || target.scope == .crossoverOnly)

        var lumas = [Float]()
        lumas.reserveCapacity(samples.count)
        var chromas = [Float]()
        if optimizeSat { chromas.reserveCapacity(samples.count) }

        var mA: Float = 0, mB: Float = 0, mW: Float = 0
        var hA: Float = 0, hB: Float = 0, hW: Float = 0
        var sA: Float = 0, sB: Float = 0, sW: Float = 0
        var skinHueErrSum: Double = 0, skinWSum: Double = 0
        var clipPenalty: Double = 0
        var crushPenalty: Double = 0
        let strongGlobalShift = simd_length(target.targetNeutralShiftAB) > 0.025

        for px in samples {
            let detailed = predictOklabDetailed(px, adjust: adjust)
            // Measure tone, WB, crossover, and skin strictly pre-saturation (`labBase`)
            // so saturation can never cheat neutral/crossover/luminance errors.
            let pred = detailed.labBase
            lumas.append(pred.L)
            if detailed.linOverflow > 0.0 {
                let ov = Double(detailed.linOverflow)
                clipPenalty += (ov * ov * 24.0) + (ov > 0.04 ? 0.85 : 0.0)
            }
            if detailed.linUnderflow > 0.0 || (pred.L < 0.030 && px.oklab.L > 0.050) {
                let un = Double(max(detailed.linUnderflow * 10.0, max(0.0, 0.030 - pred.L)))
                crushPenalty += un * un * 16.0
            }
            if optimizeSat && px.skyWeight < 0.5 && px.skinWeight < 0.4 {
                chromas.append(detailed.labSat.chroma)
            }
            if optimizeWB && px.isNeutralMid {
                mA += pred.a * px.weight; mB += pred.b * px.weight; mW += px.weight
            }
            if optimizeCrossover && px.isNeutralHigh {
                hA += pred.a * px.weight; hB += pred.b * px.weight; hW += px.weight
            }
            if optimizeCrossover && px.isNeutralShadow {
                sA += pred.a * px.weight; sB += pred.b * px.weight; sW += px.weight
            }
            if target.protectSkin && !target.isGrey && px.skinWeight > 0.25 && pred.chroma > 0.02 {
                let dHue = abs(Double(Oklab.hueAngleDiffRadians(pred.hueRadians, target.preferredSkinHueRadians)))
                // Tolerance band of ~6° (0.10 rad) before penalizing skin hue drift
                let excess = max(0.0, dHue - 0.10)
                // Only lock to original raw hue when there isn't a strong illuminant cast being corrected
                let driftExcess: Double
                if strongGlobalShift {
                    driftExcess = 0.0
                } else {
                    let origHueDiff = abs(Double(Oklab.hueAngleDiffRadians(pred.hueRadians, px.oklab.hueRadians)))
                    driftExcess = max(0.0, origHueDiff - 0.09)
                }
                let clipSkin = (pred.L > 0.90 && px.oklab.L < 0.86) ? Double(pred.L - 0.90) : 0.0
                skinHueErrSum += Double(px.skinWeight) * (excess * excess + driftExcess * driftExcess + clipSkin * clipSkin * 4.0)
                skinWSum += Double(px.skinWeight)
            }
        }

        let invN = 1.0 / Double(samples.count)
        var toneErr = 0.0
        var deltaETerms = 0.0
        var deltaECount = 0.0

        if optimizeTone {
            lumas.sort()
            let p02 = percentile(lumas, pct: 2.0)
            let p25 = percentile(lumas, pct: 25.0)
            let p50 = percentile(lumas, pct: 50.0)
            let p95 = percentile(lumas, pct: 95.0)
            let p98 = percentile(lumas, pct: 98.0)

            let eMid = abs(Double(p50 - target.targetMidL))
            let eWht = abs(Double(p98 - target.targetWhiteL))
            let eBlk = abs(Double(p02 - target.targetBlackL))
            let eHi  = abs(Double(p95 - target.targetHighL))
            let eSh  = abs(Double(p25 - target.targetShadowL))

            toneErr = 2.6 * eMid * eMid
                + 2.4 * eWht * eWht
                + 2.0 * eBlk * eBlk
                + 1.3 * eHi * eHi
                + 1.1 * eSh * eSh
                + (clipPenalty + crushPenalty) * invN

            deltaETerms += (eMid + eWht + eBlk + eHi + eSh) / 5.0
            deltaECount += 1.0
        }

        var colorErr = 0.0
        // Evaluate neutral WB and crossover probes with pure color-balance sliders (no contrast/saturation distortion)
        // so saturation boost never double-counts the WB shift and contrast never clips the highlight probe.
        let wbOnlyAdjust = Adjust(red: adjust.red, green: adjust.green, blue: adjust.blue)
        let colorOnlyAdjust = Adjust(
            red: adjust.red, green: adjust.green, blue: adjust.blue,
            highlightRed: adjust.highlightRed, highlightGreen: adjust.highlightGreen, highlightBlue: adjust.highlightBlue,
            shadowRed: adjust.shadowRed, shadowGreen: adjust.shadowGreen, shadowBlue: adjust.shadowBlue
        )
        let midProbePred: OklabColor? = (optimizeWB || optimizeCrossover)
            ? predictOklab(Self.neutralMidProbe, adjust: wbOnlyAdjust)
            : nil
        let midProbeAB = midProbePred.map { SIMD2<Float>($0.a, $0.b) } ?? .zero

        if optimizeWB {
            let dAB: Double
            let probeDiff = Double(simd_length(midProbeAB - target.targetNeutralShiftAB))
            if ref.hasNeutralMid && mW >= 4.0 && !strongGlobalShift {
                let curAB = SIMD2<Float>(mA / mW, mB / mW)
                let goalAB = ref.neutralMidAB + target.targetNeutralShiftAB
                let sampleDiff = Double(simd_length(curAB - goalAB))
                dAB = 0.50 * sampleDiff + 0.50 * probeDiff
            } else {
                // Under strong casts (e.g. heavy tungsten/fluorescent) or missing neutral midtones,
                // anchor WB directly to ColorConstancy's target shift via the pure mid-grey probe.
                dAB = probeDiff
            }
            let w = 48.0 * (0.45 + 0.55 * Double(target.wbConfidence))
            colorErr += w * dAB * dAB
            deltaETerms += dAB
            deltaECount += 1.0
        }

        if optimizeSat && !chromas.isEmpty {
            chromas.sort()
            let c85 = percentile(chromas, pct: 85.0)
            let eC = abs(Double(c85 - target.targetChroma85))
            colorErr += 0.9 * eC * eC
            deltaETerms += 0.5 * eC
            deltaECount += 0.5
        }

        var crossoverErr = 0.0
        if optimizeCrossover {
            let hiProbeLab = predictOklab(Self.neutralHighProbe, adjust: colorOnlyAdjust)
            let hiBaseLab = predictOklab(Self.neutralHighProbe, adjust: wbOnlyAdjust)
            let hiProbeRel = SIMD2<Float>(hiProbeLab.a - hiBaseLab.a, hiProbeLab.b - hiBaseLab.b)
            let probeHi = Double(simd_length(hiProbeRel - target.targetHighlightShiftAB))
            let dHi: Double
            if ref.hasNeutralHigh && hW >= 3.0 && !strongGlobalShift {
                let curHi = SIMD2<Float>(hA / hW, hB / hW)
                let goalHi = ref.neutralHighAB + target.targetNeutralShiftAB + target.targetHighlightShiftAB
                let sampleHi = Double(simd_length(curHi - goalHi))
                dHi = 0.45 * sampleHi + 0.55 * probeHi
            } else {
                dHi = probeHi
            }
            crossoverErr += 30.0 * (0.4 + 0.6 * Double(target.highlightConfidence)) * dHi * dHi
            deltaETerms += 0.8 * dHi
            deltaECount += 0.8

            let shProbeLab = predictOklab(Self.neutralShadowProbe, adjust: colorOnlyAdjust)
            let shBaseLab = predictOklab(Self.neutralShadowProbe, adjust: wbOnlyAdjust)
            let shProbeRel = SIMD2<Float>(shProbeLab.a - shBaseLab.a, shProbeLab.b - shBaseLab.b)
            let probeSh = Double(simd_length(shProbeRel - target.targetShadowShiftAB))
            let dSh: Double
            if ref.hasNeutralShadow && sW >= 3.0 && !strongGlobalShift {
                let curSh = SIMD2<Float>(sA / sW, sB / sW)
                let goalSh = ref.neutralShadowAB + target.targetNeutralShiftAB + target.targetShadowShiftAB
                let sampleSh = Double(simd_length(curSh - goalSh))
                dSh = 0.45 * sampleSh + 0.55 * probeSh
            } else {
                dSh = probeSh
            }
            crossoverErr += 26.0 * (0.4 + 0.6 * Double(target.shadowConfidence)) * dSh * dSh
            deltaETerms += 0.7 * dSh
            deltaECount += 0.7
        }

        let skinErr = skinWSum > 0 ? 12.0 * (skinHueErrSum / skinWSum) : 0.0

        // Gentle L2 regularization preventing opposing sliders from canceling at large magnitudes.
        let regScale = 0.000018 * Double(target.contrastRegularization)
        let reg = regScale * (
            Double(adjust.red * adjust.red + adjust.green * adjust.green + adjust.blue * adjust.blue) * 0.004
            + Double(adjust.lights * adjust.lights) * 0.012
            + Double(adjust.darks * adjust.darks) * 0.012
            + Double(adjust.whites * adjust.whites) * 0.010
            + Double(adjust.blacks * adjust.blacks) * 0.010
            + Double(adjust.contrast * adjust.contrast) * 0.008
            + Double(adjust.brightness * adjust.brightness) * 0.005
            + Double(adjust.highlightRed * adjust.highlightRed + adjust.highlightGreen * adjust.highlightGreen + adjust.highlightBlue * adjust.highlightBlue) * 0.006
            + Double(adjust.shadowRed * adjust.shadowRed + adjust.shadowGreen * adjust.shadowGreen + adjust.shadowBlue * adjust.shadowBlue) * 0.006
        )

        let total = toneErr + colorErr + crossoverErr + skinErr + reg
        let residualDE = deltaECount > 0 ? (deltaETerms / deltaECount) : 0.0
        return LossBreakdown(
            total: total,
            residualDeltaE: residualDE,
            toneError: toneErr,
            colorError: colorErr,
            crossoverError: crossoverErr,
            skinError: skinErr
        )
    }

    // MARK: - Coordinate-Descent Optimizer

    /// Applies all 16 fields of `TasteBias` (respecting `scope` and `isGrey`), zero-centering RGB triplets,
    /// and enforcing hard safety clamps (`-500...500`, saturation `-5...5`).
    public static func applyTasteBiasAndClamp(
        _ base: AutoGrade.Result,
        bias: AutoGrade.TasteBias?,
        scope: AutoGrade.AutoGradeScope,
        isGrey: Bool
    ) -> AutoGrade.Result {
        var r = base
        if let b = bias {
            let allowWB = !isGrey && (scope == .all || scope == .colorOnly || scope == .wbOnly)
            let allowSat = !isGrey && (scope == .all || scope == .colorOnly)
            let allowTone = (scope == .all || scope == .toneOnly)
            let allowCross = !isGrey && (scope == .all || scope == .crossoverOnly)

            if allowWB {
                let rr = Double(r.red) + b.redOffset
                let gg = Double(r.green) + b.greenOffset
                let bb = Double(r.blue) + b.blueOffset
                let m = (rr + gg + bb) / 3.0
                let z = zeroSumInts(rr - m, gg - m, bb - m, limit: 500)
                r.red = z.0; r.green = z.1; r.blue = z.2
            }
            if allowTone {
                r.brightness = clamp500(Double(r.brightness) + b.brightnessOffset)
                r.contrast = clamp500(Double(r.contrast) + b.contrastOffset)
                r.lights = clamp500(Double(r.lights) + b.lightsOffset)
                r.darks = clamp500(Double(r.darks) + b.darksOffset)
                r.whites = clamp500(Double(r.whites) + b.whitesOffset)
                r.blacks = clamp500(Double(r.blacks) + b.blacksOffset)
            }
            if allowSat {
                let s = Int32((Double(r.saturation) + b.saturationOffset).rounded())
                r.saturation = min(max(s, -5), 5)
            }
            if allowCross {
                let hr = Double(r.highlightRed) + b.highlightRedOffset
                let hg = Double(r.highlightGreen) + b.highlightGreenOffset
                let hb = Double(r.highlightBlue) + b.highlightBlueOffset
                let hm = (hr + hg + hb) / 3.0
                let hz = zeroSumInts(hr - hm, hg - hm, hb - hm, limit: 500)
                r.highlightRed = hz.0; r.highlightGreen = hz.1; r.highlightBlue = hz.2

                let sr = Double(r.shadowRed) + b.shadowRedOffset
                let sg = Double(r.shadowGreen) + b.shadowGreenOffset
                let sb = Double(r.shadowBlue) + b.shadowBlueOffset
                let sm = (sr + sg + sb) / 3.0
                let sz = zeroSumInts(sr - sm, sg - sm, sb - sm, limit: 500)
                r.shadowRed = sz.0; r.shadowGreen = sz.1; r.shadowBlue = sz.2
            }
        }
        return clampHardSafety(r, scope: scope, isGrey: isGrey)
    }

    /// Enforces `AutoGradeScope`, B&W color zeroing, and hard safety clamps (`-500...500`, sat `-5...5`).
    public static func clampHardSafety(
        _ input: AutoGrade.Result,
        scope: AutoGrade.AutoGradeScope = .all,
        isGrey: Bool = false
    ) -> AutoGrade.Result {
        func c(_ v: Int32) -> Int32 { min(max(v, -500), 500) }
        let allowWB = !isGrey && (scope == .all || scope == .colorOnly || scope == .wbOnly)
        let allowSat = !isGrey && (scope == .all || scope == .colorOnly)
        let allowTone = (scope == .all || scope == .toneOnly)
        let allowCross = !isGrey && (scope == .all || scope == .crossoverOnly)

        return AutoGrade.Result(
            red: allowWB ? c(input.red) : 0,
            green: allowWB ? c(input.green) : 0,
            blue: allowWB ? c(input.blue) : 0,
            brightness: allowTone ? c(input.brightness) : 0,
            contrast: allowTone ? c(input.contrast) : 0,
            saturation: allowSat ? min(max(input.saturation, -5), 5) : 0,
            lights: allowTone ? c(input.lights) : 0,
            darks: allowTone ? c(input.darks) : 0,
            whites: allowTone ? c(input.whites) : 0,
            blacks: allowTone ? c(input.blacks) : 0,
            highlightRed: allowCross ? c(input.highlightRed) : 0,
            highlightGreen: allowCross ? c(input.highlightGreen) : 0,
            highlightBlue: allowCross ? c(input.highlightBlue) : 0,
            shadowRed: allowCross ? c(input.shadowRed) : 0,
            shadowGreen: allowCross ? c(input.shadowGreen) : 0,
            shadowBlue: allowCross ? c(input.shadowBlue) : 0
        )
    }

    @inline(__always)
    private static func clamp500(_ v: Double) -> Int32 {
        min(max(Int32(v.rounded()), -500), 500)
    }

    private static func zeroSumInts(_ r: Double, _ g: Double, _ b: Double, limit: Int32) -> (Int32, Int32, Int32) {
        let cr = min(max(r, Double(-limit)), Double(limit))
        let cg = min(max(g, Double(-limit)), Double(limit))
        let cb = min(max(b, Double(-limit)), Double(limit))
        let raw = [cr, cg, cb]
        var ints = raw.map { min(max(Int32($0.rounded()), -limit), limit) }
        var sum = ints[0] + ints[1] + ints[2]
        var guardIter = 0
        while sum != 0 && guardIter < 24 {
            guardIter += 1
            let step: Int32 = sum > 0 ? -1 : 1
            var bestIdx = -1
            var bestScore = -Double.infinity
            for i in 0..<3 {
                let cand = ints[i] + step
                if cand < -limit || cand > limit { continue }
                let residual = Double(ints[i]) - raw[i]
                let score = step < 0 ? residual : -residual
                if score > bestScore {
                    bestScore = score
                    bestIdx = i
                }
            }
            guard bestIdx >= 0 else { break }
            ints[bestIdx] += step
            sum += step
        }
        return (ints[0], ints[1], ints[2])
    }

    /// Decoupled saturation selector operating on pre-saturation `labBase` pixels so
    /// saturation cannot distort tone, WB, crossover, or skin-protection losses.
    private static func selectOptimalSaturation(
        samples: [SamplePixel],
        baseAdjust: Adjust,
        target: TargetSpec,
        range: ClosedRange<Int32>
    ) -> Int32 {
        let lo = max(-5, min(range.lowerBound, range.upperBound))
        let hi = min(5, max(range.lowerBound, range.upperBound))
        let pref = min(max(target.preferredSaturation, lo), hi)
        guard !samples.isEmpty else { return pref }

        var baseLabs: [(lab: OklabColor, skinWeight: Float, includeChroma: Bool)] = []
        baseLabs.reserveCapacity(samples.count)
        for px in samples {
            let det = predictOklabDetailed(px, adjust: baseAdjust)
            let base = det.labBase
            let inc = base.L >= 0.12 && base.L <= 0.95 && px.skinWeight < 0.6
            baseLabs.append((lab: base, skinWeight: px.skinWeight, includeChroma: inc))
        }

        let totalCount = Double(max(1, baseLabs.count))
        var bestSat = pref
        var bestScore = Double.infinity

        for s in lo...hi {
            var chromas: [Float] = []
            chromas.reserveCapacity(baseLabs.count)
            var outOfGamutCount = 0

            for item in baseLabs {
                let satLab = s != 0
                    ? Oklab.applyVibrancePunch(item.lab, saturation: s, externalSkinWeight: item.skinWeight)
                    : item.lab
                if item.includeChroma {
                    chromas.append(satLab.chroma)
                }
                if !Oklab.isInSrgbGamut(Oklab.oklabToLinear(satLab), epsilon: 1e-3) {
                    outOfGamutCount += 1
                }
            }

            guard !chromas.isEmpty else { return pref }
            chromas.sort()
            let c85 = percentile(chromas, pct: 85.0)
            let eC = Double(c85 - target.targetChroma85)
            let gamutClipFrac = Double(outOfGamutCount) / totalCount
            let reg = 0.0020 * Double((s - pref) * (s - pref))
            let score = 18.0 * eC * eC + 0.15 * gamutClipFrac + reg
            if score + 1e-9 < bestScore {
                bestScore = score
                bestSat = s
            }
        }
        return bestSat
    }

    /// Runs closed-loop multi-scale coordinate descent from `initial` (and guarantees improvement vs `Adjust()`).
    public static func solve(
        samples: [SamplePixel],
        initial: AutoGrade.Result = AutoGrade.Result(),
        target: TargetSpec,
        tasteBias: AutoGrade.TasteBias? = nil
    ) -> Solution {
        let allowWB = !target.isGrey && (target.scope == .all || target.scope == .colorOnly || target.scope == .wbOnly)
        let allowSat = !target.isGrey && (target.scope == .all || target.scope == .colorOnly)
        let allowTone = (target.scope == .all || target.scope == .toneOnly)
        let allowCross = !target.isGrey && (target.scope == .all || target.scope == .crossoverOnly)

        let ref = buildReferenceStats(samples)

        let zeroEval = evaluateInternal(samples: samples, adjust: Adjust(), target: target, ref: ref, includeSaturationTerm: false)
        var best = Params(clampHardSafety(initial, scope: target.scope, isGrey: target.isGrey))
        best.saturation = allowSat ? min(max(target.preferredSaturation, target.minSaturation), target.maxSaturation) : 0
        var bestEval = evaluateInternal(samples: samples, adjust: best.toAdjust(), target: target, ref: ref, includeSaturationTerm: false)

        // Never start worse than neutral zero.
        if bestEval.total > zeroEval.total {
            best = Params()
            best.saturation = allowSat ? min(max(target.preferredSaturation, target.minSaturation), target.maxSaturation) : 0
            bestEval = zeroEval
        }

        let initialDeltaE = zeroEval.residualDeltaE
        let initialLoss = zeroEval.total
        var iterations = 0

        let zeroSumDirs: [(Int32, Int32, Int32)] = [
            (1, -1, 0), (-1, 1, 0),
            (1, 0, -1), (-1, 0, 1),
            (0, 1, -1), (0, -1, 1),
        ]

        let stepSchedule: [(tone: Int32, endpt: Int32, wb: Int32, cross: Int32)] = [
            (40, 35, 35, 25),
            (20, 20, 20, 15),
            (10, 10, 10, 10),
            (5, 5, 5, 5),
        ]

        func tryCandidate(_ cand: Params) -> Bool {
            iterations += 1
            let ev = evaluateInternal(samples: samples, adjust: cand.toAdjust(), target: target, ref: ref, includeSaturationTerm: false)
            if ev.total + 1e-7 < bestEval.total {
                best = cand
                bestEval = ev
                return true
            }
            return false
        }

        for schedule in stepSchedule {
            var improvedAny = false
            for _ in 0..<2 {
                var improvedPass = false

                if allowTone {
                    // Brightness
                    for sign: Int32 in [-1, 1] {
                        let next = best.brightness + sign * schedule.tone
                        if next >= -260 && next <= 260 {
                            var c = best; c.brightness = next
                            if tryCandidate(c) { improvedPass = true }
                        }
                    }
                    // Contrast
                    for sign: Int32 in [-1, 1] {
                        let next = best.contrast + sign * schedule.tone
                        if next >= -100 && next <= 240 {
                            var c = best; c.contrast = next
                            if tryCandidate(c) { improvedPass = true }
                        }
                    }
                    // Lights & Darks
                    for sign: Int32 in [-1, 1] {
                        let nl = best.lights + sign * schedule.tone
                        if nl >= -260 && nl <= 220 {
                            var c = best; c.lights = nl
                            if tryCandidate(c) { improvedPass = true }
                        }
                        let nd = best.darks + sign * schedule.tone
                        if nd >= -220 && nd <= 220 {
                            var c = best; c.darks = nd
                            if tryCandidate(c) { improvedPass = true }
                        }
                    }
                    // Whites & Blacks endpoint anchors
                    for sign: Int32 in [-1, 1] {
                        let nw = best.whites + sign * schedule.endpt
                        if nw >= -240 && nw <= 220 {
                            var c = best; c.whites = nw
                            if tryCandidate(c) { improvedPass = true }
                        }
                        let nb = best.blacks + sign * schedule.endpt
                        if nb >= -220 && nb <= 200 {
                            var c = best; c.blacks = nb
                            if tryCandidate(c) { improvedPass = true }
                        }
                    }
                }

                if allowWB {
                    for d in zeroSumDirs {
                        let nr = best.red + d.0 * schedule.wb
                        let ng = best.green + d.1 * schedule.wb
                        let nb = best.blue + d.2 * schedule.wb
                        if abs(nr) <= 240 && abs(ng) <= 240 && abs(nb) <= 240 {
                            var c = best; c.red = nr; c.green = ng; c.blue = nb
                            if tryCandidate(c) { improvedPass = true }
                        }
                    }
                }

                if allowCross {
                    for d in zeroSumDirs {
                        let hr = best.highlightRed + d.0 * schedule.cross
                        let hg = best.highlightGreen + d.1 * schedule.cross
                        let hb = best.highlightBlue + d.2 * schedule.cross
                        if abs(hr) <= 150 && abs(hg) <= 150 && abs(hb) <= 150 {
                            var c = best; c.highlightRed = hr; c.highlightGreen = hg; c.highlightBlue = hb
                            if tryCandidate(c) { improvedPass = true }
                        }
                        let sr = best.shadowRed + d.0 * schedule.cross
                        let sg = best.shadowGreen + d.1 * schedule.cross
                        let sb = best.shadowBlue + d.2 * schedule.cross
                        if abs(sr) <= 130 && abs(sg) <= 130 && abs(sb) <= 130 {
                            var c = best; c.shadowRed = sr; c.shadowGreen = sg; c.shadowBlue = sb
                            if tryCandidate(c) { improvedPass = true }
                        }
                    }
                }

                if improvedPass {
                    improvedAny = true
                } else {
                    break
                }
            }
            if !improvedAny && schedule.tone <= 10 {
                continue
            }
        }

        if allowSat {
            best.saturation = selectOptimalSaturation(
                samples: samples,
                baseAdjust: best.toAdjust(),
                target: target,
                range: target.minSaturation...target.maxSaturation
            )
            bestEval = evaluateInternal(samples: samples, adjust: best.toAdjust(), target: target, ref: ref, includeSaturationTerm: true)
        } else {
            best.saturation = 0
        }

        let solvedResult = applyTasteBiasAndClamp(
            best.toResult(),
            bias: tasteBias,
            scope: target.scope,
            isGrey: target.isGrey
        )
        let crossoverCorrected = solvedResult.highlightRed != 0 || solvedResult.highlightGreen != 0 || solvedResult.highlightBlue != 0
            || solvedResult.shadowRed != 0 || solvedResult.shadowGreen != 0 || solvedResult.shadowBlue != 0

        return Solution(
            result: solvedResult,
            initialDeltaE: initialDeltaE,
            residualDeltaE: bestEval.residualDeltaE,
            initialLoss: initialLoss,
            finalLoss: bestEval.total,
            iterations: iterations,
            skinProtected: target.protectSkin && ref.hasSkin,
            crossoverCorrected: crossoverCorrected
        )
    }
}
