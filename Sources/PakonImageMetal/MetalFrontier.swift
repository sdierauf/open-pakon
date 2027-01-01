import Foundation
import Metal
import PakonImageCore

internal struct FrontierCubeBuffers {
    let k: MTLBuffer
    let idx: MTLBuffer
    let base: MTLBuffer
    let inv: MTLBuffer
    let n1: Int
    let outmax: Float
}

internal struct FrontierSharpBuffers {
    let w9: (Float, Float, Float, Float, Float)
    let w3_0: Float
    let w3_1: Float
    let clipLo: Float
    let clipHi: Float
    let qLutLen: Int
    let qLut: MTLBuffer
    let dirLut: MTLBuffer
    let tapOffsets: MTLBuffer
    let thC: MTLBuffer
    let thY: MTLBuffer
    let ymMed: MTLBuffer
    let ymFin: MTLBuffer
    let gMed: MTLBuffer
    let gFin: MTLBuffer
    let descSignature: [UInt8]
}

internal struct FrontierStdtoneEntry {
    let storage: [Float]
    let buf: MTLBuffer
}

public struct MetalFrontierCubeDesc {
    public let cacheKey: UInt64
    public let k: [Float]
    public let idx: [Int32]
    public let base: [Float]
    public let inv: [Float]
    public let n1: Int
    public let outmax: Float

    public init(cacheKey: UInt64, k: [Float], idx: [Int32], base: [Float], inv: [Float], n1: Int, outmax: Float) {
        self.cacheKey = cacheKey
        self.k = k
        self.idx = idx
        self.base = base
        self.inv = inv
        self.n1 = n1
        self.outmax = outmax
    }
}

public struct MetalFrontierSharpDesc {
    public let cacheKey: UInt64
    public let w9: [Float]
    public let w3_0: Float
    public let w3_1: Float
    public let clipLo: Float
    public let clipHi: Float
    public let qLut: [UInt8]
    public let dirLut: [UInt8]
    public let tapOffsets: [Int32]
    public let thC: [Float]
    public let thY: [Float]
    public let ymMed: [Float]
    public let ymFin: [Float]
    public let gMed: [Float]
    public let gFin: [Float]

    public init(
        cacheKey: UInt64,
        w9: [Float],
        w3_0: Float,
        w3_1: Float,
        clipLo: Float,
        clipHi: Float,
        qLut: [UInt8],
        dirLut: [UInt8],
        tapOffsets: [Int32],
        thC: [Float],
        thY: [Float],
        ymMed: [Float],
        ymFin: [Float],
        gMed: [Float],
        gFin: [Float]
    ) {
        self.cacheKey = cacheKey
        self.w9 = w9
        self.w3_0 = w3_0
        self.w3_1 = w3_1
        self.clipLo = clipLo
        self.clipHi = clipHi
        self.qLut = qLut
        self.dirLut = dirLut
        self.tapOffsets = tapOffsets
        self.thC = thC
        self.thY = thY
        self.ymMed = ymMed
        self.ymFin = ymFin
        self.gMed = gMed
        self.gFin = gFin
    }
}

public struct MetalFrontierRenderParams {
    public let h: Int
    public let w: Int
    public let aLut: [Float]      // 3 * aLen
    public let bLut: [Float]      // 3 * bLen
    public let aLen: Int
    public let bLen: Int
    public let mid: (Float, Float, Float)?
    public let x23: Float
    public let feM: [Float]?      // 9
    public let feG: [Float]?      // 3
    public let postM: [Float]?    // 9
    public let htTa: [Float]?     // 1024
    public let sharp: MetalFrontierSharpDesc?
    public let stdtoneKey: UInt64
    public let stdtoneLut: [Float] // 3 * 1024
    public let cm: [Float]?        // 9
    public let c3d: MetalFrontierCubeDesc
    public let out: MetalFrontierCubeDesc
    public let needU8: Bool
    public let needU16: Bool

