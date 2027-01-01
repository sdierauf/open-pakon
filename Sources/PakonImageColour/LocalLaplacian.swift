import Foundation
import PakonImageCore
import PakonImageMetal

/// Halo-free Fast Local Laplacian local contrast (Aubry et al. 2014) on 16-bit sRGB images.
///
/// Operates strictly on Oklab `L` with gamut-safe chroma projection so hue is preserved across
/// highlights and shadows. Uses a 5-tap Burt-Adelson pyramid with `fineLevelWeight = 0.55` by
/// default so mid-scale micro-contrast pops cleanly without recessing 1-px film grain or pumping
/// flat-sky noise. CPU and Metal GPU paths mirror each other closely.
package enum LocalLaplacian {
    package struct Params: Equatable, Sendable {
        package var strength: Float
        package var sigmaR: Float
        package var numLevels: Int
        package var fineLevelWeight: Float
        /// Optional explicit pyramid depth (`nil` = scale-invariant depth matched to full-res 2000px = 6 levels).
        package var maxDepth: Int?

        package static let balancedDefault = Params(
            strength: 0.24,
            sigmaR: 0.13,
            numLevels: 12,
            fineLevelWeight: 0.55,
            maxDepth: nil
        )

        package init(
            strength: Float = 0.24,
            sigmaR: Float = 0.13,
            numLevels: Int = 12,
            fineLevelWeight: Float = 0.55,
            maxDepth: Int? = nil
        ) {
            self.strength = strength
            self.sigmaR = sigmaR
            self.numLevels = numLevels
            self.fineLevelWeight = fineLevelWeight
            self.maxDepth = maxDepth
        }
    }

    /// Computes scale-invariant pyramid depth so 640px thumbnails (`depth 3–4`) match the
    /// spatial support fraction (~1.6% of short edge) of full-res 2000px exports (`depth 6`).
    package static func resolvedMaxDepth(width w: Int, height h: Int, override: Int? = nil) -> Int {
        if let ov = override {
            return max(2, min(ov, 8))
        }
        let minDim = max(min(w, h), 32)
        let scaled = Int(round(log2(Double(minDim) / 62.5))) + 1
        return max(2, min(scaled, 6))
    }

    /// Maps `Adjust.claheStrength` (`0.0...1.0`, default `0.20`) to Local Laplacian strength.
    /// - Returns `0.0` at `0` (exact no-op).
    /// - At `0.20` (shipping default `FrameEdit.defaultClahe = 20`), returns `0.24` (exact Method F tuning).
    package static func strength(forSliderStrength sliderStrength: Float) -> Float {
        guard sliderStrength.isFinite else { return 0.0 }
        let s = min(max(sliderStrength, 0.0), 1.0)
        return s > 0.0 ? min(s * 1.2, 0.96) : 0.0
    }

    /// Returns ISO-adapted `fineLevelWeight` so high-speed film grain at the 1-px pyramid band
    /// is not amplified while mid-scale local contrast stays intact.
    /// - `iso == nil` or `iso <= 400`: exact Method F default (`0.55`).
    /// - `iso == 800`: `0.15`.
    /// - `iso >= 1600`: `0.0` (skips the 1-px band).
    package static func fineLevelWeight(forFilmISO iso: UInt32?) -> Float {
        guard let iso, iso > 400 else {
            return Params.balancedDefault.fineLevelWeight
        }
        let logRatio = log2(Double(iso) / 400.0)
        let t = min(max(logRatio / 2.0, 0.0), 1.0)
        if t <= 0.5 {
            let u = Float(t * 2.0)
            return 0.55 - 0.40 * u
        }
        let u = Float((t - 0.5) * 2.0)
        return 0.15 * (1.0 - u)
    }

    /// Applies Fast Local Laplacian local contrast scaled by the UI Local Contrast slider (`0...1`)
    /// and optional film ISO.
    package static func apply(_ img: inout ImageU16, sliderStrength: Float, iso: UInt32? = nil, preferGPU: Bool = true) {
        let eff = strength(forSliderStrength: sliderStrength)
        guard eff > 0.0 else { return }
        let fineW = fineLevelWeight(forFilmISO: iso)
        apply(&img, params: Params(strength: eff, fineLevelWeight: fineW), preferGPU: preferGPU)
    }

    /// Applies Fast Local Laplacian local contrast in-place to a 16-bit sRGB `ImageU16`.
    package static func apply(_ img: inout ImageU16, params p: Params = .balancedDefault, preferGPU: Bool = true) {
        guard p.strength.isFinite, p.strength > 0.0, p.strength <= 4.0,
              p.sigmaR.isFinite, p.sigmaR > 1e-4,
              p.numLevels >= 2,
              p.fineLevelWeight.isFinite,
              OklabMath.isValidRGB(img) else { return }
        let maxDepth = resolvedMaxDepth(width: img.cols, height: img.rows, override: p.maxDepth)
        Stage(params: p, maxDepth: maxDepth, preferGPU: preferGPU).execute(&img)
    }

    private struct Stage: AcceleratableImageStage {
        typealias Input = ImageU16
        typealias Output = Void
        typealias Accelerator = MetalEngine

        static let minGPUPixels = 16_384
        let params: Params
        let maxDepth: Int
        let preferGPU: Bool

        func runGPU(_ img: inout ImageU16, using metal: MetalEngine) -> Void? {
            metal.applyLocalLaplacian(
                &img,
                strength: params.strength,
                sigmaR: params.sigmaR,
                numLevels: params.numLevels,
                fineLevelWeight: params.fineLevelWeight,
                maxDepth: maxDepth
            ) ? () : nil
        }

        func runCPU(_ img: inout ImageU16) {
            LocalLaplacian.applyCPU(&img, params: params, maxDepth: maxDepth)
        }
    }

    private static func applyCPU(_ img: inout ImageU16, params p: Params, maxDepth: Int) {
        let h = img.rows, w = img.cols
        let count0 = h * w

        let (L, a, b) = OklabMath.extractOklabPlanes(img)
        let gaussL = buildGaussianPyramid(L, w: w, h: h, maxDepth: maxDepth)
        let depth = gaussL.count
        guard depth >= 2 else { return }

        let fineW = min(max(p.fineLevelWeight, 0.0), 1.0)
        let skipFine = (fineW <= 0.0)
        let startLevel = skipFine ? 1 : 0
        let baseLap0 = fineW < 1.0 ? laplacianBand(cur: gaussL[0], coarser: gaussL[1]) : nil

        let K = min(max(4, p.numLevels), 32)
        let kScale = Float(K - 1)
        let invTwoSigmaR2 = 1.0 / max(2.0 * p.sigmaR * p.sigmaR, 1e-8)

        var outLap = (0..<(depth - 1)).map { l in
            PyramidLevel(w: gaussL[l].w, h: gaussL[l].h, data: [Float](repeating: 0.0, count: gaussL[l].data.count))
        }
        outLap.append(gaussL[depth - 1])

        var remapped = [Float](unsafeUninitializedCapacity: count0) { _, n in n = count0 }

        for k in 0..<K {
            let gk = Float(k) / kScale

            L.withUnsafeBufferPointer { lBuf in
                remapped.withUnsafeMutableBufferPointer { rBuf in
                    guard let lp = lBuf.baseAddress, let rp = rBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let rowBase = y * w
                        for x in 0..<w {
                            let idx = rowBase + x
                            let v = lp[idx]
                            let d = v - gk
                            let boost = p.strength * d * expf(-d * d * invTwoSigmaR2)
                            let taper = OklabMath.smoothstep(0.03, 0.15, v) * OklabMath.smoothstep(0.99, 0.88, v)
                            rp[idx] = v + boost * taper
                        }
                    }
                }
            }

            let gRemap = buildGaussianPyramid(remapped, w: w, h: h, maxDepth: depth)

            for l in startLevel..<(depth - 1) {
                let lBand = laplacianBand(cur: gRemap[l], coarser: gRemap[l + 1])
                let lw = gaussL[l].w, lh = gaussL[l].h
                gaussL[l].data.withUnsafeBufferPointer { gBuf in
                    lBand.data.withUnsafeBufferPointer { lrBuf in
                        outLap[l].data.withUnsafeMutableBufferPointer { oBuf in
                            guard let gp = gBuf.baseAddress,
                                  let lrp = lrBuf.baseAddress,
                                  let op = oBuf.baseAddress else { return }
                            parallelRows(lh) { y in
                                let rowBase = y * lw
                                for x in 0..<lw {
                                    let idx = rowBase + x
                                    let pos = min(max(gp[idx], 0.0), 1.0) * kScale
                                    let k0 = min(Int(pos), K - 2)
                                    let frac = pos - Float(k0)
                                    if k == k0 {
                                        op[idx] += (1.0 - frac) * lrp[idx]
                                    } else if k == k0 + 1 {
                                        op[idx] += frac * lrp[idx]
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        if let b0 = baseLap0 {
            if skipFine {
                outLap[0] = b0
            } else {
                let n0 = outLap[0].data.count
                for i in 0..<n0 {
                    outLap[0].data[i] = b0.data[i] * (1.0 - fineW) + outLap[0].data[i] * fineW
                }
            }
        }

        var cur = outLap[depth - 1]
        for l in stride(from: depth - 2, through: 0, by: -1) {
            let up = pyrUp(cur, toWidth: outLap[l].w, height: outLap[l].h)
            let n = up.data.count
            var merged = [Float](unsafeUninitializedCapacity: n) { _, c in c = n }
            for i in 0..<n {
                merged[i] = up.data[i] + outLap[l].data[i]
            }
            cur = PyramidLevel(w: outLap[l].w, h: outLap[l].h, data: merged)
        }

        var outL = [Float](unsafeUninitializedCapacity: count0) { _, n in n = count0 }
        for i in 0..<count0 {
            outL[i] = min(max(cur.data[i], 0.0), 1.0)
        }
        OklabMath.writeOklabPlanes(&img, L: outL, a: a, b: b)
    }

    // MARK: - Burt-Adelson 5-Tap Pyramid

    private struct PyramidLevel {
        var w: Int
        var h: Int
        var data: [Float]
    }

    private static func pyrDown(_ src: PyramidLevel) -> PyramidLevel {
        let sw = src.w, sh = src.h
        let dw = max(1, (sw + 1) / 2)
        let dh = max(1, (sh + 1) / 2)
        let k: (Float, Float, Float, Float, Float) = (0.0625, 0.25, 0.375, 0.25, 0.0625)

        var tmp = [Float](unsafeUninitializedCapacity: dw * sh) { _, n in n = dw * sh }
        src.data.withUnsafeBufferPointer { sBuf in
            tmp.withUnsafeMutableBufferPointer { tBuf in
                guard let sp = sBuf.baseAddress, let tp = tBuf.baseAddress else { return }
                let maxX = sw - 1
                parallelRows(sh) { y in
                    let sRow = y * sw
                    let tRow = y * dw
                    for dx in 0..<dw {
                        let cx = dx * 2
                        tp[tRow + dx] = k.0 * sp[sRow + min(max(cx - 2, 0), maxX)]
                                      + k.1 * sp[sRow + min(max(cx - 1, 0), maxX)]
                                      + k.2 * sp[sRow + min(cx, maxX)]
                                      + k.3 * sp[sRow + min(cx + 1, maxX)]
                                      + k.4 * sp[sRow + min(cx + 2, maxX)]
                    }
                }
            }
        }

        var dst = [Float](unsafeUninitializedCapacity: dw * dh) { _, n in n = dw * dh }
        tmp.withUnsafeBufferPointer { tBuf in
            dst.withUnsafeMutableBufferPointer { dBuf in
                guard let tp = tBuf.baseAddress, let dp = dBuf.baseAddress else { return }
                let maxY = sh - 1
                parallelRows(dh) { dy in
                    let cy = dy * 2
                    let r0 = min(max(cy - 2, 0), maxY) * dw
                    let r1 = min(max(cy - 1, 0), maxY) * dw
                    let r2 = min(cy, maxY) * dw
                    let r3 = min(max(cy + 1, 0), maxY) * dw
                    let r4 = min(max(cy + 2, 0), maxY) * dw
                    let dRow = dy * dw
                    for dx in 0..<dw {
                        dp[dRow + dx] = k.0 * tp[r0 + dx]
                                      + k.1 * tp[r1 + dx]
                                      + k.2 * tp[r2 + dx]
                                      + k.3 * tp[r3 + dx]
                                      + k.4 * tp[r4 + dx]
                    }
                }
            }
        }
        return PyramidLevel(w: dw, h: dh, data: dst)
    }

    private static func pyrUp(_ src: PyramidLevel, toWidth tw: Int, height th: Int) -> PyramidLevel {
        let sw = src.w, sh = src.h
        var tmp = [Float](unsafeUninitializedCapacity: tw * sh) { _, n in n = tw * sh }
        src.data.withUnsafeBufferPointer { sBuf in
            tmp.withUnsafeMutableBufferPointer { tBuf in
                guard let sp = sBuf.baseAddress, let tp = tBuf.baseAddress else { return }
                let maxX = sw - 1
                parallelRows(sh) { y in
                    let sRow = y * sw
                    let tRow = y * tw
                    for x in 0..<tw {
                        let hx = x >> 1
                        if (x & 1) == 0 {
                            let xm = max(hx - 1, 0)
                            let xc = min(hx, maxX)
                            let xp = min(hx + 1, maxX)
                            tp[tRow + x] = 0.125 * sp[sRow + xm] + 0.75 * sp[sRow + xc] + 0.125 * sp[sRow + xp]
                        } else {
                            let xc = min(hx, maxX)
                            let xp = min(hx + 1, maxX)
                            tp[tRow + x] = 0.5 * sp[sRow + xc] + 0.5 * sp[sRow + xp]
                        }
                    }
                }
            }
        }

        var dst = [Float](unsafeUninitializedCapacity: tw * th) { _, n in n = tw * th }
        tmp.withUnsafeBufferPointer { tBuf in
            dst.withUnsafeMutableBufferPointer { dBuf in
                guard let tp = tBuf.baseAddress, let dp = dBuf.baseAddress else { return }
                let maxY = sh - 1
                parallelRows(th) { y in
                    let hy = y >> 1
                    let dRow = y * tw
                    if (y & 1) == 0 {
                        let rM = max(hy - 1, 0) * tw
                        let rC = min(hy, maxY) * tw
                        let rP = min(hy + 1, maxY) * tw
                        for x in 0..<tw {
                            dp[dRow + x] = 0.125 * tp[rM + x] + 0.75 * tp[rC + x] + 0.125 * tp[rP + x]
                        }
                    } else {
                        let rC = min(hy, maxY) * tw
                        let rP = min(hy + 1, maxY) * tw
                        for x in 0..<tw {
                            dp[dRow + x] = 0.5 * tp[rC + x] + 0.5 * tp[rP + x]
                        }
                    }
                }
            }
        }
        return PyramidLevel(w: tw, h: th, data: dst)
    }

    private static func buildGaussianPyramid(_ img: [Float], w: Int, h: Int, maxDepth: Int) -> [PyramidLevel] {
        var pyr: [PyramidLevel] = [PyramidLevel(w: w, h: h, data: img)]
        while pyr.count < maxDepth {
            let last = pyr[pyr.count - 1]
            if min(last.w, last.h) <= 16 { break }
            pyr.append(pyrDown(last))
        }
        return pyr
    }

    private static func laplacianBand(cur: PyramidLevel, coarser: PyramidLevel) -> PyramidLevel {
        let up = pyrUp(coarser, toWidth: cur.w, height: cur.h)
        let count = cur.data.count
        var diff = [Float](unsafeUninitializedCapacity: count) { _, n in n = count }
        cur.data.withUnsafeBufferPointer { cBuf in
            up.data.withUnsafeBufferPointer { uBuf in
                diff.withUnsafeMutableBufferPointer { dBuf in
                    guard let cp = cBuf.baseAddress, let upP = uBuf.baseAddress, let dp = dBuf.baseAddress else { return }
                    for i in 0..<count {
                        dp[i] = cp[i] - upP[i]
                    }
                }
            }
        }
        return PyramidLevel(w: cur.w, h: cur.h, data: diff)
    }
}
