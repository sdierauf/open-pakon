import Foundation
import Metal
import PakonImageCore

extension MetalEngine {
    public struct FilmDimUniforms {
        public var w: UInt32
        public var h: UInt32
        public var radius: UInt32
        public var pad0: UInt32

        public init(w: UInt32, h: UInt32, radius: UInt32 = 0) {
            self.w = w
            self.h = h
            self.radius = radius
            self.pad0 = 0
        }
    }

    public struct FilmRlUniforms {
        public var w: UInt32
        public var h: UInt32
        public var damping: Float
        public var thr2: Float
        public var maxOver: Float
        public var chromaAmt: Float
        public var maxOverC: Float
        public var pad0: Float

        public init(
            w: UInt32,
            h: UInt32,
            damping: Float,
            thr2: Float,
            maxOver: Float,
            chromaAmt: Float,
            maxOverC: Float
        ) {
            self.w = w
            self.h = h
            self.damping = damping
            self.thr2 = thr2
            self.maxOver = maxOver
            self.chromaAmt = chromaAmt
            self.maxOverC = maxOverC
            self.pad0 = 0
        }
    }

    public struct FilmPyrDimUniforms {
        public var sw: UInt32
        public var sh: UInt32
        public var dw: UInt32
        public var dh: UInt32

        public init(sw: UInt32, sh: UInt32, dw: UInt32, dh: UInt32) {
            self.sw = sw
            self.sh = sh
            self.dw = dw
            self.dh = dh
        }
    }

    public struct FilmLapUniforms {
        public var w: UInt32
        public var h: UInt32
        public var k: UInt32
        public var numLevels: UInt32
        public var strength: Float
        public var invTwoSigmaR2: Float
        public var fineWeight: Float
        public var gk: Float

        public init(
            w: UInt32,
            h: UInt32,
            k: UInt32,
            numLevels: UInt32,
            strength: Float,
            invTwoSigmaR2: Float,
            fineWeight: Float,
            gk: Float
        ) {
            self.w = w
            self.h = h
            self.k = k
            self.numLevels = numLevels
            self.strength = strength
            self.invTwoSigmaR2 = invTwoSigmaR2
            self.fineWeight = fineWeight
            self.gk = gk
        }
    }

    private static func gaussianWeights1D(sigma: Float) -> (weights: [Float], radius: Int) {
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
        return (kernel, radius)
    }

    private func encodeBlur(
        enc: MTLComputeCommandEncoder,
        hPSO: MTLComputePipelineState,
        vPSO: MTLComputePipelineState,
        src: MTLBuffer,
        tmp: MTLBuffer,
        dst: MTLBuffer,
        weightsBuf: MTLBuffer,
        w: Int,
        h: Int,
        radius: Int
    ) {
        var uni = FilmDimUniforms(w: UInt32(w), h: UInt32(h), radius: UInt32(radius))
        let grid = MTLSize(width: w, height: h, depth: 1)
        let tg = MTLSize(width: 16, height: 16, depth: 1)

        enc.setComputePipelineState(hPSO)
        enc.setBuffer(src, offset: 0, index: 0)
        enc.setBuffer(tmp, offset: 0, index: 1)
        enc.setBuffer(weightsBuf, offset: 0, index: 2)
        enc.setBytes(&uni, length: MemoryLayout<FilmDimUniforms>.stride, index: 3)
        enc.dispatchThreads(grid, threadsPerThreadgroup: tg)

        enc.setComputePipelineState(vPSO)
        enc.setBuffer(tmp, offset: 0, index: 0)
        enc.setBuffer(dst, offset: 0, index: 1)
        enc.setBuffer(weightsBuf, offset: 0, index: 2)
        enc.setBytes(&uni, length: MemoryLayout<FilmDimUniforms>.stride, index: 3)
        enc.dispatchThreads(grid, threadsPerThreadgroup: tg)
    }

