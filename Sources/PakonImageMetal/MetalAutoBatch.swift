import Foundation
import Metal
import PakonImageCore
import Synchronization

public struct MetalBatchFrameMetrics: Equatable, Sendable {
    public var rows: Int
    public var cols: Int
    public var channels: Int
    public var pixelCount: Int
    /// 64-bin histograms across `[0, 255]` (`bin = value >> 2`).
    public var histR: [UInt32]
    public var histG: [UInt32]
    public var histB: [UInt32]
    public var histLuma: [UInt32]
    /// Normalized mean RGB in `[0, 1]`.
    public var meanRGB: SIMD3<Float>
    /// Approximate D50 CIELAB mean (`L: 0..100`, `a/b: -128..127`).
    public var meanLab: SIMD3<Float>
    /// Quantiles of `(max - min) / 255` in `[0, 1]`.
    public var chromaQ50: Float
    public var chromaQ85: Float
    /// Quantiles of `(max - min) / max` in `[0, 1]`.
    public var satQ50: Float
    public var satQ85: Float
    /// Fraction of pixels with luma `<= 2` / `>= 253`.
    public var clippedBlackRatio: Float
    public var clippedWhiteRatio: Float
    /// Batch-normalized mean luma (z-score normalized across the batch; `0` when single frame or flat).
    public var normalizedMeanLuma: Float
    /// Active backend that computed these metrics.
    public var backendName: String

    public init(
        rows: Int,
        cols: Int,
        channels: Int,
        pixelCount: Int,
        histR: [UInt32],
        histG: [UInt32],
        histB: [UInt32],
        histLuma: [UInt32],
        meanRGB: SIMD3<Float>,
        meanLab: SIMD3<Float>,
        chromaQ50: Float,
        chromaQ85: Float,
        satQ50: Float,
        satQ85: Float,
        clippedBlackRatio: Float,
        clippedWhiteRatio: Float,
        normalizedMeanLuma: Float = 0,
        backendName: String
    ) {
        self.rows = rows
        self.cols = cols
        self.channels = channels
        self.pixelCount = pixelCount
        self.histR = histR
        self.histG = histG
        self.histB = histB
        self.histLuma = histLuma
        self.meanRGB = meanRGB
        self.meanLab = meanLab
        self.chromaQ50 = chromaQ50
        self.chromaQ85 = chromaQ85
        self.satQ50 = satQ50
        self.satQ85 = satQ85
        self.clippedBlackRatio = clippedBlackRatio
        self.clippedWhiteRatio = clippedWhiteRatio
        self.normalizedMeanLuma = normalizedMeanLuma
        self.backendName = backendName
    }

    public static func empty(rows: Int = 0, cols: Int = 0, channels: Int = 0, backendName: String) -> MetalBatchFrameMetrics {
        MetalBatchFrameMetrics(
            rows: rows,
            cols: cols,
            channels: channels,
            pixelCount: 0,
            histR: [UInt32](repeating: 0, count: 64),
            histG: [UInt32](repeating: 0, count: 64),
            histB: [UInt32](repeating: 0, count: 64),
            histLuma: [UInt32](repeating: 0, count: 64),
            meanRGB: .zero,
            meanLab: .zero,
            chromaQ50: 0,
            chromaQ85: 0,
            satQ50: 0,
            satQ85: 0,
            clippedBlackRatio: 0,
            clippedWhiteRatio: 0,
            normalizedMeanLuma: 0,
            backendName: backendName
        )
    }
}

public final class MetalAutoBatch: @unchecked Sendable {
    private struct SharedBox {
        weak var instance: MetalAutoBatch?
    }
    private static let sharedBox = Mutex(SharedBox())

    public static let shared: MetalAutoBatch = {
        let instance = MetalAutoBatch()
        sharedBox.withLock { $0.instance = instance }
        return instance
    }()

    /// Releases cached scratch buffers only if `shared` has already been initialized,
    /// avoiding lazy GPU queue/pipeline allocation during memory-purge paths.
    public static func purgeSharedBuffersIfInitialized() {
        let instance = sharedBox.withLock { $0.instance }
        instance?.purgeBuffers()
    }

    private static let binCount = 64
    private static let histStrideUints = 6 * binCount // R, G, B, Y, Chroma, Sat
    private static let partialStrideUints = 5         // sumR, sumG, sumB, clipBlack, clipWhite
    private static let maxThreadgroups = 64
    private static let threadsPerGroup = 256
    private static let uniformAlignment = 256

