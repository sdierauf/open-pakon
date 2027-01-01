import Foundation
import simd
import Synchronization
import Testing
import PakonImageCore
import PakonImageContracts
import PakonImageColour
import PakonImageMetal
@testable import PakonImage
import PakonSidecar
import PakonTestFixtures

@Suite("FilmSharpness & LocalLaplacian (Balanced Method F)")
struct FilmPostProcessTests {
    private func makeRichImage(width w: Int, height h: Int) -> ImageU16 {
        var img = ImageU16(rows: h, cols: w, channels: 3)
        var state: UInt64 = 0x51A7_E0F3_9C2B_1D47
        for y in 0..<h {
            for x in 0..<w {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let gr = (Float((state >> 33) & 0xFFFF) / 65535.0 - 0.5) * 0.045
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let gb = (Float((state >> 33) & 0xFFFF) / 65535.0 - 0.5) * 0.045
                let fx = Float(x) / Float(max(1, w - 1))
                let fy = Float(y) / Float(max(1, h - 1))
                let step: Float = x >= w / 2 ? 0.30 : -0.14
                let wave = 0.05 * sinf(Float(x) * 0.45) * cosf(Float(y) * 0.35)
                let base = 0.44 + step + wave + 0.08 * fy
                let r = min(max(base + 0.09 * (1.0 - fx) + gr, 0.0), 1.0)
                let g = min(max(base + 0.02 + 0.3 * gr, 0.0), 1.0)
                let b = min(max(base - 0.07 * (1.0 - fy) + gb, 0.0), 1.0)
                img[y, x, 0] = UInt16((r * 65535.0 + 0.5).rounded(.down))
                img[y, x, 1] = UInt16((g * 65535.0 + 0.5).rounded(.down))
                img[y, x, 2] = UInt16((b * 65535.0 + 0.5).rounded(.down))
            }
        }
        return img
    }

    @Test("Slider mappings hit exact Method F parameters at shipping defaults (sharpness 67, clahe 20)")
    func sliderDefaultMapping() {
        #expect(FilmSharpness.params(forSliderAmount: 0.0) == nil)
        #expect(FilmSharpness.params(forSliderAmount: -0.5) == nil)
        #expect(FilmSharpness.params(forSliderAmount: .nan) == nil)

        let defColor = FilmSharpness.params(forSliderAmount: Adjust(sharpness: 67).sharpAmount, isGrey: false)
        #expect(defColor == FilmSharpness.Params.balancedDefault)

        let defGrey = FilmSharpness.params(forSliderAmount: Adjust(sharpness: 67).sharpAmount, isGrey: true)
        #expect(defGrey?.damping == FilmSharpness.Params.balancedDefault.damping)
        #expect(defGrey?.chromaAmount == 0.0)

        let low = FilmSharpness.params(forSliderAmount: 0.335)!
        let high = FilmSharpness.params(forSliderAmount: 1.00)!
        #expect(low.damping < defColor!.damping && defColor!.damping < high.damping)
        #expect(low.chromaAmount < defColor!.chromaAmount && defColor!.chromaAmount < high.chromaAmount)

        #expect(LocalLaplacian.strength(forSliderStrength: 0.0) == 0.0)
        #expect(LocalLaplacian.strength(forSliderStrength: -0.2) == 0.0)
        #expect(LocalLaplacian.strength(forSliderStrength: .nan) == 0.0)
        let defLap = LocalLaplacian.strength(forSliderStrength: Adjust(clahe: 20).claheStrength)
        #expect(abs(defLap - LocalLaplacian.Params.balancedDefault.strength) < 1e-6)
        #expect(LocalLaplacian.strength(forSliderStrength: 1.0) <= 0.96)

        // Default RollEnv disables legacy 11x11 NRA so shadow detail stays crisp
        let env = RollEnv(repoRoot: URL(fileURLWithPath: "/tmp"), tempDir: URL(fileURLWithPath: "/tmp"))
        #expect(env.useNra == false)
    }

    @Test("Zero strength and degenerate or malformed buffers are safe no-ops")
    func zeroAndDegenerateSafety() {
        let orig = makeRichImage(width: 64, height: 48)
        var s0 = orig
        FilmSharpness.apply(&s0, amount: 0.0, preferGPU: false)
        #expect(s0.data == orig.data)

        var l0 = orig
        LocalLaplacian.apply(&l0, sliderStrength: 0.0, preferGPU: false)
        #expect(l0.data == orig.data)

        for (w, h) in [(0, 0), (1, 1), (2, 2), (7, 5), (1, 21), (21, 1)] {
            var img = makeRichImage(width: w, height: h)
            FilmSharpness.apply(&img, amount: 0.67, preferGPU: false)
            LocalLaplacian.apply(&img, sliderStrength: 0.20, preferGPU: false)
            #expect(img.rows == h && img.cols == w && img.data.count == w * h * 3)
        }

        var bad = ImageU16(rows: 32, cols: 32, channels: 3)
        bad.data = [10, 20, 30]
        FilmSharpness.apply(&bad, amount: 0.67, preferGPU: true)
        LocalLaplacian.apply(&bad, sliderStrength: 0.20, preferGPU: true)
        #expect(bad.data == [10, 20, 30])
    }

