import Foundation
import simd
import PakonImageCore

/// Closed-loop Oklab coordinate-descent optimizer predicting `Adjust` with exact zone-weight
/// parity to `Colour.applyZoneAdjust` and vibrance order parity to `ICC.swift`.
public enum ClosedLoopSolver {
    public struct SamplePixel: Sendable {
        public var srgb: SIMD3<Float>
        public var linear: SIMD3<Float>
        public var rpd: (Float, Float, Float)
        public var oklab: OklabColor
        public var weight, skinWeight, subjectWeight, skyWeight: Float
        public var isNeutralMid, isNeutralHigh, isNeutralShadow, hasExactRpd: Bool

        public init(
            srgb: SIMD3<Float>, weight: Float = 1.0,
            skinWeight: Float? = nil, subjectWeight: Float = 0.0, skyWeight: Float? = nil
        ) {
            let clamped = simd_clamp(srgb, .zero, SIMD3<Float>(repeating: 1.0))
            let lin = Oklab.srgbToLinear(clamped), lab = Oklab.linearToOklab(lin)
            self.srgb = clamped; self.linear = lin; self.rpd = Oklab.linearToPseudoRPD(lin)
            self.oklab = lab; self.weight = max(weight, 0.05)
            self.skinWeight = min(max(skinWeight ?? Oklab.skinLocusWeight(lab), 0.0), 1.0)
            self.subjectWeight = min(max(subjectWeight, 0.0), 1.0)
            self.skyWeight = min(max(skyWeight ?? Oklab.skyLocusWeight(lab), 0.0), 1.0)
            let c = lab.chroma, free = self.skinWeight < 0.35 && self.skyWeight < 0.35
            self.isNeutralMid = free && c < 0.075 && lab.L >= 0.25 && lab.L <= 0.85
            self.isNeutralHigh = free && c < 0.085 && lab.L >= 0.70 && lab.L <= 0.985
            self.isNeutralShadow = self.skinWeight < 0.35 && c < 0.080 && lab.L >= 0.14 && lab.L <= 0.48
            self.hasExactRpd = false
        }

        public init(
            rpd: (Float, Float, Float), srgb: SIMD3<Float>, weight: Float = 1.0,
            skinWeight: Float? = nil, subjectWeight: Float = 0.0, skyWeight: Float? = nil
        ) {
            self.init(srgb: srgb, weight: weight, skinWeight: skinWeight, subjectWeight: subjectWeight, skyWeight: skyWeight)
            self.rpd = (
                rpd.0.isFinite ? min(max(rpd.0, 0), 4095) : 0,
                rpd.1.isFinite ? min(max(rpd.1, 0), 4095) : 0,
                rpd.2.isFinite ? min(max(rpd.2, 0), 4095) : 0
            )
            self.hasExactRpd = true
        }
    }

    public struct TargetSpec: Sendable {
        public var targetMidL, targetWhiteL, targetBlackL, targetHighL, targetShadowL: Float
        public var targetUpperMidL: Float?
        public var targetNeutralShiftAB, targetHighlightShiftAB, targetShadowShiftAB: SIMD2<Float>
        public var targetChroma85: Float
        public var preferredSaturation, minSaturation, maxSaturation: Int32
        public var preferredSkinHueRadians: Float
        public var protectSkin, isGrey: Bool
        public var scope: AutoGrade.AutoGradeScope
        public var moodMode: AutoGrade.MoodMode
        public var wbConfidence, highlightConfidence, shadowConfidence, contrastRegularization: Float
        public var contrastRange, lightsRange, darksRange, whitesRange, blacksRange: ClosedRange<Int32>
        public var shadowCrossLimit, maxShadowGreen: Int32
        public var maxToneDeltaFromInitial, preferredContrast: Int32?
        public var subjectMinL, subjectMaxL: Float
        public var allowPostSatTonePolish: Bool
        public var toeSeparationScale, shadowSeparationScale: Float

        public init(
            targetMidL: Float = 0.57, targetWhiteL: Float = 0.93, targetBlackL: Float = 0.08,
            targetHighL: Float = 0.88, targetShadowL: Float = 0.36,
            targetNeutralShiftAB: SIMD2<Float> = .zero, targetHighlightShiftAB: SIMD2<Float> = .zero,
            targetShadowShiftAB: SIMD2<Float> = .zero, targetChroma85: Float = 0.15,
            preferredSaturation: Int32 = 2, minSaturation: Int32 = 0, maxSaturation: Int32 = 3,
            preferredSkinHueRadians: Float = Oklab.preferredSkinHueRadians,
            protectSkin: Bool = false, isGrey: Bool = false,
            scope: AutoGrade.AutoGradeScope = .all, moodMode: AutoGrade.MoodMode = .natural,
            wbConfidence: Float = 0.7, highlightConfidence: Float = 0.5, shadowConfidence: Float = 0.4,
            contrastRegularization: Float = 1.0,
            contrastRange: ClosedRange<Int32> = -100...240, lightsRange: ClosedRange<Int32> = -260...220,
            darksRange: ClosedRange<Int32> = -220...220, whitesRange: ClosedRange<Int32> = -240...220,
            blacksRange: ClosedRange<Int32> = -220...200,
            shadowCrossLimit: Int32 = 130, maxShadowGreen: Int32 = 130,
            maxToneDeltaFromInitial: Int32? = nil, preferredContrast: Int32? = nil,
            subjectMinL: Float = 0.0, subjectMaxL: Float = 0.88,
            allowPostSatTonePolish: Bool = true,
            toeSeparationScale: Float = 0.90, shadowSeparationScale: Float = 0.90,
            targetUpperMidL: Float? = nil
        ) {
            self.targetMidL = targetMidL; self.targetWhiteL = targetWhiteL; self.targetBlackL = targetBlackL
            self.targetHighL = targetHighL; self.targetShadowL = targetShadowL
            self.targetUpperMidL = targetUpperMidL
            self.targetNeutralShiftAB = targetNeutralShiftAB; self.targetHighlightShiftAB = targetHighlightShiftAB
            self.targetShadowShiftAB = targetShadowShiftAB; self.targetChroma85 = targetChroma85
            self.preferredSaturation = preferredSaturation
            self.minSaturation = min(minSaturation, maxSaturation)
            self.maxSaturation = max(minSaturation, maxSaturation)
            self.preferredSkinHueRadians = preferredSkinHueRadians
            self.protectSkin = protectSkin; self.isGrey = isGrey
            self.scope = scope; self.moodMode = moodMode
            self.wbConfidence = wbConfidence; self.highlightConfidence = highlightConfidence
            self.shadowConfidence = shadowConfidence; self.contrastRegularization = contrastRegularization
            self.contrastRange = contrastRange; self.lightsRange = lightsRange; self.darksRange = darksRange
            self.whitesRange = whitesRange; self.blacksRange = blacksRange
            self.shadowCrossLimit = shadowCrossLimit; self.maxShadowGreen = maxShadowGreen
            self.maxToneDeltaFromInitial = maxToneDeltaFromInitial; self.preferredContrast = preferredContrast
            self.subjectMinL = subjectMinL; self.subjectMaxL = subjectMaxL
            self.allowPostSatTonePolish = allowPostSatTonePolish
            self.toeSeparationScale = toeSeparationScale; self.shadowSeparationScale = shadowSeparationScale
        }
    }

