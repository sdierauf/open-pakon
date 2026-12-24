import Foundation
import Testing
import PakonTestFixtures
@testable import PakonImage
@testable import PakonImageAutoGrade
@testable import PakonImageContracts
@testable import PakonImageCore
@testable import PakonImageColour
@testable import PakonImageOutput
@testable import PakonSidecar

@Suite("Dye Saturation Comparison Harness")
struct DyeSaturationComparisonTests {
    struct SwatchMetric: Codable {
        let name: String
        let sat: Int32
        let okL0: Float
        let okC0: Float
        let okHue0: Float
        let okL1: Float
        let okC1: Float
        let okHue1: Float
        let hueDriftDeg: Float
        let chromaRatio: Float
        let deltaL: Float
        let srgbOut: [Float]
    }

    struct FrameMetric: Codable {
        let slug: String
        let frameNumber: Int
        let sat: Int32
        let okC50: Float
        let okC85: Float
        let okC95: Float
        let meanDeltaL: Float
        let skyHueDriftDeg: Float
        let skinChromaRatio: Float
        let skinHueDriftDeg: Float
        let newClipPct: Float
        let neutralMaxSpread: Float
    }

    struct Report: Codable {
        let label: String
        let swatches: [SwatchMetric]
        let frames: [FrameMetric]
    }

    private static func loadRollCropsAndOrients(rawURL: URL, meta: RollMeta) -> (boxes: [(Int, Int, Int, Int)], orients: [Orient]) {
        var boxes: [(Int, Int, Int, Int)] = []
        if let saved = Sidecar.getDict(rawURL, section: .crops),
           let rawBoxes = saved["boxes"] as? [[Any]] {
            for b in rawBoxes where b.count >= 4 {
                let ints = b.prefix(4).compactMap { ($0 as? NSNumber)?.intValue }
                if ints.count == 4 {
                    boxes.append((ints[0], ints[1], ints[2], ints[3]))
                }
            }
        }
        if boxes.isEmpty {
            boxes = meta.boxes.compactMap { b in
                guard b.count >= 4, b[2] > b[0], b[3] > b[1] else { return nil }
                return (b[0], b[1], b[2], b[3])
            }
        }
        var orients = Array(repeating: Orient(), count: boxes.count)
        if let edits = Sidecar.getDict(rawURL, section: .edits),
           let framesArr = edits["frames"] as? [[String: Any]] {
            for (idx, item) in framesArr.enumerated() where idx < orients.count {
                if let o = item["orient"] as? [String: Any],
                   let data = try? JSONSerialization.data(withJSONObject: o),
                   let decoded = try? JSONDecoder().decode(Orient.self, from: data) {
                    orients[idx] = decoded
                }
            }
        }
        return (boxes, orients)
    }

    private static func hueDiffDeg(_ a: Float, _ b: Float) -> Float {
        var d = a - b
        while d > 180.0 { d -= 360.0 }
        while d < -180.0 { d += 360.0 }
        return d
    }

    private static func percentile(_ sorted: [Float], _ pct: Float) -> Float {
        guard !sorted.isEmpty else { return 0 }
        let idx = min(sorted.count - 1, max(0, Int((Float(sorted.count - 1) * pct / 100.0).rounded())))
        return sorted[idx]
    }