    /// Metal GPU implementation of Balanced Film Sharpness (regularized RL deconvolution in
    /// linear luminance + optional edge-masked 3x3 Oklab dye-cloud chroma crispness).
    public func applyFilmSharpness(
        _ img: inout ImageU16,
        sigma: Float,
        iterations: Int,
        damping: Float,
        contrastThreshold: Float,
        maxPerceptualOvershoot: Float,
        chromaAmount: Float,
        maxChromaOvershoot: Float
    ) -> Bool {
        let w = img.cols
        let h = img.rows
        guard w > 0, h > 0, img.channels == 3,
              iterations > 0, iterations <= 16,
              sigma.isFinite, sigma > 1e-4, sigma <= 32.0,
              damping.isFinite, damping > 0.0,
              contrastThreshold.isFinite, contrastThreshold >= 0.0,
              maxPerceptualOvershoot.isFinite,
              chromaAmount.isFinite,
              maxChromaOvershoot.isFinite else {
            return false
        }
        let (count, ov1) = w.multipliedReportingOverflow(by: h)
        let (n3, ov2) = count.multipliedReportingOverflow(by: 3)
        let (u16Bytes, ov3) = n3.multipliedReportingOverflow(by: 2)
        let (f1Bytes, ov4) = count.multipliedReportingOverflow(by: 4)
        let (f4Bytes, ov5) = count.multipliedReportingOverflow(by: 16)
        guard !ov1, !ov2, !ov3, !ov4, !ov5, img.data.count == n3 else {
            return false
        }

        filmPostSemaphore.wait()
        defer { filmPostSemaphore.signal() }

        let doChroma = chromaAmount > 0.0
        let (w15, r15) = Self.gaussianWeights1D(sigma: 1.5)
        let (w12, r12) = Self.gaussianWeights1D(sigma: 1.2)
        let (wSig, rSig) = Self.gaussianWeights1D(sigma: sigma)
        let wBinom: [Float] = [0.25, 0.5, 0.25]

        guard let blurHPSO = pso("filmSeparableBlurHKernel"),
              let blurVPSO = pso("filmSeparableBlurVKernel"),
              let extractPSO = pso("filmRlExtractKernel"),
              let absDiffPSO = pso("filmRlAbsDiffKernel"),
              let maskBoundsPSO = pso("filmRlMaskBoundsKernel"),
              let ratioPSO = pso("filmRlRatioKernel"),
              let updatePSO = pso("filmRlUpdateKernel"),
              let writeSrgbPSO = pso("filmRlWriteSrgbKernel"),
              let toOklabPSO = pso("filmRlToOklabKernel"),
              let dyeChromaPSO = pso("filmDyeChromaApplyKernel"),
              let w15Buf = cachedFloatBuffer(w15),
              let w12Buf = cachedFloatBuffer(w12),
              let wSigBuf = cachedFloatBuffer(wSig),
              let wBinomBuf = cachedFloatBuffer(wBinom),
              let imgBuf = acquireBuffer(minLength: u16Bytes, privateStorage: false),
              let linRgbYBuf = acquireBuffer(minLength: f4Bytes, privateStorage: true),
              let bufA = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let bufB = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let bufC = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let maskBuf = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let loBuf = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let hiBuf = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let uBuf = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let cb = makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            Self.logFallbackOnce("applyFilmSharpness: resource allocation or PSO unavailable")
            return false
        }
        defer {
            releaseBuffer(imgBuf, privateStorage: false)
            releaseBuffer(linRgbYBuf, privateStorage: true)
            releaseBuffer(bufA, privateStorage: true)
            releaseBuffer(bufB, privateStorage: true)
            releaseBuffer(bufC, privateStorage: true)
            releaseBuffer(maskBuf, privateStorage: true)
            releaseBuffer(loBuf, privateStorage: true)
            releaseBuffer(hiBuf, privateStorage: true)
            releaseBuffer(uBuf, privateStorage: true)
        }

        img.data.withUnsafeBytes { raw in
            _ = memcpy(imgBuf.contents(), raw.baseAddress!, u16Bytes)
        }

