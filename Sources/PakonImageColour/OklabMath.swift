import Foundation
import PakonImageCore

/// Shared 16-bit sRGB <-> linear sRGB <-> Oklab color math and separable spatial filters
/// used by `FilmSharpness` and `LocalLaplacian`.
internal enum OklabMath {
    static let srgbToLinLut: [Float] = (0..<65536).map { i in
        let s = Float(i) / 65535.0
        return s <= 0.04045 ? s * (1.0 / 12.92) : powf((s + 0.055) * (1.0 / 1.055), 2.4)
    }

    @inline(__always)
    static func isValidRGB(_ img: ImageU16) -> Bool {
        guard img.channels == 3, img.rows > 0, img.cols > 0 else { return false }
        let (px, ov1) = img.rows.multipliedReportingOverflow(by: img.cols)
        let (n3, ov2) = px.multipliedReportingOverflow(by: 3)
        return !ov1 && !ov2 && img.data.count == n3
    }

    @inline(__always)
    static func linearToSrgb(_ lin: Float) -> Float {
        let v = min(max(lin, 0.0), 1.0)
        return v <= 0.0031308 ? 12.92 * v : 1.055 * powf(v, 1.0 / 2.4) - 0.055
    }

    @inline(__always)
    static func toU16Srgb(_ lin: Float) -> UInt16 {
        let s = linearToSrgb(lin)
        return UInt16(min(max(s * 65535.0 + 0.5, 0.0), 65535.0))
    }