    private static func evaluateFrameMetrics(
        slug: String,
        frameNumber: Int,
        sat: Int32,
        baseImg: ImageU8,
        satImg: ImageU8
    ) -> FrameMetric {
        let n = min(baseImg.rows * baseImg.cols, satImg.rows * satImg.cols)
        var chromas: [Float] = []
        chromas.reserveCapacity(n / 4)
        var dLSum: Double = 0
        var dLCount = 0
        var skyHueSum: Double = 0
        var skyW: Double = 0
        var skinC0Sum: Double = 0
        var skinC1Sum: Double = 0
        var skinHueAbsSum: Double = 0
        var skinW: Double = 0
        var newClips = 0
        var midCount = 0
        var neutralSpread: Float = 0

        let step = max(1, n / 40_000)
        for i in stride(from: 0, to: n, by: step) {
            let p = i * 3
            let br = Float(baseImg.data[p]) / 255.0
            let bg = Float(baseImg.data[p + 1]) / 255.0
            let bb = Float(baseImg.data[p + 2]) / 255.0
            let sr = Float(satImg.data[p]) / 255.0
            let sg = Float(satImg.data[p + 1]) / 255.0
            let sb = Float(satImg.data[p + 2]) / 255.0

            let baseOk = Oklab.srgbToOklab(SIMD3(br, bg, bb))
            let satOk = Oklab.srgbToOklab(SIMD3(sr, sg, sb))
            chromas.append(satOk.chroma)

            if baseOk.L > 0.15 && baseOk.L < 0.92 {
                midCount += 1
                if baseOk.chroma > 0.06 {
                    dLSum += Double(satOk.L - baseOk.L)
                    dLCount += 1
                }
                let baseClipped = baseImg.data[p] == 0 || baseImg.data[p] == 255
                    || baseImg.data[p + 1] == 0 || baseImg.data[p + 1] == 255
                    || baseImg.data[p + 2] == 0 || baseImg.data[p + 2] == 255
                let satClipped = satImg.data[p] == 0 || satImg.data[p] == 255
                    || satImg.data[p + 1] == 0 || satImg.data[p + 1] == 255
                    || satImg.data[p + 2] == 0 || satImg.data[p + 2] == 255
                if !baseClipped && satClipped {
                    newClips += 1
                }
            }

            if baseOk.chroma < 0.008 && baseOk.L > 0.25 && baseOk.L < 0.85 {
                let sp = max(abs(sr - sg), max(abs(sg - sb), abs(sr - sb)))
                if sp > neutralSpread { neutralSpread = sp }
            }

            let skW = Oklab.skyLocusWeight(baseOk)
            if skW > 0.25 && baseOk.chroma > 0.05 && satOk.chroma > 0.05 {
                let hd = hueDiffDeg(satOk.hueDegrees, baseOk.hueDegrees)
                skyHueSum += Double(hd * skW)
                skyW += Double(skW)
            }

            let snW = Oklab.skinLocusWeight(baseOk)
            if snW > 0.25 && baseOk.chroma > 0.03 && satOk.chroma > 0.03 {
                let hd = abs(hueDiffDeg(satOk.hueDegrees, baseOk.hueDegrees))
                skinC0Sum += Double(baseOk.chroma * snW)
                skinC1Sum += Double(satOk.chroma * snW)
                skinHueAbsSum += Double(hd * snW)
                skinW += Double(snW)
            }
        }

        chromas.sort()
        return FrameMetric(
            slug: slug,
            frameNumber: frameNumber,
            sat: sat,
            okC50: percentile(chromas, 50),
            okC85: percentile(chromas, 85),
            okC95: percentile(chromas, 95),
            meanDeltaL: dLCount > 0 ? Float(dLSum / Double(dLCount)) : 0,
            skyHueDriftDeg: skyW > 1e-3 ? Float(skyHueSum / skyW) : 0,
            skinChromaRatio: skinC0Sum > 1e-4 ? Float(skinC1Sum / skinC0Sum) : 1.0,
            skinHueDriftDeg: skinW > 1e-3 ? Float(skinHueAbsSum / skinW) : 0,
            newClipPct: midCount > 0 ? Float(Double(newClips) * 100.0 / Double(midCount)) : 0,
            neutralMaxSpread: neutralSpread
        )
    }

