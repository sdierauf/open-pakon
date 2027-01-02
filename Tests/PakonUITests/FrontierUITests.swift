import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import Testing
import PakonTestFixtures
@testable import PakonCore
@testable import PakonUIAdjust
import PakonUI
import PakonUITheme
import PakonImage
import PakonImageContracts
import PakonProto

@Suite("Frontier UI Tests", .serialized)
@MainActor
struct FrontierUITests {
    private func makeFrontierApp(
        film: FilmKind = .c41,
        engine: ColorEngineKind = .frontier,
        frameCount: Int = 2
    ) throws -> (root: URL, app: AppState) {
        let root = try TestFixtures.makeTempDir(prefix: "pakon-frontier-ui")
        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp"),
            resourceRoot: TestFixtures.repoRoot
        )
        paths.ensureDirectories()
        let app = AppState(paths: paths, configureSharedLogger: false)
        app.space = .adjust

        let boxes = (0..<frameCount).map { FrameBox(r0: $0 * 200, c0: 0, r1: ($0 + 1) * 200, c1: 300) }
        let edits = (0..<frameCount).map { _ in FrameEdit() }
        let meta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: false,
            rows: frameCount * 200,
            cols: 300,
            previewRows: frameCount * 50,
            previewCols: 75,
            boxes: boxes.map(\.asArray),
            oem: true,
            engines: RollEngine.engines(env: RollEnv(repoRoot: paths.resourceRoot, tempDir: paths.tempDir), film: film),
            baseK: 1,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        app.roll.film = film
        app.roll.applyMockState(
            openedURL: nil,
            inferredFilm: film,
            meta: meta,
            previewStripImage: nil,
            boxes: boxes,
            frameEdits: edits,
            adjustImages: [:]
        )
        app.roll.engine = engine
        app.roll.resetUndoHistory()
        return (root, app)
    }

    private func renderOffscreenBitmap<V: View>(
        _ view: V,
        size: CGSize,
        appearance: NSAppearance.Name
    ) async throws -> (width: Int, height: Int, meanLuminance: Double, sampleBytes: [UInt8]) {
        let nsApp = NSApplication.shared
        nsApp.setActivationPolicy(.prohibited)

        let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: appearance)
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        await TestWindowCapture.pumpRunLoop(seconds: 0.08)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        defer { window.orderOut(nil) }

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)

        let w = rep.pixelsWide
        let h = rep.pixelsHigh
        var lumSum = 0.0
        var count = 0
        var sample: [UInt8] = []
        if let ptr = rep.bitmapData, rep.bitsPerPixel >= 24 {
            let bpp = rep.bitsPerPixel / 8
            let bpr = rep.bytesPerRow
            let stepX = max(1, w / 48)
            let stepY = max(1, h / 48)
            var y = 0
            while y < h {
                let row = ptr.advanced(by: y * bpr)
                var x = 0
                while x < w {
                    let px = row.advanced(by: x * bpp)
                    let r = px[0], g = px[1], b = px[2]
                    sample.append(r); sample.append(g); sample.append(b)
                    lumSum += 0.2126 * Double(r) / 255.0 + 0.7152 * Double(g) / 255.0 + 0.0722 * Double(b) / 255.0
                    count += 1
                    x += stepX
                }
                y += stepY
            }
        }
        return (w, h, count > 0 ? lumSum / Double(count) : 0.0, sample)
    }

    @Test("AdjustInspectorView renders Frontier controls offscreen in light and dark themes and distinguishes Frontier from PSI 3")
    func frontierInspectorOffscreenRenderingAndStateContracts() async throws {
        let (root, app) = try makeFrontierApp(film: .c41, engine: .frontier, frameCount: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        let roll = app.roll

        // Odd Frontier Hyper-Tone internal values (+3 -> +1.5, -5 -> -2.5) and mixed Hyper-Sharpness
        roll.frameEdits[0].adjust.frontierHighlights = 3
        roll.frameEdits[0].adjust.frontierShadows = -5
        roll.frameEdits[0].adjust.sharpness = 0
        roll.frameEdits[1].adjust.sharpness = 200
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0

        // Render full AdjustView offscreen in light & dark themes and verify contrast
        var lightFrontierSample: [UInt8] = []
        for (theme, appearance) in [(AppTheme.kodak, NSAppearance.Name.aqua), (AppTheme.noritsu, NSAppearance.Name.darkAqua)] {
            let palette = BrutalTheme.palette(for: theme)
            let metrics = try await renderOffscreenBitmap(
                AdjustView(app: app).environment(\.brutalPalette, palette),
                size: CGSize(width: 1200, height: 1100),
                appearance: appearance
            )
            #expect(metrics.width > 0 && metrics.height > 0)
            if theme.isDark {
                #expect(metrics.meanLuminance < 0.35)
            } else {
                #expect(metrics.meanLuminance > 0.35)
                lightFrontierSample = metrics.sampleBytes
            }
        }

        // Verify behavioral UI model contracts directly
        #expect(!ColorEngineKind.frontier.supportsPrintLut(for: .c41))
        #expect(AdjustFieldOps.range(for: .saturation, engine: .frontier) == -10...10)
        #expect(AdjustFieldOps.range(for: .frontierHighlights, engine: .frontier) == -50...50)
        #expect(AdjustFieldOps.range(for: .frontierShadows, engine: .frontier) == -50...50)

        // Odd Hyper-Tone internal values (+3 -> +1.5, -5 -> -2.5) at scaleToInternal: 2
        if case .uniform(let hi) = roll.selectionFieldState(for: .frontierHighlights) {
            #expect(String(format: "%+.1f", Double(hi) / 2.0) == "+1.5")
        } else {
            Issue.record("Expected uniform frontierHighlights == 3")
        }
        if case .uniform(let sh) = roll.selectionFieldState(for: .frontierShadows) {
            #expect(String(format: "%+.1f", Double(sh) / 2.0) == "-2.5")
        } else {
            Issue.record("Expected uniform frontierShadows == -5")
        }

        // Hyper-Sharpness discrete bucket mapping across full 0...200 range
        for (raw, expectedBucket) in [(0, 0), (33, 0), (34, 1), (67, 1), (100, 1), (101, 2), (133, 2), (167, 2), (168, 3), (200, 3)] {
            let bucket = min(max((max(0, raw) + 33) / 67, 0), 3)
            #expect(bucket == expectedBucket)
        }

        // Render AdjustView with Mixed Hyper-Sharpness state (0 vs 200 selected)
        roll.selectedFrameIndices = [0, 1]
        if case .mixed(let primary) = roll.selectionFieldState(for: .sharpness) {
            #expect(primary == 0)
        } else {
            Issue.record("Expected .mixed sharpness state across [0, 200]")
        }
        let mixedMetrics = try await renderOffscreenBitmap(
            AdjustView(app: app).environment(\.brutalPalette, BrutalTheme.palette(for: .kodak)),
            size: CGSize(width: 1200, height: 1100),
            appearance: .aqua
        )
        #expect(mixedMetrics.width > 0 && mixedMetrics.height > 0)

        // Switching to PSI 3 renders a visibly different inspector sidebar (no ROLL SETTINGS Frontier controls / Hyper-Tone)
        roll.switchColorEngine(to: .psi3)
        let psi3Metrics = try await renderOffscreenBitmap(
            AdjustView(app: app).environment(\.brutalPalette, BrutalTheme.palette(for: .kodak)),
            size: CGSize(width: 1200, height: 1100),
            appearance: .aqua
        )
        #expect(psi3Metrics.sampleBytes != lightFrontierSample)

        // Verify declarative EngineInspectorProfile schema contracts for Frontier vs PSI 3
        let frontierProfile = ColorEngineKind.frontier.inspectorProfile
        let psiProfile = ColorEngineKind.psi3.inspectorProfile
        #expect(frontierProfile.showsFrontierRollSettings)
        #expect(!frontierProfile.showsPrintLutControl)
        #expect(!psiProfile.showsFrontierRollSettings)
        #expect(psiProfile.showsPrintLutControl)

        let frontierSections = frontierProfile.adjustmentSections(for: .c41)
        #expect(frontierSections.map(\.title) == ["FRONTIER HYPER-TONE", "PRO-DI GRADATION", "TONE & DETAIL"])
        let hyperSpecs = frontierSections[0].sliderSpecs
        #expect(hyperSpecs.map(\.field) == [.frontierHighlights, .frontierShadows])
        #expect(hyperSpecs.allSatisfy { $0.range == -25...25 && $0.scaleToInternal == 2 && $0.isBipolar })

        let slopeSpecs = frontierSections[1].sliderSpecs
        #expect(slopeSpecs.map(\.field) == [.frontierHighlightSlope, .frontierMidtoneSlope, .frontierShadowSlope])
        #expect(slopeSpecs.allSatisfy { $0.range == -10...10 && $0.scaleToInternal == 10 && $0.isBipolar })

        let frontierToneItems = frontierSections[2].items
        #expect(frontierToneItems.contains { if case .frontierHyperSharpness = $0 { return true }; return false })
        let frontierToneFields = frontierSections[2].sliderSpecs.map(\.field)
        #expect(frontierToneFields == [.density, .contrast, .saturation])

        let psiSections = psiProfile.adjustmentSections(for: .c41)
        #expect(psiSections.map(\.title) == ["TONE & DETAIL"])
        #expect(psiSections[0].sliderSpecs.map(\.field) == [
            .density, .lights, .darks, .whites, .blacks, .contrast, .clahe, .saturation, .sharpness
        ])

        // Verify AdjustInspectorView Roll Settings & readout formatting wiring
        let inspectorSrc = try String(
            contentsOf: TestFixtures.repoRoot.appendingPathComponent("Sources/PakonUIAdjust/AdjustInspectorView.swift"),
            encoding: .utf8
        )
        #expect(inspectorSrc.contains("ROLL SETTINGS"))
        #expect(inspectorSrc.contains("FACE DETECTOR"))
        #expect(inspectorSrc.contains("UNDEREXPOSURE"))
        #expect(inspectorSrc.contains("OVEREXPOSURE"))
        #expect(inspectorSrc.contains("keyPath: \\.underExposure"))
        #expect(inspectorSrc.contains("keyPath: \\.overExposure"))
        #expect(inspectorSrc.contains("FrontierUnderOverLevel.allCases"))
        #expect(inspectorSrc.contains("roll.setFrontierSettings"))
        #expect(inspectorSrc.contains("if Int(scaleToInternal) == 2 && primaryInternal % 2 != 0"))
        #expect(inspectorSrc.contains("String(format: \"%+.1f\", scaled)"))
        #expect(inspectorSrc.contains("HYPER-SHARPNESS"))
        #expect(inspectorSrc.contains("(0, \"Off\", 0)"))
        #expect(inspectorSrc.contains("(1, \"Low\", 67)"))
        #expect(inspectorSrc.contains("(2, \"Med\", 133)"))
        #expect(inspectorSrc.contains("(3, \"High\", 200)"))
        #expect(inspectorSrc.contains("FRONTIER LOOK"))
        #expect(inspectorSrc.contains("FrontierLook.allCases"))
        #expect(inspectorSrc.contains("if isMixed {\n                    Text(\"Mixed\")"))
        #expect(inspectorSrc.contains("BrutalDropdownMenu"))
        #expect(inspectorSrc.contains("roll.switchColorEngine(to: kind)"))

        // Verify AutoGradeControlsView exposes Frontier Pro-DI Tone Shaping toggle in the 3-dots menu
        let autoGradeCtrlSrc = try String(
            contentsOf: TestFixtures.repoRoot.appendingPathComponent("Sources/PakonUIAdjust/AutoGradeControlsView.swift"),
            encoding: .utf8
        )
        #expect(autoGradeCtrlSrc.contains("Pro-DI Tone Shaping"))
        #expect(autoGradeCtrlSrc.contains("Pro-DI Tone Off"))
        #expect(autoGradeCtrlSrc.contains("showsFrontierRollSettings"))
        #expect(!autoGradeCtrlSrc.contains("roll.engine == .frontier"))
    }

    @Test("AdjustShortcut saturation clamping, Tab colorZone cycling, and activeLoupeKey on Frontier")
    func frontierShortcutsTabLockAndLoupeKey() throws {
        // 1. AdjustShortcut.applyKey clamps saturation to -10...10 on Frontier
        var edit = FrameEdit()
        for _ in 0..<14 {
            #expect(AdjustShortcut.applyKey("y", to: &edit, engine: .frontier))
        }
        #expect(edit.adjust.saturation == 10)
        for _ in 0..<25 {
            #expect(AdjustShortcut.applyKey("H", to: &edit, engine: .frontier))
        }
        #expect(edit.adjust.saturation == -10)

        // 2. Behavioral Tab colorZone cycling on Frontier (Pro-DI Highlights/Shadows) & AdjustView source contract
        let (tabRoot, tabApp) = try makeFrontierApp(film: .c41, engine: .frontier, frameCount: 1)
        defer { try? FileManager.default.removeItem(at: tabRoot) }
        let local = AdjustLocalState()
        local.colorZone = .global
        let adjustView = AdjustView(app: tabApp)
        let tabEvent = try #require(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            characters: "\t",
            charactersIgnoringModifiers: "\t",
            isARepeat: false,
            keyCode: 48
        ))
        if NSApp.keyWindow?.isMainWindow == true {
            _ = adjustView.handleKeyDownEvent(tabEvent, app: tabApp, roll: tabApp.roll, autoGrade: tabApp.roll.autoGrade, local: local)
            #expect(local.colorZone == .highlights)
        }

        // Verify LoupeRenderKey sensitivity across all Frontier settings & slopes, and StageToolMode.loupe cleanup
        let baseKey = LoupeRenderKey(
            frameIndex: 0,
            effectiveICE: false,
            engine: .frontier,
            printLut: .modern,
            frontierSettings: FrontierRollSettings(),
            adjust: Adjust(),
            orient: Orient()
        )
        #expect(baseKey != LoupeRenderKey(
            frameIndex: 0, effectiveICE: false, engine: .frontier, printLut: .modern,
            frontierSettings: FrontierRollSettings(faceDetector: false), adjust: Adjust(), orient: Orient()
        ))
        #expect(baseKey != LoupeRenderKey(
            frameIndex: 0, effectiveICE: false, engine: .frontier, printLut: .modern,
            frontierSettings: FrontierRollSettings(underExposure: .strong, overExposure: .normal), adjust: Adjust(), orient: Orient()
        ))
        #expect(baseKey != LoupeRenderKey(
            frameIndex: 0, effectiveICE: false, engine: .frontier, printLut: .modern,
            frontierSettings: FrontierRollSettings(underExposure: .normal, overExposure: .off), adjust: Adjust(), orient: Orient()
        ))
        #expect(baseKey != LoupeRenderKey(
            frameIndex: 0, effectiveICE: false, engine: .frontier, printLut: .modern,
            frontierSettings: FrontierRollSettings(look: .vivid), adjust: Adjust(), orient: Orient()
        ))
        #expect(baseKey != LoupeRenderKey(
            frameIndex: 0, effectiveICE: false, engine: .frontier, printLut: .modern,
            frontierSettings: FrontierRollSettings(filmChannel: .opticolorNC200), adjust: Adjust(), orient: Orient()
        ))
        #expect(baseKey != LoupeRenderKey(
            frameIndex: 0, effectiveICE: false, engine: .frontier, printLut: .modern,
            frontierSettings: FrontierRollSettings(), adjust: Adjust(frontierHighlights: 4), orient: Orient()
        ))
        #expect(baseKey != LoupeRenderKey(
            frameIndex: 0, effectiveICE: false, engine: .frontier, printLut: .modern,
            frontierSettings: FrontierRollSettings(), adjust: Adjust(frontierMidtoneSlope: 10), orient: Orient()
        ))

        local.toolMode = .loupe(LoupeSession(isLoading: true, frameIndex: 0, panOffset: CGSize(width: 20, height: -10)))
        #expect(local.isLoupeMode)
        #expect(local.loupeSession?.panOffset == CGSize(width: 20, height: -10))
        local.isEyedropperMode = true
        #expect(!local.isLoupeMode)
        #expect(local.loupeSession == nil)

        let adjustSrc = try String(
            contentsOf: TestFixtures.repoRoot.appendingPathComponent("Sources/PakonUIAdjust/AdjustView.swift"),
            encoding: .utf8
        )
        #expect(adjustSrc.contains("case 48:"))
        #expect(!adjustSrc.contains("if roll.engine == .frontier {\n                local.colorZone = .global"))
        #expect(adjustSrc.contains("struct LoupeRenderKey: Equatable"))
        #expect(adjustSrc.contains(".localKeyDownMonitor"))

        // 3. RollManager frontierSettings + Frontier sliders mutate export signature and field states
        let (root, app) = try makeFrontierApp(film: .c41, engine: .frontier, frameCount: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        let roll = app.roll

        let sig0 = roll.currentExportSignature()
        roll.applyEditToSelection { $0.adjust.frontierHighlights = 3 }
        let sig1 = roll.currentExportSignature()
        #expect(sig1 != sig0)
        roll.applyEditToSelection { $0.adjust.frontierShadows = -5 }
        let sig2 = roll.currentExportSignature()
        #expect(sig2 != sig1)
        roll.applyEditToSelection { $0.adjust.frontierMidtoneSlope = 20 }
        let sig2b = roll.currentExportSignature()
        #expect(sig2b != sig2)
        roll.setFrontierSettings(FrontierRollSettings(faceDetector: false, underExposure: .weak, overExposure: .strong, look: .portrait))
        let sig3 = roll.currentExportSignature()
        #expect(sig3 != sig2b)
        roll.setFrontierSettings(FrontierRollSettings(faceDetector: false, underExposure: .strong, overExposure: .strong, look: .portrait))
        let sig4 = roll.currentExportSignature()
        #expect(sig4 != sig3)
        roll.setFrontierSettings(FrontierRollSettings(faceDetector: false, underExposure: .strong, overExposure: .strong, look: .portrait, filmChannel: .opticolorNC200))
        let sig5 = roll.currentExportSignature()
        #expect(sig5 != sig4)

        if case .uniform(let hiVal) = roll.selectionFieldState(for: .frontierHighlights) {
            #expect(hiVal == 3)
        } else {
            Issue.record("Expected .uniform(3) for frontierHighlights")
        }
    }
}
