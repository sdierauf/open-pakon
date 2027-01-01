import Foundation
import Metal
import PakonImageCore
import Synchronization

public final class MetalEngine: @unchecked Sendable {
    public static let shared: MetalEngine? = MetalEngine()

    public static let allKernelNames: [String] = [
        "decodeFlatFieldKernel",
        "renderOemKernel",
        "rpdBaseKernel",
        "rpdPostStageKernel",
        "rpdPostStageF3Kernel",
        "rpdF3ToF4AdjKernel",
        "unsharpAndLutKernel",
        "renderSlideKernel",
        "renderSlideToF4Kernel",
        "applyLut3DKernel",
        "nraStarKernel",
        "ebpGainGammaKernel",
        "iceDensityGateF32Kernel",
        "iceDensityGateU16Kernel",
        "iceConfidenceAndWeightKernel",
        "iceDecideMaskKernel",
        "iceLevel0Kernel",
        "iceLevel1Kernel",
        "iceLevel2TentKernel",
        "iceRebuildF32Kernel",
        "iceRebuildU16Kernel",
        "claheHistKernel",
        "claheCdfKernel",
        "claheApplyKernel",
        "filmSeparableBlurHKernel",
        "filmSeparableBlurVKernel",
        "filmRlExtractKernel",
        "filmRlAbsDiffKernel",
        "filmRlMaskBoundsKernel",
        "filmRlRatioKernel",
        "filmRlUpdateKernel",
        "filmRlWriteSrgbKernel",
        "filmRlToOklabKernel",
        "filmDyeChromaApplyKernel",
        "filmSrgbToOklabKernel",
        "filmPyrDownHKernel",
        "filmPyrDownVKernel",
        "filmPyrUpHKernel",
        "filmPyrUpVKernel",
        "filmLapRemapKernel",
        "filmLapAccumKernel",
        "filmLapBlendFineKernel",
        "filmPyrAddKernel",
        "filmOklabToSrgbKernel",
        "frontierChainKernel",
        "frontierHtLumaKernel",
        "frontierHtIirHKernel",
        "frontierHtIirVKernel",
        "frontierHtApplyKernel",
        "frontierSharpLpf9VKernel",
        "frontierSharpLpf9HKernel",
        "frontierSharpLpf3HKernel",
        "frontierSharpLpf3VKernel",
        "frontierSharpClassifyKernel",
        "frontierSharpYmixKernel",
        "frontierFinishKernel",
    ]

    public let device: MTLDevice
    private let queue: MTLCommandQueue
    private let library: MTLLibrary
    private let psoCache = Mutex<[String: MTLComputePipelineState]>([:])

    private let dummyBuf: MTLBuffer
    public var dummyBuffer: MTLBuffer { dummyBuf }

    private let lutCache = MetalResourceCache<MetalBytesCacheKey<Float>, MTLBuffer>(capacity: 4)
    private let tableCache = MetalResourceCache<UInt64, MTLBuffer>(capacity: 8)
    private let tableTextureCache = MetalResourceCache<UInt64, MTLTexture>(capacity: 8)
    private let nraSigmaCache = MetalResourceCache<MetalNraSigmaKey, MTLBuffer>(capacity: 4)
    private let u16LutCache = MetalResourceCache<MetalBytesCacheKey<Float>, MTLBuffer>(capacity: 8)
    private let d2fLutCache = MetalResourceCache<MetalBytesCacheKey<Double>, MTLBuffer>(capacity: 12)

    private struct BufferPools {
        var shared: [MTLBuffer] = []
        var priv: [MTLBuffer] = []
    }
    private let bufferPools = Mutex(BufferPools())

    private let iceSemaphore = DispatchSemaphore(value: 2)
    internal let filmPostSemaphore = DispatchSemaphore(value: 2)
    internal let frontierSemaphore = DispatchSemaphore(value: 2)
    internal let frontierCubeCache = MetalResourceCache<UInt64, FrontierCubeBuffers>(capacity: 8)
    internal let frontierSharpCache = MetalResourceCache<MetalBytesCacheKey<UInt8>, FrontierSharpBuffers>(capacity: 16)
    internal let frontierStdtoneCache = MetalResourceCache<MetalBytesCacheKey<Float>, MTLBuffer>(capacity: 8)

    private struct IcePoolState {
        var pool: [IceScratch] = []
        var idleWorkItem: DispatchWorkItem?
    }
    private let icePoolState = Mutex(IcePoolState())
    private static let iceIdlePurgeDelay: TimeInterval = 15.0

    private let memoryPressureSource = Mutex<DispatchSourceMemoryPressure?>(nil)

    private static let loggedFallbackReasons = Mutex<Set<String>>([])

    public static func logFallbackOnce(_ reason: String) {
        let isNew = loggedFallbackReasons.withLock { $0.insert(reason).inserted }
        if isNew {
            fputs("[MetalEngine] CPU fallback: \(reason)\n", stderr)
        }
    }

    private static let nraRecip: [UInt32] = (0...40).map { (k: Int) -> UInt32 in
        let num: UInt64 = 1 &<< 30
        let den: UInt64 = UInt64(k + 1)
        return UInt32((num / den) + 1)
    }

