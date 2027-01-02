import Foundation
import CoreGraphics
import ImageIO
import Testing
import PakonTestFixtures
@testable import PakonImage
import PakonImageContracts
import PakonImageDecode
import PakonProto
import PakonSidecar

@Suite("Frontier Image Integration")
struct FrontierIntegrationTests {
    private func makeTempDir(_ prefix: String) throws -> URL {
        try TestFixtures.makeTempDir(prefix: "pakon-img-frontier-\(prefix)")
    }

    /// Builds a synthetic C-41 raw file with open-gate head, clear leader, and `frameCount` frames.
    private func writeSyntheticC41Raw(
        dir: URL,
        name: String = "roll.raw",
        width: Int = 1000,
        openGateRows: Int = 140,
        leaderRows: Int = 360,
        frameRows: Int = 1500,
        gapRows: Int = 180,
        frameCount: Int = 2,
        duties: [Double]? = [381.0, 235.0, 79.0, 523.0],
        scanDuties: [Double]? = [400.0, 250.0, 85.0, 523.0],
        flatFilm: String = "c41"
    ) throws -> (rawURL: URL, rowSamples: Int, totalRows: Int) {
        let rowSamples = width * 4
        let totalRows = openGateRows + leaderRows + frameCount * (frameRows + gapRows)
        let rowBytes = rowSamples * MemoryLayout<UInt16>.stride
        let rawURL = dir.appendingPathComponent(name)

        func makeRow(rVal: UInt16, gVal: UInt16, bVal: UInt16, irVal: UInt16 = 52000) -> [UInt16] {
            var row = [UInt16](repeating: 0, count: rowSamples)
            for x in 0..<width {
                let off = 3 * x
                row[off] = (x == 0) ? (rVal | 1) : (rVal & ~1)
                row[off + 1] = gVal & ~1
                row[off + 2] = bVal & ~1
                row[3 * width + x] = irVal & ~1
            }
            return row
        }

        let gateRow = makeRow(rVal: 60000, gVal: 60000, bVal: 60000)
        let leaderRow = makeRow(rVal: 42000, gVal: 31000, bVal: 20000)

        let bands = 8
        var frameTemplates: [[UInt16]] = []
        for bIdx in 0..<bands {
            let fy = Double(bIdx) / Double(max(1, bands - 1))
            var row = [UInt16](repeating: 0, count: rowSamples)
            for x in 0..<width {
                let fx = Double(x) / Double(max(1, width - 1))
                let r = UInt16(3500 + fy * 14000 + fx * 3000)
                let g = UInt16(4200 + (1.0 - fy) * 12000 + fx * 2500)
                let b = UInt16(3000 + fx * 15000)
                let off = 3 * x
                row[off] = (x == 0) ? (r | 1) : (r & ~1)
                row[off + 1] = g & ~1
                row[off + 2] = b & ~1
                row[3 * width + x] = 52000 & ~1
            }
            frameTemplates.append(row)
        }

        var data = Data(count: totalRows * rowBytes)
        data.withUnsafeMutableBytes { dstRaw in
            guard let dstBase = dstRaw.baseAddress else { return }
            gateRow.withUnsafeBytes { gRaw in
                leaderRow.withUnsafeBytes { lRaw in
                    for y in 0..<totalRows {
                        let dst = dstBase.advanced(by: y * rowBytes)
                        if y < openGateRows {
                            memcpy(dst, gRaw.baseAddress!, rowBytes)
                        } else if y < openGateRows + leaderRows {
                            memcpy(dst, lRaw.baseAddress!, rowBytes)
                        } else {
                            let rel = y - (openGateRows + leaderRows)
                            let period = frameRows + gapRows
                            let inPeriod = rel % period
                            if inPeriod < frameRows {
                                let band = min(bands - 1, (inPeriod * bands) / frameRows)
                                _ = frameTemplates[band].withUnsafeBytes { fRaw in
                                    memcpy(dst, fRaw.baseAddress!, rowBytes)
                                }
                            } else {
                                memcpy(dst, lRaw.baseAddress!, rowBytes)
                            }
                        }
                    }
                }
            }
        }
        try data.write(to: rawURL)

        let flat = FlatJson(
            line_px: width,
            px0: 0,
            black_px: 0,
            dark: [[Double]](repeating: [Double](repeating: 300.0, count: width), count: 3),
            bright: [[Double]](repeating: [Double](repeating: 64300.0, count: width), count: 4),
            film: flatFilm,
            duties: duties,
            scan_duties: scanDuties,
            row_samples: rowSamples,
            ir_lane: true
        )
        let flatData = try JSONEncoder().encode(flat)
        let flatObj = try JSONSerialization.jsonObject(with: flatData)
        try Sidecar.set(rawURL, section: .flat, value: flatObj)
        return (rawURL, rowSamples, totalRows)
    }