    public init(
        h: Int,
        w: Int,
        aLut: [Float],
        bLut: [Float],
        aLen: Int,
        bLen: Int,
        mid: (Float, Float, Float)?,
        x23: Float,
        feM: [Float]?,
        feG: [Float]?,
        postM: [Float]?,
        htTa: [Float]?,
        sharp: MetalFrontierSharpDesc?,
        stdtoneKey: UInt64,
        stdtoneLut: [Float],
        cm: [Float]?,
        c3d: MetalFrontierCubeDesc,
        out: MetalFrontierCubeDesc,
        needU8: Bool,
        needU16: Bool
    ) {
        self.h = h
        self.w = w
        self.aLut = aLut
        self.bLut = bLut
        self.aLen = aLen
        self.bLen = bLen
        self.mid = mid
        self.x23 = x23
        self.feM = feM
        self.feG = feG
        self.postM = postM
        self.htTa = htTa
        self.sharp = sharp
        self.stdtoneKey = stdtoneKey
        self.stdtoneLut = stdtoneLut
        self.cm = cm
        self.c3d = c3d
        self.out = out
        self.needU8 = needU8
        self.needU16 = needU16
    }
}

private struct FrontierChainUniformsSwift {
    var count: UInt32
    var aLen: UInt32
    var bLen: UInt32
    var flags: UInt32
    var x23: Float
    var mid0: Float
    var mid1: Float
    var mid2: Float
    var feM: (Float, Float, Float, Float, Float, Float, Float, Float, Float)
    var feG: (Float, Float, Float)
    var postM: (Float, Float, Float, Float, Float, Float, Float, Float, Float)
    var _pad: Float
}

private struct FrontierHtUniformsSwift {
    var w: UInt32
    var h: UInt32
    var extN: UInt32
    var p: Float
    var g: Float
    var initS: Float
    var w0: Float
    var w1: Float
    var w2: Float
    var taLen: UInt32
}

private struct FrontierSharpUniformsSwift {
    var w: UInt32
    var h: UInt32
    var w9_0: Float
    var w9_1: Float
    var w9_2: Float
    var w9_3: Float
    var w9_4: Float
    var w3_0: Float
    var w3_1: Float
    var clipLo: Float
    var clipHi: Float
    var qLutLen: UInt32
}

private struct FrontierFinishUniformsSwift {
    var count: UInt32
    var hasCm: UInt32
    var c3dN1: UInt32
    var outN1: UInt32
    var c3dOutmax: Float
    var outOutmax: Float
    var writeU8: UInt32
    var writeU16: UInt32
    var cm: (Float, Float, Float, Float, Float, Float, Float, Float, Float)
    var _pad: (Float, Float, Float)
}

extension MetalEngine {
    public func makeFrontierPostBuffer(_ post: [Float]) -> MTLBuffer? {
        makeBuffer(post)
    }

    private static func frontierBytesEqual<T>(_ a: [T], _ b: [T]) -> Bool {
        guard a.count == b.count else { return false }
        let n = a.count * MemoryLayout<T>.stride
        guard n > 0 else { return true }
        return a.withUnsafeBytes { ab in
            b.withUnsafeBytes { bb in
                memcmp(ab.baseAddress!, bb.baseAddress!, n) == 0
            }
        }
    }

    private static func sharpSignature(_ desc: MetalFrontierSharpDesc) -> [UInt8] {
        var bytes = [UInt8]()
        bytes.reserveCapacity(12 * 1024)
        func append<T>(_ arr: [T]) {
            arr.withUnsafeBytes { bytes.append(contentsOf: $0) }
        }
        append(desc.w9)
        append([desc.w3_0, desc.w3_1, desc.clipLo, desc.clipHi])
        append(desc.qLut)
        append(desc.dirLut)
        append(desc.tapOffsets)
        append(desc.thC)
        append(desc.thY)
        append(desc.ymMed)
        append(desc.ymFin)
        append(desc.gMed)
        append(desc.gFin)
        return bytes
    }

