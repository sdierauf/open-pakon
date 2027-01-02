import Foundation
import CoreGraphics
import ImageIO
import Testing
@testable import PakonCore
@testable import PakonCoreBase
@testable import PakonImage
import PakonImageContracts
import PakonImageOutput
import PakonProto
import PakonSidecar
import PakonTestFixtures
import PakonTestSupport

@Suite("Frontier End-to-End Tests")
struct FrontierE2ETests {
    enum PrescanBranch: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case streamed
        case repacked
        case nonRepacked = "non-repacked"

        var testDescription: String { rawValue }

        var expectedMoved: Bool? {
            switch self {
            case .streamed: return nil
            case .repacked: return true
            case .nonRepacked: return false
            }
        }

        func stripsEntry(totalRows: Int) -> [String: Any]? {
            switch self {
            case .streamed: return nil
            case .repacked: return ["start": 0, "film": 260, "end": totalRows]
            case .nonRepacked: return ["start": 0, "end": totalRows]
            }
        }
    }

    @MainActor
    private func waitUntil(timeout: TimeInterval = 30.0, _ predicate: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return predicate()
    }

    private func writeSyntheticC41RawWithLeader(
        dir: URL,
        name: String = "frontier-roll.raw",
        width: Int = 1000,
        openGateRows: Int = 300,
        leaderRows: Int = 360,
        frameRows: Int = 1500,
        gapRows: Int = 180,
        frameCount: Int = 2
    ) throws -> (rawURL: URL, rowSamples: Int, totalRows: Int) {
        let rowSamples = width * 4
        let totalRows = openGateRows + leaderRows + frameCount * (frameRows + gapRows)
        let rowBytes = rowSamples * MemoryLayout<UInt16>.stride
        let rawURL = dir.appendingPathComponent(name)

        func makeRow(rVal: UInt16, gVal: UInt16, bVal: UInt16) -> [UInt16] {
            var row = [UInt16](repeating: 0, count: rowSamples)
            for x in 0..<width {
                let off = 3 * x
                row[off] = (x == 0) ? (rVal | 1) : (rVal & ~1)
                row[off + 1] = gVal & ~1
                row[off + 2] = bVal & ~1
                row[3 * width + x] = 52000 & ~1
            }
            return row
        }

        let gateRow = makeRow(rVal: 60000, gVal: 60000, bVal: 60000)
        let leaderRow = makeRow(rVal: 42000, gVal: 31000, bVal: 20000)

        let bands = 12
        var frameTemplates: [[UInt16]] = []
        for bIdx in 0..<bands {
            let fy = Double(bIdx) / Double(bands - 1)
            var row = [UInt16](repeating: 0, count: rowSamples)
            for x in 0..<width {
                let fx = Double(x) / Double(width - 1)
                let r = UInt16(3000 + fy * 16000 + fx * 3000)
                let g = UInt16(3500 + (1.0 - fy) * 14000 + fx * 2500)
                let b = UInt16(2500 + fx * 15000)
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
            dark: [[Double]](repeating: [Double](repeating: 400.0, count: width), count: 3),
            bright: [[Double]](repeating: [Double](repeating: 56000.0, count: width), count: 4),
            film: "c41",
            duties: [381.0, 235.0, 79.0, 523.0],
            scan_duties: [395.0, 240.0, 82.0, 523.0],
            row_samples: rowSamples,
            ir_lane: true
        )
        let flatData = try JSONEncoder().encode(flat)
        let flatObj = try JSONSerialization.jsonObject(with: flatData)
        try Sidecar.set(rawURL, section: .flat, value: flatObj)
        return (rawURL, rowSamples, totalRows)
    }

    private func decodeImageDimensions(_ url: URL) throws -> (width: Int, height: Int) {
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        return (cg.width, cg.height)
    }

    private func decodeMeanRGB(_ url: URL) throws -> (r: Double, g: Double, b: Double, width: Int, height: Int) {
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let w = cg.width
        let h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var sr = 0.0, sg = 0.0, sb = 0.0
        for i in 0..<(w * h) {
            sr += Double(rgba[i * 4])
            sg += Double(rgba[i * 4 + 1])
            sb += Double(rgba[i * 4 + 2])
        }
        let n = Double(max(1, w * h))
        return (sr / n, sg / n, sb / n, w, h)
    }

    private func decodeRGBPixels(_ url: URL) throws -> [UInt8] {
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        let w = cg.width
        let h = cg.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: &rgba, width: w, height: h,
            bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return rgba
    }

    @Test(
        "Synthetic C-41 roll across prescan branches -> previewer(engine: .frontier) -> exportFrames(engine: .frontier)",
        arguments: PrescanBranch.allCases
    )
    func allThreePrescanBranchesToFrontierPreviewAndExport(_ branch: PrescanBranch) throws {
        let bDir = try TestFixtures.makeTempDir(prefix: "pakon-frontier-e2e-\(branch.rawValue)")
        defer { try? FileManager.default.removeItem(at: bDir) }
        let eep = try TestFixtures.eepromDir("F135-2233")

        let (rawURL, rowSamples, totalRows) = try writeSyntheticC41RawWithLeader(dir: bDir)

        if let strip = branch.stripsEntry(totalRows: totalRows) {
            try Sidecar.set(rawURL, section: .strips, value: [
                "version": 1,
                "row_samples": rowSamples,
                "strips": [strip]
            ])
        }

        let env = RollEnv(
            repoRoot: TestFixtures.repoRoot,
            tempDir: bDir.appendingPathComponent("tmp"),
            eepromDir: eep,
            preferGPU: false
        )
        let meta = try RollEngine.prescan(env: env, rawURL: rawURL, film: .c41, format: .full)
        if let expectedMoved = branch.expectedMoved {
            #expect(meta.moved == expectedMoved)
        }
        #expect(meta.boxes.count == 2, "\(branch.rawValue) expected 2 boxes")
        #expect(meta.leader?.count == 3, "\(branch.rawValue) expected leader")
        #expect(meta.dutyRatio?.count == 3, "\(branch.rawValue) expected dutyRatio")

        let crops = meta.boxes.enumerated().map { idx, b in
            FrameCrop(r0: b[0], c0: b[1], r1: b[2], c1: b[3], orient: Orient(), adj: nil, rollFrameIndex: idx)
        }
        let outDir = bDir.appendingPathComponent("export")
        let req = ExportRequest(
            ribbonURL: meta.ribbon,
            irRibbonURL: meta.irRibbon,
            irNoiseURL: meta.irNoise,
            outDir: outDir,
            film: .c41,
            engine: .frontier,
            frames: crops,
            dmin: meta.dmin,
            formats: [.jpeg, .tiff],
            useICE: true,
            rawURL: rawURL,
            baseK: meta.baseK,
            leader: meta.leader,
            dutyRatio: meta.dutyRatio,
            allRollBoxes: meta.boxes
        )

        let previewer = try RollEngine.previewer(env: env, req: req, meta: meta)
        let prev0 = try previewer.frameImageU8(index: 0, size: "small", crop: crops[0], original: false, icePreview: false)
        #expect(prev0.rows > 0 && prev0.cols > 0 && prev0.channels == 3)

        let exported = try RollEngine.exportFrames(env: env, req: req, previewer: previewer)
        #expect(exported.count == 2)
        for ff in exported {
            let jpg = try #require(ff.jpegURL)
            let tif = try #require(ff.tiffURL)
            #expect(FileManager.default.fileExists(atPath: jpg.path))
            #expect(FileManager.default.fileExists(atPath: tif.path))
            let jpgStats = try decodeMeanRGB(jpg)
            let tifDim = try decodeImageDimensions(tif)
            #expect((jpgStats.width, jpgStats.height) == tifDim)
            #expect(jpgStats.width > 0 && jpgStats.height > 0)
            #expect(jpgStats.r > 5.0 && jpgStats.g > 5.0 && jpgStats.b > 5.0)
        }
    }

    /// Maps normalized point `(nx, ny)` in `[0, 1]^2` of a raw crop through `Orient.apply(..., baseK:)`.
    private func expectedUprightNormalizedCorner(
        nx: Double,
        ny: Double,
        rawRows: Int,
        rawCols: Int,
        orient: Orient,
        baseK: Int
    ) -> (nx: Double, ny: Double) {
        var marker = ImageU8(rows: rawRows, cols: rawCols, channels: 3)
        let sy = min(max(Int(ny * Double(rawRows)), 0), rawRows - 1)
        let sx = min(max(Int(nx * Double(rawCols)), 0), rawCols - 1)
        marker[sy, sx, 0] = 255
        let turned = orient.applyU8(marker, baseK: baseK)
        for y in 0..<turned.rows {
            for x in 0..<turned.cols {
                if turned[y, x, 0] == 255 {
                    return (
                        (Double(x) + 0.5) / Double(turned.cols),
                        (Double(y) + 0.5) / Double(turned.rows)
                    )
                }
            }
        }
        return (0.5, 0.5)
    }

    private func brightestCornerQuadrant(_ img: ImageU8) -> (isRight: Bool, isBottom: Bool) {
        let midY = img.rows / 2
        let midX = img.cols / 2
        var sums = [0.0, 0.0, 0.0, 0.0] // TL, TR, BL, BR
        var counts = [0, 0, 0, 0]
        for y in 0..<img.rows {
            for x in 0..<img.cols {
                let q = (y >= midY ? 2 : 0) + (x >= midX ? 1 : 0)
                let luma = Double(img[y, x, 0]) + Double(img[y, x, 1]) + Double(img[y, x, 2])
                sums[q] += luma
                counts[q] += 1
            }
        }
        let means = (0..<4).map { sums[$0] / Double(max(1, counts[$0])) }
        let best = means.enumerated().max(by: { $0.element < $1.element })?.offset ?? 0
        return (isRight: (best & 1) != 0, isBottom: (best & 2) != 0)
    }

    @Test("Zero double-rotation across all 8 D4 orientations (preview miss, cache hit, ICE preview, Loupe, and export)")
    func zeroDoubleRotationAcrossAll8D4Orientations() throws {
        let root = try TestFixtures.makeTempDir(prefix: "pakon-frontier-d4")
        defer { try? FileManager.default.removeItem(at: root) }

        let rows = 120
        let cols = 180
        var rgb = ImageU16(rows: rows, cols: cols, channels: 3)
        var ir = PlaneU16(rows: rows, cols: cols)
        // Give the frame a full tonal gradient so FDIA's nega_ae solver fits cleanly,
        // while keeping the raw top-left quadrant (y < rows/2, x < cols/2) distinctly brightest
        // in rendered positive space (lowest raw negative density).
        for y in 0..<rows {
            let fy = Double(y) / Double(max(1, rows - 1))
            for x in 0..<cols {
                let fx = Double(x) / Double(max(1, cols - 1))
                let inMarker = (y < rows / 2) && (x < cols / 2)
                if inMarker {
                    rgb[y, x, 0] = UInt16(3500 + fy * 3000 + fx * 2500)
                    rgb[y, x, 1] = UInt16(3000 + fy * 2500 + fx * 2000)
                    rgb[y, x, 2] = UInt16(2400 + fy * 2000 + fx * 1800)
                } else {
                    rgb[y, x, 0] = UInt16(18000 + fy * 12000 + fx * 9000)
                    rgb[y, x, 1] = UInt16(14000 + fy * 9000 + fx * 7000)
                    rgb[y, x, 2] = UInt16(10000 + fy * 6500 + fx * 5000)
                }
                ir[y, x] = 52000
            }
        }

        let ribURL = root.appendingPathComponent("ribbon.npy")
        let irURL = root.appendingPathComponent("ir_ribbon.npy")
        let irNoiseURL = root.appendingPathComponent("ir_noise.npy")
        try Npy.writeImageU16(ribURL, rgb)
        try Npy.writePlaneU16(irURL, ir)
        try Npy.writeF32(irNoiseURL, [Float](repeating: 0.01, count: cols))

        let boxes = [[0, 0, rows, cols]]
        let meta = RollMeta(
            ribbon: ribURL,
            irRibbon: irURL,
            irNoise: irNoiseURL,
            ir: true,
            rows: rows,
            cols: cols,
            previewRows: 60,
            previewCols: 90,
            boxes: boxes,
            oem: true,
            baseK: 1,
            preview: root.appendingPathComponent("preview.jpg")
        )
        let eep = try TestFixtures.eepromDir("F135-2233")
        let env = RollEnv(repoRoot: TestFixtures.repoRoot, tempDir: root.appendingPathComponent("tmp"), eepromDir: eep, preferGPU: false)

        let baseReq = ExportRequest(
            ribbonURL: ribURL,
            irRibbonURL: irURL,
            irNoiseURL: irNoiseURL,
            outDir: root.appendingPathComponent("out-init"),
            film: .c41,
            engine: .frontier,
            frames: [FrameCrop(r0: 0, c0: 0, r1: rows, c1: cols, orient: Orient(), rollFrameIndex: 0)],
            formats: [.tiff],
            useICE: true,
            baseK: 1,
            leader: [42000, 31000, 20000],
            allRollBoxes: boxes
        )
        let previewer = try RollEngine.previewer(env: env, req: baseReq, meta: meta)

        // All 8 D4 orientations: 4 rotations x (flipH = false, flipH = true)
        var allD4: [Orient] = []
        for rot: Int32 in [0, 90, 180, 270] {
            allD4.append(Orient(rotate: rot, flipH: false, flipV: false))
            allD4.append(Orient(rotate: rot, flipH: true, flipV: false))
        }

        for (idx, orient) in allD4.enumerated() {
            let crop = FrameCrop(r0: 0, c0: 0, r1: rows, c1: cols, orient: orient, adj: nil, rollFrameIndex: 0)
            let expectedDims = orient.applyU8(ImageU8(rows: rows, cols: cols, channels: 3), baseK: 1)
            let expectedCorner = expectedUprightNormalizedCorner(
                nx: 0.25, ny: 0.25, rawRows: rows, rawCols: cols, orient: orient, baseK: 1
            )
            let expectedIsRight = expectedCorner.nx >= 0.5
            let expectedIsBottom = expectedCorner.ny >= 0.5

            // 1. Previewer cache miss ("small")
            let smallMiss = try previewer.frameImageU8(index: 0, size: "small", crop: crop, original: false, icePreview: false)
            // 2. Previewer cache hit ("small")
            let smallHit = try previewer.frameImageU8(index: 0, size: "small", crop: crop, original: false, icePreview: false)
            #expect(smallMiss == smallHit, "Cache miss vs hit mismatch for orient \(orient)")
            #expect((smallMiss.cols > smallMiss.rows) == (expectedDims.cols > expectedDims.rows))
            #expect(brightestCornerQuadrant(smallMiss) == (expectedIsRight, expectedIsBottom), "Small preview wrong quadrant for \(orient)")

            // 3. ICE preview ("big", icePreview: true)
            let iceBig = try previewer.frameImageU8(index: 0, size: "big", crop: crop, original: false, icePreview: true)
            #expect(iceBig.cols == expectedDims.cols && iceBig.rows == expectedDims.rows)
            #expect(brightestCornerQuadrant(iceBig) == (expectedIsRight, expectedIsBottom), "ICE preview wrong quadrant for \(orient)")

            // 4. Loupe / big preview
            let loupe = try previewer.renderFullResForLoupe(index: 0, crop: crop, icePreview: false)
            #expect(loupe.cols == expectedDims.cols && loupe.rows == expectedDims.rows)
            #expect(brightestCornerQuadrant(loupe) == (expectedIsRight, expectedIsBottom), "Loupe wrong quadrant for \(orient)")

            // 5. ExportFrames (TIFF)
            let expOut = root.appendingPathComponent("exp-\(idx)")
            let expReq = ExportRequest(
                ribbonURL: ribURL,
                irRibbonURL: irURL,
                irNoiseURL: irNoiseURL,
                outDir: expOut,
                film: .c41,
                engine: .frontier,
                frames: [crop],
                formats: [.tiff],
                useICE: true,
                baseK: 1,
                leader: [42000, 31000, 20000],
                allRollBoxes: boxes
            )
            let files = try RollEngine.exportFrames(env: env, req: expReq, previewer: previewer)
            let tifURL = try #require(files.first?.tiffURL)
            let tifDims = try decodeImageDimensions(tifURL)
            #expect(tifDims.width == expectedDims.cols && tifDims.height == expectedDims.rows, "Export TIFF dims wrong for \(orient)")

            // Also verify brightest quadrant on exported image via CGContext
            let src = try #require(CGImageSourceCreateWithURL(tifURL as CFURL, nil))
            let cg = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
            var expRGBA = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
            let cs = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(CGContext(
                data: &expRGBA, width: cg.width, height: cg.height,
                bitsPerComponent: 8, bytesPerRow: cg.width * 4, space: cs,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
            var expU8 = ImageU8(rows: cg.height, cols: cg.width, channels: 3)
            for p in 0..<(cg.width * cg.height) {
                expU8.data[3 * p] = expRGBA[4 * p]
                expU8.data[3 * p + 1] = expRGBA[4 * p + 1]
                expU8.data[3 * p + 2] = expRGBA[4 * p + 2]
            }
            #expect(brightestCornerQuadrant(expU8) == (expectedIsRight, expectedIsBottom), "Export TIFF wrong quadrant for \(orient)")
        }

        // Square-crop (120 x 120) D4 check with flipV=true, baseK=2, non-zero Frontier adjustments,
        // and icePreview toggling on "small" so partHash cannot collide on identical (h, w)
        let sqSize = 120
        let sqCropBase = FrameCrop(
            r0: 0, c0: 0, r1: sqSize, c1: sqSize,
            orient: Orient(rotate: 90, flipH: false, flipV: true),
            adj: Adjust(frontierHighlights: 12, frontierShadows: -10),
            rollFrameIndex: 0
        )
        let sqMeta = RollMeta(
            ribbon: ribURL, irRibbon: irURL, irNoise: irNoiseURL, ir: true,
            rows: rows, cols: cols, previewRows: 60, previewCols: 90,
            boxes: [[0, 0, sqSize, sqSize]], oem: true, baseK: 2,
            preview: root.appendingPathComponent("sq-prev.jpg")
        )
        let sqReq = ExportRequest(
            ribbonURL: ribURL, irRibbonURL: irURL, irNoiseURL: irNoiseURL,
            outDir: root.appendingPathComponent("sq-out"),
            film: .c41, engine: .frontier, frames: [sqCropBase],
            formats: [.tiff], useICE: true, baseK: 2,
            leader: [42000, 31000, 20000], allRollBoxes: [[0, 0, sqSize, sqSize]]
        )
        let sqPrev = try RollEngine.previewer(env: env, req: sqReq, meta: sqMeta)
        let sqCorner = expectedUprightNormalizedCorner(
            nx: 0.25, ny: 0.25, rawRows: sqSize, rawCols: sqSize, orient: sqCropBase.orient, baseK: 2
        )
        let sqSmallNoIce = try sqPrev.frameImageU8(index: 0, size: "small", crop: sqCropBase, original: false, icePreview: false)
        let sqSmallIce = try sqPrev.frameImageU8(index: 0, size: "small", crop: sqCropBase, original: false, icePreview: true)
        #expect(brightestCornerQuadrant(sqSmallNoIce) == (sqCorner.nx >= 0.5, sqCorner.ny >= 0.5))
        #expect(brightestCornerQuadrant(sqSmallIce) == (sqCorner.nx >= 0.5, sqCorner.ny >= 0.5))

        // Flip orient.flipV -> false on same square crop must rotate/mirror differently (zero partHash collision)
        var sqFlipped = sqCropBase
        sqFlipped.orient.flipV = false
        let sqFlipCorner = expectedUprightNormalizedCorner(
            nx: 0.25, ny: 0.25, rawRows: sqSize, rawCols: sqSize, orient: sqFlipped.orient, baseK: 2
        )
        let sqSmallFlip = try sqPrev.frameImageU8(index: 0, size: "small", crop: sqFlipped, original: false, icePreview: false)
        #expect(brightestCornerQuadrant(sqSmallFlip) == (sqFlipCorner.nx >= 0.5, sqFlipCorner.ny >= 0.5))
        #expect(sqSmallFlip != sqSmallNoIce)
    }

    @Test("Skipped-frame subset export produces byte-identical pixels to full-roll Frontier export")
    func skippedFrameSubsetExportParity() throws {
        let root = try TestFixtures.makeTempDir(prefix: "pakon-frontier-subset")
        defer { try? FileManager.default.removeItem(at: root) }

        let rowsPerFrame = 120
        let cols = 160
        let frameCount = 3
        var rgb = ImageU16(rows: rowsPerFrame * frameCount, cols: cols, channels: 3)
        for y in 0..<rgb.rows {
            let f = y / rowsPerFrame
            for x in 0..<cols {
                rgb[y, x, 0] = UInt16(6000 + f * 3500 + x * 45)
                rgb[y, x, 1] = UInt16(8000 + f * 2500 + (y % rowsPerFrame) * 40)
                rgb[y, x, 2] = UInt16(10000 + f * 1500 + ((x + y) % 80) * 60)
            }
        }
        let ribURL = root.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribURL, rgb)
        let boxes = (0..<frameCount).map { [$0 * rowsPerFrame, 0, ($0 + 1) * rowsPerFrame, cols] }
        let fullCrops = boxes.enumerated().map { idx, b in
            FrameCrop(
                r0: b[0], c0: b[1], r1: b[2], c1: b[3],
                orient: Orient(rotate: idx == 1 ? 90 : 0),
                adj: Adjust(red: Int32(idx * 15), brightness: 10, saturation: 2, frontierHighlights: 8),
                rollFrameIndex: idx
            )
        }

        let eep = try TestFixtures.eepromDir("F135-2233")
        let env = RollEnv(repoRoot: TestFixtures.repoRoot, tempDir: root.appendingPathComponent("tmp"), eepromDir: eep, preferGPU: false)
        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let fullReq = ExportRequest(
            ribbonURL: ribURL,
            outDir: root.appendingPathComponent("full"),
            film: .c41,
            engine: .frontier,
            frames: fullCrops,
            formats: [.tiff],
            useICE: false,
            baseK: 1,
            baseCaptureDate: fixedDate,
            leader: [42000, 31000, 20000],
            allRollBoxes: boxes
        )
        let subsetCrops = [fullCrops[1], fullCrops[2]]
        let subsetReq = ExportRequest(
            ribbonURL: ribURL,
            outDir: root.appendingPathComponent("subset"),
            film: .c41,
            engine: .frontier,
            frames: subsetCrops,
            formats: [.tiff],
            useICE: false,
            baseK: 1,
            baseCaptureDate: fixedDate.addingTimeInterval(1),
            leader: [42000, 31000, 20000],
            allRollBoxes: boxes
        )

        let fullFiles = try RollEngine.exportFrames(env: env, req: fullReq)
        let subsetFiles = try RollEngine.exportFrames(env: env, req: subsetReq)
        #expect(fullFiles.count == 3)
        #expect(subsetFiles.count == 2)

        for (fullIdx, subIdx) in [(1, 0), (2, 1)] {
            let fullTiff = try #require(fullFiles[fullIdx].tiffURL)
            let subTiff = try #require(subsetFiles[subIdx].tiffURL)
            let fullData = try Data(contentsOf: fullTiff)
            let subData = try Data(contentsOf: subTiff)
            #expect(fullData == subData)

            let fullPixels = try decodeRGBPixels(fullTiff)
            let subPixels = try decodeRGBPixels(subTiff)
            #expect(fullPixels == subPixels)
        }

        // Middle-frame skip ([0, 2]) without explicit rollFrameIndex on crops
        let midSkipCrops = [
            FrameCrop(r0: boxes[0][0], c0: boxes[0][1], r1: boxes[0][2], c1: boxes[0][3], orient: fullCrops[0].orient, adj: fullCrops[0].adj),
            FrameCrop(r0: boxes[2][0], c0: boxes[2][1], r1: boxes[2][2], c1: boxes[2][3], orient: fullCrops[2].orient, adj: fullCrops[2].adj),
        ]
        let midSkipReq = ExportRequest(
            ribbonURL: ribURL,
            outDir: root.appendingPathComponent("mid-skip"),
            film: .c41,
            engine: .frontier,
            frames: midSkipCrops,
            formats: [.tiff],
            useICE: false,
            baseK: 1,
            baseCaptureDate: fixedDate,
            leader: [42000, 31000, 20000],
            allRollBoxes: boxes
        )
        let midSkipFiles = try RollEngine.exportFrames(env: env, req: midSkipReq)
        #expect(midSkipFiles.count == 2)
        #expect(try decodeRGBPixels(try #require(midSkipFiles[0].tiffURL)) == decodeRGBPixels(try #require(fullFiles[0].tiffURL)))
        #expect(try decodeRGBPixels(try #require(midSkipFiles[1].tiffURL)) == decodeRGBPixels(try #require(fullFiles[2].tiffURL)))
    }

    @MainActor
    @Test("Frontier AutoGrade V2 converges on colour-cast and split-crossover frames with zero unsupported zone-tone/shadowToe fields")
    func frontierAutoGradeV2ConvergenceAndConstraints() async throws {
        let root = try TestFixtures.makeTempDir(prefix: "pakon-frontier-agv2")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Direct AutoGrade.solveV2 on synthetic warm-cast C-41 frames with engineKind: .frontier
        let w = 96, h = 96
        var castImg = ImageU8(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let luma = 0.25 + 0.55 * (Double(x + y) / Double(w + h))
                let r = UInt8(min(245, Int((240.0 * luma).rounded())))
                let g = UInt8(min(245, Int((185.0 * luma).rounded())))
                let b = UInt8(min(245, Int((115.0 * luma).rounded())))
                let off = (y * w + x) * 3
                castImg.data[off] = r
                castImg.data[off + 1] = g
                castImg.data[off + 2] = b
            }
        }
        let options = AutoGrade.SolveOptions(
            isGrey: false,
            isSlide: false,
            moodMode: .neutral,
            scope: .all,
            useClosedLoop: true,
            useSessionGraph: true,
            filmPhysics: AutoGrade.FilmPhysicsInput(
                filmStockName: "Portra 400",
                nominalISO: 400,
                isGrey: false,
                isSlide: false,
                engineKind: .frontier,
                printLut: .kodak
            )
        )
        let outV2 = AutoGrade.solveV2(images: [(0, castImg, nil), (1, castImg, nil)], options: options)
        let res0 = try #require(outV2.results[0]?.result)
        // Warm cast (R > G > B) -> solver cools Red down and warms/lifts Blue relative to Red
        #expect(res0.red < -20 && res0.blue > 20 && res0.red < res0.blue)
        #expect(res0.lights == 0 && res0.darks == 0 && res0.whites == 0 && res0.blacks == 0)
        #expect(res0.shadowToe == nil)
        #expect(res0.saturation >= Adjust.frontierSaturationRange.lowerBound && res0.saturation <= Adjust.frontierSaturationRange.upperBound)

        // Split-crossover roll (warm/orange highlights + cool/blue shadows) -> Frontier AutoGrade solves Pro-DI highlight/shadow crossover
        var crossImg = ImageU8(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let t = Double(x) / Double(w - 1)
                let base = 24.0 + t * 208.0
                let hiW = max(0.0, (t - 0.55) / 0.45)
                let shW = max(0.0, (0.45 - t) / 0.45)
                let rScale = 1.0 + hiW * 0.16 - shW * 0.42
                let bScale = 1.0 - hiW * 0.18 + shW * 0.55
                let r = UInt8(min(250, max(5, Int((base * rScale).rounded()))))
                let g = UInt8(min(250, max(5, Int(base.rounded()))))
                let b = UInt8(min(250, max(5, Int((base * bScale).rounded()))))
                let off = (y * w + x) * 3
                crossImg.data[off] = r; crossImg.data[off + 1] = g; crossImg.data[off + 2] = b
            }
        }
        var crossOpts = options
        crossOpts.scope = .crossoverOnly
        crossOpts.filmPhysics = AutoGrade.FilmPhysicsInput(
            filmStockName: "Portra 400",
            nominalISO: 400,
            dmin: [8000, 10000, 13000],
            isGrey: false,
            isSlide: false,
            engineKind: .frontier,
            printLut: .kodak
        )
        let crossOut = AutoGrade.solveV2(images: [(0, crossImg, nil), (1, crossImg, nil)], options: crossOpts)
        let crossRes = try #require(crossOut.results[0]?.result)
        #expect(crossRes.lights == 0 && crossRes.darks == 0 && crossRes.whites == 0 && crossRes.blacks == 0)
        #expect(crossRes.red == 0 && crossRes.green == 0 && crossRes.blue == 0)
        #expect(crossRes.highlightRed < crossRes.highlightBlue, "Warm highlights must get cooled on Frontier crossover solve (\(crossRes.highlightRed) vs \(crossRes.highlightBlue))")
        #expect(crossRes.shadowRed > 0 && crossRes.shadowGreen < 0, "Aged green-cool shadow fog must get corrected on Frontier crossover solve (R=\(crossRes.shadowRed), G=\(crossRes.shadowGreen), B=\(crossRes.shadowBlue))")
        #expect(crossRes.highlightRed + crossRes.highlightGreen + crossRes.highlightBlue == 0)
        #expect(crossRes.shadowRed + crossRes.shadowGreen + crossRes.shadowBlue == 0)

        // Verify ClosedLoopSolver convergence on Frontier target spec (globalOnly + allowCrossover + rpdGain=0.52 + crossoverGain=0.45 + saturationStepScale=1.0)
        let samples = ClosedLoopSolver.samplePixels(from: castImg, postPfdRpd: nil, semantic: nil, maxSamples: 144)
        let meanA = samples.map(\.oklab.a).reduce(0, +) / Float(max(1, samples.count))
        let meanB = samples.map(\.oklab.b).reduce(0, +) / Float(max(1, samples.count))
        let frontierTarget = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.55, targetWhiteL: 0.92, targetBlackL: 0.05, targetHighL: 0.80, targetShadowL: 0.18,
            targetNeutralShiftAB: SIMD2<Float>(-meanA, -meanB),
            targetHighlightShiftAB: SIMD2<Float>(-0.015, -0.020),
            targetShadowShiftAB: SIMD2<Float>(0.012, 0.015),
            preferredSaturation: res0.saturation, minSaturation: -10, maxSaturation: 10,
            isGrey: false, scope: .all, moodMode: .neutral,
            shadowCrossLimit: 60, maxShadowGreen: 15,
            globalOnly: true, allowCrossover: true, rpdGain: 0.52, crossoverGain: 0.45, saturationStepScale: 1.0
        )
        let preState = ClosedLoopSolver.solvePreSaturation(samples: samples, target: frontierTarget)
        let clSolved = ClosedLoopSolver.finalizeWithSaturation(preState, saturation: res0.saturation, samples: samples, target: frontierTarget)
        let solvedAdj = Adjust(
            red: clSolved.result.red, green: clSolved.result.green, blue: clSolved.result.blue,
            brightness: clSolved.result.brightness, contrast: clSolved.result.contrast, saturation: clSolved.result.saturation,
            highlightRed: clSolved.result.highlightRed, highlightGreen: clSolved.result.highlightGreen, highlightBlue: clSolved.result.highlightBlue,
            shadowRed: clSolved.result.shadowRed, shadowGreen: clSolved.result.shadowGreen, shadowBlue: clSolved.result.shadowBlue
        )
        let initialLoss = ClosedLoopSolver.evaluate(samples: samples, adjust: Adjust(), target: frontierTarget)
        let solvedLoss = ClosedLoopSolver.evaluate(samples: samples, adjust: solvedAdj, target: frontierTarget)
        #expect(solvedLoss.colorError < initialLoss.colorError)
        #expect(solvedLoss.crossoverError < initialLoss.crossoverError)
        #expect(solvedLoss.total < initialLoss.total)
        #expect(clSolved.result.lights == 0 && clSolved.result.darks == 0 && clSolved.result.whites == 0 && clSolved.result.blacks == 0)
        #expect(clSolved.result.highlightRed < clSolved.result.highlightBlue)
        #expect(clSolved.result.shadowRed > clSolved.result.shadowBlue)

        // Moderate realistic Frontier shadow crossover target (|targetShadowShiftAB| ~ 0.004) must not be shrunk away by regularization
        let moderateShTarget = ClosedLoopSolver.TargetSpec(
            targetShadowShiftAB: SIMD2<Float>(0.0016, 0.0038),
            isGrey: false, scope: .crossoverOnly, moodMode: .neutral,
            shadowConfidence: 0.4,
            shadowCrossLimit: 60, maxShadowGreen: 15,
            globalOnly: true, allowCrossover: true, rpdGain: 0.52, crossoverGain: 0.45, saturationStepScale: 1.0
        )
        let modShSolved = ClosedLoopSolver.solve(samples: samples, target: moderateShTarget).result
        #expect(modShSolved.shadowRed >= 25 && modShSolved.shadowBlue <= -25,
                "Moderate Frontier shadow target must converge cleanly without L2 over-shrinkage (got R=\(modShSolved.shadowRed), G=\(modShSolved.shadowGreen), B=\(modShSolved.shadowBlue))")

        // Frontier TasteBias: closed-loop and open-loop paths stay calibrated (no 2.22x over-amplification)
        // and open-loop enforces shadowCrossLimit + maxShadowGreen.
        let bias = AutoGrade.TasteBias(
            highlightRedOffset: 40, highlightGreenOffset: 0, highlightBlueOffset: -40,
            shadowRedOffset: -15, shadowGreenOffset: 30, shadowBlueOffset: -15
        )
        var biasedCLOpts = options
        biasedCLOpts.scope = .crossoverOnly
        biasedCLOpts.useClosedLoop = true
        biasedCLOpts.tasteBias = bias
        let biasedCL = try #require(AutoGrade.solveV2(images: [(0, castImg, nil)], options: biasedCLOpts).results[0]?.result)
        var biasedOLOpts = biasedCLOpts
        biasedOLOpts.useClosedLoop = false
        let biasedOL = try #require(AutoGrade.solveV2(images: [(0, castImg, nil)], options: biasedOLOpts).results[0]?.result)
        #expect(biasedCL.highlightRed > 15 && biasedCL.highlightRed <= 65,
                "Closed-loop Frontier TasteBias highlightRed should stay near +40 (not 2.22x amplified): got \(biasedCL.highlightRed)")
        #expect(biasedOL.shadowGreen <= 11 && abs(biasedOL.shadowRed) <= 60 && abs(biasedOL.shadowBlue) <= 60,
                "Open-loop Frontier TasteBias must enforce maxShadowGreen (11) and shadowCrossLimit (60): got (\(biasedOL.shadowRed), \(biasedOL.shadowGreen), \(biasedOL.shadowBlue))")
        #expect(biasedOL.highlightRed + biasedOL.highlightGreen + biasedOL.highlightBlue == 0)
        #expect(biasedOL.shadowRed + biasedOL.shadowGreen + biasedOL.shadowBlue == 0)

        // Exact zero-sum projection under extreme out-of-range initial crossover & open-loop TasteBias
        let extremeInitial = AutoGrade.Result(
            highlightRed: 500, highlightGreen: -250, highlightBlue: -250,
            shadowRed: -100, shadowGreen: 200, shadowBlue: -100
        )
        let extremePre = ClosedLoopSolver.solvePreSaturation(samples: samples, initial: extremeInitial, target: moderateShTarget).result
        #expect(abs(extremePre.highlightRed) <= 320 && abs(extremePre.highlightGreen) <= 320 && abs(extremePre.highlightBlue) <= 320)
        #expect(extremePre.highlightRed + extremePre.highlightGreen + extremePre.highlightBlue == 0)
        #expect(abs(extremePre.shadowRed) <= 60 && abs(extremePre.shadowGreen) <= 60 && abs(extremePre.shadowBlue) <= 60)
        #expect(extremePre.shadowGreen <= 15)
        #expect(extremePre.shadowRed + extremePre.shadowGreen + extremePre.shadowBlue == 0)

        var extremeBiasOpts = biasedOLOpts
        extremeBiasOpts.tasteBias = AutoGrade.TasteBias(
            highlightRedOffset: 450, highlightGreenOffset: -225, highlightBlueOffset: -225,
            shadowRedOffset: -120, shadowGreenOffset: 240, shadowBlueOffset: -120
        )
        let extremeOL = try #require(AutoGrade.solveV2(images: [(0, castImg, nil)], options: extremeBiasOpts).results[0]?.result)
        #expect(abs(extremeOL.highlightRed) <= 320 && abs(extremeOL.highlightGreen) <= 320 && abs(extremeOL.highlightBlue) <= 320)
        #expect(extremeOL.highlightRed + extremeOL.highlightGreen + extremeOL.highlightBlue == 0)
        #expect(abs(extremeOL.shadowRed) <= 60 && extremeOL.shadowGreen <= 11 && abs(extremeOL.shadowBlue) <= 60)
        #expect(extremeOL.shadowRed + extremeOL.shadowGreen + extremeOL.shadowBlue == 0)

        // Verify AutoGradeEngines factory resolves Pakon, Frontier, Slide, and B&W engine mixins cleanly
        #expect(AutoGradeEngines.resolve(isGrey: false, isSlide: false, engineKind: .frontier) is FrontierAutoGradeEngine)
        #expect(AutoGradeEngines.resolve(isGrey: false, isSlide: false, engineKind: .psi3premium) is PakonAutoGradeEngine)
        #expect(AutoGradeEngines.resolve(isGrey: false, isSlide: true, engineKind: .frontier) is SlideAutoGradeEngine)
        #expect(AutoGradeEngines.resolve(isGrey: true, isSlide: false, engineKind: .frontier) is BWAutoGradeEngine)

        // Backwards compatibility: globalOnly: true with default allowCrossover == nil still disables crossover
        var strictGlobalTarget = frontierTarget
        strictGlobalTarget.allowCrossover = nil
        let strictSolved = ClosedLoopSolver.solve(samples: samples, target: strictGlobalTarget)
        #expect(strictSolved.result.highlightRed == 0 && strictSolved.result.highlightGreen == 0 && strictSolved.result.highlightBlue == 0)
        #expect(strictSolved.result.shadowRed == 0 && strictSolved.result.shadowGreen == 0 && strictSolved.result.shadowBlue == 0)

        for scopeCase in [AutoGrade.AutoGradeScope.colorOnly, .toneOnly] {
            var scopedOpts = options
            scopedOpts.scope = scopeCase
            let scopedOut = AutoGrade.solveV2(images: [(0, castImg, nil)], options: scopedOpts)
            let scopedRes = try #require(scopedOut.results[0]?.result)
            #expect(scopedRes.lights == 0 && scopedRes.darks == 0 && scopedRes.whites == 0 && scopedRes.blacks == 0)
            #expect(scopedRes.highlightRed == 0 && scopedRes.highlightGreen == 0 && scopedRes.highlightBlue == 0)
            #expect(scopedRes.shadowRed == 0 && scopedRes.shadowGreen == 0 && scopedRes.shadowBlue == 0)
            #expect(scopedRes.shadowToe == nil)
            #expect(scopedRes.saturation >= Adjust.frontierSaturationRange.lowerBound && scopedRes.saturation <= Adjust.frontierSaturationRange.upperBound)
        }

        // 2. End-to-end RollManager.autoGradeSelectedFrames on a colour-cast Frontier C-41 roll
        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp"),
            resourceRoot: TestFixtures.repoRoot
        )
        paths.ensureDirectories()

        // Create a uniform warm-cast synthetic negative (all channels share the same spatial luma
        // pattern, with Red shifted denser / lower scanner transmission relative to Blue)
        let width = 1000
        let rowsPerFrame = 1500
        let gapRows = 180
        let leaderRows = 360
        let openGateRows = 300
        let frameCount = 2
        let totalRows = openGateRows + leaderRows + frameCount * (rowsPerFrame + gapRows)
        let rowSamples = width * 4
        let rawURL = paths.defaultWorkDir.appendingPathComponent("cast-frontier.raw")
        var rawData = Data(count: totalRows * rowSamples * 2)
        rawData.withUnsafeMutableBytes { dstRaw in
            let dst = dstRaw.baseAddress!.assumingMemoryBound(to: UInt16.self)
            for y in 0..<totalRows {
                let rowOff = y * rowSamples
                if y < openGateRows {
                    for x in 0..<width {
                        let o = rowOff + 3 * x
                        dst[o] = (x == 0) ? (60000 | 1) : (60000 & ~1)
                        dst[o + 1] = 60000 & ~1
                        dst[o + 2] = 60000 & ~1
                        dst[rowOff + 3 * width + x] = 52000 & ~1
                    }
                } else {
                    let rel = y - (openGateRows + leaderRows)
                    let inFrame = rel >= 0 && (rel % (rowsPerFrame + gapRows)) < rowsPerFrame
                    let fy = inFrame ? Double(rel % (rowsPerFrame + gapRows)) / Double(rowsPerFrame - 1) : 0.0
                    for x in 0..<width {
                        let fx = Double(x) / Double(width - 1)
                        let tone = 0.20 + 0.60 * (0.5 * fy + 0.5 * fx)
                        let rVal: UInt16 = inFrame ? UInt16(3500.0 + tone * 11000.0) : 42000
                        let gVal: UInt16 = inFrame ? UInt16(6000.0 + tone * 18000.0) : 31000
                        let bVal: UInt16 = inFrame ? UInt16(9000.0 + tone * 24000.0) : 20000
                        let o = rowOff + 3 * x
                        dst[o] = (x == 0) ? (rVal | 1) : (rVal & ~1)
                        dst[o + 1] = gVal & ~1
                        dst[o + 2] = bVal & ~1
                        dst[rowOff + 3 * width + x] = 52000 & ~1
                    }
                }
            }
        }
        try rawData.write(to: rawURL)
        let flat = FlatJson(
            line_px: width, px0: 0, black_px: 0,
            dark: [[Double]](repeating: [Double](repeating: 400.0, count: width), count: 3),
            bright: [[Double]](repeating: [Double](repeating: 56000.0, count: width), count: 4),
            film: "c41", duties: [381.0, 235.0, 79.0, 523.0], scan_duties: [395.0, 240.0, 82.0, 523.0],
            row_samples: rowSamples, ir_lane: true
        )
        try Sidecar.set(rawURL, section: .flat, value: JSONSerialization.jsonObject(with: JSONEncoder().encode(flat)))

        let eep = try TestFixtures.eepromDir("F135-2233")
        let env = RollEnv(repoRoot: TestFixtures.repoRoot, tempDir: paths.tempDir, eepromDir: eep, preferGPU: false)
        let meta = try RollEngine.prescan(env: env, rawURL: rawURL, film: .c41, format: .full)

        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        roll.film = .c41
        roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: meta,
            previewStripImage: nil,
            boxes: meta.boxes.map { FrameBox(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) },
            frameEdits: (0..<meta.boxes.count).map { _ in FrameEdit(adjust: Adjust(frontierHighlights: 20, frontierShadows: -16)) },
            adjustImages: [:]
        )
        roll.engine = .frontier
        roll.autoGrade.useVision = false
        roll.selectedFrameIndices = Set(0..<meta.boxes.count)
        roll.primarySelectedFrameIndex = 0
        roll.preparePreviewer()

        let ready = await waitUntil(timeout: 30.0) {
            roll.hasPreviewer && !roll.adjustImages.isEmpty
        }
        #expect(ready)

        func channelSpread(_ img: ImageU8) -> Double {
            let n = max(1, img.rows * img.cols)
            var sr = 0.0, sg = 0.0, sb = 0.0
            for i in 0..<n {
                sr += Double(img.data[3 * i])
                sg += Double(img.data[3 * i + 1])
                sb += Double(img.data[3 * i + 2])
            }
            let mr = sr / Double(n), mg = sg / Double(n), mb = sb / Double(n)
            return max(mr, mg, mb) - min(mr, mg, mb)
        }

        let prev = try #require(roll.previewer)
        let baseCrop = FrameCrop(r0: meta.boxes[0][0], c0: meta.boxes[0][1], r1: meta.boxes[0][2], c1: meta.boxes[0][3], rollFrameIndex: 0)
        let baseU8 = try prev.frameImageU8(index: 0, size: "small", crop: baseCrop, original: false, icePreview: false)
        let preSpread = channelSpread(baseU8)

        roll.autoGradeSelectedFrames(moodMode: .neutral)
        let graded = await waitUntil(timeout: 30.0) {
            !roll.autoGrade.isAutoGrading && roll.autoGrade.lastResults[0] != nil
        }
        #expect(graded)

        let gradedAdj0 = roll.frameEdits[0].adjust
        #expect(gradedAdj0.red != 0 || gradedAdj0.green != 0 || gradedAdj0.blue != 0 || gradedAdj0.brightness != 0 || gradedAdj0.contrast != 0)
        let gradedCrop = FrameCrop(r0: meta.boxes[0][0], c0: meta.boxes[0][1], r1: meta.boxes[0][2], c1: meta.boxes[0][3], adj: gradedAdj0.cleaned, rollFrameIndex: 0)
        let gradedU8 = try prev.frameImageU8(index: 0, size: "small", crop: gradedCrop, original: false, icePreview: false)
        #expect(gradedU8.rows == baseU8.rows && gradedU8.cols == baseU8.cols)
        let postSpread = channelSpread(gradedU8)
        #expect(postSpread < 40.0, "Expected graded Frontier render to remain well-balanced (spread=\(postSpread), pre=\(preSpread))")

        let stdFrontier = FrontierAutoGradeEngine(proDITone: true, look: .standard)
        for edit in roll.frameEdits {
            let a = edit.adjust
            #expect(a.lights == 0)
            #expect(a.darks == 0)
            #expect(a.whites == 0)
            #expect(a.blacks == 0)
            #expect(a.clahe == 0)
            #expect(a.shadowToe == nil)
            #expect(a.saturation >= Adjust.frontierSaturationRange.lowerBound && a.saturation <= Adjust.frontierSaturationRange.upperBound)
            #expect(a.frontierHighlights == 0)
            #expect(a.frontierShadows == 0)
            #expect(stdFrontier.frontierShadowSlopeRange.contains(a.frontierShadowSlope))
            #expect(stdFrontier.frontierMidtoneSlopeRange.contains(a.frontierMidtoneSlope))
            #expect(stdFrontier.frontierHighlightSlopeRange.contains(a.frontierHighlightSlope))
        }

        // Verify RollManager.applyAutoGradeResults applies crossover + Pro-DI slopes & zeroes Pakon-only fields on Frontier
        roll.applyAutoGradeResults([
            0: AutoGrade.Result(
                red: -15, green: 5, blue: 10, brightness: 20, contrast: 15, saturation: 2,
                lights: 50, darks: -40, whites: 30, blacks: -20,
                highlightRed: -35, highlightGreen: 5, highlightBlue: 30,
                shadowRed: 20, shadowGreen: -10, shadowBlue: -10,
                frontierShadowSlope: 15, frontierMidtoneSlope: 10, frontierHighlightSlope: -20
            )
        ])
        let applied0 = roll.frameEdits[0].adjust
        #expect(applied0.highlightRed == -35 && applied0.highlightGreen == 5 && applied0.highlightBlue == 30)
        #expect(applied0.shadowRed == 20 && applied0.shadowGreen == -10 && applied0.shadowBlue == -10)
        #expect(applied0.frontierShadowSlope == 15 && applied0.frontierMidtoneSlope == 10 && applied0.frontierHighlightSlope == -20)
        #expect(applied0.lights == 0 && applied0.darks == 0 && applied0.whites == 0 && applied0.blacks == 0 && applied0.clahe == 0)

        // Single-step Undo/Redo atomically restores pre-apply Pro-DI slopes
        roll.undoAdjust()
        #expect(roll.frameEdits[0].adjust == gradedAdj0)
        roll.redoAdjust()
        #expect(roll.frameEdits[0].adjust == applied0)

        // Verify .crossoverOnly on Frontier preserves existing WB and Pro-DI slopes while sanitizing stale Pakon fields
        let savedRed = roll.frameEdits[0].adjust.red
        roll.frameEdits[0].adjust.clahe = 20
        roll.frameEdits[0].adjust.lights = 40
        roll.autoGradeSelectedFrames(scope: .crossoverOnly, moodMode: .neutral)
        let crossDone = await waitUntil(timeout: 30.0) { !roll.autoGrade.isAutoGrading }
        #expect(crossDone)
        #expect(roll.frameEdits[0].adjust.red == savedRed)
        #expect(roll.frameEdits[0].adjust.frontierShadowSlope == 15 && roll.frameEdits[0].adjust.frontierMidtoneSlope == 10 && roll.frameEdits[0].adjust.frontierHighlightSlope == -20)
        #expect(roll.frameEdits[0].adjust.clahe == 0 && roll.frameEdits[0].adjust.lights == 0)

        // Verify turning Pro-DI Tone Shaping OFF resets slopes to 0 on .toneOnly while preserving crossover
        roll.applyEditToSelection { edit in
            edit.adjust.highlightRed = -35; edit.adjust.highlightGreen = 5; edit.adjust.highlightBlue = 30
            edit.adjust.shadowRed = 20; edit.adjust.shadowGreen = -10; edit.adjust.shadowBlue = -10
        }
        roll.setAutoGradeSettings(frontierProDITone: false)
        roll.autoGradeSelectedFrames(scope: .toneOnly, moodMode: .neutral)
        let toneOffDone = await waitUntil(timeout: 30.0) { !roll.autoGrade.isAutoGrading }
        #expect(toneOffDone)
        #expect(roll.frameEdits[0].adjust.highlightRed == -35 && roll.frameEdits[0].adjust.highlightBlue == 30)
        #expect(roll.frameEdits[0].adjust.shadowRed == 20 && roll.frameEdits[0].adjust.shadowBlue == -10)
        #expect(roll.frameEdits[0].adjust.frontierShadowSlope == 0 && roll.frameEdits[0].adjust.frontierMidtoneSlope == 0 && roll.frameEdits[0].adjust.frontierHighlightSlope == 0)

        // Verify independent Underexposure and Overexposure settings render cleanly
        roll.setFrontierSettings(FrontierRollSettings(faceDetector: true, underExposure: .weak, overExposure: .strong, look: .standard))
        let splitU8 = try prev.frameImageU8(index: 0, size: "small", crop: baseCrop, original: false, icePreview: false)
        #expect(splitU8.rows == baseU8.rows && splitU8.cols == baseU8.cols)
    }
}
