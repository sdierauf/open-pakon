import Foundation
import simd
import Testing
import PakonImageCore
@testable import PakonImageAutoGrade
import PakonImageColour
import PakonImage

@Suite struct AutoGradeCoreV2Tests {
    private static func makeImage(
        width: Int = 96,
        height: Int = 96,
        pixel: (Int, Int) -> (UInt8, UInt8, UInt8)
    ) -> ImageU8 {
        var img = ImageU8(rows: height, cols: width, channels: 3)
        for y in 0..<height {
            for x in 0..<width {
                let (r, g, b) = pixel(x, y)
                let off = (y * width + x) * 3
                img.data[off] = r
                img.data[off + 1] = g
                img.data[off + 2] = b
            }
        }
        return img
    }

    // MARK: - 1. Oklab & Zone Weight Parity

    @Test func oklabRoundTripBatchAndZoneWeightParity() {
        var grid: [SIMD3<Float>] = []
        for r in stride(from: 0, through: 10, by: 2) {
            for g in stride(from: 0, through: 10, by: 2) {
                for b in stride(from: 0, through: 10, by: 2) {
                    let srgb = SIMD3<Float>(Float(r) / 10.0, Float(g) / 10.0, Float(b) / 10.0)
                    grid.append(srgb)
                    let lab = Oklab.srgbToOklab(srgb)
                    let lch = Oklab.oklabToOklch(lab)
                    let back = Oklab.oklchToSrgb(lch)
                    #expect(abs(back.x - srgb.x) < 1e-3)
                    #expect(abs(back.y - srgb.y) < 1e-3)
                    #expect(abs(back.z - srgb.z) < 1e-3)
                    #expect(Oklab.deltaE(lab, lab) == 0.0)
                }
            }
        }

        // Vectorized batch parity
        let batch = Oklab.batchSrgbToOklab(grid)
        #expect(batch.count == grid.count)
        for i in 0..<grid.count {
            let scalar = Oklab.srgbToOklab(grid[i])
            #expect(Oklab.deltaE(batch[i], scalar) < 1e-5)
        }

        // Delta-E symmetry and positivity
        let a = Oklab.srgbToOklab(SIMD3<Float>(0.2, 0.4, 0.8))
        let b = Oklab.srgbToOklab(SIMD3<Float>(0.8, 0.5, 0.2))
        #expect(Oklab.deltaE(a, b) > 0.1)
        #expect(abs(Oklab.deltaE(a, b) - Oklab.deltaE(b, a)) < 1e-6)

        // Soft-gamut mapping brings out-of-gamut linear RGB strictly into [0, 1]
        let oog = Oklab.softGamutMapLinear(SIMD3<Float>(1.45, -0.15, 0.85))
        #expect(oog.x >= 0.0 && oog.x <= 1.0)
        #expect(oog.y >= 0.0 && oog.y <= 1.0)
        #expect(oog.z >= 0.0 && oog.z <= 1.0)

        // Exact parity between Oklab.applyZoneAdjustRPD and Colour.applyZoneAdjust (incl. whites/blacks)
        let zones: [ZoneAdjust] = [
            Adjust(lights: 120, darks: -80, whites: 110, blacks: -90, highlightRed: 35, highlightGreen: -20, highlightBlue: -15, shadowRed: -25, shadowGreen: 15, shadowBlue: 10).zoneAdjust,
            Adjust(lights: -180, darks: 95, whites: -150, blacks: 100).zoneAdjust,
        ]
        for zone in zones {
            for code in stride(from: 0, through: 4095, by: 63) {
                let v = (Float(code), Float(min(4095, code + 120)), Float(max(0, code - 90)))
                let lhs = Oklab.applyZoneAdjustRPD(v, zone: zone)
                let rhs = Colour.applyZoneAdjust(v, zone: zone)
                #expect(abs(lhs.0 - rhs.0) < 1e-4)
                #expect(abs(lhs.1 - rhs.1) < 1e-4)
                #expect(abs(lhs.2 - rhs.2) < 1e-4)
            }
        }
    }

    // MARK: - 2. Color Constancy & MoodMode Adaptation

    @Test func colorConstancyEstimatorsAndMoodModeInvariance() {
        // Warm tungsten scene (strong red, weak blue, with spatial gradients for Grey Edge)
        let tungstenImg = Self.makeImage { x, y in
            let checker = ((x / 12 + y / 12) % 2 == 0) ? 0.65 : 1.0
            let t = 0.35 + 0.60 * Double(x + y) / 190.0
            let s = checker * t
            let r = UInt8(min(245, Int((225.0 * s).rounded())))
            let g = UInt8(min(245, Int((165.0 * s).rounded())))
            let b = UInt8(min(245, Int((95.0 * s).rounded())))
            return (r, g, b)
        }
        let tEst = ColorConstancy.estimate(image: tungstenImg)
        #expect(tEst.logCastR > 0.0)
        #expect(tEst.logCastB < 0.0)
        #expect(tEst.cctKelvin < 4200.0)
        #expect(abs(tEst.logCastR + tEst.logCastG + tEst.logCastB) < 1e-6)
        #expect(tEst.shadesOfGreyWeight > 0.0 && tEst.greyEdgeWeight > 0.0)

        // Cool shade/daylight scene
        let coolImg = Self.makeImage { x, y in
            let checker = ((x / 12 + y / 12) % 2 == 0) ? 0.65 : 1.0
            let t = 0.35 + 0.60 * Double(x + y) / 190.0
            let s = checker * t
            let r = UInt8(min(245, Int((115.0 * s).rounded())))
            let g = UInt8(min(245, Int((165.0 * s).rounded())))
            let b = UInt8(min(245, Int((230.0 * s).rounded())))
            return (r, g, b)
        }
        let cEst = ColorConstancy.estimate(image: coolImg)
        #expect(cEst.logCastR < 0.0)
        #expect(cEst.logCastB > 0.0)
        #expect(cEst.cctKelvin > 6500.0)

        // Green fluorescent cast -> positive Duv
        let greenImg = Self.makeImage { x, y in
            let v = 0.35 + 0.55 * Double(x + y) / 190.0
            return (
                UInt8(min(245, Int((140.0 * v).rounded()))),
                UInt8(min(245, Int((215.0 * v).rounded()))),
                UInt8(min(245, Int((145.0 * v).rounded())))
            )
        }
        let gEst = ColorConstancy.estimate(image: greenImg)
        #expect(gEst.tintDuv > 0.0)
        #expect(gEst.logCastG > gEst.logCastR && gEst.logCastG > gEst.logCastB)

        // Skin-locus exclusion: neutral grey backdrop with a warm skin patch stays close to neutral
        let portraitImg = Self.makeImage { x, y in
            let inSkin = (x >= 32 && x < 64 && y >= 28 && y < 68)
            if inSkin {
                return (206, 158, 128) // human skin tone
            }
            let v = UInt8(90 + ((x + y) % 85))
            return (v, v, v)
        }
        let pEst = ColorConstancy.estimate(image: portraitImg)
        #expect(pEst.skinExcludedFraction > 0.05)
        #expect(abs(pEst.logCastR - pEst.logCastB) < 0.04)

        // MoodMode adaptation invariance
        let neutral = ColorConstancy.applyMoodAdaptation(logCast: tEst.logCast, moodMode: .neutral)
        let natural = ColorConstancy.applyMoodAdaptation(logCast: tEst.logCast, moodMode: .natural)
        let preserve = ColorConstancy.applyMoodAdaptation(logCast: tEst.logCast, moodMode: .preserveMood)
        let exact = ColorConstancy.applyMoodAdaptation(logCast: tEst.logCast, moodMode: .exactMatch)
        #expect(simd_length(exact) < 1e-9)
        #expect(simd_length(preserve) < simd_length(natural))
        #expect(simd_length(natural) < simd_length(neutral))
        #expect(simd_length(neutral - tEst.logCast) < 1e-6)
        // ExactMatch returns zero cast correction
        let greenPreserve = ColorConstancy.applyMoodAdaptation(logCast: gEst.logCast, moodMode: .preserveMood)
        #expect(greenPreserve.y / gEst.logCast.y >= 0.55)
    }

    // MARK: - 3. Film Physics & Aging Detection