    private func cachedFrontierCube(_ desc: MetalFrontierCubeDesc) -> FrontierCubeBuffers? {
        guard desc.n1 >= 1,
              desc.idx.count == 3072,
              desc.base.count == 3072,
              desc.inv.count == 3072 else {
            return nil
        }
        let (n1Sq, ov1) = desc.n1.multipliedReportingOverflow(by: desc.n1)
        let (n1Cu, ov2) = n1Sq.multipliedReportingOverflow(by: desc.n1)
        let (expectedK, ov3) = n1Cu.multipliedReportingOverflow(by: 24)
        guard !ov1 && !ov2 && !ov3, desc.k.count == expectedK else {
            return nil
        }

        frontierCacheLock.lock()
        if let hit = frontierCubeCache[desc.cacheKey] {
            frontierCacheLock.unlock()
            return hit
        }
        frontierCacheLock.unlock()

        guard desc.idx.allSatisfy({ $0 >= 0 && Int($0) < desc.n1 }),
              let k = makeBuffer(desc.k),
              let idx = makeBuffer(desc.idx),
              let base = makeBuffer(desc.base),
              let inv = makeBuffer(desc.inv) else {
            return nil
        }
        let bufs = FrontierCubeBuffers(k: k, idx: idx, base: base, inv: inv, n1: desc.n1, outmax: desc.outmax)
        frontierCacheLock.lock()
        if frontierCubeCache.count >= 8 {
            frontierCubeCache.removeAll()
        }
        frontierCubeCache[desc.cacheKey] = bufs
        frontierCacheLock.unlock()
        return bufs
    }

    private func cachedFrontierStdtone(_ key: UInt64, lut: [Float]) -> MTLBuffer? {
        guard lut.count == 3072 else { return nil }
        frontierCacheLock.lock()
        if let hit = frontierStdtoneCache[key], Self.frontierBytesEqual(hit.storage, lut) {
            frontierCacheLock.unlock()
            return hit.buf
        }
        frontierCacheLock.unlock()

        guard let buf = makeBuffer(lut) else { return nil }
        frontierCacheLock.lock()
        if frontierStdtoneCache.count >= 8 {
            frontierStdtoneCache.removeAll()
        }
        frontierStdtoneCache[key] = FrontierStdtoneEntry(storage: lut, buf: buf)
        frontierCacheLock.unlock()
        return buf
    }

    private func cachedFrontierSharp(_ desc: MetalFrontierSharpDesc) -> FrontierSharpBuffers? {
        guard desc.w9.count == 5,
              !desc.qLut.isEmpty,
              desc.dirLut.count == 55 * 55,
              desc.tapOffsets.count == 480,
              desc.thC.count == 768,
              desc.thY.count == 256,
              desc.ymMed.count == 512,
              desc.ymFin.count == 512,
              desc.gMed.count == 1536,
              desc.gFin.count == 1536 else {
            return nil
        }
        let sig = Self.sharpSignature(desc)
        frontierCacheLock.lock()
        if let hit = frontierSharpCache[desc.cacheKey], Self.frontierBytesEqual(hit.descSignature, sig) {
            frontierCacheLock.unlock()
            return hit
        }
        frontierCacheLock.unlock()

        guard desc.qLut.allSatisfy({ $0 < 55 }),
              desc.dirLut.allSatisfy({ $0 < 8 }),
              desc.tapOffsets.allSatisfy({ $0 >= -4 && $0 <= 4 }),
              let qLut = makeBuffer(desc.qLut),
              let dirLut = makeBuffer(desc.dirLut),
              let tapOffsets = makeBuffer(desc.tapOffsets),
              let thC = makeBuffer(desc.thC),
              let thY = makeBuffer(desc.thY),
              let ymMed = makeBuffer(desc.ymMed),
              let ymFin = makeBuffer(desc.ymFin),
              let gMed = makeBuffer(desc.gMed),
              let gFin = makeBuffer(desc.gFin) else {
            return nil
        }
        let bufs = FrontierSharpBuffers(
            w9: (desc.w9[0], desc.w9[1], desc.w9[2], desc.w9[3], desc.w9[4]),
            w3_0: desc.w3_0,
            w3_1: desc.w3_1,
            clipLo: desc.clipLo,
            clipHi: desc.clipHi,
            qLutLen: desc.qLut.count,
            qLut: qLut,
            dirLut: dirLut,
            tapOffsets: tapOffsets,
            thC: thC,
            thY: thY,
            ymMed: ymMed,
            ymFin: ymFin,
            gMed: gMed,
            gFin: gFin,
            descSignature: sig
        )
        frontierCacheLock.lock()
        if frontierSharpCache.count >= 16 {
            frontierSharpCache.removeAll()
        }
        frontierSharpCache[desc.cacheKey] = bufs
        frontierCacheLock.unlock()
        return bufs
    }