    @Test("Uniform flat patches and neutral grey ramps stay invariant and strictly neutral")
    func uniformAndNeutralInvariants() {
        for (w, h) in [(64, 48), (65, 51)] {
            for (r, g, b) in [(UInt16(0), UInt16(0), UInt16(0)), (50, 50, 50), (32768, 32768, 32768), (65535, 65535, 65535), (18000, 31000, 46000)] {
                var img = ImageU16(rows: h, cols: w, channels: 3)
                for i in 0..<(w * h) {
                    img.data[3 * i] = r; img.data[3 * i + 1] = g; img.data[3 * i + 2] = b
                }
                let before = img.data
                FilmSharpness.apply(&img, amount: 0.67, preferGPU: false)
                LocalLaplacian.apply(&img, sliderStrength: 0.20, preferGPU: false)
                var maxDiff = 0
                for i in 0..<before.count {
                    maxDiff = max(maxDiff, abs(Int(img.data[i]) - Int(before[i])))
                }
                #expect(maxDiff <= 2, "Uniform (\(r),\(g),\(b)) drifted by \(maxDiff) on \(w)x\(h)")
            }

            var ramp = ImageU16(rows: h, cols: w, channels: 3)
            for y in 0..<h {
                for x in 0..<w {
                    let v = UInt16((Float(x + y) / Float(w + h - 2) * 65535.0).rounded())
                    ramp[y, x, 0] = v; ramp[y, x, 1] = v; ramp[y, x, 2] = v
                }
            }
            FilmSharpness.apply(&ramp, amount: 0.67, isGrey: false, preferGPU: false)
            LocalLaplacian.apply(&ramp, sliderStrength: 0.20, preferGPU: false)
            var maxSpread = 0
            for i in 0..<(w * h) {
                let r = Int(ramp.data[3 * i]), g = Int(ramp.data[3 * i + 1]), b = Int(ramp.data[3 * i + 2])
                maxSpread = max(maxSpread, max(r, max(g, b)) - min(r, min(g, b)))
            }
            #expect(maxSpread <= 2, "Neutral ramp gained color cast spread=\(maxSpread) on \(w)x\(h)")
        }
    }

    @Test("Metal GPU FilmSharpness and LocalLaplacian match CPU across even and odd sizes", .enabled(if: MetalEngine.shared != nil))
    func metalGpuCpuParity() throws {
        // Test sizes >= 16,384 pixels (threshold for GPU dispatch), including odd dimensions
        for (w, h) in [(160, 128), (151, 129)] {
            let src = makeRichImage(width: w, height: h)

            // 1. FilmSharpness color (RL + dye-cloud chroma)
            var cpuSharp = src
            var gpuSharp = src
            FilmSharpness.apply(&cpuSharp, amount: 0.67, isGrey: false, preferGPU: false)
            FilmSharpness.apply(&gpuSharp, amount: 0.67, isGrey: false, preferGPU: true)
            var maxDiffSharp = 0
            for i in 0..<cpuSharp.data.count {
                maxDiffSharp = max(maxDiffSharp, abs(Int(cpuSharp.data[i]) - Int(gpuSharp.data[i])))
            }
            #expect(maxDiffSharp <= 4, "FilmSharpness color GPU/CPU maxDiff=\(maxDiffSharp) on \(w)x\(h)")

            // 2. FilmSharpness grey (RL only, chromaAmount == 0)
            var cpuGrey = src
            var gpuGrey = src
            FilmSharpness.apply(&cpuGrey, amount: 0.67, isGrey: true, preferGPU: false)
            FilmSharpness.apply(&gpuGrey, amount: 0.67, isGrey: true, preferGPU: true)
            var maxDiffGrey = 0
            for i in 0..<cpuGrey.data.count {
                maxDiffGrey = max(maxDiffGrey, abs(Int(cpuGrey.data[i]) - Int(gpuGrey.data[i])))
            }
            #expect(maxDiffGrey <= 4, "FilmSharpness grey GPU/CPU maxDiff=\(maxDiffGrey) on \(w)x\(h)")

            // 3. LocalLaplacian across fineLevelWeight = 0.0, 0.55 (Method F), and 1.0
            for fw: Float in [0.0, 0.55, 1.0] {
                let p = LocalLaplacian.Params(strength: 0.24, sigmaR: 0.13, numLevels: 12, fineLevelWeight: fw)
                var cpuLap = src
                var gpuLap = src
                LocalLaplacian.apply(&cpuLap, params: p, preferGPU: false)
                LocalLaplacian.apply(&gpuLap, params: p, preferGPU: true)
                var maxDiffLap = 0
                for i in 0..<cpuLap.data.count {
                    maxDiffLap = max(maxDiffLap, abs(Int(cpuLap.data[i]) - Int(gpuLap.data[i])))
                }
                #expect(maxDiffLap <= 4, "LocalLaplacian (fineW=\(fw)) GPU/CPU maxDiff=\(maxDiffLap) on \(w)x\(h)")
            }
        }
    }

