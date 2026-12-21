import AppKit
import SwiftUI
import Testing
import PakonCoreBase
import PakonUITheme

@Suite("Theme WCAG 2.1 AA Contrast Contracts")
struct ThemeContrastContractTests {
    private static func relativeLuminance(_ color: Color) throws -> Double {
        let ns = try #require(NSColor(color).usingColorSpace(.sRGB))
        func linearize(_ c: CGFloat) -> Double {
            let v = Double(c)
            return v <= 0.04045 ? (v / 12.92) : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(ns.redComponent)
            + 0.7152 * linearize(ns.greenComponent)
            + 0.0722 * linearize(ns.blueComponent)
    }

    private static func contrastRatio(_ a: Color, _ b: Color) throws -> Double {
        let la = try relativeLuminance(a)
        let lb = try relativeLuminance(b)
        let hi = max(la, lb)
        let lo = min(la, lb)
        return (hi + 0.05) / (lo + 0.05)
    }

    @Test("All 6 AppTheme palettes pass WCAG 2.1 AA text, button, UI border, and dark-stage contrast")
    func allPalettesMeetWCAGAA() throws {
        let stageBackdrop = Color(red: 0.18, green: 0.18, blue: 0.18) // #2E2E2E
        let errTileBackdrop = Color(red: 0.13, green: 0.13, blue: 0.13) // #212121

        for theme in AppTheme.allCases {
            let p = BrutalTheme.palette(for: theme)
            let surfaces: [(String, Color)] = [("paper", p.paper), ("surface", p.surface), ("surface2", p.surface2)]
            let textTokens: [(String, Color)] = [
                ("ink", p.ink),
                ("muted", p.muted),
                ("ok", p.ok),
                ("warn", p.warn),
                ("dangerText", p.dangerText),
            ]

            for (tn, tc) in textTokens {
                for (sn, sc) in surfaces {
                    let ratio = try Self.contrastRatio(tc, sc)
                    #expect(ratio >= 4.5, "\(theme.rawValue): \(tn) on \(sn) contrast \(String(format: "%.2f", ratio)) < 4.5")
                }
            }

            let accentTextRatio = try Self.contrastRatio(p.accentInk, p.accent)
            #expect(accentTextRatio >= 4.5, "\(theme.rawValue): accentInk on accent contrast \(String(format: "%.2f", accentTextRatio)) < 4.5")

            let dangerTextRatio = try Self.contrastRatio(p.dangerInk, p.danger)
            #expect(dangerTextRatio >= 4.5, "\(theme.rawValue): dangerInk on danger contrast \(String(format: "%.2f", dangerTextRatio)) < 4.5")

            for (un, uc) in [("border", p.border), ("tab", p.tab)] {
                for (sn, sc) in surfaces {
                    let ratio = try Self.contrastRatio(uc, sc)
                    #expect(ratio >= 3.0, "\(theme.rawValue): \(un) on \(sn) UI contrast \(String(format: "%.2f", ratio)) < 3.0")
                }
            }

            let stageRatio = try Self.contrastRatio(p.stageHighlight, stageBackdrop)
            #expect(stageRatio >= 3.0, "\(theme.rawValue): stageHighlight on #2E2E2E contrast \(String(format: "%.2f", stageRatio)) < 3.0")

            let errTileColor = theme.isDark ? p.dangerText : Color(hex: 0xF87171)
            let errTileRatio = try Self.contrastRatio(errTileColor, errTileBackdrop)
            #expect(errTileRatio >= 4.5, "\(theme.rawValue): PREVIEW ERR color on #212121 contrast \(String(format: "%.2f", errTileRatio)) < 4.5")
        }

        // Ensure CineStill accent and danger remain clearly distinguishable in luminance.
        let cs = BrutalTheme.palette(for: .cinestill)
        let csSep = try Self.contrastRatio(cs.accent, cs.danger)
        #expect(csSep >= 1.8, "cinestill accent vs danger contrast \(String(format: "%.2f", csSep)) too close")
    }
}
