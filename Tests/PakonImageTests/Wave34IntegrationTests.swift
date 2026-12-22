import Foundation
import CoreGraphics
import ImageIO
import Testing
import PakonTestFixtures
@testable import PakonImage
@testable import PakonImageDecode
@testable import PakonImageOutput
@testable import PakonImageColour
@testable import PakonProto
@testable import PakonSidecar

@Suite("Wave 3/4 Cross-Cutting Integration")
struct Wave34IntegrationTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-w34-\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSyntheticRibbon(rows: Int, cols: Int) -> ImageU16 {
        var img = ImageU16(rows: rows, cols: cols, channels: 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let g = UInt16((x * 113 + y * 57) % 12000)
                img[y, x, 0] = 18000 + g
                img[y, x, 1] = 15000 + g
                img[y, x, 2] = 12000 + g
            }
        }
        return img
    }

    private func makeSyntheticRawWithFlat(dir: URL, width: Int, lines: Int) throws -> (URL, Int) {
        let rowSamples = width * 4
        let rawURL = dir.appendingPathComponent("roll.raw")
        var bytes = Data()
        bytes.reserveCapacity(lines * rowSamples * 2)
        for r in 0..<lines {
            for i in 0..<rowSamples {
                var v: UInt16
                if i < width * 3 {
                    v = UInt16(18000 + (i % 17) * 200 + (r % 5) * 40)
                } else {
                    v = UInt16(36000 + (i % 13) * 100)
                }
                v &= ~1
                if i == 0 { v |= 1 }
                bytes.append(UInt8(v & 0xFF))
                bytes.append(UInt8(v >> 8))
            }
        }
        try bytes.write(to: rawURL)

        let ff = FlatJson(
            line_px: width,
            px0: 0,
            black_px: 0,
            dark: [[Double]](repeating: [Double](repeating: 400.0, count: width), count: 3),
            bright: [[Double]](repeating: [Double](repeating: 40000.0, count: width), count: 4)
        )
        let enc = JSONEncoder()
        try enc.encode(ff).write(to: rawURL.appendingPathExtension("flat.json"))
        return (rawURL, rowSamples)
    }

    @Test("B&W JPEG and 16-bit TIFF embed monochrome ICC recognized by ImageIO")
    func bwJpegAndTiffEmbedMonochromeICC() throws {
        let dir = try makeTempDir("bw-icc")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rows = 128, cols = 128
        let rib = makeSyntheticRibbon(rows: rows, cols: cols)
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)

        let outDir = dir.appendingPathComponent("out")
        let env = RollEnv(repoRoot: TestFixtures.repoRoot, tempDir: dir.appendingPathComponent("tmp"), noFlat: true, preferGPU: false)
        let req = ExportRequest(
            ribbonURL: ribURL,
            outDir: outDir,
            film: .bw,
            engine: .psi24,
            frames: [FrameCrop(r0: 0, c0: 0, r1: rows, c1: cols)],
            dmin: [38000, 28000, 18000],
            formats: [.jpeg, .tiff],
            useICE: false
        )
        let exported = try RollEngine.exportFrames(env: env, req: req)
        #expect(exported.count == 1)
        let jpegURL = try #require(exported[0].jpegURL)
        let tiffURL = try #require(exported[0].tiffURL)

        for (label, url) in [("JPEG", jpegURL), ("TIFF", tiffURL)] {
            let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil), "\(label) CGImageSource nil")
            let cgImg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil), "\(label) CGImage nil")
            let cs = try #require(cgImg.colorSpace, "\(label) colorSpace nil")
            #expect(cs.model == CGColorSpaceModel.monochrome, "\(label) expected .monochrome colorSpace, got \(cs.model)")
            let icc = cs.copyICCData() as Data?
            #expect(icc != nil && (icc?.count ?? 0) > 0, "\(label) expected embedded ICC profile data")
        }
    }

    @Test("DNG UniqueCameraModel and NLP DCP separation between C-41 and slide")
    func dngUniqueCameraModelAndDcpSeparation() throws {
        let dir = try makeTempDir("dng-ucm")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rows = 256, cols = 256
        let rib = makeSyntheticRibbon(rows: rows, cols: cols)
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rib)
        let env = RollEnv(repoRoot: TestFixtures.repoRoot, tempDir: dir.appendingPathComponent("tmp"), noFlat: true, preferGPU: false)
        let crop = FrameCrop(r0: 0, c0: 0, r1: rows, c1: cols)

        // C-41 Linear DNG
        let c41Out = dir.appendingPathComponent("c41")
        let c41Exported = try RollEngine.exportFrames(env: env, req: ExportRequest(
            ribbonURL: ribURL,
            outDir: c41Out,
            film: .c41,
            engine: .psi3,
            frames: [crop],
            dmin: [38000, 28000, 18000],
            formats: [.raw],
            useICE: false
        ))
        let c41Dng = try #require(c41Exported.first?.rawURL)
        let c41Bytes = try Data(contentsOf: c41Dng)
        #expect(c41Bytes.range(of: Data("Kodak Pakon F-135+\0".utf8)) != nil)
        #expect(c41Bytes.range(of: Data("Kodak Pakon F-135+ (Linear)\0".utf8)) == nil)
        let c41Dcp = c41Out.appendingPathComponent("raw/Pakon_F135_NegativeLabPro.dcp")
        #expect(FileManager.default.fileExists(atPath: c41Dcp.path))

        // Slide Linear DNG
        let slideOut = dir.appendingPathComponent("slide")
        let slideExported = try RollEngine.exportFrames(env: env, req: ExportRequest(
            ribbonURL: ribURL,
            outDir: slideOut,
            film: .slide,
            engine: .psi24,
            frames: [crop],
            dmin: [50000, 50000, 50000],
            formats: [.raw],
            useICE: false
        ))
        let slideDng = try #require(slideExported.first?.rawURL)
        let slideBytes = try Data(contentsOf: slideDng)
        #expect(slideBytes.range(of: Data("Kodak Pakon F-135+ (Linear)\0".utf8)) != nil)
        let slideDcp = slideOut.appendingPathComponent("raw/Pakon_F135_NegativeLabPro.dcp")
        #expect(!FileManager.default.fileExists(atPath: slideDcp.path))
    }

    @Test("RollPreviewer cachedCleanedCrop works seamlessly with ByteLruCache")
    func previewerCachedCleanedCropWithByteLruCache() throws {
        let dir = try makeTempDir("ice-lru")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rows = 96, cols = 96
        let rib = makeSyntheticRibbon(rows: rows, cols: cols)
        var ir = PlaneU16(rows: rows, cols: cols, data: [UInt16](repeating: 48000, count: rows * cols))
        for y in 40..<52 {
            for x in 42..<50 {
                ir[y, x] = 6000 // synthetic dust speck
            }
        }
        let ribURL = dir.appendingPathComponent("ribbon.npy")
        let irURL = dir.appendingPathComponent("ir_ribbon.npy")
        let noiseURL = dir.appendingPathComponent("ir_noise.npy")
        try Npy.writeImageU16(ribURL, rib)
        try Npy.writePlaneU16(irURL, ir)
        try Npy.writeF32(noiseURL, [Float](repeating: 1.0, count: cols))

        let crop = FrameCrop(r0: 0, c0: 0, r1: rows, c1: cols)
        let meta = RollMeta(
            ribbon: ribURL,
            irRibbon: irURL,
            irNoise: noiseURL,
            ir: true,
            rows: rows,
            cols: cols,
            previewScale: 1,
            previewRows: rows,
            previewCols: cols,
            dmin: [38000, 28000, 18000],
            strips: [StripInfo(start: 0, end: rows, fed: 1)],
            boxes: [[0, 0, rows, cols]],
            moved: false,
            preview: dir.appendingPathComponent("preview.jpg")
        )
        let env = RollEnv(repoRoot: TestFixtures.repoRoot, tempDir: dir, noFlat: true, preferGPU: false)
        let req = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: irURL,
            irNoiseURL: noiseURL,
            outDir: dir.appendingPathComponent("out"),
            film: .c41,
            engine: .psi3,
            frames: [crop],
            dmin: [38000, 28000, 18000],
            formats: [.jpeg],
            useICE: true
        )
        let previewer = try RollEngine.previewer(env: env, req: req, meta: meta)

        // Before rendering with ICE, cache must be cold
        #expect(previewer.cachedCleanedCrop(index: 0, crop: crop) == nil)

        // Trigger ICE preview render -> populates ByteLruCache-backed iceCropCache
        let img1 = try previewer.frameImageU8(index: 0, size: "big", crop: crop, original: false, icePreview: true)
        #expect(img1.rows == rows && img1.cols == cols)

        let cached = try #require(previewer.cachedCleanedCrop(index: 0, crop: crop))
        #expect(cached.rows == rows && cached.cols == cols && cached.channels == 3)

        // Repeat lookup remains consistent and hits cache
        let cachedAgain = try #require(previewer.cachedCleanedCrop(index: 0, crop: crop))
        #expect(cachedAgain == cached)
    }

    @Test("Streaming B&W prescan disables IR and post-PFD preview matches fresh render")
    func streamingBwPrescanAndPostPfdPreviewParity() throws {
        let dir = try makeTempDir("stream-bw-pfd")
        defer { try? FileManager.default.removeItem(at: dir) }

        let tempDir = dir.appendingPathComponent("tmp")
        let (rawURL, rowSamples) = try makeSyntheticRawWithFlat(dir: dir, width: 64, lines: 48)
        let env = RollEnv(
            repoRoot: TestFixtures.repoRoot,
            tempDir: tempDir,
            eepromDir: nil,
            rowLayout: RowLayout(rowSamples: rowSamples, irLane: true),
            noFlat: false,
            preferGPU: false
        )

        // 1. Streaming prescan of silver-halide B&W roll
        let meta = try RollEngine.prescan(env: env, rawURL: rawURL, film: .bw, format: .full)
        #expect(!meta.ir)
        #expect(meta.irRibbon == nil)
        #expect(meta.irNoise == nil)
        #expect(!FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("ir_ribbon.npy").path))
        #expect(FileManager.default.fileExists(atPath: meta.ribbon.path))

        // 2. Post-PFD preview path matches fresh renderFromPostNraBase on C-41 PSI24
        let rows = 64, cols = 64
        let rib = makeSyntheticRibbon(rows: rows, cols: cols)
        let ribURL = dir.appendingPathComponent("c41_rib.npy")
        try Npy.writeImageU16(ribURL, rib)
        let crop = FrameCrop(r0: 0, c0: 0, r1: rows, c1: cols, adj: Adjust(red: 40, green: -20, blue: 15, contrast: 100))
        let c41Meta = RollMeta(
            ribbon: ribURL,
            irRibbon: nil,
            irNoise: nil,
            ir: false,
            rows: rows,
            cols: cols,
            previewScale: 1,
            previewRows: rows,
            previewCols: cols,
            dmin: [38000, 28000, 18000],
            strips: [StripInfo(start: 0, end: rows, fed: 1)],
            boxes: [[0, 0, rows, cols]],
            moved: false,
            preview: dir.appendingPathComponent("c41_preview.jpg")
        )
        let c41Req = ExportRequest(
            ribbonURL: ribURL,
            outDir: dir.appendingPathComponent("c41_out"),
            film: .c41,
            engine: .psi3,
            frames: [crop],
            dmin: [38000, 28000, 18000],
            formats: [.jpeg],
            useICE: false
        )
        let previewer = try RollEngine.previewer(env: env, req: c41Req, meta: c41Meta)
        let renderer = previewer.cachedRenderer

        let cachedPreview = try previewer.frameImageU8(index: 0, size: "big", crop: crop, original: false, icePreview: false)
        // Call again to ensure postPfdCache hit yields identical output
        let cachedPreviewHit = try previewer.frameImageU8(index: 0, size: "big", crop: crop, original: false, icePreview: false)
        #expect(cachedPreview == cachedPreviewHit)

        if let oem = renderer.oem {
            let base = Colour.computePostNraBase(
                rgb: rib,
                matrix: oem.negMatrix,
                lut: oem.lut,
                nra: renderer.nra,
                preferGPU: renderer.preferGPU
            )
            let (_, fresh) = try renderer.renderFromPostNraBase(
                frameIndex: 0,
                base: base,
                rows: rows,
                cols: cols,
                adj: crop.adj?.cleaned,
                film: .c41
            )
            let orientedFresh = crop.orient.applyU8(fresh, baseK: c41Meta.baseK)
            var maxDiff = 0
            for (a, b) in zip(cachedPreview.data, orientedFresh.data) {
                maxDiff = max(maxDiff, abs(Int(a) - Int(b)))
            }
            #expect(maxDiff == 0, "post-PFD cached preview must match fresh renderFromPostNraBase (maxDiff=\(maxDiff))")
        }
    }

    @Test("Output.autoBlackPointWithin and Output.toU8 rounding sanity check")
    func autoBlackPointWithinAndToU8Rounding() {
        // toU8 uses (Int(v) + 128) >> 8 clamped to 255
        let samples: [UInt16] = [0, 127, 128, 255, 256, 32768, 65279, 65280, 65535]
        let expected: [UInt8] = samples.map { UInt8(min((Int($0) + 128) >> 8, 255)) }
        let plane = PlaneU16(rows: 1, cols: samples.count, data: samples)
        let u8Grey = Output.toU8(.grey(plane))
        #expect(u8Grey.data == expected)

        var rgbData: [UInt16] = []
        for s in samples { rgbData.append(contentsOf: [s, s, s]) }
        let rgbImg = ImageU16(rows: 1, cols: samples.count, channels: 3, data: rgbData)
        let u8Rgb = Output.toU8(.rgb(rgbImg))
        for (i, exp) in expected.enumerated() {
            #expect(u8Rgb.data[i * 3] == exp)
            #expect(u8Rgb.data[i * 3 + 1] == exp)
            #expect(u8Rgb.data[i * 3 + 2] == exp)
        }

        // autoBlackPointWithin lowers elevated black floor to ~0 and preserves white (65535)
        var elevatedPlane = PlaneU16(rows: 20, cols: 20, data: [UInt16](repeating: 10000, count: 400))
        elevatedPlane[10, 10] = 65535
        Output.autoBlackPointWithin(&elevatedPlane, inset: 0.1)
        #expect(elevatedPlane[0, 0] < 1000)
        #expect(elevatedPlane[10, 10] == 65535)

        var elevatedRgb = ImageU16.filled(rows: 20, cols: 20, channels: 3, value: 10000)
        elevatedRgb[10, 10, 0] = 65535
        elevatedRgb[10, 10, 1] = 65535
        elevatedRgb[10, 10, 2] = 65535
        Output.autoBlackPointWithin(&elevatedRgb, inset: 0.1)
        #expect(elevatedRgb[0, 0, 0] < 1000)
        #expect(elevatedRgb[10, 10, 0] == 65535)
    }
}