    @inline(__always)
    static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let denom = edge1 - edge0
        guard abs(denom) > 1e-12 else { return x >= edge1 ? 1.0 : 0.0 }
        let t = min(max((x - edge0) / denom, 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    @inline(__always)
    static func linearSrgbToOklab(_ r: Float, _ g: Float, _ b: Float) -> (L: Float, a: Float, b: Float) {
        let l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b
        let m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b
        let s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b

        let l_ = cbrtf(max(l, 0.0))
        let m_ = cbrtf(max(m, 0.0))
        let s_ = cbrtf(max(s, 0.0))

        let L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_
        let a = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_
        let bv = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_
        return (L, a, bv)
    }

    @inline(__always)
    private static func evalOklabLinear(_ Lc: Float, _ a: Float, _ b: Float) -> (r: Float, g: Float, b: Float, minLms: Float) {
        let l_ = Lc + 0.3963377774 * a + 0.2158037573 * b
        let m_ = Lc - 0.1055613458 * a - 0.0638541728 * b
        let s_ = Lc - 0.0894841775 * a - 1.2914855480 * b

        let l = l_ * l_ * l_
        let m = m_ * m_ * m_
        let s = s_ * s_ * s_

        let r = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let bl = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return (r, g, bl, min(l_, min(m_, s_)))
    }

    /// Gamut-safe Oklab `(L, a, b)` -> linear sRGB in `[0, 1]^3`, preserving exact Oklab hue
    /// and lightness by scaling chroma `(a, b) -> t * (a, b)` before cubing `(l_, m_, s_)`.
    @inline(__always)
    static func oklabToLinearSrgbGamutSafe(_ L: Float, _ a: Float, _ b: Float) -> (Float, Float, Float) {
        let Lc = min(max(L, 0.0), 1.0)
        if Lc <= 0.0 { return (0.0, 0.0, 0.0) }
        if Lc >= 1.0 { return (1.0, 1.0, 1.0) }

        let full = evalOklabLinear(Lc, a, b)
        if full.minLms >= 0.0
            && full.r >= 0.0 && full.r <= 1.0
            && full.g >= 0.0 && full.g <= 1.0
            && full.b >= 0.0 && full.b <= 1.0 {
            return (full.r, full.g, full.b)
        }

        let dl = +0.3963377774 * a + 0.2158037573 * b
        let dm = -0.1055613458 * a - 0.0638541728 * b
        let ds = -0.0894841775 * a - 1.2914855480 * b
        var hi: Float = 1.0
        if dl < 0.0 { hi = min(hi, -Lc / dl) }
        if dm < 0.0 { hi = min(hi, -Lc / dm) }
        if ds < 0.0 { hi = min(hi, -Lc / ds) }
        hi = min(max(hi, 0.0), 1.0)

        var lo: Float = 0.0
        var bestR = Lc * Lc * Lc
        var bestG = bestR
        var bestB = bestR
        for _ in 0..<10 {
            let mid = 0.5 * (lo + hi)
            let c = evalOklabLinear(Lc, a * mid, b * mid)
            if c.minLms >= 0.0
                && c.r >= 0.0 && c.r <= 1.0
                && c.g >= 0.0 && c.g <= 1.0
                && c.b >= 0.0 && c.b <= 1.0 {
                lo = mid
                bestR = c.r
                bestG = c.g
                bestB = c.b
            } else {
                hi = mid
            }
        }
        return (
            min(max(bestR, 0.0), 1.0),
            min(max(bestG, 0.0), 1.0),
            min(max(bestB, 0.0), 1.0)
        )
    }

    static func extractOklabPlanes(_ img: ImageU16) -> (L: [Float], a: [Float], b: [Float]) {
        guard isValidRGB(img) else { return ([], [], []) }
        let h = img.rows, w = img.cols
        let count = h * w
        var lp = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var ap = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var bp = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }

        srgbToLinLut.withUnsafeBufferPointer { lutBuf in
            img.data.withUnsafeBufferPointer { srcBuf in
                lp.withUnsafeMutableBufferPointer { lBuf in
                    ap.withUnsafeMutableBufferPointer { aBuf in
                        bp.withUnsafeMutableBufferPointer { bBuf in
                            guard let lut = lutBuf.baseAddress,
                                  let src = srcBuf.baseAddress,
                                  let lPtr = lBuf.baseAddress,
                                  let aPtr = aBuf.baseAddress,
                                  let bPtr = bBuf.baseAddress else { return }
                            parallelRows(h) { y in
                                let rowBase = y * w
                                for x in 0..<w {
                                    let idx = rowBase + x
                                    let p = idx * 3
                                    let lab = linearSrgbToOklab(
                                        lut[Int(src[p])],
                                        lut[Int(src[p + 1])],
                                        lut[Int(src[p + 2])]
                                    )
                                    lPtr[idx] = lab.L
                                    aPtr[idx] = lab.a
                                    bPtr[idx] = lab.b
                                }
                            }
                        }
                    }
                }
            }
        }
        return (lp, ap, bp)
    }

    static func writeOklabPlanes(_ img: inout ImageU16, L: [Float], a: [Float], b: [Float]) {
        guard isValidRGB(img) else { return }
        let h = img.rows, w = img.cols
        guard L.count == h * w, a.count == h * w, b.count == h * w else { return }
        L.withUnsafeBufferPointer { lBuf in
            a.withUnsafeBufferPointer { aBuf in
                b.withUnsafeBufferPointer { bBuf in
                    img.data.withUnsafeMutableBufferPointer { dstBuf in
                        guard let lPtr = lBuf.baseAddress,
                              let aPtr = aBuf.baseAddress,
                              let bPtr = bBuf.baseAddress,
                              let dst = dstBuf.baseAddress else { return }
                        parallelRows(h) { y in
                            let rowBase = y * w
                            for x in 0..<w {
                                let idx = rowBase + x
                                let rgb = oklabToLinearSrgbGamutSafe(lPtr[idx], aPtr[idx], bPtr[idx])
                                let p = idx * 3
                                dst[p] = toU16Srgb(rgb.0)
                                dst[p + 1] = toU16Srgb(rgb.1)
                                dst[p + 2] = toU16Srgb(rgb.2)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Separable Gaussian blur with edge-clamped boundary handling.
    static func separableGaussian(_ src: [Float], width w: Int, height h: Int, sigma: Float) -> [Float] {
        guard w > 0, h > 0, src.count == w * h, sigma > 1e-4 else { return src }
        let radius = max(1, Int(ceilf(3.0 * sigma)))
        var kernel = [Float](repeating: 0, count: 2 * radius + 1)
        let invTwoSigma2 = 1.0 / (2.0 * sigma * sigma)
        var sum: Float = 0.0
        for k in -radius...radius {
            let v = expf(-Float(k * k) * invTwoSigma2)
            kernel[k + radius] = v
            sum += v
        }
        let invSum = 1.0 / sum
        for i in 0..<kernel.count { kernel[i] *= invSum }

        let count = w * h
        var tmp = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var dst = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }

        src.withUnsafeBufferPointer { sBuf in
            tmp.withUnsafeMutableBufferPointer { tBuf in
                kernel.withUnsafeBufferPointer { kBuf in
                    guard let sp = sBuf.baseAddress, let tp = tBuf.baseAddress, let kp = kBuf.baseAddress else { return }
                    let maxX = w - 1
                    parallelRows(h) { y in
                        let rowBase = y * w
                        for x in 0..<w {
                            var acc: Float = 0.0
                            for d in -radius...radius {
                                let sx = min(max(x + d, 0), maxX)
                                acc += sp[rowBase + sx] * kp[d + radius]
                            }
                            tp[rowBase + x] = acc
                        }
                    }
                }
            }
        }

        tmp.withUnsafeBufferPointer { tBuf in
            dst.withUnsafeMutableBufferPointer { dBuf in
                kernel.withUnsafeBufferPointer { kBuf in
                    guard let tp = tBuf.baseAddress, let dp = dBuf.baseAddress, let kp = kBuf.baseAddress else { return }
                    let maxY = h - 1
                    parallelRows(h) { y in
                        let rowBase = y * w
                        for x in 0..<w {
                            var acc: Float = 0.0
                            for d in -radius...radius {
                                let sy = min(max(y + d, 0), maxY)
                                acc += tp[sy * w + x] * kp[d + radius]
                            }
                            dp[rowBase + x] = acc
                        }
                    }
                }
            }
        }
        return dst
    }

    /// Separable 3x3 binomial `[0.25, 0.5, 0.25]` blur with edge clamping.
    static func blur3x3Binomial(_ src: [Float], width w: Int, height h: Int) -> [Float] {
        guard w > 0, h > 0, src.count == w * h else { return src }
        let count = w * h
        var dst = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        src.withUnsafeBufferPointer { sBuf in
            dst.withUnsafeMutableBufferPointer { dBuf in
                guard let sp = sBuf.baseAddress, let dp = dBuf.baseAddress else { return }
                let maxY = h - 1
                let maxX = w - 1
                parallelRows(h) { y in
                    let uRow = max(0, y - 1) * w
                    let cRow = y * w
                    let dRow = min(maxY, y + 1) * w
                    @inline(__always) func vb(_ x: Int) -> Float {
                        0.25 * sp[uRow + x] + 0.5 * sp[cRow + x] + 0.25 * sp[dRow + x]
                    }
                    var prev = vb(0)
                    var cur = prev
                    for x in 0..<w {
                        let next = (x < maxX) ? vb(x + 1) : cur
                        dp[cRow + x] = 0.25 * prev + 0.5 * cur + 0.25 * next
                        prev = cur
                        cur = next
                    }
                }
            }
        }
        return dst
    }
}