        let grid = MTLSize(width: w, height: h, depth: 1)
        let tg = MTLSize(width: 16, height: 16, depth: 1)
        var dimU = FilmDimUniforms(w: UInt32(w), h: UInt32(h))
        let thr2 = max(contrastThreshold * contrastThreshold, 1e-10)
        var rlU = FilmRlUniforms(
            w: UInt32(w),
            h: UInt32(h),
            damping: damping,
            thr2: thr2,
            maxOver: max(maxPerceptualOvershoot, 0.0),
            chromaAmt: max(chromaAmount, 0.0),
            maxOverC: max(maxChromaOvershoot, 0.0)
        )

        // 1. Extract linear RGB + yOrig into linRgbYBuf, sqrtY into bufA
        enc.setComputePipelineState(extractPSO)
        enc.setBuffer(imgBuf, offset: 0, index: 0)
        enc.setBuffer(linRgbYBuf, offset: 0, index: 1)
        enc.setBuffer(bufA, offset: 0, index: 2)
        enc.setBytes(&dimU, length: MemoryLayout<FilmDimUniforms>.stride, index: 3)
        enc.dispatchThreads(grid, threadsPerThreadgroup: tg)

        // 2. blurSqrt = G(sqrtY, 1.5) -> bufC (tmp: bufB)
        encodeBlur(enc: enc, hPSO: blurHPSO, vPSO: blurVPSO, src: bufA, tmp: bufB, dst: bufC, weightsBuf: w15Buf, w: w, h: h, radius: r15)

        // 3. rawEnergy = abs(sqrtY - blurSqrt) -> bufB
        enc.setComputePipelineState(absDiffPSO)
        enc.setBuffer(bufA, offset: 0, index: 0)
        enc.setBuffer(bufC, offset: 0, index: 1)
        enc.setBuffer(bufB, offset: 0, index: 2)
        enc.setBytes(&dimU, length: MemoryLayout<FilmDimUniforms>.stride, index: 3)
        enc.dispatchThreads(grid, threadsPerThreadgroup: tg)

        // 4. smoothEnergy = G(rawEnergy, 1.2) -> bufB (tmp: bufC)
        encodeBlur(enc: enc, hPSO: blurHPSO, vPSO: blurVPSO, src: bufB, tmp: bufC, dst: bufB, weightsBuf: w12Buf, w: w, h: h, radius: r12)

        // 5. Contrast mask, 5x5 edgeFrac + 3x3 [loBound, hiBound], u = yOrig
        enc.setComputePipelineState(maskBoundsPSO)
        enc.setBuffer(linRgbYBuf, offset: 0, index: 0)
        enc.setBuffer(bufA, offset: 0, index: 1)
        enc.setBuffer(bufB, offset: 0, index: 2)
        enc.setBuffer(maskBuf, offset: 0, index: 3)
        enc.setBuffer(loBuf, offset: 0, index: 4)
        enc.setBuffer(hiBuf, offset: 0, index: 5)
        enc.setBuffer(uBuf, offset: 0, index: 6)
        enc.setBytes(&rlU, length: MemoryLayout<FilmRlUniforms>.stride, index: 7)
        enc.dispatchThreads(grid, threadsPerThreadgroup: tg)

