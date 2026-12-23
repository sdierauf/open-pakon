import Foundation
import Testing
@testable import PakonImage
@testable import PakonImageAutoGrade
@testable import PakonImageCore
import PakonImageOutput
import PakonImageVision
import PakonProto
import PakonSidecar

@Suite("AutoGrade Regression Harness")
struct AutoGradeRegressionHarnessTests {

    // MARK: - Helpers

    private static func clampU8(_ v: Double) -> UInt8 {
        UInt8(min(255, max(0, Int(v.rounded()))))
    }

    private struct RenderedMetrics: Codable {
        var y02: Double
        var y25: Double
        var y50: Double
        var y95: Double
        var y98: Double
        var highlightClipPct: Double
        var shadowCrushPct: Double
        var oklabC85: Double
    }

    private static func computeRenderedMetrics(_ img: ImageU8) -> RenderedMetrics {
        let count = img.rows * img.cols
        guard count > 0, img.channels >= 3 else {
            return RenderedMetrics(
                y02: 0, y25: 0, y50: 0, y95: 0, y98: 0,
                highlightClipPct: 0, shadowCrushPct: 0, oklabC85: 0
            )
        }
        var lumas: [Double] = []
        lumas.reserveCapacity(count)
        var chromas: [Double] = []
        chromas.reserveCapacity(count / 4 + 1)
        var hiClip = 0
        var loCrush = 0

        for i in 0..<count {
            let off = i * img.channels
            let r = img.data[off]
            let g = img.data[off + 1]
            let b = img.data[off + 2]
            let maxC = max(r, max(g, b))
            if maxC >= 253 { hiClip += 1 }
            if maxC <= 2 { loCrush += 1 }
            let y = 0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)
            lumas.append(y)

            if i % 4 == 0 {
                let lab = Oklab.srgbToOklab(SIMD3<Float>(
                    Float(r) / 255.0,
                    Float(g) / 255.0,
                    Float(b) / 255.0
                ))
                chromas.append(Double(lab.chroma))
            }
        }

        lumas.sort()
        chromas.sort()

        func pct(_ arr: [Double], _ p: Double) -> Double {
            guard !arr.isEmpty else { return 0 }
            let idx = min(arr.count - 1, max(0, Int((p * Double(arr.count - 1)).rounded())))
            return arr[idx]
        }

