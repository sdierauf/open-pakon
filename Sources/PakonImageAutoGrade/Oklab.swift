import Foundation
import Accelerate
import simd
import PakonImageCore

/// Perceptual color in Björn Ottosson's Oklab space (`L` in `[0, 1]`, `a`/`b` roughly `[-0.4, 0.4]`).
public struct OklabColor: Equatable, Hashable, Sendable {
    public var L: Float
    public var a: Float
    public var b: Float

    @inline(__always)
    public init(L: Float, a: Float, b: Float) {
        self.L = L
        self.a = a
        self.b = b
    }

    @inline(__always)
    public var chroma: Float {
        hypotf(a, b)
    }

    /// Hue angle in radians in `[-pi, pi]`.
    @inline(__always)
    public var hueRadians: Float {
        atan2f(b, a)
    }

    /// Hue angle in degrees in `[0, 360)`.
    @inline(__always)
    public var hueDegrees: Float {
        let deg = atan2f(b, a) * (180.0 / .pi)
        return deg < 0 ? deg + 360.0 : deg
    }

    @inline(__always)
    public var lch: OklchColor {
        OklchColor(L: L, C: hypotf(a, b), h: atan2f(b, a))
    }
}

/// Cylindrical perceptual color in Oklch (`L` in `[0, 1]`, `C >= 0`, `h` in radians).
public struct OklchColor: Equatable, Hashable, Sendable {
    public var L: Float
    public var C: Float
    public var h: Float

    @inline(__always)
    public init(L: Float, C: Float, h: Float) {
        self.L = L
        self.C = C
        self.h = h
    }

    @inline(__always)
    public var oklab: OklabColor {
        OklabColor(L: L, a: C * cosf(h), b: C * sinf(h))
    }
}

/// Fast, inlined & vectorized color math in linear sRGB, Oklab, and Oklch,
/// plus exact zone-adjustment weights matching `Colour.applyZoneAdjust`.
public enum Oklab {
    /// Approximate pseudo-RPD codes per linear stop for modeling `Adjust` on rendered sRGB frames.
    /// Derived from C-41 print density slope (`3500 * log10(2) / 4 ≈ 263` × C-41 film gamma `~0.59` ≈ `155` RPD/stop),
    /// matching `AutoGrade`'s empirically calibrated slider gains (`~1100` WB / `~1045` density) and
    /// `Colour.applyZoneAdjust` RPD zone thresholds (`750...2300`).
    public static let rpdPerStop: Float = 155.0
    /// Linear sRGB value anchored at `Colour.contrastPivot` (1550 RPD ≈ middle grey sRGB ~119/255).
    public static let pivotLinear: Float = 0.184
    /// Typical human skin hue angle in Oklab (degrees).
    public static let preferredSkinHueDegrees: Float = 50.0
    /// Typical human skin hue angle in Oklab (radians).
    public static let preferredSkinHueRadians: Float = 50.0 * (.pi / 180.0)

    /// Precomputed 8-bit sRGB -> linear sRGB LUT for fast bulk sampling.
    public static let srgbU8ToLinearLUT: [Float] = (0..<256).map { i in
        srgbToLinear(Float(i) / 255.0)
    }

    // MARK: - sRGB <-> Linear sRGB

    @inline(__always)
    public static func srgbToLinear(_ c: Float) -> Float {
        let x = max(c, 0.0)
        if x <= 0.04045 {
            return x * (1.0 / 12.92)
        }
        return powf((x + 0.055) * (1.0 / 1.055), 2.4)
    }

    @inline(__always)
    public static func srgbToLinear(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(srgbToLinear(rgb.x), srgbToLinear(rgb.y), srgbToLinear(rgb.z))
    }

    @inline(__always)
    public static func srgbToLinear(_ rgb: (Float, Float, Float)) -> (Float, Float, Float) {
        (srgbToLinear(rgb.0), srgbToLinear(rgb.1), srgbToLinear(rgb.2))
    }

    @inline(__always)
    public static func linearToSrgb(_ c: Float) -> Float {
        let x = min(max(c, 0.0), 1.0)
        if x <= 0.0031308 {
            return x * 12.92
        }
        return 1.055 * powf(x, 1.0 / 2.4) - 0.055
    }