        // 6. Regularized RL iterations
        for _ in 0..<iterations {
            // est = G(u, sigma) -> bufB (tmp: bufA)
            encodeBlur(enc: enc, hPSO: blurHPSO, vPSO: blurVPSO, src: uBuf, tmp: bufA, dst: bufB, weightsBuf: wSigBuf, w: w, h: h, radius: rSig)

            // ratio = yOrig / max(est, eps) -> bufC
            enc.setComputePipelineState(ratioPSO)
            enc.setBuffer(linRgbYBuf, offset: 0, index: 0)
            enc.setBuffer(bufB, offset: 0, index: 1)
            enc.setBuffer(bufC, offset: 0, index: 2)
            enc.setBytes(&dimU, length: MemoryLayout<FilmDimUniforms>.stride, index: 3)
            enc.dispatchThreads(grid, threadsPerThreadgroup: tg)

            // corr = G(ratio, sigma) -> bufB (tmp: bufA)
            encodeBlur(enc: enc, hPSO: blurHPSO, vPSO: blurVPSO, src: bufC, tmp: bufA, dst: bufB, weightsBuf: wSigBuf, w: w, h: h, radius: rSig)

            // u = clamp(u * clamp(1 + damping * mask * (corr - 1), 0.5, 1.8), loBound, hiBound)
            enc.setComputePipelineState(updatePSO)
            enc.setBuffer(uBuf, offset: 0, index: 0)
            enc.setBuffer(bufB, offset: 0, index: 1)
            enc.setBuffer(maskBuf, offset: 0, index: 2)
            enc.setBuffer(loBuf, offset: 0, index: 3)
            enc.setBuffer(hiBuf, offset: 0, index: 4)
            enc.setBytes(&rlU, length: MemoryLayout<FilmRlUniforms>.stride, index: 5)
            enc.dispatchThreads(grid, threadsPerThreadgroup: tg)
        }

        if !doChroma {
            // Write highlight-safe scaled RGB directly back to 16-bit sRGB
            enc.setComputePipelineState(writeSrgbPSO)
            enc.setBuffer(linRgbYBuf, offset: 0, index: 0)
            enc.setBuffer(uBuf, offset: 0, index: 1)
            enc.setBuffer(imgBuf, offset: 0, index: 2)
            enc.setBytes(&dimU, length: MemoryLayout<FilmDimUniforms>.stride, index: 3)
            enc.dispatchThreads(grid, threadsPerThreadgroup: tg)
        } else {
            // Reconstruct scaled RGB -> Oklab (L -> bufA, a -> bufB, b -> bufC)
            enc.setComputePipelineState(toOklabPSO)
            enc.setBuffer(linRgbYBuf, offset: 0, index: 0)
            enc.setBuffer(uBuf, offset: 0, index: 1)
            enc.setBuffer(bufA, offset: 0, index: 2)
            enc.setBuffer(bufB, offset: 0, index: 3)
            enc.setBuffer(bufC, offset: 0, index: 4)
            enc.setBytes(&dimU, length: MemoryLayout<FilmDimUniforms>.stride, index: 5)
            enc.dispatchThreads(grid, threadsPerThreadgroup: tg)

            // Reuse maskBuf, loBuf, hiBuf for aBlur (loBuf), bBlur (hiBuf), temp (maskBuf)
            encodeBlur(enc: enc, hPSO: blurHPSO, vPSO: blurVPSO, src: bufB, tmp: maskBuf, dst: loBuf, weightsBuf: wBinomBuf, w: w, h: h, radius: 1)
            encodeBlur(enc: enc, hPSO: blurHPSO, vPSO: blurVPSO, src: bufC, tmp: maskBuf, dst: hiBuf, weightsBuf: wBinomBuf, w: w, h: h, radius: 1)

            // Edge-masked dye-cloud chroma crispness -> gamut-safe 16-bit sRGB
            enc.setComputePipelineState(dyeChromaPSO)
            enc.setBuffer(bufA, offset: 0, index: 0)
            enc.setBuffer(bufB, offset: 0, index: 1)
            enc.setBuffer(bufC, offset: 0, index: 2)
            enc.setBuffer(loBuf, offset: 0, index: 3)
            enc.setBuffer(hiBuf, offset: 0, index: 4)
            enc.setBuffer(imgBuf, offset: 0, index: 5)
            enc.setBytes(&rlU, length: MemoryLayout<FilmRlUniforms>.stride, index: 6)
            enc.dispatchThreads(grid, threadsPerThreadgroup: tg)
        }

        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else {
            Self.logFallbackOnce("applyFilmSharpness: command buffer failed (\(cb.error?.localizedDescription ?? "status \(cb.status.rawValue)"))")
            return false
        }