    @Test("Hybrid RPD dye + Oklab saturation preserves blue hue, deepens cobalt, and stays gamut-safe")
    func hybridRpdSaturationContracts() throws {
        let rpdURL = try TestFixtures.profile("rpd.pf")
        let baseTable = try ResourceTableCache.shared.table(named: ColorEngineKind.psi3.rpdTableResource)
        let sat3 = try ICC.adjustedTable(base: baseTable, inputProfileURL: rpdURL, saturation: 3, tone: .none)
        let satNeg3 = try ICC.adjustedTable(base: baseTable, inputProfileURL: rpdURL, saturation: -3, tone: .none)

        // 1. Cerulean sky: no purple Abney bend (< 1.5° drift) and subtractive darkening (L <= L0)
        let skyRpd: (Float, Float, Float) = (0.36, 0.45, 0.56)
        let sky0 = baseTable.lookupTetra(skyRpd.0, skyRpd.1, skyRpd.2)
        let sky3 = sat3.lookupTetra(skyRpd.0, skyRpd.1, skyRpd.2)
        let okSky0 = Oklab.srgbToOklab(SIMD3(sky0.0, sky0.1, sky0.2))
        let okSky3 = Oklab.srgbToOklab(SIMD3(sky3.0, sky3.1, sky3.2))
        #expect(abs(Self.hueDiffDeg(okSky3.hueDegrees, okSky0.hueDegrees)) < 1.5)
        #expect(okSky3.L <= okSky0.L + 1e-4)

        // 2. Deep cobalt desaturation (-3): eliminates CIELAB's +33° purple shift (< 1.0° drift)
        let cobaltRpd: (Float, Float, Float) = (0.24, 0.34, 0.52)
        let cob0 = baseTable.lookupTetra(cobaltRpd.0, cobaltRpd.1, cobaltRpd.2)
        let cobM3 = satNeg3.lookupTetra(cobaltRpd.0, cobaltRpd.1, cobaltRpd.2)
        let okCob0 = Oklab.srgbToOklab(SIMD3(cob0.0, cob0.1, cob0.2))
        let okCobM3 = Oklab.srgbToOklab(SIMD3(cobM3.0, cobM3.1, cobM3.2))
        #expect(abs(Self.hueDiffDeg(okCobM3.hueDegrees, okCob0.hueDegrees)) < 1.0)

        // 3. AutoGrade's Oklab.applyVibrancePunch matches SaturationModel.applyOklabPunch identically
        let sample = OklabColor(L: 0.62, a: 0.08, b: 0.09)
        let agOut = Oklab.applyVibrancePunch(sample, saturation: 3)
        let coreOut = SaturationModel.applyOklabPunch(OklabTriplet(L: sample.L, a: sample.a, b: sample.b), saturation: 3)
        #expect(abs(agOut.L - coreOut.L) < 1e-6)
        #expect(abs(agOut.a - coreOut.a) < 1e-6)
        #expect(abs(agOut.b - coreOut.b) < 1e-6)

        // 4. Neutral axis remains strictly neutral
        let grey0 = baseTable.lookupTetra(0.42, 0.42, 0.42)
        let grey3 = sat3.lookupTetra(0.42, 0.42, 0.42)
        #expect(abs(grey3.0 - grey0.0) < 1e-4)
        #expect(abs(grey3.1 - grey0.1) < 1e-4)
        #expect(abs(grey3.2 - grey0.2) < 1e-4)

        // 5. Extended scale (-10...10): +10 pushes non-skin muted chroma well beyond +5 without purple bend,
        //    keeps warm skin tones protected under the soft skin ceiling, and -10 reaches pure monochrome.
        let sat5 = try ICC.adjustedTable(base: baseTable, inputProfileURL: rpdURL, saturation: 5, tone: .none)
        let sat10 = try ICC.adjustedTable(base: baseTable, inputProfileURL: rpdURL, saturation: 10, tone: .none)
        let satNeg10 = try ICC.adjustedTable(base: baseTable, inputProfileURL: rpdURL, saturation: -10, tone: .none)

        let mutedFoliageRpd: (Float, Float, Float) = (0.35, 0.38, 0.36)
        let f0 = baseTable.lookupTetra(mutedFoliageRpd.0, mutedFoliageRpd.1, mutedFoliageRpd.2)
        let f5 = sat5.lookupTetra(mutedFoliageRpd.0, mutedFoliageRpd.1, mutedFoliageRpd.2)
        let f10 = sat10.lookupTetra(mutedFoliageRpd.0, mutedFoliageRpd.1, mutedFoliageRpd.2)
        let fNeg10 = satNeg10.lookupTetra(mutedFoliageRpd.0, mutedFoliageRpd.1, mutedFoliageRpd.2)
        let okF0 = Oklab.srgbToOklab(SIMD3(f0.0, f0.1, f0.2))
        let okF5 = Oklab.srgbToOklab(SIMD3(f5.0, f5.1, f5.2))
        let okF10 = Oklab.srgbToOklab(SIMD3(f10.0, f10.1, f10.2))
        let okFNeg10 = Oklab.srgbToOklab(SIMD3(fNeg10.0, fNeg10.1, fNeg10.2))
        #expect(okF5.chroma > okF0.chroma + 0.015, "Expected sat=+5 to boost muted foliage over sat=0")
        #expect(okF10.chroma > okF5.chroma + 0.008, "Expected sat=+10 to push muted foliage beyond sat=+5")
        #expect(okFNeg10.chroma < 0.002, "Expected sat=-10 to fully desaturate to monochrome, got C=\(okFNeg10.chroma)")

        let warmSkinRpd: (Float, Float, Float) = (0.43, 0.41, 0.37)
        let sk10 = sat10.lookupTetra(warmSkinRpd.0, warmSkinRpd.1, warmSkinRpd.2)
        let okSk10 = Oklab.srgbToOklab(SIMD3(sk10.0, sk10.1, sk10.2))
        #expect(okSk10.chroma < 0.14, "Expected warm skin chroma to remain bounded by soft skin ceiling at sat=+10, got C=\(okSk10.chroma)")

        let sky10 = sat10.lookupTetra(skyRpd.0, skyRpd.1, skyRpd.2)
        let okSky10 = Oklab.srgbToOklab(SIMD3(sky10.0, sky10.1, sky10.2))
        #expect(abs(Self.hueDiffDeg(okSky10.hueDegrees, okSky0.hueDegrees)) < 1.5, "Expected sat=+10 sky hue drift < 1.5°")
        #expect(okSky10.L <= okSky0.L + 1e-4)
    }