    private static func mat9Tuple(_ m: [Float]?) -> (Float, Float, Float, Float, Float, Float, Float, Float, Float) {
        guard let m, m.count == 9 else {
            return (1, 0, 0, 0, 1, 0, 0, 0, 1)
        }
        return (m[0], m[1], m[2], m[3], m[4], m[5], m[6], m[7], m[8])
    }

    /// Executes Frontier's per-frame `chain_float -> hypertone -> sharp -> finish` pipeline
    /// in a single Metal command buffer from a pre-uploaded `post` buffer.
    public func renderFrontier(
        postBuf: MTLBuffer,
        params p: MetalFrontierRenderParams
    ) -> (u8: [UInt8]?, u16: [UInt16]?)? {
        let h = p.h
        let w = p.w
        guard h > 0, w > 0, p.needU8 || p.needU16 else { return nil }
        let n = h * w
        let f3Bytes = n * 3 * MemoryLayout<Float>.stride
        guard postBuf.length >= f3Bytes,
              p.aLut.count == 3 * p.aLen, p.bLut.count == 3 * p.bLen,
              p.aLen > 0, p.bLen > 0,
              p.stdtoneLut.count == 3072 else {
            return nil
        }

        guard let chainPSO = pso("frontierChainKernel"),
              let finishPSO = pso("frontierFinishKernel"),
              let c3dBufs = cachedFrontierCube(p.c3d),
              let outBufs = cachedFrontierCube(p.out),
              let stBuf = cachedFrontierStdtone(p.stdtoneKey, lut: p.stdtoneLut),
              let aBuf = makeBuffer(p.aLut),
              let bBuf = makeBuffer(p.bLut) else {
            return nil
        }

        let wantHt = (p.htTa != nil && !p.htTa!.isEmpty)
        let wantSharp = (p.sharp != nil && h > 12 && w > 12)

        var htLumaPSO: MTLComputePipelineState?
        var htIirHPSO: MTLComputePipelineState?
        var htIirVPSO: MTLComputePipelineState?
        var htApplyPSO: MTLComputePipelineState?
        var taBuf: MTLBuffer?
        if wantHt, let ta = p.htTa {
            guard let p0 = pso("frontierHtLumaKernel"),
                  let p1 = pso("frontierHtIirHKernel"),
                  let p2 = pso("frontierHtIirVKernel"),
                  let p3 = pso("frontierHtApplyKernel"),
                  let tb = makeBuffer(ta) else {
                return nil
            }
            htLumaPSO = p0
            htIirHPSO = p1
            htIirVPSO = p2
            htApplyPSO = p3
            taBuf = tb
        }

        var sLpf9VPSO: MTLComputePipelineState?
        var sLpf9HPSO: MTLComputePipelineState?
        var sLpf3HPSO: MTLComputePipelineState?
        var sLpf3VPSO: MTLComputePipelineState?
        var sClassifyPSO: MTLComputePipelineState?
        var sYmixPSO: MTLComputePipelineState?
        var sharpBufs: FrontierSharpBuffers?
        if wantSharp, let sd = p.sharp {
            guard let p0 = pso("frontierSharpLpf9VKernel"),
                  let p1 = pso("frontierSharpLpf9HKernel"),
                  let p2 = pso("frontierSharpLpf3HKernel"),
                  let p3 = pso("frontierSharpLpf3VKernel"),
                  let p4 = pso("frontierSharpClassifyKernel"),
                  let p5 = pso("frontierSharpYmixKernel"),
                  let sb = cachedFrontierSharp(sd) else {
                return nil
            }
            sLpf9VPSO = p0
            sLpf9HPSO = p1
            sLpf3HPSO = p2
            sLpf3VPSO = p3
            sClassifyPSO = p4
            sYmixPSO = p5
            sharpBufs = sb
        }

        frontierSemaphore.wait()
        defer { frontierSemaphore.signal() }

        var acquiredPrivate: [MTLBuffer] = []
        var acquiredShared: [MTLBuffer] = []
        defer {
            for b in acquiredPrivate { releaseBuffer(b, privateStorage: true) }
            for b in acquiredShared { releaseBuffer(b, privateStorage: false) }
        }

        func takePrivate(_ bytes: Int) -> MTLBuffer? {
            guard let b = acquireBuffer(minLength: bytes, privateStorage: true) else { return nil }
            acquiredPrivate.append(b)
            return b
        }
        func takeShared(_ bytes: Int) -> MTLBuffer? {
            guard let b = acquireBuffer(minLength: bytes, privateStorage: false) else { return nil }
            acquiredShared.append(b)
            return b
        }

        guard let x10Buf = takePrivate(f3Bytes) else { return nil }

        var yBuf: MTLBuffer?
        var yHBuf: MTLBuffer?
        var y2Buf: MTLBuffer?
        var extBuf: MTLBuffer?
        if wantHt {
            let f1Bytes = n * MemoryLayout<Float>.stride
            let extCount = max(h * (w + 3), (h + 3) * w)
            guard let b0 = takePrivate(f1Bytes),
                  let b1 = takePrivate(f1Bytes),
                  let b2 = takePrivate(f1Bytes),
                  let b3 = takePrivate(extCount * MemoryLayout<Float>.stride) else {
                return nil
            }
            yBuf = b0; yHBuf = b1; y2Buf = b2; extBuf = b3
        }

        var tmpP: MTLBuffer?
        var lp9P: MTLBuffer?
        var hp9P: MTLBuffer?
        var hp3P: MTLBuffer?
        var oriP: MTLBuffer?
        var x10SharpBuf: MTLBuffer?
        if wantSharp {
            guard let b0 = takePrivate(f3Bytes),
                  let b1 = takePrivate(f3Bytes),
                  let b2 = takePrivate(f3Bytes),
                  let b3 = takePrivate(f3Bytes),
                  let b4 = takePrivate(n * 3),
                  let b5 = takePrivate(f3Bytes) else {
                return nil
            }
            tmpP = b0; lp9P = b1; hp9P = b2; hp3P = b3; oriP = b4; x10SharpBuf = b5
        }

        let u8Bytes = n * 3
        let u16Bytes = n * 3 * MemoryLayout<UInt16>.stride
        let outU8Buf: MTLBuffer? = p.needU8 ? takeShared(u8Bytes) : nil
        let outU16Buf: MTLBuffer? = p.needU16 ? takeShared(u16Bytes) : nil
        if (p.needU8 && outU8Buf == nil) || (p.needU16 && outU16Buf == nil) {
            return nil
        }

        guard let cb = makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            return nil
        }