    private struct BatchFrameUniforms {
        var pixelCount: UInt32
        var channels: UInt32
        var numGroups: UInt32
        var _pad0: UInt32
    }

    private enum Backend {
        case metal4(Metal4Context)
        case metal3(Metal3Context)
        case cpu
    }

    private final class Metal4Context {
        let device: MTLDevice
        let queue: AnyObject
        let allocator: AnyObject
        let commandBuffer: AnyObject
        let argTable: AnyObject
        let residencySet: AnyObject
        let event: MTLSharedEvent
        let pso: MTLComputePipelineState
        var signalValue: UInt64 = 0

        @available(macOS 26.0, *)
        init?(device: MTLDevice) {
            guard device.supportsFamily(.metal4) else { return nil }
            guard let queue = device.makeMTL4CommandQueue(),
                  let allocator = device.makeCommandAllocator(),
                  let cmdBuf = device.makeCommandBuffer(),
                  let event = device.makeSharedEvent() else {
                return nil
            }

            let argDesc = MTL4ArgumentTableDescriptor()
            argDesc.maxBufferBindCount = 4
            argDesc.maxTextureBindCount = 0
            argDesc.maxSamplerStateBindCount = 0
            argDesc.initializeBindings = true
            argDesc.label = "OpenPakon.MetalAutoBatch.ArgTable"

            let resDesc = MTLResidencySetDescriptor()
            resDesc.initialCapacity = 8
            resDesc.label = "OpenPakon.MetalAutoBatch.ResidencySet"

            let compilerDesc = MTL4CompilerDescriptor()
            compilerDesc.label = "OpenPakon.MetalAutoBatch.Compiler"

            guard let argTable = try? device.makeArgumentTable(descriptor: argDesc),
                  let residencySet = try? device.makeResidencySet(descriptor: resDesc),
                  let compiler = try? device.makeCompiler(descriptor: compilerDesc) else {
                return nil
            }

            let libDesc = MTL4LibraryDescriptor()
            libDesc.source = MetalAutoBatch.mslSource
            libDesc.name = "OpenPakon.MetalAutoBatch.Library"

            guard let library = try? compiler.makeLibrary(descriptor: libDesc) else {
                return nil
            }

            let fnDesc = MTL4LibraryFunctionDescriptor()
            fnDesc.library = library
            fnDesc.name = "batchFrameStatsKernel"

            let pipeDesc = MTL4ComputePipelineDescriptor()
            pipeDesc.computeFunctionDescriptor = fnDesc
            pipeDesc.label = "OpenPakon.MetalAutoBatch.StatsPSO"

            guard let pso = try? compiler.makeComputePipelineState(
                descriptor: pipeDesc,
                compilerTaskOptions: nil
            ) else {
                return nil
            }

            self.device = device
            self.queue = queue
            self.allocator = allocator
            self.commandBuffer = cmdBuf
            self.argTable = argTable
            self.residencySet = residencySet
            self.event = event
            self.pso = pso
        }
    }

    private final class Metal3Context {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let pso: MTLComputePipelineState

        init?(device: MTLDevice) {
            guard let queue = device.makeCommandQueue(),
                  let lib = try? device.makeLibrary(source: MetalAutoBatch.mslSource, options: nil),
                  let fn = lib.makeFunction(name: "batchFrameStatsKernel"),
                  let pso = try? device.makeComputePipelineState(function: fn) else {
                return nil
            }
            self.device = device
            self.queue = queue
            self.pso = pso
        }
    }

    private struct ScratchBuffers: @unchecked Sendable {
        var pixel: MTLBuffer?
        var uniform: MTLBuffer?
        var hist: MTLBuffer?
        var partial: MTLBuffer?

        mutating func purge() {
            pixel = nil
            uniform = nil
            hist = nil
            partial = nil
        }
    }

    private let backend: Backend
    private let scratch = Mutex(ScratchBuffers())

    public enum ForcedBackend: Sendable {
        case auto
        case metal4
        case metal3
        case cpu
    }

    public let activeBackendName: String

    private convenience init() {
        self.init(forceBackend: .auto)
    }

