import Foundation
import CoreGraphics
import Testing
@testable import PakonCore
import PakonUI
import PakonImage
import PakonImageLive
import PakonProto
import PakonScan
import PakonSidecar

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

    @Test("OrderManager validates custom names, sequential numbering, overwrite resolution, and optional collision suffixes")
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

        // Default overwriteExisting: true reuses the existing folder directly
        let overwrite = try OrderManager.resolveOrderDirectory(in: workDir, requestedName: "Portra 400_Roll-1")
        #expect(overwrite.lastPathComponent == "Portra 400_Roll-1")

        // Regular file colliding with order name fails validation
        let fileCollision = workDir.appendingPathComponent("file_roll")
        try Data("x".utf8).write(to: fileCollision)
        #expect(throws: OrderError.self) {
            _ = try OrderManager.resolveOrderDirectory(in: workDir, requestedName: "file_roll")
        }

        // Explicit overwriteExisting: false still appends -2, -3 suffixes
        let dup = try OrderManager.resolveOrderDirectory(in: workDir, requestedName: "Portra 400_Roll-1", overwriteExisting: false)
        #expect(dup.lastPathComponent == "Portra 400_Roll-1-2")
        try FileManager.default.createDirectory(at: dup, withIntermediateDirectories: true)

        let dup2 = try OrderManager.resolveOrderDirectory(in: workDir, requestedName: "Portra 400_Roll-1", overwriteExisting: false)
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

    @Test("OrderManager cleans stale frame files scoped by format while keeping other formats and unrelated files")
    func cleanupStaleFrames() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let outDir = paths.defaultWorkDir.appendingPathComponent("000001")
        let jpegDir = outDir.appendingPathComponent("jpeg")
        let rawDir = outDir.appendingPathComponent("raw")
        try FileManager.default.createDirectory(at: jpegDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rawDir, withIntermediateDirectories: true)
        let staleJpeg = jpegDir.appendingPathComponent("frame_01.jpg")
        let staleRaw = rawDir.appendingPathComponent("frame_01.dng")
        let noteFile = jpegDir.appendingPathComponent("notes.txt")
        let sheetFile = outDir.appendingPathComponent("contact_sheet.jpg")
        try Data("a".utf8).write(to: staleJpeg)
        try Data("r".utf8).write(to: staleRaw)
        try Data("keep".utf8).write(to: noteFile)
        try Data("cs".utf8).write(to: sheetFile)

        // Format-scoped cleanup only removes selected format outputs
        OrderManager.cleanupStaleFrames(in: outDir, formats: [.jpeg])
        #expect(!FileManager.default.fileExists(atPath: staleJpeg.path))
        #expect(FileManager.default.fileExists(atPath: staleRaw.path))
        #expect(FileManager.default.fileExists(atPath: sheetFile.path))
        #expect(FileManager.default.fileExists(atPath: noteFile.path))

        // Full cleanup (formats: nil) removes all format outputs and contact_sheet.jpg
        OrderManager.cleanupStaleFrames(in: outDir, formats: nil)
        #expect(!FileManager.default.fileExists(atPath: staleRaw.path))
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

    @MainActor
    @Test("RollManager selectFrameRange extends, contracts, reverses, and clamps cleanly")
    func rollManagerSelectFrameRangeExtendsContractsAndClamps() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.boxes = (0..<5).map { i in
            FrameBox(r0: i * 1100, c0: 0, r1: i * 1100 + 1000, c1: 2000)
        }
        app.roll.resetEditsToBoxCount()

        // Forward extension
        app.roll.selectFrameRange(anchor: 1, active: 3)
        #expect(app.roll.selectedFrameIndices == Set([1, 2, 3]))
        #expect(app.roll.primarySelectedFrameIndex == 3)

        // Contraction back toward anchor
        app.roll.selectFrameRange(anchor: 1, active: 2)
        #expect(app.roll.selectedFrameIndices == Set([1, 2]))
        #expect(app.roll.primarySelectedFrameIndex == 2)

        // Reverse extension (active < anchor)
        app.roll.selectFrameRange(anchor: 3, active: 0)
        #expect(app.roll.selectedFrameIndices == Set([0, 1, 2, 3]))
        #expect(app.roll.primarySelectedFrameIndex == 0)

        // Out-of-bounds clamping
        app.roll.selectFrameRange(anchor: -2, active: 99)
        #expect(app.roll.selectedFrameIndices == Set([0, 1, 2, 3, 4]))
        #expect(app.roll.primarySelectedFrameIndex == 4)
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
        app.roll.export.rawBorders.toggle()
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
        #expect(AdjustShortcut.applyKey("o", to: &edit))
        #expect(edit.adjust.lights == 25)
        #expect(AdjustShortcut.applyKey("l", to: &edit))
        #expect(edit.adjust.lights == 0)
        #expect(AdjustShortcut.applyKey("p", to: &edit))
        #expect(edit.adjust.darks == 25)
        #expect(AdjustShortcut.applyKey(";", to: &edit))
        #expect(edit.adjust.darks == 0)
        #expect(AdjustShortcut.applyKey("=", to: &edit))
        #expect(edit.adjust.whites == 25)
        #expect(AdjustShortcut.applyKey("-", to: &edit))
        #expect(edit.adjust.whites == 0)
        #expect(AdjustShortcut.applyKey(".", to: &edit))
        #expect(edit.adjust.blacks == 25)
        #expect(AdjustShortcut.applyKey(",", to: &edit))
        #expect(edit.adjust.blacks == 0)

        // Color zone routing for RGB shortcuts
        #expect(AdjustShortcut.applyKey("q", to: &edit, colorZone: .highlights))
        #expect(edit.adjust.highlightRed == 25 && edit.adjust.red == 0)
        #expect(AdjustShortcut.applyKey("a", to: &edit, colorZone: .highlights))
        #expect(edit.adjust.highlightRed == 0)
        #expect(AdjustShortcut.applyKey("w", to: &edit, colorZone: .highlights))
        #expect(edit.adjust.highlightGreen == 25)
        #expect(AdjustShortcut.applyKey("s", to: &edit, colorZone: .highlights))
        #expect(edit.adjust.highlightGreen == 0)
        #expect(AdjustShortcut.applyKey("e", to: &edit, colorZone: .highlights))
        #expect(edit.adjust.highlightBlue == 25)
        #expect(AdjustShortcut.applyKey("d", to: &edit, colorZone: .highlights))
        #expect(edit.adjust.highlightBlue == 0)

        #expect(AdjustShortcut.applyKey("q", to: &edit, colorZone: .shadows))
        #expect(edit.adjust.shadowRed == 25 && edit.adjust.red == 0)
        #expect(AdjustShortcut.applyKey("a", to: &edit, colorZone: .shadows))
        #expect(edit.adjust.shadowRed == 0)
        #expect(AdjustShortcut.applyKey("w", to: &edit, colorZone: .shadows))
        #expect(edit.adjust.shadowGreen == 25)
        #expect(AdjustShortcut.applyKey("s", to: &edit, colorZone: .shadows))
        #expect(edit.adjust.shadowGreen == 0)
        #expect(AdjustShortcut.applyKey("e", to: &edit, colorZone: .shadows))
        #expect(edit.adjust.shadowBlue == 25)
        #expect(AdjustShortcut.applyKey("d", to: &edit, colorZone: .shadows))
        #expect(edit.adjust.shadowBlue == 0)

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
        edit.adjust.red = -500
        #expect(AdjustShortcut.applyKey("A", to: &edit))
        #expect(edit.adjust.red == -500)
        edit.adjust.lights = 500
        #expect(AdjustShortcut.applyKey("O", to: &edit))
        #expect(edit.adjust.lights == 500)
        edit.adjust.lights = -500
        #expect(AdjustShortcut.applyKey("L", to: &edit))
        #expect(edit.adjust.lights == -500)
        edit.adjust.darks = 500
        #expect(AdjustShortcut.applyKey("P", to: &edit))
        #expect(edit.adjust.darks == 500)
        edit.adjust.darks = -500
        #expect(AdjustShortcut.applyKey(";", to: &edit))
        #expect(edit.adjust.darks == -500)
        edit.adjust.whites = 500
        #expect(AdjustShortcut.applyKey("=", to: &edit))
        #expect(edit.adjust.whites == 500)
        edit.adjust.whites = -500
        #expect(AdjustShortcut.applyKey("-", to: &edit))
        #expect(edit.adjust.whites == -500)
        edit.adjust.blacks = 500
        #expect(AdjustShortcut.applyKey(".", to: &edit))
        #expect(edit.adjust.blacks == 500)
        edit.adjust.blacks = -500
        #expect(AdjustShortcut.applyKey(",", to: &edit))
        #expect(edit.adjust.blacks == -500)
        edit.adjust.saturation = -5
        #expect(AdjustShortcut.applyKey("H", to: &edit))
        #expect(edit.adjust.saturation == -5)
        edit.adjust.saturation = 5
        #expect(AdjustShortcut.applyKey("Y", to: &edit))
        #expect(edit.adjust.saturation == 5)
        #expect(!AdjustShortcut.applyKey("z", to: &edit))
    }

    @MainActor
    @Test("openRaw reads flat[\"film\"] without failing when .film sidecar is absent")
    func openRawReadsFlatFilmWithoutFilmSidecar() async throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let rawURL = paths.defaultWorkDir.appendingPathComponent("slide-flat-only.raw")
        try Data(repeating: 0x5A, count: 4096).write(to: rawURL)
        try Sidecar.set(rawURL, section: .flat, value: ["film": "slide", "cols": 2000])
        #expect(Sidecar.getString(rawURL, section: .film) == nil)

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.openRaw(rawURL)

        let loaded = await TestWindowCapture.waitUntil(timeout: 5.0) {
            app.roll.openedURL == rawURL && app.roll.inferredFilm != nil
        }
        #expect(loaded)
        #expect(app.roll.inferredFilm == .slide)
        #expect(app.roll.film == .slide)
        #expect(app.roll.lastError == nil)
    }

    @MainActor
    @Test("Sidecar .edits persistence round-trips colorEngine, colourLock, anchorBlackPoint, and frameEdits")
    func sidecarEditsRoundTrip() async throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let rawURL = paths.defaultWorkDir.appendingPathComponent("roundtrip-edits.raw")
        try Data(repeating: 0x33, count: 4096).write(to: rawURL)
        let dummyMeta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: true,
            rows: 8000,
            cols: 2000,
            previewRows: 2000,
            previewCols: 500,
            dmin: [1.0, 1.0, 1.0],
            boxes: [[200, 0, 3200, 2000], [3400, 0, 6400, 2000]],
            oem: true,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: dummyMeta,
            previewStripImage: nil,
            boxes: [
                FrameBox(r0: 200, c0: 0, r1: 3200, c1: 2000),
                FrameBox(r0: 3400, c0: 0, r1: 6400, c1: 2000),
            ],
            frameEdits: [FrameEdit(), FrameEdit()],
            adjustImages: [:]
        )

        app.roll.engine = .psi24
        app.roll.colourLock = true
        app.roll.blackPoint = true
        app.roll.dxFilmOverride = "Portra 400"
        app.roll.dxIsoOverride = "400"

        app.roll.selectFrame(index: 0, shift: false, command: false)
        app.roll.applyEditToSelection { edit in
            edit.adjust.red = 50
            edit.adjust.brightness = -25
            edit.adjust.contrast = 30
            edit.adjust.sharpness = 133
            edit.adjust.saturation = 2
            edit.adjust.tone = .warm
            edit.orient.rotate = 90
        }
        app.roll.selectFrame(index: 1, shift: false, command: false)
        app.roll.applyEditToSelection { edit in
            edit.orient.flipH = true
        }
        app.roll.setSkipForSelection(true)
        app.roll.flushPendingSidecarSave()

        let flushed = await TestWindowCapture.waitUntil(timeout: 5.0) {
            Sidecar.getDict(rawURL, section: .edits) != nil
        }
        #expect(flushed)
        let dict = try #require(Sidecar.getDict(rawURL, section: .edits))
        let jsonData = try JSONSerialization.data(withJSONObject: dict, options: [])
        let decoded = try JSONDecoder().decode(PersistedRollEdits.self, from: jsonData)
        #expect(decoded.colorEngine == "psi24")
        #expect(decoded.colourLock == true)
        #expect(decoded.anchorBlackPoint == true)
        #expect(decoded.dxFilmOverride == "Portra 400")
        #expect(decoded.dxIsoOverride == "400")
        #expect(decoded.frames.count == 2)
        #expect(decoded.frames[0].adjust.red == 50)
        #expect(decoded.frames[0].adjust.brightness == -25)
        #expect(decoded.frames[0].adjust.sharpness == 133)
        #expect(decoded.frames[0].adjust.tone == .warm)
        #expect(decoded.frames[0].orient.rotate == 90)
        #expect(decoded.frames[1].skip == true)
        #expect(decoded.frames[1].orient.flipH == true)

        let reloaded = AppState(paths: paths, configureSharedLogger: false)
        reloaded.roll.openRaw(rawURL)
        let restored = await TestWindowCapture.waitUntil(timeout: 5.0) {
            reloaded.roll.openedURL == rawURL &&
            reloaded.roll.engine == .psi24 &&
            reloaded.roll.colourLock &&
            reloaded.roll.blackPoint
        }
        #expect(restored)
        #expect(reloaded.roll.dxFilmOverride == "Portra 400")
        #expect(reloaded.roll.dxIsoOverride == "400")
    }

    @MainActor
    @Test("Frames undo and redo cover move, add, delete, and rippleMoveBox")
    func framesUndoRedoLifecycle() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let app = AppState(paths: paths, configureSharedLogger: false)
        let dummyMeta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: false,
            rows: 15000,
            cols: 2000,
            previewRows: 2500,
            previewCols: 500,
            dmin: [1.0, 1.0, 1.0],
            boxes: [[0, 0, 1000, 2000], [1100, 0, 2100, 2000], [2200, 0, 3200, 2000]],
            oem: false,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        let initialBoxes = [
            FrameBox(r0: 0, c0: 0, r1: 1000, c1: 2000),
            FrameBox(r0: 1100, c0: 0, r1: 2100, c1: 2000),
            FrameBox(r0: 2200, c0: 0, r1: 3200, c1: 2000),
        ]
        let initialEdits = [
            FrameEdit(adjust: Adjust(red: 10)),
            FrameEdit(adjust: Adjust(red: 20)),
            FrameEdit(adjust: Adjust(red: 30)),
        ]
        app.roll.applyMockState(
            openedURL: nil,
            meta: dummyMeta,
            previewStripImage: nil,
            boxes: initialBoxes,
            frameEdits: initialEdits,
            adjustImages: [:]
        )

        #expect(!app.roll.canUndoFrames)
        #expect(!app.roll.canRedoFrames)

        // 1. Move box 1
        app.roll.recordFrameUndoSnapshot()
        app.roll.boxes[1].r0 += 120
        app.roll.boxes[1].r1 += 120
        app.roll.persistBoxes()
        #expect(app.roll.boxes[1].r0 == 1220)
        #expect(app.roll.canUndoFrames)

        app.roll.undoFrames()
        #expect(app.roll.boxes[1].r0 == 1100)
        #expect(app.roll.canRedoFrames)

        app.roll.redoFrames()
        #expect(app.roll.boxes[1].r0 == 1220)
        app.roll.undoFrames()

        // 2. Add box
        app.roll.addDefaultBox()
        #expect(app.roll.boxes.count == 4)
        app.roll.undoFrames()
        #expect(app.roll.boxes.count == 3)
        app.roll.redoFrames()
        #expect(app.roll.boxes.count == 4)
        app.roll.undoFrames()

        // 3. Ripple move from box 1
        app.roll.rippleMoveBox(at: 1, deltaRow: 300)
        #expect(app.roll.boxes[0].r0 == 0)
        #expect(app.roll.boxes[1].r0 == 1400)
        #expect(app.roll.boxes[2].r0 == 2500)
        app.roll.undoFrames()
        #expect(app.roll.boxes[1].r0 == 1100)
        #expect(app.roll.boxes[2].r0 == 2200)
        app.roll.redoFrames()
        #expect(app.roll.boxes[1].r0 == 1400)
        #expect(app.roll.boxes[2].r0 == 2500)
        app.roll.undoFrames()

        // 4. Delete middle box
        app.roll.selectedBoxID = app.roll.boxes[1].id
        app.roll.deleteSelectedBox()
        #expect(app.roll.boxes.count == 2)
        #expect(app.roll.frameEdits.map(\.adjust.red) == [10, 30])
        app.roll.undoFrames()
        #expect(app.roll.boxes.count == 3)
        #expect(app.roll.frameEdits.map(\.adjust.red) == [10, 20, 30])
        app.roll.redoFrames()
        #expect(app.roll.boxes.count == 2)
        #expect(app.roll.frameEdits.map(\.adjust.red) == [10, 30])
    }

    @MainActor
    @Test("Adjust undo and redo cover nudgeSelectedFrames and resetSelectedField")
    func adjustUndoRedoNudgeAndResetField() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 1000, c1: 2000),
            FrameBox(r0: 1100, c0: 0, r1: 2100, c1: 2000),
        ]
        app.roll.resetEditsToBoxCount()
        app.roll.selectFrame(index: 0, shift: false, command: false)

        #expect(!app.roll.canUndoAdjust)
        app.roll.nudgeSelectedFrames(field: .cyan, delta: 25)
        app.roll.nudgeSelectedFrames(field: .density, delta: -50)
        app.roll.resetSelectedField(.cyan)

        #expect(app.roll.frameEdits[0].adjust.red == 0)
        #expect(app.roll.frameEdits[0].adjust.brightness == -50)
        #expect(app.roll.canUndoAdjust)

        app.roll.undoAdjust()
        #expect(app.roll.frameEdits[0].adjust.red == 25)
        #expect(app.roll.frameEdits[0].adjust.brightness == -50)

        app.roll.undoAdjust()
        #expect(app.roll.frameEdits[0].adjust.red == 25)
        #expect(app.roll.frameEdits[0].adjust.brightness == 0)

        app.roll.undoAdjust()
        #expect(app.roll.frameEdits[0].adjust.red == 0)
        #expect(app.roll.frameEdits[0].adjust.brightness == 0)
        #expect(app.roll.canRedoAdjust)

        app.roll.redoAdjust()
        #expect(app.roll.frameEdits[0].adjust.red == 25)
        app.roll.redoAdjust()
        #expect(app.roll.frameEdits[0].adjust.brightness == -50)
        app.roll.redoAdjust()
        #expect(app.roll.frameEdits[0].adjust.red == 0)
        #expect(app.roll.frameEdits[0].adjust.brightness == -50)
    }

    @MainActor
    @Test("Copy/Paste grade (full and colourOnly) and selectionFieldState (.uniform vs .mixed)")
    func copyPasteGradeAndSelectionFieldState() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 1000, c1: 2000),
            FrameBox(r0: 1100, c0: 0, r1: 2100, c1: 2000),
            FrameBox(r0: 2200, c0: 0, r1: 3200, c1: 2000),
        ]
        app.roll.frameEdits = [
            FrameEdit(
                adjust: Adjust(red: 50, green: -25, contrast: 40, sharpness: 133),
                orient: Orient(rotate: 90, flipH: true),
                skip: true
            ),
            FrameEdit(
                adjust: Adjust(red: 50, green: 10),
                orient: Orient(rotate: 180),
                skip: false
            ),
            FrameEdit(
                adjust: Adjust(red: -30),
                orient: Orient(rotate: 0),
                skip: false
            ),
        ]

        app.roll.selectFrame(index: 0, shift: false, command: false)
        app.roll.selectFrame(index: 1, shift: false, command: true)
        #expect(app.roll.selectionFieldState(for: .cyan) == .uniform(50))
        #expect(app.roll.selectionFieldState(for: .magenta) == .mixed(primary: 10))

        app.roll.selectFrame(index: 0, shift: false, command: false)
        app.roll.copyGradeFromSelection()
        #expect(app.roll.hasCopiedGrade)

        // colourOnly: true copies adjust while keeping frame 1's orient & skip intact
        app.roll.selectFrame(index: 1, shift: false, command: false)
        app.roll.pasteGradeToSelection(colourOnly: true)
        #expect(app.roll.frameEdits[1].adjust.red == 50)
        #expect(app.roll.frameEdits[1].adjust.green == -25)
        #expect(app.roll.frameEdits[1].adjust.contrast == 40)
        #expect(app.roll.frameEdits[1].adjust.sharpness == 133)
        #expect(app.roll.frameEdits[1].orient.rotate == 180)
        #expect(app.roll.frameEdits[1].skip == false)

        // Full paste copies adjust, orient, and skip
        app.roll.selectFrame(index: 2, shift: false, command: false)
        app.roll.pasteGradeToSelection(colourOnly: false)
        #expect(app.roll.frameEdits[2].adjust == app.roll.frameEdits[0].adjust)
        #expect(app.roll.frameEdits[2].orient == app.roll.frameEdits[0].orient)
        #expect(app.roll.frameEdits[2].skip == true)
    }

    @MainActor
    @Test("Boxes stay sorted by r0 while preserving per-frame frameEdits")
    func boxesSortedByR0PreservePerFrameEdits() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let app = AppState(paths: paths, configureSharedLogger: false)
        let dummyMeta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: false,
            rows: 15000,
            cols: 2000,
            previewRows: 2500,
            previewCols: 500,
            dmin: [1.0, 1.0, 1.0],
            boxes: [[1000, 0, 2000, 2000], [3000, 0, 4000, 2000]],
            oem: false,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        app.roll.applyMockState(
            openedURL: nil,
            meta: dummyMeta,
            previewStripImage: nil,
            boxes: [
                FrameBox(r0: 1000, c0: 0, r1: 2000, c1: 2000),
                FrameBox(r0: 3000, c0: 0, r1: 4000, c1: 2000),
            ],
            frameEdits: [
                FrameEdit(adjust: Adjust(red: 11)),
                FrameEdit(adjust: Adjust(red: 22)),
            ],
            adjustImages: [:]
        )

        // Insert box before existing frames -> sorts to index 0, existing edits shift to 1 & 2
        app.roll.addBox(atRow: 300)
        #expect(app.roll.boxes.count == 3)
        #expect(app.roll.boxes[0].r0 < app.roll.boxes[1].r0)
        #expect(app.roll.boxes[1].r0 < app.roll.boxes[2].r0)
        #expect(app.roll.frameEdits.map(\.adjust.red) == [0, 11, 22])

        // Move index 1 (red == 11) past index 2 and persistBoxes -> re-sorts and carries edit with box
        app.roll.boxes[1].r0 = 5000
        app.roll.boxes[1].r1 = 6000
        app.roll.persistBoxes()
        #expect(app.roll.boxes.map(\.r0) == [0, 3000, 5000])
        #expect(app.roll.frameEdits.map(\.adjust.red) == [0, 22, 11])
    }

    @Test("AdjustView.gridLayout gives panoramic 2.7:1 rolls fewer columns and larger tile area than 4x4/square")
    func adjustViewGridLayoutPanoramicVsStandard() {
        let viewport = CGSize(width: 960, height: 720)
        let count = 16
        let square = AdjustView.gridLayout(for: count, in: viewport, viewMode: .roll, medianAspect: 1.0)
        let standard = AdjustView.gridLayout(for: count, in: viewport, viewMode: .roll, medianAspect: 1.5)
        let pano = AdjustView.gridLayout(for: count, in: viewport, viewMode: .roll, medianAspect: 2.7)

        #expect(square.cols == 4 && square.rows == 4)
        #expect(pano.cols < square.cols)
        #expect(pano.cols < standard.cols)
        #expect(pano.cols * pano.rows >= count)

        func renderedTileArea(cols: Int, aspect: CGFloat) -> CGFloat {
            let rows = (count + cols - 1) / cols
            let pad: CGFloat = 14
            let spacing: CGFloat = 8
            let cellW = (viewport.width - pad * 2 - spacing * CGFloat(cols - 1)) / CGFloat(cols)
            let cellH = (viewport.height - pad * 2 - spacing * CGFloat(rows - 1)) / CGFloat(rows)
            let availW = max(1, cellW - 8)
            let availH = max(1, cellH - 24)
            let fitW = min(availW, availH * aspect)
            let fitH = fitW / aspect
            return fitW * fitH
        }

        let panoAreaWithPanoGrid = renderedTileArea(cols: pano.cols, aspect: 2.7)
        let panoAreaWithFourByFour = renderedTileArea(cols: square.cols, aspect: 2.7)
        #expect(panoAreaWithPanoGrid > panoAreaWithFourByFour)
    }

    @Test("AppState.isExportOrderDirectory filters non-order folders and detects genuine export orders")
    func isExportOrderDirectoryFilteringAndDetection() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let workDir = paths.defaultWorkDir

        let emptyDir = workDir.appendingPathComponent("empty_folder")
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        #expect(!AppState.isExportOrderDirectory(emptyDir))

        let notesDir = workDir.appendingPathComponent("notes_folder")
        try FileManager.default.createDirectory(at: notesDir, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: notesDir.appendingPathComponent("readme.txt"))
        #expect(!AppState.isExportOrderDirectory(notesDir))

        let planarDir = workDir.appendingPathComponent("planar_roll")
        try FileManager.default.createDirectory(at: planarDir, withIntermediateDirectories: true)
        try Data(repeating: 0, count: 64).write(to: planarDir.appendingPathComponent("frame_01.raw"))
        #expect(!AppState.isExportOrderDirectory(planarDir))

        let hiddenOrder = workDir.appendingPathComponent(".hidden_order")
        try FileManager.default.createDirectory(at: hiddenOrder, withIntermediateDirectories: true)
        try Data("cs".utf8).write(to: hiddenOrder.appendingPathComponent("contact_sheet.jpg"))
        #expect(!AppState.isExportOrderDirectory(hiddenOrder))

        let regularFile = workDir.appendingPathComponent("not_a_dir.txt")
        try Data("file".utf8).write(to: regularFile)
        #expect(!AppState.isExportOrderDirectory(regularFile))

        let contactOnlyOrder = workDir.appendingPathComponent("000001")
        try FileManager.default.createDirectory(at: contactOnlyOrder, withIntermediateDirectories: true)
        try Data("cs".utf8).write(to: contactOnlyOrder.appendingPathComponent("contact_sheet.jpg"))
        #expect(AppState.isExportOrderDirectory(contactOnlyOrder))

        for sub in ["jpeg", "tiff", "raw", "nlp", "raw_tiff", "planar"] {
            let subOrder = workDir.appendingPathComponent("order_\(sub)")
            try FileManager.default.createDirectory(at: subOrder.appendingPathComponent(sub), withIntermediateDirectories: true)
            #expect(AppState.isExportOrderDirectory(subOrder))
        }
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

    @Test("LivePreviewPump coalesces rapid bursts, converges trailing edge to 500, and respects cancel")
    func livePreviewPumpCoalescesAndCancels() throws {
        final class CounterState: @unchecked Sendable {
            let lock = NSLock()
            var latestInput: UInt64 = 0
            var rendered: [UInt64] = []
        }

        let queue = DispatchQueue(label: "test.live.pump.coalesce")
        let state = CounterState()
        let converged = DispatchSemaphore(value: 0)

        let pump = LivePreviewPump(renderQueue: queue, minFrameIntervalNs: 16_000_000) { ack in
            let current: UInt64 = {
                state.lock.lock()
                defer { state.lock.unlock() }
                let s = state.latestInput
                state.rendered.append(s)
                return s
            }()
            if current == 500 {
                converged.signal()
            }
            ack(current)
        }

        for s: UInt64 in 1...500 {
            state.lock.lock()
            state.latestInput = s
            state.lock.unlock()
            pump.notify(seq: s)
        }

        #expect(converged.wait(timeout: .now() + 2.0) == .success)

        let renderedAfterBurst: [UInt64] = {
            state.lock.lock()
            defer { state.lock.unlock() }
            return state.rendered
        }()
        #expect(renderedAfterBurst.count < 50)
        #expect(renderedAfterBurst.last == 500)
        #expect(pump.renderedSeq == 500)

        // Nil-render ack(0) must still advance renderedSeq to attemptedSeq so it never spins.
        let nilState = CounterState()
        let nilDone = DispatchSemaphore(value: 0)
        let nilPump = LivePreviewPump(renderQueue: queue, minFrameIntervalNs: 1_000_000) { ack in
            nilState.lock.lock()
            nilState.rendered.append(0)
            nilState.lock.unlock()
            ack(0)
            nilDone.signal()
        }
        nilPump.notify(seq: 7)
        #expect(nilDone.wait(timeout: .now() + 1.0) == .success)
        Thread.sleep(forTimeInterval: 0.03)
        let nilRenderCount: Int = {
            nilState.lock.lock()
            defer { nilState.lock.unlock() }
            return nilState.rendered.count
        }()
        #expect(nilRenderCount == 1)
        #expect(nilPump.renderedSeq == 7)

        // cancel() must cancel any scheduled pace work item and block future deliveries.
        let cancelState = CounterState()
        let firstDone = DispatchSemaphore(value: 0)
        let cancelPump = LivePreviewPump(renderQueue: queue, minFrameIntervalNs: 50_000_000) { ack in
            cancelState.lock.lock()
            let seq = cancelState.latestInput
            cancelState.rendered.append(seq)
            cancelState.lock.unlock()
            ack(seq)
            if seq == 1 {
                firstDone.signal()
            }
        }
        cancelState.lock.lock()
        cancelState.latestInput = 1
        cancelState.lock.unlock()
        cancelPump.notify(seq: 1)
        #expect(firstDone.wait(timeout: .now() + 1.0) == .success)

        // Notify inside the 50 ms pacing window so a paceWorkItem is scheduled, then cancel immediately.
        cancelState.lock.lock()
        cancelState.latestInput = 2
        cancelState.lock.unlock()
        cancelPump.notify(seq: 2)
        cancelPump.cancel()
        cancelState.lock.lock()
        cancelState.latestInput = 3
        cancelState.lock.unlock()
        cancelPump.notify(seq: 3)

        Thread.sleep(forTimeInterval: 0.08)
        let renderedAfterCancel: [UInt64] = {
            cancelState.lock.lock()
            defer { cancelState.lock.unlock() }
            return cancelState.rendered
        }()
        #expect(renderedAfterCancel == [1])
    }

    private func writePlanarFile(at url: URL, width: Int = 2, height: Int = 2) throws {
        var bytes = Data(count: 16 + width * height * 6)
        func putU32(_ offset: Int, _ value: UInt32) {
            bytes[offset] = UInt8(value & 0xFF)
            bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
            bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
            bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
        }
        putU32(0, 16)
        putU32(4, UInt32(width))
        putU32(8, UInt32(height))
        putU32(12, 48)
        try bytes.write(to: url)
    }

    @MainActor
    @Test("scanWorkDir discovers nested rolls, honors planar precedence, skips noise, and dedupes rollContainerDirs")
    func scanWorkDirNestedRollsAndDedupe() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let workDir = paths.defaultWorkDir

        // 1. Nested single-raw roll with exports + sidecar + depth-2 ignored folder
        let roll001 = workDir.appendingPathComponent("000001")
        try fm.createDirectory(at: roll001.appendingPathComponent("jpeg"), withIntermediateDirectories: true)
        try fm.createDirectory(at: roll001.appendingPathComponent("nlp"), withIntermediateDirectories: true)
        try fm.createDirectory(at: roll001.appendingPathComponent("raw"), withIntermediateDirectories: true)
        try fm.createDirectory(at: roll001.appendingPathComponent("ab_test_1"), withIntermediateDirectories: true)
        let raw001 = roll001.appendingPathComponent("2026-12-15-07-13-scan.raw")
        try Data(repeating: 0x11, count: 128).write(to: raw001)
        try Data(repeating: 0x22, count: 128).write(to: roll001.appendingPathComponent("2026-12-15-07-13-scan_IR.raw"))
        try Data(repeating: 0x33, count: 128).write(to: roll001.appendingPathComponent("ab_test_1/depth2.raw"))
        try Data("jpg".utf8).write(to: roll001.appendingPathComponent("jpeg/frame_01.jpg"))
        try Data("jpg".utf8).write(to: roll001.appendingPathComponent("jpeg/frame_02.jpg"))
        try Data("cs".utf8).write(to: roll001.appendingPathComponent("contact_sheet.jpg"))
        try Sidecar.set(raw001, section: .film, value: "c41")

        // 2. Nested single-raw roll with spaces in folder name + tiff/raw exports
        let ektar = workDir.appendingPathComponent("ektar engadine")
        try fm.createDirectory(at: ektar.appendingPathComponent("tiff"), withIntermediateDirectories: true)
        try fm.createDirectory(at: ektar.appendingPathComponent("raw"), withIntermediateDirectories: true)
        let ektarRaw = ektar.appendingPathComponent("2026-12-15-16-23-scan.raw")
        try Data(repeating: 0x44, count: 128).write(to: ektarRaw)
        try Data("tif".utf8).write(to: ektar.appendingPathComponent("tiff/frame_01.tif"))

        // 3. Nested multi-raw folder keeps each distinct
        let multi = workDir.appendingPathComponent("multi roll")
        try fm.createDirectory(at: multi, withIntermediateDirectories: true)
        try Data(repeating: 0x55, count: 128).write(to: multi.appendingPathComponent("a.raw"))
        try Data(repeating: 0x66, count: 128).write(to: multi.appendingPathComponent("b.raw"))

        // 4. Planar folder emits 1 planar item (NOT individual planar .raws)
        let planarDir = workDir.appendingPathComponent("planar_set")
        try fm.createDirectory(at: planarDir, withIntermediateDirectories: true)
        try writePlanarFile(at: planarDir.appendingPathComponent("frame_01.raw"))
        try writePlanarFile(at: planarDir.appendingPathComponent("frame_02.raw"))
        // Also place a non-planar .raw inside planarDir to prove planar precedence
        try Data(repeating: 0x77, count: 128).write(to: planarDir.appendingPathComponent("extra_non_planar.raw"))

        // 5. Skipped depth-0 files and directories
        try writePlanarFile(at: workDir.appendingPathComponent("loose_planar.raw"))
        try Data(repeating: 0x88, count: 128).write(to: workDir.appendingPathComponent("loose_scan_IR.raw"))
        let looseRaw = workDir.appendingPathComponent("loose_scan.raw")
        try Data(repeating: 0x99, count: 128).write(to: looseRaw)

        for skipName in ["jpeg", "tiff", "raw", "nlp", "raw_tiff", "planar", "calcache", "SomeTool.app", ".hidden_roll"] {
            let skipDir = workDir.appendingPathComponent(skipName)
            try fm.createDirectory(at: skipDir, withIntermediateDirectories: true)
            try Data(repeating: 0xAA, count: 128).write(to: skipDir.appendingPathComponent("ignored.raw"))
        }

        // 6. Export-only folder remains in recentOrders
        let exportOnly = workDir.appendingPathComponent("export_only_order")
        try fm.createDirectory(at: exportOnly.appendingPathComponent("jpeg"), withIntermediateDirectories: true)
        try Data("jpg".utf8).write(to: exportOnly.appendingPathComponent("jpeg/frame_01.jpg"))
        try Data("cs".utf8).write(to: exportOnly.appendingPathComponent("contact_sheet.jpg"))

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.refreshWorkDirListings()

        #expect(app.workDirExists == true)

        let rawNames = Set(app.recentRaws.map(\.name))
        #expect(rawNames == Set([
            "000001",
            "ektar engadine",
            "multi roll / a.raw",
            "multi roll / b.raw",
            "planar_set",
            "loose_scan.raw",
        ]))

        let item001 = try #require(app.recentRaws.first { $0.name == "000001" })
        #expect(item001.url.standardizedFileURL == raw001.standardizedFileURL)
        #expect(item001.containerURL?.standardizedFileURL == roll001.standardizedFileURL)
        #expect(item001.subtitle?.contains("2026-12-15-07-13-scan.raw") == true)
        #expect(item001.filmBadge == "C-41")
        #expect(item001.exportedFormats == ["jpeg", "raw", "nlp"])
        #expect(item001.exportedOrderURL?.standardizedFileURL == roll001.standardizedFileURL)
        #expect(item001.contactSheetURL?.standardizedFileURL == roll001.appendingPathComponent("contact_sheet.jpg").standardizedFileURL)
        #expect(item001.exportedFrameCount == 2)

        let itemEktar = try #require(app.recentRaws.first { $0.name == "ektar engadine" })
        #expect(itemEktar.exportedFormats == ["tiff", "raw"])
        #expect(itemEktar.exportedFrameCount == 1)
        #expect(itemEktar.contactSheetURL == nil)

        let planarItems = app.recentRaws.filter { $0.containerURL?.standardizedFileURL == planarDir.standardizedFileURL }
        #expect(planarItems.count == 1)
        #expect(planarItems[0].isPlanarFolder == true)
        #expect(planarItems[0].frameCount == 2)

        // Rolls with export folders are NOT duplicated in recentOrders; export-only remains
        #expect(app.recentOrders.map(\.name) == ["export_only_order"])
        #expect(app.recentOrders[0].exportedFormats == ["jpeg"])
        #expect(app.recentOrders[0].exportedFrameCount == 1)
    }

    @MainActor
    @Test("workDirExists reflects missing folder and setWorkDir saves and refreshes")
    func workDirExistsAndSetWorkDir() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.refreshWorkDirListings()
        #expect(app.workDirExists == true)

        let missing = root.appendingPathComponent("does_not_exist")
        app.setWorkDir(missing)
        #expect(app.workDirExists == false)
        #expect(app.recentRaws.isEmpty)
        #expect(app.recentOrders.isEmpty)
        #expect(app.settingsStore.loadSettings().resolvedWorkDir.standardizedFileURL == missing.standardizedFileURL)

        let other = root.appendingPathComponent("other_work")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data(repeating: 0x01, count: 64).write(to: other.appendingPathComponent("hello.raw"))
        app.setWorkDir(other)
        #expect(app.workDirExists == true)
        #expect(app.recentRaws.map(\.name) == ["hello.raw"])
    }

    @MainActor
    @Test("rollDisplayName uses direct child subfolder of workDir and never arbitrary parents outside workDir")
    func rollDisplayNameScoping() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        let workDir = paths.defaultWorkDir

        let nestedRaw = workDir.appendingPathComponent("opticolor saastal/2026-12-15-16-45-scan.raw")
        let depth0Raw = workDir.appendingPathComponent("scan.raw")
        let exportSubRaw = workDir.appendingPathComponent("jpeg/scan.raw")
        let deepRaw = workDir.appendingPathComponent("opticolor saastal/ab_test/scan.raw")
        let downloadsRaw = root.appendingPathComponent("Downloads/scan.raw")
        let planarFolder = root.appendingPathComponent("Downloads/my_planar")

        #expect(app.rollDisplayName(for: nestedRaw) == "opticolor saastal")
        #expect(app.rollDisplayName(for: depth0Raw) == "scan.raw")
        #expect(app.rollDisplayName(for: exportSubRaw) == "scan.raw")
        #expect(app.rollDisplayName(for: deepRaw) == "scan.raw")
        #expect(app.rollDisplayName(for: downloadsRaw) == "scan.raw")
        #expect(app.rollDisplayName(for: planarFolder, isPlanar: true) == "my_planar")
    }

    @MainActor
    @Test("openRollOrFolder handles raw, planar, single-raw folder, multi-raw folder, and unsupported items")
    func openRollOrFolderBehavior() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let workDir = paths.defaultWorkDir
        let app = AppState(paths: paths, configureSharedLogger: false)

        let looseRaw = workDir.appendingPathComponent("loose.raw")
        try Data(repeating: 0x10, count: 64).write(to: looseRaw)
        #expect(app.openRollOrFolder(looseRaw, startPrescan: false) == .openedRaw(looseRaw))
        #expect(app.roll.openedURL == looseRaw)

        let planarDir = workDir.appendingPathComponent("planar_open")
        try fm.createDirectory(at: planarDir, withIntermediateDirectories: true)
        try writePlanarFile(at: planarDir.appendingPathComponent("01.raw"))
        #expect(app.openRollOrFolder(planarDir, startPrescan: false) == .openedPlanar(planarDir))
        #expect(app.roll.openedURL == planarDir)
        #expect(app.roll.isPlanarRoll == true)

        let singleDir = workDir.appendingPathComponent("single_roll")
        try fm.createDirectory(at: singleDir, withIntermediateDirectories: true)
        let singleRaw = singleDir.appendingPathComponent("roll.raw")
        try Data(repeating: 0x20, count: 64).write(to: singleRaw)
        try Data(repeating: 0x21, count: 64).write(to: singleDir.appendingPathComponent("roll_IR.raw"))
        let singleResult = app.openRollOrFolder(singleDir, startPrescan: false)
        if case .openedRaw(let opened) = singleResult {
            #expect(opened.resolvingSymlinksInPath().standardizedFileURL.path == singleRaw.resolvingSymlinksInPath().standardizedFileURL.path)
        } else {
            Issue.record("Expected .openedRaw for singleDir, got \(singleResult)")
        }
        #expect(app.roll.openedURL?.resolvingSymlinksInPath().standardizedFileURL.path == singleRaw.resolvingSymlinksInPath().standardizedFileURL.path)
        #expect(app.roll.isPlanarRoll == false)

        let multiDir = workDir.appendingPathComponent("multi_roll")
        try fm.createDirectory(at: multiDir, withIntermediateDirectories: true)
        let m1 = multiDir.appendingPathComponent("b.raw")
        let m2 = multiDir.appendingPathComponent("a.raw")
        try Data(repeating: 0x30, count: 64).write(to: m1)
        try Data(repeating: 0x31, count: 64).write(to: m2)
        let multiResult = app.openRollOrFolder(multiDir, startPrescan: false)
        if case .needsChoice(let folder, let raws) = multiResult {
            #expect(folder.resolvingSymlinksInPath().standardizedFileURL.path == multiDir.resolvingSymlinksInPath().standardizedFileURL.path)
            #expect(raws.map { $0.resolvingSymlinksInPath().standardizedFileURL.path } == [m2, m1].map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        } else {
            Issue.record("Expected .needsChoice for multiDir, got \(multiResult)")
        }

        let emptyDir = workDir.appendingPathComponent("empty_dir")
        try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        #expect(app.openRollOrFolder(emptyDir, startPrescan: false) == .unsupported(emptyDir))

        let txtFile = workDir.appendingPathComponent("notes.txt")
        try Data("hi".utf8).write(to: txtFile)
        #expect(app.openRollOrFolder(txtFile, startPrescan: false) == .unsupported(txtFile))

        let planarFile = workDir.appendingPathComponent("single_planar.raw")
        try writePlanarFile(at: planarFile)
        #expect(app.openRollOrFolder(planarFile, startPrescan: false) == .unsupported(planarFile))
    }

    @Test("ScannerManager.sanitizeRollPrefix collapses whitespace and dashes cleanly")
    func sanitizeRollPrefixNormalization() {
        #expect(ScannerManager.sanitizeRollPrefix("  portra   tokyo  ") == "portra-tokyo")
        #expect(ScannerManager.sanitizeRollPrefix("portra--400  /  tokyo!") == "portra-400-tokyo")
        #expect(ScannerManager.sanitizeRollPrefix("  ---  ") == "")
        #expect(ScannerManager.sanitizeRollPrefix("-tri_x  2026-") == "tri_x-2026")
        #expect(ScannerManager.sanitizeRollPrefix("a\tb\nc") == "a-b-c")
    }

    @MainActor
    @Test("previewExportDestination, defaultOrderSlug, and setExportDir follow unified overwrite rules")
    func exportDestinationPreviewAndNestedRollDefaults() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default
        let workDir = paths.defaultWorkDir
        let app = AppState(paths: paths, configureSharedLogger: false)

        // Brand-new folder
        let fresh = app.roll.previewExportDestination(
            baseDir: workDir,
            customName: "myroll",
            selectedFormats: [.jpeg, .contact]
        )
        #expect(fresh.directory.lastPathComponent == "myroll")
        #expect(!fresh.directoryExists)
        #expect(fresh.existingFormats.isEmpty)
        #expect(fresh.overwrittenFormats.isEmpty)
        #expect(!fresh.willOverwriteExisting)

        // Existing folder with jpeg/frame_01.jpg and contact_sheet.jpg
        let existingDir = workDir.appendingPathComponent("myroll")
        try fm.createDirectory(at: existingDir.appendingPathComponent("jpeg"), withIntermediateDirectories: true)
        try Data("jpg".utf8).write(to: existingDir.appendingPathComponent("jpeg/frame_01.jpg"))
        try Data("cs".utf8).write(to: existingDir.appendingPathComponent("contact_sheet.jpg"))

        // Selecting [.jpeg, .contact] reuses the folder directly and warns on overwrite
        let overwrite = app.roll.previewExportDestination(
            baseDir: workDir,
            customName: "myroll",
            selectedFormats: [.jpeg, .contact]
        )
        #expect(overwrite.directory.lastPathComponent == "myroll")
        #expect(overwrite.directoryExists)
        #expect(overwrite.existingFormats == [.jpeg, .contact])
        #expect(overwrite.overwrittenFormats == [.jpeg, .contact])
        #expect(overwrite.willOverwriteExisting)
        #expect(overwrite.label.contains("JPEG, Contact Sheet"))

        // Selecting [.raw] reuses the folder directly with no overwrite warning
        let additive = app.roll.previewExportDestination(
            baseDir: workDir,
            customName: "myroll",
            selectedFormats: [.raw]
        )
        #expect(additive.directory.lastPathComponent == "myroll")
        #expect(additive.directoryExists)
        #expect(additive.existingFormats == [.jpeg, .contact])
        #expect(additive.overwrittenFormats.isEmpty)
        #expect(!additive.willOverwriteExisting)
        #expect(additive.label.contains("added alongside"))

        // Blank name -> next sequential
        let seq = app.roll.previewExportDestination(baseDir: workDir, customName: "   ")
        #expect(seq.directory.lastPathComponent == "000001")
        #expect(!seq.directoryExists)
        #expect(!seq.willOverwriteExisting)

        // Fresh nested roll folder (with .raw only, no exports) -> resolves directly with no overwrite warning
        let nestedDir = workDir.appendingPathComponent("ektar engadine")
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedRaw = nestedDir.appendingPathComponent("2026-12-15-16-23-scan.raw")
        try Data(repeating: 0x01, count: 64).write(to: nestedRaw)
        app.roll.openRaw(nestedRaw)
        #expect(app.roll.export.exportOrderName == "ektar engadine")
        #expect(app.roll.rollContainerFolder?.standardizedFileURL == nestedDir.standardizedFileURL)
        let nestedPreview = app.roll.previewExportDestination(
            baseDir: app.settings.resolvedExportDir,
            customName: app.roll.export.exportOrderName,
            selectedFormats: [.jpeg, .contact]
        )
        #expect(nestedPreview.directory.standardizedFileURL == nestedDir.standardizedFileURL)
        #expect(nestedPreview.directoryExists)
        #expect(nestedPreview.existingFormats.isEmpty)
        #expect(!nestedPreview.willOverwriteExisting)

        // Depth-0 raw -> slug matches file stem and has no container folder
        let depth0Raw = workDir.appendingPathComponent("top-scan.raw")
        try Data(repeating: 0x02, count: 64).write(to: depth0Raw)
        app.roll.openRaw(depth0Raw)
        #expect(app.roll.export.exportOrderName == "top-scan")
        #expect(app.roll.rollContainerFolder == nil)

        // setExportDir normalizes workDir to nil and custom directory to override
        app.setExportDir(workDir)
        #expect(app.settings.exportDir == nil)
        #expect(!app.settings.hasCustomExportDir)

        let customExport = root.appendingPathComponent("custom_exports")
        app.setExportDir(customExport)
        #expect(app.settings.hasCustomExportDir)
        app.roll.openRaw(nestedRaw)
        #expect(app.roll.export.exportOrderName == "ektar engadine")
        let customPreview = app.roll.previewExportDestination(
            baseDir: app.settings.resolvedExportDir,
            customName: app.roll.export.exportOrderName,
            selectedFormats: [.jpeg, .contact]
        )
        #expect(customPreview.directory.standardizedFileURL == customExport.appendingPathComponent("ektar engadine").standardizedFileURL)
    }

    @MainActor
    @Test("previewNextRawDestination returns expected Base 16 path without creating files or directories")
    func previewNextRawDestinationNoSideEffects() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(paths: paths)
        let scanner = ScannerManager(paths: paths, settingsStore: store)

        let nonexistentWorkDir = root.appendingPathComponent("future_work_dir")
        let fixedDate = Date(timeIntervalSince1970: 1_765_800_000)
        let url = scanner.previewNextRawDestination(
            workDir: nonexistentWorkDir,
            film: .c41,
            base: 8, // must lock to Base 16
            prefix: "  portra   tokyo  ",
            date: fixedDate
        )
        #expect(url.deletingLastPathComponent().standardizedFileURL.path == nonexistentWorkDir.standardizedFileURL.path)
        #expect(url.lastPathComponent.hasPrefix("portra-tokyo-scan-c41-base16-"))
        #expect(url.pathExtension == "raw")
        #expect(!FileManager.default.fileExists(atPath: nonexistentWorkDir.path))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @MainActor
    @Test("AppTheme defaults, legacy aliases, resilient decoding, SettingsStore round-trip, and AppState.setTheme persistence")
    func appThemeDefaultsDecodingAndPersistence() throws {
        defer { BrutalTheme.apply(.kodak) }
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(paths: paths)

        // Default theme is Kodak
        let defaults = AppSettings()
        #expect(defaults.theme == AppTheme.kodak.rawValue)
        #expect(defaults.theme == "kodak")
        #expect(defaults.appTheme == .kodak)

        // Partial JSON without "theme" decodes to Kodak
        let partial = Data(#"{"lastFilm":"c41"}"#.utf8)
        let decodedPartial = try JSONDecoder().decode(AppSettings.self, from: partial)
        #expect(decodedPartial.theme == "kodak")
        #expect(decodedPartial.appTheme == .kodak)

        // Legacy theme aliases map cleanly via AppTheme(storedValue:) and AppSettings
        let legacyCases: [(String, AppTheme)] = [
            ("kodak_paper", .kodak),
            ("neutral_lab", .fuji),
            ("darkroom_slate", .ilford),
            ("safelight_red", .cinestill),
            ("cyanotype", .noritsu),
        ]
        for (legacyRaw, expected) in legacyCases {
            #expect(AppTheme(storedValue: legacyRaw) == expected)
            let legacyJSON = Data("{\"theme\":\"\(legacyRaw)\"}".utf8)
            let decodedLegacy = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
            #expect(decodedLegacy.theme == legacyRaw)
            #expect(decodedLegacy.appTheme == expected)
        }

        // Invalid "theme" falls back to Kodak
        let invalid = Data(#"{"theme":"unknown_future_theme"}"#.utf8)
        let decodedInvalid = try JSONDecoder().decode(AppSettings.self, from: invalid)
        #expect(decodedInvalid.theme == "unknown_future_theme")
        #expect(decodedInvalid.appTheme == .kodak)
        #expect(AppTheme(storedValue: "unknown_future_theme") == .kodak)

        // Round-trip all 6 AppTheme values through SettingsStore
        #expect(AppTheme.allCases.count == 6)
        for theme in AppTheme.allCases {
            var s = store.loadSettings()
            s.theme = theme.rawValue
            try store.saveSettings(s)
            let reloaded = store.loadSettings()
            #expect(reloaded.theme == theme.rawValue)
            #expect(reloaded.appTheme == theme)
        }

        // AppState.setTheme updates activeTheme and persists to disk for all 6 themes
        let app = AppState(paths: paths, configureSharedLogger: false)
        for theme in AppTheme.allCases {
            app.setTheme(theme)
            #expect(app.activeTheme == theme)
            #expect(app.settings.theme == theme.rawValue)
            #expect(store.loadSettings().appTheme == theme)
        }

        // Verify BrutalTheme.apply swaps active palette and matches metadata isDark
        for theme in AppTheme.allCases {
            BrutalTheme.apply(theme)
            #expect(BrutalTheme.currentTheme == theme)
            #expect(BrutalTheme.isDark == theme.isDark)
            #expect(BrutalTheme.currentPalette == BrutalTheme.palette(for: theme))
        }
    }

    @MainActor
    @Test("Auto Grade applies only colour/density/contrast/saturation, preserves sharpness/tone/orient/skip, turns off showOriginal, and undoes in one step")
    func autoGradeAppliesPreservingSharpnessToneOrientAndUndoesInOneStep() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 1000, c1: 2000),
            FrameBox(r0: 1100, c0: 0, r1: 2100, c1: 2000),
            FrameBox(r0: 2200, c0: 0, r1: 3200, c1: 2000),
        ]
        app.roll.resetEditsToBoxCount()
        app.roll.frameEdits[0] = FrameEdit(
            adjust: Adjust(red: 10, green: -5, blue: -5, brightness: 0, contrast: 0, sharpness: 88, saturation: 0, tone: .warm),
            orient: Orient(rotate: 90, flipH: true, flipV: false),
            skip: false
        )
        app.roll.frameEdits[1] = FrameEdit(
            adjust: Adjust(sharpness: 42, tone: .sepia),
            orient: Orient(rotate: 270, flipH: false, flipV: true),
            skip: true
        )
        app.roll.frameEdits[2] = FrameEdit(
            adjust: Adjust(red: 50, green: -25, blue: -25, sharpness: 67),
            orient: Orient(),
            skip: false
        )
        let originalEdits = app.roll.frameEdits
        app.roll.setShowOriginal(true)
        #expect(app.roll.showOriginal)
        #expect(!app.roll.canUndoAdjust)

        app.roll.applyAutoGradeResults([
            0: AutoGrade.Result(
                red: 35, green: -10, blue: -25,
                brightness: 20, contrast: 45, saturation: 1,
                lights: 65, darks: -35, whites: 30, blacks: -40,
                highlightRed: 15, highlightGreen: 5, highlightBlue: -20,
                shadowRed: -10, shadowGreen: 15, shadowBlue: -5
            ),
            1: AutoGrade.Result(
                red: 30, green: -5, blue: -25,
                brightness: -15, contrast: 30, saturation: 0,
                lights: -25, darks: 40, whites: -45, blacks: 20,
                highlightRed: 10, highlightGreen: 0, highlightBlue: -10,
                shadowRed: 0, shadowGreen: 10, shadowBlue: -10
            ),
        ])

        #expect(!app.roll.showOriginal)
        #expect(app.roll.canUndoAdjust)

        // Updated fields on frames 0 and 1
        #expect(app.roll.frameEdits[0].adjust.red == 35)
        #expect(app.roll.frameEdits[0].adjust.green == -10)
        #expect(app.roll.frameEdits[0].adjust.blue == -25)
        #expect(app.roll.frameEdits[0].adjust.brightness == 20)
        #expect(app.roll.frameEdits[0].adjust.contrast == 45)
        #expect(app.roll.frameEdits[0].adjust.saturation == 1)
        #expect(app.roll.frameEdits[0].adjust.lights == 65)
        #expect(app.roll.frameEdits[0].adjust.darks == -35)
        #expect(app.roll.frameEdits[0].adjust.whites == 30)
        #expect(app.roll.frameEdits[0].adjust.blacks == -40)
        #expect(app.roll.frameEdits[0].adjust.highlightRed == 15)
        #expect(app.roll.frameEdits[0].adjust.highlightGreen == 5)
        #expect(app.roll.frameEdits[0].adjust.highlightBlue == -20)
        #expect(app.roll.frameEdits[0].adjust.shadowRed == -10)
        #expect(app.roll.frameEdits[0].adjust.shadowGreen == 15)
        #expect(app.roll.frameEdits[0].adjust.shadowBlue == -5)
        // Preserved fields on frame 0
        #expect(app.roll.frameEdits[0].adjust.sharpness == 88)
        #expect(app.roll.frameEdits[0].adjust.tone == .warm)
        #expect(app.roll.frameEdits[0].orient == Orient(rotate: 90, flipH: true, flipV: false))
        #expect(app.roll.frameEdits[0].skip == false)

        // Preserved fields on frame 1
        #expect(app.roll.frameEdits[1].adjust.red == 30)
        #expect(app.roll.frameEdits[1].adjust.lights == -25)
        #expect(app.roll.frameEdits[1].adjust.darks == 40)
        #expect(app.roll.frameEdits[1].adjust.whites == -45)
        #expect(app.roll.frameEdits[1].adjust.blacks == 20)
        #expect(app.roll.frameEdits[1].adjust.highlightRed == 10)
        #expect(app.roll.frameEdits[1].adjust.shadowGreen == 10)
        #expect(app.roll.frameEdits[1].adjust.sharpness == 42)
        #expect(app.roll.frameEdits[1].adjust.tone == .sepia)
        #expect(app.roll.frameEdits[1].orient == Orient(rotate: 270, flipH: false, flipV: true))
        #expect(app.roll.frameEdits[1].skip == true)

        // Unselected / ungraded frame 2 untouched
        #expect(app.roll.frameEdits[2] == originalEdits[2])

        // Idempotent re-application does not push another undo step
        app.roll.applyAutoGradeResults([
            0: AutoGrade.Result(
                red: 35, green: -10, blue: -25,
                brightness: 20, contrast: 45, saturation: 1,
                lights: 65, darks: -35, whites: 30, blacks: -40,
                highlightRed: 15, highlightGreen: 5, highlightBlue: -20,
                shadowRed: -10, shadowGreen: 15, shadowBlue: -5
            ),
            1: AutoGrade.Result(
                red: 30, green: -5, blue: -25,
                brightness: -15, contrast: 30, saturation: 0,
                lights: -25, darks: 40, whites: -45, blacks: 20,
                highlightRed: 10, highlightGreen: 0, highlightBlue: -10,
                shadowRed: 0, shadowGreen: 10, shadowBlue: -10
            ),
        ])

        // Single undo reverts BOTH frames cleanly
        app.roll.undoAdjust()
        #expect(app.roll.frameEdits == originalEdits)
        #expect(!app.roll.canUndoAdjust)
    }

    @MainActor
    @Test("Zone color balance and lights/darks nudge, mixed state, zone reset, and sidecar round-trip")
    func zoneControlsSelectionAndSidecarRoundTrip() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 1000, c1: 2000),
            FrameBox(r0: 1100, c0: 0, r1: 2100, c1: 2000),
        ]
        app.roll.resetEditsToBoxCount()
        app.roll.selectFrame(index: 0, shift: false, command: false)

        #expect(!app.roll.selectionHasActiveColor(in: .highlights))
        #expect(!app.roll.selectionHasActiveColor(in: .shadows))

        app.roll.nudgeSelectedFrames(field: .highlightCyan, delta: 20)
        app.roll.nudgeSelectedFrames(field: .shadowMagenta, delta: -15)
        app.roll.nudgeSelectedFrames(field: .lights, delta: 50)
        app.roll.nudgeSelectedFrames(field: .darks, delta: -30)
        app.roll.nudgeSelectedFrames(field: .whites, delta: 40)
        app.roll.nudgeSelectedFrames(field: .blacks, delta: -25)
        #expect(app.roll.selectionHasActiveColor(in: .highlights))
        #expect(app.roll.selectionHasActiveColor(in: .shadows))
        #expect(app.roll.frameEdits[0].adjust.highlightRed == 20)
        #expect(app.roll.frameEdits[0].adjust.shadowGreen == -15)
        #expect(app.roll.frameEdits[0].adjust.lights == 50)
        #expect(app.roll.frameEdits[0].adjust.darks == -30)
        #expect(app.roll.frameEdits[0].adjust.whites == 40)
        #expect(app.roll.frameEdits[0].adjust.blacks == -25)

        // Multi-selection shows mixed state
        app.roll.selectedFrameIndices = [0, 1]
        app.roll.primarySelectedFrameIndex = 0
        #expect(app.roll.selectionFieldState(for: .lights) == .mixed(primary: 50))
        #expect(app.roll.selectionFieldState(for: .whites) == .mixed(primary: 40))
        #expect(app.roll.selectionFieldState(for: .blacks) == .mixed(primary: -25))
        #expect(app.roll.selectionFieldState(for: .highlightCyan) == .mixed(primary: 20))

        // Resetting highlights clears only highlights, preserving shadows and tone controls
        app.roll.resetSelectedColorZone(.highlights)
        #expect(!app.roll.selectionHasActiveColor(in: .highlights))
        #expect(app.roll.selectionHasActiveColor(in: .shadows))
        #expect(app.roll.frameEdits[0].adjust.lights == 50)
        #expect(app.roll.frameEdits[0].adjust.whites == 40)
        #expect(app.roll.frameEdits[0].adjust.blacks == -25)

        // Sidecar JSON round-trip preserves all new fields
        let rawURL = root.appendingPathComponent("test.raw")
        try Data(repeating: 0x33, count: 64).write(to: rawURL)
        let persisted = PersistedRollEdits(
            colorEngine: "psi3premium",
            colourLock: false,
            anchorBlackPoint: false,
            frames: app.roll.frameEdits
        )
        let encoded = try JSONEncoder().encode(persisted)
        let dict = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        try Sidecar.set(rawURL, section: .edits, value: dict)
        let loadedDict = try #require(Sidecar.getDict(rawURL, section: .edits))
        let loadedData = try JSONSerialization.data(withJSONObject: loadedDict)
        let loaded = try JSONDecoder().decode(PersistedRollEdits.self, from: loadedData)
        #expect(loaded.frames[0].adjust.lights == 50)
        #expect(loaded.frames[0].adjust.darks == -30)
        #expect(loaded.frames[0].adjust.whites == 40)
        #expect(loaded.frames[0].adjust.blacks == -25)
        #expect(loaded.frames[0].adjust.shadowGreen == -15)
        #expect(loaded.frames[0].adjust.highlightRed == 0)
    }

    @MainActor
    @Test("Auto Grade guard exits cleanly when no previewer is loaded")
    func autoGradeGuardExitsCleanlyWithoutPreviewer() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let app = AppState(paths: paths, configureSharedLogger: false)
        #expect(!app.roll.canAutoGrade)
        app.roll.autoGradeSelectedFrames()
        #expect(!app.roll.autoGrade.isAutoGrading)
    }

    @MainActor
    @Test("changeFilmKind updates Scratch Removal (useICE / effectivePreviewICE) for .bw, .bwc41, and restores lastIce for .c41")
    func changeFilmKindUpdatesScratchRemovalDefaults() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }

        let store = SettingsStore(paths: paths)
        var s = store.loadSettings()
        s.lastIce = true
        try store.saveSettings(s)

        let app = AppState(paths: paths, configureSharedLogger: false)
        #expect(app.roll.useICE == true)
        #expect(app.roll.effectivePreviewICE == false) // no roll meta with IR loaded yet

        app.roll.changeFilmKind(.bw)
        #expect(app.roll.film == .bw)
        #expect(app.roll.useICE == false)
        #expect(app.roll.effectivePreviewICE == false)

        app.roll.changeFilmKind(.bwc41)
        #expect(app.roll.film == .bwc41)
        #expect(app.roll.useICE == true)

        app.roll.changeFilmKind(.bw)
        #expect(app.roll.useICE == false)
        #expect(app.roll.effectivePreviewICE == false)

        app.roll.changeFilmKind(.c41)
        #expect(app.roll.film == .c41)
        #expect(app.roll.useICE == true)
    }

    @Test("AppSettings autoGradeFlavor defaults to .pakon and round-trips all 6 flavors")
    func autoGradeFlavorSettingsRoundTrip() throws {
        let (root, paths) = try makeTempPaths()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(paths: paths)

        // Missing key defaults to .pakon
        let partial = Data(#"{"lastFilm":"c41"}"#.utf8)
        let decodedPartial = try JSONDecoder().decode(AppSettings.self, from: partial)
        #expect(decodedPartial.autoGradeFlavor == "pakon")
        #expect(decodedPartial.resolvedAutoGradeFlavor == .pakon)

        // Unknown value falls back to .pakon
        let invalid = Data(#"{"autoGradeFlavor":"nonexistent_lab"}"#.utf8)
        let decodedInvalid = try JSONDecoder().decode(AppSettings.self, from: invalid)
        #expect(decodedInvalid.resolvedAutoGradeFlavor == .pakon)

        #expect(AutoGrade.Flavor.allCases.count == 6)
        for flavor in AutoGrade.Flavor.allCases {
            var s = store.loadSettings()
            s.autoGradeFlavor = flavor.rawValue
            try store.saveSettings(s)
            let reloaded = store.loadSettings()
            #expect(reloaded.autoGradeFlavor == flavor.rawValue)
            #expect(reloaded.resolvedAutoGradeFlavor == flavor)
        }
    }
}
