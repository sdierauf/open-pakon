import Foundation
import Observation
import CoreGraphics
import Testing
@testable import PakonCore
@testable import PakonCoreBase
@testable import PakonCoreScanner
import PakonImage
import PakonImageVision
import PakonSidecar
import PakonProto
import PakonTestFixtures
import PakonTestSupport

@Suite("Core Modernization & Concurrency")
struct CoreModernizationTests {
    @Test("CommandMenuState suppresses adjust/roll shortcuts when editing text while keeping text Undo/Redo")
    func commandMenuStateMatrix() {
        let editing = CommandMenuState(
            space: .adjust,
            isEditingText: true,
            isBusy: false,
            canUndoFrames: false,
            canRedoFrames: false,
            canUndoAdjust: false,
            canRedoAdjust: false,
            canAutoGradeRoll: true,
            hasBoxes: true,
            hasSelectedFrames: true,
            hasFrameEdits: true,
            hasSelectedEditsToReset: true,
            hasCopiedGrade: true
        )
        #expect(editing.canUndo)
        #expect(editing.canRedo)
        #expect(!editing.canAutoGrade)
        #expect(!editing.canAutoOrient)
        #expect(!editing.canResetSelection)
        #expect(!editing.canCopyGrade)
        #expect(!editing.canPasteGrade)
        #expect(!editing.canToggleSkip)
        #expect(editing.canToggleLabDirector)
        #expect(!editing.canRefreshWorkFolder)

        let adjustReady = CommandMenuState(
            space: .adjust,
            isEditingText: false,
            isBusy: false,
            canUndoFrames: false,
            canRedoFrames: false,
            canUndoAdjust: true,
            canRedoAdjust: false,
            canAutoGradeRoll: true,
            hasBoxes: true,
            hasSelectedFrames: true,
            hasFrameEdits: true,
            hasSelectedEditsToReset: true,
            hasCopiedGrade: true
        )
        #expect(adjustReady.canUndo)
        #expect(!adjustReady.canRedo)
        #expect(adjustReady.canAutoGrade)
        #expect(adjustReady.canAutoOrient)
        #expect(adjustReady.canResetSelection)
        #expect(adjustReady.canCopyGrade)
        #expect(adjustReady.canPasteGrade)
        #expect(adjustReady.canToggleSkip)

        let adjustBusy = CommandMenuState(
            space: .adjust,
            isEditingText: false,
            isBusy: true,
            canUndoFrames: false,
            canRedoFrames: false,
            canUndoAdjust: true,
            canRedoAdjust: false,
            canAutoGradeRoll: false,
            hasBoxes: true,
            hasSelectedFrames: true,
            hasFrameEdits: true,
            hasSelectedEditsToReset: true,
            hasCopiedGrade: true
        )
        #expect(!adjustBusy.canToggleSkip)

        let adjustNoEdits = CommandMenuState(
            space: .adjust,
            isEditingText: false,
            isBusy: false,
            canUndoFrames: false,
            canRedoFrames: false,
            canUndoAdjust: false,
            canRedoAdjust: false,
            canAutoGradeRoll: true,
            hasBoxes: true,
            hasSelectedFrames: true,
            hasFrameEdits: false,
            hasSelectedEditsToReset: false,
            hasCopiedGrade: false
        )
        #expect(!adjustNoEdits.canToggleSkip)

        let home = CommandMenuState(
            space: .home,
            isEditingText: false,
            isBusy: false,
            canUndoFrames: true,
            canRedoFrames: true,
            canUndoAdjust: true,
            canRedoAdjust: true,
            canAutoGradeRoll: true,
            hasBoxes: true,
            hasSelectedFrames: true,
            hasFrameEdits: true,
            hasCopiedGrade: true
        )
        #expect(home.canRefreshWorkFolder)
        #expect(!home.canUndo)
        #expect(!home.canAutoGrade)
        #expect(!home.canToggleSkip)

        let noSelection = CommandMenuState(
            space: .adjust,
            isEditingText: false,
            isBusy: false,
            canUndoFrames: false,
            canRedoFrames: false,
            canUndoAdjust: false,
            canRedoAdjust: false,
            canAutoGradeRoll: true,
            hasBoxes: true,
            hasSelectedFrames: false,
            hasFrameEdits: true,
            hasCopiedGrade: false
        )
        #expect(!noSelection.canAutoGrade)
        #expect(!noSelection.canToggleSkip)
    }

    @MainActor
    @Test("toggleSkipForSelection falls back to first selected frame when primary is nil or outside selection")
    func toggleSkipForSelectionPrimaryFallback() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-toggle-skip")
        defer { try? FileManager.default.removeItem(at: root) }
        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        roll.applyMockState(
            openedURL: root.appendingPathComponent("roll.raw"),
            meta: nil,
            previewStripImage: nil,
            boxes: [
                FrameBox(r0: 0, c0: 0, r1: 64, c1: 64),
                FrameBox(r0: 70, c0: 0, r1: 134, c1: 64),
                FrameBox(r0: 140, c0: 0, r1: 204, c1: 64),
            ],
            frameEdits: [FrameEdit(skip: false), FrameEdit(skip: true), FrameEdit(skip: true)],
            adjustImages: [:]
        )

        // Primary is nil, selected frame 2 is skipped -> toggling must unskip frame 2
        roll.selectedFrameIndices = [2]
        roll.primarySelectedFrameIndex = nil
        roll.toggleSkipForSelection()
        #expect(roll.frameEdits[2].skip == false)

        // Primary points outside selection (frame 0, not skipped), selected frame 1 is skipped -> must unskip frame 1
        roll.selectedFrameIndices = [1]
        roll.primarySelectedFrameIndex = 0
        roll.toggleSkipForSelection()
        #expect(roll.frameEdits[1].skip == false)
        #expect(roll.frameEdits[0].skip == false)

