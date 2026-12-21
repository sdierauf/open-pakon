import Foundation
import CoreGraphics
import Testing
import PakonCore
import PakonUI
import PakonUIAdjust
import PakonTestFixtures

@Suite("Shortcut Contracts & Layout")
struct ShortcutContractTests {
    @Test("AdjustShortcut applies colour, zones, density, whites/blacks, contrast, sat, and orient with clamping")
    func adjustShortcutKeysAndClamping() {
        var edit = FrameEdit()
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
        #expect(AdjustShortcut.applyKey("o", to: &edit) && edit.adjust.lights == 25)
        #expect(AdjustShortcut.applyKey("l", to: &edit) && edit.adjust.lights == 0)
        #expect(AdjustShortcut.applyKey("p", to: &edit) && edit.adjust.darks == 25)
        #expect(AdjustShortcut.applyKey(";", to: &edit) && edit.adjust.darks == 0)
        #expect(AdjustShortcut.applyKey("=", to: &edit) && edit.adjust.whites == 25)
        #expect(AdjustShortcut.applyKey("-", to: &edit) && edit.adjust.whites == 0)
        #expect(AdjustShortcut.applyKey(".", to: &edit) && edit.adjust.blacks == 25)
        #expect(AdjustShortcut.applyKey(",", to: &edit) && edit.adjust.blacks == 0)

        #expect(AdjustShortcut.applyKey("q", to: &edit, colorZone: .highlights) && edit.adjust.highlightRed == 25 && edit.adjust.red == 0)
        #expect(AdjustShortcut.applyKey("a", to: &edit, colorZone: .highlights) && edit.adjust.highlightRed == 0)
        #expect(AdjustShortcut.applyKey("w", to: &edit, colorZone: .highlights) && edit.adjust.highlightGreen == 25)
        #expect(AdjustShortcut.applyKey("s", to: &edit, colorZone: .highlights) && edit.adjust.highlightGreen == 0)
        #expect(AdjustShortcut.applyKey("e", to: &edit, colorZone: .highlights) && edit.adjust.highlightBlue == 25)
        #expect(AdjustShortcut.applyKey("d", to: &edit, colorZone: .highlights) && edit.adjust.highlightBlue == 0)
        #expect(AdjustShortcut.applyKey("q", to: &edit, colorZone: .shadows) && edit.adjust.shadowRed == 25 && edit.adjust.red == 0)
        #expect(AdjustShortcut.applyKey("a", to: &edit, colorZone: .shadows) && edit.adjust.shadowRed == 0)
        #expect(AdjustShortcut.applyKey("w", to: &edit, colorZone: .shadows) && edit.adjust.shadowGreen == 25)
        #expect(AdjustShortcut.applyKey("s", to: &edit, colorZone: .shadows) && edit.adjust.shadowGreen == 0)
        #expect(AdjustShortcut.applyKey("e", to: &edit, colorZone: .shadows) && edit.adjust.shadowBlue == 25)
        #expect(AdjustShortcut.applyKey("d", to: &edit, colorZone: .shadows) && edit.adjust.shadowBlue == 0)

        #expect(AdjustShortcut.applyKey("[", to: &edit) && edit.orient.rotate == 270)
        #expect(AdjustShortcut.applyKey("]", to: &edit) && edit.orient.rotate == 0)
        #expect(AdjustShortcut.applyKey("m", to: &edit) && edit.orient.flipH)
        #expect(AdjustShortcut.applyKey("v", to: &edit) && edit.orient.flipV)

        // Coarse uppercase steps + clamping
        edit.adjust.red = 490
        #expect(AdjustShortcut.applyKey("Q", to: &edit) && edit.adjust.red == 500)
        edit.adjust.red = -500
        #expect(AdjustShortcut.applyKey("A", to: &edit) && edit.adjust.red == -500)
        edit.adjust.lights = 500
        #expect(AdjustShortcut.applyKey("O", to: &edit) && edit.adjust.lights == 500)
        edit.adjust.lights = -500
        #expect(AdjustShortcut.applyKey("L", to: &edit) && edit.adjust.lights == -500)
        edit.adjust.darks = 500
        #expect(AdjustShortcut.applyKey("P", to: &edit) && edit.adjust.darks == 500)
        edit.adjust.darks = -500
        #expect(AdjustShortcut.applyKey(";", to: &edit) && edit.adjust.darks == -500)
        edit.adjust.whites = 500
        #expect(AdjustShortcut.applyKey("=", to: &edit) && edit.adjust.whites == 500)
        edit.adjust.whites = -500
        #expect(AdjustShortcut.applyKey("-", to: &edit) && edit.adjust.whites == -500)
        edit.adjust.blacks = 500
        #expect(AdjustShortcut.applyKey(".", to: &edit) && edit.adjust.blacks == 500)
        edit.adjust.blacks = -500
        #expect(AdjustShortcut.applyKey(",", to: &edit) && edit.adjust.blacks == -500)
        edit.adjust.saturation = -5
        #expect(AdjustShortcut.applyKey("H", to: &edit) && edit.adjust.saturation == -5)
        edit.adjust.saturation = 5
        #expect(AdjustShortcut.applyKey("Y", to: &edit) && edit.adjust.saturation == 5)
        #expect(!AdjustShortcut.applyKey("z", to: &edit))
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
    }

    @Test("UI shortcut labels match unified contract (⌥⌘A Auto, ⇧⌘C/V Copy/Paste Grade, no toolbar ⌘A hijack)")
    func uiShortcutLabels() throws {
        #expect(AutoGradeUIHelpers.ringAroundShortcutLabel == "⌥A")
        #expect(AutoGradeUIHelpers.labDirectorShortcutLabel == "⌘L")
        #expect(AutoGradeUIHelpers.autoGradeShortcutLabel == "⌥⌘A")
        #expect(AutoGradeUIHelpers.debugLogShortcutLabel == "⌥⌘L")

        let pakonAppSrc = try String(contentsOf: TestFixtures.repoRoot.appendingPathComponent("Sources/PakonApp/PakonApp.swift"), encoding: .utf8)
        #expect(pakonAppSrc.contains("keyboardShortcut(\"a\", modifiers: [.command, .option])"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"c\", modifiers: [.command, .shift])"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"v\", modifiers: [.command, .shift])"))
        #expect(pakonAppSrc.contains("keyboardShortcut(\"v\", modifiers: [.command, .option, .shift])"))
        #expect(!pakonAppSrc.contains("keyboardShortcut(\"a\", modifiers: .shift)"))
        #expect(!pakonAppSrc.contains("keyboardShortcut(\"A\""))

        let toolbarSrc = try String(contentsOf: TestFixtures.repoRoot.appendingPathComponent("Sources/PakonUIAdjust/AdjustToolbarView.swift"), encoding: .utf8)
        #expect(!toolbarSrc.contains(".keyboardShortcut(\"a\", modifiers: .command)"))

        let adjustSrc = try String(contentsOf: TestFixtures.repoRoot.appendingPathComponent("Sources/PakonUIAdjust/AdjustView.swift"), encoding: .utf8)
        #expect(adjustSrc.contains("case \"b\":"))
    }
}
