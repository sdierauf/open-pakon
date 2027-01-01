import Foundation
import Synchronization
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

    private func parseFilmKind(_ name: String?) -> FilmKind {
        switch name?.lowercased() {
        case "bw": return .bw
        case "slide": return .slide
        case "bwc41": return .bwc41
        default: return .c41
        }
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
        #expect(Sidecar.get(scannedURL, section: .dx) != nil)
        #expect(audio.played.contains("Glass"))
        recorder.flush()

        // Verify manifest metadata recorded during live/virtual session
        let scannedBytes = try Data(contentsOf: scannedURL)
        let scannedSha = EEPROMReader.sha256Hex(scannedBytes)
        let recordedManifest = recorder.currentManifest()
        #expect(recordedManifest.coldDetected)
        #expect(recordedManifest.firmwareLoaded)
        #expect(recordedManifest.scannerModel == ScannerModel.f135Plus.name)
        #expect(recordedManifest.serial == eeprom.serial)
        #expect(recordedManifest.eepromArchived == true)
        #expect(recordedManifest.actions?.count == 1)
        #expect(recordedManifest.actions?.first?.kind == "scan")
        #expect(recordedManifest.actions?.first?.succeeded == true)
        #expect(recordedManifest.actions?.first?.expectedRawBytes == UInt64(scannedBytes.count))
        #expect(recordedManifest.actions?.first?.expectedRawSha256 == scannedSha)

        // 3b. Replay the exact recorded trace strictly through ReplayScannerTransport and verify identical raw byte count & content
        let replayer = try LinkTraceReplayer(directory: traceDir)
        let replayTransport = ReplayScannerTransport(replayer: replayer, strictCommandMatch: true)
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
        #expect(replayer.isExhausted)
        #expect(replayer.mismatchError == nil)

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

        // 6. Auto Grade, adjust frame 0, persist sidecar, and verify close + reload round-trip
        app.roll.selectFrame(index: 0, shift: false, command: false)
        app.roll.autoGradeSelectedFrames()
        #expect(await waitUntil(timeout: 30.0) {
            !app.roll.autoGrade.isAutoGrading
        })
        let beforeBrightness = app.roll.frameEdits[0].adjust.brightness
        app.roll.nudgeSelectedFrames(field: .density, delta: 15)
        let expectedBrightness = beforeBrightness + 15
        #expect(app.roll.frameEdits[0].adjust.brightness == expectedBrightness)
        #expect(app.roll.flushPendingSidecarWritesAndWait(timeout: 2.0))

        app.closeActiveRoll()
        app.openRawAndProcess(scannedURL, startPrescan: true)
        #expect(await waitUntil(timeout: 30.0) {
            !app.roll.isBusy && app.roll.meta != nil && app.roll.boxes.count >= 2 && app.roll.frameEdits.count >= 2
        })
        #expect(app.roll.frameEdits[0].adjust.brightness == expectedBrightness)

        // 7. Export JPEG + contact sheet
        app.roll.export.exportOrderName = "e2e-order"
        app.roll.runExport(requestedOrderName: "e2e-order", formats: [.jpeg, .contact])
        #expect(await waitUntil(timeout: 30.0) {
            !app.roll.export.isExporting && app.roll.export.exportedOrderDir != nil
        })
        let orderDir = try #require(app.roll.export.exportedOrderDir)
        #expect(app.roll.export.exportedFrames.count >= 2)
        let contactSheetURL = orderDir.appendingPathComponent("contact_sheet.jpg")
        #expect(FileManager.default.fileExists(atPath: contactSheetURL.path))
        #expect(((try? Data(contentsOf: contactSheetURL).count) ?? 0) > 0)
        let jpegDir = orderDir.appendingPathComponent("jpeg")
        let jpegs = (try? FileManager.default.contentsOfDirectory(at: jpegDir, includingPropertiesForKeys: nil)) ?? []
        #expect(jpegs.count == app.roll.export.exportedFrames.count)
        for jpeg in jpegs {
            #expect(((try? Data(contentsOf: jpeg).count) ?? 0) > 0)
        }
    }

    @Test(
        "Real recorded scanner session E2E (runs only when PAKON_REAL_CAPTURE_DIR is non-empty)",
        .enabled(if: !(ProcessInfo.processInfo.environment["PAKON_REAL_CAPTURE_DIR"]?.isEmpty ?? true))
    )
    func realRecordedScannerSessionE2E() async throws {
        let dirPath = try #require(ProcessInfo.processInfo.environment["PAKON_REAL_CAPTURE_DIR"])
        let captureDir = URL(fileURLWithPath: dirPath)
        let manifestURL = captureDir.appendingPathComponent("manifest.json")
        try #require(FileManager.default.fileExists(atPath: manifestURL.path))

        let replayer = try LinkTraceReplayer(directory: captureDir)
        let manifest = replayer.manifest
        #expect(manifest.imageTruncated != true, "Capture image.bin was truncated (PAKON_RECORD_MAX_IMAGE_MB) and cannot be replayed")

        let transport = ReplayScannerTransport(replayer: replayer, strictCommandMatch: true)
        let (root, paths) = try makeTempPaths(prefix: "pakon-replay-e2e")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false, transport: transport)
        app.setWorkDir(paths.defaultWorkDir)
        app.settings.batchScanStayInScan = true
        app.saveSettings()

        // 1. Initial device presence + optional cold -> firmware -> warm transition
        app.scanner.refreshDevices(verbose: true)
        if manifest.coldDetected {
            #expect(await waitUntil(timeout: 15.0) {
                if case .cold = app.scanner.presence { return true }
                return false
            })
            if manifest.firmwareLoaded {
                app.scanner.loadDefaultFirmware()
            } else {
                #expect(replayer.isExhausted)
                return
            }
        }

        // Wait for warm probe + autoCheck + EEPROM archive to finish cleanly
        #expect(await waitUntil(timeout: 30.0) {
            guard case .warm = app.scanner.presence, app.scanner.operation == .idle else { return false }
            if let expectedSerial = manifest.serial, app.scanner.connectedWarmSerial != UInt64(expectedSerial) {
                return false
            }
            if manifest.eepromArchived == true && app.scanner.eepromArchives.isEmpty {
                return false
            }
            return true
        })

        if let expectedSerial = manifest.serial {
            #expect(app.scanner.connectedWarmSerial == UInt64(expectedSerial))
        }
        if manifest.eepromArchived == true {
            #expect(!app.scanner.eepromArchives.isEmpty)
        }

        // 2. Replay all recorded scanner actions in exact order (or fallback to 1 default scan for v1 manifests)
        let actions: [LinkSessionAction]
        if let recordedActions = manifest.actions {
            actions = recordedActions
        } else if replayer.events.contains(where: { $0.op == "startImageStream" }) {
            actions = [LinkSessionAction(kind: "scan", film: "c41", base: 16, ir: true, strips: false, recalibrate: false, ignoreLamp: false, succeeded: true)]
        } else {
            actions = []
        }

        var lastScannedURL: URL? = nil
        for (idx, action) in actions.enumerated() {
            switch action.kind {
            case "readEeprom":
                app.scanner.readEEPROM()
                #expect(await waitUntil(timeout: 30.0) { app.scanner.operation == .idle })

            case "calibrate":
                app.scanner.calibrate(
                    film: parseFilmKind(action.film),
                    base: action.base ?? 16,
                    ir: action.ir ?? true,
                    ignoreLamp: action.ignoreLamp ?? false
                )
                #expect(await waitUntil(timeout: 60.0) { app.scanner.operation == .idle })

            case "eject":
                app.scanner.ejectFilm()
                #expect(await waitUntil(timeout: 30.0) { app.scanner.operation == .idle })

            case "scan":
                app.lastCompletedScanURL = nil
                let dest = paths.defaultWorkDir.appendingPathComponent("real-replay-\(idx).raw")
                app.scanner.startScan(
                    film: parseFilmKind(action.film),
                    base: action.base ?? 16,
                    ir: action.ir ?? true,
                    strips: action.strips ?? false,
                    recalibrate: action.recalibrate ?? false,
                    ignoreLamp: action.ignoreLamp ?? false,
                    maxBytes: action.maxBytes ?? (4096 << 20),
                    outputURL: dest
                ) { url in
                    app.completeScan(url)
                }
                #expect(await waitUntil(timeout: 120.0) {
                    app.scanner.operation == .idle && (action.succeeded == false || app.lastCompletedScanURL != nil)
                })
                if action.succeeded != false {
                    let scannedURL = try #require(app.lastCompletedScanURL)
                    #expect(FileManager.default.fileExists(atPath: scannedURL.path))
                    #expect(FileManager.default.fileExists(atPath: Sidecar.path(for: scannedURL).path))
                    if let expectedBytes = action.expectedRawBytes {
                        let attrs = try FileManager.default.attributesOfItem(atPath: scannedURL.path)
                        let actualBytes = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
                        #expect(actualBytes == expectedBytes)
                    }
                    if let expectedSha = action.expectedRawSha256 {
                        let actualSha = EEPROMReader.sha256Hex(fileAt: scannedURL)
                        #expect(actualSha == expectedSha)
                    }
                    lastScannedURL = scannedURL
                }

            default:
                Issue.record("Unknown recorded action kind '\(action.kind)' in manifest.json")
            }
        }

        // Verify the entire recorded wire trace was consumed cleanly with zero mismatches
        #expect(replayer.mismatchError == nil)
        #expect(replayer.isExhausted)

        // 3. Drive full headless imaging + export pipeline on the replayed real scan
        if let scannedURL = lastScannedURL {
            app.openRawAndProcess(scannedURL, startPrescan: true)
            #expect(await waitUntil(timeout: 60.0) {
                !app.roll.isBusy && app.roll.meta != nil && !app.roll.boxes.isEmpty
            })
            app.roll.preparePreviewer()
            #expect(await waitUntil(timeout: 60.0) {
                app.roll.hasPreviewer && !app.roll.adjustImages.isEmpty
            })
            app.roll.selectFrame(index: 0, shift: false, command: false)
            app.roll.nudgeSelectedFrames(field: .density, delta: 10)
            #expect(app.roll.flushPendingSidecarWritesAndWait(timeout: 2.0))

            app.roll.export.exportOrderName = "real-replay-order"
            app.roll.runExport(requestedOrderName: "real-replay-order", formats: [.jpeg, .contact])
            #expect(await waitUntil(timeout: 120.0) {
                !app.roll.export.isExporting && app.roll.export.exportedOrderDir != nil
            })
            let orderDir = try #require(app.roll.export.exportedOrderDir)
            #expect(app.roll.export.exportedFrames.count == app.roll.boxes.count)
            let contactURL = orderDir.appendingPathComponent("contact_sheet.jpg")
            #expect(FileManager.default.fileExists(atPath: contactURL.path))
            #expect(((try? Data(contentsOf: contactURL).count) ?? 0) > 0)
            let jpegDir = orderDir.appendingPathComponent("jpeg")
            let jpegs = (try? FileManager.default.contentsOfDirectory(at: jpegDir, includingPropertiesForKeys: nil)) ?? []
            #expect(jpegs.count == app.roll.export.exportedFrames.count)
        }
    }

    @Test("Multi-poll lamp warmup and eject tail record/replay deterministically without wall-clock drift")
    func lampWarmupAndEjectTailRecordReplayDeterminism() async throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-e2e-lamp-eject-det")
        defer { try? FileManager.default.removeItem(at: dir) }

        let eepromFixture = try TestFixtures.eepromDir("F135plus-16402")
        let eeprom = try #require(SessionOps.loadEepromArchive(eepromFixture))
        let eepromSections = VirtualScannerConfig.loadEepromSections(from: eepromFixture)

        // Custom link that takes 6 lamp-warmup polls (crossing the 5-poll lampFlags/lampTemps boundary)
        // and 15 eject polls (crossing minPolls = 12) with artificial USB latency during recording.
        final class SlowLampEjectLink: PakonLink {
            let inner: VirtualPakonLink
            let lowAddr = BusAddress.picLPlus.rawValue
            var lampFlagsPolls = 0
            var lastReg: UInt8 = 0
            var lastType: UInt8 = 0

            init(sections: [(String, [UInt8])]) {
                let cfg = VirtualScannerConfig(
                    model: .f135Plus,
                    eepromSections: sections,
                    filmRawData: Data(),
                    ejectClearAfterPolls: 10
                )
                self.inner = VirtualPakonLink(config: cfg)
            }

            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
                // Inject simulated USB latency during recording only
                usleep(2000)
                if let f = try? Frame.parse([UInt8](wire)) {
                    lastType = f.rawType
                    lastReg = f.data.count >= 3 ? f.data[2] : 0
                }
                return try inner.sendCmd(wire, timeoutMs: timeoutMs)
            }

            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                if lastType == PacketType.read.rawValue && lastReg == 0x83 {
                    lampFlagsPolls += 1
                    // Return warming (0x00) on first poll (iter 0), stable on second poll (iter 5)
                    let flags: UInt8 = lampFlagsPolls >= 2 ? PakonConstants.lampStable : 0x00
                    return Data([PacketType.read.rawValue, 3, lowAddr, 0x00, flags])
                }
                return try inner.recvCmd(maxLength: maxLength, timeoutMs: timeoutMs)
            }

            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ xfer: ControlXfer, timeoutMs: UInt32) throws -> Data {
                try inner.control(xfer, timeoutMs: timeoutMs)
            }
        }

        let recorder = try LinkTraceRecorder(directory: dir)
        let slowLink = SlowLampEjectLink(sections: eepromSections)
        let recLink = RecordingPakonLink(inner: slowLink, recorder: recorder)

        let session = try SessionOps.setupSession(recLink, eeprom: eeprom, base: 16, ir: true, timeoutMs: 2000, out: { _ in })
        try ScanCommand.waitLampWithStop(
            recLink,
            low: session.st.low,
            scn: session.st.scn,
            timeoutMs: 2000,
            limitSeconds: 30.0,
            ignoreFault: false,
            stop: AtomicFlag(false),
            progress: { _, _ in }
        )
        let recEnd = try Transport.ejectTailWith(
            recLink,
            st: session.st,
            eeprom: eeprom,
            timeoutMs: 2000,
            minRun: 0.12,
            maxRun: 0.60,
            pollInterval: 0.01,
            stop: AtomicFlag(false),
            out: { _ in }
        )
        #expect(recEnd == .stripOut)
        #expect(slowLink.lampFlagsPolls == 2)
        recorder.flush()

        // Replay at 0 ms speed with strict command matching — must complete fast and consume every event identically.
        let t0 = Date()
        let replayer = try LinkTraceReplayer(directory: dir)
        let replayLink = ReplayingPakonLink(replayer: replayer, strictCommandMatch: true)
        let replaySession = try SessionOps.setupSession(replayLink, eeprom: eeprom, base: 16, ir: true, timeoutMs: 2000, out: { _ in })
        try ScanCommand.waitLampWithStop(
            replayLink,
            low: replaySession.st.low,
            scn: replaySession.st.scn,
            timeoutMs: 2000,
            limitSeconds: 30.0,
            ignoreFault: false,
            stop: AtomicFlag(false),
            progress: { _, _ in }
        )
        let replayEnd = try Transport.ejectTailWith(
            replayLink,
            st: replaySession.st,
            eeprom: eeprom,
            timeoutMs: 2000,
            minRun: 0.12,
            maxRun: 0.60,
            pollInterval: 0.01,
            stop: AtomicFlag(false),
            out: { _ in }
        )
        let replayElapsed = Date().timeIntervalSince(t0)
        #expect(replayEnd == .stripOut)
        #expect(replayElapsed < 0.5)
        #expect(replayer.isExhausted)
        #expect(replayer.mismatchError == nil)
    }

    @Test("ReplayScannerTransport cold-only state and AppPaths live env isolation")
    func replayTransportAndPathsIsolationContracts() throws {
        // 1. Cold-only capture (coldDetected == true, firmwareLoaded == false) must start cold, not warm
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-cold-only")
        defer { try? FileManager.default.removeItem(at: dir) }
        let rec = try LinkTraceRecorder(directory: dir)
        rec.updateManifest {
            $0.coldDetected = true
            $0.firmwareLoaded = false
        }
        rec.flush()
        let transport = try ReplayScannerTransport(directory: dir)
        let devs = try transport.listDevices()
        #expect(devs.count == 1)
        #expect(devs[0].isCold)
        #expect(!devs[0].isWarm)

        // 2. AppPaths.live(environment:) isolates appSupportDir for record, replay, and explicit PAKON_APP_SUPPORT_DIR
        let defaultPaths = AppPaths.live(environment: [:])
        let recPaths = AppPaths.live(environment: ["PAKON_RECORD_DIR": "/tmp/cap"])
        #expect(recPaths.appSupportDir != defaultPaths.appSupportDir)
        #expect(recPaths.defaultWorkDir == defaultPaths.defaultWorkDir)

        let recLivePaths = AppPaths.live(environment: ["PAKON_RECORD_DIR": "/tmp/cap", "PAKON_RECORD_USE_LIVE_STATE": "1"])
        #expect(recLivePaths.appSupportDir == defaultPaths.appSupportDir)

        let replayPaths = AppPaths.live(environment: ["PAKON_REPLAY_DIR": "/tmp/cap"])
        #expect(replayPaths.appSupportDir != defaultPaths.appSupportDir)
        #expect(replayPaths.defaultWorkDir != defaultPaths.defaultWorkDir)

        let customSupport = "/tmp/pakon-custom-support-test"
        let customPaths = AppPaths.live(environment: ["PAKON_APP_SUPPORT_DIR": customSupport])
        #expect(customPaths.appSupportDir.standardizedFileURL.path == customSupport)

        // Tilde expansion works for env-var paths
        let tildePaths = AppPaths.live(environment: ["PAKON_APP_SUPPORT_DIR": "~/pakon-tilde-test"])
        #expect(!tildePaths.appSupportDir.path.contains("~"))
        #expect(tildePaths.appSupportDir.path.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path))

        // 3. Invalid PAKON_REPLAY_DIR returns FailedTraceTransport with visible .failed traceMode instead of live USB
        let failedTransport = LiveUSBTransport.fromEnvironment(environment: ["PAKON_REPLAY_DIR": "/nonexistent-pakon-replay-dir-xyz"])
        if case .failed = failedTransport.traceMode {
            // expected
        } else {
            Issue.record("expected .failed traceMode for missing PAKON_REPLAY_DIR, got \(String(describing: failedTransport.traceMode))")
        }
        #expect(try failedTransport.listDevices().isEmpty)
        #expect(throws: ScanError.self) {
            _ = try failedTransport.openWarm()
        }
    }

    @Test("Partial copy 2 or truncated copy 4 EEPROM read does not crash and writes no archive (manual and autoCheck)")
    func partialAndTruncatedEepromReadsDoNotArchive() async throws {
        final class FaultyEepromLink: PakonLink {
            let rom: [UInt8]
            var selected = false
            let failAt: UInt16?
            let shortAt: UInt16?
            var lastReply: [UInt8] = []

            init(sections: [(String, [UInt8])], failAt: UInt16? = nil, shortAt: UInt16? = nil) {
                var buf = [UInt8](repeating: 0xFF, count: 0xC00)
                for (name, data) in sections {
                    if let spec = EEPROMReader.sections.first(where: { $0.0 == name }) {
                        let off = Int(spec.1)
                        buf.replaceSubrange(off..<(off + data.count), with: data)
                    }
                }
                self.rom = buf
                self.failAt = failAt
                self.shortAt = shortAt
            }

            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
                if let f = try? Frame.parse([UInt8](wire)) {
                    let addr = f.addr
                    if f.rawType == PacketType.command.rawValue && f.data == [addr, 0, 0] {
                        let present = (addr == BusAddress.picM.rawValue)
                        lastReply = [PacketType.response.rawValue, 2, addr, present ? 0x00 : 0x01]
                    } else if f.rawType == PacketType.readStatus.rawValue {
                        lastReply = [PacketType.readStatus.rawValue, 2, addr, 0x00]
                    } else {
                        lastReply = [PacketType.response.rawValue, 2, addr, 0x00]
                    }
                }
                return wire.count
            }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                lastReply.isEmpty ? Data() : Data(lastReply.prefix(maxLength))
            }
            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }
            func control(_ x: ControlXfer, timeoutMs: UInt32) throws -> Data {
                if x.requestType == 0x40 && x.request == 0xA4 {
                    selected = true
                    return Data()
                }
                if x.requestType == 0xC0 && x.request == 0xA9 {
                    precondition(selected)
                    selected = false
                    if failAt == x.value { throw ScanError.timeout }
                    let a = Int(x.value)
                    let len = (shortAt == x.value) ? max(1, Int(x.length) - 2) : Int(x.length)
                    return Data(rom[a..<(a + len)])
                }
                return Data()
            }
        }

        final class SingleLinkHandle: ScannerLinkHandle, @unchecked Sendable {
            let link: PakonLink
            init(link: PakonLink) { self.link = link }
            func close() {}
        }

        final class SingleLinkTransport: ScannerTransport, @unchecked Sendable {
            let link: PakonLink
            init(link: PakonLink) { self.link = link }
            func listDevices() throws -> [DevInfo] {
                [DevInfo(vid: 0x0F05, pid: 0xF135, bus: "1", address: 1, devClass: 0, version: 0)]
            }
            func openWarm() throws -> ScannerLinkHandle {
                SingleLinkHandle(link: link)
            }
            func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws {}
            func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws {}
            func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? { nil }
        }

        let fixtureSections = VirtualScannerConfig.loadEepromSections(from: try TestFixtures.eepromDir("F135-2233"))

        // Case 1: manual readEEPROM fails on copy 2 (sectionA_backup + 8)
        let (root1, paths1) = try makeTempPaths(prefix: "pakon-eeprom-partial")
        defer { try? FileManager.default.removeItem(at: root1) }
        let manager1 = ScannerManager(
            paths: paths1,
            transport: SingleLinkTransport(link: FaultyEepromLink(sections: fixtureSections, failAt: 0x408))
        )
        manager1.readEEPROM()
        #expect(await waitUntil { manager1.operation == .idle && manager1.statusText.contains("incomplete") })
        #expect(manager1.eepromArchives.isEmpty)
        let entries1 = (try? FileManager.default.contentsOfDirectory(atPath: paths1.eepromDir.path)) ?? []
        #expect(entries1.isEmpty)

        // Case 2: manual readEEPROM short/truncated copy 4 (sectionB_backup + 8)
        let (root2, paths2) = try makeTempPaths(prefix: "pakon-eeprom-trunc")
        defer { try? FileManager.default.removeItem(at: root2) }
        let manager2 = ScannerManager(
            paths: paths2,
            transport: SingleLinkTransport(link: FaultyEepromLink(sections: fixtureSections, shortAt: 0xA08))
        )
        manager2.readEEPROM()
        #expect(await waitUntil { manager2.operation == .idle && manager2.statusText.contains("incomplete") })
        #expect(manager2.eepromArchives.isEmpty)
        let entries2 = (try? FileManager.default.contentsOfDirectory(atPath: paths2.eepromDir.path)) ?? []
        #expect(entries2.isEmpty)

        // Case 3: automatic warm probe (autoCheckAndArchiveWarmDevice) fails on copy 2 -> writes no archive, leaves serial nil
        let (root3, paths3) = try makeTempPaths(prefix: "pakon-eeprom-autocheck-partial")
        defer { try? FileManager.default.removeItem(at: root3) }
        let manager3 = ScannerManager(
            paths: paths3,
            transport: SingleLinkTransport(link: FaultyEepromLink(sections: fixtureSections, failAt: 0x408))
        )
        manager3.refreshDevices(verbose: true)
        #expect(await waitUntil {
            manager3.presence.isWarm && manager3.operation == .idle && manager3.logs.contains { $0.contains("archive not written") }
        })
        #expect(manager3.eepromArchives.isEmpty)
        #expect(manager3.connectedWarmSerial == nil)
        let entries3 = (try? FileManager.default.contentsOfDirectory(atPath: paths3.eepromDir.path)) ?? []
        #expect(entries3.isEmpty)
    }

    @Test("Multi-scanner swap archives second scanner separately and selects archive per serial")
    func multiScannerSwapSelectsArchivePerSerial() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-eeprom-swap")
        defer { try? FileManager.default.removeItem(at: root) }

        // Pre-seed archive for F135plus-16402
        let existing16402 = paths.eepromDir.appendingPathComponent("F135plus-16402-20261201-000000")
        try FileManager.default.copyItem(at: try TestFixtures.eepromDir("F135plus-16402"), to: existing16402)

        // Connect virtual F135-2233
        let sections2233 = VirtualScannerConfig.loadEepromSections(from: try TestFixtures.eepromDir("F135-2233"))
        let cfg = VirtualScannerConfig(
            model: .f135,
            eepromSections: sections2233,
            filmRawData: Data(),
            leadWhiteChunks: 1,
            trailWhiteChunks: 1,
            dxBlocks: [],
            paceChunkDelayMs: 0,
            paceChunkLimit: 0
        )
        let transport = VirtualScannerTransport(config: cfg, startCold: false)
        let manager = ScannerManager(paths: paths, transport: transport)
        #expect(manager.eepromArchives.count == 1)

        manager.refreshDevices(verbose: true)
        #expect(await waitUntil(timeout: 15.0) {
            if case .warm(_, _, let model, let serial, _) = manager.presence {
                return manager.operation == .idle && serial == 2233 && model == .f135
            }
            return false
        })

        // Both archives exist separately; selected archive for connected serial 2233 is F135-2233
        #expect(manager.eepromArchives.count == 2)
        let selected = RollEnv.findEepromDir(eepromRoot: paths.eepromDir, connectedSerial: manager.connectedWarmSerial)
        #expect(selected?.lastPathComponent.hasPrefix("F135-2233-") == true)
        let other = RollEnv.findEepromDir(eepromRoot: paths.eepromDir, connectedSerial: 16402)
        #expect(other?.lastPathComponent == "F135plus-16402-20261201-000000")
    }

    @Test("Warm scanner with unknown serial never falls back to another unit's EEPROM archive or calibration cache")
    func warmScannerWithUnknownSerialRefusesFallbackArchive() async throws {
        final class CountingTransport: ScannerTransport, @unchecked Sendable {
            private let _openWarmCalls = Atomic<Int>(0)
            var openWarmCalls: Int { _openWarmCalls.load(ordering: .relaxed) }

            func listDevices() throws -> [DevInfo] {
                [DevInfo(vid: 0x0F05, pid: 0xF135, bus: "1", address: 2, devClass: 0, version: 0)]
            }
            func openWarm() throws -> ScannerLinkHandle {
                _openWarmCalls.wrappingAdd(1, ordering: .relaxed)
                throw ScanError.noDevice
            }
            func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws {}
            func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws {}
            func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? { nil }
        }

        let (root, paths) = try makeTempPaths(prefix: "pakon-warm-unknown-serial")
        defer { try? FileManager.default.removeItem(at: root) }

        // Seed a valid archive + calibration for another unit (16402)
        let archive16402 = paths.eepromDir.appendingPathComponent("F135plus-16402-20261201-000000")
        let fixture16402 = try TestFixtures.eepromDir("F135plus-16402")
        try FileManager.default.copyItem(at: fixture16402, to: archive16402)
        let eep16402 = try #require(SessionOps.loadEepromArchive(archive16402))
        let calRec = try SyntheticRawFactory.makeBase16CalRecord(eeprom: eep16402, film: .c41, ir: true)
        let calURL = try #require(CalCache.path(dir: archive16402, film: .c41, base: 16, ir: true))
        try CalCache.save(calRec, to: calURL)

        let transport = CountingTransport()
        let manager = ScannerManager(paths: paths, transport: transport)

        // When disconnected (offline), refreshCalibrationStatus still sees the cached archive
        manager.refreshCalibrationStatus(film: .c41, base: 16, ir: true)
        if case .cached = manager.calibrationStatus {
            // expected offline behavior
        } else {
            Issue.record("expected .cached when disconnected, got \(manager.calibrationStatus)")
        }

        // Now mark scanner as warm with serial == nil (e.g., before EEPROM read succeeds or after failure)
        manager.applyMockState(presence: .warm(bus: "1", address: 2, model: .f135, serial: nil, foreignFirmware: false))
        manager.refreshCalibrationStatus(film: .c41, base: 16, ir: true)
        #expect(manager.calibrationStatus == .unavailable)

        // startScan must refuse without opening the device
        manager.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false,
            outputURL: paths.defaultWorkDir.appendingPathComponent("refused.raw")
        )
        #expect(await waitUntil { manager.operation == .idle && manager.statusText.contains("Scanner serial unknown") })
        #expect(transport.openWarmCalls == 0)

        // calibrate must refuse without opening the device
        manager.calibrate(film: .c41, base: 16, ir: true)
        #expect(await waitUntil { manager.operation == .idle && manager.statusText.contains("Scanner serial unknown") })
        #expect(transport.openWarmCalls == 0)

        // ejectFilm must refuse without opening the device
        manager.ejectFilm()
        #expect(await waitUntil { manager.operation == .idle && manager.statusText.contains("Scanner serial unknown") })
        #expect(transport.openWarmCalls == 0)
    }

    // MARK: - Wave 1 Fault-Injection E2E Suite

    private func makeWarmF135PlusHarness(
        prefix: String,
        filmRawData: Data,
        leadWhiteChunks: Int = 4,
        trailWhiteChunks: Int = 8,
        ejectClearAfterPolls: Int = 4,
        paceChunkDelayMs: UInt32 = 0,
        paceChunkLimit: Int = 0
    ) async throws -> (
        root: URL,
        paths: AppPaths,
        transport: VirtualScannerTransport,
        audio: MockAudioCuePlayer,
        app: AppState,
        eeprom: Eeprom,
        archiveDir: URL
    ) {
        let (root, paths) = try makeTempPaths(prefix: prefix)
        let eepromFixture = try TestFixtures.eepromDir("F135plus-16402")
        let eepromSections = VirtualScannerConfig.loadEepromSections(from: eepromFixture)
        let eeprom = EepromLayout.decode(eepromSections.map { Optional($0.1) })
        let cfg = VirtualScannerConfig(
            model: .f135Plus,
            eepromSections: eepromSections,
            filmRawData: filmRawData,
            leadWhiteChunks: leadWhiteChunks,
            trailWhiteChunks: trailWhiteChunks,
            dxBlocks: [],
            ejectClearAfterPolls: ejectClearAfterPolls,
            paceChunkDelayMs: paceChunkDelayMs,
            paceChunkLimit: paceChunkLimit
        )
        let transport = VirtualScannerTransport(config: cfg, startCold: false)
        let audio = MockAudioCuePlayer()
        let app = AppState(paths: paths, configureSharedLogger: false, transport: transport, audioCuePlayer: audio)
        app.setWorkDir(paths.defaultWorkDir)
        app.settings.batchScanStayInScan = true
        app.settings.audioCuesEnabled = true
        app.saveSettings()

        app.scanner.refreshDevices(verbose: false)
        #expect(await waitUntil(timeout: 15.0) {
            if case .warm = app.scanner.presence {
                return app.scanner.operation == .idle && !app.scanner.eepromArchives.isEmpty
            }
            return false
        })

        let archiveDir = try #require(app.scanner.eepromArchives.first)
        let calRec = try SyntheticRawFactory.makeBase16CalRecord(eeprom: eeprom, film: .c41, ir: true)
        let calURL = try #require(CalCache.path(dir: archiveDir, film: .c41, base: 16, ir: true))
        try CalCache.save(calRec, to: calURL)
        app.scanner.refreshCalibrationStatus(film: .c41, base: 16, ir: true)

        return (root, paths, transport, audio, app, eeprom, archiveDir)
    }

    private nonisolated static func installMidScanUnplugHook(on transport: VirtualScannerTransport) {
        transport.setLinkFactory { cfg in
            let link = VirtualPakonLink(config: cfg)
            let chunkCount = AtomicFlag(false)
            link.setOnRecvImage { delivered, _ in
                if delivered >= 6 && !chunkCount.value {
                    chunkCount.value = true
                    transport.setDisconnected()
                    throw ScanError.noDevice
                }
                return nil
            }
            return link
        }
    }

    private nonisolated static func installDeadUsbHandleHook(
        on transport: VirtualScannerTransport,
        deadHandle: AtomicFlag
    ) {
        transport.setLinkFactory { cfg in
            let link = VirtualPakonLink(config: cfg)
            link.setOnRecvImage { _, _ in
                if deadHandle.value {
                    throw ScanError.usb("simulated dead handle")
                }
                return nil
            }
            return link
        }
    }

    private nonisolated static func makeLowTeardownFaults(lowAddr: UInt8) -> VirtualScannerFaults {
        VirtualScannerFaults(commandFaults: [
            VirtualCommandFault(error: ScanError.usb("LOW 0x92 teardown fault"), remaining: 1) { frame, _ in
                frame.rawType == PacketType.command.rawValue
                    && frame.addr == lowAddr
                    && frame.data.count >= 3
                    && frame.data[2] == 0x92
            }
        ])
    }

    private nonisolated static func installMidEjectUnplugHook(
        on transport: VirtualScannerTransport,
        lowAddr: UInt8
    ) {
        transport.setLinkFactory { cfg in
            let link = VirtualPakonLink(config: cfg)
            let polls = AtomicFlag(false)
            link.injectCommandFault(error: ScanError.noDevice, remaining: 1) { frame, _ in
                if frame.rawType == PacketType.read.rawValue
                    && frame.addr == lowAddr
                    && frame.data.count >= 3
                    && frame.data[2] == 0x93
                    && !polls.value
                {
                    polls.value = true
                    transport.setDisconnected()
                    return true
                }
                return false
            }
            return link
        }
    }

    @Test("Mid-scan unplug fails cleanly, suppresses completion cue, and marks scanner disconnected")
    func midScanUnplugTransitionsToDisconnected() async throws {
        let rawData = SyntheticRawFactory.makeBase16IRRaw(frames: 2)
        let h = try await makeWarmF135PlusHarness(prefix: "pakon-e2e-unplug", filmRawData: rawData)
        defer { try? FileManager.default.removeItem(at: h.root) }

        Self.installMidScanUnplugHook(on: h.transport)

        let dest = h.paths.defaultWorkDir.appendingPathComponent("unplug.raw")
        h.app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false,
            outputURL: dest
        ) { url in
            h.app.completeScan(url)
        }

        #expect(await waitUntil(timeout: 15.0) {
            h.app.scanner.operation == .idle && h.app.scanner.presence == .disconnected
        })
        #expect(!h.app.scanner.statusText.contains("Scan complete"))
        #expect(h.app.scanner.logs.contains { $0.contains("ERROR: no scanner") })
        #expect(!h.audio.played.contains("Glass"))
        #expect(h.app.lastCompletedScanURL == nil)
    }

    @Test("Strip-wait dead USB handle aborts fast instead of spinning")
    func stripWaitDeadUsbAbortsFast() async throws {
        let rawData = SyntheticRawFactory.makeBase16IRRaw(frames: 1)
        let h = try await makeWarmF135PlusHarness(
            prefix: "pakon-e2e-strip-dead-usb",
            filmRawData: rawData,
            leadWhiteChunks: 2,
            trailWhiteChunks: 30
        )
        defer { try? FileManager.default.removeItem(at: h.root) }

        let deadHandle = AtomicFlag(false)
        Self.installDeadUsbHandleHook(on: h.transport, deadHandle: deadHandle)

        let dest = h.paths.defaultWorkDir.appendingPathComponent("strip-dead-usb.raw")
        h.app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: true,
            outputURL: dest
        )

        #expect(await waitUntil(timeout: 10.0) {
            h.app.scanner.scanStripCount >= 1 && h.app.scanner.scanPhase == .waitingForFilm
        })
        let started = Date()
        deadHandle.value = true

        #expect(await waitUntil(timeout: 10.0) {
            h.app.scanner.operation == .idle
        })
        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed < 5.0)
        #expect(h.app.scanner.logs.contains { $0.contains("ERROR: USB: simulated dead handle") })
        #expect(!h.app.scanner.statusText.contains("Scan complete"))
        #expect(!h.audio.played.contains("Glass"))
    }

    @Test("Partial teardown failure still sends SCN 0xA2 motor stop and skips ejectTail")
    func partialTeardownFailureStopsMotorAndSkipsEjectTail() async throws {
        let rawData = SyntheticRawFactory.makeBase16IRRaw(frames: 1)
        let h = try await makeWarmF135PlusHarness(
            prefix: "pakon-e2e-teardown-fail",
            filmRawData: rawData,
            leadWhiteChunks: 2,
            trailWhiteChunks: 30
        )
        defer { try? FileManager.default.removeItem(at: h.root) }

        let lowAddr = BusAddress.picLPlus.rawValue
        let scnAddr = BusAddress.picMPlus.rawValue
        h.transport.setFaults(Self.makeLowTeardownFaults(lowAddr: lowAddr))

        let dest = h.paths.defaultWorkDir.appendingPathComponent("teardown-fail.raw")
        h.app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false,
            outputURL: dest
        )

        #expect(await waitUntil(timeout: 15.0) {
            h.app.scanner.operation == .idle
        })

        let link = try #require(h.transport.lastOpenedLink)
        let sent = link.sentFrames
        let motorStopSent = sent.contains { frame in
            frame.rawType == PacketType.command.rawValue
                && frame.addr == scnAddr
                && frame.data.count >= 3
                && frame.data[2] == 0xA2
        }
        #expect(motorStopSent)
        #expect(h.app.scanner.logs.contains { $0.contains("teardown (code-built): FAILED") })

        let ejectLo = UInt8(PakonConstants.panelEjecting & 0xFF)
        let ejectHi = UInt8((PakonConstants.panelEjecting >> 8) & 0xFF)
        let panelEjectSent = sent.contains { frame in
            frame.rawType == PacketType.write.rawValue
                && frame.addr == lowAddr
                && frame.data.contains(ejectLo)
                && frame.data.contains(ejectHi)
        }
        #expect(!panelEjectSent)
    }

    @Test("ejectFilm mid-eject unplug fails immediately and marks scanner disconnected")
    func ejectFilmMidEjectUnplugFailsImmediately() async throws {
        let h = try await makeWarmF135PlusHarness(
            prefix: "pakon-e2e-eject-unplug",
            filmRawData: Data(),
            ejectClearAfterPolls: 100
        )
        defer { try? FileManager.default.removeItem(at: h.root) }

        let lowAddr = BusAddress.picLPlus.rawValue
        Self.installMidEjectUnplugHook(on: h.transport, lowAddr: lowAddr)

        let started = Date()
        h.app.scanner.ejectFilm()
        #expect(await waitUntil(timeout: 10.0) {
            h.app.scanner.operation == .idle && h.app.scanner.presence == .disconnected
        })
        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed < 8.0)
        #expect(h.app.scanner.logs.contains { $0.contains("ERROR: no scanner") })
    }

    @Test("stopActiveOperation invokes stopImageStream immediately, runs motor stop, and terminates scan cleanly")
    func stopActiveOperationInvokesStopImageStream() async throws {
        let rawData = SyntheticRawFactory.makeBase16IRRaw(frames: 4)
        let h = try await makeWarmF135PlusHarness(
            prefix: "pakon-e2e-stop-stream",
            filmRawData: rawData,
            leadWhiteChunks: 2,
            trailWhiteChunks: 10,
            paceChunkDelayMs: 15,
            paceChunkLimit: 0
        )
        defer { try? FileManager.default.removeItem(at: h.root) }

        let dest = h.paths.defaultWorkDir.appendingPathComponent("stop-stream.raw")
        h.app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false,
            outputURL: dest
        )

        #expect(await waitUntil(timeout: 10.0) {
            (h.transport.lastOpenedLink?.deliveredImageChunks ?? 0) >= 2
        })
        let link = try #require(h.transport.lastOpenedLink)
        h.app.scanner.stopActiveOperation()
        #expect(link.stopImageStreamCallCount >= 1)

        #expect(await waitUntil(timeout: 15.0) {
            h.app.scanner.operation == .idle
        })
        #expect(h.app.scanner.activeScanURL == nil)
        let scnAddr = BusAddress.picMPlus.rawValue
        let motorStopSent = link.sentFrames.contains { frame in
            frame.rawType == PacketType.command.rawValue
                && frame.addr == scnAddr
                && frame.data.count >= 3
                && frame.data[2] == 0xA2
        }
        #expect(motorStopSent)
    }

    @Test("Runaway scan stops at maxBytes safety cap with motor stop teardown")
    func runawayScanStopsAtMaxBytesCap() async throws {
        let rawData = SyntheticRawFactory.makeBase16IRRaw(frames: 4)
        let cap: UInt64 = 128 * 1024
        #expect(UInt64(rawData.count) > cap * 2)

        let h = try await makeWarmF135PlusHarness(
            prefix: "pakon-e2e-maxbytes",
            filmRawData: rawData,
            leadWhiteChunks: 2,
            trailWhiteChunks: 4
        )
        defer { try? FileManager.default.removeItem(at: h.root) }

        let dest = h.paths.defaultWorkDir.appendingPathComponent("capped.raw")
        h.app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false,
            maxBytes: cap,
            outputURL: dest
        )

        #expect(await waitUntil(timeout: 15.0) {
            h.app.scanner.operation == .idle
        })
        let attrs = try FileManager.default.attributesOfItem(atPath: dest.path)
        let written = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        #expect(written >= cap)
        #expect(written < UInt64(rawData.count))
        #expect(h.app.scanner.logs.contains { $0.contains("hit safety cap") })
        let link = try #require(h.transport.lastOpenedLink)
        let scnAddr = BusAddress.picMPlus.rawValue
        let motorStopSent = link.sentFrames.contains { frame in
            frame.rawType == PacketType.command.rawValue
                && frame.addr == scnAddr
                && frame.data.count >= 3
                && frame.data[2] == 0xA2
        }
        #expect(motorStopSent)
    }

    @Test("Default scan saves raw + sidecar inside numbered/named roll folders and resets custom roll name")
    func defaultScanCreatesRollFoldersAndResetsCustomName() async throws {
        let rawData = SyntheticRawFactory.makeBase16IRRaw(frames: 2)
        let h = try await makeWarmF135PlusHarness(
            prefix: "pakon-e2e-rollfolder",
            filmRawData: rawData,
            leadWhiteChunks: 2,
            trailWhiteChunks: 4
        )
        defer { try? FileManager.default.removeItem(at: h.root) }

        // 1. Invalid roll name is rejected upfront without opening USB or creating any directory
        let linkBeforeInvalid = h.transport.lastOpenedLink
        h.app.scanner.scanRollName = "bad/roll"
        h.app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false
        )
        #expect(h.app.scanner.operation == .idle)
        #expect(h.app.scanner.statusText.contains("Scan failed"))
        #expect(h.transport.lastOpenedLink === linkBeforeInvalid)
        let entriesAfterInvalid = (try? FileManager.default.contentsOfDirectory(atPath: h.paths.defaultWorkDir.path)) ?? []
        #expect(entriesAfterInvalid.isEmpty)

        // 2. Auto sequential roll -> workDir/000001/scan-c41-base16-*.raw
        h.app.scanner.scanRollName = ""
        h.app.lastCompletedScanURL = nil
        h.app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false
        ) { url in
            h.app.completeScan(url)
        }
        #expect(await waitUntil(timeout: 20.0) {
            h.app.scanner.operation == .idle && h.app.lastCompletedScanURL != nil
        })
        let firstURL = try #require(h.app.lastCompletedScanURL)
        #expect(firstURL.deletingLastPathComponent().lastPathComponent == "000001")
        #expect(firstURL.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == h.paths.defaultWorkDir.standardizedFileURL)
        #expect(firstURL.lastPathComponent.hasPrefix("scan-c41-base16-"))
        #expect(FileManager.default.fileExists(atPath: firstURL.path))
        #expect(FileManager.default.fileExists(atPath: Sidecar.path(for: firstURL).path))

        // Home discovers nested roll with folder name "000001" and Export defaults to "000001"
        h.app.refreshWorkDirListings()
        #expect(h.app.recentRaws.contains { $0.url.standardizedFileURL == firstURL.standardizedFileURL && $0.name == "000001" })
        #expect(h.app.rollDisplayName(for: firstURL) == "000001")
        #expect(RollManager.defaultOrderSlug(for: firstURL, isPlanar: false, workDir: h.paths.defaultWorkDir) == "000001")

        // 3. Custom roll name -> workDir/portra-tokyo/scan-c41-base16-*.raw, then clears scanRollName
        h.app.scanner.scanRollName = "portra-tokyo"
        h.app.lastCompletedScanURL = nil
        h.app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false
        ) { url in
            h.app.completeScan(url)
        }
        #expect(await waitUntil(timeout: 20.0) {
            h.app.scanner.operation == .idle && h.app.lastCompletedScanURL != nil
        })
        let namedURL = try #require(h.app.lastCompletedScanURL)
        #expect(namedURL.deletingLastPathComponent().lastPathComponent == "portra-tokyo")
        #expect(h.app.scanner.scanRollName.isEmpty)

        // 4. Next auto scan after custom roll advances to 000002
        let nextPreview = h.app.scanner.previewNextScanDestination(workDir: h.paths.defaultWorkDir, film: .c41)
        #expect(nextPreview.nextSequentialNumber == "000002")
        #expect(nextPreview.folderName == "000002")
    }

    @Test("Stopping before film arrives removes open-gate lead raw, sidecar, and empty roll folder while preserving scanRollName")
    func stoppedBeforeFilmCleansUpZeroByteRollFolder() async throws {
        // Film data is empty; wait for >= 2 open-gate lead white chunks so lead.flush writes non-zero bytes
        // before ScanError.proto("no film seen") is thrown, verifying cleanup still removes the orphan roll folder.
        let h = try await makeWarmF135PlusHarness(
            prefix: "pakon-e2e-nofilm-cleanup",
            filmRawData: Data(),
            leadWhiteChunks: 100,
            trailWhiteChunks: 0,
            paceChunkDelayMs: 25,
            paceChunkLimit: 0
        )
        defer { try? FileManager.default.removeItem(at: h.root) }

        h.app.scanner.scanRollName = "aborted-roll"
        h.app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false
        )

        #expect(await waitUntil(timeout: 10.0) {
            h.app.scanner.scanPhase == .waitingForFilm
                && (h.transport.lastOpenedLink?.deliveredImageChunks ?? 0) >= 2
        })
        h.app.scanner.stopActiveOperation()

        #expect(await waitUntil(timeout: 15.0) {
            h.app.scanner.operation == .idle
        })

        // Custom roll name is preserved on failure and no orphan folder or lead-only raw remains
        #expect(h.app.scanner.scanRollName == "aborted-roll")
        let abortedFolder = h.paths.defaultWorkDir.appendingPathComponent("aborted-roll")
        #expect(!FileManager.default.fileExists(atPath: abortedFolder.path))
    }

    @Test("Stopping mid-scan after film bytes are written preserves partial raw and roll folder")
    func stoppedMidScanPreservesPartialRollFolder() async throws {
        let rawData = SyntheticRawFactory.makeBase16IRRaw(frames: 4)
        let h = try await makeWarmF135PlusHarness(
            prefix: "pakon-e2e-partial-preserve",
            filmRawData: rawData,
            leadWhiteChunks: 2,
            trailWhiteChunks: 10,
            paceChunkDelayMs: 15,
            paceChunkLimit: 0
        )
        defer { try? FileManager.default.removeItem(at: h.root) }

        h.app.scanner.scanRollName = "partial-roll"
        h.app.scanner.startScan(
            film: .c41,
            base: 16,
            ir: true,
            strips: false
        )

        #expect(await waitUntil(timeout: 15.0) {
            h.app.scanner.scanBytesWritten > 0
        })
        let partialURL = try #require(h.app.scanner.activeScanURL)
        h.app.scanner.stopActiveOperation()

        #expect(await waitUntil(timeout: 15.0) {
            h.app.scanner.operation == .idle
        })

        let attrs = try FileManager.default.attributesOfItem(atPath: partialURL.path)
        let written = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        #expect(written > 0)
        #expect(FileManager.default.fileExists(atPath: partialURL.deletingLastPathComponent().path))
    }

    @Test("Warm autoCheck sets Ready on timeout re-open and preserves foreignFirmware across EEPROM outcomes")
    func autoCheckWarmStatusAndForeignFirmwareTransitions() async throws {
        final class WarmProbeLink: PakonLink {
            let rom: [UInt8]?
            let foreignFirmware: Bool
            let timeoutOpenSteps: Bool
            var lastAddr: UInt8 = 0
            var selected = false

            init(sections: [(String, [UInt8])]?, foreignFirmware: Bool, timeoutOpenSteps: Bool) {
                if let sections {
                    var buf = [UInt8](repeating: 0xFF, count: 0xC00)
                    for (idx, item) in sections.enumerated() {
                        let off = Int(EEPROMReader.sections[idx].1)
                        buf.replaceSubrange(off..<(off + item.1.count), with: item.1)
                    }
                    self.rom = buf
                } else {
                    self.rom = nil
                }
                self.foreignFirmware = foreignFirmware
                self.timeoutOpenSteps = timeoutOpenSteps
            }

            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int {
                lastAddr = wire.count >= 3 ? wire[2] : 0
                return wire.count
            }

            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data {
                if foreignFirmware {
                    throw ScanError.timeout
                }
                switch lastAddr {
                case BusAddress.host.rawValue:
                    if timeoutOpenSteps { throw ScanError.timeout }
                    return Data([0x07, 0x02, 0x10, 0x00])
                case BusAddress.picMPlus.rawValue:
                    return Data([0x07, 0x02, BusAddress.picMPlus.rawValue, 0x00])
                case BusAddress.bootPicMPlus.rawValue, BusAddress.picM.rawValue:
                    return Data([0x07, 0x02, lastAddr, 0x01])
                default:
                    throw ScanError.timeout
                }
            }

            func recvImage(into buffer: UnsafeMutableRawBufferPointer, timeoutMs: UInt32) throws -> Int { 0 }

            func control(_ x: ControlXfer, timeoutMs: UInt32) throws -> Data {
                guard let rom else { throw ScanError.timeout }
                if x.requestType == 0x40 && x.request == 0xA4 {
                    selected = true
                    return Data()
                }
                if x.requestType == 0xC0 && x.request == 0xA9 {
                    selected = false
                    let a = Int(x.value)
                    let len = Int(x.length)
                    return Data(rom[a..<(a + len)])
                }
                return Data()
            }
        }

        final class WarmProbeHandle: ScannerLinkHandle, @unchecked Sendable {
            let link: PakonLink
            init(link: PakonLink) { self.link = link }
            func close() {}
        }

        final class WarmProbeTransport: ScannerTransport, @unchecked Sendable {
            let link: PakonLink
            init(link: PakonLink) { self.link = link }
            func listDevices() throws -> [DevInfo] {
                [DevInfo(vid: PakonUSBIDs.vid, pid: PakonUSBIDs.warmPid, bus: "0x01100000", address: 1, devClass: 0, version: 0)]
            }
            func openWarm() throws -> ScannerLinkHandle { WarmProbeHandle(link: link) }
            func loadFirmwareHexFiles(stage1URL: URL, mainURL: URL, log: @escaping (String) -> Void) throws {}
            func loadFirmwarePakfwFile(_ url: URL, log: @escaping (String) -> Void) throws {}
            func startHotplugMonitor(onEvent: @escaping @Sendable () -> Void) -> AnyObject? { nil }
        }

        let sections = VirtualScannerConfig.loadEepromSections(from: try TestFixtures.eepromDir("F135plus-16402"))

        // 1. Warm re-open with pre-archived EEPROM and open/open-2 timeouts -> Ready, not foreign
        let (root1, paths1) = try makeTempPaths(prefix: "pakon-autocheck-cached")
        defer { try? FileManager.default.removeItem(at: root1) }
        try FileManager.default.copyItem(
            at: try TestFixtures.eepromDir("F135plus-16402"),
            to: paths1.eepromDir.appendingPathComponent("F135plus-16402-20261201-000000")
        )
        let m1 = ScannerManager(
            paths: paths1,
            transport: WarmProbeTransport(link: WarmProbeLink(sections: sections, foreignFirmware: false, timeoutOpenSteps: true))
        )
        m1.refreshDevices(verbose: true)
        #expect(await waitUntil { m1.operation == .idle && m1.logs.contains { $0.contains("open handshake: reached Idle") } })
        #expect(m1.statusText == "Ready")
        if case .warm(_, _, let model, let serial, let foreign) = m1.presence {
            #expect(model == .f135Plus)
            #expect(serial == 16402)
            #expect(!foreign)
        } else {
            Issue.record("Expected warm presence, got \(m1.presence)")
        }

        // 2. First-time warm connect (newly archived EEPROM) -> Ready, archive written
        let (root2, paths2) = try makeTempPaths(prefix: "pakon-autocheck-first")
        defer { try? FileManager.default.removeItem(at: root2) }
        let m2 = ScannerManager(
            paths: paths2,
            transport: WarmProbeTransport(link: WarmProbeLink(sections: sections, foreignFirmware: false, timeoutOpenSteps: true))
        )
        m2.refreshDevices(verbose: true)
        #expect(await waitUntil { m2.operation == .idle && m2.eepromArchives.count == 1 })
        #expect(m2.statusText == "Ready")
        #expect(m2.logs.contains { $0.contains("Archived EEPROM to") })

        // 3. Foreign firmware whose EEPROM reads fail -> preserves foreignFirmware == true and warning status
        let (root3, paths3) = try makeTempPaths(prefix: "pakon-autocheck-foreign-noeeprom")
        defer { try? FileManager.default.removeItem(at: root3) }
        let m3 = ScannerManager(
            paths: paths3,
            transport: WarmProbeTransport(link: WarmProbeLink(sections: nil, foreignFirmware: true, timeoutOpenSteps: true))
        )
        m3.refreshDevices(verbose: true)
        #expect(await waitUntil { m3.operation == .idle && m3.logs.contains { $0.contains("archive not written") } })
        #expect(m3.statusText == "Unexpected firmware — reload firmware")
        if case .warm(_, _, let model, let serial, let foreign) = m3.presence {
            #expect(model == nil)
            #expect(serial == nil)
            #expect(foreign)
        } else {
            Issue.record("Expected warm foreign presence, got \(m3.presence)")
        }

        // 4. First-time warm connect with foreign firmware + readable EEPROM -> preserves foreignFirmware and warning status
        let (root4, paths4) = try makeTempPaths(prefix: "pakon-autocheck-foreign-archive")
        defer { try? FileManager.default.removeItem(at: root4) }
        let m4 = ScannerManager(
            paths: paths4,
            transport: WarmProbeTransport(link: WarmProbeLink(sections: sections, foreignFirmware: true, timeoutOpenSteps: true))
        )
        m4.refreshDevices(verbose: true)
        #expect(await waitUntil { m4.operation == .idle && m4.eepromArchives.count == 1 })
        #expect(m4.statusText == "Unexpected firmware — reload firmware")
        if case .warm(_, _, let model, let serial, let foreign) = m4.presence {
            #expect(model == .f135Plus)
            #expect(serial == 16402)
            #expect(foreign)
        } else {
            Issue.record("Expected warm foreign presence with serial, got \(m4.presence)")
        }
    }
}