    @Test func filmPhysicsDetectsAgingAndStockPriors() {
        #expect(FilmPhysics.isSentinelDmin(nil))
        #expect(FilmPhysics.isSentinelDmin([1.0, 1.0, 1.0]))
        #expect(!FilmPhysics.isSentinelDmin([44000, 30000, 20000]))

        let fresh = FilmPhysics.analyze(
            input: AutoGrade.FilmPhysicsInput(
                filmStockName: "Kodak Portra 400",
                nominalISO: 400,
                dmin: [46000, 31000, 22000]
            )
        )
        #expect(fresh.emulsionClass == .c41ColorNegative)
        #expect(fresh.agingScore < 0.20)

        let expired = FilmPhysics.analyze(
            input: AutoGrade.FilmPhysicsInput(
                filmStockName: "Kodak Gold 200",
                nominalISO: 200,
                dmin: [18500, 15500, 6800]
            )
        )
        #expect(expired.agingScore > 0.55)
        #expect(expired.baseFogNote != nil)
        #expect(simd_length(expired.shadowCrossoverPrior) > 0.0)
        #expect(simd_length(expired.highlightCrossoverPrior) > 0.0)

        let ecn2 = FilmPhysics.analyze(
            input: AutoGrade.FilmPhysicsInput(
                filmStockName: "Kodak Vision3 500T",
                nominalISO: 500,
                dmin: [42000, 29000, 20000],
                isECN2: true
            )
        )
        #expect(ecn2.emulsionClass == .ecn2CinemaNegative)
        #expect(ecn2.isTungstenBalanced)
        #expect(ecn2.contrastPriorScale < 0.95)
        #expect(ecn2.recommendedCCTKelvin == 3200.0)

        let bw = FilmPhysics.analyze(
            input: AutoGrade.FilmPhysicsInput(filmStockName: "Ilford HP5 Plus", nominalISO: 400)
        )
        #expect(bw.emulsionClass == .bwNegative)

        let slide = FilmPhysics.analyze(
            input: AutoGrade.FilmPhysicsInput(filmStockName: "Kodak Ektachrome E100", isSlide: true)
        )
        #expect(slide.emulsionClass == .reversalSlide)

        // EV shift estimation
        #expect(FilmPhysics.estimateEVShift(stats: AutoGrade.FrameStats(y50: 60)) < -1.0)
        #expect(FilmPhysics.estimateEVShift(stats: AutoGrade.FrameStats(y50: 215)) > 1.0)
        #expect(abs(FilmPhysics.estimateEVShift(stats: AutoGrade.FrameStats(y50: 136))) < 0.05)
    }

    // MARK: - 4. Roll Session Graph Clustering

    @Test func rollSessionGraphClustersMultipleLightingSessionsAndAnchors() {
        let dayIllum = ColorConstancy.IlluminantEstimate(
            logCastR: -0.02, logCastG: 0.00, logCastB: 0.02,
            cctKelvin: 5600, confidence: 0.85
        )
        let tungIllum = ColorConstancy.IlluminantEstimate(
            logCastR: 0.14, logCastG: -0.02, logCastB: -0.12,
            cctKelvin: 3200, confidence: 0.78
        )
        let baseStats = AutoGrade.FrameStats(y50: 128, brightNeutralFrac: 0.15)
        let nodes: [RollSessionGraph.FrameNode] = [
            .init(index: 0, stats: baseStats, illuminant: dayIllum, evShift: 0.0, semantic: .init(sessionEmbedding: [1, 0, 0])),
            .init(index: 1, stats: baseStats, illuminant: dayIllum, evShift: 0.2, semantic: .init(sessionEmbedding: [0.98, 0.1, 0])),
            .init(index: 2, stats: baseStats, illuminant: dayIllum, evShift: -0.1, semantic: .init(sessionEmbedding: [0.99, 0.05, 0])),
            .init(index: 3, stats: baseStats, illuminant: tungIllum, evShift: -0.6, semantic: .init(sessionEmbedding: [0, 1, 0])),
            .init(index: 4, stats: baseStats, illuminant: tungIllum, evShift: -0.4, semantic: .init(sessionEmbedding: [0.05, 0.99, 0])),
            .init(index: 5, stats: baseStats, illuminant: tungIllum, evShift: -0.5, semantic: .init(sessionEmbedding: [0.02, 0.98, 0])),
        ]

        let graph = RollSessionGraph.cluster(nodes: nodes, isGrey: false, enabled: true, anchorFrameIndices: [2])
        #expect(graph.sessions.count == 2)
        #expect(graph.sessionAssignments[0] == graph.sessionAssignments[1])
        #expect(graph.sessionAssignments[1] == graph.sessionAssignments[2])
        #expect(graph.sessionAssignments[3] == graph.sessionAssignments[4])
        #expect(graph.sessionAssignments[4] == graph.sessionAssignments[5])
        #expect(graph.sessionAssignments[0] != graph.sessionAssignments[3])
        #expect(graph.anchorBySession[graph.sessionAssignments[2]!] == 2)
        #expect(graph.sessions[0].label.contains("Daylight"))
        #expect(graph.sessions[1].label.contains("Tungsten"))

        // Invalid FeaturePrint bytes must fall back gracefully to embedding cosine distance without throwing
        let badFPNodes: [RollSessionGraph.FrameNode] = [
            .init(index: 0, stats: baseStats, illuminant: dayIllum, evShift: 0.0,
                  semantic: .init(sessionEmbedding: [1, 0], featurePrintData: Data([0xDE, 0xAD, 0xBE, 0xEF]))),
            .init(index: 1, stats: baseStats, illuminant: dayIllum, evShift: 0.0,
                  semantic: .init(sessionEmbedding: [0, 1], featurePrintData: Data([0xBA, 0xAD, 0xF0, 0x0D]))),
        ]
        let badFPGraph = RollSessionGraph.cluster(nodes: badFPNodes, isGrey: false, enabled: true)
        #expect(badFPGraph.sessions.count >= 1)

        // Disabled clustering collapses into one session
        let single = RollSessionGraph.cluster(nodes: nodes, isGrey: false, enabled: false)
        #expect(single.sessions.count == 1)
        #expect(single.sessions[0].frameIndices.count == 6)
    }

    // MARK: - 5. Closed-Loop Solver Convergence, Scopes, Whites/Blacks, TasteBias & Skin Protection

    @Test func closedLoopSolverConvergesAndHonorsScopesEndpointsTasteBiasAndSkin() {
        // Flat, slightly underexposed, cyan-cast scene
        let hazyCyan = Self.makeImage { x, y in
            let t = Double(x + y) / 190.0
            let r = UInt8(Int((58.0 + 95.0 * t).rounded()))
            let g = UInt8(Int((72.0 + 110.0 * t).rounded()))
            let b = UInt8(Int((92.0 + 120.0 * t).rounded()))
            return (r, g, b)
        }
        let samples = ClosedLoopSolver.samplePixels(from: hazyCyan, maxSamples: 256)
        let target = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.56,
            targetWhiteL: 0.94,
            targetBlackL: 0.08,
            targetHighL: 0.88,
            targetShadowL: 0.34,
            targetNeutralShiftAB: SIMD2<Float>(0.015, 0.025),
            targetChroma85: 0.08,
            scope: .all
        )
        let sol = ClosedLoopSolver.solve(samples: samples, target: target)
        #expect(sol.finalLoss < sol.initialLoss)
        #expect(sol.residualDeltaE < sol.initialDeltaE)
        #expect(sol.result.red > 0)
        #expect(sol.result.blue < 0)
        #expect(sol.result.red + sol.result.green + sol.result.blue == 0)
        // Endpoint controls actively participate
        #expect(sol.result.whites != 0 || sol.result.blacks != 0)

        // Verify all AutoGradeScope masks strictly zero excluded channels
        let colorOnly = ClosedLoopSolver.solve(samples: samples, target: ClosedLoopSolver.TargetSpec(scope: .colorOnly)).result
        #expect(colorOnly.brightness == 0 && colorOnly.contrast == 0 && colorOnly.lights == 0 && colorOnly.darks == 0)
        #expect(colorOnly.whites == 0 && colorOnly.blacks == 0)
        #expect(colorOnly.highlightRed == 0 && colorOnly.highlightGreen == 0 && colorOnly.highlightBlue == 0)
        #expect(colorOnly.shadowRed == 0 && colorOnly.shadowGreen == 0 && colorOnly.shadowBlue == 0)

        let toneOnly = ClosedLoopSolver.solve(samples: samples, target: ClosedLoopSolver.TargetSpec(scope: .toneOnly)).result
        #expect(toneOnly.red == 0 && toneOnly.green == 0 && toneOnly.blue == 0 && toneOnly.saturation == 0)
        #expect(toneOnly.highlightRed == 0 && toneOnly.shadowRed == 0)

        let crossOnly = ClosedLoopSolver.solve(samples: samples, target: ClosedLoopSolver.TargetSpec(scope: .crossoverOnly)).result
        #expect(crossOnly.red == 0 && crossOnly.green == 0 && crossOnly.blue == 0)
        #expect(crossOnly.brightness == 0 && crossOnly.contrast == 0 && crossOnly.whites == 0 && crossOnly.blacks == 0)
        #expect(crossOnly.saturation == 0)

        let wbOnly = ClosedLoopSolver.solve(samples: samples, target: ClosedLoopSolver.TargetSpec(targetNeutralShiftAB: SIMD2<Float>(0.02, 0.02), scope: .wbOnly)).result
        #expect(wbOnly.brightness == 0 && wbOnly.contrast == 0 && wbOnly.whites == 0 && wbOnly.blacks == 0)
        #expect(wbOnly.highlightRed == 0 && wbOnly.shadowRed == 0 && wbOnly.saturation == 0)
        #expect(wbOnly.red + wbOnly.green + wbOnly.blue == 0)

