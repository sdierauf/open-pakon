import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import Testing
import PakonCore
import PakonUI
import PakonUIAdjust
import PakonUITheme
import PakonTestFixtures

@Suite("Shortcut Contracts & Layout")
struct ShortcutContractTests {
    @Test("AdjustShortcut applies left-hand lab pad with fine/normal/coarse steps, zones, orient, and drops scattered right-hand keys")
    func adjustShortcutKeysAndClamping() {
        var edit = FrameEdit()
        // Normal steps (±25 standard, ±1 saturation)
        #expect(AdjustShortcut.applyKey("q", to: &edit) && edit.adjust.red == 25)
        #expect(AdjustShortcut.applyKey("a", to: &edit) && edit.adjust.red == 0)
        #expect(AdjustShortcut.applyKey("w", to: &edit) && edit.adjust.green == 25)
        #expect(AdjustShortcut.applyKey("s", to: &edit) && edit.adjust.green == 0)
        #expect(AdjustShortcut.applyKey("e", to: &edit) && edit.adjust.blue == 25)
        #expect(AdjustShortcut.applyKey("d", to: &edit) && edit.adjust.blue == 0)
        #expect(AdjustShortcut.applyKey("r", to: &edit) && edit.adjust.brightness == 25)
        #expect(AdjustShortcut.applyKey("f", to: &edit) && edit.adjust.brightness == 0)
        #expect(AdjustShortcut.applyKey("t", to: &edit) && edit.adjust.contrast == 25)
        #expect(AdjustShortcut.applyKey("g", to: &edit) && edit.adjust.contrast == 0)
        #expect(AdjustShortcut.applyKey("y", to: &edit) && edit.adjust.saturation == 1)
        #expect(AdjustShortcut.applyKey("h", to: &edit) && edit.adjust.saturation == 0)

        // Fine steps (Option: ±5 standard, ±1 saturation)
        #expect(AdjustShortcut.applyKey("q", to: &edit, step: .fine) && edit.adjust.red == 5)
        #expect(AdjustShortcut.applyKey("a", to: &edit, step: .fine) && edit.adjust.red == 0)
        #expect(AdjustShortcut.applyKey("r", to: &edit, step: .fine) && edit.adjust.brightness == 5)
        #expect(AdjustShortcut.applyKey("f", to: &edit, step: .fine) && edit.adjust.brightness == 0)

        // Coarse steps (Shift / uppercase: ±50 standard, ±2 saturation)
        #expect(AdjustShortcut.applyKey("Q", to: &edit) && edit.adjust.red == 50)
        #expect(AdjustShortcut.applyKey("A", to: &edit) && edit.adjust.red == 0)
        #expect(AdjustShortcut.applyKey("r", to: &edit, step: .coarse) && edit.adjust.brightness == 50)
        #expect(AdjustShortcut.applyKey("f", to: &edit, step: .coarse) && edit.adjust.brightness == 0)
        #expect(AdjustShortcut.applyKey("Y", to: &edit) && edit.adjust.saturation == 2)
        #expect(AdjustShortcut.applyKey("H", to: &edit) && edit.adjust.saturation == 0)

        // Color Balance zones + Tab cycling
        var zone: ColorBalanceZone = .global
        zone = zone.next
        #expect(zone == .highlights)
        #expect(AdjustShortcut.applyKey("q", to: &edit, colorZone: zone) && edit.adjust.highlightRed == 25 && edit.adjust.red == 0)
        #expect(AdjustShortcut.applyKey("a", to: &edit, colorZone: zone) && edit.adjust.highlightRed == 0)
        #expect(AdjustShortcut.applyKey("w", to: &edit, colorZone: zone) && edit.adjust.highlightGreen == 25)
        #expect(AdjustShortcut.applyKey("s", to: &edit, colorZone: zone) && edit.adjust.highlightGreen == 0)
        #expect(AdjustShortcut.applyKey("e", to: &edit, colorZone: zone) && edit.adjust.highlightBlue == 25)
        #expect(AdjustShortcut.applyKey("d", to: &edit, colorZone: zone) && edit.adjust.highlightBlue == 0)

        zone = zone.next
        #expect(zone == .shadows)
        #expect(AdjustShortcut.applyKey("q", to: &edit, colorZone: zone) && edit.adjust.shadowRed == 25 && edit.adjust.red == 0)
        #expect(AdjustShortcut.applyKey("a", to: &edit, colorZone: zone) && edit.adjust.shadowRed == 0)
        #expect(AdjustShortcut.applyKey("w", to: &edit, colorZone: zone) && edit.adjust.shadowGreen == 25)
        #expect(AdjustShortcut.applyKey("s", to: &edit, colorZone: zone) && edit.adjust.shadowGreen == 0)
        #expect(AdjustShortcut.applyKey("e", to: &edit, colorZone: zone) && edit.adjust.shadowBlue == 25)
        #expect(AdjustShortcut.applyKey("d", to: &edit, colorZone: zone) && edit.adjust.shadowBlue == 0)

        #expect(zone.next == .global)
        #expect(ColorBalanceZone.global.previous == .shadows)
        #expect(ColorBalanceZone.shadows.previous == .highlights)

        // Removed scattered right-hand keys no longer mutate edits
        for dropped in ["o", "l", "p", ";", "=", "-", ".", ",", "z"] {
            #expect(!AdjustShortcut.handles(dropped))
            #expect(!AdjustShortcut.applyKey(dropped, to: &edit))
        }

        // Orientation
        #expect(AdjustShortcut.applyKey("[", to: &edit) && edit.orient.rotate == 270)
        #expect(AdjustShortcut.applyKey("]", to: &edit) && edit.orient.rotate == 0)
        #expect(AdjustShortcut.applyKey("m", to: &edit) && edit.orient.flipH)
        #expect(AdjustShortcut.applyKey("v", to: &edit) && edit.orient.flipV)

        // Clamping under coarse steps
        edit.adjust.red = 480
        #expect(AdjustShortcut.applyKey("Q", to: &edit) && edit.adjust.red == 500)
        edit.adjust.red = -480
        #expect(AdjustShortcut.applyKey("A", to: &edit) && edit.adjust.red == -500)
        edit.adjust.saturation = -9
        #expect(AdjustShortcut.applyKey("H", to: &edit) && edit.adjust.saturation == -10)
        edit.adjust.saturation = 9
        #expect(AdjustShortcut.applyKey("Y", to: &edit) && edit.adjust.saturation == 10)
    }

