import Foundation
import Testing
@testable import PakonCore
import PakonUI
import PakonImage
import PakonProto
import PakonScan

@Suite("PakonApp & Core Tests")
struct AppTests {
    private func makeTempPaths() throws -> (root: URL, paths: AppPaths) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-app-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp_web"),
            resourceRoot: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        )
        paths.ensureDirectories()
        return (root, paths)
    }

    @Test("OrderManager validates custom names, sequential numbering, and collision suffixes")
    func orderManagerValidationAndResolution() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let workDir = paths.defaultWorkDir

        let firstSeq = try OrderManager.resolveOrderDirectory(in: workDir, requestedName: nil)
        #expect(firstSeq.lastPathComponent == "000001")
        try FileManager.default.createDirectory(at: firstSeq, withIntermediateDirectories: true)

        let secondSeq = try OrderManager.resolveOrderDirectory(in: workDir, requestedName: "   ")
        #expect(secondSeq.lastPathComponent == "000002")

        let custom = try OrderManager.resolveOrderDirectory(in: workDir, requestedName: "Portra 400_Roll-1")
        #expect(custom.lastPathComponent == "Portra 400_Roll-1")
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)

        let dup = try OrderManager.resolveOrderDirectory(in: workDir, requestedName: "Portra 400_Roll-1")
        #expect(dup.lastPathComponent == "Portra 400_Roll-1-2")
        try FileManager.default.createDirectory(at: dup, withIntermediateDirectories: true)

        let dup2 = try OrderManager.resolveOrderDirectory(in: workDir, requestedName: "Portra 400_Roll-1")
        #expect(dup2.lastPathComponent == "Portra 400_Roll-1-3")

        #expect(throws: OrderError.self) {
            _ = try OrderManager.validateCustomName("CON")
        }
        #expect(throws: OrderError.self) {
            _ = try OrderManager.validateCustomName(".hidden")
        }
        #expect(throws: OrderError.self) {
            _ = try OrderManager.validateCustomName("bad/name")
        }
    }

    @Test("OrderManager cleans stale frame files while keeping unrelated files")
    func cleanupStaleFrames() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let outDir = paths.defaultWorkDir.appendingPathComponent("000001")
        let jpegDir = outDir.appendingPathComponent("jpeg")
        try FileManager.default.createDirectory(at: jpegDir, withIntermediateDirectories: true)
        let staleFrame = jpegDir.appendingPathComponent("frame_01.jpg")
        let noteFile = jpegDir.appendingPathComponent("notes.txt")
        let sheetFile = outDir.appendingPathComponent("contact_sheet.jpg")
        try Data("a".utf8).write(to: staleFrame)
        try Data("keep".utf8).write(to: noteFile)
        try Data("cs".utf8).write(to: sheetFile)

        OrderManager.cleanupStaleFrames(in: outDir)
        #expect(!FileManager.default.fileExists(atPath: staleFrame.path))
        #expect(!FileManager.default.fileExists(atPath: sheetFile.path))
        #expect(FileManager.default.fileExists(atPath: noteFile.path))
    }

    @Test("SettingsStore persists settings and firmware history")
    func settingsAndFirmwarePersistence() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(paths: paths)

        var s = store.loadSettings()
        #expect(s.lastBase == 16)
        #expect(s.effectiveBase == 16)
        #expect(s.resolvedExportDir == s.resolvedWorkDir)
        #expect(!s.hasCustomExportDir)
        s.lastFilm = "bw"
        s.lastFormat = "half"
        s.lastEngine = "psi24"
        s.colourLock = true
        let customExport = root.appendingPathComponent("exports")
        s.exportDir = customExport.path
        try store.saveSettings(s)

        let reloaded = store.loadSettings()
        #expect(reloaded.filmKind == .bw)
        #expect(reloaded.frameFormat == .half)
        #expect(reloaded.colorEngine == .psi24)
        #expect(reloaded.colourLock == true)
        #expect(reloaded.lastBase == 16)
        #expect(reloaded.effectiveBase == 16)
        #expect(reloaded.hasCustomExportDir)
        #expect(reloaded.resolvedExportDir.standardizedFileURL == customExport.standardizedFileURL)

        // Legacy settings.json with lastBase: 8 decodes cleanly and normalizes to Base 16
        var legacy = reloaded
        legacy.lastBase = 8
        try store.saveSettings(legacy)
        let upgraded = store.loadSettings()
        #expect(upgraded.lastBase == 16)
        #expect(upgraded.effectiveBase == 16)

        try store.appendFirmwareLoad(FirmwareLoadRecord(scannerModel: "F-135+", serial: 12345, source: "Pakon_F135_64.hex", kind: "hex", sha256: "deadbeef"))
        let hist = store.loadFirmwareHistory()
        #expect(hist.count == 1)
        #expect(hist[0].kind == "hex")
        #expect(hist[0].serial == 12345)
    }

    @Test("AppPaths clearTempDir preserves .npy caches on partial clear and removes all on full clear")
    func clearTempDirBehavior() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let ribbon = paths.tempDir.appendingPathComponent("ribbon.npy")
        let junk = paths.tempDir.appendingPathComponent("preview_small_0.jpg")
        try Data("r".utf8).write(to: ribbon)
        try Data("j".utf8).write(to: junk)

        AppPaths.clearTempDir(paths.tempDir, full: false)
        #expect(FileManager.default.fileExists(atPath: ribbon.path))
        #expect(!FileManager.default.fileExists(atPath: junk.path))

        AppPaths.clearTempDir(paths.tempDir, full: true)
        #expect(!FileManager.default.fileExists(atPath: ribbon.path))
    }

    @MainActor
    @Test("RollManager handles multi-selection, batch edits, and reset")
    func rollManagerSelectionAndBatchEdits() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 1000, c1: 2000),
            FrameBox(r0: 1100, c0: 0, r1: 2100, c1: 2000),
            FrameBox(r0: 2200, c0: 0, r1: 3200, c1: 2000),
        ]
        app.roll.resetEditsToBoxCount()
        #expect(app.roll.frameEdits.count == 3)

        app.roll.selectFrame(index: 0, shift: false, command: false)
        app.roll.selectFrame(index: 2, shift: true, command: false)
        #expect(app.roll.selectedFrameIndices == Set([0, 1, 2]))

        app.roll.applyEditToSelection { edit in
            edit.adjust.red = 75
            edit.orient.rotate = 90
        }
        #expect(app.roll.frameEdits.allSatisfy { $0.adjust.red == 75 && $0.orient.rotate == 90 })

        app.roll.selectFrame(index: 1, shift: false, command: false)
        app.roll.resetSelectedEdits()
        #expect(app.roll.frameEdits[0].adjust.red == 75)
        #expect(app.roll.frameEdits[1].adjust.red == 0)
        #expect(app.roll.frameEdits[1].orient.rotate == 0)
    }

    @Test("AppLogger writes timestamped lines safely across threads, filters by level, and clears cleanly")
    func appLoggerFormattingFilteringAndConcurrency() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let logger = AppLogger()
        logger.configure(logFileURL: paths.logFileURL, level: .info)

        logger.debug("hidden-debug-line", category: "usb")
        logger.info("visible-info-line", category: "usb")
        logger.warn("visible-warn-line", category: "scan")

        let g = DispatchGroup()
        for i in 0..<24 {
            g.enter()
            DispatchQueue.global().async {
                logger.error("concurrent-\(i)", category: "worker")
                g.leave()
            }
        }
        g.wait()
        logger.flush()

        let text = try String(contentsOf: paths.logFileURL, encoding: .utf8)
        let tail = logger.readFileTail()
        #expect(tail == text)
        #expect(!text.contains("hidden-debug-line"))
        #expect(text.contains("[INFO] [usb] visible-info-line"))
        #expect(text.contains("[WARN] [scan] visible-warn-line"))
        for i in 0..<24 {
            #expect(text.contains("[ERROR] [worker] concurrent-\(i)"))
        }
        #expect(logger.recentLines().count == 26)

        logger.clearLogFile()
        let cleared = try String(contentsOf: paths.logFileURL, encoding: .utf8)
        #expect(cleared.isEmpty)
        #expect(logger.recentLines().isEmpty)
    }

    @MainActor
    @Test("RollEnv finds standard EEPROM archives and clearCalCache removes calibration bins inside them")
    func eepromArchiveDiscoveryAndCalCacheClearing() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let archiveDir = paths.eepromDir.appendingPathComponent("F135plus-999-20261217")
        try FileManager.default.createDirectory(at: archiveDir, withIntermediateDirectories: true)
        let primaryFile = archiveDir.appendingPathComponent(EEPROMReader.filename(for: "sectionA_primary"))
        try Data([1, 2, 3, 4]).write(to: primaryFile)

        let calFile = archiveDir.appendingPathComponent("calibration-c41-base8.bin")
        try Data(repeating: 0xAB, count: 512).write(to: calFile)

        let found = RollEnv.archives(in: paths.eepromDir)
        #expect(found.map(\.lastPathComponent) == ["F135plus-999-20261217"])

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.refreshWorkDirListings()
        #expect(app.calCacheBytes >= 512)

        app.clearCalCache()
        #expect(!FileManager.default.fileExists(atPath: calFile.path))
        #expect(FileManager.default.fileExists(atPath: primaryFile.path))
        #expect(app.calCacheBytes == 0)
    }

    @MainActor
    @Test("RollManager preview signature reflects boxes, film, engine, and border changes")
    func rollManagerPreviewSignatureInvalidation() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.boxes = [FrameBox(r0: 10, c0: 0, r1: 1010, c1: 2000)]

        let s0 = app.roll.currentPreviewSignature()
        app.roll.engine = .psi24
        let s1 = app.roll.currentPreviewSignature()
        app.roll.boxes[0].r0 = 25
        let s2 = app.roll.currentPreviewSignature()
        app.roll.rawBorders.toggle()
        let s3 = app.roll.currentPreviewSignature()

        #expect(s0 != s1)
        #expect(s1 != s2)
        #expect(s2 != s3)
    }

    @Test("LiveStrip circular history buffer pushes rows and renders negative strip cleanly")
    func liveStripCircularBufferAndRender() throws {
        let rowSamples = 600 // width=200, 3 channels (no IR)
        let strip = LiveStrip(config: LiveConfig(rowSamples: rowSamples, irLane: false, isNegative: true, grey: false))
        let numRows = 48
        var raw = Data(count: numRows * rowSamples * 2)
        raw.withUnsafeMutableBytes { buf in
            for r in 0..<numRows {
                for s in 0..<rowSamples {
                    let val = UInt16(12000 + ((r * 31 + s * 17) % 30000))
                    buf.storeBytes(of: val.littleEndian, toByteOffset: (r * rowSamples + s) * 2, as: UInt16.self)
                }
            }
        }
        strip.push(raw)
        #expect(strip.seq >= 4)
        let snap = try #require(strip.renderCGImage())
        #expect(snap.seq == strip.seq)
        #expect(snap.image.width >= 4 && snap.image.height > 0)
    }

    @Test("FrameEdit defaults to Low sharpness (67) and preserves it in cleaned crops")
    @MainActor
    func frameEditDefaultSharpnessIsLow() throws {
        let edit = FrameEdit()
        #expect(edit.adjust.sharpness == 67)
        #expect(edit.adjust.cleaned?.sharpness == 67)
        #expect(edit.adjust.cleaned?.sharpAmount == 0.67)

        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 1000, c1: 2000)]
        app.roll.resetEditsToBoxCount()
        let crops = app.roll.makeFrameCrops(forAll: true)
        #expect(crops.count == 1)
        #expect(crops[0].adj?.sharpness == 67)
    }

    @Test("Command-deselect updates primarySelectedFrameIndex")
    @MainActor
    func commandDeselectUpdatesPrimarySelectedFrameIndex() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 1000, c1: 2000),
            FrameBox(r0: 1100, c0: 0, r1: 2100, c1: 2000),
            FrameBox(r0: 2200, c0: 0, r1: 3200, c1: 2000),
        ]
        app.roll.resetEditsToBoxCount()

        app.roll.selectFrame(index: 0, shift: false, command: false)
        app.roll.selectFrame(index: 2, shift: false, command: true)
        #expect(app.roll.selectedFrameIndices == Set([0, 2]))
        #expect(app.roll.primarySelectedFrameIndex == 2)

        app.roll.selectFrame(index: 2, shift: false, command: true)
        #expect(app.roll.selectedFrameIndices == Set([0]))
        #expect(app.roll.primarySelectedFrameIndex == 0)

        app.roll.selectFrame(index: 0, shift: false, command: true)
        #expect(app.roll.selectedFrameIndices.isEmpty)
        #expect(app.roll.primarySelectedFrameIndex == nil)
    }

    @Test("addDefaultBox and deleteSelectedBox preserve other frames' edits")
    @MainActor
    func addAndDeleteBoxPreserveOtherEdits() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        let dummyMeta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: false,
            rows: 10000,
            cols: 2000,
            previewRows: 2500,
            previewCols: 500,
            dmin: [1.0, 1.0, 1.0],
            strips: [],
            boxes: [[0, 0, 1500, 2000], [1600, 0, 3100, 2000]],
            oem: false,
            baseK: 1,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        app.roll.applyMockState(
            openedURL: nil,
            meta: dummyMeta,
            previewStripImage: nil,
            boxes: [
                FrameBox(r0: 0, c0: 0, r1: 1500, c1: 2000),
                FrameBox(r0: 1600, c0: 0, r1: 3100, c1: 2000),
            ],
            frameEdits: [FrameEdit(), FrameEdit()],
            adjustImages: [:]
        )

        app.roll.selectFrame(index: 0, shift: false, command: false)
        app.roll.applyEditToSelection { $0.adjust.red = 42 }
        app.roll.selectFrame(index: 1, shift: false, command: false)
        app.roll.applyEditToSelection { $0.adjust.blue = -33 }

        app.roll.addDefaultBox()
        #expect(app.roll.boxes.count == 3)
        #expect(app.roll.frameEdits.count == 3)
        #expect(app.roll.frameEdits[0].adjust.red == 42)
        #expect(app.roll.frameEdits[1].adjust.blue == -33)
        #expect(app.roll.frameEdits[2].adjust.red == 0)
        #expect(app.roll.frameEdits[2].adjust.blue == 0)

        // Delete middle box (index 1); frame 0 and former frame 2 edits remain intact
        app.roll.selectedBoxID = app.roll.boxes[1].id
        app.roll.selectFrame(index: 1, shift: false, command: false)
        app.roll.deleteSelectedBox()
        #expect(app.roll.boxes.count == 2)
        #expect(app.roll.frameEdits.count == 2)
        #expect(app.roll.frameEdits[0].adjust.red == 42)
        #expect(app.roll.frameEdits[1].adjust.blue == 0)

        // Delete remaining boxes -> clears selection
        app.roll.selectedBoxID = app.roll.boxes[0].id
        app.roll.deleteSelectedBox()
        app.roll.selectedBoxID = app.roll.boxes[0].id
        app.roll.deleteSelectedBox()
        #expect(app.roll.boxes.isEmpty)
        #expect(app.roll.selectedBoxID == nil)
        #expect(app.roll.selectedFrameIndices.isEmpty)
        #expect(app.roll.primarySelectedFrameIndex == nil)
    }

    @Test("AppSettings decodes partial JSON resiliently and expands tilde paths")
    func appSettingsResilientPartialDecodingAndTildeExpansion() throws {
        let partial = Data(#"{"lastFilm":"bw","exportDir":"  ~/PakonExports  "}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: partial)
        #expect(decoded.filmKind == .bw)
        #expect(decoded.frameFormat == .full)
        #expect(decoded.colorEngine == .psi3)
        #expect(decoded.lastBase == 16)
        #expect(decoded.lastIce == true)
        #expect(decoded.rawBorders == false)
        #expect(decoded.colourLock == false)
        #expect(decoded.exportFormatSet == Set([.jpeg, .contact]))
        #expect(decoded.resolvedExportDir.path == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("PakonExports").path)
        #expect(decoded.resolvedWorkDir.path == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("pakon").path)
    }

    @Test("ScannerManager.beginTeardownWait returns nil when idle")
    @MainActor
    func scannerManagerBeginTeardownWaitIdle() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(paths: paths)
        let scanner = ScannerManager(paths: paths, settingsStore: store)
        #expect(scanner.beginTeardownWait() == nil)
        scanner.waitForTeardownOnQuit(timeoutSeconds: 0.1)
    }

    @Test("AdjustShortcut applies colour, density, and orientation keys with clamping")
    func adjustShortcutKeyMappingAndClamping() {
        var edit = FrameEdit()
        #expect(AdjustShortcut.applyKey("q", to: &edit))
        #expect(edit.adjust.red == 25)
        #expect(AdjustShortcut.applyKey("a", to: &edit))
        #expect(edit.adjust.red == 0)
        #expect(AdjustShortcut.applyKey("w", to: &edit))
        #expect(edit.adjust.green == 25)
        #expect(AdjustShortcut.applyKey("s", to: &edit))
        #expect(edit.adjust.green == 0)
        #expect(AdjustShortcut.applyKey("e", to: &edit))
        #expect(edit.adjust.blue == 25)
        #expect(AdjustShortcut.applyKey("d", to: &edit))
        #expect(edit.adjust.blue == 0)
        #expect(AdjustShortcut.applyKey("r", to: &edit))
        #expect(edit.adjust.brightness == 25)
        #expect(AdjustShortcut.applyKey("f", to: &edit))
        #expect(edit.adjust.brightness == 0)
        #expect(AdjustShortcut.applyKey("t", to: &edit))
        #expect(edit.adjust.contrast == 25)
        #expect(AdjustShortcut.applyKey("g", to: &edit))
        #expect(edit.adjust.contrast == 0)
        #expect(AdjustShortcut.applyKey("y", to: &edit))
        #expect(edit.adjust.saturation == 1)
        #expect(AdjustShortcut.applyKey("h", to: &edit))
        #expect(edit.adjust.saturation == 0)

        #expect(AdjustShortcut.applyKey("[", to: &edit))
        #expect(edit.orient.rotate == 270)
        #expect(AdjustShortcut.applyKey("]", to: &edit))
        #expect(edit.orient.rotate == 0)
        #expect(AdjustShortcut.applyKey("m", to: &edit))
        #expect(edit.orient.flipH == true)
        #expect(AdjustShortcut.applyKey("v", to: &edit))
        #expect(edit.orient.flipV == true)

        // Clamping & unknown keys
        edit.adjust.red = 500
        #expect(AdjustShortcut.applyKey("Q", to: &edit))
        #expect(edit.adjust.red == 500)
        edit.adjust.saturation = -5
        #expect(AdjustShortcut.applyKey("H", to: &edit))
        #expect(edit.adjust.saturation == -5)
        #expect(!AdjustShortcut.applyKey("z", to: &edit))
    }

    @Test("LiveStrip anchors to row marker after unaligned white leader chunks without wrapping into IR lane")
    func liveStripAnchorsAfterUnalignedWhiteLeader() throws {
        let rowSamples = 8000 // Base 16 + IR (width = 2000)
        let width = 2000
        let strip = LiveStrip.auto(isNegative: false, grey: false)

        // Push 6 × 20 KiB open-gate white (0xF000) leader chunks — 122,880 B is not a multiple of 16,000 B!
        let whiteChunk = [UInt16](repeating: 0xF000, count: 10240).withUnsafeBytes { Data($0) }
        for _ in 0..<6 {
            strip.push(whiteChunk)
        }

        // Now push 120 Base-16+IR film rows with marker at sample 0 (shifted by leader remainder)
        // Bright red/green/blue gradient at top (x=0..999) and dark at bottom (x=1000..1999), IR = 0 (would appear black if wrapped).
        let numRows = 120
        var film = [UInt16](repeating: 0, count: numRows * rowSamples)
        for r in 0..<numRows {
            let base = r * rowSamples
            for x in 0..<width {
                let isTop = x < width / 2
                let rv: UInt16 = isTop ? 52000 : 16000
                let gv: UInt16 = isTop ? 40000 : 14000
                let bv: UInt16 = isTop ? 28000 : 12000
                film[base + 3 * x] = (x == 0) ? (rv | 1) : (rv & ~1)
                film[base + 3 * x + 1] = gv & ~1
                film[base + 3 * x + 2] = bv & ~1
                film[base + 3 * width + x] = 0
            }
        }
        let filmData = film.withUnsafeBytes { Data($0) }
        let chunkBytes = 20480
        var pos = 0
        while pos < filmData.count {
            let end = min(pos + chunkBytes, filmData.count)
            strip.push(filmData.subdata(in: pos..<end))
            pos = end
        }

        let snap = try #require(strip.snapshotU8())
        #expect(snap.image.cols >= 4)
        // Check that no row wrapped into the zeroed IR lane (every pixel in a middle column should be non-black)
        let col = snap.image.cols / 2
        var zeroRows = 0
        for y in 0..<snap.image.rows {
            let off = (y * snap.image.cols + col) * 3
            if snap.image.data[off] == 0 && snap.image.data[off + 1] == 0 && snap.image.data[off + 2] == 0 {
                zeroRows += 1
            }
        }
        #expect(zeroRows == 0)
    }
}