    @Test("AutoGrade.solveV2 applies one uniform roll-wide ideal saturation across all frames")
    func autoGradeAppliesUniformRollWideSaturation() {
        func makeFrame(r: UInt8, g: UInt8, b: UInt8, bg: UInt8) -> ImageU8 {
            var img = ImageU8(rows: 48, cols: 64, channels: 3)
            for y in 0..<48 {
                for x in 0..<64 {
                    let off = (y * 64 + x) * 3
                    if x >= 16 && x < 48 && y >= 12 && y < 36 {
                        img.data[off] = r; img.data[off + 1] = g; img.data[off + 2] = b
                    } else {
                        let v = UInt8(min(255, max(0, Int(bg) + ((x + y) % 15) - 7)))
                        img.data[off] = v; img.data[off + 1] = v; img.data[off + 2] = v
                    }
                }
            }
            return img
        }

        // Mixed roll: muted scene + moderate scene + vivid scene + misty scene
        let mixedFrames: [(Int, ImageU8, AutoGrade.SemanticFrameContext?)] = [
            (0, makeFrame(r: 138, g: 130, b: 120, bg: 128), nil), // muted
            (1, makeFrame(r: 168, g: 135, b: 92, bg: 132), nil),  // moderate warm
            (2, makeFrame(r: 225, g: 95, b: 48, bg: 120), nil),   // vivid orange-red
            (3, makeFrame(r: 185, g: 186, b: 188, bg: 196), nil), // foggy neutral
        ]
        let mixedOut = AutoGrade.solveV2(
            images: mixedFrames,
            options: AutoGrade.SolveOptions(moodMode: .natural, useClosedLoop: true, useSessionGraph: true)
        )
        let mixedSats = (0..<4).compactMap { mixedOut.results[$0]?.result.saturation }
        #expect(mixedSats.count == 4)
        #expect(Set(mixedSats).count == 1, "Expected every frame on roll to share one saturation, got \(mixedSats)")

        // Muted roll should pick higher uniform saturation than a vividly saturated roll
        let mutedRoll: [(Int, ImageU8, AutoGrade.SemanticFrameContext?)] = (0..<3).map { i in
            (i, makeFrame(r: 142, g: 132, b: 118, bg: 128), nil)
        }
        let vividRoll: [(Int, ImageU8, AutoGrade.SemanticFrameContext?)] = (0..<3).map { i in
            (i, makeFrame(r: 240, g: 45, b: 30, bg: 115), nil)
        }
        let mutedSat = AutoGrade.solveV2(images: mutedRoll).results[0]!.result.saturation
        let vividSat = AutoGrade.solveV2(images: vividRoll).results[0]!.result.saturation
        #expect(mutedSat > vividSat, "Expected muted roll sat (\(mutedSat)) > vivid roll sat (\(vividSat))")
    }