    @Test("GPU handles pure black, pure white, and black-to-white step edge without NaN or black lift", .enabled(if: MetalEngine.shared != nil))
    func gpuExtremeBoundaryValues() {
        let w = 160, h = 128 // >= 16,384 px so Metal GPU path always engages

        // 1. Pure black (tests Metal pow(0, 1/3) NaN guard and loBound <= hiBound clamp)
        let black = ImageU16(rows: h, cols: w, channels: 3)
        var cpuBlack = black
        var gpuBlack = black
        FilmSharpness.apply(&cpuBlack, amount: 0.67, isGrey: false, preferGPU: false)
        FilmSharpness.apply(&gpuBlack, amount: 0.67, isGrey: false, preferGPU: true)
        LocalLaplacian.apply(&cpuBlack, sliderStrength: 0.20, preferGPU: false)
        LocalLaplacian.apply(&gpuBlack, sliderStrength: 0.20, preferGPU: true)
        #expect(cpuBlack.data.allSatisfy { $0 == 0 })
        #expect(gpuBlack.data.allSatisfy { $0 == 0 })

        // 2. Pure white
        var white = ImageU16(rows: h, cols: w, channels: 3)
        for i in 0..<white.data.count { white.data[i] = 65535 }
        var cpuWhite = white
        var gpuWhite = white
        FilmSharpness.apply(&cpuWhite, amount: 0.67, isGrey: false, preferGPU: false)
        FilmSharpness.apply(&gpuWhite, amount: 0.67, isGrey: false, preferGPU: true)
        LocalLaplacian.apply(&cpuWhite, sliderStrength: 0.20, preferGPU: false)
        LocalLaplacian.apply(&gpuWhite, sliderStrength: 0.20, preferGPU: true)
        for i in 0..<cpuWhite.data.count {
            #expect(abs(Int(cpuWhite.data[i]) - 65535) <= 2)
            #expect(abs(Int(gpuWhite.data[i]) - 65535) <= 2)
        }

        // 3. Pure black-to-white step edge (worst-case 5x5 edge + 0-luminance adjacency)
        var step = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let v: UInt16 = x >= w / 2 ? 65535 : 0
                step[y, x, 0] = v; step[y, x, 1] = v; step[y, x, 2] = v
            }
        }
        var cpuStep = step
        var gpuStep = step
        FilmSharpness.apply(&cpuStep, amount: 0.67, isGrey: false, preferGPU: false)
        FilmSharpness.apply(&gpuStep, amount: 0.67, isGrey: false, preferGPU: true)
        LocalLaplacian.apply(&cpuStep, sliderStrength: 0.20, preferGPU: false)
        LocalLaplacian.apply(&gpuStep, sliderStrength: 0.20, preferGPU: true)
        var maxDiff = 0
        for i in 0..<cpuStep.data.count {
            maxDiff = max(maxDiff, abs(Int(cpuStep.data[i]) - Int(gpuStep.data[i])))
        }
        #expect(maxDiff <= 4, "Black-to-white step GPU/CPU maxDiff=\(maxDiff)")
        // Deep interior black side stays black (zero halo lift or NaN bleed)
        #expect(gpuStep[h / 2, 10, 0] == 0 && gpuStep[h / 2, 10, 1] == 0 && gpuStep[h / 2, 10, 2] == 0)
    }

    @Test("Non-finite and out-of-range parameters are safely rejected or clamped on CPU and GPU")
    func nonFiniteAndExtremeParamsSafety() {
        let src = makeRichImage(width: 160, height: 128)

        let badSharpParams: [FilmSharpness.Params] = [
            FilmSharpness.Params(sigma: .infinity, iterations: 3, damping: 0.72),
            FilmSharpness.Params(sigma: .nan, iterations: 3, damping: 0.72),
            FilmSharpness.Params(sigma: -1.0, iterations: 3, damping: 0.72),
            FilmSharpness.Params(sigma: 0.65, iterations: 0, damping: 0.72),
            FilmSharpness.Params(sigma: 0.65, iterations: -3, damping: 0.72),
            FilmSharpness.Params(sigma: 0.65, iterations: 3, damping: .nan),
            FilmSharpness.Params(sigma: 0.65, iterations: 3, damping: .infinity),
            FilmSharpness.Params(sigma: 0.65, iterations: 3, damping: 0.72, contrastThreshold: .nan),
            FilmSharpness.Params(sigma: 0.65, iterations: 3, damping: 0.72, maxPerceptualOvershoot: .nan),
            FilmSharpness.Params(sigma: 0.65, iterations: 3, damping: 0.72, chromaAmount: .nan),
        ]
        for p in badSharpParams {
            var cpu = src
            var gpu = src
            FilmSharpness.apply(&cpu, params: p, preferGPU: false)
            FilmSharpness.apply(&gpu, params: p, preferGPU: true)
            #expect(cpu.data == src.data)
            #expect(gpu.data == src.data)
        }

        // Out-of-range finite sigma (> 32) is safely rejected as a no-op
        var bigSigma = src
        FilmSharpness.apply(&bigSigma, params: FilmSharpness.Params(sigma: 100.0, iterations: 1, damping: 0.5), preferGPU: false)
        #expect(bigSigma.data == src.data)

        let badLapParams: [LocalLaplacian.Params] = [
            LocalLaplacian.Params(strength: .nan, sigmaR: 0.13, numLevels: 12),
            LocalLaplacian.Params(strength: .infinity, sigmaR: 0.13, numLevels: 12),
            LocalLaplacian.Params(strength: 0.24, sigmaR: 0.0, numLevels: 12),
            LocalLaplacian.Params(strength: 0.24, sigmaR: .nan, numLevels: 12),
            LocalLaplacian.Params(strength: 0.24, sigmaR: 0.13, numLevels: 1),
            LocalLaplacian.Params(strength: 0.24, sigmaR: 0.13, numLevels: 12, fineLevelWeight: .nan),
        ]
        for p in badLapParams {
            var cpu = src
            var gpu = src
            LocalLaplacian.apply(&cpu, params: p, preferGPU: false)
            LocalLaplacian.apply(&gpu, params: p, preferGPU: true)
            #expect(cpu.data == src.data)
            #expect(gpu.data == src.data)
        }
    }

    @Test("Behavioral quality: luma acutance, dye-cloud chroma vs grey, step-edge halo bound, and scale-invariant depth")
    func behavioralQualityInvariants() {
        let w = 96, h = 96

        // 1. High-frequency luma texture gets measurable acutance boost
        var texture = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let s = 0.50 + 0.06 * sinf(Float(x) * 1.1) * cosf(Float(y) * 1.1)
                let v = UInt16((s * 65535.0).rounded())
                texture[y, x, 0] = v; texture[y, x, 1] = v; texture[y, x, 2] = v
            }
        }
        var sharpTex = texture
        FilmSharpness.apply(&sharpTex, amount: 0.67, isGrey: true, preferGPU: false)
        func lumaContrast(_ img: ImageU16) -> Double {
            var sum = 0.0
            for y in 4..<(h - 4) {
                for x in 4..<(w - 4) {
                    sum += abs(Double(img[y, x, 0]) - Double(img[y, x + 1, 0]))
                }
            }
            return sum
        }
        #expect(lumaContrast(sharpTex) > lumaContrast(texture) * 1.05, "RL should boost fine luma acutance")

        // 2. Colored dye-cloud texture gets chroma micro-contrast only when isGrey == false
        var dye = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let c = 0.04 * sinf(Float(x) * 1.3 + Float(y) * 0.9)
                let r = UInt16(((0.50 + c) * 65535.0).rounded())
                let g = UInt16((0.50 * 65535.0).rounded())
                let b = UInt16(((0.50 - c) * 65535.0).rounded())
                dye[y, x, 0] = r; dye[y, x, 1] = g; dye[y, x, 2] = b
            }
        }
        var dyeColor = dye
        var dyeGrey = dye
        FilmSharpness.apply(&dyeColor, amount: 0.67, isGrey: false, preferGPU: false)
        FilmSharpness.apply(&dyeGrey, amount: 0.67, isGrey: true, preferGPU: false)
        func chromaEnergy(_ img: ImageU16) -> Double {
            var sum = 0.0
            for y in 4..<(h - 4) {
                for x in 4..<(w - 4) {
                    sum += abs(Double(img[y, x, 0]) - Double(img[y, x, 2]))
                }
            }
            return sum
        }
        #expect(chromaEnergy(dyeColor) > chromaEnergy(dye) * 1.05, "Color mode should boost fine dye-cloud chroma")
        #expect(abs(chromaEnergy(dyeGrey) - chromaEnergy(dye)) < chromaEnergy(dye) * 0.03, "isGrey mode should leave chroma unsharpened")

        // 3. Step-edge anti-halo guard bounds overshoot tightly
        let loU16 = UInt16(0.15 * 65535.0)
        let hiU16 = UInt16(0.85 * 65535.0)
        var step = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let v = x >= w / 2 ? hiU16 : loU16
                step[y, x, 0] = v; step[y, x, 1] = v; step[y, x, 2] = v
            }
        }
        FilmSharpness.apply(&step, amount: 0.67, isGrey: false, preferGPU: false)
        var maxOverHi = 0
        var maxUnderLo = 0
        for y in 8..<(h - 8) {
            for x in 8..<(w - 8) {
                let v = Int(step[y, x, 0])
                if x >= w / 2 {
                    maxOverHi = max(maxOverHi, v - Int(hiU16))
                } else {
                    maxUnderLo = max(maxUnderLo, Int(loU16) - v)
                }
            }
        }
        #expect(maxOverHi <= 1500 && maxUnderLo <= 1500, "Step-edge halo overshoot too large: hi=\(maxOverHi), lo=\(maxUnderLo)")

        // 4. LocalLaplacian monotonically boosts mid-scale contrast & resolves scale-invariant pyramid depth
        var waves = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let s = 0.50 + 0.12 * sinf(Float(x) * 0.25) * cosf(Float(y) * 0.25)
                let v = UInt16((s * 65535.0).rounded())
                waves[y, x, 0] = v; waves[y, x, 1] = v; waves[y, x, 2] = v
            }
        }
        var lap20 = waves
        var lap50 = waves
        LocalLaplacian.apply(&lap20, sliderStrength: 0.20, preferGPU: false)
        LocalLaplacian.apply(&lap50, sliderStrength: 0.50, preferGPU: false)
        func stdDev(_ img: ImageU16) -> Double {
            var mean = 0.0
            let n = Double(w * h)
            for i in 0..<(w * h) { mean += Double(img.data[3 * i]) }
            mean /= n
            var v = 0.0
            for i in 0..<(w * h) {
                let d = Double(img.data[3 * i]) - mean
                v += d * d
            }
            return sqrt(v / n)
        }
        #expect(stdDev(lap20) > stdDev(waves), "LocalLaplacian(20) should increase mid-scale contrast")
        #expect(stdDev(lap50) > stdDev(lap20), "LocalLaplacian(50) should exceed LocalLaplacian(20)")

        #expect(LocalLaplacian.resolvedMaxDepth(width: 640, height: 426) <= 4)
        #expect(LocalLaplacian.resolvedMaxDepth(width: 3030, height: 2000) == 6)
    }

    @Test("RollRenderer avoids PSI24 double-sharpening and disables dye-cloud chroma on toned B&W")
    func rollRendererPsi24AndTonedBwWiring() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-methodf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let eepromDir = try TestFixtures.eepromDir("F135plus-16402")
        let repoRoot = TestFixtures.repoRoot

        let rows = 80, cols = 96
        var rib = ImageU16(rows: rows, cols: cols, channels: 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let wave = Int((sinf(Float(x) * 0.7) * cosf(Float(y) * 0.6)) * 2500)
                rib[y, x, 0] = UInt16(clamping: 18000 + wave + (x * 40))
                rib[y, x, 1] = UInt16(clamping: 16000 - wave / 2 + (y * 35))
                rib[y, x, 2] = UInt16(clamping: 14000 + wave + ((x + y) * 20))
            }
        }
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)
        let crop = FrameCrop(r0: 0, c0: 0, r1: rows, c1: cols)
        let meta = RollMeta(
            ribbon: ribURL,
            irRibbon: nil,
            ir: false,
            rows: rows,
            cols: cols,
            previewRows: rows,
            previewCols: cols,
            dmin: [40000, 35000, 30000],
            boxes: [[0, 0, rows, cols]],
            preview: dir.appendingPathComponent("preview.jpg")
        )
        let env = RollEnv(
            repoRoot: repoRoot,
            tempDir: dir.appendingPathComponent("tmp"),
            eepromDir: eepromDir,
            noFlat: true,
            preferGPU: false
        )

        // 1. PSI24: field() must NOT pre-sharpen, and render(sharpness: 67) must equal
        //    render(sharpness: 0) + single post-LUT FilmSharpness(0.67, isGrey: false)
        let psi24Req = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: nil,
            outDir: dir.appendingPathComponent("out-psi24"),
            film: .c41,
            engine: .psi24,
            frames: [crop],
            dmin: meta.dmin,
            formats: [.jpeg],
            useICE: false,
            baseK: 1
        )
        let psi24Prev = try RollEngine.previewer(env: env, req: psi24Req, meta: meta)
        let psi24Renderer = psi24Prev.cachedRenderer

        let adj0 = Adjust(sharpness: 0, clahe: 0)
        let adj67 = Adjust(sharpness: 67, clahe: 0)
        let f0 = try #require(psi24Renderer.field(frameIndex: 0, part: rib, adj: adj0))
        let f67 = try #require(psi24Renderer.field(frameIndex: 0, part: rib, adj: adj67))
        #expect(f0 == f67, "PSI24 field() must never run legacy pre-LUT USM")

        let (pic0, _) = try psi24Renderer.render(frameIndex: 0, part: rib, adj: adj0, film: .c41, needU8: false)
        let (pic67, _) = try psi24Renderer.render(frameIndex: 0, part: rib, adj: adj67, film: .c41, needU8: false)
        guard case .rgb(var expected67) = pic0, case .rgb(let actual67) = pic67 else {
            Issue.record("Expected RGB output from PSI24 render")
            return
        }
        FilmSharpness.apply(&expected67, amount: adj67.sharpAmount, isGrey: false, preferGPU: false)
        #expect(actual67.data == expected67.data, "PSI24 must apply FilmSharpness exactly once post-LUT")

        // 2. Toned B&W on PSI3 Premium: tone != .none must pass isGrey: true (no chroma sharpening)
        let psi3Req = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: nil,
            outDir: dir.appendingPathComponent("out-psi3"),
            film: .c41,
            engine: .psi3premium,
            frames: [crop],
            dmin: meta.dmin,
            formats: [.jpeg],
            useICE: false,
            baseK: 1
        )
        let psi3Prev = try RollEngine.previewer(env: env, req: psi3Req, meta: meta)
        let psi3Renderer = psi3Prev.cachedRenderer
        let toned0 = Adjust(sharpness: 0, clahe: 0, tone: .sepia)
        let toned67 = Adjust(sharpness: 67, clahe: 0, tone: .sepia)
        let (tPic0, _) = try psi3Renderer.render(frameIndex: 0, part: rib, adj: toned0, film: .c41, needU8: false)
        let (tPic67, _) = try psi3Renderer.render(frameIndex: 0, part: rib, adj: toned67, film: .c41, needU8: false)
        guard case .rgb(var expectedToned) = tPic0, case .rgb(let actualToned) = tPic67 else {
            Issue.record("Expected RGB output for sepia-toned frame")
            return
        }
        FilmSharpness.apply(&expectedToned, amount: toned67.sharpAmount, isGrey: true, preferGPU: false)
        #expect(actualToned.data == expectedToned.data, "Toned monochrome render must disable dye-cloud chroma sharpening")
    }

    @Test("Concurrent Metal GPU FilmSharpness and LocalLaplacian match CPU without races", .enabled(if: MetalEngine.shared != nil))
    func concurrentGpuStress() {
        let src = makeRichImage(width: 160, height: 128)
        let cpuRef: ImageU16 = {
            var img = src
            FilmSharpness.apply(&img, amount: 0.67, isGrey: false, preferGPU: false)
            LocalLaplacian.apply(&img, sliderStrength: 0.20, preferGPU: false)
            return img
        }()

        let worstDiffState = Mutex<Int>(0)
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            var img = src
            FilmSharpness.apply(&img, amount: 0.67, isGrey: false, preferGPU: true)
            LocalLaplacian.apply(&img, sliderStrength: 0.20, preferGPU: true)
            var localMax = 0
            for i in 0..<cpuRef.data.count {
                localMax = max(localMax, abs(Int(img.data[i]) - Int(cpuRef.data[i])))
            }
            worstDiffState.withLock { $0 = max($0, localMax) }
        }
        let worstDiff = worstDiffState.withLock { $0 }
        #expect(worstDiff <= 6, "Concurrent GPU FilmSharpness+LocalLaplacian worstDiff=\(worstDiff)")
    }

    @Test("ISO-aware FilmSharpness and LocalLaplacian preserve <=400 defaults and damp ISO 800/1600 flat grain")
    func isoAwarePostProcessAdaptationAndParity() throws {
        // <= 400 and nil must be bit-identical to balancedDefault
        for iso: UInt32? in [nil, 0, 100, 200, 400] {
            let p = FilmSharpness.params(forSliderAmount: 0.67, isGrey: false, iso: iso)
            #expect(p == FilmSharpness.Params.balancedDefault)
            #expect(LocalLaplacian.fineLevelWeight(forFilmISO: iso) == LocalLaplacian.Params.balancedDefault.fineLevelWeight)
        }

        let p800 = try #require(FilmSharpness.params(forSliderAmount: 0.67, isGrey: false, iso: 800))
        let p1600 = try #require(FilmSharpness.params(forSliderAmount: 0.67, isGrey: false, iso: 1600))
        let p3200 = try #require(FilmSharpness.params(forSliderAmount: 0.67, isGrey: false, iso: 3200))
        let pMax = try #require(FilmSharpness.params(forSliderAmount: 0.67, isGrey: false, iso: UInt32.max))
        #expect(p800.contrastThreshold > 0.004 && p800.contrastThreshold < p1600.contrastThreshold)
        #expect(p800.chromaAmount < FilmSharpness.Params.balancedDefault.chromaAmount)
        #expect(p1600.chromaAmount < p800.chromaAmount && p1600.chromaAmount > 0.0)
        #expect(p3200 == p1600 && pMax == p1600, "ISO > 1600 must clamp cleanly to the ISO 1600 envelope")
        #expect(LocalLaplacian.fineLevelWeight(forFilmISO: 800) < 0.55)
        #expect(LocalLaplacian.fineLevelWeight(forFilmISO: 1600) == 0.0)
        #expect(LocalLaplacian.fineLevelWeight(forFilmISO: 3200) == 0.0)
        #expect(LocalLaplacian.fineLevelWeight(forFilmISO: UInt32.max) == 0.0)

        // s > 1.0 (slider amount = 1.0) also scales contrastThreshold & chromaAmount cleanly
        let p100Iso400 = try #require(FilmSharpness.params(forSliderAmount: 1.0, isGrey: false, iso: 400))
        let p100Iso800 = try #require(FilmSharpness.params(forSliderAmount: 1.0, isGrey: false, iso: 800))
        #expect(p100Iso800.contrastThreshold > p100Iso400.contrastThreshold)
        #expect(p100Iso800.chromaAmount < p100Iso400.chromaAmount)

        // Synthetic noisy flat sky patch: ISO 800 must amplify 1-px grain less than ISO 400
        let w = 128, h = 128
        var sky = ImageU16(rows: h, cols: w, channels: 3)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in 0..<(w * h) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let n0 = (Float((state >> 33) & 0xFFFF) / 65535.0 - 0.5) * 0.032
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let n1 = (Float((state >> 33) & 0xFFFF) / 65535.0 - 0.5) * 0.032
            state = state &* 6364136223846793005 &+ 1442695040888963407
            let n2 = (Float((state >> 33) & 0xFFFF) / 65535.0 - 0.5) * 0.032
            sky.data[3 * i]     = UInt16(min(max((0.35 + n0) * 65535.0, 0), 65535))
            sky.data[3 * i + 1] = UInt16(min(max((0.55 + n1) * 65535.0, 0), 65535))
            sky.data[3 * i + 2] = UInt16(min(max((0.75 + n2) * 65535.0, 0), 65535))
        }
        func lapRMS(_ img: ImageU16) -> Double {
            func lum(_ x: Int, _ y: Int) -> Double {
                let p = (y * w + x) * 3
                return (0.2126 * Double(img.data[p]) + 0.7152 * Double(img.data[p + 1]) + 0.0722 * Double(img.data[p + 2])) / 257.0
            }
            var s = 0.0, n = 0
            for y in 4..<(h - 4) {
                for x in 4..<(w - 4) {
                    let c = lum(x, y)
                    let lap = 4 * c - lum(x - 1, y) - lum(x + 1, y) - lum(x, y - 1) - lum(x, y + 1)
                    s += lap * lap; n += 1
                }
            }
            return sqrt(s / Double(n))
        }

        var img400 = sky
        FilmSharpness.apply(&img400, amount: 0.67, isGrey: false, iso: 400, preferGPU: false)
        LocalLaplacian.apply(&img400, sliderStrength: 0.20, iso: 400, preferGPU: false)

        var img800 = sky
        FilmSharpness.apply(&img800, amount: 0.67, isGrey: false, iso: 800, preferGPU: false)
        LocalLaplacian.apply(&img800, sliderStrength: 0.20, iso: 800, preferGPU: false)

        var img1600 = sky
        FilmSharpness.apply(&img1600, amount: 0.67, isGrey: false, iso: 1600, preferGPU: false)
        LocalLaplacian.apply(&img1600, sliderStrength: 0.20, iso: 1600, preferGPU: false)

        #expect(lapRMS(img800) < lapRMS(img400), "ISO 800 must produce lower flat-sky grain RMS than ISO 400")
        #expect(lapRMS(img1600) < lapRMS(img800), "ISO 1600 must produce lower flat-sky grain RMS than ISO 800")

        if MetalEngine.shared != nil {
            for (iso, refCpu): (UInt32, ImageU16) in [(800, img800), (1600, img1600)] {
                var gpuImg = sky
                FilmSharpness.apply(&gpuImg, amount: 0.67, isGrey: false, iso: iso, preferGPU: true)
                LocalLaplacian.apply(&gpuImg, sliderStrength: 0.20, iso: iso, preferGPU: true)
                var maxDiff = 0
                for i in 0..<refCpu.data.count {
                    maxDiff = max(maxDiff, abs(Int(refCpu.data[i]) - Int(gpuImg.data[i])))
                }
                #expect(maxDiff <= 6, "ISO \(iso) CPU vs Metal GPU parity maxDiff=\(maxDiff)")
            }
        }
    }

    @Test("RollPreviewer setFilmISO updates preview cache and matches cold RollExporter output")
    func filmISOPreviewToExportParity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-iso-parity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let w = 96, h = 64
        var rib = ImageU16(rows: h, cols: w, channels: 3)
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        for y in 0..<h {
            for x in 0..<w {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let jitter = Int((state >> 33) % 1800) - 900
                let base = (x < w / 2 ? 18000 : 28000) + jitter
                rib[y, x, 0] = UInt16(min(max(base, 1000), 60000))
                rib[y, x, 1] = UInt16(min(max(base - 2500, 1000), 60000))
                rib[y, x, 2] = UInt16(min(max(base - 4500, 1000), 60000))
            }
        }
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let env = RollEnv(repoRoot: repoRoot, tempDir: dir, eepromDir: nil, preferGPU: false)
        let adj = Adjust(sharpness: 67, clahe: 20)
        let crop = FrameCrop(r0: 0, c0: 0, r1: h, c1: w, orient: Orient(), adj: adj)
        let meta = RollMeta(
            ribbon: ribURL, irRibbon: nil, irNoise: nil, ir: false,
            rows: h, cols: w, previewScale: 1, previewRows: h, previewCols: w,
            dmin: [48000, 44000, 40000], strips: [], boxes: [[0, 0, h, w]],
            moved: false, oem: false, oemNote: nil, dx: nil, engines: [],
            baseK: 1, preview: dir.appendingPathComponent("preview.jpg")
        )

        let prevReq = ExportRequest(
            ribbonURL: ribURL, irRibbonURL: nil, outDir: dir.appendingPathComponent("prev"),
            film: .c41, engine: .psi24, frames: [crop], dmin: meta.dmin,
            formats: [.jpeg], useICE: false, baseK: 1
        )
        let prev = try RollEngine.previewer(env: env, req: prevReq, meta: meta)
        let u8IsoDefault = try prev.frameImageU8(index: 0, size: "big", crop: crop, original: false, icePreview: false)
        prev.setFilmISO(800)
        let u8Iso800 = try prev.frameImageU8(index: 0, size: "big", crop: crop, original: false, icePreview: false)
        #expect(u8Iso800.data != u8IsoDefault.data, "Changing filmISO to 800 must bypass stale preview cache and adapt grain post-processing")

        // Live export reusing previewer vs cold export (no previewer) with dxFilmOverride ISO 1600 must be bit-identical
        let iso1600 = FilmInfo(name: "Pushed 1600", iso: 1600, product: 0, generation: 0)
        let liveOutDir = dir.appendingPathComponent("live-export")
        let coldOutDir = dir.appendingPathComponent("cold-export")
        let liveReq = ExportRequest(
            ribbonURL: ribURL, irRibbonURL: nil, outDir: liveOutDir,
            film: .c41, engine: .psi24, frames: [crop], dmin: meta.dmin,
            formats: [.tiff], useICE: false, baseK: 1, dxFilmOverride: iso1600
        )
        let coldReq = ExportRequest(
            ribbonURL: ribURL, irRibbonURL: nil, outDir: coldOutDir,
            film: .c41, engine: .psi24, frames: [crop], dmin: meta.dmin,
            formats: [.tiff], useICE: false, baseK: 1, dxFilmOverride: iso1600
        )
        let liveFiles = try RollEngine.exportFrames(env: env, req: liveReq, previewer: prev)
        let coldFiles = try RollEngine.exportFrames(env: env, req: coldReq, previewer: nil)
        let liveImg = try Output.readTiff16RGB(url: try #require(liveFiles.first?.tiffURL))
        let coldImg = try Output.readTiff16RGB(url: try #require(coldFiles.first?.tiffURL))
        #expect(liveImg.data == coldImg.data, "Live export reusing previewer with stale ISO 800 must match cold export at ISO 1600")
        // Previewer's own ISO must remain untouched at 800 after export
        #expect(prev.cachedRenderer.currentFilmISO() == 800)

        // Also verify PSI 3 OEM path (renderFromPostPfdBase -> finishOemRender) + rawURL DX 97/10 sidecar fallback
        let fakeRaw = dir.appendingPathComponent("roll_97_10.raw")
        try Data().write(to: fakeRaw)
        try Sidecar.set(fakeRaw, section: .dx, value: ["product": 97, "generation": 10])
        let psi3PrevReq = ExportRequest(
            ribbonURL: ribURL, irRibbonURL: nil, outDir: dir.appendingPathComponent("psi3-prev"),
            film: .c41, engine: .psi3, frames: [crop], dmin: meta.dmin,
            formats: [.jpeg], useICE: false, rawURL: fakeRaw, baseK: 1
        )
        let psi3Prev = try RollEngine.previewer(env: env, req: psi3PrevReq, meta: meta)
        #expect(psi3Prev.cachedRenderer.currentFilmISO() == 800, "DX 97/10 sidecar must auto-resolve ISO 800 on PSI 3 previewer")
        // Override with name-only FilmInfo (iso == 0) must still fall back to rawURL DX 97/10 ISO 800
        let nameOnly = FilmInfo(name: "Lomo 800", iso: 0, product: 0, generation: 0)
        psi3Prev.setFilmISO(400) // stale previewer ISO
        let psi3LiveReq = ExportRequest(
            ribbonURL: ribURL, irRibbonURL: nil, outDir: dir.appendingPathComponent("psi3-live"),
            film: .c41, engine: .psi3, frames: [crop], dmin: meta.dmin,
            formats: [.tiff], useICE: false, rawURL: fakeRaw, baseK: 1, dxFilmOverride: nameOnly
        )
        let psi3ColdReq = ExportRequest(
            ribbonURL: ribURL, irRibbonURL: nil, outDir: dir.appendingPathComponent("psi3-cold"),
            film: .c41, engine: .psi3, frames: [crop], dmin: meta.dmin,
            formats: [.tiff], useICE: false, rawURL: fakeRaw, baseK: 1, dxFilmOverride: nil
        )
        let psi3LiveFiles = try RollEngine.exportFrames(env: env, req: psi3LiveReq, previewer: psi3Prev)
        let psi3ColdFiles = try RollEngine.exportFrames(env: env, req: psi3ColdReq, previewer: nil)
        let psi3LiveImg = try Output.readTiff16RGB(url: try #require(psi3LiveFiles.first?.tiffURL))
        let psi3ColdImg = try Output.readTiff16RGB(url: try #require(psi3ColdFiles.first?.tiffURL))
        #expect(psi3LiveImg.data == psi3ColdImg.data, "PSI 3 live export (name-only override) must match cold export (DX 97/10 ISO 800)")
        #expect(psi3Prev.cachedRenderer.currentFilmISO() == 400)
    }

    @Test("SaturationModel warm hue-cone narrowing keeps skin protected, frees red-orange, and stays smooth without chroma cliffs")
    func saturationModelWarmHueConeAndSmoothness() {
        // Fitzpatrick skin center (~46° Oklab) remains strongly protected
        let skin = OklabTriplet(L: 0.65, a: 0.07 * cosf(46 * .pi / 180), b: 0.07 * sinf(46 * .pi / 180))
        #expect(SaturationModel.skinLocusWeight(skin) > 0.90)

        // Red-orange (~24°, e.g., lobster / red-orange jacket) and golden wood (~70°) are freed from skin throttling
        let redOrange = OklabTriplet(L: 0.58, a: 0.12 * cosf(24 * .pi / 180), b: 0.12 * sinf(24 * .pi / 180))
        #expect(SaturationModel.skinLocusWeight(redOrange) < 0.05)
        let goldenWood = OklabTriplet(L: 0.62, a: 0.10 * cosf(70 * .pi / 180), b: 0.10 * sinf(70 * .pi / 180))
        #expect(SaturationModel.skinLocusWeight(goldenWood) < 0.05)

        // Monotonicity & max local chroma slope along warm 46° radial ray at sat = +4 (no banding cliff)
        // Checked on both applyOklabPunch and applyHybridRpdNode (52^3 RPD LUT path)
        let gridN = 9
        var idData = [Float](repeating: 0, count: gridN * gridN * gridN * 3)
        for ri in 0..<gridN {
            for gi in 0..<gridN {
                for bi in 0..<gridN {
                    let idx = ((ri * gridN + gi) * gridN + bi) * 3
                    idData[idx] = Float(ri) / Float(gridN - 1)
                    idData[idx + 1] = Float(gi) / Float(gridN - 1)
                    idData[idx + 2] = Float(bi) / Float(gridN - 1)
                }
            }
        }
        let identityTable = Table3D(n: gridN, data: idData)

        var prevC: Float = 0.0
        var maxSlope: Float = 0.0
        var prevHybridC: Float = 0.0
        var maxHybridSlope: Float = 0.0
        let step: Float = 0.005
        let cos46 = cosf(46 * .pi / 180), sin46 = sinf(46 * .pi / 180)
        for k in 1...40 {
            let cIn = Float(k) * step
            let lab = OklabTriplet(L: 0.65, a: cIn * cos46, b: cIn * sin46)
            let lin = SaturationModel.oklabToLinear(lab)
            if !SaturationModel.isInSrgbGamut(lin, epsilon: 0.0) { break }
            let out = SaturationModel.applyOklabPunch(lab, saturation: 4, applyGamutKnee: true)
            let cOut = out.chroma
            #expect(cOut >= prevC - 1e-4, "Warm radial ray chroma must be monotonic at cIn=\(cIn)")
            if k > 1 {
                maxSlope = max(maxSlope, (cOut - prevC) / step)
            }
            prevC = cOut

            let srgb = SaturationModel.linearToSrgb(lin)
            let hybSrgb = SaturationModel.applyHybridRpdNode(
                rpd01: (srgb.x, srgb.y, srgb.z),
                baseSrgb: (srgb.x, srgb.y, srgb.z),
                baseTable: identityTable,
                saturation: 4
            )
            let cHyb = SaturationModel.linearToOklab(SaturationModel.srgbToLinear(hybSrgb)).chroma
            #expect(cHyb >= prevHybridC - 1e-4, "Hybrid RPD warm radial chroma must be monotonic at cIn=\(cIn)")
            if k > 1 {
                maxHybridSlope = max(maxHybridSlope, (cHyb - prevHybridC) / step)
            }
            prevHybridC = cHyb
        }
        #expect(maxSlope <= 3.0, "Warm radial chroma slope must stay smooth (maxSlope=\(maxSlope))")
        #expect(maxHybridSlope <= 3.0, "Hybrid RPD warm radial chroma slope must stay smooth (maxHybridSlope=\(maxHybridSlope))")
    }

    @Test("RollRenderer.rollColour uses outlier-resistant median so extreme leader frames do not skew roll color lock")
    func rollRendererRollColourUsesMedian() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-rollcolour-med-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Build 5 synthetic frames: 4 consistent neutral frames + 1 extreme blue-tinted outlier frame
        func makeFrame(r: UInt16, g: UInt16, b: UInt16) -> ImageU16 {
            var img = ImageU16(rows: 32, cols: 32, channels: 3)
            for y in 0..<32 {
                for x in 0..<32 {
                    let grad = UInt16((x + y) * 180)
                    img[y, x, 0] = min(62000, r + grad)
                    img[y, x, 1] = min(62000, g + grad)
                    img[y, x, 2] = min(62000, b + grad)
                }
            }
            return img
        }
        let normal = makeFrame(r: 22000, g: 18000, b: 14000)
        let outlier = makeFrame(r: 42000, g: 18000, b: 6000)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let env = RollEnv(repoRoot: repoRoot, tempDir: dir, eepromDir: nil, preferGPU: false)
        let req = ExportRequest(
            ribbonURL: dir.appendingPathComponent("unused.npy"),
            outDir: dir,
            film: .c41,
            engine: .psi24,
            frames: [],
            dmin: [48000, 44000, 40000]
        )
        let renderer = try RollRenderer(
            env: env,
            req: req,
            crops: [outlier, normal, normal, normal, normal],
            rollFrames: nil
        )
        let shifts = try #require(renderer.shifts)
        let rc = try #require(renderer.rollColour)
        // Normal frames are indices 1..4; their zero-centered colour shift must match rollColour closely
        let s1 = shifts[1]
        let m1 = (s1[0] + s1[1] + s1[2]) / 3.0
        let normalCol = [s1[0] - m1, s1[1] - m1, s1[2] - m1]
        for c in 0..<3 {
            #expect(abs(rc[c] - normalCol[c]) < 1.0, "Median rollColour[\(c)]=\(rc[c]) drifted from normalCol[\(c)]=\(normalCol[c])")
        }

        // Phase 2C: sbaColorDelta returns zero-centered col_i - rollColour when unlocked, and nil when locked.
        let outlierDelta = try #require(renderer.sbaColorDelta(frameIndex: 0))
        let normalDelta = try #require(renderer.sbaColorDelta(frameIndex: 1))
        #expect(abs(outlierDelta.x + outlierDelta.y + outlierDelta.z) < 1e-3)
        #expect(simd_length(outlierDelta) > 10.0, "Outlier frame should report non-trivial SBA delta vs roll median")
        #expect(simd_length(normalDelta) < 2.0, "Normal frame should match roll median closely")
        renderer.setColourLock(true)
        #expect(renderer.sbaColorDelta(frameIndex: 0) == nil, "sbaColorDelta must be nil when roll color lock is active")
    }

    @Test("Phase 4 ICC.adjustedTable separates cache entries by tableIdentity and explicit isRpd flag")
    func iccAdjustedTableCacheIdentityAndExplicitIsRpd() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let rpdProfile = repoRoot.appendingPathComponent("profiles/rpd.pf")

        let gridN = 9
        var dataA = [Float](repeating: 0, count: gridN * gridN * gridN * 3)
        var dataB = [Float](repeating: 0, count: gridN * gridN * gridN * 3)
        for ri in 0..<gridN {
            for gi in 0..<gridN {
                for bi in 0..<gridN {
                    let idx = ((ri * gridN + gi) * gridN + bi) * 3
                    let r = Float(ri) / Float(gridN - 1)
                    let g = Float(gi) / Float(gridN - 1)
                    let b = Float(bi) / Float(gridN - 1)
                    dataA[idx] = r; dataA[idx + 1] = g; dataA[idx + 2] = b
                    dataB[idx] = min(1, r * 0.90 + 0.08); dataB[idx + 1] = g * 0.95; dataB[idx + 2] = b * 0.85
                }
            }
        }
        let tblA = Table3D(n: gridN, data: dataA)
        let tblB = Table3D(n: gridN, data: dataB)

        // Two distinct base tables sharing the same profile URL must NOT collide when tableIdentity differs
        // OR even when tableIdentity is nil (via Table3D.cacheToken).
        let adjA = try ICC.adjustedTable(base: tblA, inputProfileURL: rpdProfile, saturation: 2, tone: .none, tableIdentity: "test_rpd_A", isRpd: true)
        let adjB = try ICC.adjustedTable(base: tblB, inputProfileURL: rpdProfile, saturation: 2, tone: .none, tableIdentity: "test_rpd_B", isRpd: true)
        #expect(adjA.data != adjB.data, "Distinct tableIdentity tokens must prevent cache poisoning")

        let adjNilA = try ICC.adjustedTable(base: tblA, inputProfileURL: rpdProfile, saturation: 2, tone: .none, tableIdentity: nil, isRpd: true)
        let adjNilB = try ICC.adjustedTable(base: tblB, inputProfileURL: rpdProfile, saturation: 2, tone: .none, tableIdentity: nil, isRpd: true)
        #expect(adjNilA.data != adjNilB.data, "Distinct Table3D instances must not collide when tableIdentity is nil")

        // Explicit isRpd: false on rpd.pf must take the ICCInput path and not collide with isRpd: true.
        let adjNonRpd = try ICC.adjustedTable(base: tblA, inputProfileURL: rpdProfile, saturation: 2, tone: .none, tableIdentity: "test_rpd_A", isRpd: false)
        #expect(adjNonRpd.data != adjA.data, "Explicit isRpd flag must separate cache entries and dispatch paths")
    }
}
