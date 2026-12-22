import Foundation
import Metal
import PakonImageCore
import PakonImageMetal

extension MetalEngine {
    private func runICEPipeline(
        w: Int,
        h: Int,
        params p: ICE.IceParams,
        rgbBuf: MTLBuffer,
        irBuf: MTLBuffer,
        isU16: Bool,
        needMask: Bool = true
    ) -> [Bool]? {
        let n = w * h
        iceSemaphoreWait()
        defer { iceSemaphoreSignal() }

        guard let scratch = acquireIceScratch(pixelCount: n) else {
            MetalEngine.logFallbackOnce("ICE: scratch buffer allocation failed")
            return nil
        }
        defer { releaseIceScratch(scratch) }

        let colExtraBuf: MTLBuffer
        let hasColExtra: Bool
        if !p.colExtra.isEmpty {
            let byteLen = p.colExtra.count * MemoryLayout<Float>.stride
            guard let cb = acquireBuffer(minLength: byteLen, privateStorage: false) else {
                MetalEngine.logFallbackOnce("ICE: colExtra buffer allocation failed")
                return nil
            }
            p.colExtra.withUnsafeBytes { raw in
                _ = memcpy(cb.contents(), raw.baseAddress!, raw.count)
            }
            colExtraBuf = cb
            hasColExtra = true
        } else {
            colExtraBuf = dummyBuffer
            hasColExtra = false
        }
        defer { if hasColExtra { releaseBuffer(colExtraBuf, privateStorage: false) } }

        let doneBuf: MTLBuffer
        if needMask {
            guard let db = acquireBuffer(minLength: n, privateStorage: false) else {
                MetalEngine.logFallbackOnce("ICE: done buffer allocation failed")
                return nil
            }
            doneBuf = db
        } else {
            doneBuf = dummyBuffer
        }
        defer { if needMask { releaseBuffer(doneBuf, privateStorage: false) } }

        guard let cb = makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            MetalEngine.logFallbackOnce("ICE: command buffer/encoder unavailable")
            return nil
        }

        struct IceGateUniforms {
            var count: UInt32
            var c: Float
            var den: Float
            var theta: Float
        }
        struct IceConfUniforms {
            var w: UInt32
            var h: UInt32
            var min3: UInt32
            var colExtraLen: UInt32
            var rampBias: Float
            var rampS: Float
        }
        struct IceMaskUniforms {
            var w: UInt32
            var h: UInt32
            var phi: Float
        }
        struct IceDimUniforms {
            var w: UInt32
            var h: UInt32
        }
        struct IceRebuildUniforms {
            var w: UInt32
            var h: UInt32
            var crossBeta: UInt32
            var writeDone: UInt32
            var irRef: Float
            var etaLo: Float
            var etaHi: Float
        }

        var gUni = IceGateUniforms(count: UInt32(n), c: Float(p.c), den: Float(1.0 - p.c), theta: Float(p.theta))
        var cUni = IceConfUniforms(
            w: UInt32(w),
            h: UInt32(h),
            min3: p.min3 ? 1 : 0,
            colExtraLen: UInt32(p.colExtra.count),
            rampBias: Float(p.rampBias),
            rampS: Float(p.rampS)
        )
        var mUni = IceMaskUniforms(w: UInt32(w), h: UInt32(h), phi: Float(p.phi))
        var dUni = IceDimUniforms(w: UInt32(w), h: UInt32(h))
        var rUni = IceRebuildUniforms(
            w: UInt32(w),
            h: UInt32(h),
            crossBeta: p.crossBeta ? 1 : 0,
            writeDone: needMask ? 1 : 0,
            irRef: Float(p.irRef),
            etaLo: Float(p.eta.0),
            etaHi: Float(p.eta.1)
        )

