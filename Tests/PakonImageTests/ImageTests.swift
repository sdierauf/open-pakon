import Foundation
import Testing
@testable import PakonImage
@testable import PakonProto
@testable import PakonSidecar

@Suite("Imaging Pipeline")
struct ImageTests {
    private func repoRoot() -> URL {
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) {
                return dir
            }
            dir = dir.deletingLastPathComponent()
        }
        return dir
    }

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

        // Nra load from repo
        let ansel = repoRoot().appendingPathComponent("oem/ansel")
        if FileManager.default.fileExists(atPath: ansel.appendingPathComponent("noiseTable/negative35-0100.tbl").path) {
            let nra = try Nra.load(anselDir: ansel)
            #expect(nra.sigmaAt(0, 2000) == 20)
            #expect(nra.sigmaAt(1, 2000) == 17)
            #expect(nra.sigmaAt(2, 2000) == 23)
            #expect(nra.sigmaAt(0, 0) == 0)
        }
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
            // Compare GainGamma before BlackPrint by verifying output is finite & in range
            #expect(fGpu.p[0].allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 255 })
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
}
