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

    @Test("Partial copy 2 or truncated copy 4 EEPROM read does not crash and writes no archive")
    func partialAndTruncatedEepromReadsDoNotArchive() async throws {
        final class FaultyEepromLink: PakonLink {
            let rom: [UInt8]
            var selected = false
            let failAt: UInt16?
            let shortAt: UInt16?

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

            func sendCmd(_ wire: Data, timeoutMs: UInt32) throws -> Int { wire.count }
            func recvCmd(maxLength: Int, timeoutMs: UInt32) throws -> Data { Data() }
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

        // Case 1: fail on copy 2 (sectionA_backup + 8)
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

        // Case 2: short/truncated copy 4 (sectionB_backup + 8)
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
            let lock = NSLock()
            private var _openWarmCalls = 0
            var openWarmCalls: Int {
                lock.lock()
                defer { lock.unlock() }
                return _openWarmCalls
            }

            func listDevices() throws -> [DevInfo] {
                [DevInfo(vid: 0x0F05, pid: 0xF135, bus: "1", address: 2, devClass: 0, version: 0)]
            }
            func openWarm() throws -> ScannerLinkHandle {
                lock.lock()
                _openWarmCalls += 1
                lock.unlock()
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
}
