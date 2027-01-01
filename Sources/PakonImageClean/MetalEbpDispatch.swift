import Foundation
import Metal
import PakonImageCore
import PakonImageMetal

extension MetalEngine {
    package func applyEbpGainGamma(f: inout EbpFPlanes, params p: HqParams, lossModel: Bool) -> Bool {
        let count = f.w * f.h
        guard let ebpGainGammaPSO = pso("ebpGainGammaKernel"),
              f.w > 0, f.h > 0, f.p.count == 3,
              f.p[0].count == count, f.p[1].count == count, f.p[2].count == count,
              let rLease = leaseSharedBuffer(uploading: f.p[0]),
              let gLease = leaseSharedBuffer(uploading: f.p[1]),
              let bLease = leaseSharedBuffer(uploading: f.p[2]) else {
            MetalEngine.logFallbackOnce("applyEbpGainGamma: resource allocation or PSO unavailable")
            return false
        }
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
        guard dispatch1D(ebpGainGammaPSO, count: count, label: "applyEbpGainGamma", encode: { enc in
            enc.setBuffer(rLease.buffer, offset: 0, index: 0)
            enc.setBuffer(gLease.buffer, offset: 0, index: 1)
            enc.setBuffer(bLease.buffer, offset: 0, index: 2)
            enc.setBytes(&uni, length: MemoryLayout<EbpUniforms>.stride, index: 3)
        }) else {
            return false
        }

        rLease.download(into: &f.p[0])
        gLease.download(into: &f.p[1])
        bLease.download(into: &f.p[2])
        return true
    }
}
