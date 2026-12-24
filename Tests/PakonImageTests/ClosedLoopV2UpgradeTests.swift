import Foundation
import simd
import Testing
@testable import PakonImageCore
@testable import PakonImageContracts
@testable import PakonImageColour
@testable import PakonImageAutoGrade

@Suite("ClosedLoop V2 Upgrade Tests")
struct ClosedLoopV2UpgradeTests {

    private func shadowSpacing(_ result: AutoGrade.Result, low: Float, high: Float) -> Float {
        let adjust = Adjust(
            red: result.red, green: result.green, blue: result.blue,
            brightness: result.brightness, contrast: result.contrast, saturation: result.saturation,
            lights: result.lights, darks: result.darks, whites: result.whites, blacks: result.blacks,
            highlightRed: result.highlightRed, highlightGreen: result.highlightGreen,
            highlightBlue: result.highlightBlue, shadowRed: result.shadowRed,
            shadowGreen: result.shadowGreen, shadowBlue: result.shadowBlue
        )
        func lightness(_ code: Float) -> Float {
            ClosedLoopSolver.predictOklab(.init(srgb: SIMD3(repeating: code / 255)), adjust: adjust).L
        }
        return lightness(high) - lightness(low)
    }

    @Test("Forward model parity with real rpd.srgb52.u8 LUT")
    func forwardModelParityWithRealLut() throws {
        let rpdTable = try ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)

        // Representative post-PFD RPD patches covering shadows, mids, highlights, skin, foliage, sky.
        let rpdPatches: [(Float, Float, Float)] = [
            (720, 720, 720),     // deep shadow
            (1050, 1050, 1050),  // shadow neutral
            (1380, 1380, 1380),  // mid neutral
            (1720, 1720, 1720),  // upper mid
            (2050, 2050, 2050),  // highlight
            (2280, 2280, 2280),  // near-clip highlight
            (1680, 1460, 1280),  // warm skin-like
            (1260, 1520, 1180),  // foliage-like
            (1320, 1560, 1860),  // sky-like
            (1820, 1320, 1180),  // warm terracotta
            (1200, 1240, 1580),  // cool slate
            (1500, 1500, 1340),  // warm cream
        ]

        let cols = rpdPatches.count
        let rows = 1
        var postPfd: [Float] = []
        postPfd.reserveCapacity(cols * 3)
        for p in rpdPatches {
            postPfd.append(p.0)
            postPfd.append(p.1)
            postPfd.append(p.2)
        }

        let adjust = Adjust(
            red: 12, green: -6, blue: -6,
            brightness: 15, contrast: 20, sharpness: 0,
            saturation: 0, tone: .none,
            lights: -10, darks: 15, whites: -8, blacks: 6
        )

        // Render via the exact production RPD -> LUT path.
        let renderedU16 = Colour.renderFromPostPfdBase(
            postPfd: postPfd,
            rows: rows,
            cols: cols,
            table: rpdTable,
            adj: adjust,
            grey: false,
            preferGPU: false
        )

