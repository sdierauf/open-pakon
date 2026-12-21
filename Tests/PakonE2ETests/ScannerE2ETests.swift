import Foundation
import Testing
import PakonCore
import PakonCoreBase
import PakonCoreScanner
import PakonImage
import PakonImageLive
import PakonProto
import PakonScan
import PakonSidecar
import PakonUSB
import PakonTestFixtures
import PakonTestSupport

@Suite("Scanner End-to-End Tests", .serialized)
@MainActor
struct ScannerE2ETests {
    private func waitUntil(timeout: TimeInterval = 30.0, _ predicate: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return predicate()
    }

    @Test("Headless virtual F-135+ lifecycle: cold -> firmware -> warm -> EEPROM -> scan -> prescan -> autoframe -> preview -> adjust -> export")
    func fullAppLifecycleVirtualScannerE2E() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-e2e")
        defer { try? FileManager.default.removeItem(at: root) }

        let eepromFixture = try TestFixtures.eepromDir("F135plus-16402")
        let eepromSections = VirtualScannerConfig.loadEepromSections(from: eepromFixture)
        #expect(!eepromSections.isEmpty)
        let eeprom = EepromLayout.decode(eepromSections.map { Optional($0.1) })
        #expect(eeprom.decodable)

        let dxFixture = try TestFixtures.dxHex("pakon_scan.hex")
        let dxBlocks = VirtualScannerConfig.loadDxBlocks(fromHexFile: dxFixture)
        #expect(!dxBlocks.isEmpty)

        // Prebuilt template-row Base-16+IR raw (fast in Debug builds, zero UI screenshots)
        let rawData = SyntheticRawFactory.makeBase16IRRaw(frames: 2)
        let cfg = VirtualScannerConfig(
            model: .f135Plus,
            eepromSections: eepromSections,
            filmRawData: rawData,
            leadWhiteChunks: 4,
            trailWhiteChunks: 8,
            dxBlocks: dxBlocks,
            paceChunkDelayMs: 0,
            paceChunkLimit: 0
        )
        let traceDir = root.appendingPathComponent("trace")
        let recorder = try LinkTraceRecorder(directory: traceDir)
        let transport = VirtualScannerTransport(config: cfg, startCold: true, recorder: recorder)
        let audio = MockAudioCuePlayer()
        let app = AppState(paths: paths, configureSharedLogger: false, transport: transport, audioCuePlayer: audio)
        app.setWorkDir(paths.defaultWorkDir)
        app.settings.batchScanStayInScan = true
        app.settings.audioCuesEnabled = true
        app.saveSettings()

