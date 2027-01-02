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
        public var highlightCrossLimit: Int32?
        public var shadowCrossLimit, maxShadowGreen: Int32
        public var maxToneDeltaFromInitial, preferredContrast: Int32?
        public var subjectMinL, subjectMaxL: Float
        public var allowPostSatTonePolish: Bool
        public var toeSeparationScale, shadowSeparationScale: Float
        /// Active 52^3 RPD->sRGB lookup table for exact-RPD prediction; falls back to
        /// `rpd.srgb52.u8` when `nil`.
        public var rpdTable: Table3D?
        /// RPD highlight clip knee for `linOverflow` penalty (default `2300` for Kodak RA-4;
        /// computed dynamically from `rpdTable` so `Modern`'s `~2720` shoulder is not penalized).
        public var rpdClipKnee: Float
        /// Restrict closed-loop solver & clamps to global operators (`lights/darks/whites/blacks` off,
        /// Frontier saturation range). Crossover (`highlightRed..shadowBlue`) is disabled unless
        /// `allowCrossover` is explicitly `true`.
        public var globalOnly: Bool
        /// Optional override for highlight/shadow crossover color balance (`highlightRed..shadowBlue`).
        /// Defaults to `nil`, which means `!globalOnly`. Set to `true` on Frontier to enable Pro-DI
        /// highlight/shadow crossover while keeping Pakon zone tone (`lights/darks/whites/blacks`) off.
        public var allowCrossover: Bool?
        /// Scale applied to `Adjust.offsets` when predicting RPD shift (0.52 for Frontier).
        public var rpdGain: Float
        /// Scale applied to `ZoneAdjust` crossover channels (`hi0..2`, `sh0..2`) when predicting
        /// RPD shift (0.45 for Frontier's Pro-DI `FrontierRegamma` sensitivity).
        public var crossoverGain: Float
        /// Step multiplier applied to `Adjust.saturation` during Oklab prediction (default 1.0).
        public var saturationStepScale: Float
        /// Enable solving Fuji Frontier Pro-DI Gradation slopes (`frontierShadowSlope`,
        /// `frontierMidtoneSlope`, `frontierHighlightSlope`) during tone refinement.
        public var allowFrontierProDITone: Bool
        public var frontierShadowSlopeRange: ClosedRange<Int32>
        public var frontierMidtoneSlopeRange: ClosedRange<Int32>
        public var frontierHighlightSlopeRange: ClosedRange<Int32>
        public var preferredFrontierShadowSlope: Int32
        public var preferredFrontierMidtoneSlope: Int32
        public var preferredFrontierHighlightSlope: Int32
        /// Sensitivity gain matching Frontier's `FrontierRegamma` + `STDTONE -> out` response.
        public var frontierProDISlopeGain: Float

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
            highlightCrossLimit: Int32? = nil,
            shadowCrossLimit: Int32 = 130, maxShadowGreen: Int32 = 130,
            maxToneDeltaFromInitial: Int32? = nil, preferredContrast: Int32? = nil,
            subjectMinL: Float = 0.0, subjectMaxL: Float = 0.88,
            allowPostSatTonePolish: Bool = true,
            toeSeparationScale: Float = 0.90, shadowSeparationScale: Float = 0.90,
            targetUpperMidL: Float? = nil,
            rpdTable: Table3D? = nil,
            rpdClipKnee: Float = 2300,
            globalOnly: Bool = false,
            allowCrossover: Bool? = nil,
            rpdGain: Float = 1.0,
            crossoverGain: Float = 1.0,
            saturationStepScale: Float = 1.0,
            allowFrontierProDITone: Bool = false,
            frontierShadowSlopeRange: ClosedRange<Int32> = 0...0,
            frontierMidtoneSlopeRange: ClosedRange<Int32> = 0...0,
            frontierHighlightSlopeRange: ClosedRange<Int32> = 0...0,
            preferredFrontierShadowSlope: Int32 = 0,
            preferredFrontierMidtoneSlope: Int32 = 0,
            preferredFrontierHighlightSlope: Int32 = 0,
            frontierProDISlopeGain: Float = 1.0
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
            self.highlightCrossLimit = highlightCrossLimit
            self.shadowCrossLimit = shadowCrossLimit; self.maxShadowGreen = maxShadowGreen
            self.maxToneDeltaFromInitial = maxToneDeltaFromInitial; self.preferredContrast = preferredContrast
            self.subjectMinL = subjectMinL; self.subjectMaxL = subjectMaxL
            self.allowPostSatTonePolish = allowPostSatTonePolish
            self.toeSeparationScale = toeSeparationScale; self.shadowSeparationScale = shadowSeparationScale
            self.rpdTable = rpdTable
            self.rpdClipKnee = rpdClipKnee
            self.globalOnly = globalOnly
            self.allowCrossover = allowCrossover
            self.rpdGain = rpdGain.isFinite ? max(rpdGain, 0.05) : 1.0
            self.crossoverGain = crossoverGain.isFinite ? max(crossoverGain, 0.05) : 1.0
            self.saturationStepScale = saturationStepScale.isFinite ? max(saturationStepScale, 0.05) : 1.0
            self.allowFrontierProDITone = allowFrontierProDITone
            self.frontierShadowSlopeRange = frontierShadowSlopeRange
            self.frontierMidtoneSlopeRange = frontierMidtoneSlopeRange
            self.frontierHighlightSlopeRange = frontierHighlightSlopeRange
            self.preferredFrontierShadowSlope = preferredFrontierShadowSlope
            self.preferredFrontierMidtoneSlope = preferredFrontierMidtoneSlope
            self.preferredFrontierHighlightSlope = preferredFrontierHighlightSlope
            self.frontierProDISlopeGain = frontierProDISlopeGain.isFinite ? max(frontierProDISlopeGain, 0.05) : 1.0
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
            shadowRed: r.shadowRed, shadowGreen: r.shadowGreen, shadowBlue: r.shadowBlue,
            frontierShadowSlope: r.frontierShadowSlope,
            frontierMidtoneSlope: r.frontierMidtoneSlope,
            frontierHighlightSlope: r.frontierHighlightSlope
        )
    }

    /// Fit the local toe to the display range of the fitted scanner grade.
    /// A denser sample stabilizes the black percentile without changing the slider search.
    static func fitShadowToe(
        image: ImageU8, postPfdRpd: ImageF32?, result: AutoGrade.Result,
        lift: Float, rpdTable: Table3D? = nil
    ) -> ShadowToe? {
        guard lift >= 0.1 else { return nil }
        let samples = samplePixels(from: image, postPfdRpd: postPfdRpd, maxSamples: 576)
        guard samples.count >= 64 else { return nil }
        let adjust = makeAdjust(result)
        let rendered = samples.map { Oklab.oklabToSrgb(predictOklab($0, adjust: adjust, rpdTable: rpdTable)) }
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

    /// Projects a highlight crossover RGB triplet onto the zero-sum cube `[-limit, limit]^3`
    /// while preserving hue (overflow-safe radial scaling + `Int64` zero-sum quantization).
    static func projectHighlightCrossoverRGB(
        _ rgb: (Double, Double, Double),
        limit: Int32
    ) -> (Int32, Int32, Int32) {
        let lim = max(limit, 0)
        guard lim > 0, rgb.0.isFinite, rgb.1.isFinite, rgb.2.isFinite else { return (0, 0, 0) }
        let m = rgb.0 / 3.0 + rgb.1 / 3.0 + rgb.2 / 3.0
        var r = rgb.0 - m, g = rgb.1 - m, b = rgb.2 - m
        guard r.isFinite, g.isFinite, b.isFinite else { return (0, 0, 0) }
        let maxAbs = max(abs(r), max(abs(g), abs(b)))
        let limD = Double(lim)
        if maxAbs > limD {
            let s = limD / maxAbs
            r *= s; g *= s; b *= s
        }
        let lim64 = Int64(lim)
        var ints: [Int64] = [
            min(max(Int64(r.rounded()), -lim64), lim64),
            min(max(Int64(g.rounded()), -lim64), lim64),
            min(max(Int64(b.rounded()), -lim64), lim64),
        ]
        var sum = ints[0] + ints[1] + ints[2]
        for _ in 0..<6 where sum != 0 {
            let dir: Int64 = sum > 0 ? -1 : 1
            var bestIdx = -1, bestVal: Int64 = 0
            for idx in 0..<3 {
                let cand = ints[idx] + dir
                guard cand >= -lim64 && cand <= lim64 else { continue }
                let metric = dir < 0 ? ints[idx] : -ints[idx]
                if bestIdx < 0 || metric > bestVal {
                    bestIdx = idx; bestVal = metric
                }
            }
            if bestIdx < 0 { break }
            ints[bestIdx] += dir
            sum += dir
        }
        return (Int32(ints[0]), Int32(ints[1]), Int32(ints[2]))
    }

    /// Projects a shadow crossover RGB triplet onto the zero-sum cube `[-limit, limit]^3`
    /// subject to `shadowGreen <= max(-limit, maxGreen)`, guaranteeing `r + g + b == 0` and
    /// `r, g, b ∈ [-limit, limit]` for all finite inputs without overflow or sign inversion.
    static func projectShadowCrossoverRGB(
        _ rgb: (Double, Double, Double),
        limit: Int32,
        maxGreen: Int32
    ) -> (Int32, Int32, Int32) {
        let lim = max(limit, 0)
        guard lim > 0, rgb.0.isFinite, rgb.1.isFinite, rgb.2.isFinite else { return (0, 0, 0) }
        let limD = Double(lim)
        let maxG = max(-lim, min(lim, maxGreen))
        let m = rgb.0 / 3.0 + rgb.1 / 3.0 + rgb.2 / 3.0
        let rc = rgb.0 - m, gc = rgb.1 - m, bc = rgb.2 - m
        guard rc.isFinite, gc.isFinite, bc.isFinite else { return (0, 0, 0) }
        let sg = Int32(min(max(gc, -limD), Double(maxG)).rounded())
        let dg = gc - Double(sg)
        let r1 = rc + dg * 0.5
        // Overflow-free exact feasible interval for `sr` so both `sr` and `sb = -sg - sr` stay in `[-lim, lim]`.
        let rLo: Int32 = sg < 0 ? (-lim - sg) : -lim
        let rHi: Int32 = sg > 0 ? (lim - sg) : lim
        let sr = Int32(min(max(r1.rounded(), Double(rLo)), Double(rHi)))
        let sb = -sg - sr
        return (sr, sg, sb)
    }

    static func clampShadowCrossoverRGB(_ rgb: (Int32, Int32, Int32), limit: Int32, maxGreen: Int32) -> (Int32, Int32, Int32) {
        projectShadowCrossoverRGB((Double(rgb.0), Double(rgb.1), Double(rgb.2)), limit: limit, maxGreen: maxGreen)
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
    private static func effectiveSaturation(_ sat: Int32, stepScale: Float) -> Int32 {
        guard sat != 0, stepScale != 1.0 else { return sat }
        let scaled = Int32((Float(sat) * stepScale).rounded())
        return min(max(scaled, Adjust.saturationRange.lowerBound), Adjust.saturationRange.upperBound)
    }

    @inline(__always)
    public static func predictOklab(_ sample: SamplePixel, adjust: Adjust, rpdTable: Table3D? = nil) -> OklabColor {
        predictOklabDetailed(sample, adjust: adjust, rpdTable: rpdTable).labSat
    }

    @inline(__always)
    private static func scaledZone(_ zone: ZoneAdjust, crossoverGain: Float) -> ZoneAdjust {
        guard crossoverGain != 1.0 && zone.hasColor else { return zone }
        return ZoneAdjust(
            lights: zone.lights, darks: zone.darks, whites: zone.whites, blacks: zone.blacks,
            hi0: zone.hi0 * crossoverGain, hi1: zone.hi1 * crossoverGain, hi2: zone.hi2 * crossoverGain,
            sh0: zone.sh0 * crossoverGain, sh1: zone.sh1 * crossoverGain, sh2: zone.sh2 * crossoverGain
        )
    }

    /// Neutral 33-point sRGB transfer curve of Fuji Frontier's `STDTONE -> c3d -> out` finish
    /// sampled at 10-bit indices `x = 0, 32, 64, ..., 992, 1023`. Enables exact inversion from
    /// sRGB into 10-bit pre-STDTONE code space, applying `FrontierRegamma`'s exact piecewise-linear
    /// knots `(a5 = 339, a7 = 450, a6 = 526)`, and mapping back through the real Frontier shoulder.
    private static let frontierFinishNeutralLut: [Float] = [
        0.00098, 0.00099, 0.00101, 0.00102, 0.00103, 0.00103, 0.00215, 0.00590,
        0.01443, 0.03383, 0.06507, 0.08428, 0.11570, 0.19222, 0.27996, 0.38291,
        0.50391, 0.62009, 0.70831, 0.77922, 0.83708, 0.88443, 0.92201, 0.94646,
        0.96382, 0.97652, 0.98343, 0.98730, 0.98974, 0.99102, 0.99161, 0.99161,
        0.99161,
    ]

    @inline(__always)
    private static func frontierSrgbToCode10(_ y: Float) -> Float {
        let lut = frontierFinishNeutralLut
        let loIdx = 5
        let hiIdx = 30
        guard y.isFinite else { return Float(loIdx * 32) }
        if y <= lut[loIdx] { return Float(loIdx * 32) }
        if y >= lut[hiIdx] { return Float(hiIdx * 32) }
        var lo = loIdx
        var hi = hiIdx
        while lo + 1 < hi {
            let mid = (lo + hi) >> 1
            if lut[mid] <= y { lo = mid } else { hi = mid }
        }
        let y0 = lut[lo], y1 = lut[hi]
        let t = (y1 > y0 + 1e-7) ? (y - y0) / (y1 - y0) : 0
        return (Float(lo) + t) * 32.0
    }

    @inline(__always)
    private static func frontierCode10ToSrgb(_ x: Float) -> Float {
        let lut = frontierFinishNeutralLut
        guard x.isFinite else { return lut[0] }
        let clamped = min(max(x, 0), 1023)
        let pos = clamped * (1.0 / 32.0)
        let idx = min(Int(pos), 31)
        let frac = pos - Float(idx)
        return lut[idx] + frac * (lut[idx + 1] - lut[idx])
    }

    @inline(__always)
    private static func frontierLinearToCode10(_ vLin: Float) -> Float {
        guard vLin.isFinite, vLin > 0 else { return Float(5 * 32) }
        if vLin <= 1.0 {
            let srgb = vLin <= 0.0031308 ? (12.92 * vLin) : (1.055 * powf(vLin, 1.0 / 2.4) - 0.055)
            return frontierSrgbToCode10(srgb)
        }
        // Extend smoothly above the 1.0 linear ceiling (~code 960) at ~160 codes/stop so
        // pre-slope brightness/contrast clipping remains visible to negative highlight slopes.
        return 960.0 + 160.0 * log2f(vLin)
    }

    /// Exact 1D forward model of `FrontierRegamma.regamma` + `STDTONE -> c3d -> out` around Fuji's
    /// 10-bit knots `(a5 = 339, a7 = 450, a6 = 526)`. Takes unclipped linear RGB and the sample's
    /// original sRGB max so highlight overflow and newly-clipped status reflect the true post-slope
    /// curve (neither ignoring pre-slope clip nor falsely latching recovered highlights).
    @inline(__always)
    private static func applyFrontierProDISlopes(
        _ unclippedLinear: SIMD3<Float>,
        origSrgbMax: Float,
        shadow: Int32,
        midtone: Int32,
        highlight: Int32,
        gain: Float
    ) -> (linear: SIMD3<Float>, overflow: Float, newlyClipped: Bool) {
        let k5: Float = 339.0
        let k7: Float = 450.0
        let k6: Float = 526.0
        let scale: Float = 0.005 * gain // 0.05 * (slope / 10.0) * gain
        let sa = max(0.15, 1.0 + scale * Float(midtone))
        let sb = max(0.15, 1.0 + scale * Float(shadow))
        let sc = max(0.15, 1.0 + scale * Float(highlight))
        let anchorLo = k7 + (k5 - k7) * sa
        let anchorHi = k7 + (k6 - k7) * sa
        @inline(__always) func mapCh(_ vLin: Float) -> (srgb: Float, rawCode: Float) {
            let x = frontierLinearToCode10(vLin)
            let nx: Float
            if x < k5 {
                nx = anchorLo + (x - k5) * sb
            } else if x < k6 {
                nx = k7 + (x - k7) * sa
            } else {
                nx = anchorHi + (x - k6) * sc
            }
            return (frontierCode10ToSrgb(nx), nx)
        }
        let mr = mapCh(unclippedLinear.x), mg = mapCh(unclippedLinear.y), mb = mapCh(unclippedLinear.z)
        let rawMaxCode = max(mr.rawCode, max(mg.rawCode, mb.rawCode))
        let origMaxCode = frontierSrgbToCode10(origSrgbMax)
        let overflow: Float = (rawMaxCode > 920 && origMaxCode < 920) ? (rawMaxCode - 920) / 160.0 : 0
        let clamped = SIMD3<Float>(
            min(max(mr.srgb, 0), 1),
            min(max(mg.srgb, 0), 1),
            min(max(mb.srgb, 0), 1)
        )
        let clipped = (clamped.max() >= 0.990 || rawMaxCode >= 960) && origSrgbMax < 0.985
        return (Oklab.srgbToLinear(clamped), overflow, clipped)
    }

    @inline(__always)
    private static func predictOklabDetailed(
        _ sample: SamplePixel, adjust: Adjust, rpdTable: Table3D? = nil, rpdClipKnee: Float = 2300,
        rpdGain: Float = 1.0, crossoverGain: Float = 1.0, saturationStepScale: Float = 1.0,
        frontierProDISlopeGain: Float = 1.0, allowExactRpd: Bool = true
    ) -> (labBase: OklabColor, labSat: OklabColor, linOverflow: Float, newlyClipped: Bool) {
        let rawOffsets = adjust.offsets
        let effOffsets = rpdGain == 1.0 ? rawOffsets : (rawOffsets.0 * rpdGain, rawOffsets.1 * rpdGain, rawOffsets.2 * rpdGain)
        let effZone = scaledZone(adjust.zoneAdjust, crossoverGain: crossoverGain)
        let rpdOut = Oklab.applyRpdUser(sample.rpd, contrastSlope: adjust.contrastSlope, offsets: effOffsets, zone: effZone)
        var clampedLin: SIMD3<Float>
        var linOverflow: Float
        var newlyClipped: Bool
        let effSat = effectiveSaturation(adjust.saturation, stepScale: saturationStepScale)

        if allowExactRpd, sample.hasExactRpd, let tbl = rpdTable ?? cachedRpdTable {
            let rpd01 = (
                min(max(rpdOut.0 / 4095, 0), 1),
                min(max(rpdOut.1 / 4095, 0), 1),
                min(max(rpdOut.2 / 4095, 0), 1)
            )
            let s = tbl.lookupTetra(rpd01.0, rpd01.1, rpd01.2)
            let predSrgb = SIMD3(min(max(s.0, 0), 1), min(max(s.1, 0), 1), min(max(s.2, 0), 1))
            clampedLin = Oklab.srgbToLinear(predSrgb)
            let origMax = max(sample.rpd.0, max(sample.rpd.1, sample.rpd.2))
            let predMax = max(rpdOut.0, max(rpdOut.1, rpdOut.2)), knee: Float = rpdClipKnee
            linOverflow = predMax > knee ? (origMax < knee ? (predMax - knee) : max(0, predMax - origMax)) / 220 : 0
            newlyClipped = predSrgb.max() >= 0.992 && sample.srgb.max() < 0.985

            let labBase = Oklab.linearToOklab(clampedLin)
            let labSat: OklabColor
            if effSat != 0 {
                let hybSrgb = SaturationModel.applyHybridRpdNode(
                    rpd01: rpd01,
                    baseSrgb: (predSrgb.x, predSrgb.y, predSrgb.z),
                    baseTable: tbl,
                    saturation: effSat
                )
                var ok = Oklab.srgbToOklab(hybSrgb)
                // Respect external Vision face-mask skin protection if stronger than color-locus weight.
                if effSat > 0 && sample.skinWeight > 0.05 {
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
            if adjust.frontierShadowSlope != 0 || adjust.frontierMidtoneSlope != 0 || adjust.frontierHighlightSlope != 0 {
                let unclippedLin = SIMD3<Float>(max(linR, 0), max(linG, 0), max(linB, 0))
                let proDI = applyFrontierProDISlopes(
                    unclippedLin,
                    origSrgbMax: sample.srgb.max(),
                    shadow: adjust.frontierShadowSlope,
                    midtone: adjust.frontierMidtoneSlope,
                    highlight: adjust.frontierHighlightSlope,
                    gain: frontierProDISlopeGain
                )
                clampedLin = proDI.linear
                linOverflow = proDI.overflow
                newlyClipped = proDI.newlyClipped
            }
        }

        let labBase = Oklab.linearToOklab(clampedLin)
        let labSat = effSat != 0
            ? Oklab.applyVibrancePunch(labBase, saturation: effSat, externalSkinWeight: sample.skinWeight)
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

    fileprivate struct ReferenceStats {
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
        let allowCross = target.allowCrossover ?? !target.globalOnly
        let optCross = includeColorTerms && allowCross && !target.isGrey && (target.scope == .all || target.scope == .crossoverOnly)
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
                let d = predictOklabDetailed(
                    px, adjust: adjust, rpdTable: target.rpdTable, rpdClipKnee: target.rpdClipKnee,
                    rpdGain: target.rpdGain, crossoverGain: target.crossoverGain,
                    saturationStepScale: target.saturationStepScale,
                    frontierProDISlopeGain: target.frontierProDISlopeGain,
                    allowExactRpd: !target.globalOnly
                )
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
            // Asymmetric black weight keeps p02 anchored near blackPoint instead of floating upward,
            // and on soft-shoulder LUTs (rpdClipKnee > 2400) asymmetric highlight overshoot weights
            // prevent positive `lights` from blowing out sun flares/clouds above targetHighL/targetWhiteL
            // while leaving Kodak RA-4 (rpdClipKnee ~2207) completely unchanged.
            let wBlk = p02 > target.targetBlackL ? (target.isGrey ? 3.2 : 3.8) : (target.isGrey ? 1.8 : 2.0)
            let softShoulder = !target.isGrey && target.rpdClipKnee > 2400
            let wHi = (softShoulder && p95 > target.targetHighL) ? 3.2 : 1.3
            let wWht = (softShoulder && p98 > target.targetWhiteL) ? 4.5 : 2.4
            let newClipFrac = Double(newClipCount) * invN
            let excessClip = max(0.0, newClipFrac - 0.015)
            toneErr = 2.6 * eMid * eMid + wWht * eWht * eWht + wBlk * eBlk * eBlk
                + wHi * eHi * eHi + 1.1 * eSh * eSh + (clipPenalty + crushPenalty) * invN
                + 35.0 * excessClip * excessClip
            if let upperMidTarget = target.targetUpperMidL {
                let eUpperMid = Double(p75 - upperMidTarget)
                toneErr += 0.9 * eUpperMid * eUpperMid
                deTerms += abs(eUpperMid); deCount += 1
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
            let m = predictOklabDetailed(neutralMidProbe, adjust: wbAdj, rpdTable: target.rpdTable, rpdGain: target.rpdGain).labSat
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
            let hi = predictOklabDetailed(neutralHighProbe, adjust: colAdj, rpdTable: target.rpdTable, rpdGain: target.rpdGain, crossoverGain: target.crossoverGain).labSat
            let hiB = predictOklabDetailed(neutralHighProbe, adjust: wbAdj, rpdTable: target.rpdTable, rpdGain: target.rpdGain).labSat
            let dHi = Double(simd_length(SIMD2(hi.a - hiB.a, hi.b - hiB.b) - target.targetHighlightShiftAB))
            crossErr += 30 * (0.4 + 0.6 * Double(target.highlightConfidence)) * dHi * dHi
            let sh = predictOklabDetailed(neutralShadowProbe, adjust: colAdj, rpdTable: target.rpdTable, rpdGain: target.rpdGain, crossoverGain: target.crossoverGain).labSat
            let shB = predictOklabDetailed(neutralShadowProbe, adjust: wbAdj, rpdTable: target.rpdTable, rpdGain: target.rpdGain).labSat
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
        let rg2 = Double(target.rpdGain * target.rpdGain)
        let cg2 = Double(target.crossoverGain * target.crossoverGain)
        let colorReg = includeColorTerms ? reg * (
            Double(adjust.red * adjust.red + adjust.green * adjust.green + adjust.blue * adjust.blue) * 0.004 * rg2
            + Double(adjust.highlightRed * adjust.highlightRed + adjust.highlightGreen * adjust.highlightGreen + adjust.highlightBlue * adjust.highlightBlue) * 0.006 * cg2
            + Double(adjust.shadowRed * adjust.shadowRed + adjust.shadowGreen * adjust.shadowGreen + adjust.shadowBlue * adjust.shadowBlue) * 0.006 * cg2
        ) : 0
        let proDIReg: Double
        if optTone && target.allowFrontierProDITone {
            let dS = Double(adjust.frontierShadowSlope - target.preferredFrontierShadowSlope)
            let dM = Double(adjust.frontierMidtoneSlope - target.preferredFrontierMidtoneSlope)
            let dH = Double(adjust.frontierHighlightSlope - target.preferredFrontierHighlightSlope)
            proDIReg = reg * (dS * dS * 0.08 + dM * dM * 0.14 + dH * dH * 0.08)
        } else {
            proDIReg = 0
        }
        let toneReg = includeToneTerm ? reg * (
            Double(adjust.lights * adjust.lights + adjust.darks * adjust.darks) * 0.012
            + Double(adjust.whites * adjust.whites + adjust.blacks * adjust.blacks) * 0.010
            + Double(adjust.contrast * adjust.contrast) * 0.008 + Double(adjust.brightness * adjust.brightness) * 0.005 * rg2
        ) + proDIReg : 0
        return LossBreakdown(total: toneErr + colorErr + crossErr + skinErr + conPrior + colorReg + toneReg,
                             residualDeltaE: deCount > 0 ? deTerms / deCount : 0,
                             toneError: toneErr, colorError: colorErr, crossoverError: crossErr, skinError: skinErr)
    }

    // MARK: - Scope, TasteBias & Safety Clamps

    @inline(__always) private static func scopeFlags(
        _ s: AutoGrade.AutoGradeScope,
        isGrey: Bool,
        globalOnly: Bool = false,
        allowCrossover: Bool? = nil,
        allowFrontierProDITone: Bool = false
    ) -> (wb: Bool, sat: Bool, tone: Bool, zone: Bool, cross: Bool, proDI: Bool) {
        let allowCross = allowCrossover ?? !globalOnly
        return (
            !isGrey && (s == .all || s == .colorOnly || s == .wbOnly),
            !isGrey && (s == .all || s == .colorOnly),
            s == .all || s == .toneOnly,
            !globalOnly && (s == .all || s == .toneOnly),
            allowCross && !isGrey && (s == .all || s == .crossoverOnly),
            allowFrontierProDITone && !isGrey && (s == .all || s == .toneOnly)
        )
    }

    @inline(__always)
    static func clampToInt32(_ v: Double, in range: ClosedRange<Int32>, fallback: Int32 = 0) -> Int32 {
        guard v.isFinite else { return fallback }
        return Int32(min(max(v.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
    }

    @inline(__always) private static func clamp500(_ v: Double) -> Int32 {
        clampToInt32(v, in: -500...500)
    }

    @inline(__always) private static func clampSlope(_ v: Double) -> Int32 {
        clampToInt32(v, in: Adjust.frontierSlopeRange)
    }

    @inline(__always) private static func centeredZeroSum(_ r: Double, _ g: Double, _ b: Double) -> (Int32, Int32, Int32) {
        let cr = r.isFinite ? r : 0
        let cg = g.isFinite ? g : 0
        let cb = b.isFinite ? b : 0
        let m = cr / 3.0 + cg / 3.0 + cb / 3.0
        guard m.isFinite else { return (0, 0, 0) }
        return AutoGrade.zeroSumQuantize(cr - m, cg - m, cb - m, limit: 500, step: 1)
    }

    public static func applyTasteBiasAndClamp(
        _ base: AutoGrade.Result, bias: AutoGrade.TasteBias?,
        scope: AutoGrade.AutoGradeScope, isGrey: Bool, globalOnly: Bool = false, allowCrossover: Bool? = nil,
        allowFrontierProDITone: Bool = false
    ) -> AutoGrade.Result {
        var r = base
        let satRange = globalOnly ? Adjust.frontierSaturationRange : Adjust.saturationRange
        if let b = bias {
            let a = scopeFlags(scope, isGrey: isGrey, globalOnly: globalOnly, allowCrossover: allowCrossover, allowFrontierProDITone: allowFrontierProDITone)
            if a.wb { (r.red, r.green, r.blue) = centeredZeroSum(Double(r.red) + b.redOffset, Double(r.green) + b.greenOffset, Double(r.blue) + b.blueOffset) }
            if a.tone {
                r.brightness = clamp500(Double(r.brightness) + b.brightnessOffset); r.contrast = clamp500(Double(r.contrast) + b.contrastOffset)
            }
            if a.zone {
                r.lights = clamp500(Double(r.lights) + b.lightsOffset); r.darks = clamp500(Double(r.darks) + b.darksOffset)
                r.whites = clamp500(Double(r.whites) + b.whitesOffset); r.blacks = clamp500(Double(r.blacks) + b.blacksOffset)
            }
            if a.proDI {
                r.frontierShadowSlope = clampSlope(Double(r.frontierShadowSlope) + b.frontierShadowSlopeOffset)
                r.frontierMidtoneSlope = clampSlope(Double(r.frontierMidtoneSlope) + b.frontierMidtoneSlopeOffset)
                r.frontierHighlightSlope = clampSlope(Double(r.frontierHighlightSlope) + b.frontierHighlightSlopeOffset)
            }
            if a.sat {
                r.saturation = clampToInt32(Double(r.saturation) + b.saturationOffset, in: satRange, fallback: r.saturation)
            }
            if a.cross {
                (r.highlightRed, r.highlightGreen, r.highlightBlue) = centeredZeroSum(Double(r.highlightRed) + b.highlightRedOffset, Double(r.highlightGreen) + b.highlightGreenOffset, Double(r.highlightBlue) + b.highlightBlueOffset)
                (r.shadowRed, r.shadowGreen, r.shadowBlue) = centeredZeroSum(Double(r.shadowRed) + b.shadowRedOffset, Double(r.shadowGreen) + b.shadowGreenOffset, Double(r.shadowBlue) + b.shadowBlueOffset)
            }
        }
        return clampHardSafety(r, scope: scope, isGrey: isGrey, globalOnly: globalOnly, allowCrossover: allowCrossover, allowFrontierProDITone: allowFrontierProDITone)
    }

    public static func clampHardSafety(
        _ i: AutoGrade.Result, scope: AutoGrade.AutoGradeScope = .all, isGrey: Bool = false, globalOnly: Bool = false, allowCrossover: Bool? = nil,
        allowFrontierProDITone: Bool = false
    ) -> AutoGrade.Result {
        func c(_ v: Int32) -> Int32 { min(max(v, -500), 500) }
        let slR = Adjust.frontierSlopeRange
        func cs(_ v: Int32) -> Int32 { min(max(v, slR.lowerBound), slR.upperBound) }
        let a = scopeFlags(scope, isGrey: isGrey, globalOnly: globalOnly, allowCrossover: allowCrossover, allowFrontierProDITone: allowFrontierProDITone)
        let satRange = globalOnly ? Adjust.frontierSaturationRange : Adjust.saturationRange
        return AutoGrade.Result(
            red: a.wb ? c(i.red) : 0, green: a.wb ? c(i.green) : 0, blue: a.wb ? c(i.blue) : 0,
            brightness: a.tone ? c(i.brightness) : 0, contrast: a.tone ? c(i.contrast) : 0,
            saturation: a.sat ? min(max(i.saturation, satRange.lowerBound), satRange.upperBound) : 0,
            lights: a.zone ? c(i.lights) : 0, darks: a.zone ? c(i.darks) : 0,
            whites: a.zone ? c(i.whites) : 0, blacks: a.zone ? c(i.blacks) : 0,
            highlightRed: a.cross ? c(i.highlightRed) : 0, highlightGreen: a.cross ? c(i.highlightGreen) : 0, highlightBlue: a.cross ? c(i.highlightBlue) : 0,
            shadowRed: a.cross ? c(i.shadowRed) : 0, shadowGreen: a.cross ? c(i.shadowGreen) : 0, shadowBlue: a.cross ? c(i.shadowBlue) : 0,
            frontierShadowSlope: a.proDI ? cs(i.frontierShadowSlope) : 0,
            frontierMidtoneSlope: a.proDI ? cs(i.frontierMidtoneSlope) : 0,
            frontierHighlightSlope: a.proDI ? cs(i.frontierHighlightSlope) : 0
        )
    }

    // MARK: - Decoupled Saturation Selection (Per-Frame & Roll-Wide)

    private struct PreparedSatItem {
        let rpd01: (Float, Float, Float)?
        let baseSrgb: (Float, Float, Float)
        let baseLab: OklabColor
        let baseChroma: Float?
        let skinW: Float
        let skyW: Float
        let inGamut: Bool
    }

    private struct FrameSatMetrics {
        let c85: Float
        let targetC85: Float
        let newF: Double
        let sevF: Double
        let skyF: Double
        let exceedsCap: Bool
    }

    private static func prepareSatItems(
        samples: [SamplePixel],
        baseAdjust: Adjust,
        tbl: Table3D?,
        rpdGain: Float = 1.0,
        crossoverGain: Float = 1.0,
        frontierProDISlopeGain: Float = 1.0,
        allowExactRpd: Bool = true
    ) -> (items: [PreparedSatItem], preC85: Float, nonSkyDenom: Double, skyDenom: Double) {
        var nonSkyCount = 0
        let rawOffsets = baseAdjust.offsets
        let effOffsets = rpdGain == 1.0 ? rawOffsets : (rawOffsets.0 * rpdGain, rawOffsets.1 * rpdGain, rawOffsets.2 * rpdGain)
        let effZone = scaledZone(baseAdjust.zoneAdjust, crossoverGain: crossoverGain)
        let items = samples.map { px -> PreparedSatItem in
            let rpdOut = Oklab.applyRpdUser(px.rpd, contrastSlope: baseAdjust.contrastSlope, offsets: effOffsets, zone: effZone)
            let d = predictOklabDetailed(
                px, adjust: baseAdjust, rpdTable: tbl, rpdGain: rpdGain, crossoverGain: crossoverGain,
                frontierProDISlopeGain: frontierProDISlopeGain, allowExactRpd: allowExactRpd
            )
            let rpd01: (Float, Float, Float)? = (allowExactRpd && px.hasExactRpd && tbl != nil)
                ? (min(max(rpdOut.0 / 4095, 0), 1), min(max(rpdOut.1 / 4095, 0), 1), min(max(rpdOut.2 / 4095, 0), 1))
                : nil
            let baseSrgbVec = Oklab.linearToSrgb(Oklab.oklabToLinear(d.labBase))
            if px.skyWeight < 0.5 { nonSkyCount += 1 }
            let inc = d.labBase.L >= 0.12 && d.labBase.L <= 0.95 && px.skinWeight < 0.6 && px.skyWeight < 0.5
            return PreparedSatItem(
                rpd01: rpd01,
                baseSrgb: (baseSrgbVec.x, baseSrgbVec.y, baseSrgbVec.z),
                baseLab: d.labBase,
                baseChroma: inc ? d.labBase.chroma : nil,
                skinW: px.skinWeight,
                skyW: px.skyWeight,
                inGamut: Oklab.isInSrgbGamut(Oklab.oklabToLinear(d.labBase), epsilon: 0.015)
            )
        }
        let skyDenom = Double(max(1, items.count - nonSkyCount))
        let nonSkyDenom = Double(max(1, nonSkyCount))
        let preChromas = items.compactMap(\.baseChroma).sorted()
        let preC85 = preChromas.isEmpty ? 0 : percentile(preChromas, pct: 85)
        return (items, preC85, nonSkyDenom, skyDenom)
    }

    private static func evaluateFrameSaturation(
        s: Int32,
        prepared: (items: [PreparedSatItem], preC85: Float, nonSkyDenom: Double, skyDenom: Double),
        targetChroma85: Float,
        tbl: Table3D?,
        saturationStepScale: Float = 1.0
    ) -> FrameSatMetrics? {
        let effSat = effectiveSaturation(s, stepScale: saturationStepScale)
        var chromas: [Float] = []
        chromas.reserveCapacity(prepared.items.count)
        var newClip = 0, sevClip = 0, skyBlow = 0
        for item in prepared.items {
            let sat: OklabColor
            if effSat == 0 {
                sat = item.baseLab
            } else if let rpd01 = item.rpd01, let tbl {
                let hybSrgb = SaturationModel.applyHybridRpdNode(
                    rpd01: rpd01, baseSrgb: item.baseSrgb, baseTable: tbl, saturation: effSat
                )
                sat = Oklab.srgbToOklab(hybSrgb)
            } else {
                sat = Oklab.applyVibrancePunch(item.baseLab, saturation: effSat, externalSkinWeight: item.skinW)
            }
            if item.baseChroma != nil { chromas.append(sat.chroma) }

            // Measure gamut-compression pressure from the unclamped Oklab target so vivid accents
            // still provide gentle restraint even though the gamut soft knee keeps outputs in [0, 1].
            if effSat > 0 {
                let unclamped = SaturationModel.applyOklabPunch(
                    OklabTriplet(L: item.baseLab.L, a: item.baseLab.a, b: item.baseLab.b),
                    saturation: effSat,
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
        guard !chromas.isEmpty else { return nil }
        chromas.sort()
        let c85 = percentile(chromas, pct: 85)
        let newF = Double(newClip) / prepared.nonSkyDenom
        let sevF = Double(sevClip) / prepared.nonSkyDenom
        let skyF = Double(skyBlow) / prepared.skyDenom
        let exceeds = effSat > 0 && ((newF > 0.14 || sevF > 0.28) || (effSat >= 4 && (newF > 0.08 || sevF > 0.16)))
        return FrameSatMetrics(c85: c85, targetC85: targetChroma85, newF: newF, sevF: sevF, skyF: skyF, exceedsCap: exceeds)
    }

    private static func selectOptimalSaturation(
        samples: [SamplePixel], baseAdjust: Adjust, target: TargetSpec, range: ClosedRange<Int32>
    ) -> Int32 {
        let satRange = target.globalOnly ? Adjust.frontierSaturationRange : Adjust.saturationRange
        let lo = max(satRange.lowerBound, min(range.lowerBound, range.upperBound))
        let hi = min(satRange.upperBound, max(range.lowerBound, range.upperBound))
        let pref = min(max(target.preferredSaturation, lo), hi)
        guard !samples.isEmpty else { return pref }

        let tbl = target.rpdTable ?? cachedRpdTable
        let prepared = prepareSatItems(samples: samples, baseAdjust: baseAdjust, tbl: tbl, rpdGain: target.rpdGain, crossoverGain: target.crossoverGain, frontierProDISlopeGain: target.frontierProDISlopeGain, allowExactRpd: !target.globalOnly)
        let preC85 = prepared.preC85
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
            guard let m = evaluateFrameSaturation(
                s: s, prepared: prepared, targetChroma85: target.targetChroma85,
                tbl: tbl, saturationStepScale: target.saturationStepScale
            ) else {
                return min(max(0, lo), effHi)
            }
            let eC = Double(m.c85 - m.targetC85)
            let clipM = m.newF + 0.5 * m.sevF
            if clipM + 1e-9 < minClipFrac || (abs(clipM - minClipFrac) <= 1e-9 && abs(s) < abs(minClipSat)) {
                minClipFrac = clipM; minClipSat = s
            }
            if m.exceedsCap { continue }
            let score = 14 * eC * eC + 0.18 * m.newF + 0.08 * m.sevF + 0.03 * m.skyF + 0.0022 * Double((s - effPref) * (s - effPref))
            if score + 1e-9 < bestScore { bestScore = score; bestSat = s }
        }
        return bestSat ?? (lo <= 0 && 0 <= effHi ? 0 : minClipSat)
    }

    /// Per-frame pre-saturation state used by `selectRollOptimalSaturation`.
    public struct RollSaturationInput {
        public let samples: [SamplePixel]
        public let baseResult: AutoGrade.Result
        public let target: TargetSpec
        public let isTrueFog: Bool

        public init(samples: [SamplePixel], baseResult: AutoGrade.Result, target: TargetSpec, isTrueFog: Bool) {
            self.samples = samples
            self.baseResult = baseResult
            self.target = target
            self.isTrueFog = isTrueFog
        }
    }

    /// Selects a single ideal saturation value for an entire roll by jointly optimizing the
    /// chroma target and gamut-compression safety across all frames, preventing frame-to-frame
    /// saturation shifts within one film emulsion.
    public static func selectRollOptimalSaturation(frames: [RollSaturationInput]) -> Int32 {
        guard !frames.isEmpty else { return 0 }
        if frames.count == 1 {
            let f = frames[0]
            return selectOptimalSaturation(
                samples: f.samples,
                baseAdjust: makeAdjust(f.baseResult),
                target: f.target,
                range: f.target.minSaturation...f.target.maxSaturation
            )
        }

        struct PreparedRollFrame {
            let prepared: (items: [PreparedSatItem], preC85: Float, nonSkyDenom: Double, skyDenom: Double)
            let target: TargetSpec
            let rpdTable: Table3D?
            let weight: Double
            let isTrueFog: Bool
        }

        var rollFrames: [PreparedRollFrame] = []
        rollFrames.reserveCapacity(frames.count)
        for f in frames where !f.samples.isEmpty {
            let tbl = f.target.rpdTable ?? cachedRpdTable
            let prep = prepareSatItems(samples: f.samples, baseAdjust: makeAdjust(f.baseResult), tbl: tbl, rpdGain: f.target.rpdGain, crossoverGain: f.target.crossoverGain, frontierProDISlopeGain: f.target.frontierProDISlopeGain, allowExactRpd: !f.target.globalOnly)
            // Weight frames by color informativeness: pure fog/grey frames have low weight so they
            // don't distort a colorful roll, while vivid frames carry slightly higher weight so the
            // roll-wide saturation never blows out the roll's richest scenes.
            let w: Double
            if f.isTrueFog || prep.preC85 < 0.035 {
                w = 0.25
            } else if prep.preC85 >= 0.11 {
                w = 1.35
            } else {
                w = 1.0
            }
            rollFrames.append(PreparedRollFrame(prepared: prep, target: f.target, rpdTable: tbl, weight: w, isTrueFog: f.isTrueFog))
        }
        guard !rollFrames.isEmpty else { return 0 }

        let allFog = rollFrames.allSatisfy(\.isTrueFog)
        let activeFrames = allFog ? rollFrames : rollFrames.filter { !$0.isTrueFog }
        let satRange = activeFrames.contains(where: { $0.target.globalOnly }) ? Adjust.frontierSaturationRange : Adjust.saturationRange
        let lo = max(satRange.lowerBound, activeFrames.map(\.target.minSaturation).min() ?? -1)
        let hi = min(satRange.upperBound, activeFrames.map(\.target.maxSaturation).max() ?? 5)
        guard lo <= hi else { return min(max(0, satRange.lowerBound), satRange.upperBound) }

        let activeC85s = activeFrames.map(\.prepared.preC85).sorted()
        let rollMedC85 = percentile(activeC85s, pct: 50)
        let rollP75C85 = percentile(activeC85s, pct: 75)
        let avgTargetC85 = activeFrames.reduce(Float(0)) { $0 + $1.target.targetChroma85 } / Float(max(1, activeFrames.count))
        let avgPref = Int32((Double(activeFrames.reduce(0) { $0 + Int($1.target.preferredSaturation) }) / Double(max(1, activeFrames.count))).rounded())

        let effHi: Int32
        if rollP75C85 > 0.185 {
            if lo < 0 { effHi = 0 } else { return lo }
        } else if rollMedC85 < avgTargetC85 - 0.060 && rollP75C85 < avgTargetC85 - 0.035 {
            effHi = min(hi, 5)
        } else if rollMedC85 < avgTargetC85 - 0.030 && rollP75C85 < avgTargetC85 - 0.010 {
            effHi = min(hi, 4)
        } else {
            effHi = min(hi, 3)
        }
        let effPref = min(max(avgPref, lo), effHi)

        var bestSat: Int32?, bestScore = Double.infinity
        var minClipSat = min(max(0, lo), effHi), minClipFrac = Double.infinity

        for s in lo...effHi {
            var wSum = 0.0
            var eCSqSum = 0.0
            var overshootSum = 0.0
            var newFSum = 0.0
            var sevFSum = 0.0
            var skyFSum = 0.0
            var informativeCount = 0
            var clippedFrames = 0

            for rf in rollFrames {
                guard let m = evaluateFrameSaturation(
                    s: s, prepared: rf.prepared, targetChroma85: rf.target.targetChroma85,
                    tbl: rf.rpdTable, saturationStepScale: rf.target.saturationStepScale
                ) else {
                    continue
                }
                let eC = Double(m.c85 - m.targetC85)
                let over = max(0.0, Double(m.c85 - (m.targetC85 + 0.02)))
                wSum += rf.weight
                eCSqSum += rf.weight * (eC * eC)
                overshootSum += rf.weight * (over * over)
                newFSum += rf.weight * m.newF
                sevFSum += rf.weight * m.sevF
                skyFSum += rf.weight * m.skyF
                if !rf.isTrueFog && rf.prepared.preC85 >= 0.04 {
                    informativeCount += 1
                    if m.exceedsCap { clippedFrames += 1 }
                }
            }
            guard wSum > 1e-6 else { return min(max(0, lo), effHi) }

            let meanECSq = eCSqSum / wSum
            let meanOver = overshootSum / wSum
            let meanNewF = newFSum / wSum
            let meanSevF = sevFSum / wSum
            let meanSkyF = skyFSum / wSum
            let clipM = meanNewF + 0.5 * meanSevF
            if clipM + 1e-9 < minClipFrac || (abs(clipM - minClipFrac) <= 1e-9 && abs(s) < abs(minClipSat)) {
                minClipFrac = clipM; minClipSat = s
            }

            let clippedFrac = informativeCount > 0 ? Double(clippedFrames) / Double(informativeCount) : 0.0
            let effScale = activeFrames.map(\.target.saturationStepScale).max() ?? 1.0
            let effS = effectiveSaturation(s, stepScale: effScale)
            if effS > 0 && (clippedFrac > 0.25 || meanNewF > 0.12 || meanSevF > 0.24) {
                continue
            }
            if effS >= 4 && (clippedFrac > 0.15 || meanNewF > 0.07 || meanSevF > 0.14) {
                continue
            }

            let score = 14.0 * meanECSq
                + 18.0 * meanOver
                + 0.22 * meanNewF
                + 0.10 * meanSevF
                + 0.035 * meanSkyF
                + 0.0022 * Double((s - effPref) * (s - effPref))
            if score + 1e-9 < bestScore {
                bestScore = score
                bestSat = s
            }
        }
        return bestSat ?? (lo <= 0 && 0 <= effHi ? 0 : minClipSat)
    }

    // MARK: - Multiscale Coordinate-Descent Solver

    /// Intermediate pre-saturation state produced by `solvePreSaturation`, ready to be finalized
    /// with either a per-frame or roll-wide saturation via `finalizeWithSaturation`.
    public struct PreSaturationState {
        public let result: AutoGrade.Result
        let zeroResidualDeltaE: Double
        let zeroTotalLoss: Double
        let iterations: Int
        let brRange: ClosedRange<Int32>
        let liRange: ClosedRange<Int32>
        let proDIHiRange: ClosedRange<Int32>
        let hasSkin: Bool
        fileprivate let ref: ReferenceStats
    }

    public static func solve(
        samples: [SamplePixel], initial: AutoGrade.Result = AutoGrade.Result(),
        target: TargetSpec, tasteBias: AutoGrade.TasteBias? = nil
    ) -> Solution {
        let pre = solvePreSaturation(samples: samples, initial: initial, target: target)
        let allow = scopeFlags(target.scope, isGrey: target.isGrey, globalOnly: target.globalOnly, allowCrossover: target.allowCrossover, allowFrontierProDITone: target.allowFrontierProDITone)
        let chosenSat: Int32 = allow.sat
            ? selectOptimalSaturation(
                samples: samples,
                baseAdjust: makeAdjust(pre.result),
                target: target,
                range: target.minSaturation...target.maxSaturation
            )
            : 0
        return finalizeWithSaturation(pre, saturation: chosenSat, samples: samples, target: target, tasteBias: tasteBias)
    }

    public static func solvePreSaturation(
        samples: [SamplePixel], initial: AutoGrade.Result = AutoGrade.Result(),
        target: TargetSpec
    ) -> PreSaturationState {
        let allow = scopeFlags(target.scope, isGrey: target.isGrey, globalOnly: target.globalOnly, allowCrossover: target.allowCrossover, allowFrontierProDITone: target.allowFrontierProDITone)
        let ref = buildReferenceStats(samples)
        func bound(_ base: ClosedRange<Int32>, _ center: Int32, _ delta: Int32?) -> ClosedRange<Int32> {
            let c = min(max(center, base.lowerBound), base.upperBound)
            guard let delta else { return base }
            return max(base.lowerBound, c - delta)...min(base.upperBound, c + delta)
        }

        var best = clampHardSafety(initial, scope: target.scope, isGrey: target.isGrey, globalOnly: target.globalOnly, allowCrossover: target.allowCrossover, allowFrontierProDITone: target.allowFrontierProDITone)
        let maxWB = Int32(min(500.0, (240.0 / max(Double(target.rpdGain), 0.25)).rounded()))
        let maxBr = Int32(min(500.0, (260.0 / max(Double(target.rpdGain), 0.25)).rounded()))
        let maxHiCross = target.highlightCrossLimit ?? Int32(min(320.0, (150.0 / max(Double(target.crossoverGain), 0.35)).rounded()))
        let brRange = bound(-maxBr...maxBr, best.brightness, target.maxToneDeltaFromInitial)
        let ctRange = bound(target.contrastRange, best.contrast, target.maxToneDeltaFromInitial)
        let liRange = bound(target.lightsRange, best.lights, target.maxToneDeltaFromInitial)
        let dkRange = bound(target.darksRange, best.darks, target.maxToneDeltaFromInitial)
        let whRange = bound(target.whitesRange, best.whites, target.maxToneDeltaFromInitial)
        let bkRange = bound(target.blacksRange, best.blacks, target.maxToneDeltaFromInitial)
        let proDIShRange = target.frontierShadowSlopeRange
        let proDIMidRange = target.frontierMidtoneSlopeRange
        let proDIHiRange = target.frontierHighlightSlopeRange
        if allow.tone {
            best.brightness = min(max(best.brightness, brRange.lowerBound), brRange.upperBound)
            best.contrast = min(max(best.contrast, ctRange.lowerBound), ctRange.upperBound)
        }
        if allow.zone {
            best.lights = min(max(best.lights, liRange.lowerBound), liRange.upperBound)
            best.darks = min(max(best.darks, dkRange.lowerBound), dkRange.upperBound)
            best.whites = min(max(best.whites, whRange.lowerBound), whRange.upperBound)
            best.blacks = min(max(best.blacks, bkRange.lowerBound), bkRange.upperBound)
        }
        if allow.proDI {
            best.frontierShadowSlope = min(max(best.frontierShadowSlope, proDIShRange.lowerBound), proDIShRange.upperBound)
            best.frontierMidtoneSlope = min(max(best.frontierMidtoneSlope, proDIMidRange.lowerBound), proDIMidRange.upperBound)
            best.frontierHighlightSlope = min(max(best.frontierHighlightSlope, proDIHiRange.lowerBound), proDIHiRange.upperBound)
        }
        if allow.cross {
            (best.highlightRed, best.highlightGreen, best.highlightBlue) = projectHighlightCrossoverRGB(
                (Double(best.highlightRed), Double(best.highlightGreen), Double(best.highlightBlue)),
                limit: maxHiCross
            )
            let lim = target.shadowCrossLimit, maxG = min(lim, target.maxShadowGreen)
            (best.shadowRed, best.shadowGreen, best.shadowBlue) = projectShadowCrossoverRGB(
                (Double(best.shadowRed), Double(best.shadowGreen), Double(best.shadowBlue)),
                limit: lim,
                maxGreen: maxG
            )
        }
        best.saturation = 0

        let zeroEval = evaluateInternal(samples: samples, adjust: Adjust(), target: target, ref: ref, includeSaturationTerm: false)
        var bestEval = evaluateInternal(samples: samples, adjust: makeAdjust(best), target: target, ref: ref, includeSaturationTerm: false)
        if target.maxToneDeltaFromInitial == nil && bestEval.total > zeroEval.total {
            best = AutoGrade.Result()
            best.saturation = 0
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
                            if abs(nr) <= maxWB && abs(ng) <= maxWB && abs(nb) <= maxWB {
                                var c = best; c.red = nr; c.green = ng; c.blue = nb
                                if tryColor(c) { improved = true }
                            }
                        }
                    }
                    if allowHi || allowSh {
                        for d in dirs {
                            if allowHi {
                                let hr = best.highlightRed + d.0 * st.cross, hg = best.highlightGreen + d.1 * st.cross, hb = best.highlightBlue + d.2 * st.cross
                                if abs(hr) <= maxHiCross && abs(hg) <= maxHiCross && abs(hb) <= maxHiCross {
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

        // Stage 2: Pre-saturation tone refinement
        if allow.tone {
            func score(_ c: AutoGrade.Result) -> Double {
                evaluateInternal(samples: samples, adjust: makeAdjust(c), target: target, ref: ref,
                                 includeSaturationTerm: false, includeColorTerms: false, postSaturation: false).total
            }
            var loss = score(best)
            for st in stepSchedule {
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
                    for s: Int32 in [-1, 1] { attempt(\.contrast, ctRange, s * st.tone) }
                    if allow.zone {
                        for s: Int32 in [-1, 1] {
                            attempt(\.lights, liRange, s * st.tone)
                            attempt(\.darks, dkRange, s * st.tone)
                        }
                        for s: Int32 in [-1, 1] {
                            attempt(\.whites, whRange, s * st.endpt)
                            attempt(\.blacks, bkRange, s * st.endpt)
                        }
                    }
                    if allow.proDI {
                        let stSlope = min(st.tone, 15)
                        for s: Int32 in [-1, 1] {
                            attempt(\.frontierShadowSlope, proDIShRange, s * stSlope)
                            attempt(\.frontierHighlightSlope, proDIHiRange, s * stSlope)
                            attempt(\.frontierMidtoneSlope, proDIMidRange, s * stSlope)
                        }
                    }
                    if !improved { break }
                }
            }
        }

        return PreSaturationState(
            result: best,
            zeroResidualDeltaE: zeroEval.residualDeltaE,
            zeroTotalLoss: zeroEval.total,
            iterations: iterations,
            brRange: brRange,
            liRange: liRange,
            proDIHiRange: proDIHiRange,
            hasSkin: ref.hasSkin,
            ref: ref
        )
    }

    /// Applies the chosen saturation (per-frame or roll-wide), runs Stage 4 post-saturation tone
    /// polish to compensate for Helmholtz–Kohlrausch / RA-4 midtone darkening, and finalizes `Solution`.
    public static func finalizeWithSaturation(
        _ pre: PreSaturationState,
        saturation: Int32,
        samples: [SamplePixel],
        target: TargetSpec,
        tasteBias: AutoGrade.TasteBias? = nil
    ) -> Solution {
        let allow = scopeFlags(target.scope, isGrey: target.isGrey, globalOnly: target.globalOnly, allowCrossover: target.allowCrossover, allowFrontierProDITone: target.allowFrontierProDITone)
        var best = pre.result
        var iterations = pre.iterations
        let satRange = target.globalOnly ? Adjust.frontierSaturationRange : Adjust.saturationRange
        best.saturation = allow.sat
            ? min(max(saturation, satRange.lowerBound), satRange.upperBound)
            : 0

        if allow.sat && allow.tone && target.allowPostSatTonePolish && best.saturation != 0 {
            let stepSchedule: [Int32] = [10, 5]
            func score(_ c: AutoGrade.Result) -> Double {
                evaluateInternal(samples: samples, adjust: makeAdjust(c), target: target, ref: pre.ref,
                                 includeSaturationTerm: false, includeColorTerms: false, postSaturation: true).total
            }
            var loss = score(best)
            for st in stepSchedule {
                for _ in 0..<2 {
                    var improved = false
                    func attempt(_ key: WritableKeyPath<AutoGrade.Result, Int32>, _ range: ClosedRange<Int32>, _ delta: Int32) {
                        var c = best; c[keyPath: key] += delta
                        guard range.contains(c[keyPath: key]) else { return }
                        iterations += 1
                        let next = score(c)
                        if next + 1e-7 < loss { best = c; loss = next; improved = true }
                    }
                    for s: Int32 in [-1, 1] { attempt(\.brightness, pre.brRange, s * st) }
                    if allow.zone {
                        for s: Int32 in [-1, 1] { attempt(\.lights, pre.liRange, s * st) }
                    }
                    if allow.proDI {
                        let stSlope = min(st, 5)
                        for s: Int32 in [-1, 1] { attempt(\.frontierHighlightSlope, pre.proDIHiRange, s * stSlope) }
                    }
                    if !improved { break }
                }
            }
        }

        let bestEval = evaluateInternal(samples: samples, adjust: makeAdjust(best), target: target, ref: pre.ref, includeSaturationTerm: allow.sat)
        var solved = applyTasteBiasAndClamp(best, bias: tasteBias, scope: target.scope, isGrey: target.isGrey, globalOnly: target.globalOnly, allowCrossover: target.allowCrossover, allowFrontierProDITone: target.allowFrontierProDITone)
        if allow.proDI {
            solved.frontierShadowSlope = min(max(solved.frontierShadowSlope, target.frontierShadowSlopeRange.lowerBound), target.frontierShadowSlopeRange.upperBound)
            solved.frontierMidtoneSlope = min(max(solved.frontierMidtoneSlope, target.frontierMidtoneSlopeRange.lowerBound), target.frontierMidtoneSlopeRange.upperBound)
            solved.frontierHighlightSlope = min(max(solved.frontierHighlightSlope, target.frontierHighlightSlopeRange.lowerBound), target.frontierHighlightSlopeRange.upperBound)
        }
        let crossDone = solved.highlightRed != 0 || solved.highlightGreen != 0 || solved.highlightBlue != 0
            || solved.shadowRed != 0 || solved.shadowGreen != 0 || solved.shadowBlue != 0
        return Solution(
            result: solved,
            initialDeltaE: pre.zeroResidualDeltaE,
            residualDeltaE: bestEval.residualDeltaE,
            initialLoss: pre.zeroTotalLoss,
            finalLoss: bestEval.total,
            iterations: iterations,
            skinProtected: target.protectSkin && pre.hasSkin,
            crossoverCorrected: crossDone
        )
    }
}
