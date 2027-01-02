import Foundation
import Metal
import Testing
import PakonImage
import PakonImageCore
import PakonImageContracts
import PakonImageMetal
import PakonImageColour
import PakonTestFixtures

@Suite("Metal Parity & Kernel Integrity", .enabled(if: MTLCreateSystemDefaultDevice() != nil))
struct MetalParityTests {
    @Test("Every MSL kernel in MetalEngine.allKernelNames compiles to a non-nil PSO")
    func allKernelsCompileToPSO() throws {
        let metal = try #require(MetalEngine.shared)
        #expect(MetalEngine.allKernelNames.count >= 21)
        for name in MetalEngine.allKernelNames {
            let pso = metal.pso(name)
            #expect(pso != nil, "MSL kernel '\(name)' failed to compile to MTLComputePipelineState")
        }
    }

    @Test("MetalAutoBatch explicit backends never silently fall back to CPU and match CPU metrics")
    func metalAutoBatchBackends() async throws {
        let metal = try #require(MetalEngine.shared)
        let images: [ImageU8] = (0..<4).map { idx in
            var img = ImageU8(rows: 32, cols: 32, channels: 3)
            let base = UInt8(60 + idx * 30)
            for i in 0..<(32 * 32) {
                img.data[3 * i] = base
                img.data[3 * i + 1] = UInt8(min(255, Int(base) + 15))
                img.data[3 * i + 2] = UInt8(min(255, Int(base) + 30))
            }
            return img
        }

        let cpu = MetalAutoBatch(forceBackend: .cpu)
        #expect(cpu.activeBackendName.contains("CPU"))
        let cpuOut = cpu.analyzeBatch(images)
        #expect(cpuOut.count == images.count)
        for m in cpuOut {
            #expect(m.backendName.contains("CPU"), "Expected CPU backendName, got \(m.backendName)")
        }

        var backendsToTest: [MetalAutoBatch.ForcedBackend] = [.metal3]
        if metal.device.supportsFamily(.metal4) {
            backendsToTest.append(.metal4)
        }
        for backend in backendsToTest {
            let gpu = MetalAutoBatch(forceBackend: backend)
            #expect(gpu.activeBackendName.hasPrefix("Metal"), "Expected Metal backend for \(backend), got \(gpu.activeBackendName)")
            let gpuOut = gpu.analyzeBatch(images)
            let tensorOut = await gpu.analyzeBatchWithMLTensor(images)
            #expect(gpuOut.count == images.count)
            #expect(tensorOut.count == images.count)
            for i in 0..<images.count {
                #expect(gpuOut[i].backendName.hasPrefix("Metal"), "Runtime fallback detected for \(backend): \(gpuOut[i].backendName)")
                #expect(tensorOut[i].backendName.hasPrefix("Metal"), "Runtime fallback in MLTensor path: \(tensorOut[i].backendName)")
                let ref = cpuOut[i]
                let cur = gpuOut[i]
                #expect(abs(cur.meanLab.x - ref.meanLab.x) < 1.5)
                #expect(abs(cur.meanLab.y - ref.meanLab.y) < 1.5)
                #expect(abs(cur.meanLab.z - ref.meanLab.z) < 1.5)
                #expect(abs(cur.chromaQ50 - ref.chromaQ50) < 0.02)
                #expect(abs(cur.chromaQ85 - ref.chromaQ85) < 0.02)
                #expect(abs(cur.satQ50 - ref.satQ50) < 0.02)
                #expect(abs(cur.satQ85 - ref.satQ85) < 0.02)
                #expect(abs(cur.clippedBlackRatio - ref.clippedBlackRatio) < 0.005)
                #expect(abs(cur.clippedWhiteRatio - ref.clippedWhiteRatio) < 0.005)
                #expect(abs(cur.normalizedMeanLuma - ref.normalizedMeanLuma) < 0.05)
                #expect(abs(tensorOut[i].normalizedMeanLuma - ref.normalizedMeanLuma) < 0.05)
            }
        }
    }