        // 1. Cold detection
        app.scanner.refreshDevices(verbose: true)
        #expect(await waitUntil {
            if case .cold = app.scanner.presence { return true }
            return false
        })

        // 2. Load bundled firmware -> re-enumerates warm -> auto-archives EEPROM
        app.scanner.loadDefaultFirmware()
        #expect(await waitUntil {
            if case .warm = app.scanner.presence {
                return app.scanner.operation == .idle && !app.scanner.eepromArchives.isEmpty
            }
            return false
        })

        // Seed fresh Base-16+IR calibration record so scan runs directly
        let archiveDir = try #require(app.scanner.eepromArchives.first)
        let calRec = try SyntheticRawFactory.makeBase16CalRecord(eeprom: eeprom, film: .c41, ir: true)
        let calURL = try #require(CalCache.path(dir: archiveDir, film: .c41, base: 16, ir: true))
        try CalCache.save(calRec, to: calURL)
        app.scanner.refreshCalibrationStatus(film: .c41, base: 16, ir: true)

        // 3. Scan full synthetic roll
        let dest = paths.defaultWorkDir.appendingPathComponent("e2e-roll.raw")
        app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false,
            recalibrate: false,
            ignoreLamp: false,
            outputURL: dest
        ) { url in
            app.completeScan(url)
        }
        #expect(await waitUntil(timeout: 30.0) {
            app.scanner.operation == .idle && app.lastCompletedScanURL != nil
        })
        let scannedURL = try #require(app.lastCompletedScanURL)
        #expect(FileManager.default.fileExists(atPath: scannedURL.path))
        #expect(FileManager.default.fileExists(atPath: Sidecar.path(for: scannedURL).path))
        #expect(audio.played.contains("Glass"))
        recorder.flush()

        // 3b. Replay the exact recorded trace strictly through ReplayScannerTransport and verify identical raw byte count & content
        let scannedBytes = try Data(contentsOf: scannedURL)
        let replayer = try LinkTraceReplayer(directory: traceDir)
        let replayTransport = ReplayScannerTransport(replayer: replayer)
        let (replayRoot, replayPaths) = try makeTempPaths(prefix: "pakon-e2e-replay")
        defer { try? FileManager.default.removeItem(at: replayRoot) }
        let replayApp = AppState(paths: replayPaths, configureSharedLogger: false, transport: replayTransport)
        replayApp.setWorkDir(replayPaths.defaultWorkDir)
        replayApp.settings.batchScanStayInScan = true
        replayApp.saveSettings()
        replayApp.scanner.refreshDevices(verbose: false)
        #expect(await waitUntil {
            if case .cold = replayApp.scanner.presence { return true }
            return false
        })
        replayApp.scanner.loadDefaultFirmware()
        #expect(await waitUntil {
            if case .warm = replayApp.scanner.presence {
                return replayApp.scanner.operation == .idle && !replayApp.scanner.eepromArchives.isEmpty
            }
            return false
        })
        let replayArchiveDir = try #require(replayApp.scanner.eepromArchives.first)
        let replayCalURL = try #require(CalCache.path(dir: replayArchiveDir, film: .c41, base: 16, ir: true))
        try CalCache.save(calRec, to: replayCalURL)
        replayApp.scanner.refreshCalibrationStatus(film: .c41, base: 16, ir: true)
        let replayDest = replayPaths.defaultWorkDir.appendingPathComponent("e2e-replay.raw")
        replayApp.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false,
            recalibrate: false,
            ignoreLamp: false,
            outputURL: replayDest
        ) { url in
            replayApp.completeScan(url)
        }
        #expect(await waitUntil(timeout: 30.0) {
            replayApp.scanner.operation == .idle && replayApp.lastCompletedScanURL != nil
        })
        let replayURL = try #require(replayApp.lastCompletedScanURL)
        let replayBytes = try Data(contentsOf: replayURL)
        #expect(replayBytes.count == scannedBytes.count)
        #expect(replayBytes == scannedBytes)

        // 4. Open, prescan, autoframe
        app.openRawAndProcess(scannedURL, startPrescan: true)
        #expect(await waitUntil(timeout: 30.0) {
            !app.roll.isBusy && app.roll.meta != nil && !app.roll.boxes.isEmpty
        })
        #expect(app.roll.boxes.count >= 2)

        // 5. Prepare previewer & render previews
        app.roll.preparePreviewer()
        #expect(await waitUntil(timeout: 30.0) {
            app.roll.hasPreviewer && !app.roll.adjustImages.isEmpty
        })

        // 6. Adjust frame 0 & persist sidecar
        app.roll.selectFrame(index: 0, shift: false, command: false)
        app.roll.nudgeSelectedFrames(field: .density, delta: 15)
        #expect(app.roll.frameEdits[0].adjust.brightness == 15)
        #expect(app.roll.flushPendingSidecarWritesAndWait(timeout: 2.0))

        // 7. Export JPEG + contact sheet
        app.roll.export.exportOrderName = "e2e-order"
        app.roll.runExport(requestedOrderName: "e2e-order", formats: [.jpeg, .contact])
        #expect(await waitUntil(timeout: 30.0) {
            !app.roll.export.isExporting && app.roll.export.exportedOrderDir != nil
        })
        let orderDir = try #require(app.roll.export.exportedOrderDir)
        #expect(!app.roll.export.exportedFrames.isEmpty)
        #expect(FileManager.default.fileExists(atPath: orderDir.appendingPathComponent("contact_sheet.jpg").path))
        let jpegDir = orderDir.appendingPathComponent("jpeg")
        let jpegs = (try? FileManager.default.contentsOfDirectory(at: jpegDir, includingPropertiesForKeys: nil)) ?? []
        #expect(jpegs.count == app.roll.export.exportedFrames.count)
    }

    @Test(
        "Real recorded scanner session E2E (runs only when PAKON_REAL_CAPTURE_DIR is set)",
        .enabled(if: ProcessInfo.processInfo.environment["PAKON_REAL_CAPTURE_DIR"] != nil)
    )
    func realRecordedScannerSessionE2E() async throws {
        let dirPath = try #require(ProcessInfo.processInfo.environment["PAKON_REAL_CAPTURE_DIR"])
        let captureDir = URL(fileURLWithPath: dirPath)
        let manifestURL = captureDir.appendingPathComponent("manifest.json")
        try #require(FileManager.default.fileExists(atPath: manifestURL.path))
        let replayer = try LinkTraceReplayer(directory: captureDir)
        let transport = ReplayScannerTransport(replayer: replayer)
        let (root, paths) = try makeTempPaths(prefix: "pakon-replay-e2e")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false, transport: transport)
        app.scanner.refreshDevices(verbose: true)
        #expect(await waitUntil(timeout: 15.0) { app.scanner.presence != .disconnected })
    }
}