    public init(forceBackend: ForcedBackend = .auto) {
        if forceBackend != .cpu, let device = MetalEngine.shared?.device ?? MTLCreateSystemDefaultDevice() {
            if (forceBackend == .auto || forceBackend == .metal4),
               #available(macOS 26.0, *), device.supportsFamily(.metal4), let m4 = Metal4Context(device: device) {
                self.backend = .metal4(m4)
                self.activeBackendName = "Metal 4 (\(device.name))"
                return
            }
            if (forceBackend == .auto || forceBackend == .metal3),
               let m3 = Metal3Context(device: device) {
                self.backend = .metal3(m3)
                self.activeBackendName = "Metal 3 (\(device.name))"
                return
            }
        }
        self.backend = .cpu
        self.activeBackendName = "CPU"
    }

    public func purgeBuffers() {
        scratch.withLock { $0.purge() }
    }

    /// Analyze a batch of frames using Tier 1 (Metal 4) -> Tier 2 (Metal 3) -> Tier 3 (Accelerate/CPU).
    public func analyzeBatch(_ images: [ImageU8]) -> [MetalBatchFrameMetrics] {
        guard !images.isEmpty else { return [] }
        var metrics: [MetalBatchFrameMetrics]
        switch backend {
        case .metal4(let ctx):
            if #available(macOS 26.0, *), let gpu = dispatchMetal4(ctx: ctx, images: images) {
                metrics = gpu
            } else {
                metrics = images.map { analyzeCPU($0, backendLabel: "Accelerate/CPU") }
            }
        case .metal3(let ctx):
            if let gpu = dispatchMetal3(ctx: ctx, images: images) {
                metrics = gpu
            } else {
                metrics = images.map { analyzeCPU($0, backendLabel: "Accelerate/CPU") }
            }
        case .cpu:
            metrics = images.map { analyzeCPU($0, backendLabel: activeBackendName) }
        }
        applyBatchNormalizationAccelerate(&metrics)
        return metrics
    }

    /// Async batch analysis that additionally performs pure-Swift z-score batch mean-luma normalization.
    public func analyzeBatchWithMLTensor(_ images: [ImageU8]) async -> [MetalBatchFrameMetrics] {
        var metrics = analyzeBatch(images)
        let validIndices = metrics.indices.filter { metrics[$0].pixelCount > 0 }
        guard validIndices.count > 1 else {
            for i in metrics.indices { metrics[i].normalizedMeanLuma = 0 }
            return metrics
        }
        let lumas = validIndices.map { metrics[$0].meanLab.x * 0.01 }
        let normalized = await Self.batchNormalizeMeanLumaMLTensor(lumas)
        if normalized.count == validIndices.count {
            for (k, idx) in validIndices.enumerated() {
                metrics[idx].normalizedMeanLuma = normalized[k]
            }
        }
        return metrics
    }

    /// Pure-Swift batch z-score normalization helper (replaces CoreML/vDSP for ~36 floats).
    public static func batchNormalizeMeanLumaMLTensor(_ lumas: [Float]) async -> [Float] {
        batchNormalizePureSwift(lumas)
    }

    /// Deterministic Accelerate/CPU reference analyzer guaranteeing parity with GPU backends.
    public func analyzeCPU(_ image: ImageU8, backendLabel: String = "Accelerate/CPU") -> MetalBatchFrameMetrics {
        let rows = image.rows
        let cols = image.cols
        let ch = image.channels
        let pixelCount = rows * cols
        guard rows > 0, cols > 0, ch > 0, pixelCount > 0, image.data.count >= pixelCount * ch else {
            return .empty(rows: rows, cols: cols, channels: ch, backendName: backendLabel)
        }

        var histR = [UInt32](repeating: 0, count: Self.binCount)
        var histG = [UInt32](repeating: 0, count: Self.binCount)
        var histB = [UInt32](repeating: 0, count: Self.binCount)
        var histY = [UInt32](repeating: 0, count: Self.binCount)
        var histC = [UInt32](repeating: 0, count: Self.binCount)
        var histS = [UInt32](repeating: 0, count: Self.binCount)
        var sumR: UInt64 = 0
        var sumG: UInt64 = 0
        var sumB: UInt64 = 0
        var clipB: UInt64 = 0
        var clipW: UInt64 = 0

        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            for i in 0..<pixelCount {
                let off = i * ch
                let r: UInt32
                let g: UInt32
                let b: UInt32
                if ch >= 3 {
                    r = UInt32(ptr[off])
                    g = UInt32(ptr[off + 1])
                    b = UInt32(ptr[off + 2])
                } else {
                    let v = UInt32(ptr[off])
                    r = v
                    g = v
                    b = v
                }
                let luma = min(255, (54 * r + 183 * g + 19 * b) >> 8)
                let mx = max(r, max(g, b))
                let mn = min(r, min(g, b))
                let chroma = mx - mn
                let sat255: UInt32 = mx > 0 ? ((chroma * 255) / mx) : 0

                histR[Int(r >> 2)] += 1
                histG[Int(g >> 2)] += 1
                histB[Int(b >> 2)] += 1
                histY[Int(luma >> 2)] += 1
                histC[Int(chroma >> 2)] += 1
                histS[Int(sat255 >> 2)] += 1

                sumR += UInt64(r)
                sumG += UInt64(g)
                sumB += UInt64(b)
                if luma <= 2 { clipB += 1 }
                if luma >= 253 { clipW += 1 }
            }
        }

        return Self.finalizeMetrics(
            rows: rows,
            cols: cols,
            channels: ch,
            pixelCount: pixelCount,
            histR: histR,
            histG: histG,
            histB: histB,
            histY: histY,
            histC: histC,
            histS: histS,
            sumR: sumR,
            sumG: sumG,
            sumB: sumB,
            clipBlack: clipB,
            clipWhite: clipW,
            backendName: backendLabel
        )
    }

    // MARK: - Tier 1: Metal 4 Dispatch

    @available(macOS 26.0, *)
    private func dispatchMetal4(ctx: Metal4Context, images: [ImageU8]) -> [MetalBatchFrameMetrics]? {
        scratch.withLock { state in
            dispatchMetal4Locked(ctx: ctx, images: images, scratch: &state)
        }
    }

    @available(macOS 26.0, *)
    private func dispatchMetal4Locked(
        ctx: Metal4Context,
        images: [ImageU8],
        scratch state: inout ScratchBuffers
    ) -> [MetalBatchFrameMetrics]? {
        guard let packed = packImages(images, device: ctx.device, scratch: &state) else { return nil }
        guard packed.validCount > 0 else {
            return images.map { .empty(rows: $0.rows, cols: $0.cols, channels: $0.channels, backendName: activeBackendName) }
        }

        let queue = ctx.queue as! MTL4CommandQueue
        let allocator = ctx.allocator as! MTL4CommandAllocator
        let cmdBuf = ctx.commandBuffer as! MTL4CommandBuffer
        let argTable = ctx.argTable as! MTL4ArgumentTable
        let residencySet = ctx.residencySet as! MTLResidencySet

        let allocations: [MTLAllocation] = [packed.pixelBuf, packed.uniformBuf, packed.histBuf, packed.partialBuf]
        residencySet.addAllocations(allocations)
        residencySet.commit()
        defer {
            residencySet.removeAllAllocations()
            residencySet.commit()
        }

        cmdBuf.beginCommandBuffer(allocator: allocator)
        cmdBuf.useResidencySet(residencySet)

        guard let enc = cmdBuf.makeComputeCommandEncoder() else {
            cmdBuf.endCommandBuffer()
            allocator.reset()
            return nil
        }

        enc.setComputePipelineState(ctx.pso)
        enc.setArgumentTable(argTable)

        let pixelBaseAddr = packed.pixelBuf.gpuAddress
        let histBaseAddr = packed.histBuf.gpuAddress
        let partialBaseAddr = packed.partialBuf.gpuAddress
        let uniformBaseAddr = packed.uniformBuf.gpuAddress
        let histFrameBytes = UInt64(Self.histStrideUints * MemoryLayout<UInt32>.stride)
        let partialFrameBytes = UInt64(Self.maxThreadgroups * Self.partialStrideUints * MemoryLayout<UInt32>.stride)

        for job in packed.jobs {
            // Metal 4 rule: NO setBytes — uniforms live at 256-byte aligned buffer offsets bound via setAddress.
            argTable.setAddress(pixelBaseAddr + UInt64(job.pixelOffset), index: 0)
            argTable.setAddress(histBaseAddr + UInt64(job.slot) * histFrameBytes, index: 1)
            argTable.setAddress(partialBaseAddr + UInt64(job.slot) * partialFrameBytes, index: 2)
            argTable.setAddress(uniformBaseAddr + UInt64(job.slot * Self.uniformAlignment), index: 3)

            enc.dispatchThreadgroups(
                threadgroupsPerGrid: MTLSize(width: job.numGroups, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: Self.threadsPerGroup, height: 1, depth: 1)
            )
        }

        enc.endEncoding()
        cmdBuf.endCommandBuffer()

        ctx.signalValue += 1
        let targetSignal = ctx.signalValue
        queue.commit([cmdBuf])
        queue.signalEvent(ctx.event, value: targetSignal)
        let completed = ctx.event.wait(untilSignaledValue: targetSignal, timeoutMS: 10_000)
        allocator.reset()

        guard completed else { return nil }
        return unpackResults(images: images, packed: packed, backendName: activeBackendName)
    }

    // MARK: - Tier 2: Metal 3 Dispatch

    private func dispatchMetal3(ctx: Metal3Context, images: [ImageU8]) -> [MetalBatchFrameMetrics]? {
        scratch.withLock { state in
            dispatchMetal3Locked(ctx: ctx, images: images, scratch: &state)
        }
    }

    private func dispatchMetal3Locked(
        ctx: Metal3Context,
        images: [ImageU8],
        scratch state: inout ScratchBuffers
    ) -> [MetalBatchFrameMetrics]? {
        guard let packed = packImages(images, device: ctx.device, scratch: &state) else { return nil }
        guard packed.validCount > 0 else {
            return images.map { .empty(rows: $0.rows, cols: $0.cols, channels: $0.channels, backendName: activeBackendName) }
        }

        guard let cb = ctx.queue.makeCommandBuffer(),
              let enc = cb.makeComputeCommandEncoder() else {
            return nil
        }

        enc.setComputePipelineState(ctx.pso)
        let histFrameBytes = Self.histStrideUints * MemoryLayout<UInt32>.stride
        let partialFrameBytes = Self.maxThreadgroups * Self.partialStrideUints * MemoryLayout<UInt32>.stride

        for job in packed.jobs {
            enc.setBuffer(packed.pixelBuf, offset: job.pixelOffset, index: 0)
            enc.setBuffer(packed.histBuf, offset: job.slot * histFrameBytes, index: 1)
            enc.setBuffer(packed.partialBuf, offset: job.slot * partialFrameBytes, index: 2)
            enc.setBuffer(packed.uniformBuf, offset: job.slot * Self.uniformAlignment, index: 3)
            enc.dispatchThreadgroups(
                MTLSize(width: job.numGroups, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: Self.threadsPerGroup, height: 1, depth: 1)
            )
        }

        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        guard cb.status == .completed else { return nil }
        return unpackResults(images: images, packed: packed, backendName: activeBackendName)
    }

    // MARK: - Buffer Packing & Unpacking

    private struct BatchJob {
        let imageIndex: Int
        let slot: Int
        let pixelOffset: Int
        let pixelCount: Int
        let numGroups: Int
    }

    private struct PackedBatch {
        let pixelBuf: MTLBuffer
        let uniformBuf: MTLBuffer
        let histBuf: MTLBuffer
        let partialBuf: MTLBuffer
        let jobs: [BatchJob]
        let validCount: Int
    }

    private func ensureBuffer(
        _ slot: inout MTLBuffer?,
        device: MTLDevice,
        minLength: Int
    ) -> MTLBuffer? {
        let target = max(256, minLength)
        if let existing = slot, existing.length >= target {
            return existing
        }
        let rounded = ((target + 65535) / 65536) * 65536
        guard let created = device.makeBuffer(length: rounded, options: .storageModeShared) else {
            return nil
        }
        slot = created
        return created
    }

    private func packImages(_ images: [ImageU8], device: MTLDevice, scratch state: inout ScratchBuffers) -> PackedBatch? {
        var totalPixelBytes = 0
        var jobs: [BatchJob] = []
        jobs.reserveCapacity(images.count)

        for (i, img) in images.enumerated() {
            let pxCount = img.rows * img.cols
            let byteCount = pxCount * img.channels
            guard img.rows > 0, img.cols > 0, img.channels > 0, pxCount > 0, img.data.count >= byteCount else {
                continue
            }
            let alignedOffset = (totalPixelBytes + 15) & ~15
            let groups = min(Self.maxThreadgroups, max(1, (pxCount + Self.threadsPerGroup - 1) / Self.threadsPerGroup))
            jobs.append(BatchJob(
                imageIndex: i,
                slot: jobs.count,
                pixelOffset: alignedOffset,
                pixelCount: pxCount,
                numGroups: groups
            ))
            totalPixelBytes = alignedOffset + byteCount
        }

        let validCount = max(jobs.count, 1)
        let uniformBytes = validCount * Self.uniformAlignment
        let histBytes = validCount * Self.histStrideUints * MemoryLayout<UInt32>.stride
        let partialBytes = validCount * Self.maxThreadgroups * Self.partialStrideUints * MemoryLayout<UInt32>.stride

        guard let pixelBuf = ensureBuffer(&state.pixel, device: device, minLength: max(totalPixelBytes, 16)),
              let uniformBuf = ensureBuffer(&state.uniform, device: device, minLength: uniformBytes),
              let histBuf = ensureBuffer(&state.hist, device: device, minLength: histBytes),
              let partialBuf = ensureBuffer(&state.partial, device: device, minLength: partialBytes) else {
            return nil
        }

        memset(histBuf.contents(), 0, histBytes)
        memset(partialBuf.contents(), 0, partialBytes)
        memset(uniformBuf.contents(), 0, uniformBytes)

        let pixelBase = pixelBuf.contents()
        let uniformBase = uniformBuf.contents()
        for job in jobs {
            let img = images[job.imageIndex]
            let byteCount = job.pixelCount * img.channels
            img.data.withUnsafeBytes { raw in
                guard let src = raw.baseAddress else { return }
                memcpy(pixelBase.advanced(by: job.pixelOffset), src, byteCount)
            }
            var u = BatchFrameUniforms(
                pixelCount: UInt32(job.pixelCount),
                channels: UInt32(img.channels),
                numGroups: UInt32(job.numGroups),
                _pad0: 0
            )
            memcpy(
                uniformBase.advanced(by: job.slot * Self.uniformAlignment),
                &u,
                MemoryLayout<BatchFrameUniforms>.stride
            )
        }

        return PackedBatch(
            pixelBuf: pixelBuf,
            uniformBuf: uniformBuf,
            histBuf: histBuf,
            partialBuf: partialBuf,
            jobs: jobs,
            validCount: jobs.count
        )
    }

    private func unpackResults(
        images: [ImageU8],
        packed: PackedBatch,
        backendName: String
    ) -> [MetalBatchFrameMetrics] {
        var out = images.map {
            MetalBatchFrameMetrics.empty(rows: $0.rows, cols: $0.cols, channels: $0.channels, backendName: backendName)
        }

        let histPtr = packed.histBuf.contents().bindMemory(
            to: UInt32.self,
            capacity: max(1, packed.validCount) * Self.histStrideUints
        )
        let partialPtr = packed.partialBuf.contents().bindMemory(
            to: UInt32.self,
            capacity: max(1, packed.validCount) * Self.maxThreadgroups * Self.partialStrideUints
        )

        for job in packed.jobs {
            let img = images[job.imageIndex]
            let hBase = job.slot * Self.histStrideUints
            let histR = Array(UnsafeBufferPointer(start: histPtr.advanced(by: hBase + 0 * Self.binCount), count: Self.binCount))
            let histG = Array(UnsafeBufferPointer(start: histPtr.advanced(by: hBase + 1 * Self.binCount), count: Self.binCount))
            let histB = Array(UnsafeBufferPointer(start: histPtr.advanced(by: hBase + 2 * Self.binCount), count: Self.binCount))
            let histY = Array(UnsafeBufferPointer(start: histPtr.advanced(by: hBase + 3 * Self.binCount), count: Self.binCount))
            let histC = Array(UnsafeBufferPointer(start: histPtr.advanced(by: hBase + 4 * Self.binCount), count: Self.binCount))
            let histS = Array(UnsafeBufferPointer(start: histPtr.advanced(by: hBase + 5 * Self.binCount), count: Self.binCount))

            let pBase = job.slot * Self.maxThreadgroups * Self.partialStrideUints
            var sumR: UInt64 = 0
            var sumG: UInt64 = 0
            var sumB: UInt64 = 0
            var clipB: UInt64 = 0
            var clipW: UInt64 = 0
            for g in 0..<job.numGroups {
                let off = pBase + g * Self.partialStrideUints
                sumR += UInt64(partialPtr[off + 0])
                sumG += UInt64(partialPtr[off + 1])
                sumB += UInt64(partialPtr[off + 2])
                clipB += UInt64(partialPtr[off + 3])
                clipW += UInt64(partialPtr[off + 4])
            }

            out[job.imageIndex] = Self.finalizeMetrics(
                rows: img.rows,
                cols: img.cols,
                channels: img.channels,
                pixelCount: job.pixelCount,
                histR: histR,
                histG: histG,
                histB: histB,
                histY: histY,
                histC: histC,
                histS: histS,
                sumR: sumR,
                sumG: sumG,
                sumB: sumB,
                clipBlack: clipB,
                clipWhite: clipW,
                backendName: backendName
            )
        }

        return out
    }

    // MARK: - Shared Finalization & Normalization

    private static func finalizeMetrics(
        rows: Int,
        cols: Int,
        channels: Int,
        pixelCount: Int,
        histR: [UInt32],
        histG: [UInt32],
        histB: [UInt32],
        histY: [UInt32],
        histC: [UInt32],
        histS: [UInt32],
        sumR: UInt64,
        sumG: UInt64,
        sumB: UInt64,
        clipBlack: UInt64,
        clipWhite: UInt64,
        backendName: String
    ) -> MetalBatchFrameMetrics {
        let denom = Double(pixelCount) * 255.0
        let mr = Float(Double(sumR) / denom)
        let mg = Float(Double(sumG) / denom)
        let mb = Float(Double(sumB) / denom)
        let meanRGB = SIMD3<Float>(mr, mg, mb)
        let meanLab = srgbToLabHuman(meanRGB)

        let invCount = 1.0 / Float(pixelCount)
        return MetalBatchFrameMetrics(
            rows: rows,
            cols: cols,
            channels: channels,
            pixelCount: pixelCount,
            histR: histR,
            histG: histG,
            histB: histB,
            histLuma: histY,
            meanRGB: meanRGB,
            meanLab: meanLab,
            chromaQ50: histogramQuantile64(histC, total: pixelCount, q: 0.50),
            chromaQ85: histogramQuantile64(histC, total: pixelCount, q: 0.85),
            satQ50: histogramQuantile64(histS, total: pixelCount, q: 0.50),
            satQ85: histogramQuantile64(histS, total: pixelCount, q: 0.85),
            clippedBlackRatio: Float(clipBlack) * invCount,
            clippedWhiteRatio: Float(clipWhite) * invCount,
            normalizedMeanLuma: 0,
            backendName: backendName
        )
    }

    private static func histogramQuantile64(_ hist: [UInt32], total: Int, q: Double) -> Float {
        guard total > 0 else { return 0 }
        let target = UInt64(max(0.0, min(1.0, q) * Double(total - 1)).rounded(.down))
        var cum: UInt64 = 0
        for bin in 0..<binCount {
            cum += UInt64(hist[bin])
            if cum > target {
                return min(1.0, Float((Double(bin) + 0.5) * 4.0 / 255.0))
            }
        }
        return 1.0
    }

    private static func srgbToLabHuman(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        @inline(__always) func linearize(_ s: Float) -> Double {
            let v = Double(min(max(s, 0.0), 1.0))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        let r = linearize(rgb.x)
        let g = linearize(rgb.y)
        let b = linearize(rgb.z)
        // sRGB D65 -> D50 Bradford-adapted XYZ
        let x = 0.4360747 * r + 0.3850649 * g + 0.1430804 * b
        let y = 0.2225045 * r + 0.7168786 * g + 0.0606169 * b
        let z = 0.0139322 * r + 0.0971045 * g + 0.7141733 * b
        let eps = (6.0 / 29.0) * (6.0 / 29.0) * (6.0 / 29.0)
        let denom = 3.0 * (6.0 / 29.0) * (6.0 / 29.0)
        @inline(__always) func f(_ t: Double) -> Double {
            t > eps ? cbrt(t) : t / denom + 4.0 / 29.0
        }
        let fx = f(x / 0.9642)
        let fy = f(y)
        let fz = f(z / 0.8249)
        return SIMD3<Float>(
            Float(116.0 * fy - 16.0),
            Float(500.0 * (fx - fy)),
            Float(200.0 * (fy - fz))
        )
    }

    private func applyBatchNormalizationAccelerate(_ metrics: inout [MetalBatchFrameMetrics]) {
        let validIndices = metrics.indices.filter { metrics[$0].pixelCount > 0 }
        for i in metrics.indices { metrics[i].normalizedMeanLuma = 0 }
        guard validIndices.count > 1 else { return }
        let lumas = validIndices.map { metrics[$0].meanLab.x * 0.01 }
        let norm = Self.batchNormalizePureSwift(lumas)
        for (k, idx) in validIndices.enumerated() {
            metrics[idx].normalizedMeanLuma = norm[k]
        }
    }

    private static func batchNormalizePureSwift(_ values: [Float]) -> [Float] {
        guard values.count > 1 else { return values.isEmpty ? [] : [0] }
        let n = Float(values.count)
        let mean = values.reduce(0, +) / n
        let variance = values.reduce(Float(0)) { acc, v in
            let d = v - mean
            return acc + d * d
        } / n
        let invDenom = 1.0 / (variance + 1e-6).squareRoot()
        return values.map { ($0 - mean) * invDenom }
    }

    // MARK: - MSL Kernel (Shared across Metal 4 & Metal 3)

    private static let mslSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct BatchFrameUniforms {
        uint pixelCount;
        uint channels;
        uint numGroups;
        uint _pad0;
    };

    kernel void batchFrameStatsKernel(
        device const uchar* pixels [[buffer(0)]],
        device atomic_uint* outHist [[buffer(1)]],
        device uint* outPartials [[buffer(2)]],
        constant BatchFrameUniforms& u [[buffer(3)]],
        uint lid [[thread_index_in_threadgroup]],
        uint gid [[threadgroup_position_in_grid]],
        uint tid [[thread_position_in_grid]]
    ) {
        threadgroup atomic_uint tgHist[384];
        threadgroup uint tgSumR[256];
        threadgroup uint tgSumG[256];
        threadgroup uint tgSumB[256];
        threadgroup uint tgClipB[256];
        threadgroup uint tgClipW[256];

        for (uint b = lid; b < 384u; b += 256u) {
            atomic_store_explicit(&tgHist[b], 0u, memory_order_relaxed);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        uint sR = 0u;
        uint sG = 0u;
        uint sB = 0u;
        uint cB = 0u;
        uint cW = 0u;

        const uint stride = u.numGroups * 256u;
        const uint ch = u.channels;
        for (uint idx = tid; idx < u.pixelCount; idx += stride) {
            const uint off = idx * ch;
            uint r, g, b;
            if (ch >= 3u) {
                r = uint(pixels[off]);
                g = uint(pixels[off + 1u]);
                b = uint(pixels[off + 2u]);
            } else {
                uint v = uint(pixels[off]);
                r = v; g = v; b = v;
            }
            const uint luma = min(255u, (54u * r + 183u * g + 19u * b) >> 8u);
            const uint mx = max(r, max(g, b));
            const uint mn = min(r, min(g, b));
            const uint chroma = mx - mn;
            const uint sat255 = (mx > 0u) ? ((chroma * 255u) / mx) : 0u;

            atomic_fetch_add_explicit(&tgHist[r >> 2u], 1u, memory_order_relaxed);
            atomic_fetch_add_explicit(&tgHist[64u + (g >> 2u)], 1u, memory_order_relaxed);
            atomic_fetch_add_explicit(&tgHist[128u + (b >> 2u)], 1u, memory_order_relaxed);
            atomic_fetch_add_explicit(&tgHist[192u + (luma >> 2u)], 1u, memory_order_relaxed);
            atomic_fetch_add_explicit(&tgHist[256u + (chroma >> 2u)], 1u, memory_order_relaxed);
            atomic_fetch_add_explicit(&tgHist[320u + (sat255 >> 2u)], 1u, memory_order_relaxed);

            sR += r;
            sG += g;
            sB += b;
            if (luma <= 2u) { cB += 1u; }
            if (luma >= 253u) { cW += 1u; }
        }

        tgSumR[lid] = sR;
        tgSumG[lid] = sG;
        tgSumB[lid] = sB;
        tgClipB[lid] = cB;
        tgClipW[lid] = cW;
        threadgroup_barrier(mem_flags::mem_threadgroup);

        for (uint step = 128u; step > 0u; step >>= 1u) {
            if (lid < step) {
                tgSumR[lid] += tgSumR[lid + step];
                tgSumG[lid] += tgSumG[lid + step];
                tgSumB[lid] += tgSumB[lid + step];
                tgClipB[lid] += tgClipB[lid + step];
                tgClipW[lid] += tgClipW[lid + step];
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }

        if (lid == 0u) {
            const uint pOff = gid * 5u;
            outPartials[pOff + 0u] = tgSumR[0];
            outPartials[pOff + 1u] = tgSumG[0];
            outPartials[pOff + 2u] = tgSumB[0];
            outPartials[pOff + 3u] = tgClipB[0];
            outPartials[pOff + 4u] = tgClipW[0];
        }

        for (uint b = lid; b < 384u; b += 256u) {
            uint v = atomic_load_explicit(&tgHist[b], memory_order_relaxed);
            if (v > 0u) {
                atomic_fetch_add_explicit(&outHist[b], v, memory_order_relaxed);
            }
        }
    }
    """
}