        let grid2D = MTLSize(width: w, height: h, depth: 1)
        let tg2D = MTLSize(width: 16, height: 16, depth: 1)
        let tgCount2D = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)

        // 1. Density + Gate -> lvPL3 (float4: g, d0, d1, d2)
        guard let gatePSO = pso(isU16 ? "iceDensityGateU16Kernel" : "iceDensityGateF32Kernel"),
              let confPSO = pso("iceConfidenceAndWeightKernel"),
              let maskPSO = pso("iceDecideMaskKernel"),
              let lv0PSO = pso("iceLevel0Kernel"),
              let lv1PSO = pso("iceLevel1Kernel"),
              let lv2PSO = pso("iceLevel2TentKernel"),
              let rebuildPSO = pso(isU16 ? "iceRebuildU16Kernel" : "iceRebuildF32Kernel") else {
            MetalEngine.logFallbackOnce("ICE: required PSO unavailable")
            return nil
        }
        enc.setComputePipelineState(gatePSO)
        enc.setBuffer(rgbBuf, offset: 0, index: 0)
        enc.setBuffer(irBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.lvPL3, offset: 0, index: 2)
        enc.setBytes(&gUni, length: MemoryLayout<IceGateUniforms>.stride, index: 3)
        let gateTg = min(gatePSO.maxTotalThreadsPerThreadgroup, 256)
        enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: gateTg, height: 1, depth: 1))

        // 2. Confidence (fused 3x3 min + weight, 18x18 tiled TG memory) + weighted planes (wg, wd0..2)
        enc.setComputePipelineState(confPSO)
        enc.setBuffer(scratch.lvPL3, offset: 0, index: 0)
        enc.setBuffer(colExtraBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 2)
        enc.setBuffer(scratch.wPackBuf, offset: 0, index: 3)
        enc.setBytes(&cUni, length: MemoryLayout<IceConfUniforms>.stride, index: 4)
        enc.dispatchThreadgroups(tgCount2D, threadsPerThreadgroup: tg2D)

        // 3. Decide Mask (24x24 tiled TG memory)
        enc.setComputePipelineState(maskPSO)
        enc.setBuffer(scratch.lvPL3, offset: 0, index: 0)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.maskBuf, offset: 0, index: 2)
        enc.setBytes(&mUni, length: MemoryLayout<IceMaskUniforms>.stride, index: 3)
        enc.dispatchThreadgroups(tgCount2D, threadsPerThreadgroup: tg2D)

        // 4. Level 0 Octagon (69 taps, 24x24 tiled TG memory) + normalize -> lvPL0
        enc.setComputePipelineState(lv0PSO)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 0)
        enc.setBuffer(scratch.wPackBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.lvPL0, offset: 0, index: 2)
        enc.setBytes(&dUni, length: MemoryLayout<IceDimUniforms>.stride, index: 3)
        enc.dispatchThreadgroups(tgCount2D, threadsPerThreadgroup: tg2D)

        // 5. Level 1 Octagon (21 taps, 20x20 tiled TG memory) + normalize -> c1, lvPL1
        enc.setComputePipelineState(lv1PSO)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 0)
        enc.setBuffer(scratch.wPackBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.c1Buf, offset: 0, index: 2)
        enc.setBuffer(scratch.lvPL1, offset: 0, index: 3)
        enc.setBytes(&dUni, length: MemoryLayout<IceDimUniforms>.stride, index: 4)
        enc.dispatchThreadgroups(tgCount2D, threadsPerThreadgroup: tg2D)

        // 6. Level 2 Tent3 (3x3, 18x18 tiled TG memory) + normalize -> c2, lvPL2
        enc.setComputePipelineState(lv2PSO)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 0)
        enc.setBuffer(scratch.wPackBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.c2Buf, offset: 0, index: 2)
        enc.setBuffer(scratch.lvPL2, offset: 0, index: 3)
        enc.setBytes(&dUni, length: MemoryLayout<IceDimUniforms>.stride, index: 4)
        enc.dispatchThreadgroups(tgCount2D, threadsPerThreadgroup: tg2D)

        // 7. Rebuild (fused bands + crossMinMax on masked pixels only) -> rgbBuf in-place + doneBuf
        enc.setComputePipelineState(rebuildPSO)
        enc.setBuffer(rgbBuf, offset: 0, index: 0)
        enc.setBuffer(doneBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.maskBuf, offset: 0, index: 2)
        enc.setBuffer(scratch.c1Buf, offset: 0, index: 3)
        enc.setBuffer(scratch.c2Buf, offset: 0, index: 4)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 5)
        enc.setBuffer(scratch.lvPL0, offset: 0, index: 6)
        enc.setBuffer(scratch.lvPL1, offset: 0, index: 7)
        enc.setBuffer(scratch.lvPL2, offset: 0, index: 8)
        enc.setBuffer(scratch.lvPL3, offset: 0, index: 9)
        enc.setBytes(&rUni, length: MemoryLayout<IceRebuildUniforms>.stride, index: 10)
        enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)

        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else {
            MetalEngine.logFallbackOnce("ICE: command buffer failed (\(cb.error?.localizedDescription ?? "status \(cb.status.rawValue)"))")
            return nil
        }

        if !needMask {
            return []
        }
        let donePtr = doneBuf.contents().bindMemory(to: UInt8.self, capacity: n)
        return [Bool](unsafeUninitializedCapacity: n) { dst, initializedCount in
            if let base = dst.baseAddress {
                for i in 0..<n { base[i] = donePtr[i] != 0 }
            }
            initializedCount = n
        }
    }

    public func cleanICE(rgb: ImageF32, ir: PlaneF32, dpi: UInt32, metering: Double, colNoise: [Float], needMask: Bool = true) -> (ImageF32, [Bool])? {
        let h = ir.rows, w = ir.cols, n = w * h
        guard h > 0, w > 0 else { return (rgb, needMask ? [Bool](repeating: false, count: max(0, n)) : []) }
        guard rgb.rows == h, rgb.cols == w, rgb.channels == 3,
              rgb.data.count == n * 3, ir.data.count == n else {
            return nil
        }

        let rh = h / 4, rw = w / 4
        var red4 = PlaneF32(rows: rh, cols: rw)
        var ir4 = PlaneF32(rows: rh, cols: rw)
        if rh > 0 && rw > 0 {
            rgb.data.withUnsafeBufferPointer { rBuf in
                ir.data.withUnsafeBufferPointer { iBuf in
                    red4.data.withUnsafeMutableBufferPointer { r4Buf in
                        ir4.data.withUnsafeMutableBufferPointer { i4Buf in
                            guard let rSrc = rBuf.baseAddress, let iSrc = iBuf.baseAddress,
                                  let rDst = r4Buf.baseAddress, let iDst = i4Buf.baseAddress else { return }
                            parallelRows(rh) { i in
                                let dstOff = i * rw
                                let y0 = 4 * i
                                for j in 0..<rw {
                                    let x0 = 4 * j
                                    var sr: Float = 0, si: Float = 0
                                    for dy in 0..<4 {
                                        let rowBase = (y0 + dy) * w + x0
                                        var rRow: Float = 0, iRow: Float = 0
                                        for dx in 0..<4 {
                                            let idx = rowBase + dx
                                            rRow += rSrc[3 * idx]
                                            iRow += iSrc[idx]
                                        }
                                        sr += rRow
                                        si += iRow
                                    }
                                    rDst[dstOff + j] = sr * 0.0625
                                    iDst[dstOff + j] = si * 0.0625
                                }
                            }
                        }
                    }
                }
            }
        }
        guard let cal = ICE.calibrate(red: red4, ir: ir4) else {
            return (rgb, [Bool](repeating: false, count: n))
        }
        let p = ICE.IceParams(cal: cal, dpi: dpi, metering: metering, colNoise: colNoise)

        guard let rgbBuf = makeBuffer(rgb.data),
              let irBuf = makeBuffer(ir.data) else {
            MetalEngine.logFallbackOnce("cleanICE: input buffer allocation failed")
            return nil
        }

        guard let outDone = runICEPipeline(w: w, h: h, params: p, rgbBuf: rgbBuf, irBuf: irBuf, isU16: false, needMask: needMask) else {
            return nil
        }

        let n3 = n * 3
        let outData = [Float](unsafeUninitializedCapacity: n3) { dst, initializedCount in
            let ptr = rgbBuf.contents().bindMemory(to: Float.self, capacity: n3)
            _ = memcpy(dst.baseAddress!, ptr, n3 * 4)
            initializedCount = n3
        }
        return (ImageF32(rows: h, cols: w, channels: 3, data: outData), outDone)
    }

    public func cleanICEU16(raw: ImageU16, ir: PlaneU16, dpi: UInt32, metering: Double, colNoise: [Float], needMask: Bool = true) -> (ImageU16, [Bool])? {
        let h = ir.rows, w = ir.cols, n = w * h
        guard h > 0, w > 0 else { return (raw, needMask ? [Bool](repeating: false, count: max(0, n)) : []) }
        guard raw.rows == h, raw.cols == w, raw.channels == 3,
              raw.data.count == n * 3, ir.data.count == n else {
            return nil
        }

        let rh = h / 4, rw = w / 4
        var red4 = PlaneF32(rows: rh, cols: rw)
        var ir4 = PlaneF32(rows: rh, cols: rw)
        if rh > 0 && rw > 0 {
            raw.data.withUnsafeBufferPointer { rBuf in
                ir.data.withUnsafeBufferPointer { iBuf in
                    red4.data.withUnsafeMutableBufferPointer { r4Buf in
                        ir4.data.withUnsafeMutableBufferPointer { i4Buf in
                            guard let rSrc = rBuf.baseAddress, let iSrc = iBuf.baseAddress,
                                  let rDst = r4Buf.baseAddress, let iDst = i4Buf.baseAddress else { return }
                            parallelRows(rh) { i in
                                let dstOff = i * rw
                                let y0 = 4 * i
                                for j in 0..<rw {
                                    let x0 = 4 * j
                                    var sr: Float = 0, si: Float = 0
                                    for dy in 0..<4 {
                                        let rowBase = (y0 + dy) * w + x0
                                        var rRow: Float = 0, iRow: Float = 0
                                        for dx in 0..<4 {
                                            let idx = rowBase + dx
                                            let rv = Float(rSrc[3 * idx]) - rawBlack
                                            rRow += min(max(rv, 0.0), 65535.0)
                                            iRow += Float(iSrc[idx])
                                        }
                                        sr += rRow
                                        si += iRow
                                    }
                                    rDst[dstOff + j] = sr * 0.0625
                                    iDst[dstOff + j] = si * 0.0625
                                }
                            }
                        }
                    }
                }
            }
        }
        guard let cal = ICE.calibrate(red: red4, ir: ir4) else {
            let minU16 = UInt16(rawBlack)
            let clamped = raw.data.map { $0 < minU16 ? minU16 : $0 }
            return (ImageU16(rows: h, cols: w, channels: 3, data: clamped), needMask ? [Bool](repeating: false, count: n) : [])
        }
        let p = ICE.IceParams(cal: cal, dpi: dpi, metering: metering, colNoise: colNoise)

        let n3 = n * 3
        let rgbBytes = n3 * 2
        let irBytes = n * 2
        guard let rgbBuf = acquireBuffer(minLength: rgbBytes, privateStorage: false),
              let irBuf = acquireBuffer(minLength: irBytes, privateStorage: false) else {
            MetalEngine.logFallbackOnce("cleanICEU16: input buffer allocation failed")
            return nil
        }
        defer {
            releaseBuffer(rgbBuf, privateStorage: false)
            releaseBuffer(irBuf, privateStorage: false)
        }
        raw.data.withUnsafeBytes { _ = memcpy(rgbBuf.contents(), $0.baseAddress!, rgbBytes) }
        ir.data.withUnsafeBytes { _ = memcpy(irBuf.contents(), $0.baseAddress!, irBytes) }

        guard let outDone = runICEPipeline(w: w, h: h, params: p, rgbBuf: rgbBuf, irBuf: irBuf, isU16: true, needMask: needMask) else {
            return nil
        }

        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dst, initializedCount in
            let ptr = rgbBuf.contents().bindMemory(to: UInt16.self, capacity: n3)
            _ = memcpy(dst.baseAddress!, ptr, rgbBytes)
            initializedCount = n3
        }
        return (ImageU16(rows: h, cols: w, channels: 3, data: outData), outDone)
    }
}