    @Test("Swift and MSL uniform struct layouts stay synchronized")
    func uniformLayoutParity() throws {
        #expect(MemoryLayout<MetalEngine.UnsharpLutUniforms>.stride == 32)
        #expect(MemoryLayout<MetalEngine.ClaheUniforms>.stride == 16)
        #expect(MemoryLayout<MetalEngine.FilmDimUniforms>.stride == 16)
        #expect(MemoryLayout<MetalEngine.FilmRlUniforms>.stride == 32)
        #expect(MemoryLayout<MetalEngine.FilmPyrDimUniforms>.stride == 16)
        #expect(MemoryLayout<MetalEngine.FilmLapUniforms>.stride == 32)
        let shadersURL = TestFixtures.repoRoot.appendingPathComponent("Sources/PakonImageMetal/MetalShaders.swift")
        let src = try String(contentsOf: shadersURL, encoding: .utf8)
        for structName in [
            "RenderScpUniforms",
            "UnsharpLutUniforms",
            "SlideUniforms",
            "NraUniforms",
            "EbpUniforms",
            "IceGateUniforms",
            "IceConfUniforms",
            "IceMaskUniforms",
            "IceDimUniforms",
            "IceRebuildUniforms",
            "ClaheUniforms",
            "FilmDimUniforms",
            "FilmRlUniforms",
            "FilmPyrDimUniforms",
            "FilmLapUniforms",
        ] {
            #expect(src.contains("struct \(structName)"), "Missing MSL struct \(structName)")
        }
    }

