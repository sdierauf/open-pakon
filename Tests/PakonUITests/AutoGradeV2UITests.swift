import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import Testing
import PakonTestFixtures
@testable import PakonCore
@testable import PakonUIAdjust
import PakonUI
import PakonImage
import PakonProto

@Suite("Auto Grade V2 UI Tests", .serialized)
@MainActor
struct AutoGradeV2UITests {
    private func makeTempApp() throws -> (root: URL, app: AppState) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-agv2-ui-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp_web"),
            resourceRoot: TestFixtures.repoRoot
        )
        paths.ensureDirectories()
        let app = AppState(paths: paths, configureSharedLogger: false)
        return (root, app)
    }

    private func renderOffscreen<V: View>(
        _ view: V,
        size: CGSize,
        appearance: NSAppearance.Name
    ) throws -> (width: Int, height: Int, meanLuminance: Double) {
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
        hosting.displayIfNeeded()

        defer { window.orderOut(nil) }

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            throw NSError(domain: "AutoGradeV2UITests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing bitmapImageRep"])
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)

        let w = rep.pixelsWide
        let h = rep.pixelsHigh
        var lumSum = 0.0
        var count = 0

        if let ptr = rep.bitmapData, rep.bitsPerPixel >= 24 {
            let bpp = rep.bitsPerPixel / 8
            let bpr = rep.bytesPerRow
            let stepX = max(1, w / 64)
            let stepY = max(1, h / 64)
            var y = 0
            while y < h {
                let row = ptr.advanced(by: y * bpr)
                var x = 0
                while x < w {
                    let px = row.advanced(by: x * bpp)
                    let r = Double(px[0]) / 255.0
                    let g = Double(px[1]) / 255.0
                    let b = Double(px[2]) / 255.0
                    lumSum += 0.2126 * r + 0.7152 * g + 0.0722 * b
                    count += 1
                    x += stepX
                }
                y += stepY
            }
        }
        return (w, h, count > 0 ? lumSum / Double(count) : 0.0)
    }

    @Test("AutoGradeUIHelpers normalizes tap points, exposes presets, and formats flavor names")
    func uiHelpersFormatting() {
        let clampedLow = AutoGradeUIHelpers.normalizedTapPoint(CGPoint(x: -10, y: -5), in: CGSize(width: 200, height: 100))
        #expect(clampedLow == CGPoint(x: 0, y: 0))
        let clampedHigh = AutoGradeUIHelpers.normalizedTapPoint(CGPoint(x: 250, y: 120), in: CGSize(width: 200, height: 100))
        #expect(clampedHigh == CGPoint(x: 1, y: 1))
        let mid = AutoGradeUIHelpers.normalizedTapPoint(CGPoint(x: 50, y: 25), in: CGSize(width: 200, height: 100))
        #expect(abs(mid.x - 0.25) < 1e-6 && abs(mid.y - 0.25) < 1e-6)
        let zeroSize = AutoGradeUIHelpers.normalizedTapPoint(CGPoint(x: 0.5, y: 0.5), in: .zero)
        #expect(zeroSize == CGPoint(x: 0.5, y: 0.5))

        #expect(AutoGradeUIHelpers.labDirectorPresets == [
            "Even contrast",
            "Warmer editorial",
            "Open shadows",
            "Cooler tungsten fix",
            "Punchier contrast",
            "Protect highlights",
            "High-key B&W"
        ])
    }

    @Test("UI actions wire cleanly to RollManager V2 stubs and preserve Diagnosis Codable defaults")
    func rollManagerStubInteractions() throws {
        let (root, app) = try makeTempApp()
        defer { try? FileManager.default.removeItem(at: root) }
        let roll = app.roll

        roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 100, c1: 150)]
        roll.frameEdits = [FrameEdit()]
        roll.selectedFrameIndices = [0]
        roll.primarySelectedFrameIndex = 0

        // Anchor toggle
        #expect(!roll.autoGrade.anchorFrames.contains(0))
        roll.toggleAnchorFrame(0)
        #expect(roll.autoGrade.anchorFrames.contains(0))
        roll.toggleAnchorFrame(0)
        #expect(!roll.autoGrade.anchorFrames.contains(0))

        // Ring-Around sheet lifecycle + applying candidate
        #expect(!roll.autoGrade.showRingAroundSheet)
        roll.openRingAroundSheet(for: 0)
        #expect(roll.autoGrade.showRingAroundSheet)
        let candidate = AutoGrade.RingAroundCandidate(
            title: "ECN-2 Soft",
            subtitle: "Balanced teal shadows",
            adjust: Adjust(brightness: 20, sharpness: FrameEdit.defaultSharpness, whites: 15, blacks: -10),
            isCurrentBaseline: false
        )
        roll.applyRingAroundCandidate(candidate, applyToSelection: false)
        #expect(!roll.autoGrade.showRingAroundSheet)
        #expect(roll.frameEdits[0].adjust.brightness == 20)
        #expect(roll.frameEdits[0].adjust.whites == 15)
        #expect(roll.frameEdits[0].adjust.blacks == -10)

        roll.openRingAroundSheet(for: 0)
        roll.dismissRingAroundSheet()
        #expect(!roll.autoGrade.showRingAroundSheet)

        // Lab Director bar toggle + prompt submission
        #expect(!roll.autoGrade.labDirectorBarVisible)
        roll.toggleLabDirectorBar()
        #expect(roll.autoGrade.labDirectorBarVisible)
        roll.submitLabDirectorPrompt("   ")
        #expect(roll.autoGrade.lastLabDirectorNote == nil)
        roll.submitLabDirectorPrompt("Warmer editorial")
        #expect(roll.autoGrade.lastLabDirectorNote?.prompt == "Warmer editorial")
        roll.toggleLabDirectorBar()
        #expect(!roll.autoGrade.labDirectorBarVisible)

        // Auto Grade V2 settings mutation
        roll.setAutoGradeSettings(
            moodMode: .preserveMood,
            bwGrade: .seleniumSplit,
            useVision: false,
            useLabDirector: false,
            personalTasteEnabled: false
        )
        #expect(roll.autoGrade.moodMode == .preserveMood)
        #expect(roll.autoGrade.bwGrade == .seleniumSplit)
        #expect(roll.autoGrade.useVision == false)
        #expect(roll.autoGrade.useLabDirector == false)
        #expect(roll.autoGrade.personalTasteEnabled == false)

        // Learned taste reset
        roll.autoGrade.learnedTasteSummary = AutoGrade.TasteProfileSummary(
            totalSamples: 4,
            stockCount: 1,
            globalBiasSummary: "Warm shadows",
            stocks: [
                AutoGrade.LearnedStockTasteSummary(
                    stockKey: "portra400",
                    displayName: "Portra 400",
                    sampleCount: 4,
                    redDelta: 10,
                    whitesDelta: 5,
                    blacksDelta: -5
                )
            ]
        )
        roll.resetLearnedTasteProfile()
        #expect(roll.autoGrade.learnedTasteSummary == .empty)

        // Backward-compatible Diagnosis JSON decoding
        let emptyDiag = try JSONDecoder().decode(AutoGrade.AutoGradeDiagnosis.self, from: Data("{}".utf8))
        #expect(emptyDiag.summary == "")
        #expect(emptyDiag.confidence == 0)
        #expect(emptyDiag.estimatedEVShift == 0)
        #expect(emptyDiag.detailLines.isEmpty)
        #expect(emptyDiag.skinProtected == false)
    }

    @Test("Offscreen renders AutoGradeControlsView, RingAround, LabDirector, and Settings under light and dark themes")
    func offscreenRenderAcrossLightAndDarkThemes() throws {
        let (root, app) = try makeTempApp()
        defer {
            try? FileManager.default.removeItem(at: root)
        }

        let roll = app.roll
        roll.boxes = [FrameBox(r0: 0, c0: 0, r1: 100, c1: 150), FrameBox(r0: 0, c0: 160, r1: 100, c1: 310)]
        roll.frameEdits = [FrameEdit(), FrameEdit()]
        roll.selectedFrameIndices = [0, 1]
        roll.primarySelectedFrameIndex = 0
        roll.autoGrade.anchorFrames = [0]
        roll.autoGrade.statusText = "V2 ready"
        roll.autoGrade.labDirectorAvailabilityText = "Apple Intelligence Available"
        roll.autoGrade.lastLabDirectorNote = AutoGrade.LabDirectorNote(
            prompt: "Warmer editorial",
            summary: "Shifted midtones +8 warm and lifted darks slightly",
            rationale: ["Warmth +8", "Darks +10", "Skin protected"],
            usedAppleIntelligence: true
        )
        roll.autoGrade.ringAroundCandidates = [
            AutoGrade.RingAroundCandidate(
                title: "Current Baseline",
                subtitle: "Active frame edit",
                adjust: Adjust(sharpness: FrameEdit.defaultSharpness),
                image: nil,
                isCurrentBaseline: true
            ),
            AutoGrade.RingAroundCandidate(
                title: "ECN-2 Cinema",
                subtitle: "Soft highlight shoulder",
                bwGrade: .highKey,
                adjust: Adjust(brightness: 15, contrast: -10, sharpness: FrameEdit.defaultSharpness),
                image: nil,
                isCurrentBaseline: false
            )
        ]
        roll.autoGrade.learnedTasteSummary = AutoGrade.TasteProfileSummary(
            totalSamples: 12,
            stockCount: 1,
            globalBiasSummary: "Slightly warmer highlights, +5 Whites, -3 Blacks",
            stocks: [
                AutoGrade.LearnedStockTasteSummary(
                    stockKey: "portra_400",
                    displayName: "Kodak Portra 400",
                    sampleCount: 12,
                    redDelta: 8,
                    greenDelta: 0,
                    blueDelta: -6,
                    brightnessDelta: 10,
                    contrastDelta: 4,
                    saturationDelta: 1,
                    lightsDelta: 2,
                    darksDelta: 5,
                    whitesDelta: 5,
                    blacksDelta: -3
                )
            ]
        )

        for (theme, appearance) in [(AppTheme.kodak, NSAppearance.Name.aqua), (AppTheme.noritsu, NSAppearance.Name.darkAqua)] {
            let palette = BrutalTheme.palette(for: theme)

            let controls = try renderOffscreen(
                AutoGradeControlsView(roll: roll, activeFrameIndex: 0)
                    .environment(\.brutalPalette, palette),
                size: CGSize(width: 300, height: 260),
                appearance: appearance
            )
            #expect(controls.width > 0 && controls.height > 0)

            let ring = try renderOffscreen(
                RingAroundSheetView(roll: roll, frameIndex: 0)
                    .environment(\.brutalPalette, palette),
                size: CGSize(width: 820, height: 560),
                appearance: appearance
            )
            #expect(ring.width > 0 && ring.height > 0)

            let director = try renderOffscreen(
                LabDirectorBarView(roll: roll)
                    .environment(\.brutalPalette, palette),
                size: CGSize(width: 900, height: 180),
                appearance: appearance
            )
            #expect(director.width > 0 && director.height > 0)

            let settings = try renderOffscreen(
                SettingsView(app: app)
                    .environment(\.brutalPalette, palette),
                size: CGSize(width: 1080, height: 900),
                appearance: appearance
            )
            #expect(settings.width > 0 && settings.height > 0)

            if theme.isDark {
                #expect(director.meanLuminance < 0.35)
                #expect(settings.meanLuminance < 0.35)
            } else {
                #expect(director.meanLuminance > 0.65)
                #expect(settings.meanLuminance > 0.65)
            }
        }
    }

    @Test("AdjustView keeps histogram updates active while dragging sliders and defers clipping overlay until release")
    func adjustViewVisualsPlanWhileScrubbing() {
        let whileDragging = AdjustView.visualsComputationPlan(
            key: "0|one|false|false|true|rev:5",
            histogramCacheKey: "0|one|false|false|true|rev:4",
            clippingCacheKey: "0|one|false|false|true|rev:4",
            wantClipping: true,
            isScrubbing: true
        )
        #expect(whileDragging.needHistogram)
        #expect(!whileDragging.needClipping)

        let afterRelease = AdjustView.visualsComputationPlan(
            key: "0|one|false|false|true|rev:5",
            histogramCacheKey: "0|one|false|false|true|rev:5",
            clippingCacheKey: "0|one|false|false|true|rev:4",
            wantClipping: true,
            isScrubbing: false
        )
        #expect(!afterRelease.needHistogram)
        #expect(afterRelease.needClipping)
    }
}
