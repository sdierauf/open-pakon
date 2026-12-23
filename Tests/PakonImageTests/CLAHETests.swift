import Foundation
import Testing
import PakonProto
import PakonImage
import PakonImageCore
import PakonImageContracts
import PakonImageMetal
import PakonImageColour
import PakonTestFixtures

@Suite("CLAHE Local Contrast Enhancement")
struct CLAHETests {
    private func makeTestImage(width w: Int, height h: Int) -> ImageU16 {
        var img = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let fx = Float(x) / Float(max(1, w - 1))
                let fy = Float(y) / Float(max(1, h - 1))
                let base = 0.18 + 0.55 * fx + 0.12 * sinf(fx * 18.0) * cosf(fy * 14.0)
                let patch: Float = ((x / 32 + y / 32) % 2 == 0) ? 0.06 : -0.06
                let r = min(max(base + patch + 0.12 * (1.0 - fy), 0.0), 1.0)
                let g = min(max(base + patch * 0.5, 0.0), 1.0)
                let b = min(max(base - patch * 0.8 + 0.10 * fy, 0.0), 1.0)
                img[y, x, 0] = UInt16((r * 65535.0).rounded())
                img[y, x, 1] = UInt16((g * 65535.0).rounded())
                img[y, x, 2] = UInt16((b * 65535.0).rounded())
            }
        }
        return img
    }

    @Test("Zero strength is an exact bit-for-bit no-op")
    func zeroStrengthNoOp() {
        let orig = makeTestImage(width: 160, height: 120)
        var copy = orig
        CLAHE.apply(&copy, strength: 0.0, preferGPU: true)
        #expect(copy.data == orig.data)
        CLAHE.apply(&copy, strength: -0.25, preferGPU: false)
        #expect(copy.data == orig.data)
    }

    @Test("Tiny images (< 8 px) do not crash or produce invalid values")
    func tinyImageSafety() {
        var tiny = makeTestImage(width: 5, height: 3)
        CLAHE.apply(&tiny, strength: 0.5, preferGPU: false)
        #expect(tiny.rows == 3 && tiny.cols == 5)
        if let metal = MetalEngine.shared {
            var tinyGpu = makeTestImage(width: 5, height: 3)
            let ok = metal.applyClahe(&tinyGpu, strength: 0.5)
            #expect(ok)
            var maxDiff = 0
            for i in 0..<tiny.data.count {
                maxDiff = max(maxDiff, abs(Int(tiny.data[i]) - Int(tinyGpu.data[i])))
            }
            #expect(maxDiff <= 2, "Tiny CPU/GPU max diff was \(maxDiff)")
        }
    }

    @Test("CPU and Metal GPU CLAHE match strictly across strengths")
    func cpuGpuParity() throws {
        let metal = try #require(MetalEngine.shared)
        let src = makeTestImage(width: 256, height: 192)
        for strength: Float in [0.15, 0.20, 0.35, 0.75, 1.0] {
            var cpuImg = src
            var gpuImg = src
            CLAHE.apply(&cpuImg, strength: strength, preferGPU: false)
            let ok = metal.applyClahe(&gpuImg, strength: strength)
            #expect(ok)

            var maxDiff = 0
            var sumDiff: Int64 = 0
            for i in 0..<cpuImg.data.count {
                let d = abs(Int(cpuImg.data[i]) - Int(gpuImg.data[i]))
                if d > maxDiff { maxDiff = d }
                sumDiff += Int64(d)
            }
            let meanDiff = Double(sumDiff) / Double(cpuImg.data.count)
            #expect(maxDiff <= 2, "strength=\(strength): CPU vs GPU max diff \(maxDiff) > 2")
            #expect(meanDiff < 0.1, "strength=\(strength): CPU vs GPU mean diff \(meanDiff)")
        }
    }

    @Test("Pure neutrals stay neutral and endpoints remain pinned")
    func neutralPreservationAndEndpoints() {
        let w = 160, h = 128
        var img = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let v: UInt16
                if x == 0 && y == 0 {
                    v = 0
                } else if x == w - 1 && y == h - 1 {
                    v = 65535
                } else {
                    let frac = Float(x + y) / Float(w + h - 2)
                    v = UInt16((0.15 + 0.70 * frac) * 65535.0)
                }
                img[y, x, 0] = v
                img[y, x, 1] = v
                img[y, x, 2] = v
            }
        }
        CLAHE.apply(&img, strength: 0.45, preferGPU: true)
        #expect(img[0, 0, 0] == 0 && img[0, 0, 1] == 0 && img[0, 0, 2] == 0)
        #expect(img[h - 1, w - 1, 0] == 65535 && img[h - 1, w - 1, 1] == 65535 && img[h - 1, w - 1, 2] == 65535)

        var maxSpread = 0
        for y in 0..<h {
            for x in 0..<w {
                let r = Int(img[y, x, 0])
                let g = Int(img[y, x, 1])
                let b = Int(img[y, x, 2])
                let spread = max(r, max(g, b)) - min(r, min(g, b))
                if spread > maxSpread { maxSpread = spread }
            }
        }
        #expect(maxSpread <= 1, "Neutral gray developed color cast: maxSpread=\(maxSpread)")
    }

    @Test("CLAHE increases local contrast monotonically with strength while preserving global hue")
    func enhancesLocalContrastWithoutHueShift() {
        let w = 192, h = 128
        var img = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let wave = 0.04 * sinf(Float(x) * 0.25) * cosf(Float(y) * 0.25)
                let r = min(max(0.56 + wave, 0.0), 1.0)
                let g = min(max(0.46 + wave, 0.0), 1.0)
                let b = min(max(0.36 + wave, 0.0), 1.0)
                img[y, x, 0] = UInt16((r * 65535.0).rounded())
                img[y, x, 1] = UInt16((g * 65535.0).rounded())
                img[y, x, 2] = UInt16((b * 65535.0).rounded())
            }
        }

        func lumaStd(_ a: ImageU16) -> Double {
            var sum = 0.0, sumSq = 0.0
            let n = a.rows * a.cols
            for i in 0..<n {
                let y = 0.2126 * Double(a.data[3 * i]) + 0.7152 * Double(a.data[3 * i + 1]) + 0.0722 * Double(a.data[3 * i + 2])
                sum += y
                sumSq += y * y
            }
            let m = sum / Double(n)
            return sqrt(max(0.0, sumSq / Double(n) - m * m))
        }

        let beforeStd = lumaStd(img)
        var mild = img
        var strong = img
        CLAHE.apply(&mild, strength: 0.20, preferGPU: true)
        CLAHE.apply(&strong, strength: 0.60, preferGPU: true)
        let mildStd = lumaStd(mild)
        let strongStd = lumaStd(strong)
        #expect(mildStd > beforeStd * 1.04, "Expected mild CLAHE to boost local contrast: before=\(beforeStd), mild=\(mildStd)")
        #expect(strongStd > mildStd * 1.20, "Expected stronger CLAHE to boost contrast further: mild=\(mildStd), strong=\(strongStd)")

        for i in 0..<(w * h) {
            #expect(strong.data[3 * i] > strong.data[3 * i + 1])
            #expect(strong.data[3 * i + 1] > strong.data[3 * i + 2])
        }
    }

    @Test("Adjust Codable backward compatibility decodes missing clahe as 0 and clamps cleaned")
    func adjustCodableAndClamping() throws {
        let legacyJSON = Data(#"{"red":10,"brightness":20,"sharpness":67}"#.utf8)
        let decoded = try JSONDecoder().decode(Adjust.self, from: legacyJSON)
        #expect(decoded.clahe == 0)
        #expect(decoded.claheStrength == 0.0)

        let over = Adjust(clahe: 180).cleaned
        #expect(over?.clahe == 100)
        #expect(over?.claheStrength == 1.0)

        let under = Adjust(clahe: -15).cleaned
        #expect(under == nil)
    }
}
