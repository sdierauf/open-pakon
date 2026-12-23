import Foundation
import Testing
import PakonTestFixtures
@testable import PakonImage
@testable import PakonImageAutoGrade
@testable import PakonImageMetal

@Suite("LabLook, B&W Zone System, Slide CP & Metal Auto Batch")
struct LabLookTests {
    private static let activeLooks: [LabLookKind] = [
        .pakon, .frontier, .noritsu, .nlp, .carmencita, .ecn2Cinema,
    ]

    private static let dummyProfilesURL = URL(fileURLWithPath: "/nonexistent-profiles-dir")

    private static func makeGradientRGB(rows: Int, cols: Int, tint: (Int, Int, Int) = (0, 0, 0)) -> ImageU8 {
        var data = [UInt8](repeating: 0, count: rows * cols * 3)
        for y in 0..<rows {
            for x in 0..<cols {
                let t = Double(x) / Double(max(cols - 1, 1))
                let v = Double(y) / Double(max(rows - 1, 1))
                let base = Int((t * 215.0 + v * 35.0).rounded())
                let r = min(255, max(0, base + tint.0))
                let g = min(255, max(0, base + tint.1))
                let b = min(255, max(0, base + tint.2))
                let off = (y * cols + x) * 3
                data[off] = UInt8(r)
                data[off + 1] = UInt8(g)
                data[off + 2] = UInt8(b)
            }
        }
        return ImageU8(rows: rows, cols: cols, channels: 3, data: data)
    }

    private static func makeFlatRGB(rows: Int, cols: Int, r: UInt8, g: UInt8, b: UInt8) -> ImageU8 {
        var data = [UInt8](repeating: 0, count: rows * cols * 3)
        for i in 0..<(rows * cols) {
            data[3 * i] = r
            data[3 * i + 1] = g
            data[3 * i + 2] = b
        }
        return ImageU8(rows: rows, cols: cols, channels: 3, data: data)
    }