    @Test("RollEngine.engines enables Frontier exclusively for C-41 when oem/fdia is valid")
    func enginesAvailabilityMatrix() throws {
        let dir = try makeTempDir("engines")
        defer { try? FileManager.default.removeItem(at: dir) }

        let envValid = RollEnv(repoRoot: TestFixtures.repoRoot, tempDir: dir.appendingPathComponent("t1"), eepromDir: nil)
        let c41Engines = RollEngine.engines(env: envValid, film: .c41)
        let c41Frontier = try #require(c41Engines.first { $0.id == ColorEngineKind.frontier.rawValue })
        #expect(c41Frontier.available)
        #expect(c41Frontier.reason == nil)
        #expect(c41Frontier.name == "Frontier")

        for nonC41 in [FilmKind.slide, .bw, .bwc41] {
            let infos = RollEngine.engines(env: envValid, film: nonC41)
            let fr = try #require(infos.first { $0.id == ColorEngineKind.frontier.rawValue })
            #expect(!fr.available)
            #expect(fr.reason == "C-41 colour negative rolls only.")
            #expect(!ColorEngineKind.frontier.supportsPrintLut(for: nonC41))
        }
        #expect(!ColorEngineKind.frontier.supportsPrintLut(for: .c41))
        #expect(!ColorEngineKind.frontier.usesRpdTable)
        #expect(ColorEngineKind.frontier.isColorNegativeOnly)

        // Missing oem/fdia -> unavailable
        let missingRoot = dir.appendingPathComponent("missing-repo")
        try FileManager.default.createDirectory(at: missingRoot, withIntermediateDirectories: true)
        let envMissing = RollEnv(repoRoot: missingRoot, tempDir: dir.appendingPathComponent("t2"))
        let missingFrontier = try #require(RollEngine.engines(env: envMissing, film: .c41).first { $0.id == ColorEngineKind.frontier.rawValue })
        #expect(!missingFrontier.available)
        #expect(missingFrontier.reason == "Frontier assets (oem/fdia) missing.")

        // Corrupt oem/fdia SHA-256 -> unavailable
        let corruptRoot = dir.appendingPathComponent("corrupt-repo")
        let corruptFdia = corruptRoot.appendingPathComponent("oem/fdia")
        try FileManager.default.createDirectory(at: corruptRoot.appendingPathComponent("oem"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: TestFixtures.repoRoot.appendingPathComponent("oem/fdia"), to: corruptFdia)
        let targetFile = corruptFdia.appendingPathComponent("c41_base.f64")
        var bytes = try Data(contentsOf: targetFile)
        bytes[0] ^= 0xFF
        try bytes.write(to: targetFile)

        let envCorrupt = RollEnv(repoRoot: corruptRoot, tempDir: dir.appendingPathComponent("t3"))
        let corruptFrontier = try #require(RollEngine.engines(env: envCorrupt, film: .c41).first { $0.id == ColorEngineKind.frontier.rawValue })
        #expect(!corruptFrontier.available)
    }

    @Test("sba::film_base (NpyArray and ImageU16 overloads) matches 99.9th percentile over central 3/4 width")
    func filmBaseOverloadsAndEdgeCases() throws {
        let dir = try makeTempDir("filmbase")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rows = 500
        let cols = 160
        let rowsPerMm = 20.0
        let openGateEnd = 40
        let firstFrame = 340
        var img = ImageU16(rows: rows, cols: cols, channels: 3)

        let c0 = cols / 8
        let c1 = cols - cols / 8
        for r in 0..<rows {
            for x in 0..<cols {
                let inCenter = (x >= c0 && x < c1)
                let rv: UInt16
                let gv: UInt16
                let bv: UInt16
                if r < openGateEnd {
                    rv = 60000; gv = 60000; bv = 60000
                } else if r < firstFrame {
                    if !inCenter {
                        // Outer 1/8 columns must be ignored by filmBase
                        rv = 65000; gv = 65000; bv = 65000
                    } else if r == openGateEnd + 30 && x == c0 {
                        // 1 extreme pixel in a >2000-pixel window (<0.1%) shouldn't dominate 99.9th percentile
                        rv = 42000; gv = 31000; bv = 20000
                    } else {
                        rv = 40000; gv = 30000; bv = 20000
                    }
                } else {
                    rv = 12000; gv = 10000; bv = 8000
                }
                img[r, x, 0] = rv
                img[r, x, 1] = gv
                img[r, x, 2] = bv
            }
        }

        let npyURL = dir.appendingPathComponent("rib.npy")
        try Npy.writeImageU16(npyURL, img)
        let mapped = try Npy.mapRead(npyURL)

        let fromU16 = try #require(RollEngine.filmBase(rgb: img, firstFrame: firstFrame, rowsPerMm: rowsPerMm))
        let fromNpy = try #require(RollEngine.filmBase(mapped: mapped, firstFrame: firstFrame, rowsPerMm: rowsPerMm))
        #expect(fromU16.count == 3)
        #expect(fromU16 == fromNpy)
        #expect(abs(fromU16[0] - 40000.0) < 1.0)
        #expect(abs(fromU16[1] - 30000.0) < 1.0)
        #expect(abs(fromU16[2] - 20000.0) < 1.0)

        // Too short clear leader (< minMm = 2.0 * rowsPerMm = 40 rows after 2*margin = 40 rows) -> nil
        #expect(RollEngine.filmBase(rgb: img, firstFrame: openGateEnd + 60, rowsPerMm: rowsPerMm) == nil)
        #expect(RollEngine.filmBase(mapped: mapped, firstFrame: openGateEnd + 60, rowsPerMm: rowsPerMm) == nil)

        // No film arrival (< 90% open gate) -> nil
        let allGate = ImageU16(rows: 200, cols: 80, channels: 3, data: [UInt16](repeating: 60000, count: 200 * 80 * 3))
        #expect(RollEngine.filmBase(rgb: allGate, firstFrame: 150, rowsPerMm: rowsPerMm) == nil)
    }

    enum PrescanBranchCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case streamed
        case repacked
        case nonRepacked = "non-repacked"
        case badDuty = "bad-duty"
        case slide

        var testDescription: String { rawValue }
    }

