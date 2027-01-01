import Testing
import PakonImageCore
@testable import PakonImageAutoGrade

@Suite("AutoGradeEngine Mixin Tests")
struct AutoGradeEngineTests {
    private static func makeGradientFrame(rScale: Double, gScale: Double, bScale: Double, satBoost: Double = 0.0) -> ImageU8 {
        let w = 64, h = 64
        var img = ImageU8(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let t = Double(x) / Double(w - 1)
                let base = 30.0 + t * 195.0
                let accent = (y < h / 3) ? satBoost : 0.0
                let r = UInt8(min(250, max(5, Int((base * rScale + accent).rounded()))))
                let g = UInt8(min(250, max(5, Int((base * gScale).rounded()))))
                let b = UInt8(min(250, max(5, Int((base * bScale - accent * 0.7).rounded()))))
                let off = (y * w + x) * 3
                img.data[off] = r; img.data[off + 1] = g; img.data[off + 2] = b
            }
        }
        return img
    }

    @Test("AutoGradeEngines.resolve selects Pakon, Frontier, Slide, and B&W mixins with exact capabilities")
    func resolveEngineMixinsAndCapabilities() {
        let pakon = AutoGradeEngines.resolve(isGrey: false, isSlide: false, engineKind: .psi3premium, printLut: .kodak)
        let pakonModern = AutoGradeEngines.resolve(isGrey: false, isSlide: false, engineKind: .psi3premium, printLut: .modern)
        let pakon24 = AutoGradeEngines.resolve(isGrey: false, isSlide: false, engineKind: .psi24, printLut: .kodak)
        let frontier = AutoGradeEngines.resolve(isGrey: false, isSlide: false, engineKind: .frontier, printLut: .kodak)
        let slide = AutoGradeEngines.resolve(isGrey: false, isSlide: true, engineKind: .frontier, printLut: .kodak)
        let bw = AutoGradeEngines.resolve(isGrey: true, isSlide: false, engineKind: .frontier, printLut: .kodak)

        #expect(pakon is PakonAutoGradeEngine)
        #expect(pakon.usesPreLutRpdInputs && pakon.supportsShadowToe && pakon.supportsZoneTone && pakon.supportsCrossover)
        #expect(pakonModern is PakonAutoGradeEngine)
        #expect((pakonModern as? PakonAutoGradeEngine)?.usesModernRpd == true)
        #expect((pakon24 as? PakonAutoGradeEngine)?.usesModernRpd == false)
        #expect(pakon24.usesPreLutRpdInputs)

        #expect(frontier is FrontierAutoGradeEngine)
        #expect(!frontier.usesPreLutRpdInputs && !frontier.supportsShadowToe && !frontier.supportsZoneTone && frontier.supportsCrossover)
        #expect(frontier.requiresNonEmptyDirectiveDelta)

        #expect(slide is SlideAutoGradeEngine)
        #expect(slide.isSlide && !slide.isGrey && !slide.usesPreLutRpdInputs && !slide.supportsShadowToe && slide.supportsZoneTone)

        #expect(bw is BWAutoGradeEngine)
        #expect(bw.isGrey && !bw.isSlide && !bw.usesPreLutRpdInputs && !bw.supportsShadowToe && !bw.supportsCrossover)
    }

    @Test("SlideAutoGradeEngine solveRoll applies roll-wide median saturation, clears shadowToe, and propagates anchors")
    func slideEngineMixinContract() {
        let engine: any AutoGradeEngine = AutoGradeEngines.resolve(isGrey: false, isSlide: true, engineKind: .psi3premium)
        let f0 = Self.makeGradientFrame(rScale: 0.96, gScale: 1.0, bScale: 1.06, satBoost: 0)
        let f1 = Self.makeGradientFrame(rScale: 0.94, gScale: 1.0, bScale: 1.08, satBoost: 25)
        let f2 = Self.makeGradientFrame(rScale: 0.95, gScale: 1.0, bScale: 1.05, satBoost: 55)
        let inputs = [f0, f1, f2].enumerated().map {
            AutoGrade.FrameInputV2(index: $0.offset, stats: AutoGrade.analyze(image: $0.element), image: $0.element)
        }

        let allOut = engine.solveRoll(frames: inputs, options: AutoGrade.SolveOptions(isSlide: true, scope: .all))
        #expect(allOut.results.count == 3)
        let sats = (0..<3).compactMap { allOut.results[$0]?.result.saturation }
        #expect(sats.count == 3 && Set(sats).count == 1, "Slide roll solve must unify roll-wide median saturation: \(sats)")

        let toneOut = engine.solveRoll(frames: inputs, options: AutoGrade.SolveOptions(isSlide: true, scope: .toneOnly))
        for idx in 0..<3 {
            #expect(toneOut.results[idx]?.result.saturation == 0)
        }

        // apply clears shadowToe while applying zone tone & crossover
        var adj = Adjust(shadowToe: ShadowToe(floor: 2, ceiling: 40, lift: 5))
        let grade = AutoGrade.Result(
            red: -10, green: 5, blue: 5, brightness: 15, contrast: 10, saturation: 2,
            lights: 20, darks: -15, whites: 10, blacks: -10,
            highlightRed: -12, highlightGreen: 4, highlightBlue: 8,
            shadowRed: 8, shadowGreen: -4, shadowBlue: -4,
            shadowToe: ShadowToe(floor: 3, ceiling: 45, lift: 6)
        )
        engine.apply(grade: grade, scope: .all, to: &adj, bwGrade: nil)
        #expect(adj.lights == 20 && adj.darks == -15 && adj.highlightRed == -12 && adj.shadowRed == 8)
        #expect(adj.shadowToe == nil, "Slide engine must clear shadowToe")

        // propagateAnchor copies & applies relative deltas
        let anchor = Adjust(red: 25, green: -10, blue: -15, brightness: 30, contrast: 20, saturation: 3, lights: 40, darks: -20, whites: 15, blacks: -15, highlightRed: 10, highlightGreen: -5, highlightBlue: -5)
        var target = Adjust(red: 5, green: 0, blue: -5, brightness: 10, lights: 10)
        engine.propagateAnchor(from: anchor, relativeTo: nil, to: &target)
        #expect(target.red == 25 && target.lights == 40 && target.highlightRed == 10 && target.saturation == 3)
    }

    @Test("BWAutoGradeEngine solveRoll, apply tone hook, and monochrome anchor propagation")
    func bwEngineMixinContract() {
        let engine: any AutoGradeEngine = AutoGradeEngines.resolve(isGrey: true, isSlide: false, engineKind: .frontier)
        let f0 = Self.makeGradientFrame(rScale: 1.0, gScale: 1.0, bScale: 1.0)
        let inputs = [AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: f0), image: f0)]
        let out = engine.solveRoll(frames: inputs, options: AutoGrade.SolveOptions(isGrey: true, bwGrade: .seleniumSplit))
        #expect(out.results[0] != nil)

        var adj = Adjust(tone: .none, shadowToe: ShadowToe(floor: 2, ceiling: 40, lift: 5))
        let grade = AutoGrade.Result(brightness: 20, contrast: 45, lights: 15, darks: -10, whites: 25, blacks: -20, shadowToe: ShadowToe(floor: 3, ceiling: 45, lift: 6))
        engine.apply(grade: grade, scope: .toneOnly, to: &adj, bwGrade: .seleniumSplit)
        #expect(adj.tone == .none, ".toneOnly must not overwrite B&W print tone")
        #expect(adj.shadowToe == nil && adj.contrast == 45 && adj.whites == 25)

        engine.apply(grade: grade, scope: .all, to: &adj, bwGrade: .seleniumSplit)
        #expect(adj.tone == BWZoneSystem.recommendedTone(for: .seleniumSplit))
        #expect(adj.tone != .none)
        #expect(adj.shadowToe == nil)

        // propagateAnchor on B&W must not copy color/crossover/saturation fields
        let anchor = Adjust(red: 50, green: -25, blue: -25, brightness: 40, contrast: 30, saturation: 4, lights: 25, highlightRed: 30, shadowRed: -20)
        var target = Adjust(red: 0, brightness: 5, contrast: 10, saturation: 0, lights: 5)
        engine.propagateAnchor(from: anchor, relativeTo: nil, to: &target)
        #expect(target.red == 0 && target.saturation == 0 && target.highlightRed == 0 && target.shadowRed == 0)
        #expect(target.brightness == 40 && target.contrast == 30 && target.lights == 25)
    }

    @Test("PakonAutoGradeEngine preserves shadowToe and zone tone across .all/.toneOnly and anchor propagation")
    func pakonEngineMixinContract() {
        let engine: any AutoGradeEngine = AutoGradeEngines.resolve(isGrey: false, isSlide: false, engineKind: .psi3premium, printLut: .kodak)
        let toe = ShadowToe(floor: 2.5, ceiling: 38.0, lift: 4.0)
        let grade = AutoGrade.Result(
            red: -15, green: 5, blue: 10, brightness: 10, contrast: 15, saturation: 2,
            lights: 20, darks: -10, whites: 15, blacks: -15,
            highlightRed: -20, highlightGreen: 5, highlightBlue: 15,
            shadowRed: 10, shadowGreen: -5, shadowBlue: -5,
            shadowToe: toe
        )
        var adj = Adjust(clahe: 20)
        engine.apply(grade: grade, scope: .all, to: &adj, bwGrade: nil)
        #expect(adj.shadowToe == toe && adj.lights == 20 && adj.darks == -10 && adj.clahe == 20)
        #expect(adj.highlightRed == -20 && adj.shadowRed == 10)

        var adjTone = Adjust(highlightRed: 35, highlightBlue: -35, shadowRed: -15, shadowBlue: 15)
        engine.apply(grade: grade, scope: .toneOnly, to: &adjTone, bwGrade: nil)
        #expect(adjTone.shadowToe == toe && adjTone.lights == 20)
        #expect(adjTone.highlightRed == 35 && adjTone.shadowRed == -15)
    }

    @Test("FrontierAutoGradeEngine sanitizes Pakon fields across scopes, resets Frontier tone on .all/.toneOnly, and filters directives")
    func frontierEngineMixinContract() {
        let engine: any AutoGradeEngine = AutoGradeEngines.resolve(isGrey: false, isSlide: false, engineKind: .frontier)
        let grade = AutoGrade.Result(
            red: -30, green: 10, blue: 20, brightness: 15, contrast: 10, saturation: 3,
            lights: 40, darks: -30, whites: 20, blacks: -20,
            highlightRed: -40, highlightGreen: 10, highlightBlue: 30,
            shadowRed: 25, shadowGreen: -15, shadowBlue: -10,
            shadowToe: ShadowToe(floor: 2, ceiling: 40, lift: 5)
        )
        var adj = Adjust(clahe: 20, frontierHighlights: 20, frontierShadows: -15, frontierShadowSlope: 10, frontierMidtoneSlope: -5, frontierHighlightSlope: 8)
        engine.apply(grade: grade, scope: .all, to: &adj, bwGrade: nil)
        #expect(adj.highlightRed == -40 && adj.shadowRed == 25)
        #expect(adj.lights == 0 && adj.darks == 0 && adj.whites == 0 && adj.blacks == 0 && adj.clahe == 0 && adj.shadowToe == nil)
        #expect(adj.frontierHighlights == 0 && adj.frontierShadows == 0 && adj.frontierShadowSlope == 0 && adj.frontierMidtoneSlope == 0 && adj.frontierHighlightSlope == 0)

        // .toneOnly preserves highlight/shadow color balance while resetting Frontier tone sliders
        adj.frontierHighlights = 18
        engine.apply(grade: AutoGrade.Result(brightness: 25, contrast: 15), scope: .toneOnly, to: &adj, bwGrade: nil)
        #expect(adj.highlightRed == -40 && adj.shadowRed == 25)
        #expect(adj.frontierHighlights == 0 && adj.brightness == 25)

        // .crossoverOnly sanitizes stale clahe/lights while applying crossover
        adj.clahe = 20; adj.lights = 50
        engine.apply(grade: AutoGrade.Result(highlightRed: 20, highlightGreen: -10, highlightBlue: -10), scope: .crossoverOnly, to: &adj, bwGrade: nil)
        #expect(adj.highlightRed == 20 && adj.clahe == 0 && adj.lights == 0)

        // Directive sanitization strips Pakon-only zone tone deltas
        let pakonOnlyDir = AutoGrade.DirectorRollDirective(summary: "zone only", lightsDelta: 30, darksDelta: -20, whitesDelta: 15, blacksDelta: -10)
        let sanitized = engine.sanitize(directive: pakonOnlyDir)
        #expect(!AutoGradeEngines.directiveHasAnyDelta(sanitized))
    }

    @Test("projectHighlightCrossoverRGB and projectShadowCrossoverRGB handle NaN, Inf, extreme values, and Int32.max overflow-free")
    func crossoverProjectionEdgeCases() {
        let hiCases: [((Double, Double, Double), Int32)] = [
            ((Double.nan, 0, 0), 320),
            ((Double.infinity, -Double.infinity, 0), 320),
            ((1e308, 1e308, 0), 320),
            ((500, -250, -250), 320),
            ((300, -150, -150), 150),
            ((1e10, 1e10, -2e10), Int32.max),
            ((100, -50, -50), 0),
            ((100, -50, -50), -10),
        ]
        for (rgb, lim) in hiCases {
            let (r, g, b) = ClosedLoopSolver.projectHighlightCrossoverRGB(rgb, limit: lim)
            let effLim = max(lim, 0)
            #expect(Int64(r) + Int64(g) + Int64(b) == 0, "Highlight projection broke zero-sum for \(rgb) lim=\(lim): (\(r),\(g),\(b))")
            #expect(r >= -effLim && r <= effLim && g >= -effLim && g <= effLim && b >= -effLim && b <= effLim)
        }

        let shCases: [((Double, Double, Double), Int32, Int32)] = [
            ((Double.nan, 0, 0), 60, 11),
            ((Double.infinity, 0, 0), 60, 11),
            ((1e308, 1e308, 0), 60, 11),
            ((2.5e9, 0, -2.5e9), 60, 11),
            ((-100, 200, -100), 60, 11),
            ((200, -400, 200), 60, 11),
            ((-65, 45, 20), 25, 5),
            ((50, -25, -25), 60, -100),
            ((50, -25, -25), 60, 200),
            ((1e10, 1e10, -2e10), Int32.max, 1000),
            ((100, -50, -50), 0, 5),
        ]
        for (rgb, lim, maxG) in shCases {
            let (r, g, b) = ClosedLoopSolver.projectShadowCrossoverRGB(rgb, limit: lim, maxGreen: maxG)
            let effLim = max(lim, 0)
            let effMaxG = max(-effLim, min(effLim, maxG))
            #expect(Int64(r) + Int64(g) + Int64(b) == 0, "Shadow projection broke zero-sum for \(rgb) lim=\(lim) maxG=\(maxG): (\(r),\(g),\(b))")
            #expect(r >= -effLim && r <= effLim && g >= -effLim && g <= effLim && b >= -effLim && b <= effLim)
            #expect(g <= effMaxG)
        }
    }
}
