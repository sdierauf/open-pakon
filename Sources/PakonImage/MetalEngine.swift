import Foundation
import Metal

public final class MetalEngine {
    public static let shared: MetalEngine? = MetalEngine()

    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let flatFieldPSO: MTLComputePipelineState
    private let renderOemPSO: MTLComputePipelineState
    private let ebpGainGammaPSO: MTLComputePipelineState
    private let iceDensityGateF32PSO: MTLComputePipelineState
    private let iceDensityGateU16PSO: MTLComputePipelineState
    private let iceConfidenceAndWeightPSO: MTLComputePipelineState
    private let iceDecideMaskPSO: MTLComputePipelineState
    private let iceLevel0PSO: MTLComputePipelineState
    private let iceLevel1PSO: MTLComputePipelineState
    private let iceLevel2TentPSO: MTLComputePipelineState
    private let iceRebuildF32PSO: MTLComputePipelineState
    private let iceRebuildU16PSO: MTLComputePipelineState
    private let nraStarPSO: MTLComputePipelineState

    private let dummyBuf: MTLBuffer
    private let cacheLock = NSLock()
    private var lutCache: [(storage: [Float], ptr: UnsafePointer<Float>, buf: MTLBuffer)] = []
    private var tableCache: [(storage: [SIMD4<Float>], ptr: UnsafePointer<SIMD4<Float>>, n: Int, buf: MTLBuffer)] = []
    private var nraSigmaCache: [(storage: [[Int16]], p0: UnsafePointer<Int16>, p1: UnsafePointer<Int16>, p2: UnsafePointer<Int16>, buf: MTLBuffer)] = []

    private let iceSemaphore = DispatchSemaphore(value: 2)
    private let icePoolLock = NSLock()
    private var icePool: [IceScratch] = []

    private static let nraRecip: [UInt32] = (0...40).map { (k: Int) -> UInt32 in
        let num: UInt64 = 1 &<< 30
        let den: UInt64 = UInt64(k + 1)
        return UInt32((num / den) + 1)
    }

    private final class IceScratch {
        let capacity: Int
        let lvPL3: MTLBuffer    // float4 * cap (g, d0, d1, d2)
        let wBuf: MTLBuffer     // float * cap
        let wPackBuf: MTLBuffer // float4 * cap (w*g, w*d0, w*d1, w*d2)
        let maskBuf: MTLBuffer  // uchar * cap
        let lvPL0: MTLBuffer    // float4 * cap (lvP0, lvL0[0..2])
        let lvPL1: MTLBuffer    // float4 * cap (lvP1, lvL1[0..2])
        let lvPL2: MTLBuffer    // float4 * cap (lvP2, lvL2[0..2])
        let c1Buf: MTLBuffer    // float * cap
        let c2Buf: MTLBuffer    // float * cap

        init?(device: MTLDevice, capacity n: Int) {
            let f4 = n * 16
            let f1 = n * 4
            guard let lvPL3 = device.makeBuffer(length: f4, options: .storageModePrivate),
                  let wBuf = device.makeBuffer(length: f1, options: .storageModePrivate),
                  let wPackBuf = device.makeBuffer(length: f4, options: .storageModePrivate),
                  let maskBuf = device.makeBuffer(length: n, options: .storageModePrivate),
                  let lvPL0 = device.makeBuffer(length: f4, options: .storageModePrivate),
                  let lvPL1 = device.makeBuffer(length: f4, options: .storageModePrivate),
                  let lvPL2 = device.makeBuffer(length: f4, options: .storageModePrivate),
                  let c1Buf = device.makeBuffer(length: f1, options: .storageModePrivate),
                  let c2Buf = device.makeBuffer(length: f1, options: .storageModePrivate) else {
                return nil
            }
            self.capacity = n
            self.lvPL3 = lvPL3
            self.wBuf = wBuf
            self.wPackBuf = wPackBuf
            self.maskBuf = maskBuf
            self.lvPL0 = lvPL0
            self.lvPL1 = lvPL1
            self.lvPL2 = lvPL2
            self.c1Buf = c1Buf
            self.c2Buf = c2Buf
        }
    }

