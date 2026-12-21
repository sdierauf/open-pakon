import Foundation
import Testing
import PakonCore
import PakonCoreBase
import PakonCoreScanner
import PakonImage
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
            hasCopiedGrade: true
        )
        #expect(editing.canUndo)
        #expect(editing.canRedo)
        #expect(!editing.canAutoGrade)
        #expect(!editing.canOpenRingAround)
        #expect(!editing.canCopyGrade)
        #expect(!editing.canPasteGrade)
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
            hasCopiedGrade: true
        )
        #expect(adjustReady.canUndo)
        #expect(!adjustReady.canRedo)
        #expect(adjustReady.canAutoGrade)
        #expect(adjustReady.canOpenRingAround)
        #expect(adjustReady.canCopyGrade)
        #expect(adjustReady.canPasteGrade)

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
    }

    @Test("AdjustFieldOps clamps, defaults, nudges, resets, and reports diffs accurately")
    func adjustFieldOpsRoundTrip() {
        var a = FrameEdit()
        var b = FrameEdit()
        #expect(AdjustFieldOps.changedFields(from: a, to: b).isEmpty)
        AdjustFieldOps.nudge(.saturation, by: 99, in: &b)
        #expect(b.adjust.saturation == 5)
        AdjustFieldOps.nudge(.whites, by: -999, in: &b)
        #expect(b.adjust.whites == -500)
        AdjustFieldOps.nudge(.sharpness, by: -999, in: &b)
        #expect(b.adjust.sharpness == 0)
        let diffs = AdjustFieldOps.changedFields(from: a, to: b)
        #expect(Set(diffs) == Set([.saturation, .whites, .sharpness]))
        AdjustFieldOps.reset(.sharpness, in: &b)
        #expect(b.adjust.sharpness == FrameEdit.defaultSharpness)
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
            colourLock: true,
            anchorBlackPoint: true,
            dxFilmOverride: "Portra 400",
            dxIsoOverride: "400",
            frames: [FrameEdit(adjust: Adjust(red: 15, brightness: -20))]
        )
        store.scheduleEdits(url: rawURL, payload: payload, debounceSeconds: 60.0)
        #expect(store.flushAndWait(timeout: 2.0))

        let snap = store.readSnapshot(for: rawURL)
        let edits = try #require(snap.dict(for: .edits))
        #expect(edits["colourLock"] as? Bool == true)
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
        // Verify .bw forces scanIr = false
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
        roll.autoGradeSelectedFrames(flavor: .pakon)
        #expect(roll.autoGrade.isAutoGrading)
        #expect(gate.waitUntilEntered(timeout: 3.0))

        // Switch to Roll B while Roll A is still running
        roll.openRaw(rollB)
        #expect(!roll.autoGrade.isAutoGrading)
        #expect(roll.autoGrade.diagnoses.isEmpty)

        // Release Roll A's suspended previewer
        gate.release()
        try? await Task.sleep(nanoseconds: 100_000_000)

        // Roll B must be completely untouched by stale Roll A completion
        #expect(roll.autoGrade.diagnoses.isEmpty)
        #expect(roll.autoGrade.lastResults.isEmpty)
        #expect(roll.frameEdits.isEmpty)
    }

    @MainActor
    @Test("ScannerManager enforces .bw and .bwc41 -> scanIr = false and keeps .c41 IR-capable")
    func scannerManagerBWEnforcesNoIR() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-scanner-bw")
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(paths: paths, configureSharedLogger: false)
        app.scanner.scanIr = true
        app.scanner.scanFilm = .bw
        #expect(!app.scanner.scanIr)
        app.scanner.scanIr = true
        #expect(!app.scanner.scanIr)
        app.scanner.scanFilm = .bwc41
        app.scanner.scanIr = true
        #expect(!app.scanner.scanIr)
        app.scanner.scanFilm = .c41
        app.scanner.scanIr = true
        #expect(app.scanner.scanIr)
    }
}
