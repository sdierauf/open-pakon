import Foundation
import CoreGraphics
import ImageIO
import Synchronization
import Testing
import PakonFoundation
import PakonScan
import PakonTestFixtures
@testable import PakonImage
@testable import PakonImageDecode
import PakonImageMetal
import PakonImageColour
import PakonImageClean
import PakonImageLive
@testable import PakonProto
@testable import PakonSidecar

@Suite("Imaging Pipeline")
struct ImageTests {
    private func repoRoot() -> URL { TestFixtures.repoRoot }

    @Test func statsPercentileAndMedian() {
        var a: [Float] = [3, 1, 2]
        #expect(Stats.median(&a) == 2)
        var b: [Float] = [4, 1, 2, 3]
        #expect(Stats.median(&b) == 2.5)
        var c: [Float] = [1, 2, 3, 4, 5]
        #expect(Stats.percentile(&c, 50.0) == 3.0)
        var d: [Float] = [0, 10]
        #expect(Stats.percentile(&d, 25.0) == 2.5)
        var e: [Float] = [0, 10]
        #expect(Stats.percentile(&e, 75.0) == 7.5)
    }

    @Test func npyRoundTripAndRowSlice() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-npy-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var img = ImageU16(rows: 6, cols: 4, channels: 3)
        for y in 0..<6 {
            for x in 0..<4 {
                for c in 0..<3 { img[y, x, c] = UInt16(y * 100 + x * 10 + c) }
            }
        }
        let u = dir.appendingPathComponent("rib.npy")
        try Npy.writeImageU16(u, img)
        let full = try Npy.readImageU16(u)
        #expect(full == img)
        let sub = try Npy.readImageU16Rows(u, rows: 2..<5)
        #expect(sub.rows == 3 && sub.cols == 4)
        #expect(sub[0, 1, 2] == 212)
        #expect(sub[2, 3, 1] == 431)
    }

    private func make6000Stream(rows: Int, marker: Int, is4ch: Bool) -> [UInt16] {
        var raw = [UInt16](repeating: 0, count: rows * 6000)
        for r in 0..<rows {
            let rowOff = (r % 17) * 40
            for i in 0..<6000 {
                var val: Int
                if !is4ch {
                    let px = i / 3, c = i % 3
                    let base = c == 0 ? 28000 : (c == 1 ? 18000 : 8000)
                    val = min(max(base + rowOff + px * 5, 0), 65534)
                } else if i < 4500 {
                    let px = i / 3, c = i % 3
                    let base = c == 0 ? 28000 : (c == 1 ? 18000 : 8000)
                    val = min(max(base + rowOff + px * 6, 0), 65534)
                } else {
                    let px = i - 4500
                    val = min(max(22000 + rowOff / 2 + px * 4, 0), 65534)
                }
                var w = UInt16(val) & ~1
                if i == 0 { w |= 1 }
                let dst = (i + marker) % 6000
                raw[r * 6000 + dst] = w
            }
        }
        return raw
    }

    @Test func decode6000WordCollisionAndSlipRecovery() {
        for m in [0, 137] {
            let rgb80 = make6000Stream(rows: 80, marker: m, is4ch: false)
            let ir80 = make6000Stream(rows: 80, marker: m, is4ch: true)
            let lRgb = rgb80.withUnsafeBufferPointer { Decode.detectRowLayout($0) }
            let lIr = ir80.withUnsafeBufferPointer { Decode.detectRowLayout($0) }
            #expect(lRgb == RowLayout(rowSamples: 6000, irLane: false))
            #expect(lIr == RowLayout(rowSamples: 6000, irLane: true))
        }

        // Slip recovery
        let words = 32
        let rowBytes = words * 2
        var raw = Data()
        var expected: [Int] = []
        func appendWords(_ w: [UInt16]) {
            for v in w {
                raw.append(UInt8(v & 0xFF))
                raw.append(UInt8(v >> 8))
            }
        }
        for _ in 0..<5 {
            expected.append(raw.count)
            var r = [UInt16](repeating: 0xFB2C, count: words)
            r[0] = 0xFB2D
            appendWords(r)
        }
        raw.append(0x2C) // +1 odd slip
        for _ in 0..<6 {
            expected.append(raw.count)
            var r = [UInt16](repeating: 0xFB2C, count: words)
            r[0] = 0xFB2D
            appendWords(r)
        }
        raw.removeLast(3) // -3 odd slip
        for _ in 0..<6 {
            expected.append(raw.count)
            var r = [UInt16](repeating: 0xFB2C, count: words)
            r[0] = 0xFB2D
            r[1] = 0xFA2C
            appendWords(r)
        }
        let ro = raw.withUnsafeBytes { Decode.buildRowOffsets(rawBytes: $0, rowBytes: rowBytes, initialMarkerCol: 0) }
        #expect(ro.resyncs == 2)
        #expect(ro.glitches == 0)
        #expect(ro.offsets == expected)
    }

    @Test func flatFieldAndMetalParity() throws {
        let ffJson = FlatJson(
            line_px: 16,
            px0: 0,
            black_px: 0,
            dark: [[Double]](repeating: [Double](repeating: 500.0, count: 16), count: 3),
            bright: [[Double]](repeating: [Double](repeating: 32500.0, count: 16), count: 4)
        )
        let flat = try Flat.loadFlatField(ffJson, width: 16)
        var cpuImg = ImageU16.filled(rows: 8, cols: 16, channels: 3, value: 16500)
        var gpuImg = cpuImg
        Flat.applyFlatField(&cpuImg, flat: flat)
        if let metal = MetalEngine.shared {
            let ok = metal.applyFlatField(&gpuImg, flat: flat)
            #expect(ok)
            #expect(cpuImg == gpuImg)
        }
        #expect(cpuImg[0, 0, 0] > UInt16(rawBlack))
    }

    @Test func stripsFramingAndRowMap() {
        let (gate, base, pic): (UInt16, UInt16, UInt16) = (60000, 40000, 15000)
        var rowsData: [UInt16] = []
        var strips: [StripInfo] = []
        var pics: [Int] = []
        for sIdx in 0..<2 {
            let start = rowsData.count
            rowsData.append(contentsOf: [UInt16](repeating: gate, count: 200))
            rowsData.append(contentsOf: [UInt16](repeating: base, count: 100))
            for k in 0..<2 {
                pics.append(rowsData.count)
                rowsData.append(contentsOf: [UInt16](repeating: pic, count: 1500))
                rowsData.append(contentsOf: [UInt16](repeating: base, count: k == 0 ? 103 : 100))
            }
            rowsData.append(contentsOf: [UInt16](repeating: gate, count: 150))
            strips.append(StripInfo(start: start, end: rowsData.count, fed: sIdx + 1))
        }
        var img = ImageU16(rows: rowsData.count, cols: 1000, channels: 3)
        for y in 0..<rowsData.count {
            let val = rowsData[y]
            for x in 0..<1000 {
                let off = (y * 1000 + x) * 3
                img.data[off] = val; img.data[off + 1] = val; img.data[off + 2] = val
            }
        }
        let (starts, len, _) = Strips.frameStrips(rgb: img, strips: strips, positive: false, format: .full)
        #expect(len == 1500)
        #expect(starts.count == 4)
        for (s, p) in zip(starts, pics) {
            #expect(abs(s - p) <= 8)
        }

        let plan = Strips.plan([
            FedStrip(rows: 0..<20683, film: 7715, dx: []),
            FedStrip(rows: 20683..<33824, film: 20883, dx: []),
        ], rows: 33808)!
        #expect(plan.repacked)
        #expect(plan.ranges == [7515..<20683, 20683..<33808])
        #expect(plan.moved?.map(9300) == 9300 - 7515)
        #expect(plan.moved?.map(100) == 0)
    }

    @Test func colourContrastPivotAndIccRoundTrip() throws {
        var flatMat: Matrix3x10 = [[Float]](repeating: [Float](repeating: 0, count: 10), count: 3)
        for c in 0..<3 { flatMat[c][9] = 1000.0 + 100.0 * Float(c) }
        let bal = Balance(gain: [1, 1, 1], offset: [550, 450, 350])
        for slider: Int32 in [-1000, -500, 500, 1000] {
            let slope = Adjust(contrast: slider).contrastSlope
            let o = Colour.rpdAfter(
                (1000, 1100, 1200),
                contrast: slope,
                bal: bal,
                fall: (0, 4095),
                tone: nil,
                off: nil
            )
            #expect(abs(o.0 - Colour.contrastPivot) < 1e-3)
            #expect(abs(o.1 - Colour.contrastPivot) < 1e-3)
            #expect(abs(o.2 - Colour.contrastPivot) < 1e-3)
        }

        for r: Float in [0.0, 0.3, 0.8] {
            for g: Float in [0.1, 0.5, 1.0] {
                let rt = ICC.labToSrgb(ICC.srgbToLab((r, g, 0.4)))
                #expect(abs(rt.0 - r) < 2e-4)
                #expect(abs(rt.1 - g) < 2e-4)
                #expect(abs(rt.2 - 0.4) < 2e-4)
            }
        }
    }

    @Test func anselStagesAndNra() throws {
        // Ast
        let idLut: [Int16] = (0..<4096).map { Int16($0) }
        let g = Ast.defaultConfig.gains(lut: idLut)
        #expect(g[2000] == 16384)
        let ao = Ast.apply((1000, 1200, 1400), lut: idLut, gains: g)
        #expect(ao == (1000, 1200, 1400))

        // Citras
        let flat = [Int16](repeating: 1600, count: 64 * 40)
        let halfLut: [Int16] = (0..<4096).map { Int16($0 / 2 + 300) }
        let cd = Citras.defaultConfig.delta(neutral: flat, width: 64, height: 40, lut: halfLut)
        #expect(cd.allSatisfy { $0 == 1100 - 1600 })

        // Pfd
        let nPlane = Pfd.Plane(w: 48, h: 48, d: [Int16](repeating: 1800, count: 48 * 48))
        let ped = Pfd.defaultConfig.pedestal(nPlane)
        #expect(ped.d.allSatisfy { abs(Int($0) - 1800) <= 1 })

        // Nra load from tracked repo fixture
        _ = try TestFixtures.oemNoiseTable()
        let ansel = TestFixtures.repoRoot.appendingPathComponent("oem/ansel")
        let nra = try Nra.load(anselDir: ansel)
        #expect(nra.sigmaAt(0, 2000) == 20)
        #expect(nra.sigmaAt(1, 2000) == 17)
        #expect(nra.sigmaAt(2, 2000) == 23)
        #expect(nra.sigmaAt(0, 0) == 0)
    }

    @Test func psi24AndEbpAndMetal() throws {
        let w = 64, h = 64
        var rpd = [Float](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 3
                let t = Float(x) / Float(w - 1)
                rpd[p] = 700 + 2200 * t
                rpd[p + 1] = 650 + 2100 * t
                rpd[p + 2] = 600 + 2000 * t
            }
        }
        let (a, ga) = PSI24.render(rpd: rpd, width: w, height: h, gamma: .auto(cap: PSI24.gammaCap))
        let (b, gb) = PSI24.renderHq(rpd: rpd, width: w, height: h, gamma: .auto(cap: PSI24.gammaCap))
        #expect(abs(ga - gb) < 1e-9)
        #expect(a.rows == h && b.rows == h)

        var q = PSI24.preEbp(rpd: rpd, width: w, height: h)
        let params = EBP.hqParamsFast(&q, gamma: .auto(cap: PSI24.gammaCap))
        var fCpu = EbpFPlanes(w: w, h: h)
        for i in 0..<(w * h) {
            fCpu.p[0][i] = 100; fCpu.p[1][i] = 120; fCpu.p[2][i] = 140
        }
        var fGpu = fCpu
        // Check Metal EBP Gain+Gamma kernel matches CPU
        if let metal = MetalEngine.shared {
            #expect(metal.applyEbpGainGamma(f: &fGpu, params: params, lossModel: true))
            var fCpuSingle = fCpu
            EBP.hqApply(&fCpuSingle, params: params, opts: HqOptions(lossModel: true, noiseFilter: false))
            var maxDiff: Float = 0
            for c in 0..<3 {
                for i in 0..<(w * h) {
                    maxDiff = max(maxDiff, abs(fGpu.p[c][i] - fCpuSingle.p[c][i]))
                }
            }
            #expect(fGpu.p[0].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 255 })
            #expect(maxDiff < 1.5, "Metal applyEbpGainGamma vs CPU maxDiff=\(maxDiff)")
        }

        // Compare Metal renderOemSimple vs CPU renderOem
        let rpdTable = try Table3D.fromU8(n: 52, bytes: PakonImageResources.loadData("rpd.srgb52.u8"))
        var raw = ImageU16(rows: 32, cols: 32, channels: 3)
        for i in 0..<(32 * 32 * 3) { raw.data[i] = UInt16(10000 + (i * 37) % 30000) }
        let m = Colour.psi24NegMatrixDefault()
        let bal = Balance(gain: [1.0, 1.05, 0.95], offset: [50, -30, 10])
        let adj = Adjust(red: 25, contrast: 50)
        let cpuOem = Colour.renderOem(rgb: raw, matrix: m, lut: Colour.cachedC41Lut, table: rpdTable, bal: bal, adj: adj, grey: false)
        if let metal = MetalEngine.shared,
           let gpuOem = metal.renderOemSimple(rgb: raw, matrix: m, c41Lut: Colour.cachedC41Lut, table: rpdTable, bal: bal, adj: adj, grey: false) {
            var maxDiff = 0
            for (cv, gv) in zip(cpuOem.data, gpuOem.data) {
                maxDiff = max(maxDiff, abs(Int(cv) - Int(gv)))
            }
            #expect(maxDiff <= 4, "Metal renderOemSimple maxDiff=\(maxDiff)")
        }
    }

    @Test func iceCpuAndGpuParity() {
        #expect([2000, 1500, 1000].map(ICE.pakonDpi) == [2117, 1587, 1058])
        let (h, w) = (40, 40)
        var rgb = ImageF32(rows: h, cols: w, channels: 3)
        var ir = PlaneF32(rows: h, cols: w)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 3
                rgb.data[p] = 28000; rgb.data[p + 1] = 22000; rgb.data[p + 2] = 16000
                ir[y, x] = (y == 20 && x == 20) ? 2000 : 45000
            }
        }
        let colNoise = [Float](repeating: 1.0, count: w)
        let (cImg, cMask) = ICE.cleanCPU(rgb: rgb, ir: ir, dpi: 2117, metering: ICE.pakonMetering, colNoise: colNoise)
        #expect(cMask[20 * w + 20])
        if let metal = MetalEngine.shared,
           let (gImg, gMask) = metal.cleanICE(rgb: rgb, ir: ir, dpi: 2117, metering: ICE.pakonMetering, colNoise: colNoise) {
            #expect(gMask == cMask)
            var maxDiff: Float = 0
            for (cv, gv) in zip(cImg.data, gImg.data) {
                maxDiff = max(maxDiff, abs(cv - gv))
            }
            #expect(maxDiff < 5.0, "ICE GPU/CPU diff \(maxDiff)")
        }
    }

    @Test func allOutputFormatsAndPlanarDecode() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-out-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }

        let film = FilmInfo(name: "Portra 400", iso: 400, product: 1, generation: 2)
        var rgb16 = ImageU16(rows: 16, cols: 24, channels: 3)
        for i in 0..<(16 * 24 * 3) { rgb16.data[i] = UInt16(12000 + (i * 19) % 30000) }

        let tifURL = dir.appendingPathComponent("frame_01.tif")
        try Output.writeTiff16(url: tifURL, pic: .rgb(rgb16), film: film)
        let readBack = try Output.readTiff16RGB(url: tifURL)
        #expect(readBack == rgb16)

        let rawTiffURL = dir.appendingPathComponent("raw_01.tif")
        try Output.writeTiff16Raw(url: rawTiffURL, pic: .rgb(rgb16), film: film)
        #expect(FileManager.default.fileExists(atPath: rawTiffURL.path))

        let nlpURL = dir.appendingPathComponent("nlp_01.tif")
        try Output.writeNlpTiff16(url: nlpURL, raw: rgb16, negmat: Colour.psi24NegMatrixDefault(), base: [30000, 20000, 15000], film: film)
        let nlpBack = try Output.readTiff16RGB(url: nlpURL)
        #expect(nlpBack.rows == 16 && nlpBack.cols == 24)

        let dngURL = dir.appendingPathComponent("raw_01.dng")
        try Output.writeLinearDng(url: dngURL, raw: rgb16, base: [30000, 20000, 15000], c41: true, redScale: 1.0, film: film)
        #expect((try Data(contentsOf: dngURL)).count > 1000)

        let dcpURL = dir.appendingPathComponent("Pakon.dcp")
        try Output.writePakonF135Dcp(url: dcpURL)
        let dcpBytes = try Data(contentsOf: dcpURL)
        #expect(dcpBytes[0] == 0x49 && dcpBytes[1] == 0x49 && dcpBytes[2] == 0x52 && dcpBytes[3] == 0x43) // "IIRC" LE CR=0x4352

        let planarURL = dir.appendingPathComponent("frame_01.raw")
        try Output.writePlanarRaw(url: planarURL, rgb: rgb16)
        #expect(PlanarFolder.isPlanar(planarURL))
        let planarDecoded = try PlanarFolder.decodePlanar(planarURL)
        #expect(planarDecoded.rows == 16 && planarDecoded.cols == 24)

        let jpgURL = dir.appendingPathComponent("frame_01.jpg")
        let u8 = Output.toU8(.rgb(rgb16))
        try Output.writeJpeg(url: jpgURL, img: u8, quality: 92, film: film)
        let jpgData = try Data(contentsOf: jpgURL)
        #expect(jpgData.prefix(2) == Data([0xFF, 0xD8]))

        let csURL = dir.appendingPathComponent("contact_sheet.jpg")
        let wroteCs = try Output.writeContactSheet(url: csURL, frames: [(1, jpgURL, 0), (2, jpgURL, 90)])
        #expect(wroteCs)
        #expect(FileManager.default.fileExists(atPath: csURL.path))
    }

    @Test func rollEngineEndToEndOnSyntheticRoll() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-e2e-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Build a synthetic Base 4 (3000 samples/row) raw: 1700 rows -> 1 frame (1500 rows + gap)
        let lw = 3000, rows = 1700
        var samples = [UInt16](repeating: 0, count: lw * rows)
        for y in 0..<rows {
            let isFrame = y >= 100 && y < 1600
            for px in 0..<1000 {
                let off = y * lw + 3 * px
                let r: UInt16 = isFrame ? 14000 : 38000
                let g: UInt16 = isFrame ? 10000 : 28000
                let b: UInt16 = isFrame ? 7000 : 18000
                samples[off] = (px == 0) ? (r | 1) : (r & ~1)
                samples[off + 1] = g & ~1
                samples[off + 2] = b & ~1
            }
        }
        let rawURL = dir.appendingPathComponent("roll.raw")
        let rawData = samples.withUnsafeBytes { Data($0) }
        try rawData.write(to: rawURL)

        let env = RollEnv(repoRoot: repoRoot(), tempDir: dir.appendingPathComponent("tmp"), rowLayout: RowLayout(rowSamples: 3000, irLane: false), noFlat: true)
        let meta = try RollEngine.prescan(env: env, rawURL: rawURL, film: .c41, format: .full)
        #expect(meta.cols == 1000)
        #expect(FileManager.default.fileExists(atPath: meta.ribbon.path))
        #expect(FileManager.default.fileExists(atPath: meta.preview.path))

        let crops = meta.boxes.isEmpty
            ? [FrameCrop(r0: 50, c0: 0, r1: 1550, c1: 1000)]
            : meta.boxes.map { FrameCrop(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) }

        let req = ExportRequest(
            ribbonURL: meta.ribbon,
            outDir: dir.appendingPathComponent("out"),
            film: .c41,
            engine: .psi24,
            frames: crops,
            dmin: meta.dmin,
            formats: [.jpeg, .tiff, .raw, .nlp, .rawTiff, .planar, .contact],
            useICE: false,
            rawURL: rawURL
        )

        let prev = try RollEngine.previewer(env: env, req: req, meta: meta)
        let jpgPrev = try prev.frameJpeg(index: 0, size: "small", crop: crops[0])
        #expect(jpgPrev.prefix(2) == Data([0xFF, 0xD8]))

        let exported = try RollEngine.exportFrames(env: env, req: req)
        #expect(exported.count == crops.count)
        #expect(FileManager.default.fileExists(atPath: exported[0].jpegURL!.path))
        #expect(FileManager.default.fileExists(atPath: exported[0].tiffURL!.path))
        #expect(FileManager.default.fileExists(atPath: exported[0].rawURL!.path))
        #expect(FileManager.default.fileExists(atPath: exported[0].nlpURL!.path))
        #expect(FileManager.default.fileExists(atPath: exported[0].rawTiffURL!.path))
        #expect(FileManager.default.fileExists(atPath: exported[0].planarURL!.path))
        #expect(FileManager.default.fileExists(atPath: req.outDir.appendingPathComponent("contact_sheet.jpg").path))
    }

    @Test func shrinkCropBlockAveragesMappedNpy() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-shrink-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var img = ImageU16(rows: 120, cols: 80, channels: 3)
        for y in 0..<120 {
            for x in 0..<80 {
                img[y, x, 0] = UInt16((y / 4) * 1000)
                img[y, x, 1] = UInt16((x / 4) * 1500)
                img[y, x, 2] = 40000
            }
        }
        let url = dir.appendingPathComponent("rib.npy")
        try Npy.writeImageU16(url, img)
        let mapped = try Npy.mapRead(url)

        // Crop 80x80 shrunk to maxPx 20 -> factor = 4 -> 20x20
        let shrunk = try mapped.shrinkCropU16(r0: 20, c0: 0, r1: 100, c1: 80, maxPx: 20)
        #expect(shrunk.rows == 20)
        #expect(shrunk.cols == 20)
        #expect(shrunk[0, 0, 0] == 5000) // row 20..23 -> y/4 == 5
        #expect(shrunk[0, 10, 1] == 15000) // col 40..43 -> x/4 == 10
        #expect(shrunk[10, 10, 2] == 40000)
    }

    @Test func nativeSceneBalanceHandlesShiftedEmulsionAndSnowRoll() {
        let matrix = Colour.psi24NegMatrixDefault()
        let lut = Colour.cachedC41Lut

        // Helper: create a synthetic negative crop with given raw RGB (low raw = bright scene)
        func makeFrame(dark: (UInt16, UInt16, UInt16), mid: (UInt16, UInt16, UInt16), bright: (UInt16, UInt16, UInt16), brightFrac: Double) -> ImageU16 {
            var im = ImageU16(rows: 64, cols: 96, channels: 3)
            let total = 64 * 96
            let brightCut = Int(Double(total) * (1.0 - brightFrac))
            let darkCut = total / 6
            for i in 0..<total {
                let y = i / 96, x = i % 96
                let px: (UInt16, UInt16, UInt16)
                if i < darkCut {
                    px = dark
                } else if i >= brightCut {
                    px = bright
                } else {
                    px = mid
                }
                im[y, x, 0] = px.0
                im[y, x, 1] = px.1
                im[y, x, 2] = px.2
            }
            return im
        }

        // Emulate real C-41 roll with red shifted lower & blue higher in RPD (snow-heavy roll + dark indoor frame)
        let darkPx: (UInt16, UInt16, UInt16) = (32000, 27000, 35000)
        let snowPx: (UInt16, UInt16, UInt16) = (1600, 1100, 1200)
        let midSnow: (UInt16, UInt16, UInt16) = (3500, 2400, 2500)
        let indoorMid: (UInt16, UInt16, UInt16) = (11000, 11500, 13000)

        var crops: [ImageU16] = [
            makeFrame(dark: darkPx, mid: indoorMid, bright: snowPx, brightFrac: 0.15)
        ]
        for _ in 0..<8 {
            crops.append(makeFrame(dark: darkPx, mid: midSnow, bright: snowPx, brightFrac: 0.55))
        }

        let sb = BalanceEngine.nativeSceneBalance(crops: crops, matrix: matrix, lut: lut, premium: true)
        guard let scp = sb.scpLuts, let shifts = sb.shifts, let tones = sb.tones else {
            Issue.record("expected scpLuts, shifts, tones")
            return
        }
        #expect(scp.count == 3)
        #expect(shifts.count == crops.count)
        #expect(tones.count == crops.count)

        // Zero-pivot SCP LUT starts at 0 and lifts weaker Red relative to stronger Blue
        #expect(scp[0][0] == 0 && scp[1][0] == 0 && scp[2][0] == 0)
        #expect(scp[0][2000] > scp[2][2000])

        // Verify bright snow highlight lands clean and unclipped (< 2180 RPD) and near neutral
        let snowRpd = Colour.rpd((Float(snowPx.0), Float(snowPx.1), Float(snowPx.2)), matrix, lut)
        let s1 = shifts[1]
        let outSnow = [
            Float(scp[0][Int(snowRpd.0)]) + s1[0],
            Float(scp[1][Int(snowRpd.1)]) + s1[1],
            Float(scp[2][Int(snowRpd.2)]) + s1[2],
        ]
        #expect(outSnow.allSatisfy { $0 < 2180 && $0 > 1650 })
        #expect(abs(outSnow[0] - outSnow[1]) < 140)
        #expect(abs(outSnow[2] - outSnow[1]) < 140)

        // Verify indoor frame highlight window does not blow out past 2180 RPD
        let s0 = shifts[0]
        let outWin = [
            Float(scp[0][Int(snowRpd.0)]) + s0[0],
            Float(scp[1][Int(snowRpd.1)]) + s0[1],
            Float(scp[2][Int(snowRpd.2)]) + s0[2],
        ]
        #expect(outWin.allSatisfy { $0 < 2180 })
    }

    @Test func unsharpRawLinearPreservesFlatAndSharpensStepEdge() {
        // Default Off (amount = 0) must be a zero-cost bit-exact identity
        var img = ImageU16(rows: 16, cols: 16, channels: 3)
        for y in 0..<16 {
            for x in 0..<16 {
                let v: UInt16 = x < 8 ? 4000 : 20000
                img[y, x, 0] = v
                img[y, x, 1] = v
                img[y, x, 2] = v
            }
        }
        let off = Colour.unsharpRawLinear(img, amount: 0)
        #expect(off.data == img.data)

        // Low/Med sharpening preserves flat interior regions and increases edge contrast symmetrically in log density
        let sharp = Colour.unsharpRawLinear(img, amount: 1.33)
        #expect(sharp[8, 2, 0] == 4000)
        #expect(sharp[8, 13, 0] == 20000)
        #expect(sharp[8, 7, 0] < 4000)   // dark side of step edge pushed darker (higher density)
        #expect(sharp[8, 8, 0] > 20000)  // bright side of step edge pushed brighter (lower density)
        #expect(sharp.data.allSatisfy { $0 >= 301 })
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["PAKON_BENCH_RIBBON"] != nil)) func optionalRealRollPreviewBenchmark() throws {
        let envMap = ProcessInfo.processInfo.environment
        guard let ribPath = envMap["PAKON_BENCH_RIBBON"],
              let eepromPath = envMap["PAKON_BENCH_EEPROM"],
              let outPath = envMap["PAKON_BENCH_OUT"] else {
            return
        }
        let ribURL = URL(fileURLWithPath: ribPath)
        let eepromURL = URL(fileURLWithPath: eepromPath)
        let outURL = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        let mapped = try Npy.mapRead(ribURL)
        let rows = mapped.shape[0], cols = mapped.shape[1]
        let auto = try RollEngine.autoframe(ribbonURL: ribURL, film: .c41, format: .full, strips: [])
        let crops = auto.boxes.map { FrameCrop(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) }
        let meta = RollMeta(
            ribbon: ribURL,
            irRibbon: nil,
            irNoise: nil,
            ir: false,
            rows: rows,
            cols: cols,
            previewScale: 1,
            previewRows: 1,
            previewCols: 1,
            dmin: [33945, 28271, 37761],
            strips: [],
            boxes: auto.boxes,
            moved: false,
            oem: true,
            oemNote: nil,
            dx: nil,
            engines: [],
            baseK: 1,
            preview: outURL.appendingPathComponent("preview.jpg")
        )
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let env = RollEnv(
            repoRoot: repoRoot,
            tempDir: outURL,
            eepromDir: eepromURL
        )

        for engine in [ColorEngineKind.psi3, .psi3premium, .psi24] {
            let req = ExportRequest(
                ribbonURL: ribURL,
                outDir: outURL,
                film: .c41,
                engine: engine,
                frames: crops,
                dmin: meta.dmin,
                formats: [.jpeg],
                useICE: true,
                baseK: 1
            )
            let t0 = Date()
            let prev = try RollEngine.previewer(env: env, req: req, meta: meta)
            let tPrep = Date().timeIntervalSince(t0)

            let t1 = Date()
            let countOkAtomic = Atomic<Int>(0)
            DispatchQueue.concurrentPerform(iterations: crops.count) { i in
                if (try? prev.frameCGImage(index: i, size: "small", crop: crops[i])) != nil {
                    countOkAtomic.wrappingAdd(1, ordering: .relaxed)
                }
            }
            let countOk = countOkAtomic.load(ordering: .relaxed)
            let tRender = Date().timeIntervalSince(t1)
            print(String(format: "[BENCH] engine=%@ frames=%d/%d prepare=%.3fs renderAll36=%.3fs", engine.rawValue, countOk, crops.count, tPrep, tRender))

            // Save contact sheet of representative frames for visual inspection
            let sampleIndices = [0, 3, 5, 8, 9, 10, 16, 22, 29, 34, 35].filter { $0 < crops.count }
            var tileURLs: [(Int, URL, Int)] = []
            for idx in sampleIndices {
                let data = try prev.frameJpeg(index: idx, size: "small", crop: crops[idx])
                let u = outURL.appendingPathComponent("\(engine.rawValue)_f\(idx + 1).jpg")
                try data.write(to: u)
                tileURLs.append((idx + 1, u, 0))
            }
            let sheetURL = outURL.appendingPathComponent("sheet_\(engine.rawValue).jpg")
            _ = try Output.writeContactSheet(url: sheetURL, frames: tileURLs)
        }
    }

    @Test func blackPointShiftsShadowsAndPreservesBalance() {
        var rgb = ImageU16(rows: 16, cols: 16, channels: 3)
        for y in 0..<16 {
            for x in 0..<16 {
                let off = (y * 16 + x) * 3
                let base = UInt16(12000 + (y * 16 + x) * 150)
                rgb.data[off] = base
                rgb.data[off + 1] = base + 500
                rgb.data[off + 2] = base + 1000
            }
        }
        let orig = rgb
        Output.autoBlackPointWithin(&rgb, inset: 0.0)
        // Shadow pixels must be pulled darker
        #expect(rgb[0, 0, 0] < orig[0, 0, 0])
        // Shared floor preserves channel ordering (R < G < B)
        #expect(rgb[0, 0, 0] < rgb[0, 0, 1])
        #expect(rgb[0, 0, 1] < rgb[0, 0, 2])
    }

    @Test func lockRollColourAndBigCacheInvalidation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Synthetic 2-frame ribbon with distinct colour casts per frame so locking roll colour changes frame output
        let rows = 140, cols = 64
        var rib = ImageU16(rows: rows, cols: cols, channels: 3)
        for y in 0..<rows {
            let isFrame1 = y < 64
            let isFrame2 = y >= 76
            for x in 0..<cols {
                let t = UInt16(x * 120)
                if isFrame1 {
                    rib[y, x, 0] = 16000 + t
                    rib[y, x, 1] = 20000 + t
                    rib[y, x, 2] = 24000 + t
                } else if isFrame2 {
                    rib[y, x, 0] = 28000 + t
                    rib[y, x, 1] = 18000 + t
                    rib[y, x, 2] = 12000 + t
                } else {
                    rib[y, x, 0] = 40000
                    rib[y, x, 1] = 35000
                    rib[y, x, 2] = 30000
                }
            }
        }
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)

        let crops = [
            FrameCrop(r0: 0, c0: 0, r1: 64, c1: cols),
            FrameCrop(r0: 76, c0: 0, r1: 140, c1: cols),
        ]
        let meta = RollMeta(
            ribbon: ribURL,
            rows: rows,
            cols: cols,
            previewRows: rows,
            previewCols: cols,
            dmin: [40000, 35000, 30000],
            boxes: [[0, 0, 64, cols], [76, 0, 140, cols]],
            preview: dir.appendingPathComponent("preview.jpg")
        )
        let env = RollEnv(repoRoot: repoRoot(), tempDir: dir.appendingPathComponent("tmp"), noFlat: true)

        // Test lockRollColour = true export matches previewer with lockRollColour = true
        let reqLocked = ExportRequest(
            ribbonURL: ribURL,
            outDir: dir.appendingPathComponent("out_locked"),
            film: .c41,
            engine: .psi24,
            frames: crops,
            dmin: meta.dmin,
            formats: [.tiff],
            useICE: false,
            lockRollColour: true
        )
        let prev = try RollEngine.previewer(env: env, req: reqLocked, meta: meta)
        let cgLocked1 = try prev.frameCGImage(index: 0, size: "big", crop: crops[0])
        #expect(cgLocked1 != nil)

        // Changing crop must invalidate bigCache and return a different sized CGImage
        let subCrop = FrameCrop(r0: 0, c0: 0, r1: 32, c1: 48)
        let cgSub = try prev.frameCGImage(index: 0, size: "big", crop: subCrop)
        #expect(cgSub != nil)
        #expect(cgSub!.width != cgLocked1!.width || cgSub!.height != cgLocked1!.height)

        // Toggling setColourLock must miss bigCache and succeed without stale cached state
        prev.setColourLock(false)
        let cgUnlocked = try prev.frameCGImage(index: 0, size: "big", crop: crops[0])
        #expect(cgUnlocked != nil)

        let exportedLocked = try RollEngine.exportFrames(env: env, req: reqLocked)
        #expect(exportedLocked.count == 2)

        // Both ordinary full previews and TIFF exports must apply the saved toe.
        var toeRequest = reqLocked
        toeRequest.outDir = dir.appendingPathComponent("out_toe")
        toeRequest.frames[0].adj = Adjust(shadowToe: ShadowToe(floor: 0, ceiling: 200, lift: 10))
        let toePreviewer = try RollEngine.previewer(env: env, req: toeRequest, meta: meta)
        let preview = try toePreviewer.frameImageU8(index: 0, size: "full", crop: toeRequest.frames[0])
        let unadjusted = try toePreviewer.frameImageU8(index: 0, size: "full", crop: crops[0])
        #expect(preview != unadjusted)
        let toeFiles = try RollEngine.exportFrames(env: env, req: toeRequest)
        let tiff = try Output.readTiff16RGB(url: #require(toeFiles.first?.tiffURL))
        #expect(tiff.rows == preview.rows && tiff.cols == preview.cols)
        let largestDifference = zip(tiff.data, preview.data).map {
            abs((Int($0) + 128) / 257 - Int($1))
        }.max() ?? 256
        #expect(largestDifference <= 1)

        // Also verify lockRollColour works through RollRenderer directly
        let cropsImg = [rib.sliceRows(0..<64), rib.sliceRows(76..<140)]
        let rLocked = try RollRenderer(env: env, req: reqLocked, crops: cropsImg, rollFrames: cropsImg)
        let rUnlocked = try RollRenderer(
            env: env,
            req: ExportRequest(
                ribbonURL: ribURL, outDir: dir, film: .c41, engine: .psi24,
                frames: crops, dmin: meta.dmin, useICE: false, lockRollColour: false
            ),
            crops: cropsImg,
            rollFrames: cropsImg
        )
        #expect(rLocked.isColourLocked() == true)
        #expect(rUnlocked.isColourLocked() == false)
        let (picLocked, _) = try rLocked.render(frameIndex: 0, part: cropsImg[0], adj: nil, film: .c41, needU8: false)
        rUnlocked.setColourLock(true)
        let (picAfterToggle, _) = try rUnlocked.render(frameIndex: 0, part: cropsImg[0], adj: nil, film: .c41, needU8: false)
        if case .rgb(let a) = picLocked, case .rgb(let b) = picAfterToggle {
            #expect(a == b)
        } else {
            Issue.record("expected rgb pictures")
        }
    }

    @Test func contactThumbnailNarrowCropDoesNotCrash() {
        var narrow = ImageU8(rows: 2, cols: 2000, channels: 3)
        for x in 0..<2000 {
            narrow.data[3 * x] = 100
            narrow.data[3 * x + 1] = 150
            narrow.data[3 * x + 2] = 200
            let r2 = (2000 + x) * 3
            narrow.data[r2] = 100
            narrow.data[r2 + 1] = 150
            narrow.data[r2 + 2] = 200
        }
        let cg = Output.contactThumbnailCGImage(fromRGB8: narrow, maxPx: 480)
        #expect(cg != nil)
        #expect(cg!.height == 1)
        #expect(cg!.width == 500)

        var narrowGrey = ImageU8(rows: 2, cols: 2000, channels: 1)
        for i in 0..<narrowGrey.data.count { narrowGrey.data[i] = 128 }
        let cgG = Output.contactThumbnailCGImage(fromRGB8: narrowGrey, maxPx: 480)
        #expect(cgG != nil)
        #expect(cgG!.height == 1)
        #expect(cgG!.width == 500)
    }

    @Test func contactSheetHasSingleIccProfileMarker() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-cs-icc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var img = ImageU8(rows: 32, cols: 48, channels: 3)
        for i in 0..<img.data.count { img.data[i] = UInt8((i * 13) % 256) }
        let jpgURL = dir.appendingPathComponent("f1.jpg")
        try Output.writeJpeg(url: jpgURL, img: img, quality: 90, film: nil)

        let csURL = dir.appendingPathComponent("cs.jpg")
        let ok = try Output.writeContactSheet(url: csURL, frames: [(1, jpgURL, 0)])
        #expect(ok)
        let data = try Data(contentsOf: csURL)
        let sig = Data("ICC_PROFILE\0".utf8)
        var count = 0
        var pos = 0
        while pos + 4 <= data.count && data[pos] == 0xFF {
            if pos == 0 && data[1] == 0xD8 { pos = 2; continue }
            let marker = data[pos + 1]
            if marker == 0xDA || marker == 0xD9 { break }
            let segLen = Int(UInt16(data[pos + 2]) << 8 | UInt16(data[pos + 3]))
            if marker == 0xE2 && segLen >= 2 + sig.count && data[(pos + 4)..<(pos + 4 + sig.count)].elementsEqual(sig) {
                count += 1
            }
            pos += 2 + segLen
        }
        #expect(count == 1, "Expected 1 ICC_PROFILE APP2 marker, got \(count)")
    }

    @Test func pfdBlurOnSmall2x2PlaneDoesNotCrash() {
        let small = Pfd.Plane(w: 2, h: 2, d: [100, 200, 300, 400])
        let blurred = Pfd.blur(small, sigma: 3.0)
        #expect(blurred.w == 2 && blurred.h == 2)
        #expect(blurred.d.allSatisfy { $0 >= 100 && $0 <= 400 })
    }

    @Test(.enabled(if: MetalEngine.shared != nil))
    func cleanICEU16AndApplyNraGpuCpuParity() throws {
        let metal = try #require(MetalEngine.shared)

        // cleanICEU16 GPU vs CPU parity
        let (h, w) = (40, 40)
        var raw = ImageU16(rows: h, cols: w, channels: 3)
        var ir = PlaneU16(rows: h, cols: w)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 3
                raw.data[p] = 28300; raw.data[p + 1] = 22300; raw.data[p + 2] = 16300
                ir[y, x] = (y == 20 && x == 20) ? 2000 : 45000
            }
        }
        let irNoise = [Float](repeating: 1.0, count: w)
        let (cpuImg, cpuMask) = ICE.cleanFrame(raw: raw, ir: ir, irNoise: irNoise, dpi: 2117, preferGPU: false, needMask: true)
        let (gpuImg, gpuMask) = ICE.cleanFrame(raw: raw, ir: ir, irNoise: irNoise, dpi: 2117, preferGPU: true, needMask: true)
        #expect(gpuMask == cpuMask)
        var iceMaxDiff = 0
        for (cv, gv) in zip(cpuImg.data, gpuImg.data) {
            iceMaxDiff = max(iceMaxDiff, abs(Int(cv) - Int(gv)))
        }
        #expect(iceMaxDiff <= 5, "cleanICEU16 GPU/CPU maxDiff=\(iceMaxDiff)")

        // needMask = false skips mask allocation
        let (gpuNoMaskImg, gpuNoMask) = ICE.cleanFrame(raw: raw, ir: ir, irNoise: irNoise, dpi: 2117, preferGPU: true, needMask: false)
        #expect(gpuNoMask.isEmpty)
        #expect(gpuNoMaskImg == gpuImg)

        // applyNra GPU vs CPU parity (tracked fixture)
        let noiseURL = try TestFixtures.oemNoiseTable()
        let text = try String(contentsOf: noiseURL, encoding: .utf8)
            var tbl = try Nra.readTable(text)
            Nra.applyNoiseFalloff(&tbl)
            var sigma = [[Int16]](repeating: [Int16](repeating: 0, count: Nra.codes), count: 3)
            for b in 0..<3 {
                for i in 0..<Nra.codes {
                    sigma[b][i] = Int16(roundTiesEven(Double(tbl[b][i])))
                }
            }
            let nra = Nra(table: try Nra.readTable(text), falloff: true, scale: 1.0)
            let nw = 64, nh = 64
            var cpuNra = [UInt16](repeating: 0, count: nw * nh * 3)
            for i in 0..<cpuNra.count {
                cpuNra[i] = UInt16(1500 + (i * 17) % 1000)
            }
            var gpuNra = cpuNra
            nra.apply(&cpuNra, width: nw, height: nh, preferGPU: false)
            let ok = metal.applyNra(&gpuNra, width: nw, height: nh, sigma: sigma)
            #expect(ok)
            var nraMaxDiff = 0
            for (cv, gv) in zip(cpuNra, gpuNra) {
                nraMaxDiff = max(nraMaxDiff, abs(Int(cv) - Int(gv)))
            }
            #expect(nraMaxDiff == 0, "applyNra GPU/CPU maxDiff=\(nraMaxDiff)")
    }

    private func makeTestImageU16(width w: Int, height h: Int) -> ImageU16 {
        var img = ImageU16(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 3
                let bx = (x / 16) * 2400
                let by = (y / 16) * 1800
                let grain = ((x * 7 + y * 13) % 5) * 20
                img.data[p]     = UInt16(10000 + bx + by + grain)
                img.data[p + 1] = UInt16(9000 + bx + by + grain)
                img.data[p + 2] = UInt16(8000 + bx + by + grain)
            }
        }
        return img
    }

    private func makeTestNra() throws -> Nra {
        _ = try TestFixtures.oemNoiseTable()
        return try Nra.load(anselDir: TestFixtures.repoRoot.appendingPathComponent("oem/ansel"))
    }

    @Test(.enabled(if: MetalEngine.shared != nil))
    func metalRenderOemFullParity() throws {
        let metal = try #require(MetalEngine.shared)
        let (w, h) = (128, 128)
        let raw = makeTestImageU16(width: w, height: h)
        let m = Colour.psi24NegMatrixDefault()
        let lut = Colour.cachedC41Lut
        let table = try Table3D.fromU8(n: 52, bytes: PakonImageResources.loadData("rpd.srgb52.u8"))
        let bal = Balance(gain: [1.03, 0.97, 1.04], offset: [45, -25, 20])
        let falloff = Falloff(scale: 400, max: 4095, stops: 1.5)
        let fallField = falloff.field(width: w, height: h)
        let pointTone: [Float] = (0..<4096).map { min(max(Float($0) * 1.06 - 60.0, 0), 4095) }
        let nra = try makeTestNra()
        let adj = Adjust(red: 25, green: -15, blue: 10, brightness: 30, contrast: 80, sharpness: 120)

        for grey in [false, true] {
            let cpuOut = Colour.renderOemScp(
                rgb: raw, matrix: m, lut: lut, table: table,
                bal: bal, falloff: falloff, tone: .point(pointTone),
                nra: nra, adj: adj, grey: grey, preferGPU: false
            )
            let gpuOut = try #require(metal.renderOemFull(
                rgb: raw, matrix: m, lut: lut, table: table,
                bakedScp: nil, bal: bal, fallField: fallField,
                pointTone: pointTone, nraSigma: nra.sigma,
                contrast: adj.contrastSlope, offsets: adj.offsets,
                sharp: adj.sharpAmount, grey: grey
            ))
            var maxDiff = 0
            for (cv, gv) in zip(cpuOut.data, gpuOut.data) {
                maxDiff = max(maxDiff, abs(Int(cv) - Int(gv)))
            }
            #expect(maxDiff <= 4, "renderOemFull(grey=\(grey)) GPU/CPU maxDiff=\(maxDiff)")
        }
    }

    @Test(.enabled(if: MetalEngine.shared != nil))
    func metalHybridDeferToneParity() throws {
        let metal = try #require(MetalEngine.shared)
        let (w, h) = (128, 128)
        let raw = makeTestImageU16(width: w, height: h)
        let m = Colour.psi24NegMatrixDefault()
        let lut = Colour.cachedC41Lut
        let table = try Table3D.fromU8(n: 52, bytes: PakonImageResources.loadData("rpd.srgb52.u8"))
        let bal = Balance(gain: [1.02, 0.99, 1.03], offset: [30, -15, 10])
        let falloff = Falloff(scale: 350, max: 4095, stops: 1.2)
        let fallField = falloff.field(width: w, height: h)
        let pfdToneCurve: [Float] = (0..<4096).map { min(max(Float($0) * 1.04 - 30.0, 0), 4095) }
        let pfdLut = pfdToneCurve.map { Int16(min(max(floor($0 + 0.5), 0), 4095)) }
        let nra = try makeTestNra()
        let adj = Adjust(red: 15, green: -10, blue: 20, brightness: 20, contrast: 70, sharpness: 110)

        let cpuOut = Colour.renderOemScp(
            rgb: raw, matrix: m, lut: lut, table: table,
            bal: bal, falloff: falloff, tone: .pfd(pfdToneCurve),
            nra: nra, adj: adj, grey: false, preferGPU: false
        )

        var rpd = try #require(metal.renderRpdFrontHalf(
            rgb: raw, matrix: m, lut: lut,
            bakedScp: nil, bal: bal, fallField: fallField,
            nraSigma: nra.sigma
        ))
        Pfd.defaultConfig.apply(&rpd, width: w, height: h, lut: pfdLut)
        let gpuOut = try #require(metal.finishRpdUnsharpLut(
            rpd: rpd, width: w, height: h,
            contrast: adj.contrastSlope, offsets: adj.offsets,
            sharp: adj.sharpAmount, grey: false, table: table
        ))

        var maxDiff = 0
        for (cv, gv) in zip(cpuOut.data, gpuOut.data) {
            maxDiff = max(maxDiff, abs(Int(cv) - Int(gv)))
        }
        #expect(maxDiff <= 4, "hybrid deferTone GPU/CPU maxDiff=\(maxDiff)")
    }

    @Test(.enabled(if: MetalEngine.shared != nil))
    func metalRenderSlideParity() throws {
        let metal = try #require(MetalEngine.shared)
        let (w, h) = (128, 128)
        let raw = makeTestImageU16(width: w, height: h)
        _ = try TestFixtures.profile("ColRevLut1.pf")
        let profilesDir = TestFixtures.repoRoot.appendingPathComponent("profiles")
        let sp = try SlidePath.load(posMatrix: Colour.posMatrixDefault(), profilesDir: profilesDir)

        let densityLut: [Float] = (0..<65536).map { Colour.densityExact(Float($0)) }
        let flare: [Float] = [15.0, 10.0, 8.0]

        // 1. adj == nil
        let cpuUnadj = Slide.renderSlide(rgb: raw, slidePath: sp, flare: flare, preferGPU: false)
        let gpuUnadj = try #require(metal.renderSlide(
            rgb: raw, slidePath: sp, densityLut: densityLut, flare: flare, adj: nil, table: sp.romm
        ))
        var maxDiffUnadj = 0
        for (cv, gv) in zip(cpuUnadj.data, gpuUnadj.data) {
            maxDiffUnadj = max(maxDiffUnadj, abs(Int(cv) - Int(gv)))
        }
        #expect(maxDiffUnadj <= 5, "renderSlide(adj=nil) GPU/CPU maxDiff=\(maxDiffUnadj)")

        // 2. adj with contrast + offsets + sharpness
        let adj = Adjust(red: 20, green: -12, blue: 15, brightness: 25, contrast: 80, sharpness: 110)
        let cpuAdj = Slide.renderSlideAdjusted(rgb: raw, slidePath: sp, flare: flare, adj: adj, table: sp.romm, preferGPU: false)
        let gpuAdj = try #require(metal.renderSlide(
            rgb: raw, slidePath: sp, densityLut: densityLut, flare: flare, adj: adj, table: sp.romm
        ))
        var maxDiffAdj = 0
        for (cv, gv) in zip(cpuAdj.data, gpuAdj.data) {
            maxDiffAdj = max(maxDiffAdj, abs(Int(cv) - Int(gv)))
        }
        #expect(maxDiffAdj <= 5, "renderSlide(adj) GPU/CPU maxDiff=\(maxDiffAdj)")
    }

    @Test(.enabled(if: MetalEngine.shared != nil))
    func metalApplyTable3DU16Parity() throws {
        let metal = try #require(MetalEngine.shared)
        let (w, h) = (128, 128)
        let table = try Table3D.fromU8(n: 52, bytes: PakonImageResources.loadData("rpd.srgb52.u8"))
        var cpuImg = makeTestImageU16(width: w, height: h)
        var gpuImg = cpuImg

        ICC.applySrgbTable(&cpuImg, table: table, preferGPU: false)
        #expect(metal.applyTable3DU16(&gpuImg, table: table))

        var maxDiff = 0
        for (cv, gv) in zip(cpuImg.data, gpuImg.data) {
            maxDiff = max(maxDiff, abs(Int(cv) - Int(gv)))
        }
        #expect(maxDiff <= 4, "applyTable3DU16 GPU/CPU maxDiff=\(maxDiff)")
    }

    @Test func rollPreviewerPostNraAndUnorientedCacheParity() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let eepromDir = try TestFixtures.eepromDir("F135plus-16402")

        let rows = 140, cols = 80
        var rib = ImageU16(rows: rows, cols: cols, channels: 3)
        var ir = PlaneU16(rows: rows, cols: cols)
        for y in 0..<rows {
            for x in 0..<cols {
                let isFrame1 = y < 64
                let isFrame2 = y >= 76
                if isFrame1 || isFrame2 {
                    let gx = UInt16((x * 137 + y * 53) % 6000)
                    let baseR: UInt16 = isFrame1 ? 14000 : 18000
                    let baseG: UInt16 = isFrame1 ? 17000 : 15000
                    let baseB: UInt16 = isFrame1 ? 20000 : 13000
                    rib[y, x, 0] = baseR + gx
                    rib[y, x, 1] = baseG + gx
                    rib[y, x, 2] = baseB + gx
                } else {
                    rib[y, x, 0] = 40000
                    rib[y, x, 1] = 35000
                    rib[y, x, 2] = 30000
                }
                ir[y, x] = (y == 20 && x == 20) ? 2000 : 45000
            }
        }
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        let irURL = dir.appendingPathComponent("ir_ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)
        try Npy.writePlaneU16(irURL, ir)

        let crops = [
            FrameCrop(r0: 0, c0: 0, r1: 64, c1: cols),
            FrameCrop(r0: 76, c0: 0, r1: 140, c1: cols),
        ]
        let meta = RollMeta(
            ribbon: ribURL,
            irRibbon: irURL,
            ir: true,
            rows: rows,
            cols: cols,
            previewRows: rows,
            previewCols: cols,
            dmin: [40000, 35000, 30000],
            boxes: [[0, 0, 64, cols], [76, 0, 140, cols]],
            preview: dir.appendingPathComponent("preview.jpg")
        )
        let env = RollEnv(
            repoRoot: repoRoot(),
            tempDir: dir.appendingPathComponent("tmp"),
            eepromDir: eepromDir,
            noFlat: true,
            preferGPU: false
        )
        let req = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: irURL,
            outDir: dir.appendingPathComponent("out"),
            film: .c41,
            engine: .psi3premium,
            frames: crops,
            dmin: meta.dmin,
            formats: [.jpeg],
            useICE: false,
            baseK: 1
        )

        let prev = try RollEngine.previewer(env: env, req: req, meta: meta)
        let renderer = prev.cachedRenderer
        _ = try #require(renderer.oem)

        // 1. Warm postNraCache and unorientedCache
        let baseU8 = try prev.frameImageU8(index: 0, size: "small", crop: crops[0])
        #expect(baseU8.rows == cols && baseU8.cols == 64)

        // 2. Orientation-only edits must hit unorientedCache and match non-cached transform bit-for-bit
        let part0 = rib.sliceRows(0..<64)
        let (_, unorientedRef) = try renderer.render(frameIndex: 0, part: part0, adj: nil, film: .c41)
        for orient in [
            Orient(rotate: 90, flipH: true, flipV: false),
            Orient(rotate: 270, flipH: false, flipV: true),
            Orient(rotate: 180, flipH: true, flipV: true),
        ] {
            var orientedCrop = crops[0]
            orientedCrop.orient = orient
            let cachedOriented = try prev.frameImageU8(index: 0, size: "small", crop: orientedCrop)
            let directOriented = orient.applyU8(unorientedRef, baseK: req.baseK)
            #expect(cachedOriented == directOriented)
        }

        // 3. Slider edit after warming postNraCache must match direct RollRenderer.render bit-for-bit
        var adjCrop = crops[0]
        adjCrop.orient = Orient(rotate: 90, flipH: false, flipV: true)
        adjCrop.adj = Adjust(red: 25, green: -15, blue: 10, brightness: 20, contrast: 80, sharpness: 60)
        let cachedAdjU8 = try prev.frameImageU8(index: 0, size: "small", crop: adjCrop)

        let (_, directUnorientedU8) = try renderer.render(
            frameIndex: 0,
            part: part0,
            adj: adjCrop.adj,
            film: .c41
        )
        let directAdjU8 = adjCrop.orient.applyU8(directUnorientedU8, baseK: req.baseK)
        #expect(cachedAdjU8 == directAdjU8)

        // 4. Loupe helper and on-demand ICE preview path
        let loupeU8 = try prev.renderFullResForLoupe(index: 0, crop: adjCrop, icePreview: false)
        #expect(loupeU8 == directAdjU8)
        let iceU8 = try prev.frameImageU8(index: 0, size: "big", crop: adjCrop, icePreview: true)
        #expect(iceU8.rows == directAdjU8.rows && iceU8.cols == directAdjU8.cols)
        let loupeIceU8 = try prev.renderFullResForLoupe(index: 0, crop: adjCrop, icePreview: true)
        #expect(loupeIceU8 == iceU8)

        // 5. Reusing cachedRenderer in exportFrames skips re-balancing and produces valid output
        let exported = try RollEngine.exportFrames(env: env, req: req, existingRenderer: renderer)
        #expect(exported.count == 2)
        #expect(FileManager.default.fileExists(atPath: exported[0].jpegURL!.path))
    }

    @Test func slideMeasureFlareAndComputeSlideFlare() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-flare-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Synthetic slide ribbon: bright frames at top & bottom, dark inter-frame gap slightly above rawBlack + floor
        let rows = 360, cols = 64
        var rib = ImageU16(rows: rows, cols: cols, channels: 3)
        for y in 0..<rows {
            let isGap = (y >= 120 && y < 220)
            for x in 0..<cols {
                if isGap {
                    rib[y, x, 0] = 360
                    rib[y, x, 1] = 350
                    rib[y, x, 2] = 340
                } else {
                    rib[y, x, 0] = 20000
                    rib[y, x, 1] = 22000
                    rib[y, x, 2] = 24000
                }
            }
        }

        let flare = Slide.measureSlideFlare(rgb: rib)
        #expect(flare.count == 3)
        #expect(flare[0] > 0 && flare[1] > 0 && flare[2] > 0)
        #expect(flare[0] > flare[1] && flare[1] > flare[2])

        let ribURL = dir.appendingPathComponent("slide_ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)
        let mapped = try Npy.mapRead(ribURL)
        let computed = try #require(RollRenderer.computeSlideFlare(mapped: mapped))
        #expect(computed == flare)

        let env = RollEnv(repoRoot: repoRoot(), tempDir: dir.appendingPathComponent("tmp"), noFlat: true)
        let req = ExportRequest(
            ribbonURL: ribURL,
            outDir: dir.appendingPathComponent("out"),
            film: .slide,
            engine: .psi3,
            frames: [FrameCrop(r0: 0, c0: 0, r1: 120, c1: cols), FrameCrop(r0: 220, c0: 0, r1: 360, c1: cols)],
            useICE: false
        )
        let renderer = try RollRenderer(
            env: env,
            req: req,
            crops: [rib.sliceRows(0..<120), rib.sliceRows(220..<360)],
            rollFrames: nil,
            slideFlare: computed
        )
        #expect(renderer.flare == flare)
    }

    @Test func downsampleBoxAvgExact2x2() throws {
        var img = ImageU16(rows: 2, cols: 2, channels: 3)
        img[0, 0, 0] = 100; img[0, 0, 1] = 10; img[0, 0, 2] = 1000
        img[0, 1, 0] = 200; img[0, 1, 1] = 20; img[0, 1, 2] = 2000
        img[1, 0, 0] = 300; img[1, 0, 1] = 30; img[1, 0, 2] = 3000
        img[1, 1, 0] = 400; img[1, 1, 1] = 40; img[1, 1, 2] = 4000

        let out = RollEngine.downsampleBoxAvg(img, step: 2)
        #expect(out.rows == 1 && out.cols == 1 && out.channels == 3)
        #expect(out[0, 0, 0] == 250)
        #expect(out[0, 0, 1] == 25)
        #expect(out[0, 0, 2] == 2500)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-boxavg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let npyURL = dir.appendingPathComponent("img.npy")
        try Npy.writeImageU16(npyURL, img)
        let mapped = try Npy.mapRead(npyURL)
        let mappedOut = try RollEngine.downsampleBoxAvg(mapped: mapped, step: 2)
        #expect(mappedOut == out)
    }

    @Test func previewStripScaleTargetsHighResolutionWithinJpegLimits() {
        // Base 16 rolls (cols = 2000) get step = 2 (1000 px strip height) up to 128,000 rows.
        #expect(RollEngine.previewStripScale(rows: 16_000, cols: 2000) == 2)
        #expect(RollEngine.previewStripScale(rows: 125_000, cols: 2000) == 2)
        #expect(RollEngine.previewStripScale(rows: 128_000, cols: 2000) == 2)
        // Past 128,000 rows, ceiling division steps up to 3 so rotated width stays <= 64,000 px.
        #expect(RollEngine.previewStripScale(rows: 128_001, cols: 2000) == 3)
        #expect(RollEngine.previewStripScale(rows: 135_000, cols: 2000) == 3)
        // 1500-col IR rolls and 1001..1999-col planar rolls use ceiling division on cols -> step = 2.
        #expect(RollEngine.previewStripScale(rows: 60_000, cols: 1500) == 2)
        #expect(RollEngine.previewStripScale(rows: 95_569, cols: 1500) == 2)
        #expect(RollEngine.previewStripScale(rows: 60_000, cols: 1999) == 2)
        // Base 8 and Base 4 rolls render at 1:1 native sensor resolution.
        #expect(RollEngine.previewStripScale(rows: 62_000, cols: 1000) == 1)
        #expect(RollEngine.previewStripScale(rows: 31_000, cols: 500) == 1)
        // Extreme length always stays strictly within JPEG's 65,535 px limit and <= 1000 px short axis.
        let extremeStep = RollEngine.previewStripScale(rows: 500_000, cols: 2000)
        #expect(500_000 / extremeStep <= RollEngine.previewStripMaxLongAxis)
        #expect(500_000 / extremeStep < 65_535)
        #expect(2000 / extremeStep <= RollEngine.previewStripTargetHeight)
        // Degenerate dimensions return 1 safely.
        #expect(RollEngine.previewStripScale(rows: 0, cols: 2000) == 1)
        #expect(RollEngine.previewStripScale(rows: 100, cols: 0) == 1)
    }

    @Test func renderPreviewStripRowsInChunksMatchesSinglePass() {
        let rows = 37
        let cols = 19
        var img = ImageU16(rows: rows, cols: cols, channels: 3)
        for y in 0..<rows {
            for x in 0..<cols {
                img[y, x, 0] = UInt16((y * 1024 + x * 37) & 0xFFFF)
                img[y, x, 1] = UInt16((y * 713 + x * 193) & 0xFFFF)
                img[y, x, 2] = UInt16((y * 317 + x * 911) & 0xFFFF)
            }
        }
        let transform: (ImageU16) -> ImageU16 = { src in
            var dst = ImageU16(uninitializedRows: src.rows, cols: src.cols, channels: 3)
            for i in 0..<src.data.count {
                dst.data[i] = src.data[i] ^ 0x5A3C
            }
            return dst
        }
        let expected = Output.toU8(.rgb(transform(img)))
        let chunked = RollEngine.renderPreviewStripRowsInChunks(img, maxChunkPixels: 100, renderChunk: transform)
        #expect(chunked == expected)

        let singleChunk = RollEngine.renderPreviewStripRowsInChunks(img, maxChunkPixels: 100_000, renderChunk: transform)
        #expect(singleChunk == expected)

        let empty = ImageU16(rows: 0, cols: 0, channels: 3)
        let emptyOut = RollEngine.renderPreviewStripRowsInChunks(empty, maxChunkPixels: 100, renderChunk: transform)
        #expect(emptyOut.rows == 0 && emptyOut.cols == 0)
    }

    @Test func liveStripIncrementalMatchesFreshRender() throws {
        let width = 200
        let rowSamples = width * 3
        let cfg = LiveConfig(
            rowSamples: rowSamples,
            irLane: false,
            isNegative: true,
            grey: false,
            negMatrix: Colour.psi24NegMatrixDefault()
        )

        func makeRows(count: Int, borderPixel: (UInt16, UInt16, UInt16)) -> Data {
            var data = Data(capacity: count * rowSamples * 2)
            for _ in 0..<count {
                for px in 0..<width {
                    let isBorder = px < 5
                    let r = (isBorder ? borderPixel.0 : 20000) & ~1
                    let g = (isBorder ? borderPixel.1 : 16000) & ~1
                    let b = (isBorder ? borderPixel.2 : 12000) & ~1
                    let w0 = (px == 0) ? (r | 1) : r
                    for w in [w0, g, b] {
                        var le = w.littleEndian
                        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
                    }
                }
            }
            return data
        }

        // Keep border differences inside the outer 5% ignored by nativeSceneBalance
        // so both renders share identical scene-balance parameters while exercising
        // newly rendered tail pixels in the incremental columns.
        let chunk1 = makeRows(count: 24, borderPixel: (20000, 16000, 12000))
        let chunk2 = makeRows(count: 4, borderPixel: (10000, 25000, 18000))

        let liveInc = LiveStrip(config: cfg)
        liveInc.push(chunk1)
        let snap1 = try #require(liveInc.snapshotU8())
        liveInc.push(chunk2)
        let incSnap = try #require(liveInc.snapshotU8())

        let liveFresh = LiveStrip(config: cfg)
        liveFresh.push(chunk1)
        liveFresh.push(chunk2)
        let freshSnap = try #require(liveFresh.snapshotU8())

        #expect(incSnap.image.cols == snap1.image.cols + 4)
        #expect(incSnap.image == freshSnap.image)
    }

    @Test func liveStripIncrementalSlideMatchesFreshRender() throws {
        let width = 200
        let rowSamples = width * 3
        let cfg = LiveConfig(
            rowSamples: rowSamples,
            irLane: false,
            isNegative: false,
            grey: false,
            negMatrix: nil
        )

        func makeRows(count: Int, basePixel: (UInt16, UInt16, UInt16), borderPixel: (UInt16, UInt16, UInt16)) -> Data {
            var data = Data(capacity: count * rowSamples * 2)
            for _ in 0..<count {
                for px in 0..<width {
                    let isBorder = px < 5
                    let r = (isBorder ? borderPixel.0 : basePixel.0) & ~1
                    let g = (isBorder ? borderPixel.1 : basePixel.1) & ~1
                    let b = (isBorder ? borderPixel.2 : basePixel.2) & ~1
                    let w0 = (px == 0) ? (r | 1) : r
                    for w in [w0, g, b] {
                        var le = w.littleEndian
                        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
                    }
                }
            }
            return data
        }

        let chunk1 = makeRows(count: 24, basePixel: (20000, 16000, 12000), borderPixel: (20000, 16000, 12000))
        let chunk2 = makeRows(count: 4, basePixel: (28000, 22000, 17000), borderPixel: (10000, 25000, 18000))

        let liveInc = LiveStrip(config: cfg)
        liveInc.push(chunk1)
        let snap1 = try #require(liveInc.snapshotU8())
        liveInc.push(chunk2)
        let incSnap = try #require(liveInc.snapshotU8())

        let liveFresh = LiveStrip(config: cfg)
        liveFresh.push(chunk1)
        liveFresh.push(chunk2)
        let freshSnap = try #require(liveFresh.snapshotU8())

        #expect(incSnap.image.cols == snap1.image.cols + 4)
        #expect(incSnap.image == freshSnap.image)
        // Confirm incremental tail columns reflect chunk2's distinct interior pixel values
        let tailCol = incSnap.image.cols - 1
        #expect(incSnap.image[0, tailCol, 0] == UInt8(28000 >> 8))
        #expect(incSnap.image[0, tailCol, 1] == UInt8(22000 >> 8))
        #expect(incSnap.image[0, tailCol, 2] == UInt8(17000 >> 8))
    }

    @Test func liveStripOnUpdateCallbackAndNonDeadlock() throws {
        let events = Mutex<[(callbackSeq: UInt64, stripSeq: UInt64, snapSeq: UInt64?, snapCols: Int?)]>([])

        let width = 2000
        let rowSamples = 8000
        let cfg = LiveConfig(
            rowSamples: rowSamples,
            irLane: true,
            isNegative: true,
            grey: false,
            negMatrix: Colour.psi24NegMatrixDefault()
        )
        let strip = LiveStrip(config: cfg)

        strip.setOnUpdate { callbackSeq in
            // Re-entering strip.seq and strip.snapshotU8() inside the callback
            // must not deadlock (LiveStrip.lock is released before invocation).
            let observedSeq = strip.seq
            let snap = strip.snapshotU8()
            events.withLock { $0.append((callbackSeq, observedSeq, snap?.seq, snap?.image.cols)) }
        }

        func makeRows(count: Int) -> Data {
            var data = Data(capacity: count * rowSamples * 2)
            for _ in 0..<count {
                for px in 0..<width {
                    let r: UInt16 = 20000 & ~1
                    let g: UInt16 = 16000 & ~1
                    let b: UInt16 = 12000 & ~1
                    let w0 = (px == 0) ? (r | 1) : r
                    for w in [w0, g, b] {
                        var le = w.littleEndian
                        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
                    }
                }
                for _ in 0..<width {
                    var ir: UInt16 = 0
                    withUnsafeBytes(of: &ir) { data.append(contentsOf: $0) }
                }
            }
            return data
        }

        func eventCount() -> Int {
            events.withLock { $0.count }
        }

        // Prime marker lock and trilinear history (histCap = 17 for width = 2000).
        // With targetHeight = 500, ds = 4 and each 4 registered rows emit 1 box-averaged column.
        strip.push(makeRows(count: 16))
        #expect(strip.seq == 0)
        #expect(eventCount() == 0)

        // First 3 registered rows accumulate in box filter (no column emitted yet).
        strip.push(makeRows(count: 3))
        #expect(strip.seq == 0)
        #expect(eventCount() == 0)

        // 4th registered row emits column 0 (filled == 1 < 4): still 0 callbacks.
        strip.push(makeRows(count: 1))
        #expect(strip.seq == 1)
        #expect(eventCount() == 0)

        // Chunks that do not complete a ds = 4 box (rows 1..3 of next box): 0 callbacks.
        strip.push(makeRows(count: 1))
        strip.push(makeRows(count: 2))
        #expect(strip.seq == 1)
        #expect(eventCount() == 0)

        // Completing 2 more boxes (3 already accumulated + 5 = 8 rows -> cols 1 and 2, filled == 3 < 4): 0 callbacks.
        strip.push(makeRows(count: 5))
        #expect(strip.seq == 3)
        #expect(eventCount() == 0)

        // 80-row burst (20 columns, filled == 23 >= 4):
        // callback fires exactly once with the final seq and full 500px height.
        strip.push(makeRows(count: 80))
        #expect(strip.seq == 23)
        let burstEvents = events.withLock { $0 }
        #expect(burstEvents.count == 1)
        let ev = try #require(burstEvents.first)
        #expect(ev.callbackSeq == 23)
        #expect(ev.stripSeq == 23)
        #expect(ev.snapSeq == 23)
        #expect(ev.snapCols == 23)
        let hiResSnap = try #require(strip.snapshotU8())
        #expect(hiResSnap.image.rows == LiveStrip.targetHeight)
        #expect(hiResSnap.image.rows == 500)

        // Complete one more ds = 4 box (fires once at seq 24), then push partial box rows
        // while filled >= 4: callback count must remain unchanged.
        strip.push(makeRows(count: 4))
        #expect(strip.seq == 24)
        #expect(eventCount() == 2)
        strip.push(makeRows(count: 1))
        strip.push(makeRows(count: 2))
        #expect(strip.seq == 24)
        #expect(eventCount() == 2)
    }

    @Test func liveStripDropsExposedWhiteLeaderAndExcludesFromDensity() throws {
        let width = 200
        let rowSamples = width * 3
        let cfg = LiveConfig(
            rowSamples: rowSamples,
            irLane: false,
            isNegative: true,
            grey: false,
            negMatrix: Colour.psi24NegMatrixDefault()
        )

        func makeRows(count: Int, pixelForY: (Int) -> (UInt16, UInt16, UInt16)) -> Data {
            var data = Data(capacity: count * rowSamples * 2)
            for _ in 0..<count {
                for px in 0..<width {
                    let (r0, g0, b0) = pixelForY(px)
                    let r = (px == 0) ? (r0 | 1) : (r0 & ~1)
                    let g = g0 & ~1
                    let b = b0 & ~1
                    for w in [r, g, b] {
                        var le = w.littleEndian
                        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
                    }
                }
            }
            return data
        }

        // Real negative scan prefix:
        // 1. Open-gate lead-in (high raw -> black on negative)
        let openGate = makeRows(count: 20) { _ in (63500, 63500, 63500) }
        // 2. Tapered 35mm leader tongue ramping smoothly 0% -> 100% height across 120 rows
        // (exercises the 6%..19% tongue coverage range where no false `.content` may accumulate)
        var cutTongue = Data(capacity: 120 * rowSamples * 2)
        for r in 0..<120 {
            let cutHeight = (width * (r + 1)) / 120
            for px in 0..<width {
                let (r0, g0, b0): (UInt16, UInt16, UInt16) = px < cutHeight
                    ? (480, 440, 400)
                    : (63500, 63500, 63500)
                let rv = (px == 0) ? (r0 | 1) : (r0 & ~1)
                let gv = g0 & ~1
                let bv = b0 & ~1
                for w in [rv, gv, bv] {
                    var le = w.littleEndian
                    withUnsafeBytes(of: &le) { cutTongue.append(contentsOf: $0) }
                }
            }
        }
        // 3. Full-width daylight-exposed white leader (Dmax -> pure white when inverted)
        let exposedLeader = makeRows(count: 180) { _ in (500, 460, 420) }
        // 4. Unexposed black rebate gap before Frame 1
        let rebateGap = makeRows(count: 45) { _ in (52000, 52000, 52000) }
        // 5. Real Frame 1 content (midtones + highlights + shadows)
        let frame1 = makeRows(count: 40) { px in
            if px < width / 3 {
                return (2600, 2400, 2200) // bright highlight
            } else if px < (2 * width) / 3 {
                return (6800, 6500, 6200) // midtone
            } else {
                return (16000, 15500, 15000) // shadow
            }
        }

        let stripWithLeader = LiveStrip(config: cfg)
        stripWithLeader.push(openGate)
        stripWithLeader.push(cutTongue)
        stripWithLeader.push(exposedLeader)
        // Before Frame 1 arrives, live preview still renders leader feedback.
        let leaderSnap = try #require(stripWithLeader.snapshotU8())
        #expect(leaderSnap.image.cols > 150)

        // Now push the black gap and Frame 1.
        stripWithLeader.push(rebateGap)
        stripWithLeader.push(frame1)
        let afterSnap = try #require(stripWithLeader.snapshotU8())

        // Exposed leader + cut tongue + open gate + excess gap must be dropped from the front.
        // Remaining width should be just a neat rebate margin (<= 10 cols at h=200) + Frame 1 (40 cols).
        #expect(afterSnap.image.cols <= 55)
        #expect(afterSnap.image.cols >= 40)

        // Compare Frame 1's rendered brightness against a clean control strip that never saw the leader.
        let controlStrip = LiveStrip(config: cfg)
        controlStrip.push(makeRows(count: 10) { _ in (52000, 52000, 52000) })
        controlStrip.push(frame1)
        let controlSnap = try #require(controlStrip.snapshotU8())

        func meanTailLuma(_ img: ImageU8, tailCols: Int) -> Double {
            let x0 = max(0, img.cols - tailCols)
            var sum: Double = 0
            var count = 0
            for y in (img.rows / 5)..<(4 * img.rows / 5) {
                for x in x0..<img.cols {
                    let o = (y * img.cols + x) * 3
                    sum += Double(img.data[o]) + Double(img.data[o + 1]) + Double(img.data[o + 2])
                    count += 3
                }
            }
            return sum / Double(max(count, 1))
        }

        let trimmedLuma = meanTailLuma(afterSnap.image, tailCols: 28)
        let controlLuma = meanTailLuma(controlSnap.image, tailCols: 28)
        #expect(abs(trimmedLuma - controlLuma) < 6.0)
    }

    @Test func liveStripPreservesBrightSnowFrameAndLocksAfterFrame1() throws {
        let width = 200
        let rowSamples = width * 3
        let cfg = LiveConfig(
            rowSamples: rowSamples,
            irLane: false,
            isNegative: true,
            grey: false,
            negMatrix: Colour.psi24NegMatrixDefault()
        )

        func makeRows(count: Int, pixelForY: (Int) -> (UInt16, UInt16, UInt16)) -> Data {
            var data = Data(capacity: count * rowSamples * 2)
            for _ in 0..<count {
                for px in 0..<width {
                    let (r0, g0, b0) = pixelForY(px)
                    let r = (px == 0) ? (r0 | 1) : (r0 & ~1)
                    let g = g0 & ~1
                    let b = b0 & ~1
                    for w in [r, g, b] {
                        var le = w.littleEndian
                        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
                    }
                }
            }
            return data
        }

        // Bright sunlit snow scene (raw ~1700 snow + dark trees + blue sky): must NOT be dropped.
        let snowFrame = makeRows(count: 100) { px in
            if px < width / 4 {
                return (5500, 3200, 2100) // blue sky
            } else if px < (3 * width) / 4 {
                return (1800, 1750, 1700) // bright snow
            } else {
                return (18000, 17000, 16500) // dark trees
            }
        }
        // Accidental overexposed white frame mid-roll (after Frame 1 locked): must NOT be dropped,
        // and must NOT crush Frame 1's rendered brightness via density pollution.
        let blownFrame = makeRows(count: 40) { _ in (420, 400, 380) }

        let strip = LiveStrip(config: cfg)
        // Prime marker lock with an initial 8-row chunk (mirrors real streaming chunk cadence).
        strip.push(makeRows(count: 8) { px in
            if px < width / 4 {
                return (5500, 3200, 2100)
            } else if px < (3 * width) / 4 {
                return (1800, 1750, 1700)
            } else {
                return (18000, 17000, 16500)
            }
        })
        strip.push(snowFrame)
        let beforeBlown = try #require(strip.snapshotU8())
        let expectedCols = beforeBlown.image.cols
        #expect(expectedCols >= 100) // nothing dropped from bright snow frame

        strip.push(blownFrame)
        strip.push(snowFrame)
        let afterBlown = try #require(strip.snapshotU8())
        // Mid-roll blown frame must not trigger front-drop once Frame 1 has locked.
        #expect(afterBlown.image.cols == expectedCols + 140)

        // Compare snow frame luma before vs after mid-roll blown frame (excluded from nativeSceneBalance).
        func regionMean(_ img: ImageU8, xRange: Range<Int>) -> Double {
            var sum: Double = 0
            var count = 0
            for y in (img.rows / 5)..<(4 * img.rows / 5) {
                for x in xRange {
                    let o = (y * img.cols + x) * 3
                    sum += Double(img.data[o]) + Double(img.data[o + 1]) + Double(img.data[o + 2])
                    count += 3
                }
            }
            return sum / Double(max(count, 1))
        }

        let beforeLuma = regionMean(beforeBlown.image, xRange: 10..<min(80, beforeBlown.image.cols))
        let afterLuma = regionMean(afterBlown.image, xRange: 10..<80)
        #expect(abs(afterLuma - beforeLuma) < 6.0)
    }

    @Test func liveStripDropsSlideExposedWhiteLeaderAndBoxAveragesAtBase16() throws {
        let width = 2000
        let rowSamples = 6000 // Base 16 without IR -> ds = 4, h = 500
        let cfg = LiveConfig(
            rowSamples: rowSamples,
            irLane: false,
            isNegative: false,
            grey: false,
            negMatrix: nil
        )

        func makeRows(count: Int, pixelForX: (Int) -> (UInt16, UInt16, UInt16)) -> Data {
            var data = Data(capacity: count * rowSamples * 2)
            for _ in 0..<count {
                for px in 0..<width {
                    let (r0, g0, b0) = pixelForX(px)
                    let r = (px == 0) ? (r0 | 1) : (r0 & ~1)
                    let g = g0 & ~1
                    let b = b0 & ~1
                    for w in [r, g, b] {
                        var le = w.littleEndian
                        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
                    }
                }
            }
            return data
        }

        // Slide exposed clear leader (~64000 raw -> ~pure white), then real slide frame with alternating
        // 2px stripes (10000 / 30000) whose 4x4 box average is ~20000 (u8 ~78).
        let whiteLeader = makeRows(count: 200) { _ in (64000, 64000, 64000) }
        let realSlide = makeRows(count: 140) { px in
            let v: UInt16 = (px & 1) == 0 ? 10000 : 30000
            return (v, v, v)
        }

        let strip = LiveStrip(config: cfg)
        // Prime marker lock first, then stream exposed white leader and real slide frame.
        strip.push(makeRows(count: 16) { _ in (64000, 64000, 64000) })
        strip.push(whiteLeader)
        let leaderSnap = try #require(strip.snapshotU8())
        #expect(leaderSnap.image.rows == 500)
        #expect(leaderSnap.image.cols >= 40)

        strip.push(realSlide)
        let afterSnap = try #require(strip.snapshotU8())
        #expect(afterSnap.image.rows == 500)
        // Exposed white leader (~46 cols) dropped; only realSlide (~35 cols) remains.
        #expect(afterSnap.image.cols <= 40)
        #expect(afterSnap.image.cols >= 30)

        // Verify 4x4 box averaging produced ~20000 >> 8 = 78 instead of point-sampled 10000 >> 8 = 39.
        let midY = afterSnap.image.rows / 2
        let midX = afterSnap.image.cols / 2
        let pixR = afterSnap.image[midY, midX, 0]
        #expect(pixR >= 76 && pixR <= 80)
    }

    @Test func liveStripDropsWrappedExposedWhiteLeaderCleanly() throws {
        let width = 200
        let rowSamples = width * 3
        let cfg = LiveConfig(
            rowSamples: rowSamples,
            irLane: false,
            isNegative: true,
            grey: false,
            negMatrix: Colour.psi24NegMatrixDefault()
        )

        func makeRows(count: Int, rgb: (UInt16, UInt16, UInt16)) -> Data {
            var data = Data(capacity: count * rowSamples * 2)
            for _ in 0..<count {
                for px in 0..<width {
                    let r = (px == 0) ? (rgb.0 | 1) : (rgb.0 & ~1)
                    let g = rgb.1 & ~1
                    let b = rgb.2 & ~1
                    for w in [r, g, b] {
                        var le = w.littleEndian
                        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
                    }
                }
            }
            return data
        }

        // Push more exposed-white leader rows than LiveStrip.maxCols (4800) so the ring wraps.
        let strip = LiveStrip(config: cfg)
        strip.push(makeRows(count: 16, rgb: (450, 420, 400)))
        let whiteBatch = makeRows(count: 1000, rgb: (450, 420, 400))
        for _ in 0..<5 {
            strip.push(whiteBatch)
        }
        let wrappedLeaderSnap = try #require(strip.snapshotU8())
        #expect(wrappedLeaderSnap.image.cols == LiveStrip.maxCols)

        // Now push Frame 1: wrapped exposed white leader must still be dropped cleanly.
        let frame1 = makeRows(count: 30, rgb: (7500, 7200, 6800))
        strip.push(frame1)
        let afterSnap = try #require(strip.snapshotU8())
        #expect(afterSnap.image.cols == 30)
    }

    @Test func liveStripDropsFlatFieldedSlideLeaderAndProtectsHighContrastSlide() throws {
        // Mirrors real Scanner.scanBody slide configuration: scanDuty = calDuty * 10^0.12 (~1.3183x),
        // which scales Flat.loadFlatField gain by ~0.7586 so open-gate / clear leader lands at ~48,800.
        let width = 1000 // Base 4 without IR -> ds = 2, h = 500
        let rowSamples = width * 3
        let px0 = 16
        let blackPx = 10
        let linePx = px0 + width // Flat.loadFlatField requires line_px - px0 == width
        let dark = [Double](repeating: 300.0, count: 3 * linePx)
        // Realistic vignetted bright calibration curve: optically black pixels 0..<blackPx at ~300,
        // active line ~64000 at center tapering to ~42000 at edges.
        var bright = [Double](repeating: 300.0, count: 3 * linePx)
        for c in 0..<3 {
            for x in px0..<linePx {
                let norm = abs(Double(x - px0) - Double(width - 1) * 0.5) / max(Double(width) * 0.5, 1.0)
                bright[c * linePx + x] = 64000.0 - 22000.0 * norm * norm
            }
        }
        let calDuty: [UInt16] = [400, 400, 400, 400]
        let scanDuty: [UInt16] = [527, 527, 527, 481] // ~10^0.12 on RGB
        var cal = CalResult()
        cal.gain = [13, 13, 13]
        cal.off = [0, 0, 0]
        cal.cur = [4, 21, 13, 4]
        cal.duty = calDuty
        cal.linePx = linePx
        cal.px0 = px0
        cal.blackPx = blackPx
        cal.dark = dark
        cal.bright = bright
        cal.ir = false
        let strip = LiveStrip.auto(isNegative: false, grey: false)
        strip.configure(LiveInfo(rowSamples: rowSamples, width: width, ir: false, film: .slide, cal: cal, scanDuty: scanDuty))

        func makeRows(count: Int, pixelForX: (Int) -> (UInt16, UInt16, UInt16)) -> Data {
            var data = Data(capacity: count * rowSamples * 2)
            for _ in 0..<count {
                for px in 0..<width {
                    let (r0, g0, b0) = pixelForX(px)
                    let r = (px == 0) ? (r0 | 1) : (r0 & ~1)
                    let g = g0 & ~1
                    let b = b0 & ~1
                    for w in [r, g, b] {
                        var le = w.littleEndian
                        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
                    }
                }
            }
            return data
        }

        // Prime marker lock + push flat-fielded exposed clear slide leader (~bright[px+px0] raw -> ~48,850 post-flat
        // across the vignetted line)
        let leaderPixel: (Int) -> (UInt16, UInt16, UInt16) = { px in
            let v = UInt16(min(max(bright[px + 16] * 0.97, 1000.0), 65534.0))
            return (v, v, v)
        }
        strip.push(makeRows(count: 16, pixelForX: leaderPixel))
        strip.push(makeRows(count: 160, pixelForX: leaderPixel))
        let leaderSnap = try #require(strip.snapshotU8())
        #expect(leaderSnap.image.rows == 500)
        #expect(leaderSnap.image.cols >= 70)

        // Push a high-contrast slide frame (30% bright highlight + 70% deep shadow <= 3000):
        // must trigger leader drop and NOT be misclassified via dark pixels.
        strip.push(makeRows(count: 100) { px in
            px < (width * 3) / 10 ? leaderPixel(px) : (1500, 1500, 1500)
        })
        let afterSnap = try #require(strip.snapshotU8())
        #expect(afterSnap.image.rows == 500)
        // Exposed leader (~80 cols) dropped; ~50 cols of real slide frame remain.
        #expect(afterSnap.image.cols <= 56)
        #expect(afterSnap.image.cols >= 44)
        // Verify flat-field + box-averaging actually took effect: leaderPixel (~0.97 * bright) flattens to
        // ~(300 + 64000 * 0.97 * (400/527)) ≈ 47,400 -> u8 ≈ 185 (well below raw edge/center 240+ without flat-field).
        let hiRow = afterSnap.image.rows - 20 // flippedY near top of sensor (x near 0, heavily vignetted edge)
        let hiVal = afterSnap.image[hiRow, afterSnap.image.cols / 2, 0]
        #expect(hiVal >= 178 && hiVal <= 192)
    }

    @Test func liveStripDoesNotChopFrame1OnNarrowHighlightOrLowKeyDarkFrame() throws {
        let width = 1000 // ds = 2, h = 500
        let rowSamples = width * 3
        let cfg = LiveConfig(
            rowSamples: rowSamples,
            irLane: false,
            isNegative: true,
            grey: false,
            negMatrix: Colour.psi24NegMatrixDefault()
        )

        func makeRows(count: Int, rgb: (UInt16, UInt16, UInt16)) -> Data {
            var data = Data(capacity: count * rowSamples * 2)
            for _ in 0..<count {
                for px in 0..<width {
                    let r = (px == 0) ? (rgb.0 | 1) : (rgb.0 & ~1)
                    let g = rgb.1 & ~1
                    let b = rgb.2 & ~1
                    for w in [r, g, b] {
                        var le = w.littleEndian
                        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
                    }
                }
            }
            return data
        }

        // Case 1: No-leader strip starting with Frame 1 (80 cols), then a 50-col bright highlight,
        // then 30 cols of Frame 1 -> preWhiteContent (80) >= maxPreWhiteContent (20), must NOT chop Frame 1.
        let noLeader = LiveStrip(config: cfg)
        noLeader.push(makeRows(count: 16, rgb: (7000, 6800, 6500)))
        noLeader.push(makeRows(count: 160, rgb: (7000, 6800, 6500))) // 80 cols
        let colsBefore = try #require(noLeader.snapshotU8()).image.cols
        noLeader.push(makeRows(count: 100, rgb: (420, 400, 380))) // 50 cols white highlight
        noLeader.push(makeRows(count: 60, rgb: (7000, 6800, 6500))) // 30 cols Frame 1
        let colsAfter = try #require(noLeader.snapshotU8()).image.cols
        #expect(colsAfter == colsBefore + 80)

        // Case 2: Exposed leader -> rebate -> low-key dark Frame 1 (alternating 10 cols content + 2 cols
        // clearBlack, never hitting 20 consecutive content cols) -> rebate -> Frame 2 (25 cols content).
        // Must drop ONLY the exposed leader and keep ALL of low-key Frame 1 + Frame 2!
        let darkFrameStrip = LiveStrip(config: cfg)
        darkFrameStrip.push(makeRows(count: 16, rgb: (450, 420, 400)))
        darkFrameStrip.push(makeRows(count: 140, rgb: (450, 420, 400))) // ~70 cols exposed leader
        darkFrameStrip.push(makeRows(count: 40, rgb: (52000, 52000, 52000))) // 20 cols black rebate
        for _ in 0..<8 {
            darkFrameStrip.push(makeRows(count: 20, rgb: (8500, 8200, 8000))) // 10 cols content
            darkFrameStrip.push(makeRows(count: 4, rgb: (52000, 52000, 52000))) // 2 cols clearBlack
        } // 96 cols of low-key Frame 1
        darkFrameStrip.push(makeRows(count: 20, rgb: (52000, 52000, 52000))) // 10 cols inter-frame gap
        darkFrameStrip.push(makeRows(count: 50, rgb: (7000, 6800, 6500))) // 25 cols Frame 2
        let darkSnap = try #require(darkFrameStrip.snapshotU8())
        // Leader (~70 cols) dropped, but ALL of low-key Frame 1 (96) + gap (10) + Frame 2 (25) + rebate (~20) kept!
        #expect(darkSnap.image.cols >= 131)
        #expect(darkSnap.image.cols <= 165)
    }

    @Test func liveStripDropsBWLeaderAndReclassifiesOnSetNegMatrixAndStaysStableAcrossMidRollWhite() throws {
        let width = 200
        let rowSamples = width * 3
        let bwCfg = LiveConfig(
            rowSamples: rowSamples,
            irLane: false,
            isNegative: true,
            grey: true,
            negMatrix: Colour.psi24NegMatrixDefault()
        )

        func makeRows(count: Int, rgb: (UInt16, UInt16, UInt16)) -> Data {
            var data = Data(capacity: count * rowSamples * 2)
            for _ in 0..<count {
                for px in 0..<width {
                    let r = (px == 0) ? (rgb.0 | 1) : (rgb.0 & ~1)
                    let g = rgb.1 & ~1
                    let b = rgb.2 & ~1
                    for w in [r, g, b] {
                        var le = w.littleEndian
                        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
                    }
                }
            }
            return data
        }

        // B&W negative exposed leader followed by Frame 1 + rebate gap + mid-roll white glitch.
        let bw = LiveStrip(config: bwCfg)
        bw.push(makeRows(count: 16, rgb: (480, 480, 480)))
        bw.push(makeRows(count: 100, rgb: (480, 480, 480)))
        bw.push(makeRows(count: 30, rgb: (7200, 7200, 7200)))
        let bwSnap = try #require(bw.snapshotU8())
        #expect(bwSnap.image.cols <= 35)
        #expect(bwSnap.image.cols >= 28)

        // Verify exposure stability when clearBlack rebates are present and 1 exposedWhite column appears mid-roll.
        let stabCfg = LiveConfig(
            rowSamples: rowSamples,
            irLane: false,
            isNegative: true,
            grey: false,
            negMatrix: Colour.psi24NegMatrixDefault()
        )
        let stab = LiveStrip(config: stabCfg)
        stab.push(makeRows(count: 16, rgb: (7000, 6800, 6500)))
        stab.push(makeRows(count: 80, rgb: (7000, 6800, 6500)))
        stab.push(makeRows(count: 40, rgb: (52000, 52000, 52000))) // clearBlack gap
        stab.push(makeRows(count: 80, rgb: (7000, 6800, 6500)))
        let beforeWhite = try #require(stab.snapshotU8())

        // Push 2 mid-roll exposed-white columns and force balance recompute via setNegMatrix with same matrix.
        stab.push(makeRows(count: 2, rgb: (420, 400, 380)))
        stab.setNegMatrix(Colour.psi24NegMatrixDefault())
        let afterWhite = try #require(stab.snapshotU8())

        func sampleColLuma(_ img: ImageU8, col: Int) -> Double {
            var sum: Double = 0
            var count = 0
            for y in (img.rows / 5)..<(4 * img.rows / 5) {
                let o = (y * img.cols + col) * 3
                sum += Double(img.data[o]) + Double(img.data[o + 1]) + Double(img.data[o + 2])
                count += 3
            }
            return sum / Double(max(count, 1))
        }

        let lumaBefore = sampleColLuma(beforeWhite.image, col: 40)
        let lumaAfter = sampleColLuma(afterWhite.image, col: 40)
        #expect(abs(lumaAfter - lumaBefore) < 3.0)

        // Verify setNegMatrix actually reclassifies buffered columns and triggers leader trim immediately.
        let reclassStrip = LiveStrip(config: LiveConfig(
            rowSamples: rowSamples,
            irLane: false,
            isNegative: true,
            grey: false,
            negMatrix: [
                [0.10, 0, 0, 0, 0, 0, 0, 0, 0, 0],
                [0, 0.10, 0, 0, 0, 0, 0, 0, 0, 0],
                [0, 0, 0.10, 0, 0, 0, 0, 0, 0, 0],
            ]
        ))
        reclassStrip.push(makeRows(count: 16, rgb: (480, 460, 440)))
        reclassStrip.push(makeRows(count: 60, rgb: (480, 460, 440)))
        reclassStrip.push(makeRows(count: 25, rgb: (7000, 6800, 6500)))
        // Under the artificially low 0.10-gain matrix, 480 raw was below white threshold so nothing trimmed yet.
        let beforeReclass = try #require(reclassStrip.snapshotU8())
        #expect(beforeReclass.image.cols >= 90)
        // Switching to the real NegMatrix reclassifies the 480-raw prefix as exposed white and trims it immediately.
        reclassStrip.setNegMatrix(Colour.psi24NegMatrixDefault())
        let afterReclass = try #require(reclassStrip.snapshotU8())
        #expect(afterReclass.image.cols <= 30)
        #expect(afterReclass.image.cols >= 24)
    }

    @Test func contactSheetHeaderAddsHeightAndSingleIccProfile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-cs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let thumbImg = ImageU8(rows: 80, cols: 120, channels: 3, data: [UInt8](repeating: 160, count: 80 * 120 * 3))
        let cg = try #require(Output.cgImage(fromRGB8: thumbImg))
        let thumbs = [
            (index: 1, image: cg, turnDeg: 0),
            (index: 2, image: cg, turnDeg: 0),
        ]

        let plainURL = dir.appendingPathComponent("plain.jpg")
        let headerURL = dir.appendingPathComponent("header.jpg")
        #expect(try Output.writeContactSheet(url: plainURL, thumbnails: thumbs, header: nil))
        let hdr = ContactSheetHeader(orderName: "TEST-01", filmLine: "KODAK GOLD 200", frameCount: 2, dateString: "2026-12-20")
        #expect(try Output.writeContactSheet(url: headerURL, thumbnails: thumbs, header: hdr))

        let plainSrc = try #require(CGImageSourceCreateWithURL(plainURL as CFURL, nil))
        let plainCg = try #require(CGImageSourceCreateImageAtIndex(plainSrc, 0, nil))
        let headerSrc = try #require(CGImageSourceCreateWithURL(headerURL as CFURL, nil))
        let headerCg = try #require(CGImageSourceCreateImageAtIndex(headerSrc, 0, nil))
        #expect(headerCg.height > plainCg.height)

        let jpeg = try Data(contentsOf: headerURL)
        #expect(jpeg.count > 4 && jpeg[0] == 0xFF && jpeg[1] == 0xD8)
        let iccPrefix = Data("ICC_PROFILE\0".utf8)
        var iccMarkerCount = 0
        var pos = 2
        while pos < jpeg.count && jpeg[pos] == 0xFF {
            var mPos = pos + 1
            while mPos < jpeg.count && jpeg[mPos] == 0xFF { mPos += 1 }
            guard mPos < jpeg.count else { break }
            let marker = jpeg[mPos]
            if marker == 0xDA || marker == 0xD9 || marker == 0x00 { break }
            if (0xD0...0xD7).contains(marker) || marker == 0x01 {
                pos = mPos + 1
                continue
            }
            guard mPos + 2 < jpeg.count else { break }
            let segLen = Int(UInt16(jpeg[mPos + 1]) << 8 | UInt16(jpeg[mPos + 2]))
            let segEnd = mPos + 1 + segLen
            guard segLen >= 2 && segEnd <= jpeg.count else { break }
            let payloadStart = mPos + 3
            if marker == 0xE2 && segLen >= 2 + iccPrefix.count
                && jpeg[payloadStart..<(payloadStart + iccPrefix.count)].elementsEqual(iccPrefix) {
                iccMarkerCount += 1
            }
            pos = segEnd
        }
        #expect(iccMarkerCount == 1)
    }

    @Test func sequentialCaptureTimestampsAcrossAllExportFormats() throws {
        // Thread-safe Gregorian formatting helpers with explicit timezones
        let pst = try #require(TimeZone(secondsFromGMT: -8 * 3600))
        let ist = try #require(TimeZone(secondsFromGMT: 5 * 3600 + 1800))
        let sampleDate = Date(timeIntervalSince1970: 1_766_246_405) // 2025-12-20 16:00:05 UTC
        #expect(FilmMetadata.exifDate(sampleDate, timeZone: pst) == "2025:12:20 08:00:05")
        #expect(FilmMetadata.exifOffset(sampleDate, timeZone: pst) == "-08:00")
        #expect(FilmMetadata.xmpIsoDate(sampleDate, timeZone: pst) == "2025-12-20T08:00:05-08:00")
        #expect(FilmMetadata.exifOffset(sampleDate, timeZone: ist) == "+05:30")
        #expect(FilmMetadata.xmpIsoDate(sampleDate, timeZone: ist) == "2025-12-20T21:30:05+05:30")
        #expect(FilmMetadata.xmp(film: nil, captureDate: nil) == nil)
        #expect(FilmMetadata.exif(film: nil, captureDate: nil) == nil)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-ts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // 3-frame synthetic C-41 ribbon (256x256 per frame with base gaps; RawCamera requires >= 256px for DNG metadata)
        let rows = 820, cols = 256
        var rib = ImageU16(rows: rows, cols: cols, channels: 3)
        let crops = [
            FrameCrop(r0: 10, c0: 0, r1: 266, c1: cols),
            FrameCrop(r0: 276, c0: 0, r1: 532, c1: cols),
            FrameCrop(r0: 542, c0: 0, r1: 798, c1: cols),
        ]
        for y in 0..<rows {
            let inFrame = crops.contains { y >= $0.r0 && y < $0.r1 }
            for x in 0..<cols {
                let g = UInt16((x * 90 + y * 30) % 4000)
                if inFrame {
                    rib[y, x, 0] = 16000 + g
                    rib[y, x, 1] = 13000 + g
                    rib[y, x, 2] = 10000 + g
                } else {
                    rib[y, x, 0] = 38000
                    rib[y, x, 1] = 28000
                    rib[y, x, 2] = 18000
                }
            }
        }
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)

        let env = RollEnv(repoRoot: repoRoot(), tempDir: dir.appendingPathComponent("tmp"), noFlat: true)
        let baseWhole = Date(timeIntervalSince1970: 1_766_246_400)
        let baseWithFraction = baseWhole.addingTimeInterval(0.75)
        let film = FilmInfo(name: "Kodak Portra 400", iso: 400, product: 1, generation: 2)

        for (label, dxFilm): (String, FilmInfo?) in [("noFilm", nil), ("withFilm", film)] {
            let outDir = dir.appendingPathComponent("out_\(label)")
            let req = ExportRequest(
                ribbonURL: ribURL,
                outDir: outDir,
                film: .c41,
                engine: .psi24,
                frames: crops,
                dmin: [38000, 28000, 18000],
                formats: [.raw, .tiff, .nlp, .rawTiff, .jpeg, .planar],
                useICE: false,
                dxFilmOverride: dxFilm,
                baseCaptureDate: baseWithFraction
            )
            let exported = try RollEngine.exportFrames(env: env, req: req)
            #expect(exported.count == 3)

            var seenDates: [Date] = []
            for (i, ff) in exported.enumerated() {
                let expectedDate = baseWhole.addingTimeInterval(Double(i))
                let expectedExif = FilmMetadata.exifDate(expectedDate)
                let expectedXmp = FilmMetadata.xmpIsoDate(expectedDate)
                seenDates.append(expectedDate)

                let allURLs: [URL] = [
                    try #require(ff.rawURL),
                    try #require(ff.tiffURL),
                    try #require(ff.nlpURL),
                    try #require(ff.rawTiffURL),
                    try #require(ff.jpegURL),
                    try #require(ff.planarURL),
                ]

                // Filesystem timestamps strictly ascending (+1s per frame) across all 6 formats
                for u in allURLs {
                    let attrs = try FileManager.default.attributesOfItem(atPath: u.path)
                    let cDate = try #require(attrs[.creationDate] as? Date)
                    let mDate = try #require(attrs[.modificationDate] as? Date)
                    #expect(cDate == expectedDate, "\(label) frame \(i) \(u.lastPathComponent) creationDate")
                    #expect(mDate == expectedDate, "\(label) frame \(i) \(u.lastPathComponent) modificationDate")
                }

                // ImageIO EXIF DateTimeOriginal strictly ascending on DNG, TIFF, NLP TIFF, Raw TIFF, JPEG
                for u in [ff.rawURL!, ff.tiffURL!, ff.nlpURL!, ff.rawTiffURL!, ff.jpegURL!] {
                    let src = try #require(CGImageSourceCreateWithURL(u as CFURL, nil), "CGImageSourceCreateWithURL \(u.path)")
                    let props = try #require(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any], "CGImageSourceCopyPropertiesAtIndex nil for \(label) \(u.path)")
                    let exif = try #require(props[kCGImagePropertyExifDictionary as String] as? [String: Any])
                    let dto = try #require(exif[kCGImagePropertyExifDateTimeOriginal as String] as? String)
                    #expect(dto == expectedExif, "\(label) frame \(i) \(u.lastPathComponent) DateTimeOriginal=\(dto)")
                    if u != ff.rawURL {
                        let oto = exif[kCGImagePropertyExifOffsetTimeOriginal as String] as? String
                        #expect(oto == FilmMetadata.exifOffset(expectedDate), "\(label) frame \(i) \(u.lastPathComponent) OffsetTimeOriginal=\(String(describing: oto))")
                    }
                    if u != ff.rawURL {
                        let tiff = try #require(props[kCGImagePropertyTIFFDictionary as String] as? [String: Any], "missing TIFF dict for \(label) \(u.path) keys=\(props.keys.sorted())")
                        let dt = try #require(tiff[kCGImagePropertyTIFFDateTime as String] as? String)
                        #expect(dt == expectedExif, "\(label) frame \(i) \(u.lastPathComponent) DateTime=\(dt)")
                        if let f = dxFilm {
                            #expect(tiff[kCGImagePropertyTIFFImageDescription as String] as? String == f.name)
                        }
                    }
                    if let f = dxFilm {
                        let iso = exif[kCGImagePropertyExifISOSpeedRatings as String] as? [Int]
                        #expect(iso == [Int(f.iso)], "\(label) frame \(i) \(u.lastPathComponent) ISO")
                    }

                    // Raw XMP contains DateTimeOriginal and CreateDate
                    let fileBytes = try Data(contentsOf: u)
                    #expect(fileBytes.range(of: Data("<exif:DateTimeOriginal>\(expectedXmp)</exif:DateTimeOriginal>".utf8)) != nil)
                    #expect(fileBytes.range(of: Data("<xmp:CreateDate>\(expectedXmp)</xmp:CreateDate>".utf8)) != nil)
                }

                // TIFF readers still decode cleanly
                for tif in [ff.tiffURL!, ff.nlpURL!, ff.rawTiffURL!] {
                    let decoded = try Output.readTiff16RGB(url: tif)
                    #expect(decoded.rows == cols && decoded.cols == 256 && decoded.channels == 3)
                }
            }
            #expect(seenDates == [baseWhole, baseWhole.addingTimeInterval(1), baseWhole.addingTimeInterval(2)])
        }
    }

    @Test func scaleNegMatrixRedIdentityAndColumnScaling() {
        let base: Matrix3x10 = [
            [0.25, -0.02, -0.01, 0.001, -0.002, 0.003, 0.004, -0.005, 0.006, 164.0],
            [-0.05, 0.27, 0.03, -0.007, 0.008, -0.009, 0.010, 0.011, -0.012, 435.0],
            [-0.03, 0.01, 0.26, 0.013, -0.014, 0.015, -0.016, 0.017, 0.018, 645.0],
        ]

        // 1. scale == 1.0 must return bit-for-bit identity
        let identical = RollEngine.scaleNegMatrixRed(base, scale: 1.0)
        for r in 0..<3 {
            for c in 0..<10 {
                #expect(identical[r][c].bitPattern == base[r][c].bitPattern)
            }
        }

        // 2. scale == 1.8 must scale only d0 (0), d0^2 (3), d0*d1 (6), d2*d0 (7)
        let rs = 1.8
        let scaled = RollEngine.scaleNegMatrixRed(base, scale: rs)
        let scaledCols: Set<Int> = [0, 3, 6, 7]
        for r in 0..<3 {
            for c in 0..<10 {
                if !scaledCols.contains(c) {
                    #expect(scaled[r][c].bitPattern == base[r][c].bitPattern, "row \(r) col \(c) should be untouched")
                } else {
                    let factor = (c == 3) ? (rs * rs) : rs
                    let expected = Float(Double(base[r][c]) * factor)
                    #expect(abs(scaled[r][c] - expected) < 1e-6, "row \(r) col \(c) mismatch")
                }
            }
        }
    }

    private static func makeSyntheticC41GradientRoll(
        dir: URL,
        redLow: Double,
        redHigh: Double,
        greenLow: Double = 8000,
        greenHigh: Double = 32000,
        blueLow: Double = 5500,
        blueHigh: Double = 22000
    ) throws -> (rib: ImageU16, ribURL: URL, crops: [FrameCrop]) {
        let rows = 140
        let cols = 128
        var rib = ImageU16(rows: rows, cols: cols, channels: 3)
        let frameRanges: [(Int, Int)] = [(0, 64), (76, 140)]

        func rawAt(t: Double, lo: Double, hi: Double) -> UInt16 {
            // Smooth log-density gradient from thin negative (hi) at t=0 to dense negative (lo) at t=1
            let rb = Double(rawBlack)
            let loNet = max(lo - rb, 1.0)
            let hiNet = max(hi - rb, 1.0)
            let net = hiNet * pow(loNet / hiNet, t)
            return UInt16(min(max(rb + net, 0.0), 65535.0))
        }

        for y in 0..<rows {
            let inFrame = frameRanges.contains { y >= $0.0 && y < $0.1 }
            for x in 0..<cols {
                if inFrame {
                    let t = Double(x) / Double(max(1, cols - 1))
                    rib[y, x, 0] = rawAt(t: t, lo: redLow, hi: redHigh)
                    rib[y, x, 1] = rawAt(t: t, lo: greenLow, hi: greenHigh)
                    rib[y, x, 2] = rawAt(t: t, lo: blueLow, hi: blueHigh)
                } else {
                    // Inter-frame base Dmin
                    rib[y, x, 0] = UInt16(redHigh)
                    rib[y, x, 1] = UInt16(greenHigh)
                    rib[y, x, 2] = UInt16(blueHigh)
                }
            }
        }

        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)
        let crops = frameRanges.map { FrameCrop(r0: $0.0, c0: 0, r1: $0.1, c1: cols) }
        return (rib, ribURL, crops)
    }

    @Test func balancedC41RollHasUnitRedDensityScaleAndUnchangedRender() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-c41-balanced-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // R span == G span == B span (~0.61 log10 units)
        let (rib, ribURL, crops) = try Self.makeSyntheticC41GradientRoll(
            dir: dir,
            redLow: 10500,
            redHigh: 42000
        )
        let mapped = try Npy.mapRead(ribURL)
        let rowPairs = crops.map { ($0.r0, $0.r1) }
        let measuredScale = RollEngine.measureRollRedDensityScale(mapped: mapped, frameRows: rowPairs)
        #expect(measuredScale == 1.0)

        let env = RollEnv(repoRoot: repoRoot(), tempDir: dir.appendingPathComponent("tmp"), noFlat: true)
        let req = ExportRequest(
            ribbonURL: ribURL,
            outDir: dir.appendingPathComponent("out"),
            film: .c41,
            engine: .psi24,
            frames: crops,
            dmin: [42000, 32000, 22000],
            formats: [.jpeg],
            useICE: false
        )
        let frame0 = rib.sliceRows(0..<64)
        let rDefault = try RollRenderer(env: env, req: req, crops: [frame0, rib.sliceRows(76..<140)], rollFrames: nil, redDensityScale: 1.0)
        let rMeasured = try RollRenderer(env: env, req: req, crops: [frame0, rib.sliceRows(76..<140)], rollFrames: nil, redDensityScale: measuredScale)

        let oemDefault = try #require(rDefault.oem)
        let oemMeasured = try #require(rMeasured.oem)
        for r in 0..<3 {
            for c in 0..<10 {
                #expect(oemDefault.negMatrix[r][c].bitPattern == oemMeasured.negMatrix[r][c].bitPattern)
            }
        }
        let (picDefault, _) = try rDefault.render(frameIndex: 0, part: frame0, adj: nil, film: .c41, needU8: false)
        let (picMeasured, _) = try rMeasured.render(frameIndex: 0, part: frame0, adj: nil, film: .c41, needU8: false)
        if case .rgb(let a) = picDefault, case .rgb(let b) = picMeasured {
            #expect(a == b)
        } else {
            Issue.record("expected rgb pictures")
        }
    }

    @Test func opticolorLikeHalfRedSlopeRollImprovesRedBalanceInRollRenderer() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-c41-opticolor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Half-red-slope emulsion: R spans ~0.30 log10 units vs G/B ~0.61 log10 units
        let (rib, ribURL, crops) = try Self.makeSyntheticC41GradientRoll(
            dir: dir,
            redLow: 21000,
            redHigh: 42000
        )
        let mapped = try Npy.mapRead(ribURL)
        let rowPairs = crops.map { ($0.r0, $0.r1) }
        let measuredScale = RollEngine.measureRollRedDensityScale(mapped: mapped, frameRows: rowPairs)
        #expect(measuredScale > 1.5)

        let env = RollEnv(repoRoot: repoRoot(), tempDir: dir.appendingPathComponent("tmp"), noFlat: true)
        let req = ExportRequest(
            ribbonURL: ribURL,
            outDir: dir.appendingPathComponent("out"),
            film: .c41,
            engine: .psi24,
            frames: crops,
            dmin: [42000, 32000, 22000],
            formats: [.jpeg],
            useICE: false
        )
        let frame0 = rib.sliceRows(0..<64)
        let frame1 = rib.sliceRows(76..<140)
        let rUnscaled = try RollRenderer(env: env, req: req, crops: [frame0, frame1], rollFrames: nil, redDensityScale: 1.0)
        let rScaled = try RollRenderer(env: env, req: req, crops: [frame0, frame1], rollFrames: nil, redDensityScale: measuredScale)

        guard case .rgb(let imgUnscaled) = try rUnscaled.render(frameIndex: 0, part: frame0, adj: nil, film: .c41, needU8: false).0,
              case .rgb(let imgScaled) = try rScaled.render(frameIndex: 0, part: frame0, adj: nil, film: .c41, needU8: false).0 else {
            Issue.record("expected rgb output")
            return
        }

        // Measure highlight region (rightmost columns where dense negative -> bright positive highlights)
        func highlightRatios(_ img: ImageU16) -> (rOverGB: Double, rOverG: Double, rOverB: Double) {
            let y0 = img.rows / 4, y1 = (img.rows * 3) / 4
            let x0 = (img.cols * 3) / 4, x1 = img.cols - 4
            var sumR = 0.0, sumG = 0.0, sumB = 0.0
            var count = 0.0
            for y in y0..<y1 {
                for x in x0..<x1 {
                    sumR += Double(img[y, x, 0])
                    sumG += Double(img[y, x, 1])
                    sumB += Double(img[y, x, 2])
                    count += 1.0
                }
            }
            let r = sumR / count
            let g = sumG / count
            let b = sumB / count
            return (r / (0.5 * (g + b)), r / g, r / b)
        }

        let unscaledH = highlightRatios(imgUnscaled)
        let scaledH = highlightRatios(imgScaled)
        #expect(scaledH.rOverGB > unscaledH.rOverGB)
        #expect(abs(1.0 - scaledH.rOverGB) < abs(1.0 - unscaledH.rOverGB))
        #expect(abs(1.0 - scaledH.rOverG) < abs(1.0 - unscaledH.rOverG))
        #expect(abs(1.0 - scaledH.rOverB) < abs(1.0 - unscaledH.rOverB))

        // Also verify RollEngine.previewer automatically applies measuredScale to its RollRenderer
        let meta = RollMeta(
            ribbon: ribURL,
            irRibbon: nil,
            irNoise: nil,
            ir: false,
            rows: rib.rows,
            cols: rib.cols,
            previewScale: 1,
            previewRows: rib.rows,
            previewCols: rib.cols,
            dmin: [42000, 32000, 22000],
            strips: [],
            boxes: crops.map { [$0.r0, $0.c0, $0.r1, $0.c1] },
            moved: false,
            oem: false,
            oemNote: nil,
            dx: nil,
            engines: RollEngine.engines(env: env, film: .c41),
            baseK: 1,
            preview: dir.appendingPathComponent("preview.jpg")
        )
        let prev = try RollEngine.previewer(env: env, req: req, meta: meta)
        let prevOem = try #require(prev.cachedRenderer.oem)
        let scaledOem = try #require(rScaled.oem)
        for r in 0..<3 {
            for c in 0..<10 {
                #expect(prevOem.negMatrix[r][c].bitPattern == scaledOem.negMatrix[r][c].bitPattern)
            }
        }
    }

    private func makeSyntheticRibbon(cols: Int, rowValues: [UInt16]) -> ImageU16 {
        let rows = rowValues.count
        let rowCount = cols * 3
        var img = ImageU16(rows: rows, cols: cols, channels: 3)
        img.data.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            var cache: [UInt16: [UInt16]] = [:]
            for y in 0..<rows {
                let v = rowValues[y]
                if cache[v] == nil {
                    cache[v] = [UInt16](repeating: v, count: rowCount)
                }
                cache[v]!.withUnsafeBufferPointer { src in
                    guard let srcBase = src.baseAddress else { return }
                    memcpy(dstBase.advanced(by: y * rowCount), srcBase, rowCount * 2)
                }
            }
        }
        return img
    }

    private func appendRampedFrame(
        to rows: inout [UInt16],
        base: UInt16,
        pic: UInt16,
        length: Int,
        ramp: Int
    ) {
        for k in 0..<length {
            if ramp > 0 && k < ramp {
                let t = (Double(k) + 0.5) / Double(ramp)
                rows.append(UInt16((Double(base) + (Double(pic) - Double(base)) * t).rounded()))
            } else if ramp > 0 && k >= length - ramp {
                let t = (Double(length - 1 - k) + 0.5) / Double(ramp)
                rows.append(UInt16((Double(base) + (Double(pic) - Double(base)) * t).rounded()))
            } else {
                rows.append(pic)
            }
        }
    }

    @Test func refineRunEdgesSharpStepIsExact() {
        let (base, pic): (UInt16, UInt16) = (40000, 15000)
        let p = 103
        let frameLen = 1500
        var rowValues = [UInt16](repeating: base, count: 1800)
        for y in p..<(p + frameLen) {
            rowValues[y] = pic
        }
        let img = makeSyntheticRibbon(cols: 1000, rowValues: rowValues)
        let refined = Framing.refineRunEdges(
            rowMean: { Framing.rowMeanBin(ribbon: img, row: $0, positive: false) },
            approxL: p,
            approxR: p + frameLen,
            rows: img.rows,
            block: 4,
            thresh: 130
        )
        #expect(refined.exactL == p)
        #expect(refined.exactR == p + frameLen)
        #expect(refined.exactR - refined.exactL == frameLen)
        #expect(refined.leftContrast >= 12 && refined.rightContrast >= 12)
    }

    @Test func autoDetectWider35mmRollWithOpticalRamps() {
        let (gate, base, pic): (UInt16, UInt16, UInt16) = (60000, 40000, 15000)
        let frameLen = 3050
        let pitch = 3220
        let gap = pitch - frameLen
        var rowValues: [UInt16] = []
        rowValues.reserveCapacity(14000)
        rowValues.append(contentsOf: [UInt16](repeating: gate, count: 200))
        rowValues.append(contentsOf: [UInt16](repeating: base, count: 180))
        var trueStarts: [Int] = []
        for i in 0..<4 {
            trueStarts.append(rowValues.count)
            appendRampedFrame(to: &rowValues, base: base, pic: pic, length: frameLen, ramp: 6)
            rowValues.append(contentsOf: [UInt16](repeating: base, count: i < 3 ? gap : 180))
        }
        rowValues.append(contentsOf: [UInt16](repeating: gate, count: 200))

        let img = makeSyntheticRibbon(cols: 2000, rowValues: rowValues)
        let (starts, length, _) = Framing.frameGrid(ribbon: img, positive: false, format: .full)
        // With a 6-row optical ramp on each side, 90% ramp clearance trims 5 rows per edge -> 3040
        #expect((3038...3054).contains(length), "got length \(length)")
        #expect(starts.count == trueStarts.count)
        for (s, p) in zip(starts, trueStarts) {
            #expect(abs(s - p) <= 6, "got start \(s) expected \(p)")
        }
    }

    @Test func autoDetectNarrowerXPanRoll() {
        let (gate, base, pic): (UInt16, UInt16, UInt16) = (60000, 40000, 15000)
        let frameLen = 5448
        let pitch = 5584
        let gap = pitch - frameLen
        var rowValues: [UInt16] = []
        rowValues.reserveCapacity(18000)
        rowValues.append(contentsOf: [UInt16](repeating: gate, count: 200))
        rowValues.append(contentsOf: [UInt16](repeating: base, count: 180))
        var trueStarts: [Int] = []
        for i in 0..<3 {
            trueStarts.append(rowValues.count)
            appendRampedFrame(to: &rowValues, base: base, pic: pic, length: frameLen, ramp: 0)
            rowValues.append(contentsOf: [UInt16](repeating: base, count: i < 2 ? gap : 180))
        }
        rowValues.append(contentsOf: [UInt16](repeating: gate, count: 200))

        let img = makeSyntheticRibbon(cols: 2000, rowValues: rowValues)
        let (starts, length, _) = Framing.frameGrid(ribbon: img, positive: false, format: .pano)
        #expect((5440...5454).contains(length), "got length \(length)")
        #expect(starts.count == trueStarts.count)
        for (s, p) in zip(starts, trueStarts) {
            #expect(abs(s - p) <= 4, "got start \(s) expected \(p)")
        }
    }

    @Test func autoDetectRejectsDarkOutlierFrame() {
        let (gate, base, pic): (UInt16, UInt16, UInt16) = (60000, 40000, 15000)
        let frameLen = 3050
        let pitch = 3220
        let gap = pitch - frameLen
        var rowValues: [UInt16] = []
        rowValues.reserveCapacity(14000)
        rowValues.append(contentsOf: [UInt16](repeating: gate, count: 200))
        rowValues.append(contentsOf: [UInt16](repeating: base, count: 180))
        for i in 0..<4 {
            if i == 1 {
                // Dark/low-key outlier: 500 px shorter apparent run aligned at the right edge
                rowValues.append(contentsOf: [UInt16](repeating: base, count: 500))
                appendRampedFrame(to: &rowValues, base: base, pic: pic, length: frameLen - 500, ramp: 6)
            } else {
                appendRampedFrame(to: &rowValues, base: base, pic: pic, length: frameLen, ramp: 6)
            }
            rowValues.append(contentsOf: [UInt16](repeating: base, count: i < 3 ? gap : 180))
        }
        rowValues.append(contentsOf: [UInt16](repeating: gate, count: 200))

        let img = makeSyntheticRibbon(cols: 2000, rowValues: rowValues)
        let (starts, length, _) = Framing.frameGrid(ribbon: img, positive: false, format: .full)
        #expect((3038...3054).contains(length), "got length \(length)")
        #expect(starts.count == 4)
    }

    /// Helper that builds a 2D synthetic ribbon where each frame can have arbitrary per-column
    /// left/right mask boundaries and optional dark-image-edge patches.
    private func make2DSyntheticRibbon(
        rows: Int,
        cols: Int,
        base: UInt16,
        gate: UInt16,
        gateHead: Int,
        gateTail: Int,
        frames: [(leftEdge: (Int) -> Int, rightEdge: (Int) -> Int, pic: UInt16, darkPatch: ((Int, Int) -> Bool)?)]
    ) -> ImageU16 {
        var img = ImageU16(rows: rows, cols: cols, channels: 3)
        img.data.withUnsafeMutableBufferPointer { buf in
            guard let dst = buf.baseAddress else { return }
            for y in 0..<rows {
                let bg: UInt16 = (y < gateHead || y >= rows - gateTail) ? gate : base
                let rowOff = y * cols * 3
                for k in 0..<(cols * 3) {
                    dst[rowOff + k] = bg
                }
            }
            for f in frames {
                for x in 0..<cols {
                    let l = max(gateHead, f.leftEdge(x))
                    let r = min(rows - gateTail, f.rightEdge(x))
                    guard l < r else { continue }
                    for y in l..<r {
                        if let dp = f.darkPatch, dp(y, x) { continue }
                        let off = (y * cols + x) * 3
                        dst[off] = f.pic
                        dst[off + 1] = f.pic
                        dst[off + 2] = f.pic
                    }
                }
            }
        }
        return img
    }

    @Test func autoDetectCropsSlantedMaskToInnermostPoint() {
        let (gate, base, pic): (UInt16, UInt16, UInt16) = (60000, 40000, 15000)
        let cols = 1000
        let frameLen = 1520
        let pitch = 1620
        let slant = 14 // 14 px monotonic tilt across sensor width
        let totalRows = 200 + 120 + 5 * pitch + 200
        var trueInnerL: [Int] = []
        var trueInnerR: [Int] = []
        var specs: [(leftEdge: (Int) -> Int, rightEdge: (Int) -> Int, pic: UInt16, darkPatch: ((Int, Int) -> Bool)?)] = []

        for i in 0..<5 {
            let baseL = 320 + i * pitch
            let baseR = baseL + frameLen
            // L(x) goes from baseL + 7 at x=0 to baseL - 7 at x=cols-1 -> innermost L is baseL + 7
            // R(x) goes from baseR + 7 at x=0 to baseR - 7 at x=cols-1 -> innermost R is baseR - 7
            trueInnerL.append(baseL + slant / 2)
            trueInnerR.append(baseR - slant / 2)
            specs.append((
                leftEdge: { x in baseL + slant / 2 - Int((Double(slant) * Double(x) / Double(cols - 1)).rounded()) },
                rightEdge: { x in baseR + slant / 2 - Int((Double(slant) * Double(x) / Double(cols - 1)).rounded()) },
                pic: pic,
                darkPatch: nil
            ))
        }

        let img = make2DSyntheticRibbon(rows: totalRows, cols: cols, base: base, gate: gate, gateHead: 160, gateTail: 160, frames: specs)
        let (starts, length, _) = Framing.frameGrid(ribbon: img, positive: false, format: .full)
        let expectedInnerLen = frameLen - slant // 1506
        #expect((expectedInnerLen - 2...expectedInnerLen + 1).contains(length), "got length \(length) expected ~\(expectedInnerLen)")
        #expect(starts.count == 5)
        for i in 0..<5 {
            // No rebate should leak inside the cropped rectangle on either slanted corner
            #expect(starts[i] >= trueInnerL[i] - 1, "frame \(i) L leak: start \(starts[i]) < innerL \(trueInnerL[i])")
            #expect(starts[i] + length <= trueInnerR[i] + 1, "frame \(i) R leak: end \(starts[i] + length) > innerR \(trueInnerR[i])")
        }
    }

    @Test func autoDetectCropsCurvedBowedMaskToInnermostPoint() {
        let (gate, base, pic): (UInt16, UInt16, UInt16) = (60000, 40000, 15000)
        let cols = 1000
        let frameLen = 2780
        let pitch = 2880
        let bow = 8 // both corners bow inward by 8 px on L and R
        let totalRows = 200 + 120 + 4 * pitch + 200
        var trueInnerL: [Int] = []
        var trueInnerR: [Int] = []
        var specs: [(leftEdge: (Int) -> Int, rightEdge: (Int) -> Int, pic: UInt16, darkPatch: ((Int, Int) -> Bool)?)] = []

        for i in 0..<4 {
            let baseL = 320 + i * pitch
            let baseR = baseL + frameLen
            trueInnerL.append(baseL + bow)
            trueInnerR.append(baseR - bow)
            specs.append((
                leftEdge: { x in
                    let u = 2.0 * Double(x) / Double(cols - 1) - 1.0
                    return baseL + Int((Double(bow) * u * u).rounded())
                },
                rightEdge: { x in
                    let u = 2.0 * Double(x) / Double(cols - 1) - 1.0
                    // Include an outward camera-gate notch near x = 850..890 (like Hasselblad XPan)
                    let notch = (x >= 850 && x < 890) ? 10 : 0
                    return baseR - Int((Double(bow) * u * u).rounded()) + notch
                },
                pic: pic,
                darkPatch: nil
            ))
        }

        let img = make2DSyntheticRibbon(rows: totalRows, cols: cols, base: base, gate: gate, gateHead: 160, gateTail: 160, frames: specs)
        let (starts, length, _) = Framing.frameGrid(ribbon: img, positive: false, format: .pano)
        let expectedInnerLen = frameLen - 2 * bow // 2764
        #expect((expectedInnerLen - 3...expectedInnerLen + 2).contains(length), "got length \(length) expected ~\(expectedInnerLen)")
        #expect(starts.count == 4)
        for i in 0..<4 {
            #expect(starts[i] >= trueInnerL[i] - 2, "frame \(i) L leak: start \(starts[i]) < innerL \(trueInnerL[i])")
            #expect(starts[i] + length <= trueInnerR[i] + 2, "frame \(i) R leak: end \(starts[i] + length) > innerR \(trueInnerR[i])")
        }
    }

    @Test func autoDetectIgnoresDarkImageEdgesAndRecoversDarkFramesOnSlantedRoll() {
        let (gate, base, pic): (UInt16, UInt16, UInt16) = (60000, 40000, 15000)
        let cols = 1000
        let frameLen = 1520
        let pitch = 1620
        let slant = 12
        let totalRows = 200 + 120 + 6 * pitch + 200
        var trueInnerL: [Int] = []
        var trueInnerR: [Int] = []
        var specs: [(leftEdge: (Int) -> Int, rightEdge: (Int) -> Int, pic: UInt16, darkPatch: ((Int, Int) -> Bool)?)] = []

        for i in 0..<6 {
            let baseL = 320 + i * pitch
            let baseR = baseL + frameLen
            trueInnerL.append(baseL + slant / 2)
            trueInnerR.append(baseR - slant / 2)

            let patch: ((Int, Int) -> Bool)?
            switch i {
            case 1:
                // Dark shadow object covering 30% of the left edge (35 px deep)
                patch = { y, x in x < 300 && y < baseL + 35 }
            case 2:
                // Dark shadow object covering 35% of the right edge (35 px deep)
                patch = { y, x in x >= 650 && y >= baseR - 35 }
            case 3:
                // Entirely dark left edge (40 px deep), crisp bright right edge (like dark trees vs bright sky)
                patch = { y, _ in y < baseL + 40 }
            case 4:
                // Both edges dark (30 px deep on each side) — should still land cleanly on roll pitch grid
                patch = { y, _ in y < baseL + 30 || y >= baseR - 30 }
            default:
                patch = nil
            }

            specs.append((
                leftEdge: { x in baseL + slant / 2 - Int((Double(slant) * Double(x) / Double(cols - 1)).rounded()) },
                rightEdge: { x in baseR + slant / 2 - Int((Double(slant) * Double(x) / Double(cols - 1)).rounded()) },
                pic: pic,
                darkPatch: patch
            ))
        }

        let img = make2DSyntheticRibbon(rows: totalRows, cols: cols, base: base, gate: gate, gateHead: 160, gateTail: 160, frames: specs)
        let (starts, length, _) = Framing.frameGrid(ribbon: img, positive: false, format: .full)
        let expectedInnerLen = frameLen - slant // 1508
        // Dark edges must NOT shrink the roll frame dimension
        #expect((expectedInnerLen - 2...expectedInnerLen + 1).contains(length), "got length \(length) expected ~\(expectedInnerLen)")
        #expect(starts.count == 6)
        for i in 0..<6 {
            #expect(abs(starts[i] - trueInnerL[i]) <= 3, "frame \(i): start \(starts[i]) expected ~\(trueInnerL[i])")
            #expect(starts[i] + length <= trueInnerR[i] + 2, "frame \(i) R leak: end \(starts[i] + length) > innerR \(trueInnerR[i])")
        }
    }

    @Test func autoDetectPositiveSlideSlantedMask() {
        // Positive (E-6 slide): black inter-frame rebate is LOW, exposed image is HIGH
        let (gate, base, pic): (UInt16, UInt16, UInt16) = (500, 600, 42000)
        let cols = 1000
        let frameLen = 1520
        let pitch = 1620
        let slant = 12
        let totalRows = 200 + 120 + 4 * pitch + 200
        var trueInnerL: [Int] = []
        var trueInnerR: [Int] = []
        var specs: [(leftEdge: (Int) -> Int, rightEdge: (Int) -> Int, pic: UInt16, darkPatch: ((Int, Int) -> Bool)?)] = []

        for i in 0..<4 {
            let baseL = 320 + i * pitch
            let baseR = baseL + frameLen
            trueInnerL.append(baseL + slant / 2)
            trueInnerR.append(baseR - slant / 2)
            specs.append((
                leftEdge: { x in baseL + slant / 2 - Int((Double(slant) * Double(x) / Double(cols - 1)).rounded()) },
                rightEdge: { x in baseR + slant / 2 - Int((Double(slant) * Double(x) / Double(cols - 1)).rounded()) },
                pic: pic,
                darkPatch: nil
            ))
        }

        let img = make2DSyntheticRibbon(rows: totalRows, cols: cols, base: base, gate: gate, gateHead: 160, gateTail: 160, frames: specs)
        let (starts, length, _) = Framing.frameGrid(ribbon: img, positive: true, format: .full)
        let expectedInnerLen = frameLen - slant
        #expect((expectedInnerLen - 2...expectedInnerLen + 1).contains(length), "got length \(length) expected ~\(expectedInnerLen)")
        #expect(starts.count == 4)
        for i in 0..<4 {
            #expect(starts[i] >= trueInnerL[i] - 1, "slide frame \(i) L leak: start \(starts[i]) < innerL \(trueInnerL[i])")
            #expect(starts[i] + length <= trueInnerR[i] + 1, "slide frame \(i) R leak: end \(starts[i] + length) > innerR \(trueInnerR[i])")
        }
    }

    @Test func multiStripRollSharesConsistentFrameLength() {
        let (gate, base, pic): (UInt16, UInt16, UInt16) = (60000, 40000, 15000)
        let frameLen = 1530
        let pitch = 1630
        let gap = pitch - frameLen
        var rowValues: [UInt16] = []
        var strips: [StripInfo] = []
        var trueStarts: [Int] = []

        for sIdx in 0..<2 {
            let start = rowValues.count
            rowValues.append(contentsOf: [UInt16](repeating: gate, count: 160))
            rowValues.append(contentsOf: [UInt16](repeating: base, count: 120))
            for k in 0..<2 {
                if sIdx == 1 && k == 1 {
                    // Shorter apparent frame in strip 1: strip 1 alone would have median 1505
                    trueStarts.append(rowValues.count)
                    rowValues.append(contentsOf: [UInt16](repeating: base, count: 50))
                    appendRampedFrame(to: &rowValues, base: base, pic: pic, length: frameLen - 50, ramp: 0)
                } else {
                    trueStarts.append(rowValues.count)
                    appendRampedFrame(to: &rowValues, base: base, pic: pic, length: frameLen, ramp: 0)
                }
                rowValues.append(contentsOf: [UInt16](repeating: base, count: k == 0 ? gap : 120))
            }
            rowValues.append(contentsOf: [UInt16](repeating: gate, count: 160))
            strips.append(StripInfo(start: start, end: rowValues.count, fed: sIdx + 1))
        }

        let img = makeSyntheticRibbon(cols: 1000, rowValues: rowValues)
        let (starts, length, _) = Strips.frameStrips(rgb: img, strips: strips, positive: false, format: .full)
        #expect((1526...1534).contains(length), "got length \(length)")
        #expect(starts.count == trueStarts.count)
        for i in 0..<3 {
            #expect(abs(starts[i] - trueStarts[i]) <= 4, "frame \(i): got start \(starts[i]) expected \(trueStarts[i])")
        }
        // Outlier frame 3 has visible exposure at (trueStarts[3] + 50)..<(trueStarts[3] + frameLen)
        #expect(starts[3] <= trueStarts[3] + 50)
        #expect(starts[3] + length >= trueStarts[3] + frameLen)
    }

    @Test func rollPreviewerBigReturnsFullNativeResolutionAndMatchesLoupe() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-fullres-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let cropH = 800
        let cropW = 1200
        let rows = cropH
        let cols = cropW
        var rib = ImageU16(uninitializedRows: rows, cols: cols, channels: 3)
        rib.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dst = dstBuf.baseAddress else { return }
            for y in 0..<rows {
                let rowOff = y * cols * 3
                let by = (y / 20) * 500
                for x in 0..<cols {
                    let p = rowOff + x * 3
                    let bx = (x / 20) * 400
                    let grain = ((x * 7 + y * 13) % 7) * 35
                    dst[p]     = UInt16(12000 + bx % 18000 + by % 10000 + grain)
                    dst[p + 1] = UInt16(10000 + bx % 16000 + by % 9000 + grain)
                    dst[p + 2] = UInt16(8000 + bx % 14000 + by % 8000 + grain)
                }
            }
        }
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)

        let eepromDir: URL? = try TestFixtures.eepromDir("F135plus-16402")
        let engine: ColorEngineKind = .psi3premium

        let crop = FrameCrop(
            r0: 0,
            c0: 0,
            r1: cropH,
            c1: cropW,
            orient: Orient(),
            adj: Adjust(red: 15, green: -10, blue: 12, brightness: 18, contrast: 60, sharpness: 67)
        )
        let meta = RollMeta(
            ribbon: ribURL,
            rows: rows,
            cols: cols,
            previewRows: rows,
            previewCols: cols,
            dmin: [40000, 35000, 30000],
            boxes: [[0, 0, cropH, cropW]],
            baseK: 0,
            preview: dir.appendingPathComponent("preview.jpg")
        )
        let env = RollEnv(
            repoRoot: repoRoot(),
            tempDir: dir.appendingPathComponent("tmp"),
            eepromDir: eepromDir,
            noFlat: true,
            preferGPU: true
        )
        let req = ExportRequest(
            ribbonURL: ribURL,
            outDir: dir.appendingPathComponent("out"),
            film: .c41,
            engine: engine,
            frames: [crop],
            dmin: meta.dmin,
            formats: [.jpeg],
            useICE: false,
            baseK: 0
        )

        #expect(RollPreviewer.smallPreviewMaxPx == 640)
        #expect(RollPreviewer.previewMaxPx == 16384)

        let prev = try RollEngine.previewer(env: env, req: req, meta: meta)
        let bigU8 = try prev.frameImageU8(index: 0, size: "big", crop: crop)
        #expect(bigU8.rows == cropH && bigU8.cols == cropW)

        let fullU8 = try prev.frameImageU8(index: 0, size: "full", crop: crop)
        #expect(fullU8 == bigU8)

        let loupeU8 = try prev.renderFullResForLoupe(index: 0, crop: crop)
        #expect(loupeU8 == bigU8)

        var unadjustedCrop = crop
        unadjustedCrop.adj = nil
        let unadjustedBigU8 = try prev.frameImageU8(index: 0, size: "big", crop: unadjustedCrop, original: false)
        let origBigU8 = try prev.frameImageU8(index: 0, size: "big", crop: crop, original: true)
        #expect(origBigU8.rows == cropH && origBigU8.cols == cropW)
        #expect(bigU8 != unadjustedBigU8)
        #expect(origBigU8 == unadjustedBigU8)

        // Default non-zero adjustments (sharpness = 67, clahe = 20) are also zeroed out in original view.
        var defaultAdjCrop = crop
        defaultAdjCrop.adj = Adjust(sharpness: 67, clahe: 20)
        let defaultAdjBigU8 = try prev.frameImageU8(index: 0, size: "big", crop: defaultAdjCrop, original: false)
        let origFromDefaultBigU8 = try prev.frameImageU8(index: 0, size: "big", crop: defaultAdjCrop, original: true)
        #expect(defaultAdjBigU8 != unadjustedBigU8)
        #expect(origFromDefaultBigU8 == unadjustedBigU8)

        let smallU8 = try prev.frameImageU8(index: 0, size: "small", crop: crop)
        let unadjustedSmallU8 = try prev.frameImageU8(index: 0, size: "small", crop: unadjustedCrop, original: false)
        #expect(smallU8.rows == 400 && smallU8.cols == 600)
        let origSmallU8 = try prev.frameImageU8(index: 0, size: "small", crop: crop, original: true)
        #expect(origSmallU8 == unadjustedSmallU8)
    }

    @Test(.enabled(if: MetalEngine.shared != nil))
    func renderFromPostNraBaseGpuCpuParity() throws {
        _ = try #require(MetalEngine.shared)
        let w = 800
        let h = 640
        let count = w * h
        #expect(count >= 500_000)

        var raw = ImageU16(uninitializedRows: h, cols: w, channels: 3)
        raw.data.withUnsafeMutableBufferPointer { dstBuf in
            guard let dst = dstBuf.baseAddress else { return }
            for y in 0..<h {
                let rowOff = y * w * 3
                let by = (y / 16) * 1800
                for x in 0..<w {
                    let p = rowOff + x * 3
                    let bx = (x / 16) * 2400
                    let grain = ((x * 7 + y * 13) % 5) * 20
                    dst[p]     = UInt16(10000 + (bx + by) % 45000 + grain)
                    dst[p + 1] = UInt16(9000 + (bx + by) % 45000 + grain)
                    dst[p + 2] = UInt16(8000 + (bx + by) % 45000 + grain)
                }
            }
        }
        let m = Colour.psi24NegMatrixDefault()
        let lut = Colour.cachedC41Lut
        let table = try Table3D.fromU8(n: 52, bytes: PakonImageResources.loadData("rpd.srgb52.u8"))
        let base = Colour.computePostNraBase(rgb: raw, matrix: m, lut: lut, nra: nil, preferGPU: false)
        let bal = Balance(gain: [1.03, 0.97, 1.04], offset: [45, -25, 20])
        let falloff = Falloff(scale: 400, max: 4095, stops: 1.5)
        let pointTone: [Float] = (0..<4096).map { min(max(Float($0) * 1.06 - 60.0, 0), 4095) }
        let pfdToneCurve: [Float] = (0..<4096).map { min(max(Float($0) * 1.04 - 30.0, 0), 4095) }
        let adj = Adjust(red: 25, green: -15, blue: 10, brightness: 30, contrast: 80, sharpness: 120)

        let cases: [(name: String, tone: ToneScale?, grey: Bool)] = [
            ("point_rgb", .point(pointTone), false),
            ("point_grey", .point(pointTone), true),
            ("pfd_rgb", .pfd(pfdToneCurve), false),
        ]

        for c in cases {
            let cpuOut = Colour.renderFromPostNraBase(
                base: base, rows: h, cols: w, table: table,
                bal: bal, falloff: falloff, tone: c.tone,
                adj: adj, grey: c.grey, preferGPU: false
            )
            let gpuOut = Colour.renderFromPostNraBase(
                base: base, rows: h, cols: w, table: table,
                bal: bal, falloff: falloff, tone: c.tone,
                adj: adj, grey: c.grey, preferGPU: true
            )
            var maxDiff = 0
            for (cv, gv) in zip(cpuOut.data, gpuOut.data) {
                maxDiff = max(maxDiff, abs(Int(cv) - Int(gv)))
            }
            print("[PARITY] renderFromPostNraBase(\(c.name)) \(w)x\(h) maxDiff=\(maxDiff)")
            #expect(maxDiff <= 1, "renderFromPostNraBase(\(c.name)) GPU/CPU maxDiff=\(maxDiff)")
        }
    }

    private static func makeAutoGradeImage(
        width: Int = 100,
        height: Int = 100,
        pixel: (Int, Int) -> (UInt8, UInt8, UInt8)
    ) -> ImageU8 {
        var img = ImageU8(rows: height, cols: width, channels: 3)
        for y in 0..<height {
            for x in 0..<width {
                let p = pixel(x, y)
                img[y, x, 0] = p.0
                img[y, x, 1] = p.1
                img[y, x, 2] = p.2
            }
        }
        return img
    }

    @Test func autoGradeNeutralizesColorCastAndZeroCenters() {
        // Synthetic scene with neutral tones shifted strongly cyan/blue (low red, high blue)
        let img = Self.makeAutoGradeImage { x, y in
            let t = Double(x + y) / 198.0
            let r = UInt8(min(255, max(0, Int((40.0 + 135.0 * t).rounded()))))
            let g = UInt8(min(255, max(0, Int((55.0 + 165.0 * t).rounded()))))
            let b = UInt8(min(255, max(0, Int((75.0 + 175.0 * t).rounded()))))
            return (r, g, b)
        }
        let stats = AutoGrade.analyze(image: img)
        let solved = AutoGrade.solve(frames: [(index: 0, stats: stats)], isGrey: false)
        let res = solved[0]!
        #expect(res.red > 0)
        #expect(res.blue < 0)
        #expect(res.red + res.green + res.blue == 0)
        #expect(res.red % 5 == 0 && res.green % 5 == 0 && res.blue % 5 == 0)
        #expect(res.brightness % 5 == 0 && res.contrast % 5 == 0)
    }

    @Test func autoGradeExpandsFlatContrastAndProtectsHighlights() {
        // Low-contrast hazy neutral frame (range ~90..150)
        let flatImg = Self.makeAutoGradeImage { x, y in
            let t = Double(x + y) / 198.0
            let v = UInt8(Int((90.0 + 60.0 * t).rounded()))
            return (v, v, v)
        }
        let flatRes = AutoGrade.solve(
            frames: [(index: 0, stats: AutoGrade.analyze(image: flatImg))],
            isGrey: false
        )[0]!
        #expect(flatRes.contrast > 0)

        // Bright high-key frame with near-white highlights (range ~150..252)
        let brightImg = Self.makeAutoGradeImage { x, y in
            let t = Double(x + y) / 198.0
            let v = UInt8(min(255, Int((150.0 + 102.0 * t).rounded())))
            return (v, v, v)
        }
        let brightRes = AutoGrade.solve(
            frames: [(index: 0, stats: AutoGrade.analyze(image: brightImg))],
            isGrey: false
        )[0]!
        #expect(brightRes.brightness <= 0)
    }

    @Test func autoGradeBlackAndWhiteKeepsZeroColor() {
        let img = Self.makeAutoGradeImage { x, y in
            let t = Double(x + y) / 198.0
            // Slight tint in source shouldn't matter for B&W
            let r = UInt8(Int((70.0 + 80.0 * t).rounded()))
            let g = UInt8(Int((85.0 + 85.0 * t).rounded()))
            let b = UInt8(Int((100.0 + 90.0 * t).rounded()))
            return (r, g, b)
        }
        let res = AutoGrade.solve(
            frames: [(index: 0, stats: AutoGrade.analyze(image: img))],
            isGrey: true
        )[0]!
        #expect(res.red == 0)
        #expect(res.green == 0)
        #expect(res.blue == 0)
        #expect(res.saturation == 0)
        #expect(res.contrast > 0)
    }

    @Test func autoGradeMultiFramePoolingBiasesOutlierTowardRoll() {
        // 6 cool-cast neutral frames (low red, high blue)
        let coolImg = Self.makeAutoGradeImage { x, y in
            let t = Double(x + y) / 198.0
            let r = UInt8(min(255, Int((45.0 + 135.0 * t).rounded())))
            let g = UInt8(min(255, Int((60.0 + 155.0 * t).rounded())))
            let b = UInt8(min(255, Int((75.0 + 170.0 * t).rounded())))
            return (r, g, b)
        }
        // 1 strongly saturated orange sunset outlier (high chroma -> low WB confidence)
        let orangeImg = Self.makeAutoGradeImage { x, y in
            let t = Double(x + y) / 198.0
            let r = UInt8(min(255, Int((150.0 + 95.0 * t).rounded())))
            let g = UInt8(min(255, Int((75.0 + 60.0 * t).rounded())))
            let b = UInt8(min(255, Int((20.0 + 25.0 * t).rounded())))
            return (r, g, b)
        }
        let coolStats = AutoGrade.analyze(image: coolImg)
        let orangeStats = AutoGrade.analyze(image: orangeImg)
        #expect(orangeStats.wbConfidence < coolStats.wbConfidence)

        let soloOrange = AutoGrade.solve(frames: [(index: 6, stats: orangeStats)], isGrey: false)[6]!
        let coolOnlyBatch: [(index: Int, stats: AutoGrade.FrameStats)] = (0..<6).map { ($0, coolStats) }
        let pooledCoolOnly = AutoGrade.solve(frames: coolOnlyBatch, isGrey: false)

        var batch = coolOnlyBatch
        batch.append((6, orangeStats))
        let pooled = AutoGrade.solve(frames: batch, isGrey: false)

        // Neutral frames should not be skewed by the single orange outlier
        #expect(abs(pooled[0]!.red - pooledCoolOnly[0]!.red) <= 5)
        #expect(abs(pooled[0]!.blue - pooledCoolOnly[0]!.blue) <= 5)

        // Outlier should be biased strongly toward the roll's shared WB (less negative red / less positive blue than solo)
        #expect(pooled[6]!.red > soloOrange.red)
        #expect(pooled[6]!.blue < soloOrange.blue)
        #expect(pooled[6]!.red + pooled[6]!.green + pooled[6]!.blue == 0)
    }

    @Test func autoGradeIsDeterministic() {
        let img = Self.makeAutoGradeImage { x, y in
            let r = UInt8((x * 2 + y) % 240 + 8)
            let g = UInt8((x + y * 2) % 230 + 12)
            let b = UInt8((x + y) % 220 + 20)
            return (r, g, b)
        }
        let st1 = AutoGrade.analyze(image: img)
        let st2 = AutoGrade.analyze(image: img)
        #expect(st1 == st2)
        let r1 = AutoGrade.solve(frames: [(index: 0, stats: st1)], isGrey: false)
        let r2 = AutoGrade.solve(frames: [(index: 0, stats: st2)], isGrey: false)
        #expect(r1 == r2)
    }

    @Test func autoGradeWithRollPreviewerBaselineIsIdempotent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-autograde-prev-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let (rib, ribURL, crops) = try Self.makeSyntheticC41GradientRoll(
            dir: dir,
            redLow: 9000,
            redHigh: 40000
        )
        let env = RollEnv(repoRoot: repoRoot(), tempDir: dir.appendingPathComponent("tmp"), noFlat: true)
        let req = ExportRequest(
            ribbonURL: ribURL,
            outDir: dir.appendingPathComponent("out"),
            film: .c41,
            engine: .psi24,
            frames: crops,
            dmin: [40000, 32000, 22000],
            formats: [.jpeg],
            useICE: false
        )
        let meta = RollMeta(
            ribbon: ribURL,
            rows: rib.rows,
            cols: rib.cols,
            previewScale: 1,
            previewRows: rib.rows,
            previewCols: rib.cols,
            dmin: [40000, 32000, 22000],
            boxes: crops.map { [$0.r0, $0.c0, $0.r1, $0.c1] },
            preview: ribURL
        )
        let prev = try RollEngine.previewer(env: env, req: req, meta: meta)

        func runBaselinePass() throws -> [Int: AutoGrade.Result] {
            var analyzed: [(index: Int, stats: AutoGrade.FrameStats)] = []
            for (i, c) in crops.enumerated() {
                let baselineCrop = FrameCrop(r0: c.r0, c0: c.c0, r1: c.r1, c1: c.c1, orient: Orient(), adj: nil)
                let img = try prev.frameImageU8(index: i, size: "small", crop: baselineCrop, original: false, icePreview: false)
                analyzed.append((index: i, stats: AutoGrade.analyze(image: img)))
            }
            return AutoGrade.solve(frames: analyzed, isGrey: false)
        }

        let pass1 = try runBaselinePass()
        let pass2 = try runBaselinePass()
        #expect(pass1.count == crops.count)
        #expect(pass1 == pass2)
        for (_, res) in pass1 {
            #expect(res.red + res.green + res.blue == 0)
            #expect(res.red % 5 == 0 && res.green % 5 == 0 && res.blue % 5 == 0)
            #expect(res.brightness % 5 == 0 && res.contrast % 5 == 0)
            #expect(res.red >= -200 && res.red <= 200)
            #expect(res.green >= -200 && res.green <= 200)
            #expect(res.blue >= -200 && res.blue <= 200)
            #expect(res.brightness >= -180 && res.brightness <= 240)
            #expect(res.contrast >= -60 && res.contrast <= 210)
            #expect(res.saturation >= 0 && res.saturation <= 3)
        }
    }

    @Test func autoGradeDefaultProfileProducesBalancedZeroSumGrade() {
        let img = Self.makeAutoGradeImage { x, y in
            let t = Double(x + y) / 198.0
            let v = UInt8(min(255, max(0, Int((45.0 + 165.0 * t).rounded()))))
            return (v, v, v)
        }
        let stats = AutoGrade.analyze(image: img)
        let res = AutoGrade.solve(frames: [(index: 0, stats: stats)], isGrey: false)[0]!
        #expect(res.red + res.green + res.blue == 0)
        #expect(res.red % 5 == 0 && res.green % 5 == 0 && res.blue % 5 == 0)
        #expect(res.brightness % 5 == 0 && res.contrast % 5 == 0)
        #expect(res.saturation >= 1 && res.saturation <= 3)
        #expect(res.red >= 0 && res.blue <= 0)

        let bwRes = AutoGrade.solve(frames: [(index: 0, stats: stats)], isGrey: true)[0]!
        #expect(bwRes.red == 0 && bwRes.green == 0 && bwRes.blue == 0)
        #expect(bwRes.saturation == 0)
    }

    @Test func rollPreviewerIcePostNraCacheConsistency() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-ice-postnra-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let (rib, ribURL, crops) = try Self.makeSyntheticC41GradientRoll(
            dir: dir,
            redLow: 9000,
            redHigh: 40000
        )
        // Build a synthetic 2D IR ribbon matching rib dimensions (uniform clean IR -> ICE leaves image intact)
        let irURL = dir.appendingPathComponent("ir_ribbon.npy")
        let irPlane = PlaneU16(rows: rib.rows, cols: rib.cols, data: [UInt16](repeating: 48000, count: rib.rows * rib.cols))
        try Npy.writePlaneU16(irURL, irPlane)
        let noiseURL = dir.appendingPathComponent("ir_noise.npy")
        try Npy.writeF32(noiseURL, [Float](repeating: 0.0, count: rib.cols))

        let env = RollEnv(repoRoot: repoRoot(), tempDir: dir.appendingPathComponent("tmp"), noFlat: true)
        let req = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: irURL,
            irNoiseURL: noiseURL,
            outDir: dir.appendingPathComponent("out"),
            film: .c41,
            engine: .psi24,
            frames: crops,
            dmin: [40000, 32000, 22000],
            formats: [.jpeg],
            useICE: true
        )
        let meta = RollMeta(
            ribbon: ribURL,
            irRibbon: irURL,
            irNoise: noiseURL,
            ir: true,
            rows: rib.rows,
            cols: rib.cols,
            previewScale: 1,
            previewRows: rib.rows,
            previewCols: rib.cols,
            dmin: [40000, 32000, 22000],
            boxes: crops.map { [$0.r0, $0.c0, $0.r1, $0.c1] },
            preview: ribURL
        )
        let prev = try RollEngine.previewer(env: env, req: req, meta: meta)
        let baseCrop = FrameCrop(r0: crops[0].r0, c0: crops[0].c0, r1: crops[0].r1, c1: crops[0].c1)
        let gradedCrop = FrameCrop(r0: crops[0].r0, c0: crops[0].c0, r1: crops[0].r1, c1: crops[0].c1, adj: Adjust(brightness: 40, contrast: 30))

        let imgBase = try prev.frameImageU8(index: 0, size: "small", crop: baseCrop, original: false, icePreview: true)
        let imgGraded = try prev.frameImageU8(index: 0, size: "small", crop: gradedCrop, original: false, icePreview: true)
        let imgBaseRepeat = try prev.frameImageU8(index: 0, size: "small", crop: baseCrop, original: false, icePreview: true)

        #expect(imgBase.rows == imgGraded.rows && imgBase.cols == imgGraded.cols)
        #expect(imgBase == imgBaseRepeat)
        #expect(imgBase != imgGraded)
    }

    @Test func adjustBackwardCompatibleCodableAndClamping() throws {
        let legacyJSON = Data(#"{"red":15,"green":-5,"blue":-10,"brightness":20,"contrast":30,"sharpness":67,"saturation":2,"tone":"none"}"#.utf8)
        let decoded = try JSONDecoder().decode(Adjust.self, from: legacyJSON)
        #expect(decoded.red == 15)
        #expect(decoded.green == -5)
        #expect(decoded.blue == -10)
        #expect(decoded.brightness == 20)
        #expect(decoded.contrast == 30)
        #expect(decoded.sharpness == 67)
        #expect(decoded.saturation == 2)
        #expect(decoded.tone == .none)
        #expect(decoded.lights == 0)
        #expect(decoded.darks == 0)
        #expect(decoded.highlightRed == 0)
        #expect(decoded.highlightGreen == 0)
        #expect(decoded.highlightBlue == 0)
        #expect(decoded.shadowRed == 0)
        #expect(decoded.shadowGreen == 0)
        #expect(decoded.shadowBlue == 0)

        let full = Adjust(
            lights: 1200, darks: -1200,
            highlightRed: 1500, highlightGreen: -15, highlightBlue: -15,
            shadowRed: -10, shadowGreen: 20, shadowBlue: -1200
        )
        let cleaned = full.cleaned!
        #expect(cleaned.lights == 1000)
        #expect(cleaned.darks == -1000)
        #expect(cleaned.highlightRed == 1000)
        #expect(cleaned.shadowBlue == -1000)

        let encoded = try JSONEncoder().encode(cleaned)
        let roundTrip = try JSONDecoder().decode(Adjust.self, from: encoded)
        #expect(roundTrip == cleaned)
        #expect(Adjust(lights: 0, darks: 0).cleaned == nil)
    }

    @Test func applyZoneAdjustMonotonicIsolationAndToeProtection() {
        // Extreme lights/darks/whites/blacks (including opposite extremes) remain monotonic across 0...4095
        let extremePos = Adjust(lights: 500, darks: 500, whites: 500, blacks: 500).zoneAdjust
        let extremeNeg = Adjust(lights: -500, darks: -500, whites: -500, blacks: -500).zoneAdjust
        let extremeOpp = Adjust(lights: -500, darks: 500, whites: -500, blacks: 500).zoneAdjust
        var prevPos: Float = -1
        var prevNeg: Float = -1
        var prevOpp: Float = -1
        for i in stride(from: 0, through: 4095, by: 16) {
            let v = Float(i)
            let p = Colour.applyZoneAdjust((v, v, v), zone: extremePos).0
            let n = Colour.applyZoneAdjust((v, v, v), zone: extremeNeg).0
            let o = Colour.applyZoneAdjust((v, v, v), zone: extremeOpp).0
            #expect(p >= prevPos)
            #expect(n >= prevNeg)
            #expect(o >= prevOpp)
            prevPos = p
            prevNeg = n
            prevOpp = o
        }

        // Zone isolation: lights leaves deep shadows unchanged; darks leaves bright highlights unchanged;
        // whites and blacks leave midtone pivot (1550) completely untouched.
        let lightsOnly = Adjust(lights: 150).zoneAdjust
        let darkOut = Colour.applyZoneAdjust((600, 600, 600), zone: lightsOnly)
        let hiOut = Colour.applyZoneAdjust((2200, 2200, 2200), zone: lightsOnly)
        #expect(abs(darkOut.0 - 600) < 0.01)
        #expect(hiOut.0 > 2280)

        let darksOnly = Adjust(darks: 150).zoneAdjust
        let shOut = Colour.applyZoneAdjust((600, 600, 600), zone: darksOnly)
        let hiUntouched = Colour.applyZoneAdjust((2200, 2200, 2200), zone: darksOnly)
        #expect(shOut.0 > 680)
        #expect(abs(hiUntouched.0 - 2200) < 0.01)

        let whitesOnly = Adjust(whites: 150).zoneAdjust
        let midUntouchedW = Colour.applyZoneAdjust((1550, 1550, 1550), zone: whitesOnly)
        let whiteOut = Colour.applyZoneAdjust((2200, 2200, 2200), zone: whitesOnly)
        #expect(abs(midUntouchedW.0 - 1550) < 0.01)
        #expect(whiteOut.0 > 2300)

        let blacksOnly = Adjust(blacks: -150).zoneAdjust
        let midUntouchedB = Colour.applyZoneAdjust((1550, 1550, 1550), zone: blacksOnly)
        let blkOut = Colour.applyZoneAdjust((950, 950, 950), zone: blacksOnly)
        #expect(abs(midUntouchedB.0 - 1550) < 0.01)
        #expect(blkOut.0 < 860)

        // Shadow color toe protection: deep black (0..450) resists tinting
        let shCol = Adjust(shadowRed: 80, shadowGreen: -40, shadowBlue: -40).zoneAdjust
        let blackOut = Colour.applyZoneAdjust((0, 0, 0), zone: shCol)
        #expect(blackOut.0 == 0 && blackOut.1 == 0 && blackOut.2 == 0)
        let toeOut = Colour.applyZoneAdjust((300, 300, 300), zone: shCol)
        #expect(abs(toeOut.0 - toeOut.1) < 1.0)
        let midShOut = Colour.applyZoneAdjust((800, 800, 800), zone: shCol)
        #expect(midShOut.0 - midShOut.1 > 40.0)

        // Highlight color rolloff: very bright highlights attenuate tint compared to upper mids
        let hiCol = Adjust(highlightRed: 80, highlightGreen: -40, highlightBlue: -40).zoneAdjust
        let upperMidOut = Colour.applyZoneAdjust((2100, 2100, 2100), zone: hiCol)
        let nearClipOut = Colour.applyZoneAdjust((3200, 3200, 3200), zone: hiCol)
        #expect((upperMidOut.0 - upperMidOut.1) > (nearClipOut.0 - nearClipOut.1))
    }

    @Test func applyZoneAdjustSoftHighlightRolloffAndParity() {
        // 1. Saturated highlight under strong positive lights + whites stays < 4095 and preserves RPD chroma differences
        let strongPos = Adjust(lights: 250, whites: 200).zoneAdjust
        let satHi: (Float, Float, Float) = (3600, 2900, 2200)
        let out = Colour.applyZoneAdjust(satHi, zone: strongPos)
        #expect(out.0 < 4095.0 && out.1 < 4095.0 && out.2 < 4095.0)
        #expect(out.0 > satHi.0)
        #expect(abs((out.0 - out.1) - (3600.0 - 2900.0)) < 1e-3)
        #expect(abs((out.1 - out.2) - (2900.0 - 2200.0)) < 1e-3)

        // 2. Specular white under highlight color stays neutral instead of tinting cyan
        let hiCol = Adjust(highlightRed: 80, highlightGreen: -40, highlightBlue: -40).zoneAdjust
        let specOut = Colour.applyZoneAdjust((4095, 4095, 4095), zone: hiCol)
        #expect(specOut.0 == 4095.0 && specOut.1 == 4095.0 && specOut.2 == 4095.0)

        // 3. Oklab.applyZoneAdjustRPD matches Colour.applyZoneAdjust within 1e-4 on saturated highlights
        let combined = Adjust(
            lights: 250, whites: 200,
            highlightRed: 80, highlightGreen: -40, highlightBlue: -40
        ).zoneAdjust
        for sample in [(3600.0 as Float, 2900.0 as Float, 2200.0 as Float), (3950.0, 3400.0, 2800.0)] {
            for z in [strongPos, hiCol, combined] {
                let lhs = Oklab.applyZoneAdjustRPD(sample, zone: z)
                let rhs = Colour.applyZoneAdjust(sample, zone: z)
                #expect(abs(lhs.0 - rhs.0) < 1e-4)
                #expect(abs(lhs.1 - rhs.1) < 1e-4)
                #expect(abs(lhs.2 - rhs.2) < 1e-4)
            }
        }
    }

    @Test(.enabled(if: MetalEngine.shared != nil))
    func zoneAdjustSoftShoulderCpuGpuParity() throws {
        _ = try #require(MetalEngine.shared)
        let w = 800, h = 640 // >= 500_000 px to engage full-frame Metal paths
        var data = [UInt16](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            let by = (y / 16) * 200
            for x in 0..<w {
                let p = (y * w + x) * 3
                let bx = (x / 16) * 220
                let base = min(40000, 10000 + ((bx + by) % 26000))
                data[p] = UInt16(base)
                data[p + 1] = UInt16(min(60000, base + 4000))
                data[p + 2] = UInt16(min(60000, base + 9000))
            }
        }
        let rgb = ImageU16(rows: h, cols: w, channels: 3, data: data)
        let lut = Colour.cachedC41Lut
        let mat = Colour.psi24NegMatrixDefault()
        let tblData = try PakonImageResources.loadData("rpd.srgb52.u8")
        let table = try Table3D.fromU8(n: 52, bytes: tblData)
        let adj = Adjust(
            lights: 250, whites: 200,
            highlightRed: 80, highlightGreen: -40, highlightBlue: -40
        )

        let cpu = Colour.renderOemScp(rgb: rgb, matrix: mat, lut: lut, table: table, adj: adj, preferGPU: false)
        let gpu = Colour.renderOemScp(rgb: rgb, matrix: mat, lut: lut, table: table, adj: adj, preferGPU: true)
        var maxDiff = 0
        for i in 0..<cpu.data.count {
            maxDiff = max(maxDiff, abs(Int(cpu.data[i]) - Int(gpu.data[i])))
        }
        #expect(maxDiff <= 2, "Soft-shoulder zoneAdjust CPU/GPU maxDiff=\(maxDiff)")
    }

    @Test(.enabled(if: MetalEngine.shared != nil))
    func zoneAdjustCpuGpuParity() throws {
        _ = try #require(MetalEngine.shared)
        let w = 800, h = 640 // >= 500_000 px to engage full-frame Metal paths
        var data = [UInt16](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            let by = (y / 16) * 1800
            for x in 0..<w {
                let p = (y * w + x) * 3
                let bx = (x / 16) * 2400
                let grain = ((x * 7 + y * 13) % 5) * 20
                data[p] = UInt16(10000 + (bx + by) % 45000 + grain)
                data[p + 1] = UInt16(9000 + (bx + by) % 45000 + grain)
                data[p + 2] = UInt16(8000 + (bx + by) % 45000 + grain)
            }
        }
        let rgb = ImageU16(rows: h, cols: w, channels: 3, data: data)
        let lut = Colour.cachedC41Lut
        let mat = Colour.psi24NegMatrixDefault()
        let tblData = try PakonImageResources.loadData("rpd.srgb52.u8")
        let table = try Table3D.fromU8(n: 52, bytes: tblData)
        let zoneAdj = Adjust(
            red: 15, green: -5, blue: -10,
            brightness: 45, contrast: 60,
            lights: 85, darks: -55, whites: 70, blacks: -65,
            highlightRed: 25, highlightGreen: 5, highlightBlue: -30,
            shadowRed: -15, shadowGreen: 20, shadowBlue: -5
        )
        let zoneSharpAdj = Adjust(
            red: 15, green: -5, blue: -10,
            brightness: 45, contrast: 60, sharpness: 67,
            lights: 85, darks: -55, whites: 70, blacks: -65,
            highlightRed: 25, highlightGreen: 5, highlightBlue: -30,
            shadowRed: -15, shadowGreen: 20, shadowBlue: -5
        )

        func maxDiff(_ a: ImageU16, _ b: ImageU16) -> Int {
            var m = 0
            for i in 0..<a.data.count {
                m = max(m, abs(Int(a.data[i]) - Int(b.data[i])))
            }
            return m
        }

        // 1. renderOemScp fast path (no nra, no tone, sharp=0)
        let cpuFast = Colour.renderOemScp(rgb: rgb, matrix: mat, lut: lut, table: table, adj: zoneAdj, preferGPU: false)
        let gpuFast = Colour.renderOemScp(rgb: rgb, matrix: mat, lut: lut, table: table, adj: zoneAdj, preferGPU: true)
        #expect(maxDiff(cpuFast, gpuFast) <= 4)

        // 2. renderOemScp full path (sharp > 0)
        let cpuFull = Colour.renderOemScp(rgb: rgb, matrix: mat, lut: lut, table: table, adj: zoneSharpAdj, preferGPU: false)
        let gpuFull = Colour.renderOemScp(rgb: rgb, matrix: mat, lut: lut, table: table, adj: zoneSharpAdj, preferGPU: true)
        #expect(maxDiff(cpuFull, gpuFull) <= 4)

        // 2b. Negative lights & whites + positive blacks CPU/GPU parity
        let zoneNegAdj = Adjust(
            red: 15, green: -5, blue: -10,
            brightness: 45, contrast: 60,
            lights: -140, darks: -55, whites: -120, blacks: 80,
            highlightRed: 25, highlightGreen: 5, highlightBlue: -30,
            shadowRed: -15, shadowGreen: 20, shadowBlue: -5
        )
        let cpuNeg = Colour.renderOemScp(rgb: rgb, matrix: mat, lut: lut, table: table, adj: zoneNegAdj, preferGPU: false)
        let gpuNeg = Colour.renderOemScp(rgb: rgb, matrix: mat, lut: lut, table: table, adj: zoneNegAdj, preferGPU: true)
        #expect(maxDiff(cpuNeg, gpuNeg) <= 4)

        // 3. renderOemScp deferred PFD tone (with NRA, matching metalHybridDeferToneParity)
        let identityTone = (0..<4096).map { Float($0) }
        let nra = try makeTestNra()
        let cpuPfd = Colour.renderOemScp(rgb: rgb, matrix: mat, lut: lut, table: table, tone: .pfd(identityTone), nra: nra, adj: zoneSharpAdj, preferGPU: false)
        let gpuPfd = Colour.renderOemScp(rgb: rgb, matrix: mat, lut: lut, table: table, tone: .pfd(identityTone), nra: nra, adj: zoneSharpAdj, preferGPU: true)
        #expect(maxDiff(cpuPfd, gpuPfd) <= 4)

        // 4. renderFromPostNraBase (.point and .pfd)
        let postBase = Colour.computePostNraBase(rgb: rgb, matrix: mat, lut: lut, nra: nil, preferGPU: false)
        let cpuPostPt = Colour.renderFromPostNraBase(base: postBase, rows: h, cols: w, table: table, tone: .point(identityTone), adj: zoneSharpAdj, preferGPU: false)
        let gpuPostPt = Colour.renderFromPostNraBase(base: postBase, rows: h, cols: w, table: table, tone: .point(identityTone), adj: zoneSharpAdj, preferGPU: true)
        #expect(maxDiff(cpuPostPt, gpuPostPt) <= 4)

        let cpuPostPfd = Colour.renderFromPostNraBase(base: postBase, rows: h, cols: w, table: table, tone: .pfd(identityTone), adj: zoneSharpAdj, preferGPU: false)
        let gpuPostPfd = Colour.renderFromPostNraBase(base: postBase, rows: h, cols: w, table: table, tone: .pfd(identityTone), adj: zoneSharpAdj, preferGPU: true)
        #expect(maxDiff(cpuPostPfd, gpuPostPfd) <= 4)

        // 5. Slide.renderSlideAdjusted (sharp == 0)
        _ = try TestFixtures.profile("ColRevLut1.pf")
        let profilesDir = TestFixtures.repoRoot.appendingPathComponent("profiles")
        let sp = try SlidePath.load(posMatrix: Colour.posMatrixDefault(), profilesDir: profilesDir)
        let cpuSlide = Slide.renderSlideAdjusted(rgb: rgb, slidePath: sp, adj: zoneAdj, table: sp.romm, preferGPU: false)
        let gpuSlide = Slide.renderSlideAdjusted(rgb: rgb, slidePath: sp, adj: zoneAdj, table: sp.romm, preferGPU: true)
        #expect(maxDiff(cpuSlide, gpuSlide) <= 5)
    }

    @Test func autoGradeSceneUnderstandingAndAntiMagenta() {
        // 1. Bright cloud + blue sky + dark tree silhouette (Saastal Frame 12 archetype)
        let cloudImg = Self.makeAutoGradeImage(width: 120, height: 120) { x, y in
            if y < 38 && x < 70 {
                return (62, 108, 148) // pale blue alpine sky
            } else if y > 90 && (x % 9 < 5) {
                return (18, 16, 15) // dark silhouetted larch trees
            } else {
                let v = UInt8(min(210, 150 + ((x + y) % 52)))
                return (v, v, v) // bright neutral clouds
            }
        }
        let cloudStats = AutoGrade.analyze(image: cloudImg)
        #expect(AutoGrade.understandScene(cloudStats).kind == .brightCloudOrSnow)
        let cloudRes = AutoGrade.solve(frames: [(index: 11, stats: cloudStats)], isGrey: false)[11]!
        #expect(cloudRes.brightness > 0)
        #expect(cloudRes.lights > 0)
        #expect(cloudRes.whites > 0)
        #expect(cloudRes.contrast <= 85)
        #expect(cloudRes.green >= 0) // sky must not pull clouds magenta
        #expect(cloudRes.red + cloudRes.green + cloudRes.blue == 0)
        #expect(cloudRes.highlightRed + cloudRes.highlightGreen + cloudRes.highlightBlue == 0)
        #expect(cloudRes.shadowRed + cloudRes.shadowGreen + cloudRes.shadowBlue == 0)

        // 2. High-key snow scene
        let snowStats = AutoGrade.FrameStats(
            y02: 12, y25: 110, y50: 180, y75: 205, y95: 228, y98: 234, y99: 240,
            brightNeutralFrac: 0.55, darkFrac: 0.05
        )
        #expect(AutoGrade.understandScene(snowStats).kind == .brightCloudOrSnow)
        let snowRes = AutoGrade.solve(frames: [(index: 0, stats: snowStats)], isGrey: false)[0]!
        #expect(snowRes.brightness >= -30) // no harsh midtone crush

        // 3. Low-key shadow scene (grounded mood preservation — no automatic shadow/black lift)
        let lowKeyStats = AutoGrade.FrameStats(
            y02: 2, y25: 15, y50: 45, y75: 85, y95: 155, y98: 180, y99: 195,
            darkFrac: 0.52
        )
        #expect(AutoGrade.understandScene(lowKeyStats).kind == .lowKeyShadow)
        let lowKeyRes = AutoGrade.solve(frames: [(index: 0, stats: lowKeyStats)], isGrey: false)[0]!
        #expect(lowKeyRes.darks <= 20)
        #expect(lowKeyRes.blacks >= 0 && lowKeyRes.blacks <= 20)
        #expect(lowKeyRes.whites > 0)

        // 4. Backlit silhouette scene (restrained lift, deep silhouettes preserved)
        let backlitStats = AutoGrade.FrameStats(
            y02: 2, y25: 18, y50: 88, y75: 165, y95: 228, y98: 238, y99: 245,
            darkFrac: 0.34, upperHalfMeanY: 170, lowerHalfMeanY: 55
        )
        #expect(AutoGrade.understandScene(backlitStats).kind == .backlitSilhouette)
        let backlitRes = AutoGrade.solve(frames: [(index: 0, stats: backlitStats)], isGrey: false)[0]!
        #expect(backlitRes.darks >= 0 && backlitRes.darks <= 25)
        #expect(backlitRes.lights <= 0)
        #expect(backlitRes.blacks <= 0)

        // 5. Default profile remains anti-magenta (green >= 0) on a neutral image, and B&W zeros all 9 color fields
        let neutralImg = Self.makeAutoGradeImage { x, y in
            let v = UInt8(45 + ((x + y) * 165) / 198)
            return (v, v, v)
        }
        let nStats = AutoGrade.analyze(image: neutralImg)
        let res = AutoGrade.solve(frames: [(index: 0, stats: nStats)], isGrey: false)[0]!
        #expect(res.red >= 0 && res.blue <= 0)
        #expect(res.green >= 0)
        #expect(res.highlightRed + res.highlightGreen + res.highlightBlue == 0)
        #expect(res.shadowRed + res.shadowGreen + res.shadowBlue == 0)

        let bw = AutoGrade.solve(frames: [(index: 0, stats: nStats)], isGrey: true)[0]!
        #expect(bw.red == 0 && bw.green == 0 && bw.blue == 0)
        #expect(bw.highlightRed == 0 && bw.highlightGreen == 0 && bw.highlightBlue == 0)
        #expect(bw.shadowRed == 0 && bw.shadowGreen == 0 && bw.shadowBlue == 0)
        #expect(bw.saturation == 0)

        // 6. Warm sunlit golden-foliage outdoor frame stays .standard (not misclassified as brightCloudOrSnow)
        // Account for 6% border inset so dark foreground (~y02=24) and bright edge (~y98=252) are inside the ROI.
        let foliageImg = Self.makeAutoGradeImage(width: 120, height: 120) { x, y in
            let t = Double(x + y) / 238.0
            if y >= 96 {
                return (24, 22, 18) // dark foreground anchor (~14% of ROI, y02=24)
            } else if y < 22 && x < 65 {
                return (252, 250, 245) // bright specular edge (~7% of ROI, y98=252)
            } else if t < 0.25 {
                return (120, 106, 88)
            } else {
                return (186, 166, 144) // warm sunlit golden foliage
            }
        }
        let foliageStats = AutoGrade.analyze(image: foliageImg)
        #expect(AutoGrade.understandScene(foliageStats).kind == .standard)
        let foliageRes = AutoGrade.solve(frames: [(index: 0, stats: foliageStats)], isGrey: false)[0]!
        #expect(foliageRes.lights < 0)
        #expect(foliageRes.darks < 0)
        #expect(foliageRes.whites < 0)
        #expect(foliageRes.blacks < 0)
        // Already spanning 24...252 (span=228): avoid forcing >= +60 extra contrast on top of Kodak's RA-4 LUT so highlights stay protected.
        #expect(foliageRes.contrast >= 0 && foliageRes.contrast <= 60)
        #expect(foliageRes.saturation >= 2)

        // 7. Cyan-green highlight crossover (neutral midtones, green-cyan highlights) cancels green in highlights
        let crossoverImg = Self.makeAutoGradeImage(width: 120, height: 120) { _, y in
            if y < 48 {
                return (206, 224, 218) // cyan-green highlight fog/clouds
            } else if y < 96 {
                return (122, 122, 122) // neutral midtones
            } else {
                return (34, 34, 34) // neutral dark foreground
            }
        }
        let crossStats = AutoGrade.analyze(image: crossoverImg)
        let crossRes = AutoGrade.solve(frames: [(index: 0, stats: crossStats)], isGrey: false)[0]!
        #expect(crossRes.highlightRed > 0)
        #expect(crossRes.highlightGreen < 0)
        #expect(crossRes.highlightRed + crossRes.highlightGreen + crossRes.highlightBlue == 0)
    }

    @Test func labColorPunchVibranceNeutralProtectionAndDyeDensity() {
        func labMetrics(_ srgb: (Float, Float, Float)) -> (L: Float, C: Float) {
            let lab = ICC.srgbToLab(srgb)
            let L = lab.0 * (65535.0 / 65280.0 * 100.0)
            let a = lab.1 * (65535.0 / 256.0) - 128.0
            let b = lab.2 * (65535.0 / 256.0) - 128.0
            return (L, hypotf(a, b))
        }

        // Muted gold receives >= 35% chroma boost at sat=+3
        let mutedGold: (Float, Float, Float) = (0.72, 0.62, 0.45)
        let goldInLab = ICC.srgbToLab(mutedGold)
        let goldInM = labMetrics(mutedGold)
        let goldOut = ICC.labToSrgb(ICC.applyLabColorPunch(goldInLab, saturation: 3))
        let goldOutM = labMetrics(goldOut)
        #expect(goldOutM.C >= goldInM.C * 1.35)

        // Neutral grey stays neutral (< 0.005 channel spread)
        let grey: (Float, Float, Float) = (0.50, 0.50, 0.50)
        let greyOut = ICC.labToSrgb(ICC.applyLabColorPunch(ICC.srgbToLab(grey), saturation: 3))
        #expect(abs(greyOut.0 - greyOut.1) < 0.005)
        #expect(abs(greyOut.1 - greyOut.2) < 0.005)
        #expect(abs(greyOut.0 - grey.0) < 0.005)

        // Near-white highlights with faint tint are protected from chroma amplification at sat=+3
        let paleMist: (Float, Float, Float) = (0.85, 0.88, 0.86)
        let mistInM = labMetrics(paleMist)
        let mistOut = ICC.labToSrgb(ICC.applyLabColorPunch(ICC.srgbToLab(paleMist), saturation: 3))
        let mistOutM = labMetrics(mistOut)
        #expect(mistOutM.C <= mistInM.C * 1.15)

        // Saturated sky blue deepens slightly via RA-4 dye density (L <= input L)
        let skyBlue: (Float, Float, Float) = (0.20, 0.48, 0.85)
        let skyInLab = ICC.srgbToLab(skyBlue)
        let skyInM = labMetrics(skyBlue)
        let skyOutLab = ICC.applyLabColorPunch(skyInLab, saturation: 3)
        let skyOutL = skyOutLab.0 * (65535.0 / 65280.0 * 100.0)
        #expect(skyOutL <= skyInM.L)

        // Negative saturation desaturates
        let goldNeg = ICC.labToSrgb(ICC.applyLabColorPunch(goldInLab, saturation: -3))
        #expect(labMetrics(goldNeg).C < goldInM.C * 0.60)

        // Two-stage negative lights shoulder pulls RPD 2700 down >300 RPD (to ~2396) and stays monotonic across 0...4095
        let negZone = Adjust(lights: -250).zoneAdjust
        let pulled = Colour.applyZoneAdjust((2700, 2700, 2700), zone: negZone)
        #expect(pulled.0 < 2410.0)
        var prev: Float = -1.0
        for code in 0...4095 {
            let v = Float(code)
            let o = Colour.applyZoneAdjust((v, v, v), zone: negZone).0
            #expect(o >= prev)
            prev = o
        }
    }

    @Test func verticalIRLag0AlignmentInRegisterFusedAndOffsets() {
        let width = 8
        let rowSamples = width * 4
        let lines = 24
        var samples = [UInt16](repeating: 0, count: lines * rowSamples)
        for y in 0..<lines {
            let base = y * rowSamples
            for x in 0..<width {
                samples[base + 3 * x] = UInt16(1000 + y * 100)
                samples[base + 3 * x + 1] = UInt16(2000 + y * 100)
                samples[base + 3 * x + 2] = UInt16(3000 + y * 100)
                // Encode exact raw row index into the IR lane
                samples[base + 3 * width + x] = UInt16(5000 + y * 200)
            }
        }
        let irGain = [Float](repeating: 1.0, count: width)
        let irBias = [Float](repeating: 0.0, count: width)
        let leads = Leads(g: 3, b: 1) // gm = lag0 = 3, glo = 0, outRows = 21
        let lag0 = 3

        let (rgb, irOpt) = samples.withUnsafeBufferPointer { buf in
            Decode.registerFused(
                samples: buf,
                lines: lines,
                rowSamples: rowSamples,
                width: width,
                marker: 0,
                leads: leads,
                flat: nil,
                irGain: irGain,
                irBias: irBias
            )
        }
        guard let ir = irOpt else {
            Issue.record("expected IR plane from registerFused")
            return
        }
        #expect(rgb.rows == lines - 3)
        #expect(ir.rows == lines - 3)
        for i in 0..<ir.rows {
            let expectedRawRow = lag0 + i
            #expect(rgb[i, 0, 0] == UInt16(1000 + expectedRawRow * 100))
            #expect(ir[i, 0] == UInt16(5000 + expectedRawRow * 200))
        }

        // Same invariant on registerOffsetsFused
        let offsets = (0..<lines).map { $0 * rowSamples * 2 }
        let rawData = samples.withUnsafeBytes { Data($0) }
        let (rgbOff, irOffOpt) = rawData.withUnsafeBytes { bytes in
            Decode.registerOffsetsFused(
                rawBytes: bytes,
                offsets: offsets,
                width: width,
                leads: leads,
                flat: nil,
                irGain: irGain,
                irBias: irBias
            )
        }
        guard let irOff = irOffOpt else {
            Issue.record("expected IR plane from registerOffsetsFused")
            return
        }
        #expect(rgbOff == rgb)
        #expect(irOff == ir)
    }

    @Test func streamBuildProducesByteIdenticalNpy() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-stream-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let width = 16
        let rowSamples = width * 4
        let lines = 64
        var samples = [UInt16](repeating: 0, count: lines * rowSamples)
        for y in 0..<lines {
            let base = y * rowSamples
            for x in 0..<width {
                let r = UInt16(8000 + ((y * 173 + x * 31) % 30000)) & ~1
                let g = UInt16(9000 + ((y * 131 + x * 47) % 30000)) & ~1
                let b = UInt16(10000 + ((y * 97 + x * 59) % 30000)) & ~1
                samples[base + 3 * x] = (x == 0) ? (r | 1) : r
                samples[base + 3 * x + 1] = g
                samples[base + 3 * x + 2] = b
                samples[base + 3 * width + x] = UInt16(15000 + ((y * 211 + x * 23) % 25000)) & ~1
            }
        }
        let rawURL = dir.appendingPathComponent("roll.raw")
        try samples.withUnsafeBytes { Data($0) }.write(to: rawURL)

        let flatJson = FlatJson(
            line_px: width,
            px0: 0,
            black_px: 0,
            dark: [[Double]](repeating: [Double](repeating: 300.0, count: width), count: 3),
            bright: [[Double]](repeating: [Double](repeating: 35000.0, count: width), count: 4),
            row_samples: rowSamples,
            ir_lane: true
        )
        let flatURL = rawURL.appendingPathExtension("flat.json")
        try JSONEncoder().encode(flatJson).write(to: flatURL)

        let opts = RibbonOptions(layout: RowLayout(rowSamples: rowSamples, irLane: true), noFlat: false)
        let built = try RibbonBuilder.build(rawURL: rawURL, options: opts) { _, _ in }
        let buildRibURL = dir.appendingPathComponent("build_ribbon.npy")
        let buildIrURL = dir.appendingPathComponent("build_ir.npy")
        try Npy.writeImageU16(buildRibURL, built.rgb)
        if let ir = built.ir {
            try Npy.writePlaneU16(buildIrURL, ir)
        }

        let streamRibURL = dir.appendingPathComponent("stream_ribbon.npy")
        let streamIrURL = dir.appendingPathComponent("stream_ir.npy")
        let streamNoiseURL = dir.appendingPathComponent("stream_noise.npy")
        let streamed = try RibbonBuilder.streamBuild(
            rawURL: rawURL,
            options: opts,
            ribbonFile: streamRibURL,
            irFile: streamIrURL,
            irNoiseFile: streamNoiseURL,
            chunkRows: 7
        ) { _, _ in }

        #expect(streamed.rows == built.rgb.rows)
        #expect(streamed.cols == built.rgb.cols)
        #expect(streamed.hasIR == (built.ir != nil))
        #expect(try Data(contentsOf: streamRibURL) == Data(contentsOf: buildRibURL))
        #expect(try Data(contentsOf: streamIrURL) == Data(contentsOf: buildIrURL))
        #expect(FileManager.default.fileExists(atPath: streamNoiseURL.path))
    }

    @Test func iceHealsInteriorWideTransportScratchAndKeepsBorderSuppressed() {
        #expect(ICE.borderMargin(size: 100) == 8)
        #expect(ICE.borderMargin(size: 2000) == 60)

        let (h, w) = (80, 200)
        var raw = ImageU16(rows: h, cols: w, channels: 3)
        var ir = PlaneU16(rows: h, cols: w)
        for y in 0..<h {
            for x in 0..<w {
                let isLeftBorder = x < 6 // inside outer 3% margin (marginX = 8)
                let isInteriorScratch = (x >= 94 && x < 106) // 12-px wide longitudinal scratch
                let p = (y * w + x) * 3
                if isLeftBorder {
                    raw.data[p] = 2000; raw.data[p + 1] = 2000; raw.data[p + 2] = 2000
                    ir[y, x] = 2000
                } else if isInteriorScratch {
                    raw.data[p] = 4300; raw.data[p + 1] = 3300; raw.data[p + 2] = 2300
                    ir[y, x] = 2000
                } else {
                    raw.data[p] = 28300; raw.data[p + 1] = 22300; raw.data[p + 2] = 16300
                    ir[y, x] = 45000
                }
            }
        }
        let colNoise = [Float](repeating: 1.0, count: w)
        let (cleaned, mask) = ICE.cleanFrame(raw: raw, ir: ir, irNoise: colNoise, dpi: 2117, preferGPU: false, needMask: true)

        // Left border inside outer 3% margin must stay suppressed (not healed)
        #expect(!mask[40 * w + 2])
        #expect(cleaned[40, 2, 0] == 2000)

        // 12-px interior transport scratch must be detected and healed without dark halo
        for x in 94..<106 {
            #expect(mask[40 * w + x], "expected scratch pixel x=\(x) to be masked")
            #expect(cleaned[40, x, 0] > 25000, "expected scratch pixel x=\(x) healed, got \(cleaned[40, x, 0])")
        }
    }

    @Test func iceSlideModeSuppressesBrightHighlightIrDip() {
        let (h, w) = (40, 40)
        var rgb = ImageF32(rows: h, cols: w, channels: 3)
        var ir = PlaneF32(rows: h, cols: w)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 3
                // Bright slide highlight
                rgb.data[p] = 56000; rgb.data[p + 1] = 56000; rgb.data[p + 2] = 56000
                if y == 20 && x == 20 {
                    // ~7% IR dip characteristic of E-6 dye transmittance
                    ir[y, x] = 56000 * 0.93
                } else if y == 10 && x == 10 {
                    // Real opaque dust speck
                    ir[y, x] = 8000
                } else {
                    ir[y, x] = 56000
                }
            }
        }
        let colNoise = [Float](repeating: 1.0, count: w)
        let (_, maskNeg) = ICE.cleanCPU(rgb: rgb, ir: ir, dpi: 2117, metering: ICE.pakonMetering, colNoise: colNoise, isSlide: false)
        let (_, maskSlide) = ICE.cleanCPU(rgb: rgb, ir: ir, dpi: 2117, metering: ICE.pakonMetering, colNoise: colNoise, isSlide: true)

        // Non-slide mode triggers on the 7% IR dip; slide mode suppresses it
        #expect(maskNeg[20 * w + 20])
        #expect(!maskSlide[20 * w + 20])
        // Real dust speck is still healed in slide mode
        #expect(maskSlide[10 * w + 10])
    }

    @Test func filmClassifierDoesNotMisclassifyFlatSilverBWAsBwc41() {
        let (h, w) = (64, 64)

        // 1. Flat/low-contrast foggy silver-halide B&W with modest correlated IR attenuation (~12% span)
        var silverRgb = ImageU16(rows: h, cols: w, channels: 3)
        var silverIr = PlaneU16(rows: h, cols: w)
        for y in 0..<h {
            let t = Float(y) / Float(h - 1)
            let lum = UInt16(18000.0 + 4000.0 * t) // ~18% visible contrast
            let irVal = UInt16(30000.0 + 3600.0 * t) // ~11% IR span, strongly correlated with visible
            for x in 0..<w {
                silverRgb[y, x, 0] = lum
                silverRgb[y, x, 1] = lum
                silverRgb[y, x, 2] = lum
                silverIr[y, x] = irVal
            }
        }
        #expect(FilmClassifier.inferFilmKind(rgb: silverRgb, irLane: true, ir: silverIr) == .bw)

        // 2. Normal-contrast dye-based C-41 B&W (XP2/BW400CN): strong visible contrast, flat IR
        var dyeRgb = ImageU16(rows: h, cols: w, channels: 3)
        var dyeIr = PlaneU16(rows: h, cols: w)
        for y in 0..<h {
            let t = Float(y) / Float(h - 1)
            let lum = UInt16(6000.0 + 34000.0 * t)
            for x in 0..<w {
                dyeRgb[y, x, 0] = lum
                dyeRgb[y, x, 1] = lum
                dyeRgb[y, x, 2] = lum
                dyeIr[y, x] = 45000 // completely flat, IR-transparent dye
            }
        }
        #expect(FilmClassifier.inferFilmKind(rgb: dyeRgb, irLane: true, ir: dyeIr) == .bwc41)
    }

    @Test("MappedRibbonU16 validates dtype/shape/overflow/bounds and matches ImageU16 bit-for-bit across RibbonU16Source algorithms")
    func mappedRibbonU16ValidationAndRibbonU16SourceParity() throws {
        // 1. Validation rejections
        let dummyData = Data(repeating: 0, count: 64)
        #expect(throws: Error.self) {
            _ = try MappedRibbonU16(NpyArray(descr: "<f4", shape: [2, 2, 3], data: dummyData, payloadOffset: 0))
        }
        #expect(throws: Error.self) {
            _ = try MappedRibbonU16(NpyArray(descr: ">u2", shape: [2, 2, 3], data: dummyData, payloadOffset: 0))
        }
        #expect(throws: Error.self) {
            _ = try MappedRibbonU16(NpyArray(descr: "<u2", shape: [2, 2], data: dummyData, payloadOffset: 0))
        }
        #expect(throws: Error.self) {
            _ = try MappedRibbonU16(NpyArray(descr: "<u2", shape: [-1, 2, 3], data: dummyData, payloadOffset: 0))
        }
        #expect(throws: Error.self) {
            _ = try MappedRibbonU16(NpyArray(descr: "<u2", shape: [Int.max / 2, 4, 3], data: dummyData, payloadOffset: 0))
        }
        #expect(throws: Error.self) {
            // Needs 4 * 4 * 3 * 2 = 96 bytes, only 64 available
            _ = try MappedRibbonU16(NpyArray(descr: "<u2", shape: [4, 4, 3], data: dummyData, payloadOffset: 0))
        }
        #expect(throws: Error.self) {
            _ = try MappedRibbonU16(NpyArray(descr: "<u2", shape: [2, 2, 3], data: dummyData, payloadOffset: -1))
        }
        #expect(throws: Error.self) {
            _ = try MappedRibbonU16(NpyArray(descr: "<u2", shape: [0, 2, 3], data: dummyData, payloadOffset: 65))
        }

        // Accepts "|u2" and 0-row ribbons
        let pipeValid = try MappedRibbonU16(NpyArray(descr: "|u2", shape: [2, 2, 3], data: dummyData, payloadOffset: 0))
        #expect(pipeValid.rows == 2 && pipeValid.cols == 2 && pipeValid.channels == 3)
        let emptyValid = try MappedRibbonU16(NpyArray(descr: "<u2", shape: [0, 8, 3], data: Data(), payloadOffset: 0))
        #expect(emptyValid.rows == 0 && emptyValid.cols == 8 && emptyValid.channels == 3)

        // 2. Bit-exact parity between ImageU16 and MappedRibbonU16
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-ribbon-src-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let rows = 360, cols = 64
        var img = ImageU16(rows: rows, cols: cols, channels: 3)
        for y in 0..<rows {
            for x in 0..<cols {
                if y < 25 {
                    // Open gate
                    img[y, x, 0] = 62000; img[y, x, 1] = 62000; img[y, x, 2] = 62000
                } else if y < 90 {
                    // Clear film leader
                    img[y, x, 0] = 44000; img[y, x, 1] = 35000; img[y, x, 2] = 27000
                } else if y < 190 || (y >= 220 && y < 320) {
                    // Exposed frames with spatial gradient
                    let localY = (y < 190) ? (y - 90) : (y - 220)
                    img[y, x, 0] = UInt16(12000 + localY * 120 + x * 40)
                    img[y, x, 1] = UInt16(6000 + localY * 220 + x * 70)
                    img[y, x, 2] = UInt16(4000 + localY * 240 + x * 80)
                } else {
                    // Interframe gap
                    img[y, x, 0] = 43500; img[y, x, 1] = 34500; img[y, x, 2] = 26500
                }
            }
        }
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, img)
        let npy = try Npy.mapRead(ribURL)
        let mapped = try MappedRibbonU16(npy)

        // Downsampling & shrink parity
        #expect(img.downsampleBoxAvg(step: 1) == mapped.downsampleBoxAvg(step: 1))
        #expect(img.downsampleBoxAvg(step: 2) == mapped.downsampleBoxAvg(step: 2))
        #expect(img.downsampleBoxAvg(step: 3) == mapped.downsampleBoxAvg(step: 3))
        #expect(img.shrinkBoxAvg(maxPx: 90) == mapped.shrinkBoxAvg(maxPx: 90))
        #expect(RollEngine.downsampleBoxAvg(img, step: 3) == (try RollEngine.downsampleBoxAvg(mapped: npy, step: 3)))

        // Framing & Strips parity
        #expect(Framing.rowMeanBin(ribbon: img, row: 110, positive: false) == Framing.rowMeanBin(mapped: npy, row: 110, positive: false))
        #expect(Framing.profile(ribbon: img, block: 4, positive: false) == Framing.profile(mapped: npy, block: 4, positive: false))
        let gridImg = Framing.frameGrid(ribbon: img, positive: false, format: .full)
        let gridMap = Framing.frameGrid(mapped: npy, positive: false, format: .full)
        #expect(gridImg.starts == gridMap.starts && gridImg.length == gridMap.length && gridImg.pitch == gridMap.pitch)
        let strips = [StripInfo(start: 0, end: rows, fed: 1)]
        let fsImg = Strips.frameStrips(rgb: img, strips: strips, positive: false, format: .full)
        let fsMap = Strips.frameStrips(mapped: npy, strips: strips, positive: false, format: .full)
        #expect(fsImg.starts == fsMap.starts && fsImg.length == fsMap.length && fsImg.pitch == fsMap.pitch)

        // RollEngine analysis parity
        let frameRows = [(90, 190), (220, 320)]
        #expect(RollEngine.dmin(img) == RollEngine.dmin(mapped: npy))
        #expect(RollEngine.filmBase(rgb: img, firstFrame: 90, rowsPerMm: 10.0) == RollEngine.filmBase(mapped: npy, firstFrame: 90, rowsPerMm: 10.0))
        #expect(RollEngine.measureInterframeDmin(rgb: img, frameRows: frameRows) == RollEngine.measureInterframeDmin(mapped: npy, frameRows: frameRows))
        #expect(RollEngine.measureRollRedDensityScale(rgb: img, frameRows: frameRows) == RollEngine.measureRollRedDensityScale(mapped: npy, frameRows: frameRows))
    }

    @Test("SlidePath.load reuses cached romm.srgb52.u8 Table3D cacheToken across calls")
    func slidePathLoadReusesCachedRommTableToken() throws {
        let profilesDir = repoRoot().appendingPathComponent("profiles")
        let sp1 = try SlidePath.load(posMatrix: Colour.posMatrixDefault(), profilesDir: profilesDir)
        let sp2 = try SlidePath.load(posMatrix: Colour.posMatrixDefault(), profilesDir: profilesDir)
        let cachedRomm = try ResourceTableCache.shared.table(named: "romm.srgb52.u8", n: 52)
        #expect(sp1.romm.cacheToken == sp2.romm.cacheToken)
        #expect(sp1.romm.cacheToken == cachedRomm.cacheToken)
    }

    @Test("Slide ICE export propagates isSlide=true so extractCleanedCrop and exportFrames match preview highlight protection")
    func slideIceExportPropagatesIsSlideFlagAndMatchesPreview() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-slide-ice-exp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let h = 40, w = 40
        var rgb = ImageU16(rows: h, cols: w, channels: 3)
        var ir = PlaneU16(rows: h, cols: w)
        for y in 0..<h {
            for x in 0..<w {
                // Bright slide highlight surrounded by slightly brighter pixels so healing visibly changes (20, 20)
                let baseVal: UInt16 = (y == 20 && x == 20) ? 50000 : 58000
                rgb[y, x, 0] = baseVal
                rgb[y, x, 1] = baseVal
                rgb[y, x, 2] = baseVal
                if y == 20 && x == 20 {
                    // ~7% IR dip characteristic of E-6 dye highlight transmittance
                    ir[y, x] = UInt16(58000.0 * 0.93)
                } else {
                    ir[y, x] = 58000
                }
            }
        }
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        let irURL = dir.appendingPathComponent("ir_ribbon.npy")
        let noiseURL = dir.appendingPathComponent("ir_noise.npy")
        try Npy.writeImageU16(ribURL, rgb)
        try Npy.writePlaneU16(irURL, ir)
        let irNoise = [Float](repeating: 1.0, count: w)
        try Npy.writeF32(noiseURL, irNoise)

        let ribArr = try Npy.mapRead(ribURL)
        let irArr = try Npy.mapRead(irURL)
        let crop = FrameCrop(r0: 0, c0: 0, r1: h, c1: w)
        let dpi: UInt32 = 2117

        let cleanedNeg = try RollEngine.extractCleanedCrop(
            ribbonArr: ribArr,
            irArr: irArr,
            irNoise: irNoise,
            dpi: dpi,
            crop: crop,
            useICE: true,
            preferGPU: false,
            isSlide: false
        )
        let cleanedSlide = try RollEngine.extractCleanedCrop(
            ribbonArr: ribArr,
            irArr: irArr,
            irNoise: irNoise,
            dpi: dpi,
            crop: crop,
            useICE: true,
            preferGPU: false,
            isSlide: true
        )
        // Negative ICE heals the 7% IR dip upward toward 58000; slide ICE preserves the 50000 highlight pixel.
        #expect(cleanedNeg[20, 20, 0] > cleanedSlide[20, 20, 0])
        #expect(cleanedSlide[20, 20, 0] == 50000)

        // End-to-end exportFrames (without previewer cache) must propagate isSlide=true when film == .slide
        let env = RollEnv(repoRoot: repoRoot(), tempDir: dir.appendingPathComponent("tmp"), preferGPU: false)
        let req = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: irURL,
            irNoiseURL: noiseURL,
            outDir: dir.appendingPathComponent("out"),
            film: .slide,
            engine: .psi3,
            frames: [crop],
            formats: [.planar],
            useICE: true,
            baseK: 0
        )
        let files = try RollEngine.exportFrames(env: env, req: req)
        let planarURL = try #require(files.first?.planarURL)
        let exportedRaw = try PlanarFolder.decodePlanar(planarURL)
        // Verify the exported slide pixel at (20, 20) was NOT overwritten by negative-mode ICE inpainting.
        // Planar write encodes (v - 300) / 4 and decode restores 4 * q + 300, so tolerance is <= 4.
        #expect(abs(Int(exportedRaw[20, 20, 0]) - Int(cleanedSlide[20, 20, 0])) <= 4)
        #expect(abs(Int(exportedRaw[20, 20, 0]) - Int(cleanedNeg[20, 20, 0])) > 1000)
    }

    @Test("RollRenderer selects focused ColorRenderBackend conformers with expected capabilities")
    func rollRendererSelectsFocusedColorRenderBackends() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-backends-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cropImg = ImageU16.filled(rows: 32, cols: 32, channels: 3, value: 24000)
        let dummyRib = dir.appendingPathComponent("unused.npy")
        let eepromDir = try? TestFixtures.eepromDir("F135-2233")

        // 1. Slide backend
        let slideEnv = RollEnv(repoRoot: repoRoot(), tempDir: dir, eepromDir: nil, preferGPU: false)
        let slideReq = ExportRequest(ribbonURL: dummyRib, outDir: dir, film: .slide, engine: .psi3, frames: [])
        let slideR = try RollRenderer(env: slideEnv, req: slideReq, crops: [cropImg], rollFrames: nil, slideFlare: [10, 20, 30])
        #expect(slideR.backend is SlideRenderBackend)
        #expect(!slideR.usesPreOrientedInput && !slideR.usesPostPfdFastPath && !slideR.supportsPsi24Decisions)
        #expect(slideR.maxExportWorkersCap == nil && slideR.oem == nil && slideR.flare == [10, 20, 30])

        // 2. Fallback backend (no EEPROM + PSI 3)
        let fallbackReq = ExportRequest(ribbonURL: dummyRib, outDir: dir, film: .c41, engine: .psi3, frames: [], dmin: [48000, 44000, 40000])
        let fallbackR = try RollRenderer(env: slideEnv, req: fallbackReq, crops: [cropImg], rollFrames: nil)
        #expect(fallbackR.backend is FallbackRenderBackend)
        #expect(!fallbackR.usesPreOrientedInput && !fallbackR.usesPostPfdFastPath && !fallbackR.supportsPsi24Decisions)
        #expect(fallbackR.oem == nil)

        // 3. PSI 2.4 backend (C-41, works with or without EEPROM)
        let psi24Req = ExportRequest(ribbonURL: dummyRib, outDir: dir, film: .c41, engine: .psi24, frames: [], dmin: [48000, 44000, 40000])
        let psi24R = try RollRenderer(env: slideEnv, req: psi24Req, crops: [cropImg], rollFrames: nil)
        #expect(psi24R.backend is PSI24RenderBackend)
        #expect(!psi24R.usesPreOrientedInput && !psi24R.usesPostPfdFastPath && psi24R.supportsPsi24Decisions)
        #expect(psi24R.oem != nil)

        // 4. OEM RPD backend (B&W on PSI 2.4 or C-41 on PSI 3 with EEPROM)
        let bwPsi24Req = ExportRequest(ribbonURL: dummyRib, outDir: dir, film: .bw, engine: .psi24, frames: [], dmin: [48000, 44000, 40000])
        let bwR = try RollRenderer(env: slideEnv, req: bwPsi24Req, crops: [cropImg], rollFrames: nil)
        #expect(bwR.backend is OemRpdRenderBackend)
        #expect(!bwR.usesPostPfdFastPath && !bwR.supportsPsi24Decisions)

        if let eep = eepromDir {
            let eepEnv = RollEnv(repoRoot: repoRoot(), tempDir: dir, eepromDir: eep, preferGPU: false)
            let psi3Req = ExportRequest(ribbonURL: dummyRib, outDir: dir, film: .c41, engine: .psi3, frames: [], dmin: [48000, 44000, 40000])
            let psi3R = try RollRenderer(env: eepEnv, req: psi3Req, crops: [cropImg], rollFrames: nil)
            #expect(psi3R.backend is OemRpdRenderBackend)
            #expect(psi3R.usesPostPfdFastPath && !psi3R.usesPreOrientedInput && !psi3R.supportsPsi24Decisions)
        }

        // 5. Non-supporting backends throw cleanly instead of returning silent all-zero images
        #expect(throws: PakonImageError.self) {
            _ = try slideR.renderFromPostPfdBase(postPfd: [Float](repeating: 1500, count: 4 * 4 * 3), rows: 4, cols: 4, adj: nil, film: .slide)
        }
        #expect(throws: PakonImageError.self) {
            _ = try fallbackR.renderFromPostNraBase(frameIndex: 0, base: [UInt16](repeating: 1500, count: 4 * 4 * 3), rows: 4, cols: 4, adj: nil, film: .c41)
        }

        // 6. Atomic snapshotSettings() and explicit colourLocked override ignore live mutation
        psi24R.setColourLock(false)
        psi24R.setFilmISO(400)
        psi24R.setPrintLut(.kodak)
        let snap = psi24R.snapshotSettings()
        #expect(snap.colourLocked == false)
        #expect(snap.filmISO == 400)
        #expect(snap.printLut == .kodak)

        let fieldUnlocked = try #require(psi24R.field(frameIndex: 0, part: cropImg, adj: nil, colourLocked: .explicit(false)))
        psi24R.setColourLock(true)
        let fieldWithExplicitOverride = try #require(psi24R.field(frameIndex: 0, part: cropImg, adj: nil, colourLocked: .explicit(false)))
        #expect(fieldWithExplicitOverride == fieldUnlocked)
    }

    @Test("RibbonU16Source rejects short/overflowing payloads safely and handles downsampleBoxAvg(step: Int.max)")
    func ribbonU16SourceShortPayloadAndStepOverflowSafety() {
        struct SyntheticRibbonSource: RibbonU16Source {
            let rows: Int
            let cols: Int
            let channels: Int
            let bytes: [UInt8]

            func withU16PayloadBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
                try bytes.withUnsafeBytes(body)
            }
        }

        // Short payload must return an empty image (never allocate/return uninitialized data)
        let shortSrc = SyntheticRibbonSource(rows: 8, cols: 8, channels: 3, bytes: [UInt8](repeating: 0xAA, count: 12))
        let matShort = shortSrc.materializeU16()
        #expect(matShort.rows == 0 && matShort.cols == 0 && matShort.channels == 3 && matShort.data.isEmpty)
        let dsShort = shortSrc.downsampleBoxAvg(step: 2)
        #expect(dsShort.rows == 0 && dsShort.cols == 0 && dsShort.channels == 3 && dsShort.data.isEmpty)

        // Overflowing dimensions must fail safely without integer overflow traps
        let overflowSrc = SyntheticRibbonSource(rows: Int.max / 2, cols: 16, channels: 3, bytes: [0, 0])
        let matOverflow = overflowSrc.materializeU16()
        #expect(matOverflow.rows == 0 && matOverflow.cols == 0 && matOverflow.data.isEmpty)
        let dsOverflow = overflowSrc.downsampleBoxAvg(step: 2)
        #expect(dsOverflow.rows == 0 && dsOverflow.cols == 0 && dsOverflow.data.isEmpty)

        // Valid image with step == Int.max must clamp safely and compute exact full-image box average
        let h = 4, w = 6, ch = 3
        var img = ImageU16(rows: h, cols: w, channels: ch)
        var sums: [UInt64] = [0, 0, 0]
        for y in 0..<h {
            for x in 0..<w {
                let r = UInt16(1000 + y * 500 + x * 100)
                let g = UInt16(2000 + y * 300 + x * 200)
                let b = UInt16(3000 + y * 100 + x * 400)
                img[y, x, 0] = r
                img[y, x, 1] = g
                img[y, x, 2] = b
                sums[0] += UInt64(r)
                sums[1] += UInt64(g)
                sums[2] += UInt64(b)
            }
        }
        let area = UInt64(h * w)
        let dsMax = img.downsampleBoxAvg(step: Int.max)
        #expect(dsMax.rows == 1 && dsMax.cols == 1 && dsMax.channels == 3)
        for c in 0..<3 {
            let expected = UInt16((sums[c] + area / 2) / area)
            #expect(dsMax[0, 0, c] == expected)
        }

        // shrinkBoxAvg(maxPx: Int.max) must not overflow ceiling division
        let shrunkMax = img.shrinkBoxAvg(maxPx: Int.max)
        #expect(shrunkMax == img)
    }

    @Test("ReplayScanClock exact nanosecond accumulation and non-positive pollInterval safety")
    func replayScanClockExactMilestoneAndZeroPollInterval() throws {
        let clock = ReplayScanClock()
        for _ in 0..<100 {
            clock.sleep(seconds: 0.05)
        }
        #expect(clock.now() == 5.0)

        // Verify Transport.ejectTailWith terminates cleanly with pollInterval <= 0 on ReplayScanClock
        final class ReplayMotorLink: PakonLink, @unchecked Sendable {
            let clock: ScanClock = ReplayScanClock()
            private var lastAddr: UInt8 = 0
            private var lastType: UInt8 = 0
            private var lastReg: UInt8 = 0
            var sensorReads = 0

            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
                let f = try Frame.parse([UInt8](wire))
                lastAddr = f.addr
                lastType = f.rawType
                lastReg = f.data.count >= 3 ? f.data[2] : 0
                return wire.count
            }

            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                if lastType == PacketType.readStatus.rawValue {
                    return Data([PacketType.readStatus.rawValue, 2, lastAddr, 0x00])
                }
                if lastType == PacketType.read.rawValue && lastReg == 0x93 {
                    sensorReads += 1
                    return Data([PacketType.read.rawValue, 6, lastAddr, 0x00, 40, 40, 40, 40])
                }
                return Data([PacketType.response.rawValue, 2, lastAddr, 0x00])
            }

            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data { Data() }
        }

        let dir2233 = repoRoot().appendingPathComponent("test/fixtures/eeprom/F135-2233")
        let eeprom = try #require(SessionOps.loadEepromArchive(dir2233))
        var seq = FrameSeq()
        let st = Setup.buildInit(&seq, low: BusAddress.picL.rawValue, scn: BusAddress.picM.rawValue, ledPeriod: PakonConstants.ledPeriodF135)
        let link = ReplayMotorLink()
        let end = try Transport.ejectTailWith(
            link,
            st: st,
            eeprom: eeprom,
            timeoutMs: 100,
            minRun: 0.01,
            maxRun: 0.02,
            pollInterval: 0.0,
            stop: AtomicFlag(false),
            out: { _ in }
        )
        #expect(end == .timeLimit)
        #expect(link.sensorReads == 20)
        #expect(link.clock.now() == 0.02)
    }

    @Test("AtomicFileStream commit, abandon cleanup, and negative count rejection")
    func atomicFileStreamCommitAbandonAndValidation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pakon-atomic-stream-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fm = FileManager.default

        // 1. Commit atomically renames temp file into place and leaves no temp sibling behind
        let dest = dir.appendingPathComponent("committed.bin")
        do {
            var stream = try AtomicFileStream(destination: dest)
            try stream.write(Data("hello ".utf8))
            let tail: [UInt8] = Array("world".utf8)
            try tail.withUnsafeBytes { raw in
                try stream.write(bytes: raw.baseAddress!, count: raw.count)
            }
            try stream.commit(sync: true)
        }
        #expect(try Data(contentsOf: dest) == Data("hello world".utf8))
        let filesAfterCommit = try fm.contentsOfDirectory(atPath: dir.path)
        #expect(filesAfterCommit == ["committed.bin"])

        // 2. Abandoning before commit cleans up temp file and never creates destination
        let abandoned = dir.appendingPathComponent("abandoned.bin")
        let tempPath: String
        do {
            var stream = try AtomicFileStream(destination: abandoned)
            tempPath = stream.tempURL.path
            try stream.write(Data([1, 2, 3, 4]))
            #expect(fm.fileExists(atPath: tempPath))
        }
        #expect(!fm.fileExists(atPath: abandoned.path))
        #expect(!fm.fileExists(atPath: tempPath))

        // 3. Reject count < 0 explicitly with POSIXError(.EINVAL) and clean up on unwind
        let invalid = dir.appendingPathComponent("invalid.bin")
        do {
            var stream = try AtomicFileStream(destination: invalid)
            let dummy: UInt8 = 0
            #expect {
                try withUnsafeBytes(of: dummy) { raw in
                    try stream.write(bytes: raw.baseAddress!, count: -1)
                }
            } throws: { err in
                (err as? POSIXError)?.code == .EINVAL
            }
        }
        #expect(!fm.fileExists(atPath: invalid.path))

        // 4. AtomicFileWriter.write delegates cleanly through AtomicFileStream
        let viaWriter = dir.appendingPathComponent("writer.bin")
        try AtomicFileWriter.write(Data("via-stream".utf8), to: viaWriter, sync: true)
        #expect(try Data(contentsOf: viaWriter) == Data("via-stream".utf8))
    }

    @Test("ParallelWork.mapBounded supports non-throwing and typed-throwing closures across 1 and N workers")
    func parallelWorkMapBoundedThrowingAndNonThrowing() throws {
        enum SampleError: Error, Equatable {
            case boom(Int)
        }

        let input = Array(0..<64)
        // Non-throwing (E == Never): compiles without `try`
        let doubledMulti = ParallelWork.mapBounded(input, maxWorkers: 4) { $0 * 2 }
        #expect(doubledMulti == input.map { $0 * 2 })
        let doubledSingle = ParallelWork.mapBounded(input, maxWorkers: 1) { $0 * 2 }
        #expect(doubledSingle == input.map { $0 * 2 })

        // Typed-throwing success
        let checked: [Int] = try ParallelWork.mapBounded(input, maxWorkers: 4) { value throws(SampleError) in
            if value < 0 { throw .boom(value) }
            return value + 10
        }
        #expect(checked == input.map { $0 + 10 })

        // Typed-throwing failure (multi-worker & single-worker)
        #expect(throws: SampleError.boom(17)) {
            _ = try ParallelWork.mapBounded(input, maxWorkers: 4) { value throws(SampleError) in
                if value == 17 { throw .boom(value) }
                return value
            }
        }
        #expect(throws: SampleError.boom(5)) {
            _ = try ParallelWork.mapBounded(input, maxWorkers: 1) { value throws(SampleError) in
                if value == 5 { throw .boom(value) }
                return value
            }
        }
    }
}