        // Verify raw LUT parity (proves cachedRpdTable loaded non-nil inside ClosedLoopSolver).
        var rawDeltaESum: Double = 0
        for i in 0..<cols {
            let p = rpdPatches[i]
            let s0 = rpdTable.lookup(p.0 / 4095.0, p.1 / 4095.0, p.2 / 4095.0)
            let sample = ClosedLoopSolver.SamplePixel(
                rpd: p,
                srgb: SIMD3<Float>(s0.0, s0.1, s0.2)
            )
            let pred = ClosedLoopSolver.predictOklab(sample, adjust: adjust)

            let off = i * 3
            let gtSrgb = SIMD3<Float>(
                Float(renderedU16.data[off]) / 65535.0,
                Float(renderedU16.data[off + 1]) / 65535.0,
                Float(renderedU16.data[off + 2]) / 65535.0
            )
            let gtLab = Oklab.linearToOklab(Oklab.srgbToLinear(gtSrgb))
            rawDeltaESum += Double(Oklab.deltaE(pred, gtLab))
        }
        let rawMeanDE = rawDeltaESum / Double(cols)
        #expect(rawMeanDE < 0.005, "Expected near-exact LUT parity, got mean ΔE OK = \(rawMeanDE)")
    }

    @Test("Highlight headroom recovery sees exact pre-LUT RPD difference on clipped sRGB pixels")
    func highlightHeadroomRecoveryWithExactRpd() {
        let rows = 32
        let cols = 32
        let pixelCount = rows * cols

        // Identical sRGB image where highlights are clipped to 255 in both frames.
        var u8Data = [UInt8](repeating: 0, count: pixelCount * 3)
        var rpdLow = [Float](repeating: 0, count: pixelCount * 3)
        var rpdHigh = [Float](repeating: 0, count: pixelCount * 3)

        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                if x < cols / 2 {
                    // Midtone anchor
                    u8Data[off] = 128; u8Data[off + 1] = 128; u8Data[off + 2] = 128
                    rpdLow[off] = 1400; rpdLow[off + 1] = 1400; rpdLow[off + 2] = 1400
                    rpdHigh[off] = 1400; rpdHigh[off + 1] = 1400; rpdHigh[off + 2] = 1400
                } else {
                    // Clipped white in sRGB, different true RPD headroom
                    u8Data[off] = 255; u8Data[off + 1] = 255; u8Data[off + 2] = 255
                    rpdLow[off] = 2450; rpdLow[off + 1] = 2450; rpdLow[off + 2] = 2450
                    rpdHigh[off] = 2900; rpdHigh[off + 1] = 2900; rpdHigh[off + 2] = 2900
                }
            }
        }

        let img = ImageU8(rows: rows, cols: cols, channels: 3, data: u8Data)
        let f32Low = ImageF32(rows: rows, cols: cols, channels: 3, data: rpdLow)
        let f32High = ImageF32(rows: rows, cols: cols, channels: 3, data: rpdHigh)

        let samplesLow = ClosedLoopSolver.samplePixels(from: img, postPfdRpd: f32Low)
        let samplesHigh = ClosedLoopSolver.samplePixels(from: img, postPfdRpd: f32High)
        #expect(!samplesLow.isEmpty)
        #expect(samplesLow.allSatisfy { $0.hasExactRpd })
        #expect(samplesHigh.allSatisfy { $0.hasExactRpd })
        #expect(samplesLow.count == samplesHigh.count
                    && zip(samplesLow, samplesHigh).allSatisfy { $0.srgb == $1.srgb },
                "Changing only exact RPD must preserve paired sampled image coordinates")

        // Verify the solver sees higher highlight luminance on RPD=2900 when pulled down vs RPD=2450.
        let sample2450 = ClosedLoopSolver.SamplePixel(rpd: (2450, 2450, 2450), srgb: SIMD3<Float>(1, 1, 1))
        let sample2900 = ClosedLoopSolver.SamplePixel(rpd: (2900, 2900, 2900), srgb: SIMD3<Float>(1, 1, 1))
        let pullDown = Adjust(brightness: -60, whites: -120)
        let l2450 = ClosedLoopSolver.predictOklab(sample2450, adjust: pullDown).L
        let l2900 = ClosedLoopSolver.predictOklab(sample2900, adjust: pullDown).L
        #expect(l2900 > l2450, "Expected RPD=2900 to remain brighter than RPD=2450 under identical pull-down (got \(l2900) vs \(l2450))")

        let target = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.54,
            targetWhiteL: 0.92,
            targetBlackL: 0.08,
            targetHighL: 0.86,
            targetShadowL: 0.36,
            maxToneDeltaFromInitial: 120
        )
        // Start from a bounded warm-start highlight recovery (as in AutoGradeV2) so the LUT knee
        // is within coordinate-descent reach on RPD=2900.
        let warmStart = AutoGrade.Result(lights: -180, whites: -220)
        let solLow = ClosedLoopSolver.solve(samples: samplesLow, initial: warmStart, target: target)
        let solHigh = ClosedLoopSolver.solve(samples: samplesHigh, initial: warmStart, target: target)

        let highlightPullLow = solLow.result.whites + solLow.result.lights
        let highlightPullHigh = solHigh.result.whites + solHigh.result.lights
        #expect(
            solHigh.result != solLow.result,
            "Expected solver to differentiate clipped sRGB=255 frames using exact pre-LUT RPD (both got \(solHigh.result))"
        )
        #expect(
            solHigh.result.whites < 0 || solHigh.result.lights < 0,
            "Expected highlight pull-down on RPD=2900 (got whites=\(solHigh.result.whites), lights=\(solHigh.result.lights))"
        )
        #expect(
            highlightPullLow < 0 && highlightPullHigh < 0,
            "Expected negative highlight pull on both frames (got low=\(highlightPullLow), high=\(highlightPullHigh))"
        )
    }

    @Test("Backlit subject priority exposure lifts subject L when subjectMinL is active")
    func backlitSubjectPriorityExposure() {
        var samples: [ClosedLoopSolver.SamplePixel] = []
        // Dark backlit subject (L ≈ 0.25)
        let darkSubj = SIMD3<Float>(0.16, 0.16, 0.16)
        for _ in 0..<20 {
            samples.append(ClosedLoopSolver.SamplePixel(
                srgb: darkSubj,
                weight: 1.5,
                skinWeight: 0.0,
                subjectWeight: 1.0,
                skyWeight: 0.0
            ))
        }
        // Bright surround (L ≈ 0.90)
        let brightBg = SIMD3<Float>(0.88, 0.88, 0.88)
        for _ in 0..<40 {
            samples.append(ClosedLoopSolver.SamplePixel(
                srgb: brightBg,
                weight: 1.0,
                skinWeight: 0.0,
                subjectWeight: 0.0,
                skyWeight: 0.0
            ))
        }

        let targetNoFloor = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.56,
            targetWhiteL: 0.92,
            targetBlackL: 0.10,
            targetHighL: 0.90,
            targetShadowL: 0.26,
            subjectMinL: 0.0,
            subjectMaxL: 0.88
        )
        let targetWithFloor = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.56,
            targetWhiteL: 0.92,
            targetBlackL: 0.10,
            targetHighL: 0.90,
            targetShadowL: 0.26,
            subjectMinL: 0.44,
            subjectMaxL: 0.88
        )

        let solNoFloor = ClosedLoopSolver.solve(samples: samples, target: targetNoFloor)
        let solWithFloor = ClosedLoopSolver.solve(samples: samples, target: targetWithFloor)

        let liftNoFloor = solNoFloor.result.brightness + solNoFloor.result.darks
        let liftWithFloor = solWithFloor.result.brightness + solWithFloor.result.darks
        #expect(
            liftWithFloor > liftNoFloor,
            "Expected subjectMinL=0.44 to lift brightness/darks more than 0.0 (got \(liftWithFloor) vs \(liftNoFloor))"
        )
    }

    @Test("Oversaturated frame selects negative saturation when minSaturation allows it")
    func oversaturatedFrameSelectsNegativeSaturation() {
        var samples: [ClosedLoopSolver.SamplePixel] = []
        // Strongly saturated midtones with preSatC85 > 0.21
        let vividRed = SIMD3<Float>(0.92, 0.18, 0.12)
        let vividGreen = SIMD3<Float>(0.15, 0.88, 0.22)
        let vividOrange = SIMD3<Float>(0.95, 0.45, 0.08)
        let midNeutral = SIMD3<Float>(0.50, 0.50, 0.50)

        for _ in 0..<12 {
            samples.append(ClosedLoopSolver.SamplePixel(srgb: vividRed, skinWeight: 0.0, skyWeight: 0.0))
            samples.append(ClosedLoopSolver.SamplePixel(srgb: vividGreen, skinWeight: 0.0, skyWeight: 0.0))
            samples.append(ClosedLoopSolver.SamplePixel(srgb: vividOrange, skinWeight: 0.0, skyWeight: 0.0))
            samples.append(ClosedLoopSolver.SamplePixel(srgb: midNeutral, skinWeight: 0.0, skyWeight: 0.0))
        }

        let target = ClosedLoopSolver.TargetSpec(
            targetChroma85: 0.14,
            preferredSaturation: 0,
            minSaturation: -1,
            maxSaturation: 2
        )
        let sol = ClosedLoopSolver.solve(samples: samples, target: target)
        #expect(
            sol.result.saturation == -1,
            "Expected oversaturated frame to select saturation == -1, got \(sol.result.saturation)"
        )

        // When the caller explicitly constrains minSaturation > 0 on an oversaturated frame,
        // selectOptimalSaturation must honor the range lower bound instead of returning 0.
        let forcedTarget = ClosedLoopSolver.TargetSpec(
            targetChroma85: 0.14,
            preferredSaturation: 2,
            minSaturation: 2,
            maxSaturation: 2
        )
        let forcedSol = ClosedLoopSolver.solve(samples: samples, target: forcedTarget)
        #expect(
            forcedSol.result.saturation == 2,
            "Expected oversaturated frame with minSaturation: 2, maxSaturation: 2 to respect saturation == 2, got \(forcedSol.result.saturation)"
        )
    }

    @Test("Post-saturation tone polish compensates Helmholtz-Kohlrausch midtone darkening")
    func postSatTonePolishCompensatesHKDarkening() {
        var samples: [ClosedLoopSolver.SamplePixel] = []
        // Rich midtone colors near targetMidL where +2 vibrance/saturation noticeably shifts perceived L.
        let patches: [SIMD3<Float>] = [
            SIMD3<Float>(0.76, 0.34, 0.22),
            SIMD3<Float>(0.24, 0.58, 0.72),
            SIMD3<Float>(0.36, 0.62, 0.28),
            SIMD3<Float>(0.68, 0.54, 0.22),
            SIMD3<Float>(0.54, 0.34, 0.62),
            SIMD3<Float>(0.48, 0.48, 0.48),
        ]
        for _ in 0..<8 {
            for p in patches {
                samples.append(ClosedLoopSolver.SamplePixel(srgb: p, skinWeight: 0.0, skyWeight: 0.0))
            }
        }

        let targetNoPolish = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.56,
            targetWhiteL: 0.85,
            targetBlackL: 0.25,
            targetHighL: 0.72,
            targetShadowL: 0.48,
            preferredSaturation: 2,
            minSaturation: 2,
            maxSaturation: 2,
            allowPostSatTonePolish: false,
            targetUpperMidL: 0.68
        )
        let targetWithPolish = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.56,
            targetWhiteL: 0.85,
            targetBlackL: 0.25,
            targetHighL: 0.72,
            targetShadowL: 0.48,
            preferredSaturation: 2,
            minSaturation: 2,
            maxSaturation: 2,
            allowPostSatTonePolish: true,
            targetUpperMidL: 0.68
        )

        let solNoPolish = ClosedLoopSolver.solve(samples: samples, target: targetNoPolish)
        let solWithPolish = ClosedLoopSolver.solve(samples: samples, target: targetWithPolish)

        #expect(solNoPolish.result.saturation == 2)
        #expect(solWithPolish.result.saturation == 2)
        func renderedPostSatToneObjective(_ result: AutoGrade.Result) -> Double {
            let adjust = Adjust(brightness: result.brightness, contrast: result.contrast,
                                saturation: result.saturation,
                                lights: result.lights, darks: result.darks,
                                whites: result.whites, blacks: result.blacks)
            let predicted = samples.map { ClosedLoopSolver.predictOklab($0, adjust: adjust).L }.sorted()
            func percentile(_ p: Float) -> Float {
                let x = min(max(p / 100, 0), 1) * Float(predicted.count - 1)
                let lo = Int(x), hi = min(predicted.count - 1, lo + 1)
                return predicted[lo] + (x - Float(lo)) * (predicted[hi] - predicted[lo])
            }
            // Match the solver's tone loss: p50/p98/p02/p95/p25 targets and
            // explicit gamut and newly crushed shadow penalties after saturation.
            let p02 = percentile(2), p25 = percentile(25), p50 = percentile(50)
            let p75 = percentile(75), p95 = percentile(95), p98 = percentile(98)
            let tone = 2.6 * pow(Double(p50 - 0.56), 2)
                + 2.4 * pow(Double(p98 - 0.85), 2)
                + 2.2 * pow(Double(p02 - 0.25), 2)
                + 1.3 * pow(Double(p95 - 0.72), 2)
                + 1.1 * pow(Double(p25 - 0.48), 2)
                + 0.9 * pow(Double(p75 - 0.68), 2)
            let protection = samples.reduce(0.0) { sum, sample in
                let lab = ClosedLoopSolver.predictOklab(sample, adjust: adjust)
                let linear = Oklab.oklabToLinear(lab)
                let outOfGamut = Oklab.isInSrgbGamut(linear, epsilon: 1e-3) ? 0.0 : 0.30
                let crushed = lab.L < 0.016 && sample.oklab.L > 0.065 ? 8 * pow(Double(0.016 - lab.L), 2) : 0
                return sum + outOfGamut + crushed
            } / Double(samples.count)
            return tone + protection
        }
        let errorNoPolish = renderedPostSatToneObjective(solNoPolish.result)
        let errorWithPolish = renderedPostSatToneObjective(solWithPolish.result)
        #expect(errorWithPolish < errorNoPolish,
                "Post-saturation polish should reduce the solver's rendered post-sat tone objective (p50/p98/p02/p95/p25 targets plus gamut and crush penalties: \(errorWithPolish) vs \(errorNoPolish))")
    }

    @Test("Backlit silhouette protects exact-RPD highlights from deeper clipping")
    func backlitSilhouetteProtectsExactRpdHighlights() throws {
        let rpdTable = try ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)
        var samples: [ClosedLoopSolver.SamplePixel] = []

        // Dark silhouette pixels (RPD ≈ 900)
        let darkRpd: (Float, Float, Float) = (900, 900, 900)
        let darkS0 = rpdTable.lookup(darkRpd.0 / 4095.0, darkRpd.1 / 4095.0, darkRpd.2 / 4095.0)
        for _ in 0..<24 {
            samples.append(ClosedLoopSolver.SamplePixel(
                rpd: darkRpd,
                srgb: SIMD3<Float>(darkS0.0, darkS0.1, darkS0.2),
                weight: 1.0,
                skinWeight: 0.0,
                subjectWeight: 0.0,
                skyWeight: 0.0
            ))
        }

        // Bright sky / highlight pixels spanning RPD 2280...2380
        let brightRpds: [(Float, Float, Float)] = [
            (2280, 2280, 2280),
            (2310, 2310, 2310),
            (2340, 2340, 2340),
            (2380, 2380, 2380),
        ]
        for rpd in brightRpds {
            let s0 = rpdTable.lookup(rpd.0 / 4095.0, rpd.1 / 4095.0, rpd.2 / 4095.0)
            for _ in 0..<6 {
                samples.append(ClosedLoopSolver.SamplePixel(
                    rpd: rpd,
                    srgb: SIMD3<Float>(s0.0, s0.1, s0.2),
                    weight: 1.0,
                    skinWeight: 0.0,
                    subjectWeight: 0.0,
                    skyWeight: 1.0
                ))
            }
        }

        #expect(samples.allSatisfy { $0.hasExactRpd })

        let target = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.42,
            targetWhiteL: 0.94,
            targetBlackL: 0.08,
            targetHighL: 0.90,
            targetShadowL: 0.22
        )
        let sol = ClosedLoopSolver.solve(samples: samples, target: target)
        #expect(
            sol.result.brightness < 150,
            "Expected highlight knee to prevent slamming brightness >= 150 (got \(sol.result.brightness))"
        )

        let hottest = brightRpds.last!
        let origMaxRpd = max(hottest.0, max(hottest.1, hottest.2))
        let adj = Adjust(
            red: sol.result.red,
            green: sol.result.green,
            blue: sol.result.blue,
            brightness: sol.result.brightness,
            contrast: sol.result.contrast,
            sharpness: 0,
            saturation: sol.result.saturation,
            tone: .none,
            lights: sol.result.lights,
            darks: sol.result.darks,
            whites: sol.result.whites,
            blacks: sol.result.blacks
        )
        let rpdOut = Oklab.applyRpdUser(
            hottest,
            contrastSlope: adj.contrastSlope,
            offsets: adj.offsets,
            zone: adj.zoneAdjust
        )
        let predMaxRpd = max(rpdOut.0, max(rpdOut.1, rpdOut.2))
        #expect(
            predMaxRpd <= origMaxRpd + 20.0,
            "Expected hottest exact-RPD pixel not to clip deeper (orig=\(origMaxRpd), pred=\(predMaxRpd), result=\(sol.result))"
        )
    }

    @Test("Blue sky at gamut edge does not kill saturation on muted midtones")
    func blueSkyAtGamutEdgeDoesNotKillSaturation() {
        var samples: [ClosedLoopSolver.SamplePixel] = []
        // 30% bright cyan-blue sky right at sRGB gamut edge (real harsh Ektar sky)
        let sky = SIMD3<Float>(0.01, 0.72, 0.94)
        for _ in 0..<30 {
            samples.append(ClosedLoopSolver.SamplePixel(
                srgb: sky,
                weight: 1.0,
                skinWeight: 0.0,
                subjectWeight: 0.0,
                skyWeight: 1.0
            ))
        }
        // 70% muted midtones (Oklab chroma ≈ 0.08)
        let mutedPatches: [SIMD3<Float>] = [
            SIMD3<Float>(0.58, 0.48, 0.36),
            SIMD3<Float>(0.42, 0.52, 0.38),
            SIMD3<Float>(0.54, 0.50, 0.40),
            SIMD3<Float>(0.48, 0.46, 0.42),
            SIMD3<Float>(0.62, 0.52, 0.42),
        ]
        for i in 0..<70 {
            samples.append(ClosedLoopSolver.SamplePixel(
                srgb: mutedPatches[i % mutedPatches.count],
                weight: 1.0,
                skinWeight: 0.0,
                subjectWeight: 0.0,
                skyWeight: 0.0
            ))
        }

        let target = ClosedLoopSolver.TargetSpec(
            targetChroma85: 0.16,
            preferredSaturation: 2,
            minSaturation: -1,
            maxSaturation: 2,
            maxToneDeltaFromInitial: 0
        )
        let sol = ClosedLoopSolver.solve(samples: samples, target: target)
        #expect(
            sol.result.saturation >= 1,
            "Expected blue sky at gamut edge not to kill saturation (got saturation=\(sol.result.saturation))"
        )
    }

    @Test("Golden daylight does not push green while green cast still gets full magenta correction")
    func goldenDaylightDoesNotPushGreenWhileGreenCastGetsFullCorrection() {
        let rows = 64
        let cols = 64

        // Frame 1: Warm golden foliage + cool blue sky + neutral bright clouds
        var goldenData = [UInt8](repeating: 0, count: rows * cols * 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                if y < rows / 3 {
                    if x < cols / 4 {
                        // Neutral bright cloud anchor
                        goldenData[off] = 228; goldenData[off + 1] = 228; goldenData[off + 2] = 226
                    } else {
                        // Cool blue sky
                        goldenData[off] = 95; goldenData[off + 1] = 165; goldenData[off + 2] = 228
                    }
                } else if y < (rows * 2) / 3 {
                    // Warm golden foliage (R > G > B)
                    goldenData[off] = 178; goldenData[off + 1] = 142; goldenData[off + 2] = 74
                } else {
                    // Shaded warm-neutral stone/earth
                    goldenData[off] = 128; goldenData[off + 1] = 122; goldenData[off + 2] = 112
                }
            }
        }
        let goldenImg = ImageU8(rows: rows, cols: cols, channels: 3, data: goldenData)
        let goldenOut = AutoGrade.solveV2(
            images: [(index: 0, image: goldenImg, semantic: nil)],
            options: AutoGrade.SolveOptions()
        )
        let goldenRes = goldenOut.results[0]!.result
        #expect(
            !(goldenRes.green >= 10 && goldenRes.red <= -10),
            "Golden daylight should not push strong green/cyan shift (got R=\(goldenRes.red), G=\(goldenRes.green), B=\(goldenRes.blue))"
        )

        // Frame 2: Clear green-cast daylight scene (G > R, G > B)
        var greenCastData = [UInt8](repeating: 0, count: rows * cols * 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                if y < rows / 3 {
                    // Slightly green-shifted bright highlight/cloud
                    greenCastData[off] = 188; greenCastData[off + 1] = 226; greenCastData[off + 2] = 192
                } else if y < (rows * 2) / 3 {
                    // Green-cast midtone
                    greenCastData[off] = 116; greenCastData[off + 1] = 164; greenCastData[off + 2] = 122
                } else {
                    // Green-cast dark tone
                    greenCastData[off] = 68; greenCastData[off + 1] = 104; greenCastData[off + 2] = 74
                }
            }
        }
        let greenCastImg = ImageU8(rows: rows, cols: cols, channels: 3, data: greenCastData)
        let greenCastOut = AutoGrade.solveV2(
            images: [(index: 0, image: greenCastImg, semantic: nil)],
            options: AutoGrade.SolveOptions()
        )
        let greenCastRes = greenCastOut.results[0]!.result
        #expect(
            greenCastRes.green <= -10,
            "Green-cast daylight scene must still get full magenta correction (got R=\(greenCastRes.red), G=\(greenCastRes.green), B=\(greenCastRes.blue))"
        )
    }

    @Test("Midday blue sky with magenta-warm concrete and yellow-green highlight gets full neutralization")
    func middayBlueSkyMagentaConcreteGetsFullNeutralization() {
        let rows = 64
        let cols = 64
        var data = [UInt8](repeating: 0, count: rows * cols * 3)

        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                if y < 18 {
                    if x < 12 {
                        // Yellow-green sunlit highlight
                        data[off] = 228; data[off + 1] = 236; data[off + 2] = 200
                    } else {
                        // Sunlit blue sky
                        data[off] = 95; data[off + 1] = 165; data[off + 2] = 230
                    }
                } else {
                    // Warm-magenta sunlit concrete midtones (R > G > B, tint < 0, warm > 0)
                    data[off] = 162; data[off + 1] = 126; data[off + 2] = 118
                }
            }
        }

        let img = ImageU8(rows: rows, cols: cols, channels: 3, data: data)
        let out = AutoGrade.solveV2(
            images: [(index: 0, image: img, semantic: nil)],
            options: AutoGrade.SolveOptions()
        )
        let res = out.results[0]!.result
        #expect(
            res.red < 0 && res.green > 0 && res.blue > 0,
            "Expected magenta-warm concrete neutralization (R<0, G>0, B>0), got R=\(res.red), G=\(res.green), B=\(res.blue)"
        )
    }

    @Test("NLP dark foreground shadows curve to black without lift")
    func nlpDarkForegroundShadowsCurveToBlackWithoutLift() {
        let rows = 64
        let cols = 64
        var data = [UInt8](repeating: 0, count: rows * cols * 3)

        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                if y < 14 {
                    // Bright sunlit sky (y98 ~ 245)
                    data[off] = 244; data[off + 1] = 245; data[off + 2] = 246
                } else if y < 40 {
                    // Balanced midtone landscape
                    data[off] = 115; data[off + 1] = 118; data[off + 2] = 112
                } else {
                    // Dark backlit foreground (~37.5% dark, y25 ~ 25)
                    let v: UInt8 = (x % 2 == 0) ? 18 : 26
                    data[off] = v; data[off + 1] = v; data[off + 2] = v
                }
            }
        }

        let img = ImageU8(rows: rows, cols: cols, channels: 3, data: data)
        let out = AutoGrade.solveV2(
            images: [(index: 0, image: img, semantic: nil)],
            options: AutoGrade.SolveOptions()
        )
        let res = out.results[0]!.result
        #expect(res.blacks <= 0, "Expected dark foreground blacks <= 0, got \(res.blacks)")
        #expect(shadowSpacing(res, low: 18, high: 26) >= 0.8 * shadowSpacing(.init(), low: 18, high: 26))
        #expect(res.contrast >= -50 && res.contrast <= 50, "Expected contrast in -50...50, got \(res.contrast)")
    }

    @Test("Backlit dark non-face subjectMask does not lift shadows or slam NLP contrast")
    func backlitDarkNonFaceSubjectMaskStaysGrounded() {
        let rows = 64
        let cols = 96
        var data = [UInt8](repeating: 0, count: rows * cols * 3)
        var subjectMask = [Float](repeating: 0, count: rows * cols)
        var skyMask = [Float](repeating: 0, count: rows * cols)

        for y in 0..<rows {
            for x in 0..<cols {
                let idx = y * cols + x
                let off = idx * 3
                if y >= 22 && x < 28 {
                    // Black puffer jacket / dark hair silhouette facing away (no face)
                    let v: UInt8 = (x % 3 == 0) ? 16 : 28
                    data[off] = v; data[off + 1] = v; data[off + 2] = v
                    subjectMask[idx] = 1.0
                } else if y < 28 {
                    // Bright blue sky
                    data[off] = 85; data[off + 1] = 158; data[off + 2] = 225
                    skyMask[idx] = 1.0
                } else if y < 44 {
                    // Sunlit pale-cyan lake reflection (b > r + 8 && g > r + 6 && luma >= 90)
                    data[off] = 148; data[off + 1] = 176; data[off + 2] = 196
                } else {
                    // Neutral mid/dark water ripples
                    let base: UInt8 = (x % 2 == 0) ? 112 : 124
                    data[off] = base; data[off + 1] = base; data[off + 2] = base
                }
            }
        }

        let sem = AutoGrade.SemanticFrameContext(
            hasFaces: false,
            faceCount: 0,
            skinFraction: 0.0,
            subjectFraction: 0.19,
            skyFraction: 0.40,
            sceneTags: ["outdoor", "water"],
            skinMask: nil,
            subjectMask: subjectMask,
            skyMask: skyMask,
            maskWidth: cols,
            maskHeight: rows
        )
        let img = ImageU8(rows: rows, cols: cols, channels: 3, data: data)
        let out = AutoGrade.solveV2(
            images: [(index: 0, image: img, semantic: sem)],
            options: AutoGrade.SolveOptions(useClosedLoop: true, useSessionGraph: false)
        )
        let res = out.results[0]!.result
        #expect(res.blacks <= 0, "Expected non-face backlit silhouette blacks <= 0, got \(res.blacks)")
        #expect(res.contrast >= -50 && res.contrast <= 35,
                "Expected contrast bounded in -50...35 without Vision subject slam, got \(res.contrast)")
        #expect(res.brightness < 115,
                "Expected no massive grey-mud brightness lift on dark jacket silhouette, got \(res.brightness)")
        #expect(res.green >= 0,
                "Expected pale-cyan lake reflection excluded without spurious G < 0 magenta cast, got RGB=(\(res.red), \(res.green), \(res.blue))")
    }

    @Test("NLP preserves dark shadow detail while keeping blacks anchored and contrast restrained")
    func nlpPreservesShadowDetailWithAnchoredBlacks() {
        let rows = 64
        let cols = 64
        var data = [UInt8](repeating: 0, count: rows * cols * 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                let v: UInt8
                if y < 12 {
                    v = 18 // Slightly lifted black floor (~y02 = 18)
                } else if y < 24 {
                    v = UInt8(34 + (x % 16)) // Detailed dark shadow folds (y25 ~ 40)
                } else if y < 44 {
                    v = UInt8(118 + (x % 24)) // Midtones
                } else {
                    v = UInt8(218 + (x % 20)) // Highlights
                }
                data[off] = v; data[off + 1] = v; data[off + 2] = v
            }
        }
        let img = ImageU8(rows: rows, cols: cols, channels: 3, data: data)
        let out = AutoGrade.solveV2(
            images: [(index: 0, image: img, semantic: nil)],
            options: AutoGrade.SolveOptions(useClosedLoop: true, useSessionGraph: false)
        )
        let res = out.results[0]!.result
        #expect(res.blacks <= 0, "Expected blacks anchored (<= 0) on lifted floor, got \(res.blacks)")
        #expect(shadowSpacing(res, low: 34, high: 49) >= 0.8 * shadowSpacing(.init(), low: 34, high: 49))
        #expect(res.contrast >= -50 && res.contrast <= 50, "Expected contrast in -50...50, got \(res.contrast)")
    }

    @Test("NLP preserves spacing between black and a dark foreground")
    func nlpPreservesMidDarkForegroundSpacing() {
        let rows = 64
        let cols = 64
        var data = [UInt8](repeating: 0, count: rows * cols * 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                let v: UInt8
                if y < 12 {
                    v = 6 // Deep black anchor (~y02 = 6)
                } else if y < 28 {
                    v = 54 // y25 sits squarely in (52, 55]
                } else if y < 48 {
                    v = 132
                } else {
                    v = 228
                }
                data[off] = v; data[off + 1] = v; data[off + 2] = v
            }
        }
        let img = ImageU8(rows: rows, cols: cols, channels: 3, data: data)
        let out = AutoGrade.solveV2(
            images: [(index: 0, image: img, semantic: nil)],
            options: AutoGrade.SolveOptions(useClosedLoop: true, useSessionGraph: false)
        )
        let res = out.results[0]!.result
        #expect(res.blacks <= 0, "Expected blacks <= 0, got \(res.blacks)")
        #expect(shadowSpacing(res, low: 6, high: 54) >= 0.8 * shadowSpacing(.init(), low: 6, high: 54))
        #expect(res.contrast >= -50 && res.contrast <= 50, "Expected contrast in -50...50, got \(res.contrast)")
    }

    @Test("Near-neutral cool white wall under sky sliver stays in ColorConstancy pool")
    func nearNeutralCoolWallNotExcludedAsPaleCyanWater() {
        let rows = 64
        let cols = 64
        var data = [UInt8](repeating: 0, count: rows * cols * 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                if y < 8 {
                    // Small blue sky sliver (~12.5% -> triggers hasCoolSky)
                    data[off] = 95; data[off + 1] = 160; data[off + 2] = 225
                } else if y < 44 {
                    // Cool-tinted white wall (b-r=10, g-r=8, relChroma ~ 0.045 < 0.08)
                    data[off] = 212; data[off + 1] = 220; data[off + 2] = 222
                } else {
                    // Neutral dark ground
                    data[off] = 60; data[off + 1] = 60; data[off + 2] = 60
                }
            }
        }
        let img = ImageU8(rows: rows, cols: cols, channels: 3, data: data)
        let stats = AutoGrade.analyze(image: img)
        let cc = ColorConstancy.estimate(image: img, stats: stats)
        #expect(cc.logCastB > cc.logCastR, "Expected cool-tinted white wall to remain in illuminant estimate, got \(cc.logCast)")
    }

    @Test("Small-face portrait with protectSkin never falls back to lifting dark jacket via subjectMask")
    func smallFaceProtectSkinSkipsDarkJacketSubjectFallback() {
        var samples: [ClosedLoopSolver.SamplePixel] = []
        // Dark jacket subject pixels (no skin)
        for _ in 0..<30 {
            samples.append(ClosedLoopSolver.SamplePixel(
                srgb: SIMD3<Float>(0.10, 0.10, 0.11),
                weight: 1.0,
                skinWeight: 0.0,
                subjectWeight: 1.0,
                skyWeight: 0.0
            ))
        }
        // Bright background
        for _ in 0..<50 {
            samples.append(ClosedLoopSolver.SamplePixel(
                srgb: SIMD3<Float>(0.86, 0.88, 0.90),
                weight: 1.0,
                skinWeight: 0.0,
                subjectWeight: 0.0,
                skyWeight: 0.0
            ))
        }
        let baseTarget = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.56, targetWhiteL: 0.92, targetBlackL: 0.06,
            targetHighL: 0.90, targetShadowL: 0.24,
            protectSkin: true, subjectMinL: 0.0, subjectMaxL: 0.88
        )
        let floorTarget = ClosedLoopSolver.TargetSpec(
            targetMidL: 0.56, targetWhiteL: 0.92, targetBlackL: 0.06,
            targetHighL: 0.90, targetShadowL: 0.24,
            protectSkin: true, subjectMinL: 0.42, subjectMaxL: 0.88
        )
        let rBase = ClosedLoopSolver.solve(samples: samples, target: baseTarget).result
        let rFloor = ClosedLoopSolver.solve(samples: samples, target: floorTarget).result
        #expect(rBase == rFloor,
                "Expected protectSkin=true with 0 sampled skin pixels to ignore subjectMask fallback (base=\(rBase), floor=\(rFloor))")
    }

    @Test("Daylight blue sky with pale cyan horizon and magenta concrete shadows avoids global magenta")
    func daylightCyanHorizonMagentaShadowsBoundedNeutralization() {
        let rows = 64
        let cols = 64
        var data = [UInt8](repeating: 0, count: rows * cols * 3)

        for y in 0..<rows {
            for x in 0..<cols {
                let off = (y * cols + x) * 3
                if y < 16 {
                    // Daylight blue sky
                    data[off] = 95; data[off + 1] = 165; data[off + 2] = 230
                } else if y < 28 {
                    // Pale cyan sky-horizon highlight (b > r + 8 && g > r + 6)
                    data[off] = 192; data[off + 1] = 208; data[off + 2] = 218
                } else if y < 44 {
                    // Neutral midtone stone/building
                    data[off] = 148; data[off + 1] = 148; data[off + 2] = 146
                } else {
                    // Magenta concrete shadows (shadowCast.y < -0.024, shadowCast.x > 0.015)
                    data[off] = 74; data[off + 1] = 58; data[off + 2] = 66
                }
            }
        }

        let img = ImageU8(rows: rows, cols: cols, channels: 3, data: data)
        let stats = AutoGrade.analyze(image: img)
        let illum = ColorConstancy.estimate(image: img, stats: stats)
        #expect(illum.shadowCast.y < -0.024 && illum.shadowCast.x > 0.015,
                "Synthetic frame should have magenta shadows, got shadowCast=\(illum.shadowCast)")

        let out = AutoGrade.solveV2(
            images: [(index: 0, image: img, semantic: nil)],
            options: AutoGrade.SolveOptions()
        )
        let res = out.results[0]!.result
        #expect(res.green >= 0, "Expected no global magenta shift (green >= 0), got R=\(res.red), G=\(res.green), B=\(res.blue)")
        #expect(res.shadowGreen >= 0 && res.shadowGreen <= 5,
                "Expected bounded shadow neutralization (0 <= shadowGreen <= 5), got shR=\(res.shadowRed), shG=\(res.shadowGreen), shB=\(res.shadowBlue)")
        #expect(res.shadowRed + res.shadowGreen + res.shadowBlue == 0,
                "Expected zero-sum shadowRGB, got (\(res.shadowRed), \(res.shadowGreen), \(res.shadowBlue))")
    }
}