    @inline(__always)
    public static func linearToSrgb(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3<Float>(linearToSrgb(rgb.x), linearToSrgb(rgb.y), linearToSrgb(rgb.z))
    }

    @inline(__always)
    public static func linearToSrgb(_ rgb: (Float, Float, Float)) -> (Float, Float, Float) {
        (linearToSrgb(rgb.0), linearToSrgb(rgb.1), linearToSrgb(rgb.2))
    }

    // MARK: - Linear sRGB <-> Oklab <-> Oklch

    @inline(__always)
    public static func linearToOklab(_ rgb: SIMD3<Float>) -> OklabColor {
        let l = 0.4122214708 * rgb.x + 0.5363325363 * rgb.y + 0.0514459929 * rgb.z
        let m = 0.2119034982 * rgb.x + 0.6806995451 * rgb.y + 0.1073969566 * rgb.z
        let s = 0.0883024619 * rgb.x + 0.2817188376 * rgb.y + 0.6299787005 * rgb.z

        let l_ = cbrtf(l)
        let m_ = cbrtf(m)
        let s_ = cbrtf(s)

        return OklabColor(
            L: 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
            a: 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
            b: 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        )
    }

    @inline(__always)
    public static func oklabToLinear(_ lab: OklabColor) -> SIMD3<Float> {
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
    public static func srgbToOklab(_ rgb: SIMD3<Float>) -> OklabColor {
        linearToOklab(srgbToLinear(rgb))
    }

    @inline(__always)
    public static func oklabToSrgb(_ lab: OklabColor, softGamut: Bool = false) -> SIMD3<Float> {
        let lin = oklabToLinear(softGamut ? softGamutClipOklab(lab) : lab)
        return linearToSrgb(lin)
    }

    @inline(__always)
    public static func oklabToOklch(_ lab: OklabColor) -> OklchColor {
        lab.lch
    }

    @inline(__always)
    public static func oklchToOklab(_ lch: OklchColor) -> OklabColor {
        lch.oklab
    }

    @inline(__always)
    public static func srgbToOklch(_ rgb: SIMD3<Float>) -> OklchColor {
        srgbToOklab(rgb).lch
    }

    @inline(__always)
    public static func oklchToSrgb(_ lch: OklchColor, softGamut: Bool = false) -> SIMD3<Float> {
        oklabToSrgb(lch.oklab, softGamut: softGamut)
    }

    /// Vectorized batch conversion from linear sRGB to Oklab using Accelerate `vvcbrtf`.
    public static func batchLinearToOklab(_ pixels: [SIMD3<Float>]) -> [OklabColor] {
        let n = pixels.count
        guard n > 0 else { return [] }
        if n < 64 {
            return pixels.map(linearToOklab)
        }
        var lArr = [Float](unsafeUninitializedCapacity: n) { _, count in count = n }
        var mArr = [Float](unsafeUninitializedCapacity: n) { _, count in count = n }
        var sArr = [Float](unsafeUninitializedCapacity: n) { _, count in count = n }
        for i in 0..<n {
            let p = pixels[i]
            lArr[i] = 0.4122214708 * p.x + 0.5363325363 * p.y + 0.0514459929 * p.z
            mArr[i] = 0.2119034982 * p.x + 0.6806995451 * p.y + 0.1073969566 * p.z
            sArr[i] = 0.0883024619 * p.x + 0.2817188376 * p.y + 0.6299787005 * p.z
        }
        var count32 = Int32(n)
        var lC = [Float](unsafeUninitializedCapacity: n) { _, count in count = n }
        var mC = [Float](unsafeUninitializedCapacity: n) { _, count in count = n }
        var sC = [Float](unsafeUninitializedCapacity: n) { _, count in count = n }
        vvcbrtf(&lC, lArr, &count32)
        vvcbrtf(&mC, mArr, &count32)
        vvcbrtf(&sC, sArr, &count32)
        var out = [OklabColor]()
        out.reserveCapacity(n)
        for i in 0..<n {
            let l_ = lC[i], m_ = mC[i], s_ = sC[i]
            out.append(OklabColor(
                L: 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_,
                a: 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_,
                b: 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
            ))
        }
        return out
    }

    /// Vectorized batch conversion from sRGB `[0, 1]` to Oklab.
    public static func batchSrgbToOklab(_ pixels: [SIMD3<Float>]) -> [OklabColor] {
        batchLinearToOklab(pixels.map(srgbToLinear))
    }

    // MARK: - Delta-E OK & Angle Helpers

    /// Euclidean Delta-E in native Oklab units (`0.0` identical, `~0.02` ≈ 1 JND).
    @inline(__always)
    public static func deltaE(_ lhs: OklabColor, _ rhs: OklabColor) -> Float {
        let dL = lhs.L - rhs.L
        let da = lhs.a - rhs.a
        let db = lhs.b - rhs.b
        return sqrtf(dL * dL + da * da + db * db)
    }

    @inline(__always)
    public static func deltaESq(_ lhs: OklabColor, _ rhs: OklabColor) -> Float {
        let dL = lhs.L - rhs.L
        let da = lhs.a - rhs.a
        let db = lhs.b - rhs.b
        return dL * dL + da * da + db * db
    }

    /// Perceptual Delta-E scaled by 100 (`~2.0` ≈ 1 JND, roughly comparable to CIE ΔE76).
    @inline(__always)
    public static func deltaE100(_ lhs: OklabColor, _ rhs: OklabColor) -> Float {
        deltaE(lhs, rhs) * 100.0
    }

    /// Signed shortest angular difference `a - b` in radians `[-pi, pi]`.
    @inline(__always)
    public static func hueAngleDiffRadians(_ a: Float, _ b: Float) -> Float {
        var d = a - b
        while d > .pi { d -= 2.0 * .pi }
        while d < -.pi { d += 2.0 * .pi }
        return d
    }

    // MARK: - Soft Gamut Mapping

    @inline(__always)
    public static func isInSrgbGamut(_ linear: SIMD3<Float>, epsilon: Float = 1e-4) -> Bool {
        linear.x >= -epsilon && linear.x <= 1.0 + epsilon
            && linear.y >= -epsilon && linear.y <= 1.0 + epsilon
            && linear.z >= -epsilon && linear.z <= 1.0 + epsilon
    }

    /// Soft-shoulder roll-off in linear RGB keeping highlights natural before hard clamping.
    @inline(__always)
    public static func softShoulder(_ x: Float, knee: Float = 0.90) -> Float {
        if x <= 0.0 { return 0.0 }
        if x <= knee { return x }
        let span = 1.0 - knee
        let excess = x - knee
        return knee + span * (excess / (excess + span))
    }

    /// Soft gamut maps an Oklab color into the sRGB gamut by preserving `L` (clamped `[0, 1]`)
    /// and binary-searching the maximum in-gamut chroma scale along the ray toward neutral grey.
    public static func softGamutClipOklab(_ lab: OklabColor) -> OklabColor {
        let clampedL = min(max(lab.L, 0.0), 1.0)
        let candidate = OklabColor(L: clampedL, a: lab.a, b: lab.b)
        if isInSrgbGamut(oklabToLinear(candidate), epsilon: 0.0) {
            return candidate
        }
        var lo: Float = 0.0
        var hi: Float = 1.0
        for _ in 0..<10 {
            let mid = 0.5 * (lo + hi)
            let test = OklabColor(L: clampedL, a: lab.a * mid, b: lab.b * mid)
            if isInSrgbGamut(oklabToLinear(test), epsilon: 0.0) {
                lo = mid
            } else {
                hi = mid
            }
        }
        return OklabColor(L: clampedL, a: lab.a * lo, b: lab.b * lo)
    }

    /// Soft gamut maps linear RGB via Oklab chroma preservation when out-of-gamut.
    @inline(__always)
    public static func softGamutMapLinear(_ linear: SIMD3<Float>) -> SIMD3<Float> {
        if isInSrgbGamut(linear, epsilon: 0.0) {
            return linear
        }
        let lab = linearToOklab(SIMD3<Float>(
            softShoulder(linear.x, knee: 0.92),
            softShoulder(linear.y, knee: 0.92),
            softShoulder(linear.z, knee: 0.92)
        ))
        let clipped = oklabToLinear(softGamutClipOklab(lab))
        return SIMD3<Float>(
            min(max(clipped.x, 0.0), 1.0),
            min(max(clipped.y, 0.0), 1.0),
            min(max(clipped.z, 0.0), 1.0)
        )
    }

    // MARK: - Exact Zone Weights & RPD Transform Matching `Colour.applyZoneAdjust`

    @inline(__always)
    public static func smoothstep01(_ edge0: Float, _ invSpan: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) * invSpan, 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    @inline(__always)
    public static func smoothstepRange(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Exact zone weights matching `Colour.applyZoneAdjust` in `PakonImageColour/Colour.swift`
    /// (including two-stage negative lights/whites shoulders, `whites`/`blacks`, and toe protection).
    public struct ZoneWeights: Equatable, Sendable {
        public var lights: Float
        public var darks: Float
        public var whites: Float
        public var blacks: Float
        public var highlightColor: Float
        public var shadowColor: Float
    }

    @inline(__always)
    public static func zoneWeights(
        n: Float,
        lightsPositive: Bool = true,
        whitesPositive: Bool = true
    ) -> ZoneWeights {
        let wHi = lightsPositive
            ? smoothstep01(1350.0, 1.0 / 900.0, n)
            : (0.40 * smoothstep01(1300.0, 1.0 / 900.0, n) + 0.60 * smoothstep01(1850.0, 1.0 / 1500.0, n))
        let wSh = 1.0 - smoothstep01(850.0, 1.0 / 900.0, n)
        let wWht = whitesPositive
            ? smoothstep01(1600.0, 1.0 / 700.0, n)
            : (0.35 * smoothstep01(1600.0, 1.0 / 750.0, n) + 0.65 * smoothstep01(2000.0, 1.0 / 1300.0, n))
        let wBlk = 1.0 - smoothstep01(750.0, 1.0 / 650.0, n)
        let wHiColBase = smoothstep01(1350.0, 1.0 / 900.0, n)
        let wHiCol = wHiColBase * (1.0 - 0.5 * smoothstep01(2350.0, 1.0 / 750.0, n))
        let wShCol = wSh * smoothstep01(450.0, 1.0 / 450.0, n)
        return ZoneWeights(
            lights: wHi,
            darks: wSh,
            whites: wWht,
            blacks: wBlk,
            highlightColor: wHiCol,
            shadowColor: wShCol
        )
    }

    @inline(__always)
    private static func softHighlightStep(_ base: Float, _ delta: Float) -> Float {
        guard delta > 0.0 else { return delta }
        let knee: Float = 3200.0
        let ceilVal: Float = 4095.0
        if base + delta <= knee { return delta }
        let linearRoom = max(knee - base, 0.0)
        let dLin = min(delta, linearRoom)
        let dOver = delta - dLin
        let remH = max(ceilVal - (base + dLin), 0.0)
        let dSoft = (dOver > 0.0 && remH > 0.0) ? (remH * dOver) / (remH + dOver) : 0.0
        return dLin + dSoft
    }

    /// Exact parity implementation of `Colour.applyZoneAdjust` for use inside `PakonImageAutoGrade`.
    @inline(__always)
    public static func applyZoneAdjustRPD(_ v: (Float, Float, Float), zone: ZoneAdjust) -> (Float, Float, Float) {
        if !zone.isActive { return v }
        var o0 = v.0, o1 = v.1, o2 = v.2
        if zone.lights != 0 || zone.darks != 0 {
            let n = (o0 + o1 + o2) * (1.0 / 3.0)
            let wHi = zone.lights >= 0
                ? smoothstep01(1350.0, 1.0 / 900.0, n)
                : (0.40 * smoothstep01(1300.0, 1.0 / 900.0, n) + 0.60 * smoothstep01(1850.0, 1.0 / 1500.0, n))
            let wSh = 1.0 - smoothstep01(850.0, 1.0 / 900.0, n)
            let dn = zone.lights * wHi + zone.darks * wSh
            let step: Float = dn > 0.0 ? softHighlightStep(max(o0, max(o1, o2)), dn) : dn
            o0 = min(max(o0 + step, 0.0), 4095.0)
            o1 = min(max(o1 + step, 0.0), 4095.0)
            o2 = min(max(o2 + step, 0.0), 4095.0)
        }
        if zone.whites != 0 || zone.blacks != 0 {
            let nW = (o0 + o1 + o2) * (1.0 / 3.0)
            let wWht = zone.whites >= 0
                ? smoothstep01(1600.0, 1.0 / 700.0, nW)
                : (0.35 * smoothstep01(1600.0, 1.0 / 750.0, nW) + 0.65 * smoothstep01(2000.0, 1.0 / 1300.0, nW))
            let wBlk = 1.0 - smoothstep01(750.0, 1.0 / 650.0, nW)
            let dnW = zone.whites * wWht + zone.blacks * wBlk
            let stepW: Float = dnW > 0.0 ? softHighlightStep(max(o0, max(o1, o2)), dnW) : dnW
            o0 = min(max(o0 + stepW, 0.0), 4095.0)
            o1 = min(max(o1 + stepW, 0.0), 4095.0)
            o2 = min(max(o2 + stepW, 0.0), 4095.0)
        }
        if zone.hasColor {
            let n2 = (o0 + o1 + o2) * (1.0 / 3.0)
            let wHi = smoothstep01(1350.0, 1.0 / 900.0, n2)
            let wSh = 1.0 - smoothstep01(850.0, 1.0 / 900.0, n2)
            let wHiCol = wHi * (1.0 - 0.5 * smoothstep01(2350.0, 1.0 / 750.0, n2))
            let wShCol = wSh * smoothstep01(450.0, 1.0 / 450.0, n2)
            let d0 = zone.hi0 * wHiCol + zone.sh0 * wShCol
            let d1 = zone.hi1 * wHiCol + zone.sh1 * wShCol
            let d2 = zone.hi2 * wHiCol + zone.sh2 * wShCol
            var s: Float = 1.0
            if d0 > 1e-6 && o0 + d0 > 3200.0 { s = min(s, softHighlightStep(o0, d0) / d0) }
            if d1 > 1e-6 && o1 + d1 > 3200.0 { s = min(s, softHighlightStep(o1, d1) / d1) }
            if d2 > 1e-6 && o2 + d2 > 3200.0 { s = min(s, softHighlightStep(o2, d2) / d2) }
            o0 = min(max(o0 + d0 * s, 0.0), 4095.0)
            o1 = min(max(o1 + d1 * s, 0.0), 4095.0)
            o2 = min(max(o2 + d2 * s, 0.0), 4095.0)
        }
        return (o0, o1, o2)
    }

    /// Exact parity implementation of `Colour.rpdUser` (contrast -> offsets -> `applyZoneAdjustRPD`).
    @inline(__always)
    public static func applyRpdUser(
        _ v: (Float, Float, Float),
        contrastSlope: Float,
        offsets: (Float, Float, Float),
        zone: ZoneAdjust
    ) -> (Float, Float, Float) {
        let pivot = Colour.contrastPivot
        var o0 = v.0, o1 = v.1, o2 = v.2
        if contrastSlope != 0 {
            let ck = contrastSlope * 0.001
            o0 = min(max((o0 - pivot) * ck + pivot, 0.0), 4095.0)
            o1 = min(max((o1 - pivot) * ck + pivot, 0.0), 4095.0)
            o2 = min(max((o2 - pivot) * ck + pivot, 0.0), 4095.0)
        }
        o0 = min(max(o0 + offsets.0, 0.0), 4095.0)
        o1 = min(max(o1 + offsets.1, 0.0), 4095.0)
        o2 = min(max(o2 + offsets.2, 0.0), 4095.0)
        return zone.isActive ? applyZoneAdjustRPD((o0, o1, o2), zone: zone) : (o0, o1, o2)
    }

    /// Maps linear sRGB `[0, 1]` to approximate Pakon RPD `[0, 4095]`.
    @inline(__always)
    public static func linearToPseudoRPD(_ c: Float) -> Float {
        if c <= 1e-6 { return 0.0 }
        let rpd = Colour.contrastPivot + log2f(c / pivotLinear) * rpdPerStop
        return min(max(rpd, 0.0), 4095.0)
    }

    @inline(__always)
    public static func linearToPseudoRPD(_ rgb: SIMD3<Float>) -> (Float, Float, Float) {
        (linearToPseudoRPD(rgb.x), linearToPseudoRPD(rgb.y), linearToPseudoRPD(rgb.z))
    }

    // MARK: - Memory-Color Locus Weights & Saturation Prediction

    /// Smooth skin-locus probability weight `[0, 1]` in Oklab (`hue ≈ 50°`, moderate chroma, mid-light L).
    @inline(__always)
    public static func skinLocusWeight(_ lab: OklabColor) -> Float {
        guard lab.a > 0.008 && lab.b > 0.008 else { return 0.0 }
        let c = hypotf(lab.a, lab.b)
        guard c > 0.018 && c < 0.24 else { return 0.0 }
        let cosSim = (lab.a * 0.6427876 + lab.b * 0.7660444) / c
        let wHue = smoothstepRange(0.91, 0.98, cosSim)
        let wC = smoothstepRange(0.018, 0.045, c) * (1.0 - smoothstepRange(0.16, 0.24, c))
        let wL = smoothstepRange(0.18, 0.34, lab.L) * (1.0 - smoothstepRange(0.88, 0.96, lab.L))
        return wHue * wC * wL
    }

    /// Smooth blue/cyan sky-locus probability weight `[0, 1]` in Oklab.
    @inline(__always)
    public static func skyLocusWeight(_ lab: OklabColor) -> Float {
        let c = hypotf(lab.a, lab.b)
        guard lab.b < -0.020 && lab.L >= 0.35 && c > 0.030 else { return 0.0 }
        let deg = lab.hueDegrees
        // Oklab blue-cyan sky lies roughly in [205°, 275°]
        let dMid = abs(deg - 242.0)
        let wHue = 1.0 - smoothstepRange(18.0, 42.0, dMid)
        let wL = smoothstepRange(0.35, 0.56, lab.L)
        let wC = smoothstepRange(0.030, 0.065, c)
        return wHue * wL * wC
    }

    /// Predicts `ICC.applyLabColorPunch` in Oklab coordinates (neutral protection, highlight roll-off,
    /// skin protection, and RA-4 subtractive dye-density darkening).
    @inline(__always)
    public static func applyVibrancePunch(_ lab: OklabColor, saturation rawSat: Int32, externalSkinWeight: Float = 0.0) -> OklabColor {
        let s = min(max(rawSat, -5), 5)
        guard s != 0 else { return lab }
        let c = hypotf(lab.a, lab.b)
        guard c > 0.002 else { return lab }

        var L = lab.L
        var a = lab.a
        var b = lab.b

        if s > 0 {
            let step = Float(s)
            let neutralGate = 0.12 + 0.88 * smoothstepRange(0.012, 0.045, c)
            let hiRoll = 1.0 - smoothstepRange(0.76, 0.94, L) * (1.0 - smoothstepRange(0.035, 0.105, c))
            let vibWeight = 1.0 / (1.0 + (c / 0.16) * (c / 0.16))
            let boost = step * (0.105 + 0.085 * vibWeight) * neutralGate * hiRoll

            let skinW = max(skinLocusWeight(lab), min(max(externalSkinWeight, 0.0), 1.0))
            let aNew = a * (1.0 + boost * (1.0 - 0.32 * skinW))
            let bNew = b * (1.0 + boost * (1.0 - 0.14 * skinW))
            let dC = max(0.0, hypotf(aNew, bNew) - c)
            let lMask = smoothstepRange(0.22, 0.56, L) * (1.0 - smoothstepRange(0.72, 0.97, L))
            L = min(max(L - dC * 0.24 * lMask, 0.0), 1.0)
            a = aNew
            b = bNew
        } else {
            let scale = max(0.0, 1.0 + Float(s) * 0.16)
            a *= scale
            b *= scale
        }
        return OklabColor(L: L, a: a, b: b)
    }
}
