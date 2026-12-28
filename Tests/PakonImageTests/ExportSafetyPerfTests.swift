import Foundation
import Testing
@testable import PakonImage
import PakonProto
import PakonSidecar

@Suite("ExportSafetyPerfTests")
struct ExportSafetyPerfTests {
    private func makeTempDir(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-b2-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writePlanarFile(url: URL, width: Int, height: Int, fill: (Int, Int) -> (UInt16, UInt16, UInt16)) throws {
        var bytes = Data()
        bytes.reserveCapacity(16 + width * height * 6)
        func appendU32(_ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
        }
        appendU32(16)
        appendU32(UInt32(width))
        appendU32(UInt32(height))
        appendU32(48)

        var rPlane = [UInt16](repeating: 0, count: width * height)
        var gPlane = [UInt16](repeating: 0, count: width * height)
        var bPlane = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = fill(x, y)
                let idx = y * width + x
                rPlane[idx] = r
                gPlane[idx] = g
                bPlane[idx] = b
            }
        }
        rPlane.withUnsafeBytes { bytes.append(contentsOf: $0) }
        gPlane.withUnsafeBytes { bytes.append(contentsOf: $0) }
        bPlane.withUnsafeBytes { bytes.append(contentsOf: $0) }
        try bytes.write(to: url)
    }

    private func makeCheckerboardRibbon(rows: Int, cols: Int) -> ImageU16 {
        var img = ImageU16(rows: rows, cols: cols, channels: 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let high = ((x / 2 + y / 2) % 2) == 0
                let v: UInt16 = high ? 32000 : 12000
                img[y, x, 0] = v
                img[y, x, 1] = v &- 1000
                img[y, x, 2] = v &- 2000
            }
        }
        return img
    }

    private func writeSyntheticRawWithFlat(dir: URL, width: Int = 64, lines: Int = 40) throws -> (rawURL: URL, rowSamples: Int) {
        let rowSamples = width * 4
        let rawURL = dir.appendingPathComponent("test_bw.raw")
        var samples = [UInt16](repeating: 30000, count: lines * rowSamples)
        for y in 0..<lines {
            let base = y * rowSamples
            for x in 0..<width {
                samples[base + 4 * x + 0] = 28000
                samples[base + 4 * x + 1] = 28000
                samples[base + 4 * x + 2] = 28000
                samples[base + 4 * x + 3] = 26000
            }
        }
        let rawData = samples.withUnsafeBytes { Data($0) }
        try rawData.write(to: rawURL)

        let brightRow = [Int](repeating: 50000, count: width)
        let darkRow = [Int](repeating: 300, count: width)
        let flatDict: [String: Any] = [
            "row_samples": rowSamples,
            "ir_lane": true,
            "px0": 0,
            "bright": [brightRow, brightRow, brightRow, brightRow],
            "dark": [darkRow, darkRow, darkRow, darkRow]
        ]
        let flatData = try JSONSerialization.data(withJSONObject: flatDict, options: [])
        try flatData.write(to: dir.appendingPathComponent("test_bw.flat.json"))
        return (rawURL, rowSamples)
    }

    @Test("Silver B&W prescan refuses IR and removes stale IR files")
    func testSilverBWPrescanRefusesIRAndRemovesStaleFiles() throws {
        let root = try makeTempDir("prescan-bw")
        defer { try? FileManager.default.removeItem(at: root) }
        let tempDir = root.appendingPathComponent("tmp")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let staleIR = tempDir.appendingPathComponent("ir_ribbon.npy")
        let staleNoise = tempDir.appendingPathComponent("ir_noise.npy")
        try Data([1, 2, 3]).write(to: staleIR)
        try Data([4, 5, 6]).write(to: staleNoise)

        let (rawURL, rowSamples) = try writeSyntheticRawWithFlat(dir: root, width: 64, lines: 40)
        let env = RollEnv(
            repoRoot: root,
            tempDir: tempDir,
            eepromDir: nil,
            rowLayout: RowLayout(rowSamples: rowSamples, irLane: true),
            noFlat: false,
            preferGPU: false
        )

        let meta = try RollEngine.prescan(env: env, rawURL: rawURL, film: .bw, format: .full)
        #expect(!meta.ir, "Silver-halide B&W prescan must set meta.ir = false")
        #expect(meta.irRibbon == nil, "Silver-halide B&W prescan must not expose irRibbon URL")
        #expect(meta.irNoise == nil, "Silver-halide B&W prescan must not expose irNoise URL")
        #expect(!FileManager.default.fileExists(atPath: staleIR.path), "ir_ribbon.npy must not exist after silver B&W prescan")
        #expect(!FileManager.default.fileExists(atPath: staleNoise.path), "ir_noise.npy must not exist after silver B&W prescan")
        #expect(FileManager.default.fileExists(atPath: meta.ribbon.path))
    }

    @Test("Silver B&W export ignores ICE and omits DCP")
    func testSilverBWExportIgnoresICEAndDoesNotWriteDcp() throws {
        let root = try makeTempDir("export-bw-ice")
        defer { try? FileManager.default.removeItem(at: root) }
        let ribbonURL = root.appendingPathComponent("ribbon.npy")
        let irURL = root.appendingPathComponent("ir_ribbon.npy")
        let noiseURL = root.appendingPathComponent("ir_noise.npy")
        let outDir = root.appendingPathComponent("out")

        let rgb = makeCheckerboardRibbon(rows: 64, cols: 64)
        var ir = PlaneU16(rows: 64, cols: 64, data: [UInt16](repeating: 50000, count: 64 * 64))
        for y in 24..<40 {
            for x in 28..<36 {
                ir[y, x] = 5000
            }
        }
        try Npy.writeImageU16(ribbonURL, rgb)
        try Npy.writePlaneU16(irURL, ir)
        try Npy.writeF32(noiseURL, [Float](repeating: 1.0, count: 64))

        let env = RollEnv(repoRoot: root, tempDir: root, eepromDir: nil, preferGPU: false)
        let req = ExportRequest(
            ribbonURL: ribbonURL,
            irRibbonURL: irURL,
            irNoiseURL: noiseURL,
            outDir: outDir,
            film: .bw,
            frames: [FrameCrop(r0: 0, c0: 0, r1: 64, c1: 64, orient: Orient())],
            formats: [.raw, .planar],
            useICE: true
        )
        let filesWithICE = try RollEngine.exportFrames(env: env, req: req)
        #expect(filesWithICE.count == 1)

        let dcpURL = outDir.appendingPathComponent("raw/Pakon_F135_NegativeLabPro.dcp")
        #expect(!FileManager.default.fileExists(atPath: dcpURL.path))

        // Export the same silver B&W roll with useICE: false and verify planar RAW bytes are identical.
        let outNoICE = root.appendingPathComponent("out_no_ice")
        let reqNoICE = ExportRequest(
            ribbonURL: ribbonURL,
            irRibbonURL: irURL,
            irNoiseURL: noiseURL,
            outDir: outNoICE,
            film: .bw,
            frames: [FrameCrop(r0: 0, c0: 0, r1: 64, c1: 64, orient: Orient())],
            formats: [.raw, .planar],
            useICE: false
        )
        let filesNoICE = try RollEngine.exportFrames(env: env, req: reqNoICE)
        let bytesWithICE = try Data(contentsOf: try #require(filesWithICE[0].planarURL))
        let bytesNoICE = try Data(contentsOf: try #require(filesNoICE[0].planarURL))
        #expect(bytesWithICE == bytesNoICE, "Silver-halide B&W export must not run ICE even when useICE == true")
    }

    @Test("sharpenRawExports defaults false and gates sharpening")
    func testSharpenRawExportsDefaultsFalseAndGatesSharpening() throws {
        let root = try makeTempDir("raw-sharp")
        defer { try? FileManager.default.removeItem(at: root) }
        let ribbonURL = root.appendingPathComponent("ribbon.npy")
        let rgb = makeCheckerboardRibbon(rows: 64, cols: 64)
        try Npy.writeImageU16(ribbonURL, rgb)

        let env = RollEnv(repoRoot: root, tempDir: root, eepromDir: nil, preferGPU: false)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        var adj = Adjust()
        adj.sharpness = 67
        let crop = FrameCrop(r0: 0, c0: 0, r1: 64, c1: 64, orient: Orient(), adj: adj)

        let unsharpBaselineDir = root.appendingPathComponent("out_zero_sharp")
        let baselineCrop = FrameCrop(r0: 0, c0: 0, r1: 64, c1: 64, orient: Orient(), adj: nil)
        let baselineFiles = try RollEngine.exportFrames(env: env, req: ExportRequest(
            ribbonURL: ribbonURL,
            outDir: unsharpBaselineDir,
            film: .c41,
            frames: [baselineCrop],
            formats: [.raw, .rawTiff, .planar],
            useICE: false,
            baseCaptureDate: fixedDate
        ))
        let baselinePlanarBytes = try Data(contentsOf: try #require(baselineFiles[0].planarURL))
        let baselineRawBytes = try Data(contentsOf: try #require(baselineFiles[0].rawURL))

        let outDefault = root.appendingPathComponent("out_default")
        let reqDefault = ExportRequest(
            ribbonURL: ribbonURL,
            outDir: outDefault,
            film: .c41,
            frames: [crop],
            formats: [.raw, .rawTiff, .planar],
            useICE: false,
            baseCaptureDate: fixedDate
        )
        #expect(!reqDefault.sharpenRawExports, "sharpenRawExports must default to false")
        let defaultFiles = try RollEngine.exportFrames(env: env, req: reqDefault)
        let defaultPlanarBytes = try Data(contentsOf: try #require(defaultFiles[0].planarURL))
        let defaultRawBytes = try Data(contentsOf: try #require(defaultFiles[0].rawURL))
        #expect(defaultPlanarBytes == baselinePlanarBytes, "Default raw export must be unsharpened even when adj.sharpness == 67")
        #expect(defaultRawBytes == baselineRawBytes, "Default Linear DNG export must be unsharpened even when adj.sharpness == 67")

        let outSharp = root.appendingPathComponent("out_sharp")
        let reqSharp = ExportRequest(
            ribbonURL: ribbonURL,
            outDir: outSharp,
            film: .c41,
            frames: [crop],
            formats: [.raw, .rawTiff, .planar],
            useICE: false,
            sharpenRawExports: true,
            baseCaptureDate: fixedDate
        )
        let sharpFiles = try RollEngine.exportFrames(env: env, req: reqSharp)
        let sharpPlanarBytes = try Data(contentsOf: try #require(sharpFiles[0].planarURL))
        let sharpRawBytes = try Data(contentsOf: try #require(sharpFiles[0].rawURL))
        #expect(sharpPlanarBytes != baselinePlanarBytes, "sharpenRawExports == true must apply unsharp mask when adj.sharpness > 0")
        #expect(sharpRawBytes != baselineRawBytes, "sharpenRawExports == true must apply unsharp mask to Linear DNG when adj.sharpness > 0")
    }

    @Test("Raw-only Linear DNG export writes exact oriented crop dimensions with no border padding")
    func testRawOnlyDngExportMatchesExactOrientedCropDimensions() throws {
        let root = try makeTempDir("raw-dng-dims")
        defer { try? FileManager.default.removeItem(at: root) }
        let ribbonURL = root.appendingPathComponent("ribbon.npy")
        let rgb = makeCheckerboardRibbon(rows: 180, cols: 180)
        try Npy.writeImageU16(ribbonURL, rgb)

        let env = RollEnv(repoRoot: root, tempDir: root, eepromDir: nil, preferGPU: false)
        // Non-square inset crop: 80 rows x 120 cols, surrounded by ribbon margins on all 4 sides.
        // With baseK = 1 (90° rotation), oriented DNG dimensions must be width = 80, height = 120.
        let crop = FrameCrop(r0: 30, c0: 20, r1: 110, c1: 140, orient: Orient())
        let files = try RollEngine.exportFrames(env: env, req: ExportRequest(
            ribbonURL: ribbonURL,
            outDir: root.appendingPathComponent("out"),
            film: .c41,
            frames: [crop],
            formats: [.raw],
            useICE: false,
            baseK: 1
        ))
        let dngURL = try #require(files.first?.rawURL)
        let data = try Data(contentsOf: dngURL)

        func u16LE(_ i: Int) -> UInt16 {
            UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
        }
        func u32LE(_ i: Int) -> UInt32 {
            UInt32(data[i]) | (UInt32(data[i + 1]) << 8) | (UInt32(data[i + 2]) << 16) | (UInt32(data[i + 3]) << 24)
        }
        func readTagLongs(_ target: UInt16) -> [UInt32]? {
            let ifdOff = Int(u32LE(4))
            let tagCount = Int(u16LE(ifdOff))
            for idx in 0..<tagCount {
                let entry = ifdOff + 2 + idx * 12
                if u16LE(entry) == target && u16LE(entry + 2) == 4 {
                    let count = Int(u32LE(entry + 4))
                    let off = count <= 1 ? (entry + 8) : Int(u32LE(entry + 8))
                    return (0..<count).map { u32LE(off + $0 * 4) }
                }
            }
            return nil
        }

        let expectedW: UInt32 = 80
        let expectedH: UInt32 = 120
        #expect(readTagLongs(256) == [expectedW])
        #expect(readTagLongs(257) == [expectedH])
        #expect(readTagLongs(279) == [expectedW * expectedH * 6])
        #expect(readTagLongs(50720) == [expectedW, expectedH])
        #expect(readTagLongs(50829) == [0, 0, expectedH, expectedW])
    }

    @Test("Negative Lab Pro DCP written only for C-41")
    func testDcpWrittenOnlyForC41() throws {
        let root = try makeTempDir("dcp-gate")
        defer { try? FileManager.default.removeItem(at: root) }
        let ribbonURL = root.appendingPathComponent("ribbon.npy")
        let rgb = makeCheckerboardRibbon(rows: 32, cols: 32)
        try Npy.writeImageU16(ribbonURL, rgb)
        let env = RollEnv(repoRoot: root, tempDir: root, eepromDir: nil, preferGPU: false)
        let crop = FrameCrop(r0: 0, c0: 0, r1: 32, c1: 32, orient: Orient())

        for film in [FilmKind.c41, .slide, .bw, .bwc41] {
            let outDir = root.appendingPathComponent("out_\(film.rawValue)")
            let req = ExportRequest(
                ribbonURL: ribbonURL,
                outDir: outDir,
                film: film,
                frames: [crop],
                formats: [.raw],
                useICE: false
            )
            _ = try RollEngine.exportFrames(env: env, req: req)
            let dcpExists = FileManager.default.fileExists(
                atPath: outDir.appendingPathComponent("raw/Pakon_F135_NegativeLabPro.dcp").path
            )
            #expect(dcpExists == (film == .c41), "DCP presence mismatch for film=\(film.rawValue)")
        }
    }

    @Test("PlanarFolder streams frames into ribbon.npy with exact pixel output")
    func testPlanarFolderStreamAssembleMatchesExpectedPixels() throws {
        let root = try makeTempDir("planar-stream")
        defer { try? FileManager.default.removeItem(at: root) }
        let planarDir = root.appendingPathComponent("frames")
        let tempDir = root.appendingPathComponent("tmp")
        try FileManager.default.createDirectory(at: planarDir, withIntermediateDirectories: true)

        try writePlanarFile(url: planarDir.appendingPathComponent("01.raw"), width: 4, height: 3) { x, y in
            (UInt16(100 + x * 10 + y), UInt16(200 + x * 10 + y), UInt16(300 + x * 10 + y))
        }
        try writePlanarFile(url: planarDir.appendingPathComponent("02.raw"), width: 6, height: 2) { x, y in
            (UInt16(1000 + x * 10 + y), UInt16(2000 + x * 10 + y), UInt16(3000 + x * 10 + y))
        }

        let env = RollEnv(repoRoot: root, tempDir: tempDir, eepromDir: nil, preferGPU: false)
        let meta = try PlanarFolder.assemblePlanarRoll(env: env, dir: planarDir, film: .c41)
        #expect(meta.rows == 5)
        #expect(meta.cols == 6)
        #expect(!meta.ir)
        #expect(meta.boxes == [[0, 0, 3, 6], [3, 0, 5, 6]])

        let mapped = try Npy.mapRead(meta.ribbon)
        let full = try mapped.readCropU16(r0: 0, c0: 0, r1: 5, c1: 6)
        #expect(full[0, 0, 0] == 4 * 100 + 300)
        #expect(full[0, 0, 1] == 4 * 200 + 300)
        #expect(full[0, 0, 2] == 4 * 300 + 300)
        #expect(full[2, 3, 0] == 4 * 132 + 300)
        #expect(full[1, 4, 0] == 0)
        #expect(full[1, 5, 2] == 0)
        #expect(full[3, 0, 0] == 4 * 1000 + 300)
        #expect(full[4, 5, 2] == 4 * 3051 + 300)

        let leftover = try FileManager.default.contentsOfDirectory(atPath: tempDir.path).filter { $0.hasSuffix(".tmp") }
        #expect(leftover.isEmpty)
    }

    @Test("exportWorkerLimit caps non-ICE/ICE workers and applies thermal backoff")
    func testExportWorkerLimitCapsAndThermalBackoff() {
        let bigMem: Int64 = 64 * 1024 * 1024 * 1024
        #expect(RollEngine.exportWorkerLimit(processorCount: 16, thermalState: .nominal, useICE: false, physicalMemory: bigMem) == 6)
        #expect(RollEngine.exportWorkerLimit(processorCount: 8, thermalState: .nominal, useICE: false, physicalMemory: bigMem) == 4)
        #expect(RollEngine.exportWorkerLimit(processorCount: 1, thermalState: .nominal, useICE: false, physicalMemory: bigMem) == 1)
        #expect(RollEngine.exportWorkerLimit(processorCount: 16, thermalState: .nominal, useICE: true, physicalMemory: bigMem) == 3)
        #expect(RollEngine.exportWorkerLimit(processorCount: 16, thermalState: .serious, useICE: false, physicalMemory: bigMem) == 2)
        #expect(RollEngine.exportWorkerLimit(processorCount: 16, thermalState: .serious, useICE: true, physicalMemory: bigMem) == 2)
        #expect(RollEngine.exportWorkerLimit(processorCount: 16, thermalState: .critical, useICE: false, physicalMemory: bigMem) == 1)
        #expect(RollEngine.exportWorkerLimit(processorCount: 16, thermalState: .critical, useICE: true, physicalMemory: bigMem) == 1)
    }

    @Test("measureRollRedDensityScale ignores normal blue-heavy rolls and clamps severe compression")
    func testMeasureRollRedDensityScaleIgnoresNormalBlueHeavyAndClampsSevere() {
        var normal = ImageU16(rows: 100, cols: 100, channels: 3)
        for y in 0..<100 {
            let t = Double(y) / 99.0
            let r = UInt16(300.0 + 1000.0 * pow(10.0, t * 0.51))
            let gb = UInt16(300.0 + 1000.0 * pow(10.0, t * 0.60))
            for x in 0..<100 {
                normal[y, x, 0] = r
                normal[y, x, 1] = gb
                normal[y, x, 2] = gb
            }
        }
        #expect(RollEngine.measureRollRedDensityScale(rgb: normal, frameRows: [(0, 100)]) == 1.0)

        var severe = ImageU16(rows: 100, cols: 100, channels: 3)
        for y in 0..<100 {
            let t = Double(y) / 99.0
            let r = UInt16(300.0 + 1000.0 * pow(10.0, t * 0.12))
            let gb = UInt16(300.0 + 1000.0 * pow(10.0, t * 0.80))
            for x in 0..<100 {
                severe[y, x, 0] = r
                severe[y, x, 1] = gb
                severe[y, x, 2] = gb
            }
        }
        let s = RollEngine.measureRollRedDensityScale(rgb: severe, frameRows: [(0, 100)])
        #expect(s > 1.0)
        #expect(s <= 1.65)
    }
}