    @Test func exportSaturationComparison() async throws {
        guard let outDirPath = ProcessInfo.processInfo.environment["PAKON_SAT_COMPARE_DIR"],
              !outDirPath.isEmpty else {
            return
        }
        let label = ProcessInfo.processInfo.environment["PAKON_SAT_COMPARE_LABEL"] ?? "run"
        let fm = FileManager.default
        let outDir = URL(fileURLWithPath: outDirPath, isDirectory: true)
        try fm.createDirectory(at: outDir, withIntermediateDirectories: true)

        let repoRoot = TestFixtures.repoRoot
        let rpdURL = try TestFixtures.profile("rpd.pf")
        let baseTable = try ResourceTableCache.shared.table(named: ColorEngineKind.psi3.rpdTableResource)

        // 1. Evaluate canonical RPD swatches (sampled through real rpd.pf LUT!)
        let rpdSwatches: [(String, (Float, Float, Float))] = [
            ("Cerulean Sky", (0.36, 0.45, 0.56)),
            ("Deep Cobalt Blue", (0.24, 0.34, 0.52)),
            ("Fitzpatrick II Skin", (0.64, 0.55, 0.48)),
            ("Fitzpatrick V Skin", (0.42, 0.34, 0.28)),
            ("Autumn Larch Gold", (0.60, 0.48, 0.30)),
            ("Vivid Red", (0.58, 0.34, 0.30)),
            ("Forest Green", (0.32, 0.44, 0.33)),
            ("Neutral Mid-Grey", (0.45, 0.45, 0.45)),
            ("Pale Mist Highlight", (0.76, 0.77, 0.76)),
        ]

        var swatchMetrics: [SwatchMetric] = []
        for s: Int32 in [-3, 1, 2, 3, 5] {
            let adjTbl = try ICC.adjustedTable(base: baseTable, inputProfileURL: rpdURL, saturation: s, tone: .none)
            for (name, rpd) in rpdSwatches {
                let s0 = baseTable.lookupTetra(rpd.0, rpd.1, rpd.2)
                let s1 = adjTbl.lookupTetra(rpd.0, rpd.1, rpd.2)
                let ok0 = Oklab.srgbToOklab(SIMD3(s0.0, s0.1, s0.2))
                let ok1 = Oklab.srgbToOklab(SIMD3(s1.0, s1.1, s1.2))
                let hd = (ok0.chroma > 0.01 && ok1.chroma > 0.01) ? Self.hueDiffDeg(ok1.hueDegrees, ok0.hueDegrees) : 0
                let cr = ok0.chroma > 0.005 ? ok1.chroma / ok0.chroma : 1.0
                swatchMetrics.append(SwatchMetric(
                    name: name,
                    sat: s,
                    okL0: ok0.L, okC0: ok0.chroma, okHue0: ok0.hueDegrees,
                    okL1: ok1.L, okC1: ok1.chroma, okHue1: ok1.hueDegrees,
                    hueDriftDeg: hd,
                    chromaRatio: cr,
                    deltaL: ok1.L - ok0.L,
                    srgbOut: [s1.0, s1.1, s1.2]
                ))
            }
        }

        // 2. Render representative real Pakon raw frames
        struct TargetRoll {
            let slug: String
            let rawPath: String
            let frames1Based: [Int]
        }
        let targets: [TargetRoll] = [
            TargetRoll(
                slug: "ektar",
                rawPath: "/Users/sdierauf/Desktop/pakon/ektar engadine/2026-12-15-16-23-scan.raw",
                frames1Based: [11, 20]
            ),
            TargetRoll(
                slug: "opticolor",
                rawPath: "/Users/sdierauf/Desktop/pakon/opticolor saastal/2026-12-15-16-45-scan.raw",
                frames1Based: [8, 13, 23]
            ),
            TargetRoll(
                slug: "roll000001",
                rawPath: "/Users/sdierauf/Desktop/pakon/000001/2026-12-15-07-13-scan.raw",
                frames1Based: [8]
            ),
        ]

        let satLevels: [Int32] = [0, 2, 3, 5, -3]
        var frameMetrics: [FrameMetric] = []
        let eepromRoot = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support/Pakon/eeprom")
        let eepromDir = RollEnv.findEepromDir(eepromRoot: eepromRoot)

        for target in targets {
            let rawURL = URL(fileURLWithPath: target.rawPath)
            guard fm.fileExists(atPath: rawURL.path) else { continue }
            let tempDir = fm.temporaryDirectory.appendingPathComponent("pakon-sat-cmp-\(target.slug)-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: tempDir) }

            let env = RollEnv(repoRoot: repoRoot, tempDir: tempDir, eepromDir: eepromDir, preferGPU: true)
            let meta = try RollEngine.prescan(env: env, rawURL: rawURL, film: .c41, format: .full)
            let (boxes, orients) = Self.loadRollCropsAndOrients(rawURL: rawURL, meta: meta)
            let crops = boxes.enumerated().map { idx, b in
                FrameCrop(r0: b.0, c0: b.1, r1: b.2, c1: b.3, orient: orients[idx], adj: nil)
            }
            let req = ExportRequest(
                ribbonURL: meta.ribbon,
                irRibbonURL: meta.irRibbon,
                irNoiseURL: meta.irNoise,
                outDir: outDir,
                film: .c41,
                engine: .psi3,
                frames: crops,
                dmin: meta.dmin,
                formats: [.jpeg],
                useICE: false,
                rawURL: rawURL,
                baseK: meta.baseK
            )
            let previewer = try RollEngine.previewer(env: env, req: req, meta: meta)

            for f1 in target.frames1Based {
                let idx = f1 - 1
                guard idx >= 0 && idx < crops.count else { continue }
                let baseCrop = crops[idx]
                let baseImg = try previewer.frameImageU8(index: idx, size: "large", crop: baseCrop, original: false, icePreview: false)
                let baseOut = outDir.appendingPathComponent("\(target.slug)_f\(String(format: "%02d", f1))_sat0.jpg")
                try Output.writeJpeg(url: baseOut, img: baseImg, quality: 94)

                for s in satLevels where s != 0 {
                    var c = baseCrop
                    c.adj = Adjust(saturation: s)
                    let img = try previewer.frameImageU8(index: idx, size: "large", crop: c, original: false, icePreview: false)
                    let tag = s > 0 ? "satp\(s)" : "satm\(-s)"
                    let dst = outDir.appendingPathComponent("\(target.slug)_f\(String(format: "%02d", f1))_\(tag).jpg")
                    try Output.writeJpeg(url: dst, img: img, quality: 94)

                    frameMetrics.append(Self.evaluateFrameMetrics(
                        slug: target.slug,
                        frameNumber: f1,
                        sat: s,
                        baseImg: baseImg,
                        satImg: img
                    ))
                }
            }
        }

        let report = Report(label: label, swatches: swatchMetrics, frames: frameMetrics)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(report).write(to: outDir.appendingPathComponent("metrics.json"))
        print("[DyeSaturationComparison] Exported \(label): \(swatchMetrics.count) swatches, \(frameMetrics.count) frames -> \(outDir.path)")
    }
}