    public struct LossBreakdown: Equatable, Sendable {
        public var total, residualDeltaE, toneError, colorError, crossoverError, skinError: Double
    }

    public struct Solution: Equatable, Sendable {
        public var result: AutoGrade.Result
        public var initialDeltaE, residualDeltaE, initialLoss, finalLoss: Double
        public var iterations: Int
        public var skinProtected, crossoverCorrected: Bool
    }

    private static let cachedRpdTable: Table3D? = try? ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)
    private static let neutralMidProbe = SamplePixel(srgb: SIMD3(repeating: 0.465), weight: 1, skinWeight: 0, skyWeight: 0)
    private static let neutralHighProbe = SamplePixel(srgb: SIMD3(repeating: 0.80), weight: 1, skinWeight: 0, skyWeight: 0)
    private static let neutralShadowProbe = SamplePixel(srgb: SIMD3(repeating: 0.24), weight: 1, skinWeight: 0, skyWeight: 0)

    private static func makeAdjust(_ r: AutoGrade.Result) -> Adjust {
        Adjust(
            red: r.red, green: r.green, blue: r.blue,
            brightness: r.brightness, contrast: r.contrast, sharpness: 0,
            saturation: r.saturation, tone: .none,
            lights: r.lights, darks: r.darks, whites: r.whites, blacks: r.blacks,
            highlightRed: r.highlightRed, highlightGreen: r.highlightGreen, highlightBlue: r.highlightBlue,
            shadowRed: r.shadowRed, shadowGreen: r.shadowGreen, shadowBlue: r.shadowBlue
        )
    }

    /// Fit the local toe to the display range of the fitted scanner grade.
    /// A denser sample stabilizes the black percentile without changing the slider search.
    static func fitShadowToe(
        image: ImageU8, postPfdRpd: ImageF32?, result: AutoGrade.Result,
        lift: Float
    ) -> ShadowToe? {
        guard lift >= 0.1 else { return nil }
        let samples = samplePixels(from: image, postPfdRpd: postPfdRpd, maxSamples: 576)
        guard samples.count >= 64 else { return nil }
        let adjust = makeAdjust(result)
        let rendered = samples.map { Oklab.oklabToSrgb(predictOklab($0, adjust: adjust)) }
        let lumaWeights = SIMD3<Float>(0.2126, 0.7152, 0.0722) * 255
        let luma = rendered.map { simd_dot($0, lumaWeights) }.sorted()
        let p02 = percentile(luma, pct: 2), p05 = percentile(luma, pct: 5)
        let p10 = percentile(luma, pct: 10), p25 = percentile(luma, pct: 25)
        guard p25 - p10 >= 4, p10 - p05 >= 0.75, p05 - p02 >= 0.5 else { return nil }
        // Reserve a margin for proxy sampling and preview versus export quantization.
        let floor = max(0, p02 + 0.75)
        let ceiling = min(100, p25)
        guard ceiling - floor >= 8 else { return nil }
        let curve = ShadowToe(floor: floor, ceiling: ceiling, lift: lift)
        let corrected = rendered.map { simd_dot(curve.applying(to: $0), lumaWeights) }.sorted()
        let b = percentile(corrected, pct: 2), t = percentile(corrected, pct: 5), q = percentile(corrected, pct: 10)
        guard abs(b - p02) <= 0.15, t - b >= p05 - p02 - 0.02, q - t >= p10 - p05 - 0.02,
              q - b > p10 - p02 + 0.05 else { return nil }
        return curve
    }

    static func clampShadowCrossoverRGB(_ rgb: (Int32, Int32, Int32), limit: Int32, maxGreen: Int32) -> (Int32, Int32, Int32) {
        var (r, g, b) = rgb
        if g > maxGreen {
            let excess = g - maxGreen, half = excess / 2
            g = maxGreen
            r = min(max(r + half, -limit), limit)
            b = min(max(b + (excess - half), -limit), limit)
            let rem = r + g + b
            if rem != 0 {
                if abs(r - rem) <= limit { r -= rem }
                else if abs(b - rem) <= limit { b -= rem }
            }
        }
        return (r, g, b)
    }

    // MARK: - Sampling

    public static func samplePixels(
        from image: ImageU8,
        postPfdRpd: ImageF32? = nil,
        semantic: AutoGrade.SemanticFrameContext? = nil,
        maxSamples: Int = 144
    ) -> [SamplePixel] {
        let rows = image.rows, cols = image.cols, ch = image.channels
        guard rows > 0, cols > 0, ch > 0, image.data.count >= rows * cols * ch else { return [] }
        let roi = AutoGrade.detectActiveROI(image: image)
        let x0 = max(0, min(cols - 1, roi.x0)), x1 = max(x0 + 1, min(cols, roi.x1))
        let y0 = max(0, min(rows - 1, roi.y0)), y1 = max(y0 + 1, min(rows, roi.y1))
        let step = max(1, Int((Double((x1 - x0) * (y1 - y0)) / Double(max(maxSamples, 16))).squareRoot().rounded(.up)))
        let validRpd: ImageF32? = {
            guard let r = postPfdRpd, r.rows == rows, r.cols == cols, r.channels >= 3,
                  r.data.count >= rows * cols * r.channels else { return nil }
            return r
        }()
        let rpdCh = validRpd?.channels ?? 0
        let mw = semantic?.maskWidth ?? 0, mh = semantic?.maskHeight ?? 0
        let hasMasks = mw > 0 && mh > 0

        @inline(__always) func maskAt(_ m: [Float]?, _ x: Int, _ y: Int) -> Float? {
            guard hasMasks, let m, m.count >= mw * mh else { return nil }
            return m[min(mh - 1, max(0, (y * mh) / rows)) * mw + min(mw - 1, max(0, (x * mw) / cols))]
        }

        var out: [SamplePixel] = []
        out.reserveCapacity(maxSamples + 32)
        let inv255: Float = 1.0 / 255.0
        @inline(__always) func cellOffset(_ cellX: Int, _ cellY: Int, _ extent: Int, salt: UInt64) -> Int {
            guard extent > 1 else { return 0 }
            var z = UInt64(cellX) &* 0x9E3779B185EBCA87
            z ^= UInt64(cellY) &* 0xC2B2AE3D27D4EB4F
            z ^= salt
            z ^= z >> 30; z &*= 0xBF58476D1CE4E5B9
            z ^= z >> 27; z &*= 0x94D049BB133111EB
            z ^= z >> 31
            return Int(z % UInt64(extent))
        }
        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            let rpdData = validRpd?.data
            let cellRows = (y1 - y0 + step - 1) / step
            let cellCols = (x1 - x0 + step - 1) / step
            for cellY in 0..<cellRows {
                let cellY0 = y0 + cellY * step, cellH = min(step, y1 - cellY0)
                let y = cellY0 + cellOffset(0, cellY, cellH, salt: 0x243F6A8885A308D3)
                let rowOff = y * cols * ch, rpdRowOff = y * cols * rpdCh
                for cellX in 0..<cellCols {
                    let cellX0 = x0 + cellX * step, cellW = min(step, x1 - cellX0)
                    let x = cellX0 + cellOffset(cellX, cellY, cellW, salt: 0x13198A2E03707344)
                    let off = rowOff + x * ch
                    let srgb = ch >= 3
                        ? SIMD3(Float(ptr[off]) * inv255, Float(ptr[off + 1]) * inv255, Float(ptr[off + 2]) * inv255)
                        : SIMD3(repeating: Float(ptr[off]) * inv255)
                    let extSkin: Float? = semantic.flatMap { sem in
                        if !sem.hasFaces || sem.skinFraction < 0.005 { return 0.0 }
                        return (hasMasks && sem.skinMask != nil) ? (maskAt(sem.skinMask, x, y) ?? 0.0) : nil
                    }
                    let extSubj = maskAt(semantic?.subjectMask, x, y) ?? 0.0
                    let extSky = maskAt(semantic?.skyMask, x, y)
                    let weight = 1.0 + 0.55 * min(max(extSubj, 0), 1)
                    if let rpdData {
                        let ro = rpdRowOff + x * rpdCh
                        out.append(SamplePixel(rpd: (rpdData[ro], rpdData[ro + 1], rpdData[ro + 2]), srgb: srgb,
                                               weight: weight, skinWeight: extSkin, subjectWeight: extSubj, skyWeight: extSky))
                    } else {
                        out.append(SamplePixel(srgb: srgb, weight: weight, skinWeight: extSkin, subjectWeight: extSubj, skyWeight: extSky))
                    }
                }
            }
        }
        return out
    }

    public static func samplePixels(fromStats s: AutoGrade.FrameStats) -> [SamplePixel] {
        let pcts = [s.y01, s.y02, s.y05, s.y10, s.y25, s.y50, s.y75, s.y90, s.y95, s.y98, s.y99]
        var samples: [SamplePixel] = []
        samples.reserveCapacity(pcts.count * 2)
        for (i, yVal) in pcts.enumerated() {
            let cast = yVal <= 95 ? (s.shadowCastR, s.shadowCastG, s.shadowCastB)
                : (yVal >= 170 ? (s.highlightCastR, s.highlightCastG, s.highlightCastB) : (s.castR, s.castG, s.castB))
            let b = max(yVal, 2.0) / 255.0
            let neutral = SIMD3(Float(min(max(b * pow(10, cast.0), 0), 1)),
                                Float(min(max(b * pow(10, cast.1), 0), 1)),
                                Float(min(max(b * pow(10, cast.2), 0), 1)))
            samples.append(SamplePixel(srgb: neutral, weight: (i == 1 || i == 5 || i == 8 || i == 9) ? 1.5 : 1.0, skinWeight: 0, skyWeight: 0))
            let cMag = Float(max(0.02, (i >= 7 ? s.c85 : s.c50) * 0.45))
            samples.append(SamplePixel(srgb: SIMD3(min(max(neutral.x + cMag * 0.65, 0), 1),
                                                   min(max(neutral.y + cMag * 0.05, 0), 1),
                                                   min(max(neutral.z - cMag * 0.60, 0), 1)),
                                       weight: 0.5, skinWeight: 0, skyWeight: 0))
        }
        return samples
    }

    // MARK: - Forward Prediction

    @inline(__always)
    public static func predictOklab(_ sample: SamplePixel, adjust: Adjust) -> OklabColor {
        predictOklabDetailed(sample, adjust: adjust).labSat
    }

    @inline(__always)
    private static func predictOklabDetailed(
        _ sample: SamplePixel, adjust: Adjust
    ) -> (labBase: OklabColor, labSat: OklabColor, linOverflow: Float, newlyClipped: Bool) {
        let rpdOut = Oklab.applyRpdUser(sample.rpd, contrastSlope: adjust.contrastSlope, offsets: adjust.offsets, zone: adjust.zoneAdjust)
        let clampedLin: SIMD3<Float>
        let linOverflow: Float
        let newlyClipped: Bool

        if sample.hasExactRpd, let tbl = cachedRpdTable {
            let rpd01 = (
                min(max(rpdOut.0 / 4095, 0), 1),
                min(max(rpdOut.1 / 4095, 0), 1),
                min(max(rpdOut.2 / 4095, 0), 1)
            )
            let s = tbl.lookupTetra(rpd01.0, rpd01.1, rpd01.2)
            let predSrgb = SIMD3(min(max(s.0, 0), 1), min(max(s.1, 0), 1), min(max(s.2, 0), 1))
            clampedLin = Oklab.srgbToLinear(predSrgb)
            let origMax = max(sample.rpd.0, max(sample.rpd.1, sample.rpd.2))
            let predMax = max(rpdOut.0, max(rpdOut.1, rpdOut.2)), knee: Float = 2300
            linOverflow = predMax > knee ? (origMax < knee ? (predMax - knee) : max(0, predMax - origMax)) / 220 : 0
            newlyClipped = predSrgb.max() >= 0.992 && sample.srgb.max() < 0.985

            let labBase = Oklab.linearToOklab(clampedLin)
            let labSat: OklabColor
            if adjust.saturation != 0 {
                let hybSrgb = SaturationModel.applyHybridRpdNode(
                    rpd01: rpd01,
                    baseSrgb: (predSrgb.x, predSrgb.y, predSrgb.z),
                    baseTable: tbl,
                    saturation: adjust.saturation
                )
                var ok = Oklab.srgbToOklab(hybSrgb)
                // Respect external Vision face-mask skin protection if stronger than color-locus weight.
                if adjust.saturation > 0 && sample.skinWeight > 0.05 {
                    let c0 = labBase.chroma
                    let c1 = ok.chroma
                    if c1 > c0 + 1e-4 {
                        let reined = SaturationModel.applySkinChromaRein(
                            chroma: c1, baseChroma: c0, skinWeight: min(sample.skinWeight, 1.0)
                        )
                        let sc = reined / c1
                        ok = OklabColor(L: ok.L, a: ok.a * sc, b: ok.b * sc)
                    }
                }
                labSat = ok
            } else {
                labSat = labBase
            }
            return (labBase, labSat, linOverflow, newlyClipped)
        } else {
            let inv: Float = 1.0 / Oklab.rpdPerStop
            let linR = sample.linear.x > 1e-6 && rpdOut.0 > 0.5 ? sample.linear.x * exp2f((rpdOut.0 - sample.rpd.0) * inv) : 0
            let linG = sample.linear.y > 1e-6 && rpdOut.1 > 0.5 ? sample.linear.y * exp2f((rpdOut.1 - sample.rpd.1) * inv) : 0
            let linB = sample.linear.z > 1e-6 && rpdOut.2 > 0.5 ? sample.linear.z * exp2f((rpdOut.2 - sample.rpd.2) * inv) : 0
            let origMax = max(sample.linear.x, max(sample.linear.y, sample.linear.z))
            let predMax = max(linR, max(linG, linB))
            linOverflow = (predMax > 0.96 && origMax < 0.96) ? (predMax - 0.96) : 0
            newlyClipped = linOverflow > 0.05
            clampedLin = SIMD3(min(max(linR, 0), 1), min(max(linG, 0), 1), min(max(linB, 0), 1))
        }

        let labBase = Oklab.linearToOklab(clampedLin)
        let labSat = adjust.saturation != 0
            ? Oklab.applyVibrancePunch(labBase, saturation: adjust.saturation, externalSkinWeight: sample.skinWeight)
            : labBase
        return (labBase, labSat, linOverflow, newlyClipped)
    }

    // MARK: - Loss Evaluation

    private static func percentile(_ sorted: [Float], pct: Float) -> Float {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(max(pct / 100, 0), 1) * Float(sorted.count - 1)
        let lo = Int(idx), hi = min(sorted.count - 1, lo + 1)
        return sorted[lo] + (idx - Float(lo)) * (sorted[hi] - sorted[lo])
    }

    private struct ReferenceStats {
        var hasSkin: Bool
        var toeWidth, shadowWidth: Float
    }

    private static func buildReferenceStats(_ samples: [SamplePixel]) -> ReferenceStats {
        let l = samples.map { $0.oklab.L }.sorted()
        let p02 = percentile(l, pct: 2), p05 = percentile(l, pct: 5), p10 = percentile(l, pct: 10)
        return ReferenceStats(hasSkin: samples.contains { $0.skinWeight > 0.35 }, toeWidth: p05 - p02, shadowWidth: p10 - p05)
    }

    public static func evaluate(samples: [SamplePixel], adjust: Adjust, target: TargetSpec) -> LossBreakdown {
        evaluateInternal(samples: samples, adjust: adjust, target: target, ref: buildReferenceStats(samples))
    }

    private static func evaluateInternal(
        samples: [SamplePixel], adjust: Adjust, target: TargetSpec, ref: ReferenceStats,
        includeSaturationTerm: Bool = true, includeToneTerm: Bool = true,
        includeColorTerms: Bool = true, postSaturation: Bool = false
    ) -> LossBreakdown {
        guard !samples.isEmpty else {
            return LossBreakdown(total: 0, residualDeltaE: 0, toneError: 0, colorError: 0, crossoverError: 0, skinError: 0)
        }
        let optTone = includeToneTerm && (target.scope == .all || target.scope == .toneOnly)
        let optWB = includeColorTerms && !target.isGrey && (target.scope == .all || target.scope == .colorOnly || target.scope == .wbOnly)
        let optSat = includeSaturationTerm && includeColorTerms && !target.isGrey && (target.scope == .all || target.scope == .colorOnly)
        let optCross = includeColorTerms && !target.isGrey && (target.scope == .all || target.scope == .crossoverOnly)
        let evalSkin = includeColorTerms && target.protectSkin && !target.isGrey && ref.hasSkin

        var lumas: [Float] = [], chromas: [Float] = []
        if optTone { lumas.reserveCapacity(samples.count) }
        if optSat { chromas.reserveCapacity(samples.count) }
        var skinHueErrSum = 0.0, skinWSum = 0.0, clipPenalty = 0.0, crushPenalty = 0.0, colorClipSum = 0.0
        var newClipCount = 0
        var skinLSum = 0.0, skinLWSum = 0.0, subjLSum = 0.0, subjWSum = 0.0
        let strongShift = simd_length(target.targetNeutralShiftAB) > 0.010

        if optTone || optSat || evalSkin || optWB || optCross {
            for px in samples {
                let d = predictOklabDetailed(px, adjust: adjust)
                let pred = postSaturation ? d.labSat : d.labBase
                if optTone {
                    if postSaturation && !Oklab.isInSrgbGamut(Oklab.oklabToLinear(pred), epsilon: 1e-3) { clipPenalty += 0.30 }
                    lumas.append(pred.L)
                    if d.linOverflow > 0 { let ov = Double(d.linOverflow); clipPenalty += ov * ov * 24.0 }
                    if d.newlyClipped { newClipCount += 1 }
                    if pred.L < 0.016 && px.oklab.L > 0.065 { let un = Double(0.016 - pred.L); crushPenalty += un * un * 8.0 }
                    if target.subjectMinL > 0 {
                        if px.skinWeight > 0.35 { skinLSum += Double(px.skinWeight * pred.L); skinLWSum += Double(px.skinWeight) }
                        if px.subjectWeight > 0.35 { subjLSum += Double(px.subjectWeight * pred.L); subjWSum += Double(px.subjectWeight) }
                    }
                }
                if (optWB || optCross) && d.linOverflow > 0 { let ov = Double(d.linOverflow); colorClipSum += ov * ov }
                if optSat && px.skyWeight < 0.5 && px.skinWeight < 0.4 { chromas.append(d.labSat.chroma) }
                if evalSkin && px.skinWeight > 0.25 && pred.chroma > 0.02 {
                    let excess = max(0, abs(Double(Oklab.hueAngleDiffRadians(pred.hueRadians, target.preferredSkinHueRadians))) - 0.21)
                    let drift = strongShift ? 0 : max(0, abs(Double(Oklab.hueAngleDiffRadians(pred.hueRadians, px.oklab.hueRadians))) - 0.09)
                    let clipSkin = (pred.L > 0.90 && px.oklab.L < 0.86) ? Double(pred.L - 0.90) : 0
                    skinHueErrSum += Double(px.skinWeight) * (excess * excess + drift * drift + clipSkin * clipSkin * 4)
                    skinWSum += Double(px.skinWeight)
                }
            }
        }

        let invN = 1.0 / Double(samples.count)
        var toneErr = 0.0, deTerms = 0.0, deCount = 0.0
        if optTone {
            lumas.sort()
            let p02 = percentile(lumas, pct: 2), p25 = percentile(lumas, pct: 25), p50 = percentile(lumas, pct: 50)
            let p75 = percentile(lumas, pct: 75), p95 = percentile(lumas, pct: 95), p98 = percentile(lumas, pct: 98)
            let eMid = abs(Double(p50 - target.targetMidL)), eWht = abs(Double(p98 - target.targetWhiteL))
            let eBlk = abs(Double(p02 - target.targetBlackL)), eHi = abs(Double(p95 - target.targetHighL))
            let eSh = abs(Double(p25 - target.targetShadowL))
            // Asymmetric black weight keeps p02 anchored near blackPoint instead of floating upward.
            let wBlk = p02 > target.targetBlackL ? (target.isGrey ? 3.2 : 3.8) : (target.isGrey ? 1.8 : 2.0)
            let newClipFrac = Double(newClipCount) * invN
            let excessClip = max(0.0, newClipFrac - 0.015)
            toneErr = 2.6 * eMid * eMid + 2.4 * eWht * eWht + wBlk * eBlk * eBlk
                + 1.3 * eHi * eHi + 1.1 * eSh * eSh + (clipPenalty + crushPenalty) * invN
                + 35.0 * excessClip * excessClip
            if let upperMidTarget = target.targetUpperMidL {
                let eUpperMid = Double(p75 - upperMidTarget)
                toneErr += 0.9 * eUpperMid * eUpperMid
                deTerms += eUpperMid; deCount += 1
            }
            if target.subjectMinL > 0 {
                let useSkin = skinLWSum > 0.5
                if useSkin || (!target.protectSkin && subjWSum > 0.5) {
                    let subjL = Float((useSkin ? skinLSum : subjLSum) / (useSkin ? skinLWSum : subjWSum))
                    let under = Double(max(0, target.subjectMinL - subjL)), over = Double(max(0, subjL - target.subjectMaxL))
                    toneErr += 1.4 * (under * under + over * over)
                }
            }
            deTerms += (eMid + eWht + eBlk + eHi + eSh) / 5; deCount += 1
        }

        let lowConf = max(0, 1 - max(0, Double(target.wbConfidence) - 0.18) / 0.17)
        var colorErr = (optWB || optCross) ? 2.5 * lowConf * (colorClipSum * invN) : 0
        let wbAdj = Adjust(red: adjust.red, green: adjust.green, blue: adjust.blue)
        let colAdj = Adjust(
            red: adjust.red, green: adjust.green, blue: adjust.blue,
            highlightRed: adjust.highlightRed, highlightGreen: adjust.highlightGreen, highlightBlue: adjust.highlightBlue,
            shadowRed: adjust.shadowRed, shadowGreen: adjust.shadowGreen, shadowBlue: adjust.shadowBlue
        )
        if optWB {
            let m = predictOklab(neutralMidProbe, adjust: wbAdj)
            let dAB = Double(simd_length(SIMD2(m.a, m.b) - target.targetNeutralShiftAB))
            colorErr += 48 * (0.45 + 0.55 * Double(target.wbConfidence)) * dAB * dAB
            deTerms += dAB; deCount += 1
        }
        if optSat && !chromas.isEmpty {
            chromas.sort()
            let eC = abs(Double(percentile(chromas, pct: 85) - target.targetChroma85))
            colorErr += 0.9 * eC * eC; deTerms += 0.5 * eC; deCount += 0.5
        }
        var crossErr = 0.0
        if optCross {
            let hi = predictOklab(neutralHighProbe, adjust: colAdj), hiB = predictOklab(neutralHighProbe, adjust: wbAdj)
            let dHi = Double(simd_length(SIMD2(hi.a - hiB.a, hi.b - hiB.b) - target.targetHighlightShiftAB))
            crossErr += 30 * (0.4 + 0.6 * Double(target.highlightConfidence)) * dHi * dHi
            let sh = predictOklab(neutralShadowProbe, adjust: colAdj), shB = predictOklab(neutralShadowProbe, adjust: wbAdj)
            let dSh = Double(simd_length(SIMD2(sh.a - shB.a, sh.b - shB.b) - target.targetShadowShiftAB))
            crossErr += 26 * (0.4 + 0.6 * Double(target.shadowConfidence)) * dSh * dSh
            deTerms += 0.8 * dHi + 0.7 * dSh; deCount += 1.5
        }
        let skinErr = skinWSum > 0 ? 4 * (skinHueErrSum / skinWSum) : 0
        var conPrior = 0.0
        if optTone, let prefC = target.preferredContrast {
            let dc = Double(adjust.contrast - prefC) / 100; conPrior = 0.045 * dc * dc
        }
        let reg = 0.000018 * Double(target.contrastRegularization)
        let colorReg = includeColorTerms ? reg * (
            Double(adjust.red * adjust.red + adjust.green * adjust.green + adjust.blue * adjust.blue) * 0.004
            + Double(adjust.highlightRed * adjust.highlightRed + adjust.highlightGreen * adjust.highlightGreen + adjust.highlightBlue * adjust.highlightBlue) * 0.006
            + Double(adjust.shadowRed * adjust.shadowRed + adjust.shadowGreen * adjust.shadowGreen + adjust.shadowBlue * adjust.shadowBlue) * 0.006
        ) : 0
        let toneReg = includeToneTerm ? reg * (
            Double(adjust.lights * adjust.lights + adjust.darks * adjust.darks) * 0.012
            + Double(adjust.whites * adjust.whites + adjust.blacks * adjust.blacks) * 0.010
            + Double(adjust.contrast * adjust.contrast) * 0.008 + Double(adjust.brightness * adjust.brightness) * 0.005
        ) : 0
        return LossBreakdown(total: toneErr + colorErr + crossErr + skinErr + conPrior + colorReg + toneReg,
                             residualDeltaE: deCount > 0 ? deTerms / deCount : 0,
                             toneError: toneErr, colorError: colorErr, crossoverError: crossErr, skinError: skinErr)
    }

    // MARK: - Scope, TasteBias & Safety Clamps

    @inline(__always) private static func scopeFlags(_ s: AutoGrade.AutoGradeScope, isGrey: Bool) -> (wb: Bool, sat: Bool, tone: Bool, cross: Bool) {
        (!isGrey && (s == .all || s == .colorOnly || s == .wbOnly),
         !isGrey && (s == .all || s == .colorOnly),
         s == .all || s == .toneOnly,
         !isGrey && (s == .all || s == .crossoverOnly))
    }

    @inline(__always) private static func clamp500(_ v: Double) -> Int32 { min(max(Int32(v.rounded()), -500), 500) }
    @inline(__always) private static func centeredZeroSum(_ r: Double, _ g: Double, _ b: Double) -> (Int32, Int32, Int32) {
        let m = (r + g + b) / 3.0
        return AutoGrade.zeroSumQuantize(r - m, g - m, b - m, limit: 500, step: 1)
    }

    public static func applyTasteBiasAndClamp(
        _ base: AutoGrade.Result, bias: AutoGrade.TasteBias?,
        scope: AutoGrade.AutoGradeScope, isGrey: Bool
    ) -> AutoGrade.Result {
        var r = base
        if let b = bias {
            let a = scopeFlags(scope, isGrey: isGrey)
            if a.wb { (r.red, r.green, r.blue) = centeredZeroSum(Double(r.red) + b.redOffset, Double(r.green) + b.greenOffset, Double(r.blue) + b.blueOffset) }
            if a.tone {
                r.brightness = clamp500(Double(r.brightness) + b.brightnessOffset); r.contrast = clamp500(Double(r.contrast) + b.contrastOffset)
                r.lights = clamp500(Double(r.lights) + b.lightsOffset); r.darks = clamp500(Double(r.darks) + b.darksOffset)
                r.whites = clamp500(Double(r.whites) + b.whitesOffset); r.blacks = clamp500(Double(r.blacks) + b.blacksOffset)
            }
            if a.sat { r.saturation = min(max(Int32((Double(r.saturation) + b.saturationOffset).rounded()), Adjust.saturationRange.lowerBound), Adjust.saturationRange.upperBound) }
            if a.cross {
                (r.highlightRed, r.highlightGreen, r.highlightBlue) = centeredZeroSum(Double(r.highlightRed) + b.highlightRedOffset, Double(r.highlightGreen) + b.highlightGreenOffset, Double(r.highlightBlue) + b.highlightBlueOffset)
                (r.shadowRed, r.shadowGreen, r.shadowBlue) = centeredZeroSum(Double(r.shadowRed) + b.shadowRedOffset, Double(r.shadowGreen) + b.shadowGreenOffset, Double(r.shadowBlue) + b.shadowBlueOffset)
            }
        }
        return clampHardSafety(r, scope: scope, isGrey: isGrey)
    }

    public static func clampHardSafety(
        _ i: AutoGrade.Result, scope: AutoGrade.AutoGradeScope = .all, isGrey: Bool = false
    ) -> AutoGrade.Result {
        func c(_ v: Int32) -> Int32 { min(max(v, -500), 500) }
        let a = scopeFlags(scope, isGrey: isGrey)
        return AutoGrade.Result(
            red: a.wb ? c(i.red) : 0, green: a.wb ? c(i.green) : 0, blue: a.wb ? c(i.blue) : 0,
            brightness: a.tone ? c(i.brightness) : 0, contrast: a.tone ? c(i.contrast) : 0,
            saturation: a.sat ? min(max(i.saturation, Adjust.saturationRange.lowerBound), Adjust.saturationRange.upperBound) : 0,
            lights: a.tone ? c(i.lights) : 0, darks: a.tone ? c(i.darks) : 0,
            whites: a.tone ? c(i.whites) : 0, blacks: a.tone ? c(i.blacks) : 0,
            highlightRed: a.cross ? c(i.highlightRed) : 0, highlightGreen: a.cross ? c(i.highlightGreen) : 0, highlightBlue: a.cross ? c(i.highlightBlue) : 0,
            shadowRed: a.cross ? c(i.shadowRed) : 0, shadowGreen: a.cross ? c(i.shadowGreen) : 0, shadowBlue: a.cross ? c(i.shadowBlue) : 0
        )
    }

    // MARK: - Decoupled Saturation Selection

    private static func selectOptimalSaturation(
        samples: [SamplePixel], baseAdjust: Adjust, target: TargetSpec, range: ClosedRange<Int32>
    ) -> Int32 {
        let lo = max(Adjust.saturationRange.lowerBound, min(range.lowerBound, range.upperBound)), hi = min(Adjust.saturationRange.upperBound, max(range.lowerBound, range.upperBound))
        let pref = min(max(target.preferredSaturation, lo), hi)
        guard !samples.isEmpty else { return pref }
        let tbl = cachedRpdTable
        var nonSkyCount = 0
        let baseItems = samples.map { px -> (
            rpd01: (Float, Float, Float)?,
            baseSrgb: (Float, Float, Float),
            baseLab: OklabColor,
            baseChroma: Float?,
            skinW: Float,
            skyW: Float,
            inGamut: Bool
        ) in
            let rpdOut = Oklab.applyRpdUser(px.rpd, contrastSlope: baseAdjust.contrastSlope, offsets: baseAdjust.offsets, zone: baseAdjust.zoneAdjust)
            let d = predictOklabDetailed(px, adjust: baseAdjust)
            let rpd01: (Float, Float, Float)? = (px.hasExactRpd && tbl != nil)
                ? (min(max(rpdOut.0 / 4095, 0), 1), min(max(rpdOut.1 / 4095, 0), 1), min(max(rpdOut.2 / 4095, 0), 1))
                : nil
            let baseSrgbVec = Oklab.linearToSrgb(Oklab.oklabToLinear(d.labBase))
            if px.skyWeight < 0.5 { nonSkyCount += 1 }
            let inc = d.labBase.L >= 0.12 && d.labBase.L <= 0.95 && px.skinWeight < 0.6 && px.skyWeight < 0.5
            return (
                rpd01,
                (baseSrgbVec.x, baseSrgbVec.y, baseSrgbVec.z),
                d.labBase,
                inc ? d.labBase.chroma : nil,
                px.skinWeight,
                px.skyWeight,
                Oklab.isInSrgbGamut(Oklab.oklabToLinear(d.labBase), epsilon: 0.015)
            )
        }
        let skyDenom = Double(max(1, baseItems.count - nonSkyCount)), nonSkyDenom = Double(max(1, nonSkyCount))
        let preChromas = baseItems.compactMap(\.baseChroma).sorted()
        let preC85 = preChromas.isEmpty ? 0 : percentile(preChromas, pct: 85)
        let effHi: Int32
        if preC85 > 0.185 {
            if lo < 0 { effHi = 0 } else { return lo }
        } else if preC85 < target.targetChroma85 - 0.060 {
            effHi = min(hi, 5)
        } else if preC85 < target.targetChroma85 - 0.030 {
            effHi = min(hi, 4)
        } else {
            effHi = min(hi, 3)
        }
        let effPref = min(max(pref, lo), effHi)

        var bestSat: Int32?, bestScore = Double.infinity
        var minClipSat = min(max(0, lo), effHi), minClipFrac = Double.infinity
        for s in lo...effHi {
            var chromas: [Float] = []
            chromas.reserveCapacity(baseItems.count)
            var newClip = 0, sevClip = 0, skyBlow = 0
            for item in baseItems {
                let sat: OklabColor
                if s == 0 {
                    sat = item.baseLab
                } else if let rpd01 = item.rpd01, let tbl {
                    let hybSrgb = SaturationModel.applyHybridRpdNode(
                        rpd01: rpd01, baseSrgb: item.baseSrgb, baseTable: tbl, saturation: s
                    )
                    sat = Oklab.srgbToOklab(hybSrgb)
                } else {
                    sat = Oklab.applyVibrancePunch(item.baseLab, saturation: s, externalSkinWeight: item.skinW)
                }
                if item.baseChroma != nil { chromas.append(sat.chroma) }

                // Measure gamut-compression pressure from the unclamped Oklab target so vivid accents
                // still provide gentle restraint even though the gamut soft knee keeps outputs in [0, 1].
                if s > 0 {
                    let unclamped = SaturationModel.applyOklabPunch(
                        OklabTriplet(L: item.baseLab.L, a: item.baseLab.a, b: item.baseLab.b),
                        saturation: s,
                        externalSkinWeight: item.skinW,
                        applyGamutKnee: false
                    )
                    let linRaw = SaturationModel.oklabToLinear(unclamped)
                    if item.skyW < 0.5 {
                        if item.inGamut && !SaturationModel.isInSrgbGamut(linRaw, epsilon: 0.025) { newClip += 1 }
                        if !SaturationModel.isInSrgbGamut(linRaw, epsilon: 0.06) { sevClip += 1 }
                    } else if !SaturationModel.isInSrgbGamut(linRaw, epsilon: 0.12) {
                        skyBlow += 1
                    }
                }
            }
            guard !chromas.isEmpty else { return min(max(0, lo), effHi) }
            chromas.sort()
            let eC = Double(percentile(chromas, pct: 85) - target.targetChroma85)
            let newF = Double(newClip) / nonSkyDenom, sevF = Double(sevClip) / nonSkyDenom, skyF = Double(skyBlow) / skyDenom
            let clipM = newF + 0.5 * sevF
            if clipM + 1e-9 < minClipFrac || (abs(clipM - minClipFrac) <= 1e-9 && abs(s) < abs(minClipSat)) {
                minClipFrac = clipM; minClipSat = s
            }
            if (newF > 0.14 || sevF > 0.28) && s > 0 { continue }
            if s >= 4 && (newF > 0.08 || sevF > 0.16) { continue }
            let score = 14 * eC * eC + 0.18 * newF + 0.08 * sevF + 0.03 * skyF + 0.0022 * Double((s - effPref) * (s - effPref))
            if score + 1e-9 < bestScore { bestScore = score; bestSat = s }
        }
        return bestSat ?? (lo <= 0 && 0 <= effHi ? 0 : minClipSat)
    }

    // MARK: - Multiscale Coordinate-Descent Solver

    public static func solve(
        samples: [SamplePixel], initial: AutoGrade.Result = AutoGrade.Result(),
        target: TargetSpec, tasteBias: AutoGrade.TasteBias? = nil
    ) -> Solution {
        let allow = scopeFlags(target.scope, isGrey: target.isGrey)
        let ref = buildReferenceStats(samples)
        func bound(_ base: ClosedRange<Int32>, _ center: Int32, _ delta: Int32?) -> ClosedRange<Int32> {
            let c = min(max(center, base.lowerBound), base.upperBound)
            guard let delta else { return base }
            return max(base.lowerBound, c - delta)...min(base.upperBound, c + delta)
        }

        var best = clampHardSafety(initial, scope: target.scope, isGrey: target.isGrey)
        let brRange = bound(-260...260, best.brightness, target.maxToneDeltaFromInitial)
        let ctRange = bound(target.contrastRange, best.contrast, target.maxToneDeltaFromInitial)
        let liRange = bound(target.lightsRange, best.lights, target.maxToneDeltaFromInitial)
        let dkRange = bound(target.darksRange, best.darks, target.maxToneDeltaFromInitial)
        let whRange = bound(target.whitesRange, best.whites, target.maxToneDeltaFromInitial)
        let bkRange = bound(target.blacksRange, best.blacks, target.maxToneDeltaFromInitial)
        if allow.tone {
            best.brightness = min(max(best.brightness, brRange.lowerBound), brRange.upperBound)
            best.contrast = min(max(best.contrast, ctRange.lowerBound), ctRange.upperBound)
            best.lights = min(max(best.lights, liRange.lowerBound), liRange.upperBound)
            best.darks = min(max(best.darks, dkRange.lowerBound), dkRange.upperBound)
            best.whites = min(max(best.whites, whRange.lowerBound), whRange.upperBound)
            best.blacks = min(max(best.blacks, bkRange.lowerBound), bkRange.upperBound)
        }
        if allow.cross {
            let lim = target.shadowCrossLimit, maxG = min(lim, target.maxShadowGreen)
            let rawG = Double(best.shadowGreen), sg = min(max(rawG, Double(-lim)), Double(maxG)), dg = rawG - sg
            let z = AutoGrade.zeroSumQuantize(Double(min(max(best.shadowRed, -lim), lim)) + dg * 0.5, sg,
                                              Double(min(max(best.shadowBlue, -lim), lim)) + dg * 0.5, limit: lim, step: 1)
            (best.shadowRed, best.shadowGreen, best.shadowBlue) = clampShadowCrossoverRGB(z, limit: lim, maxGreen: maxG)
        }
        best.saturation = allow.sat ? min(max(target.preferredSaturation, target.minSaturation), target.maxSaturation) : 0

        let zeroEval = evaluateInternal(samples: samples, adjust: Adjust(), target: target, ref: ref, includeSaturationTerm: false)
        var bestEval = evaluateInternal(samples: samples, adjust: makeAdjust(best), target: target, ref: ref, includeSaturationTerm: false)
        if target.maxToneDeltaFromInitial == nil && bestEval.total > zeroEval.total {
            best = AutoGrade.Result()
            best.saturation = allow.sat ? min(max(target.preferredSaturation, target.minSaturation), target.maxSaturation) : 0
            bestEval = zeroEval
        }

        var iterations = 0
        let dirs: [(Int32, Int32, Int32)] = [(1, -1, 0), (-1, 1, 0), (1, 0, -1), (-1, 0, 1), (0, 1, -1), (0, -1, 1)]
        let stepSchedule: [(tone: Int32, endpt: Int32, wb: Int32, cross: Int32)] = [
            (25, 25, 25, 20), (10, 10, 10, 10), (5, 5, 5, 5)
        ]

        // Stage 1: WB & crossover strictly on color losses
        if allow.wb || allow.cross {
            var colorLoss = evaluateInternal(samples: samples, adjust: makeAdjust(best), target: target, ref: ref,
                                             includeSaturationTerm: false, includeToneTerm: false).total
            func tryColor(_ c: AutoGrade.Result) -> Bool {
                iterations += 1
                let next = evaluateInternal(samples: samples, adjust: makeAdjust(c), target: target, ref: ref,
                                            includeSaturationTerm: false, includeToneTerm: false).total
                if next + 1e-7 < colorLoss { best = c; colorLoss = next; return true }
                return false
            }
            let allowHi = allow.cross && (simd_length(target.targetHighlightShiftAB) > 1e-4 || best.highlightRed != 0 || best.highlightGreen != 0 || best.highlightBlue != 0)
            let allowSh = allow.cross && (simd_length(target.targetShadowShiftAB) > 1e-4 || best.shadowRed != 0 || best.shadowGreen != 0 || best.shadowBlue != 0)
            for st in stepSchedule {
                for _ in 0..<2 {
                    var improved = false
                    if allow.wb {
                        for d in dirs {
                            let nr = best.red + d.0 * st.wb, ng = best.green + d.1 * st.wb, nb = best.blue + d.2 * st.wb
                            if abs(nr) <= 240 && abs(ng) <= 240 && abs(nb) <= 240 {
                                var c = best; c.red = nr; c.green = ng; c.blue = nb
                                if tryColor(c) { improved = true }
                            }
                        }
                    }
                    if allowHi || allowSh {
                        for d in dirs {
                            if allowHi {
                                let hr = best.highlightRed + d.0 * st.cross, hg = best.highlightGreen + d.1 * st.cross, hb = best.highlightBlue + d.2 * st.cross
                                if abs(hr) <= 150 && abs(hg) <= 150 && abs(hb) <= 150 {
                                    var c = best; c.highlightRed = hr; c.highlightGreen = hg; c.highlightBlue = hb
                                    if tryColor(c) { improved = true }
                                }
                            }
                            if allowSh {
                                let sr = best.shadowRed + d.0 * st.cross, sg = best.shadowGreen + d.1 * st.cross, sb = best.shadowBlue + d.2 * st.cross
                                if abs(sr) <= target.shadowCrossLimit && abs(sg) <= target.shadowCrossLimit
                                    && sg <= target.maxShadowGreen && abs(sb) <= target.shadowCrossLimit {
                                    var c = best; c.shadowRed = sr; c.shadowGreen = sg; c.shadowBlue = sb
                                    if tryColor(c) { improved = true }
                                }
                            }
                        }
                    }
                    if !improved { break }
                }
            }
        }

        // Stage 2 (pre-sat) & Stage 4 (post-sat polish on brightness/lights at steps <= 10)
        func refineTone(postSaturation: Bool) {
            func score(_ c: AutoGrade.Result) -> Double {
                evaluateInternal(samples: samples, adjust: makeAdjust(c), target: target, ref: ref,
                                 includeSaturationTerm: false, includeColorTerms: false, postSaturation: postSaturation).total
            }
            var loss = score(best)
            for st in stepSchedule where !postSaturation || st.tone <= 10 {
                for _ in 0..<2 {
                    var improved = false
                    func attempt(_ key: WritableKeyPath<AutoGrade.Result, Int32>, _ range: ClosedRange<Int32>, _ delta: Int32) {
                        var c = best; c[keyPath: key] += delta
                        guard range.contains(c[keyPath: key]) else { return }
                        iterations += 1
                        let next = score(c)
                        if next + 1e-7 < loss { best = c; loss = next; improved = true }
                    }
                    for s: Int32 in [-1, 1] { attempt(\.brightness, brRange, s * st.tone) }
                    if !postSaturation { for s: Int32 in [-1, 1] { attempt(\.contrast, ctRange, s * st.tone) } }
                    for s: Int32 in [-1, 1] {
                        attempt(\.lights, liRange, s * st.tone)
                        if !postSaturation { attempt(\.darks, dkRange, s * st.tone) }
                    }
                    if !postSaturation {
                        for s: Int32 in [-1, 1] { attempt(\.whites, whRange, s * st.endpt); attempt(\.blacks, bkRange, s * st.endpt) }
                    }
                    if !improved { break }
                }
            }
        }
        if allow.tone { refineTone(postSaturation: false) }

        if allow.sat {
            best.saturation = selectOptimalSaturation(samples: samples, baseAdjust: makeAdjust(best), target: target, range: target.minSaturation...target.maxSaturation)
            if allow.tone && target.allowPostSatTonePolish && best.saturation != 0 { refineTone(postSaturation: true) }
        } else { best.saturation = 0 }

        bestEval = evaluateInternal(samples: samples, adjust: makeAdjust(best), target: target, ref: ref, includeSaturationTerm: allow.sat)
        let solved = applyTasteBiasAndClamp(best, bias: tasteBias, scope: target.scope, isGrey: target.isGrey)
        let crossDone = solved.highlightRed != 0 || solved.highlightGreen != 0 || solved.highlightBlue != 0
            || solved.shadowRed != 0 || solved.shadowGreen != 0 || solved.shadowBlue != 0
        return Solution(result: solved, initialDeltaE: zeroEval.residualDeltaE, residualDeltaE: bestEval.residualDeltaE,
                        initialLoss: zeroEval.total, finalLoss: bestEval.total, iterations: iterations,
                        skinProtected: target.protectSkin && ref.hasSkin, crossoverCorrected: crossDone)
    }
}
