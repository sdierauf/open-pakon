import Foundation
import simd
import PakonImageContracts

/// Perceptual color triplet in Björn Ottosson's Oklab space (`L` in `[0, 1]`, `a`/`b` roughly `[-0.4, 0.4]`).
package struct OklabTriplet: Equatable, Hashable, Sendable {
    package var L: Float
    package var a: Float
    package var b: Float

    @inline(__always)
    package init(L: Float, a: Float, b: Float) {
        self.L = L
        self.a = a
        self.b = b
    }

    @inline(__always)
    package var chroma: Float {
        hypotf(a, b)
    }
}

/// Unified hybrid saturation model shared by `PakonImageColour` (ICC/RPD LUT builders) and
/// `PakonImageAutoGrade` (closed-loop saturation predictor).
///
/// Combines:
/// 1. Pre-LUT RPD density-domain dye separation (for C-41 `rpd.pf` / `rpd_24.pf` profiles),
///    yielding authentic subtractive RA-4 dye darkening and paper-LUT depth.
/// 2. Oklab perceptual chroma scaling with NegPy-style 10-step bisection gamut-headroom soft knee
///    so saturated blues, reds, and golds approach the sRGB gamut boundary smoothly without
///    CIELAB's blue-to-purple Abney shift or hard-clip channel hue skews.
/// 3. Neutral/highlight protection gates plus equalized Fitzpatrick I–VI skin-locus damping and
///    a soft exponential skin-chroma ceiling (zero yellowing hue drift).
package enum SaturationModel {
    // MARK: - Smooth Helpers & sRGB <-> Linear <-> Oklab

    @inline(__always)
    package static func smoothstepRange(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    @inline(__always)
    package static func srgbToLinear(_ c: Float) -> Float {
        let x = max(c, 0.0)
        if x <= 0.04045 {
            return x * (1.0 / 12.92)
        }
        return powf((x + 0.055) * (1.0 / 1.055), 2.4)
    }

    @inline(__always)
    package static func srgbToLinear(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(srgbToLinear(rgb.x), srgbToLinear(rgb.y), srgbToLinear(rgb.z))
    }

    @inline(__always)
    package static func linearToSrgb(_ c: Float) -> Float {
        let x = min(max(c, 0.0), 1.0)
        if x <= 0.0031308 {
            return x * 12.92
        }
        return 1.055 * powf(x, 1.0 / 2.4) - 0.055
    }

    @inline(__always)
    package static func linearToSrgb(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(linearToSrgb(rgb.x), linearToSrgb(rgb.y), linearToSrgb(rgb.z))
    }

    @inline(__always)
    package static func linearToOklab(_ rgb: SIMD3<Float>) -> OklabTriplet {
        let l = 0.4122214708 * rgb.x + 0.5363325363 * rgb.y + 0.0514459929 * rgb.z
        let m = 0.2119034982 * rgb.x + 0.6806995451 * rgb.y + 0.1073969566 * rgb.z
        let s = 0.0883024619 * rgb.x + 0.2817188376 * rgb.y + 0.6299787005 * rgb.z

        let l_ = cbrtf(l)
        let m_ = cbrtf(m)
        let s_ = cbrtf(s)

        return OklabTriplet(
            L: 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            a: 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            b: 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        )
    }

    @inline(__always)
    package static func oklabToLinear(_ lab: OklabTriplet) -> SIMD3<Float> {
        let l_ = lab.L + 0.3963377774 * lab.a + 0.2158037573 * lab.b
        let m_ = lab.L - 0.1055613458 * lab.a - 0.0638541728 * lab.b
        let s_ = lab.L - 0.0894841775 * lab.a - 1.2914855480 * lab.b

        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_

        return SIMD3<Float>(
            +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        )
    }

    @inline(__always)
    package static func srgbToOklab(_ rgb: SIMD3<Float>) -> OklabTriplet {
        linearToOklab(srgbToLinear(rgb))
    }

    @inline(__always)
    package static func isInSrgbGamut(_ linear: SIMD3<Float>, epsilon: Float = 1e-4) -> Bool {
        linear.x >= -epsilon && linear.x <= 1.0 + epsilon
            && linear.y >= -epsilon && linear.y <= 1.0 + epsilon
            && linear.z >= -epsilon && linear.z <= 1.0 + epsilon
    }

    // MARK: - Skin Locus & Soft Skin Chroma Ceiling

    /// Smooth Fitzpatrick I–VI skin-locus weight `[0, 1]` in Oklab (`hue ≈ 46°`, moderate chroma, mid-light L).
    @inline(__always)
    package static func skinLocusWeight(_ lab: OklabTriplet) -> Float {
        guard lab.a > 0.008 && lab.b > 0.008 else { return 0.0 }
        let c = hypotf(lab.a, lab.b)
        guard c > 0.018 && c < 0.24 else { return 0.0 }
        // Oklab human skin tones (Fitzpatrick I–VI) center around ~46° (cos 46° = 0.6946584, sin 46° = 0.7193398).
        // Smooth ±20° hue cone (cos 20° ≈ 0.94) keeps true skin protected while freeing red-orange and golden wood.
        let cosSim = (lab.a * 0.6946584 + lab.b * 0.7193398) / c
        let wHue = smoothstepRange(0.94, 0.99, cosSim)
        let wC = smoothstepRange(0.018, 0.045, c) * (1.0 - smoothstepRange(0.16, 0.24, c))
        let wL = smoothstepRange(0.18, 0.34, lab.L) * (1.0 - smoothstepRange(0.88, 0.96, lab.L))
        return wHue * wC * wL
    }

    /// Soft exponential skin chroma ceiling (modeled on NegPy's `skin_chroma_rein`),
    /// preserving exact Oklab hue angle (equal scale on `a` and `b`).
    @inline(__always)
    package static func applySkinChromaRein(chroma: Float, baseChroma: Float, skinWeight: Float) -> Float {
        guard skinWeight > 1e-4, chroma > baseChroma else { return chroma }
        // Soft ceiling in Oklab chroma (~C* 28-32 equivalent); ordinary skin below `start` passes untouched.
        let ceiling: Float = 0.132
        let start: Float = ceiling * 0.62 // ~0.082
        guard chroma > start else { return chroma }
        let span = ceiling - start
        let knee = start + span * (1.0 - expf(-(chroma - start) / span))
        // Never pull skin *below* its original unboosted chroma during positive saturation.
        let target = max(baseChroma, knee)
        return chroma + skinWeight * (target - chroma)
    }

    /// Soft gamut clips an out-of-gamut Oklab color into the sRGB gamut along constant hue at clamped `L`.
    @inline(__always)
    package static func softGamutClipOklab(_ lab: OklabTriplet, iterations: Int = 10) -> OklabTriplet {
        let clampedL = min(max(lab.L, 0.0), 1.0)
        let candidate = OklabTriplet(L: clampedL, a: lab.a, b: lab.b)
        if isInSrgbGamut(oklabToLinear(candidate), epsilon: 0.0) {
            return candidate
        }
        var lo: Float = 0.0
        var hi: Float = 1.0
        for _ in 0..<iterations {
            let mid = 0.5 * (lo + hi)
            if isInSrgbGamut(oklabToLinear(OklabTriplet(L: clampedL, a: lab.a * mid, b: lab.b * mid)), epsilon: 0.0) {
                lo = mid
            } else {
                hi = mid
            }
        }
        return OklabTriplet(L: clampedL, a: lab.a * lo, b: lab.b * lo)
    }

    // MARK: - Gamut-Headroom Soft Knee (NegPy-style 10-step bisection)

    /// Scales an Oklab color's chroma by `gain` while moving lightness from `baseL` to `targetL`,
    /// applying a NegPy-style smooth exponential knee toward the pixel's exact linear-sRGB gamut
    /// headroom (10 bisection steps along the coupled `(L, C)` ray) whenever `gain > 1` would leave
    /// the sRGB gamut. Preserves Oklab hue angle strictly and still permits gentle subtractive
    /// darkening along the gamut shell on already-saturated colors.
    @inline(__always)
    package static func scaleOklabChromaGamutSafe(
        baseL: Float,
        targetL: Float,
        a: Float,
        b: Float,
        gain: Float,
        iterations: Int = 10
    ) -> OklabTriplet {
        let clampedBaseL = min(max(baseL, 0.0), 1.0)
        let clampedTargetL = min(max(targetL, 0.0), 1.0)
        let full = OklabTriplet(L: clampedTargetL, a: a * gain, b: b * gain)
        if gain <= 1.0 || isInSrgbGamut(oklabToLinear(full)) {
            return full
        }

        // First search along the coupled (L, C) ray from t=0 (baseL, 1.0) to t=1 (targetL, gain),
        // which is always anchored inside gamut when the input color is in gamut.
        let baseFits = isInSrgbGamut(oklabToLinear(OklabTriplet(L: clampedBaseL, a: a, b: b)))
        if baseFits {
            var lo: Float = 0.0
            var hi: Float = 1.0
            for _ in 0..<iterations {
                let mid = 0.5 * (lo + hi)
                let midL = clampedBaseL + (clampedTargetL - clampedBaseL) * mid
                let midG = 1.0 + (gain - 1.0) * mid
                if isInSrgbGamut(oklabToLinear(OklabTriplet(L: midL, a: a * midG, b: b * midG))) {
                    lo = mid
                } else {
                    hi = mid
                }
            }

            if lo > 0.02 {
                // Smooth NegPy-style exponential knee toward headroom `lo` (never hard-hits gamut wall).
                let headroom = max(lo, 1e-4)
                let tSafe = headroom * (1.0 - expf(-1.0 / headroom))
                let outL = clampedBaseL + (clampedTargetL - clampedBaseL) * tSafe
                let outG = 1.0 + (gain - 1.0) * tSafe
                return OklabTriplet(L: outL, a: a * outG, b: b * outG)
            }

            // Input sits right on the gamut boundary: allow gentle subtractive RA-4 darkening along
            // the gamut shell at constant hue rather than freezing completely.
            let shellL = clampedBaseL + (clampedTargetL - clampedBaseL) * 0.45
            return softGamutClipOklab(OklabTriplet(L: shellL, a: a, b: b), iterations: iterations)
        }

        return softGamutClipOklab(full, iterations: iterations)
    }

    // MARK: - Unified Oklab Saturation (Slides / sRGB / AutoGrade Predictor)

    /// Unified Oklab saturation transform with neutral/highlight gating, equalized Fitzpatrick I–VI
    /// skin protection + soft chroma rein, RA-4 subtractive darkening, and 10-step gamut-headroom soft knee.
    ///
    /// Used directly by:
    /// - `ICC.srgbAdjustTable` (PSI 2.4 / Fallback)
    /// - `ICC.adjustedTable` for non-RPD profiles (e.g. `romm.pf` Slides)
    /// - `Oklab.applyVibrancePunch` (AutoGrade `ClosedLoopSolver` predictor)
    @inline(__always)
    private static func clampSaturation(_ rawSat: Int32) -> Int32 {
        min(max(rawSat, Adjust.saturationRange.lowerBound), Adjust.saturationRange.upperBound)
    }

    /// Smooth desaturation scale for `s < 0` on `-10...-1`: preserves the familiar `-1...-4`
    /// gentle steps (`-3 ≈ 0.52`) while smoothly reaching exact monochrome (`0.0`) at `-10`.
    @inline(__always)
    private static func negativeChromaScale(_ s: Int32) -> Float {
        let t = min(max(Float(-s) / Float(-Adjust.saturationRange.lowerBound), 0.0), 1.0)
        return t >= 1.0 ? 0.0 : powf(1.0 - t, 1.85)
    }

    @inline(__always)
    package static func applyOklabPunch(
        _ lab: OklabTriplet,
        saturation rawSat: Int32,
        externalSkinWeight: Float = 0.0,
        applyGamutKnee: Bool = true
    ) -> OklabTriplet {
        let s = clampSaturation(rawSat)
        guard s != 0 else { return lab }
        let c = hypotf(lab.a, lab.b)
        guard c > 0.002 else { return lab }

        if s > 0 {
            let step = Float(s)
            let neutralGate = 0.12 + 0.88 * smoothstepRange(0.012, 0.045, c)
            let hiRoll = 1.0 - smoothstepRange(0.76, 0.94, lab.L) * (1.0 - smoothstepRange(0.035, 0.105, c))
            let vibWeight = 1.0 / (1.0 + (c / 0.16) * (c / 0.16))
            let boost = step * (0.105 + 0.085 * vibWeight) * neutralGate * hiRoll

            let skinW = max(skinLocusWeight(lab), min(max(externalSkinWeight, 0.0), 1.0))
            // Equalized a/b damping preserves Oklab hue angle strictly (zero skin yellowing).
            var targetGain = 1.0 + boost * (1.0 - 0.34 * skinW)
            let rawChroma = c * targetGain
            let reinedChroma = applySkinChromaRein(chroma: rawChroma, baseChroma: c, skinWeight: skinW)
            targetGain = reinedChroma / c

            let dC = max(0.0, reinedChroma - c)
            // RA-4 subtractive dye-density darkening (attenuated slightly on skin to keep portraits luminous).
            let lMask = smoothstepRange(0.22, 0.56, lab.L) * (1.0 - smoothstepRange(0.72, 0.97, lab.L))
            let targetL = min(max(lab.L - min(0.11, dC * 0.24 * lMask * (1.0 - 0.30 * skinW)), 0.0), 1.0)

            if applyGamutKnee {
                return scaleOklabChromaGamutSafe(
                    baseL: lab.L,
                    targetL: targetL,
                    a: lab.a,
                    b: lab.b,
                    gain: targetGain
                )
            }
            return OklabTriplet(L: targetL, a: lab.a * targetGain, b: lab.b * targetGain)
        } else {
            let scale = negativeChromaScale(s)
            return OklabTriplet(L: lab.L, a: lab.a * scale, b: lab.b * scale)
        }
    }

    // MARK: - Hybrid Pre-LUT RPD Dye Separation + Oklab Gamut/Skin Refinement

    /// Separates normalized 12-bit RPD density coordinates `(x0, x1, x2) ∈ [0, 1]^3` away from
    /// their per-pixel mean density `mean = (x0 + x1 + x2) / 3` (NegPy-style density-domain
    /// dye separation with vibrance tapering, neutral/highlight/shadow gating, and soft cube headroom).
    @inline(__always)
    package static func dyeSeparateRPD(
        _ rpd01: (Float, Float, Float),
        baseOk: OklabTriplet,
        saturation rawSat: Int32
    ) -> (Float, Float, Float) {
        let s = clampSaturation(rawSat)
        guard s != 0 else { return rpd01 }

        let mean = (rpd01.0 + rpd01.1 + rpd01.2) * (1.0 / 3.0)
        let d0 = rpd01.0 - mean
        let d1 = rpd01.1 - mean
        let d2 = rpd01.2 - mean
        let diff01 = rpd01.0 - rpd01.1
        let diff12 = rpd01.1 - rpd01.2
        let diff02 = rpd01.0 - rpd01.2
        let spread = sqrtf((diff01 * diff01 + diff12 * diff12 + diff02 * diff02) * (1.0 / 3.0))
        guard spread > 1e-5 else { return rpd01 }

        let kEff: Float
        if s > 0 {
            let step = Float(s)
            let neutralGate = 0.12 + 0.88 * smoothstepRange(0.012, 0.045, baseOk.chroma)
            let hiRoll = 1.0 - smoothstepRange(0.76, 0.94, baseOk.L) * (1.0 - smoothstepRange(0.035, 0.105, baseOk.chroma))
            let shRoll = 0.45 + 0.55 * smoothstepRange(0.03, 0.14, mean)
            // Vibrance-style separation damping (c0 ≈ 0.095 normalized RPD ≈ 0.38 D, non-inverting).
            let c0: Float = 0.095
            let damp = c0 / (c0 + spread)
            let kBase = 1.0 + step * (0.098 + 0.096 * damp) * neutralGate * hiRoll * shRoll

            // Compute exact headroom to [0, 1] cube faces and apply soft exponential knee if needed.
            var kMax: Float = kBase
            for d in [d0, d1, d2] {
                if d > 1e-6 {
                    kMax = min(kMax, (1.0 - mean) / d)
                } else if d < -1e-6 {
                    kMax = min(kMax, mean / (-d))
                }
            }
            if kBase > kMax && kMax > 1.0 + 1e-4 {
                let knee = kMax - 1.0
                kEff = 1.0 + knee * (1.0 - expf(-(kBase - 1.0) / knee))
            } else {
                kEff = min(kBase, max(1.0, kMax))
            }
        } else {
            kEff = negativeChromaScale(s)
        }

        return (
            min(max(mean + kEff * d0, 0.0), 1.0),
            min(max(mean + kEff * d1, 0.0), 1.0),
            min(max(mean + kEff * d2, 0.0), 1.0)
        )
    }

    /// Hybrid saturation for C-41 RPD LUT nodes (`rpd.pf` / `rpd_24.pf`):
    /// 1. Separates RPD density coordinates before sampling `rpd.pf` (`baseTable`), getting authentic
    ///    Kodak RA-4 subtractive dye density darkening and dye-layer separation.
    /// 2. Refines in Oklab with NegPy-style 10-step gamut-headroom soft knee (preventing `rpd.pf`
    ///    sRGB channel clipping and hue bends on saturated skies, reds, and golds) plus equalized
    ///    Fitzpatrick I–VI skin damping and soft skin chroma ceiling.
    /// 3. For negative saturation (`s < 0`), blends RPD dye desaturation with Oklab constant-hue
    ///    desaturation so deep cobalt blues never drift purple when desaturated (reaching pure mono at -10).
    @inline(__always)
    package static func applyHybridRpdNode(
        rpd01: (Float, Float, Float),
        baseSrgb: (Float, Float, Float),
        baseTable: Table3D,
        saturation rawSat: Int32
    ) -> SIMD3<Float> {
        let s = clampSaturation(rawSat)
        let baseVec = SIMD3<Float>(baseSrgb.0, baseSrgb.1, baseSrgb.2)
        guard s != 0 else { return baseVec }

        let baseLin = srgbToLinear(baseVec)
        let baseOk = linearToOklab(baseLin)
        let c0 = baseOk.chroma
        guard c0 > 0.002 else { return baseVec }

        let rpdSep = dyeSeparateRPD(rpd01, baseOk: baseOk, saturation: s)
        let dyeSrgbTuple = baseTable.lookupTetra(rpdSep.0, rpdSep.1, rpdSep.2)
        let dyeVec = SIMD3<Float>(dyeSrgbTuple.0, dyeSrgbTuple.1, dyeSrgbTuple.2)
        let dyeLin = srgbToLinear(dyeVec)
        let dyeOk = linearToOklab(dyeLin)

        if s < 0 {
            // Preserve Oklab hue strictly during desaturation while keeping the dye's subtle L trajectory.
            let scale = negativeChromaScale(s)
            if scale <= 1e-6 {
                let targetL = min(max(0.5 * baseOk.L + 0.5 * dyeOk.L, 0.0), 1.0)
                return linearToSrgb(oklabToLinear(OklabTriplet(L: targetL, a: 0.0, b: 0.0)))
            }
            let dyeRatio = min(max(dyeOk.chroma / c0, 0.0), 1.0)
            let effScale = 0.65 * scale + 0.35 * dyeRatio
            let targetL = min(max(0.5 * baseOk.L + 0.5 * dyeOk.L, 0.0), 1.0)
            let outOk = OklabTriplet(L: targetL, a: baseOk.a * effScale, b: baseOk.b * effScale)
            return linearToSrgb(oklabToLinear(outOk))
        }

        // Positive saturation: extract authentic dye chroma gain & subtractive darkening from rpd.pf(x').
        let dyeGain = dyeOk.chroma / c0
        // If baseSrgb is already near rpd.pf's gamut edge, rpd.pf's clamped output under-reports dyeGain;
        // floor with a gentle perceptual target so the gamut soft knee handles headroom smoothly.
        let step = Float(s)
        let neutralGate = 0.12 + 0.88 * smoothstepRange(0.012, 0.045, c0)
        let hiRoll = 1.0 - smoothstepRange(0.76, 0.94, baseOk.L) * (1.0 - smoothstepRange(0.035, 0.105, c0))
        let vibWeight = 1.0 / (1.0 + (c0 / 0.16) * (c0 / 0.16))
        let okTargetGain = 1.0 + step * (0.105 + 0.085 * vibWeight) * neutralGate * hiRoll

        // Inside gamut, follow rpd.pf's true dye chroma gain; near gamut edge, blend smoothly to okTargetGain
        // so the 10-step Oklab bisection knee provides continuous compression instead of hard clipping.
        let dyeMargin = min(min(dyeVec.x, min(dyeVec.y, dyeVec.z)), 1.0 - max(dyeVec.x, max(dyeVec.y, dyeVec.z)))
        let inGamutWeight = smoothstepRange(0.006, 0.065, dyeMargin)
        let blendedGain = inGamutWeight * max(1.0, min(dyeGain, 1.0 + 0.28 * step)) + (1.0 - inGamutWeight) * max(dyeGain, okTargetGain)

        // Fitzpatrick I–VI skin protection + soft chroma ceiling.
        let skinW = max(skinLocusWeight(baseOk), skinLocusWeight(dyeOk))
        var finalGain = 1.0 + (blendedGain - 1.0) * (1.0 - 0.38 * skinW)
        let reinedChroma = applySkinChromaRein(chroma: c0 * finalGain, baseChroma: c0, skinWeight: skinW)
        finalGain = reinedChroma / c0

        // Authentic subtractive RA-4 darkening from rpd.pf(x') — strictly non-brightening (`<= baseOk.L`)
        // so clipped blues never turn into glowing electric blue!
        let lMask = smoothstepRange(0.18, 0.50, baseOk.L) * (1.0 - smoothstepRange(0.76, 0.97, baseOk.L))
        let rawDyeDeltaL = min(0.0, dyeOk.L - baseOk.L)
        let floorDarken = -max(0.0, reinedChroma - c0) * 0.22 * lMask
        let chosenDeltaL = (inGamutWeight * rawDyeDeltaL + (1.0 - inGamutWeight) * min(rawDyeDeltaL, floorDarken))
        let maxDarken = -min(0.125, 0.032 + 0.011 * step)
        let clampedDeltaL = max(maxDarken, chosenDeltaL) * (1.0 - 0.38 * skinW)
        let targetL = min(max(baseOk.L + clampedDeltaL, 0.0), 1.0)

        // Hue: keep rpd.pf's natural dye hue well inside gamut on non-skin colors (subtle filmic character),
        // and lock cleanly to Oklab constant hue near the gamut edge or on skin tones (zero yellowing/purple bend).
        var dirA = baseOk.a
        var dirB = baseOk.b
        if dyeOk.chroma > 0.005 {
            let dyeHueWeight = inGamutWeight * (1.0 - skinW) * 0.55
            if dyeHueWeight > 1e-4 {
                let uBaseA = baseOk.a / c0
                let uBaseB = baseOk.b / c0
                let uDyeA = dyeOk.a / dyeOk.chroma
                let uDyeB = dyeOk.b / dyeOk.chroma
                let mixA = uBaseA + dyeHueWeight * (uDyeA - uBaseA)
                let mixB = uBaseB + dyeHueWeight * (uDyeB - uBaseB)
                let mixLen = hypotf(mixA, mixB)
                if mixLen > 1e-5 {
                    dirA = (mixA / mixLen) * c0
                    dirB = (mixB / mixLen) * c0
                }
            }
        }

        let outOk = scaleOklabChromaGamutSafe(
            baseL: baseOk.L,
            targetL: targetL,
            a: dirA,
            b: dirB,
            gain: finalGain
        )
        return linearToSrgb(oklabToLinear(outOk))
    }
}
