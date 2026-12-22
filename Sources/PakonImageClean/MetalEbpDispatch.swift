import Foundation
import Metal
import PakonImageCore
import PakonImageMetal

extension MetalEngine {
    public func applyEbpGainGamma(f: inout EbpFPlanes, params p: HqParams, lossModel: Bool) -> Bool {
        let count = f.w * f.h
        let fBytes = count * 4
        guard let ebpGainGammaPSO = pso("ebpGainGammaKernel"),
              f.w > 0, f.h > 0, f.p.count == 3,
              f.p[0].count == count, f.p[1].count == count, f.p[2].count == count,
              let rBuf = acquireBuffer(minLength: fBytes, privateStorage: false),
              let gBuf = acquireBuffer(minLength: fBytes, privateStorage: false),
              let bBuf = acquireBuffer(minLength: fBytes, privateStorage: false) else {
            MetalEngine.logFallbackOnce("applyEbpGainGamma: resource allocation or PSO unavailable")
            return false
        }
        defer {
            releaseBuffer(rBuf, privateStorage: false)
            releaseBuffer(gBuf, privateStorage: false)
            releaseBuffer(bBuf, privateStorage: false)
        }
        f.p[0].withUnsafeBytes { _ = memcpy(rBuf.contents(), $0.baseAddress!, fBytes) }
        f.p[1].withUnsafeBytes { _ = memcpy(gBuf.contents(), $0.baseAddress!, fBytes) }
        f.p[2].withUnsafeBytes { _ = memcpy(bBuf.contents(), $0.baseAddress!, fBytes) }
        struct EbpUniforms {
            var count: UInt32
            var hasKnee: UInt32
            var shrink: UInt32
            var off0: Float, off1: Float, off2: Float
            var s0: Float, s1: Float, s2: Float
            var l2: Float, h2: Float, tl: Float, th: Float, k1: Float, k2: Float
            var p: Float
            var gamma: Float
        }
        let kn = p.gain.knee ?? [0, 0, 0, 0, 1, 1]
        var uni = EbpUniforms(
            count: UInt32(count),
            hasKnee: p.gain.knee != nil ? 1 : 0,
            shrink: lossModel ? 1 : 0,
            off0: Float(p.gain.off[0]), off1: Float(p.gain.off[1]), off2: Float(p.gain.off[2]),
            s0: Float(p.gain.s[0]), s1: Float(p.gain.s[1]), s2: Float(p.gain.s[2]),
            l2: Float(kn[0]), h2: Float(kn[1]), tl: Float(kn[2]), th: Float(kn[3]), k1: Float(kn[4]), k2: Float(kn[5]),
            p: Float(p.gain.p),
            gamma: Float(p.gamma)
        )
        guard dispatch1D(ebpGainGammaPSO, count: count, encode: { enc in
            enc.setBuffer(rBuf, offset: 0, index: 0)
            enc.setBuffer(gBuf, offset: 0, index: 1)
            enc.setBuffer(bBuf, offset: 0, index: 2)
            enc.setBytes(&uni, length: MemoryLayout<EbpUniforms>.stride, index: 3)
        }) else {
            MetalEngine.logFallbackOnce("applyEbpGainGamma: command buffer failed")
            return false
        }

        for (c, buf) in [rBuf, gBuf, bBuf].enumerated() {
            let ptr = buf.contents().bindMemory(to: Float.self, capacity: count)
            f.p[c].withUnsafeMutableBufferPointer { dst in
                _ = memcpy(dst.baseAddress!, ptr, count * 4)
            }
        }
        return true
    }
}
