import Foundation
import Metal
import PakonImageCore
import PakonImageMetal

extension MetalEngine {
    public func renderSlide(
        rgb: ImageU16,
        slidePath sp: SlidePath,
        densityLut: [Float],
        flare: [Float]?,
        adj: Adjust?,
        table: Table3D
    ) -> ImageU16? {
        let h = rgb.rows, w = rgb.cols
        let count = w * h
        let n3 = count * 3
        let u16Bytes = n3 * 2
        let f4Bytes = count * 16
        let sharp = adj?.sharpAmount ?? 0
        guard let slidePSO = pso(sharp > 0 ? "renderSlideToF4Kernel" : "renderSlideKernel"),
              w > 0, h > 0, rgb.channels == 3, rgb.data.count == n3,
              densityLut.count >= 65536,
              table.n >= 2, table.data4.count == table.n * table.n * table.n,
              let imgBuf = acquireBuffer(minLength: u16Bytes, privateStorage: false),
              let dLutBuf = cachedFloatBuffer(densityLut),
              let in0 = cachedDoubleAsFloatBuffer(sp.link.inp[0]),
              let in1 = cachedDoubleAsFloatBuffer(sp.link.inp[1]),
              let in2 = cachedDoubleAsFloatBuffer(sp.link.inp[2]),
              let clutTex = cachedTableTexture(sp.link.clut),
              let out0 = cachedDoubleAsFloatBuffer(sp.link.outp[0]),
              let out1 = cachedDoubleAsFloatBuffer(sp.link.outp[1]),
              let out2 = cachedDoubleAsFloatBuffer(sp.link.outp[2]),
              let tblTex = cachedTableTexture(table) else {
            MetalEngine.logFallbackOnce("renderSlide: resource allocation or PSO unavailable")
            return nil
        }
        defer { releaseBuffer(imgBuf, privateStorage: false) }

        var f4Buf: MTLBuffer?
        var unsharpPSO: MTLComputePipelineState?
        if sharp > 0 {
            guard let uPSO = pso("unsharpAndLutKernel"),
                  let fBuf = acquireBuffer(minLength: f4Bytes, privateStorage: true) else {
                MetalEngine.logFallbackOnce("renderSlide: unsharp buffer or PSO unavailable")
                return nil
            }
            unsharpPSO = uPSO
            f4Buf = fBuf
        }
        defer {
            if let f = f4Buf { releaseBuffer(f, privateStorage: true) }
        }

        struct SlideUniforms {
            var w: UInt32
            var h: UInt32
            var clutN: UInt32
            var tblN: UInt32
            var inNm1_0: UInt32; var inNm1_1: UInt32; var inNm1_2: UInt32
            var outNm1_0: UInt32; var outNm1_1: UInt32; var outNm1_2: UInt32
            var hasContrast: UInt32
            var hasOff: UInt32
            var flare0: Float; var flare1: Float; var flare2: Float
            var ck: Float
            var pivot: Float
            var off0: Float; var off1: Float; var off2: Float
            var hasZone: UInt32
            var _padZone: UInt32
            var zoneLights: Float; var zoneDarks: Float
            var zoneWhites: Float; var zoneBlacks: Float
            var hi0: Float; var hi1: Float; var hi2: Float
            var sh0: Float; var sh1: Float; var sh2: Float
        }

        let off = adj?.offsets ?? (0, 0, 0)
        let hasOff = off.0 != 0 || off.1 != 0 || off.2 != 0
        let zone = adj?.zoneAdjust ?? .zero
        let contrast = adj?.contrast ?? 0
        let ck = Float(1000.0 + Double(contrast) / 2.0) * 0.001
        let (flatMat, _) = packMatrix(sp.posMatrix)
        var uni = SlideUniforms(
            w: UInt32(w), h: UInt32(h),
            clutN: UInt32(sp.link.clut.n), tblN: UInt32(table.n),
            inNm1_0: UInt32(sp.link.inp[0].count - 1),
            inNm1_1: UInt32(sp.link.inp[1].count - 1),
            inNm1_2: UInt32(sp.link.inp[2].count - 1),
            outNm1_0: UInt32(sp.link.outp[0].count - 1),
            outNm1_1: UInt32(sp.link.outp[1].count - 1),
            outNm1_2: UInt32(sp.link.outp[2].count - 1),
            hasContrast: contrast != 0 ? 1 : 0,
            hasOff: hasOff ? 1 : 0,
            flare0: flare?[0] ?? 0, flare1: flare?[1] ?? 0, flare2: flare?[2] ?? 0,
            ck: ck, pivot: Colour.contrastPivot,
            off0: off.0, off1: off.1, off2: off.2,
            hasZone: zone.isActive ? 1 : 0,
            _padZone: 0,
            zoneLights: zone.lights, zoneDarks: zone.darks,
            zoneWhites: zone.whites, zoneBlacks: zone.blacks,
            hi0: zone.hi0, hi1: zone.hi1, hi2: zone.hi2,
            sh0: zone.sh0, sh1: zone.sh1, sh2: zone.sh2
        )

        rgb.data.withUnsafeBytes { raw in
            _ = memcpy(imgBuf.contents(), raw.baseAddress!, u16Bytes)
        }

        guard let cb = makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            MetalEngine.logFallbackOnce("renderSlide: command buffer/encoder unavailable")
            return nil
        }
        let grid2D = MTLSize(width: w, height: h, depth: 1)
        let tg2D = MTLSize(width: 16, height: 16, depth: 1)
        enc.setComputePipelineState(slidePSO)
        enc.setBuffer(imgBuf, offset: 0, index: 0)
        enc.setBuffer(dLutBuf, offset: 0, index: 1)
        enc.setBuffer(in0, offset: 0, index: 2)
        enc.setBuffer(in1, offset: 0, index: 3)
        enc.setBuffer(in2, offset: 0, index: 4)
        enc.setTexture(clutTex, index: 0)
        enc.setBuffer(out0, offset: 0, index: 6)
        enc.setBuffer(out1, offset: 0, index: 7)
        enc.setBuffer(out2, offset: 0, index: 8)
        if let fBuf = f4Buf {
            enc.setBuffer(fBuf, offset: 0, index: 9)
        } else {
            enc.setTexture(tblTex, index: 1)
        }
        flatMat.withUnsafeBytes { raw in enc.setBytes(raw.baseAddress!, length: raw.count, index: 10) }
        enc.setBytes(&uni, length: MemoryLayout<SlideUniforms>.stride, index: 11)
        enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)

        if let uPSO = unsharpPSO, let fBuf = f4Buf {
            var uUni = UnsharpLutUniforms(
                w: UInt32(w), h: UInt32(h), tableN: UInt32(table.n),
                grey: 0, sharp: sharp, _pad0: 0, _pad1: 0, _pad2: 0
            )
            let tgCount = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)
            enc.setComputePipelineState(uPSO)
            enc.setBuffer(fBuf, offset: 0, index: 0)
            enc.setBuffer(imgBuf, offset: 0, index: 1)
            enc.setTexture(tblTex, index: 0)
            enc.setBytes(&uUni, length: MemoryLayout<UnsharpLutUniforms>.stride, index: 3)
            enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tg2D)
        }

        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else {
            MetalEngine.logFallbackOnce("renderSlide: command buffer failed (\(cb.error?.localizedDescription ?? "status \(cb.status.rawValue)"))")
            return nil
        }

        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dst, initializedCount in
            let ptr = imgBuf.contents().bindMemory(to: UInt16.self, capacity: n3)
            _ = memcpy(dst.baseAddress!, ptr, u16Bytes)
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }
}
