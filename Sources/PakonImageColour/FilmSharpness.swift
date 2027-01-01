import Foundation
import PakonImageCore
import PakonImageMetal

/// Balanced film-grain-preserving sharpening for 16-bit sRGB Pakon scans:
/// 1. Damped, contrast-masked Richardson-Lucy deconvolution in linear Rec.709 luminance
///    with a 5x5 step-edge anti-halo guard (recovers optical MTF & crisp shadow detail
///    without ringing).
/// 2. Edge-masked 3x3 Oklab dye-cloud chroma sharpening (restores authentic C-41 cyan/magenta/yellow
///    dye-cloud texture away from luma/chroma step edges and deep shadow noise, skipped on B&W).
///
/// CPU and Metal GPU paths mirror each other closely.
package enum FilmSharpness {
    package struct Params: Equatable, Sendable {
        package var sigma: Float
        package var iterations: Int
        package var damping: Float
        package var contrastThreshold: Float
        package var maxPerceptualOvershoot: Float
        package var chromaAmount: Float
        package var maxChromaOvershoot: Float

        package static let balancedDefault = Params(
            sigma: 0.65,
            iterations: 3,
            damping: 0.72,
            contrastThreshold: 0.004,
            maxPerceptualOvershoot: 0.015,
            chromaAmount: 0.50,
            maxChromaOvershoot: 0.014
        )

        package init(
            sigma: Float = 0.65,
            iterations: Int = 3,
            damping: Float = 0.72,
            contrastThreshold: Float = 0.004,
            maxPerceptualOvershoot: Float = 0.015,
            chromaAmount: Float = 0.50,
            maxChromaOvershoot: Float = 0.014
        ) {
            self.sigma = sigma
            self.iterations = iterations
            self.damping = damping
            self.contrastThreshold = contrastThreshold
            self.maxPerceptualOvershoot = maxPerceptualOvershoot
            self.chromaAmount = chromaAmount
            self.maxChromaOvershoot = maxChromaOvershoot
        }
    }

    /// Returns ISO-adapted `(contrastThreshold, chromaScale)` for high-speed film grain protection.
    /// - `iso == nil` or `iso <= 400`: exact Method F defaults (`0.004`, `1.0`).
    /// - `iso == 800`: `contrastThreshold = 0.018`, `chromaScale = 0.35` (suppresses flat-sky grain
    ///   where `smoothEnergy ~ 0.018–0.022` while keeping `>95%` mask strength on real edges `~0.10`).
    /// - `iso >= 1600`: `contrastThreshold = 0.030`, `chromaScale = 0.20`.
    package static func isoGrainAdaptation(forFilmISO iso: UInt32?) -> (contrastThreshold: Float, chromaScale: Float) {
        guard let iso, iso > 400 else {
            return (0.004, 1.0)
        }
        let logRatio = log2(Double(iso) / 400.0)
        let t = min(max(logRatio / 2.0, 0.0), 1.0) // 0 at ISO 400, 0.5 at ISO 800, 1.0 at ISO 1600+
        if t <= 0.5 {
            let u = Float(t * 2.0)
            return (0.004 + 0.014 * u, 1.0 - 0.65 * u)
        }
        let u = Float((t - 0.5) * 2.0)
        return (0.018 + 0.012 * u, 0.35 - 0.15 * u)
    }

    /// Maps `Adjust.sharpAmount` (`sharpness * 0.01`, default `0.67`) to `FilmSharpness.Params`.
    /// - Returns `nil` when `amount <= 0` (no-op).
    /// - At `amount == 0.67` (shipping default `FrameEdit.defaultSharpness`) with `iso == nil` or `iso <= 400`,
    ///   returns the exact tuned `balancedDefault` parameters (`sigma 0.65`, `3 iter`, `damping 0.72`,
    ///   `contrastThreshold 0.004`, `over 0.015`, `chroma 0.50 / 0.014`).
    package static func params(forSliderAmount amount: Float, isGrey: Bool = false, iso: UInt32? = nil) -> Params? {
        guard amount > 0.0, amount.isFinite else { return nil }
        let (thr, chromaScale) = isoGrainAdaptation(forFilmISO: iso)
        let s = amount / 0.67
        if s <= 1.0 {
            return Params(
                sigma: 0.65,
                iterations: 3,
                damping: 0.72 * s,
                contrastThreshold: thr,
                maxPerceptualOvershoot: 0.015 * s,
                chromaAmount: isGrey ? 0.0 : 0.50 * s * chromaScale,
                maxChromaOvershoot: 0.014 * s
            )
        }
        let extra = s - 1.0
        return Params(
            sigma: 0.65,
            iterations: s >= 1.35 ? 4 : 3,
            damping: min(0.72 * (1.0 + 0.35 * extra), 1.05),
            contrastThreshold: thr,
            maxPerceptualOvershoot: min(0.015 * (1.0 + 0.55 * extra), 0.028),
            chromaAmount: isGrey ? 0.0 : min(0.50 * (1.0 + 0.50 * extra), 0.90) * chromaScale,
            maxChromaOvershoot: min(0.014 * (1.0 + 0.35 * extra), 0.022)
        )
    }

    /// Applies balanced RL + dye-cloud sharpness scaled by `Adjust.sharpAmount` and optional film ISO.
    package static func apply(_ img: inout ImageU16, amount: Float, isGrey: Bool = false, iso: UInt32? = nil, preferGPU: Bool = true) {
        guard let p = params(forSliderAmount: amount, isGrey: isGrey, iso: iso) else { return }
        apply(&img, params: p, preferGPU: preferGPU)
    }

    /// Applies balanced RL + optional dye-cloud chroma sharpening in-place to a 16-bit sRGB `ImageU16`.
    package static func apply(_ img: inout ImageU16, params p: Params = .balancedDefault, preferGPU: Bool = true) {
        guard p.iterations > 0, p.iterations <= 16,
              p.sigma.isFinite, p.sigma > 1e-4, p.sigma <= 32.0,
              p.damping.isFinite, p.damping > 0.0,
              p.contrastThreshold.isFinite, p.contrastThreshold >= 0.0,
              p.maxPerceptualOvershoot.isFinite,
              p.chromaAmount.isFinite,
              p.maxChromaOvershoot.isFinite,
              OklabMath.isValidRGB(img) else { return }
        Stage(params: p, preferGPU: preferGPU).execute(&img)
    }

    private struct Stage: AcceleratableImageStage {
        typealias Input = ImageU16
        typealias Output = Void
        typealias Accelerator = MetalEngine

        static let minGPUPixels = 16_384
        let params: Params
        let preferGPU: Bool

        func runGPU(_ img: inout ImageU16, using metal: MetalEngine) -> Void? {
            metal.applyFilmSharpness(
                &img,
                sigma: params.sigma,
                iterations: params.iterations,
                damping: params.damping,
                contrastThreshold: params.contrastThreshold,
                maxPerceptualOvershoot: params.maxPerceptualOvershoot,
                chromaAmount: params.chromaAmount,
                maxChromaOvershoot: params.maxChromaOvershoot
            ) ? () : nil
        }

        func runCPU(_ img: inout ImageU16) {
            FilmSharpness.applyCPU(&img, params: params)
        }
    }

    private static func applyCPU(_ img: inout ImageU16, params p: Params) {
        let h = img.rows, w = img.cols
        let count = h * w

        let eps: Float = 1e-4
        let maxOver = max(p.maxPerceptualOvershoot, 0.0)
        let wR: Float = 0.2126729
        let wG: Float = 0.7151522
        let wB: Float = 0.0721750

        var linR = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var linG = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var linB = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var yOrig = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var sqrtY = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }

        OklabMath.srgbToLinLut.withUnsafeBufferPointer { lutBuf in
            img.data.withUnsafeBufferPointer { srcBuf in
                linR.withUnsafeMutableBufferPointer { rBuf in
                    linG.withUnsafeMutableBufferPointer { gBuf in
                        linB.withUnsafeMutableBufferPointer { bBuf in
                            yOrig.withUnsafeMutableBufferPointer { yBuf in
                                sqrtY.withUnsafeMutableBufferPointer { sBuf in
                                    guard let lut = lutBuf.baseAddress,
                                          let src = srcBuf.baseAddress,
                                          let rp = rBuf.baseAddress,
                                          let gp = gBuf.baseAddress,
                                          let bp = bBuf.baseAddress,
                                          let yp = yBuf.baseAddress,
                                          let sp = sBuf.baseAddress else { return }
                                    parallelRows(h) { y in
                                        let rowBase = y * w
                                        for x in 0..<w {
                                            let idx = rowBase + x
                                            let off = idx * 3
                                            let r = lut[Int(src[off])]
                                            let g = lut[Int(src[off + 1])]
                                            let b = lut[Int(src[off + 2])]
                                            let lum = wR * r + wG * g + wB * b
                                            rp[idx] = r
                                            gp[idx] = g
                                            bp[idx] = b
                                            yp[idx] = max(lum, eps)
                                            sp[idx] = sqrtf(max(lum, 0.0))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        let blurSqrt = OklabMath.separableGaussian(sqrtY, width: w, height: h, sigma: 1.5)
        var rawEnergy = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        for i in 0..<count {
            rawEnergy[i] = abs(sqrtY[i] - blurSqrt[i])
        }
        let smoothEnergy = OklabMath.separableGaussian(rawEnergy, width: w, height: h, sigma: 1.2)
        var mask = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        let thr2 = max(p.contrastThreshold * p.contrastThreshold, 1e-10)
        for i in 0..<count {
            let e2 = smoothEnergy[i] * smoothEnergy[i]
            let mContrast = e2 / (e2 + thr2)
            let sVal = sqrtY[i]
            let mTone = OklabMath.smoothstep(0.04, 0.14, sVal) * OklabMath.smoothstep(0.995, 0.92, sVal)
            mask[i] = mContrast * mTone
        }

        var loBound = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var hiBound = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        yOrig.withUnsafeBufferPointer { yBuf in
            loBound.withUnsafeMutableBufferPointer { loBuf in
                hiBound.withUnsafeMutableBufferPointer { hiBuf in
                    guard let yp = yBuf.baseAddress,
                          let lop = loBuf.baseAddress,
                          let hip = hiBuf.baseAddress else { return }
                    let maxX = w - 1
                    let maxY = h - 1
                    parallelRows(h) { y in
                        let yMid = y * w
                        for x in 0..<w {
                            let idx = yMid + x
                            let c = yp[idx]
                            var lo3 = c, hi3 = c
                            for dy in -1...1 {
                                let rOff = min(max(y + dy, 0), maxY) * w
                                for dx in -1...1 {
                                    let v = yp[rOff + min(max(x + dx, 0), maxX)]
                                    if v < lo3 { lo3 = v }
                                    if v > hi3 { hi3 = v }
                                }
                            }
                            var lo5 = lo3, hi5 = hi3
                            for dy in -2...2 {
                                let rOff = min(max(y + dy, 0), maxY) * w
                                let in3Y = (dy >= -1 && dy <= 1)
                                for dx in -2...2 {
                                    if in3Y && dx >= -1 && dx <= 1 { continue }
                                    let v = yp[rOff + min(max(x + dx, 0), maxX)]
                                    if v < lo5 { lo5 = v }
                                    if v > hi5 { hi5 = v }
                                }
                            }
                            let edgeFrac = OklabMath.smoothstep(0.06, 0.22, sqrtf(hi5) - sqrtf(lo5))
                            let allowS = maxOver * (1.0 - edgeFrac)
                            let bLo = max(sqrtf(lo3) - allowS, 0.0)
                            let bHi = min(sqrtf(hi3) + allowS, 1.0)
                            let loB = max(eps, bLo * bLo)
                            lop[idx] = loB
                            hip[idx] = max(loB, min(1.0, bHi * bHi))
                        }
                    }
                }
            }
        }

        var u = yOrig
        var ratio = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        for _ in 0..<p.iterations {
            let est = OklabMath.separableGaussian(u, width: w, height: h, sigma: p.sigma)
            for i in 0..<count {
                ratio[i] = yOrig[i] / max(est[i], eps)
            }
            let corr = OklabMath.separableGaussian(ratio, width: w, height: h, sigma: p.sigma)
            for i in 0..<count {
                let delta = p.damping * mask[i] * (corr[i] - 1.0)
                let step = min(max(1.0 + delta, 0.5), 1.8)
                u[i] = min(max(u[i] * step, loBound[i]), hiBound[i])
            }
        }

        if p.chromaAmount <= 0.0 {
            linR.withUnsafeBufferPointer { rBuf in
                linG.withUnsafeBufferPointer { gBuf in
                    linB.withUnsafeBufferPointer { bBuf in
                        yOrig.withUnsafeBufferPointer { yBuf in
                            u.withUnsafeBufferPointer { uBuf in
                                img.data.withUnsafeMutableBufferPointer { dstBuf in
                                    guard let rp = rBuf.baseAddress, let gp = gBuf.baseAddress, let bp = bBuf.baseAddress,
                                          let yp = yBuf.baseAddress, let up = uBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                                    parallelRows(h) { y in
                                        let rowBase = y * w
                                        for x in 0..<w {
                                            let idx = rowBase + x
                                            let yNew = up[idx]
                                            let scale = yNew / yp[idx]
                                            var r = rp[idx] * scale
                                            var g = gp[idx] * scale
                                            var b = bp[idx] * scale
                                            let mx = max(r, max(g, b))
                                            if mx > 1.0 {
                                                let yClamp = min(yNew, 1.0)
                                                let t = (mx > yClamp) ? (1.0 - yClamp) / (mx - yClamp) : 0.0
                                                r = yClamp + t * (r - yClamp)
                                                g = yClamp + t * (g - yClamp)
                                                b = yClamp + t * (b - yClamp)
                                            }
                                            let off = idx * 3
                                            dst[off] = OklabMath.toU16Srgb(r)
                                            dst[off + 1] = OklabMath.toU16Srgb(g)
                                            dst[off + 2] = OklabMath.toU16Srgb(b)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            return
        }

        // Convert RL-scaled linear RGB directly to Oklab (matching GPU filmRlToOklabKernel)
        var L = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var a = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var b = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        linR.withUnsafeBufferPointer { rBuf in
            linG.withUnsafeBufferPointer { gBuf in
                linB.withUnsafeBufferPointer { bBuf in
                    yOrig.withUnsafeBufferPointer { yBuf in
                        u.withUnsafeBufferPointer { uBuf in
                            L.withUnsafeMutableBufferPointer { lBuf in
                                a.withUnsafeMutableBufferPointer { aBuf in
                                    b.withUnsafeMutableBufferPointer { bvBuf in
                                        guard let rp = rBuf.baseAddress, let gp = gBuf.baseAddress, let bp = bBuf.baseAddress,
                                              let yp = yBuf.baseAddress, let up = uBuf.baseAddress,
                                              let lp = lBuf.baseAddress, let ap = aBuf.baseAddress, let bvp = bvBuf.baseAddress else { return }
                                        parallelRows(h) { y in
                                            let rowBase = y * w
                                            for x in 0..<w {
                                                let idx = rowBase + x
                                                let yNew = up[idx]
                                                let scale = yNew / yp[idx]
                                                var r = rp[idx] * scale
                                                var g = gp[idx] * scale
                                                var bv = bp[idx] * scale
                                                let mx = max(r, max(g, bv))
                                                if mx > 1.0 {
                                                    let yClamp = min(yNew, 1.0)
                                                    let t = (mx > yClamp) ? (1.0 - yClamp) / (mx - yClamp) : 0.0
                                                    r = yClamp + t * (r - yClamp)
                                                    g = yClamp + t * (g - yClamp)
                                                    bv = yClamp + t * (bv - yClamp)
                                                }
                                                let lab = OklabMath.linearSrgbToOklab(
                                                    min(max(r, 0.0), 1.0),
                                                    min(max(g, 0.0), 1.0),
                                                    min(max(bv, 0.0), 1.0)
                                                )
                                                lp[idx] = lab.L
                                                ap[idx] = lab.a
                                                bvp[idx] = lab.b
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Edge-masked 3x3 Oklab dye-cloud chroma sharpening
        let aBlur = OklabMath.blur3x3Binomial(a, width: w, height: h)
        let bBlur = OklabMath.blur3x3Binomial(b, width: w, height: h)
        let maxOverC = max(p.maxChromaOvershoot, 0.0)
        var outA = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        var outB = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }

        L.withUnsafeBufferPointer { lBuf in
            a.withUnsafeBufferPointer { aBuf in
                b.withUnsafeBufferPointer { bBuf in
                    aBlur.withUnsafeBufferPointer { abBuf in
                        bBlur.withUnsafeBufferPointer { bbBuf in
                            outA.withUnsafeMutableBufferPointer { oaBuf in
                                outB.withUnsafeMutableBufferPointer { obBuf in
                                    guard let lp = lBuf.baseAddress,
                                          let ap = aBuf.baseAddress, let bp = bBuf.baseAddress,
                                          let abp = abBuf.baseAddress, let bbp = bbBuf.baseAddress,
                                          let oap = oaBuf.baseAddress, let obp = obBuf.baseAddress else { return }
                                    let maxX = w - 1, maxY = h - 1
                                    parallelRows(h) { y in
                                        let yMid = y * w
                                        for x in 0..<w {
                                            let idx = yMid + x
                                            var loL5 = lp[idx], hiL5 = loL5
                                            var loA5 = ap[idx], hiA5 = loA5
                                            var loB5 = bp[idx], hiB5 = loB5
                                            var loA3 = loA5, hiA3 = hiA5
                                            var loB3 = loB5, hiB3 = hiB5
                                            for dy in -2...2 {
                                                let rOff = min(max(y + dy, 0), maxY) * w
                                                let in3Y = (dy >= -1 && dy <= 1)
                                                for dx in -2...2 {
                                                    let j = rOff + min(max(x + dx, 0), maxX)
                                                    let vl = lp[j]; if vl < loL5 { loL5 = vl }; if vl > hiL5 { hiL5 = vl }
                                                    let va = ap[j]; if va < loA5 { loA5 = va }; if va > hiA5 { hiA5 = va }
                                                    let vb = bp[j]; if vb < loB5 { loB5 = vb }; if vb > hiB5 { hiB5 = vb }
                                                    if in3Y && dx >= -1 && dx <= 1 {
                                                        if va < loA3 { loA3 = va }; if va > hiA3 { hiA3 = va }
                                                        if vb < loB3 { loB3 = vb }; if vb > hiB3 { hiB3 = vb }
                                                    }
                                                }
                                            }
                                            let wLumaEdge = 1.0 - OklabMath.smoothstep(0.06, 0.20, hiL5 - loL5)
                                            let wChromaEdge = 1.0 - OklabMath.smoothstep(0.035, 0.11, max(hiA5 - loA5, hiB5 - loB5))
                                            let wEdge = wLumaEdge * wChromaEdge
                                            let c = lp[idx]
                                            let taper = OklabMath.smoothstep(0.18, 0.35, c) * OklabMath.smoothstep(0.99, 0.90, c)
                                            let gain = p.chromaAmount * wEdge * taper
                                            if gain <= 1e-4 {
                                                oap[idx] = ap[idx]
                                                obp[idx] = bp[idx]
                                                continue
                                            }
                                            let allowC = maxOverC * wEdge
                                            oap[idx] = min(max(ap[idx] + gain * (ap[idx] - abp[idx]), loA3 - allowC), hiA3 + allowC)
                                            obp[idx] = min(max(bp[idx] + gain * (bp[idx] - bbp[idx]), loB3 - allowC), hiB3 + allowC)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        OklabMath.writeOklabPlanes(&img, L: L, a: outA, b: outB)
    }
}
