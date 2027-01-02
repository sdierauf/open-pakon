import Foundation
import CoreGraphics
import Testing
@testable import PakonCore
@testable import PakonCoreBase
import PakonImage
import PakonImageContracts
import PakonImageLabDirector
import PakonProto
import PakonSidecar
import PakonTestFixtures
import PakonTestSupport

@Suite("Frontier Core Tests", .serialized)
@MainActor
struct FrontierCoreTests {
    private func waitUntil(timeout: TimeInterval = 5.0, _ predicate: @MainActor () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return predicate()
    }

    private func makeMockRoll(
        paths: AppPaths,
        film: FilmKind = .c41,
        engine: ColorEngineKind = .psi3,
        frameCount: Int = 2,
        labDirector: any LabDirectorSessionClient = MockLabDirectorClient()
    ) throws -> RollManager {
        let roll = RollManager(
            paths: paths,
            settingsStore: SettingsStore(paths: paths),
            autoGradeServices: AutoGradeServices(labDirector: labDirector)
        )
        let dummyMeta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: false,
            rows: 1000,
            cols: 500,
            previewRows: 250,
            previewCols: 125,
            boxes: (0..<frameCount).map { [$0 * 200, 0, ($0 + 1) * 200, 500] },
            oem: true,
            engines: RollEngine.engines(env: RollEnv(repoRoot: paths.resourceRoot, tempDir: paths.tempDir), film: film),
            baseK: 1,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        let boxes = dummyMeta.boxes.map { FrameBox(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) }
        let edits = (0..<frameCount).map { _ in FrameEdit() }
        let dummyCG = Output.cgImage(fromRGB8: FakeRollPreviewer.solidImage(width: 32, height: 24, r: 128, g: 128, b: 128))!
        let images = Dictionary(uniqueKeysWithValues: (0..<frameCount).map { ($0, dummyCG) })

        roll.film = film
        roll.applyMockState(
            openedURL: nil,
            inferredFilm: film,
            meta: dummyMeta,
            previewStripImage: nil,
            boxes: boxes,
            frameEdits: edits,
            adjustImages: images
        )
        roll.engine = engine
        roll.resetUndoHistory()
        return roll
    }

    @Test("switchColorEngine resets sliders while preserving orient/skip and single undo restores engine, sliders, and frontierSettings atomically")
    func switchColorEngineResetAndAtomicUndoRedo() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-core-switch")
        defer { try? FileManager.default.removeItem(at: root) }

        let roll = try makeMockRoll(paths: paths, film: .c41, engine: .psi3, frameCount: 2)
        defer { _ = roll.waitForRollJobs(timeout: 2.0) }
        let fakePrev = FakeRollPreviewer()
        roll.previewer = fakePrev

        // Seed rich edits on both frames (sliders + orient + skip)
        let origAdj0 = Adjust(
            red: 45, green: -30, blue: 15,
            brightness: 60, contrast: 25,
            sharpness: 133, clahe: 35, saturation: 4,
            lights: 80, darks: -40, whites: 30, blacks: -20,
            highlightRed: 15, shadowBlue: -25
        )
        let origOrient0 = Orient(rotate: 90, flipH: true, flipV: false)
        let origOrient1 = Orient(rotate: 270, flipH: false, flipV: true)
        roll.frameEdits = [
            FrameEdit(adjust: origAdj0, orient: origOrient0, skip: true),
            FrameEdit(adjust: Adjust(brightness: -50, sharpness: 200, clahe: 10, saturation: -3), orient: origOrient1, skip: false),
        ]
        roll.resetUndoHistory()

        // Same-engine switch is a no-op with no undo pushed
        roll.switchColorEngine(to: .psi3)
        #expect(!roll.canUndoAdjust)

        // Switch PSI 3 -> Frontier
        roll.switchColorEngine(to: .frontier)
        #expect(roll.engine == .frontier)
        #expect(roll.frontierSettings == FrontierRollSettings())
        #expect(roll.previewer == nil)
        #expect(roll.adjustImages.isEmpty)
        #expect(roll.canUndoAdjust)
        #expect(!roll.canRedoAdjust)
        _ = roll.waitForRollJobs(timeout: 2.0)

        // Sliders reset to defaults while orient & skip are preserved
        let expectedDefaultAdj = Adjust(sharpness: FrameEdit.defaultSharpness, clahe: FrameEdit.defaultClahe)
        #expect(roll.frameEdits[0].adjust == expectedDefaultAdj)
        #expect(roll.frameEdits[0].orient == origOrient0)
        #expect(roll.frameEdits[0].skip == true)
        #expect(roll.frameEdits[1].adjust == expectedDefaultAdj)
        #expect(roll.frameEdits[1].orient == origOrient1)
        #expect(roll.frameEdits[1].skip == false)

        // Single undo restores BOTH previous engine and all prior sliders atomically
        roll.undoAdjust()
        _ = roll.waitForRollJobs(timeout: 2.0)
        #expect(roll.engine == .psi3)
        #expect(roll.frameEdits[0].adjust == origAdj0)
        #expect(roll.frameEdits[0].orient == origOrient0)
        #expect(roll.frameEdits[0].skip == true)
        #expect(roll.frameEdits[1].adjust.brightness == -50)
        #expect(roll.frameEdits[1].adjust.saturation == -3)
        #expect(roll.canRedoAdjust)

        // Redo returns to Frontier with reset sliders
        roll.redoAdjust()
        _ = roll.waitForRollJobs(timeout: 2.0)
        #expect(roll.engine == .frontier)
        #expect(roll.frameEdits[0].adjust == expectedDefaultAdj)
        #expect(roll.frameEdits[0].orient == origOrient0)
        #expect(roll.frameEdits[0].skip == true)