    @Test(
        "Prescan extracts leader and dutyRatio across streamed, repacked, non-repacked, bad-duty, and slide branches",
        arguments: PrescanBranchCase.allCases
    )
    func prescanExtractsLeaderAndDutyRatioAcrossAllBranches(_ branch: PrescanBranchCase) throws {
        let dir = try makeTempDir("prescan-\(branch.rawValue)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let eep = try TestFixtures.eepromDir("F135-2233")
        let env = RollEnv(repoRoot: TestFixtures.repoRoot, tempDir: dir.appendingPathComponent("tmp"), eepromDir: eep)

        func expectStandardDutyRatio(_ meta: RollMeta) throws {
            let duty = try #require(meta.dutyRatio)
            #expect(abs(duty[0] - (400.0 / 381.0)) < 1e-6)
            #expect(abs(duty[1] - (250.0 / 235.0)) < 1e-6)
            #expect(abs(duty[2] - (85.0 / 79.0)) < 1e-6)
        }

        switch branch {
        case .streamed:
            let (sRaw, _, _) = try writeSyntheticC41Raw(dir: dir)
            let sMeta = try RollEngine.prescan(env: env, rawURL: sRaw, film: .c41, format: .full)
            #expect(sMeta.boxes.count == 2)
            let sLeader = try #require(sMeta.leader)
            #expect(sLeader.count == 3)
            #expect(sLeader.allSatisfy { $0 > 10000.0 && $0 < 65000.0 })
            try expectStandardDutyRatio(sMeta)

        case .repacked:
            let (rRaw, rSamples, rRows) = try writeSyntheticC41Raw(dir: dir, openGateRows: 300)
            try Sidecar.set(rRaw, section: .strips, value: [
                "version": 1,
                "row_samples": rSamples,
                "strips": [
                    ["start": 0, "film": 260, "end": rRows]
                ]
            ])
            let rMeta = try RollEngine.prescan(env: env, rawURL: rRaw, film: .c41, format: .full)
            #expect(rMeta.moved == true)
            #expect(rMeta.boxes.count == 2)
            let rLeader = try #require(rMeta.leader)
            #expect(rLeader.count == 3)
            #expect(abs(rLeader[0] - 42000.0) < 2500.0)
            #expect(abs(rLeader[1] - 31000.0) < 2500.0)
            #expect(abs(rLeader[2] - 20000.0) < 2500.0)
            try expectStandardDutyRatio(rMeta)

        case .nonRepacked:
            let (nRaw, nSamples, nRows) = try writeSyntheticC41Raw(dir: dir)
            try Sidecar.set(nRaw, section: .strips, value: [
                "version": 1,
                "row_samples": nSamples,
                "strips": [
                    ["start": 0, "end": nRows]
                ]
            ])
            let nMeta = try RollEngine.prescan(env: env, rawURL: nRaw, film: .c41, format: .full)
            #expect(nMeta.moved == false)
            #expect(nMeta.boxes.count == 2)
            #expect(nMeta.leader?.count == 3)
            try expectStandardDutyRatio(nMeta)

        case .badDuty:
            let (badRaw, _, _) = try writeSyntheticC41Raw(dir: dir, duties: [0.0, 235.0, 79.0, 523.0])
            let badMeta = try RollEngine.prescan(env: env, rawURL: badRaw, film: .c41, format: .full)
            #expect(badMeta.dutyRatio == nil)

        case .slide:
            let (slRaw, _, _) = try writeSyntheticC41Raw(dir: dir, flatFilm: "slide")
            let slMeta = try RollEngine.prescan(env: env, rawURL: slRaw, film: .slide, format: .full)
            #expect(slMeta.dutyRatio == nil)
            #expect(slMeta.leader == nil)
        }
    }

    @Test("RollExporter.exportFrames maps skipped-frame rollFrameMap and cachedCleanedCrop indices accurately")
    func exportFramesSkippedFrameRollMapAndIceCacheParity() throws {
        let dir = try makeTempDir("skip-ice-map")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rowsPerFrame = 120
        let cols = 180
        let totalRows = rowsPerFrame * 3
        var rgb = ImageU16(rows: totalRows, cols: cols, channels: 3)
        var ir = PlaneU16(rows: totalRows, cols: cols)
        for y in 0..<totalRows {
            let f = y / rowsPerFrame
            for x in 0..<cols {
                // Distinct gradient per frame + deterministic dust speck in frame 1 & 2
                let baseR = UInt16(8000 + f * 4000 + (x * 40))
                let baseG = UInt16(10000 + f * 3000 + ((y % rowsPerFrame) * 50))
                let baseB = UInt16(12000 + f * 2000 + ((x + y) * 20))
                rgb[y, x, 0] = baseR
                rgb[y, x, 1] = baseG
                rgb[y, x, 2] = baseB
                let isDust = (f >= 1) && (abs(x - 90) <= 1) && (abs((y % rowsPerFrame) - 60) <= 1)
                ir[y, x] = isDust ? 18000 : 52000
            }
        }

        let ribURL = dir.appendingPathComponent("ribbon.npy")
        let irURL = dir.appendingPathComponent("ir_ribbon.npy")
        let irNoiseURL = dir.appendingPathComponent("ir_noise.npy")
        let previewURL = dir.appendingPathComponent("preview.jpg")
        try Npy.writeImageU16(ribURL, rgb)
        try Npy.writePlaneU16(irURL, ir)
        try Npy.writeF32(irNoiseURL, [Float](repeating: 0.01, count: cols))

        let boxes = [
            [0, 0, rowsPerFrame, cols],
            [rowsPerFrame, 0, rowsPerFrame * 2, cols],
            [rowsPerFrame * 2, 0, rowsPerFrame * 3, cols],
        ]
        let cropsAll = boxes.enumerated().map { idx, b in
            FrameCrop(r0: b[0], c0: b[1], r1: b[2], c1: b[3], orient: Orient(), adj: nil, rollFrameIndex: idx)
        }
        let eep = try TestFixtures.eepromDir("F135-2233")
        let env = RollEnv(repoRoot: TestFixtures.repoRoot, tempDir: dir.appendingPathComponent("tmp"), eepromDir: eep, preferGPU: false)
        let meta = RollMeta(
            ribbon: ribURL,
            irRibbon: irURL,
            irNoise: irNoiseURL,
            ir: true,
            rows: totalRows,
            cols: cols,
            previewRows: 100,
            previewCols: 60,
            boxes: boxes,
            oem: true,
            baseK: 1,
            preview: previewURL
        )
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let fullReq = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: irURL,
            irNoiseURL: irNoiseURL,
            outDir: dir.appendingPathComponent("full-out"),
            film: .c41,
            engine: .frontier,
            frames: cropsAll,
            formats: [.tiff],
            useICE: true,
            baseK: 1,
            baseCaptureDate: fixedDate,
            leader: [42000, 31000, 20000],
            allRollBoxes: boxes
        )
        let previewer = try RollEngine.previewer(env: env, req: fullReq, meta: meta)

        // Warm ICE cache specifically at roll index 1 and 2
        _ = try previewer.frameImageU8(index: 1, size: "big", crop: cropsAll[1], original: false, icePreview: true)
        _ = try previewer.frameImageU8(index: 2, size: "big", crop: cropsAll[2], original: false, icePreview: true)
        #expect(previewer.cachedCleanedCrop(index: 1, crop: cropsAll[1]) != nil)
        #expect(previewer.cachedCleanedCrop(index: 0, crop: cropsAll[1]) == nil)

        // Export subset skipping frame 0, WITHOUT explicit rollFrameIndex on the crops (resolved via allRollBoxes)
        let subsetCropsNoIdx = [
            FrameCrop(r0: boxes[1][0], c0: boxes[1][1], r1: boxes[1][2], c1: boxes[1][3]),
            FrameCrop(r0: boxes[2][0], c0: boxes[2][1], r1: boxes[2][2], c1: boxes[2][3]),
        ]
        let subsetReq = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: irURL,
            irNoiseURL: irNoiseURL,
            outDir: dir.appendingPathComponent("subset-out"),
            film: .c41,
            engine: .frontier,
            frames: subsetCropsNoIdx,
            formats: [.tiff],
            useICE: true,
            baseK: 1,
            baseCaptureDate: fixedDate.addingTimeInterval(1),
            leader: [42000, 31000, 20000],
            allRollBoxes: boxes
        )
        let fullFiles = try RollEngine.exportFrames(env: env, req: fullReq, previewer: nil)
        let subsetFiles = try RollEngine.exportFrames(env: env, req: subsetReq, previewer: previewer)
        #expect(fullFiles.count == 3)
        #expect(subsetFiles.count == 2)