    @Test("AdjustView.gridLayout gives panoramic 2.7:1 rolls fewer columns and larger tile area than 4x4/square")
    func adjustViewGridLayoutPanoramicVsStandard() {
        let viewport = CGSize(width: 960, height: 720)
        let count = 16
        let square = AdjustView.gridLayout(for: count, in: viewport, viewMode: .roll, medianAspect: 1.0)
        let standard = AdjustView.gridLayout(for: count, in: viewport, viewMode: .roll, medianAspect: 1.5)
        let pano = AdjustView.gridLayout(for: count, in: viewport, viewMode: .roll, medianAspect: 2.7)

        #expect(AdjustViewMode.allCases == [.one, .roll])
        #expect(square.cols == 4 && square.rows == 4)
        #expect(pano.cols < square.cols)
        #expect(pano.cols < standard.cols)
        #expect(pano.cols * pano.rows >= count)
    }

    @Test("UI shortcut labels and PakonCommands match unified AppShortcuts contract with zero bare Option-letter traps")
    func uiShortcutLabels() throws {
        #expect(AutoGradeUIHelpers.autoGradeShortcutLabel == "⇧⌘A")
        #expect(AutoGradeUIHelpers.ringAroundShortcutLabel == "⇧⌘R")
        #expect(AutoGradeUIHelpers.labDirectorShortcutLabel == "⌘L")
        #expect(AutoGradeUIHelpers.autoOrientShortcutLabel == "⌥⌘O")
        #expect(AutoGradeUIHelpers.debugLogShortcutLabel == "⌥⌘L")
        #expect(AppShortcuts.gradingPadColumns.count == 6)
        #expect(!AppShortcuts.sections.isEmpty)

        let pakonAppSrc = try String(contentsOf: TestFixtures.repoRoot.appendingPathComponent("Sources/PakonApp/PakonApp.swift"), encoding: .utf8)
        #expect(pakonAppSrc.contains("keyboardShortcut(\"a\", modifiers: [.command, .shift])"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"r\", modifiers: [.command, .shift])"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"l\", modifiers: .command)"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"o\", modifiers: [.command, .option])"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"c\", modifiers: [.command, .shift])"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"v\", modifiers: [.command, .shift])"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"v\", modifiers: [.command, .option, .shift])"))
        #expect(pakonAppSrc.contains("Button(\"Toggle Skip on Export\")"))
        #expect(pakonAppSrc.contains(".disabled(!canToggleSkip)"))
        #expect(pakonAppSrc.contains("keyboardShortcut(.delete, modifiers: [.command, .shift])"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"w\", modifiers: [.command, .shift])"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"/\", modifiers: .command)"))

        // No bare Option-letter shortcuts (diacritic traps like ⌥A -> å) or Shift-only A hijack
        #expect(!pakonAppSrc.contains("keyboardShortcut(\"a\", modifiers: .option)"))
        #expect(!pakonAppSrc.contains("keyboardShortcut(\"a\", modifiers: .shift)"))
        #expect(!pakonAppSrc.contains("keyboardShortcut(\"A\""))

        let toolbarSrc = try String(contentsOf: TestFixtures.repoRoot.appendingPathComponent("Sources/PakonUIAdjust/AdjustToolbarView.swift"), encoding: .utf8)
        #expect(!toolbarSrc.contains(".keyboardShortcut(\"a\", modifiers: .command)"))

        let adjustSrc = try String(contentsOf: TestFixtures.repoRoot.appendingPathComponent("Sources/PakonUIAdjust/AdjustView.swift"), encoding: .utf8)
        #expect(adjustSrc.contains("case \"b\":"))
        #expect(adjustSrc.contains("case \"x\":"))
        #expect(adjustSrc.contains("roll.toggleSkipForSelection()"))
        #expect(!adjustSrc.contains("å"))

        let inspectorSrc = try String(contentsOf: TestFixtures.repoRoot.appendingPathComponent("Sources/PakonUIAdjust/AdjustInspectorView.swift"), encoding: .utf8)
        #expect(!inspectorSrc.contains("Skip frame on export"))
        #expect(!inspectorSrc.contains("Roll Color Lock"))
        #expect(!inspectorSrc.contains("Anchor black point"))
    }

    @Test("KeyboardShortcutsSheetView renders cleanly across light and dark themes")
    @MainActor
    func shortcutsSheetOffscreenRender() throws {
        let nsApp = NSApplication.shared
        nsApp.setActivationPolicy(.prohibited)

        for (theme, appearance) in [(AppTheme.kodak, NSAppearance.Name.aqua), (AppTheme.noritsu, NSAppearance.Name.darkAqua)] {
            let palette = BrutalTheme.palette(for: theme)
            let view = KeyboardShortcutsSheetView(isPresented: .constant(true))
                .environment(\.brutalPalette, palette)
                .frame(width: 840, height: 640)
            let hosting = NSHostingView(rootView: view)
            hosting.frame = NSRect(origin: .zero, size: CGSize(width: 840, height: 640))

            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: CGSize(width: 840, height: 640)),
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

            let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds)
            #expect(rep != nil)
            if let rep {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                #expect(rep.pixelsWide > 0 && rep.pixelsHigh > 0)
            }
        }
    }
}