        // Reverse switch: Frontier -> PSI 3 after setting frontierSettings & Frontier sliders
        let customFrontier = FrontierRollSettings(faceDetector: false, underOver: .strong)
        roll.setFrontierSettings(customFrontier)
        roll.applyEditToSelection { edit in
            edit.adjust.red = -35
            edit.adjust.frontierHighlights = 24
            edit.adjust.frontierShadows = -18
            edit.adjust.saturation = 5
        }
        roll.switchColorEngine(to: .psi3)
        _ = roll.waitForRollJobs(timeout: 2.0)
        #expect(roll.engine == .psi3)
        #expect(roll.frontierSettings == FrontierRollSettings())
        #expect(roll.frameEdits[0].adjust == expectedDefaultAdj)

        // Single undo restores Frontier engine, custom frontierSettings, and Frontier sliders atomically
        roll.undoAdjust()
        _ = roll.waitForRollJobs(timeout: 2.0)
        #expect(roll.engine == .frontier)
        #expect(roll.frontierSettings == customFrontier)
        #expect(roll.frameEdits[0].adjust.red == -35)
        #expect(roll.frameEdits[0].adjust.frontierHighlights == 24)
        #expect(roll.frameEdits[0].adjust.frontierShadows == -18)
        #expect(roll.frameEdits[0].adjust.saturation == 5)