        func dispatch1D(_ state: MTLComputePipelineState, count: Int) {
            let tg = min(state.maxTotalThreadsPerThreadgroup, 256)
            enc.dispatchThreads(
                MTLSize(width: count, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: tg, height: 1, depth: 1)
            )
        }

        func dispatch3D(_ state: MTLComputePipelineState, w: Int, h: Int, d: Int) {
            let tw = min(16, max(1, state.threadExecutionWidth))
            let th = min(16, max(1, state.maxTotalThreadsPerThreadgroup / tw))
            enc.dispatchThreads(
                MTLSize(width: w, height: h, depth: d),
                threadsPerThreadgroup: MTLSize(width: tw, height: th, depth: 1)
            )
        }

        // 1. Chain stage
        var flags: UInt32 = 0
        if p.mid != nil { flags |= 1 }
        if p.feM != nil && p.feG != nil { flags |= 2 }
        if p.postM != nil { flags |= 4 }
        let feGVal = (p.feG?.count == 3) ? (p.feG![0], p.feG![1], p.feG![2]) : (1.0 as Float, 1.0 as Float, 1.0 as Float)
        var chainU = FrontierChainUniformsSwift(
            count: UInt32(n),
            aLen: UInt32(p.aLen),
            bLen: UInt32(p.bLen),
            flags: flags,
            x23: p.x23,
            mid0: p.mid?.0 ?? 0,
            mid1: p.mid?.1 ?? 0,
            mid2: p.mid?.2 ?? 0,
            feM: Self.mat9Tuple(p.feM),
            feG: feGVal,
            postM: Self.mat9Tuple(p.postM),
            _pad: 0
        )
        enc.setComputePipelineState(chainPSO)
        enc.setBuffer(postBuf, offset: 0, index: 0)
        enc.setBuffer(aBuf, offset: 0, index: 1)
        enc.setBuffer(bBuf, offset: 0, index: 2)
        enc.setBuffer(x10Buf, offset: 0, index: 3)
        enc.setBytes(&chainU, length: MemoryLayout<FrontierChainUniformsSwift>.stride, index: 4)
        dispatch1D(chainPSO, count: n)