    private static func makeNoisyRGB(rows: Int, cols: Int, seed: UInt64) -> ImageU8 {
        var state = seed
        func nextByte() -> UInt8 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return UInt8((state >> 56) & 0xFF)
        }
        var data = [UInt8](repeating: 0, count: rows * cols * 3)
        for i in 0..<data.count {
            data[i] = nextByte()
        }
        return ImageU8(rows: rows, cols: cols, channels: 3, data: data)
    }

    // MARK: - 3D Print-Paper Lab DNA

    @Test func labLookNoneIsExactIdentity() throws {
        let samples: [(Float, Float, Float)] = [
            (0.0, 0.5, 0.5),
            (0.18, 0.52, 0.49),
            (0.5, 0.5, 0.5),
            (0.72, 0.58, 0.62),
            (1.0, 0.5, 0.5),
        ]
        for lab in samples {
            let out = ICC.applyLabLookDNA(lab, kind: .none)
            #expect(out.0 == lab.0)
            #expect(out.1 == lab.1)
            #expect(out.2 == lab.2)
        }

        let n = 9
        let tbl = try ICC.srgbAdjustTable(folder: Self.dummyProfilesURL, saturation: 0, tone: .none, n: n, labLook: .none)
        #expect(tbl.n == n)
        let denom = Float(n - 1)
        for r in 0..<n {
            for g in 0..<n {
                for b in 0..<n {
                    let idx = 3 * ((r * n + g) * n + b)
                    #expect(tbl.data[idx] == Float(r) / denom)
                    #expect(tbl.data[idx + 1] == Float(g) / denom)
                    #expect(tbl.data[idx + 2] == Float(b) / denom)
                }
            }
        }

        let base = tbl
        let rpdURL = TestFixtures.repoRoot.appendingPathComponent("profiles/rpd.pf")
        let returned = try ICC.adjustedTable(base: base, inputProfileURL: rpdURL, saturation: 0, tone: .none, labLook: .none)
        #expect(returned == base)
    }

    @Test func allActiveLabLooksProduceDistinctFiniteBoundedMonotonicLUTs() throws {
        let n = 13
        let identity = try ICC.srgbAdjustTable(folder: Self.dummyProfilesURL, saturation: 0, tone: .none, n: n, labLook: .none)
        var tables: [LabLookKind: Table3D] = [:]

        for look in Self.activeLooks {
            let tbl = try ICC.srgbAdjustTable(folder: Self.dummyProfilesURL, saturation: 0, tone: .none, n: n, labLook: look)
            tables[look] = tbl
            #expect(tbl.n == n)

            // Finite and strictly bounded in [0, 1]
            for v in tbl.data {
                #expect(v.isFinite)
                #expect(v >= 0.0 && v <= 1.0)
            }

            // Pure black and pure white remain safe
            let blackOut = tbl.lookup(0.0, 0.0, 0.0)
            let whiteOut = tbl.lookup(1.0, 1.0, 1.0)
            #expect(blackOut.0 <= 1e-4 && blackOut.1 <= 1e-4 && blackOut.2 <= 1e-4)
            #expect(whiteOut.0 >= 1.0 - 1e-3 && whiteOut.1 >= 1.0 - 1e-3 && whiteOut.2 >= 1.0 - 1e-3)

            // Strictly monotonic Lab L' curve
            var prevL: Float = -1.0
            for step in 0...100 {
                let lNorm = (Float(step) / 100.0) * (65280.0 / 65535.0)
                let out = ICC.applyLabLookDNA((lNorm, 128.0 * 256.0 / 65535.0, 128.0 * 256.0 / 65535.0), kind: look)
                #expect(out.0.isFinite && out.1.isFinite && out.2.isFinite)
                #expect(out.0 > prevL)
                prevL = out.0
            }

            // Monotonic luma along neutral diagonal of the 3D LUT
            var prevY: Float = -1.0
            for i in 0..<n {
                let idx = 3 * ((i * n + i) * n + i)
                let y = 0.2126 * tbl.data[idx] + 0.7152 * tbl.data[idx + 1] + 0.0722 * tbl.data[idx + 2]
                #expect(y > prevY)
                prevY = y
            }

            // Distinct from identity
            var maxDiff: Float = 0
            for i in 0..<tbl.data.count {
                maxDiff = max(maxDiff, abs(tbl.data[i] - identity.data[i]))
            }
            #expect(maxDiff > 0.008, "Expected \(look.rawValue) to differ meaningfully from identity, got \(maxDiff)")
        }

        // Pairwise distinctness across all 6 looks
        for i in 0..<Self.activeLooks.count {
            for j in (i + 1)..<Self.activeLooks.count {
                let aKind = Self.activeLooks[i]
                let bKind = Self.activeLooks[j]
                let a = tables[aKind]!
                let b = tables[bKind]!
                var diff: Float = 0
                for k in 0..<a.data.count {
                    diff = max(diff, abs(a.data[k] - b.data[k]))
                }
                #expect(diff > 0.005, "Expected \(aKind.rawValue) and \(bKind.rawValue) to be distinct, got \(diff)")
            }
        }

        // Spot-check signature Lab DNA traits
        let midNeutral = ICC.srgbToLab((0.5, 0.5, 0.5))
        let shNeutral = ICC.srgbToLab((0.20, 0.20, 0.20))
        let hiNeutral = ICC.srgbToLab((0.80, 0.80, 0.80))

        let frontierSh = ICC.applyLabLookDNA(shNeutral, kind: .frontier)
        let noritsuSh = ICC.applyLabLookDNA(shNeutral, kind: .noritsu)
        // Frontier shadows are cooler/cyan-green (-a, -b) than Noritsu open shadows
        #expect(frontierSh.1 < noritsuSh.1)
        #expect(frontierSh.2 < noritsuSh.2)
        #expect(noritsuSh.0 > frontierSh.0)

        let ecn2Sh = ICC.applyLabLookDNA(shNeutral, kind: .ecn2Cinema)
        let ecn2Hi = ICC.applyLabLookDNA(hiNeutral, kind: .ecn2Cinema)
        // ECN-2 teal shadows (-b) paired with warm tungsten highlights (+b)
        #expect(ecn2Sh.2 < shNeutral.2)
        #expect(ecn2Hi.2 > hiNeutral.2)

        let carmencitaMid = ICC.applyLabLookDNA(midNeutral, kind: .carmencita)
        let nlpMid = ICC.applyLabLookDNA(midNeutral, kind: .nlp)
        // Carmencita carries warmer editorial midtones than NLP
        #expect(carmencitaMid.2 > nlpMid.2)
    }

    @Test("LabLookDNA pastel highlight chroma rolloff and golden skin hue shift behave cleanly")
    func carmencitaHighlightRolloffAndSkinHueShift() {
        let base = LabLookDNA(
            contrast: 0, toe: 0, shoulder: 0, midLift: 0,
            shA: 0, shB: 0, midA: 0, midB: 0, hiA: 0, hiB: 0,
            chromaScale: 0, skinPeachA: 0, skinPeachB: 0, greenTwist: 0
        )
        let rolloff = LabLookDNA(
            contrast: 0, toe: 0, shoulder: 0, midLift: 0,
            shA: 0, shB: 0, midA: 0, midB: 0, hiA: 0, hiB: 0,
            chromaScale: 0, skinPeachA: 0, skinPeachB: 0, greenTwist: 0,
            highlightChromaRolloff: 0.22
        )
        let skinShift = LabLookDNA(
            contrast: 0, toe: 0, shoulder: 0, midLift: 0,
            shA: 0, shB: 0, midA: 0, midB: 0, hiA: 0, hiB: 0,
            chromaScale: 0, skinPeachA: 0, skinPeachB: 0, greenTwist: 0,
            skinHueShiftRad: 0.045
        )

        // Bright highlight pastel rolloff compresses chroma while midtones and pure white stay pinned
        let brightSky = (L: Float(88.0), a: Float(-8.0), b: Float(-18.0))
        let midSky = (L: Float(50.0), a: Float(-8.0), b: Float(-18.0))
        let pureWhite = (L: Float(100.0), a: Float(0.0), b: Float(0.0))
        let brOut = rolloff.applyLab(brightSky)
        let midOut = rolloff.applyLab(midSky)
        let wOut = rolloff.applyLab(pureWhite)
        #expect(hypotf(brOut.a, brOut.b) < hypotf(brightSky.a, brightSky.b) * 0.90)
        #expect(abs(midOut.a - midSky.a) < 1e-4 && abs(midOut.b - midSky.b) < 1e-4)
        #expect(wOut.L == 100.0 && wOut.a == 0.0 && wOut.b == 0.0)

        // Skin hue shift rotates Fitzpatrick skin slightly golden (~+2.5 deg), leaves neutrals and saturated orange untouched
        let skin = (L: Float(62.0), a: Float(16.0), b: Float(19.0))
        let skinOut = skinShift.applyLab(skin)
        let h0 = atan2f(skin.b, skin.a) * 180.0 / .pi
        let h1 = atan2f(skinOut.b, skinOut.a) * 180.0 / .pi
        #expect(h1 > h0 + 1.5 && h1 < h0 + 3.2)

        let neutral = (L: Float(50.0), a: Float(0.0), b: Float(0.0))
        let satOrange = (L: Float(62.0), a: Float(50.0), b: Float(60.0)) // C* > 62
        #expect(skinShift.applyLab(neutral) == base.applyLab(neutral))
        #expect(skinShift.applyLab(satOrange) == base.applyLab(satOrange))

        // Verify FlavorProfile carries data-driven Carmencita knobs
        let carm = AutoGrade.profile(for: .carmencita)
        #expect(carm.maxBlacksLift == 10)
        #expect(carm.recommendedClahe == 8)
        #expect(AutoGrade.profile(for: .frontier).recommendedClahe > carm.recommendedClahe)
        #expect(AutoGrade.profile(for: .pakon).recommendedClahe == 20)
        for fl in AutoGrade.Flavor.allCases where fl != .carmencita {
            #expect(AutoGrade.profile(for: fl).maxBlacksLift == 0)
        }

        // Verify Carmencita blackPin stays strictly monotonic with deep anchor
        let carmDNA = LabLookDNA.preset(for: .carmencita)!
        #expect(carmDNA.blackPin == 0.45)
        #expect(carmDNA.shadowChromaDenoise > 0.0)
        var prevL: Float = -1.0
        for step in 0...200 {
            let t = Float(step) / 200.0
            let y = carmDNA.applyToneL(t)
            #expect(y.isFinite && y >= 0.0 && y <= 1.0 && y > prevL)
            prevL = y
        }
    }

    @Test("ChromaDenoise reduces shadow chroma grain while preserving luminance and sharp edges")
    func chromaDenoisePreservesLumaAndEdges() {
        let rows = 16, cols = 16
        var img = ImageU16(rows: rows, cols: cols, channels: 3)
        // Checkerboard chroma noise in shadows at constant luma (Y ~ 0.18)
        let baseY: Double = 0.18 * 65535.0
        for y in 0..<rows {
            for x in 0..<cols {
                let sign: Double = ((x + y) % 2 == 0) ? 1.0 : -1.0
                let cr = sign * 2800.0
                let cb = -sign * 2200.0
                let r = baseY + cr
                let b = baseY + cb
                let g = (baseY - 0.2126 * r - 0.0722 * b) / 0.7152
                let off = (y * cols + x) * 3
                img.data[off] = UInt16(min(max(r.rounded(), 0), 65535))
                img.data[off + 1] = UInt16(min(max(g.rounded(), 0), 65535))
                img.data[off + 2] = UInt16(min(max(b.rounded(), 0), 65535))
            }
        }

        // strength <= 0 is an exact no-op
        var noop = img
        ChromaDenoise.apply(&noop, strength: 0.0)
        #expect(noop == img)

        // Denoising reduces chroma variance in shadows while keeping luminance unchanged
        var denoised = img
        ChromaDenoise.apply(&denoised, strength: 0.65)
        func stats(_ im: ImageU16) -> (maxLumaErr: Double, chromaVar: Double) {
            var maxErr = 0.0
            var cSum = 0.0
            var cSq = 0.0
            let n = im.rows * im.cols
            for i in 0..<n {
                let p = i * 3
                let r = Double(im.data[p]) / 65535.0
                let g = Double(im.data[p + 1]) / 65535.0
                let b = Double(im.data[p + 2]) / 65535.0
                let yv = 0.2126 * r + 0.7152 * g + 0.0722 * b
                maxErr = max(maxErr, abs(yv - 0.18))
                let cr = r - yv
                cSum += cr
                cSq += cr * cr
            }
            let mean = cSum / Double(n)
            return (maxErr, cSq / Double(n) - mean * mean)
        }
        let sBefore = stats(img)
        let sAfter = stats(denoised)
        #expect(sAfter.maxLumaErr < 1e-3, "Expected strict luminance preservation, got \(sAfter.maxLumaErr)")
        #expect(sAfter.chromaVar < sBefore.chromaVar * 0.55, "Expected shadow chroma noise reduction")

        // Tiny image guard (< 3x3) is a safe no-op
        var tiny = ImageU16(rows: 2, cols: 2, channels: 3, data: [UInt16](repeating: 10000, count: 12))
        ChromaDenoise.apply(&tiny, strength: 1.0)
        #expect(tiny.data.allSatisfy { $0 == 10000 })
    }

    @Test func adjustedTableAppliesLabLookDNAWithRealProfile() throws {
        let rpdURL = try TestFixtures.profile("rpd.pf")

        let n = 5
        var baseData = [Float](repeating: 0, count: n * n * n * 3)
        let denom = Float(n - 1)
        for r in 0..<n {
            for g in 0..<n {
                for b in 0..<n {
                    let idx = 3 * ((r * n + g) * n + b)
                    baseData[idx] = Float(r) / denom
                    baseData[idx + 1] = Float(g) / denom
                    baseData[idx + 2] = Float(b) / denom
                }
            }
        }
        let base = Table3D(n: n, data: baseData)

        let noneTbl = try ICC.adjustedTable(base: base, inputProfileURL: rpdURL, saturation: 0, tone: .none, labLook: .none)
        let frontierTbl = try ICC.adjustedTable(base: base, inputProfileURL: rpdURL, saturation: 0, tone: .none, labLook: .frontier)
        #expect(noneTbl == base)
        #expect(frontierTbl != base)
        for v in frontierTbl.data {
            #expect(v.isFinite && v >= 0.0 && v <= 1.0)
        }
    }

    @Test("Fitzpatrick I, V, and VI skin tones are protected with zero yellowing hue shift")
    func fitzpatrickSkinProtectionAndHueStability() {
        let skinSamples: [(String, Float, Float, Float)] = [
            ("Fitzpatrick I", 246.0 / 255.0, 214.0 / 255.0, 200.0 / 255.0),
            ("Fitzpatrick V", 130.0 / 255.0, 86.0 / 255.0, 58.0 / 255.0),
            ("Fitzpatrick VI", 82.0 / 255.0, 52.0 / 255.0, 36.0 / 255.0),
        ]

        for (label, r, g, b) in skinSamples {
            let lab = ICC.srgbToLab((r, g, b))
            let a0 = lab.1 * (65535.0 / 256.0) - 128.0
            let b0 = lab.2 * (65535.0 / 256.0) - 128.0
            let c0 = hypotf(a0, b0)
            let hue0 = atan2f(b0, a0)

            let boosted = ICC.applyLabColorPunch(lab, saturation: 4)
            let a1 = boosted.1 * (65535.0 / 256.0) - 128.0
            let b1 = boosted.2 * (65535.0 / 256.0) - 128.0
            let c1 = hypotf(a1, b1)
            let hue1 = atan2f(b1, a1)

            // Hue angle must remain identical (zero yellowing shift)
            #expect(abs(hue1 - hue0) < 1e-4, "\(label) yellowed/shifted hue from \(hue0) to \(hue1)")

            // Compare chroma ratio against a non-skin hue (blue-cyan) at the exact same L* and chroma C*
            let nonSkinLab: (Float, Float, Float) = (
                lab.0,
                Float((-a0 + 128.0) * 256.0 / 65535.0),
                Float((-b0 + 128.0) * 256.0 / 65535.0)
            )
            let nonSkinBoosted = ICC.applyLabColorPunch(nonSkinLab, saturation: 4)
            let na1 = nonSkinBoosted.1 * (65535.0 / 256.0) - 128.0
            let nb1 = nonSkinBoosted.2 * (65535.0 / 256.0) - 128.0
            let nc1 = hypotf(na1, nb1)

            let skinRatio = c1 / c0
            let nonSkinRatio = nc1 / c0
            #expect(skinRatio < nonSkinRatio - 0.01, "\(label) should receive nonzero skin damping (skin=\(skinRatio), nonSkin=\(nonSkinRatio))")
        }
    }

    @Test("adjustedTable preserves nonzero deltas on saturated out-of-sRGB romm.pf nodes")
    func adjustedTablePreservesWideGamutRommDeltas() throws {
        let rommURL = try TestFixtures.profile("romm.pf")
        let n = 5
        var baseData = [Float](repeating: 0, count: n * n * n * 3)
        let denom = Float(n - 1)
        for r in 0..<n {
            for g in 0..<n {
                for b in 0..<n {
                    let idx = 3 * ((r * n + g) * n + b)
                    // Mid-range base values so any unclamped linear delta is clearly observable
                    baseData[idx] = 0.25 + 0.5 * Float(r) / denom
                    baseData[idx + 1] = 0.25 + 0.5 * Float(g) / denom
                    baseData[idx + 2] = 0.25 + 0.5 * Float(b) / denom
                }
            }
        }
        let base = Table3D(n: n, data: baseData)
        let satTbl = try ICC.adjustedTable(base: base, inputProfileURL: rommURL, saturation: 3, tone: .none, labLook: .none)

        // Saturated ROMM primaries (1, 0, 0), (0, 1, 0), (0, 0, 1) lie well outside sRGB gamut
        var nonzeroCount = 0
        for (ri, gi, bi) in [(n - 1, 0, 0), (0, n - 1, 0), (0, 0, n - 1)] {
            let idx = 3 * ((ri * n + gi) * n + bi)
            let d = abs(satTbl.data[idx] - base.data[idx])
                + abs(satTbl.data[idx + 1] - base.data[idx + 1])
                + abs(satTbl.data[idx + 2] - base.data[idx + 2])
            if d > 1e-3 { nonzeroCount += 1 }
        }
        #expect(nonzeroCount == 3, "Expected nonzero unclamped linear deltas on all 3 out-of-sRGB ROMM primaries, got \(nonzeroCount)")
    }

    // MARK: - B&W Zone System

    @Test func bwZoneSystemCoversAllGradesWithZeroColorSliders() {
        let frame = Self.makeGradientRGB(rows: 48, cols: 64)
        let metrics = BWZoneMetrics.compute(from: frame)
        let covSum = metrics.zone0ToII + metrics.zoneIIIToIV + metrics.zoneV + metrics.zoneVIToVII + metrics.zoneVIIIToX
        #expect(abs(covSum - 1.0) < 1e-6)
        #expect(metrics.dynamicRangeZones > 6.0)

        let stats = AutoGrade.analyze(image: frame)
        let statsMetrics = BWZoneMetrics.compute(from: stats)
        let statsSum = statsMetrics.zone0ToII + statsMetrics.zoneIIIToIV + statsMetrics.zoneV + statsMetrics.zoneVIToVII + statsMetrics.zoneVIIIToX
        #expect(abs(statsSum - 1.0) < 1e-6)

        var byGrade: [BWGrade: AutoGrade.AutoGradeResultV2] = [:]
        for grade in BWGrade.allCases {
            let solved = BWZoneSystem.solve(image: frame, grade: grade)
            byGrade[grade] = solved
            let r = solved.result

            // Strictly zero ALL color sliders for monochrome prints
            #expect(r.red == 0)
            #expect(r.green == 0)
            #expect(r.blue == 0)
            #expect(r.highlightRed == 0)
            #expect(r.highlightGreen == 0)
            #expect(r.highlightBlue == 0)
            #expect(r.shadowRed == 0)
            #expect(r.shadowGreen == 0)
            #expect(r.shadowBlue == 0)
            #expect(r.saturation == 0)
            #expect(solved.labLook == .none)
            #expect(solved.diagnosis.summary.contains("Zone"))
            #expect(solved.diagnosis.summary.contains(grade.displayName))
            #expect(solved.diagnosis.tags.contains("bw"))
            #expect(solved.diagnosis.tags.contains("zone-system"))
        }

        // Distinct grade signatures
        let soft = byGrade[.soft15]!.result
        let classic = byGrade[.classic25]!.result
        let punch = byGrade[.punch35]!.result
        let highKey = byGrade[.highKey]!.result
        let selenium = byGrade[.seleniumSplit]!.result

        #expect(soft.contrast < classic.contrast)
        #expect(classic.contrast < selenium.contrast)
        #expect(selenium.contrast < punch.contrast)
        #expect(highKey.brightness > classic.brightness)
        #expect(punch.blacks < soft.blacks)

        // Selenium Split recommends Tone.cold without mutating RGB sliders
        #expect(BWZoneSystem.recommendedTone(for: .seleniumSplit) == .cold)
        #expect(BWZoneSystem.recommendedTone(for: .classic25) == .none)
        #expect(byGrade[.seleniumSplit]!.diagnosis.tags.contains("tone:cold"))
        #expect(byGrade[.seleniumSplit]!.diagnosis.stockNote?.lowercased().contains("cold") == true)

        // Color-only scope leaves monochrome tone untouched
        let colorOnly = BWZoneSystem.solve(image: frame, grade: .punch35, scope: .colorOnly)
        #expect(colorOnly.result == AutoGrade.Result())
    }

    // MARK: - Slide Auto Grade

    @Test func slideAutoGradePreservesDmaxAndDiagnosesCPFiltration() {
        // Deep Dmax slide with subtle blue/magenta aging cast and bright highlights
        let deepSlideStats = AutoGrade.FrameStats(
            y01: 2, y02: 6, y05: 14, y10: 26, y25: 56,
            y50: 126, y75: 186, y90: 226, y95: 242, y98: 250, y99: 254,
            c50: 0.24, c85: 0.44,
            castR: -0.025, castG: -0.015, castB: 0.040,
            wbConfidence: 0.85,
            shadowCastR: -0.030, shadowCastG: 0.005, shadowCastB: 0.025, shadowWbConfidence: 0.65,
            highlightCastR: -0.010, highlightCastG: -0.020, highlightCastB: 0.030, highlightWbConfidence: 0.72
        )

        let neutralSolved = SlideAutoGrade.solve(stats: deepSlideStats, moodMode: .neutral)
        let preserveSolved = SlideAutoGrade.solve(stats: deepSlideStats, moodMode: .preserveMood)
        let exactSolved = SlideAutoGrade.solve(stats: deepSlideStats, moodMode: .exactMatch)

        // Dmax preserved, minimal contrast boost, reversal saturation untouched
        #expect(neutralSolved.result.blacks >= -10)
        #expect(neutralSolved.result.contrast <= 20 && neutralSolved.result.contrast >= -35)
        #expect(neutralSolved.result.saturation == 0)
        #expect(neutralSolved.result.whites < 0)
        #expect(neutralSolved.result.lights < 0)
        #expect(neutralSolved.labLook == .none)

        // Rich CP diagnosis
        #expect(neutralSolved.diagnosis.summary.hasPrefix("Slide CP"))
        #expect(neutralSolved.diagnosis.summary.contains("Dmax preserved"))
        #expect(neutralSolved.diagnosis.summary.contains("Y"))
        #expect(neutralSolved.diagnosis.filmAgingScore > 0.1)

        // Counteracts excess blue cast (+R, -B), scaled down by mood preservation
        #expect(neutralSolved.result.blue < 0)
        #expect(abs(neutralSolved.result.blue) >= abs(preserveSolved.result.blue))
        #expect(exactSolved.result.red == 0 && exactSolved.result.green == 0 && exactSolved.result.blue == 0)
        #expect(exactSolved.result.brightness == 0 && exactSolved.result.contrast == 0)
    }

    // MARK: - Metal Auto Batch Parity

    @Test func metalAutoBatchMatchesCPUAcrossSyntheticFrames() async {
        let batchEngine = MetalAutoBatch.shared
        #expect(!batchEngine.activeBackendName.isEmpty)

        var rgbaData = [UInt8](repeating: 0, count: 16 * 16 * 4)
        for i in 0..<(16 * 16) {
            rgbaData[4 * i] = UInt8((i * 3) & 0xFF)
            rgbaData[4 * i + 1] = UInt8((i * 7) & 0xFF)
            rgbaData[4 * i + 2] = UInt8((i * 11) & 0xFF)
            rgbaData[4 * i + 3] = 200
        }
        let greyData: [UInt8] = (0..<(20 * 24)).map { UInt8(($0 * 5) & 0xFF) }

        let frames: [ImageU8] = [
            Self.makeGradientRGB(rows: 32, cols: 48, tint: (12, -4, -10)),
            Self.makeFlatRGB(rows: 16, cols: 16, r: 0, g: 0, b: 0),
            Self.makeFlatRGB(rows: 16, cols: 16, r: 255, g: 255, b: 255),
            Self.makeNoisyRGB(rows: 96, cols: 128, seed: 0xDEADBEEF_CAFEBABE),
            ImageU8(rows: 20, cols: 24, channels: 1, data: greyData),
            ImageU8(rows: 16, cols: 16, channels: 4, data: rgbaData),
            ImageU8(rows: 3, cols: 3, channels: 3, data: [10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120, 130, 140, 150, 160, 170, 180, 190, 200, 210, 220, 230, 240, 250, 252, 254]),
            ImageU8(rows: 0, cols: 0, channels: 3, data: []),
        ]

        let results = batchEngine.analyzeBatch(frames)
        #expect(results.count == frames.count)

        for (i, frame) in frames.enumerated() {
            let actual = results[i]
            let ref = batchEngine.analyzeCPU(frame)

            #expect(actual.pixelCount == ref.pixelCount)
            #expect(actual.histR == ref.histR, "histR mismatch on frame \(i)")
            #expect(actual.histG == ref.histG, "histG mismatch on frame \(i)")
            #expect(actual.histB == ref.histB, "histB mismatch on frame \(i)")
            #expect(actual.histLuma == ref.histLuma, "histLuma mismatch on frame \(i)")

            #expect(abs(actual.meanRGB.x - ref.meanRGB.x) < 1e-5)
            #expect(abs(actual.meanRGB.y - ref.meanRGB.y) < 1e-5)
            #expect(abs(actual.meanRGB.z - ref.meanRGB.z) < 1e-5)
            #expect(abs(actual.meanLab.x - ref.meanLab.x) < 1e-3)
            #expect(abs(actual.meanLab.y - ref.meanLab.y) < 1e-3)
            #expect(abs(actual.meanLab.z - ref.meanLab.z) < 1e-3)
            #expect(abs(actual.chromaQ50 - ref.chromaQ50) < 1e-6)
            #expect(abs(actual.chromaQ85 - ref.chromaQ85) < 1e-6)
            #expect(abs(actual.satQ50 - ref.satQ50) < 1e-6)
            #expect(abs(actual.satQ85 - ref.satQ85) < 1e-6)
            #expect(abs(actual.clippedBlackRatio - ref.clippedBlackRatio) < 1e-6)
            #expect(abs(actual.clippedWhiteRatio - ref.clippedWhiteRatio) < 1e-6)
            #expect(actual.normalizedMeanLuma.isFinite)
            #expect(!actual.backendName.isEmpty)
        }

        // Clipped black & white verification
        #expect(results[1].clippedBlackRatio == 1.0)
        #expect(results[2].clippedWhiteRatio == 1.0)

        // Batch-normalized mean luma over valid frames should be centered at 0, empty frame stays 0
        let nonEmptyNorms = results.prefix(7).map(\.normalizedMeanLuma)
        #expect(abs(nonEmptyNorms.reduce(0, +)) < 1e-3)
        #expect(results[7].normalizedMeanLuma == 0.0)
        print("MetalAutoBatch active backend: \(batchEngine.activeBackendName)")

        // Verify optional MLTensor async path produces finite results matching Accelerate closely
        let subsetFrames = Array(frames.prefix(4))
        let accelResults = batchEngine.analyzeBatch(subsetFrames)
        let mlResults = await batchEngine.analyzeBatchWithMLTensor(subsetFrames)
        #expect(mlResults.count == 4)
        let mlMean = mlResults.map(\.normalizedMeanLuma).reduce(0, +) / 4.0
        #expect(abs(mlMean) < 1e-3)
        for i in 0..<4 {
            #expect(mlResults[i].normalizedMeanLuma.isFinite)
            #expect(abs(mlResults[i].normalizedMeanLuma - accelResults[i].normalizedMeanLuma) < 1e-2)
        }
    }

    @Test("ICE.irPlane skips zero-duty ratio scaling cleanly (no NaN/Inf when duties[3] == 0)")
    func iceIrPlaneZeroDutyGuard() throws {
        let width = 4
        let rows = 2
        let rowSamples = width * 4
        var samples = [UInt16](repeating: 0, count: rows * rowSamples)
        for y in 0..<rows {
            for x in 0..<width {
                samples[y * rowSamples + 3 * width + x] = 32768
            }
        }
        let zero = [Double](repeating: 0, count: width)
        let bright = [Double](repeating: 50000, count: width)
        let flat = FlatJson(
            line_px: width,
            px0: 0,
            black_px: 0,
            dark: [zero, zero, zero, zero],
            bright: [bright, bright, bright, bright],
            duties: [100, 100, 100, 0],
            scan_duties: [100, 100, 100, 100]
        )
        let plane = try samples.withUnsafeBufferPointer {
            try ICE.irPlane(samples: $0, lines: rows, rowSamples: rowSamples, marker: 0, flat: flat, rows: rows, metering: 0.985)
        }
        #expect(plane.rows == rows && plane.cols == width)
        for v in plane.data {
            #expect(v.isFinite)
            #expect(v > 0)
        }
    }
}
