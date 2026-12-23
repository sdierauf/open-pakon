import Foundation

/// Parametric print-paper density & dye-crossover curve shared by `PakonImageColour` (`ICC`)
/// and `PakonImageAutoGrade` (`ClosedLoopSolver`) so the solver sees the exact post-DNA tone curve.
public struct LabLookDNA: Sendable, Equatable {
    public let contrast: Float
    public let toe: Float
    public let shoulder: Float
    public let midLift: Float
    public let shA: Float
    public let shB: Float
    public let midA: Float
    public let midB: Float
    public let hiA: Float
    public let hiB: Float
    public let chromaScale: Float
    public let skinPeachA: Float
    public let skinPeachB: Float
    public let greenTwist: Float
    public let cyanSkyShift: Float
    public let redPurityBoost: Float
    public let highlightChromaRolloff: Float
    public let skinHueShiftRad: Float
    public let blackPin: Float
    public let shadowChromaDenoise: Float

    public init(
        contrast: Float,
        toe: Float,
        shoulder: Float,
        midLift: Float,
        shA: Float,
        shB: Float,
        midA: Float,
        midB: Float,
        hiA: Float,
        hiB: Float,
        chromaScale: Float,
        skinPeachA: Float,
        skinPeachB: Float,
        greenTwist: Float,
        cyanSkyShift: Float = 0.0,
        redPurityBoost: Float = 0.0,
        highlightChromaRolloff: Float = 0.0,
        skinHueShiftRad: Float = 0.0,
        blackPin: Float = 0.0,
        shadowChromaDenoise: Float = 0.0
    ) {
        self.contrast = contrast
        self.toe = toe
        self.shoulder = shoulder
        self.midLift = midLift
        self.shA = shA
        self.shB = shB
        self.midA = midA
        self.midB = midB
        self.hiA = hiA
        self.hiB = hiB
        self.chromaScale = chromaScale
        self.skinPeachA = skinPeachA
        self.skinPeachB = skinPeachB
        self.greenTwist = greenTwist
        self.cyanSkyShift = cyanSkyShift
        self.redPurityBoost = redPurityBoost
        self.highlightChromaRolloff = highlightChromaRolloff
        self.skinHueShiftRad = skinHueShiftRad
        self.blackPin = blackPin
        self.shadowChromaDenoise = shadowChromaDenoise
    }

    /// Strictly monotonic print-paper lightness curve mapping CIE `L*/100` in `[0, 1]` -> `[0, 1]`,
    /// pinning `0 -> 0` and `1 -> 1`.
    @inline(__always)
    public func applyToneL(_ t: Float) -> Float {
        let c = min(max(t, 0.0), 1.0)
        let om = 1.0 - c
        let sCurve = -contrast * sinf(2.0 * Float.pi * c) / (2.0 * Float.pi)
        let toeCurve = toe * c * om * om
        let shoulderCurve = -shoulder * c * c * om
        let midCurve = midLift * 4.0 * c * om
        let pinCurve = -blackPin * c * om * expf(-c / 0.055)
        return min(max(c + sCurve + toeCurve + shoulderCurve + midCurve + pinCurve, 0.0), 1.0)
    }