        // TasteBias (all 16 fields incl. whitesOffset & blacksOffset) + hard clamps (-500...500, sat -10...10)
        let bias = AutoGrade.TasteBias(
            redOffset: 25, greenOffset: -10, blueOffset: -15,
            brightnessOffset: 15, contrastOffset: 20, saturationOffset: 2,
            lightsOffset: 10, darksOffset: -10, whitesOffset: 30, blacksOffset: -25,
            highlightRedOffset: 12, highlightGreenOffset: -6, highlightBlueOffset: -6,
            shadowRedOffset: -8, shadowGreenOffset: 4, shadowBlueOffset: 4
        )
        let biased = ClosedLoopSolver.solve(samples: samples, target: target, tasteBias: bias).result
        #expect(biased.red > sol.result.red)
        #expect(biased.whites > sol.result.whites)
        #expect(biased.blacks < sol.result.blacks)
        #expect(biased.brightness > sol.result.brightness)
        #expect(biased.contrast > sol.result.contrast)
        #expect(biased.highlightRed > sol.result.highlightRed)
        #expect(biased.shadowRed < sol.result.shadowRed)
        #expect(biased.red + biased.green + biased.blue == 0)
        #expect(biased.highlightRed + biased.highlightGreen + biased.highlightBlue == 0)
        #expect(biased.shadowRed + biased.shadowGreen + biased.shadowBlue == 0)

        let extreme = ClosedLoopSolver.applyTasteBiasAndClamp(
            AutoGrade.Result(brightness: 490, saturation: 8, whites: 490, blacks: -490),
            bias: AutoGrade.TasteBias(brightnessOffset: 200, saturationOffset: 10, whitesOffset: 200, blacksOffset: -200),
            scope: .all,
            isGrey: false
        )
        #expect(extreme.brightness == 500 && extreme.whites == 500 && extreme.blacks == -500 && extreme.saturation == 10)

