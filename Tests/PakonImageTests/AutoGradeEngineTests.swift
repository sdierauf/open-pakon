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

    @Test("FrontierAutoGradeEngine Pro-DI tone scopes, look headroom bounds, TasteBias, and relative anchor propagation")
    func frontierProDIToneScopesLookHeadroomAndTaste() {
        let onEngine = FrontierAutoGradeEngine(proDITone: true, look: .standard)
        let offEngine = FrontierAutoGradeEngine(proDITone: false, look: .standard)
        #expect(onEngine.supportsFrontierProDITone)
        #expect(!offEngine.supportsFrontierProDITone)
        #expect(offEngine.frontierShadowSlopeRange == 0...0)
        #expect(offEngine.frontierMidtoneSlopeRange == 0...0)
        #expect(offEngine.frontierHighlightSlopeRange == 0...0)

        let slopedGrade = AutoGrade.Result(
            red: -20, green: 5, blue: 15, brightness: 15, contrast: 10, saturation: 2,
            highlightRed: -25, highlightGreen: 5, highlightBlue: 20,
            shadowRed: 15, shadowGreen: -5, shadowBlue: -10,
            frontierShadowSlope: 20, frontierMidtoneSlope: 15, frontierHighlightSlope: -30
        )

        // 1. proDITone == true applies slopes on .all and .toneOnly while resetting manual Hyper-Tone to 0
        var adjOn = Adjust(frontierHighlights: 20, frontierShadows: -15)
        onEngine.apply(grade: slopedGrade, scope: .all, to: &adjOn)
        #expect(adjOn.frontierShadowSlope == 20 && adjOn.frontierMidtoneSlope == 15 && adjOn.frontierHighlightSlope == -30)
        #expect(adjOn.frontierHighlights == 0 && adjOn.frontierShadows == 0)

        adjOn.frontierHighlights = 18; adjOn.frontierShadows = -12
        onEngine.apply(
            grade: AutoGrade.Result(brightness: 25, contrast: 5, frontierShadowSlope: 10, frontierMidtoneSlope: -5, frontierHighlightSlope: -20),
            scope: .toneOnly,
            to: &adjOn
        )
        #expect(adjOn.frontierShadowSlope == 10 && adjOn.frontierMidtoneSlope == -5 && adjOn.frontierHighlightSlope == -20)
        #expect(adjOn.frontierHighlights == 0 && adjOn.frontierShadows == 0)
        #expect(adjOn.highlightRed == -25 && adjOn.red == -20)

        // 2. .colorOnly, .crossoverOnly, and .wbOnly preserve existing Pro-DI slopes and manual Hyper-Tone
        adjOn.frontierHighlights = 12; adjOn.frontierShadows = -8
        for preserveScope in [AutoGrade.AutoGradeScope.colorOnly, .crossoverOnly, .wbOnly] {
            onEngine.apply(grade: AutoGrade.Result(red: 10, green: -5, blue: -5, highlightRed: 15, highlightBlue: -15), scope: preserveScope, to: &adjOn)
            #expect(adjOn.frontierShadowSlope == 10 && adjOn.frontierMidtoneSlope == -5 && adjOn.frontierHighlightSlope == -20)
            #expect(adjOn.frontierHighlights == 12 && adjOn.frontierShadows == -8)
        }

        // 3. proDITone == false resets slopes to 0 on .all/.toneOnly even if grade contains non-zero slopes,
        //    and preserves existing slopes on .colorOnly/.crossoverOnly/.wbOnly
        var adjOff = Adjust(frontierHighlights: 10, frontierShadows: -10, frontierShadowSlope: 25, frontierMidtoneSlope: 15, frontierHighlightSlope: -25)
        for preserveScope in [AutoGrade.AutoGradeScope.colorOnly, .crossoverOnly, .wbOnly] {
            offEngine.apply(grade: slopedGrade, scope: preserveScope, to: &adjOff)
            #expect(adjOff.frontierShadowSlope == 25 && adjOff.frontierMidtoneSlope == 15 && adjOff.frontierHighlightSlope == -25)
        }
        offEngine.apply(grade: slopedGrade, scope: .toneOnly, to: &adjOff)
        #expect(adjOff.frontierShadowSlope == 0 && adjOff.frontierMidtoneSlope == 0 && adjOff.frontierHighlightSlope == 0)
        #expect(adjOff.frontierHighlights == 0 && adjOff.frontierShadows == 0)

        // 4. FrontierLook headroom clamping prevents double-stacking across all looks
        let shEnv: ClosedRange<Int32> = -45...60
        let midEnv: ClosedRange<Int32> = -35...40
        let hiEnv: ClosedRange<Int32> = -60...35
        for look in FrontierLook.allCases {
            let eng = FrontierAutoGradeEngine(proDITone: true, look: look)
            let bakedS = Int32((look.proDISlopes.shadow * 10.0).rounded())
            let bakedM = Int32((look.proDISlopes.midtone * 10.0).rounded())
            let bakedH = Int32((look.proDISlopes.highlight * 10.0).rounded())
            #expect(eng.frontierShadowSlopeRange.contains(0))
            #expect(eng.frontierMidtoneSlopeRange.contains(0))
            #expect(eng.frontierHighlightSlopeRange.contains(0))
            #expect(shEnv.contains(bakedS + eng.frontierShadowSlopeRange.lowerBound) && shEnv.contains(bakedS + eng.frontierShadowSlopeRange.upperBound))
            #expect(midEnv.contains(bakedM + eng.frontierMidtoneSlopeRange.lowerBound) && midEnv.contains(bakedM + eng.frontierMidtoneSlopeRange.upperBound))
            #expect(hiEnv.contains(bakedH + eng.frontierHighlightSlopeRange.lowerBound) && hiEnv.contains(bakedH + eng.frontierHighlightSlopeRange.upperBound))
        }
        let hardEng = FrontierAutoGradeEngine(proDITone: true, look: .hard)
        let stdEng = FrontierAutoGradeEngine(proDITone: true, look: .standard)
        #expect(hardEng.frontierShadowSlopeRange.upperBound < stdEng.frontierShadowSlopeRange.upperBound)
        #expect(hardEng.frontierMidtoneSlopeRange.upperBound < stdEng.frontierMidtoneSlopeRange.upperBound)
        #expect(hardEng.frontierHighlightSlopeRange.upperBound < stdEng.frontierHighlightSlopeRange.upperBound)

        // 5. Relative anchor propagation on Pro-DI slopes when base is present vs direct copy when nil
        let anchor = Adjust(frontierHighlights: 14, frontierShadows: -8, frontierShadowSlope: 30, frontierMidtoneSlope: 15, frontierHighlightSlope: -25)
        let baseRes = AutoGrade.Result(frontierShadowSlope: 10, frontierMidtoneSlope: 5, frontierHighlightSlope: -10)
        var target = Adjust(frontierShadowSlope: 5, frontierMidtoneSlope: 0, frontierHighlightSlope: -15)
        onEngine.propagateAnchor(from: anchor, relativeTo: baseRes, to: &target)
        #expect(target.frontierShadowSlope == 25) // 5 + (30 - 10)
        #expect(target.frontierMidtoneSlope == 10) // 0 + (15 - 5)
        #expect(target.frontierHighlightSlope == -30) // -15 + (-25 - (-10))
        #expect(target.frontierHighlights == 14 && target.frontierShadows == -8)

        var targetNoBase = Adjust(frontierShadowSlope: 5, frontierMidtoneSlope: 0, frontierHighlightSlope: -15)
        onEngine.propagateAnchor(from: anchor, relativeTo: nil, to: &targetNoBase)
        #expect(targetNoBase.frontierShadowSlope == 30 && targetNoBase.frontierMidtoneSlope == 15 && targetNoBase.frontierHighlightSlope == -25)

        // 6. Closed-loop solver engages Pro-DI slopes on lifted-black / harsh-highlight frames when enabled,
        //    and leaves all three strictly 0 when disabled
        let w = 64, h = 64
        var backlitImg = ImageU8(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            for x in 0..<w {
                let v: UInt8
                if y < h / 3 {
                    v = 248 // harsh bright sky
                } else if y < (2 * h) / 3 {
                    v = 115 // midtones
                } else {
                    v = 28 // lifted milky blacks
                }
                let off = (y * w + x) * 3
                backlitImg.data[off] = v; backlitImg.data[off + 1] = v; backlitImg.data[off + 2] = v
            }
        }
        let input = [AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: backlitImg), image: backlitImg)]
        let physics = AutoGrade.FilmPhysicsInput(engineKind: .frontier)
        let solvedOn = onEngine.solveRoll(
            frames: input,
            options: AutoGrade.SolveOptions(filmPhysics: physics, frontierProDITone: true, frontierLook: .standard)
        )
        let solvedOff = offEngine.solveRoll(
            frames: input,
            options: AutoGrade.SolveOptions(filmPhysics: physics, frontierProDITone: false, frontierLook: .standard)
        )
        let resOn = solvedOn.results[0]!.result
        let resOff = solvedOff.results[0]!.result
        #expect(resOff.frontierShadowSlope == 0 && resOff.frontierMidtoneSlope == 0 && resOff.frontierHighlightSlope == 0)
        #expect(resOn.frontierShadowSlope != 0 || resOn.frontierMidtoneSlope != 0 || resOn.frontierHighlightSlope != 0)
        #expect(resOn.frontierHighlightSlope <= 0, "Expected highlight recovery (<= 0) on harsh backlit frame, got \(resOn.frontierHighlightSlope)")
        #expect(onEngine.frontierShadowSlopeRange.contains(resOn.frontierShadowSlope))
        #expect(onEngine.frontierMidtoneSlopeRange.contains(resOn.frontierMidtoneSlope))
        #expect(onEngine.frontierHighlightSlopeRange.contains(resOn.frontierHighlightSlope))

        // 7. TasteBias slope offsets apply in open-loop only when proDITone == true and scope is .all/.toneOnly
        let bias = AutoGrade.TasteBias(frontierShadowSlopeOffset: 15, frontierMidtoneSlopeOffset: 10, frontierHighlightSlopeOffset: -15)
        let biasOnAll = ClosedLoopSolver.applyTasteBiasAndClamp(
            AutoGrade.Result(), bias: bias, scope: .all, isGrey: false, globalOnly: true, allowCrossover: true, allowFrontierProDITone: true
        )
        #expect(biasOnAll.frontierShadowSlope == 15 && biasOnAll.frontierMidtoneSlope == 10 && biasOnAll.frontierHighlightSlope == -15)
        let biasOffAll = ClosedLoopSolver.applyTasteBiasAndClamp(
            AutoGrade.Result(), bias: bias, scope: .all, isGrey: false, globalOnly: true, allowCrossover: true, allowFrontierProDITone: false
        )
        #expect(biasOffAll.frontierShadowSlope == 0 && biasOffAll.frontierMidtoneSlope == 0 && biasOffAll.frontierHighlightSlope == 0)
        let biasOnColor = ClosedLoopSolver.applyTasteBiasAndClamp(
            AutoGrade.Result(), bias: bias, scope: .colorOnly, isGrey: false, globalOnly: true, allowCrossover: true, allowFrontierProDITone: true
        )
        #expect(biasOnColor.frontierShadowSlope == 0 && biasOnColor.frontierMidtoneSlope == 0 && biasOnColor.frontierHighlightSlope == 0)

        // 8. Concrete FrontierAutoGradeEngine.solveRoll honors self.proDITone and self.look even with default SolveOptions
        let offDirect = offEngine.solveRoll(frames: input, options: AutoGrade.SolveOptions())
        let offDirectRes = offDirect.results[0]!.result
        #expect(offDirectRes.frontierShadowSlope == 0 && offDirectRes.frontierMidtoneSlope == 0 && offDirectRes.frontierHighlightSlope == 0)

        // 9. Open-loop and direct ClosedLoopSolver.solve respect FrontierLook headroom and survive NaN/Inf/huge TasteBias
        let extremeBias = AutoGrade.TasteBias(
            frontierShadowSlopeOffset: 20, frontierMidtoneSlopeOffset: 20, frontierHighlightSlopeOffset: 20
        )
        let hardOpen = hardEng.solveRoll(
            frames: input,
            options: AutoGrade.SolveOptions(useClosedLoop: false, tasteBias: extremeBias)
        )
        let hardOpenRes = hardOpen.results[0]!.result
        #expect(hardEng.frontierShadowSlopeRange.contains(hardOpenRes.frontierShadowSlope))
        #expect(hardEng.frontierMidtoneSlopeRange.contains(hardOpenRes.frontierMidtoneSlope))
        #expect(hardEng.frontierHighlightSlopeRange.contains(hardOpenRes.frontierHighlightSlope))

        let nanInfBias = AutoGrade.TasteBias(
            redOffset: .nan, greenOffset: .infinity, blueOffset: -.infinity,
            brightnessOffset: .nan, contrastOffset: .infinity, saturationOffset: .infinity,
            highlightRedOffset: .nan, highlightGreenOffset: 1e15, highlightBlueOffset: -.infinity,
            frontierShadowSlopeOffset: .nan, frontierMidtoneSlopeOffset: .infinity, frontierHighlightSlopeOffset: 1e15
        )
        let safeRes = ClosedLoopSolver.applyTasteBiasAndClamp(
            AutoGrade.Result(), bias: nanInfBias, scope: .all, isGrey: false, globalOnly: true, allowCrossover: true, allowFrontierProDITone: true
        )
        #expect(safeRes.frontierShadowSlope == 0 && safeRes.frontierMidtoneSlope == 0)
        #expect(Adjust.frontierSlopeRange.contains(safeRes.frontierHighlightSlope))
        #expect(Adjust.frontierSaturationRange.contains(safeRes.saturation))

        // Full closed-loop solveRoll with NaN/Inf/huge TasteBias must not trap and stays within bounds
        let safeSolve = hardEng.solveRoll(
            frames: input,
            options: AutoGrade.SolveOptions(tasteBias: nanInfBias)
        )
        let safeSolvedRes = safeSolve.results[0]!.result
        #expect(hardEng.frontierShadowSlopeRange.contains(safeSolvedRes.frontierShadowSlope))
        #expect(hardEng.frontierMidtoneSlopeRange.contains(safeSolvedRes.frontierMidtoneSlope))
        #expect(hardEng.frontierHighlightSlopeRange.contains(safeSolvedRes.frontierHighlightSlope))

        // Negative highlight slope must NOT erase pre-slope clipping when brightness blows out unclipped pixels
        let brightSamples = [ClosedLoopSolver.SamplePixel(srgb: SIMD3(0.65, 0.65, 0.65), weight: 1, skinWeight: 0, skyWeight: 0)]
        let clipTarget = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.55, targetWhiteL: 0.90, targetBlackL: 0.08, targetHighL: 0.85, targetShadowL: 0.30,
            globalOnly: true, allowCrossover: true, rpdGain: 0.52, allowFrontierProDITone: true
        )
        let blownWithTinyHiSlope = ClosedLoopSolver.evaluate(
            samples: brightSamples,
            adjust: Adjust(brightness: 450, frontierHighlightSlope: -5),
            target: clipTarget
        )
        let neutralEval = ClosedLoopSolver.evaluate(
            samples: brightSamples,
            adjust: Adjust(),
            target: clipTarget
        )
        #expect(blownWithTinyHiSlope.toneError > neutralEval.toneError + 1.0, "Blown brightness with -0.5 highlight slope must still pay highlight clip penalty")

        let hardDirectTarget = ClosedLoopSolver.TargetSpec(
            globalOnly: true, allowCrossover: true,
            allowFrontierProDITone: true,
            frontierShadowSlopeRange: hardEng.frontierShadowSlopeRange,
            frontierMidtoneSlopeRange: hardEng.frontierMidtoneSlopeRange,
            frontierHighlightSlopeRange: hardEng.frontierHighlightSlopeRange
        )
        let hardDirectSol = ClosedLoopSolver.solve(
            samples: ClosedLoopSolver.samplePixels(from: backlitImg),
            initial: AutoGrade.Result(),
            target: hardDirectTarget,
            tasteBias: extremeBias
        )
        #expect(hardEng.frontierShadowSlopeRange.contains(hardDirectSol.result.frontierShadowSlope))
        #expect(hardEng.frontierMidtoneSlopeRange.contains(hardDirectSol.result.frontierMidtoneSlope))
        #expect(hardEng.frontierHighlightSlopeRange.contains(hardDirectSol.result.frontierHighlightSlope))

        // 10. Anchor propagation with extreme Int32 values clamps overflow-free
        var extremeTarget = Adjust(frontierShadowSlope: Int32.max, frontierMidtoneSlope: Int32.min)
        let extremeAnchor = Adjust(frontierShadowSlope: Int32.max, frontierMidtoneSlope: Int32.min)
        let extremeBase = AutoGrade.Result(frontierShadowSlope: Int32.min, frontierMidtoneSlope: Int32.max)
        onEngine.propagateAnchor(from: extremeAnchor, relativeTo: extremeBase, to: &extremeTarget)
        #expect(Adjust.frontierSlopeRange.contains(extremeTarget.frontierShadowSlope))
        #expect(Adjust.frontierSlopeRange.contains(extremeTarget.frontierMidtoneSlope))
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