        for subPos in 0..<2 {
            let fullTiff = try #require(fullFiles[subPos + 1].tiffURL)
            let subTiff = try #require(subsetFiles[subPos].tiffURL)
            let fullData = try Data(contentsOf: fullTiff)
            let subData = try Data(contentsOf: subTiff)
            #expect(fullData == subData)
        }

        // Also test middle-frame skip ([0, 2]) with slightly inset crops (testing matchBoxIndex center fallback)
        let insetSubsetCrops = [
            FrameCrop(r0: boxes[0][0] + 4, c0: 2, r1: boxes[0][2] - 4, c1: cols - 2),
            FrameCrop(r0: boxes[2][0] + 4, c0: 2, r1: boxes[2][2] - 4, c1: cols - 2),
        ]
        let insetFullCrops = [
            insetSubsetCrops[0],
            cropsAll[1],
            insetSubsetCrops[1],
        ]
        var insetFullReq = fullReq
        insetFullReq.outDir = dir.appendingPathComponent("inset-full-out")
        insetFullReq.frames = insetFullCrops
        var insetSubReq = subsetReq
        insetSubReq.outDir = dir.appendingPathComponent("inset-sub-out")
        insetSubReq.frames = insetSubsetCrops
        insetSubReq.baseCaptureDate = fixedDate
        let insetFullFiles = try RollEngine.exportFrames(env: env, req: insetFullReq)
        let insetSubFiles = try RollEngine.exportFrames(env: env, req: insetSubReq)
        #expect(try Data(contentsOf: try #require(insetFullFiles[0].tiffURL)) == Data(contentsOf: try #require(insetSubFiles[0].tiffURL)))
        // Frame 2 is at index 2 in insetFullFiles (date = fixedDate + 2) and index 1 in insetSubFiles (date = fixedDate + 1),
        // so compare decoded pixel buffers rather than file bytes with different EXIF timestamps.
        func tiffPixels(_ url: URL) throws -> [UInt8] {
            let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            var rgba = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(CGContext(
                data: &rgba, width: cg.width, height: cg.height,
                bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            return rgba
        }
        #expect(try tiffPixels(try #require(insetFullFiles[2].tiffURL)) == tiffPixels(try #require(insetSubFiles[1].tiffURL)))
    }

    @Test("RollRenderer uses sidecar neg_matrix over EEPROM, rejects malformed neg_matrix, skips scaleNegMatrixRed, and exports 4+ Frontier frames safely")
    func sidecarNegMatrixAndFrontierConcurrency() throws {
        let dir = try makeTempDir("negmat-conc")
        defer { try? FileManager.default.removeItem(at: dir) }

        let rowsPerFrame = 120
        let cols = 160
        let frameCount = 4 // >= 4 exercises maxWorkers = min(maxWorkers, 3) and ParallelContext.isInOuterParallelism
        var rgb = ImageU16(rows: rowsPerFrame * frameCount, cols: cols, channels: 3)
        for y in 0..<rgb.rows {
            let fy = Double(y % rowsPerFrame) / Double(max(1, rowsPerFrame - 1))
            for x in 0..<cols {
                let fx = Double(x) / Double(max(1, cols - 1))
                // Severely compressed red channel (small R span vs large G/B span) so measureRollRedDensityScale > 1.0
                rgb[y, x, 0] = UInt16(18000 + fy * 3000 + fx * 1500)
                rgb[y, x, 1] = UInt16(4000 + fy * 22000 + fx * 8000)
                rgb[y, x, 2] = UInt16(3000 + (1.0 - fy) * 20000 + fx * 9000)
            }
        }
        let redScale = RollEngine.measureRollRedDensityScale(rgb: rgb, frameRows: (0..<frameCount).map { ($0 * rowsPerFrame, ($0 + 1) * rowsPerFrame) })
        #expect(redScale > 1.1)

        let ribURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rgb)
        let boxes = (0..<frameCount).map { [$0 * rowsPerFrame, 0, ($0 + 1) * rowsPerFrame, cols] }
        let crops = boxes.enumerated().map { idx, b in
            FrameCrop(r0: b[0], c0: b[1], r1: b[2], c1: b[3], rollFrameIndex: idx)
        }
        let eep = try TestFixtures.eepromDir("F135-2233")
        let env = RollEnv(repoRoot: TestFixtures.repoRoot, tempDir: dir.appendingPathComponent("tmp"), eepromDir: eep, preferGPU: false)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. Export 4+ frames with EEPROM only (verifies concurrency cap + redScale != 1.0 is ignored by Frontier)
        let rawNoSidecar = dir.appendingPathComponent("no-sidecar.raw")
        try Data(repeating: 0x11, count: 64).write(to: rawNoSidecar)
        let reqEeprom = ExportRequest(
            ribbonURL: ribURL,
            outDir: dir.appendingPathComponent("out-eep"),
            film: .c41,
            engine: .frontier,
            frames: crops,
            formats: [.tiff],
            useICE: false,
            rawURL: rawNoSidecar,
            baseK: 1,
            baseCaptureDate: fixedDate,
            leader: [42000, 31000, 20000],
            allRollBoxes: boxes
        )
        let eepFiles = try RollEngine.exportFrames(env: env, req: reqEeprom)
        #expect(eepFiles.count == 4)

        // 2. Sidecar with valid distinct 3x10 neg_matrix changes Frontier rendering vs EEPROM-only
        let rawValidSidecar = dir.appendingPathComponent("valid-negmat.raw")
        try Data(repeating: 0x11, count: 64).write(to: rawValidSidecar)
        let customMat: [[Double]] = [
            [1.35, -0.15, 0.05, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
            [-0.08, 1.20, -0.05, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
            [0.04, -0.10, 1.30, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        ]
        try Sidecar.set(rawValidSidecar, section: .flat, value: ["neg_matrix": customMat])
        var reqValidSidecar = reqEeprom
        reqValidSidecar.rawURL = rawValidSidecar
        reqValidSidecar.outDir = dir.appendingPathComponent("out-valid-sidecar")
        reqValidSidecar.frames = [crops[0]]
        let validSidecarFiles = try RollEngine.exportFrames(env: env, req: reqValidSidecar)
        let eepData0 = try Data(contentsOf: try #require(eepFiles[0].tiffURL))
        let customData0 = try Data(contentsOf: try #require(validSidecarFiles[0].tiffURL))
        #expect(eepData0 != customData0)

        // 3. Sidecar with malformed Bool inside neg_matrix falls back cleanly to EEPROM-only output
        let rawBadSidecar = dir.appendingPathComponent("bad-negmat.raw")
        try Data(repeating: 0x11, count: 64).write(to: rawBadSidecar)
        let badMat: [[Any]] = [
            [true, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
            [0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
            [0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
        ]
        try Sidecar.set(rawBadSidecar, section: .flat, value: ["neg_matrix": badMat])
        var reqBadSidecar = reqEeprom
        reqBadSidecar.rawURL = rawBadSidecar
        reqBadSidecar.outDir = dir.appendingPathComponent("out-bad-sidecar")
        reqBadSidecar.frames = [crops[0]]
        let badSidecarFiles = try RollEngine.exportFrames(env: env, req: reqBadSidecar)
        let badData0 = try Data(contentsOf: try #require(badSidecarFiles[0].tiffURL))
        #expect(badData0 == eepData0)

        // 4. Verify RollRenderer.releaseKept() + Frontier post16Cache drop keeps export intact
        let meta = RollMeta(
            ribbon: ribURL, ir: false, rows: rgb.rows, cols: cols,
            previewRows: 60, previewCols: 80, boxes: boxes, oem: true, baseK: 1,
            preview: dir.appendingPathComponent("prev.jpg")
        )
        let prev = try RollEngine.previewer(env: env, req: reqEeprom, meta: meta)
        _ = try prev.frameImageU8(index: 0, size: "small", crop: crops[0], original: false, icePreview: false)
        let expWithPrev = try RollEngine.exportFrames(env: env, req: reqEeprom, previewer: prev)
        #expect(expWithPrev.count == 4)
        #expect(try Data(contentsOf: try #require(expWithPrev[0].tiffURL)) == eepData0)

        // 5. RollRenderer.supportsReuse gates reuse on filmChannel, Auto dxFilmOverride, and rollBoxes
        let renderer = prev.cachedRenderer
        // Auto-detect picks Opticolor NC200 on this severely red-compressed synthetic roll
        #expect(prev.resolvedFrontierChannel == .opticolorNC200)
        #expect(renderer.supportsReuse(for: reqEeprom, repoRoot: env.repoRoot))

        var reqLookChanged = reqEeprom
        reqLookChanged.frontierSettings.look = .vivid
        #expect(renderer.supportsReuse(for: reqLookChanged, repoRoot: env.repoRoot))

        var reqChannelChanged = reqEeprom
        reqChannelChanged.frontierSettings.filmChannel = .standard
        #expect(!renderer.supportsReuse(for: reqChannelChanged, repoRoot: env.repoRoot))

        var reqDxChanged = reqEeprom
        reqDxChanged.dxFilmOverride = FilmInfo(name: "Kodak Ektar 100", iso: 100, product: 0, generation: 0)
        #expect(!renderer.supportsReuse(for: reqDxChanged, repoRoot: env.repoRoot))

        var reqBoxesChanged = reqEeprom
        reqBoxesChanged.allRollBoxes = [[0, 0, 120, cols]]
        #expect(!renderer.supportsReuse(for: reqBoxesChanged, repoRoot: env.repoRoot))

        // Exporting with a changed filmChannel (.standard vs Auto->.opticolorNC200) ignores mismatched previewer
        reqChannelChanged.outDir = dir.appendingPathComponent("out-standard-channel")
        reqChannelChanged.frames = [crops[0]]
        let stdFiles = try RollEngine.exportFrames(env: env, req: reqChannelChanged, previewer: prev)
        let stdData0 = try Data(contentsOf: try #require(stdFiles[0].tiffURL))
        #expect(stdData0 != eepData0)
    }
}
