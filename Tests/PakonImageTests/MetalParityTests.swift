import Foundation
import Testing
import PakonImage
import PakonImageCore
import PakonImageContracts
import PakonImageMetal
import PakonImageColour
import PakonTestFixtures

@Suite("Metal Parity & Kernel Integrity", .enabled(if: MetalEngine.shared != nil))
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

    @Test("LabLook .none is identity and active looks produce distinct deterministic outputs")
    func labLookIdentityAndDistinctness() {
        let sample: (Float, Float, Float) = (0.55, 0.04, -0.02)
        let noneOut = ICC.applyLabLookDNA(sample, kind: .none)
        #expect(noneOut.0 == sample.0 && noneOut.1 == sample.1 && noneOut.2 == sample.2)

        var seen = Set<[Float]>()
        for look in LabLookKind.allCases where look != .none {
            let a = ICC.applyLabLookDNA(sample, kind: look)
            let b = ICC.applyLabLookDNA(sample, kind: look)
            #expect(a.0 == b.0 && a.1 == b.1 && a.2 == b.2, "LabLook \(look) must be deterministic")
            #expect(seen.insert([a.0, a.1, a.2]).inserted, "LabLook \(look) should differ from other looks")
        }
    }
}