    private static func contentDigest(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        let prime: UInt64 = 0x100000001b3
        let count = bytes.count
        h ^= UInt64(bitPattern: Int64(count))
        h = h &* prime
        guard count > 0 else { return h }
        let wordCount = count / 8
        let stride = max(1, wordCount / 512)
        var i = 0
        while i < wordCount {
            h ^= bytes.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)
            h = h &* prime
            i += stride
        }
        let remStart = wordCount * 8
        if remStart < count {
            for idx in remStart..<count {
                h ^= UInt64(bytes[idx])
                h = h &* prime
            }
        }
        h ^= UInt64(bytes[0])
        h = h &* prime
        h ^= UInt64(bytes[count - 1])
        h = h &* prime
        return h
    }

    internal static func bytesEqual<T: BitwiseCopyable>(_ a: [T], _ b: [T]) -> Bool {
        guard a.count == b.count else { return false }
        let n = a.count * MemoryLayout<T>.stride
        guard n > 0 else { return true }
        return a.withUnsafeBytes { ab in
            b.withUnsafeBytes { bb in
                memcmp(ab.baseAddress!, bb.baseAddress!, n) == 0
            }
        }
    }

    public final class IceScratch {
        public let capacity: Int
        public let lvPL3: MTLBuffer    // float4 * cap (g, d0, d1, d2)
        public let wBuf: MTLBuffer     // float * cap
        public let wPackBuf: MTLBuffer // float4 * cap (w*g, w*d0, w*d1, w*d2)
        public let maskBuf: MTLBuffer  // uchar * cap
        public let lvPL0: MTLBuffer    // float4 * cap (lvP0, lvL0[0..2])
        public let lvPL1: MTLBuffer    // float4 * cap (lvP1, lvL1[0..2])
        public let lvPL2: MTLBuffer    // float4 * cap (lvP2, lvL2[0..2])
        public let c1Buf: MTLBuffer    // float * cap
        public let c2Buf: MTLBuffer    // float * cap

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
            let mp = DispatchSource.makeMemoryPressureSource(
                eventMask: [.warning, .critical],
                queue: .global(qos: .utility)
            )
            mp.setEventHandler { [weak self] in
                guard let self else { return }
                let ev = mp.data
                if ev.contains(.critical) {
                    self.purgeAllCaches()
                } else if ev.contains(.warning) {
                    self.purgeScratchPool()
                }
            }
            mp.resume()
            self.memoryPressureSource.withLock { $0 = mp }
        } catch {
            fputs("MetalEngine disabled (fallback to CPU): \(error.localizedDescription)\n", stderr)
            return nil
        }
    }

    deinit {
        memoryPressureSource.withLock { source in
            source?.cancel()
            source = nil
        }
        icePoolState.withLock { state in
            state.idleWorkItem?.cancel()
            state.idleWorkItem = nil
        }
    }

    public func withIceSlot<R>(_ body: () throws -> R) rethrows -> R {
        iceSemaphore.wait()
        defer { iceSemaphore.signal() }
        return try body()
    }

    public func iceSemaphoreWait() {
        iceSemaphore.wait()
    }

    public func iceSemaphoreSignal() {
        iceSemaphore.signal()
    }

    public func pso(_ name: String) -> MTLComputePipelineState? {
        if let cached = psoCache.withLock({ $0[name] }) {
            return cached
        }
        guard let fn = library.makeFunction(name: name),
              let state = try? device.makeComputePipelineState(function: fn) else {
            return nil
        }
        return psoCache.withLock { cache in
            if let existing = cache[name] { return existing }
            cache[name] = state
            return state
        }
    }

    public func acquireBuffer(minLength: Int, privateStorage: Bool) -> MTLBuffer? {
        guard minLength > 0 else { return nil }
        let unit = 256 * 1024
        let rounded = ((minLength + unit - 1) / unit) * unit
        let maxLen = max(minLength * 2, 2 * 1024 * 1024)
        if let pooled = bufferPools.withLock({ pools -> MTLBuffer? in
            if privateStorage {
                guard let idx = pools.priv.firstIndex(where: { $0.length >= minLength && $0.length <= maxLen }) else {
                    return nil
                }
                return pools.priv.remove(at: idx)
            } else {
                guard let idx = pools.shared.firstIndex(where: { $0.length >= minLength && $0.length <= maxLen }) else {
                    return nil
                }
                return pools.shared.remove(at: idx)
            }
        }) {
            return pooled
        }
        return device.makeBuffer(length: rounded, options: privateStorage ? .storageModePrivate : .storageModeShared)
    }

    private static func insertIntoPool(_ pool: inout [MTLBuffer], buf: MTLBuffer, cap: Int) {
        if pool.count < cap {
            pool.append(buf)
            return
        }
        if let minIdx = pool.indices.min(by: { pool[$0].length < pool[$1].length }),
           buf.length > pool[minIdx].length {
            pool.remove(at: minIdx)
            pool.append(buf)
        }
    }

    public func releaseBuffer(_ buf: MTLBuffer, privateStorage: Bool) {
        bufferPools.withLock { pools in
            if privateStorage {
                Self.insertIntoPool(&pools.priv, buf: buf, cap: 12)
            } else {
                Self.insertIntoPool(&pools.shared, buf: buf, cap: 4)
            }
        }
    }

    public func leaseBuffer(minLength: Int, privateStorage: Bool) -> MetalBufferLease? {
        guard let buf = acquireBuffer(minLength: minLength, privateStorage: privateStorage) else {
            return nil
        }
        return MetalBufferLease(engine: self, buffer: buf, privateStorage: privateStorage)
    }

    public func leaseSharedBuffer<T: BitwiseCopyable>(uploading values: [T]) -> MetalBufferLease? {
        let byteLen = values.count * MemoryLayout<T>.stride
        guard let lease = leaseBuffer(minLength: byteLen, privateStorage: false) else {
            return nil
        }
        lease.upload(values)
        return lease
    }

    public func leaseIceScratch(pixelCount n: Int) -> IceScratchLease? {
        guard let scratch = acquireIceScratch(pixelCount: n) else {
            return nil
        }
        return IceScratchLease(engine: self, scratch: scratch)
    }

    public func cachedFloatBuffer(_ values: [Float]) -> MTLBuffer? {
        guard !values.isEmpty else { return nil }
        let digest = values.withUnsafeBytes { Self.contentDigest($0) }
        return u16LutCache.getOrCreate(MetalBytesCacheKey(digest: digest, storage: values)) {
            makeBuffer(values)
        }
    }

    public func cachedDoubleAsFloatBuffer(_ values: [Double]) -> MTLBuffer? {
        guard !values.isEmpty else { return nil }
        let digest = values.withUnsafeBytes { Self.contentDigest($0) }
        return d2fLutCache.getOrCreate(MetalBytesCacheKey(digest: digest, storage: values)) {
            makeBuffer(values.map { Float($0) })
        }
    }

    public func makeBuffer<T: BitwiseCopyable>(_ array: [T]) -> MTLBuffer? {
        guard !array.isEmpty else { return nil }
        return array.withUnsafeBytes { raw in
            device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
        }
    }

    public func cachedLutBuffer(_ lut: [Float]) -> MTLBuffer? {
        guard !lut.isEmpty else { return nil }
        let digest = lut.withUnsafeBytes { Self.contentDigest($0) }
        return lutCache.getOrCreate(MetalBytesCacheKey(digest: digest, storage: lut)) {
            makeBuffer(lut)
        }
    }

    public func cachedTableBuffer(_ table: Table3D) -> MTLBuffer? {
        let d4 = table.data4
        guard !d4.isEmpty else { return nil }
        return tableCache.getOrCreate(table.cacheToken) {
            makeBuffer(d4)
        }
    }

    public func cachedTableTexture(_ table: Table3D) -> MTLTexture? {
        let n = table.n
        let d4 = table.data4
        guard n >= 2, d4.count == n * n * n else { return nil }
        return tableTextureCache.getOrCreate(table.cacheToken) {
            let desc = MTLTextureDescriptor()
            desc.textureType = .type3D
            desc.pixelFormat = .rgba32Float
            desc.width = n
            desc.height = n
            desc.depth = n
            desc.usage = .shaderRead
            desc.storageMode = .shared
            guard let tex = device.makeTexture(descriptor: desc) else { return nil }
            let bytesPerRow = n * MemoryLayout<SIMD4<Float>>.stride
            let bytesPerImage = n * bytesPerRow
            let region = MTLRegion(
                origin: MTLOrigin(x: 0, y: 0, z: 0),
                size: MTLSize(width: n, height: n, depth: n)
            )
            d4.withUnsafeBytes { raw in
                tex.replace(
                    region: region,
                    mipmapLevel: 0,
                    slice: 0,
                    withBytes: raw.baseAddress!,
                    bytesPerRow: bytesPerRow,
                    bytesPerImage: bytesPerImage
                )
            }
            return tex
        }
    }

    private func cachedNraSigmaBuffer(_ sigma: [[Int16]]) -> MTLBuffer? {
        guard sigma.count == 3,
              sigma[0].count >= 4096, sigma[1].count >= 4096, sigma[2].count >= 4096 else {
            return nil
        }
        var digest: UInt64 = 0xcbf29ce484222325
        for c in 0..<3 {
            let d = sigma[c].withUnsafeBytes { Self.contentDigest($0) }
            digest = (digest ^ d) &* 0x100000001b3
        }
        return nraSigmaCache.getOrCreate(MetalNraSigmaKey(digest: digest, storage: sigma)) {
            guard let buf = device.makeBuffer(length: 3 * 4096 * 2, options: .storageModeShared) else { return nil }
            let dst = buf.contents().bindMemory(to: Int16.self, capacity: 3 * 4096)
            for c in 0..<3 {
                sigma[c].withUnsafeBufferPointer { src in
                    _ = memcpy(dst.advanced(by: c * 4096), src.baseAddress!, 4096 * 2)
                }
            }
            return buf
        }
    }

    public func acquireIceScratch(pixelCount n: Int) -> IceScratch? {
        let unit = 512 * 1024
        let roundedCap = ((n + unit - 1) / unit) * unit
        if let pooled = icePoolState.withLock({ state -> IceScratch? in
            state.idleWorkItem?.cancel()
            state.idleWorkItem = nil
            if let idx = state.pool.firstIndex(where: { $0.capacity >= n && $0.capacity <= max(n * 4, unit) }) {
                return state.pool.remove(at: idx)
            }
            if !state.pool.isEmpty {
                state.pool.removeFirst()
            }
            return nil
        }) {
            return pooled
        }
        return IceScratch(device: device, capacity: roundedCap)
    }

    public func releaseIceScratch(_ scratch: IceScratch) {
        let item = DispatchWorkItem { [weak self] in
            self?.purgeIcePool()
        }
        icePoolState.withLock { state in
            if state.pool.count < 2 {
                state.pool.append(scratch)
            }
            state.idleWorkItem?.cancel()
            state.idleWorkItem = item
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.iceIdlePurgeDelay, execute: item)
    }

    public func purgeIcePool() {
        icePoolState.withLock { state in
            state.idleWorkItem?.cancel()
            state.idleWorkItem = nil
            state.pool.removeAll()
        }
    }

    public func purgeScratchPool() {
        purgeIcePool()
        bufferPools.withLock { pools in
            pools.shared.removeAll()
            pools.priv.removeAll()
        }
    }

    /// Releases both scratch buffer pools AND all cached LUT/table/sigma GPU buffers.
    public func purgeAllCaches() {
        purgeScratchPool()
        MetalAutoBatch.purgeSharedBuffersIfInitialized()
        lutCache.removeAll()
        tableCache.removeAll()
        tableTextureCache.removeAll()
        nraSigmaCache.removeAll()
        u16LutCache.removeAll()
        d2fLutCache.removeAll()
        frontierCubeCache.removeAll()
        frontierSharpCache.removeAll()
        frontierStdtoneCache.removeAll()
    }

    public func runCompute(
        label: String,
        _ encode: (MTLComputeCommandEncoder) -> Void
    ) -> Bool {
        guard let cb = queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            Self.logFallbackOnce("\(label): command buffer/encoder unavailable")
            return false
        }
        encode(enc)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else {
            Self.logFallbackOnce("\(label): command buffer failed (\(cb.error?.localizedDescription ?? "status \(cb.status.rawValue)"))")
            return false
        }
        return true
    }

    public func dispatch1D(
        _ pso: MTLComputePipelineState,
        count: Int,
        label: String = "dispatch1D",
        encode: (MTLComputeCommandEncoder) -> Void
    ) -> Bool {
        guard count > 0 else { return false }
        return runCompute(label: label) { enc in
            enc.setComputePipelineState(pso)
            encode(enc)
            let tg = min(pso.maxTotalThreadsPerThreadgroup, 256)
            enc.dispatchThreads(
                MTLSize(width: count, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: tg, height: 1, depth: 1)
            )
        }
    }

    public func applyFlatField(_ rgb: inout ImageU16, flat: FlatField) -> Bool {
        let pixelCount = rgb.rows * rgb.cols
        guard let flatFieldPSO = pso("decodeFlatFieldKernel"),
              rgb.rows > 0, rgb.cols > 0, rgb.channels == 3,
              rgb.data.count == pixelCount * 3,
              rgb.cols == flat.width,
              flat.dark.count >= rgb.cols * 3,
              flat.gain.count >= rgb.cols * 3,
              let imgLease = leaseSharedBuffer(uploading: rgb.data),
              let darkBuf = makeBuffer(flat.dark),
              let gainBuf = makeBuffer(flat.gain) else { return false }

        var w = UInt32(rgb.cols)
        var count = UInt32(pixelCount)
        guard dispatch1D(flatFieldPSO, count: pixelCount, label: "applyFlatField", encode: { enc in
            enc.setBuffer(imgLease.buffer, offset: 0, index: 0)
            enc.setBuffer(darkBuf, offset: 0, index: 1)
            enc.setBuffer(gainBuf, offset: 0, index: 2)
            enc.setBytes(&w, length: 4, index: 3)
            enc.setBytes(&count, length: 4, index: 4)
        }) else { return false }

        imgLease.download(into: &rgb.data)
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

    public struct UnsharpLutUniforms {
        public var w: UInt32
        public var h: UInt32
        public var tableN: UInt32
        public var grey: UInt32
        public var sharp: Float
        public var _pad0: Float
        public var _pad1: Float
        public var _pad2: Float

        public init(w: UInt32, h: UInt32, tableN: UInt32, grey: UInt32, sharp: Float, _pad0: Float = 0, _pad1: Float = 0, _pad2: Float = 0) {
            self.w = w
            self.h = h
            self.tableN = tableN
            self.grey = grey
            self.sharp = sharp
            self._pad0 = _pad0
            self._pad1 = _pad1
            self._pad2 = _pad2
        }
    }

    private struct NraUniforms {
        var w: UInt32
        var h: UInt32
    }

    public func packMatrix(_ matrix: Matrix3x10) -> (flat: [Float], isLinear: Bool) {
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

    private enum OptionalBufferLease: ~Copyable {
        case dummy(MTLBuffer)
        case leased(MetalBufferLease)

        var buffer: MTLBuffer {
            switch self {
            case .dummy(let buf): buf
            case .leased(let lease): lease.buffer
            }
        }

        var isPresent: Bool {
            switch self {
            case .dummy: false
            case .leased: true
            }
        }
    }

    private func leaseScpBuffer(_ bakedScp: [[Float]]?) -> OptionalBufferLease? {
        guard let scp = bakedScp, scp.count == 3, scp[0].count >= 4096, scp[1].count >= 4096, scp[2].count >= 4096 else {
            return .dummy(dummyBuf)
        }
        guard let lease = leaseBuffer(minLength: 3 * 4096 * 4, privateStorage: false) else { return nil }
        let dst = lease.buffer.contents().bindMemory(to: Float.self, capacity: 3 * 4096)
        for c in 0..<3 {
            scp[c].withUnsafeBufferPointer { src in
                _ = memcpy(dst.advanced(by: c * 4096), src.baseAddress!, 4096 * 4)
            }
        }
        return .leased(lease)
    }

    private func leaseOptionalFloatBuffer(_ values: [Float]?, minCount: Int = 1) -> OptionalBufferLease? {
        guard let values, values.count >= minCount else {
            return .dummy(dummyBuf)
        }
        guard let lease = leaseSharedBuffer(uploading: values) else { return nil }
        return .leased(lease)
    }

    private struct NraStageHandles {
        let basePSO: MTLComputePipelineState
        let nraPSO: MTLComputePipelineState
        let sigBuf: MTLBuffer
        let baseBuf: MTLBuffer
        let nraBuf: MTLBuffer
    }

    private struct NraStageLease: ~Copyable {
        let baseBuf: MetalBufferLease
        let nraBuf: MetalBufferLease
        let handles: NraStageHandles
    }

    private enum OptionalNraStage: ~Copyable {
        case unused
        case active(NraStageLease)

        var handles: NraStageHandles? {
            switch self {
            case .unused: return nil
            case .active(let stage): return stage.handles
            }
        }
    }

    private func leaseNraStage(sigma: [[Int16]]?, u16Bytes: Int) -> OptionalNraStage? {
        guard let sigma else { return .unused }
        guard let basePSO = pso("rpdBaseKernel"),
              let nraPSO = pso("nraStarKernel"),
              let sigBuf = cachedNraSigmaBuffer(sigma),
              let baseBuf = leaseBuffer(minLength: u16Bytes, privateStorage: true),
              let nraBuf = leaseBuffer(minLength: u16Bytes, privateStorage: true) else {
            return nil
        }
        let handles = NraStageHandles(
            basePSO: basePSO,
            nraPSO: nraPSO,
            sigBuf: sigBuf,
            baseBuf: baseBuf.buffer,
            nraBuf: nraBuf.buffer
        )
        return .active(NraStageLease(baseBuf: baseBuf, nraBuf: nraBuf, handles: handles))
    }

    private func encodeRpdFrontStage(
        enc: MTLComputeCommandEncoder,
        postPSO: MTLComputePipelineState,
        imgBuf: MTLBuffer,
        outBuf: MTLBuffer,
        lutBuf: MTLBuffer,
        scpBuf: MTLBuffer,
        fallBuf: MTLBuffer,
        toneBuf: MTLBuffer,
        flatMat: [Float],
        uni: inout RenderScpUniforms,
        w: Int,
        h: Int,
        nra: NraStageHandles?
    ) {
        let grid2D = MTLSize(width: w, height: h, depth: 1)
        let tg2D = MTLSize(width: 16, height: 16, depth: 1)
        let tgCount = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)

        if let nra {
            enc.setComputePipelineState(nra.basePSO)
            enc.setBuffer(imgBuf, offset: 0, index: 0)
            enc.setBuffer(nra.baseBuf, offset: 0, index: 1)
            enc.setBuffer(lutBuf, offset: 0, index: 2)
            flatMat.withUnsafeBytes { raw in enc.setBytes(raw.baseAddress!, length: raw.count, index: 3) }
            enc.setBytes(&uni, length: MemoryLayout<RenderScpUniforms>.stride, index: 4)
            enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)

            var nUni = NraUniforms(w: UInt32(w), h: UInt32(h))
            enc.setComputePipelineState(nra.nraPSO)
            enc.setBuffer(nra.baseBuf, offset: 0, index: 0)
            enc.setBuffer(nra.nraBuf, offset: 0, index: 1)
            enc.setBuffer(nra.sigBuf, offset: 0, index: 2)
            Self.nraRecip.withUnsafeBytes { raw in enc.setBytes(raw.baseAddress!, length: raw.count, index: 3) }
            enc.setBytes(&nUni, length: MemoryLayout<NraUniforms>.stride, index: 4)
            enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tg2D)

            enc.setComputePipelineState(postPSO)
            enc.setBuffer(nra.nraBuf, offset: 0, index: 0)
        } else {
            enc.setComputePipelineState(postPSO)
            enc.setBuffer(imgBuf, offset: 0, index: 0)
        }
        enc.setBuffer(outBuf, offset: 0, index: 1)
        enc.setBuffer(lutBuf, offset: 0, index: 2)
        enc.setBuffer(scpBuf, offset: 0, index: 3)
        enc.setBuffer(fallBuf, offset: 0, index: 4)
        enc.setBuffer(toneBuf, offset: 0, index: 5)
        flatMat.withUnsafeBytes { raw in enc.setBytes(raw.baseAddress!, length: raw.count, index: 6) }
        enc.setBytes(&uni, length: MemoryLayout<RenderScpUniforms>.stride, index: 7)
        enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)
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
        guard let renderOemPSO = pso("renderOemKernel"),
              w > 0, h > 0, rgb.channels == 3, rgb.data.count == n3,
              table.n >= 2, table.data4.count == table.n * table.n * table.n,
              lut.count >= 16384,
              matrix.count == 3, matrix.allSatisfy({ $0.count == 10 }),
              let imgLease = leaseSharedBuffer(uploading: rgb.data),
              let lutBuf = cachedLutBuffer(lut),
              let tblTex = cachedTableTexture(table),
              let scpLease = leaseScpBuffer(bakedScp) else {
            Self.logFallbackOnce("renderOemScp: resource allocation or PSO unavailable")
            return nil
        }

        guard let fallLease = leaseOptionalFloatBuffer(fallField?.byRadius) else {
            Self.logFallbackOnce("renderOemScp: falloff buffer allocation failed")
            return nil
        }
        guard let toneLease = leaseOptionalFloatBuffer(pointTone, minCount: 4096) else {
            Self.logFallbackOnce("renderOemScp: tone buffer allocation failed")
            return nil
        }

        let (flatMat, isLinear) = packMatrix(matrix)
        var uni = makeRenderUniforms(
            w: w, h: h, tableN: table.n,
            hasBakedScp: scpLease.isPresent, bal: bal,
            fallField: fallLease.isPresent ? fallField : nil, hasTone: toneLease.isPresent,
            contrast: contrast, offsets: offsets, zone: zone,
            grey: grey, isLinear: isLinear
        )

        guard runCompute(label: "renderOemScp", { enc in
            enc.setComputePipelineState(renderOemPSO)
            enc.setBuffer(imgLease.buffer, offset: 0, index: 0)
            enc.setBuffer(lutBuf, offset: 0, index: 1)
            enc.setTexture(tblTex, index: 0)
            enc.setBuffer(scpLease.buffer, offset: 0, index: 3)
            enc.setBuffer(fallLease.buffer, offset: 0, index: 4)
            enc.setBuffer(toneLease.buffer, offset: 0, index: 5)
            flatMat.withUnsafeBytes { raw in
                enc.setBytes(raw.baseAddress!, length: raw.count, index: 6)
            }
            enc.setBytes(&uni, length: MemoryLayout<RenderScpUniforms>.stride, index: 7)
            enc.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }) else {
            return nil
        }

        return ImageU16(rows: h, cols: w, channels: 3, data: imgLease.downloadArray(count: n3, as: UInt16.self))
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
              let imgLease = leaseSharedBuffer(uploading: rgb.data),
              let rpdF4Lease = leaseBuffer(minLength: f4Bytes, privateStorage: true),
              let lutBuf = cachedLutBuffer(lut),
              let tblTex = cachedTableTexture(table),
              let scpLease = leaseScpBuffer(bakedScp) else {
            Self.logFallbackOnce("renderOemFull: resource allocation or PSO unavailable")
            return nil
        }

        guard let fallLease = leaseOptionalFloatBuffer(fallField?.byRadius) else {
            Self.logFallbackOnce("renderOemFull: falloff buffer allocation failed")
            return nil
        }
        guard let toneLease = leaseOptionalFloatBuffer(pointTone, minCount: 4096) else {
            Self.logFallbackOnce("renderOemFull: tone buffer allocation failed")
            return nil
        }
        guard let nraStage = leaseNraStage(sigma: nraSigma, u16Bytes: u16Bytes) else {
            return nil
        }

        let (flatMat, isLinear) = packMatrix(matrix)
        var uni = makeRenderUniforms(
            w: w, h: h, tableN: table.n,
            hasBakedScp: scpLease.isPresent, bal: bal,
            fallField: fallLease.isPresent ? fallField : nil, hasTone: toneLease.isPresent,
            contrast: contrast, offsets: offsets, zone: zone,
            grey: false, isLinear: isLinear, useNraInput: nraSigma != nil
        )
        var uUni = UnsharpLutUniforms(
            w: UInt32(w), h: UInt32(h), tableN: UInt32(table.n),
            grey: grey ? 1 : 0, sharp: sharp,
            _pad0: 0, _pad1: 0, _pad2: 0
        )

        let tg2D = MTLSize(width: 16, height: 16, depth: 1)
        let tgCount = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)

        guard runCompute(label: "renderOemFull", { enc in
            encodeRpdFrontStage(
                enc: enc,
                postPSO: postPSO,
                imgBuf: imgLease.buffer,
                outBuf: rpdF4Lease.buffer,
                lutBuf: lutBuf,
                scpBuf: scpLease.buffer,
                fallBuf: fallLease.buffer,
                toneBuf: toneLease.buffer,
                flatMat: flatMat,
                uni: &uni,
                w: w,
                h: h,
                nra: nraStage.handles
            )

            enc.setComputePipelineState(unsharpLutPSO)
            enc.setBuffer(rpdF4Lease.buffer, offset: 0, index: 0)
            enc.setBuffer(imgLease.buffer, offset: 0, index: 1)
            enc.setTexture(tblTex, index: 0)
            enc.setBytes(&uUni, length: MemoryLayout<UnsharpLutUniforms>.stride, index: 3)
            enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tg2D)
        }) else {
            return nil
        }

        return ImageU16(rows: h, cols: w, channels: 3, data: imgLease.downloadArray(count: n3, as: UInt16.self))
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
              let imgLease = leaseSharedBuffer(uploading: rgb.data),
              let outF3Lease = leaseBuffer(minLength: f3Bytes, privateStorage: false),
              let lutBuf = cachedLutBuffer(lut),
              let scpLease = leaseScpBuffer(bakedScp) else {
            Self.logFallbackOnce("renderRpdFrontHalf: resource allocation or PSO unavailable")
            return nil
        }

        guard let fallLease = leaseOptionalFloatBuffer(fallField?.byRadius) else {
            Self.logFallbackOnce("renderRpdFrontHalf: falloff buffer allocation failed")
            return nil
        }
        guard let nraStage = leaseNraStage(sigma: nraSigma, u16Bytes: u16Bytes) else {
            return nil
        }

        let (flatMat, isLinear) = packMatrix(matrix)
        var uni = makeRenderUniforms(
            w: w, h: h, tableN: 52,
            hasBakedScp: scpLease.isPresent, bal: bal,
            fallField: fallLease.isPresent ? fallField : nil, hasTone: false,
            contrast: 0, offsets: nil,
            grey: false, isLinear: isLinear, useNraInput: nraSigma != nil
        )

        guard runCompute(label: "renderRpdFrontHalf", { enc in
            encodeRpdFrontStage(
                enc: enc,
                postPSO: postPSO,
                imgBuf: imgLease.buffer,
                outBuf: outF3Lease.buffer,
                lutBuf: lutBuf,
                scpBuf: scpLease.buffer,
                fallBuf: fallLease.buffer,
                toneBuf: dummyBuf,
                flatMat: flatMat,
                uni: &uni,
                w: w,
                h: h,
                nra: nraStage.handles
            )
        }) else {
            return nil
        }

        return outF3Lease.downloadArray(count: n3, as: Float.self)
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
        let f4Bytes = count * 16
        let u16Bytes = n3 * 2
        guard let packPSO = pso("rpdF3ToF4AdjKernel"),
              let unsharpLutPSO = pso("unsharpAndLutKernel"),
              w > 0, h > 0, rpd.count == n3,
              table.n >= 2, table.data4.count == table.n * table.n * table.n,
              let inF3Lease = leaseSharedBuffer(uploading: rpd),
              let f4Lease = leaseBuffer(minLength: f4Bytes, privateStorage: true),
              let outU16Lease = leaseBuffer(minLength: u16Bytes, privateStorage: false),
              let tblTex = cachedTableTexture(table) else {
            Self.logFallbackOnce("finishRpdUnsharpLut: resource allocation or PSO unavailable")
            return nil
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

        let grid2D = MTLSize(width: w, height: h, depth: 1)
        let tg2D = MTLSize(width: 16, height: 16, depth: 1)
        let tgCount = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)

        guard runCompute(label: "finishRpdUnsharpLut", { enc in
            enc.setComputePipelineState(packPSO)
            enc.setBuffer(inF3Lease.buffer, offset: 0, index: 0)
            enc.setBuffer(f4Lease.buffer, offset: 0, index: 1)
            enc.setBytes(&pUni, length: MemoryLayout<RenderScpUniforms>.stride, index: 2)
            enc.dispatchThreads(grid2D, threadsPerThreadgroup: tg2D)

            enc.setComputePipelineState(unsharpLutPSO)
            enc.setBuffer(f4Lease.buffer, offset: 0, index: 0)
            enc.setBuffer(outU16Lease.buffer, offset: 0, index: 1)
            enc.setTexture(tblTex, index: 0)
            enc.setBytes(&uUni, length: MemoryLayout<UnsharpLutUniforms>.stride, index: 3)
            enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: tg2D)
        }) else {
            return nil
        }

        return ImageU16(rows: h, cols: w, channels: 3, data: outU16Lease.downloadArray(count: n3, as: UInt16.self))
    }

    public func applyTable3DU16(_ img: inout ImageU16, table: Table3D) -> Bool {
        let count = img.rows * img.cols
        let n3 = count * 3
        guard let lutPSO = pso("applyLut3DKernel"),
              count > 0, img.channels == 3, img.data.count == n3,
              table.n >= 2, table.data4.count == table.n * table.n * table.n,
              let imgLease = leaseSharedBuffer(uploading: img.data),
              let tblTex = cachedTableTexture(table) else {
            Self.logFallbackOnce("applyTable3DU16: resource allocation or PSO unavailable")
            return false
        }
        var params = SIMD2<UInt32>(UInt32(count), UInt32(table.n))
        guard dispatch1D(lutPSO, count: count, label: "applyTable3DU16", encode: { enc in
            enc.setBuffer(imgLease.buffer, offset: 0, index: 0)
            enc.setTexture(tblTex, index: 0)
            enc.setBytes(&params, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 2)
        }) else {
            return false
        }
        imgLease.download(into: &img.data)
        return true
    }

    public func applyNra(_ rgb: inout [UInt16], width w: Int, height h: Int, sigma: [[Int16]]) -> Bool {
        let count = w * h
        let byteCount = count * 3 * 2
        guard let nraStarPSO = pso("nraStarKernel"),
              w > 0, h > 0, rgb.count == count * 3,
              let srcLease = leaseSharedBuffer(uploading: rgb),
              let dstLease = leaseBuffer(minLength: byteCount, privateStorage: false),
              let sigBuf = cachedNraSigmaBuffer(sigma) else {
            Self.logFallbackOnce("applyNra: resource allocation or PSO unavailable")
            return false
        }
        var uni = NraUniforms(w: UInt32(w), h: UInt32(h))
        let tgCount = MTLSize(width: (w + 15) / 16, height: (h + 15) / 16, depth: 1)
        guard runCompute(label: "applyNra", { enc in
            enc.setComputePipelineState(nraStarPSO)
            enc.setBuffer(srcLease.buffer, offset: 0, index: 0)
            enc.setBuffer(dstLease.buffer, offset: 0, index: 1)
            enc.setBuffer(sigBuf, offset: 0, index: 2)
            Self.nraRecip.withUnsafeBytes { raw in
                enc.setBytes(raw.baseAddress!, length: raw.count, index: 3)
            }
            enc.setBytes(&uni, length: MemoryLayout<NraUniforms>.stride, index: 4)
            enc.dispatchThreadgroups(tgCount, threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        }) else {
            return false
        }

        dstLease.download(into: &rgb)
        return true
    }

    public struct ClaheUniforms {
        public var w: UInt32
        public var h: UInt32
        public var strength: Float
        public var clipLimit: Float

        public init(w: UInt32, h: UInt32, strength: Float, clipLimit: Float) {
            self.w = w
            self.h = h
            self.strength = strength
            self.clipLimit = clipLimit
        }
    }

    public func applyClahe(_ img: inout ImageU16, strength: Float) -> Bool {
        let w = img.cols
        let h = img.rows
        let count = w * h
        let n3 = count * 3
        guard strength > 0, w > 0, h > 0, img.channels == 3, img.data.count == n3,
              let histPSO = pso("claheHistKernel"),
              let cdfPSO = pso("claheCdfKernel"),
              let applyPSO = pso("claheApplyKernel"),
              let imgLease = leaseSharedBuffer(uploading: img.data),
              let histLease = leaseBuffer(minLength: 64 * 256 * 4, privateStorage: true),
              let cdfLease = leaseBuffer(minLength: 64 * 256 * 4, privateStorage: true) else {
            Self.logFallbackOnce("applyClahe: resource allocation or PSO unavailable")
            return false
        }

        let clampedStrength = min(max(strength, 0.0), 1.0)
        var uni = ClaheUniforms(
            w: UInt32(w),
            h: UInt32(h),
            strength: clampedStrength,
            clipLimit: clampedStrength * 2.5
        )

        guard runCompute(label: "applyClahe", { enc in
            // Pass 1: 8x8 tile histograms in threadgroup shared memory
            enc.setComputePipelineState(histPSO)
            enc.setBuffer(imgLease.buffer, offset: 0, index: 0)
            enc.setBuffer(histLease.buffer, offset: 0, index: 1)
            enc.setBytes(&uni, length: MemoryLayout<ClaheUniforms>.stride, index: 2)
            enc.dispatchThreadgroups(
                MTLSize(width: 8, height: 8, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)
            )

            // Pass 2: 64 clipped tile CDFs
            enc.setComputePipelineState(cdfPSO)
            enc.setBuffer(histLease.buffer, offset: 0, index: 0)
            enc.setBuffer(cdfLease.buffer, offset: 0, index: 1)
            enc.setBytes(&uni, length: MemoryLayout<ClaheUniforms>.stride, index: 2)
            enc.dispatchThreads(
                MTLSize(width: 64, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1)
            )

            // Pass 3: smoothstep bilinear continuous-CDF L*-only remap
            enc.setComputePipelineState(applyPSO)
            enc.setBuffer(imgLease.buffer, offset: 0, index: 0)
            enc.setBuffer(cdfLease.buffer, offset: 0, index: 1)
            enc.setBytes(&uni, length: MemoryLayout<ClaheUniforms>.stride, index: 2)
            enc.dispatchThreads(
                MTLSize(width: w, height: h, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)
            )
        }) else {
            return false
        }

        imgLease.download(into: &img.data)
        return true
    }

}