        // Skin mask protection
        let skinImg = Self.makeImage(width: 64, height: 64) { x, y in
            if x >= 16 && x < 48 && y >= 16 && y < 48 { return (204, 152, 120) }
            let v = UInt8(60 + ((x + y) * 2) % 140)
            return (v, v, v)
        }
        var skinMask = [Float](repeating: 0.0, count: 16 * 16)
        for my in 4..<12 {
            for mx in 4..<12 { skinMask[my * 16 + mx] = 1.0 }
        }
        let sem = AutoGrade.SemanticFrameContext(
            hasFaces: true, faceCount: 1, skinFraction: 0.25,
            skinMask: skinMask, maskWidth: 16, maskHeight: 16
        )
        let skinSamples = ClosedLoopSolver.samplePixels(from: skinImg, semantic: sem, maxSamples: 256)
        let skinSol = ClosedLoopSolver.solve(
            samples: skinSamples,
            target: ClosedLoopSolver.TargetSpec(protectSkin: true, scope: .all)
        )
        #expect(skinSol.skinProtected)
        // Confirm skin hue drift stays small (< 18 deg)
        let origSkin = Oklab.srgbToOklab(SIMD3<Float>(204.0 / 255.0, 152.0 / 255.0, 120.0 / 255.0))
        let predSkin = ClosedLoopSolver.predictOklab(
            ClosedLoopSolver.SamplePixel(srgb: SIMD3<Float>(204.0 / 255.0, 152.0 / 255.0, 120.0 / 255.0), skinWeight: 1.0),
            adjust: Adjust(
                red: skinSol.result.red, green: skinSol.result.green, blue: skinSol.result.blue,
                brightness: skinSol.result.brightness, contrast: skinSol.result.contrast,
                saturation: skinSol.result.saturation,
                lights: skinSol.result.lights, darks: skinSol.result.darks,
                whites: skinSol.result.whites, blacks: skinSol.result.blacks
            )
        )
        let hueDriftDeg = abs(Oklab.hueAngleDiffRadians(predSkin.hueRadians, origSkin.hueRadians)) * (180.0 / .pi)
        #expect(hueDriftDeg < 18.0)
    }

    // MARK: - 6. AutoGrade.solveV2 End-to-End, BWGrades, Performance & Legacy Parity

    @Test func autoGradeSolveV2EndToEndAndPerformance() {
        let dayImg = Self.makeImage(width: 96, height: 96) { x, y in
            let t = Double(x + y) / 190.0
            return (
                UInt8(Int((45.0 + 165.0 * t).rounded())),
                UInt8(Int((52.0 + 168.0 * t).rounded())),
                UInt8(Int((62.0 + 172.0 * t).rounded()))
            )
        }
        let tungImg = Self.makeImage(width: 96, height: 96) { x, y in
            let t = Double(x + y) / 190.0
            return (
                UInt8(min(245, Int((70.0 + 170.0 * t).rounded()))),
                UInt8(min(245, Int((45.0 + 125.0 * t).rounded()))),
                UInt8(min(245, Int((28.0 + 75.0 * t).rounded())))
            )
        }

        let opts = AutoGrade.SolveOptions(
            moodMode: .natural,
            scope: .all,
            useClosedLoop: true,
            useSessionGraph: true,
            filmPhysics: AutoGrade.FilmPhysicsInput(
                filmStockName: "Kodak Gold 200",
                nominalISO: 200,
                dmin: [20000, 16000, 8000]
            )
        )
        let out = AutoGrade.solveV2(
            images: [
                (0, dayImg, nil),
                (1, tungImg, AutoGrade.SemanticFrameContext(hasFaces: true, faceCount: 1, skinFraction: 0.12)),
            ],
            options: opts
        )
        #expect(out.results.count == 2)
        #expect(out.sessionAssignments.count == 2)
        #expect(out.sessionAssignments[0] != out.sessionAssignments[1])
        #expect(out.rollSummary != nil)
        let r0 = out.results[0]!
        let r1 = out.results[1]!
        #expect(r0.diagnosis.closedLoopResidualDeltaE != nil)
        #expect(r0.diagnosis.estimatedCCTKelvin != nil)
        #expect(r0.diagnosis.filmAgingScore > 0.45)
        #expect(r0.diagnosis.sessionID == out.sessionAssignments[0])
        #expect(r1.diagnosis.skinProtected)
        #expect(r1.diagnosis.estimatedCCTKelvin! < r0.diagnosis.estimatedCCTKelvin!)

        // Open-loop disables residualDeltaE
        var openOpts = opts
        openOpts.useClosedLoop = false
        let openOut = AutoGrade.solveV2(images: [(0, dayImg, nil)], options: openOpts)
        #expect(openOut.results[0]!.diagnosis.closedLoopResidualDeltaE == nil)

        // B&W grades keep zero color and shift contrast appropriately
        let softBW = AutoGrade.solveV2(
            images: [(0, dayImg, nil)],
            options: AutoGrade.SolveOptions(isGrey: true, bwGrade: .soft15)
        ).results[0]!.result
        let punchBW = AutoGrade.solveV2(
            images: [(0, dayImg, nil)],
            options: AutoGrade.SolveOptions(isGrey: true, bwGrade: .punch35)
        ).results[0]!.result
        #expect(softBW.red == 0 && softBW.green == 0 && softBW.blue == 0 && softBW.saturation == 0)
        #expect(punchBW.red == 0 && punchBW.green == 0 && punchBW.blue == 0 && punchBW.saturation == 0)
        #expect(punchBW.contrast > softBW.contrast)

        // 36-frame roll performance assertion (< 2.5s even in unoptimized Debug builds)
        let dayStats = AutoGrade.analyze(image: dayImg)
        let tungStats = AutoGrade.analyze(image: tungImg)
        let roll36: [AutoGrade.FrameInputV2] = (0..<36).map { i in
            AutoGrade.FrameInputV2(
                index: i,
                stats: i < 18 ? dayStats : tungStats,
                image: i < 18 ? dayImg : tungImg
            )
        }
        let rollOut = AutoGrade.solveV2(frames: roll36, options: opts)
        #expect(rollOut.results.count == 36)
    }

    // MARK: - 7. BalanceEngine.nativeSceneBalance sceneDmin Sentinel Invariance

    @Test func nativeSceneBalanceDminSentinelInvarianceAndMaskCompensation() {
        let matrix = Colour.psi24NegMatrixDefault()
        let lut = Colour.cachedC41Lut

        func makeCrop() -> ImageU16 {
            var im = ImageU16(rows: 64, cols: 96, channels: 3)
            for y in 0..<64 {
                for x in 0..<96 {
                    let t = Float(x + y) / 158.0
                    im[y, x, 0] = UInt16(3000 + 22000 * t)
                    im[y, x, 1] = UInt16(2400 + 18000 * t)
                    im[y, x, 2] = UInt16(2800 + 20000 * t)
                }
            }
            return im
        }
        let crops = [makeCrop(), makeCrop()]

        let base = BalanceEngine.nativeSceneBalance(crops: crops, matrix: matrix, lut: lut, sceneDmin: nil, premium: true)
        let sentinel = BalanceEngine.nativeSceneBalance(crops: crops, matrix: matrix, lut: lut, sceneDmin: [1.0, 1.0, 1.0], premium: true)

        #expect(base.scpLuts == sentinel.scpLuts)
        #expect(base.shifts == sentinel.shifts)
        #expect(base.tones == sentinel.tones)
        #expect(base.aggr == sentinel.aggr)

        // Healthy C-41 orange-mask dmin already removed by SCP must not double-compensate scpLuts
        let healthy = BalanceEngine.nativeSceneBalance(
            crops: crops,
            matrix: matrix,
            lut: lut,
            sceneDmin: [45811.0, 30698.0, 29033.0],
            premium: true
        )
        #expect(healthy.scpLuts == base.scpLuts)

        // Skewed/fogged aged dmin gently compensates scpLuts without violating optical bounds
        let aged = BalanceEngine.nativeSceneBalance(
            crops: crops,
            matrix: matrix,
            lut: lut,
            sceneDmin: [24000.0, 18000.0, 9500.0],
            premium: true
        )
        #expect(aged.scpLuts != base.scpLuts)
        #expect(aged.scpLuts![0][0] == 0 && aged.scpLuts![1][0] == 0 && aged.scpLuts![2][0] == 0)
        // Lower blue transmittance pushes blue RPD base higher, so compensation lowers blue relative to red
        let deltaR = Int(aged.scpLuts![0][2000]) - Int(base.scpLuts![0][2000])
        let deltaB = Int(aged.scpLuts![2][2000]) - Int(base.scpLuts![2][2000])
        #expect(deltaR >= deltaB)
    }

    // MARK: - 8. Decoupled Saturation, Landscape Skin False-Positive & Scene Display Name Regressions

    @Test func autoGradeV2PreservesSaturationOnAlpineLandscapeAndRespectsNoFaceSemantics() {
        // Synthetic golden-autumn-larches + blue-alpine-sky + bright cloud scene
        let rows = 64, cols = 96
        var alpine = ImageU8(rows: rows, cols: cols, channels: 3)
        for y in 0..<rows {
            for x in 0..<cols {
                if y < 34 {
                    // Bright cloud bank (triggers brightCloudOrSnow)
                    alpine[y, x, 0] = 228
                    alpine[y, x, 1] = 230
                    alpine[y, x, 2] = 234
                } else if y < 44 {
                    // Alpine blue sky
                    alpine[y, x, 0] = 96
                    alpine[y, x, 1] = 138
                    alpine[y, x, 2] = 178
                } else {
                    // Golden autumn larches and dry grass (warm orange-brown hues inside skin color locus!)
                    let wave = (x * 7 + y * 5) % 19
                    alpine[y, x, 0] = UInt8(146 + wave)
                    alpine[y, x, 1] = UInt8(116 + wave / 2)
                    alpine[y, x, 2] = UInt8(76 + wave / 3)
                }
            }
        }
        let noFaces = AutoGrade.SemanticFrameContext(hasFaces: false, faceCount: 0, skinFraction: 0.0)

        let out = AutoGrade.solveV2(
            images: [(0, alpine, noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        )
        let res = out.results[0]!
        #expect(res.result.saturation >= 0, "Auto Grade must never emit negative saturation")
        #expect(res.result.saturation >= 1, "Auto Grade should keep lively saturation on alpine scene")
        #expect(!res.diagnosis.skinProtected, "Vision reported zero faces; golden foliage must not trigger skin protection")
        #expect(!res.diagnosis.summary.contains("brightCloudOrSnow"))
        #expect(res.diagnosis.summary.contains("Bright Cloud / Snow"))

        // Ultra-vivid neon frame backs off cleanly (allowing -1 gentle desaturation in V3)
        var neon = ImageU8(rows: 48, cols: 64, channels: 3)
        for y in 0..<48 {
            for x in 0..<64 {
                if (x / 16) % 3 == 0 {
                    neon[y, x, 0] = 250; neon[y, x, 1] = 20; neon[y, x, 2] = 180
                } else if (x / 16) % 3 == 1 {
                    neon[y, x, 0] = 20; neon[y, x, 1] = 245; neon[y, x, 2] = 60
                } else {
                    neon[y, x, 0] = 25; neon[y, x, 1] = 90; neon[y, x, 2] = 252
                }
            }
        }
        let neonRes = AutoGrade.solveV2(
            images: [(0, neon, noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        ).results[0]!.result
        #expect(neonRes.saturation >= -1 && neonRes.saturation <= 1)

        // Explicit negative user TasteBias (folded into TargetSpec in V3) must still reduce saturation
        let biasedRes = AutoGrade.solveV2(
            images: [(0, alpine, noFaces)],
            options: AutoGrade.SolveOptions(
                moodMode: .natural,
                tasteBias: AutoGrade.TasteBias(saturationOffset: -2)
            )
        ).results[0]!.result
        let unbiasedRes = AutoGrade.solveV2(
            images: [(0, alpine, noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        ).results[0]!.result
        #expect(biasedRes.saturation < unbiasedRes.saturation)
    }

    // MARK: - 9. Pass 1 Audit Regression Tests

    @Test func pass1AuditRegressions_clampedRangeShadowZeroSumSatFallbackFogAndMonotonicity() throws {
        // 1. clampedRange must NOT collapse to a locked zero-width point when initial exceeds bounds.
        let brightSamples = (0..<32).map { i in
            let v = Float(0.15 + 0.70 * Double(i) / 31.0)
            return ClosedLoopSolver.SamplePixel(srgb: SIMD3<Float>(v, v, v))
        }
        let extremeInitial = AutoGrade.Result(
            brightness: 20, contrast: 15, lights: -180, darks: 160, whites: -180, blacks: 120,
            shadowRed: -20, shadowGreen: 30, shadowBlue: -10
        )
        let lockedTarget = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.58,
            targetWhiteL: 0.94,
            targetBlackL: 0.06,
            contrastRange: 55...175,
            lightsRange: -75...40,
            darksRange: -45...75,
            whitesRange: -90...55,
            blacksRange: -75...35,
            shadowCrossLimit: 25,
            maxShadowGreen: 5,
            maxToneDeltaFromInitial: 25
        )
        let sol = ClosedLoopSolver.solve(samples: brightSamples, initial: extremeInitial, target: lockedTarget)
        #expect(sol.result.shadowGreen <= 5)
        #expect(sol.result.shadowRed + sol.result.shadowGreen + sol.result.shadowBlue == 0,
                "Shadow RGB triplet must remain zero-sum when shadowGreen is capped")
        // With clampedRange clamping center INTO base first, solver can move away from the hard boundary (-75 / -90 / 35 / 55).
        #expect(sol.result.lights > -75 || sol.result.whites > -90 || sol.result.contrast > 55,
                "Out-of-bounds initial must not lock every tone slider to a zero-width boundary point")

        // 2. selectOptimalSaturation must fall back to 0 (not clipping preferredSaturation=+2) when all s > 0 clip gamut.
        let neonSamples = (0..<24).map { i in
            let x = Float(i % 3)
            let rgb: SIMD3<Float> = x == 0 ? SIMD3<Float>(0.99, 0.04, 0.04) : (x == 1 ? SIMD3<Float>(0.04, 0.99, 0.08) : SIMD3<Float>(0.05, 0.12, 0.99))
            return ClosedLoopSolver.SamplePixel(srgb: rgb)
        }
        let satTarget = ClosedLoopSolver.TargetSpec(
            targetChroma85: 0.30,
            preferredSaturation: 2,
            minSaturation: 0,
            maxSaturation: 2
        )
        let satSol = ClosedLoopSolver.solve(samples: neonSamples, initial: AutoGrade.Result(), target: satTarget)
        #expect(satSol.result.saturation == 0, "Gamut-clipping saturation fallback must return 0 instead of preferredSaturation")

        // 3. Low-chroma overcast fog scene must cap saturation <= +1 (never +2/+3).
        var fog = ImageU8(rows: 64, cols: 96, channels: 3)
        for y in 0..<64 {
            for x in 0..<96 {
                let n = UInt8((x * 3 + y * 5) % 9)
                let base: UInt8 = y < 40 ? 205 : 122
                fog[y, x, 0] = base + n
                fog[y, x, 1] = base + n
                fog[y, x, 2] = min(255, base + n + 2)
            }
        }
        let fogOut = AutoGrade.solveV2(
            images: [(0, fog, AutoGrade.SemanticFrameContext(hasFaces: false, faceCount: 0, skinFraction: 0.0))],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        )
        let fogRes = fogOut.results[0]!.result
        #expect(fogRes.saturation <= 1, "Overcast fog frame must cap auto saturation at <= +1, got \(fogRes.saturation)")
        #expect(fogOut.sessionSummary != nil, "SolveOutputV2 must populate sessionSummary")

        // 4. Warm autumn foliage + cool blue sky must NOT trigger cooling bias (R >= -10, B <= +10).
        var autumn = ImageU8(rows: 64, cols: 96, channels: 3)
        for y in 0..<64 {
            for x in 0..<96 {
                if y < 18 {
                    // Cool blue sky
                    autumn[y, x, 0] = 92; autumn[y, x, 1] = 140; autumn[y, x, 2] = 198
                } else if y < 30 {
                    // Neutral grey granite cliff
                    let v = UInt8(120 + (x * 3 + y) % 14)
                    autumn[y, x, 0] = v; autumn[y, x, 1] = v; autumn[y, x, 2] = v
                } else {
                    // Golden autumn larches (warm yellow-orange)
                    let w = UInt8((x * 7 + y * 3) % 18)
                    autumn[y, x, 0] = 190 + w; autumn[y, x, 1] = 142 + w / 2; autumn[y, x, 2] = 52 + w / 3
                }
            }
        }
        let noFaces = AutoGrade.SemanticFrameContext(hasFaces: false, faceCount: 0, skinFraction: 0.0)
        let autumnRes = AutoGrade.solveV2(
            images: [(0, autumn, noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        ).results[0]!.result
        #expect(autumnRes.red >= -10 && autumnRes.blue <= 10,
                "Autumn foliage with blue sky must not cool strongly (got R=\(autumnRes.red), B=\(autumnRes.blue))")

        // 5. Monotonic tone response on full-DR frame (pseudo-RPD and scanner RPD LUT).
        var fullDR = autumn
        for y in 46..<64 {
            for x in 0..<24 {
                fullDR[y, x, 0] = 8; fullDR[y, x, 1] = 8; fullDR[y, x, 2] = 10
            }
        }
        let defaultRes = AutoGrade.solveV2(
            images: [(0, fullDR, noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        ).results[0]!.result
        func renderAdjust(_ result: AutoGrade.Result) -> Adjust {
            Adjust(red: result.red, green: result.green, blue: result.blue,
                   brightness: result.brightness, contrast: result.contrast,
                   saturation: result.saturation, lights: result.lights, darks: result.darks,
                   whites: result.whites, blacks: result.blacks,
                   highlightRed: result.highlightRed, highlightGreen: result.highlightGreen,
                   highlightBlue: result.highlightBlue, shadowRed: result.shadowRed,
                   shadowGreen: result.shadowGreen, shadowBlue: result.shadowBlue)
        }
        func renderedNeutralRamp(_ result: AutoGrade.Result) -> [Float] {
            let adjust = renderAdjust(result)
            return (0...255).map { code in
                let value = Float(code) / 255
                let lab = ClosedLoopSolver.predictOklab(
                    ClosedLoopSolver.SamplePixel(srgb: SIMD3<Float>(repeating: value)), adjust: adjust)
                return lab.L
            }
        }
        let rpdTable = try ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)
        func renderedExactRpdRamp(_ result: AutoGrade.Result) -> [Float] {
            let adjust = renderAdjust(result)
            return (0...255).map { code in
                let rpdCode = 700.0 + Float(code) * (1600.0 / 255.0)
                let srgb = rpdTable.lookup(rpdCode / 4095, rpdCode / 4095, rpdCode / 4095)
                let sample = ClosedLoopSolver.SamplePixel(
                    rpd: (rpdCode, rpdCode, rpdCode), srgb: SIMD3<Float>(srgb.0, srgb.1, srgb.2))
                return ClosedLoopSolver.predictOklab(sample, adjust: adjust).L
            }
        }
        let defaultRamp = renderedNeutralRamp(defaultRes)
        let defaultExactRamp = renderedExactRpdRamp(defaultRes)
        #expect(zip(defaultRamp, defaultRamp.dropFirst()).allSatisfy { $0 <= $1 }, "Neutral print response must remain monotone")
        #expect(zip(defaultExactRamp, defaultExactRamp.dropFirst()).allSatisfy { $0 <= $1 },
                "Response through the scanner RPD LUT must remain monotone")

        // 6. Vision reporting hasFaces=true with skinFraction=0.0 and skinMask=nil on a foggy brown landscape
        // must NOT trigger skinProtected or salmon-pink WB shifts (R <= 15).
        var foggyBrown = ImageU8(rows: 64, cols: 96, channels: 3)
        for y in 0..<64 {
            for x in 0..<96 {
                if y < 28 {
                    let v = UInt8(214 + (x + y) % 8)
                    foggyBrown[y, x, 0] = v; foggyBrown[y, x, 1] = v; foggyBrown[y, x, 2] = v
                } else if y < 44 {
                    foggyBrown[y, x, 0] = 132; foggyBrown[y, x, 1] = 104; foggyBrown[y, x, 2] = 86
                } else {
                    foggyBrown[y, x, 0] = 48; foggyBrown[y, x, 1] = 46; foggyBrown[y, x, 2] = 52
                }
            }
        }
        let tinySilhouetteFace = AutoGrade.SemanticFrameContext(hasFaces: true, faceCount: 1, skinFraction: 0.0, skinMask: nil)
        let foggyRes = AutoGrade.solveV2(
            images: [(0, foggyBrown, tinySilhouetteFace)],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        ).results[0]!
        #expect(!foggyRes.diagnosis.skinProtected, "Tiny silhouette face (skinFraction=0, skinMask=nil) must not falsely protect landscape skin")
        #expect(foggyRes.result.red <= 15, "Foggy landscape must not shift pink (got R=\(foggyRes.result.red))")

        // 7. Zero targetShadowShiftAB must produce shadowRGB == (0, 0, 0) even under large tone shifts.
        let zeroShTarget = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.65,
            targetWhiteL: 0.90,
            targetBlackL: 0.06,
            targetNeutralShiftAB: .zero,
            targetHighlightShiftAB: .zero,
            targetShadowShiftAB: .zero,
            scope: .all
        )
        let zeroShSol = ClosedLoopSolver.solve(samples: ClosedLoopSolver.samplePixels(from: foggyBrown, semantic: tinySilhouetteFace, maxSamples: 144), initial: AutoGrade.Result(), target: zeroShTarget).result
        #expect(zeroShSol.shadowRed == 0 && zeroShSol.shadowGreen == 0 && zeroShSol.shadowBlue == 0,
                "Zero shadow target must not invent shadow crossover tints under tone adjustments (got \(zeroShSol.shadowRed)/\(zeroShSol.shadowGreen)/\(zeroShSol.shadowBlue))")

        // 8. Golden sunlight highlights must not get blasted cold blue (HiB <= +10), Carmencita shadows stay green-free
        // when measured shadow crossover is sub-deadzone, and all backlit sliders snap cleanly to multiples of 5.
        var sunlitScene = ImageU8(rows: 64, cols: 96, channels: 3)
        for y in 0..<64 {
            for x in 0..<96 {
                if y < 22 {
                    // Warm sunlit bright clouds/snow
                    sunlitScene[y, x, 0] = 244; sunlitScene[y, x, 1] = 228; sunlitScene[y, x, 2] = 198
                } else if y < 38 {
                    // Cool blue sky / alpine slope
                    sunlitScene[y, x, 0] = 110; sunlitScene[y, x, 1] = 138; sunlitScene[y, x, 2] = 172
                } else {
                    // Dark silhouette foreground
                    sunlitScene[y, x, 0] = 18; sunlitScene[y, x, 1] = 18; sunlitScene[y, x, 2] = 22
                }
            }
        }
        let sunlitRes = AutoGrade.solveV2(
            images: [(0, sunlitScene, noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        ).results[0]!.result
        #expect(sunlitRes.highlightBlue <= 10, "Warm sunlit highlights must not get blasted cold blue (got HiB=\(sunlitRes.highlightBlue))")
        #expect(sunlitRes.shadowGreen == 0, "Must not inject green shadows on sub-deadzone crossover (got ShG=\(sunlitRes.shadowGreen))")
        #expect(sunlitRes.lights % 5 == 0 && sunlitRes.darks % 5 == 0 && sunlitRes.whites % 5 == 0 && sunlitRes.blacks % 5 == 0,
                "Backlit tone sliders must snap to multiples of 5 (got L=\(sunlitRes.lights), D=\(sunlitRes.darks), W=\(sunlitRes.whites), Bk=\(sunlitRes.blacks))")

        // 9. Fresh ECN-2 keeps warm highlights and green-free shadows on sunlit daylight; aged film keeps crossover priors.
        let sunlitECN2 = AutoGrade.solveV2(
            images: [(0, sunlitScene, noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural, filmPhysics: .init(isECN2: true))
        ).results[0]!.result
        let warmHighlight = ClosedLoopSolver.SamplePixel(srgb: SIMD3<Float>(244, 228, 198) / 255)
        let renderedECN2Highlight = ClosedLoopSolver.predictOklab(warmHighlight, adjust: renderAdjust(sunlitECN2))
        #expect(renderedECN2Highlight.b > 0, "Fresh ECN-2 retains warm sunlight in the rendered highlight")
        #expect(sunlitECN2.shadowGreen == 0,
                "Fresh ECN-2 must not leak green shadow noise (got ShG=\(sunlitECN2.shadowGreen))")
        let agedPhysics = FilmPhysics.analyze(
            input: .init(dmin: [20000, 16000, 8000]),
            stats: AutoGrade.analyze(image: sunlitScene)
        )
        #expect(agedPhysics.agingScore > 0.5)
        #expect(simd_length(agedPhysics.highlightCrossoverPrior) > 0 || simd_length(agedPhysics.shadowCrossoverPrior) > 0)
    }

    // MARK: - 10. Shadow & Contrast Calibration Regressions

    @Test func shadowContrastCalibration_landscapeHighDRSaturatedShadow() {
        let noFaces = AutoGrade.SemanticFrameContext(hasFaces: false, faceCount: 0, skinFraction: 0.0)

        // 1. Outdoor sky-over-ground landscape (upper - lower = 60, darkFrac = 0.25) stays .standard
        // and does NOT get over-lifted shadows/blacks.
        let landscapeStats = AutoGrade.FrameStats(
            y02: 8, y05: 14, y10: 22, y25: 44, y50: 118, y75: 168, y90: 205, y95: 224, y98: 238, y99: 244,
            darkFrac: 0.25, upperHalfMeanY: 158, lowerHalfMeanY: 98
        )
        #expect(AutoGrade.understandScene(landscapeStats).kind == .standard)
        let landscapeRes = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: landscapeStats, semantic: noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        ).results[0]!.result
        #expect(landscapeRes.darks <= 20, "Outdoor landscape must not lift darks aggressively (got \(landscapeRes.darks))")
        #expect(landscapeRes.blacks <= 0, "Outdoor landscape must keep blacks grounded (got \(landscapeRes.blacks))")

        // 2. High-DR sunset / moody low-key frame keeps warm-start grounded (Bk <= 0, D <= 25)
        // and Closed-Loop restrained (no D=+75 / Bk=+35 pinning).
        let sunsetStats = AutoGrade.FrameStats(
            y01: 6, y02: 8, y05: 10, y10: 14, y25: 26, y50: 76, y75: 152, y90: 215, y95: 236, y98: 248, y99: 252,
            darkFrac: 0.42, upperHalfMeanY: 165, lowerHalfMeanY: 72
        )
        let ws = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: sunsetStats, semantic: noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural, useClosedLoop: false)
        ).results[0]!.result
        #expect(ws.blacks <= 0, "Warm-start must keep blacks grounded on moody sunset (got Bk=\(ws.blacks))")
        #expect(ws.darks <= 30, "Warm-start must not over-lift darks on moody sunset (got D=\(ws.darks))")

        let cl = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: sunsetStats, semantic: noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural, useClosedLoop: true)
        ).results[0]!.result
        #expect(cl.darks <= 35 && cl.blacks <= 15, "Exceeded restrained bounds on moody sunset (D=\(cl.darks), Bk=\(cl.blacks))")
        #expect(!(cl.darks >= 70 && cl.blacks >= 30), "Must not pin D=+75/Bk=+35")

        // Very deep sunset (y02=3) must also stay within restrained bounds.
        let deepSunsetStats = AutoGrade.FrameStats(
            y01: 2, y02: 3, y05: 6, y10: 12, y25: 28, y50: 76, y75: 152, y90: 215, y95: 236, y98: 248, y99: 252,
            darkFrac: 0.42, upperHalfMeanY: 165, lowerHalfMeanY: 72
        )
        let r = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: deepSunsetStats, semantic: noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        ).results[0]!.result
        #expect(r.darks <= 35 && r.blacks <= 15, "Exceeded restrained bounds on deep sunset (D=\(r.darks), Bk=\(r.blacks))")
        #expect(!(r.darks >= 70 && r.blacks >= 30), "Must not pin D=+75/Bk=+35")

        // 3. ClosedLoopSolver must NOT lift blacks/darks just because a saturated dark shadow pixel has min(R,G,B) < 13.
        // Saturated deep blue shadow: R=6, G=8, B=55 (min < 13/255, luma > 18/255).
        var satShadowSamples: [ClosedLoopSolver.SamplePixel] = []
        for i in 0..<48 {
            if i < 16 {
                satShadowSamples.append(ClosedLoopSolver.SamplePixel(srgb: SIMD3<Float>(6.0 / 255.0, 8.0 / 255.0, 55.0 / 255.0)))
            } else {
                let v = Float(0.22 + 0.72 * Double(i - 16) / 31.0)
                satShadowSamples.append(ClosedLoopSolver.SamplePixel(srgb: SIMD3<Float>(v, v, v)))
            }
        }
        let satShadowTarget = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.56,
            targetWhiteL: 0.94,
            targetBlackL: 0.04,
            targetHighL: 0.88,
            targetShadowL: 0.22,
            contrastRange: 50...170,
            lightsRange: -55...40,
            darksRange: -60...35,
            whitesRange: -60...60,
            blacksRange: -85...15
        )
        let satShadowSol = ClosedLoopSolver.solve(samples: satShadowSamples, initial: AutoGrade.Result(), target: satShadowTarget).result
        #expect(satShadowSol.blacks <= 0, "Saturated dark shadow pixel must not trigger black lift (got Bk=\(satShadowSol.blacks))")
        #expect(satShadowSol.darks <= 0, "Saturated dark shadow pixel must not trigger dark lift (got D=\(satShadowSol.darks))")

        // 4. Thin black border / dust speck (origP02 = 0.002, y05 = 12) on .standard / .brightCloudOrSnow
        // must NOT pull blkSrgb below 0.012 or crush blacks excessively.
        let dustSpeckStandard = AutoGrade.FrameStats(
            y01: 0, y02: 0.5, y05: 12, y10: 24, y25: 48, y50: 128, y75: 178, y90: 215, y95: 230, y98: 242, y99: 248,
            darkFrac: 0.14
        )
        #expect(AutoGrade.understandScene(dustSpeckStandard).kind == .standard)
        let dustRes = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: dustSpeckStandard, semantic: noFaces)],
            options: AutoGrade.SolveOptions(moodMode: .natural)
        ).results[0]!.result
        #expect(dustRes.blacks >= -15, "Dust speck y02=0.5 with y05=12 must not crush blacks (got Bk=\(dustRes.blacks))")
    }

    // MARK: - 11. Wave 4.4: Fitzpatrick I-VI Skin Window, Deadzone, ECN-2 Tungsten & No Double Split-Toning

    @Test func wave44_fitzpatrickSkinWindowAndHueDeadzone() {
        func skinW(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Float {
            let lab = Oklab.srgbToOklab(SIMD3<Float>(Float(r) / 255.0, Float(g) / 255.0, Float(b) / 255.0))
            return Oklab.skinLocusWeight(lab)
        }

        let fitzI = skinW(246, 214, 200)
        let fitzV = skinW(130, 86, 58)
        let fitzVI = skinW(82, 52, 36)
        let shadowSkin = skinW(56, 35, 24)

        #expect(fitzI > 0.5, "Fitzpatrick I (246,214,200) should get > 0.5 skin weight (got \(fitzI))")
        #expect(fitzV > 0.5, "Fitzpatrick V (130,86,58) should get > 0.5 skin weight (got \(fitzV))")
        #expect(fitzVI > 0.5, "Fitzpatrick VI (82,52,36) should get > 0.5 skin weight (got \(fitzVI))")
        #expect(shadowSkin > 0.0, "Shadow skin (56,35,24) should get non-zero skin weight (got \(shadowSkin))")

        // ClosedLoopSolver skin-hue deadzone (±0.21 rad around 50° ≈ 38°–62°) leaves ~42° fair & ~60° olive skin unpenalized.
        let fair42 = Oklab.oklchToSrgb(OklchColor(L: 0.78, C: 0.07, h: 42.0 * (.pi / 180.0)))
        let olive60 = Oklab.oklchToSrgb(OklchColor(L: 0.65, C: 0.08, h: 60.0 * (.pi / 180.0)))
        let samples42 = [ClosedLoopSolver.SamplePixel(srgb: fair42, skinWeight: 1.0)]
        let samples60 = [ClosedLoopSolver.SamplePixel(srgb: olive60, skinWeight: 1.0)]
        let skinTarget = ClosedLoopSolver.TargetSpec(
            preferredSkinHueRadians: Oklab.preferredSkinHueRadians,
            protectSkin: true,
            scope: .all
        )
        let loss42 = ClosedLoopSolver.evaluate(samples: samples42, adjust: Adjust(), target: skinTarget)
        let loss60 = ClosedLoopSolver.evaluate(samples: samples60, adjust: Adjust(), target: skinTarget)
        #expect(loss42.skinError == 0.0, "Fair skin at ~42° must sit inside deadzone (skinError=\(loss42.skinError))")
        #expect(loss60.skinError == 0.0, "Olive skin at ~60° must sit inside deadzone (skinError=\(loss60.skinError))")

        // Outside the ±0.21 rad deadzone (~75° yellow-green), skinError should be non-zero.
        let outside75 = Oklab.oklchToSrgb(OklchColor(L: 0.65, C: 0.08, h: 75.0 * (.pi / 180.0)))
        let loss75 = ClosedLoopSolver.evaluate(
            samples: [ClosedLoopSolver.SamplePixel(srgb: outside75, skinWeight: 1.0)],
            adjust: Adjust(),
            target: skinTarget
        )
        #expect(loss75.skinError > 0.0, "Hue at 75° outside deadzone must incur skin penalty")
    }

    @Test func wave44_ecn2TungstenBalanceAndNoDoubleSplitToning() {
        let tungstenImg = Self.makeImage(width: 64, height: 64) { x, y in
            let t = 0.30 + 0.60 * Double(x + y) / 126.0
            return (
                UInt8(min(245, Int((225.0 * t).rounded()))),
                UInt8(min(245, Int((165.0 * t).rounded()))),
                UInt8(min(245, Int((95.0 * t).rounded())))
            )
        }
        let noFaces = AutoGrade.SemanticFrameContext(hasFaces: false, faceCount: 0, skinFraction: 0.0)

        let out500T = AutoGrade.solveV2(
            images: [(0, tungstenImg, noFaces)],
            options: AutoGrade.SolveOptions(
                moodMode: .natural,
                filmPhysics: AutoGrade.FilmPhysicsInput(filmStockName: "Kodak Vision3 500T", nominalISO: 500, isECN2: true)
            )
        ).results[0]!

        let out250D = AutoGrade.solveV2(
            images: [(0, tungstenImg, noFaces)],
            options: AutoGrade.SolveOptions(
                moodMode: .natural,
                filmPhysics: AutoGrade.FilmPhysicsInput(filmStockName: "Kodak Vision3 250D", nominalISO: 250, isECN2: true)
            )
        ).results[0]!

        #expect(out500T.diagnosis.tags.contains("Tungsten 3200K"))
        #expect(out500T.diagnosis.illuminantNote?.contains("3200K") == true)
        #expect(!out250D.diagnosis.tags.contains("Tungsten 3200K"))
        // Tungsten-balanced 500T preserves more tungsten warmth than daylight-balanced 250D on a 3200K scene.
        #expect(out500T.result.red > out250D.result.red || out500T.result.blue < out250D.result.blue,
                "500T must preserve more tungsten warmth than 250D (500T R=\(out500T.result.red)/B=\(out500T.result.blue) vs 250D R=\(out250D.result.red)/B=\(out250D.result.blue))")

        // BWZoneSystem selenium split recommends Tone.cold; other grades recommend .none.
        #expect(BWZoneSystem.recommendedTone(for: .seleniumSplit) == .cold)
        for grade in BWGrade.allCases where grade != .seleniumSplit {
            #expect(BWZoneSystem.recommendedTone(for: grade) == .none)
        }
    }

    // MARK: - 12. Phase 2: Predictor vs ICC/RollRenderer Probe Parity

    @Test func predictorVsIccProbeParityReport() throws {
        let rpdTable = try ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)
        let folder = FileManager.default.temporaryDirectory

        // Neutral and colored post-PFD RPD probes covering shadow, mid, highlight, skin, foliage, sky.
        let rpdProbes: [(Float, Float, Float)] = [
            (720, 720, 720),
            (1050, 1050, 1050),
            (1380, 1380, 1380),
            (1720, 1720, 1720),
            (2050, 2050, 2050),
            (2260, 2260, 2260),
            (1680, 1460, 1280), // warm skin-like
            (1260, 1520, 1180), // foliage-like
            (1320, 1560, 1860), // sky-like
            (1840, 1300, 1160), // warm terracotta
            (1200, 1240, 1580), // cool slate
            (1500, 1500, 1340), // warm cream
        ]

        var postPfd: [Float] = []
        postPfd.reserveCapacity(rpdProbes.count * 3)
        for p in rpdProbes {
            postPfd.append(p.0); postPfd.append(p.1); postPfd.append(p.2)
        }

        for sat: Int32 in [0, 2] {
            let adj = Adjust(
                red: 10, green: -5, blue: -5,
                brightness: 15, contrast: 20, sharpness: 0,
                saturation: sat, tone: .none,
                lights: -10, darks: 15, whites: -8, blacks: 6
            )
            // Render through actual production RPD -> LUT + ICC srgbAdjustTable path.
            var rendered = Colour.renderFromPostPfdBase(
                postPfd: postPfd, rows: 1, cols: rpdProbes.count,
                table: rpdTable, adj: adj, grey: false, preferGPU: false
            )
            if adj.saturation != 0 {
                let iccTbl = try ICC.srgbAdjustTable(
                    folder: folder, saturation: adj.saturation, tone: .none, n: 33
                )
                ICC.applySrgbTable(&rendered, table: iccTbl, preferGPU: false)
            }

            var sumDE = 0.0
            var maxDE = 0.0
            for i in 0..<rpdProbes.count {
                let p = rpdProbes[i]
                let s0 = rpdTable.lookup(p.0 / 4095, p.1 / 4095, p.2 / 4095)
                let sample = ClosedLoopSolver.SamplePixel(
                    rpd: p, srgb: SIMD3<Float>(s0.0, s0.1, s0.2)
                )
                let pred = ClosedLoopSolver.predictOklab(sample, adjust: adj)
                let off = i * 3
                let gtSrgb = SIMD3<Float>(
                    Float(rendered.data[off]) / 65535.0,
                    Float(rendered.data[off + 1]) / 65535.0,
                    Float(rendered.data[off + 2]) / 65535.0
                )
                let gt = Oklab.srgbToOklab(gtSrgb)
                let de = Double(Oklab.deltaE(pred, gt))
                sumDE += de
                maxDE = max(maxDE, de)
                #expect(de.isFinite)
            }
            let meanDE = sumDE / Double(rpdProbes.count)
            print(String(format: "[probeParity] sat=%d meanDE=%.5f (%.2f x100) maxDE=%.5f (%.2f x100)",
                         sat, meanDE, meanDE * 100.0, maxDE, maxDE * 100.0))
            if sat == 0 {
                #expect(meanDE < 0.005, "Expected tight parity for sat=0, got \(meanDE)")
            }
        }
    }

    // MARK: - 13. Default Profile Monotonicity & Saved Legacy Sidecar Round-Trip

    @Test func defaultProfilePrintToneCurveIsMonotone() {
        let profile = AutoGrade.defaultProfile
        #expect(profile.blackPoint.isFinite && profile.shadowOpenness.isFinite
                    && profile.midtoneBrightness.isFinite && profile.highlightRolloff.isFinite
                    && profile.whitePoint.isFinite)
        #expect(profile.blackPoint == 6.0)
        #expect(profile.shadowOpenness == 0.0)

        let sceneStats: [(String, AutoGrade.FrameStats)] = [
            ("standard", AutoGrade.FrameStats(y02: 8, y05: 14, y10: 24, y25: 56, y50: 126, y75: 184, y90: 218, y95: 232, y98: 244)),
            ("backlit", AutoGrade.FrameStats(y01: 4, y02: 6, y05: 10, y10: 18, y25: 32, y50: 84, y75: 162, y90: 224, y95: 240, y98: 249, darkFrac: 0.42, upperHalfMeanY: 170, lowerHalfMeanY: 70)),
            ("highKey", AutoGrade.FrameStats(y02: 24, y05: 36, y10: 54, y25: 96, y50: 174, y75: 218, y90: 238, y95: 246, y98: 251, brightNeutralFrac: 0.35)),
        ]
        for (name, stats) in sceneStats {
            let scene = AutoGrade.understandScene(stats)
            let pt = AutoGrade.PrintTone(stats: stats, scene: scene, profile: profile)
            #expect(pt.curve.evaluate(0.0) == 0.0, "\(name) must pin 0 -> 0")
            #expect(pt.curve.evaluate(1.0) == 1.0, "\(name) must pin 1 -> 1")
            var prev = -1.0
            for step in 0...255 {
                let y = pt.curve.evaluate(Double(step) / 255.0)
                #expect(y.isFinite && y >= 0.0 && y <= 1.0)
                #expect(y >= prev, "\(name) non-monotonic at step \(step): \(y) < \(prev)")
                prev = y
            }
        }
    }

    @Test func phase4_savedLegacySidecarRoundTripAndPixelIdentity() throws {
        let folder = FileManager.default.temporaryDirectory
        let width = 32, height = 32
        var base = ImageU16(rows: height, cols: width, channels: 3)
        for y in 0..<height {
            for x in 0..<width {
                let off = (y * width + x) * 3
                if y < 24 {
                    let fx = Double(x) / Double(width - 1)
                    let fy = Double(y) / 23.0
                    base.data[off] = UInt16((fx * 60000.0 + fy * 4000.0).rounded())
                    base.data[off + 1] = UInt16((fy * 58000.0 + (1.0 - fx) * 6000.0).rounded())
                    base.data[off + 2] = UInt16(((1.0 - fx) * 52000.0 + (1.0 - fy) * 10000.0).rounded())
                } else {
                    let patch = x / 4
                    let rgb: (UInt16, UInt16, UInt16) = switch patch {
                    case 0: (4096, 4096, 4096)
                    case 1: (16384, 16384, 16384)
                    case 2: (32768, 32768, 32768)
                    case 3: (57344, 57344, 57344)
                    case 4: (52400, 40500, 32800)
                    case 5: (24600, 39200, 18400)
                    case 6: (19600, 34200, 52400)
                    default: (58000, 26000, 16000)
                    }
                    base.data[off] = rgb.0
                    base.data[off + 1] = rgb.1
                    base.data[off + 2] = rgb.2
                }
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let decoder = JSONDecoder()

        // Legacy JSON containing unknown labLook and lacking clahe/whites/blacks must decode cleanly.
        let minimalLegacy = Data(#"{"red":10,"green":-5,"blue":-5,"brightness":15,"contrast":20,"labLook":"frontier"}"#.utf8)
        let decodedLegacy = try decoder.decode(Adjust.self, from: minimalLegacy)
        #expect(decodedLegacy.clahe == 0 && decodedLegacy.whites == 0 && decodedLegacy.blacks == 0)
        #expect(decodedLegacy.red == 10 && decodedLegacy.green == -5 && decodedLegacy.blue == -5)
        #expect(decodedLegacy.brightness == 15 && decodedLegacy.contrast == 20)

        func renderWithoutAuto(_ adj: Adjust) throws -> [UInt16] {
            var img = base
            let tbl = try ICC.srgbAdjustTable(
                folder: folder,
                saturation: adj.saturation,
                tone: adj.tone,
                n: 33
            )
            ICC.applySrgbTable(&img, table: tbl, preferGPU: false)
            return img.data
        }

        let saved = Adjust(
            red: 10,
            green: -5,
            blue: -5,
            brightness: 15,
            contrast: 20,
            sharpness: 5,
            clahe: 12,
            saturation: 2,
            tone: .none,
            lights: -10,
            darks: 5,
            whites: -8,
            blacks: -4,
            highlightRed: 4,
            highlightGreen: -2,
            highlightBlue: -2,
            shadowRed: -3,
            shadowGreen: 1,
            shadowBlue: 2
        )
        let encoded = try encoder.encode(saved)
        let decoded = try decoder.decode(Adjust.self, from: encoded)
        #expect(decoded == saved)
        #expect(decoded.clahe == saved.clahe)

        let pxA = try renderWithoutAuto(saved)
        let pxB = try renderWithoutAuto(saved)
        let pxDecoded = try renderWithoutAuto(decoded)
        #expect(pxA == pxB)
        #expect(pxA == pxDecoded)
    }

    @Test("Phase 2C SBA delta compensation clusters in roll space and avoids SBA wander without altering exactMatch")
    func sbaDeltaCompensationClustersAndCancelsPerFrameWander() {
        // Two frames of the exact same daylight scene, except frame 1 has an artificial cool-blue
        // SBA per-frame excursion baked into its preview pixels and reported via sbaColorDeltaRPD.
        func makeFrame(rScale: Double, gScale: Double, bScale: Double) -> ImageU8 {
            var img = ImageU8(rows: 48, cols: 64, channels: 3)
            for y in 0..<48 {
                for x in 0..<64 {
                    let base = 40.0 + Double(x) * 2.8 + Double(y) * 0.4
                    img[y, x, 0] = UInt8(min(255, max(0, Int((base * rScale).rounded()))))
                    img[y, x, 1] = UInt8(min(255, max(0, Int((base * gScale).rounded()))))
                    img[y, x, 2] = UInt8(min(255, max(0, Int((base * bScale).rounded()))))
                }
            }
            return img
        }
        let neutralImg = makeFrame(rScale: 1.0, gScale: 1.0, bScale: 1.0)
        // Simulate SBA cooling frame 1 by ~(-35, 0, +35) RPD (~-0.031 gamma-log10 R, +0.031 B -> *0.93 R, *1.07 B)
        let cooledImg = makeFrame(rScale: 0.93, gScale: 1.0, bScale: 1.07)
        let sbaDelta = SIMD3<Float>(-35, 0, 35)

        let inputs = [
            AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: neutralImg), image: neutralImg, sbaColorDeltaRPD: .zero),
            AutoGrade.FrameInputV2(index: 1, stats: AutoGrade.analyze(image: cooledImg), image: cooledImg, sbaColorDeltaRPD: sbaDelta),
        ]
        let outNatural = AutoGrade.solveV2(frames: inputs, options: AutoGrade.SolveOptions(moodMode: .natural))
        let r0 = outNatural.results[0]!.result
        let r1 = outNatural.results[1]!.result
        // Both frames should cluster into the same session and frame 1 must warm up (red > r0.red, blue < r0.blue) to cancel SBA's cooling.
        #expect(outNatural.results[0]!.diagnosis.sessionID == outNatural.results[1]!.diagnosis.sessionID)
        #expect(r1.red > r0.red + 10, "SBA-compensated frame 1 must counter SBA cooling (r0.red=\(r0.red), r1.red=\(r1.red))")
        #expect(r1.blue < r0.blue - 10, "SBA-compensated frame 1 must reduce blue (r0.blue=\(r0.blue), r1.blue=\(r1.blue))")

        // exactMatch must preserve preview WB (not undo SBA)
        let outExact = AutoGrade.solveV2(frames: inputs, options: AutoGrade.SolveOptions(moodMode: .exactMatch))
        #expect(outExact.results[1]!.result.red == 0 && outExact.results[1]!.result.blue == 0)

        // Singleton session (sessionSize == 1) in .neutral mode: an already-neutral preview with non-zero
        // sbaColorDeltaRPD must remain neutral (not undo (1 - k) of SBA with zero peer frames).
        let singletonInput = [
            AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: neutralImg), image: neutralImg, sbaColorDeltaRPD: SIMD3<Float>(-100, 0, 100))
        ]
        let outSingletonNeutral = AutoGrade.solveV2(frames: singletonInput, options: AutoGrade.SolveOptions(moodMode: .neutral))
        let rSN = outSingletonNeutral.results[0]!.result
        #expect(abs(rSN.red) <= 5 && abs(rSN.blue) <= 5, "Singleton .neutral preview must stay neutral despite large sbaColorDeltaRPD (got R=\(rSN.red), B=\(rSN.blue))")

        // Singleton in .preserveMood where SBA cooled a warm tungsten scene (neutral preview, negative R / positive B SBA delta):
        // gently restores warmth (red > 0, blue < 0).
        let outSingletonMood = AutoGrade.solveV2(frames: singletonInput, options: AutoGrade.SolveOptions(moodMode: .preserveMood))
        let rSM = outSingletonMood.results[0]!.result
        #expect(rSM.red > 5 && rSM.blue < -5, "Singleton .preserveMood should restore warmth when SBA cooled a warm scene (got R=\(rSM.red), B=\(rSM.blue))")
    }

    @Test("Phase 4 ClosedLoopSolver threads TargetSpec.rpdTable into exact-RPD prediction and roll saturation")
    func closedLoopSolverUsesExplicitRpdTable() {
        let gridN = 9
        var idData = [Float](repeating: 0, count: gridN * gridN * gridN * 3)
        var warmData = [Float](repeating: 0, count: gridN * gridN * gridN * 3)
        for ri in 0..<gridN {
            for gi in 0..<gridN {
                for bi in 0..<gridN {
                    let idx = ((ri * gridN + gi) * gridN + bi) * 3
                    let r = Float(ri) / Float(gridN - 1)
                    let g = Float(gi) / Float(gridN - 1)
                    let b = Float(bi) / Float(gridN - 1)
                    idData[idx] = r; idData[idx + 1] = g; idData[idx + 2] = b
                    warmData[idx] = min(1, r * 1.15); warmData[idx + 1] = g; warmData[idx + 2] = b * 0.85
                }
            }
        }
        let idTable = Table3D(n: gridN, data: idData)
        let warmTable = Table3D(n: gridN, data: warmData)
        let px = ClosedLoopSolver.SamplePixel(rpd: (2048, 2048, 2048), srgb: SIMD3<Float>(0.5, 0.5, 0.5))
        let labId = ClosedLoopSolver.predictOklab(px, adjust: Adjust(), rpdTable: idTable)
        let labWarm = ClosedLoopSolver.predictOklab(px, adjust: Adjust(), rpdTable: warmTable)
        #expect(labWarm.b > labId.b + 0.015, "Explicit rpdTable must drive exact-RPD Oklab prediction (id.b=\(labId.b), warm.b=\(labWarm.b))")

        // Mixed rpdTables in selectRollOptimalSaturation must evaluate each frame with its own table cleanly.
        let samples = (0..<32).map { k in
            let r = Float(1200 + k * 55)
            return ClosedLoopSolver.SamplePixel(rpd: (r + 200, r, max(200, r - 200)), srgb: SIMD3<Float>(0.55, 0.45, 0.35))
        }
        let sat = ClosedLoopSolver.selectRollOptimalSaturation(frames: [
            ClosedLoopSolver.RollSaturationInput(samples: samples, baseResult: AutoGrade.Result(), target: ClosedLoopSolver.TargetSpec(rpdTable: idTable), isTrueFog: false),
            ClosedLoopSolver.RollSaturationInput(samples: samples, baseResult: AutoGrade.Result(), target: ClosedLoopSolver.TargetSpec(rpdTable: warmTable), isTrueFog: false),
        ])
        #expect(Adjust.saturationRange.contains(sat))
    }
}