        // Switching to unavailable .frontier on non-C-41 sanitizes to .psi3 (or no-op if already .psi3)
        let slideRoll = try makeMockRoll(paths: paths, film: .slide, engine: .psi3, frameCount: 1)
        defer { _ = slideRoll.waitForRollJobs(timeout: 2.0) }
        slideRoll.switchColorEngine(to: .frontier)
        #expect(slideRoll.engine == .psi3)
        #expect(!slideRoll.canUndoAdjust)
    }

    @Test("frontierSettings supports undo/redo, notifies previewer without rebuild, and persists to sidecar")
    func frontierSettingsUndoRedoAndSidecarPersistence() throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-frontier-settings")
        defer { try? FileManager.default.removeItem(at: root) }

        let rawURL = paths.defaultWorkDir.appendingPathComponent("frontier-sidecar.raw")
        try Data(repeating: 0x42, count: 4096).write(to: rawURL)

        let roll = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 1)
        roll.rollSource = .rawFile(rawURL)
        let fakePrev = FakeRollPreviewer()
        roll.previewer = fakePrev
        roll.resetUndoHistory()

        let updated = FrontierRollSettings(faceDetector: false, underExposure: .weak, overExposure: .strong, look: .vivid)
        roll.setFrontierSettings(updated)
        #expect(roll.previewer === fakePrev) // no previewer rebuild
        #expect(fakePrev.setFrontierSettingsCalls == [updated])
        #expect(roll.frontierSettings == updated)
        #expect(roll.canUndoAdjust)

        // Setting equal frontierSettings is a no-op
        roll.setFrontierSettings(updated)
        #expect(fakePrev.setFrontierSettingsCalls == [updated])

        // Undo & Redo
        roll.undoAdjust()
        #expect(roll.frontierSettings == FrontierRollSettings())
        #expect(fakePrev.setFrontierSettingsCalls == [updated, FrontierRollSettings()])

        roll.redoAdjust()
        #expect(roll.frontierSettings == updated)
        #expect(fakePrev.setFrontierSettingsCalls == [updated, FrontierRollSettings(), updated])

        // Verify FakeRollPreviewer.releaseKeptCallCount tracking
        #expect(fakePrev.releaseKeptCallCount == 0)
        fakePrev.releaseKept()
        #expect(fakePrev.releaseKeptCallCount == 1)

        // Sidecar persistence round-trip with independent under/over levels
        #expect(roll.flushPendingSidecarWritesAndWait(timeout: 2.0))
        let snap = SidecarStore().readSnapshot(for: rawURL)
        let persisted = try #require(RollManager.loadPersistedEdits(from: snap))
        #expect(persisted.colorEngine == ColorEngineKind.frontier.rawValue)
        #expect(persisted.frontierFaceDetector == false)
        #expect(persisted.frontierUnderExposure == FrontierUnderOverLevel.weak.rawValue)
        #expect(persisted.frontierOverExposure == FrontierUnderOverLevel.strong.rawValue)
        #expect(persisted.frontierLook == FrontierLook.vivid.rawValue)

        // Restore into a fresh RollManager
        let restoredRoll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        restoredRoll.film = .c41
        restoredRoll.boxes = [FrameBox(r0: 0, c0: 0, r1: 200, c1: 500)]
        restoredRoll.restoreEditsAfterPrescan(persisted)
        #expect(restoredRoll.engine == .frontier)
        #expect(restoredRoll.frontierSettings == updated)

        // Legacy combined frontierUnderOver restores both underExposure and overExposure
        let legacyCombined = PersistedRollEdits(
            colorEngine: ColorEngineKind.frontier.rawValue,
            frames: [FrameEdit()],
            frontierFaceDetector: false,
            frontierUnderOver: FrontierUnderOverLevel.weak.rawValue,
            frontierLook: FrontierLook.soft.rawValue
        )
        restoredRoll.restoreEditsAfterPrescan(legacyCombined)
        #expect(restoredRoll.frontierSettings == FrontierRollSettings(faceDetector: false, underExposure: .weak, overExposure: .weak, look: .soft))

        // Partial coexistence: valid new key overrides legacy while missing/invalid new key falls back to legacy
        let partialCoexist = PersistedRollEdits(
            colorEngine: ColorEngineKind.frontier.rawValue,
            frames: [FrameEdit()],
            frontierFaceDetector: true,
            frontierUnderOver: FrontierUnderOverLevel.strong.rawValue,
            frontierUnderExposure: "bogus",
            frontierOverExposure: FrontierUnderOverLevel.off.rawValue,
            frontierLook: FrontierLook.standard.rawValue
        )
        restoredRoll.restoreEditsAfterPrescan(partialCoexist)
        #expect(restoredRoll.frontierSettings == FrontierRollSettings(faceDetector: true, underExposure: .strong, overExposure: .off, look: .standard))

        // Invalid frontierUnderOver / frontierLook / frontierChannel fall back to .normal / .standard / .auto
        let invalidUO = PersistedRollEdits(
            colorEngine: ColorEngineKind.frontier.rawValue,
            frames: [FrameEdit()],
            frontierFaceDetector: false,
            frontierUnderOver: "bogus-level",
            frontierLook: "bogus-look",
            frontierChannel: "bogus-channel"
        )
        restoredRoll.restoreEditsAfterPrescan(invalidUO)
        #expect(restoredRoll.frontierSettings == FrontierRollSettings(faceDetector: false, underOver: .normal, look: .standard, filmChannel: .auto))

        // Backwards-compatible decoding without Frontier fields
        let legacyJson = #"{"colorEngine":"frontier","frames":[]}"#
        let legacy = try JSONDecoder().decode(PersistedRollEdits.self, from: Data(legacyJson.utf8))
        #expect(legacy.frontierFaceDetector == nil)
        #expect(legacy.frontierUnderOver == nil)
        #expect(legacy.frontierUnderExposure == nil)
        #expect(legacy.frontierOverExposure == nil)
        #expect(legacy.frontierLook == nil)
        #expect(legacy.frontierChannel == nil)
        #expect(legacy.resolvedFrontierSettings == FrontierRollSettings())

        // AppSettings / AutoGradeStore / TasteProfileStore Frontier Pro-DI tone defaults & persistence
        let settingsStore = SettingsStore(paths: paths)
        #expect(roll.autoGrade.frontierProDITone == true)
        roll.setAutoGradeSettings(frontierProDITone: false)
        #expect(roll.autoGrade.frontierProDITone == false)
        let reloadedSettings = settingsStore.loadSettings()
        #expect(reloadedSettings.autoGradeFrontierProDITone == false)
        let legacySettings = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(legacySettings.autoGradeFrontierProDITone == true)

        // TasteProfileStore learns Pro-DI slopes and ignores unlearned manual Hyper-Tone tweaks (no zero-delta decay)
        let tasteStore = TasteProfileStore(fileURL: root.appendingPathComponent("taste_prodi.json"))
        let baseGrade = AutoGrade.Result(frontierShadowSlope: 10, frontierMidtoneSlope: 5, frontierHighlightSlope: -10)
        tasteStore.recordFeedback(
            stockKey: "kodak_ultramax_400",
            displayName: "Kodak UltraMax 400",
            autoGrade: baseGrade,
            finalAdjust: Adjust(frontierShadowSlope: 30, frontierMidtoneSlope: 15, frontierHighlightSlope: -30)
        )
        let bias = tasteStore.tasteBias(for: "kodak_ultramax_400")
        #expect(bias.frontierShadowSlopeOffset > 0 && bias.frontierMidtoneSlopeOffset > 0 && bias.frontierHighlightSlopeOffset < 0)

        let manualHtOnly = Adjust(
            frontierHighlights: 20, frontierShadows: -15,
            frontierShadowSlope: 10, frontierMidtoneSlope: 5, frontierHighlightSlope: -10
        )
        #expect(!TasteProfileStore.hasLearnableDelta(autoGrade: baseGrade, finalAdjust: manualHtOnly))
        #expect(TasteProfileStore.hasLearnableDelta(autoGrade: baseGrade, finalAdjust: Adjust(frontierShadowSlope: 25, frontierMidtoneSlope: 5, frontierHighlightSlope: -10)))
    }

    @Test("Frontier filmChannel changes rebuild previewer, update signature, persist, and undo/redo cleanly")
    func frontierFilmChannelLifecycleAndPersistence() throws {
        let (root, paths) = try makeTempPaths(prefix: "frontier-channel")
        defer { try? FileManager.default.removeItem(at: root) }

        let rawURL = paths.defaultWorkDir.appendingPathComponent("frontier-channel.raw")
        try Data(repeating: 0x42, count: 4096).write(to: rawURL)

        let roll = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 1)
        defer { _ = roll.waitForRollJobs(timeout: 2.0) }
        roll.rollSource = .rawFile(rawURL)
        let fakePrev = FakeRollPreviewer(resolvedFrontierChannel: .opticolorNC200)
        roll.previewer = fakePrev
        roll.resetUndoHistory()

        let sigAuto = roll.currentPreviewSignature()
        #expect(roll.frontierSettings.filmChannel == .auto)
        #expect(roll.resolvedFrontierChannel == .opticolorNC200)

        // Switching filmChannel requires rebuilding FrontierRoll (invalidates previewer & clears resolved channel)
        let optSettings = FrontierRollSettings(faceDetector: true, underOver: .normal, look: .standard, filmChannel: .opticolorNC200)
        roll.setFrontierSettings(optSettings)
        #expect(roll.frontierSettings == optSettings)
        #expect(roll.previewer == nil) // invalidated for rebuild
        #expect(roll.resolvedFrontierChannel == nil)
        #expect(roll.currentPreviewSignature() != sigAuto)
        #expect(roll.canUndoAdjust)

        // Undo restores .auto and invalidates previewer again for rebuild
        let secondPrev = FakeRollPreviewer(resolvedFrontierChannel: .opticolorNC200)
        roll.previewer = secondPrev
        #expect(roll.resolvedFrontierChannel == .opticolorNC200)
        roll.undoAdjust()
        #expect(roll.frontierSettings.filmChannel == .auto)
        #expect(roll.previewer == nil)
        #expect(roll.resolvedFrontierChannel == nil)
        #expect(roll.currentPreviewSignature() == sigAuto)

        // Redo restores .opticolorNC200 and invalidates previewer again
        let thirdPrev = FakeRollPreviewer(resolvedFrontierChannel: .standard)
        roll.previewer = thirdPrev
        roll.redoAdjust()
        #expect(roll.frontierSettings.filmChannel == .opticolorNC200)
        #expect(roll.previewer == nil)

        // Sidecar persistence round-trip for filmChannel
        #expect(roll.flushPendingSidecarWritesAndWait(timeout: 2.0))
        let snap = SidecarStore().readSnapshot(for: rawURL)
        let persisted = try #require(RollManager.loadPersistedEdits(from: snap))
        #expect(persisted.frontierChannel == FrontierFilmChannel.opticolorNC200.rawValue)
        #expect(persisted.resolvedFrontierSettings == optSettings)

        // Changing dxFilmOverride while on Frontier + Auto updates signature and invalidates
        // cached previewer cleanly without starting an eager keystroke rebuild storm.
        let autoRoll = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 1)
        defer { _ = autoRoll.waitForRollJobs(timeout: 2.0) }
        let dxPrev = FakeRollPreviewer(resolvedFrontierChannel: .standard)
        autoRoll.previewer = dxPrev
        let sigBeforeDx = autoRoll.currentPreviewSignature()
        autoRoll.dxFilmOverride = "Kodak Ektar 100"
        #expect(autoRoll.currentPreviewSignature() != sigBeforeDx)
        #expect(autoRoll.previewer == nil)
        #expect(autoRoll.resolvedFrontierChannel == nil)
        #expect(!autoRoll.isBusy)

        // Channel change during an in-flight preparingPreviews build cancels it and queues rebuild
        let busyRoll = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 1)
        defer { _ = busyRoll.waitForRollJobs(timeout: 2.0) }
        let cancelFlag = AtomicFlag(false)
        busyRoll.prescanCancelFlag = cancelFlag
        busyRoll.setActivityPhase(.preparingPreviews)
        busyRoll.setFrontierSettings(FrontierRollSettings(filmChannel: .ektar100))
        #expect(cancelFlag.value)
        #expect(busyRoll.pendingPreviewerRebuild)
    }

    @Test("AdjustFieldOps and RollManager callers enforce Frontier saturation and Hyper-Tone clamping")
    func adjustFieldOpsAndCallerClamping() throws {
        // Direct AdjustFieldOps clamping
        #expect(AdjustFieldOps.range(for: .saturation, engine: .frontier) == -10...10)
        #expect(AdjustFieldOps.range(for: .saturation, engine: .psi3) == -10...10)
        #expect(AdjustFieldOps.range(for: .frontierHighlights, engine: .frontier) == -50...50)
        #expect(AdjustFieldOps.range(for: .frontierShadows, engine: .frontier) == -50...50)
        #expect(AdjustFieldOps.range(for: .frontierShadowSlope, engine: .frontier) == -100...100)
        #expect(AdjustFieldOps.range(for: .frontierMidtoneSlope, engine: .frontier) == -100...100)
        #expect(AdjustFieldOps.range(for: .frontierHighlightSlope, engine: .frontier) == -100...100)

        var edit = FrameEdit()
        AdjustFieldOps.setValue(15, for: .saturation, in: &edit, engine: .frontier)
        #expect(edit.adjust.saturation == 10)
        AdjustFieldOps.nudge(.saturation, by: -30, in: &edit, engine: .frontier)
        #expect(edit.adjust.saturation == -10)
        AdjustFieldOps.setValue(90, for: .frontierHighlights, in: &edit, engine: .frontier)
        #expect(edit.adjust.frontierHighlights == 50)
        AdjustFieldOps.setValue(-90, for: .frontierShadows, in: &edit, engine: .frontier)
        #expect(edit.adjust.frontierShadows == -50)
        AdjustFieldOps.setValue(250, for: .frontierHighlightSlope, in: &edit, engine: .frontier)
        #expect(edit.adjust.frontierHighlightSlope == 100)
        AdjustFieldOps.setValue(-250, for: .frontierShadowSlope, in: &edit, engine: .frontier)
        #expect(edit.adjust.frontierShadowSlope == -100)

        var baseline = FrameEdit()
        baseline.adjust.frontierHighlights = 10
        baseline.adjust.frontierShadows = -10
        #expect(AdjustFieldOps.changedFields(from: FrameEdit(), to: baseline) == [.frontierHighlights, .frontierShadows])
        AdjustFieldOps.reset(.frontierHighlights, in: &baseline, engine: .frontier)
        AdjustFieldOps.reset(.frontierShadows, in: &baseline, engine: .frontier)
        #expect(baseline.adjust.frontierHighlights == 0 && baseline.adjust.frontierShadows == 0)

        // Adjust.cleaned clamps frontierHighlights/Shadows to -50...50
        let dirtyAdj = try #require(Adjust(frontierHighlights: 120, frontierShadows: -80).cleaned)
        #expect(dirtyAdj.frontierHighlights == 50)
        #expect(dirtyAdj.frontierShadows == -50)

        // RollManager.nudgeSelectedFrames and pasteGradeToSelection respect Frontier limits
        let (root, paths) = try makeTempPaths(prefix: "pakon-core-clamp")
        defer { try? FileManager.default.removeItem(at: root) }
        let roll = try makeMockRoll(paths: paths, film: .c41, engine: .psi3, frameCount: 2)
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.frameEdits[0].adjust = Adjust(
            red: 30, brightness: 40, contrast: 20,
            sharpness: 133, clahe: 45, saturation: 9,
            lights: 100, darks: -80, whites: 50, blacks: -40,
            highlightRed: 25, shadowBlue: -35,
            shadowToe: ShadowToe(floor: 0.02, ceiling: 0.25, lift: 0.5)
        )
        roll.copyGradeFromSelection()

        roll.switchColorEngine(to: .frontier)
        roll.selectedFrameIndices = [1]
        roll.primarySelectedFrameIndex = 1
        roll.pasteGradeToSelection(colourOnly: true)

        let pasted = roll.frameEdits[1].adjust
        #expect(pasted.red == 30)
        #expect(pasted.brightness == 40)
        #expect(pasted.contrast == 20)
        #expect(pasted.saturation == 9) // within Frontier's -10...10 range
        #expect(pasted.lights == 0)
        #expect(pasted.darks == 0)
        #expect(pasted.whites == 0)
        #expect(pasted.blacks == 0)
        // Frontier supports Highlights & Shadows color balance via Fuji Pro-DI regamma
        #expect(pasted.highlightRed == 25)
        #expect(pasted.shadowBlue == -35)
        #expect(pasted.clahe == 0)
        #expect(pasted.shadowToe == nil)

        roll.nudgeSelectedFrames(field: .saturation, delta: 5)
        #expect(roll.frameEdits[1].adjust.saturation == 10)
        roll.nudgeSelectedFrames(field: .saturation, delta: -30)
        #expect(roll.frameEdits[1].adjust.saturation == -10)

        // pasteGradeToSelection(colourOnly: false) copies orient/skip and clamps negative saturation (-15 -> -10)
        roll.frameEdits[0].adjust.saturation = -15
        roll.frameEdits[0].orient = Orient(rotate: 180, flipH: true)
        roll.frameEdits[0].skip = true
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.copyGradeFromSelection()
        roll.selectedFrameIndices = [1]
        roll.primarySelectedFrameIndex = 1
        roll.pasteGradeToSelection(colourOnly: false)
        #expect(roll.frameEdits[1].adjust.saturation == -10)
        #expect(roll.frameEdits[1].orient == Orient(rotate: 180, flipH: true))
        #expect(roll.frameEdits[1].skip == true)

        // Pasting a Frontier grade onto a non-Frontier roll strips invisible Frontier-only fields
        roll.frameEdits[0].adjust.frontierHighlights = 20
        roll.frameEdits[0].adjust.frontierShadows = -15
        roll.frameEdits[0].adjust.frontierHighlightSlope = 35
        roll.frameEdits[0].adjust.frontierMidtoneSlope = -25
        roll.frameEdits[0].adjust.frontierShadowSlope = 40
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.copyGradeFromSelection()
        roll.switchColorEngine(to: .psi3)
        roll.selectedFrameIndices = [1]
        roll.primarySelectedFrameIndex = 1
        roll.pasteGradeToSelection(colourOnly: true)
        #expect(roll.frameEdits[1].adjust.frontierHighlights == 0)
        #expect(roll.frameEdits[1].adjust.frontierShadows == 0)
        #expect(roll.frameEdits[1].adjust.frontierHighlightSlope == 0)
        #expect(roll.frameEdits[1].adjust.frontierMidtoneSlope == 0)
        #expect(roll.frameEdits[1].adjust.frontierShadowSlope == 0)
    }

    @Test("Non-C-41 rolls and missing oem/fdia sanitize Frontier engine across openRaw, changeFilmKind, and sidecar restore")
    func nonC41SanitizationAcrossEntrypoints() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-core-sanitize")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. openRaw with .frontier persisted on a .slide roll -> falls back to .psi3
        let slideRaw = paths.defaultWorkDir.appendingPathComponent("slide-frontier.raw")
        try Data(repeating: 0x11, count: 4096).write(to: slideRaw)
        try Sidecar.set(slideRaw, section: .film, value: "slide")
        try Sidecar.set(slideRaw, section: .edits, value: [
            "colorEngine": ColorEngineKind.frontier.rawValue,
            "frontierFaceDetector": false,
            "frontierUnderOver": "strong",
            "frames": []
        ])

        let roll = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        roll.openRaw(slideRaw)
        let loaded = await waitUntil(timeout: 5.0) {
            roll.openedURL == slideRaw && roll.film == .slide
        }
        #expect(loaded)
        #expect(roll.engine == .psi3)

        // 2. changeFilmKind from .c41 + .frontier to .bw / .slide / .bwc41 falls back to .psi3 and resets frontierSettings
        for targetFilm in [FilmKind.bw, .slide, .bwc41] {
            let r = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 1)
            r.meta = nil // avoid spawning background preview-strip re-render on dummy path
            r.setFrontierSettings(FrontierRollSettings(faceDetector: false, underOver: .strong))
            r.changeFilmKind(targetFilm)
            #expect(r.film == targetFilm)
            #expect(r.engine == .psi3)
            #expect(r.frontierSettings == FrontierRollSettings())
        }

        // 3. restoreEditsAfterPrescan sanitizes .frontier when film != .c41 or oem/fdia is unavailable
        let persistedFrontier = PersistedRollEdits(
            colorEngine: ColorEngineKind.frontier.rawValue,
            frames: [FrameEdit()],
            frontierFaceDetector: false,
            frontierUnderOver: "weak"
        )
        let rBw = RollManager(paths: paths, settingsStore: SettingsStore(paths: paths))
        rBw.film = .bwc41
        rBw.boxes = [FrameBox(r0: 0, c0: 0, r1: 200, c1: 500)]
        rBw.restoreEditsAfterPrescan(persistedFrontier)
        #expect(rBw.engine == .psi3)

        let emptyRepo = root.appendingPathComponent("empty-repo")
        try FileManager.default.createDirectory(at: emptyRepo, withIntermediateDirectories: true)
        let missingPaths = AppPaths(
            appSupportDir: root.appendingPathComponent("s2"),
            logFileURL: root.appendingPathComponent("l2/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("w2"),
            tempDir: root.appendingPathComponent("t2"),
            resourceRoot: emptyRepo
        )
        missingPaths.ensureDirectories()
        let rMissing = RollManager(paths: missingPaths, settingsStore: SettingsStore(paths: missingPaths))
        rMissing.film = .c41
        rMissing.boxes = [FrameBox(r0: 0, c0: 0, r1: 200, c1: 500)]
        rMissing.restoreEditsAfterPrescan(persistedFrontier)
        #expect(rMissing.engine == .psi3)

        // 4. RollManager.init sanitizes saved SettingsStore with lastEngine="frontier" when film != .c41 or oem/fdia missing
        let settingsStore = SettingsStore(paths: paths)
        var s = settingsStore.loadSettings()
        s.lastFilm = FilmKind.bw.name
        s.lastEngine = ColorEngineKind.frontier.rawValue
        try settingsStore.saveSettings(s)
        let rInitBw = RollManager(paths: paths, settingsStore: settingsStore)
        #expect(rInitBw.engine == .psi3)

        let missingSettingsStore = SettingsStore(paths: missingPaths)
        var s2 = missingSettingsStore.loadSettings()
        s2.lastFilm = FilmKind.c41.name
        s2.lastEngine = ColorEngineKind.frontier.rawValue
        try missingSettingsStore.saveSettings(s2)
        let rInitMissing = RollManager(paths: missingPaths, settingsStore: missingSettingsStore)
        #expect(rInitMissing.engine == .psi3)

        // 5. openPlanarFolder and closeRoll sanitize engine and reset frontierSettings
        let planarDir = paths.defaultWorkDir.appendingPathComponent("planar-roll")
        try FileManager.default.createDirectory(at: planarDir, withIntermediateDirectories: true)
        try Output.writePlanarRaw(
            url: planarDir.appendingPathComponent("frame_01.raw"),
            rgb: ImageU16(rows: 16, cols: 16, channels: 3)
        )

        let rPlanar = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 1)
        rPlanar.setFrontierSettings(FrontierRollSettings(faceDetector: false, underOver: .strong))
        rPlanar.film = .slide
        rPlanar.openPlanarFolder(planarDir)
        #expect(rPlanar.engine == .psi3)
        #expect(rPlanar.frontierSettings == FrontierRollSettings())
        rPlanar.closeRoll()
        #expect(rPlanar.engine == .psi3)
        #expect(rPlanar.frontierSettings == FrontierRollSettings())
    }

    @Test("Lab Director directives and anchor propagation sanitize unsupported Frontier fields and clamp saturation")
    func labDirectorSanitizationOnFrontier() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-frontier-ld")
        defer { try? FileManager.default.removeItem(at: root) }

        let hostileDirective = AutoGrade.DirectorRollDirective(
            summary: "Hostile test directive",
            redDelta: 20,
            greenDelta: -15,
            blueDelta: 10,
            brightnessDelta: 30,
            contrastDelta: 15,
            saturationDelta: 14,
            lightsDelta: 85,
            darksDelta: -60,
            whitesDelta: 45,
            blacksDelta: -55,
            highlightRedDelta: 25,
            highlightGreenDelta: -10,
            highlightBlueDelta: 15,
            shadowRedDelta: -20,
            shadowGreenDelta: 15,
            shadowBlueDelta: -30,
            rationale: ["Test"],
            usedAppleIntelligence: false,
            confidence: 0.9
        )

        // 1. Offline deterministic path
        let offlineClient = MockLabDirectorClient(avail: .unavailable(reason: "offline"), directive: hostileDirective)
        let rollDet = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 2, labDirector: offlineClient)
        rollDet.selectedFrameIndices = [0]
        rollDet.primarySelectedFrameIndex = 0
        rollDet.submitLabDirectorPrompt("warmer and punchier")

        let detAdj = rollDet.frameEdits[0].adjust
        #expect(detAdj.red == 20)
        #expect(detAdj.green == -15)
        #expect(detAdj.blue == 10)
        #expect(detAdj.brightness == 30)
        #expect(detAdj.contrast == 15)
        #expect(detAdj.saturation == 10)
        #expect(detAdj.lights == 0)
        #expect(detAdj.darks == 0)
        #expect(detAdj.whites == 0)
        #expect(detAdj.blacks == 0)
        // Frontier supports Pro-DI Highlights & Shadows color balance via FrontierRegamma
        #expect(detAdj.highlightRed == 25)
        #expect(detAdj.highlightGreen == -10)
        #expect(detAdj.highlightBlue == 15)
        #expect(detAdj.shadowRed == -20)
        #expect(detAdj.shadowGreen == 15)
        #expect(detAdj.shadowBlue == -30)
        let detBadges = rollDet.autoGrade.lastLabDirectorNote?.appliedDeltaBadges ?? []
        #expect(!detBadges.contains { $0.contains("Lights") || $0.contains("Darks") || $0.contains("Whites") || $0.contains("Blacks") })

        // 2. Async Apple Intelligence `directFrame` path
        let asyncClient = MockLabDirectorClient(avail: .available) { _, _ in
            var d = hostileDirective
            d.saturationDelta = -14
            d.usedAppleIntelligence = true
            return d
        }
        let rollAsync = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 2, labDirector: asyncClient)
        rollAsync.autoGrade.useLabDirector = true
        rollAsync.selectedFrameIndices = [0]
        rollAsync.primarySelectedFrameIndex = 0
        rollAsync.submitLabDirectorPrompt("cooler and moody")

        let finished = await waitUntil(timeout: 5.0) {
            !rollAsync.autoGrade.isRunningLabDirector
        }
        #expect(finished)
        let asyncAdj = rollAsync.frameEdits[0].adjust
        #expect(asyncAdj.saturation == -10)
        #expect(asyncAdj.lights == 0)
        #expect(asyncAdj.darks == 0)
        #expect(asyncAdj.whites == 0)
        #expect(asyncAdj.blacks == 0)
        #expect(asyncAdj.highlightRed == 25)
        #expect(asyncAdj.shadowBlue == -30)
        let asyncBadges = rollAsync.autoGrade.lastLabDirectorNote?.appliedDeltaBadges ?? []
        #expect(!asyncBadges.contains { $0.contains("Lights") || $0.contains("Darks") || $0.contains("Whites") || $0.contains("Blacks") })

        // 3. Tone-zone-only hostile directive on Frontier -> no mutation and no undo pushed
        let zoneOnlyClient = MockLabDirectorClient(
            avail: .unavailable(reason: "offline"),
            directive: AutoGrade.DirectorRollDirective(
                summary: "Tone zones only",
                lightsDelta: 40,
                blacksDelta: -25,
                usedAppleIntelligence: false,
                confidence: 0.9
            )
        )
        let rollZoneOnly = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 1, labDirector: zoneOnlyClient)
        rollZoneOnly.selectedFrameIndices = [0]
        rollZoneOnly.primarySelectedFrameIndex = 0
        rollZoneOnly.resetUndoHistory()
        rollZoneOnly.submitLabDirectorPrompt("lift shadows")
        #expect(rollZoneOnly.frameEdits[0].adjust == Adjust(sharpness: FrameEdit.defaultSharpness, clahe: FrameEdit.defaultClahe))
        #expect(!rollZoneOnly.canUndoAdjust)

        // 4. Anchor propagation (both no-baseline copy and baseAuto delta branches)
        rollDet.selectedFrameIndices = [0, 1]
        rollDet.frameEdits[0].adjust = Adjust(
            red: 25, brightness: 15, saturation: 5,
            lights: 40, darks: -30, whites: 20, blacks: -15,
            highlightRed: 10, shadowBlue: -10,
            frontierHighlights: 12, frontierShadows: -8,
            frontierShadowSlope: 25, frontierMidtoneSlope: -15, frontierHighlightSlope: 30
        )
        rollDet.propagateAnchorToSession(0)
        let propAdj = rollDet.frameEdits[1].adjust
        #expect(propAdj.red == 25)
        #expect(propAdj.brightness == 15)
        #expect(propAdj.saturation == 5)
        #expect(propAdj.lights == 0)
        #expect(propAdj.darks == 0)
        #expect(propAdj.whites == 0)
        #expect(propAdj.blacks == 0)
        #expect(propAdj.highlightRed == 10)
        #expect(propAdj.shadowBlue == -10)
        #expect(propAdj.frontierHighlights == 12)
        #expect(propAdj.frontierShadows == -8)
        #expect(propAdj.frontierShadowSlope == 25)
        #expect(propAdj.frontierMidtoneSlope == -15)
        #expect(propAdj.frontierHighlightSlope == 30)

        // baseAuto delta branch on anchor propagation
        rollDet.autoGrade.lastResults[0] = AutoGrade.Result(red: 10, green: 0, blue: -10, brightness: 5, contrast: 0, saturation: 1)
        rollDet.frameEdits[0].adjust = Adjust(red: 30, green: 0, blue: -10, brightness: 20, saturation: 9)
        rollDet.frameEdits[1].adjust = Adjust(red: 5, green: 0, blue: 0, brightness: 0, saturation: 4)
        rollDet.propagateAnchorToSession(0)
        #expect(rollDet.frameEdits[1].adjust.red == 25) // 5 + (30 - 10)
        #expect(rollDet.frameEdits[1].adjust.brightness == 15) // 0 + (20 - 5)
        #expect(rollDet.frameEdits[1].adjust.saturation == 10) // clamped from 4 + (9 - 1) = 12 to 10
    }

    @Test("In-flight AutoGrade V2 and Lab Director discard stale completions when engine or frontierSettings change mid-flight")
    func midFlightEngineAndFrontierSettingsStalenessGuards() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-frontier-stale")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Async Lab Director gated mid-flight while setFrontierSettings is called
        let ldGate1 = AsyncGate()
        let ldClient1 = MockLabDirectorClient(avail: .available) { _, _ in
            ldGate1.wait()
            return AutoGrade.DirectorRollDirective(summary: "Stale", redDelta: 50, usedAppleIntelligence: true, confidence: 0.9)
        }
        let roll1 = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 1, labDirector: ldClient1)
        roll1.autoGrade.useLabDirector = true
        roll1.selectedFrameIndices = [0]
        roll1.primarySelectedFrameIndex = 0
        roll1.submitLabDirectorPrompt("warmer")
        let entered1 = await ldGate1.waitUntilEnteredAsync(timeout: 10.0)
        #expect(entered1)

        roll1.setFrontierSettings(FrontierRollSettings(faceDetector: false, underOver: .off))
        ldGate1.release()
        let exited1 = await ldGate1.waitUntilExitedAsync(timeout: 10.0)
        #expect(exited1)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(roll1.frameEdits[0].adjust.red == 0)

        // 2. Async AutoGrade V2 gated via FakeRollPreviewer while switchColorEngine & setFrontierSettings mutate state mid-flight
        let agGate = AsyncGate()
        let blockingPrev = FakeRollPreviewer(gate: { _ in agGate.wait() })
        let roll2 = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 1)
        defer { _ = roll2.waitForRollJobs(timeout: 2.0) }
        roll2.previewer = blockingPrev
        roll2.autoGrade.useVision = false
        roll2.selectedFrameIndices = [0]
        roll2.primarySelectedFrameIndex = 0
        roll2.autoGradeSelectedFrames()

        let enteredAg = await agGate.waitUntilEnteredAsync(timeout: 10.0)
        #expect(enteredAg)
        roll2.switchColorEngine(to: .psi3)
        agGate.release()
        let exitedAg = await agGate.waitUntilExitedAsync(timeout: 10.0)
        #expect(exitedAg)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(!roll2.autoGrade.isAutoGrading)
        #expect(roll2.autoGrade.lastResults.isEmpty)
        _ = roll2.waitForRollJobs(timeout: 2.0)

        // 3. Mid-flight frontierProDITone toggle cancels/discards stale AutoGrade V2 completion
        let agGate3 = AsyncGate()
        let blockingPrev3 = FakeRollPreviewer(gate: { _ in agGate3.wait() })
        let roll3 = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 1)
        defer { _ = roll3.waitForRollJobs(timeout: 2.0) }
        roll3.previewer = blockingPrev3
        roll3.autoGrade.useVision = false
        roll3.selectedFrameIndices = [0]
        roll3.primarySelectedFrameIndex = 0
        roll3.autoGradeSelectedFrames()

        let enteredAg3 = await Task.detached { agGate3.waitUntilEntered(timeout: 3.0) }.value
        #expect(enteredAg3)
        roll3.setAutoGradeSettings(frontierProDITone: false)
        #expect(!roll3.autoGrade.isAutoGrading)
        agGate3.release()
        let exitedAg3 = await Task.detached { agGate3.waitUntilExited(timeout: 3.0) }.value
        #expect(exitedAg3)
        try await Task.sleep(nanoseconds: 80_000_000)
        #expect(!roll3.autoGrade.isAutoGrading)
        #expect(roll3.autoGrade.lastResults.isEmpty)
        #expect(roll3.frameEdits[0].adjust.frontierShadowSlope == 0 && roll3.frameEdits[0].adjust.frontierMidtoneSlope == 0 && roll3.frameEdits[0].adjust.frontierHighlightSlope == 0)
    }

    @Test("Live slider scrubbing delivers in-flight single-frame preview while queuing latest edit, while navigation discards stale work")
    func liveSliderScrubbingDeliveryVsNavigationDiscard() async throws {
        let (root, paths) = try makeTempPaths(prefix: "pakon-live-scrub")
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Continuous slider drag: frame 0 finishes while a newer edit tick is already queued ->
        // first rendered image MUST still be delivered to adjustImages, then second render follows.
        let gate1 = AsyncGate()
        final class AtomicCount: @unchecked Sendable {
            private let lock = NSLock()
            private var n = 0
            func inc() -> Int { lock.lock(); defer { lock.unlock() }; n += 1; return n }
            func get() -> Int { lock.lock(); defer { lock.unlock() }; return n }
        }
        let renderCalls = AtomicCount()
        let prev = FakeRollPreviewer(gate: { _ in
            if renderCalls.inc() == 1 {
                gate1.wait()
            }
        })
        let roll = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 2)
        roll.previewer = prev
        roll.adjustViewMode = .one
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0
        roll.adjustImages = [:]

        // Tick 1: starts render #1 (blocked on gate1)
        roll.frameEdits[0].adjust.brightness = 10
        roll.refreshSelectedPreviews(focused: false)
        let entered1 = await gate1.waitUntilEnteredAsync(timeout: 10.0)
        #expect(entered1)

        // Tick 2 arrives mid-render (advances previewGen, NOT previewDiscardGen)
        roll.frameEdits[0].adjust.brightness = 20
        roll.refreshSelectedPreviews(focused: false)

        // Release render #1: it must deliver its CGImage AND immediately kick off render #2 for brightness=20
        gate1.release()
        let exited1 = await gate1.waitUntilExitedAsync(timeout: 10.0)
        #expect(exited1)

        let delivered = await waitUntil(timeout: 3.0) {
            roll.adjustImages[0] != nil
        }
        #expect(delivered, "In-flight edit render must still deliver to adjustImages during live scrubbing")
        let ranFollowup = await waitUntil(timeout: 3.0) {
            renderCalls.get() >= 2
        }
        #expect(ranFollowup, "Queued newer slider tick must still trigger follow-up render")

        // 2. Destructive invalidation (refreshAllPreviews) bumps previewDiscardGen and discards in-flight render
        let gate2 = AsyncGate()
        let prev2 = FakeRollPreviewer(gate: { idx in
            if idx == 0 { gate2.wait() }
        })
        let roll2 = try makeMockRoll(paths: paths, film: .c41, engine: .frontier, frameCount: 2)
        roll2.previewer = prev2
        roll2.adjustViewMode = .one
        roll2.selectedFrameIndices = [0]
        roll2.primarySelectedFrameIndex = 0
        roll2.adjustImages = [:]

        roll2.frameEdits[0].adjust.red = 15
        roll2.refreshSelectedPreviews(focused: false)
        let entered2 = await gate2.waitUntilEnteredAsync(timeout: 10.0)
        #expect(entered2)

        // Switch focus to frame 1 (focused: true bumps previewDiscardGen)
        roll2.selectedFrameIndices = [1]
        roll2.primarySelectedFrameIndex = 1
        roll2.refreshSelectedPreviews(focused: true)
        gate2.release()
        let exited2 = await gate2.waitUntilExitedAsync(timeout: 10.0)
        #expect(exited2)

        let deliveredFrame1 = await waitUntil(timeout: 3.0) {
            roll2.adjustImages[1] != nil
        }
        #expect(deliveredFrame1)
        #expect(roll2.adjustImages[0] == nil, "Stale frame 0 render must be discarded after focused navigation to frame 1")
    }
}