        let ptr = imgBuf.contents().bindMemory(to: UInt16.self, capacity: n3)
        img.data.withUnsafeMutableBufferPointer { dst in
            _ = memcpy(dst.baseAddress!, ptr, u16Bytes)
        }
        return true
    }

    private struct PyrLevelLayout {
        let w: Int
        let h: Int
        let offset: Int // byte offset (256-byte aligned)
    }

    private static func buildPyramidLayout(w: Int, h: Int, maxDepth: Int) -> (levels: [PyrLevelLayout], totalBytes: Int) {
        var levels: [PyrLevelLayout] = []
        var cw = w
        var ch = h
        var offset = 0
        while levels.count < maxDepth {
            levels.append(PyrLevelLayout(w: cw, h: ch, offset: offset))
            let bytes = cw * ch * 4
            offset += ((bytes + 255) / 256) * 256
            if min(cw, ch) <= 16 { break }
            cw = max(1, (cw + 1) / 2)
            ch = max(1, (ch + 1) / 2)
        }
        return (levels, offset)
    }

    private func encodePyrDown(
        enc: MTLComputeCommandEncoder,
        hPSO: MTLComputePipelineState,
        vPSO: MTLComputePipelineState,
        srcBuf: MTLBuffer,
        srcOff: Int,
        tmpBuf: MTLBuffer,
        dstBuf: MTLBuffer,
        dstOff: Int,
        sw: Int,
        sh: Int,
        dw: Int,
        dh: Int
    ) {
        var uni = FilmPyrDimUniforms(sw: UInt32(sw), sh: UInt32(sh), dw: UInt32(dw), dh: UInt32(dh))
        let tg = MTLSize(width: 16, height: 16, depth: 1)

        enc.setComputePipelineState(hPSO)
        enc.setBuffer(srcBuf, offset: srcOff, index: 0)
        enc.setBuffer(tmpBuf, offset: 0, index: 1)
        enc.setBytes(&uni, length: MemoryLayout<FilmPyrDimUniforms>.stride, index: 2)
        enc.dispatchThreads(MTLSize(width: dw, height: sh, depth: 1), threadsPerThreadgroup: tg)

        enc.setComputePipelineState(vPSO)
        enc.setBuffer(tmpBuf, offset: 0, index: 0)
        enc.setBuffer(dstBuf, offset: dstOff, index: 1)
        enc.setBytes(&uni, length: MemoryLayout<FilmPyrDimUniforms>.stride, index: 2)
        enc.dispatchThreads(MTLSize(width: dw, height: dh, depth: 1), threadsPerThreadgroup: tg)
    }

    private func encodePyrUp(
        enc: MTLComputeCommandEncoder,
        hPSO: MTLComputePipelineState,
        vPSO: MTLComputePipelineState,
        srcBuf: MTLBuffer,
        srcOff: Int,
        tmpBuf: MTLBuffer,
        dstBuf: MTLBuffer,
        dstOff: Int,
        sw: Int,
        sh: Int,
        dw: Int,
        dh: Int
    ) {
        var uni = FilmPyrDimUniforms(sw: UInt32(sw), sh: UInt32(sh), dw: UInt32(dw), dh: UInt32(dh))
        let tg = MTLSize(width: 16, height: 16, depth: 1)

        enc.setComputePipelineState(hPSO)
        enc.setBuffer(srcBuf, offset: srcOff, index: 0)
        enc.setBuffer(tmpBuf, offset: 0, index: 1)
        enc.setBytes(&uni, length: MemoryLayout<FilmPyrDimUniforms>.stride, index: 2)
        enc.dispatchThreads(MTLSize(width: dw, height: sh, depth: 1), threadsPerThreadgroup: tg)

        enc.setComputePipelineState(vPSO)
        enc.setBuffer(tmpBuf, offset: 0, index: 0)
        enc.setBuffer(dstBuf, offset: dstOff, index: 1)
        enc.setBytes(&uni, length: MemoryLayout<FilmPyrDimUniforms>.stride, index: 2)
        enc.dispatchThreads(MTLSize(width: dw, height: dh, depth: 1), threadsPerThreadgroup: tg)
    }

    /// Metal GPU implementation of Fast Local Laplacian local contrast (Aubry et al. 2014)
    /// operating on Oklab `L` with gamut-safe sRGB writeback.
    public func applyLocalLaplacian(
        _ img: inout ImageU16,
        strength: Float,
        sigmaR: Float,
        numLevels: Int,
        fineLevelWeight: Float,
        maxDepth: Int = 6
    ) -> Bool {
        let w = img.cols
        let h = img.rows
        guard w > 0, h > 0, img.channels == 3,
              strength.isFinite, strength > 0.0, strength <= 4.0,
              sigmaR.isFinite, sigmaR > 1e-4,
              numLevels >= 2,
              fineLevelWeight.isFinite,
              maxDepth >= 2 else {
            return false
        }
        let (count, ov1) = w.multipliedReportingOverflow(by: h)
        let (n3, ov2) = count.multipliedReportingOverflow(by: 3)
        let (u16Bytes, ov3) = n3.multipliedReportingOverflow(by: 2)
        let (f1Bytes, ov4) = count.multipliedReportingOverflow(by: 4)
        guard !ov1, !ov2, !ov3, !ov4, img.data.count == n3 else {
            return false
        }

        let (levels, pyrBytes) = Self.buildPyramidLayout(w: w, h: h, maxDepth: min(maxDepth, 8))
        let depth = levels.count
        guard depth >= 2 else { return true }

        filmPostSemaphore.wait()
        defer { filmPostSemaphore.signal() }

        let K = min(max(4, numLevels), 32)
        let fineW = min(max(fineLevelWeight, 0.0), 1.0)
        let skipFine = (fineW <= 0.0)
        let startLevel = skipFine ? 1 : 0
        let invTwoSigmaR2 = 1.0 / max(2.0 * sigmaR * sigmaR, 1e-8)

        guard let toOklabPSO = pso("filmSrgbToOklabKernel"),
              let downHPSO = pso("filmPyrDownHKernel"),
              let downVPSO = pso("filmPyrDownVKernel"),
              let upHPSO = pso("filmPyrUpHKernel"),
              let upVPSO = pso("filmPyrUpVKernel"),
              let remapPSO = pso("filmLapRemapKernel"),
              let accumPSO = pso("filmLapAccumKernel"),
              let blendFinePSO = pso("filmLapBlendFineKernel"),
              let pyrAddPSO = pso("filmPyrAddKernel"),
              let toSrgbPSO = pso("filmOklabToSrgbKernel"),
              let imgBuf = acquireBuffer(minLength: u16Bytes, privateStorage: false),
              let gaussLBuf = acquireBuffer(minLength: pyrBytes, privateStorage: true),
              let outLapBuf = acquireBuffer(minLength: pyrBytes, privateStorage: true),
              let remapPyrBuf = acquireBuffer(minLength: pyrBytes, privateStorage: true),
              let aBuf = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let bBuf = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let scratch1 = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let scratch2 = acquireBuffer(minLength: f1Bytes, privateStorage: true),
              let cb = makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            Self.logFallbackOnce("applyLocalLaplacian: resource allocation or PSO unavailable")
            return false
        }
        defer {
            releaseBuffer(imgBuf, privateStorage: false)
            releaseBuffer(gaussLBuf, privateStorage: true)
            releaseBuffer(outLapBuf, privateStorage: true)
            releaseBuffer(remapPyrBuf, privateStorage: true)
            releaseBuffer(aBuf, privateStorage: true)
            releaseBuffer(bBuf, privateStorage: true)
            releaseBuffer(scratch1, privateStorage: true)
            releaseBuffer(scratch2, privateStorage: true)
        }

        img.data.withUnsafeBytes { raw in
            _ = memcpy(imgBuf.contents(), raw.baseAddress!, u16Bytes)
        }

        let tg = MTLSize(width: 16, height: 16, depth: 1)
        var dim0 = FilmDimUniforms(w: UInt32(w), h: UInt32(h))

        // 1. sRGB U16 -> Oklab (L -> gaussLBuf[0], a -> aBuf, b -> bBuf)
        enc.setComputePipelineState(toOklabPSO)
        enc.setBuffer(imgBuf, offset: 0, index: 0)
        enc.setBuffer(gaussLBuf, offset: 0, index: 1)
        enc.setBuffer(aBuf, offset: 0, index: 2)
        enc.setBuffer(bBuf, offset: 0, index: 3)
        enc.setBytes(&dim0, length: MemoryLayout<FilmDimUniforms>.stride, index: 4)
        enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: tg)

        // 2. Build Gaussian pyramid of L
        for l in 0..<(depth - 1) {
            let cur = levels[l]
            let nxt = levels[l + 1]
            encodePyrDown(
                enc: enc, hPSO: downHPSO, vPSO: downVPSO,
                srcBuf: gaussLBuf, srcOff: cur.offset,
                tmpBuf: scratch1,
                dstBuf: gaussLBuf, dstOff: nxt.offset,
                sw: cur.w, sh: cur.h, dw: nxt.w, dh: nxt.h
            )
        }

        // 3. Remap + Gaussian pyramid + accumulate Laplacian bands across K intensity levels
        let kScale = Float(K - 1)
        for k in 0..<K {
            let gk = Float(k) / kScale
            var lapU = FilmLapUniforms(
                w: UInt32(w),
                h: UInt32(h),
                k: UInt32(k),
                numLevels: UInt32(K),
                strength: strength,
                invTwoSigmaR2: invTwoSigmaR2,
                fineWeight: fineW,
                gk: gk
            )
            enc.setComputePipelineState(remapPSO)
            enc.setBuffer(gaussLBuf, offset: 0, index: 0)
            enc.setBuffer(remapPyrBuf, offset: 0, index: 1)
            enc.setBytes(&lapU, length: MemoryLayout<FilmLapUniforms>.stride, index: 2)
            enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: tg)

            for l in 0..<(depth - 1) {
                let cur = levels[l]
                let nxt = levels[l + 1]
                encodePyrDown(
                    enc: enc, hPSO: downHPSO, vPSO: downVPSO,
                    srcBuf: remapPyrBuf, srcOff: cur.offset,
                    tmpBuf: scratch1,
                    dstBuf: remapPyrBuf, dstOff: nxt.offset,
                    sw: cur.w, sh: cur.h, dw: nxt.w, dh: nxt.h
                )
            }

            for l in startLevel..<(depth - 1) {
                let cur = levels[l]
                let nxt = levels[l + 1]
                // Upsample remapPyr[l + 1] -> scratch2
                encodePyrUp(
                    enc: enc, hPSO: upHPSO, vPSO: upVPSO,
                    srcBuf: remapPyrBuf, srcOff: nxt.offset,
                    tmpBuf: scratch1,
                    dstBuf: scratch2, dstOff: 0,
                    sw: nxt.w, sh: nxt.h, dw: cur.w, dh: cur.h
                )
                var bandU = FilmLapUniforms(
                    w: UInt32(cur.w),
                    h: UInt32(cur.h),
                    k: UInt32(k),
                    numLevels: UInt32(K),
                    strength: strength,
                    invTwoSigmaR2: invTwoSigmaR2,
                    fineWeight: fineW,
                    gk: gk
                )
                enc.setComputePipelineState(accumPSO)
                enc.setBuffer(gaussLBuf, offset: cur.offset, index: 0)
                enc.setBuffer(remapPyrBuf, offset: cur.offset, index: 1)
                enc.setBuffer(scratch2, offset: 0, index: 2)
                enc.setBuffer(outLapBuf, offset: cur.offset, index: 3)
                enc.setBytes(&bandU, length: MemoryLayout<FilmLapUniforms>.stride, index: 4)
                enc.dispatchThreads(MTLSize(width: cur.w, height: cur.h, depth: 1), threadsPerThreadgroup: tg)
            }
        }

        // 4. Blend finest level 0 with original base Laplacian when fineLevelWeight < 1.0
        if fineW < 1.0 {
            let l0 = levels[0]
            let l1 = levels[1]
            encodePyrUp(
                enc: enc, hPSO: upHPSO, vPSO: upVPSO,
                srcBuf: gaussLBuf, srcOff: l1.offset,
                tmpBuf: scratch1,
                dstBuf: scratch2, dstOff: 0,
                sw: l1.w, sh: l1.h, dw: l0.w, dh: l0.h
            )
            var fineU = FilmLapUniforms(
                w: UInt32(l0.w),
                h: UInt32(l0.h),
                k: 0,
                numLevels: UInt32(K),
                strength: strength,
                invTwoSigmaR2: invTwoSigmaR2,
                fineWeight: fineW,
                gk: 0
            )
            enc.setComputePipelineState(blendFinePSO)
            enc.setBuffer(gaussLBuf, offset: l0.offset, index: 0)
            enc.setBuffer(scratch2, offset: 0, index: 1)
            enc.setBuffer(outLapBuf, offset: l0.offset, index: 2)
            enc.setBytes(&fineU, length: MemoryLayout<FilmLapUniforms>.stride, index: 3)
            enc.dispatchThreads(MTLSize(width: l0.w, height: l0.h, depth: 1), threadsPerThreadgroup: tg)
        }

        // 5. Collapse pyramid from coarsest (gaussLBuf[depth - 1]) down to level 0
        // Ping-pong current collapsed level between remapPyrBuf[l] (src) and remapPyrBuf[l-1] (dst)
        var curSrcBuf = gaussLBuf
        var curSrcOff = levels[depth - 1].offset
        for l in stride(from: depth - 2, through: 0, by: -1) {
            let dstLev = levels[l]
            let srcLev = levels[l + 1]
            encodePyrUp(
                enc: enc, hPSO: upHPSO, vPSO: upVPSO,
                srcBuf: curSrcBuf, srcOff: curSrcOff,
                tmpBuf: scratch1,
                dstBuf: scratch2, dstOff: 0,
                sw: srcLev.w, sh: srcLev.h, dw: dstLev.w, dh: dstLev.h
            )
            var addU = FilmDimUniforms(w: UInt32(dstLev.w), h: UInt32(dstLev.h))
            enc.setComputePipelineState(pyrAddPSO)
            enc.setBuffer(scratch2, offset: 0, index: 0)
            enc.setBuffer(outLapBuf, offset: dstLev.offset, index: 1)
            enc.setBuffer(remapPyrBuf, offset: dstLev.offset, index: 2)
            enc.setBytes(&addU, length: MemoryLayout<FilmDimUniforms>.stride, index: 3)
            enc.dispatchThreads(MTLSize(width: dstLev.w, height: dstLev.h, depth: 1), threadsPerThreadgroup: tg)
            curSrcBuf = remapPyrBuf
            curSrcOff = dstLev.offset
        }

        // 6. Write Oklab (remapPyrBuf[0], aBuf, bBuf) -> gamut-safe 16-bit sRGB
        enc.setComputePipelineState(toSrgbPSO)
        enc.setBuffer(remapPyrBuf, offset: 0, index: 0)
        enc.setBuffer(aBuf, offset: 0, index: 1)
        enc.setBuffer(bBuf, offset: 0, index: 2)
        enc.setBuffer(imgBuf, offset: 0, index: 3)
        enc.setBytes(&dim0, length: MemoryLayout<FilmDimUniforms>.stride, index: 4)
        enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: tg)

        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else {
            Self.logFallbackOnce("applyLocalLaplacian: command buffer failed (\(cb.error?.localizedDescription ?? "status \(cb.status.rawValue)"))")
            return false
        }

        let ptr = imgBuf.contents().bindMemory(to: UInt16.self, capacity: n3)
        img.data.withUnsafeMutableBufferPointer { dst in
            _ = memcpy(dst.baseAddress!, ptr, u16Bytes)
        }
        return true
    }
}