    private init?() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue(),
              let dummy = dev.makeBuffer(length: 16, options: .storageModeShared) else {
            return nil
        }
        do {
            let lib = try dev.makeLibrary(source: Self.mslSource, options: nil)
            func pso(_ name: String) throws -> MTLComputePipelineState {
                guard let fn = lib.makeFunction(name: name) else {
                    throw PakonImageError.message("missing MSL function: \(name)")
                }
                return try dev.makeComputePipelineState(function: fn)
            }
            self.device = dev
            self.queue = q
            self.dummyBuf = dummy
            self.flatFieldPSO = try pso("decodeFlatFieldKernel")
            self.renderOemPSO = try pso("renderOemKernel")
            self.ebpGainGammaPSO = try pso("ebpGainGammaKernel")
            self.iceDensityGateF32PSO = try pso("iceDensityGateF32Kernel")
            self.iceDensityGateU16PSO = try pso("iceDensityGateU16Kernel")
            self.iceConfidenceAndWeightPSO = try pso("iceConfidenceAndWeightKernel")
            self.iceDecideMaskPSO = try pso("iceDecideMaskKernel")
            self.iceLevel0PSO = try pso("iceLevel0Kernel")
            self.iceLevel1PSO = try pso("iceLevel1Kernel")
            self.iceLevel2TentPSO = try pso("iceLevel2TentKernel")
            self.iceRebuildF32PSO = try pso("iceRebuildF32Kernel")
            self.iceRebuildU16PSO = try pso("iceRebuildU16Kernel")
            self.nraStarPSO = try pso("nraStarKernel")
        } catch {
            fputs("MetalEngine disabled (fallback to CPU): \(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    private func makeBuffer<T>(_ array: [T]) -> MTLBuffer? {
        guard !array.isEmpty else { return nil }
        return array.withUnsafeBytes { raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
        }
    }

    private func cachedLutBuffer(_ lut: [Float]) -> MTLBuffer? {
        guard !lut.isEmpty, let ptr = lut.withUnsafeBufferPointer({ $0.baseAddress }) else { return nil }
        let count = lut.count
        cacheLock.lock()
        for entry in lutCache where entry.ptr == ptr && entry.storage.count == count {
            let buf = entry.buf
            cacheLock.unlock()
            return buf
        }
        cacheLock.unlock()

        guard let buf = makeBuffer(lut) else { return nil }
        cacheLock.lock()
        if !lutCache.contains(where: { $0.ptr == ptr && $0.storage.count == count }) {
            if lutCache.count >= 4 { lutCache.removeFirst() }
            lutCache.append((storage: lut, ptr: ptr, buf: buf))
        }
        cacheLock.unlock()
        return buf
    }

    private func cachedTableBuffer(_ table: Table3D) -> MTLBuffer? {
        let d4 = table.data4
        guard !d4.isEmpty, let ptr = d4.withUnsafeBufferPointer({ $0.baseAddress }) else { return nil }
        let n = table.n
        cacheLock.lock()
        for entry in tableCache where entry.ptr == ptr && entry.n == n {
            let buf = entry.buf
            cacheLock.unlock()
            return buf
        }
        cacheLock.unlock()

        guard let buf = makeBuffer(d4) else { return nil }
        cacheLock.lock()
        if !tableCache.contains(where: { $0.ptr == ptr && $0.n == n }) {
            if tableCache.count >= 8 { tableCache.removeFirst() }
            tableCache.append((storage: d4, ptr: ptr, n: n, buf: buf))
        }
        cacheLock.unlock()
        return buf
    }

    private func cachedNraSigmaBuffer(_ sigma: [[Int16]]) -> MTLBuffer? {
        guard sigma.count == 3,
              sigma[0].count >= 4096, sigma[1].count >= 4096, sigma[2].count >= 4096,
              let p0 = sigma[0].withUnsafeBufferPointer({ $0.baseAddress }),
              let p1 = sigma[1].withUnsafeBufferPointer({ $0.baseAddress }),
              let p2 = sigma[2].withUnsafeBufferPointer({ $0.baseAddress }) else {
            return nil
        }
        cacheLock.lock()
        for entry in nraSigmaCache where entry.p0 == p0 && entry.p1 == p1 && entry.p2 == p2 {
            let buf = entry.buf
            cacheLock.unlock()
            return buf
        }
        cacheLock.unlock()

        guard let buf = device.makeBuffer(length: 3 * 4096 * 2, options: .storageModeShared) else { return nil }
        let dst = buf.contents().bindMemory(to: Int16.self, capacity: 3 * 4096)
        for c in 0..<3 {
            sigma[c].withUnsafeBufferPointer { src in
                _ = memcpy(dst.advanced(by: c * 4096), src.baseAddress!, 4096 * 2)
            }
        }
        cacheLock.lock()
        if !nraSigmaCache.contains(where: { $0.p0 == p0 && $0.p1 == p1 && $0.p2 == p2 }) {
            if nraSigmaCache.count >= 4 { nraSigmaCache.removeFirst() }
            nraSigmaCache.append((storage: sigma, p0: p0, p1: p1, p2: p2, buf: buf))
        }
        cacheLock.unlock()
        return buf
    }

    private func acquireIceScratch(pixelCount n: Int) -> IceScratch? {
        let unit = 512 * 1024
        let roundedCap = ((n + unit - 1) / unit) * unit
        icePoolLock.lock()
        if let idx = icePool.firstIndex(where: { $0.capacity >= n && $0.capacity <= max(n * 4, unit) }) {
            let s = icePool.remove(at: idx)
            icePoolLock.unlock()
            return s
        }
        if !icePool.isEmpty {
            icePool.removeFirst()
        }
        icePoolLock.unlock()
        return IceScratch(device: device, capacity: roundedCap)
    }

    private func releaseIceScratch(_ scratch: IceScratch) {
        icePoolLock.lock()
        if icePool.count < 2 {
            icePool.append(scratch)
        }
        icePoolLock.unlock()
    }

    public func purgeScratchPool() {
        icePoolLock.lock()
        icePool.removeAll()
        icePoolLock.unlock()
    }

    private func dispatch1D(_ pso: MTLComputePipelineState, count: Int, encode: (MTLComputeCommandEncoder) -> Void) -> Bool {
        guard count > 0,
              let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else { return false }
        enc.setComputePipelineState(pso)
        encode(enc)
        let tg = min(pso.maxTotalThreadsPerThreadgroup, 256)
        let grid = MTLSize(width: count, height: 1, depth: 1)
        let group = MTLSize(width: tg, height: 1, depth: 1)
        enc.dispatchThreads(grid, threadsPerThreadgroup: group)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return cb.status == .completed
    }

    public func applyFlatField(_ rgb: inout ImageU16, flat: FlatField) -> Bool {
        let pixelCount = rgb.rows * rgb.cols
        guard rgb.rows > 0, rgb.cols > 0, rgb.channels == 3,
              rgb.data.count == pixelCount * 3,
              rgb.cols == flat.width,
              flat.dark.count >= rgb.cols * 3,
              flat.gain.count >= rgb.cols * 3,
              let imgBuf = device.makeBuffer(bytes: rgb.data, length: rgb.data.count * 2, options: .storageModeShared),
              let darkBuf = makeBuffer(flat.dark),
              let gainBuf = makeBuffer(flat.gain) else { return false }

        var w = UInt32(rgb.cols)
        var count = UInt32(pixelCount)
        guard dispatch1D(flatFieldPSO, count: pixelCount, encode: { enc in
            enc.setBuffer(imgBuf, offset: 0, index: 0)
            enc.setBuffer(darkBuf, offset: 0, index: 1)
            enc.setBuffer(gainBuf, offset: 0, index: 2)
            enc.setBytes(&w, length: 4, index: 3)
            enc.setBytes(&count, length: 4, index: 4)
        }) else { return false }

        let byteCount = rgb.data.count * 2
        let ptr = imgBuf.contents().bindMemory(to: UInt16.self, capacity: rgb.data.count)
        rgb.data.withUnsafeMutableBufferPointer { dst in
            _ = memcpy(dst.baseAddress!, ptr, byteCount)
        }
        return true
    }

    public func renderOemSimple(
        rgb: ImageU16,
        matrix: Matrix3x10,
        c41Lut: [Float],
        table: Table3D,
        bal: Balance?,
        adj: Adjust?,
        grey: Bool
    ) -> ImageU16? {
        renderOemScp(
            rgb: rgb,
            matrix: matrix,
            lut: c41Lut,
            table: table,
            bakedScp: nil,
            bal: bal,
            fallField: nil,
            pointTone: nil,
            contrast: adj?.contrastSlope ?? 0,
            offsets: adj?.offsets,
            grey: grey
        )
    }

    public func renderOemScp(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        table: Table3D,
        bakedScp: [[Float]]?,
        bal: Balance?,
        fallField: FalloffField?,
        pointTone: [Float]?,
        contrast: Float,
        offsets: (Float, Float, Float)?,
        grey: Bool
    ) -> ImageU16? {
        let h = rgb.rows, w = rgb.cols
        let count = w * h
        guard w > 0, h > 0, rgb.channels == 3, rgb.data.count == count * 3,
              table.n >= 2, table.data4.count == table.n * table.n * table.n,
              lut.count >= 16384,
              matrix.count == 3, matrix.allSatisfy({ $0.count == 10 }),
              let imgBuf = makeBuffer(rgb.data),
              let lutBuf = cachedLutBuffer(lut),
              let tblBuf = cachedTableBuffer(table) else {
            return nil
        }

        let scpBuf: MTLBuffer
        let hasBakedScp: Bool
        if let scp = bakedScp, scp.count == 3, scp[0].count >= 4096, scp[1].count >= 4096, scp[2].count >= 4096 {
            guard let sb = device.makeBuffer(length: 3 * 4096 * 4, options: .storageModeShared) else { return nil }
            let dst = sb.contents().bindMemory(to: Float.self, capacity: 3 * 4096)
            for c in 0..<3 {
                scp[c].withUnsafeBufferPointer { src in
                    _ = memcpy(dst.advanced(by: c * 4096), src.baseAddress!, 4096 * 4)
                }
            }
            scpBuf = sb
            hasBakedScp = true
        } else {
            scpBuf = dummyBuf
            hasBakedScp = false
        }

        let fallBuf: MTLBuffer
        let hasFalloff: Bool
        if let ff = fallField, !ff.byRadius.isEmpty {
            guard let fb = makeBuffer(ff.byRadius) else { return nil }
            fallBuf = fb
            hasFalloff = true
        } else {
            fallBuf = dummyBuf
            hasFalloff = false
        }

        let toneBuf: MTLBuffer
        let hasTone: Bool
        if let t = pointTone, t.count >= 4096 {
            guard let tb = makeBuffer(t) else { return nil }
            toneBuf = tb
            hasTone = true
        } else {
            toneBuf = dummyBuf
            hasTone = false
        }

        var flatMat = [Float](repeating: 0, count: 30)
        var isLinear = true
        for c in 0..<3 {
            for k in 0..<10 {
                let v = matrix[c][k]
                flatMat[c * 10 + k] = v
                if k >= 3 && k <= 8 && v != 0 { isLinear = false }
            }
        }

        struct RenderScpUniforms {
            var w: UInt32
            var h: UInt32
            var tableN: UInt32
            var flags: UInt32
            var fallCx: Int32
            var fallCy: Int32
            var fallMaxIdx: UInt32
            var fallMax: Float
            var contrast: Float
            var pivot: Float
            var gain0: Float; var gain1: Float; var gain2: Float
            var off0: Float; var off1: Float; var off2: Float
            var user0: Float; var user1: Float; var user2: Float
            var _pad: Float
        }

        let hasBalOnly = !hasBakedScp && bal != nil
        var flags: UInt32 = 0
        if hasBakedScp { flags |= 1 }
        if hasBalOnly { flags |= 2 }
        if hasFalloff { flags |= 4 }
        if hasTone { flags |= 8 }
        if offsets != nil { flags |= 16 }
        if grey { flags |= 32 }
        if isLinear { flags |= 64 }

        let b = bal ?? Balance()
        let uOff = offsets ?? (0, 0, 0)
        var uni = RenderScpUniforms(
            w: UInt32(w),
            h: UInt32(h),
            tableN: UInt32(table.n),
            flags: flags,
            fallCx: Int32(fallField?.cx ?? 0),
            fallCy: Int32(fallField?.cy ?? 0),
            fallMaxIdx: UInt32(max((fallField?.byRadius.count ?? 1) - 1, 0)),
            fallMax: fallField?.maxVal ?? 4095.0,
            contrast: contrast,
            pivot: Colour.contrastPivot,
            gain0: b.gain[0], gain1: b.gain[1], gain2: b.gain[2],
            off0: b.offset[0], off1: b.offset[1], off2: b.offset[2],
            user0: uOff.0, user1: uOff.1, user2: uOff.2,
            _pad: 0
        )

        guard let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else { return nil }
        enc.setComputePipelineState(renderOemPSO)
        enc.setBuffer(imgBuf, offset: 0, index: 0)
        enc.setBuffer(lutBuf, offset: 0, index: 1)
        enc.setBuffer(tblBuf, offset: 0, index: 2)
        enc.setBuffer(scpBuf, offset: 0, index: 3)
        enc.setBuffer(fallBuf, offset: 0, index: 4)
        enc.setBuffer(toneBuf, offset: 0, index: 5)
        flatMat.withUnsafeBytes { raw in
            enc.setBytes(raw.baseAddress!, length: raw.count, index: 6)
        }
        enc.setBytes(&uni, length: MemoryLayout<RenderScpUniforms>.stride, index: 7)
        enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }

        let n3 = count * 3
        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dst, initializedCount in
            let ptr = imgBuf.contents().bindMemory(to: UInt16.self, capacity: n3)
            _ = memcpy(dst.baseAddress!, ptr, n3 * 2)
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }

    public func applyNra(_ rgb: inout [UInt16], width w: Int, height h: Int, sigma: [[Int16]]) -> Bool {
        let count = w * h
        guard w > 0, h > 0, rgb.count == count * 3,
              let srcBuf = makeBuffer(rgb),
              let dstBuf = device.makeBuffer(length: count * 3 * 2, options: .storageModeShared),
              let sigBuf = cachedNraSigmaBuffer(sigma),
              let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            return false
        }
        struct NraUniforms {
            var w: UInt32
            var h: UInt32
        }
        var uni = NraUniforms(w: UInt32(w), h: UInt32(h))
        enc.setComputePipelineState(nraStarPSO)
        enc.setBuffer(srcBuf, offset: 0, index: 0)
        enc.setBuffer(dstBuf, offset: 0, index: 1)
        enc.setBuffer(sigBuf, offset: 0, index: 2)
        Self.nraRecip.withUnsafeBytes { raw in
            enc.setBytes(raw.baseAddress!, length: raw.count, index: 3)
        }
        enc.setBytes(&uni, length: MemoryLayout<NraUniforms>.stride, index: 4)
        let tgCount = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)
        enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { return false }

        let byteCount = count * 3 * 2
        let ptr = dstBuf.contents().bindMemory(to: UInt16.self, capacity: count * 3)
        rgb.withUnsafeMutableBufferPointer { dst in
            _ = memcpy(dst.baseAddress!, ptr, byteCount)
        }
        return true
    }

    public func applyEbpGainGamma(f: inout EbpFPlanes, params p: HqParams, lossModel: Bool) -> Bool {
        let count = f.w * f.h
        guard f.w > 0, f.h > 0, f.p.count == 3,
              f.p[0].count == count, f.p[1].count == count, f.p[2].count == count,
              let rBuf = device.makeBuffer(bytes: f.p[0], length: count * 4, options: .storageModeShared),
              let gBuf = device.makeBuffer(bytes: f.p[1], length: count * 4, options: .storageModeShared),
              let bBuf = device.makeBuffer(bytes: f.p[2], length: count * 4, options: .storageModeShared) else {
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
        guard dispatch1D(ebpGainGammaPSO, count: count, encode: { enc in
            enc.setBuffer(rBuf, offset: 0, index: 0)
            enc.setBuffer(gBuf, offset: 0, index: 1)
            enc.setBuffer(bBuf, offset: 0, index: 2)
            enc.setBytes(&uni, length: MemoryLayout<EbpUniforms>.stride, index: 3)
        }) else { return false }

        for (c, buf) in [rBuf, gBuf, bBuf].enumerated() {
            let ptr = buf.contents().bindMemory(to: Float.self, capacity: count)
            f.p[c].withUnsafeMutableBufferPointer { dst in
                _ = memcpy(dst.baseAddress!, ptr, count * 4)
            }
        }
        return true
    }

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
        iceSemaphore.wait()
        defer { iceSemaphore.signal() }

        guard let scratch = acquireIceScratch(pixelCount: n) else { return nil }
        defer { releaseIceScratch(scratch) }

        let colExtraBuf: MTLBuffer
        if !p.colExtra.isEmpty {
            guard let cb = makeBuffer(p.colExtra) else { return nil }
            colExtraBuf = cb
        } else {
            colExtraBuf = dummyBuf
        }

        let doneBuf: MTLBuffer
        if needMask {
            guard let db = device.makeBuffer(length: n, options: .storageModeShared) else { return nil }
            doneBuf = db
        } else {
            doneBuf = dummyBuf
        }
        guard let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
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
        let gatePSO = isU16 ? iceDensityGateU16PSO : iceDensityGateF32PSO
        enc.setComputePipelineState(gatePSO)
        enc.setBuffer(rgbBuf, offset: 0, index: 0)
        enc.setBuffer(irBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.lvPL3, offset: 0, index: 2)
        enc.setBytes(&gUni, length: MemoryLayout<IceGateUniforms>.stride, index: 3)
        let gateTg = min(gatePSO.maxTotalThreadsPerThreadgroup, 256)
        enc.dispatchThreads(MTLSize(width: n, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: gateTg, height: 1, depth: 1))

        // 2. Confidence (fused 3x3 min + weight) + weighted planes (wg, wd0..2)
        enc.setComputePipelineState(iceConfidenceAndWeightPSO)
        enc.setBuffer(scratch.lvPL3, offset: 0, index: 0)
        enc.setBuffer(colExtraBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 2)
        enc.setBuffer(scratch.wPackBuf, offset: 0, index: 3)
        enc.setBytes(&cUni, length: MemoryLayout<IceConfUniforms>.stride, index: 4)
        enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)

        // 3. Decide Mask
        enc.setComputePipelineState(iceDecideMaskPSO)
        enc.setBuffer(scratch.lvPL3, offset: 0, index: 0)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.maskBuf, offset: 0, index: 2)
        enc.setBytes(&mUni, length: MemoryLayout<IceMaskUniforms>.stride, index: 3)
        enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)

        // 4. Level 0 Octagon (69 taps, 24x24 tiled TG memory) + normalize -> lvPL0
        enc.setComputePipelineState(iceLevel0PSO)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 0)
        enc.setBuffer(scratch.wPackBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.lvPL0, offset: 0, index: 2)
        enc.setBytes(&dUni, length: MemoryLayout<IceDimUniforms>.stride, index: 3)
        enc.dispatchThreadgroups(tgCount2D, threadsPerThreadgroup: tg2D)

        // 5. Level 1 Octagon (21 taps, 20x20 tiled TG memory) + normalize -> c1, lvPL1
        enc.setComputePipelineState(iceLevel1PSO)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 0)
        enc.setBuffer(scratch.wPackBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.c1Buf, offset: 0, index: 2)
        enc.setBuffer(scratch.lvPL1, offset: 0, index: 3)
        enc.setBytes(&dUni, length: MemoryLayout<IceDimUniforms>.stride, index: 4)
        enc.dispatchThreadgroups(tgCount2D, threadsPerThreadgroup: tg2D)

        // 6. Level 2 Tent3 (3x3, 18x18 tiled TG memory) + normalize -> c2, lvPL2
        enc.setComputePipelineState(iceLevel2TentPSO)
        enc.setBuffer(scratch.wBuf, offset: 0, index: 0)
        enc.setBuffer(scratch.wPackBuf, offset: 0, index: 1)
        enc.setBuffer(scratch.c2Buf, offset: 0, index: 2)
        enc.setBuffer(scratch.lvPL2, offset: 0, index: 3)
        enc.setBytes(&dUni, length: MemoryLayout<IceDimUniforms>.stride, index: 4)
        enc.dispatchThreadgroups(tgCount2D, threadsPerThreadgroup: tg2D)

        // 7. Rebuild (fused bands + crossMinMax on masked pixels only) -> rgbBuf in-place + doneBuf
        let rebuildPSO = isU16 ? iceRebuildU16PSO : iceRebuildF32PSO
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
        guard cb.status == .completed else { return nil }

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

        guard let rgbBuf = makeBuffer(raw.data),
              let irBuf = makeBuffer(ir.data) else {
            return nil
        }

        guard let outDone = runICEPipeline(w: w, h: h, params: p, rgbBuf: rgbBuf, irBuf: irBuf, isU16: true, needMask: needMask) else {
            return nil
        }

        let n3 = n * 3
        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dst, initializedCount in
            let ptr = rgbBuf.contents().bindMemory(to: UInt16.self, capacity: n3)
            _ = memcpy(dst.baseAddress!, ptr, n3 * 2)
            initializedCount = n3
        }
        return (ImageU16(rows: h, cols: w, channels: 3, data: outData), outDone)
    }

    private static let mslSource: String = #"""
    #include <metal_stdlib>
    using namespace metal;

    kernel void decodeFlatFieldKernel(
        device ushort* rgb [[buffer(0)]],
        device const float* dark [[buffer(1)]],
        device const float* gain [[buffer(2)]],
        constant uint& width [[buffer(3)]],
        constant uint& count [[buffer(4)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= count) return;
        uint px = gid % width;
        uint p = gid * 3;
        uint colOff = px * 3;
        for (uint c = 0; c < 3; ++c) {
            float x = float(rgb[p + c]);
            x -= dark[colOff + c];
            x *= gain[colOff + c];
            x += 300.0f;
            x = clamp(x, 0.0f, 65535.0f);
            rgb[p + c] = ushort(x + 0.5f);
        }
    }

    struct RenderScpUniforms {
        uint w;
        uint h;
        uint tableN;
        uint flags;
        int fallCx;
        int fallCy;
        uint fallMaxIdx;
        float fallMax;
        float contrast;
        float pivot;
        float gain0; float gain1; float gain2;
        float off0; float off1; float off2;
        float user0; float user1; float user2;
        float _pad;
    };

    inline float poly3x10Full(constant float* k, float r, float g, float b) {
        return k[0]*r + k[1]*g + k[2]*b + k[3]*r*r + k[4]*g*g + k[5]*b*b + k[6]*r*g + k[7]*b*r + k[8]*g*b + k[9];
    }

    inline float poly3x10Linear(constant float* k, float r, float g, float b) {
        return k[0]*r + k[1]*g + k[2]*b + k[9];
    }

    inline float densityLutSample(float v, device const float* lut) {
        float x = clamp((v - 300.0f) * 0.25f, 1.0f, 16383.0f);
        return lut[uint(ushort(x))];
    }

    kernel void renderOemKernel(
        device ushort* rgb [[buffer(0)]],
        device const float* c41Lut [[buffer(1)]],
        device const float4* tbl4 [[buffer(2)]],
        device const float* scpBuf [[buffer(3)]],
        device const float* fallBuf [[buffer(4)]],
        device const float* toneBuf [[buffer(5)]],
        constant float* mat [[buffer(6)]],
        constant RenderScpUniforms& u [[buffer(7)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint p = (pos.y * u.w + pos.x) * 3;
        float d0 = densityLutSample(float(rgb[p]),     c41Lut);
        float d1 = densityLutSample(float(rgb[p + 1]), c41Lut);
        float d2 = densityLutSample(float(rgb[p + 2]), c41Lut);

        float r0, r1, r2;
        if ((u.flags & 64u) != 0u) {
            r0 = clamp(poly3x10Linear(mat,      d0, d1, d2), 0.0f, 4095.0f);
            r1 = clamp(poly3x10Linear(mat + 10, d0, d1, d2), 0.0f, 4095.0f);
            r2 = clamp(poly3x10Linear(mat + 20, d0, d1, d2), 0.0f, 4095.0f);
        } else {
            r0 = clamp(poly3x10Full(mat,      d0, d1, d2), 0.0f, 4095.0f);
            r1 = clamp(poly3x10Full(mat + 10, d0, d1, d2), 0.0f, 4095.0f);
            r2 = clamp(poly3x10Full(mat + 20, d0, d1, d2), 0.0f, 4095.0f);
        }

        if ((u.flags & 1u) != 0u) {
            int i0 = clamp(int(r0), 0, 4094);
            float f0 = r0 - float(i0);
            r0 = clamp(scpBuf[i0] + f0 * (scpBuf[i0 + 1] - scpBuf[i0]), 0.0f, 4095.0f);

            int i1 = clamp(int(r1), 0, 4094);
            float f1 = r1 - float(i1);
            r1 = clamp(scpBuf[4096 + i1] + f1 * (scpBuf[4096 + i1 + 1] - scpBuf[4096 + i1]), 0.0f, 4095.0f);

            int i2 = clamp(int(r2), 0, 4094);
            float f2 = r2 - float(i2);
            r2 = clamp(scpBuf[8192 + i2] + f2 * (scpBuf[8192 + i2 + 1] - scpBuf[8192 + i2]), 0.0f, 4095.0f);
        } else if ((u.flags & 2u) != 0u) {
            r0 = clamp(r0 * u.gain0 + u.off0, 0.0f, 4095.0f);
            r1 = clamp(r1 * u.gain1 + u.off1, 0.0f, 4095.0f);
            r2 = clamp(r2 * u.gain2 + u.off2, 0.0f, 4095.0f);
        }

        if ((u.flags & 4u) != 0u) {
            float dx = float(int(pos.x) - u.fallCx);
            float dy = float(int(pos.y) - u.fallCy);
            uint rad = uint(int(precise::sqrt(dx * dx + dy * dy)));
            float fVal = fallBuf[min(rad, u.fallMaxIdx)];
            r0 = min(r0 + fVal, u.fallMax);
            r1 = min(r1 + fVal, u.fallMax);
            r2 = min(r2 + fVal, u.fallMax);
        }

        if ((u.flags & 8u) != 0u) {
            float nv = (r0 + r1 + r2) * (1.0f / 3.0f);
            int i0 = clamp(int(nv), 0, 4094);
            float frac = nv - float(i0);
            float dn = toneBuf[i0] + frac * (toneBuf[i0 + 1] - toneBuf[i0]) - nv;
            r0 = clamp(r0 + dn, 0.0f, 4095.0f);
            r1 = clamp(r1 + dn, 0.0f, 4095.0f);
            r2 = clamp(r2 + dn, 0.0f, 4095.0f);
        }

        if (u.contrast != 0.0f) {
            float ck = u.contrast * 0.001f;
            r0 = clamp((r0 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
            r1 = clamp((r1 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
            r2 = clamp((r2 - u.pivot) * ck + u.pivot, 0.0f, 4095.0f);
        }
        if ((u.flags & 16u) != 0u) {
            r0 = clamp(r0 + u.user0, 0.0f, 4095.0f);
            r1 = clamp(r1 + u.user1, 0.0f, 4095.0f);
            r2 = clamp(r2 + u.user2, 0.0f, 4095.0f);
        }

        if ((u.flags & 32u) != 0u) {
            float m = (r0 + r1 + r2) * (1.0f / 3.0f);
            r0 = m; r1 = m; r2 = m;
        }

        uint n = u.tableN;
        float nf = float(n - 1);
        float fr = clamp(r0 / 4095.0f, 0.0f, 1.0f) * nf;
        float fg = clamp(r1 / 4095.0f, 0.0f, 1.0f) * nf;
        float fb = clamp(r2 / 4095.0f, 0.0f, 1.0f) * nf;

        uint ir = min(uint(int(fr)), n - 2);
        uint ig = min(uint(int(fg)), n - 2);
        uint ib = min(uint(int(fb)), n - 2);

        float wr1 = fr - float(ir);
        float wg1 = fg - float(ig);
        float wb1 = fb - float(ib);

        uint n2 = n * n;
        uint base = (ir * n + ig) * n + ib;
        uint baseG = base + n;
        uint baseR = base + n2;
        uint baseRG = baseR + n;

        float4 c00 = mix(tbl4[base],   tbl4[base + 1],   wb1);
        float4 c01 = mix(tbl4[baseG],  tbl4[baseG + 1],  wb1);
        float4 c10 = mix(tbl4[baseR],  tbl4[baseR + 1],  wb1);
        float4 c11 = mix(tbl4[baseRG], tbl4[baseRG + 1], wb1);
        float4 c0  = mix(c00, c01, wg1);
        float4 c1  = mix(c10, c11, wg1);
        float4 acc = mix(c0, c1, wr1);

        rgb[p]     = ushort(clamp(acc.x * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgb[p + 1] = ushort(clamp(acc.y * 65535.0f + 0.5f, 0.0f, 65535.0f));
        rgb[p + 2] = ushort(clamp(acc.z * 65535.0f + 0.5f, 0.0f, 65535.0f));
    }

    struct NraUniforms {
        uint w;
        uint h;
    };

    inline void nraAccumTap(int3 v, int3 lo, int3 hi, thread uint3& sum, thread uint3& cnt) {
        bool3 m = (v > lo) & (v < hi);
        sum += select(uint3(0u), uint3(v), m);
        cnt += select(uint3(0u), uint3(1u), m);
    }

    kernel void nraStarKernel(
        device const ushort* src [[buffer(0)]],
        device ushort* dst [[buffer(1)]],
        device const short* sigma [[buffer(2)]],
        constant uint* recip [[buffer(3)]],
        constant NraUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        threadgroup ushort4 tile[676]; // 26 x 26 (16x16 + radius 5 halo)
        uint tid = lpos.y * 16u + lpos.x;
        int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));
        int maxX = int(u.w) - 1;
        int maxY = int(u.h) - 1;

        for (uint i = tid; i < 676u; i += 256u) {
            int ty = int(i / 26u);
            int tx = int(i % 26u);
            int gy = clamp(origin.y + ty - 5, 0, maxY);
            int gx = clamp(origin.x + tx - 5, 0, maxX);
            uint p = (uint(gy) * u.w + uint(gx)) * 3u;
            tile[i] = ushort4(src[p], src[p + 1u], src[p + 2u], 0);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (pos.x >= u.w || pos.y >= u.h) return;

        uint cy = lpos.y + 5u;
        uint cx = lpos.x + 5u;
        ushort4 center = tile[cy * 26u + cx];
        uint outP = (pos.y * u.w + pos.x) * 3u;

        int3 c = int3(center.xyz);
        int3 s = int3(
            int(sigma[min(c.x, 4095)]),
            int(sigma[4096 + min(c.y, 4095)]),
            int(sigma[8192 + min(c.z, 4095)])
        );
        if (s.x == 0 && s.y == 0 && s.z == 0) {
            dst[outP]      = center.x;
            dst[outP + 1u] = center.y;
            dst[outP + 2u] = center.z;
            return;
        }

        int3 lo = c - s;
        int3 hi = c + s;
        uint3 sum = uint3(c);
        uint3 cnt = uint3(0u);

        for (int d = 1; d <= 5; ++d) {
            uint rowUp = uint(int(cy) - d) * 26u;
            uint rowMid = cy * 26u;
            uint rowDn = uint(int(cy) + d) * 26u;
            uint colL = uint(int(cx) - d);
            uint colR = uint(int(cx) + d);

            nraAccumTap(int3(tile[rowUp  + colL].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowUp  + cx  ].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowUp  + colR].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowMid + colL].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowMid + colR].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowDn  + colL].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowDn  + cx  ].xyz), lo, hi, sum, cnt);
            nraAccumTap(int3(tile[rowDn  + colR].xyz), lo, hi, sum, cnt);
        }

        dst[outP]      = (s.x == 0) ? center.x : ushort((ulong(sum.x) * 4UL * ulong(recip[cnt.x])) >> 32);
        dst[outP + 1u] = (s.y == 0) ? center.y : ushort((ulong(sum.y) * 4UL * ulong(recip[cnt.y])) >> 32);
        dst[outP + 2u] = (s.z == 0) ? center.z : ushort((ulong(sum.z) * 4UL * ulong(recip[cnt.z])) >> 32);
    }

    struct EbpUniforms {
        uint count;
        uint hasKnee;
        uint shrink;
        float off0; float off1; float off2;
        float s0; float s1; float s2;
        float l2; float h2; float tl; float th; float k1; float k2;
        float p;
        float gamma;
    };

    inline float goStep(float v, float off, float s, constant EbpUniforms& u) {
        float y1 = (v - off) * s * 16.0f;
        float y = y1;
        if (u.hasKnee != 0) {
            if (y1 < u.l2) y = y1 * (u.l2 != 0.0f ? u.tl / u.l2 : 1.0f);
            else if (y1 <= u.h2) y = u.tl + (y1 - u.l2) * u.k1;
            else y = u.th + (y1 - u.h2) * u.k2;
        }
        return clamp(y / 16.0f, 0.0f, 255.0f);
    }

    kernel void ebpGainGammaKernel(
        device float* pr [[buffer(0)]],
        device float* pg [[buffer(1)]],
        device float* pb [[buffer(2)]],
        constant EbpUniforms& u [[buffer(3)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        float r = goStep(pr[gid], u.off0, u.s0, u);
        float g = goStep(pg[gid], u.off1, u.s1, u);
        float b = goStep(pb[gid], u.off2, u.s2, u);
        float l = max((r + g + b) / 3.0f, 0.0f);
        float ln = 255.0f * pow(l / 255.0f, u.gamma);
        float slope = pow(max(l, 1.0f) / (255.0f * u.p), u.gamma - 1.0f) * pow(u.p, u.gamma) * u.gamma;
        if (!isfinite(slope)) slope = 1.0f;
        float gk = ((slope - 1.0f) * 0.5f + 1.0f) / u.p;
        float ch0 = (r - l) * gk, ch1 = (g - l) * gk, ch2 = (b - l) * gk;
        if (u.shrink != 0) {
            ch0 -= 0.5f * clamp(ch0, -1.0f, 1.0f);
            ch1 -= 0.5f * clamp(ch1, -1.0f, 1.0f);
            ch2 -= 0.5f * clamp(ch2, -1.0f, 1.0f);
        }
        pr[gid] = clamp(ln + ch0, 0.0f, 255.0f);
        pg[gid] = clamp(ln + ch1, 0.0f, 255.0f);
        pb[gid] = clamp(ln + ch2, 0.0f, 255.0f);
    }

    inline float iceDensity(float v) {
        return log2(v + 1.0f) * (65535.0f / 16.0f);
    }
    inline float iceFromDensity(float d) {
        return clamp(exp2(d * (16.0f / 65535.0f)) - 1.0f, 0.0f, 65535.0f);
    }

    struct IceGateUniforms {
        uint count;
        float c;
        float den;
        float theta;
    };

    kernel void iceDensityGateF32Kernel(
        device const float* rgb [[buffer(0)]],
        device const float* ir [[buffer(1)]],
        device float4* lvPL3 [[buffer(2)]],
        constant IceGateUniforms& u [[buffer(3)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        uint p = 3u * gid;
        float dr = iceDensity(rgb[p]);
        float dg = iceDensity(rgb[p + 1u]);
        float db = iceDensity(rgb[p + 2u]);
        float di = iceDensity(ir[gid]);
        float g = (di - u.c * dr) / u.den - u.theta;
        lvPL3[gid] = float4(g, dr, dg, db);
    }

    kernel void iceDensityGateU16Kernel(
        device const ushort* rgb [[buffer(0)]],
        device const ushort* ir [[buffer(1)]],
        device float4* lvPL3 [[buffer(2)]],
        constant IceGateUniforms& u [[buffer(3)]],
        uint gid [[thread_position_in_grid]])
    {
        if (gid >= u.count) return;
        uint p = 3u * gid;
        float r = clamp(float(rgb[p])      - 300.0f, 0.0f, 65535.0f);
        float g0 = clamp(float(rgb[p + 1u]) - 300.0f, 0.0f, 65535.0f);
        float b = clamp(float(rgb[p + 2u]) - 300.0f, 0.0f, 65535.0f);
        float dr = iceDensity(r);
        float dg = iceDensity(g0);
        float db = iceDensity(b);
        float di = iceDensity(float(ir[gid]));
        float g = (di - u.c * dr) / u.den - u.theta;
        lvPL3[gid] = float4(g, dr, dg, db);
    }

    struct IceConfUniforms {
        uint w;
        uint h;
        uint min3;
        uint colExtraLen;
        float rampBias;
        float rampS;
    };

    kernel void iceConfidenceAndWeightKernel(
        device const float4* lvPL3 [[buffer(0)]],
        device const float* colExtra [[buffer(1)]],
        device float* wOut [[buffer(2)]],
        device float4* wPackOut [[buffer(3)]],
        constant IceConfUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        float4 cur = lvPL3[idx];
        float m;
        if (u.min3 != 0u) {
            int maxY = int(u.h) - 1;
            int maxX = int(u.w) - 1;
            uint y0 = uint(max(int(pos.y) - 1, 0));
            uint y1 = pos.y;
            uint y2 = uint(min(int(pos.y) + 1, maxY));
            uint x0 = uint(max(int(pos.x) - 1, 0));
            uint x1 = pos.x;
            uint x2 = uint(min(int(pos.x) + 1, maxX));
            float r0 = min(lvPL3[y0 * u.w + x0].x, min(lvPL3[y0 * u.w + x1].x, lvPL3[y0 * u.w + x2].x));
            float r1 = min(lvPL3[y1 * u.w + x0].x, min(cur.x,                  lvPL3[y1 * u.w + x2].x));
            float r2 = min(lvPL3[y2 * u.w + x0].x, min(lvPL3[y2 * u.w + x1].x, lvPL3[y2 * u.w + x2].x));
            m = min(r0, min(r1, r2));
        } else {
            m = cur.x;
        }
        float extra = (pos.x < u.colExtraLen) ? colExtra[pos.x] : 0.0f;
        float wv = clamp(1.0f + (u.rampBias - (m + extra)) * u.rampS, 0.02f, 1.0f);
        wOut[idx] = wv;
        wPackOut[idx] = wv * cur;
    }

    struct IceMaskUniforms {
        uint w;
        uint h;
        float phi;
    };

    inline bool iceRowDark(device const float4* lvPL3, uint w, uint y, uint x, float phi) {
        uint rowOff = y * w;
        int ix = int(x);
        int maxX = int(w) - 1;
        for (int dx = -4; dx <= 4; ++dx) {
            int sx = clamp(ix + dx, 0, maxX);
            if (!(lvPL3[rowOff + uint(sx)].x < phi)) return false;
        }
        return true;
    }

    inline bool iceColDark(device const float4* lvPL3, uint w, uint h, uint y, uint x, float phi) {
        int iy = int(y);
        int maxY = int(h) - 1;
        for (int dy = -4; dy <= 4; ++dy) {
            int sy = clamp(iy + dy, 0, maxY);
            if (!(lvPL3[uint(sy) * w + x].x < phi)) return false;
        }
        return true;
    }

    kernel void iceDecideMaskKernel(
        device const float4* lvPL3 [[buffer(0)]],
        device const float* wIn [[buffer(1)]],
        device uchar* maskOut [[buffer(2)]],
        constant IceMaskUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        if (!(wIn[idx] < 1.0f)) {
            maskOut[idx] = 0;
            return;
        }
        uint yA = uint(clamp(int(pos.y) - 4, 0, int(u.h) - 1));
        uint yB = uint(clamp(int(pos.y) + 4, 0, int(u.h) - 1));
        uint xC = uint(clamp(int(pos.x) - 4, 0, int(u.w) - 1));
        uint xD = uint(clamp(int(pos.x) + 4, 0, int(u.w) - 1));
        bool blocked = iceRowDark(lvPL3, u.w, yA, pos.x, u.phi)
                    || iceRowDark(lvPL3, u.w, yB, pos.x, u.phi)
                    || iceColDark(lvPL3, u.w, u.h, pos.y, xC, u.phi)
                    || iceColDark(lvPL3, u.w, u.h, pos.y, xD, u.phi);
        maskOut[idx] = blocked ? 0 : 1;
    }

    struct IceDimUniforms {
        uint w;
        uint h;
    };

    kernel void iceLevel0Kernel(
        device const float* wIn [[buffer(0)]],
        device const float4* wPackIn [[buffer(1)]],
        device float4* lvPL0Out [[buffer(2)]],
        constant IceDimUniforms& u [[buffer(3)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        threadgroup float tW[576];   // 24 x 24
        threadgroup float4 t4[576];
        uint tid = lpos.y * 16u + lpos.x;
        int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));
        int maxX = int(u.w) - 1;

        for (uint i = tid; i < 576u; i += 256u) {
            int ty = int(i / 24u);
            int tx = int(i % 24u);
            int gy = origin.y + ty - 4;
            int gx = clamp(origin.x + tx - 4, 0, maxX);
            if (gy < 0 || gy >= int(u.h)) {
                tW[i] = 0.0f;
                t4[i] = float4(0.0f);
            } else {
                uint idx = uint(gy) * u.w + uint(gx);
                tW[i] = wIn[idx];
                t4[i] = wPackIn[idx];
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (pos.x >= u.w || pos.y >= u.h) return;

        int cy = int(lpos.y) + 4;
        int cx = int(lpos.x) + 4;
        const int halfSpan[9] = { 2, 3, 4, 4, 4, 4, 4, 3, 2 };
        float accW = 0.0f;
        float4 acc4 = float4(0.0f);
        for (int s = 0; s < 9; ++s) {
            int hs = halfSpan[s];
            uint rowBase = uint(cy + s - 4) * 24u;
            for (int dx = -hs; dx <= hs; ++dx) {
                uint k = rowBase + uint(cx + dx);
                accW += tW[k];
                acc4 += t4[k];
            }
        }
        const float scale = 1.0f / 69.0f;
        float cw = accW * scale;
        float inv = (cw > 0.0f) ? (1.0f / max(cw, 1e-30f)) : 0.0f;
        lvPL0Out[pos.y * u.w + pos.x] = (acc4 * scale) * inv;
    }

    kernel void iceLevel1Kernel(
        device const float* wIn [[buffer(0)]],
        device const float4* wPackIn [[buffer(1)]],
        device float* c1Out [[buffer(2)]],
        device float4* lvPL1Out [[buffer(3)]],
        constant IceDimUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        threadgroup float tW[400];   // 20 x 20
        threadgroup float4 t4[400];
        uint tid = lpos.y * 16u + lpos.x;
        int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));
        int maxX = int(u.w) - 1;

        for (uint i = tid; i < 400u; i += 256u) {
            int ty = int(i / 20u);
            int tx = int(i % 20u);
            int gy = origin.y + ty - 2;
            int gx = clamp(origin.x + tx - 2, 0, maxX);
            if (gy < 0 || gy >= int(u.h)) {
                tW[i] = 0.0f;
                t4[i] = float4(0.0f);
            } else {
                uint idx = uint(gy) * u.w + uint(gx);
                tW[i] = wIn[idx];
                t4[i] = wPackIn[idx];
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (pos.x >= u.w || pos.y >= u.h) return;

        int cy = int(lpos.y) + 2;
        int cx = int(lpos.x) + 2;
        const int halfSpan[5] = { 1, 2, 2, 2, 1 };
        float accW = 0.0f;
        float4 acc4 = float4(0.0f);
        for (int s = 0; s < 5; ++s) {
            int hs = halfSpan[s];
            uint rowBase = uint(cy + s - 2) * 20u;
            for (int dx = -hs; dx <= hs; ++dx) {
                uint k = rowBase + uint(cx + dx);
                accW += tW[k];
                acc4 += t4[k];
            }
        }
        const float scale = 1.0f / 21.0f;
        float cw = accW * scale;
        float inv = (cw > 0.0f) ? (1.0f / max(cw, 1e-30f)) : 0.0f;
        uint outIdx = pos.y * u.w + pos.x;
        c1Out[outIdx] = cw;
        lvPL1Out[outIdx] = (acc4 * scale) * inv;
    }

    kernel void iceLevel2TentKernel(
        device const float* wIn [[buffer(0)]],
        device const float4* wPackIn [[buffer(1)]],
        device float* c2Out [[buffer(2)]],
        device float4* lvPL2Out [[buffer(3)]],
        constant IceDimUniforms& u [[buffer(4)]],
        uint2 pos [[thread_position_in_grid]],
        uint2 lpos [[thread_position_in_threadgroup]],
        uint2 tgp [[threadgroup_position_in_grid]])
    {
        threadgroup float tW[324];   // 18 x 18
        threadgroup float4 t4[324];
        uint tid = lpos.y * 16u + lpos.x;
        int2 origin = int2(int(tgp.x * 16u), int(tgp.y * 16u));

        for (uint i = tid; i < 324u; i += 256u) {
            int ty = int(i / 18u);
            int tx = int(i % 18u);
            int gy = origin.y + ty - 1;
            int gx = origin.x + tx - 1;
            if (gy < 0 || gy >= int(u.h) || gx < 0 || gx >= int(u.w)) {
                tW[i] = 0.0f;
                t4[i] = float4(0.0f);
            } else {
                uint idx = uint(gy) * u.w + uint(gx);
                tW[i] = wIn[idx];
                t4[i] = wPackIn[idx];
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (pos.x >= u.w || pos.y >= u.h) return;

        uint cy = lpos.y + 1u;
        uint cx = lpos.x + 1u;
        uint r0 = (cy - 1u) * 18u + cx;
        uint r1 = cy * 18u + cx;
        uint r2 = (cy + 1u) * 18u + cx;

        float accW = (tW[r0 - 1u] + 2.0f * tW[r0] + tW[r0 + 1u])
                   + 2.0f * (tW[r1 - 1u] + 2.0f * tW[r1] + tW[r1 + 1u])
                   + (tW[r2 - 1u] + 2.0f * tW[r2] + tW[r2 + 1u]);
        float4 acc4 = (t4[r0 - 1u] + 2.0f * t4[r0] + t4[r0 + 1u])
                    + 2.0f * (t4[r1 - 1u] + 2.0f * t4[r1] + t4[r1 + 1u])
                    + (t4[r2 - 1u] + 2.0f * t4[r2] + t4[r2 + 1u]);

        const float scale = 1.0f / 16.0f;
        float cw = accW * scale;
        float inv = (cw > 0.0f) ? (1.0f / max(cw, 1e-30f)) : 0.0f;
        uint outIdx = pos.y * u.w + pos.x;
        c2Out[outIdx] = cw;
        lvPL2Out[outIdx] = (acc4 * scale) * inv;
    }

    struct IceRebuildUniforms {
        uint w;
        uint h;
        uint crossBeta;
        uint writeDone;
        float irRef;
        float etaLo;
        float etaHi;
    };

    inline float mix13Uniform(ulong idx, uint ch) {
        ulong x = (idx << 2) | ulong(ch);
        x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9UL;
        x = (x ^ (x >> 27)) * 0x94D049BB133111EBUL;
        return float((x ^ (x >> 31)) & 0xFFFFFFUL) / float(1u << 24);
    }

    inline void accumBandCross(
        device const float4* lvPL0,
        device const float4* lvPL1,
        device const float4* lvPL2,
        device const float4* lvPL3,
        uint nIdx,
        thread float3& loV,
        thread float3& hiV)
    {
        float p0 = lvPL0[nIdx].x;
        float p1 = lvPL1[nIdx].x;
        float p2 = lvPL2[nIdx].x;
        float p3 = lvPL3[nIdx].x;
        float3 b = float3(p1 - p0, p2 - p1, p3 - p2);
        loV = min(loV, b);
        hiV = max(hiV, b);
    }

    inline bool iceRebuildCompute(
        uint idx,
        uint2 pos,
        device const float* c1,
        device const float* c2,
        device const float* c3,
        device const float4* lvPL0,
        device const float4* lvPL1,
        device const float4* lvPL2,
        device const float4* lvPL3,
        constant IceRebuildUniforms& u,
        thread float3& outDensity)
    {
        float4 pl0 = lvPL0[idx];
        float4 pl1 = lvPL1[idx];
        float4 pl2 = lvPL2[idx];
        float4 pl3 = lvPL3[idx];

        float3 bC = float3(pl1.x - pl0.x, pl2.x - pl1.x, pl3.x - pl2.x);
        float3 loV = bC;
        float3 hiV = bC;
        if (u.crossBeta != 0u) {
            if (pos.x > 0u)        accumBandCross(lvPL0, lvPL1, lvPL2, lvPL3, idx - 1u, loV, hiV);
            if (pos.x + 1u < u.w)  accumBandCross(lvPL0, lvPL1, lvPL2, lvPL3, idx + 1u, loV, hiV);
            if (pos.y > 0u)        accumBandCross(lvPL0, lvPL1, lvPL2, lvPL3, idx - u.w, loV, hiV);
            if (pos.y + 1u < u.h)  accumBandCross(lvPL0, lvPL1, lvPL2, lvPL3, idx + u.w, loV, hiV);
        }

        const float A_hi[3][3] = { {1.210f, 1.170f, 1.040f}, {1.230f, 1.140f, 0.930f}, {1.130f, 1.080f, 0.970f} };
        const float A_lo[3][3] = { {1.090f, 1.080f, 0.960f}, {1.130f, 1.050f, 0.840f}, {1.040f, 1.020f, 0.890f} };
        const float ALPHA[3] = { 0.015f, 0.015f, 0.025f };

        float c3v = c3[idx];
        float conf[3] = { min(2.0f * c1[idx], 1.0f), c2[idx], c3v * c3v };
        float losv[3] = { loV.x, loV.y, loV.z };
        float hisv[3] = { hiV.x, hiV.y, hiV.z };
        float L0[3] = { pl0.y, pl0.z, pl0.w };
        float L1[3] = { pl1.y, pl1.z, pl1.w };
        float L2[3] = { pl2.y, pl2.z, pl2.w };
        float L3[3] = { pl3.y, pl3.z, pl3.w };

        float rebuilt[3];
        for (uint ch = 0u; ch < 3u; ++ch) {
            float a = L0[ch] + 1.1f * (u.irRef - pl0.x);
            float diffs[3] = {
                (L1[ch] - L0[ch]) * 1.25f,
                (L2[ch] - L1[ch]) * 1.25f,
                (L3[ch] - L2[ch]) * 1.25f
            };
            for (uint l = 0u; l < 3u; ++l) {
                float hv = hisv[l];
                float lv = losv[l];
                float alo = (hv < 0.0f) ? A_hi[ch][l] : A_lo[ch][l];
                float ahi = (hv < 0.0f) ? A_lo[ch][l] : A_hi[ch][l];
                float loT = alo * lv;
                float hiT = ahi * hv;
                float dd = diffs[l];
                float r = (dd < loT) ? (dd - loT) : ((dd > hiT) ? (dd - hiT) : 0.0f);
                a += r * conf[l];
            }
            float dith = 0.0f;
            if (a > u.etaLo && a < u.etaHi) {
                float span = u.etaHi - u.etaLo;
                float env = 4.0f / (span * span) * (a - u.etaLo) * (u.etaHi - a);
                float d = env * (mix13Uniform(ulong(idx), ch) - 0.5f) * ALPHA[ch] * a;
                if (a + d > u.etaLo && a + d < u.etaHi) dith = d;
            }
            rebuilt[ch] = a + dith;
        }
        if (rebuilt[0] > 0.0f && rebuilt[1] > 0.0f && rebuilt[2] > 0.0f) {
            outDensity = float3(max(rebuilt[0], L3[0]), max(rebuilt[1], L3[1]), max(rebuilt[2], L3[2]));
            return true;
        }
        return false;
    }

    kernel void iceRebuildF32Kernel(
        device float* outRgb [[buffer(0)]],
        device uchar* outDone [[buffer(1)]],
        device const uchar* mask [[buffer(2)]],
        device const float* c1 [[buffer(3)]],
        device const float* c2 [[buffer(4)]],
        device const float* c3 [[buffer(5)]],
        device const float4* lvPL0 [[buffer(6)]],
        device const float4* lvPL1 [[buffer(7)]],
        device const float4* lvPL2 [[buffer(8)]],
        device const float4* lvPL3 [[buffer(9)]],
        constant IceRebuildUniforms& u [[buffer(10)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        if (mask[idx] == 0) {
            if (u.writeDone != 0u) outDone[idx] = 0;
            return;
        }
        float3 dFinal;
        if (iceRebuildCompute(idx, pos, c1, c2, c3, lvPL0, lvPL1, lvPL2, lvPL3, u, dFinal)) {
            uint p = 3u * idx;
            outRgb[p]      = max(iceFromDensity(dFinal.x), outRgb[p]);
            outRgb[p + 1u] = max(iceFromDensity(dFinal.y), outRgb[p + 1u]);
            outRgb[p + 2u] = max(iceFromDensity(dFinal.z), outRgb[p + 2u]);
            if (u.writeDone != 0u) outDone[idx] = 1;
        } else {
            if (u.writeDone != 0u) outDone[idx] = 0;
        }
    }

    kernel void iceRebuildU16Kernel(
        device ushort* outRgb [[buffer(0)]],
        device uchar* outDone [[buffer(1)]],
        device const uchar* mask [[buffer(2)]],
        device const float* c1 [[buffer(3)]],
        device const float* c2 [[buffer(4)]],
        device const float* c3 [[buffer(5)]],
        device const float4* lvPL0 [[buffer(6)]],
        device const float4* lvPL1 [[buffer(7)]],
        device const float4* lvPL2 [[buffer(8)]],
        device const float4* lvPL3 [[buffer(9)]],
        constant IceRebuildUniforms& u [[buffer(10)]],
        uint2 pos [[thread_position_in_grid]])
    {
        if (pos.x >= u.w || pos.y >= u.h) return;
        uint idx = pos.y * u.w + pos.x;
        uint p = 3u * idx;
        if (mask[idx] != 0) {
            float3 dFinal;
            if (iceRebuildCompute(idx, pos, c1, c2, c3, lvPL0, lvPL1, lvPL2, lvPL3, u, dFinal)) {
                float orig0 = clamp(float(outRgb[p])      - 300.0f, 0.0f, 65535.0f);
                float orig1 = clamp(float(outRgb[p + 1u]) - 300.0f, 0.0f, 65535.0f);
                float orig2 = clamp(float(outRgb[p + 2u]) - 300.0f, 0.0f, 65535.0f);
                float v0 = max(iceFromDensity(dFinal.x), orig0);
                float v1 = max(iceFromDensity(dFinal.y), orig1);
                float v2 = max(iceFromDensity(dFinal.z), orig2);
                outRgb[p]      = ushort(clamp(v0 + 300.0f + 0.5f, 0.0f, 65535.0f));
                outRgb[p + 1u] = ushort(clamp(v1 + 300.0f + 0.5f, 0.0f, 65535.0f));
                outRgb[p + 2u] = ushort(clamp(v2 + 300.0f + 0.5f, 0.0f, 65535.0f));
                if (u.writeDone != 0u) outDone[idx] = 1;
                return;
            }
        }
        if (outRgb[p]      < 300) outRgb[p]      = 300;
        if (outRgb[p + 1u] < 300) outRgb[p + 1u] = 300;
        if (outRgb[p + 2u] < 300) outRgb[p + 2u] = 300;
        if (u.writeDone != 0u) outDone[idx] = 0;
    }
    """#
}