        // 2. Hyper-Tone stage
        if wantHt,
           let htLumaPSO, let htIirHPSO, let htIirVPSO, let htApplyPSO,
           let yBuf, let yHBuf, let y2Buf, let extBuf, let taBuf, let ta = p.htTa {
            var htU = FrontierHtUniformsSwift(
                w: UInt32(w),
                h: UInt32(h),
                extN: 3,
                p: Float(96.0 / 128.0),
                g: Float(1.0 - 96.0 / 128.0),
                initS: Float(512.0 / 128.0),
                w0: 40.0,
                w1: 48.0,
                w2: 40.0,
                taLen: UInt32(ta.count)
            )
            enc.setComputePipelineState(htLumaPSO)
            enc.setBuffer(x10Buf, offset: 0, index: 0)
            enc.setBuffer(yBuf, offset: 0, index: 1)
            enc.setBytes(&htU, length: MemoryLayout<FrontierHtUniformsSwift>.stride, index: 2)
            dispatch1D(htLumaPSO, count: n)

            enc.setComputePipelineState(htIirHPSO)
            enc.setBuffer(yBuf, offset: 0, index: 0)
            enc.setBuffer(extBuf, offset: 0, index: 1)
            enc.setBuffer(yHBuf, offset: 0, index: 2)
            enc.setBytes(&htU, length: MemoryLayout<FrontierHtUniformsSwift>.stride, index: 3)
            dispatch1D(htIirHPSO, count: h)

            enc.setComputePipelineState(htIirVPSO)
            enc.setBuffer(yHBuf, offset: 0, index: 0)
            enc.setBuffer(extBuf, offset: 0, index: 1)
            enc.setBuffer(y2Buf, offset: 0, index: 2)
            enc.setBytes(&htU, length: MemoryLayout<FrontierHtUniformsSwift>.stride, index: 3)
            dispatch1D(htIirVPSO, count: w)

            enc.setComputePipelineState(htApplyPSO)
            enc.setBuffer(x10Buf, offset: 0, index: 0)
            enc.setBuffer(yBuf, offset: 0, index: 1)
            enc.setBuffer(y2Buf, offset: 0, index: 2)
            enc.setBuffer(taBuf, offset: 0, index: 3)
            enc.setBytes(&htU, length: MemoryLayout<FrontierHtUniformsSwift>.stride, index: 4)
            dispatch1D(htApplyPSO, count: n)
        }