    @inline(__always)
    private static func smoothstepRange(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Exact CIE L*a*b* (`L*` in `[0, 100]`, `a*/b*` in `[-128, 127]`) print-paper DNA transform
    /// shared between `ICC.applyLabLookDNA` and `PakonImageAutoGrade`.
    @inline(__always)
    public func applyLab(_ lab: (L: Float, a: Float, b: Float)) -> (L: Float, a: Float, b: Float) {
        let rawL = lab.L
        let rawA = lab.a
        let rawB = lab.b
        guard rawL.isFinite && rawA.isFinite && rawB.isFinite else { return lab }

        let t = min(max(rawL * 0.01, 0.0), 1.0)
        let tOut = applyToneL(t)
        let outL = min(max(tOut * 100.0, 0.0), 100.0)

        // Zoned dye-crossover masks that taper cleanly to zero at pure black and paper white.
        let blackSafe = Self.smoothstepRange(0.005, 0.06, t)
        let paperSafe = Self.smoothstepRange(0.995, 0.92, t)
        let shMask = Self.smoothstepRange(0.02, 0.16, t) * Self.smoothstepRange(0.54, 0.18, t)
        let midMask = Self.smoothstepRange(0.08, 0.34, t) * Self.smoothstepRange(0.92, 0.62, t)
        let hiMask = Self.smoothstepRange(0.46, 0.78, t) * Self.smoothstepRange(0.99, 0.88, t)

        let c = hypotf(rawA, rawB)
        let vibWeight = 1.0 / (1.0 + (c / 48.0) * (c / 48.0))
        let chromaEdge = blackSafe * paperSafe
        let scale = 1.0 + chromaScale * vibWeight * (0.35 + 0.65 * midMask) * chromaEdge

        var outA = rawA * scale
        var outB = rawB * scale

        // Subtle dye crossover shifts (preserving pure black and pure paper white).
        outA += (shA * shMask + midA * midMask + hiA * hiMask) * chromaEdge
        outB += (shB * shMask + midB * midMask + hiB * hiMask) * chromaEdge

        // Skin-hue refinement around ~50 degrees (cos 50 = 0.6427876, sin 50 = 0.7660444), Fitzpatrick I–VI.
        if c > 4.0 && rawA > 0.0 && rawB > 0.0 {
            let cosSkin = (rawA * 0.6427876 + rawB * 0.7660444) / c
            let skinW = Self.smoothstepRange(0.84, 0.97, cosSkin)
                * Self.smoothstepRange(15.0, 32.0, rawL)
                * Self.smoothstepRange(95.0, 78.0, rawL)
                * Self.smoothstepRange(4.0, 14.0, c)
                * Self.smoothstepRange(62.0, 38.0, c)
            if skinHueShiftRad != 0.0 && skinW > 0.0 {
                let theta = min(max(skinHueShiftRad, -0.15), 0.15) * skinW
                let cs = cosf(theta)
                let sn = sinf(theta)
                let rotA = outA * cs - outB * sn
                let rotB = outA * sn + outB * cs
                outA = rotA
                outB = rotB
            }
            outA += skinPeachA * skinW
            outB += skinPeachB * skinW
        }

        // Subtle green-yellow print-paper dye twist (e.g., Frontier golden-green foliage).
        if greenTwist != 0.0 && c > 4.0 && rawA < 0.0 && rawB > 0.0 {
            let gFrac = (-rawA / c) * (rawB / c) * 2.0
            let gW = min(max(gFrac, 0.0), 1.0) * midMask * Self.smoothstepRange(4.0, 18.0, c)
            outB += c * greenTwist * gW
            outA -= c * (greenTwist * 0.35) * gW
        }

        // Cyan-sky -> cobalt rotation in CIE L*a*b* quadrant III.
        if cyanSkyShift != 0.0 && rawA < -1.0 && rawB < -6.0 && c > 5.0 {
            let blueFrac = (-rawB) / c
            let cyanFrac = (-rawA) / c
            let wAngle = Self.smoothstepRange(0.25, 0.55, blueFrac) * Self.smoothstepRange(0.08, 0.45, cyanFrac)
            let wC = Self.smoothstepRange(5.0, 16.0, c)
            let wL = Self.smoothstepRange(18.0, 36.0, rawL) * Self.smoothstepRange(97.0, 84.0, rawL)
            let wSky = wAngle * wC * wL
            if wSky > 0.0 {
                let theta = cyanSkyShift * wSky
                let cs = cosf(theta)
                let sn = sinf(theta)
                let rotA = outA * cs - outB * sn
                let rotB = outA * sn + outB * cs
                // Gently recover RA-4 high-L sky shoulder chroma washout
                let skyChromaLift = 1.0 + 0.08 * wSky * Self.smoothstepRange(55.0, 82.0, rawL)
                outA = rotA * skyChromaLift
                outB = rotB * skyChromaLift
            }
        }

        // Red/crimson purity recovery (strictly gated away from Fitzpatrick I–VI skin at 45°–65°).
        if redPurityBoost != 0.0 && rawA > 14.0 && c > 18.0 {
            let ratio = rawB / rawA
            // Peak in [-8.5°..+33°], smoothly tapering to 0 by +43° (ratio 0.93) — zero overlap with 50° skin (ratio 1.19)!
            let wAngle = Self.smoothstepRange(-0.25, 0.05, ratio) * Self.smoothstepRange(0.93, 0.65, ratio)
            let wC = Self.smoothstepRange(18.0, 32.0, c)
            let wL = Self.smoothstepRange(12.0, 28.0, rawL) * Self.smoothstepRange(90.0, 72.0, rawL)
            let wRed = wAngle * wC * wL
            if wRed > 0.0 {
                outA *= (1.0 + redPurityBoost * wRed)
                outB *= (1.0 + redPurityBoost * 0.45 * wRed)
            }
        }

        // Pastel highlight chroma rolloff (softens bright skies, clouds, and overexposed highlights toward paper white).
        if highlightChromaRolloff > 0.0 {
            let hiChromaW = Self.smoothstepRange(72.0, 94.0, rawL)
            let rolloff = 1.0 - min(highlightChromaRolloff, 0.60) * hiChromaW
            outA *= rolloff
            outB *= rolloff
        }

        let clampedA = min(max(outA, -128.0), 127.0)
        let clampedB = min(max(outB, -128.0), 127.0)
        return (outL, clampedA, clampedB)
    }

    // Exact D50 XYZ <-> linear sRGB matrices matching `ICC.d50M` / `ICC.d50Inv`.
    private static let d50M: [[Double]] = [
        [3.1338561, -1.6168667, -0.4906146],
        [-0.9787684, 1.9161415, 0.0334540],
        [0.0719453, -0.2289914, 1.4052427],
    ]
    private static let d50MF: [[Float]] = d50M.map { $0.map { Float($0) } }
    private static let d50Inv: (
        Double, Double, Double,
        Double, Double, Double,
        Double, Double, Double
    ) = {
        let M = d50M
        let det = M[0][0] * (M[1][1] * M[2][2] - M[1][2] * M[2][1])
            - M[0][1] * (M[1][0] * M[2][2] - M[1][2] * M[2][0])
            + M[0][2] * (M[1][0] * M[2][1] - M[1][1] * M[2][0])
        func inv(_ r: Int, _ c: Int) -> Double {
            let (r1, r2) = ((r + 1) % 3, (r + 2) % 3)
            let (c1, c2) = ((c + 1) % 3, (c + 2) % 3)
            return (M[c1][r1] * M[c2][r2] - M[c1][r2] * M[c2][r1]) / det
        }
        return (
            inv(0, 0), inv(0, 1), inv(0, 2),
            inv(1, 0), inv(1, 1), inv(1, 2),
            inv(2, 0), inv(2, 1), inv(2, 2)
        )
    }()
    private static let labKF: Float = Float(3.0 * (6.0 / 29.0) * (6.0 / 29.0))
    private static let labThreshF: Float = Float(6.0 / 29.0)
    private static let labOffF: Float = Float(4.0 / 29.0)
    private static let xyzThreshD: Double = (6.0 / 29.0) * (6.0 / 29.0) * (6.0 / 29.0)
    private static let xyzDenomD: Double = 3.0 * (6.0 / 29.0) * (6.0 / 29.0)

    /// Applies the full `LabLookDNA` transform in linear sRGB space via D50 XYZ -> CIE L*a*b* -> D50 XYZ -> linear sRGB.
    @inline(__always)
    public func applyLinearSrgb(_ lin: SIMD3<Float>) -> SIMD3<Float> {
        guard lin.x.isFinite && lin.y.isFinite && lin.z.isFinite else {
            return SIMD3<Float>(
                lin.x.isFinite ? min(max(lin.x, 0.0), 1.0) : 0.0,
                lin.y.isFinite ? min(max(lin.y, 0.0), 1.0) : 0.0,
                lin.z.isFinite ? min(max(lin.z, 0.0), 1.0) : 0.0
            )
        }
        let l0 = Double(min(max(lin.x, 0.0), 1.0))
        let l1 = Double(min(max(lin.y, 0.0), 1.0))
        let l2 = Double(min(max(lin.z, 0.0), 1.0))

        let inv = Self.d50Inv
        let xIn = inv.0 * l0 + inv.1 * l1 + inv.2 * l2
        let yIn = inv.3 * l0 + inv.4 * l1 + inv.5 * l2
        let zIn = inv.6 * l0 + inv.7 * l1 + inv.8 * l2

        @inline(__always) func fFwd(_ t: Double) -> Double {
            t > Self.xyzThreshD ? cbrt(t) : t / Self.xyzDenomD + 4.0 / 29.0
        }
        let fxIn = fFwd(xIn / 0.9642)
        let fyIn = fFwd(yIn)
        let fzIn = fFwd(zIn / 0.8249)
        let rawL = Float(116.0 * fyIn - 16.0)
        let rawA = Float(500.0 * (fxIn - fyIn))
        let rawB = Float(200.0 * (fyIn - fzIn))

        let (outL, outA, outB) = applyLab((L: rawL, a: rawA, b: rawB))

        let fyOut = (outL + 16.0) * (1.0 / 116.0)
        let fxOut = fyOut + outA * (1.0 / 500.0)
        let fzOut = fyOut - outB * (1.0 / 200.0)
        @inline(__always) func fInv(_ t: Float) -> Float {
            t > Self.labThreshF ? (t * t * t) : Self.labKF * (t - Self.labOffF)
        }
        let xOut = 0.9642 * fInv(fxOut)
        let yOut = fInv(fyOut)
        let zOut = 0.8249 * fInv(fzOut)

        let m = Self.d50MF
        let rOut = m[0][0] * xOut + m[0][1] * yOut + m[0][2] * zOut
        let gOut = m[1][0] * xOut + m[1][1] * yOut + m[1][2] * zOut
        let bOut = m[2][0] * xOut + m[2][1] * yOut + m[2][2] * zOut
        return SIMD3<Float>(
            min(max(rOut, 0.0), 1.0),
            min(max(gOut, 0.0), 1.0),
            min(max(bOut, 0.0), 1.0)
        )
    }

    public static func preset(for kind: LabLookKind) -> LabLookDNA? {
        switch kind {
        case .none:
            return nil
        case .pakon:
            return LabLookDNA(
                contrast: -0.16, toe: 0.06, shoulder: 0.18, midLift: 0.018,
                shA: -0.1, shB: 0.0, midA: -0.1, midB: 0.4, hiA: 0.0, hiB: 0.4,
                chromaScale: 0.12, skinPeachA: 0.4, skinPeachB: 0.5, greenTwist: 0.0,
                cyanSkyShift: 0.22, redPurityBoost: 0.14, blackPin: 0.70
            )
        case .frontier:
            return LabLookDNA(
                contrast: 0.06, toe: -0.02, shoulder: 0.12, midLift: 0.000,
                shA: -0.7, shB: -0.8, midA: 0.5, midB: 1.8, hiA: 0.1, hiB: 0.5,
                chromaScale: 0.14, skinPeachA: 0.5, skinPeachB: 0.8, greenTwist: 0.06,
                cyanSkyShift: 0.20, redPurityBoost: 0.15,
                shadowChromaDenoise: 0.35
            )
        case .noritsu:
            return LabLookDNA(
                contrast: -0.18, toe: 0.14, shoulder: 0.14, midLift: 0.025,
                shA: 0.3, shB: 0.5, midA: 0.5, midB: 0.7, hiA: 0.2, hiB: 0.3,
                chromaScale: 0.06, skinPeachA: 1.1, skinPeachB: 0.9, greenTwist: -0.02,
                cyanSkyShift: 0.15, redPurityBoost: 0.08
            )
        case .nlp:
            return LabLookDNA(
                contrast: -0.28, toe: 0.18, shoulder: 0.36, midLift: 0.045,
                shA: 0.0, shB: 0.0, midA: -0.2, midB: 0.0, hiA: -0.2, hiB: -0.2,
                chromaScale: 0.08, skinPeachA: 0.3, skinPeachB: 0.4, greenTwist: 0.01,
                cyanSkyShift: 0.16, redPurityBoost: 0.10, blackPin: 1.38
            )
        case .carmencita:
            return LabLookDNA(
                contrast: -0.14, toe: 0.10, shoulder: 0.23, midLift: 0.022,
                shA: 0.1, shB: 1.1, midA: 0.4, midB: 2.4, hiA: 0.5, hiB: 1.6,
                chromaScale: 0.08, skinPeachA: 0.8, skinPeachB: 1.0, greenTwist: 0.01,
                cyanSkyShift: 0.14, redPurityBoost: 0.10,
                highlightChromaRolloff: 0.22,
                skinHueShiftRad: 0.045,
                blackPin: 0.45,
                shadowChromaDenoise: 0.45
            )
        case .ecn2Cinema:
            return LabLookDNA(
                contrast: -0.16, toe: 0.12, shoulder: 0.24, midLift: 0.010,
                shA: -2.4, shB: -3.0, midA: 0.1, midB: 0.3, hiA: 1.4, hiB: 2.4,
                chromaScale: -0.05, skinPeachA: 0.6, skinPeachB: 0.7, greenTwist: -0.04,
                cyanSkyShift: 0.0, redPurityBoost: 0.06
            )
        }
    }
}
