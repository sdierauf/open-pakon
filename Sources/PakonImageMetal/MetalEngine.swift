import Foundation
import Metal
import PakonImageCore

public final class MetalEngine {
    public static let shared: MetalEngine? = MetalEngine()

    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let library: MTLLibrary
    private let psoLock = NSLock()
    private var psoCache: [String: MTLComputePipelineState] = [:]

    private let dummyBuf: MTLBuffer
    private let cacheLock = NSLock()
    private var lutCache: [(storage: [Float], ptr: UnsafePointer<Float>, buf: MTLBuffer)] = []
    private var tableCache: [(storage: [SIMD4<Float>], ptr: UnsafePointer<SIMD4<Float>>, n: Int, buf: MTLBuffer)] = []
    private var nraSigmaCache: [(storage: [[Int16]], p0: UnsafePointer<Int16>, p1: UnsafePointer<Int16>, p2: UnsafePointer<Int16>, buf: MTLBuffer)] = []
    private var u16LutCache: [(storage: [Float], ptr: UnsafePointer<Float>, buf: MTLBuffer)] = []
    private var d2fLutCache: [(storage: [Double], ptr: UnsafePointer<Double>, buf: MTLBuffer)] = []

    private let bufPoolLock = NSLock()
    private var sharedPool: [MTLBuffer] = []
    private var privatePool: [MTLBuffer] = []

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
            self.device = dev
            self.queue = q
            self.library = lib
            self.dummyBuf = dummy
        } catch {
            fputs("MetalEngine disabled (fallback to CPU): \(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    private func pso(_ name: String) -> MTLComputePipelineState? {
        psoLock.lock()
        if let cached = psoCache[name] {
            psoLock.unlock()
            return cached
        }
        psoLock.unlock()
        guard let fn = library.makeFunction(name: name),
              let state = try? device.makeComputePipelineState(function: fn) else {
            return nil
        }
        psoLock.lock()
        psoCache[name] = state
        psoLock.unlock()
        return state
    }

    private func acquireBuffer(minLength: Int, privateStorage: Bool) -> MTLBuffer? {
        guard minLength > 0 else { return nil }
        let unit = 256 * 1024
        let rounded = ((minLength + unit - 1) / unit) * unit
        bufPoolLock.lock()
        if privateStorage {
            if let idx = privatePool.firstIndex(where: { $0.length >= minLength && $0.length <= max(minLength * 2, 2 * 1024 * 1024) }) {
                let buf = privatePool.remove(at: idx)
                bufPoolLock.unlock()
                return buf
            }
        } else {
            if let idx = sharedPool.firstIndex(where: { $0.length >= minLength && $0.length <= max(minLength * 2, 2 * 1024 * 1024) }) {
                let buf = sharedPool.remove(at: idx)
                bufPoolLock.unlock()
                return buf
            }
        }
        bufPoolLock.unlock()
        return device.makeBuffer(length: rounded, options: privateStorage ? .storageModePrivate : .storageModeShared)
    }

    private func releaseBuffer(_ buf: MTLBuffer, privateStorage: Bool) {
        bufPoolLock.lock()
        if privateStorage {
            if privatePool.count < 6 { privatePool.append(buf) }
        } else {
            if sharedPool.count < 4 { sharedPool.append(buf) }
        }
        bufPoolLock.unlock()
    }

    private func cachedFloatBuffer(_ values: [Float]) -> MTLBuffer? {
        guard !values.isEmpty, let ptr = values.withUnsafeBufferPointer({ $0.baseAddress }) else { return nil }
        let count = values.count
        cacheLock.lock()
        for entry in u16LutCache where entry.ptr == ptr && entry.storage.count == count {
            let buf = entry.buf
            cacheLock.unlock()
            return buf
        }
        cacheLock.unlock()
        guard let buf = makeBuffer(values) else { return nil }
        cacheLock.lock()
        if !u16LutCache.contains(where: { $0.ptr == ptr && $0.storage.count == count }) {
            if u16LutCache.count >= 8 { u16LutCache.removeFirst() }
            u16LutCache.append((storage: values, ptr: ptr, buf: buf))
        }
        cacheLock.unlock()
        return buf
    }

    private func cachedDoubleAsFloatBuffer(_ values: [Double]) -> MTLBuffer? {
        guard !values.isEmpty, let ptr = values.withUnsafeBufferPointer({ $0.baseAddress }) else { return nil }
        let count = values.count
        cacheLock.lock()
        for entry in d2fLutCache where entry.ptr == ptr && entry.storage.count == count {
            let buf = entry.buf
            cacheLock.unlock()
            return buf
        }
        cacheLock.unlock()
        let floats = values.map { Float($0) }
        guard let buf = makeBuffer(floats) else { return nil }
        cacheLock.lock()
        if !d2fLutCache.contains(where: { $0.ptr == ptr && $0.storage.count == count }) {
            if d2fLutCache.count >= 12 { d2fLutCache.removeFirst() }
            d2fLutCache.append((storage: values, ptr: ptr, buf: buf))
        }
        cacheLock.unlock()
        return buf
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
        bufPoolLock.lock()
        sharedPool.removeAll()
        privatePool.removeAll()
        bufPoolLock.unlock()
    }

    /// Releases both scratch buffer pools AND all cached LUT/table/sigma GPU buffers.
    public func purgeAllCaches() {
        purgeScratchPool()
        cacheLock.lock()
        lutCache.removeAll()
        tableCache.removeAll()
        nraSigmaCache.removeAll()
        u16LutCache.removeAll()
        d2fLutCache.removeAll()
        cacheLock.unlock()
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
        guard let flatFieldPSO = pso("decodeFlatFieldKernel"),
              rgb.rows > 0, rgb.cols > 0, rgb.channels == 3,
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
            zone: adj?.zoneAdjust ?? .zero,
            grey: grey
        )
    }

    private struct RenderScpUniforms {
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
        var zoneLights: Float; var zoneDarks: Float
        var zoneWhites: Float; var zoneBlacks: Float
        var hi0: Float; var hi1: Float; var hi2: Float
        var sh0: Float; var sh1: Float; var sh2: Float
    }

    private struct UnsharpLutUniforms {
        var w: UInt32
        var h: UInt32
        var tableN: UInt32
        var grey: UInt32
        var sharp: Float
        var _pad0: Float
        var _pad1: Float
        var _pad2: Float
    }

    private struct NraUniforms {
        var w: UInt32
        var h: UInt32
    }

    private func packMatrix(_ matrix: Matrix3x10) -> (flat: [Float], isLinear: Bool) {
        var flatMat = [Float](repeating: 0, count: 30)
        var isLinear = true
        for c in 0..<3 {
            for k in 0..<10 {
                let v = matrix[c][k]
                flatMat[c * 10 + k] = v
                if k >= 3 && k <= 8 && v != 0 { isLinear = false }
            }
        }
        return (flatMat, isLinear)
    }

    private func makeScpBuffer(_ bakedScp: [[Float]]?) -> (buf: MTLBuffer, has: Bool)? {
        guard let scp = bakedScp, scp.count == 3, scp[0].count >= 4096, scp[1].count >= 4096, scp[2].count >= 4096 else {
            return (dummyBuf, false)
        }
        guard let sb = device.makeBuffer(length: 3 * 4096 * 4, options: .storageModeShared) else { return nil }
        let dst = sb.contents().bindMemory(to: Float.self, capacity: 3 * 4096)
        for c in 0..<3 {
            scp[c].withUnsafeBufferPointer { src in
                _ = memcpy(dst.advanced(by: c * 4096), src.baseAddress!, 4096 * 4)
            }
        }
        return (sb, true)
    }

    private func makeRenderUniforms(
        w: Int, h: Int, tableN: Int,
        hasBakedScp: Bool, bal: Balance?,
        fallField: FalloffField?, hasTone: Bool,
        contrast: Float, offsets: (Float, Float, Float)?,
        zone: ZoneAdjust = .zero,
        grey: Bool, isLinear: Bool,
        useNraInput: Bool = false
    ) -> RenderScpUniforms {
        let hasBalOnly = !hasBakedScp && bal != nil
        var flags: UInt32 = 0
        if hasBakedScp { flags |= 1 }
        if hasBalOnly { flags |= 2 }
        if fallField != nil { flags |= 4 }
        if hasTone { flags |= 8 }
        if offsets != nil { flags |= 16 }
        if grey { flags |= 32 }
        if isLinear { flags |= 64 }
        if useNraInput { flags |= 128 }
        if zone.isActive { flags |= 256 }
        let b = bal ?? Balance()
        let uOff = offsets ?? (0, 0, 0)
        return RenderScpUniforms(
            w: UInt32(w),
            h: UInt32(h),
            tableN: UInt32(tableN),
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
            _pad: 0,
            zoneLights: zone.lights, zoneDarks: zone.darks,
            zoneWhites: zone.whites, zoneBlacks: zone.blacks,
            hi0: zone.hi0, hi1: zone.hi1, hi2: zone.hi2,
            sh0: zone.sh0, sh1: zone.sh1, sh2: zone.sh2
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
        zone: ZoneAdjust = .zero,
        grey: Bool
    ) -> ImageU16? {
        let h = rgb.rows, w = rgb.cols
        let count = w * h
        let n3 = count * 3
        let byteLen = n3 * 2
        guard let renderOemPSO = pso("renderOemKernel"),
              w > 0, h > 0, rgb.channels == 3, rgb.data.count == n3,
              table.n >= 2, table.data4.count == table.n * table.n * table.n,
              lut.count >= 16384,
              matrix.count == 3, matrix.allSatisfy({ $0.count == 10 }),
              let imgBuf = acquireBuffer(minLength: byteLen, privateStorage: false),
              let lutBuf = cachedLutBuffer(lut),
              let tblBuf = cachedTableBuffer(table),
              let scpInfo = makeScpBuffer(bakedScp) else {
            return nil
        }
        defer { releaseBuffer(imgBuf, privateStorage: false) }

        rgb.data.withUnsafeBytes { raw in
            _ = memcpy(imgBuf.contents(), raw.baseAddress!, byteLen)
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

        let (flatMat, isLinear) = packMatrix(matrix)
        var uni = makeRenderUniforms(
            w: w, h: h, tableN: table.n,
            hasBakedScp: scpInfo.has, bal: bal,
            fallField: hasFalloff ? fallField : nil, hasTone: hasTone,
            contrast: contrast, offsets: offsets, zone: zone,
            grey: grey, isLinear: isLinear
        )

        guard let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else { return nil }
        enc.setComputePipelineState(renderOemPSO)
        enc.setBuffer(imgBuf, offset: 0, index: 0)
        enc.setBuffer(lutBuf, offset: 0, index: 1)
        enc.setBuffer(tblBuf, offset: 0, index: 2)
        enc.setBuffer(scpInfo.buf, offset: 0, index: 3)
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

        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dst, initializedCount in
            let ptr = imgBuf.contents().bindMemory(to: UInt16.self, capacity: n3)
            _ = memcpy(dst.baseAddress!, ptr, byteLen)
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }

    public func renderOemFull(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        table: Table3D,
        bakedScp: [[Float]]?,
        bal: Balance?,
        fallField: FalloffField?,
        pointTone: [Float]?,
        nraSigma: [[Int16]]?,
        contrast: Float,
        offsets: (Float, Float, Float)?,
        zone: ZoneAdjust = .zero,
        sharp: Float,
        grey: Bool
    ) -> ImageU16? {
        if nraSigma == nil && sharp == 0 {
            return renderOemScp(
                rgb: rgb, matrix: matrix, lut: lut, table: table,
                bakedScp: bakedScp, bal: bal, fallField: fallField,
                pointTone: pointTone, contrast: contrast, offsets: offsets, zone: zone, grey: grey
            )
        }
        let h = rgb.rows, w = rgb.cols
        let count = w * h
        let n3 = count * 3
        let u16Bytes = n3 * 2
        let f4Bytes = count * 16
        guard let postPSO = pso("rpdPostStageKernel"),
              let unsharpLutPSO = pso("unsharpAndLutKernel"),
              w > 0, h > 0, rgb.channels == 3, rgb.data.count == n3,
              table.n >= 2, table.data4.count == table.n * table.n * table.n,
              lut.count >= 16384,
              matrix.count == 3, matrix.allSatisfy({ $0.count == 10 }),
              let imgBuf = acquireBuffer(minLength: u16Bytes, privateStorage: false),
              let rpdF4Buf = acquireBuffer(minLength: f4Bytes, privateStorage: true),
              let lutBuf = cachedLutBuffer(lut),
              let tblBuf = cachedTableBuffer(table),
              let scpInfo = makeScpBuffer(bakedScp) else {
            return nil
        }
        defer {
            releaseBuffer(imgBuf, privateStorage: false)
            releaseBuffer(rpdF4Buf, privateStorage: true)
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

        var baseBuf: MTLBuffer?
        var nraBuf: MTLBuffer?
        var sigBuf: MTLBuffer?
        var basePSO: MTLComputePipelineState?
        var nraPSO: MTLComputePipelineState?
        let useNra = nraSigma != nil
        if let sigma = nraSigma {
            guard let bPSO = pso("rpdBaseKernel"),
                  let nPSO = pso("nraStarKernel"),
                  let sBuf = cachedNraSigmaBuffer(sigma),
                  let bBuf = acquireBuffer(minLength: u16Bytes, privateStorage: true),
                  let fBuf = acquireBuffer(minLength: u16Bytes, privateStorage: true) else {
                return nil
            }
            basePSO = bPSO
            nraPSO = nPSO
            sigBuf = sBuf
            baseBuf = bBuf
            nraBuf = fBuf
        }
        defer {
            if let b = baseBuf { releaseBuffer(b, privateStorage: true) }
            if let f = nraBuf { releaseBuffer(f, privateStorage: true) }
        }

        rgb.data.withUnsafeBytes { raw in
            _ = memcpy(imgBuf.contents(), raw.baseAddress!, u16Bytes)
        }

        let (flatMat, isLinear) = packMatrix(matrix)
        var uni = makeRenderUniforms(
            w: w, h: h, tableN: table.n,
            hasBakedScp: scpInfo.has, bal: bal,
            fallField: hasFalloff ? fallField : nil, hasTone: hasTone,
            contrast: contrast, offsets: offsets, zone: zone,
            grey: false, isLinear: isLinear, useNraInput: useNra
        )
        var uUni = UnsharpLutUniforms(
            w: UInt32(w), h: UInt32(h), tableN: UInt32(table.n),
            grey: grey ? 1 : 0, sharp: sharp,
            _pad0: 0, _pad1: 0, _pad2: 0
        )

        guard let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else { return nil }
        let grid2D = MTLSize(width: w, height: h, depth: 1)
        let tg2D = MTLSize(width: 16, height: 16, depth: 1)
        let tgCount = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)

        if let bPSO = basePSO, let nPSO = nraPSO, let bBuf = baseBuf, let fBuf = nraBuf, let sBuf = sigBuf {
            enc.setComputePipelineState(bPSO)
            enc.setBuffer(imgBuf, offset: 0, index: 0)
            enc.setBuffer(bBuf, offset: 0, index: 1)
            enc.setBuffer(lutBuf, offset: 0, index: 2)
            flatMat.withUnsafeBytes { raw in enc.setBytes(raw.baseAddress!, length: raw.count, index: 3) }
            enc.setBytes(&uni, length: MemoryLayout<RenderScpUniforms>.stride, index: 4)
            enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)

            var nUni = NraUniforms(w: UInt32(w), h: UInt32(h))
            enc.setComputePipelineState(nPSO)
            enc.setBuffer(bBuf, offset: 0, index: 0)
            enc.setBuffer(fBuf, offset: 0, index: 1)
            enc.setBuffer(sBuf, offset: 0, index: 2)
            Self.nraRecip.withUnsafeBytes { raw in enc.setBytes(raw.baseAddress!, length: raw.count, index: 3) }
            enc.setBytes(&nUni, length: MemoryLayout<NraUniforms>.stride, index: 4)
            enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tg2D)

            enc.setComputePipelineState(postPSO)
            enc.setBuffer(fBuf, offset: 0, index: 0)
        } else {
            enc.setComputePipelineState(postPSO)
            enc.setBuffer(imgBuf, offset: 0, index: 0)
        }
        enc.setBuffer(rpdF4Buf, offset: 0, index: 1)
        enc.setBuffer(lutBuf, offset: 0, index: 2)
        enc.setBuffer(scpInfo.buf, offset: 0, index: 3)
        enc.setBuffer(fallBuf, offset: 0, index: 4)
        enc.setBuffer(toneBuf, offset: 0, index: 5)
        flatMat.withUnsafeBytes { raw in enc.setBytes(raw.baseAddress!, length: raw.count, index: 6) }
        enc.setBytes(&uni, length: MemoryLayout<RenderScpUniforms>.stride, index: 7)
        enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)

        enc.setComputePipelineState(unsharpLutPSO)
        enc.setBuffer(rpdF4Buf, offset: 0, index: 0)
        enc.setBuffer(imgBuf, offset: 0, index: 1)
        enc.setBuffer(tblBuf, offset: 0, index: 2)
        enc.setBytes(&uUni, length: MemoryLayout<UnsharpLutUniforms>.stride, index: 3)
        enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tg2D)

        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }

        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dst, initializedCount in
            let ptr = imgBuf.contents().bindMemory(to: UInt16.self, capacity: n3)
            _ = memcpy(dst.baseAddress!, ptr, u16Bytes)
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }

    public func renderRpdFrontHalf(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        bakedScp: [[Float]]?,
        bal: Balance?,
        fallField: FalloffField?,
        nraSigma: [[Int16]]?
    ) -> [Float]? {
        let h = rgb.rows, w = rgb.cols
        let count = w * h
        let n3 = count * 3
        let u16Bytes = n3 * 2
        let f3Bytes = n3 * 4
        guard let postPSO = pso("rpdPostStageF3Kernel"),
              w > 0, h > 0, rgb.channels == 3, rgb.data.count == n3,
              lut.count >= 16384,
              matrix.count == 3, matrix.allSatisfy({ $0.count == 10 }),
              let imgBuf = acquireBuffer(minLength: u16Bytes, privateStorage: false),
              let outF3Buf = acquireBuffer(minLength: f3Bytes, privateStorage: false),
              let lutBuf = cachedLutBuffer(lut),
              let scpInfo = makeScpBuffer(bakedScp) else {
            return nil
        }
        defer {
            releaseBuffer(imgBuf, privateStorage: false)
            releaseBuffer(outF3Buf, privateStorage: false)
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

        var baseBuf: MTLBuffer?
        var nraBuf: MTLBuffer?
        var sigBuf: MTLBuffer?
        var basePSO: MTLComputePipelineState?
        var nraPSO: MTLComputePipelineState?
        let useNra = nraSigma != nil
        if let sigma = nraSigma {
            guard let bPSO = pso("rpdBaseKernel"),
                  let nPSO = pso("nraStarKernel"),
                  let sBuf = cachedNraSigmaBuffer(sigma),
                  let bBuf = acquireBuffer(minLength: u16Bytes, privateStorage: true),
                  let fBuf = acquireBuffer(minLength: u16Bytes, privateStorage: true) else {
                return nil
            }
            basePSO = bPSO
            nraPSO = nPSO
            sigBuf = sBuf
            baseBuf = bBuf
            nraBuf = fBuf
        }
        defer {
            if let b = baseBuf { releaseBuffer(b, privateStorage: true) }
            if let f = nraBuf { releaseBuffer(f, privateStorage: true) }
        }

        rgb.data.withUnsafeBytes { raw in
            _ = memcpy(imgBuf.contents(), raw.baseAddress!, u16Bytes)
        }

        let (flatMat, isLinear) = packMatrix(matrix)
        var uni = makeRenderUniforms(
            w: w, h: h, tableN: 52,
            hasBakedScp: scpInfo.has, bal: bal,
            fallField: hasFalloff ? fallField : nil, hasTone: false,
            contrast: 0, offsets: nil,
            grey: false, isLinear: isLinear, useNraInput: useNra
        )

        guard let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else { return nil }
        let grid2D = MTLSize(width: w, height: h, depth: 1)
        let tg2D = MTLSize(width: 16, height: 16, depth: 1)
        let tgCount = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)

        if let bPSO = basePSO, let nPSO = nraPSO, let bBuf = baseBuf, let fBuf = nraBuf, let sBuf = sigBuf {
            enc.setComputePipelineState(bPSO)
            enc.setBuffer(imgBuf, offset: 0, index: 0)
            enc.setBuffer(bBuf, offset: 0, index: 1)
            enc.setBuffer(lutBuf, offset: 0, index: 2)
            flatMat.withUnsafeBytes { raw in enc.setBytes(raw.baseAddress!, length: raw.count, index: 3) }
            enc.setBytes(&uni, length: MemoryLayout<RenderScpUniforms>.stride, index: 4)
            enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)

            var nUni = NraUniforms(w: UInt32(w), h: UInt32(h))
            enc.setComputePipelineState(nPSO)
            enc.setBuffer(bBuf, offset: 0, index: 0)
            enc.setBuffer(fBuf, offset: 0, index: 1)
            enc.setBuffer(sBuf, offset: 0, index: 2)
            Self.nraRecip.withUnsafeBytes { raw in enc.setBytes(raw.baseAddress!, length: raw.count, index: 3) }
            enc.setBytes(&nUni, length: MemoryLayout<NraUniforms>.stride, index: 4)
            enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tg2D)

            enc.setComputePipelineState(postPSO)
            enc.setBuffer(fBuf, offset: 0, index: 0)
        } else {
            enc.setComputePipelineState(postPSO)
            enc.setBuffer(imgBuf, offset: 0, index: 0)
        }
        enc.setBuffer(outF3Buf, offset: 0, index: 1)
        enc.setBuffer(lutBuf, offset: 0, index: 2)
        enc.setBuffer(scpInfo.buf, offset: 0, index: 3)
        enc.setBuffer(fallBuf, offset: 0, index: 4)
        enc.setBuffer(dummyBuf, offset: 0, index: 5)
        flatMat.withUnsafeBytes { raw in enc.setBytes(raw.baseAddress!, length: raw.count, index: 6) }
        enc.setBytes(&uni, length: MemoryLayout<RenderScpUniforms>.stride, index: 7)
        enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }

        return [Float](unsafeUninitializedCapacity: n3) { dst, initializedCount in
            let ptr = outF3Buf.contents().bindMemory(to: Float.self, capacity: n3)
            _ = memcpy(dst.baseAddress!, ptr, f3Bytes)
            initializedCount = n3
        }
    }

    public func finishRpdUnsharpLut(
        rpd: [Float],
        width w: Int,
        height h: Int,
        contrast: Float,
        offsets: (Float, Float, Float)?,
        zone: ZoneAdjust = .zero,
        sharp: Float,
        grey: Bool,
        table: Table3D
    ) -> ImageU16? {
        let count = w * h
        let n3 = count * 3
        let f3Bytes = n3 * 4
        let f4Bytes = count * 16
        let u16Bytes = n3 * 2
        guard let packPSO = pso("rpdF3ToF4AdjKernel"),
              let unsharpLutPSO = pso("unsharpAndLutKernel"),
              w > 0, h > 0, rpd.count == n3,
              table.n >= 2, table.data4.count == table.n * table.n * table.n,
              let inF3Buf = acquireBuffer(minLength: f3Bytes, privateStorage: false),
              let f4Buf = acquireBuffer(minLength: f4Bytes, privateStorage: true),
              let outU16Buf = acquireBuffer(minLength: u16Bytes, privateStorage: false),
              let tblBuf = cachedTableBuffer(table) else {
            return nil
        }
        defer {
            releaseBuffer(inF3Buf, privateStorage: false)
            releaseBuffer(f4Buf, privateStorage: true)
            releaseBuffer(outU16Buf, privateStorage: false)
        }
        rpd.withUnsafeBytes { raw in
            _ = memcpy(inF3Buf.contents(), raw.baseAddress!, f3Bytes)
        }
        var pFlags: UInt32 = offsets != nil ? 16 : 0
        if zone.isActive { pFlags |= 256 }
        var pUni = RenderScpUniforms(
            w: UInt32(w), h: UInt32(h), tableN: UInt32(table.n),
            flags: pFlags,
            fallCx: 0, fallCy: 0, fallMaxIdx: 0, fallMax: 4095,
            contrast: contrast, pivot: Colour.contrastPivot,
            gain0: 1, gain1: 1, gain2: 1,
            off0: 0, off1: 0, off2: 0,
            user0: offsets?.0 ?? 0, user1: offsets?.1 ?? 0, user2: offsets?.2 ?? 0,
            _pad: 0,
            zoneLights: zone.lights, zoneDarks: zone.darks,
            zoneWhites: zone.whites, zoneBlacks: zone.blacks,
            hi0: zone.hi0, hi1: zone.hi1, hi2: zone.hi2,
            sh0: zone.sh0, sh1: zone.sh1, sh2: zone.sh2
        )
        var uUni = UnsharpLutUniforms(
            w: UInt32(w), h: UInt32(h), tableN: UInt32(table.n),
            grey: grey ? 1 : 0, sharp: sharp,
            _pad0: 0, _pad1: 0, _pad2: 0
        )
        guard let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else { return nil }
        let grid2D = MTLSize(width: w, height: h, depth: 1)
        let tg2D = MTLSize(width: 16, height: 16, depth: 1)
        let tgCount = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)

        enc.setComputePipelineState(packPSO)
        enc.setBuffer(inF3Buf, offset: 0, index: 0)
        enc.setBuffer(f4Buf, offset: 0, index: 1)
        enc.setBytes(&pUni, length: MemoryLayout<RenderScpUniforms>.stride, index: 2)
        enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)

        enc.setComputePipelineState(unsharpLutPSO)
        enc.setBuffer(f4Buf, offset: 0, index: 0)
        enc.setBuffer(outU16Buf, offset: 0, index: 1)
        enc.setBuffer(tblBuf, offset: 0, index: 2)
        enc.setBytes(&uUni, length: MemoryLayout<UnsharpLutUniforms>.stride, index: 3)
        enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tg2D)

        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }

        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dst, initializedCount in
            let ptr = outU16Buf.contents().bindMemory(to: UInt16.self, capacity: n3)
            _ = memcpy(dst.baseAddress!, ptr, u16Bytes)
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }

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
              let clutBuf = cachedTableBuffer(sp.link.clut),
              let out0 = cachedDoubleAsFloatBuffer(sp.link.outp[0]),
              let out1 = cachedDoubleAsFloatBuffer(sp.link.outp[1]),
              let out2 = cachedDoubleAsFloatBuffer(sp.link.outp[2]),
              let tblBuf = cachedTableBuffer(table) else {
            return nil
        }
        defer { releaseBuffer(imgBuf, privateStorage: false) }

        var f4Buf: MTLBuffer?
        var unsharpPSO: MTLComputePipelineState?
        if sharp > 0 {
            guard let uPSO = pso("unsharpAndLutKernel"),
                  let fBuf = acquireBuffer(minLength: f4Bytes, privateStorage: true) else {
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

        guard let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else { return nil }
        let grid2D = MTLSize(width: w, height: h, depth: 1)
        let tg2D = MTLSize(width: 16, height: 16, depth: 1)
        enc.setComputePipelineState(slidePSO)
        enc.setBuffer(imgBuf, offset: 0, index: 0)
        enc.setBuffer(dLutBuf, offset: 0, index: 1)
        enc.setBuffer(in0, offset: 0, index: 2)
        enc.setBuffer(in1, offset: 0, index: 3)
        enc.setBuffer(in2, offset: 0, index: 4)
        enc.setBuffer(clutBuf, offset: 0, index: 5)
        enc.setBuffer(out0, offset: 0, index: 6)
        enc.setBuffer(out1, offset: 0, index: 7)
        enc.setBuffer(out2, offset: 0, index: 8)
        enc.setBuffer(f4Buf ?? tblBuf, offset: 0, index: 9)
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
            enc.setBuffer(tblBuf, offset: 0, index: 2)
            enc.setBytes(&uUni, length: MemoryLayout<UnsharpLutUniforms>.stride, index: 3)
            enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tg2D)
        }

        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }

        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dst, initializedCount in
            let ptr = imgBuf.contents().bindMemory(to: UInt16.self, capacity: n3)
            _ = memcpy(dst.baseAddress!, ptr, u16Bytes)
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }

    public func applyTable3DU16(_ img: inout ImageU16, table: Table3D) -> Bool {
        let count = img.rows * img.cols
        let n3 = count * 3
        let u16Bytes = n3 * 2
        guard let lutPSO = pso("applyLut3DKernel"),
              count > 0, img.channels == 3, img.data.count == n3,
              table.n >= 2, table.data4.count == table.n * table.n * table.n,
              let imgBuf = acquireBuffer(minLength: u16Bytes, privateStorage: false),
              let tblBuf = cachedTableBuffer(table) else {
            return false
        }
        defer { releaseBuffer(imgBuf, privateStorage: false) }
        img.data.withUnsafeBytes { raw in
            _ = memcpy(imgBuf.contents(), raw.baseAddress!, u16Bytes)
        }
        var params = SIMD2<UInt32>(UInt32(count), UInt32(table.n))
        guard dispatch1D(lutPSO, count: count, encode: { enc in
            enc.setBuffer(imgBuf, offset: 0, index: 0)
            enc.setBuffer(tblBuf, offset: 0, index: 1)
            enc.setBytes(&params, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 2)
        }) else { return false }
        let ptr = imgBuf.contents().bindMemory(to: UInt16.self, capacity: n3)
        img.data.withUnsafeMutableBufferPointer { dst in
            _ = memcpy(dst.baseAddress!, ptr, u16Bytes)
        }
        return true
    }

    public func applyNra(_ rgb: inout [UInt16], width w: Int, height h: Int, sigma: [[Int16]]) -> Bool {
        let count = w * h
        let byteCount = count * 3 * 2
        guard let nraStarPSO = pso("nraStarKernel"),
              w > 0, h > 0, rgb.count == count * 3,
              let srcBuf = acquireBuffer(minLength: byteCount, privateStorage: false),
              let dstBuf = acquireBuffer(minLength: byteCount, privateStorage: false),
              let sigBuf = cachedNraSigmaBuffer(sigma),
              let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            return false
        }
        defer {
            releaseBuffer(srcBuf, privateStorage: false)
            releaseBuffer(dstBuf, privateStorage: false)
        }
        rgb.withUnsafeBytes { raw in
            _ = memcpy(srcBuf.contents(), raw.baseAddress!, byteCount)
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

        let ptr = dstBuf.contents().bindMemory(to: UInt16.self, capacity: count * 3)
        rgb.withUnsafeMutableBufferPointer { dst in
            _ = memcpy(dst.baseAddress!, ptr, byteCount)
        }
        return true
    }

    public func applyEbpGainGamma(f: inout EbpFPlanes, params p: HqParams, lossModel: Bool) -> Bool {
        let count = f.w * f.h
        let fBytes = count * 4
        guard let ebpGainGammaPSO = pso("ebpGainGammaKernel"),
              f.w > 0, f.h > 0, f.p.count == 3,
              f.p[0].count == count, f.p[1].count == count, f.p[2].count == count,
              let rBuf = acquireBuffer(minLength: fBytes, privateStorage: false),
              let gBuf = acquireBuffer(minLength: fBytes, privateStorage: false),
              let bBuf = acquireBuffer(minLength: fBytes, privateStorage: false) else {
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
        guard let gatePSO = pso(isU16 ? "iceDensityGateU16Kernel" : "iceDensityGateF32Kernel"),
              let confPSO = pso("iceConfidenceAndWeightKernel"),
              let maskPSO = pso("iceDecideMaskKernel"),
              let lv0PSO = pso("iceLevel0Kernel"),
              let lv1PSO = pso("iceLevel1Kernel"),
              let lv2PSO = pso("iceLevel2TentKernel"),
              let rebuildPSO = pso(isU16 ? "iceRebuildU16Kernel" : "iceRebuildF32Kernel") else {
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

        let n3 = n * 3
        let rgbBytes = n3 * 2
        let irBytes = n * 2
        guard let rgbBuf = acquireBuffer(minLength: rgbBytes, privateStorage: false),
              let irBuf = acquireBuffer(minLength: irBytes, privateStorage: false) else {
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