        // 3. Hyper-Sharpness stage
        var finalX10Buf = x10Buf
        if wantSharp,
           let sLpf9VPSO, let sLpf9HPSO, let sLpf3HPSO, let sLpf3VPSO, let sClassifyPSO, let sYmixPSO,
           let sb = sharpBufs,
           let tmpP, let lp9P, let hp9P, let hp3P, let oriP, let x10SharpBuf {
            var su = FrontierSharpUniformsSwift(
                w: UInt32(w),
                h: UInt32(h),
                w9_0: sb.w9.0,
                w9_1: sb.w9.1,
                w9_2: sb.w9.2,
                w9_3: sb.w9.3,
                w9_4: sb.w9.4,
                w3_0: sb.w3_0,
                w3_1: sb.w3_1,
                clipLo: sb.clipLo,
                clipHi: sb.clipHi,
                qLutLen: UInt32(sb.qLutLen)
            )
            enc.setComputePipelineState(sLpf9VPSO)
            enc.setBuffer(x10Buf, offset: 0, index: 0)
            enc.setBuffer(tmpP, offset: 0, index: 1)
            enc.setBytes(&su, length: MemoryLayout<FrontierSharpUniformsSwift>.stride, index: 2)
            dispatch3D(sLpf9VPSO, w: w, h: h, d: 3)

            enc.setComputePipelineState(sLpf9HPSO)
            enc.setBuffer(x10Buf, offset: 0, index: 0)
            enc.setBuffer(tmpP, offset: 0, index: 1)
            enc.setBuffer(lp9P, offset: 0, index: 2)
            enc.setBuffer(hp9P, offset: 0, index: 3)
            enc.setBytes(&su, length: MemoryLayout<FrontierSharpUniformsSwift>.stride, index: 4)
            dispatch3D(sLpf9HPSO, w: w, h: h, d: 3)

            enc.setComputePipelineState(sLpf3HPSO)
            enc.setBuffer(x10Buf, offset: 0, index: 0)
            enc.setBuffer(tmpP, offset: 0, index: 1)
            enc.setBytes(&su, length: MemoryLayout<FrontierSharpUniformsSwift>.stride, index: 2)
            dispatch3D(sLpf3HPSO, w: w, h: h, d: 3)

            enc.setComputePipelineState(sLpf3VPSO)
            enc.setBuffer(x10Buf, offset: 0, index: 0)
            enc.setBuffer(tmpP, offset: 0, index: 1)
            enc.setBuffer(hp3P, offset: 0, index: 2)
            enc.setBytes(&su, length: MemoryLayout<FrontierSharpUniformsSwift>.stride, index: 3)
            dispatch3D(sLpf3VPSO, w: w, h: h, d: 3)

            enc.setComputePipelineState(sClassifyPSO)
            enc.setBuffer(hp9P, offset: 0, index: 0)
            enc.setBuffer(sb.qLut, offset: 0, index: 1)
            enc.setBuffer(sb.dirLut, offset: 0, index: 2)
            enc.setBuffer(oriP, offset: 0, index: 3)
            enc.setBytes(&su, length: MemoryLayout<FrontierSharpUniformsSwift>.stride, index: 4)
            dispatch3D(sClassifyPSO, w: w, h: h, d: 3)

            enc.setComputePipelineState(sYmixPSO)
            enc.setBuffer(x10Buf, offset: 0, index: 0)
            enc.setBuffer(lp9P, offset: 0, index: 1)
            enc.setBuffer(hp9P, offset: 0, index: 2)
            enc.setBuffer(hp3P, offset: 0, index: 3)
            enc.setBuffer(oriP, offset: 0, index: 4)
            enc.setBuffer(sb.tapOffsets, offset: 0, index: 5)
            enc.setBuffer(sb.thC, offset: 0, index: 6)
            enc.setBuffer(sb.thY, offset: 0, index: 7)
            enc.setBuffer(sb.ymMed, offset: 0, index: 8)
            enc.setBuffer(sb.ymFin, offset: 0, index: 9)
            enc.setBuffer(sb.gMed, offset: 0, index: 10)
            enc.setBuffer(sb.gFin, offset: 0, index: 11)
            enc.setBuffer(x10SharpBuf, offset: 0, index: 12)
            enc.setBytes(&su, length: MemoryLayout<FrontierSharpUniformsSwift>.stride, index: 13)
            dispatch3D(sYmixPSO, w: w, h: h, d: 3)

            finalX10Buf = x10SharpBuf
        }

