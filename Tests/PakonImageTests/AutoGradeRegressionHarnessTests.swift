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
        var y05: Double
        var y10: Double
        var y25: Double
        var y50: Double
        var y75: Double
        var y95: Double
        var y98: Double
        var highlightClipPct: Double
        var shadowCrushPct: Double
        var oklabC85: Double
        var newlyCrushedPct: Double
        var newlyClippedPct: Double
        var width: Int
        var height: Int
    }

    private static func computeRenderedMetrics(_ img: ImageU8, pairedInput: ImageU8? = nil) -> RenderedMetrics {
        let count = img.rows * img.cols
        guard count > 0, img.channels >= 3 else {
            return RenderedMetrics(
                y02: 0, y05: 0, y10: 0, y25: 0, y50: 0, y75: 0, y95: 0, y98: 0,
                highlightClipPct: 0, shadowCrushPct: 0, oklabC85: 0,
                newlyCrushedPct: 0, newlyClippedPct: 0, width: img.cols, height: img.rows
            )
        }
        var lumas: [Double] = []
        lumas.reserveCapacity(count)
        var chromas: [Double] = []
        chromas.reserveCapacity(count / 4 + 1)
        var hiClip = 0
        var loCrush = 0
        var newlyCrushed = 0
        var newlyClipped = 0

        for i in 0..<count {
            let off = i * img.channels
            let r = img.data[off]
            let g = img.data[off + 1]
            let b = img.data[off + 2]
            let maxC = max(r, max(g, b))
            if maxC >= 253 { hiClip += 1 }
            if maxC <= 2 { loCrush += 1 }
            if let pairedInput, pairedInput.rows == img.rows, pairedInput.cols == img.cols,
               pairedInput.channels >= 3 {
                let inOff = i * pairedInput.channels
                let inMax = max(pairedInput.data[inOff], max(pairedInput.data[inOff + 1], pairedInput.data[inOff + 2]))
                if inMax > 2 && maxC <= 2 { newlyCrushed += 1 }
                if inMax < 253 && maxC >= 253 { newlyClipped += 1 }
            }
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
            y05: pct(lumas, 0.05),
            y10: pct(lumas, 0.10),
            y25: pct(lumas, 0.25),
            y50: pct(lumas, 0.50),
            y75: pct(lumas, 0.75),
            y95: pct(lumas, 0.95),
            y98: pct(lumas, 0.98),
            highlightClipPct: Double(hiClip) * inv,
            shadowCrushPct: Double(loCrush) * inv,
            oklabC85: pct(chromas, 0.85),
            newlyCrushedPct: Double(newlyCrushed) * inv,
            newlyClippedPct: Double(newlyClipped) * inv,
            width: img.cols,
            height: img.rows
        )
    }

    private static func hasExactDensity(_ input: AutoGrade.FrameInputV2) -> Bool {
        guard let image = input.image, let rpd = input.postPfdRpd else { return false }
        let samples = ClosedLoopSolver.samplePixels(from: image, postPfdRpd: rpd, maxSamples: 64)
        return !samples.isEmpty && samples.allSatisfy(\.hasExactRpd)
    }

    private static func cropMetricsROI(_ image: ImageU8, roi: AutoGrade.ActiveROI) -> ImageU8 {
        let x0 = max(0, min(image.cols, roi.x0)), x1 = max(x0 + 1, min(image.cols, roi.x1))
        let y0 = max(0, min(image.rows, roi.y0)), y1 = max(y0 + 1, min(image.rows, roi.y1))
        let width = x1 - x0, height = y1 - y0
        var cropped = ImageU8(rows: height, cols: width, channels: image.channels)
        for y in 0..<height {
            let src = ((y0 + y) * image.cols + x0) * image.channels
            let dst = y * width * image.channels
            let n = width * image.channels
            cropped.data.replaceSubrange(dst..<(dst + n), with: image.data[src..<(src + n)])
        }
        return cropped
    }

    @Test func renderedMetricsCountOnlyNewlyLostPixels() {
        let input = ImageU8(rows: 1, cols: 4, data: [10, 10, 10, 0, 0, 0, 252, 252, 252, 255, 255, 255])
        let output = ImageU8(rows: 1, cols: 4, data: [0, 0, 0, 0, 0, 0, 253, 100, 100, 255, 255, 255])
        let m = Self.computeRenderedMetrics(output, pairedInput: input)
        #expect(abs(m.newlyCrushedPct - 25) < 0.001) // one newly black of four pixels
        #expect(abs(m.shadowCrushPct - 50) < 0.001) // includes the input that was already black
        #expect(abs(m.newlyClippedPct - 25) < 0.001) // one newly clipped channel/pixel
        #expect(abs(m.highlightClipPct - 50) < 0.001)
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
        #expect(r.saturation >= Adjust.saturationRange.lowerBound && r.saturation <= Adjust.saturationRange.upperBound, "Saturation \(r.saturation) outside [-10, 10]")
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
            options: AutoGrade.SolveOptions(useClosedLoop: true, useSessionGraph: true)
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
            options: AutoGrade.SolveOptions(useClosedLoop: true, useSessionGraph: false)
        )
        let out2 = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: s2, image: img2)],
            options: AutoGrade.SolveOptions(useClosedLoop: true, useSessionGraph: false)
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
            options: AutoGrade.SolveOptions(useClosedLoop: true, useSessionGraph: false)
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
            options: AutoGrade.SolveOptions(useClosedLoop: true, useSessionGraph: false)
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
            options: AutoGrade.SolveOptions(useClosedLoop: true, useSessionGraph: true)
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
        var shadowToe: ShadowToe?

        init(_ r: AutoGrade.Result) {
            self.red = r.red; self.green = r.green; self.blue = r.blue
            self.brightness = r.brightness; self.contrast = r.contrast
            self.saturation = r.saturation
            self.lights = r.lights; self.darks = r.darks
            self.whites = r.whites; self.blacks = r.blacks
            self.highlightRed = r.highlightRed; self.highlightGreen = r.highlightGreen; self.highlightBlue = r.highlightBlue
            self.shadowRed = r.shadowRed; self.shadowGreen = r.shadowGreen; self.shadowBlue = r.shadowBlue
            self.shadowToe = r.shadowToe
        }
    }

    private struct RealRollMetricRecord: Codable {
        var roll: String
        var frameIndex: Int
        var outputFile: String
        var metrics: RenderedMetrics
        var inputMetrics: RenderedMetrics
        var renderWidth: Int
        var renderHeight: Int
        var renderSize: String
        var activeROI: [Int]
        var exactDensityAvailable: Bool
        var holdout: Bool
        var solveSecondsPerFrame: Double
        var renderSeconds: Double
        var sliders: SliderSnapshot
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

    @Test func printTargetsRemainOrderedAndRespectSceneKey() {
        let profile = AutoGrade.defaultProfile
        for median in stride(from: 0.0, through: 255.0, by: 5.0) {
            let stats = AutoGrade.FrameStats(
                y02: max(0, median - 115), y25: max(0, median - 75), y50: median, y75: min(255, median + 50),
                y95: min(255, median + 95), y98: min(255, median + 110),
                brightNeutralFrac: median > 170 ? 0.55 : 0, darkFrac: median < 65 ? 0.55 : 0
            )
            let tone = AutoGrade.PrintTone(stats: stats, scene: AutoGrade.understandScene(stats), profile: profile)
            let levels = [tone.black, tone.shadow, tone.mid, tone.high, tone.white]
            #expect(levels == levels.sorted())
            if median < 10 { #expect(tone.mid < AutoGrade.PrintTone.lightness(25)) }
            if median > 200 { #expect(tone.mid > AutoGrade.PrintTone.lightness(165)) }
        }
    }

    @Test func pakonPreservesSeparationOnScannerRamp() throws {
        let table = try ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)
        var image = ImageU8(rows: 64, cols: 128, channels: 3)
        var density = ImageF32(rows: 64, cols: 128, channels: 3)
        for y in 0..<64 {
            for x in 0..<128 {
                let d = Float(800 + ((x + y * 17) % 128) * 11)
                let rgb = table.lookup(d / 4095, d / 4095, d / 4095)
                for c in 0..<3 {
                    density[y, x, c] = d
                    image[y, x, c] = Self.clampU8(Double([rgb.0, rgb.1, rgb.2][c]) * 255)
                }
            }
        }
        let frame = AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: image),
                                            image: image, postPfdRpd: density)
        let output = AutoGrade.solveV2(frames: [frame], options: .init(scope: .toneOnly))
        let r = try #require(output.results[0]?.result)
        let adj = Adjust(brightness: r.brightness, contrast: r.contrast, lights: r.lights,
                         darks: r.darks, whites: r.whites, blacks: r.blacks)
        let samples = ClosedLoopSolver.samplePixels(from: image, postPfdRpd: density, maxSamples: 1024)
        let input = samples.map { $0.oklab.L }.sorted()
        let graded = samples.map { ClosedLoopSolver.predictOklab($0, adjust: adj).L }.sorted()
        #expect(samples.count > 100)
        #expect(samples.allSatisfy { $0.hasExactRpd })
        for (a, b) in [(2, 5), (5, 10), (25, 75)] {
            let i = samples.count * a / 100
            let j = samples.count * b / 100
            #expect(graded[j] - graded[i] >= 0.80 * (input[j] - input[i]),
                    "Pakon must retain 80% scanner-RPD separation for p\(a)–p\(b): rendered \(graded[j] - graded[i]) vs required \(0.80 * (input[j] - input[i]))")
        }
    }

    @Test func printToneCurveIsMonotoneAndSmoothAcrossEdgeCases() {
        let cases: [(String, AutoGrade.FrameStats)] = [
            ("standard", AutoGrade.FrameStats(
                y02: 12, y05: 18, y10: 26, y25: 50, y50: 128, y75: 180, y95: 225, y98: 238
            )),
            ("lowKey", AutoGrade.FrameStats(
                y02: 4, y05: 8, y10: 14, y25: 26, y50: 54, y75: 110, y95: 195, y98: 220,
                darkFrac: 0.58
            )),
            ("highKey", AutoGrade.FrameStats(
                y02: 88, y05: 110, y10: 132, y25: 164, y50: 204, y75: 228, y95: 244, y98: 250,
                brightNeutralFrac: 0.62
            )),
            ("backlit", AutoGrade.FrameStats(
                y02: 4, y05: 6, y10: 10, y25: 20, y50: 84, y75: 188, y95: 238, y98: 248,
                darkFrac: 0.36, upperHalfMeanY: 185, lowerHalfMeanY: 64
            )),
            ("fogged", AutoGrade.FrameStats(
                y02: 46, y05: 52, y10: 60, y25: 82, y50: 136, y75: 166, y95: 194, y98: 208
            )),
            ("flatBlack", AutoGrade.FrameStats(
                y02: 0, y05: 0, y10: 0, y25: 0, y50: 0, y75: 0, y95: 0, y98: 0,
                darkFrac: 1.0
            )),
            ("flatWhite", AutoGrade.FrameStats(
                y02: 255, y05: 255, y10: 255, y25: 255, y50: 255, y75: 255, y95: 255, y98: 255,
                brightNeutralFrac: 1.0
            )),
            ("duplicatePercentiles", AutoGrade.FrameStats(
                y02: 128, y05: 128, y10: 128, y25: 128, y50: 128, y75: 128, y95: 128, y98: 128
            )),
            ("outOfOrderRaw", AutoGrade.FrameStats(
                y02: 20, y05: 18, y10: 30, y25: 25, y50: 128, y75: 240, y95: 220, y98: 235
            )),
        ]

        let profile = AutoGrade.defaultProfile
        for (name, stats) in cases {
            let scene = AutoGrade.understandScene(stats)
            let tone = AutoGrade.PrintTone(stats: stats, scene: scene, profile: profile)
            let curve = tone.curve

            #expect(curve.evaluate(0.0) == 0.0, "\(name) must pin 0 -> 0")
            #expect(curve.evaluate(1.0) == 1.0, "\(name) must pin 1 -> 1")

            let targets = [tone.black, tone.shadow, tone.mid, tone.high, tone.white]
            #expect(targets.allSatisfy { $0.isFinite }, "\(name) produced non-finite target")
            #expect(targets == targets.sorted(), "\(name) targets out of order: \(targets)")
            #expect(tone.toeSeparationScale >= 0.90 && tone.toeSeparationScale <= 1.15)
            #expect(tone.shadowSeparationScale >= 0.90 && tone.shadowSeparationScale <= 1.15)

            var prev = -1.0
            for step in 0...255 {
                let x = Double(step) / 255.0
                let y = curve.evaluate(x)
                #expect(y.isFinite && y >= 0.0 && y <= 1.0,
                        "\(name) out-of-range y=\(y) at step \(step)")
                #expect(y >= prev - 1e-12,
                        "\(name) non-monotonic at step \(step): \(y) < \(prev)")
                prev = y
            }
        }

        // Direct PCHIP edge cases: flat plateau, duplicate/close xs, non-monotonic ys, NaN/Inf.
        let edgeCurve = AutoGrade.PrintToneCurve(knots: [
            (0.0, 0.0),
            (Double.nan, 0.2),
            (Double.infinity, 0.4),
            (0.00005, 0.5),
            (0.30, 0.40),
            (0.30005, 0.35),
            (0.55, 0.40),
            (0.75, 0.40),
            (0.99995, 0.1),
            (1.0, 1.0),
        ])
        #expect(edgeCurve.evaluate(0.0) == 0.0)
        #expect(edgeCurve.evaluate(1.0) == 1.0)
        var prev = -1.0
        for step in 0...255 {
            let y = edgeCurve.evaluate(Double(step) / 255.0)
            #expect(y.isFinite && y >= 0.0 && y <= 1.0)
            #expect(y >= prev - 1e-12)
            prev = y
        }
        // Flat region between 0.55 and 0.75 must have zero overshoot.
        for step in 141...191 {
            let y = edgeCurve.evaluate(Double(step) / 255.0)
            #expect(abs(y - 0.40) < 1e-9, "Flat plateau overshot at step \(step): y=\(y)")
        }
    }

    @Test func printProfileSingleControlPerturbationsHaveExpectedDirection() {
        let rampStats = AutoGrade.FrameStats(
            y02: 14, y05: 20, y10: 28, y25: 50, y50: 128, y75: 180, y95: 224, y98: 238
        )
        let scene = AutoGrade.understandScene(rampStats)
        let baseProfile = AutoGrade.defaultProfile

        let belowFourStats = AutoGrade.FrameStats(
            y02: 2, y05: 3, y10: 5, y25: 18, y50: 72, y75: 145, y95: 224, y98: 238
        )
        let belowFourTone = AutoGrade.PrintTone(
            stats: belowFourStats,
            scene: AutoGrade.understandScene(belowFourStats),
            print: baseProfile
        )
        #expect(belowFourTone.curve.evaluateCode(2) <= 2 + 1e-6,
                "Pakon's p02 anchor must stay at or below the measured input when p02 is below four")

        let compressedShoulderStats = AutoGrade.FrameStats(
            y02: 18, y05: 24, y10: 34, y25: 58, y50: 126, y75: 220, y95: 226, y98: 238
        )
        let compressedShoulderTone = AutoGrade.PrintTone(
            stats: compressedShoulderStats,
            scene: AutoGrade.understandScene(compressedShoulderStats),
            print: baseProfile
        )
        #expect(compressedShoulderTone.upperMid == nil,
                "Do not add an upper-mid target when p75 sits within eight codes of the p95 shoulder")

        func makePrint(
            blackPoint: Double? = nil,
            shadowOpenness: Double? = nil,
            midtoneBrightness: Double? = nil,
            midtoneContrast: Int32? = nil,
            highlightRolloff: Double? = nil,
            whitePoint: Double? = nil
        ) -> AutoGrade.PrintTone {
            let p = AutoGrade.PrintProfile(
                blackPoint: blackPoint ?? baseProfile.blackPoint,
                shadowOpenness: shadowOpenness ?? baseProfile.shadowOpenness,
                midtoneBrightness: midtoneBrightness ?? baseProfile.midtoneBrightness,
                midtoneContrast: midtoneContrast ?? baseProfile.midtoneContrast,
                highlightRolloff: highlightRolloff ?? baseProfile.highlightRolloff,
                whitePoint: whitePoint ?? baseProfile.whitePoint,
                warmth: baseProfile.warmth, chroma: baseProfile.chroma, skinWarmth: baseProfile.skinWarmth
            )
            return AutoGrade.PrintTone(stats: rampStats, scene: scene, print: p)
        }

        // 1. shadowOpenness opens the toe with fixed shadow and black anchors.
        let openLo = makePrint(shadowOpenness: 2.0)
        let openHi = makePrint(shadowOpenness: 14.0)
        let toeGapLo = openLo.curve.evaluateCode(rampStats.y05) - openLo.curve.evaluateCode(rampStats.y02)
        let toeGapHi = openHi.curve.evaluateCode(rampStats.y05) - openHi.curve.evaluateCode(rampStats.y02)
        #expect(toeGapHi > toeGapLo, "Higher shadowOpenness must open p05-p02 gap (\(toeGapHi) vs \(toeGapLo))")
        #expect(abs(openHi.shadow - openLo.shadow) < 1e-6, "shadowOpenness must preserve p25")
        #expect(abs(openHi.black - openLo.black) < 1e-6, "shadowOpenness must not raise black floor")

        // Flat silhouette receives zero toe lift.
        let flatSilhouette = AutoGrade.FrameStats(
            y02: 4, y05: 4, y10: 4, y25: 4, y50: 40, y75: 120, y95: 200, y98: 220, darkFrac: 0.45
        )
        let flatLo = AutoGrade.PrintTone(
            stats: flatSilhouette,
            scene: AutoGrade.understandScene(flatSilhouette),
            print: AutoGrade.PrintProfile(
                blackPoint: baseProfile.blackPoint, shadowOpenness: 0.0,
                midtoneBrightness: baseProfile.midtoneBrightness, midtoneContrast: baseProfile.midtoneContrast,
                highlightRolloff: baseProfile.highlightRolloff, whitePoint: baseProfile.whitePoint,
                warmth: baseProfile.warmth, chroma: baseProfile.chroma, skinWarmth: baseProfile.skinWarmth
            )
        )
        let flatHi = AutoGrade.PrintTone(
            stats: flatSilhouette,
            scene: AutoGrade.understandScene(flatSilhouette),
            print: AutoGrade.PrintProfile(
                blackPoint: baseProfile.blackPoint, shadowOpenness: 16.0,
                midtoneBrightness: baseProfile.midtoneBrightness, midtoneContrast: baseProfile.midtoneContrast,
                highlightRolloff: baseProfile.highlightRolloff, whitePoint: baseProfile.whitePoint,
                warmth: baseProfile.warmth, chroma: baseProfile.chroma, skinWarmth: baseProfile.skinWarmth
            )
        )
        #expect(abs(flatHi.curve.evaluateCode(4.0) - flatLo.curve.evaluateCode(4.0)) < 1e-9)
        #expect(flatHi.toeSeparationScale == 0.90)

        // 2. midtoneContrast raises central slope around mid without moving black, high, or white.
        let conLo = makePrint(midtoneContrast: -20)
        let conHi = makePrint(midtoneContrast: 30)
        let spanLo = conLo.curve.evaluateCode(rampStats.y75) - conLo.curve.evaluateCode(rampStats.y25)
        let spanHi = conHi.curve.evaluateCode(rampStats.y75) - conHi.curve.evaluateCode(rampStats.y25)
        #expect(spanHi > spanLo, "Higher midtoneContrast must steepen central slope (\(spanHi) vs \(spanLo))")
        #expect(abs(conHi.black - conLo.black) < 1e-6, "midtoneContrast must not move black point")
        #expect(abs(conHi.high - conLo.high) < 1e-6, "midtoneContrast must not move p95 shoulder")
        #expect(abs(conHi.white - conLo.white) < 1e-6, "midtoneContrast must not move p98 white point")

        // 3. highlightRolloff lowers p95 shoulder while holding p98 white point.
        let rollLo = makePrint(highlightRolloff: 5.0)
        let rollHi = makePrint(highlightRolloff: 18.0)
        #expect(rollHi.high < rollLo.high, "Larger highlightRolloff must lower p95 shoulder")
        #expect(abs(rollHi.white - rollLo.white) < 1e-6, "highlightRolloff must hold p98 white point")

        // 4. blackPoint raises black floor.
        let blkLo = makePrint(blackPoint: 6.0)
        let blkHi = makePrint(blackPoint: 16.0)
        #expect(blkHi.black > blkLo.black)

        // 5. midtoneBrightness raises mid anchor.
        let midLo = makePrint(midtoneBrightness: 126.0)
        let midHi = makePrint(midtoneBrightness: 150.0)
        #expect(midHi.mid > midLo.mid)

        // 6. whitePoint raises white anchor.
        let whtLo = makePrint(whitePoint: 224.0)
        let whtHi = makePrint(whitePoint: 244.0)
        #expect(whtHi.white > whtLo.white)
    }

    @Test func orderedNeutralRpdProbesRemainMonotonicUnderFinalAutoGrade() throws {
        let table = try ResourceTableCache.shared.table(named: "rpd.srgb52.u8", n: 52)
        var image = ImageU8(rows: 64, cols: 128, channels: 3)
        var density = ImageF32(rows: 64, cols: 128, channels: 3)
        for y in 0..<64 {
            for x in 0..<128 {
                let d = Float(760 + ((x + y * 13) % 128) * 12)
                let rgb = table.lookup(d / 4095, d / 4095, d / 4095)
                for c in 0..<3 {
                    density[y, x, c] = d
                    image[y, x, c] = Self.clampU8(Double([rgb.0, rgb.1, rgb.2][c]) * 255)
                }
            }
        }
        let frame = AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: image),
                                            image: image, postPfdRpd: density)
        let output = AutoGrade.solveV2(frames: [frame], options: .init(scope: .toneOnly))
        let r = try #require(output.results[0]?.result)
        let adj = Adjust(brightness: r.brightness, contrast: r.contrast, lights: r.lights,
                         darks: r.darks, whites: r.whites, blacks: r.blacks)

        // Evaluate ordered increasing neutral RPD probes WITHOUT sorting outputs first.
        let probes: [Float] = stride(from: Float(760), through: Float(2280), by: Float(16)).map { $0 }
        let inputL = probes.map { d -> Float in
            let rgb = table.lookup(d / 4095, d / 4095, d / 4095)
            return Oklab.srgbToOklab(SIMD3<Float>(rgb.0, rgb.1, rgb.2)).L
        }
        let outputL = probes.map { d -> Float in
            let rgb = table.lookup(d / 4095, d / 4095, d / 4095)
            let px = ClosedLoopSolver.SamplePixel(rpd: (d, d, d), srgb: SIMD3<Float>(rgb.0, rgb.1, rgb.2))
            return ClosedLoopSolver.predictOklab(px, adjust: adj).L
        }
        #expect(outputL.allSatisfy { $0.isFinite })
        for i in 1..<outputL.count {
            let diff = outputL[i] - outputL[i - 1]
            #expect(diff >= -1e-4, "Ordered RPD probe reversal at index \(i) (d=\(probes[i])): \(outputL[i]) < \(outputL[i - 1])")
            if inputL[i] - inputL[i - 1] > 0.004 {
                #expect(diff > 0.0, "Non-zero input interval collapsed at d=\(probes[i])")
            }
        }

        // Edge case: flat black patch stays finite and grounded.
        let flatBlack = ImageU8(rows: 32, cols: 32, channels: 3, data: [UInt8](repeating: 3, count: 32 * 32 * 3))
        let fbOut = AutoGrade.solveV2(images: [(0, flatBlack, nil)], options: .init()).results[0]!.result
        Self.assertSlidersWithinSafetyClamps(fbOut)

        // Edge case: saturated blue shadow does not get neutralized or falsely lifted.
        var satBlue = ImageU8(rows: 32, cols: 64, channels: 3)
        for y in 0..<32 {
            for x in 0..<64 {
                if x < 24 {
                    satBlue[y, x, 0] = 6; satBlue[y, x, 1] = 8; satBlue[y, x, 2] = 55
                } else {
                    let v = Self.clampU8(40.0 + Double(x - 24) * 5.0)
                    satBlue[y, x, 0] = v; satBlue[y, x, 1] = v; satBlue[y, x, 2] = v
                }
            }
        }
        let sbRes = AutoGrade.solveV2(images: [(0, satBlue, nil)], options: .init(scope: .toneOnly)).results[0]!.result
        Self.assertSlidersWithinSafetyClamps(sbRes)
        #expect(sbRes.blacks <= 0)

        // Edge case: clipped sky stays finite and bounded.
        var clippedSky = ImageU8(rows: 32, cols: 64, channels: 3)
        for y in 0..<32 {
            for x in 0..<64 {
                if y < 18 {
                    clippedSky[y, x, 0] = 255; clippedSky[y, x, 1] = 255; clippedSky[y, x, 2] = 255
                } else {
                    let v = Self.clampU8(30.0 + Double(x) * 2.5)
                    clippedSky[y, x, 0] = v; clippedSky[y, x, 1] = v; clippedSky[y, x, 2] = v
                }
            }
        }
        let csRes = AutoGrade.solveV2(images: [(0, clippedSky, nil)], options: .init()).results[0]!.result
        Self.assertSlidersWithinSafetyClamps(csRes)

        // Edge case: face mask stays finite and enables skin protection.
        var faceImg = ImageU8(rows: 32, cols: 32, channels: 3)
        var skinMask = [Float](repeating: 0, count: 16 * 16)
        for y in 0..<32 {
            for x in 0..<32 {
                if x >= 8 && x < 24 && y >= 8 && y < 24 {
                    faceImg[y, x, 0] = 198; faceImg[y, x, 1] = 148; faceImg[y, x, 2] = 118
                } else {
                    let v = UInt8(60 + (x + y) * 2)
                    faceImg[y, x, 0] = v; faceImg[y, x, 1] = v; faceImg[y, x, 2] = v
                }
            }
        }
        for my in 4..<12 { for mx in 4..<12 { skinMask[my * 16 + mx] = 1.0 } }
        let faceSem = AutoGrade.SemanticFrameContext(
            hasFaces: true, faceCount: 1, skinFraction: 0.25,
            skinMask: skinMask, maskWidth: 16, maskHeight: 16
        )
        let faceOut = AutoGrade.solveV2(images: [(0, faceImg, faceSem)], options: .init()).results[0]!
        Self.assertSlidersWithinSafetyClamps(faceOut.result)
        #expect(faceOut.diagnosis.skinProtected)

        // Edge case: missing density fallback works cleanly and reports !hasExactRpd.
        let noDensitySamples = ClosedLoopSolver.samplePixels(from: image, postPfdRpd: nil, maxSamples: 64)
        #expect(!noDensitySamples.isEmpty && noDensitySamples.allSatisfy { !$0.hasExactRpd })
        let noDensityOut = AutoGrade.solveV2(
            frames: [AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: image), image: image, postPfdRpd: nil)],
            options: .init()
        ).results[0]!.result
        Self.assertSlidersWithinSafetyClamps(noDensityOut)

        // Edge case: empty samples produce finite outputs.
        let emptyEval = ClosedLoopSolver.evaluate(samples: [], adjust: Adjust(), target: .init())
        #expect(emptyEval.total.isFinite && emptyEval.residualDeltaE.isFinite)
        let emptySol = ClosedLoopSolver.solve(samples: [], target: .init())
        #expect(emptySol.initialLoss.isFinite && emptySol.finalLoss.isFinite)
        Self.assertSlidersWithinSafetyClamps(emptySol.result)

        // Edge case: extreme TasteBias keeps target ordering valid and sliders within hard clamps.
        let extremeBias = AutoGrade.TasteBias(
            brightnessOffset: -400, contrastOffset: 100,
            lightsOffset: -400, darksOffset: 400,
            whitesOffset: -400, blacksOffset: 400
        )
        let biasedOut = AutoGrade.solveV2(
            frames: [frame],
            options: .init(tasteBias: extremeBias)
        ).results[0]!.result
        Self.assertSlidersWithinSafetyClamps(biasedOut)
    }

    @Test func realRollABExporter() async throws {
        guard let outDirPath = ProcessInfo.processInfo.environment["PAKON_REAL_ROLL_AB_DIR"],
              !outDirPath.isEmpty else {
            return
        }

        let useVision = ProcessInfo.processInfo.environment["PAKON_AB_VISION"] == "1"
        let requestedRenderSize = ProcessInfo.processInfo.environment["PAKON_AB_RENDER_SIZE"]?.lowercased() ?? "small"
        let renderSize = requestedRenderSize == "full" ? "full" : "small"
        let singleDiag = ProcessInfo.processInfo.environment["PAKON_AB_SINGLE_DIAG"] == "1"
        let shadowOpenness = ProcessInfo.processInfo.environment["PAKON_AB_SHADOW_OPENNESS"].flatMap(Double.init)
        let solveRepeats = min(20, max(1, ProcessInfo.processInfo.environment["PAKON_AB_SOLVE_REPEATS"].flatMap(Int.init) ?? 1))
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
        let holdoutURL = outDirURL.deletingLastPathComponent().appendingPathComponent("holdout_frames.json")
        var manifest: [String: [Int]] = [:]
        var manifestLoaded = false
        if let data = try? Data(contentsOf: manifestURL),
           let decoded = try? JSONDecoder().decode([String: [Int]].self, from: data) {
            manifest = decoded
            manifestLoaded = true
        }
        let holdoutManifest: [String: [Int]] = (try? Data(contentsOf: holdoutURL))
            .flatMap { try? JSONDecoder().decode([String: [Int]].self, from: $0) } ?? [:]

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
            let rawPersisted = manifest[roll.slug] ?? []
            let invalidIndices = rawPersisted.filter { $0 < 0 || $0 >= crops.count }
            if !invalidIndices.isEmpty {
                print("[realRollABExporter] Invalid manifest indices for \(roll.slug): \(invalidIndices); valid range is 0..<\(crops.count)")
            }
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
            var originalImages: [Int: ImageU8] = [:]
            originalImages.reserveCapacity(chosenIndices.count)
            for idx in chosenIndices {
                let baseCrop = crops[idx]
                let origImg = try previewer.frameImageU8(index: idx, size: renderSize, crop: baseCrop, original: false, icePreview: false)
                originalImages[idx] = origImg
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
            let opts = AutoGrade.SolveOptions(
                isGrey: film == .bw,
                isSlide: film == .slide,
                useClosedLoop: true,
                useSessionGraph: true,
                filmPhysics: filmPhysics
            )
            let start = ContinuousClock.now
            let solved = AutoGrade.solveV2(
                frames: rollInputs, options: opts, shadowOpennessOverride: shadowOpenness
            )
            let solveDuration = start.duration(to: .now)
            let solveSeconds = Double(solveDuration.components.seconds) + Double(solveDuration.components.attoseconds) / 1e18
            let perFrameSolveSeconds = solveSeconds / Double(max(1, rollInputs.count))
            print("[realRollABExporter] \(roll.slug) solve took \(solveDuration) (\(perFrameSolveSeconds)s/frame over \(rollInputs.count) frames)")
            if solveRepeats > 1 {
                for _ in 1..<solveRepeats {
                    let clock = ContinuousClock.now
                    let repeated = AutoGrade.solveV2(
                        frames: rollInputs, options: opts, shadowOpennessOverride: shadowOpenness
                    )
                    let elapsed = clock.duration(to: .now)
                    #expect(repeated.results.mapValues(\.result) == solved.results.mapValues(\.result))
                    print("[realRollABExporter] \(roll.slug) repeated solve took \(elapsed)")
                }
            }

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
                    print(String(format: "[DIAG %@ f%02d %@] vision=%d faces=%d skin=%.3f subj=%.3f sky=%.3f backlit=%.2f lowKey=%.2f",
                                 roll.slug, idx, engineRaw, useVision ? 1 : 0,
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
                    clahe: 0,
                    saturation: r.saturation,
                    lights: r.lights,
                    darks: r.darks,
                    whites: r.whites,
                    blacks: r.blacks,
                    highlightRed: r.highlightRed,
                    highlightGreen: r.highlightGreen,
                    highlightBlue: r.highlightBlue,
                    shadowRed: r.shadowRed,
                    shadowGreen: r.shadowGreen,
                    shadowBlue: r.shadowBlue,
                    shadowToe: r.shadowToe
                )
                let baseCrop = crops[idx]
                let gradedCrop = FrameCrop(
                    r0: baseCrop.r0, c0: baseCrop.c0, r1: baseCrop.r1, c1: baseCrop.c1,
                    orient: baseCrop.orient, adj: adj
                )
                let renderStart = ContinuousClock.now
                let rendered = try previewer.frameImageU8(index: idx, size: renderSize, crop: gradedCrop, original: false, icePreview: false)
                let renderDuration = renderStart.duration(to: .now)
                let renderSeconds = Double(renderDuration.components.seconds) + Double(renderDuration.components.attoseconds) / 1e18
                guard let original = originalImages[idx],
                      rendered.rows == original.rows, rendered.cols == original.cols,
                      rendered.channels >= 3, original.channels >= 3 else {
                    throw NSError(domain: "realRollABExporter", code: 2,
                                  userInfo: [NSLocalizedDescriptionKey: "Unadjusted and graded ROI shapes differ for \(roll.slug) frame \(idx)"])
                }
                let roi = AutoGrade.detectActiveROI(image: original)
                let inputROI = Self.cropMetricsROI(original, roi: roi)
                let outputROI = Self.cropMetricsROI(rendered, roi: roi)
                let fileName = String(format: "%@_f%02d_auto.jpg", roll.slug, idx)
                let jpegData = try Output.jpegBytes(img: rendered, quality: 92, film: nil)
                try jpegData.write(to: outDirURL.appendingPathComponent(fileName), options: .atomic)

                let inputStats = statsByIndex[idx].stats
                allMetrics.append(RealRollMetricRecord(
                    roll: roll.slug,
                    frameIndex: idx,
                    outputFile: fileName,
                    metrics: Self.computeRenderedMetrics(outputROI, pairedInput: inputROI),
                    inputMetrics: Self.computeRenderedMetrics(inputROI),
                    renderWidth: rendered.cols,
                    renderHeight: rendered.rows,
                    renderSize: renderSize,
                    activeROI: [roi.x0, roi.y0, roi.x1, roi.y1],
                    exactDensityAvailable: Self.hasExactDensity(rollInputs[idx]),
                    holdout: holdoutManifest[roll.slug]?.contains(idx) ?? false,
                    solveSecondsPerFrame: perFrameSolveSeconds,
                    renderSeconds: renderSeconds,
                    sliders: SliderSnapshot(r),
                    sessionID: solved.sessionAssignments[idx],
                    sceneKind: AutoGrade.understandScene(inputStats).kind.rawValue,
                    diagnosisSummary: v2.diagnosis.summary
                ))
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