    @Test("Slide GPU renderSlideToF4Kernel (sharp > 0) + flare-band + zoneAdjust matches CPU")
    func slideGpuSharpAndZoneParity() throws {
        let metal = try #require(MetalEngine.shared)
        _ = try TestFixtures.profile("ColRevLut1.pf")
        let profilesDir = TestFixtures.repoRoot.appendingPathComponent("profiles")
        let sp = try SlidePath.load(posMatrix: Colour.posMatrixDefault(), profilesDir: profilesDir)

        let w = 64, h = 48
        var rgb = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let vR = UInt16(min(65535, 100 + x * 900 + y * 50))
                let vG = UInt16(min(65535, 250 + x * 700 + y * 200))
                let vB = UInt16(min(65535, 300 + (w - x) * 800 + y * 100))
                rgb[y, x, 0] = vR
                rgb[y, x, 1] = vG
                rgb[y, x, 2] = vB
            }
        }
        var adj = Adjust(
            red: 10, green: -5, blue: 8,
            brightness: 12, contrast: 15, sharpness: 67, saturation: 0
        )
        adj.lights = 20
        adj.darks = -15
        adj.whites = 10
        adj.blacks = -10
        adj.highlightRed = 15
        adj.shadowBlue = -12

        let flare: [Float] = [1.5, 1.0, 0.8]
        let cpu = Slide.renderSlideAdjusted(rgb: rgb, slidePath: sp, flare: flare, adj: adj, table: sp.romm, preferGPU: false)
        let gpu = Slide.renderSlideAdjusted(rgb: rgb, slidePath: sp, flare: flare, adj: adj, table: sp.romm, preferGPU: true)
        #expect(cpu.rows == gpu.rows)
        #expect(cpu.cols == gpu.cols)

        var maxDiff = 0
        for i in 0..<cpu.data.count {
            let d = abs(Int(cpu.data[i]) - Int(gpu.data[i]))
            if d > maxDiff { maxDiff = d }
        }
        #expect(maxDiff <= 12, "Slide sharp>0 + flare + zoneAdjust GPU/CPU maxDiff=\(maxDiff)")

        metal.purgeAllCaches()
        #expect(metal.pso("renderSlideToF4Kernel") != nil)
    }

    @Test("Table3D allocates unique monotonic cacheTokens and Metal caches hit by token")
    func table3DTokenAndTextureCache() throws {
        let metal = try #require(MetalEngine.shared)
        metal.purgeAllCaches()

        let n = 4
        let identity = (0..<(n * n * n)).flatMap { idx -> [Float] in
            let b = Float(idx % n) / Float(n - 1)
            let g = Float((idx / n) % n) / Float(n - 1)
            let r = Float(idx / (n * n)) / Float(n - 1)
            return [r, g, b]
        }
        let t1 = Table3D(n: n, data: identity)
        let t2 = Table3D(n: n, data: identity)
        let t1Copy = t1

        #expect(t1 == t2)
        #expect(t1.cacheToken > 0)
        #expect(t2.cacheToken > t1.cacheToken)
        #expect(t1Copy.cacheToken == t1.cacheToken)

        let buf1 = try #require(metal.cachedTableBuffer(t1))
        let buf1Hit = try #require(metal.cachedTableBuffer(t1Copy))
        let buf2 = try #require(metal.cachedTableBuffer(t2))
        #expect(buf1 === buf1Hit)
        #expect(buf1 !== buf2)

        let tex1 = try #require(metal.cachedTableTexture(t1))
        let tex1Hit = try #require(metal.cachedTableTexture(t1Copy))
        let tex2 = try #require(metal.cachedTableTexture(t2))
        #expect(tex1 === tex1Hit)
        #expect(tex1 !== tex2)
        #expect(tex1.textureType == .type3D)
        #expect(tex1.pixelFormat == .rgba32Float)
        #expect(tex1.width == n && tex1.height == n && tex1.depth == n)

        // Purge scratch pool leaves LUT texture cache intact
        if let scratch = metal.acquireIceScratch(pixelCount: 16 * 16) {
            metal.releaseIceScratch(scratch)
        }
        metal.purgeScratchPool()
        let tex1AfterScratchPurge = try #require(metal.cachedTableTexture(t1))
        #expect(tex1AfterScratchPurge === tex1)

        // Purge all caches evicts both buffer and texture caches
        metal.purgeAllCaches()
        let buf1AfterPurge = try #require(metal.cachedTableBuffer(t1))
        let tex1AfterPurge = try #require(metal.cachedTableTexture(t1))
        #expect(buf1AfterPurge !== buf1)
        #expect(tex1AfterPurge !== tex1)
    }

    @Test("Metal buffer pool retains larger buffers over smaller ones when full")
    func bufferPoolSizeAwareEviction() throws {
        let metal = try #require(MetalEngine.shared)
        let pool = MetalBufferPool(device: metal.device)

        let smallBufs = (0..<4).compactMap { _ in
            metal.device.makeBuffer(length: 256 * 1024, options: .storageModeShared)
        }
        let largeBuf = try #require(metal.device.makeBuffer(length: 2 * 1024 * 1024, options: .storageModeShared))
        for b in smallBufs {
            pool.release(b, privateStorage: false)
        }
        pool.release(largeBuf, privateStorage: false)

        let acquiredLarge = try #require(pool.acquire(minLength: 2 * 1024 * 1024, privateStorage: false))
        #expect(acquiredLarge === largeBuf)

        // Guard rails: invalid lengths, mismatched storage mode, duplicate release, and zero cap
        #expect(pool.acquire(minLength: 0, privateStorage: false) == nil)
        #expect(pool.acquire(minLength: -1, privateStorage: false) == nil)
        #expect(pool.acquire(minLength: Int.max, privateStorage: false) == nil)

        let guardPool = MetalBufferPool(device: metal.device)
        let privBuf = try #require(metal.device.makeBuffer(length: 256 * 1024, options: .storageModePrivate))
        guardPool.release(privBuf, privateStorage: false) // mismatched storageMode must be ignored
        let sharedFromGuard = try #require(guardPool.acquire(minLength: 256 * 1024, privateStorage: false))
        #expect(sharedFromGuard !== privBuf)

        let sharedBuf = try #require(metal.device.makeBuffer(length: 256 * 1024, options: .storageModeShared))
        guardPool.release(sharedBuf, privateStorage: false)
        guardPool.release(sharedBuf, privateStorage: false) // duplicate release must be deduplicated
        let first = try #require(guardPool.acquire(minLength: 256 * 1024, privateStorage: false))
        let second = try #require(guardPool.acquire(minLength: 256 * 1024, privateStorage: false))
        #expect(first === sharedBuf)
        #expect(second !== sharedBuf)

        let zeroCapPool = MetalBufferPool(device: metal.device, sharedCap: -2, privateCap: 0)
        zeroCapPool.release(sharedBuf, privateStorage: false)
        let afterZeroCap = try #require(zeroCapPool.acquire(minLength: 256 * 1024, privateStorage: false))
        #expect(afterZeroCap !== sharedBuf)
    }

    @Test("Hardware texture3d LUT sampling matches CPU on renderOemScp, applyTable3DU16, and unsharpAndLut")
    func texture3DLutParity() throws {
        let metal = try #require(MetalEngine.shared)
        let n = 16
        var data = [Float](repeating: 0, count: n * n * n * 3)
        for r in 0..<n {
            for g in 0..<n {
                for b in 0..<n {
                    let i = ((r * n + g) * n + b) * 3
                    let rf = Float(r) / Float(n - 1)
                    let gf = Float(g) / Float(n - 1)
                    let bf = Float(b) / Float(n - 1)
                    data[i] = min(1, max(0, powf(rf, 0.9) * 0.95 + 0.03 * gf))
                    data[i + 1] = min(1, max(0, powf(gf, 1.05) * 0.92 + 0.05 * bf))
                    data[i + 2] = min(1, max(0, powf(bf, 0.85) * 0.94 + 0.04 * rf))
                }
            }
        }
        let table = Table3D(n: n, data: data)

        let w = 32, h = 24
        var img = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                img[y, x, 0] = UInt16((x * 65535) / max(1, w - 1))
                img[y, x, 1] = UInt16((y * 65535) / max(1, h - 1))
                img[y, x, 2] = UInt16(((x + y) * 65535) / max(1, w + h - 2))
            }
        }

        // applyTable3DU16 parity against CPU lookupTetra
        var gpuLut = img
        #expect(metal.applyTable3DU16(&gpuLut, table: table))
        var maxDiffLut = 0
        for p in 0..<(w * h) {
            let r = Float(img.data[3 * p]) / 65535.0
            let g = Float(img.data[3 * p + 1]) / 65535.0
            let b = Float(img.data[3 * p + 2]) / 65535.0
            let (or, og, ob) = table.lookupTetra(r, g, b)
            let cr = Int(min(max(or * 65535.0 + 0.5, 0), 65535))
            let cg = Int(min(max(og * 65535.0 + 0.5, 0), 65535))
            let cb = Int(min(max(ob * 65535.0 + 0.5, 0), 65535))
            maxDiffLut = max(maxDiffLut, abs(cr - Int(gpuLut.data[3 * p])))
            maxDiffLut = max(maxDiffLut, abs(cg - Int(gpuLut.data[3 * p + 1])))
            maxDiffLut = max(maxDiffLut, abs(cb - Int(gpuLut.data[3 * p + 2])))
        }
        #expect(maxDiffLut <= 1, "applyTable3DU16 texture3d vs CPU tetrahedral maxDiff=\(maxDiffLut)")

        // finishRpdUnsharpLut parity against CPU
        var rpd = [Float](repeating: 0, count: w * h * 3)
        for i in 0..<rpd.count {
            rpd[i] = Float(img.data[i]) / 65535.0 * 4095.0
        }
        let gpuUnsharp = try #require(metal.finishRpdUnsharpLut(
            rpd: rpd, width: w, height: h,
            contrast: 0, offsets: nil, sharp: 0, grey: false, table: table
        ))
        var maxDiffUnsharp = 0
        for p in 0..<(w * h) {
            let (or, og, ob) = table.lookup(rpd[3 * p] / 4095.0, rpd[3 * p + 1] / 4095.0, rpd[3 * p + 2] / 4095.0)
            let cr = Int(min(max(or * 65535.0 + 0.5, 0), 65535))
            let cg = Int(min(max(og * 65535.0 + 0.5, 0), 65535))
            let cb = Int(min(max(ob * 65535.0 + 0.5, 0), 65535))
            maxDiffUnsharp = max(maxDiffUnsharp, abs(cr - Int(gpuUnsharp.data[3 * p])))
            maxDiffUnsharp = max(maxDiffUnsharp, abs(cg - Int(gpuUnsharp.data[3 * p + 1])))
            maxDiffUnsharp = max(maxDiffUnsharp, abs(cb - Int(gpuUnsharp.data[3 * p + 2])))
        }
        #expect(maxDiffUnsharp <= 1, "finishRpdUnsharpLut texture3d vs CPU trilinear maxDiff=\(maxDiffUnsharp)")
    }

    @Test("E-6 Slide ROMM zone adjustments shift sRGB 220..250 highlights and match CPU vs Metal within 1 LSB")
    func slideRommZoneAndHighlightTintParity() throws {
        let metal = try #require(MetalEngine.shared)
        _ = try TestFixtures.profile("ColRevLut1.pf")
        let profilesDir = TestFixtures.repoRoot.appendingPathComponent("profiles")
        let sp = try SlidePath.load(posMatrix: Colour.posMatrixDefault(), profilesDir: profilesDir)

        let w = 64, h = 48
        var rgb = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                // Sweep from deep slide Dmax to bright clear-base highlights (sRGB 220..250)
                let v = UInt16(min(65535, 600 + x * 950 + y * 80))
                rgb[y, x, 0] = v
                rgb[y, x, 1] = v
                rgb[y, x, 2] = v
            }
        }

        // First verify ROMM zone helper keeps highlightRGB active across sRGB 220..250 (ROMM ~3400..3994)
        var hiZone = ZoneAdjust.zero
        hiZone.hi0 = 120
        hiZone.hi1 = -60
        hiZone.hi2 = -90
        for rommCode: Float in [3400, 3700, 3994] {
            let out = Slide.applyRommZoneAdjust((rommCode, rommCode, rommCode), zone: hiZone)
            #expect(out.0 > rommCode + 50, "Expected highlightRed to shift ROMM \(rommCode), got \(out.0)")
            #expect(out.1 < rommCode - 25, "Expected highlightGreen to shift ROMM \(rommCode), got \(out.1)")
            #expect(out.2 < rommCode - 40, "Expected highlightBlue to shift ROMM \(rommCode), got \(out.2)")
        }

        // Full CPU vs Metal renderSlideKernel parity with active blacks/whites/lights/darks/highlightRGB
        var adj = Adjust()
        adj.blacks = -18
        adj.whites = -12
        adj.lights = 15
        adj.darks = -10
        adj.highlightRed = 25
        adj.highlightGreen = -10
        adj.highlightBlue = -20

        let densityLut = (0..<65536).map { Colour.densityExact(Float($0)) }
        let neutralCpu = Slide.renderSlideAdjusted(rgb: rgb, slidePath: sp, flare: nil, adj: Adjust(), table: sp.romm, preferGPU: false)
        let cpu = Slide.renderSlideAdjusted(rgb: rgb, slidePath: sp, flare: nil, adj: adj, table: sp.romm, preferGPU: false)
        let gpu = try #require(metal.renderSlide(rgb: rgb, slidePath: sp, densityLut: densityLut, flare: nil, adj: adj, table: sp.romm))

        // Confirm highlight pixels in sRGB 220..250 actually shift under highlightRGB tint
        var hiShiftedCount = 0
        var maxDiff = 0
        for p in 0..<(w * h) {
            let baseR = Int(neutralCpu.data[3 * p]) / 257
            let baseG = Int(neutralCpu.data[3 * p + 1]) / 257
            let baseB = Int(neutralCpu.data[3 * p + 2]) / 257
            if baseR >= 220 && baseR <= 250 && baseG >= 220 && baseG <= 250 && baseB >= 220 && baseB <= 250 {
                if Int(cpu.data[3 * p]) != Int(neutralCpu.data[3 * p]) || Int(cpu.data[3 * p + 2]) != Int(neutralCpu.data[3 * p + 2]) {
                    hiShiftedCount += 1
                }
            }
            for c in 0..<3 {
                let d = abs(Int(cpu.data[3 * p + c]) - Int(gpu.data[3 * p + c]))
                if d > maxDiff { maxDiff = d }
            }
        }
        #expect(hiShiftedCount > 0, "Expected sRGB 220..250 slide highlights to shift under ROMM zone highlightRGB")
        #expect(maxDiff <= 1, "E-6 Slide ROMM zone CPU vs Metal maxDiff=\(maxDiff)")
    }

    @Test("ICE CPU and Metal both heal a 12-px vertical interior transport scratch and match")
    func iceInteriorTransportScratchParity() throws {
        let w = 80, h = 64
        let n = w * h
        let marginX = ICE.borderMargin(size: w)
        let marginY = ICE.borderMargin(size: h)
        #expect(marginX == 8 && marginY == 8)

        var raw = ImageU16(rows: h, cols: w, channels: 3, data: [UInt16](repeating: 32000, count: n * 3))
        var ir = PlaneU16(rows: h, cols: w, data: [UInt16](repeating: 32000, count: n))
        let irNoise = [Float](repeating: 1.0, count: w)

        // Inject a 12-px vertical interior transport scratch at x = w / 2 (well outside the 8-px border margin)
        let sx = w / 2
        let sy0 = 22
        let sy1 = sy0 + 12
        for y in sy0..<sy1 {
            let idx = y * w + sx
            ir.data[idx] = 8000
            raw.data[3 * idx] = 18000
            raw.data[3 * idx + 1] = 18000
            raw.data[3 * idx + 2] = 18000
        }

        let (cpuOut, cpuMask) = ICE.cleanFrame(raw: raw, ir: ir, irNoise: irNoise, dpi: 1500, preferGPU: false, needMask: true)
        let (gpuOut, gpuMask) = ICE.cleanFrame(raw: raw, ir: ir, irNoise: irNoise, dpi: 1500, preferGPU: true, needMask: true)

        var cpuHealed = 0
        var gpuHealed = 0
        for y in sy0..<sy1 {
            let idx = y * w + sx
            if cpuMask[idx] { cpuHealed += 1 }
            if gpuMask[idx] { gpuHealed += 1 }
            // Both CPU and GPU must substantially heal the dark scratch (18000) toward the 32000 background.
            #expect(cpuOut.data[3 * idx] > 28000, "CPU did not lift scratch at y=\(y): \(cpuOut.data[3 * idx])")
            #expect(gpuOut.data[3 * idx] > 28000, "GPU did not lift scratch at y=\(y): \(gpuOut.data[3 * idx])")
        }
        #expect(cpuHealed == 12, "Expected CPU ICE to heal all 12 scratch pixels, got \(cpuHealed)")
        #expect(gpuHealed == 12, "Expected Metal ICE to heal all 12 scratch pixels, got \(gpuHealed)")
        #expect(cpuMask == gpuMask, "Expected CPU and Metal ICE masks to match on interior transport scratch")

        // Both unmasked and wide-scratch masked pixels must match strictly (CPU and Metal share IDW wideFillDensity).
        var maxUnmaskedDiff = 0
        var maxMaskedDiff = 0
        for i in 0..<n {
            for c in 0..<3 {
                let d = abs(Int(cpuOut.data[3 * i + c]) - Int(gpuOut.data[3 * i + c]))
                if cpuMask[i] {
                    if d > maxMaskedDiff { maxMaskedDiff = d }
                } else {
                    if d > maxUnmaskedDiff { maxUnmaskedDiff = d }
                }
            }
        }
        #expect(maxUnmaskedDiff == 0, "Expected bit-exact CPU vs Metal parity on unmasked pixels, got \(maxUnmaskedDiff)")
        #expect(maxMaskedDiff <= 2, "Expected strict CPU vs Metal parity on wide vertical scratch masked pixels, got \(maxMaskedDiff)")
    }

    @Test("ICE CPU and Metal match strictly on a 12-px horizontal interior transport scratch")
    func iceHorizontalInteriorTransportScratchParity() throws {
        let w = 80, h = 64
        let n = w * h

        var raw = ImageU16(rows: h, cols: w, channels: 3, data: [UInt16](repeating: 32000, count: n * 3))
        var ir = PlaneU16(rows: h, cols: w, data: [UInt16](repeating: 32000, count: n))
        let irNoise = [Float](repeating: 1.0, count: w)

        let sy = h / 2
        let sx0 = 34
        let sx1 = sx0 + 12
        for x in sx0..<sx1 {
            let idx = sy * w + x
            ir.data[idx] = 8000
            raw.data[3 * idx] = 18000
            raw.data[3 * idx + 1] = 18000
            raw.data[3 * idx + 2] = 18000
        }

        let (cpuOut, cpuMask) = ICE.cleanFrame(raw: raw, ir: ir, irNoise: irNoise, dpi: 1500, preferGPU: false, needMask: true)
        let (gpuOut, gpuMask) = ICE.cleanFrame(raw: raw, ir: ir, irNoise: irNoise, dpi: 1500, preferGPU: true, needMask: true)

        var cpuHealed = 0
        var gpuHealed = 0
        for x in sx0..<sx1 {
            let idx = sy * w + x
            if cpuMask[idx] { cpuHealed += 1 }
            if gpuMask[idx] { gpuHealed += 1 }
            #expect(cpuOut.data[3 * idx] > 28000, "CPU did not lift horizontal scratch at x=\(x): \(cpuOut.data[3 * idx])")
            #expect(gpuOut.data[3 * idx] > 28000, "GPU did not lift horizontal scratch at x=\(x): \(gpuOut.data[3 * idx])")
        }
        #expect(cpuHealed == 12, "Expected CPU ICE to heal all 12 horizontal scratch pixels, got \(cpuHealed)")
        #expect(gpuHealed == 12, "Expected Metal ICE to heal all 12 horizontal scratch pixels, got \(gpuHealed)")
        #expect(cpuMask == gpuMask, "Expected CPU and Metal ICE masks to match on horizontal scratch")

        var maxUnmaskedDiff = 0
        var maxMaskedDiff = 0
        for i in 0..<n {
            for c in 0..<3 {
                let d = abs(Int(cpuOut.data[3 * i + c]) - Int(gpuOut.data[3 * i + c]))
                if cpuMask[i] {
                    if d > maxMaskedDiff { maxMaskedDiff = d }
                } else {
                    if d > maxUnmaskedDiff { maxUnmaskedDiff = d }
                }
            }
        }
        #expect(maxUnmaskedDiff == 0, "Expected bit-exact unmasked parity on horizontal scratch, got \(maxUnmaskedDiff)")
        #expect(maxMaskedDiff <= 2, "Expected strict masked parity on horizontal scratch, got \(maxMaskedDiff)")
    }

    @Test("ICE CPU and Metal match strictly on a narrow 4-px dust defect (pyramid path)")
    func iceNarrowDustDefectParity() throws {
        let w = 80, h = 64
        let n = w * h

        var raw = ImageU16(rows: h, cols: w, channels: 3, data: [UInt16](repeating: 32000, count: n * 3))
        var ir = PlaneU16(rows: h, cols: w, data: [UInt16](repeating: 32000, count: n))
        let irNoise = [Float](repeating: 1.0, count: w)

        let sy = h / 2
        let sx0 = 38
        let sx1 = sx0 + 4
        for x in sx0..<sx1 {
            let idx = sy * w + x
            ir.data[idx] = 8000
            raw.data[3 * idx] = 18000
            raw.data[3 * idx + 1] = 18000
            raw.data[3 * idx + 2] = 18000
        }

        let (cpuOut, cpuMask) = ICE.cleanFrame(raw: raw, ir: ir, irNoise: irNoise, dpi: 1500, preferGPU: false, needMask: true)
        let (gpuOut, gpuMask) = ICE.cleanFrame(raw: raw, ir: ir, irNoise: irNoise, dpi: 1500, preferGPU: true, needMask: true)

        #expect(cpuMask == gpuMask, "Expected CPU and Metal ICE masks to match on narrow 4-px dust defect")
        var maxDiff = 0
        for i in 0..<n {
            for c in 0..<3 {
                let d = abs(Int(cpuOut.data[3 * i + c]) - Int(gpuOut.data[3 * i + c]))
                if d > maxDiff { maxDiff = d }
            }
        }
        #expect(maxDiff <= 2, "Expected strict CPU vs Metal parity on narrow 4-px dust defect, got \(maxDiff)")
    }

    @Test("ICE F32 CPU and Metal match strictly on a 12-px wide interior scratch")
    func iceWideScratchF32Parity() throws {
        guard let metal = MetalEngine.shared else { return }
        let w = 80, h = 64
        let n = w * h

        var rgb = ImageF32(rows: h, cols: w, channels: 3, data: [Float](repeating: 32000.0, count: n * 3))
        var ir = PlaneF32(rows: h, cols: w, data: [Float](repeating: 32000.0, count: n))
        let colNoise = [Float](repeating: 1.0, count: w)

        let sx = w / 2
        let sy0 = 22
        let sy1 = sy0 + 12
        for y in sy0..<sy1 {
            let idx = y * w + sx
            ir.data[idx] = 8000.0
            rgb.data[3 * idx] = 18000.0
            rgb.data[3 * idx + 1] = 18000.0
            rgb.data[3 * idx + 2] = 18000.0
        }

        let (cpuOut, cpuMask) = ICE.cleanCPU(rgb: rgb, ir: ir, dpi: 1500, metering: 0.0, colNoise: colNoise)
        let (gpuOut, gpuMask) = try #require(metal.cleanICE(rgb: rgb, ir: ir, dpi: 1500, metering: 0.0, colNoise: colNoise, needMask: true))

        #expect(cpuMask == gpuMask, "Expected CPU and Metal F32 ICE masks to match on 12-px wide scratch")
        var maxUnmaskedDiff: Float = 0
        var maxMaskedDiff: Float = 0
        for i in 0..<n {
            for c in 0..<3 {
                let d = abs(cpuOut.data[3 * i + c] - gpuOut.data[3 * i + c])
                if cpuMask[i] {
                    if d > maxMaskedDiff { maxMaskedDiff = d }
                } else {
                    if d > maxUnmaskedDiff { maxUnmaskedDiff = d }
                }
            }
        }
        #expect(maxUnmaskedDiff == 0, "Expected bit-exact F32 unmasked parity, got \(maxUnmaskedDiff)")
        #expect(maxMaskedDiff <= 2.0, "Expected strict F32 masked parity on wide scratch, got \(maxMaskedDiff)")
    }

    @Test("MetalBufferLease RAII returns pooled buffers on normal/early exit and supports Optional borrowing helpers")
    func metalBufferLeaseRaiiAndOptionalBorrowing() throws {
        let metal = try #require(MetalEngine.shared)
        // Use a dedicated MetalBufferPool instance so concurrent tests calling
        // MetalEngine.shared.purgeScratchPool() cannot race on pool reuse assertions
        // and no test buffers linger in the global scratch pool.
        let pool = MetalBufferPool(device: metal.device)
        let testLen = 256 * 1024

        // 1. Normal scope exit returns shared buffer to pool for immediate reuse
        var leasedId: ObjectIdentifier?
        do {
            guard let lease = pool.leaseBuffer(minLength: testLen, privateStorage: false) else {
                Issue.record("Failed to lease shared buffer")
                return
            }
            leasedId = ObjectIdentifier(lease.buffer)
            let payload: [UInt16] = [11, 22, 33, 44, 65535]
            let uploadedBytes = lease.upload(payload)
            #expect(uploadedBytes == payload.count * MemoryLayout<UInt16>.stride)
            var downloaded = [UInt16](repeating: 0, count: payload.count)
            lease.download(into: &downloaded)
            #expect(downloaded == payload)
            #expect(lease.downloadArray(count: payload.count, as: UInt16.self) == payload)
        }
        guard let reacquired = pool.leaseBuffer(minLength: testLen, privateStorage: false) else {
            Issue.record("Failed to reacquire shared buffer")
            return
        }
        #expect(ObjectIdentifier(reacquired.buffer) == leasedId)
        _ = consume reacquired

        // 2. Early exit via thrown error still returns private buffer to pool via deinit
        struct EarlyExitError: Error {}
        var privId: ObjectIdentifier?
        do {
            guard let privLease = pool.leaseBuffer(minLength: testLen, privateStorage: true) else {
                Issue.record("Failed to lease private buffer")
                return
            }
            privId = ObjectIdentifier(privLease.buffer)
            throw EarlyExitError()
        } catch is EarlyExitError {
            // Expected early exit
        }
        guard let reacquiredPriv = pool.leaseBuffer(minLength: testLen, privateStorage: true) else {
            Issue.record("Failed to reacquire private buffer")
            return
        }
        #expect(ObjectIdentifier(reacquiredPriv.buffer) == privId)
        _ = consume reacquiredPriv

        // 3. Optional<MetalBufferLease> borrowing helpers (.none and .some) + RAII pool return
        let emptyOpt: MetalBufferLease? = nil
        let emptyHasLease = emptyOpt.hasLease
        let emptyBuf = emptyOpt.borrowedBuffer
        let emptyDownload: [Float]? = emptyOpt.downloadArray(count: 4, as: Float.self)
        #expect(!emptyHasLease)
        #expect(emptyBuf == nil)
        #expect(emptyDownload == nil)

        pool.purge()
        var optId: ObjectIdentifier?
        let sample: [Float] = [1.25, -2.5, 3.75, 42.0, 99.5]
        do {
            let optLease: MetalBufferLease? = pool.leaseSharedBuffer(uploading: sample)
            let optHasLease = optLease.hasLease
            #expect(optHasLease)
            let optBorrowedBuf = optLease.borrowedBuffer
            let borrowed = try #require(optBorrowedBuf)
            optId = ObjectIdentifier(borrowed)
            // Borrowing helpers must not consume optLease
            let stillHasLease = optLease.hasLease
            #expect(stillHasLease)
            let readBack: [Float]? = optLease.downloadArray(count: sample.count, as: Float.self)
            #expect(readBack == sample)
            let borrowedAgain = optLease.borrowedBuffer
            #expect(borrowedAgain === borrowed)
        }
        if let id = optId {
            guard let reused = pool.leaseBuffer(minLength: sample.count * MemoryLayout<Float>.stride, privateStorage: false) else {
                Issue.record("Failed to reacquire optional shared buffer")
                return
            }
            #expect(ObjectIdentifier(reused.buffer) == id)
            _ = consume reused
        }

        // 4. withIceSlot releases semaphore cleanly on thrown errors (would deadlock on 3rd call if leaked)
        for _ in 0..<4 {
            #expect(throws: EarlyExitError.self) {
                try metal.withIceSlot {
                    throw EarlyExitError()
                }
            }
        }
    }
}