        // 4. Finish stage (STDTONE + CHROMA + COLOR3D + OUT -> U8/U16)
        var finU = FrontierFinishUniformsSwift(
            count: UInt32(n),
            hasCm: (p.cm != nil) ? 1 : 0,
            c3dN1: UInt32(c3dBufs.n1),
            outN1: UInt32(outBufs.n1),
            c3dOutmax: c3dBufs.outmax,
            outOutmax: outBufs.outmax,
            writeU8: p.needU8 ? 1 : 0,
            writeU16: p.needU16 ? 1 : 0,
            cm: Self.mat9Tuple(p.cm),
            _pad: (0, 0, 0)
        )
        enc.setComputePipelineState(finishPSO)
        enc.setBuffer(finalX10Buf, offset: 0, index: 0)
        enc.setBuffer(stBuf, offset: 0, index: 1)
        enc.setBuffer(c3dBufs.k, offset: 0, index: 2)
        enc.setBuffer(c3dBufs.idx, offset: 0, index: 3)
        enc.setBuffer(c3dBufs.base, offset: 0, index: 4)
        enc.setBuffer(c3dBufs.inv, offset: 0, index: 5)
        enc.setBuffer(outBufs.k, offset: 0, index: 6)
        enc.setBuffer(outBufs.idx, offset: 0, index: 7)
        enc.setBuffer(outBufs.base, offset: 0, index: 8)
        enc.setBuffer(outBufs.inv, offset: 0, index: 9)
        enc.setBuffer(outU8Buf ?? dummyBuffer, offset: 0, index: 10)
        enc.setBuffer(outU16Buf ?? dummyBuffer, offset: 0, index: 11)
        enc.setBytes(&finU, length: MemoryLayout<FrontierFinishUniformsSwift>.stride, index: 12)
        dispatch1D(finishPSO, count: n)

        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else {
            return nil
        }

        var resU8: [UInt8]? = nil
        if let buf = outU8Buf {
            var arr = [UInt8](repeating: 0, count: u8Bytes)
            arr.withUnsafeMutableBytes { dst in
                _ = memcpy(dst.baseAddress!, buf.contents(), u8Bytes)
            }
            resU8 = arr
        }
        var resU16: [UInt16]? = nil
        if let buf = outU16Buf {
            var arr = [UInt16](repeating: 0, count: n * 3)
            arr.withUnsafeMutableBytes { dst in
                _ = memcpy(dst.baseAddress!, buf.contents(), u16Bytes)
            }
            resU16 = arr
        }
        return (resU8, resU16)
    }
}