        let inv = 100.0 / Double(count)
        return RenderedMetrics(
            y02: pct(lumas, 0.02),
            y25: pct(lumas, 0.25),
            y50: pct(lumas, 0.50),
            y95: pct(lumas, 0.95),
            y98: pct(lumas, 0.98),
            highlightClipPct: Double(hiClip) * inv,
            shadowCrushPct: Double(loCrush) * inv,
            oklabC85: pct(chromas, 0.85)
        )
    }

    private static func simulateAdjust(_ img: ImageU8, grade: AutoGrade.Result) -> ImageU8 {
        let count = img.rows * img.cols
        var out = ImageU8(rows: img.rows, cols: img.cols, channels: 3)
        let slope = 1.0 + 0.65 * (Double(grade.contrast) / 2000.0)
        let rScale = pow(10.0, Double(grade.red) / 1100.0)
        let gScale = pow(10.0, Double(grade.green) / 1100.0)
        let bScale = pow(10.0, Double(grade.blue) / 1100.0)
        let brShift = pow(10.0, Double(grade.brightness) / 1045.0)
        let lightsGain = Double(grade.lights) * 0.14
        let darksGain = Double(grade.darks) * 0.14
        let whitesGain = Double(grade.whites) * 0.12
        let blacksGain = Double(grade.blacks) * 0.08
        let satScale = 1.0 + Double(grade.saturation) * 0.12

        for i in 0..<count {
            let off = i * img.channels
            var r = 124.0 + (Double(img.data[off]) - 124.0) * slope
            var g = 124.0 + (Double(img.data[off + 1]) - 124.0) * slope
            var b = 124.0 + (Double(img.data[off + 2]) - 124.0) * slope

            r *= rScale * brShift
            g *= gScale * brShift
            b *= bScale * brShift

            let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            r = y + (r - y) * satScale
            g = y + (g - y) * satScale
            b = y + (b - y) * satScale

            let yNorm = min(max(y / 255.0, 0.0), 1.0)
            let wLights = yNorm * yNorm
            let wDarks = (1.0 - yNorm) * (1.0 - yNorm)
            let zoneShift = lightsGain * wLights + darksGain * wDarks
                + whitesGain * wLights * yNorm + blacksGain * wDarks * (1.0 - yNorm)

            out.data[i * 3] = clampU8(r + zoneShift)
            out.data[i * 3 + 1] = clampU8(g + zoneShift)
            out.data[i * 3 + 2] = clampU8(b + zoneShift)
        }
        return out
    }

    private static func assertSlidersWithinSafetyClamps(_ r: AutoGrade.Result) {
        let intSliders: [Int32] = [
            r.red, r.green, r.blue,
            r.brightness, r.contrast,
            r.lights, r.darks, r.whites, r.blacks,
            r.highlightRed, r.highlightGreen, r.highlightBlue,
            r.shadowRed, r.shadowGreen, r.shadowBlue,
        ]
        for v in intSliders {
            #expect(v >= -500 && v <= 500, "Slider value \(v) outside [-500, 500]")
        }
        #expect(r.saturation >= -5 && r.saturation <= 5, "Saturation \(r.saturation) outside [-5, 5]")
        #expect(abs(r.red + r.green + r.blue) <= 1, "RGB triplet not zero-sum: \(r.red), \(r.green), \(r.blue)")
        #expect(abs(r.highlightRed + r.highlightGreen + r.highlightBlue) <= 1,
                "Highlight RGB triplet not zero-sum: \(r.highlightRed), \(r.highlightGreen), \(r.highlightBlue)")
        #expect(abs(r.shadowRed + r.shadowGreen + r.shadowBlue) <= 1,
                "Shadow RGB triplet not zero-sum: \(r.shadowRed), \(r.shadowGreen), \(r.shadowBlue)")
    }

    private static func makeBalancedScene(
        width: Int = 96,
        height: Int = 64,
        castR: Double = 1.0,
        castG: Double = 1.0,
        castB: Double = 1.0,
        seed: Int = 0
    ) -> ImageU8 {
        var img = ImageU8(rows: height, cols: width, channels: 3)
        for y in 0..<height {
            let yn = Double(y) / Double(max(1, height - 1))
            for x in 0..<width {
                let xn = Double(x) / Double(max(1, width - 1))
                let jitter = Double(((x * 29 + y * 17 + seed * 11) % 7) - 3) * 0.6
                let r: Double
                let g: Double
                let b: Double
                if yn < 0.28 && xn > 0.12 && xn < 0.88 {
                    r = 112.0 + jitter; g = 152.0 + jitter; b = 204.0 + jitter
                } else if yn > 0.66 && xn > 0.10 && xn < 0.48 {
                    r = 62.0 + jitter; g = 108.0 + jitter; b = 56.0 + jitter
                } else if yn > 0.36 && yn < 0.64 && xn > 0.60 && xn < 0.84 {
                    r = 186.0 + jitter; g = 140.0 + jitter; b = 114.0 + jitter
                } else {
                    let base = 32.0 + 188.0 * xn + jitter
                    r = base; g = base; b = base
                }
                let off = (y * width + x) * 3
                img.data[off] = clampU8(r * castR)
                img.data[off + 1] = clampU8(g * castG)
                img.data[off + 2] = clampU8(b * castB)
            }
        }
        return img
    }

    private static func makeSnowFrame(
        width: Int = 100,
        height: Int = 80,
        brightFrac: Double
    ) -> ImageU8 {
        var img = ImageU8(rows: height, cols: width, channels: 3)
        let total = width * height
        let targetBright = Int((brightFrac * Double(total)).rounded())
        var idx = 0
        for y in 0..<height {
            let yn = Double(y) / Double(max(1, height - 1))
            for x in 0..<width {
                let jitter = Double(((x * 13 + y * 19) % 5) - 2) * 0.5
                let off = idx * 3
                if idx < targetBright {
                    // Luminous neutral snow (~208..232)
                    let v = 212.0 + 16.0 * yn + jitter
                    img.data[off] = clampU8(v)
                    img.data[off + 1] = clampU8(v)
                    img.data[off + 2] = clampU8(v)
                } else {
                    // Mid-to-dark pine/sky/rock balance
                    let r = 82.0 + 38.0 * (1.0 - yn) + jitter
                    let g = 96.0 + 36.0 * (1.0 - yn) + jitter
                    let b = 112.0 + 50.0 * (1.0 - yn) + jitter
                    img.data[off] = clampU8(r)
                    img.data[off + 1] = clampU8(g)
                    img.data[off + 2] = clampU8(b)
                }
                idx += 1
            }
        }
        return img
    }

    // MARK: - Synthetic Tricky-Case Benchmark Tests

    @Test func backlitPortraitWithVisionMasks() {
        let w = 96, h = 64
        var img = ImageU8(rows: h, cols: w, channels: 3)
        var subjectMask = [Float](repeating: 0, count: w * h)
        var skinMask = [Float](repeating: 0, count: w * h)

        for y in 0..<h {
            let yn = Double(y) / Double(h - 1)
            for x in 0..<w {
                let xn = Double(x) / Double(w - 1)
                let idx = y * w + x
                let off = idx * 3
                let dx = (xn - 0.5) / 0.16
                let dy = (yn - 0.55) / 0.28
                let inFace = (dx * dx + dy * dy) <= 1.0
                let bx = (xn - 0.5) / 0.24
                let by = (yn - 0.72) / 0.34
                let inSubject = inFace || (bx * bx + by * by) <= 1.0

                if inFace {
                    // Underexposed backlit warm skin tone
                    img.data[off] = 68
                    img.data[off + 1] = 48
                    img.data[off + 2] = 38
                    skinMask[idx] = 1.0
                    subjectMask[idx] = 1.0
                } else if inSubject {
                    img.data[off] = 34
                    img.data[off + 1] = 36
                    img.data[off + 2] = 42
                    subjectMask[idx] = 1.0
                } else {
                    // Bright sunlit sky/window background
                    let v = 220.0 + 22.0 * (1.0 - yn)
                    img.data[off] = Self.clampU8(v - 6)
                    img.data[off + 1] = Self.clampU8(v)
                    img.data[off + 2] = Self.clampU8(v + 8)
                }
            }
        }

        let semantic = AutoGrade.SemanticFrameContext(
            hasFaces: true,
            faceCount: 1,
            skinFraction: Double(skinMask.filter { $0 > 0.5 }.count) / Double(w * h),
            subjectFraction: Double(subjectMask.filter { $0 > 0.5 }.count) / Double(w * h),
            skyFraction: 0.45,
            sceneTags: ["portrait", "person", "outdoor"],
            skinMask: skinMask,
            subjectMask: subjectMask,
            maskWidth: w,
            maskHeight: h
        )

        let stats = AutoGrade.analyze(image: img)
        let out = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: stats, image: img, semantic: semantic)],
            options: AutoGrade.SolveOptions(flavor: .pakon, useClosedLoop: true, useSessionGraph: true)
        )
        guard let v2 = out.results[0] else {
            Issue.record("AutoGrade.solveV2 returned no result for backlitPortraitWithVisionMasks")
            return
        }

        let r = v2.result
        Self.assertSlidersWithinSafetyClamps(r)
        #expect(r.lights <= 40, "Expected highlight preservation (lights <= 40), got \(r.lights)")
        #expect(r.blacks >= -120 && r.darks >= -120,
                "Expected shadows not blindly crushed: darks=\(r.darks) blacks=\(r.blacks)")
        print(String(format: "[backlitPortrait] y50=%.1f darkFrac=%.3f brightNeutral=%.3f -> br=%d con=%d li=%d dk=%d wh=%d bl=%d sat=%d diag=%@",
                     stats.y50, stats.darkFrac, stats.brightNeutralFrac,
                     r.brightness, r.contrast, r.lights, r.darks, r.whites, r.blacks, r.saturation,
                     v2.diagnosis.summary))
    }

    @Test func highKeySnowStability() {
        let img1 = Self.makeSnowFrame(brightFrac: 0.29)
        let img2 = Self.makeSnowFrame(brightFrac: 0.31)
        let s1 = AutoGrade.analyze(image: img1)
        let s2 = AutoGrade.analyze(image: img2)

        let out1 = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: s1, image: img1)],
            options: AutoGrade.SolveOptions(flavor: .pakon, useClosedLoop: true, useSessionGraph: false)
        )
        let out2 = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: s2, image: img2)],
            options: AutoGrade.SolveOptions(flavor: .pakon, useClosedLoop: true, useSessionGraph: false)
        )
        guard let r1 = out1.results[0]?.result, let r2 = out2.results[0]?.result else {
            Issue.record("AutoGrade.solveV2 returned no result for highKeySnowStability")
            return
        }

        Self.assertSlidersWithinSafetyClamps(r1)
        Self.assertSlidersWithinSafetyClamps(r2)

        let m1 = Self.computeRenderedMetrics(Self.simulateAdjust(img1, grade: r1))
        let m2 = Self.computeRenderedMetrics(Self.simulateAdjust(img2, grade: r2))
        print(String(format: "[highKeySnowStability] 0.29: brightFrac=%.3f br=%d con=%d li=%d postY50=%.1f | 0.31: brightFrac=%.3f br=%d con=%d li=%d postY50=%.1f | dBr=%d",
                     s1.brightNeutralFrac, r1.brightness, r1.contrast, r1.lights, m1.y50,
                     s2.brightNeutralFrac, r2.brightness, r2.contrast, r2.lights, m2.y50,
                     abs(Int(r1.brightness) - Int(r2.brightness))))

        #expect(m1.y50 >= 95.0 && m2.y50 >= 95.0, "Snow frames should stay luminous: y50=(\(m1.y50), \(m2.y50))")
        #expect(abs(Int(r1.brightness) - Int(r2.brightness)) <= 20)
    }

    @Test func letterboxedPanoramaFrame() {
        let w = 240, h = 120
        let bar = Int((Double(h) * 0.15).rounded())
        let inner = Self.makeBalancedScene(width: w, height: h - 2 * bar, seed: 3)
        var img = ImageU8(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            if y < bar || y >= h - bar {
                continue // pure black letterbox bar
            }
            let srcOff = (y - bar) * w * 3
            let dstOff = y * w * 3
            img.data.replaceSubrange(dstOff..<(dstOff + w * 3), with: inner.data[srcOff..<(srcOff + w * 3)])
        }

        let stats = AutoGrade.analyze(image: img)
        let out = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: stats, image: img)],
            options: AutoGrade.SolveOptions(flavor: .pakon, useClosedLoop: true, useSessionGraph: false)
        )
        guard let v2 = out.results[0] else {
            Issue.record("AutoGrade.solveV2 returned no result for letterboxedPanoramaFrame")
            return
        }
        let r = v2.result
        Self.assertSlidersWithinSafetyClamps(r)
        print(String(format: "[letterboxedPanorama] input y50=%.1f darkFrac=%.3f scene=%@ -> br=%d con=%d li=%d dk=%d wh=%d bl=%d sat=%d",
                     stats.y50, stats.darkFrac, AutoGrade.understandScene(stats).kind.rawValue,
                     r.brightness, r.contrast, r.lights, r.darks, r.whites, r.blacks, r.saturation))
    }

    @Test func vividOversaturatedEktarScene() {
        let w = 96, h = 64
        var img = ImageU8(rows: h, cols: w, channels: 3)
        for y in 0..<h {
            let yn = Double(y) / Double(h - 1)
            for x in 0..<w {
                let xn = Double(x) / Double(w - 1)
                let off = (y * w + x) * 3
                if xn < 0.34 {
                    img.data[off] = Self.clampU8(232 - 30 * yn)
                    img.data[off + 1] = Self.clampU8(34 + 22 * yn)
                    img.data[off + 2] = Self.clampU8(26 + 18 * yn)
                } else if xn < 0.67 {
                    img.data[off] = Self.clampU8(24 + 18 * yn)
                    img.data[off + 1] = Self.clampU8(198 - 25 * yn)
                    img.data[off + 2] = Self.clampU8(46 + 20 * yn)
                } else {
                    img.data[off] = Self.clampU8(28 + 18 * yn)
                    img.data[off + 1] = Self.clampU8(64 + 25 * yn)
                    img.data[off + 2] = Self.clampU8(238 - 24 * yn)
                }
            }
        }

        let stats = AutoGrade.analyze(image: img)
        let out = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: stats, image: img)],
            options: AutoGrade.SolveOptions(flavor: .pakon, useClosedLoop: true, useSessionGraph: false)
        )
        guard let v2 = out.results[0] else {
            Issue.record("AutoGrade.solveV2 returned no result for vividOversaturatedEktarScene")
            return
        }
        let r = v2.result
        Self.assertSlidersWithinSafetyClamps(r)
        let metrics = Self.computeRenderedMetrics(Self.simulateAdjust(img, grade: r))
        print(String(format: "[vividEktar] input c85=%.3f -> sat=%d br=%d con=%d hiClip=%.2f%% loCrush=%.2f%%",
                     stats.c85, r.saturation, r.brightness, r.contrast,
                     metrics.highlightClipPct, metrics.shadowCrushPct))
        #expect(r.saturation <= 1, "Expected controlled saturation (<= 1) on vivid scene, got \(r.saturation)")
        #expect(metrics.highlightClipPct <= 25.0, "Expected bounded gamut/highlight clipping (<= 25%), got \(metrics.highlightClipPct)%")
    }

    @Test func mixedTungstenAndDaylightRoll() {
        let frames: [AutoGrade.FrameInputV2] = [
            (0, 1.32, 0.96, 0.62), // Tungsten 1
            (1, 1.30, 0.97, 0.64), // Tungsten 2
            (2, 0.78, 0.98, 1.28), // Daylight 1
            (3, 0.80, 0.99, 1.25), // Daylight 2
        ].map { idx, r, g, b in
            let img = Self.makeBalancedScene(castR: r, castG: g, castB: b, seed: idx)
            return AutoGrade.FrameInputV2(index: idx, stats: AutoGrade.analyze(image: img), image: img)
        }

        let out = AutoGrade.solveV2(
            frames: frames,
            options: AutoGrade.SolveOptions(flavor: .pakon, useClosedLoop: true, useSessionGraph: true)
        )

        let s0 = out.sessionAssignments[0]
        let s1 = out.sessionAssignments[1]
        let s2 = out.sessionAssignments[2]
        let s3 = out.sessionAssignments[3]
        print("[mixedTungstenDaylight] sessions=(\(String(describing: s0)), \(String(describing: s1)), \(String(describing: s2)), \(String(describing: s3)))")

        #expect(s0 != nil && s0 == s1, "Expected warm tungsten frames to share a session")
        #expect(s2 != nil && s2 == s3, "Expected cool daylight frames to share a session")
        #expect(s0 != s2, "Expected tungsten and daylight frames to split into 2 sessions")

        guard let r0 = out.results[0]?.result,
              let r1 = out.results[1]?.result,
              let r2 = out.results[2]?.result,
              let r3 = out.results[3]?.result else {
            Issue.record("Missing frame results in mixedTungstenAndDaylightRoll")
            return
        }
        Self.assertSlidersWithinSafetyClamps(r0)
        Self.assertSlidersWithinSafetyClamps(r1)
        Self.assertSlidersWithinSafetyClamps(r2)
        Self.assertSlidersWithinSafetyClamps(r3)

        #expect(abs(Int(r0.red) - Int(r1.red)) <= 45, "Intra-session tungsten red WB mismatch: \(r0.red) vs \(r1.red)")
        #expect(abs(Int(r0.blue) - Int(r1.blue)) <= 45, "Intra-session tungsten blue WB mismatch: \(r0.blue) vs \(r1.blue)")
        #expect(abs(Int(r2.red) - Int(r3.red)) <= 45, "Intra-session daylight red WB mismatch: \(r2.red) vs \(r3.red)")
        #expect(abs(Int(r2.blue) - Int(r3.blue)) <= 45, "Intra-session daylight blue WB mismatch: \(r2.blue) vs \(r3.blue)")
    }

    @Test func extremeTasteBiasSafetyClamp() {
        let img = Self.makeSnowFrame(brightFrac: 0.72)
        let stats = AutoGrade.analyze(image: img)
        let hugeBias = AutoGrade.TasteBias(
            redOffset: 400,
            brightnessOffset: 300,
            contrastOffset: 300,
            saturationOffset: 5
        )
        let out = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: stats, image: img)],
            options: AutoGrade.SolveOptions(
                flavor: .pakon,
                useClosedLoop: true,
                useSessionGraph: false,
                tasteBias: hugeBias
            )
        )
        guard let r = out.results[0]?.result else {
            Issue.record("AutoGrade.solveV2 returned no result for extremeTasteBiasSafetyClamp")
            return
        }
        Self.assertSlidersWithinSafetyClamps(r)
        print(String(format: "[extremeTasteBias] red=%d grn=%d blu=%d br=%d con=%d sat=%d li=%d dk=%d wh=%d bl=%d",
                     r.red, r.green, r.blue, r.brightness, r.contrast, r.saturation,
                     r.lights, r.darks, r.whites, r.blacks))
    }

    // MARK: - Opt-in Real-Roll A/B Exporter

    private struct RealRollSpec {
        var slug: String
        var rawURL: URL
    }

    private struct SliderSnapshot: Codable {
        var red: Int32
        var green: Int32
        var blue: Int32
        var brightness: Int32
        var contrast: Int32
        var saturation: Int32
        var lights: Int32
        var darks: Int32
        var whites: Int32
        var blacks: Int32
        var highlightRed: Int32
        var highlightGreen: Int32
        var highlightBlue: Int32
        var shadowRed: Int32
        var shadowGreen: Int32
        var shadowBlue: Int32

        init(_ r: AutoGrade.Result) {
            self.red = r.red; self.green = r.green; self.blue = r.blue
            self.brightness = r.brightness; self.contrast = r.contrast
            self.saturation = r.saturation
            self.lights = r.lights; self.darks = r.darks
            self.whites = r.whites; self.blacks = r.blacks
            self.highlightRed = r.highlightRed; self.highlightGreen = r.highlightGreen; self.highlightBlue = r.highlightBlue
            self.shadowRed = r.shadowRed; self.shadowGreen = r.shadowGreen; self.shadowBlue = r.shadowBlue
        }
    }

    private struct RealRollMetricRecord: Codable {
        var roll: String
        var frameIndex: Int
        var flavor: String
        var outputFile: String
        var metrics: RenderedMetrics
        var sliders: SliderSnapshot
        var labLook: String
        var sessionID: Int?
        var sceneKind: String
        var diagnosisSummary: String
    }

    private static func selectRepresentativeFrames(statsByIndex: [(index: Int, stats: AutoGrade.FrameStats)]) -> [Int] {
        guard !statsByIndex.isEmpty else { return [] }
        var chosen: [Int] = []
        let byIndex = Dictionary(uniqueKeysWithValues: statsByIndex.map { ($0.index, $0.stats) })

        // 1. Highest brightNeutralFrac (snow/high-key), fallback to highest DR (y95 - y25).
        if let highKey = statsByIndex.max(by: { a, b in
            if abs(a.stats.brightNeutralFrac - b.stats.brightNeutralFrac) > 0.001,
               max(a.stats.brightNeutralFrac, b.stats.brightNeutralFrac) > 0.01 {
                return a.stats.brightNeutralFrac < b.stats.brightNeutralFrac
            }
            let drA = a.stats.y95 - a.stats.y25
            let drB = b.stats.y95 - b.stats.y25
            if abs(drA - drB) > 1e-6 { return drA < drB }
            return a.index > b.index
        }) {
            chosen.append(highKey.index)
        }

        // 2. Highest DR with dark lower quartile (backlit) or lowest y50 (low-key).
        let remaining2 = statsByIndex.filter { !chosen.contains($0.index) }
        if let backlit = remaining2.max(by: { a, b in
            let scoreA = (a.stats.y95 - a.stats.y25) + max(0.0, 90.0 - a.stats.y25) * 0.8 + max(0.0, 120.0 - a.stats.y50) * 0.25
            let scoreB = (b.stats.y95 - b.stats.y25) + max(0.0, 90.0 - b.stats.y25) * 0.8 + max(0.0, 120.0 - b.stats.y50) * 0.25
            if abs(scoreA - scoreB) > 1e-6 { return scoreA < scoreB }
            return a.index > b.index
        }) {
            chosen.append(backlit.index)
        }

        // 3. Highest c85 (most vivid chroma), fallback to adjacent burst frame.
        let remaining3 = statsByIndex.filter { !chosen.contains($0.index) }
        if let vivid = remaining3.max(by: { a, b in
            if abs(a.stats.c85 - b.stats.c85) > 1e-6 { return a.stats.c85 < b.stats.c85 }
            return a.index > b.index
        }), byIndex[vivid.index] != nil {
            chosen.append(vivid.index)
        } else if let anchor = chosen.first,
                  let adj = remaining3.first(where: { abs($0.index - anchor) == 1 }) ?? remaining3.first {
            chosen.append(adj.index)
        }

        return chosen.sorted()
    }

    private static func loadRollCropsAndOrients(rawURL: URL, meta: RollMeta) -> (boxes: [(Int, Int, Int, Int)], orients: [Orient]) {
        var boxes: [(Int, Int, Int, Int)] = []
        if let saved = Sidecar.getDict(rawURL, section: .crops),
           let rawBoxes = saved["boxes"] as? [[Any]] {
            for b in rawBoxes where b.count >= 4 {
                if let r0 = (b[0] as? NSNumber)?.intValue,
                   let c0 = (b[1] as? NSNumber)?.intValue,
                   let r1 = (b[2] as? NSNumber)?.intValue,
                   let c1 = (b[3] as? NSNumber)?.intValue,
                   r1 > r0, c1 > c0 {
                    boxes.append((r0, c0, r1, c1))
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
           let frames = edits["frames"] as? [[String: Any]] {
            for i in 0..<min(frames.count, orients.count) {
                if let o = frames[i]["orient"] as? [String: Any],
                   let data = try? JSONSerialization.data(withJSONObject: o),
                   let decoded = try? JSONDecoder().decode(Orient.self, from: data) {
                    orients[i] = decoded
                }
            }
        }
        return (boxes, orients)
    }

    @Test func realRollABExporter() async throws {
        guard let outDirPath = ProcessInfo.processInfo.environment["PAKON_REAL_ROLL_AB_DIR"],
              !outDirPath.isEmpty else {
            return
        }

        let useVision = ProcessInfo.processInfo.environment["PAKON_AB_VISION"] == "1"
        let singleDiag = ProcessInfo.processInfo.environment["PAKON_AB_SINGLE_DIAG"] == "1"
        let onlyRollsRaw = ProcessInfo.processInfo.environment["PAKON_AB_ONLY_ROLLS"] ?? ""
        let onlyRolls: Set<String> = Set(
            onlyRollsRaw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        )

        let fm = FileManager.default
        let outDirURL = URL(fileURLWithPath: outDirPath, isDirectory: true)
        try fm.createDirectory(at: outDirURL, withIntermediateDirectories: true)

        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let manifestURL = outDirURL.deletingLastPathComponent().appendingPathComponent("selected_frames.json")
        var manifest: [String: [Int]] = [:]
        var manifestLoaded = false
        if let data = try? Data(contentsOf: manifestURL),
           let decoded = try? JSONDecoder().decode([String: [Int]].self, from: data) {
            manifest = decoded
            manifestLoaded = true
        }

        let rolls: [RealRollSpec] = [
            RealRollSpec(
                slug: "ektar_engadine",
                rawURL: URL(fileURLWithPath: "/Users/sdierauf/Desktop/pakon/ektar engadine/2026-12-15-16-23-scan.raw")
            ),
            RealRollSpec(
                slug: "opticolor_saastal",
                rawURL: URL(fileURLWithPath: "/Users/sdierauf/Desktop/pakon/opticolor saastal/2026-12-15-16-45-scan.raw")
            ),
            RealRollSpec(
                slug: "roll_000001",
                rawURL: URL(fileURLWithPath: "/Users/sdierauf/Desktop/pakon/000001/2026-12-15-07-13-scan.raw")
            ),
        ]

        var allMetrics: [RealRollMetricRecord] = []
        let flavors: [AutoGrade.Flavor] = [.pakon, .nlp, .frontier]

        for roll in rolls {
            if !onlyRolls.isEmpty && !onlyRolls.contains(roll.slug) {
                continue
            }
            guard fm.fileExists(atPath: roll.rawURL.path) else {
                print("[realRollABExporter] Skipping missing roll \(roll.slug): \(roll.rawURL.path)")
                continue
            }

            let tempDir = fm.temporaryDirectory.appendingPathComponent("pakon-ab-\(roll.slug)-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: tempDir) }

            let filmName = Sidecar.getString(roll.rawURL, section: .film) ?? "c41"
            let film = FilmKind(name: filmName) ?? .c41
            let formatRaw = Sidecar.getString(roll.rawURL, section: .format) ?? FrameFormat.full.rawValue
            let format = FrameFormat(rawValue: formatRaw) ?? .full

            let eepromRoot = URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support/Pakon/eeprom")
            let eepromDir = RollEnv.findEepromDir(eepromRoot: eepromRoot)
            let env = RollEnv(repoRoot: repoRoot, tempDir: tempDir, eepromDir: eepromDir, preferGPU: false)
            let meta = try RollEngine.prescan(env: env, rawURL: roll.rawURL, film: film, format: format)
            let (boxes, orients) = Self.loadRollCropsAndOrients(rawURL: roll.rawURL, meta: meta)
            guard !boxes.isEmpty else {
                print("[realRollABExporter] Skipping roll with no boxes: \(roll.slug)")
                continue
            }

            let crops = boxes.enumerated().map { idx, b in
                FrameCrop(r0: b.0, c0: b.1, r1: b.2, c1: b.3, orient: orients[idx], adj: nil)
            }
            let engineRaw = ProcessInfo.processInfo.environment["PAKON_AB_ENGINE"]?.lowercased() ?? "psi3"
            let engineKind: ColorEngineKind = (engineRaw == "psi3premium") ? .psi3premium : .psi3
            let req = ExportRequest(
                ribbonURL: meta.ribbon,
                irRibbonURL: meta.irRibbon,
                irNoiseURL: meta.irNoise,
                outDir: outDirURL,
                film: film,
                engine: engineKind,
                frames: crops,
                dmin: meta.dmin,
                formats: [.jpeg],
                useICE: false,
                rawURL: roll.rawURL,
                baseK: meta.baseK
            )
            let previewer = try RollEngine.previewer(env: env, req: req, meta: meta)

            var rollInputs: [AutoGrade.FrameInputV2] = []
            rollInputs.reserveCapacity(crops.count)
            var statsByIndex: [(index: Int, stats: AutoGrade.FrameStats)] = []
            statsByIndex.reserveCapacity(crops.count)

            let isGrey = (film == .bw)
            let isSlide = (film == .slide)
            for (idx, crop) in crops.enumerated() {
                let unadj = try previewer.frameImageU8(index: idx, size: "small", crop: crop, original: false, icePreview: false)
                let rpd = (!isGrey && !isSlide)
                    ? previewer.framePostPfdRpd(index: idx, size: "small", crop: crop, icePreview: false)
                    : nil
                let stats = AutoGrade.analyze(image: unadj)
                var sem: AutoGrade.SemanticFrameContext? = nil
                if useVision {
                    let hints = await VisionSemanticsAnalyzer.analyze(image: unadj)
                    sem = AutoGrade.SemanticFrameContext.from(visionHints: hints)
                }
                statsByIndex.append((idx, stats))
                rollInputs.append(AutoGrade.FrameInputV2(index: idx, stats: stats, image: unadj, semantic: sem, postPfdRpd: rpd))
            }

            var chosenIndices: [Int]
            if let persisted = manifest[roll.slug]?.filter({ $0 >= 0 && $0 < crops.count }), !persisted.isEmpty {
                chosenIndices = persisted
            } else {
                chosenIndices = Self.selectRepresentativeFrames(statsByIndex: statsByIndex)
                manifest[roll.slug] = chosenIndices
            }
            if roll.slug == "ektar_engadine",
               let extraRaw = ProcessInfo.processInfo.environment["PAKON_AB_EXTRA_EKTAR_FRAMES"],
               !extraRaw.isEmpty {
                let extras = extraRaw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                    .filter { $0 >= 0 && $0 < crops.count }
                for idx in extras where !chosenIndices.contains(idx) {
                    chosenIndices.append(idx)
                }
                chosenIndices.sort()
            }
            if roll.slug == "roll_000001",
               let extraRaw = ProcessInfo.processInfo.environment["PAKON_AB_EXTRA_000001_FRAMES"],
               !extraRaw.isEmpty {
                let extras = extraRaw.split(separator: ",").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                    .filter { $0 >= 0 && $0 < crops.count }
                for idx in extras where !chosenIndices.contains(idx) {
                    chosenIndices.append(idx)
                }
                chosenIndices.sort()
            }

            print("[realRollABExporter] \(roll.slug): \(crops.count) frames, selected=\(chosenIndices)")

            // Write unadjusted originals once per selected frame
            for idx in chosenIndices {
                let baseCrop = crops[idx]
                let origImg = try previewer.frameImageU8(index: idx, size: "small", crop: baseCrop, original: false, icePreview: false)
                let origFile = String(format: "%@_f%02d_orig.jpg", roll.slug, idx)
                let origBytes = try Output.jpegBytes(img: origImg, quality: 92, film: nil)
                try origBytes.write(to: outDirURL.appendingPathComponent(origFile), options: .atomic)
            }

            // Solve whole-roll session graph per flavor and render selected frames
            let filmPhysics = AutoGrade.FilmPhysicsInput(
                filmStockName: meta.dx?.name,
                nominalISO: meta.dx?.iso,
                dmin: meta.dmin.map(Float.init),
                isGrey: film == .bw,
                isSlide: film == .slide,
                isECN2: (meta.dx?.name?.localizedCaseInsensitiveContains("ecn") == true)
                    || (meta.dx?.name?.localizedCaseInsensitiveContains("vision3") == true),
                engineKind: engineKind
            )
            for flavor in flavors {
                let opts = AutoGrade.SolveOptions(
                    flavor: flavor,
                    isGrey: film == .bw,
                    isSlide: film == .slide,
                    useClosedLoop: true,
                    useSessionGraph: true,
                    useLabLookDNA: true,
                    filmPhysics: filmPhysics
                )
                let solved = AutoGrade.solveV2(frames: rollInputs, options: opts)

                if singleDiag {
                    for idx in chosenIndices {
                        let inp = rollInputs[idx]
                        let sc = AutoGrade.analyzeScene(inp.stats, semantic: inp.semantic, image: inp.image)
                        let cc = ColorConstancy.estimate(image: inp.image!, stats: inp.stats, semantic: inp.semantic)
                        let singleOut = AutoGrade.solveV2(frames: [inp], options: opts).results[idx]!
                        let fullOut = solved.results[idx]!
                        let sR = singleOut.result
                        let fR = fullOut.result
                        let sem = inp.semantic
                        print(String(format: "[DIAG %@ f%02d %@ %@] vision=%d faces=%d skin=%.3f subj=%.3f sky=%.3f backlit=%.2f lowKey=%.2f",
                                     roll.slug, idx, engineRaw, flavor.rawValue, useVision ? 1 : 0,
                                     sem?.faceCount ?? 0, sem?.skinFraction ?? 0, sem?.subjectFraction ?? 0, sem?.skyFraction ?? 0,
                                     sc.backlitWeight, sc.lowKeyWeight))
                        print(String(format: "  CC: logCast=(%+.4f,%+.4f,%+.4f) shCast=(%+.4f,%+.4f,%+.4f) shConf=%.2f wbConf=%.2f statsCast=(%+.4f,%+.4f,%+.4f) stConf=%.2f cct=%.0f",
                                     cc.logCastR, cc.logCastG, cc.logCastB,
                                     cc.shadowCast.x, cc.shadowCast.y, cc.shadowCast.z, cc.shadowConfidence, cc.confidence,
                                     inp.stats.castR, inp.stats.castG, inp.stats.castB, inp.stats.wbConfidence, cc.cctKelvin))
                        print(String(format: "  SINGLE: br=%+d con=%+d li=%+d dk=%+d wh=%+d bl=%+d sat=%+d RGB=(%+d,%+d,%+d) sh=(%+d,%+d,%+d) hi=(%+d,%+d,%+d)",
                                     sR.brightness, sR.contrast, sR.lights, sR.darks, sR.whites, sR.blacks, sR.saturation,
                                     sR.red, sR.green, sR.blue, sR.shadowRed, sR.shadowGreen, sR.shadowBlue,
                                     sR.highlightRed, sR.highlightGreen, sR.highlightBlue))
                        print(String(format: "  FULL  : br=%+d con=%+d li=%+d dk=%+d wh=%+d bl=%+d sat=%+d RGB=(%+d,%+d,%+d) sh=(%+d,%+d,%+d) hi=(%+d,%+d,%+d)",
                                     fR.brightness, fR.contrast, fR.lights, fR.darks, fR.whites, fR.blacks, fR.saturation,
                                     fR.red, fR.green, fR.blue, fR.shadowRed, fR.shadowGreen, fR.shadowBlue,
                                     fR.highlightRed, fR.highlightGreen, fR.highlightBlue))
                    }
                }

                for idx in chosenIndices {
                    guard let v2 = solved.results[idx] else { continue }
                    let r = v2.result
                    let adj = Adjust(
                        red: r.red,
                        green: r.green,
                        blue: r.blue,
                        brightness: r.brightness,
                        contrast: r.contrast,
                        saturation: r.saturation,
                        labLook: v2.labLook,
                        lights: r.lights,
                        darks: r.darks,
                        whites: r.whites,
                        blacks: r.blacks,
                        highlightRed: r.highlightRed,
                        highlightGreen: r.highlightGreen,
                        highlightBlue: r.highlightBlue,
                        shadowRed: r.shadowRed,
                        shadowGreen: r.shadowGreen,
                        shadowBlue: r.shadowBlue
                    )
                    let baseCrop = crops[idx]
                    let gradedCrop = FrameCrop(
                        r0: baseCrop.r0, c0: baseCrop.c0, r1: baseCrop.r1, c1: baseCrop.c1,
                        orient: baseCrop.orient, adj: adj
                    )
                    let rendered = try previewer.frameImageU8(index: idx, size: "small", crop: gradedCrop, original: false, icePreview: false)
                    let fileName = String(format: "%@_f%02d_%@.jpg", roll.slug, idx, flavor.rawValue)
                    let jpegData = try Output.jpegBytes(img: rendered, quality: 92, film: nil)
                    try jpegData.write(to: outDirURL.appendingPathComponent(fileName), options: .atomic)

                    let inputStats = statsByIndex[idx].stats
                    allMetrics.append(RealRollMetricRecord(
                        roll: roll.slug,
                        frameIndex: idx,
                        flavor: flavor.rawValue,
                        outputFile: fileName,
                        metrics: Self.computeRenderedMetrics(rendered),
                        sliders: SliderSnapshot(r),
                        labLook: v2.labLook.rawValue,
                        sessionID: solved.sessionAssignments[idx],
                        sceneKind: AutoGrade.understandScene(inputStats).kind.rawValue,
                        diagnosisSummary: v2.diagnosis.summary
                    ))
                }
            }
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        if !manifestLoaded && !manifest.isEmpty {
            let manifestData = try encoder.encode(manifest)
            try manifestData.write(to: manifestURL, options: .atomic)
        }

        let metricsData = try encoder.encode(allMetrics)
        try metricsData.write(to: outDirURL.appendingPathComponent("metrics.json"), options: .atomic)
        print("[realRollABExporter] Wrote \(allMetrics.count) metric records to \(outDirURL.path)/metrics.json")
    }
}