        // Multi-selection uses primary when inside selection
        roll.selectedFrameIndices = [0, 1]
        roll.primarySelectedFrameIndex = 1
        roll.toggleSkipForSelection()
        #expect(roll.frameEdits[0].skip == true)
        #expect(roll.frameEdits[1].skip == true)
    }

    @Test("AdjustFieldOps clamps, defaults, nudges, resets, and reports diffs accurately")
    func adjustFieldOpsRoundTrip() {
        var a = FrameEdit()
        var b = FrameEdit()
        #expect(AdjustFieldOps.changedFields(from: a, to: b).isEmpty)
        AdjustFieldOps.nudge(.saturation, by: 99, in: &b)
        #expect(b.adjust.saturation == 10)
        AdjustFieldOps.nudge(.whites, by: -999, in: &b)
        #expect(b.adjust.whites == -500)
        AdjustFieldOps.nudge(.sharpness, by: -999, in: &b)
        #expect(b.adjust.sharpness == 0)
        AdjustFieldOps.nudge(.clahe, by: 999, in: &b)
        #expect(b.adjust.clahe == 100)
        let diffs = AdjustFieldOps.changedFields(from: a, to: b)
        #expect(Set(diffs) == Set([.saturation, .whites, .sharpness, .clahe]))
        AdjustFieldOps.reset(.sharpness, in: &b)
        #expect(b.adjust.sharpness == FrameEdit.defaultSharpness)
        AdjustFieldOps.reset(.clahe, in: &b)
        #expect(b.adjust.clahe == FrameEdit.defaultClahe)
        AdjustFieldOps.reset(.saturation, in: &a)
        #expect(a.adjust.saturation == 0)
    }

    @Test("SidecarStore.flushAndWait cancels debounce timer and persists edits atomically")
    func sidecarStoreQuitFlushAtomicity() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-sidecar-flush")
        defer { try? FileManager.default.removeItem(at: dir) }
        let rawURL = dir.appendingPathComponent("test.raw")
        try Data([1, 2, 3, 4]).write(to: rawURL)

        let store = SidecarStore()
        let payload = PersistedRollEdits(
            colorEngine: ColorEngineKind.psi3.rawValue,
            dxFilmOverride: "Portra 400",
            dxIsoOverride: "400",
            frames: [FrameEdit(adjust: Adjust(red: 15, brightness: -20))]
        )
        store.scheduleEdits(url: rawURL, payload: payload, debounceSeconds: 60.0)
        #expect(store.flushAndWait(timeout: 2.0))

        let snap = store.readSnapshot(for: rawURL)
        let edits = try #require(snap.dict(for: .edits))
        #expect(edits["colorEngine"] as? String == ColorEngineKind.psi3.rawValue)
        #expect(edits["dxFilmOverride"] as? String == "Portra 400")
    }

    @MainActor
    @Test("AppState(configureSharedLogger: false) never mutates global AppLogger.shared.level")
    func loggerIsolation() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-logger-iso")
        defer { try? FileManager.default.removeItem(at: root) }
        let origLevel = AppLogger.shared.level
        let app = AppState(paths: paths, configureSharedLogger: false)
        app.settings.logLevel = LogLevel.debug.name
        app.saveSettings()
        #expect(AppLogger.shared.level == origLevel)
    }

    @MainActor
    @Test("Cross-roll async cancellation drops stale AutoGrade results from Roll A after switching to Roll B")
    func crossRollAsyncCancellation() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-cross-roll")
        defer { try? FileManager.default.removeItem(at: root) }

        let gate = AsyncGate()
        let rollA = paths.defaultWorkDir.appendingPathComponent("rollA.raw")
        let rollB = paths.defaultWorkDir.appendingPathComponent("rollB.raw")
        try Data(repeating: 0, count: 64).write(to: rollA)
        try Data(repeating: 0, count: 64).write(to: rollB)

        let settingsStore = SettingsStore(paths: paths)
        let roll = RollManager(
            paths: paths,
            settingsStore: settingsStore,
            autoGradeServices: AutoGradeServices(
                vision: MockVisionSemanticsProvider(),
                labDirector: MockLabDirectorClient()
            )
        )
        roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)]
        roll.frameEdits = [FrameEdit()]
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.previewer = FakeRollPreviewer(gate: { _ in gate.wait() })

        // Start Auto Grade on Roll A (blocks on gate)
        roll.autoGradeSelectedFrames()
        #expect(roll.autoGrade.isAutoGrading)
        #expect(gate.waitUntilEntered(timeout: 3.0))

        // Switch to Roll B while Roll A is still running
        roll.openRaw(rollB)
        #expect(!roll.autoGrade.isAutoGrading)
        #expect(roll.autoGrade.diagnoses.isEmpty)

        // Release Roll A's suspended previewer and wait deterministically for exit
        gate.release()
        #expect(gate.waitUntilExited(timeout: 3.0))
        await Task.yield()

        // Roll B must be completely untouched by stale Roll A completion
        #expect(roll.autoGrade.diagnoses.isEmpty)
        #expect(roll.autoGrade.lastResults.isEmpty)
        #expect(roll.frameEdits.isEmpty)
    }

    @MainActor
    @Test("ScannerManager enforces .bw -> scanIr = false, .bwc41 -> scanIr = true (flipping off returns to .bw), and .c41/.slide allow both")
    func scannerManagerBWEnforcesNoIR() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-scanner-bw")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        app.scanner.scanIr = true
        app.scanner.scanFilm = .bw
        #expect(!app.scanner.scanIr)
        app.scanner.scanIr = true
        #expect(!app.scanner.scanIr)

        // Chromogenic C-41 B&W (.bwc41) enables IR scratch removal
        app.scanner.scanFilm = .bwc41
        #expect(app.scanner.scanIr)
        // Turning IR off on .bwc41 transitions cleanly to silver .bw
        app.scanner.scanIr = false
        #expect(app.scanner.scanFilm == .bw)
        #expect(!app.scanner.scanIr)

        // .c41 and .slide support both IR on and IR off
        app.scanner.scanFilm = .c41
        app.scanner.scanIr = true
        #expect(app.scanner.scanIr)
        app.scanner.scanIr = false
        #expect(!app.scanner.scanIr)
        app.scanner.scanFilm = .slide
        app.scanner.scanIr = true
        #expect(app.scanner.scanIr)
    }

    @MainActor
    @Test("SettingsController isolates global defaults from active roll and persists atomically")
    func settingsControllerSeparation() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-settings-ctrl")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(paths: paths)
        let ctrl = SettingsController(store: store)
        var savedCount = 0
        ctrl.onSettingsSaved = { _ in savedCount += 1 }
        ctrl.update { s in
            s.lastFilm = "slide"
            s.lastFormat = "full"
            s.lastEngine = ColorEngineKind.psi3.rawValue
            s.lastIce = false
            s.audioCuesEnabled = false
        }
        #expect(savedCount == 1)
        #expect(ctrl.settings.filmKind == .slide)
        #expect(ctrl.settings.frameFormat == .full)
        #expect(ctrl.settings.colorEngine == .psi3)
        #expect(ctrl.settings.lastIce == false)

        // Attach a RollManager and mutate per-roll state; global defaults & disk must stay untouched.
        let roll = RollManager(paths: paths, settingsStore: store, settingsController: ctrl)
        roll.film = .bw
        roll.format = .half
        roll.engine = .psi24
        roll.useICE = true

        #expect(savedCount == 1)
        #expect(ctrl.settings.filmKind == .slide)
        #expect(ctrl.settings.frameFormat == .full)
        #expect(ctrl.settings.colorEngine == .psi3)
        #expect(ctrl.settings.lastIce == false)
        let reloaded = store.loadSettings()
        #expect(reloaded.filmKind == .slide)
        #expect(reloaded.frameFormat == .full)
        #expect(reloaded.colorEngine == .psi3)
        #expect(reloaded.lastIce == false)
        #expect(reloaded.audioCuesEnabled == false)
    }

    @MainActor
    @Test("RollManager remaps autoGrade anchorFrames/diagnoses/lastResults when deleting a frame box and reflects live commandMenuState")
    func rollManagerAutoGradeRemapAndCommandMenuState() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-ag-remap")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        let roll = app.roll
        let b0 = FrameBox(r0: 0, c0: 0, r1: 100, c1: 100)
        let b1 = FrameBox(r0: 120, c0: 0, r1: 220, c1: 100)
        let b2 = FrameBox(r0: 240, c0: 0, r1: 340, c1: 100)
        roll.boxes = [b0, b1, b2]
        roll.frameEdits = [FrameEdit(), FrameEdit(), FrameEdit()]
        roll.selectedBoxID = b1.id
        roll.selectedFrameIndices = [1]
        roll.primarySelectedFrameIndex = 1
        roll.autoGrade.anchorFrames = [0, 2]
        roll.autoGrade.diagnoses = [
            0: AutoGrade.AutoGradeDiagnosis(summary: "f0"),
            1: AutoGrade.AutoGradeDiagnosis(summary: "f1"),
            2: AutoGrade.AutoGradeDiagnosis(summary: "f2"),
        ]

        // Delete middle box (index 1): old index 2 must shift down to index 1
        roll.deleteSelectedBox()
        #expect(roll.boxes.count == 2)
        #expect(roll.autoGrade.anchorFrames == Set([0, 1]))
        #expect(roll.autoGrade.diagnoses[0]?.summary == "f0")
        #expect(roll.autoGrade.diagnoses[1]?.summary == "f2")
        #expect(roll.autoGrade.diagnoses[2] == nil)

        // AppState.commandMenuState reflects live AppState/RollManager state directly
        app.space = .adjust
        let menuState = app.commandMenuState
        #expect(menuState.space == .adjust)
        #expect(menuState.hasBoxes == true)
        #expect(menuState.hasSelectedFrames == true)
        #expect(menuState.hasFrameEdits == true)
    }

    @MainActor
    @Test("Headless AutoGradeServices doubles drive RollManager auto-grade, tap-balance, auto-orient, and Lab Director end-to-end")
    func headlessServiceDoublesIntegration() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-doubles")
        defer { try? FileManager.default.removeItem(at: root) }

        @MainActor
        func waitUntil(timeout: TimeInterval = 5.0, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        let services = AutoGradeServices(
            vision: MockVisionSemanticsProvider(),
            tapSegmenter: MockTapSegmenter(result: TapSegmentResult(
                mask: [Float](repeating: 1, count: 16),
                maskWidth: 4,
                maskHeight: 4,
                coverageFraction: 0.5,
                meanRGB: [0.5, 0.5, 0.5],
                redOffset: 12,
                greenOffset: 0,
                blueOffset: -12,
                meanLuma: 0.5,
                exposureNote: "Mock",
                backend: .bilateralOklabFallback
            )),
            autoOrienter: MockAutoOrienter(suggestion: AutoOrientSuggestion(
                quarterTurnsCW: 1,
                confidence: 0.95,
                reason: "Mock"
            )),
            labDirector: MockLabDirectorClient(
                directive: AutoGrade.DirectorRollDirective(
                    summary: "Mock directive",
                    redDelta: 15,
                    contrastDelta: 10,
                    usedAppleIntelligence: true,
                    confidence: 0.9
                )
            )
        )
        let store = SettingsStore(paths: paths)
        let roll = RollManager(paths: paths, settingsStore: store, autoGradeServices: services)
        roll.film = .c41
        roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)]
        roll.frameEdits = [FrameEdit()]
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.previewer = FakeRollPreviewer()

        // 1. Auto-grade selected frame end-to-end
        roll.autoGradeSelectedFrames()
        #expect(await waitUntil { !roll.autoGrade.isAutoGrading && roll.autoGrade.diagnoses[0] != nil })
        #expect(roll.autoGrade.lastResults[0] != nil)

        // 2. Tap-to-balance drives MockTapSegmenter and shifts frame adjust
        let beforeRed = roll.frameEdits[0].adjust.red
        let beforeBlue = roll.frameEdits[0].adjust.blue
        roll.tapToBalanceRegion(at: CGPoint(x: 0.5, y: 0.5), frameIndex: 0)
        #expect(await waitUntil { !roll.autoGrade.isSegmentingTapTarget })
        #expect(roll.frameEdits[0].adjust.red == beforeRed + 12)
        #expect(roll.frameEdits[0].adjust.blue == beforeBlue - 12)

        // 3. Auto-orient drives MockAutoOrienter and rotates frame +90°
        roll.autoOrientSelectedFrames()
        #expect(await waitUntil { roll.frameEdits[0].orient.rotate == 90 })

        // 4. Lab Director drives MockLabDirectorClient off-main and applies directive deltas
        let redBeforeLD = roll.frameEdits[0].adjust.red
        let contrastBeforeLD = roll.frameEdits[0].adjust.contrast
        roll.submitLabDirectorPrompt("Warm shadows")
        #expect(await waitUntil { !roll.autoGrade.isRunningLabDirector })
        #expect(roll.autoGrade.lastLabDirectorNote?.summary == "Mock directive")
        #expect(roll.frameEdits[0].adjust.red == redBeforeLD + 15)
        #expect(roll.frameEdits[0].adjust.contrast == contrastBeforeLD + 10)
    }

    @MainActor
    @Test("UX invariants: Original auto-exit on edit, non-interrupting completeScan, commandMenuState text/sheet guards, space-busy scoping")
    func uxBehavioralInvariants() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-ux-inv")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        let roll = app.roll

        // 1. Editing clears Original (Space) so users never edit blind behind a frozen preview
        roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)]
        roll.frameEdits = [FrameEdit()]
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.setShowOriginal(true)
        #expect(roll.showOriginal)
        roll.applyEditToSelection { $0.adjust.red = 25 }
        #expect(!roll.showOriginal)

        // 2. completeScan while on .adjust never hijacks space or clears active roll
        let scanURL = paths.defaultWorkDir.appendingPathComponent("roll-b.raw")
        app.settings.batchScanStayInScan = false
        app.space = .adjust
        app.completeScan(scanURL)
        #expect(app.space == .adjust)
        #expect(app.completedScanNotice == scanURL)
        app.dismissCompletedScanNotice()
        #expect(app.completedScanNotice == nil)

        // 3. commandMenuState keeps Undo/Redo enabled while editing text
        app.space = .adjust
        app.isEditingText = true
        #expect(app.commandMenuState.canUndo)
        #expect(app.commandMenuState.canRedo)
        app.isEditingText = false

        // 4. AppState scopes space busy indicators by active roll phase
        app.roll.setActivityPhase(.prescanning)
        #expect(app.rollBusyTitle == "PRESCAN / PROCESSING")
        #expect(app.isSpaceBusy(.frames))
        #expect(!app.isSpaceBusy(.adjust))
        app.roll.setActivityPhase(.preparingPreviews)
        #expect(app.rollBusyTitle == "PREPARING PREVIEWS")
        #expect(!app.isSpaceBusy(.frames))
        #expect(app.isSpaceBusy(.adjust))
        app.roll.setActivityPhase(.idle)

        // 5. Export error isolation
        roll.export.clearExportError()
        #expect(roll.export.lastExportError == nil)

        // 6. FrameUndoSnapshot round-trips format & rollEdgeInset
        let snap = FrameUndoSnapshot(boxes: roll.boxes, frameEdits: roll.frameEdits, selectedBoxIndex: 0, format: .pano, rollEdgeInset: 12)
        #expect(snap.format == .pano && snap.rollEdgeInset == 12)
    }

    @MainActor
    @Test("Round 2 UX regressions: nudge->undo->nudge stays undoable, reframeForFormat undo reverts format, and failed planar open keeps active roll clean")
    func round2UndoAndPlanarIsolation() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-r2-ux")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        let roll = app.roll

        // 1. Nudge -> immediate Undo -> immediate Nudge must record a fresh undo snapshot
        roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 1000, c1: 2000)]
        roll.frameEdits = [FrameEdit()]
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0

        roll.nudgeSelectedFrames(field: .density, delta: 25)
        #expect(roll.frameEdits[0].adjust.brightness == 25)
        #expect(roll.canUndoAdjust)

        roll.undoAdjust()
        #expect(roll.frameEdits[0].adjust.brightness == 0)
        #expect(!roll.canUndoAdjust)

        roll.nudgeSelectedFrames(field: .density, delta: 25)
        #expect(roll.frameEdits[0].adjust.brightness == 25)
        #expect(roll.canUndoAdjust)

        roll.undoAdjust()
        #expect(roll.frameEdits[0].adjust.brightness == 0)

        // 2. reframeForFormat captures OLD format so Undo reverts both format & sidecar
        let ribbonURL = paths.tempDir.appendingPathComponent("tiny_ribbon.npy")
        let img = ImageU16(rows: 200, cols: 120, channels: 3, data: [UInt16](repeating: 10_000, count: 200 * 120 * 3))
        try Npy.writeImageU16(ribbonURL, img)
        let rawURL = paths.defaultWorkDir.appendingPathComponent("fmt-undo-test.raw")
        try Data(repeating: 0, count: 64).write(to: rawURL)
        roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: RollMeta(
                ribbon: ribbonURL,
                ir: false,
                rows: 200,
                cols: 120,
                previewScale: 1,
                previewRows: 200,
                previewCols: 120,
                dmin: [1.0, 1.0, 1.0],
                boxes: [[10, 0, 190, 120]],
                oem: false,
                preview: paths.tempDir.appendingPathComponent("preview.jpg")
            ),
            previewStripImage: nil,
            boxes: [FrameBox(r0: 10, c0: 0, r1: 190, c1: 120)],
            frameEdits: [FrameEdit()],
            adjustImages: [:],
            exportedFrames: [],
            exportedOrderDir: nil,
            contactSheetURL: nil
        )
        roll.format = .full
        roll.reframeForFormat(.pano)
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline && roll.isBusy {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(!roll.isBusy)
        #expect(roll.format == .pano)
        #expect(roll.canUndoFrames)

        roll.undoFrames()
        #expect(roll.format == .full)
        _ = roll.flushPendingSidecarWritesAndWait(timeout: 2.0)
        let savedFormat = Sidecar.readAll(rawURL)[.format] as? String
        #expect(savedFormat == FrameFormat.full.rawValue)

        // 3. Failing openPlanarFolder while a roll is already active must NOT pollute roll.lastError
        let emptyDir = root.appendingPathComponent("empty-planar")
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        roll.clearLastError()
        roll.openPlanarFolder(emptyDir)
        #expect(roll.openedURL == rawURL)
        #expect(roll.lastError == nil)

        // 4. Cross-frame nudge must NOT coalesce across different frames
        roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 100, c1: 120),
            FrameBox(r0: 100, c0: 0, r1: 200, c1: 120)
        ]
        roll.frameEdits = [FrameEdit(), FrameEdit()]
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.nudgeSelectedFrames(field: .density, delta: 25)
        roll.selectedFrameIndices = [1]
        roll.primarySelectedFrameIndex = 1
        roll.nudgeSelectedFrames(field: .density, delta: 25)
        roll.undoAdjust()
        #expect(roll.frameEdits[0].adjust.brightness == 25)
        #expect(roll.frameEdits[1].adjust.brightness == 0)
        roll.undoAdjust()
        #expect(roll.frameEdits[0].adjust.brightness == 0)

        // 5. Clamped no-op nudge must NOT suppress undo for an immediate reverse nudge
        let app2 = AppState(paths: paths, configureSharedLogger: false)
        let r2 = app2.roll
        r2.boxes = [FrameBox(r0: 0, c0: 0, r1: 100, c1: 120)]
        var maxEdit = FrameEdit()
        maxEdit.adjust.brightness = 500
        r2.frameEdits = [maxEdit]
        r2.selectedFrameIndices = [0]
        r2.primarySelectedFrameIndex = 0
        r2.nudgeSelectedFrames(field: .density, delta: 25) // clamped no-op
        #expect(!r2.canUndoAdjust)
        r2.nudgeSelectedFrames(field: .density, delta: -25) // reverse nudge
        #expect(r2.frameEdits[0].adjust.brightness == 475)
        #expect(r2.canUndoAdjust)
        r2.undoAdjust()
        #expect(r2.frameEdits[0].adjust.brightness == 500)

        // 6. reframeForFormat reverts format on autoframe failure (missing ribbon)
        let badRaw = paths.defaultWorkDir.appendingPathComponent("missing-ribbon.raw")
        try Data(repeating: 0, count: 16).write(to: badRaw)
        r2.applyMockState(
            openedURL: badRaw,
            inferredFilm: .c41,
            meta: RollMeta(
                ribbon: paths.tempDir.appendingPathComponent("does_not_exist.npy"),
                ir: false,
                rows: 200,
                cols: 120,
                previewScale: 1,
                previewRows: 200,
                previewCols: 120,
                dmin: [1.0, 1.0, 1.0],
                boxes: [[10, 0, 190, 120]],
                oem: false,
                preview: paths.tempDir.appendingPathComponent("missing_preview.jpg")
            ),
            previewStripImage: nil,
            boxes: [FrameBox(r0: 10, c0: 0, r1: 190, c1: 120)],
            frameEdits: [FrameEdit()],
            adjustImages: [:],
            exportedFrames: [],
            exportedOrderDir: nil,
            contactSheetURL: nil
        )
        r2.format = .full
        r2.reframeForFormat(.pano)
        let revDeadline = Date().addingTimeInterval(5.0)
        while Date() < revDeadline && r2.isBusy {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(!r2.isBusy)
        #expect(r2.format == .full)
        #expect(r2.lastError != nil)
    }

    @MainActor
    @Test("Lab Director live telemetry detects magenta/warm casts and Before/After toggle swaps displayImage cleanly")
    func labDirectorBeforeAfterAndLiveTelemetry() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-ld-ba")
        defer { try? FileManager.default.removeItem(at: root) }

        func solidCGImage(r: UInt8, g: UInt8, b: UInt8, width: Int = 64, height: Int = 48) -> CGImage {
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for i in 0..<(width * height) {
                bytes[i * 4] = r
                bytes[i * 4 + 1] = g
                bytes[i * 4 + 2] = b
                bytes[i * 4 + 3] = 255
            }
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            return CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: cs,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )!
        }

        // 1. Live telemetry detects magenta + warm cast in midtones & highlights
        let magentaWarmMid = solidCGImage(r: 200, g: 120, b: 145)
        let magentaWarmHi = solidCGImage(r: 235, g: 185, b: 205)
        let tel = try #require(RollManager.measureLiveFrameTelemetry(from: [magentaWarmMid, magentaWarmHi]))
        #expect(tel.midCast.g < -0.02)
        #expect(tel.hiCast.g < -0.015)

        // 2. Before / After compare lifecycle
        let beforeImg = solidCGImage(r: 180, g: 110, b: 130)
        let afterImg = solidCGImage(r: 140, g: 140, b: 140)
        let services = AutoGradeServices(
            vision: MockVisionSemanticsProvider(),
            tapSegmenter: MockTapSegmenter(result: TapSegmentResult(
                mask: [Float](repeating: 1, count: 16),
                maskWidth: 4,
                maskHeight: 4,
                coverageFraction: 0.5,
                meanRGB: [0.5, 0.5, 0.5],
                redOffset: 0,
                greenOffset: 0,
                blueOffset: 0,
                meanLuma: 0.5,
                exposureNote: "Mock",
                backend: .bilateralOklabFallback
            )),
            autoOrienter: MockAutoOrienter(suggestion: AutoOrientSuggestion(
                quarterTurnsCW: 0,
                confidence: 0.5,
                reason: "Mock"
            )),
            labDirector: MockLabDirectorClient(
                directive: AutoGrade.DirectorRollDirective(
                    summary: "Removed magenta cast",
                    redDelta: -80,
                    greenDelta: 110,
                    blueDelta: 30,
                    usedAppleIntelligence: false,
                    confidence: 0.9
                )
            )
        )
        let store = SettingsStore(paths: paths)
        let roll = RollManager(paths: paths, settingsStore: store, autoGradeServices: services)
        roll.autoGrade.useLabDirector = false
        roll.applyMockState(
            openedURL: nil,
            inferredFilm: .c41,
            meta: nil,
            previewStripImage: nil,
            boxes: [FrameBox(r0: 0, c0: 0, r1: 100, c1: 100)],
            frameEdits: [FrameEdit()],
            adjustImages: [0: beforeImg]
        )

        roll.submitLabDirectorPrompt("too magenta")
        #expect(roll.autoGrade.hasLabDirectorCompare)
        #expect(!roll.autoGrade.isShowingLabDirectorBefore)
        #expect(roll.autoGrade.lastLabDirectorNote?.appliedDeltaBadges.contains("M/G +11") == true)

        // Simulate refreshed after image and toggle Before / After
        roll.adjustImages[0] = afterImg
        #expect(roll.displayImage(for: 0) === afterImg)

        roll.setShowOriginal(true)
        roll.toggleLabDirectorBefore()
        #expect(roll.autoGrade.isShowingLabDirectorBefore)
        #expect(!roll.showOriginal)
        #expect(roll.displayImage(for: 0) === beforeImg)

        roll.toggleLabDirectorBefore()
        #expect(!roll.autoGrade.isShowingLabDirectorBefore)
        #expect(roll.displayImage(for: 0) === afterImg)

        // Manual edit clears Lab Director compare state
        roll.applyEditToSelection { $0.adjust.brightness += 10 }
        #expect(!roll.autoGrade.hasLabDirectorCompare)
        #expect(!roll.autoGrade.isShowingLabDirectorBefore)

        // Re-run and verify Undo clears compare state
        roll.adjustImages[0] = beforeImg
        roll.submitLabDirectorPrompt("too magenta")
        #expect(roll.autoGrade.hasLabDirectorCompare)
        roll.undoAdjust()
        #expect(!roll.autoGrade.hasLabDirectorCompare)
        #expect(!roll.autoGrade.isShowingLabDirectorBefore)
    }

    @MainActor
    @Test("Progressive per-frame Lab Director updates 3 frames distinctly with 1-step Undo and full Before/After compare")
    func labDirectorPerFrameProgressiveMultiFrame() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-ld-perframe")
        defer { try? FileManager.default.removeItem(at: root) }

        @MainActor
        func waitUntil(timeout: TimeInterval = 5.0, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        final class CaptureBox: @unchecked Sendable {
            private let lock = NSLock()
            var seen: [Int: Adjust] = [:]
            var anchors: [Int: String?] = [:]
            func record(idx: Int, adjust: Adjust, anchor: String?) {
                lock.lock()
                seen[idx] = adjust
                anchors[idx] = anchor
                lock.unlock()
            }
        }
        let capture = CaptureBox()

        let mock = MockLabDirectorClient(
            avail: .available,
            perFrameHandler: { _, fCtx in
                capture.record(idx: fCtx.frameIndex, adjust: fCtx.currentAdjust, anchor: fCtx.previousFrameAnchor)
                let greenShift = (fCtx.frameIndex + 1) * 20
                return AutoGrade.DirectorRollDirective(
                    summary: "Frame #\(fCtx.frameNumber) +\(greenShift)G",
                    redDelta: -greenShift / 2,
                    greenDelta: greenShift,
                    blueDelta: -greenShift / 2,
                    usedAppleIntelligence: true,
                    confidence: 0.9
                )
            }
        )

        let store = SettingsStore(paths: paths)
        let roll = RollManager(
            paths: paths,
            settingsStore: store,
            autoGradeServices: AutoGradeServices(labDirector: mock)
        )
        roll.film = .c41
        roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 64, c1: 64),
            FrameBox(r0: 70, c0: 0, r1: 134, c1: 64),
            FrameBox(r0: 140, c0: 0, r1: 204, c1: 64),
        ]
        let adj0 = Adjust(red: 5, whites: 10)
        let adj1 = Adjust(green: -10, blacks: -15)
        let adj2 = Adjust(blue: 20, sharpness: 18)
        roll.frameEdits = [FrameEdit(adjust: adj0), FrameEdit(adjust: adj1), FrameEdit(adjust: adj2)]
        roll.selectedFrameIndices = [0, 1, 2]
        roll.primarySelectedFrameIndex = 0
        roll.previewer = FakeRollPreviewer()

        let before0 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 150, g: 100, b: 150)))
        let before1 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 130, g: 120, b: 130)))
        let before2 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 110, g: 140, b: 150)))
        let after0 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 125, g: 125, b: 125)))
        let after1 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 120, g: 125, b: 120)))
        let after2 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 115, g: 125, b: 120)))
        roll.adjustImages = [0: before0, 1: before1, 2: before2]

        roll.submitLabDirectorPrompt("fix casts across all frames")
        #expect(await waitUntil { !roll.autoGrade.isRunningLabDirector })

        // Verify distinct currentAdjust passed per frame and compact delta-only session anchor forwarded
        #expect(capture.seen[0] == adj0)
        #expect(capture.seen[1] == adj1)
        #expect(capture.seen[2] == adj2)
        #expect(capture.anchors[0] == .some(nil))
        #expect(capture.anchors[1]??.contains("Frame #1:") == true)
        #expect(capture.anchors[1]??.contains("M/G +2") == true)
        #expect(capture.anchors[1]??.contains("+20G") == false)
        #expect(capture.anchors[2]??.contains("Frame #2:") == true)

        // Verify distinct updatedAdjust per frame
        #expect(roll.frameEdits[0].adjust.green == 20)
        #expect(roll.frameEdits[1].adjust.green == 30)
        #expect(roll.frameEdits[2].adjust.green == 60)
        #expect(roll.frameEdits[0].adjust.whites == 10)
        #expect(roll.frameEdits[1].adjust.blacks == -15)
        #expect(roll.frameEdits[2].adjust.sharpness == 18)
        #expect(roll.autoGrade.labDirectorCompletedCount == 3)
        #expect(roll.autoGrade.labDirectorTotalCount == 3)
        #expect(roll.autoGrade.labDirectorActiveFrameNumber == nil)

        // Verify Before / After swaps all 3 frames cleanly
        roll.adjustImages = [0: after0, 1: after1, 2: after2]
        #expect(roll.autoGrade.hasLabDirectorCompare)
        roll.toggleLabDirectorBefore()
        #expect(roll.displayImage(for: 0) === before0)
        #expect(roll.displayImage(for: 1) === before1)
        #expect(roll.displayImage(for: 2) === before2)
        roll.toggleLabDirectorBefore()
        #expect(roll.displayImage(for: 0) === after0)
        #expect(roll.displayImage(for: 1) === after1)
        #expect(roll.displayImage(for: 2) === after2)

        // Verify single Undo reverts ALL 3 frames in one step
        roll.undoAdjust()
        #expect(roll.frameEdits[0].adjust == adj0)
        #expect(roll.frameEdits[1].adjust == adj1)
        #expect(roll.frameEdits[2].adjust == adj2)
        #expect(!roll.autoGrade.hasLabDirectorCompare)
    }

    @MainActor
    @Test("Lab Director mid-batch cancel keeps frame 1 with 1-step Undo and Before/After intact")
    func labDirectorMidBatchCancel() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-ld-cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        @MainActor
        func waitUntil(timeout: TimeInterval = 5.0, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        let frame2Gate = AsyncGate()
        let mock = MockLabDirectorClient(
            avail: .available,
            perFrameHandler: { _, fCtx in
                if fCtx.frameIndex == 1 {
                    frame2Gate.wait()
                }
                return AutoGrade.DirectorRollDirective(
                    summary: "Adjusted #\(fCtx.frameNumber)",
                    greenDelta: 40,
                    usedAppleIntelligence: true,
                    confidence: 0.85
                )
            }
        )

        let store = SettingsStore(paths: paths)
        let roll = RollManager(
            paths: paths,
            settingsStore: store,
            autoGradeServices: AutoGradeServices(labDirector: mock)
        )
        roll.film = .c41
        roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 64, c1: 64),
            FrameBox(r0: 70, c0: 0, r1: 134, c1: 64),
            FrameBox(r0: 140, c0: 0, r1: 204, c1: 64),
        ]
        roll.frameEdits = [FrameEdit(), FrameEdit(), FrameEdit()]
        roll.selectedFrameIndices = [0, 1, 2]
        roll.primarySelectedFrameIndex = 0
        let before0 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 150, g: 100, b: 150)))
        roll.adjustImages = [0: before0]

        roll.submitLabDirectorPrompt("clean magenta across all frames")
        let entered = await Task.detached { frame2Gate.waitUntilEntered(timeout: 3.0) }.value
        #expect(entered)
        #expect(await waitUntil { roll.autoGrade.labDirectorCompletedCount == 1 })
        #expect(roll.frameEdits[0].adjust.green == 40)
        #expect(roll.autoGrade.hasLabDirectorCompare)

        roll.cancelLabDirector()
        #expect(!roll.autoGrade.isRunningLabDirector)
        #expect(roll.autoGrade.labDirectorActiveFrameNumber == nil)
        #expect(roll.autoGrade.lastLabDirectorNote?.summary.contains("Cancelled after 1 / 3") == true)

        // Release blocked frame 2 and verify stale result is dropped
        frame2Gate.release()
        let exited = await Task.detached { frame2Gate.waitUntilExited(timeout: 3.0) }.value
        #expect(exited)
        await Task.yield()
        try? await Task.sleep(nanoseconds: 50_000_000)

        #expect(roll.frameEdits[0].adjust.green == 40)
        #expect(roll.frameEdits[1].adjust.green == 0)
        #expect(roll.frameEdits[2].adjust.green == 0)
        #expect(roll.autoGrade.hasLabDirectorCompare)
        #expect(roll.canUndoAdjust)

        roll.undoAdjust()
        #expect(roll.frameEdits[0].adjust.green == 0)
        #expect(!roll.autoGrade.hasLabDirectorCompare)
    }

    @MainActor
    @Test("Lab Director skips frame manually edited mid-batch without clobbering user edit")
    func labDirectorSkipsManualEditMidBatch() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-ld-manual-race")
        defer { try? FileManager.default.removeItem(at: root) }

        @MainActor
        func waitUntil(timeout: TimeInterval = 5.0, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        let frame2Gate = AsyncGate()
        let mock = MockLabDirectorClient(
            avail: .available,
            perFrameHandler: { _, fCtx in
                if fCtx.frameIndex == 1 {
                    frame2Gate.wait()
                }
                return AutoGrade.DirectorRollDirective(
                    summary: "AI #\(fCtx.frameNumber)",
                    greenDelta: 45,
                    usedAppleIntelligence: true,
                    confidence: 0.9
                )
            }
        )

        let store = SettingsStore(paths: paths)
        let roll = RollManager(
            paths: paths,
            settingsStore: store,
            autoGradeServices: AutoGradeServices(labDirector: mock)
        )
        roll.film = .c41
        roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 64, c1: 64),
            FrameBox(r0: 70, c0: 0, r1: 134, c1: 64),
            FrameBox(r0: 140, c0: 0, r1: 204, c1: 64),
        ]
        roll.frameEdits = [FrameEdit(), FrameEdit(), FrameEdit()]
        roll.selectedFrameIndices = [0, 1, 2]
        roll.primarySelectedFrameIndex = 0

        roll.submitLabDirectorPrompt("fix all frames")
        let entered = await Task.detached { frame2Gate.waitUntilEntered(timeout: 3.0) }.value
        #expect(entered)
        #expect(await waitUntil { roll.autoGrade.labDirectorCompletedCount == 1 })

        // User manually edits frame 2 while frame 2's AI inference is in flight
        roll.selectedFrameIndices = [1]
        roll.primarySelectedFrameIndex = 1
        roll.applyEditToSelection { $0.adjust.brightness = 77; $0.adjust.green = -12 }

        frame2Gate.release()
        let exited = await Task.detached { frame2Gate.waitUntilExited(timeout: 3.0) }.value
        #expect(exited)
        #expect(await waitUntil { !roll.autoGrade.isRunningLabDirector })

        #expect(roll.frameEdits[0].adjust.green == 45)
        // Frame 2 keeps user's manual edit untouched
        #expect(roll.frameEdits[1].adjust.brightness == 77)
        #expect(roll.frameEdits[1].adjust.green == -12)
        // Frame 3 still gets AI update
        #expect(roll.frameEdits[2].adjust.green == 45)
        #expect(roll.autoGrade.lastLabDirectorNote?.summary.contains("skipped") == true)
    }

    @MainActor
    @Test("undoAdjust mid-batch cancels active Lab Director batch without leaving stale mutations or Before images")
    func labDirectorUndoMidBatchCancelsCleanly() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-ld-undo-mid")
        defer { try? FileManager.default.removeItem(at: root) }

        @MainActor
        func waitUntil(timeout: TimeInterval = 5.0, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        let frame2Gate = AsyncGate()
        let mock = MockLabDirectorClient(
            avail: .available,
            perFrameHandler: { _, fCtx in
                if fCtx.frameIndex == 1 { frame2Gate.wait() }
                return AutoGrade.DirectorRollDirective(
                    summary: "AI #\(fCtx.frameNumber)",
                    greenDelta: 40,
                    usedAppleIntelligence: true,
                    confidence: 0.9
                )
            }
        )
        let store = SettingsStore(paths: paths)
        let roll = RollManager(paths: paths, settingsStore: store, autoGradeServices: AutoGradeServices(labDirector: mock))
        roll.film = .c41
        roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 64, c1: 64),
            FrameBox(r0: 70, c0: 0, r1: 134, c1: 64),
            FrameBox(r0: 140, c0: 0, r1: 204, c1: 64),
        ]
        roll.frameEdits = [FrameEdit(), FrameEdit(), FrameEdit()]
        roll.selectedFrameIndices = [0, 1, 2]
        roll.primarySelectedFrameIndex = 0
        let before0 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 160, g: 100, b: 160)))
        roll.adjustImages = [0: before0]

        roll.submitLabDirectorPrompt("fix all frames")
        #expect(await Task.detached { frame2Gate.waitUntilEntered(timeout: 3.0) }.value)
        #expect(await waitUntil { roll.autoGrade.labDirectorCompletedCount == 1 })
        #expect(roll.frameEdits[0].adjust.green == 40)
        #expect(roll.autoGrade.hasLabDirectorCompare)

        // Calling undoAdjust() mid-batch must cancel active batch and revert Frame 1 cleanly
        roll.undoAdjust()
        #expect(!roll.autoGrade.isRunningLabDirector)
        #expect(roll.frameEdits[0].adjust.green == 0)
        #expect(!roll.autoGrade.hasLabDirectorCompare)
        #expect(roll.labDirectorBeforeImages.isEmpty)

        // Release blocked frame 2 and confirm stale frames never land or resurrect Before images
        frame2Gate.release()
        #expect(await Task.detached { frame2Gate.waitUntilExited(timeout: 3.0) }.value)
        try? await Task.sleep(nanoseconds: 50_000_000)

        #expect(roll.frameEdits[0].adjust.green == 0)
        #expect(roll.frameEdits[1].adjust.green == 0)
        #expect(roll.frameEdits[2].adjust.green == 0)
        #expect(!roll.autoGrade.hasLabDirectorCompare)
        #expect(roll.labDirectorBeforeImages.isEmpty)
    }

    @MainActor
    @Test("Frame 3 completing after manual edit on Frame 2 does not resurrect cleared Before image for Frame 1 and isolates Undo steps")
    func labDirectorCompareAndUndoIsolationAfterManualEdit() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-ld-epoch-iso")
        defer { try? FileManager.default.removeItem(at: root) }

        @MainActor
        func waitUntil(timeout: TimeInterval = 5.0, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        let frame2Gate = AsyncGate()
        let mock = MockLabDirectorClient(
            avail: .available,
            perFrameHandler: { _, fCtx in
                if fCtx.frameIndex == 1 { frame2Gate.wait() }
                return AutoGrade.DirectorRollDirective(
                    summary: "AI #\(fCtx.frameNumber)",
                    greenDelta: (fCtx.frameIndex + 1) * 15,
                    usedAppleIntelligence: true,
                    confidence: 0.9
                )
            }
        )
        let store = SettingsStore(paths: paths)
        let roll = RollManager(paths: paths, settingsStore: store, autoGradeServices: AutoGradeServices(labDirector: mock))
        roll.film = .c41
        roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 64, c1: 64),
            FrameBox(r0: 70, c0: 0, r1: 134, c1: 64),
            FrameBox(r0: 140, c0: 0, r1: 204, c1: 64),
        ]
        roll.frameEdits = [FrameEdit(), FrameEdit(), FrameEdit()]
        roll.selectedFrameIndices = [0, 1, 2]
        roll.primarySelectedFrameIndex = 0
        let before0 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 160, g: 100, b: 160)))
        let before1 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 140, g: 110, b: 140)))
        let before2 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 120, g: 100, b: 150)))
        roll.adjustImages = [0: before0, 1: before1, 2: before2]

        roll.submitLabDirectorPrompt("fix all frames")
        #expect(await Task.detached { frame2Gate.waitUntilEntered(timeout: 3.0) }.value)
        #expect(await waitUntil { roll.autoGrade.labDirectorCompletedCount == 1 })
        #expect(roll.labDirectorBeforeImages[0] === before0)

        // Manual edit on Frame 2 clears compare state and pushes user's own undo step
        roll.selectedFrameIndices = [1]
        roll.primarySelectedFrameIndex = 1
        roll.applyEditToSelection { $0.adjust.brightness = 88 }
        #expect(roll.labDirectorBeforeImages.isEmpty)
        #expect(!roll.autoGrade.hasLabDirectorCompare)

        frame2Gate.release()
        #expect(await Task.detached { frame2Gate.waitUntilExited(timeout: 3.0) }.value)
        #expect(await waitUntil { !roll.autoGrade.isRunningLabDirector })

        // Cleared before0 must NOT be resurrected; only before2 belongs to the post-edit compare epoch
        #expect(roll.labDirectorBeforeImages[0] == nil)
        #expect(roll.labDirectorBeforeImages[1] == nil)
        #expect(roll.labDirectorBeforeImages[2] === before2)
        #expect(roll.autoGrade.hasLabDirectorCompare)

        // Undo step 1 reverts Frame 3 ONLY (manual edit on Frame 2 and Frame 1 AI stay intact)
        roll.undoAdjust()
        #expect(roll.frameEdits[2].adjust.green == 0)
        #expect(roll.frameEdits[1].adjust.brightness == 88)
        #expect(roll.frameEdits[0].adjust.green == 15)

        // Undo step 2 reverts manual edit on Frame 2 ONLY (Frame 1 AI stays intact)
        roll.undoAdjust()
        #expect(roll.frameEdits[1].adjust.brightness == 0)
        #expect(roll.frameEdits[0].adjust.green == 15)

        // Undo step 3 reverts Frame 1 AI
        roll.undoAdjust()
        #expect(roll.frameEdits[0].adjust.green == 0)
    }

    @MainActor
    @Test("Deleting or reordering boxes cancels active Lab Director batch and remaps labDirectorBeforeImages")
    func labDirectorBoxDeleteAndReorderCancelAndRemap() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-ld-box-cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        @MainActor
        func waitUntil(timeout: TimeInterval = 5.0, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        // 1. Remap check when idle: deleting box 1 shifts before2 -> before1
        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        let b0 = FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)
        let b1 = FrameBox(r0: 70, c0: 0, r1: 134, c1: 64)
        let b2 = FrameBox(r0: 140, c0: 0, r1: 204, c1: 64)
        let img0 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 150, g: 100, b: 150)))
        let img2 = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 100, g: 150, b: 150)))
        roll.boxes = [b0, b1, b2]
        roll.frameEdits = [FrameEdit(), FrameEdit(), FrameEdit()]
        roll.labDirectorBeforeImages = [0: img0, 2: img2]
        roll.autoGrade.hasLabDirectorCompare = true
        roll.selectedBoxID = b1.id
        roll.deleteSelectedBox()
        #expect(roll.labDirectorBeforeImages[0] === img0)
        #expect(roll.labDirectorBeforeImages[1] === img2)
        #expect(roll.labDirectorBeforeImages[2] == nil)
        #expect(roll.autoGrade.hasLabDirectorCompare)

        // 2. Deleting a box mid-batch cancels active Lab Director run cleanly
        let gate = AsyncGate()
        let mock = MockLabDirectorClient(
            avail: .available,
            perFrameHandler: { _, fCtx in
                if fCtx.frameIndex == 1 { gate.wait() }
                return AutoGrade.DirectorRollDirective(summary: "AI #\(fCtx.frameNumber)", greenDelta: 30, usedAppleIntelligence: true, confidence: 0.9)
            }
        )
        let roll2 = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths), autoGradeServices: AutoGradeServices(labDirector: mock))
        roll2.film = .c41
        let rb0 = FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)
        let rb1 = FrameBox(r0: 70, c0: 0, r1: 134, c1: 64)
        roll2.boxes = [rb0, rb1]
        roll2.frameEdits = [FrameEdit(), FrameEdit()]
        roll2.selectedFrameIndices = [0, 1]
        roll2.primarySelectedFrameIndex = 0
        roll2.selectedBoxID = rb1.id
        roll2.submitLabDirectorPrompt("fix all frames")
        #expect(await Task.detached { gate.waitUntilEntered(timeout: 3.0) }.value)
        #expect(await waitUntil { roll2.autoGrade.labDirectorCompletedCount == 1 })

        roll2.deleteSelectedBox()
        #expect(!roll2.autoGrade.isRunningLabDirector)
        #expect(roll2.boxes.count == 1)

        gate.release()
        #expect(await Task.detached { gate.waitUntilExited(timeout: 3.0) }.value)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(roll2.frameEdits[0].adjust.green == 30)
    }

    @MainActor
    @Test("submitLabDirectorPrompt with empty targetIndices invalidates active in-flight batch")
    func labDirectorEmptyTargetsInvalidatesActiveBatch() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-ld-empty-cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        let gate = AsyncGate()
        let mock = MockLabDirectorClient(
            avail: .available,
            perFrameHandler: { _, fCtx in
                gate.wait()
                return AutoGrade.DirectorRollDirective(summary: "Late AI", greenDelta: 55, usedAppleIntelligence: true, confidence: 0.9)
            }
        )
        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths), autoGradeServices: AutoGradeServices(labDirector: mock))
        roll.film = .c41
        roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)]
        roll.frameEdits = [FrameEdit()]
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0

        roll.submitLabDirectorPrompt("warm up")
        #expect(await Task.detached { gate.waitUntilEntered(timeout: 3.0) }.value)
        #expect(roll.autoGrade.isRunningLabDirector)

        // Clear edits so targetIndices becomes empty and submit again
        roll.frameEdits = []
        roll.submitLabDirectorPrompt("cool down")
        #expect(!roll.autoGrade.isRunningLabDirector)
        #expect(roll.autoGrade.labDirectorTotalCount == 0)

        // Restore frameEdits before releasing gate; stale result must still be dropped
        roll.frameEdits = [FrameEdit()]
        gate.release()
        #expect(await Task.detached { gate.waitUntilExited(timeout: 3.0) }.value)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(roll.frameEdits[0].adjust.green == 0)
    }

    @Test("measureLiveFrameTelemetry computes y02/y25/y98 accurately and treats RGB(4,4,4) as non-clipped")
    func measureLiveFrameTelemetryPercentilesAndShadowClipThreshold() throws {
        // 1. Solid RGB(4,4,4) must NOT count as shadow-clipped under the tightened <= 2 threshold.
        let nearBlack = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 64, height: 48, r: 4, g: 4, b: 4)))
        let nbTel = try #require(RollManager.measureLiveFrameTelemetry(from: [nearBlack]))
        #expect(nbTel.shClipPct == 0.0)
        #expect(abs(nbTel.y02 - 4.0) < 1.0)

        // 2. Solid RGB(1,1,1) counts as genuinely clipped; RGB(251,251,251) is NOT hiClip under >= 253 threshold.
        let trueBlack = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 64, height: 48, r: 1, g: 1, b: 1)))
        let tbTel = try #require(RollManager.measureLiveFrameTelemetry(from: [trueBlack]))
        #expect(tbTel.shClipPct > 99.0)

        let brightSky = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 64, height: 48, r: 251, g: 251, b: 251)))
        let bsTel = try #require(RollManager.measureLiveFrameTelemetry(from: [brightSky]))
        #expect(bsTel.hiClipPct == 0.0)

        let blownWhite = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 64, height: 48, r: 254, g: 254, b: 254)))
        let bwTel = try #require(RollManager.measureLiveFrameTelemetry(from: [blownWhite]))
        #expect(bwTel.hiClipPct > 99.0)

        // 3. Linear ramp 0..255 yields accurate ordered y02/y25/y50/y98 percentiles.
        var ramp = ImageU8(rows: 48, cols: 64, channels: 3)
        for y in 0..<48 {
            for x in 0..<64 {
                let v = UInt8((x * 255) / 63)
                ramp[y, x, 0] = v
                ramp[y, x, 1] = v
                ramp[y, x, 2] = v
            }
        }
        let rampCG = try #require(Output.cgImage(fromRGB8: ramp))
        let rTel = try #require(RollManager.measureLiveFrameTelemetry(from: [rampCG]))
        #expect(rTel.y02 < rTel.y25 && rTel.y25 < rTel.y50 && rTel.y50 < rTel.y98)
        #expect(abs(rTel.y02 - 4.0) <= 5.0)
        #expect(abs(rTel.y25 - 64.0) <= 8.0)
        #expect(abs(rTel.y50 - 128.0) <= 8.0)
        #expect(abs(rTel.y98 - 251.0) <= 6.0)
    }

    @Test("PersistedRollEdits decodes future unknown Tone strings without losing frame adjustments")
    func persistedEditsUnknownEnumFallback() throws {
        let json = """
        {
          "colorEngine": "psi3",
          "colourLock": true,
          "anchorBlackPoint": false,
          "dxFilmOverride": "Portra 400",
          "dxIsoOverride": "400",
          "frames": [
            {
              "adjust": { "red": 12, "green": -8, "sharpness": 50, "tone": "sepia", "labLook": "frontier" },
              "orient": { "rotate": 90, "flipH": true, "flipV": false },
              "skip": false
            },
            {
              "adjust": {
                "red": 33,
                "green": -11,
                "blue": 7,
                "brightness": -25,
                "contrast": 40,
                "sharpness": 88,
                "saturation": 2,
                "tone": "platinum_2030",
                "labLook": "kodachrome_v9",
                "lights": 10,
                "darks": -5,
                "whites": 20,
                "blacks": -15,
                "highlightRed": 3,
                "highlightGreen": -4,
                "highlightBlue": 5,
                "shadowRed": -6,
                "shadowGreen": 7,
                "shadowBlue": -8
              },
              "orient": { "rotate": 270, "flipH": false, "flipV": true },
              "skip": true
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(PersistedRollEdits.self, from: Data(json.utf8))
        #expect(decoded.colorEngine == "psi3")
        #expect(decoded.dxFilmOverride == "Portra 400")
        #expect(decoded.frames.count == 2)

        #expect(decoded.frames[0].adjust.red == 12)
        #expect(decoded.frames[0].adjust.tone == .sepia)
        #expect(decoded.frames[0].orient == Orient(rotate: 90, flipH: true, flipV: false))
        #expect(decoded.frames[0].skip == false)

        let f1 = decoded.frames[1]
        #expect(f1.adjust.tone == .none)
        #expect(f1.adjust.red == 33)
        #expect(f1.adjust.green == -11)
        #expect(f1.adjust.blue == 7)
        #expect(f1.adjust.brightness == -25)
        #expect(f1.adjust.contrast == 40)
        #expect(f1.adjust.sharpness == 88)
        #expect(f1.adjust.saturation == 2)
        #expect(f1.adjust.lights == 10)
        #expect(f1.adjust.darks == -5)
        #expect(f1.adjust.whites == 20)
        #expect(f1.adjust.blacks == -15)
        #expect(f1.adjust.highlightRed == 3)
        #expect(f1.adjust.highlightGreen == -4)
        #expect(f1.adjust.highlightBlue == 5)
        #expect(f1.adjust.shadowRed == -6)
        #expect(f1.adjust.shadowGreen == 7)
        #expect(f1.adjust.shadowBlue == -8)
        #expect(f1.orient == Orient(rotate: 270, flipH: false, flipV: true))
        #expect(f1.skip == true)
    }

    @Test("PersistedRollEdits isolates corrupt frame elements without dropping surrounding valid frames")
    func persistedEditsCorruptFrameIsolation() throws {
        let json = """
        {
          "colorEngine": "psi24",
          "frames": [
            { "adjust": { "red": 42, "sharpness": 67 }, "orient": { "rotate": 90 }, "skip": false },
            "not-an-object",
            null,
            123,
            true,
            [1, 2],
            { "nested": { "x": 1 } },
            { "adjust": "bad", "orient": { "rotate": 180 }, "skip": true },
            { "adjust": { "blue": -19, "sharpness": 0 }, "orient": { "rotate": 270, "flipV": true }, "skip": true }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(PersistedRollEdits.self, from: Data(json.utf8))
        #expect(decoded.colorEngine == "psi24")
        #expect(decoded.frames.count == 9)

        // Frame 0 intact
        #expect(decoded.frames[0].adjust.red == 42)
        #expect(decoded.frames[0].adjust.sharpness == 67)
        #expect(decoded.frames[0].orient.rotate == 90)
        #expect(decoded.frames[0].skip == false)

        // Corrupt primitive / array entries become default FrameEdit()
        for idx in 1...5 {
            #expect(decoded.frames[idx] == FrameEdit())
        }

        // Unknown object becomes default FrameEdit()
        #expect(decoded.frames[6] == FrameEdit())

        // Object with corrupt adjust field keeps valid orient/skip and defaults adjust
        #expect(decoded.frames[7].adjust == Adjust(sharpness: FrameEdit.defaultSharpness, clahe: FrameEdit.defaultClahe))
        #expect(decoded.frames[7].orient.rotate == 180)
        #expect(decoded.frames[7].skip == true)

        // Final valid frame N intact including explicit sharpness: 0
        #expect(decoded.frames[8].adjust.blue == -19)
        #expect(decoded.frames[8].adjust.sharpness == 0)
        #expect(decoded.frames[8].orient == Orient(rotate: 270, flipH: false, flipV: true))
        #expect(decoded.frames[8].skip == true)
    }

    @Test("Resilient field decoding and round-trip fidelity for PersistedRollEdits, FrameEdit, Orient, and Adjust")
    func persistedEditsFieldResilienceAndRoundTrip() throws {
        // 1. Wrong-type fields in PersistedRollEdits, FrameEdit, Orient, and Adjust
        let malformedJSON = """
        {
          "colorEngine": 999,
          "colourLock": "yes",
          "anchorBlackPoint": 1,
          "dxFilmOverride": 42,
          "dxIsoOverride": false,
          "frames": [
            {
              "adjust": {
                "red": "bad",
                "green": null,
                "blue": 1.5,
                "brightness": -40,
                "contrast": [],
                "sharpness": 33,
                "tone": 123,
                "labLook": true
              },
              "orient": { "rotate": "cw", "flipH": 1, "flipV": true },
              "skip": "nope"
            },
            {
              "adjust": { "red": 15 },
              "orient": "bad"
            }
          ]
        }
        """
        let decoded = try JSONDecoder().decode(PersistedRollEdits.self, from: Data(malformedJSON.utf8))
        #expect(decoded.colorEngine == ColorEngineKind.psi3.rawValue)
        #expect(decoded.dxFilmOverride == nil)
        #expect(decoded.dxIsoOverride == nil)
        #expect(decoded.frames.count == 2)

        // Frame 0 preserves valid numeric/bool fields while defaulting malformed ones
        let f0 = decoded.frames[0]
        #expect(f0.adjust.red == 0)
        #expect(f0.adjust.green == 0)
        #expect(f0.adjust.blue == 0)
        #expect(f0.adjust.brightness == -40)
        #expect(f0.adjust.contrast == 0)
        #expect(f0.adjust.sharpness == 33)
        #expect(f0.adjust.tone == .none)
        #expect(f0.orient == Orient(rotate: 0, flipH: false, flipV: true))
        #expect(f0.skip == false)

        // Frame 1: adjust object present with missing sharpness/clahe decodes them as 0 (not workflow defaults)
        let f1 = decoded.frames[1]
        #expect(f1.adjust.red == 15)
        #expect(f1.adjust.sharpness == 0)
        #expect(f1.adjust.clahe == 0)
        #expect(f1.orient == Orient())
        #expect(f1.skip == false)

        // 2. Non-array frames defaults to []
        let nonArrayFrames = Data(#"{"colorEngine":"psi3","frames":{"0":{}}}"#.utf8)
        let decodedNonArray = try JSONDecoder().decode(PersistedRollEdits.self, from: nonArrayFrames)
        #expect(decodedNonArray.frames.isEmpty)

        // 3. Valid JSON round-trip preserves explicit sharpness: 0 identically
        let original = PersistedRollEdits(
            colorEngine: ColorEngineKind.psi3.rawValue,
            dxFilmOverride: "Gold 200",
            dxIsoOverride: "200",
            frames: [
                FrameEdit(
                    adjust: Adjust(
                        red: -10, brightness: 20, sharpness: 0, tone: .warm,
                        shadowToe: ShadowToe(floor: 12, ceiling: 74, lift: 8)
                    ),
                    orient: Orient(rotate: 90, flipH: true, flipV: false),
                    skip: true
                ),
                FrameEdit()
            ]
        )
        let encoded = try JSONEncoder().encode(original)
        let roundTripped = try JSONDecoder().decode(PersistedRollEdits.self, from: encoded)
        #expect(roundTripped == original)
        #expect(roundTripped.frames[0].adjust.sharpness == 0)
        #expect(roundTripped.frames[0].adjust.clahe == 0)
        #expect(roundTripped.frames[1].adjust.sharpness == FrameEdit.defaultSharpness)
        #expect(roundTripped.frames[1].adjust.clahe == FrameEdit.defaultClahe)

        // 4. loadPersistedEdits handles non-object and missing sections cleanly
        let dummyURL = URL(fileURLWithPath: "/tmp/dummy.raw")
        #expect(RollManager.loadPersistedEdits(from: SidecarSnapshot(rawURL: dummyURL, sections: [:])) == nil)
        #expect(RollManager.loadPersistedEdits(from: SidecarSnapshot(rawURL: dummyURL, sections: [.edits: "corrupt"])) == nil)
        let validSnap = SidecarSnapshot(
            rawURL: dummyURL,
            sections: [.edits: ["colorEngine": "psi3", "frames": ["bad", ["adjust": ["red": 9]]]]]
        )
        let loaded = try #require(RollManager.loadPersistedEdits(from: validSnap))
        #expect(loaded.frames.count == 2)
        #expect(loaded.frames[0] == FrameEdit())
        #expect(loaded.frames[1].adjust.red == 9)
    }

    @Test("SidecarStore keeps per-URL pending edits and crops across rapid roll switches")
    func sidecarStoreRapidRollSwitchPerURL() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-sidecar-per-url")
        defer { try? FileManager.default.removeItem(at: dir) }
        let rollA = dir.appendingPathComponent("rollA.raw")
        let rollB = dir.appendingPathComponent("rollB.raw")
        try Data([1, 2]).write(to: rollA)
        try Data([3, 4]).write(to: rollB)

        let store = SidecarStore()
        let editsA = PersistedRollEdits(
            colorEngine: ColorEngineKind.psi3.rawValue,
            dxFilmOverride: "Portra 400",
            frames: [FrameEdit(adjust: Adjust(red: 33))]
        )
        let editsB = PersistedRollEdits(
            colorEngine: ColorEngineKind.psi24.rawValue,
            dxFilmOverride: "Tri-X 400",
            frames: [FrameEdit(adjust: Adjust(blue: -22))]
        )

        store.scheduleEdits(url: rollA, payload: editsA, debounceSeconds: 2.0)
        store.enqueueCrops(url: rollA, rows: 1000, cols: 500, boxes: [[10, 0, 210, 500]])
        store.flushAsync()

        // Immediately schedule Roll B before Roll A necessarily completes on the utility queue
        store.scheduleEdits(url: rollB, payload: editsB, debounceSeconds: 2.0)
        store.enqueueCrops(url: rollB, rows: 2000, cols: 600, boxes: [[20, 0, 420, 600], [500, 0, 900, 600]])
        #expect(store.flushAndWait(timeout: 2.0))

        let snapA = store.readSnapshot(for: rollA)
        let loadedEditsA = try #require(RollManager.loadPersistedEdits(from: snapA))
        #expect(loadedEditsA.dxFilmOverride == "Portra 400")
        #expect(loadedEditsA.frames.first?.adjust.red == 33)
        let cropsA = try #require(snapA.dict(for: .crops))
        #expect(cropsA["rows"] as? Int == 1000)
        #expect(cropsA["boxes"] as? [[Int]] == [[10, 0, 210, 500]])

        let snapB = store.readSnapshot(for: rollB)
        let loadedEditsB = try #require(RollManager.loadPersistedEdits(from: snapB))
        #expect(loadedEditsB.colorEngine == ColorEngineKind.psi24.rawValue)
        #expect(loadedEditsB.dxFilmOverride == "Tri-X 400")
        #expect(loadedEditsB.frames.first?.adjust.blue == -22)
        let cropsB = try #require(snapB.dict(for: .crops))
        #expect(cropsB["rows"] as? Int == 2000)
        #expect((cropsB["boxes"] as? [[Int]])?.count == 2)
    }

    @Test("SidecarStore enforces bounded debounce ceiling during continuous edits")
    func sidecarStoreBoundedDebounceCeiling() async throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-sidecar-ceiling")
        defer { try? FileManager.default.removeItem(at: dir) }
        let rawURL = dir.appendingPathComponent("burst.raw")
        try Data([1, 2, 3]).write(to: rawURL)

        let store = SidecarStore()
        // Continuously schedule edits every 40ms with debounce=300ms and maxDebounce=150ms for ~280ms.
        // Without the ceiling, the debounce timer would keep resetting and nothing would be on disk.
        for step in 1...7 {
            let payload = PersistedRollEdits(frames: [FrameEdit(adjust: Adjust(red: Int32(step * 10)))])
            store.scheduleEdits(url: rawURL, payload: payload, debounceSeconds: 0.3, maxDebounceSeconds: 0.15)
            try await Task.sleep(nanoseconds: 40_000_000)
        }

        // Check disk directly without calling flushAndWait / readSnapshot (which force-flush).
        let sidecarURL = Sidecar.path(for: rawURL)
        #expect(FileManager.default.fileExists(atPath: sidecarURL.path))
        let data = try Data(contentsOf: sidecarURL)
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let edits = try #require(root["edits"] as? [String: Any])
        let frames = try #require(edits["frames"] as? [[String: Any]])
        #expect(!frames.isEmpty)
        let adjust = try #require(frames[0]["adjust"] as? [String: Any])
        let writtenRed = try #require(adjust["red"] as? Int)
        #expect(writtenRed >= 10)
    }

    @MainActor
    @Test("SidecarStore surfaces SidecarError.newerVersion to callback and RollManager.lastError without clobbering v2 sidecar")
    func sidecarWriteErrorSurfacingNewerVersion() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-sidecar-v2-err")
        defer { try? FileManager.default.removeItem(at: root) }
        let rawURL = paths.defaultWorkDir.appendingPathComponent("future.raw")
        try Data(repeating: 0, count: 64).write(to: rawURL)

        let sidecarURL = Sidecar.path(for: rawURL)
        let v2Text = #"{"version":2,"futureField":"keep-me","edits":{"colorEngine":"psi3","frames":[]}}"#
        try Data(v2Text.utf8).write(to: sidecarURL)

        let store = SidecarStore()
        final class ErrorCapture: @unchecked Sendable {
            private let lock = NSLock()
            var entries: [(URL, SidecarSection, Error)] = []
            func append(_ url: URL, _ section: SidecarSection, _ error: Error) {
                lock.lock()
                entries.append((url, section, error))
                lock.unlock()
            }
            func snapshot() -> [(URL, SidecarSection, Error)] {
                lock.lock()
                defer { lock.unlock() }
                return entries
            }
        }
        let capture = ErrorCapture()

        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths), sidecarStore: store)
        let originalHandler = store.onWriteError
        store.onWriteError = { url, section, error in
            capture.append(url, section, error)
            originalHandler?(url, section, error)
        }

        roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: RollMeta(
                ribbon: paths.tempDir.appendingPathComponent("missing.npy"),
                ir: false,
                rows: 200,
                cols: 120,
                previewScale: 1,
                previewRows: 200,
                previewCols: 120,
                dmin: [1.0, 1.0, 1.0],
                boxes: [[0, 0, 100, 120]],
                oem: false,
                preview: paths.tempDir.appendingPathComponent("preview.jpg")
            ),
            previewStripImage: nil,
            boxes: [FrameBox(r0: 0, c0: 0, r1: 100, c1: 120)],
            frameEdits: [FrameEdit()],
            adjustImages: [:]
        )

        roll.frameEdits[0].adjust.red = 25
        #expect(roll.flushPendingSidecarWritesAndWait(timeout: 2.0))

        // Wait for @MainActor delivery of lastError
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline && roll.lastError == nil {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }

        let captured = capture.snapshot()
        #expect(captured.count == 1)
        #expect(captured.first?.1 == .edits)
        if case .newerVersion? = captured.first?.2 as? SidecarError {
            // expected
        } else {
            Issue.record("Expected SidecarError.newerVersion, got \(String(describing: captured.first?.2))")
        }

        let errMsg = try #require(roll.lastError)
        #expect(errMsg.lowercased().contains("newer-version") || errMsg.lowercased().contains("newer version"))

        // Verify the v2 sidecar on disk is completely intact
        let afterText = try String(contentsOf: sidecarURL, encoding: .utf8)
        #expect(afterText == v2Text)
    }

    @MainActor
    @Test("Box reordering via persistBoxes and rippleMoveBox plus autoframeBoxes persist synced .edits and .crops")
    func reorderAndAutoframePersistence() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-reorder-persist")
        defer { try? FileManager.default.removeItem(at: root) }
        let rawURL = paths.defaultWorkDir.appendingPathComponent("reorder.raw")
        try Data(repeating: 0, count: 64).write(to: rawURL)

        let ribbonURL = paths.tempDir.appendingPathComponent("reorder_ribbon.npy")
        let img = ImageU16(rows: 300, cols: 120, channels: 3, data: [UInt16](repeating: 10_000, count: 300 * 120 * 3))
        try Npy.writeImageU16(ribbonURL, img)

        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: RollMeta(
                ribbon: ribbonURL,
                ir: false,
                rows: 300,
                cols: 120,
                previewScale: 1,
                previewRows: 300,
                previewCols: 120,
                dmin: [1.0, 1.0, 1.0],
                boxes: [[0, 0, 20, 120], [150, 0, 200, 120]],
                oem: false,
                preview: paths.tempDir.appendingPathComponent("preview.jpg")
            ),
            previewStripImage: nil,
            boxes: [
                FrameBox(r0: 0, c0: 0, r1: 20, c1: 120),
                FrameBox(r0: 150, c0: 0, r1: 200, c1: 120),
            ],
            frameEdits: [
                FrameEdit(adjust: Adjust(red: 40)),
                FrameEdit(adjust: Adjust(red: -40)),
            ],
            adjustImages: [:]
        )

        // 1. Direct box reorder followed by persistBoxes() must persist reordered .edits + .crops
        roll.boxes[0].r0 = 220
        roll.boxes[0].r1 = 240
        roll.persistBoxes()
        #expect(roll.flushPendingSidecarWritesAndWait(timeout: 2.0))

        var snap = roll.sidecarStore.readSnapshot(for: rawURL)
        var loadedEdits = try #require(RollManager.loadPersistedEdits(from: snap))
        #expect(loadedEdits.frames.map(\.adjust.red) == [-40, 40])
        var savedBoxes = try #require(snap.dict(for: .crops)?["boxes"] as? [[Int]])
        #expect(savedBoxes == [[150, 0, 200, 120], [220, 0, 240, 120]])

        // 2. rippleMoveBox that reorders Frame 0 (len 20) past Frame 1 (len 50) via end-of-roll clamping
        //    must also persist reordered .edits + .crops.
        roll.withoutSideEffects(restoringEdits: true) {
            roll.boxes = [
                FrameBox(r0: 0, c0: 0, r1: 20, c1: 120),
                FrameBox(r0: 150, c0: 0, r1: 200, c1: 120),
            ]
            roll.frameEdits = [
                FrameEdit(adjust: Adjust(red: 40)),
                FrameEdit(adjust: Adjust(red: -40)),
            ]
        }
        roll.rippleMoveBox(at: 0, deltaRow: 290)
        // Box 0 (len 20) clamps to r0=280,r1=300; Box 1 (len 50) clamps to r0=250,r1=300 -> reordered!
        #expect(roll.flushPendingSidecarWritesAndWait(timeout: 2.0))

        snap = roll.sidecarStore.readSnapshot(for: rawURL)
        loadedEdits = try #require(RollManager.loadPersistedEdits(from: snap))
        #expect(loadedEdits.frames.map(\.adjust.red) == [-40, 40])
        savedBoxes = try #require(snap.dict(for: .crops)?["boxes"] as? [[Int]])
        #expect(savedBoxes == [[250, 0, 300, 120], [280, 0, 300, 120]])

        // 3. autoframeBoxes() persists reset .edits matching the new box count on disk
        roll.autoframeBoxes()
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline && roll.isBusy {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(!roll.isBusy)
        #expect(roll.flushPendingSidecarWritesAndWait(timeout: 2.0))

        snap = roll.sidecarStore.readSnapshot(for: rawURL)
        loadedEdits = try #require(RollManager.loadPersistedEdits(from: snap))
        #expect(loadedEdits.frames.count == roll.boxes.count)
        #expect(loadedEdits.frames.allSatisfy { $0 == FrameEdit() })
    }

    @Test("OrderManager blocks symlinks at workDir, outDir, format subdir, and contact_sheet.jpg")
    func orderManagerSymlinkProtection() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-symlink-guard")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let victimDir = root.appendingPathComponent("victim")
        try fm.createDirectory(at: victimDir, withIntermediateDirectories: true)
        let victimFile = victimDir.appendingPathComponent("frame_001.jpg")
        let victimBytes = Data("do-not-touch".utf8)
        try victimBytes.write(to: victimFile)

        // 1. Symlink at workDir
        let workLink = root.appendingPathComponent("work-link")
        try fm.createSymbolicLink(at: workLink, withDestinationURL: victimDir)
        do {
            _ = try OrderManager.resolveOrderDirectory(in: workLink, requestedName: "roll1")
            Issue.record("Expected symlinkBlocked for workDir")
        } catch let err as OrderError {
            guard case .symlinkBlocked = err else {
                Issue.record("Expected symlinkBlocked, got \(err)")
                return
            }
        }

        // 2. Symlink at order dir (outDir)
        let workDir = paths.defaultWorkDir
        let outLink = workDir.appendingPathComponent("order-link")
        try fm.createSymbolicLink(at: outLink, withDestinationURL: victimDir)
        do {
            _ = try OrderManager.resolveOrderDirectory(in: workDir, requestedName: "order-link")
            Issue.record("Expected symlinkBlocked for outDir")
        } catch let err as OrderError {
            guard case .symlinkBlocked = err else {
                Issue.record("Expected symlinkBlocked, got \(err)")
                return
            }
        }
        do {
            _ = try OrderManager.createStagingDirectory(beside: outLink)
            Issue.record("Expected symlinkBlocked for createStagingDirectory")
        } catch let err as OrderError {
            guard case .symlinkBlocked = err else {
                Issue.record("Expected symlinkBlocked, got \(err)")
                return
            }
        }

        // 3. Symlink at <orderDir>/jpeg
        let realOrder = workDir.appendingPathComponent("real-order")
        try fm.createDirectory(at: realOrder, withIntermediateDirectories: true)
        let jpegLink = realOrder.appendingPathComponent("jpeg")
        try fm.createSymbolicLink(at: jpegLink, withDestinationURL: victimDir)
        do {
            try OrderManager.cleanupStaleFrames(in: realOrder, formats: [.jpeg])
            Issue.record("Expected symlinkBlocked for jpeg subdir")
        } catch let err as OrderError {
            guard case .symlinkBlocked = err else {
                Issue.record("Expected symlinkBlocked, got \(err)")
                return
            }
        }
        #expect(try Data(contentsOf: victimFile) == victimBytes)

        // 4. Symlink at <orderDir>/contact_sheet.jpg
        let csLink = realOrder.appendingPathComponent("contact_sheet.jpg")
        try fm.createSymbolicLink(at: csLink, withDestinationURL: victimFile)
        do {
            try OrderManager.validateExportTarget(outDir: realOrder, formats: [.contact])
            Issue.record("Expected symlinkBlocked for contact_sheet.jpg")
        } catch {
            guard case .symlinkBlocked = error else {
                Issue.record("Expected symlinkBlocked, got \(error)")
                return
            }
        }
        #expect(try Data(contentsOf: victimFile) == victimBytes)
    }

    @Test("commitStagedExport atomically swaps selected formats, removes stale extras, preserves untouched formats, and rolls back on failure")
    func commitStagedExportSwapAndRollback() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-staged-commit")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let outDir = paths.defaultWorkDir.appendingPathComponent("000001")
        let oldJpegDir = outDir.appendingPathComponent("jpeg")
        let oldTiffDir = outDir.appendingPathComponent("tiff")
        try fm.createDirectory(at: oldJpegDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: oldTiffDir, withIntermediateDirectories: true)
        let oldFrame1 = Data("old-jpeg-1".utf8)
        let oldFrame9 = Data("stale-jpeg-9".utf8)
        let oldTiff1 = Data("keep-tiff-1".utf8)
        let noteBytes = Data("user-note".utf8)
        let frameNoteBytes = Data("frame-note".utf8)
        let finalBytes = Data("final-keep".utf8)
        try oldFrame1.write(to: oldJpegDir.appendingPathComponent("frame_001.jpg"))
        try oldFrame9.write(to: oldJpegDir.appendingPathComponent("frame_009.jpg"))
        try noteBytes.write(to: oldJpegDir.appendingPathComponent("notes.txt"))
        try frameNoteBytes.write(to: oldJpegDir.appendingPathComponent("frame_notes.txt"))
        let frameFinals = oldJpegDir.appendingPathComponent("frame_finals")
        try fm.createDirectory(at: frameFinals, withIntermediateDirectories: true)
        try finalBytes.write(to: frameFinals.appendingPathComponent("keep.jpg"))
        try oldTiff1.write(to: oldTiffDir.appendingPathComponent("frame_001.tif"))

        // 1. Success: swap .jpeg only, preserving .tiff and non-exported user files, and removing staging dir
        let staging1 = try OrderManager.createStagingDirectory(beside: outDir)
        let stagedJpeg = staging1.appendingPathComponent("jpeg")
        try fm.createDirectory(at: stagedJpeg, withIntermediateDirectories: true)
        let newFrame1 = Data("new-jpeg-1".utf8)
        try newFrame1.write(to: stagedJpeg.appendingPathComponent("frame_001.jpg"))

        try OrderManager.commitStagedExport(from: staging1, to: outDir, formats: [.jpeg])
        #expect(!fm.fileExists(atPath: staging1.path))
        #expect(try Data(contentsOf: outDir.appendingPathComponent("jpeg/frame_001.jpg")) == newFrame1)
        #expect(!fm.fileExists(atPath: outDir.appendingPathComponent("jpeg/frame_009.jpg").path))
        #expect(try Data(contentsOf: outDir.appendingPathComponent("jpeg/notes.txt")) == noteBytes)
        #expect(try Data(contentsOf: outDir.appendingPathComponent("jpeg/frame_notes.txt")) == frameNoteBytes)
        #expect(try Data(contentsOf: outDir.appendingPathComponent("jpeg/frame_finals/keep.jpg")) == finalBytes)
        #expect(try Data(contentsOf: outDir.appendingPathComponent("tiff/frame_001.tif")) == oldTiff1)
        #expect(!OrderManager.isExportedFrameFilename("frame_001.bak.jpg"))

        // 2. True mid-commit rollback: jpeg/ actually swaps, then tiff/ move throws -> jpeg/ restored & stagingDir removed
        let stagingMid = try OrderManager.createStagingDirectory(beside: outDir)
        let stagedJpegMid = stagingMid.appendingPathComponent("jpeg")
        let stagedTiffMid = stagingMid.appendingPathComponent("tiff")
        try fm.createDirectory(at: stagedJpegMid, withIntermediateDirectories: true)
        try fm.createDirectory(at: stagedTiffMid, withIntermediateDirectories: true)
        try Data("mid-jpeg-new".utf8).write(to: stagedJpegMid.appendingPathComponent("frame_001.jpg"))
        try Data("mid-tiff-new".utf8).write(to: stagedTiffMid.appendingPathComponent("frame_001.tif"))

        enum InjectFault: Error { case boom }
        var jpegStagedSwapped = false
        do {
            try OrderManager.commitStagedExport(
                from: stagingMid,
                to: outDir,
                formats: [.jpeg, .tiff],
                fileManager: fm,
                moveItem: { src, dst in
                    if src.standardizedFileURL.path == stagedJpegMid.standardizedFileURL.path
                        && dst.standardizedFileURL.path == outDir.appendingPathComponent("jpeg").standardizedFileURL.path {
                        try fm.moveItem(at: src, to: dst)
                        jpegStagedSwapped = true
                        return
                    }
                    if src.standardizedFileURL.path == stagedTiffMid.standardizedFileURL.path
                        && dst.standardizedFileURL.path == outDir.appendingPathComponent("tiff").standardizedFileURL.path {
                        throw InjectFault.boom
                    }
                    try fm.moveItem(at: src, to: dst)
                }
            )
            Issue.record("Expected InjectFault.boom on second format swap")
        } catch is InjectFault {
            // Expected
        }
        #expect(jpegStagedSwapped)
        #expect(try Data(contentsOf: outDir.appendingPathComponent("jpeg/frame_001.jpg")) == newFrame1)
        #expect(try Data(contentsOf: outDir.appendingPathComponent("jpeg/notes.txt")) == noteBytes)
        #expect(try Data(contentsOf: outDir.appendingPathComponent("jpeg/frame_finals/keep.jpg")) == finalBytes)
        #expect(try Data(contentsOf: outDir.appendingPathComponent("tiff/frame_001.tif")) == oldTiff1)
        #expect(!fm.fileExists(atPath: stagingMid.path))

        // 3. Symlink guard: symlink injected on second target format (tiff) leaves jpeg untouched & cleans stagingDir
        let victimDir = root.appendingPathComponent("victim-tiff")
        try fm.createDirectory(at: victimDir, withIntermediateDirectories: true)
        let victimTiff = victimDir.appendingPathComponent("frame_001.tif")
        try Data("victim".utf8).write(to: victimTiff)
        try fm.removeItem(at: oldTiffDir)
        try fm.createSymbolicLink(at: oldTiffDir, withDestinationURL: victimDir)

        let staging2 = try OrderManager.createStagingDirectory(beside: outDir)
        let stagedJpeg2 = staging2.appendingPathComponent("jpeg")
        let stagedTiff2 = staging2.appendingPathComponent("tiff")
        try fm.createDirectory(at: stagedJpeg2, withIntermediateDirectories: true)
        try fm.createDirectory(at: stagedTiff2, withIntermediateDirectories: true)
        try Data("should-not-replace".utf8).write(to: stagedJpeg2.appendingPathComponent("frame_001.jpg"))
        try Data("bad-tiff".utf8).write(to: stagedTiff2.appendingPathComponent("frame_001.tif"))

        do {
            try OrderManager.commitStagedExport(from: staging2, to: outDir, formats: [.jpeg, .tiff])
            Issue.record("Expected symlinkBlocked when tiff/ is a symlink")
        } catch let err as OrderError {
            guard case .symlinkBlocked = err else {
                Issue.record("Expected symlinkBlocked, got \(err)")
                return
            }
        }
        #expect(try Data(contentsOf: outDir.appendingPathComponent("jpeg/frame_001.jpg")) == newFrame1)
        #expect(try Data(contentsOf: victimTiff) == Data("victim".utf8))
        #expect(!fm.fileExists(atPath: staging2.path))
    }

    @MainActor
    @Test("RollManager.runExport preserves prior export byte-for-byte and removes staging dir on export failure")
    func runExportFailurePreservesPriorExport() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-export-atomic-fail")
        defer { try? FileManager.default.removeItem(at: root) }
        let fm = FileManager.default

        let exportRoot = root.appendingPathComponent("exports")
        let orderDir = exportRoot.appendingPathComponent("MyRoll")
        let jpegDir = orderDir.appendingPathComponent("jpeg")
        try fm.createDirectory(at: jpegDir, withIntermediateDirectories: true)
        let priorFrameURL = jpegDir.appendingPathComponent("frame_001.jpg")
        let priorBytes = Data("precious-prior-export".utf8)
        try priorBytes.write(to: priorFrameURL)

        let rawURL = paths.defaultWorkDir.appendingPathComponent("missing-ribbon.raw")
        try Data(repeating: 0, count: 16).write(to: rawURL)

        let app = AppState(paths: paths, configureSharedLogger: false)
        let roll = app.roll
        roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: RollMeta(
                ribbon: paths.tempDir.appendingPathComponent("does_not_exist.npy"),
                ir: false,
                rows: 200,
                cols: 120,
                previewScale: 1,
                previewRows: 200,
                previewCols: 120,
                dmin: [1.0, 1.0, 1.0],
                boxes: [[10, 0, 190, 120]],
                oem: false,
                preview: paths.tempDir.appendingPathComponent("preview.jpg")
            ),
            previewStripImage: nil,
            boxes: [FrameBox(r0: 10, c0: 0, r1: 190, c1: 120)],
            frameEdits: [FrameEdit()],
            adjustImages: [:],
            exportedFrames: [],
            exportedOrderDir: nil,
            contactSheetURL: nil
        )

        roll.runExport(
            requestedOrderName: "MyRoll",
            formats: [.jpeg],
            destinationRoot: exportRoot,
            overwriteExisting: true
        )
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline && roll.export.isExporting {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(!roll.export.isExporting)
        #expect(roll.export.lastExportError != nil)
        #expect(try Data(contentsOf: priorFrameURL) == priorBytes)

        let entries = try fm.contentsOfDirectory(atPath: exportRoot.path)
        #expect(!entries.contains(where: { $0.contains(".staging.") }))
    }

    @MainActor
    @Test("prepareSidecarFlushOnQuit commits dirty boxes, cancels active flags, and waitForRollJobs drains or times out cleanly")
    func quitFlushCommitsDirtyBoxesAndDrainsRollJobQueue() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-quit-drain")
        defer { try? FileManager.default.removeItem(at: root) }

        let rawURL = paths.defaultWorkDir.appendingPathComponent("dirty-boxes.raw")
        try Data(repeating: 0, count: 64).write(to: rawURL)

        let app = AppState(paths: paths, configureSharedLogger: false)
        let roll = app.roll
        roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: RollMeta(
                ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
                ir: false,
                rows: 400,
                cols: 200,
                previewScale: 1,
                previewRows: 400,
                previewCols: 200,
                dmin: [1.0, 1.0, 1.0],
                boxes: [[10, 5, 190, 195]],
                oem: false,
                preview: paths.tempDir.appendingPathComponent("preview.jpg")
            ),
            previewStripImage: nil,
            boxes: [FrameBox(r0: 20, c0: 10, r1: 210, c1: 190)],
            frameEdits: [FrameEdit()],
            adjustImages: [:]
        )

        // 1. Dirty boxes are committed on prepareSidecarFlushOnQuit() + flush, and boxesDirty is cleared
        roll.boxesDirty = true
        let prescanFlag = AtomicFlag()
        let exportFlag = AtomicFlag()
        roll.prescanCancelFlag = prescanFlag
        roll.exportCancelFlag = exportFlag

        roll.prepareSidecarFlushOnQuit()
        #expect(!roll.boxesDirty)
        #expect(prescanFlag.value == true)
        #expect(exportFlag.value == true)

        #expect(roll.flushPendingSidecarWritesAndWait(timeout: 2.0))
        let snap = roll.sidecarStore.readSnapshot(for: rawURL)
        let crops = try #require(snap.dict(for: .crops))
        #expect(crops["rows"] as? Int == 400)
        #expect(crops["cols"] as? Int == 200)
        #expect((crops["boxes"] as? [[Int]]) == [[20, 10, 210, 190]])

        // 2. waitForRollJobs waits for an in-flight rollJobQueue task and returns true
        let gate = AsyncGate()
        let finished = AtomicFlag()
        roll.rollJobQueue.async {
            gate.wait()
            finished.value = true
        }
        #expect(gate.waitUntilEntered(timeout: 2.0))

        // 3. While blocked on gate, waitForRollJobs returns false on timeout without hanging
        #expect(!roll.waitForRollJobs(timeout: 0.05))
        #expect(!finished.value)

        // 4. After releasing the gate, waitForRollJobs returns true once the job finishes
        gate.release()
        #expect(roll.waitForRollJobs(timeout: 2.0))
        #expect(finished.value)
    }

    @Test("ByteLruCache enforces byte budget, refreshes LRU order on get, and retains newest oversized item")
    func byteLruCacheEvictionAndOrder() {
        let cache = ByteLruCache<String, Int>(maxBytes: 100)
        cache.put("a", 1, cost: 40)
        cache.put("b", 2, cost: 40)
        #expect(cache.count == 2)
        #expect(cache.bytes == 80)

        // Touch "a" so "b" becomes least recently used
        #expect(cache.get("a") == 1)

        // Adding "c" (40 bytes) must evict "b", keeping "a" and "c"
        cache.put("c", 3, cost: 40)
        #expect(cache.count == 2)
        #expect(cache.bytes == 80)
        #expect(cache.get("b") == nil)
        #expect(cache.get("a") == 1)
        #expect(cache.get("c") == 3)

        // Updating existing key adjusts byte accounting correctly
        cache.put("c", 30, cost: 60)
        #expect(cache.count == 2)
        #expect(cache.bytes == 100)
        #expect(cache.get("c") == 30)

        // Oversized panoramic entry evicts all older entries but keeps itself
        cache.put("pano", 99, cost: 250)
        #expect(cache.count == 1)
        #expect(cache.bytes == 250)
        #expect(cache.get("a") == nil)
        #expect(cache.get("c") == nil)
        #expect(cache.get("pano") == 99)

        cache.removeAll()
        #expect(cache.count == 0)
        #expect(cache.bytes == 0)
    }

    @Test("Post-PFD cached path matches full renderFromPostNraBase and does not mutate cached buffer")
    func postPfdCacheMatchesFullRender() throws {
        let w = 64, h = 48
        var base = [UInt16](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let p = (y * w + x) * 3
                base[p] = UInt16((x * 61 + y * 29) % 4096)
                base[p + 1] = UInt16((x * 43 + y * 53 + 700) % 4096)
                base[p + 2] = UInt16((x * 19 + y * 67 + 1200) % 4096)
            }
        }
        let tblData = try PakonImageResources.loadData("rpd.srgb52.u8")
        let table = try Table3D.fromU8(n: 52, bytes: tblData)
        let identityTone = (0..<4096).map { Float($0) }
        let adj = Adjust(red: 25, green: -10, blue: 15, brightness: 40, contrast: 80, sharpness: 50, lights: 60, darks: -35)

        for tone in [ToneScale.point(identityTone), ToneScale.pfd(identityTone)] {
            let full = Colour.renderFromPostNraBase(
                base: base, rows: h, cols: w,
                table: table, tone: tone, adj: adj,
                grey: false, preferGPU: false
            )
            let postPfd = Colour.computePostPfdBase(
                base: base, rows: h, cols: w,
                tone: tone
            )
            let postPfdSnapshot = postPfd
            let cached = Colour.renderFromPostPfdBase(
                postPfd: postPfd, rows: h, cols: w,
                table: table, adj: adj,
                grey: false, preferGPU: false
            )
            #expect(postPfd == postPfdSnapshot)
            #expect(cached.data == full.data)
        }
    }

    @Test("RollPreviewer refuses ICE when film is .bw even when IR ribbon is present")
    func rollPreviewerRefusesIceForBW() throws {
        let dir = try TestFixtures.makeTempDir(prefix: "pakon-bw-no-ice")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w = 64, h = 64
        var rgbData = [UInt16](repeating: 24_000, count: w * h * 3)
        // Put a bright spot on the RGB image and a strong defect marker in the IR plane.
        // If ICE ran on B&W, it would inpaint/alter the pixel values around the defect.
        var irData = [UInt16](repeating: 20_000, count: w * h)
        for y in 28..<36 {
            for x in 28..<36 {
                let idx = y * w + x
                irData[idx] = 1_000
                rgbData[idx * 3] = 5_000
                rgbData[idx * 3 + 1] = 5_000
                rgbData[idx * 3 + 2] = 5_000
            }
        }
        let rgbImg = ImageU16(rows: h, cols: w, channels: 3, data: rgbData)
        let ribbonURL = dir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribbonURL, rgbImg)

        let irURL = dir.appendingPathComponent("ir.npy")
        let irNoiseURL = dir.appendingPathComponent("ir_noise.npy")
        // Write 2D <u2 NPY for IR plane and 1D <f4 NPY for ir_noise
        func writeNpy(url: URL, header: String, payload: Data) throws {
            var hBytes = Array(header.utf8)
            let prefixLen = 10 + hBytes.count + 1
            let pad = (64 - (prefixLen % 64)) % 64
            hBytes.append(contentsOf: Array(repeating: 0x20, count: pad))
            hBytes.append(0x0A)
            var out = Data([0x93, 0x4E, 0x55, 0x4D, 0x50, 0x59, 0x01, 0x00])
            var hLen = UInt16(hBytes.count).littleEndian
            withUnsafeBytes(of: &hLen) { out.append(contentsOf: $0) }
            out.append(contentsOf: hBytes)
            out.append(payload)
            try out.write(to: url)
        }
        let irPayload = irData.withUnsafeBytes { Data($0) }
        try writeNpy(
            url: irURL,
            header: "{'descr': '<u2', 'fortran_order': False, 'shape': (\(h), \(w)), }",
            payload: irPayload
        )
        let noiseArr = [Float](repeating: 100.0, count: w)
        try writeNpy(
            url: irNoiseURL,
            header: "{'descr': '<f4', 'fortran_order': False, 'shape': (\(w),), }",
            payload: noiseArr.withUnsafeBytes { Data($0) }
        )

        let repoRoot = TestFixtures.repoRoot
        let env = RollEnv(repoRoot: repoRoot, tempDir: dir, eepromDir: nil, preferGPU: false)
        let crop = FrameCrop(r0: 0, c0: 0, r1: h, c1: w)
        let req = ExportRequest(
            ribbonURL: ribbonURL,
            irRibbonURL: irURL,
            irNoiseURL: irNoiseURL,
            outDir: dir,
            film: .bw,
            engine: .psi3,
            frames: [crop],
            dmin: [60000, 60000, 60000],
            formats: [.jpeg],
            useICE: true
        )
        let meta = RollMeta(
            ribbon: ribbonURL,
            irRibbon: irURL,
            irNoise: irNoiseURL,
            ir: true,
            rows: h,
            cols: w,
            previewScale: 1,
            previewRows: h,
            previewCols: w,
            dmin: [60000, 60000, 60000],
            boxes: [[0, 0, h, w]],
            oem: false,
            preview: dir.appendingPathComponent("preview.jpg")
        )
        let prev = try RollEngine.previewer(env: env, req: req, meta: meta)
        let withoutICE = try prev.frameImageU8(index: 0, size: "big", crop: crop, original: false, icePreview: false)
        let withICE = try prev.frameImageU8(index: 0, size: "big", crop: crop, original: false, icePreview: true)
        #expect(withICE.data == withoutICE.data)
    }

    @Test("makeClippingOverlay tags output CGImage with sRGB colorspace")
    func clippingOverlayUsesSRGB() throws {
        var data = [UInt8](repeating: 128, count: 16 * 16 * 3)
        data[0] = 255; data[1] = 255; data[2] = 255
        data[3] = 0; data[4] = 0; data[5] = 0
        let img = ImageU8(rows: 16, cols: 16, channels: 3, data: data)
        let cg = try #require(RollManager.makeClippingOverlay(from: img))
        #expect(cg.colorSpace?.name == CGColorSpace.sRGB)
    }

    @MainActor
    @Test("Preview size policy uses small proxy for Roll Grid / background and full-res big for 1-up active frame including live edits")
    func previewSizePolicyProxiesAndScrubbing() async throws {
        final class SizeRecordingPreviewer: RollPreviewing, @unchecked Sendable {
            private let lock = NSLock()
            var recorded: [(index: Int, size: String, original: Bool)] = []
            var hasIR: Bool { false }
            func frameJpeg(index i: Int, size: String, crop: FrameCrop, original: Bool, icePreview: Bool) throws -> Data { Data() }
            func frameCGImage(index i: Int, size: String, crop: FrameCrop, original: Bool, icePreview: Bool) throws -> CGImage? {
                lock.lock()
                recorded.append((i, size, original))
                lock.unlock()
                let px = (size == "big") ? 64 : 16
                return Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: px, height: px, r: 100, g: 120, b: 140))
            }
            func frameImageU8(index i: Int, size: String, crop: FrameCrop, original: Bool, icePreview: Bool) throws -> ImageU8 {
                let px = (size == "big") ? 64 : 16
                return FakeRollPreviewer.solidImage(width: px, height: px, r: 100, g: 120, b: 140)
            }
            func snapshot() -> [(index: Int, size: String, original: Bool)] {
                lock.lock()
                defer { lock.unlock() }
                return recorded
            }
            func clear() {
                lock.lock()
                recorded.removeAll()
                lock.unlock()
            }
        }

        let (root, paths) = try makeTempPaths(prefix: "pakon-proxy-size")
        defer { try? FileManager.default.removeItem(at: root) }
        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        let rec = SizeRecordingPreviewer()
        roll.boxes = [
            FrameBox(r0: 0, c0: 0, r1: 64, c1: 64),
            FrameBox(r0: 70, c0: 0, r1: 134, c1: 64),
            FrameBox(r0: 140, c0: 0, r1: 204, c1: 64),
        ]
        roll.frameEdits = [FrameEdit(), FrameEdit(), FrameEdit()]
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.previewer = rec

        func waitIdle() async {
            let deadline = Date().addingTimeInterval(3.0)
            while Date() < deadline && roll.previewRenderInFlight {
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }

        // 1. Roll Grid: ALL tiles request "small" proxy
        roll.adjustViewMode = .roll
        roll.refreshAllPreviews()
        await waitIdle()
        let rollSnap = rec.snapshot()
        #expect(rollSnap.count == 3)
        #expect(rollSnap.allSatisfy { $0.size == "small" })

        // 2. 1-up continuous slider drag: active frame stays full-res "big"
        rec.clear()
        roll.adjustViewMode = .one
        roll.beginContinuousEdit()
        roll.applyEditToSelection { $0.adjust.brightness = 50 }
        await waitIdle()
        roll.commitContinuousEdit()
        let dragSnap = rec.snapshot()
        #expect(dragSnap.contains { $0.index == 0 && $0.size == "big" })
        #expect(!dragSnap.contains { $0.index == 0 && $0.size == "small" })

        // 3. 1-up idle focus: active frame requests "big"
        rec.clear()
        roll.refreshSelectedPreviews(focused: true)
        await waitIdle()
        let idleSnap = rec.snapshot()
        #expect(idleSnap.contains { $0.index == 0 && $0.size == "big" })
    }

    @MainActor
    @Test("Original (Space) preview upgrades from small proxy to full-res big in 1-up, respects ICE, and invalidates on printLut")
    func originalPreviewUpgradesToHighResAndTracksRollSettings() async throws {
        final class OriginalRecordingPreviewer: RollPreviewing, @unchecked Sendable {
            private let lock = NSLock()
            var recorded: [(index: Int, size: String, original: Bool, icePreview: Bool)] = []
            var hasIR: Bool { true }
            func frameJpeg(index i: Int, size: String, crop: FrameCrop, original: Bool, icePreview: Bool) throws -> Data { Data() }
            func frameCGImage(index i: Int, size: String, crop: FrameCrop, original: Bool, icePreview: Bool) throws -> CGImage? {
                lock.lock()
                recorded.append((i, size, original, icePreview))
                lock.unlock()
                let px = (size == "big") ? 64 : 16
                return Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: px, height: px, r: 90, g: 110, b: 130))
            }
            func frameImageU8(index i: Int, size: String, crop: FrameCrop, original: Bool, icePreview: Bool) throws -> ImageU8 {
                let px = (size == "big") ? 64 : 16
                return FakeRollPreviewer.solidImage(width: px, height: px, r: 90, g: 110, b: 130)
            }
            func snapshot() -> [(index: Int, size: String, original: Bool, icePreview: Bool)] {
                lock.lock()
                defer { lock.unlock() }
                return recorded
            }
            func clear() {
                lock.lock()
                recorded.removeAll()
                lock.unlock()
            }
        }

        let (root, paths) = try makeTempPaths(prefix: "pakon-original-hires")
        defer { try? FileManager.default.removeItem(at: root) }
        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        let rec = OriginalRecordingPreviewer()
        roll.film = .c41
        roll.useICE = true
        roll.applyMockState(
            openedURL: root.appendingPathComponent("roll.raw"),
            meta: RollMeta(
                ribbon: root.appendingPathComponent("rib.npy"),
                irRibbon: root.appendingPathComponent("ir.npy"),
                irNoise: nil,
                ir: true,
                rows: 220,
                cols: 64,
                previewScale: 1,
                previewRows: 220,
                previewCols: 64,
                dmin: [60000, 60000, 60000],
                boxes: [[0, 0, 64, 64], [70, 0, 134, 64], [140, 0, 204, 64]],
                oem: false,
                preview: root.appendingPathComponent("preview.jpg")
            ),
            previewStripImage: nil,
            boxes: [
                FrameBox(r0: 0, c0: 0, r1: 64, c1: 64),
                FrameBox(r0: 70, c0: 0, r1: 134, c1: 64),
                FrameBox(r0: 140, c0: 0, r1: 204, c1: 64),
            ],
            frameEdits: [FrameEdit(), FrameEdit(), FrameEdit()],
            adjustImages: [:]
        )
        roll.previewer = rec

        func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 3.0) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return condition()
        }

        // 1. Toggle Original in Roll view: populates small proxies with active ICE setting
        roll.adjustViewMode = .roll
        roll.setShowOriginal(true)
        #expect(await waitUntil { roll.originalAdjustImages.count == 3 })
        let rollSnap = rec.snapshot()
        #expect(rollSnap.count == 3)
        #expect(rollSnap.allSatisfy { $0.original && $0.size == "small" && $0.icePreview })
        #expect(roll.originalAdjustImages[0]?.width == 16)
        #expect(roll.originalAdjustImages[1]?.width == 16)

        // 2. Exit Original, switch to 1-up on frame 1, toggle Original back on:
        //    frame 1 MUST upgrade from cached 16px small thumbnail to 64px big image.
        roll.setShowOriginal(false)
        rec.clear()
        roll.adjustViewMode = .one
        roll.primarySelectedFrameIndex = 1
        roll.selectedFrameIndices = [1]
        roll.setShowOriginal(true)
        #expect(await waitUntil { roll.originalAdjustImages[1]?.width == 64 })
        let oneUpSnap = rec.snapshot()
        #expect(oneUpSnap.contains { $0.index == 1 && $0.original && $0.size == "big" && $0.icePreview })

        // 3. Navigate to frame 2 while Original is on and refresh focused preview:
        //    frame 2 MUST upgrade from 16px small thumbnail to 64px big image.
        rec.clear()
        roll.primarySelectedFrameIndex = 2
        roll.selectedFrameIndices = [2]
        roll.refreshSelectedPreviews(focused: true)
        #expect(await waitUntil { roll.originalAdjustImages[2]?.width == 64 })
        let navSnap = rec.snapshot()
        #expect(navSnap.contains { $0.index == 2 && $0.original && $0.size == "big" })

        // 4. Switching printLut while Original is on invalidates and re-renders active frame at big.
        rec.clear()
        roll.setPrintLut(roll.printLut == .kodak ? .modern : .kodak)
        #expect(await waitUntil { roll.originalAdjustImages[2]?.width == 64 && rec.snapshot().contains { $0.index == 2 && $0.original && $0.size == "big" } })
    }

    @MainActor
    @Test("Auto-orient on enter Adjust: checks default non-skipped frames once, preserves manual edits, respects setting")
    func autoOrientOnEnterAdjustBehavior() async throws {
        // Legacy JSON without autoOrientOnAdjust defaults to true.
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(decoded.autoOrientOnAdjust == true)

        let (root, paths) = try makeTempPaths(prefix: "pakon-auto-orient-enter")
        defer { try? FileManager.default.removeItem(at: root) }

        let services = AutoGradeServices(
            autoOrienter: MockAutoOrienter(suggestion: AutoOrientSuggestion(
                quarterTurnsCW: 1,
                confidence: 0.95,
                reason: "Mock upright"
            ))
        )
        let store = SettingsStore(paths: paths)
        let roll = RollManager(paths: paths, settingsStore: store, autoGradeServices: services)
        func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 5.0) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            return condition()
        }
        roll.film = .c41
        let box0 = FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)
        let box1 = FrameBox(r0: 70, c0: 0, r1: 134, c1: 64)
        let box2 = FrameBox(r0: 140, c0: 0, r1: 204, c1: 64)
        roll.boxes = [box0, box1, box2]
        roll.frameEdits = [
            FrameEdit(),                                        // eligible
            FrameEdit(orient: Orient(rotate: 180)),             // already rotated -> preserve
            FrameEdit(skip: true)                               // skipped -> leave alone
        ]
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.previewer = FakeRollPreviewer()

        // 1. Disabled setting skips automatic pass
        roll.setAutoGradeSettings(autoOrientOnAdjust: false, persist: false)
        roll.autoOrientFramesOnEnterAdjust()
        try? await Task.sleep(nanoseconds: 80_000_000)
        #expect(roll.frameEdits[0].orient.rotate == 0)
        #expect(roll.frameEdits[1].orient.rotate == 180)
        #expect(roll.frameEdits[2].orient.rotate == 0)

        // 2. Enabled setting rotates only default non-skipped frame
        roll.setAutoGradeSettings(autoOrientOnAdjust: true, persist: false)
        roll.autoOrientFramesOnEnterAdjust()
        #expect(await waitUntil { roll.frameEdits[0].orient.rotate == 90 && roll.autoGrade.runtime.hasAutoOrientedBox(box0.id) })
        #expect(roll.frameEdits[1].orient.rotate == 180)
        #expect(roll.frameEdits[2].orient.rotate == 0)

        // 3. Second pass on same boxes skips already-checked frame even if reset to 0°
        roll.frameEdits[0].orient = Orient()
        let box3 = FrameBox(r0: 210, c0: 0, r1: 274, c1: 64)
        roll.boxes.append(box3)
        roll.frameEdits.append(FrameEdit())
        roll.autoOrientFramesOnEnterAdjust()
        #expect(await waitUntil { roll.frameEdits[3].orient.rotate == 90 && roll.autoGrade.runtime.hasAutoOrientedBox(box3.id) })
        #expect(roll.frameEdits[0].orient.rotate == 0)
    }

    @MainActor
    @Test("Auto-orient persists across relaunch, respects legacy sidecars, and never overwrites in-flight manual rotations")
    func autoOrientPersistsAcrossReloadAndRespectsManualRotations() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-auto-orient-persist")
        defer { try? FileManager.default.removeItem(at: root) }

        let rawURL = root.appendingPathComponent("previous_scan.raw")
        try Data([0, 1, 2, 3]).write(to: rawURL)
        let dummyRibbon = root.appendingPathComponent("ribbon.bin")
        let dummyPreview = root.appendingPathComponent("preview.png")
        let meta = RollMeta(
            ribbon: dummyRibbon,
            rows: 400,
            cols: 64,
            previewRows: 100,
            previewCols: 16,
            preview: dummyPreview
        )

        func waitUntil(_ condition: @MainActor () -> Bool, timeout: TimeInterval = 5.0) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            return condition()
        }

        let rotateServices = AutoGradeServices(
            autoOrienter: MockAutoOrienter(suggestion: AutoOrientSuggestion(
                quarterTurnsCW: 1,
                confidence: 0.95,
                reason: "Mock upright"
            ))
        )

        // 1. Session 1: auto-orient rotates frame 0 to 90°, user manually rotates it back to 0°, and quits.
        do {
            let sidecarStore = SidecarStore()
            let roll = RollManager(
                paths: paths,
                settingsStore: SettingsStore(paths: paths),
                sidecarStore: sidecarStore,
                autoGradeServices: rotateServices
            )
            let box0 = FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)
            let box1 = FrameBox(r0: 70, c0: 0, r1: 134, c1: 64)
            roll.applyMockState(
                openedURL: rawURL,
                meta: meta,
                previewStripImage: nil,
                boxes: [box0, box1],
                frameEdits: [FrameEdit(), FrameEdit(orient: Orient(rotate: 180))],
                adjustImages: [:]
            )
            roll.previewer = FakeRollPreviewer()
            roll.setAutoGradeSettings(autoOrientOnAdjust: true, persist: false)
            roll.autoOrientFramesOnEnterAdjust()
            #expect(await waitUntil { roll.frameEdits[0].orient.rotate == 90 && roll.autoGrade.runtime.hasAutoOrientedBox(box0.id) })

            // User manually rotates frame 0 back to 0°
            roll.selectedFrameIndices = [0]
            roll.applyEditToSelection { $0.orient.rotate = 0 }
            #expect(roll.frameEdits[0].orient.rotate == 0)
            #expect(roll.flushPendingSidecarWritesAndWait(timeout: 2.0))

            let snap = sidecarStore.readSnapshot(for: rawURL)
            let saved = try #require(RollManager.loadPersistedEdits(from: snap))
            #expect(saved.frames[0].orient.rotate == 0)
            #expect(saved.frames[1].orient.rotate == 180)
            #expect(saved.autoOrientedFrames == [true, true])

            // Frame undo preserves auto-oriented box state
            roll.addDefaultBox()
            #expect(roll.boxes.count == 3)
            roll.undoFrames()
            #expect(roll.boxes.count == 2)
            #expect(roll.autoGrade.runtime.hasAutoOrientedBox(box0.id))
        }

        // 2. Session 2 (fresh RollManager & new FrameBox UUIDs): reload previous scan and enter Adjust.
        //    Manual rotation back to 0° MUST NOT be undone; only a newly added frame is auto-oriented.
        do {
            let sidecarStore = SidecarStore()
            let snap = sidecarStore.readSnapshot(for: rawURL)
            let loaded = try #require(RollManager.loadPersistedEdits(from: snap))

            let roll2 = RollManager(
                paths: paths,
                settingsStore: SettingsStore(paths: paths),
                sidecarStore: sidecarStore,
                autoGradeServices: rotateServices
            )
            let freshBox0 = FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)
            let freshBox1 = FrameBox(r0: 70, c0: 0, r1: 134, c1: 64)
            roll2.applyMockState(
                openedURL: rawURL,
                meta: meta,
                previewStripImage: nil,
                boxes: [freshBox0, freshBox1],
                frameEdits: [],
                adjustImages: [:]
            )
            roll2.restoreEditsAfterPrescan(loaded)
            roll2.previewer = FakeRollPreviewer()
            roll2.setAutoGradeSettings(autoOrientOnAdjust: true, persist: false)

            roll2.autoOrientFramesOnEnterAdjust()
            try? await Task.sleep(nanoseconds: 80_000_000)
            #expect(roll2.frameEdits[0].orient.rotate == 0)
            #expect(roll2.frameEdits[1].orient.rotate == 180)
            #expect(roll2.autoGrade.runtime.hasAutoOrientedBox(freshBox0.id))
            #expect(roll2.autoGrade.runtime.hasAutoOrientedBox(freshBox1.id))

            // Adding a brand-new box still auto-orients only the new box
            let newBox2 = FrameBox(r0: 140, c0: 0, r1: 204, c1: 64)
            roll2.boxes.append(newBox2)
            roll2.frameEdits.append(FrameEdit())
            roll2.autoOrientFramesOnEnterAdjust()
            #expect(await waitUntil { roll2.frameEdits[2].orient.rotate == 90 && roll2.autoGrade.runtime.hasAutoOrientedBox(newBox2.id) })
            #expect(roll2.frameEdits[0].orient.rotate == 0)
            #expect(roll2.frameEdits[1].orient.rotate == 180)
        }

        // 3. Legacy sidecar (no autoOrientedFrames field): reloading must not undo manual 0° orientation.
        do {
            let legacyJSON = """
            {
              "colorEngine": "psi3",
              "colourLock": false,
              "anchorBlackPoint": false,
              "frames": [
                { "orient": { "rotate": 0, "flipH": false, "flipV": false }, "skip": false },
                { "orient": { "rotate": 270, "flipH": false, "flipV": false }, "skip": false }
              ]
            }
            """
            let legacyEdits = try JSONDecoder().decode(PersistedRollEdits.self, from: Data(legacyJSON.utf8))
            #expect(legacyEdits.autoOrientedFrames == nil)

            let roll3 = RollManager(
                paths: paths,
                settingsStore: SettingsStore(paths: paths),
                autoGradeServices: rotateServices
            )
            let box0 = FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)
            let box1 = FrameBox(r0: 70, c0: 0, r1: 134, c1: 64)
            roll3.boxes = [box0, box1]
            roll3.restoreEditsAfterPrescan(legacyEdits)
            roll3.previewer = FakeRollPreviewer()
            roll3.setAutoGradeSettings(autoOrientOnAdjust: true, persist: false)

            roll3.autoOrientFramesOnEnterAdjust()
            try? await Task.sleep(nanoseconds: 80_000_000)
            #expect(roll3.frameEdits[0].orient.rotate == 0)
            #expect(roll3.frameEdits[1].orient.rotate == 270)
        }

        // 4. All-upright pass still persists autoOrientedFrames to sidecar so reload does not re-check.
        do {
            let uprightRaw = root.appendingPathComponent("upright_scan.raw")
            try Data([4, 5, 6, 7]).write(to: uprightRaw)
            let sidecarStore = SidecarStore()
            let uprightServices = AutoGradeServices(
                autoOrienter: MockAutoOrienter(suggestion: AutoOrientSuggestion(
                    quarterTurnsCW: 0,
                    confidence: 0.9,
                    reason: "Already upright"
                ))
            )
            let roll4 = RollManager(
                paths: paths,
                settingsStore: SettingsStore(paths: paths),
                sidecarStore: sidecarStore,
                autoGradeServices: uprightServices
            )
            let box0 = FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)
            roll4.applyMockState(
                openedURL: uprightRaw,
                meta: meta,
                previewStripImage: nil,
                boxes: [box0],
                frameEdits: [FrameEdit()],
                adjustImages: [:]
            )
            roll4.previewer = FakeRollPreviewer()
            roll4.setAutoGradeSettings(autoOrientOnAdjust: true, persist: false)
            roll4.autoOrientFramesOnEnterAdjust()
            #expect(await waitUntil { roll4.autoGrade.runtime.hasAutoOrientedBox(box0.id) })
            #expect(roll4.flushPendingSidecarWritesAndWait(timeout: 2.0))

            let snap = sidecarStore.readSnapshot(for: uprightRaw)
            let saved = try #require(RollManager.loadPersistedEdits(from: snap))
            #expect(saved.autoOrientedFrames == [true])
        }

        // 5. Manual rotation while auto-orient is in-flight is never overwritten.
        do {
            actor OrientGate {
                private var startedCount = 0
                private var startWaiters: [CheckedContinuation<Void, Never>] = []
                private var released = false
                private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

                func enterAndWait() async {
                    startedCount += 1
                    if startedCount >= 2 {
                        let waiters = startWaiters
                        startWaiters.removeAll()
                        for w in waiters { w.resume() }
                    }
                    if !released {
                        await withCheckedContinuation { cont in
                            releaseWaiters.append(cont)
                        }
                    }
                }

                func waitUntilStarted() async {
                    if startedCount >= 2 { return }
                    await withCheckedContinuation { cont in
                        startWaiters.append(cont)
                    }
                }

                func release() {
                    released = true
                    let waiters = releaseWaiters
                    releaseWaiters.removeAll()
                    for w in waiters { w.resume() }
                }
            }

            struct GatedAutoOrienter: AutoOrienting {
                let gate: OrientGate
                func detect(image: ImageU8) async -> AutoOrientSuggestion {
                    await gate.enterAndWait()
                    return AutoOrientSuggestion(quarterTurnsCW: 1, confidence: 0.95, reason: "Delayed mock")
                }
            }

            let gate = OrientGate()
            let roll5 = RollManager(
                paths: paths,
                settingsStore: SettingsStore(paths: paths),
                autoGradeServices: AutoGradeServices(autoOrienter: GatedAutoOrienter(gate: gate))
            )
            let box0 = FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)
            let box1 = FrameBox(r0: 70, c0: 0, r1: 134, c1: 64)
            let box2 = FrameBox(r0: 140, c0: 0, r1: 204, c1: 64)
            roll5.boxes = [box0, box1, box2]
            roll5.frameEdits = [FrameEdit(), FrameEdit(), FrameEdit()]
            roll5.previewer = FakeRollPreviewer()
            roll5.setAutoGradeSettings(autoOrientOnAdjust: true, persist: false)

            roll5.autoOrientFramesOnEnterAdjust()
            await gate.waitUntilStarted()

            // User manually rotates frame 0 to 270° and rotates frame 1 to 90° then back to 0°
            roll5.selectedFrameIndices = [0]
            roll5.applyEditToSelection { $0.orient.rotate = 270 }
            roll5.selectedFrameIndices = [1]
            roll5.applyEditToSelection { $0.orient.rotate = 90 }
            roll5.applyEditToSelection { $0.orient.rotate = 0 }

            await gate.release()
            #expect(await waitUntil { roll5.autoGrade.runtime.hasAutoOrientedBox(box2.id) && roll5.frameEdits[2].orient.rotate == 90 })
            #expect(roll5.frameEdits[0].orient.rotate == 270)
            #expect(roll5.frameEdits[1].orient.rotate == 0)
            #expect(roll5.frameEdits[2].orient.rotate == 90)
        }
    }

    @Test("computeHistogram(from: CGImage) matches ImageU8 for packed RGB, grayscale, and fallback RGBA images")
    func directCGImageHistogramParity() throws {
        // 1. Packed 24-bit RGB CGImage from Output.cgImage(fromRGB8:)
        var rgbData = [UInt8](repeating: 0, count: 32 * 24 * 3)
        for i in 0..<(32 * 24) {
            if i == 0 {
                rgbData[i * 3] = 0; rgbData[i * 3 + 1] = 0; rgbData[i * 3 + 2] = 0
            } else if i == 1 {
                rgbData[i * 3] = 255; rgbData[i * 3 + 1] = 255; rgbData[i * 3 + 2] = 255
            } else {
                rgbData[i * 3] = UInt8((i * 7) % 256)
                rgbData[i * 3 + 1] = UInt8((i * 13 + 40) % 256)
                rgbData[i * 3 + 2] = UInt8((i * 19 + 80) % 256)
            }
        }
        let rgbU8 = ImageU8(rows: 24, cols: 32, channels: 3, data: rgbData)
        let rgbCG = try #require(Output.cgImage(fromRGB8: rgbU8))
        #expect(RollManager.computeHistogram(from: rgbCG) == RollManager.computeHistogram(from: rgbU8))

        // 2. Packed 8-bit grayscale CGImage
        var greyData = [UInt8](repeating: 0, count: 32 * 24)
        for i in 0..<(32 * 24) {
            greyData[i] = UInt8((i * 11) % 256)
        }
        let greyU8 = ImageU8(rows: 24, cols: 32, channels: 1, data: greyData)
        let greyCG = try #require(Output.cgImage(fromRGB8: greyU8))
        #expect(RollManager.computeHistogram(from: greyCG) == RollManager.computeHistogram(from: greyU8))

        // 3. Fallback 32-bit premultiplied RGBA CGImage (hits CGContext fallback path)
        var rgba = [UInt8](repeating: 0, count: 16 * 16 * 4)
        for i in 0..<(16 * 16) {
            rgba[i * 4] = 200
            rgba[i * 4 + 1] = 100
            rgba[i * 4 + 2] = 40
            rgba[i * 4 + 3] = 255
        }
        let ctx = try #require(rgba.withUnsafeMutableBytes { raw -> CGContext? in
            CGContext(
                data: raw.baseAddress,
                width: 16,
                height: 16,
                bitsPerComponent: 8,
                bytesPerRow: 16 * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            )
        })
        let rgbaCG = try #require(ctx.makeImage())
        let hist = RollManager.computeHistogram(from: rgbaCG)
        #expect(hist.r[200 >> 2] == 1.0)
        #expect(hist.g[100 >> 2] == 1.0)
        #expect(hist.b[40 >> 2] == 1.0)
        #expect(hist.clippedLowPct == 0)
        #expect(hist.clippedHighPct == 0)
    }

    @MainActor
    @Test("requestActiveVisuals coalesces rapid updates onto the latest histogram and cancelActiveVisuals drops stale work")
    func requestActiveVisualsCoalescingAndCancel() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-visuals-coalesce")
        defer { try? FileManager.default.removeItem(at: root) }
        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))

        let darkCG = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 64, height: 64, r: 20, g: 20, b: 20)))
        let midCG = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 64, height: 64, r: 128, g: 128, b: 128)))
        let brightCG = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 64, height: 64, r: 240, g: 240, b: 240)))

        var received: [HistogramData] = []
        roll.requestActiveVisuals(image: darkCG, computeHistogram: true, computeClipping: false) { hist, _ in
            if let hist { received.append(hist) }
        }
        roll.requestActiveVisuals(image: midCG, computeHistogram: true, computeClipping: false) { hist, _ in
            if let hist { received.append(hist) }
        }
        roll.requestActiveVisuals(image: brightCG, computeHistogram: true, computeClipping: false) { hist, _ in
            if let hist { received.append(hist) }
        }

        let expectedBright = RollManager.computeHistogram(from: brightCG)
        let deadline = Date().addingTimeInterval(3.0)
        while received.last != expectedBright && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(received.last == expectedBright)
        #expect(received.count <= 2)

        // Cancelling immediately after queueing must prevent stale completion delivery.
        var cancelledFired = false
        roll.requestActiveVisuals(image: darkCG, computeHistogram: true, computeClipping: false) { _, _ in
            cancelledFired = true
        }
        roll.cancelActiveVisuals()
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!cancelledFired)
    }

    @MainActor
    @Test("Opening a new roll (raw or planar) clears active export state and runPrescan ignores active exports")
    func openRawResetsIsExportingState() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-export-reset-new-roll")
        defer { try? FileManager.default.removeItem(at: root) }

        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        let raw1 = paths.defaultWorkDir.appendingPathComponent("roll1.raw")
        let raw2 = paths.defaultWorkDir.appendingPathComponent("roll2.raw")
        let planarDir = paths.defaultWorkDir.appendingPathComponent("planar-roll")
        try Data(repeating: 0x11, count: 512).write(to: raw1)
        try Data(repeating: 0x22, count: 512).write(to: raw2)
        try FileManager.default.createDirectory(at: planarDir, withIntermediateDirectories: true)
        var planarBytes = Data()
        for val: UInt32 in [16, 2, 2, 48] {
            var le = val.littleEndian
            withUnsafeBytes(of: &le) { planarBytes.append(contentsOf: $0) }
        }
        planarBytes.append(Data(repeating: 0x33, count: 2 * 2 * 6))
        try planarBytes.write(to: planarDir.appendingPathComponent("frame_01.raw"))

        // Simulate an active export on roll1: runPrescan must refuse to run so rollSessionGen cannot strand isExporting.
        roll.openRaw(raw1)
        roll.export.isExporting = true
        roll.export.exportProgressStep = "Exporting 1/40"
        roll.export.exportProgressFraction = 0.25
        roll.runPrescan()
        #expect(!roll.isBusy)
        #expect(roll.export.isExporting)

        // Switching to roll2 via openRaw clears active export state.
        roll.openRaw(raw2)
        #expect(!roll.export.isExporting)
        #expect(roll.export.exportProgressStep.isEmpty)
        #expect(roll.export.exportProgressFraction == 0.0)
        #expect(roll.export.exportOrderName == "roll2")

        // Switching to a planar folder also clears active export state.
        roll.export.isExporting = true
        roll.export.exportProgressStep = "Exporting 2/40"
        roll.export.exportProgressFraction = 0.5
        roll.openPlanarFolder(planarDir)
        #expect(!roll.export.isExporting)
        #expect(roll.export.exportProgressStep.isEmpty)
        #expect(roll.export.exportProgressFraction == 0.0)
        #expect(roll.export.exportOrderName == "planar-roll")
    }

    @MainActor
    @Test("RollManager.runExport surfaces explicit errors instead of silent no-ops on invalid preconditions")
    func runExportSurfacesPreconditionErrors() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-export-preconditions")
        defer { try? FileManager.default.removeItem(at: root) }

        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))

        // 1. No roll loaded
        roll.runExport(requestedOrderName: "000001", formats: [.jpeg])
        #expect(!roll.export.isExporting)
        #expect(roll.export.lastExportError == "Open a roll to export.")

        // Load mock roll
        let rawURL = paths.defaultWorkDir.appendingPathComponent("000001.raw")
        try Data(repeating: 0x11, count: 512).write(to: rawURL)
        let meta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: false,
            rows: 200,
            cols: 100,
            previewRows: 200,
            previewCols: 100,
            dmin: [1.0, 1.0, 1.0],
            boxes: [[10, 0, 150, 100]],
            oem: false,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        roll.applyMockState(
            openedURL: rawURL,
            meta: meta,
            previewStripImage: nil,
            boxes: [FrameBox(r0: 10, c0: 0, r1: 150, c1: 100)],
            frameEdits: [FrameEdit()],
            adjustImages: [:]
        )

        // 2. Empty formats
        roll.runExport(requestedOrderName: "000001", formats: [])
        #expect(!roll.export.isExporting)
        #expect(roll.export.lastExportError == "Select at least one output format.")

        // 3. No frame crops
        let savedBoxes = roll.boxes
        roll.boxes = []
        roll.runExport(requestedOrderName: "000001", formats: [.jpeg])
        #expect(!roll.export.isExporting)
        #expect(roll.export.lastExportError == "No frame crops to export.")
        roll.boxes = savedBoxes

        // 4. All frames skipped
        roll.frameEdits[0].skip = true
        roll.runExport(requestedOrderName: "000001", formats: [.jpeg])
        #expect(!roll.export.isExporting)
        #expect(roll.export.lastExportError == "All frames are skipped.")

        // 5. Busy roll
        roll.frameEdits[0].skip = false
        roll.isBusy = true
        roll.runExport(requestedOrderName: "000001", formats: [.jpeg])
        #expect(!roll.export.isExporting)
        #expect(roll.export.lastExportError == "Waiting for roll processing to finish before exporting.")
        roll.isBusy = false
    }

    @MainActor
    @Test("dxIsoOverride updates RollPreviewer filmISO, falls back to meta DX ISO, and ignores non-positive overrides")
    func dxIsoOverrideUpdatesPreviewerFilmISO() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-dx-iso-previewer")
        defer { try? FileManager.default.removeItem(at: root) }
        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))

        let fake = FakeRollPreviewer()
        let meta = RollMeta(
            ribbon: root.appendingPathComponent("ribbon.npy"),
            ir: false,
            rows: 48,
            cols: 64,
            previewRows: 48,
            previewCols: 64,
            dmin: [1.0, 1.0, 1.0],
            boxes: [[0, 0, 48, 64]],
            dx: FilmInfo(name: "Kodak 800", iso: 800, product: 97, generation: 10),
            baseK: 4,
            preview: root.appendingPathComponent("strip.png")
        )
        roll.meta = meta
        roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 48, c1: 64)]
        roll.previewer = fake
        roll.previewerSignature = roll.currentPreviewSignature()

        #expect(roll.resolvedFilmISO() == 800)

        // Setting an explicit override pushes it to the live previewer immediately.
        roll.dxIsoOverride = " 1600 "
        #expect(roll.resolvedFilmISO() == 1600)
        #expect(fake.recordedFilmISOs.last == .some(1600))
        #expect(roll.parsedDxOverride(meta: meta)?.iso == 1600)

        // Setting "0" restores DX ISO (800) and parsedDxOverride must NOT clobber meta.dx.iso with 0.
        roll.dxIsoOverride = "0"
        #expect(roll.resolvedFilmISO() == 800)
        #expect(fake.recordedFilmISOs.last == .some(800))
        #expect(roll.parsedDxOverride(meta: meta) == nil)
        roll.dxFilmOverride = "Custom 800"
        #expect(roll.parsedDxOverride(meta: meta)?.name == "Custom 800")
        #expect(roll.parsedDxOverride(meta: meta)?.iso == 800)
        roll.dxFilmOverride = ""

        // Non-positive / invalid / overflow edits that keep resolved ISO at 800 must NOT spam setFilmISO.
        let countAt800 = fake.recordedFilmISOs.count
        for invalid in ["not-an-iso", "-800", "999999999999999", ""] {
            roll.dxIsoOverride = invalid
            #expect(roll.resolvedFilmISO() == 800)
            #expect(roll.parsedDxOverride(meta: meta) == nil)
        }
        #expect(fake.recordedFilmISOs.count == countAt800)

        // activePreviewerIfMatching also keeps filmISO synced.
        let countBefore = fake.recordedFilmISOs.count
        _ = roll.activePreviewerIfMatching
        #expect(fake.recordedFilmISOs.count == countBefore + 1)
        #expect(fake.recordedFilmISOs.last == .some(800))

        // Planar / no-DX roll (meta.dx == nil): clearing override reverts filmISO to nil.
        let noDxMeta = RollMeta(
            ribbon: root.appendingPathComponent("ribbon.npy"),
            ir: false,
            rows: 48,
            cols: 64,
            previewRows: 48,
            previewCols: 64,
            dmin: [1.0, 1.0, 1.0],
            boxes: [[0, 0, 48, 64]],
            dx: nil,
            baseK: 4,
            preview: root.appendingPathComponent("strip.png")
        )
        roll.meta = noDxMeta
        roll.dxIsoOverride = "800"
        #expect(roll.resolvedFilmISO() == 800)
        #expect(fake.recordedFilmISOs.last == .some(800))
        roll.dxIsoOverride = ""
        #expect(roll.resolvedFilmISO() == nil)
        #expect(fake.recordedFilmISOs.last == .some(nil))
    }

    @MainActor
    @Test("Print LUT settings default, legacy sidecar restore, 1-step Undo/Redo, export signature, and roll-close reset")
    func printLutSettingsPersistenceUndoAndRollLifecycle() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-printlut-core")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. AppSettings default & resilient decode
        let defaultSettings = AppSettings()
        #expect(defaultSettings.lastPrintLut == "modern")
        #expect(defaultSettings.printLut == .modern)

        let legacySettingsData = Data(#"{"lastEngine":"psi3","colourLock":false}"#.utf8)
        let decodedLegacySettings = try JSONDecoder().decode(AppSettings.self, from: legacySettingsData)
        #expect(decodedLegacySettings.lastPrintLut == "modern")
        #expect(decodedLegacySettings.printLut == .modern)

        let unknownSettingsData = Data(#"{"lastPrintLut":"future_lut_v99"}"#.utf8)
        let decodedUnknownSettings = try JSONDecoder().decode(AppSettings.self, from: unknownSettingsData)
        #expect(decodedUnknownSettings.printLut == .modern)

        // 2. PersistedRollEdits legacy nil -> .kodak, unknown -> .modern, explicit round-trip
        let legacyEditsJSON = Data(#"{"boxes":[[0,0,48,64]],"frameEdits":[],"colorEngine":"psi3"}"#.utf8)
        let legacyEdits = try JSONDecoder().decode(PersistedRollEdits.self, from: legacyEditsJSON)
        #expect(legacyEdits.printLut == nil)

        let store = SettingsStore(paths: paths)
        let roll = RollManager(paths: paths, settingsStore: store)
        #expect(roll.printLut == .modern)

        let fake = FakeRollPreviewer()
        let meta = RollMeta(
            ribbon: root.appendingPathComponent("ribbon.npy"),
            ir: false,
            rows: 48,
            cols: 64,
            previewRows: 48,
            previewCols: 64,
            dmin: [1.0, 1.0, 1.0],
            boxes: [[0, 0, 48, 64]],
            baseK: 4,
            preview: root.appendingPathComponent("strip.png")
        )
        roll.meta = meta
        roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 48, c1: 64)]
        roll.frameEdits = [FrameEdit()]
        roll.previewer = fake
        roll.previewerSignature = roll.currentPreviewSignature()

        // Restoring legacy sidecar without printLut must choose .kodak to preserve older edits
        roll.restoreEditsAfterPrescan(legacyEdits)
        #expect(roll.printLut == .kodak)

        // Restoring unknown printLut string must fall back safely to .modern
        let unknownEditsJSON = Data(#"{"boxes":[[0,0,48,64]],"frameEdits":[],"printLut":"future_lut_v99"}"#.utf8)
        let unknownEdits = try JSONDecoder().decode(PersistedRollEdits.self, from: unknownEditsJSON)
        roll.restoreEditsAfterPrescan(unknownEdits)
        #expect(roll.printLut == .modern)

        // 3. setPrintLut updates previewer, export signature, and supports 1-step Undo/Redo without tearing down previewer
        let sigModern = roll.currentExportSignature()
        let recordedBefore = fake.recordedPrintLuts.count
        roll.setPrintLut(.modern) // no-op when already .modern
        #expect(fake.recordedPrintLuts.count == recordedBefore)
        #expect(!roll.canUndoAdjust)

        roll.setPrintLut(.kodak)
        #expect(roll.printLut == .kodak)
        #expect(fake.recordedPrintLuts.last == .kodak)
        #expect(roll.previewer as AnyObject === fake)
        #expect(roll.currentExportSignature() != sigModern)
        #expect(roll.canUndoAdjust)

        roll.undoAdjust()
        #expect(roll.printLut == .modern)
        #expect(fake.recordedPrintLuts.last == .modern)
        #expect(roll.previewer as AnyObject === fake)
        #expect(roll.currentExportSignature() == sigModern)

        roll.redoAdjust()
        #expect(roll.printLut == .kodak)
        #expect(fake.recordedPrintLuts.last == .kodak)
        #expect(roll.previewer as AnyObject === fake)

        // 4. Closing roll resets printLut back to SettingsStore default (.modern), preventing stale .kodak leaks
        roll.closeRoll()
        #expect(roll.printLut == .modern)

        // 5. Sidecar .edits round-trip & userModifiedPrintLut precedence
        let rawURL = root.appendingPathComponent("lut_roundtrip.raw")
        try Data([1, 2, 3, 4]).write(to: rawURL)
        let sidecarStore = SidecarStore()
        let rollSave = RollManager(paths: paths, settingsStore: store, sidecarStore: sidecarStore)
        rollSave.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: meta,
            previewStripImage: nil,
            boxes: [FrameBox(r0: 0, c0: 0, r1: 48, c1: 64)],
            frameEdits: [FrameEdit()],
            adjustImages: [:]
        )
        rollSave.setPrintLut(.kodak)
        #expect(rollSave.flushPendingSidecarWritesAndWait(timeout: 2.0))
        let snap = sidecarStore.readSnapshot(for: rawURL)
        let loaded = try #require(RollManager.loadPersistedEdits(from: snap))
        #expect(loaded.printLut == "kodak")

        // User explicitly chooses .modern before restore -> user choice takes precedence over saved .kodak
        let rollPrecedence = RollManager(paths: paths, settingsStore: store, sidecarStore: sidecarStore)
        rollPrecedence.boxes = [FrameBox(r0: 0, c0: 0, r1: 48, c1: 64)]
        rollPrecedence.frameEdits = [FrameEdit()]
        rollPrecedence.setPrintLut(.kodak)
        rollPrecedence.setPrintLut(.modern) // sets userModifiedPrintLut = true
        rollPrecedence.restoreEditsAfterPrescan(loaded)
        #expect(rollPrecedence.printLut == .modern)
    }

    @MainActor
    @Test("setPrintLut cancels in-flight Lab Director, clears Tap-to-Balance flags, and cancels active visuals")
    func setPrintLutCancelsInFlightWorkCleanly() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-printlut-cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        let gate = AsyncGate()
        let mockLD = MockLabDirectorClient(
            avail: .available,
            perFrameHandler: { _, fCtx in
                gate.wait()
                return AutoGrade.DirectorRollDirective(
                    summary: "Stale old-LUT directive",
                    greenDelta: 65,
                    usedAppleIntelligence: true,
                    confidence: 0.9
                )
            }
        )
        let roll = RollManager(
            paths: paths,
            settingsStore: SettingsStore(paths: paths),
            autoGradeServices: AutoGradeServices(labDirector: mockLD)
        )
        let beforeImg = try #require(Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 16, height: 16, r: 140, g: 110, b: 140)))
        roll.applyMockState(
            openedURL: nil,
            inferredFilm: .c41,
            meta: nil,
            previewStripImage: nil,
            boxes: [FrameBox(r0: 0, c0: 0, r1: 64, c1: 64)],
            frameEdits: [FrameEdit()],
            adjustImages: [0: beforeImg]
        )
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.previewer = FakeRollPreviewer()

        // Simulate active Tap-to-Balance UI state plus an in-flight Lab Director batch
        roll.autoGrade.isSegmentingTapTarget = true
        roll.autoGrade.tapBalanceOverlayText = "Segmenting neutral region…"

        roll.submitLabDirectorPrompt("fix cast")
        let entered = await Task.detached { gate.waitUntilEntered(timeout: 3.0) }.value
        #expect(entered)
        #expect(roll.autoGrade.isRunningLabDirector)

        // Queue an active visuals computation and confirm setPrintLut cancels it before delivery
        var staleVisualsDelivered = false
        roll.requestActiveVisuals(image: beforeImg, computeHistogram: true, computeClipping: false) { _, _ in
            staleVisualsDelivered = true
        }

        // Switching Print LUT must cancel Lab Director, visuals, and clear all stale UI flags immediately
        roll.setPrintLut(.kodak)
        #expect(!roll.autoGrade.isRunningLabDirector)
        #expect(!roll.autoGrade.isSegmentingTapTarget)
        #expect(roll.autoGrade.tapBalanceOverlayText == nil)

        // Release blocked Lab Director worker and confirm it does NOT write stale edits or resurrect compare state
        gate.release()
        let exited = await Task.detached { gate.waitUntilExited(timeout: 3.0) }.value
        #expect(exited)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(!staleVisualsDelivered)
        #expect(roll.frameEdits[0].adjust.green == 0)
        #expect(!roll.autoGrade.hasLabDirectorCompare)
        #expect(!roll.autoGrade.isRunningLabDirector)
    }

    @MainActor
    @Test("B&W ICE previewer request disables ICE even when useICE and IR are true, and FilmKind capabilities stay consistent")
    func bwPreviewerRequestDisablesICEAndFilmCapabilities() throws {
        // FilmKind capabilities matrix
        #expect(FilmKind.c41.shortBadge == "C-41")
        #expect(FilmKind.bw.shortBadge == "B&W")
        #expect(FilmKind.bwc41.shortBadge == "B&W")
        #expect(FilmKind.slide.shortBadge == "Slide")
        #expect(!FilmKind.c41.detailedLabel.isEmpty && !FilmKind.bw.detailedLabel.isEmpty)
        #expect(!FilmKind.bw.supportsICE)
        #expect(FilmKind.c41.supportsICE && FilmKind.bwc41.supportsICE && FilmKind.slide.supportsICE)
        #expect(FilmKind.bw.defaultICE(userPreference: true) == false)
        #expect(FilmKind.bwc41.defaultICE(userPreference: false) == true)
        #expect(FilmKind.c41.defaultICE(userPreference: false) == false)
        #expect(FilmKind.c41.defaultICE(userPreference: true) == true)
        #expect(FilmKind.slide.defaultICE(userPreference: false) == false)
        #expect(FilmKind.c41.supportsColorWBTools && FilmKind.slide.supportsColorWBTools)
        #expect(!FilmKind.bw.supportsColorWBTools && !FilmKind.bwc41.supportsColorWBTools)
        #expect(FilmKind.bw.supportsBWToneControls && FilmKind.bwc41.supportsBWToneControls)
        #expect(!FilmKind.c41.supportsBWToneControls && !FilmKind.slide.supportsBWToneControls)
        #expect(FilmKind.bw.iceUnavailableReason(hasIR: true) != nil)
        #expect(FilmKind.c41.iceUnavailableReason(hasIR: false) != nil)
        #expect(FilmKind.c41.iceUnavailableReason(hasIR: true) == nil)
        #expect(FilmKind.bw.scratchRemovalTitle.localizedCaseInsensitiveContains("B&W"))

        // Live previewer ExportRequest must enforce film.effectiveICE(requested:hasIR:)
        let (root, paths) = try makeTempPaths(prefix: "pakon-bw-ice-preview")
        defer { try? FileManager.default.removeItem(at: root) }
        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        let irMeta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            irRibbon: paths.tempDir.appendingPathComponent("ir.npy"),
            ir: true,
            rows: 400,
            cols: 200,
            previewRows: 100,
            previewCols: 50,
            boxes: [[0, 0, 200, 200]],
            oem: true,
            engines: [],
            baseK: 1,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        let noIrMeta = RollMeta(
            ribbon: irMeta.ribbon,
            ir: false,
            rows: 400,
            cols: 200,
            previewRows: 100,
            previewCols: 50,
            boxes: [[0, 0, 200, 200]],
            oem: true,
            engines: [],
            baseK: 1,
            preview: irMeta.preview
        )
        roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 200, c1: 200)]
        roll.frameEdits = [FrameEdit()]
        let crops = roll.makeFrameCrops(forAll: true)

        // Regression: Silver B&W with useICE=true and meta.ir=true MUST still pass useICE=false
        roll.film = .bw
        roll.useICE = true
        roll.meta = irMeta
        #expect(roll.effectivePreviewICE == false)
        #expect(roll.makePreviewExportRequest(meta: irMeta, crops: crops).useICE == false)

        // C-41, B&W C-41, and Slide with IR + useICE=true pass useICE=true; without IR pass false
        for supportedFilm in [FilmKind.c41, .bwc41, .slide] {
            roll.film = supportedFilm
            roll.useICE = true
            roll.meta = irMeta
            #expect(roll.effectivePreviewICE == true)
            #expect(roll.makePreviewExportRequest(meta: irMeta, crops: crops).useICE == true)
            #expect(roll.makePreviewExportRequest(meta: noIrMeta, crops: crops).useICE == false)
            roll.useICE = false
            #expect(roll.makePreviewExportRequest(meta: irMeta, crops: crops).useICE == false)
        }
    }

    @Test("UndoHistory enforces bounded maxDepth, pushes/undoes/redoes symmetrically, and clears redo on new push")
    func undoHistoryBoundedBehavior() {
        var history = UndoHistory<Int>(maxDepth: 3)
        #expect(!history.canUndo && !history.canRedo)
        #expect(history.undo(current: 0) == nil)
        #expect(history.redo(current: 0) == nil)

        // Push 4 snapshots into depth-3 history -> oldest (1) evicted
        history.push(1)
        history.push(2)
        history.push(3)
        history.push(4)
        #expect(history.undoCount == 3)
        #expect(history.canUndo && !history.canRedo)

        // Undo through 4 -> 3 -> 2 -> nil
        #expect(history.undo(current: 5) == 4)
        #expect(history.canRedo && history.redoCount == 1)
        #expect(history.undo(current: 4) == 3)
        #expect(history.undo(current: 3) == 2)
        #expect(history.undo(current: 2) == nil)
        #expect(!history.canUndo && history.redoCount == 3)

        // Redo restores 3 -> 4, then new push clears remaining redo (5)
        #expect(history.redo(current: 2) == 3)
        #expect(history.redo(current: 3) == 4)
        #expect(history.redoCount == 1)
        history.push(40)
        #expect(!history.canRedo && history.redoCount == 0)

        history.clear()
        #expect(!history.canUndo && !history.canRedo)
    }

    @MainActor
    @Test("RollActivityPhase.targetSpace drives AppState busy indicators and @Observable tracking cleanly")
    func rollActivityPhaseAndSpaceBusyState() throws {
        #expect(RollActivityPhase.idle.targetSpace == nil)
        #expect(!RollActivityPhase.idle.isBusy)
        #expect(RollActivityPhase.prescanning.targetSpace == .frames)
        #expect(RollActivityPhase.reframing.targetSpace == .frames)
        #expect(RollActivityPhase.changingFilm.targetSpace == .frames)
        #expect(RollActivityPhase.preparingPreviews.targetSpace == .adjust)

        let (root, paths) = try makeTempPaths(prefix: "pakon-activity-phase")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)

        app.roll.setActivityPhase(.reframing)
        #expect(app.roll.isBusy)
        #expect(app.roll.busyTitle == "PRESCAN / PROCESSING")
        #expect(app.roll.activityPhase == .reframing)
        #expect(app.isSpaceBusy(.frames))
        #expect(!app.isSpaceBusy(.adjust))

        app.roll.setActivityPhase(.preparingPreviews)
        #expect(app.roll.isBusy)
        #expect(app.roll.busyTitle == "PREPARING PREVIEWS")
        #expect(app.roll.activityPhase == .preparingPreviews)
        #expect(!app.isSpaceBusy(.frames))
        #expect(app.isSpaceBusy(.adjust))

        app.roll.setActivityPhase(.idle)
        #expect(!app.roll.isBusy)
        #expect(app.roll.busyTitle.isEmpty)
        #expect(app.roll.activityPhase == .idle)
        #expect(app.rollBusyTitle.isEmpty)
        #expect(!app.isSpaceBusy(.frames))
        #expect(!app.isSpaceBusy(.adjust))

        // Regression: .preparingPreviews -> .idle -> .prescanning must clear busyTitle and never flash .adjust busy
        app.roll.setActivityPhase(.preparingPreviews)
        #expect(app.isSpaceBusy(.adjust))
        #expect(app.roll.busyTitle == "PREPARING PREVIEWS")

        app.roll.setActivityPhase(.idle)
        #expect(app.roll.busyTitle.isEmpty)
        #expect(app.rollBusyTitle.isEmpty)
        #expect(!app.isSpaceBusy(.adjust))

        let observedPhaseChange = AtomicFlag(false)
        withObservationTracking {
            _ = app.isSpaceBusy(.frames)
        } onChange: {
            observedPhaseChange.value = true
        }

        app.roll.setActivityPhase(.prescanning)
        #expect(observedPhaseChange.value)
        #expect(app.roll.activityPhase == .prescanning)
        #expect(app.roll.busyTitle == "PRESCAN / PROCESSING")
        #expect(app.rollBusyTitle == "PRESCAN / PROCESSING")
        #expect(app.isSpaceBusy(.frames))
        #expect(!app.isSpaceBusy(.adjust))

        // Also verify legacy roll.isBusy = true after idle never inherits stale "PREPARING PREVIEWS"
        app.roll.setActivityPhase(.preparingPreviews)
        app.roll.setActivityPhase(.idle)
        observedPhaseChange.value = false
        withObservationTracking {
            _ = app.roll.activityPhase
        } onChange: {
            observedPhaseChange.value = true
        }
        app.roll.isBusy = true
        #expect(observedPhaseChange.value)
        #expect(app.roll.activityPhase == .prescanning)
        #expect(app.roll.busyTitle == "PRESCAN / PROCESSING")
        #expect(app.isSpaceBusy(.frames))
        #expect(!app.isSpaceBusy(.adjust))
        app.roll.setActivityPhase(.idle)
    }

    @Test("AdjustFieldOps KeyPath descriptor table preserves exact ranges, defaults, clamping, and diffs for all 23 fields")
    func adjustFieldOpsKeyPathDescriptorParity() {
        #expect(AdjustField.allCases.count == 23)
        for field in AdjustField.allCases {
            let desc = AdjustFieldOps.descriptor(for: field)
            let rangePSI = AdjustFieldOps.range(for: field, engine: .psi3)
            let rangeFrontier = AdjustFieldOps.range(for: field, engine: .frontier)
            #expect(rangePSI == desc.range(for: .psi3))
            #expect(rangeFrontier == desc.range(for: .frontier))

            var edit = FrameEdit()
            #expect(AdjustFieldOps.value(for: field, in: edit) == AdjustFieldOps.defaultValue(for: field))

            // Clamp above upper bound
            AdjustFieldOps.setValue(rangePSI.upperBound + 999, for: field, in: &edit, engine: .psi3)
            #expect(AdjustFieldOps.value(for: field, in: edit) == Int(rangePSI.upperBound))
            #expect(edit.adjust[keyPath: desc.keyPath] == rangePSI.upperBound)

            // Clamp below lower bound
            AdjustFieldOps.setValue(rangePSI.lowerBound - 999, for: field, in: &edit, engine: .psi3)
            #expect(AdjustFieldOps.value(for: field, in: edit) == Int(rangePSI.lowerBound))

            // Reset restores defaultValue
            AdjustFieldOps.reset(field, in: &edit, engine: .psi3)
            #expect(AdjustFieldOps.value(for: field, in: edit) == AdjustFieldOps.defaultValue(for: field))

            // Single-field diff detection
            let target: Int32 = rangePSI.upperBound > desc.defaultValue ? (desc.defaultValue + 1) : (desc.defaultValue - 1)
            AdjustFieldOps.setValue(target, for: field, in: &edit, engine: .psi3)
            #expect(AdjustFieldOps.changedFields(from: FrameEdit(), to: edit) == [field])
        }
    }

    @Test("ColorEngineProfile sanitizes engine-specific Adjust fields and reports availability accurately")
    func colorEngineProfileSanitizeAndAvailability() {
        // Availability
        #expect(ColorEngineKind.psi3.profile.isAvailable(for: .bw, frontierAssetsPresent: false))
        #expect(ColorEngineKind.psi24.profile.isAvailable(for: .slide, frontierAssetsPresent: false))
        #expect(ColorEngineKind.frontier.profile.isAvailable(for: .c41, frontierAssetsPresent: true))
        #expect(!ColorEngineKind.frontier.profile.isAvailable(for: .c41, frontierAssetsPresent: false))
        #expect(!ColorEngineKind.frontier.profile.isAvailable(for: .bw, frontierAssetsPresent: true))
        #expect(!ColorEngineKind.frontier.profile.isAvailable(for: .slide, frontierAssetsPresent: true))

        // Frontier sanitization scrubs PSI tone zones + CLAHE + shadowToe, preserves Pro-DI color zones, clamps Frontier fields
        let rich = Adjust(
            red: 25,
            brightness: 15,
            contrast: 10,
            sharpness: 133,
            clahe: 45,
            saturation: 18,
            lights: 80,
            darks: -60,
            whites: 40,
            blacks: -30,
            highlightRed: 20,
            shadowBlue: -25,
            shadowToe: ShadowToe(floor: 0.02, ceiling: 0.25, lift: 0.4),
            frontierHighlights: 90,
            frontierShadows: -90,
            frontierShadowSlope: 150,
            frontierMidtoneSlope: -150,
            frontierHighlightSlope: 50
        )
        let frontierSanitized = rich.sanitized(for: .frontier)
        #expect(frontierSanitized.red == 25)
        #expect(frontierSanitized.lights == 0 && frontierSanitized.darks == 0)
        #expect(frontierSanitized.whites == 0 && frontierSanitized.blacks == 0)
        #expect(frontierSanitized.clahe == 0 && frontierSanitized.shadowToe == nil)
        #expect(frontierSanitized.highlightRed == 20 && frontierSanitized.shadowBlue == -25)
        #expect(frontierSanitized.saturation == 10)
        #expect(frontierSanitized.frontierHighlights == 50 && frontierSanitized.frontierShadows == -50)
        #expect(frontierSanitized.frontierShadowSlope == 100 && frontierSanitized.frontierMidtoneSlope == -100)
        #expect(frontierSanitized.frontierHighlightSlope == 50)

        // PSI sanitization strips Frontier fields and clamps saturation while keeping PSI zones/CLAHE/shadowToe
        let psiSanitized = rich.sanitized(for: .psi3)
        #expect(psiSanitized.lights == 80 && psiSanitized.darks == -60)
        #expect(psiSanitized.clahe == 45 && psiSanitized.shadowToe != nil)
        #expect(psiSanitized.saturation == 10)
        #expect(psiSanitized.frontierHighlights == 0 && psiSanitized.frontierShadows == 0)
        #expect(psiSanitized.frontierShadowSlope == 0 && psiSanitized.frontierMidtoneSlope == 0 && psiSanitized.frontierHighlightSlope == 0)
    }

    @MainActor
    @Test("RollSource discriminated enum provides consistent url, sidecar, naming, and folder metadata")
    func rollSourceSemanticsAndCompatibility() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-roll-source")
        defer { try? FileManager.default.removeItem(at: root) }
        let workDir = paths.defaultWorkDir
        let nestedDir = workDir.appendingPathComponent("portra-tokyo", isDirectory: true)
        let nestedRaw = nestedDir.appendingPathComponent("scan.raw")
        let looseRaw = root.appendingPathComponent("loose_roll.raw")
        let planarDir = workDir.appendingPathComponent("planar-set", isDirectory: true)

        let rawSource = RollSource.rawFile(nestedRaw)
        #expect(rawSource.url == nestedRaw)
        #expect(!rawSource.isPlanar)
        #expect(rawSource.supportsSidecar)
        #expect(rawSource.sidecarRawURL == nestedRaw)
        #expect(rawSource.containerFolder(in: workDir)?.lastPathComponent == "portra-tokyo")
        #expect(rawSource.displayName(in: workDir) == "portra-tokyo")
        #expect(rawSource.defaultOrderSlug(workDir: workDir) == "portra-tokyo")
        #expect(RollManager.defaultOrderSlug(for: nestedRaw, isPlanar: false, workDir: workDir) == "portra-tokyo")

        let looseSource = RollSource.rawFile(looseRaw)
        #expect(looseSource.containerFolder(in: workDir) == nil)
        #expect(looseSource.displayName(in: workDir) == "loose_roll.raw")
        #expect(looseSource.defaultOrderSlug(workDir: workDir) == "loose_roll")

        let planarSource = RollSource.planarFolder(planarDir)
        #expect(planarSource.url == planarDir)
        #expect(planarSource.isPlanar)
        #expect(!planarSource.supportsSidecar)
        #expect(planarSource.sidecarRawURL == nil)
        #expect(planarSource.containerFolder(in: workDir)?.lastPathComponent == "planar-set")
        #expect(planarSource.displayName(in: workDir) == "planar-set")
        #expect(planarSource.defaultOrderSlug(workDir: workDir) == "planar-set")
        #expect(RollManager.defaultOrderSlug(for: planarDir, isPlanar: true, workDir: workDir) == "planar-set")

        // RollManager & AppState computed accessors stay synchronized with rollSource
        let app = AppState(paths: paths, configureSharedLogger: false)
        app.roll.rollSource = rawSource
        #expect(app.roll.openedURL == nestedRaw)
        #expect(!app.roll.isPlanarRoll)
        #expect(app.activeRollURL == nestedRaw)
        #expect(!app.activeRollIsPlanar)
        #expect(app.activeRollName == "portra-tokyo")

        app.roll.rollSource = planarSource
        #expect(app.roll.openedURL == planarDir)
        #expect(app.roll.isPlanarRoll)
        #expect(app.activeRollIsPlanar)
        #expect(app.activeRollName == "planar-set")

        app.roll.rollSource = nil
        #expect(app.roll.openedURL == nil)
        #expect(!app.roll.isPlanarRoll)
        #expect(app.activeRollURL == nil)
    }

    @MainActor
    @Test("RollCancellationTokens invalidates preview, visual, and all token groups cleanly and selectedBoxIndex stays computed")
    func rollCancellationTokensAndComputedBoxSelection() throws {
        let tokens = RollCancellationTokens()
        let p0 = tokens.preview.current()
        let pd0 = tokens.previewDiscard.current()
        let o0 = tokens.original.current()
        let v0 = tokens.visuals.current()
        let l0 = tokens.loupe.current()
        let e0 = tokens.eyedropper.current()

        tokens.invalidatePreviews(includeOriginal: false)
        #expect(tokens.preview.current() == p0 + 1)
        #expect(tokens.previewDiscard.current() == pd0 + 1)
        #expect(tokens.original.current() == o0)
        #expect(tokens.visuals.current() == v0)
        #expect(tokens.loupe.current() == l0)
        #expect(tokens.eyedropper.current() == e0)

        tokens.invalidatePreviews()
        #expect(tokens.preview.current() == p0 + 2)
        #expect(tokens.previewDiscard.current() == pd0 + 2)
        #expect(tokens.original.current() == o0 + 1)
        #expect(tokens.visuals.current() == v0)

        tokens.invalidateVisuals()
        #expect(tokens.preview.current() == p0 + 2)
        #expect(tokens.visuals.current() == v0 + 1)
        #expect(tokens.loupe.current() == l0 + 1)
        #expect(tokens.eyedropper.current() == e0 + 1)

        tokens.invalidateAll()
        #expect(tokens.preview.current() == p0 + 3)
        #expect(tokens.previewDiscard.current() == pd0 + 3)
        #expect(tokens.original.current() == o0 + 2)
        #expect(tokens.visuals.current() == v0 + 2)
        #expect(tokens.loupe.current() == l0 + 2)
        #expect(tokens.eyedropper.current() == e0 + 2)

        // Computed selectedBoxIndex stays in sync with selectedBoxID and boxes reordering
        let (root, paths) = try makeTempPaths(prefix: "pakon-box-sel")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        let b1 = FrameBox(r0: 100, c0: 0, r1: 200, c1: 100)
        let b2 = FrameBox(r0: 10, c0: 0, r1: 90, c1: 100)
        app.roll.boxes = [b1, b2]
        app.roll.selectedBoxIndex = 0
        #expect(app.roll.selectedBoxID == b1.id)
        #expect(app.roll.selectedBoxIndex == 0)

        // Reordering boxes immediately updates computed selectedBoxIndex without stale sync flags
        app.roll.boxes = [b2, b1]
        #expect(app.roll.selectedBoxID == b1.id)
        #expect(app.roll.selectedBoxIndex == 1)

        app.roll.selectedBoxIndex = 99
        #expect(app.roll.selectedBoxID == nil)
        #expect(app.roll.selectedBoxIndex == nil)
    }

    @Test("ExportFormatSubdir unifies WorkDirPaths and OrderManager subdir names with typed OrderError throws")
    func exportFormatSubdirUnityAndTypedThrows() throws {
        let mappedSubdirs = Set(ExportFormat.allCases.compactMap(OrderManager.subdirName(for:)))
        #expect(mappedSubdirs == WorkDirPaths.exportFormatSubdirSet)
        #expect(WorkDirPaths.exportFormatSubdirs.count == WorkDirPaths.ExportFormatSubdir.allCases.count)
        #expect(OrderManager.subdirName(for: .contact) == nil)
        #expect(OrderManager.subdir(for: .rawTiff) == .rawTiff)

        do {
            _ = try RollFolderNaming.validateCustomName("CON")
            Issue.record("Expected invalidName error")
        } catch {
            // Typed throws(OrderError) lets catch bind `error` as `OrderError` directly without casting
            let typed: OrderError = error
            guard case .invalidName = typed else {
                Issue.record("Expected .invalidName, got \(typed)")
                return
            }
        }
    }

    @MainActor
    @Test("Wave 2 review fixes: TasteProfileStore drains writes/resets after release, applyMockState preserves planar source, and RollExportStore cancels superseded/cleared preview tasks")
    func wave2CoreReviewFixRegressions() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-wave2-fixes")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. TasteProfileStore strong capture on ioQueue ensures queued writes & resets complete even if caller drops the store immediately
        let tasteURL = root.appendingPathComponent("taste_profile.json")
        do {
            let transient = TasteProfileStore(fileURL: tasteURL)
            transient.recordFeedback(
                stockKey: "portra_400",
                displayName: "Kodak Portra 400",
                autoGrade: AutoGrade.Result(),
                finalAdjust: Adjust(red: 24, brightness: 12)
            )
        }
        let writeDeadline = Date().addingTimeInterval(3.0)
        while Date() < writeDeadline && !FileManager.default.fileExists(atPath: tasteURL.path) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(FileManager.default.fileExists(atPath: tasteURL.path))
        let reloaded = TasteProfileStore(fileURL: tasteURL)
        #expect(reloaded.summary().totalSamples == 1)

        do {
            let transientReset = TasteProfileStore(fileURL: tasteURL)
            transientReset.reset()
        }
        let deleteDeadline = Date().addingTimeInterval(3.0)
        while Date() < deleteDeadline && FileManager.default.fileExists(atPath: tasteURL.path) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(!FileManager.default.fileExists(atPath: tasteURL.path))

        // 2. RollManager.applyMockState preserves planar vs raw RollSource cleanly
        let app = AppState(paths: paths, configureSharedLogger: false)
        let planarDir = root.appendingPathComponent("planar-roll", isDirectory: true)
        app.roll.applyMockState(
            openedURL: planarDir,
            isPlanarRoll: true,
            meta: nil,
            previewStripImage: nil,
            boxes: [],
            frameEdits: [],
            adjustImages: [:]
        )
        #expect(app.roll.rollSource == .planarFolder(planarDir))
        #expect(app.roll.openedURL == planarDir)
        #expect(app.roll.isPlanarRoll)

        // 3. RollExportStore.cancelDestinationPreviewRefresh cancels pending debounced work before compute runs
        let exportStore = RollExportStore(settings: AppSettings())
        let computeRan = AtomicFlag(false)
        exportStore.refreshDestinationPreviewAsync(
            baseDir: root,
            customName: "order-a",
            selectedFormats: [.jpeg],
            debounceSeconds: 0.25
        ) { dir, name, _ in
            computeRan.value = true
            return ExportDestinationPreview(directory: dir.appendingPathComponent(name), directoryExists: false, label: name)
        }
        exportStore.cancelDestinationPreviewRefresh()
        try? await Task.sleep(for: .milliseconds(320))
        #expect(!computeRan.value)
        #expect(exportStore.destinationPreview == nil)
    }

    @MainActor
    @Test("@Observable stores isolate @ObservationIgnored plumbing from UI invalidations")
    func observablePlumbingIsolation() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-obs-iso")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)

        // Reading app.space must not invalidate when @ObservationIgnored fields or unrelated properties change
        let spaceInvalidated = AtomicFlag(false)
        withObservationTracking {
            _ = app.space
            _ = app.didBootstrap
            _ = app.roll.rollSessionGen
            _ = app.roll.continuousEditDepth
            _ = app.roll.previewRenderInFlight
            _ = app.roll.autoGrade.pendingAutoOrientOnAdjust
        } onChange: {
            spaceInvalidated.value = true
        }

        app.didBootstrap = true
        app.roll.rollSessionGen &+= 1
        app.roll.continuousEditDepth = 1
        app.roll.previewRenderInFlight = true
        app.roll.autoGrade.pendingAutoOrientOnAdjust = true
        app.roll.showOriginal = true
        #expect(!spaceInvalidated.value)

        // Mutating app.space itself DOES trigger observation
        app.space = .adjust
        #expect(spaceInvalidated.value)
    }

    @MainActor
    @Test("60fps isolation: mutating edited frameEdits and boxes does not invalidate isSpaceAvailable or commandMenuState")
    func highFrequencyEditAndBoxMutationIsolation() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-60fps-iso")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        let roll = app.roll

        var edited = FrameEdit()
        edited.adjust.brightness = 10
        roll.applyMockState(
            openedURL: root.appendingPathComponent("roll.raw"),
            meta: RollMeta(
                ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
                ir: false,
                rows: 1000,
                cols: 2000,
                previewScale: 1,
                previewRows: 1000,
                previewCols: 2000,
                dmin: [1, 1, 1],
                boxes: [[0, 0, 500, 2000]],
                oem: false,
                preview: paths.tempDir.appendingPathComponent("preview.jpg")
            ),
            previewStripImage: nil,
            boxes: [FrameBox(r0: 0, c0: 0, r1: 500, c1: 2000)],
            frameEdits: [edited],
            adjustImages: [:]
        )
        app.space = .adjust

        #expect(roll.hasBoxes)
        #expect(roll.hasFrameEdits)
        #expect(roll.editedSelectedFrameCount == 1)
        #expect(roll.hasSelectedEditsToReset)

        let spaceAvailInvalidated = AtomicFlag(false)
        let menuStateInvalidated = AtomicFlag(false)

        withObservationTracking {
            _ = app.isSpaceAvailable(.adjust)
            _ = app.isSpaceAvailable(.export)
        } onChange: {
            spaceAvailInvalidated.value = true
        }

        withObservationTracking {
            _ = app.commandMenuState
        } onChange: {
            menuStateInvalidated.value = true
        }

        // High-frequency 60fps slider scrubbing (already-edited frame) and crop-box dragging
        // must NOT invalidate SpaceBarView (isSpaceAvailable) or PakonCommands (commandMenuState).
        roll.frameEdits[0].adjust.brightness = 25
        roll.frameEdits[0].adjust.contrast = -15
        roll.boxes[0].r0 = 12
        roll.boxes[0].r1 = 512

        #expect(!spaceAvailInvalidated.value)
        #expect(!menuStateInvalidated.value)

        // Resetting back to default edit DOES invalidate commandMenuState (hasSelectedEditsToReset -> false)
        // while keeping isSpaceAvailable isolated.
        roll.frameEdits[0] = FrameEdit()
        #expect(roll.editedSelectedFrameCount == 0)
        #expect(!roll.hasSelectedEditsToReset)
        #expect(menuStateInvalidated.value)
        #expect(!spaceAvailInvalidated.value)

        // Clearing boxes DOES invalidate isSpaceAvailable (hasBoxes -> false).
        roll.boxes = []
        #expect(!roll.hasBoxes)
        #expect(spaceAvailInvalidated.value)
    }
}
