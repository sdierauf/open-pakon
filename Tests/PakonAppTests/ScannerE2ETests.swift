import Foundation
import AppKit
import Testing
@testable import PakonCore
import PakonUI
import PakonImage
import PakonProto
import PakonScan
import PakonSidecar
import PakonUSB

@Suite("Scanner End-to-End Tests", .serialized)
@MainActor
struct ScannerE2ETests {
    private static func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func makeTempPaths(prefix: String = "pakon-e2e") throws -> (URL, AppPaths) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp"),
            resourceRoot: repoRoot()
        )
        paths.ensureDirectories()
        return (root, paths)
    }

    private static func snapshotDirectory(defaultRoot: URL) throws -> URL {
        if let env = ProcessInfo.processInfo.environment["PAKON_E2E_SNAPSHOT_DIR"], !env.isEmpty {
            let url = URL(fileURLWithPath: env)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        let url = defaultRoot.appendingPathComponent("snapshots")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Generates a synthetic Base-16 + IR raw stream (`rowSamples = 8000`, `width = 2000`)
    /// with 2 clear C-41 negative frames and rebated gaps so layout auto-detection,
    /// `LiveStrip`, `Framing`, `RollPreviewer`, and `RollEngine.exportFrames` all run end-to-end.
    private static func makeSyntheticBase16IRRaw(frames: Int = 2) -> Data {
        let rowSamples = 8000
        let width = 2000
        let frameRows = 2800
        let gapRows = 400
        let totalRows = gapRows + frames * (frameRows + gapRows)
        var samples = [UInt16](repeating: 0, count: totalRows * rowSamples)

        for y in 0..<totalRows {
            let rowOff = y * rowSamples
            let rel = y - gapRows
            let inFrame = rel >= 0 && (rel % (frameRows + gapRows)) < frameRows
            let frameIdx = max(0, rel / (frameRows + gapRows))
            let fy = inFrame ? Double(rel % (frameRows + gapRows)) / Double(frameRows) : 0.0

            for x in 0..<width {
                let fx = Double(x) / Double(width - 1)
                let r: UInt16
                let g: UInt16
                let b: UInt16
                if inFrame {
                    if frameIdx % 2 == 0 {
                        // Realistic C-41 negative densities matching F-135+ raw distribution (~1.5k–22k)
                        if fy < 0.40 {
                            let band = (sin(fx * Double.pi * 4.0) * 0.5 + 0.5)
                            r = UInt16(1500 + fy * 3500 + band * 1200)
                            g = UInt16(2200 + fy * 4000 + band * 1400)
                            b = UInt16(2800 + (0.40 - fy) * 5000)
                        } else if fy < 0.72 {
                            r = UInt16(3000 + fx * 11000)
                            g = UInt16(4200 + (1.0 - fx) * 9000)
                            b = UInt16(3200 + (fy - 0.40) * 26000)
                        } else {
                            r = UInt16(10000 + (1.0 - fx) * 12000)
                            g = UInt16(9000 + fx * 11000)
                            b = UInt16(7500 + (fy - 0.72) * 28000)
                        }
                    } else {
                        // Diagonal high-contrast test gradient in negative density space
                        let d = (fx + fy) * 0.5
                        r = UInt16(1500 + d * 18000)
                        g = UInt16(2200 + (1.0 - fx) * 16000)
                        b = UInt16(2200 + (1.0 - fy) * 15000)
                    }
                } else {
                    // Unexposed orange film base (high transmission)
                    r = 42000
                    g = 31000
                    b = 20000
                }
                let rgbOff = rowOff + 3 * x
                samples[rgbOff] = (x == 0) ? (r | 1) : (r & ~1)
                samples[rgbOff + 1] = g & ~1
                samples[rgbOff + 2] = b & ~1
                // Clean IR lane at the tail of each row
                samples[rowOff + 3 * width + x] = 52000 & ~1
            }
        }
        return samples.withUnsafeBytes { Data($0) }
    }

    private static func makeBase16CalRecord(eeprom: Eeprom, film: FilmKind = .c41, ir: Bool = true) throws -> CalRecord {
        let model: ScannerModel = (eeprom.scannerType == EepromLayout.typeF135) ? .f135 : .f135Plus
        let offset = eeprom.base(.b16).offset
        let mode = try Setup.scanMode(model: model, base: 16, ir: ir, eepromOffset: offset)
        let linePx = mode.low89 != 0 ? 0 : Int(mode.pixelEnd - mode.pixelStart)
        let now = Int64(Date().timeIntervalSince1970)
        let nt = LightCal.nch * linePx
        let width = ir ? 2000 : 2000
        let px0 = max(0, linePx - width)
        var dark = [Double](repeating: 400.0, count: nt)
        var bright = [Double](repeating: 400.0, count: nt)
        for ch in 0..<3 {
            let baseIdx = ch * linePx
            for x in px0..<linePx {
                bright[baseIdx + x] = 58000.0
            }
        }
        if LightCal.nch >= 4 {
            let baseIdx = 3 * linePx
            for x in px0..<linePx {
                bright[baseIdx + x] = 36000.0
                dark[baseIdx + x] = 4800.0
            }
        }
        return CalRecord(
            serial: eeprom.serial,
            offset: UInt32(offset),
            film: film,
            when: now,
            whenFull: now,
            gain: [13, 13, 13],
            off: [-8, -8, -8],
            cur: [4, 21, 14, 4],
            duty: [381, 235, 79, 523],
            linePx: linePx,
            linesDark: 20,
            linesBright: 20,
            dark: dark,
            bright: bright
        )
    }

    private static func makeCalRecord(fromFlatDict flat: [String: Any], eeprom: Eeprom, film: FilmKind = .c41) -> CalRecord? {
        guard let linePx = flat["line_px"] as? Int,
              let darkRows = flat["dark"] as? [[Double]],
              let brightRows = flat["bright"] as? [[Double]],
              darkRows.count == LightCal.nch,
              brightRows.count == LightCal.nch else {
            return nil
        }
        let dark = darkRows.flatMap { $0 }
        let bright = brightRows.flatMap { $0 }
        guard dark.count == LightCal.nch * linePx, bright.count == LightCal.nch * linePx else {
            return nil
        }
        let now = Int64(Date().timeIntervalSince1970)
        let gains = (flat["afe_gains"] as? [Int])?.map(Int32.init) ?? [10, 10, 10]
        let offs = (flat["afe_offsets"] as? [Int])?.map(Int32.init) ?? [128, 128, 128]
        let curs = (flat["currents"] as? [Int])?.map(UInt32.init) ?? [100, 100, 100, 100]
        let duties = (flat["duties"] as? [Int])?.map(UInt16.init) ?? [400, 400, 400, 400]
        return CalRecord(
            serial: eeprom.serial,
            offset: UInt32(eeprom.base(.b16).offset),
            film: film,
            when: now,
            whenFull: now,
            gain: Array(gains.prefix(3)),
            off: Array(offs.prefix(3)),
            cur: Array(curs.prefix(4)),
            duty: Array(duties.prefix(4)),
            linePx: linePx,
            linesDark: (flat["lines_dark"] as? Int) ?? 20,
            linesBright: (flat["lines_bright"] as? Int) ?? 20,
            dark: dark,
            bright: bright
        )
    }

    private static func seedCachedCalibration(dir: URL, record: CalRecord, base: UInt32 = 16, ir: Bool = true) throws {
        guard let calURL = CalCache.path(dir: dir, film: record.film, base: base, ir: ir) else {
            throw NSError(domain: "ScannerE2ETests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid cal cache path"])
        }
        try CalCache.save(record, to: calURL)
    }

    private static func assertDarkModeMetrics(_ m: TestRenderMetrics) {
        #expect(m.width >= 1280 && m.height >= 820)
        #expect(m.darkInkRatio > 0.01)
        #expect(m.darkInkRatio < 0.75)
    }

    @Test("Full app lifecycle E2E against virtual F-135+ with screenshots and wire replay verification")
    func fullAppLifecycleVirtualScannerE2EWithScreenshots() async throws {
        let (root, paths) = try Self.makeTempPaths(prefix: "pakon-virtual-e2e")
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshotDir = try Self.snapshotDirectory(defaultRoot: root)

        let eepromFixture = Self.repoRoot().appendingPathComponent("test/fixtures/eeprom/F135plus-16402")
        let eepromSections = VirtualScannerConfig.loadEepromSections(from: eepromFixture)
        #expect(eepromSections.count == 4)

        let dxFixture = Self.repoRoot().appendingPathComponent("test/fixtures/dx/pakon_scan.hex")
        let dxBlocks = VirtualScannerConfig.loadDxBlocks(fromHexFile: dxFixture)
        let filmRaw = Self.makeSyntheticBase16IRRaw(frames: 3)

        let traceDir = root.appendingPathComponent("trace")
        let recorder = try LinkTraceRecorder(directory: traceDir)

        let cfg = VirtualScannerConfig(
            model: .f135Plus,
            eepromSections: eepromSections,
            filmRawData: filmRaw,
            leadWhiteChunks: 6,
            trailWhiteChunks: 28,
            dxBlocks: dxBlocks,
            paceChunkDelayMs: 1,
            paceChunkLimit: 500,
            dxEveryChunks: 60
        )
        let transport = VirtualScannerTransport(config: cfg, startCold: true, recorder: recorder)
        let app = AppState(paths: paths, configureSharedLogger: false, transport: transport)

        // 1. Cold bootloader detected
        app.scanner.refreshDevices(verbose: true)
        #expect(await TestWindowCapture.waitUntil(timeout: 5.0) { app.scanner.presence.isCold })
        app.space = .scan
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("01_scan_cold.png")
        ))

        // 2. Load firmware -> warm -> auto openCheck + EEPROM archive
        app.scanner.loadDefaultFirmware()
        #expect(await TestWindowCapture.waitUntil(timeout: 15.0) {
            app.scanner.presence.isWarm && app.scanner.operation == .idle && !app.scanner.eepromArchives.isEmpty
        })
        let archivedDir = try #require(app.scanner.eepromArchives.first)
        let eeprom = try #require(SessionOps.loadEepromArchive(archivedDir))
        #expect(eeprom.decodable)

        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("02_scan_warm_ready.png")
        ))

        // Seed cached Base-16+IR calibration so scan runs fast and exercises live scan loop
        let calRec = try Self.makeBase16CalRecord(eeprom: eeprom, film: .c41, ir: true)
        try Self.seedCachedCalibration(dir: archivedDir, record: calRec, base: 16, ir: true)

        // 3. Start scan and capture mid-scan live preview screenshot
        let rawOut = paths.defaultWorkDir.appendingPathComponent("e2e-virtual-c41-base16.raw")
        var completedURL: URL?
        app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false,
            ignoreLamp: true,
            outputURL: rawOut
        ) { url in
            completedURL = url
        }

        // Wait until live preview strip actually renders ~2.5-3 frames mid-scan
        let gotLive = await TestWindowCapture.waitUntil(timeout: 30.0) {
            app.scanner.liveSeq >= 780 || completedURL != nil
        }
        #expect(gotLive)
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            settleSeconds: 0.08,
            outURL: snapshotDir.appendingPathComponent("03_scan_live_streaming.png")
        ))

        // Wait for scan completion
        #expect(await TestWindowCapture.waitUntil(timeout: 45.0) {
            completedURL != nil && app.scanner.operation == .idle
        })
        let scannedURL = try #require(completedURL)
        #expect(FileManager.default.fileExists(atPath: scannedURL.path))
        #expect(Sidecar.get(scannedURL, section: .flat) != nil)

        // 4. Open scanned raw in Frames view
        app.roll.openRaw(scannedURL)
        #expect(await TestWindowCapture.waitUntil(timeout: 10.0) {
            app.roll.openedURL == scannedURL && app.roll.inferredFilm != nil
        })
        let flatDict = Sidecar.getDict(scannedURL, section: .flat)
        #expect(flatDict?["film"] as? String == "c41")
        #expect(app.roll.inferredFilm == .c41)
        #expect(app.roll.film == .c41)
        app.space = .frames
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("04_frames_loaded.png")
        ))

        // 5. Prescan -> Frames view
        var prescanDone = false
        app.roll.runPrescan {
            prescanDone = true
        }
        #expect(await TestWindowCapture.waitUntil(timeout: 30.0) {
            prescanDone && app.roll.meta != nil && !app.roll.isBusy
        })
        app.space = .frames
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("05_frames_autoframed.png")
        ))

        // 6. Prepare previewer -> Adjust view with edit
        var previewReady = false
        app.roll.preparePreviewer {
            previewReady = true
        }
        #expect(await TestWindowCapture.waitUntil(timeout: 45.0) {
            previewReady && !app.roll.adjustImages.isEmpty && !app.roll.isBusy
        })
        app.roll.selectFrame(index: 0, shift: false, command: false)
        app.roll.applyEditToSelection { edit in
            edit.adjust.red = 25
            edit.adjust.contrast = 25
        }
        await TestWindowCapture.pumpRunLoop(seconds: 0.4)
        app.space = .adjust
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("06_adjust_edited.png")
        ))

        // 7. Export JPEG + Linear DNG + Contact sheet
        app.roll.runExport(requestedOrderName: "e2e_virtual", formats: [.jpeg, .raw, .contact])
        #expect(await TestWindowCapture.waitUntil(timeout: 45.0) {
            !app.roll.isExporting && app.roll.exportedOrderDir != nil
        })
        let orderDir = try #require(app.roll.exportedOrderDir)
        #expect(FileManager.default.fileExists(atPath: orderDir.appendingPathComponent("contact_sheet.jpg").path))
        #expect(!app.roll.exportedFrames.isEmpty)
        app.space = .export
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("07_export_complete.png")
        ))

        // 8. Wire trace replay round-trip verification against the exact recorded wire.jsonl + image.bin
        recorder.flush()
        let replayTransport = try ReplayScannerTransport(directory: traceDir, strictCommandMatch: true)
        #expect(replayTransport.replayer.manifest.coldDetected)
        #expect(replayTransport.replayer.manifest.firmwareLoaded)
        #expect(replayTransport.replayer.events.count > 20)

        let replayRoot = root.appendingPathComponent("replay_verify")
        try FileManager.default.createDirectory(at: replayRoot, withIntermediateDirectories: true)
        try replayTransport.loadFirmwareHexFiles(
            stage1URL: paths.firmwareURL("PknLdr.hex"),
            mainURL: paths.firmwareURL("Pakon7.hex")
        ) { _ in }

        let openHandle = try replayTransport.openWarm()
        let report = SessionOps.openCheck(openHandle.link, timeoutMs: 2000) { _ in }
        #expect(report.model == .f135Plus)
        #expect(report.failures == 0)
        let replaySections = EEPROMReader.readSections(openHandle.link, timeoutMs: 2000)
        #expect(replaySections.error == nil)
        let replayEep = EepromLayout.decode(replaySections.data.map { Optional($0.1) })
        #expect(replayEep.decodable)
        #expect(replayEep.serial == eeprom.serial)
        openHandle.close()

        // Seed matching calibration for replay scan
        let replayEepDir = replayRoot.appendingPathComponent("eeprom")
        try FileManager.default.createDirectory(at: replayEepDir, withIntermediateDirectories: true)
        try Self.seedCachedCalibration(dir: replayEepDir, record: calRec, base: 16, ir: true)

        let scanHandle = try replayTransport.openWarm()
        let replayRawOut = replayRoot.appendingPathComponent("replayed.raw")
        let replayStats = try Scanner.scanCodeWithTap(
            scanHandle.link,
            eeprom: replayEep,
            eepromDir: replayEepDir,
            image: replayRawOut,
            opt: ScanOptions(base: 16, ir: true, film: .c41, recalibrate: false, maxBytes: 0, strips: false, ignoreLamp: true, timeoutMs: 2000),
            stop: AtomicFlag(false),
            tap: LiveStrip.auto(isNegative: true, grey: false)
        ) { _ in }
        scanHandle.close()

        let origSize = (try FileManager.default.attributesOfItem(atPath: scannedURL.path)[.size] as? UInt64) ?? 0
        let replaySize = (try FileManager.default.attributesOfItem(atPath: replayRawOut.path)[.size] as? UInt64) ?? 0
        #expect(replayStats.written > 0)
        #expect(replaySize == origSize)
    }

    @Test("Real desktop roll excerpt E2E with screenshots (skips cleanly when local roll is absent)")
    func realDesktopRollE2EWithScreenshots() async throws {
        let ektarRaw = "/Users/sdierauf/Desktop/pakon/ektar engadine/2026-12-15-16-23-scan.raw"
        let saastalRaw = "/Users/sdierauf/Desktop/pakon/opticolor saastal/2026-12-15-16-45-scan.raw"
        let rawPath: String
        if let envPath = ProcessInfo.processInfo.environment["PAKON_E2E_REAL_RAW"], !envPath.isEmpty {
            rawPath = envPath
        } else if FileManager.default.fileExists(atPath: ektarRaw) {
            rawPath = ektarRaw
        } else {
            rawPath = saastalRaw
        }
        let realRawURL = URL(fileURLWithPath: rawPath)
        guard FileManager.default.fileExists(atPath: realRawURL.path) else {
            return
        }

        let (root, paths) = try Self.makeTempPaths(prefix: "pakon-real-e2e")
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshotDir = try Self.snapshotDirectory(defaultRoot: root)

        let flatDict = Sidecar.get(realRawURL, section: .flat) as? [String: Any]
        let rowSamples = (flatDict?["row_samples"] as? Int) ?? 8000
        let rowBytes = rowSamples * 2
        let formatStr = Sidecar.getString(realRawURL, section: .format) ?? "full"
        let sourceFormat: FrameFormat
        switch formatStr {
        case "pano": sourceFormat = .pano
        case "half": sourceFormat = .half
        default: sourceFormat = .full
        }
        let cropsDict = Sidecar.get(realRawURL, section: .crops) as? [String: Any]
        let centres = (cropsDict?["centres"] as? [Int]) ?? []
        let widths = (cropsDict?["widths"] as? [Int]) ?? []
        let boxes = ((cropsDict?["boxes"] as? [[Int]]) ?? []).filter { $0.count >= 3 }
        let startRow: Int
        let rowCount: Int
        if centres.count >= 3 && widths.count >= 3 {
            let mid = centres.count / 2
            let i0 = max(0, mid - 1)
            let i1 = min(centres.count - 1, i0 + 2)
            let r0 = max(0, centres[i0] - widths[i0] / 2 - 200)
            let r1 = centres[i1] + widths[i1] / 2 + 200
            startRow = r0
            rowCount = max(r1 - r0, 3200)
        } else if centres.count >= 2 && widths.count >= 2 {
            let mid = centres.count / 2
            let i0 = max(0, mid - 1)
            let i1 = min(centres.count - 1, i0 + 1)
            let r0 = max(0, centres[i0] - widths[i0] / 2 - 200)
            let r1 = centres[i1] + widths[i1] / 2 + 200
            startRow = r0
            rowCount = max(r1 - r0, 3200)
        } else if boxes.count >= 3 {
            let mid = boxes.count / 2
            let i0 = max(0, mid - 1)
            let i1 = min(boxes.count - 1, i0 + 2)
            let r0 = max(0, boxes[i0][0] - 200)
            let r1 = boxes[i1][2] + 200
            startRow = r0
            rowCount = max(r1 - r0, 3200)
        } else if boxes.count >= 2 {
            let mid = boxes.count / 2
            let i0 = max(0, mid - 1)
            let i1 = min(boxes.count - 1, i0 + 1)
            let r0 = max(0, boxes[i0][0] - 200)
            let r1 = boxes[i1][2] + 200
            startRow = r0
            rowCount = max(r1 - r0, 3200)
        } else {
            startRow = 2000
            rowCount = 6400
        }

        let fh = try FileHandle(forReadingFrom: realRawURL)
        defer { try? fh.close() }
        try fh.seek(toOffset: UInt64(startRow * rowBytes))
        let excerpt = try fh.read(upToCount: rowCount * rowBytes) ?? Data()
        #expect(excerpt.count >= 3200 * rowBytes)

        let liveEepromRoot = AppPaths.live().eepromDir
        let eepromDir = RollEnv.findEepromDir(eepromRoot: liveEepromRoot)
            ?? Self.repoRoot().appendingPathComponent("test/fixtures/eeprom/F135plus-16402")
        let eepromSections = VirtualScannerConfig.loadEepromSections(from: eepromDir)
        let eeprom = try #require(SessionOps.loadEepromArchive(eepromDir))

        let archivedCopy = paths.eepromDir.appendingPathComponent(eepromDir.lastPathComponent)
        try FileManager.default.createDirectory(at: archivedCopy, withIntermediateDirectories: true)
        for (name, bytes) in eepromSections {
            try Data(bytes).write(to: archivedCopy.appendingPathComponent(EEPROMReader.filename(for: name)))
        }
        let calRec: CalRecord
        if let flat = flatDict, let fromFlat = Self.makeCalRecord(fromFlatDict: flat, eeprom: eeprom, film: .c41) {
            calRec = fromFlat
        } else {
            calRec = try Self.makeBase16CalRecord(eeprom: eeprom, film: .c41, ir: true)
        }
        try Self.seedCachedCalibration(dir: archivedCopy, record: calRec, base: 16, ir: true)

        let cfg = VirtualScannerConfig(
            model: eeprom.scannerType == EepromLayout.typeF135 ? .f135 : .f135Plus,
            eepromSections: eepromSections,
            filmRawData: excerpt,
            leadWhiteChunks: 6,
            trailWhiteChunks: 28,
            paceChunkDelayMs: 1,
            paceChunkLimit: 1400
        )
        let transport = VirtualScannerTransport(config: cfg, startCold: false)
        let app = AppState(paths: paths, configureSharedLogger: false, transport: transport)
        app.scanner.refreshDevices(verbose: true)
        #expect(await TestWindowCapture.waitUntil(timeout: 10.0) {
            app.scanner.presence.isWarm && app.scanner.operation == .idle
        })

        let scannedOut = paths.defaultWorkDir.appendingPathComponent("real-excerpt-c41-base16.raw")
        var doneURL: URL?
        app.space = .scan
        app.scanner.startScan(film: .c41, base: 16, ir: true, strips: false, ignoreLamp: true, outputURL: scannedOut) { url in
            doneURL = url
        }
        #expect(await TestWindowCapture.waitUntil(timeout: 35.0) {
            app.scanner.liveSeq >= 1450 || doneURL != nil
        })
        if doneURL == nil {
            await TestWindowCapture.pumpRunLoop(seconds: 0.15)
        }
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            settleSeconds: 0.05,
            outURL: snapshotDir.appendingPathComponent("real_01_scan_live.png")
        ))
        #expect(await TestWindowCapture.waitUntil(timeout: 60.0) {
            doneURL != nil && app.scanner.operation == .idle
        })

        app.roll.openRaw(scannedOut)
        #expect(await TestWindowCapture.waitUntil(timeout: 10.0) {
            app.roll.openedURL == scannedOut
        })
        app.roll.format = sourceFormat
        var prescanDone = false
        app.roll.runPrescan { prescanDone = true }
        #expect(await TestWindowCapture.waitUntil(timeout: 60.0) {
            prescanDone && app.roll.meta != nil && !app.roll.isBusy
        })
        app.space = .frames
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("real_02_frames.png")
        ))

        var previewDone = false
        app.roll.preparePreviewer { previewDone = true }
        #expect(await TestWindowCapture.waitUntil(timeout: 60.0) {
            previewDone && !app.roll.adjustImages.isEmpty && !app.roll.isBusy
        })
        app.space = .adjust
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            settleSeconds: 0.15,
            outURL: snapshotDir.appendingPathComponent("real_03_adjust.png")
        ))

        app.roll.runExport(requestedOrderName: "e2e_real_excerpt", formats: [.jpeg, .raw, .contact])
        #expect(await TestWindowCapture.waitUntil(timeout: 60.0) {
            !app.roll.isExporting && app.roll.exportedOrderDir != nil
        })
        app.space = .export
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("real_04_export.png")
        ))
    }

    /// Placeholder for a full end-to-end test against a real captured USB wire session.
    /// See `docs/E2E_TESTING.md` for how to record a session using `PAKON_RECORD_DIR=...`
    /// the next time a physical Pakon scanner is connected.
    @Test("Real recorded scanner session E2E placeholder (runs when capture fixture is present)")
    func realRecordedScannerSessionE2E() async throws {
        let captureURL: URL
        if let envDir = ProcessInfo.processInfo.environment["PAKON_REAL_CAPTURE_DIR"], !envDir.isEmpty {
            captureURL = URL(fileURLWithPath: envDir)
        } else {
            captureURL = Self.repoRoot().appendingPathComponent("test/fixtures/captures/f135plus-live")
        }
        guard FileManager.default.fileExists(atPath: captureURL.appendingPathComponent("manifest.json").path) else {
            // No live USB capture present yet — see docs/E2E_TESTING.md to record one.
            return
        }

        let (root, paths) = try Self.makeTempPaths(prefix: "pakon-captured-e2e")
        defer { try? FileManager.default.removeItem(at: root) }
        let snapshotDir = try Self.snapshotDirectory(defaultRoot: root)

        let transport = try ReplayScannerTransport(directory: captureURL, strictCommandMatch: true)
        let app = AppState(paths: paths, configureSharedLogger: false, transport: transport)

        app.scanner.refreshDevices(verbose: true)
        #expect(await TestWindowCapture.waitUntil(timeout: 10.0) {
            app.scanner.presence.isConnected
        })
        app.space = .scan
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("captured_01_initial.png")
        ))

        if app.scanner.presence.isCold {
            app.scanner.loadDefaultFirmware()
            #expect(await TestWindowCapture.waitUntil(timeout: 20.0) {
                app.scanner.presence.isWarm && app.scanner.operation == .idle
            })
            Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
                app: app,
                outURL: snapshotDir.appendingPathComponent("captured_02_warm_ready.png")
            ))
        }

        let scannedOut = paths.defaultWorkDir.appendingPathComponent("captured-replay.raw")
        var doneURL: URL?
        app.scanner.startScan(film: .c41, base: 16, ir: true, strips: false, ignoreLamp: false, outputURL: scannedOut) { url in
            doneURL = url
        }
        #expect(await TestWindowCapture.waitUntil(timeout: 60.0) {
            app.scanner.liveImage != nil || doneURL != nil
        })
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("captured_03_scan_live.png")
        ))
        #expect(await TestWindowCapture.waitUntil(timeout: 180.0) {
            doneURL != nil && app.scanner.operation == .idle
        })

        app.roll.openRaw(scannedOut)
        #expect(await TestWindowCapture.waitUntil(timeout: 15.0) {
            app.roll.openedURL == scannedOut && app.roll.inferredFilm != nil
        })
        #expect((Sidecar.getDict(scannedOut, section: .flat)?["film"] as? String) != nil)
        app.space = .frames
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("captured_04_frames_loaded.png")
        ))

        var prescanDone = false
        app.roll.runPrescan { prescanDone = true }
        #expect(await TestWindowCapture.waitUntil(timeout: 60.0) { prescanDone && app.roll.meta != nil && !app.roll.isBusy })
        app.space = .frames
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("captured_05_frames.png")
        ))

        var previewDone = false
        app.roll.preparePreviewer { previewDone = true }
        #expect(await TestWindowCapture.waitUntil(timeout: 60.0) { previewDone && !app.roll.adjustImages.isEmpty && !app.roll.isBusy })
        app.space = .adjust
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("captured_06_adjust.png")
        ))

        app.roll.runExport(requestedOrderName: "e2e_captured", formats: [.jpeg, .raw, .contact])
        #expect(await TestWindowCapture.waitUntil(timeout: 60.0) { !app.roll.isExporting && app.roll.exportedOrderDir != nil })
        app.space = .export
        Self.assertDarkModeMetrics(try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            outURL: snapshotDir.appendingPathComponent("captured_07_export.png")
        ))
    }
}
