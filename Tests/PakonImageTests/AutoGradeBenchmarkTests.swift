import Foundation
import Testing
@testable import PakonImage
import PakonImageVision
@testable import PakonImageAutoGrade
@testable import PakonImageCore
@testable import PakonProto

@Suite("AutoGradeBenchmarkTests")
struct AutoGradeBenchmarkTests {
    private struct SyntheticFrame {
        var image: ImageU8
        var neutralMask: [Bool]
        var targetMid: Double
    }

    private struct ScenarioMetrics {
        var name: String
        var preCastResidual: Double
        var postCastResidual: Double
        var lumaMidError: Double
        var highlightClipPct: Double
        var shadowCrushPct: Double
        var interFrameCastStd: Double
        var interFrameMidStd: Double
    }

    private static func clampU8(_ v: Double) -> UInt8 {
        UInt8(min(255, max(0, Int(v.rounded()))))
    }

    /// Lightweight log-domain forward simulator approximating Pakon's Adjust pipeline.
    private static func simulateAdjust(_ img: ImageU8, grade: AutoGrade.Result) -> ImageU8 {
        let count = img.rows * img.cols
        var out = ImageU8(rows: img.rows, cols: img.cols, channels: 3)
        let slope = 1.0 + 0.65 * (Double(grade.contrast) / 2000.0)
        // AutoGrade maps log10 cast -> slider via ~1100.0; brightness via ~2.2 * 475 ~= 1045.
        let rScale = pow(10.0, Double(grade.red) / 1100.0)
        let gScale = pow(10.0, Double(grade.green) / 1100.0)
        let bScale = pow(10.0, Double(grade.blue) / 1100.0)
        let brShift = pow(10.0, Double(grade.brightness) / 1045.0)
        let lightsGain = Double(grade.lights) * 0.14
        let darksGain = Double(grade.darks) * 0.14
        let whitesGain = Double(grade.whites) * 0.12
        let blacksGain = Double(grade.blacks) * 0.08
        let hiR = Double(grade.highlightRed) * 0.08
        let hiG = Double(grade.highlightGreen) * 0.08
        let hiB = Double(grade.highlightBlue) * 0.08
        let shR = Double(grade.shadowRed) * 0.08
        let shG = Double(grade.shadowGreen) * 0.08
        let shB = Double(grade.shadowBlue) * 0.08

        for i in 0..<count {
            let off = i * 3
            var r = Double(img.data[off])
            var g = Double(img.data[off + 1])
            var b = Double(img.data[off + 2])

            // Contrast around midtone pivot
            r = 124.0 + (r - 124.0) * slope
            g = 124.0 + (g - 124.0) * slope
            b = 124.0 + (b - 124.0) * slope

            // Global WB + Density (multiplicative in linear-ish proxy space)
            r *= rScale * brShift
            g *= gScale * brShift
            b *= bScale * brShift

            // Smooth zone ramps & endpoint anchors
            let yNorm = min(max((0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0, 0.0), 1.0)
            let wLights = yNorm * yNorm
            let wDarks = (1.0 - yNorm) * (1.0 - yNorm)
            let wWhites = wLights * yNorm
            let wBlacks = wDarks * (1.0 - yNorm)

            let zoneShift = lightsGain * wLights + darksGain * wDarks + whitesGain * wWhites + blacksGain * wBlacks
            r += zoneShift + hiR * wLights + shR * wDarks
            g += zoneShift + hiG * wLights + shG * wDarks
            b += zoneShift + hiB * wLights + shB * wDarks

            out.data[off] = clampU8(r)
            out.data[off + 1] = clampU8(g)
            out.data[off + 2] = clampU8(b)
        }
        return out
    }

    private static func makeStandardFrame(
        width: Int = 96,
        height: Int = 64,
        castR: Double = 1.0,
        castG: Double = 1.0,
        castB: Double = 1.0,
        lumaOffset: Double = 0.0,
        lumaScale: Double = 1.0,
        seed: Int = 0
    ) -> SyntheticFrame {
        var img = ImageU8(rows: height, cols: width, channels: 3)
        var mask = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            let yn = Double(y) / Double(max(1, height - 1))
            for x in 0..<width {
                let xn = Double(x) / Double(max(1, width - 1))
                let jitter = Double(((x * 31 + y * 17 + seed * 13) % 7) - 3) * 0.6
                var r: Double
                var g: Double
                var b: Double
                var isNeutral = false

                if yn < 0.25 && xn > 0.15 && xn < 0.85 {
                    // Cool sky strip
                    r = 115.0 + jitter
                    g = 152.0 + jitter
                    b = 205.0 + jitter
                } else if yn > 0.68 && xn > 0.10 && xn < 0.45 {
                    // Foliage patch
                    r = 62.0 + jitter
                    g = 108.0 + jitter
                    b = 58.0 + jitter
                } else if yn > 0.35 && yn < 0.65 && xn > 0.62 && xn < 0.85 {
                    // Warm skin-tone patch
                    r = 188.0 + jitter
                    g = 142.0 + jitter
                    b = 116.0 + jitter
                } else {
                    // Neutral grey tonal ramp (known neutral card region)
                    let base = 26.0 + 194.0 * xn + jitter
                    r = base; g = base; b = base
                    isNeutral = true
                }

                r = ((r - 124.0) * lumaScale + 124.0 + lumaOffset) * castR
                g = ((g - 124.0) * lumaScale + 124.0 + lumaOffset) * castG
                b = ((b - 124.0) * lumaScale + 124.0 + lumaOffset) * castB

                let idx = y * width + x
                img.data[idx * 3] = clampU8(r)
                img.data[idx * 3 + 1] = clampU8(g)
                img.data[idx * 3 + 2] = clampU8(b)
                mask[idx] = isNeutral
            }
        }
        return SyntheticFrame(image: img, neutralMask: mask, targetMid: 138.0)
    }

    private static func makeBacklitFrame(width: Int = 96, height: Int = 64, seed: Int = 0) -> SyntheticFrame {
        var img = ImageU8(rows: height, cols: width, channels: 3)
        var mask = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            let yn = Double(y) / Double(max(1, height - 1))
            for x in 0..<width {
                let xn = Double(x) / Double(max(1, width - 1))
                let jitter = Double(((x * 19 + y * 23 + seed * 7) % 5) - 2) * 0.5
                let base = yn < 0.45 ? (212.0 + 26.0 * xn) : (26.0 + 18.0 * xn)
                let v = base + jitter
                let idx = y * width + x
                img.data[idx * 3] = clampU8(v)
                img.data[idx * 3 + 1] = clampU8(v)
                img.data[idx * 3 + 2] = clampU8(v)
                mask[idx] = true
            }
        }
        return SyntheticFrame(image: img, neutralMask: mask, targetMid: 145.0)
    }

    private static func makeSnowFrame(width: Int = 96, height: Int = 64, seed: Int = 0) -> SyntheticFrame {
        var img = ImageU8(rows: height, cols: width, channels: 3)
        var mask = [Bool](repeating: false, count: width * height)
        for y in 0..<height {
            let yn = Double(y) / Double(max(1, height - 1))
            for x in 0..<width {
                let xn = Double(x) / Double(max(1, width - 1))
                let jitter = Double(((x * 11 + y * 29 + seed * 5) % 5) - 2) * 0.4
                let v: Double
                let isNeutral = true
                if yn > 0.78 && xn > 0.35 && xn < 0.65 {
                    v = 34.0 + jitter
                } else if yn < 0.22 {
                    let idx = y * width + x
                    img.data[idx * 3] = clampU8(130.0 + jitter)
                    img.data[idx * 3 + 1] = clampU8(165.0 + jitter)
                    img.data[idx * 3 + 2] = clampU8(218.0 + jitter)
                    mask[idx] = false
                    continue
                } else {
                    v = 186.0 + 44.0 * yn + jitter
                }
                let idx = y * width + x
                img.data[idx * 3] = clampU8(v)
                img.data[idx * 3 + 1] = clampU8(v)
                img.data[idx * 3 + 2] = clampU8(v)
                mask[idx] = isNeutral
            }
        }
        return SyntheticFrame(image: img, neutralMask: mask, targetMid: 192.0)
    }

    private static func makeFlatHazyFrame(width: Int = 96, height: Int = 64, seed: Int = 0) -> SyntheticFrame {
        makeStandardFrame(width: width, height: height, lumaOffset: 0.0, lumaScale: 0.30, seed: seed)
    }

    private static func makeBWFrame(width: Int = 96, height: Int = 64, seed: Int = 0) -> SyntheticFrame {
        let base = makeStandardFrame(width: width, height: height, lumaOffset: -10.0, lumaScale: 0.62, seed: seed)
        var img = ImageU8(rows: height, cols: width, channels: 3)
        for i in 0..<(width * height) {
            let r = Double(base.image.data[i * 3])
            let g = Double(base.image.data[i * 3 + 1])
            let b = Double(base.image.data[i * 3 + 2])
            let y = clampU8(0.2126 * r + 0.7152 * g + 0.0722 * b)
            img.data[i * 3] = y
            img.data[i * 3 + 1] = y
            img.data[i * 3 + 2] = y
        }
        return SyntheticFrame(image: img, neutralMask: [Bool](repeating: true, count: width * height), targetMid: 138.0)
    }

    private static func neutralCastResidual(_ img: ImageU8, mask: [Bool]) -> Double {
        let count = img.rows * img.cols
        var sum = 0.0
        var n = 0
        for i in 0..<count where mask[i] {
            let r = Double(img.data[i * 3])
            let g = Double(img.data[i * 3 + 1])
            let b = Double(img.data[i * 3 + 2])
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            guard luma >= 24.0 && luma <= 240.0 else { continue }
            let lr = log10(max(r, 2.0))
            let lg = log10(max(g, 2.0))
            let lb = log10(max(b, 2.0))
            let mean = (lr + lg + lb) / 3.0
            sum += max(abs(lr - mean), max(abs(lg - mean), abs(lb - mean)))
            n += 1
        }
        return n > 0 ? sum / Double(n) : 0.0
    }

    private static func frameMetrics(_ img: ImageU8) -> (y50: Double, clipHighPct: Double, crushLowPct: Double) {
        let count = img.rows * img.cols
        var lumas: [Double] = []
        lumas.reserveCapacity(count)
        var hi = 0
        var lo = 0
        for i in 0..<count {
            let r = img.data[i * 3]
            let g = img.data[i * 3 + 1]
            let b = img.data[i * 3 + 2]
            if max(r, max(g, b)) >= 254 { hi += 1 }
            if min(r, min(g, b)) <= 1 { lo += 1 }
            lumas.append(0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b))
        }
        lumas.sort()
        let y50 = lumas.isEmpty ? 0 : lumas[lumas.count / 2]
        let inv = count > 0 ? 100.0 / Double(count) : 0
        return (y50: y50, clipHighPct: Double(hi) * inv, crushLowPct: Double(lo) * inv)
    }

    private static func stddev(_ xs: [Double]) -> Double {
        guard xs.count > 1 else { return 0 }
        let mean = xs.reduce(0, +) / Double(xs.count)
        let variance = xs.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(xs.count)
        return sqrt(variance)
    }

    private static func evaluateScenario(
        name: String,
        frames: [SyntheticFrame],
        isGrey: Bool,
        flavor: AutoGrade.Flavor = .pakon
    ) -> (metrics: ScenarioMetrics, grades: [Int: AutoGrade.Result]) {
        let analyzed = frames.enumerated().map { (index: $0.offset, stats: AutoGrade.analyze(image: $0.element.image)) }
        let grades = AutoGrade.solve(frames: analyzed, isGrey: isGrey, flavor: flavor)

        var preCasts: [Double] = []
        var postCasts: [Double] = []
        var midErrors: [Double] = []
        var postMids: [Double] = []
        var hiClips: [Double] = []
        var loCrushes: [Double] = []

        for (i, frame) in frames.enumerated() {
            let grade = grades[i] ?? AutoGrade.Result()
            let post = simulateAdjust(frame.image, grade: grade)
            preCasts.append(neutralCastResidual(frame.image, mask: frame.neutralMask))
            postCasts.append(neutralCastResidual(post, mask: frame.neutralMask))
            let fm = frameMetrics(post)
            postMids.append(fm.y50)
            midErrors.append(abs(fm.y50 - frame.targetMid))
            hiClips.append(fm.clipHighPct)
            loCrushes.append(fm.crushLowPct)
        }

        let n = Double(max(1, frames.count))
        let metrics = ScenarioMetrics(
            name: name,
            preCastResidual: preCasts.reduce(0, +) / n,
            postCastResidual: postCasts.reduce(0, +) / n,
            lumaMidError: midErrors.reduce(0, +) / n,
            highlightClipPct: hiClips.reduce(0, +) / n,
            shadowCrushPct: loCrushes.reduce(0, +) / n,
            interFrameCastStd: stddev(postCasts),
            interFrameMidStd: stddev(postMids)
        )
        return (metrics, grades)
    }

    @Test func syntheticRollBenchmarkSuite() {
        let scenarios: [(name: String, frames: [SyntheticFrame], isGrey: Bool)] = [
            ("Standard Daylight", (0..<6).map { Self.makeStandardFrame(seed: $0) }, false),
            ("Warm Tungsten", (0..<6).map { Self.makeStandardFrame(castR: 1.16, castG: 1.03, castB: 0.84, seed: $0) }, false),
            ("Heavy Tungsten", (0..<6).map { Self.makeStandardFrame(castR: 1.32, castG: 1.06, castB: 0.68, seed: $0) }, false),
            ("Green Fluorescent", (0..<6).map { Self.makeStandardFrame(castR: 0.88, castG: 1.24, castB: 0.90, seed: $0) }, false),
            ("Backlit Silhouette", (0..<4).map { Self.makeBacklitFrame(seed: $0) }, false),
            ("Snow / Cloud", (0..<4).map { Self.makeSnowFrame(seed: $0) }, false),
            ("Flat Hazy", (0..<6).map { Self.makeFlatHazyFrame(seed: $0) }, false),
            ("Black & White", (0..<6).map { Self.makeBWFrame(seed: $0) }, true),
            ("Outlier Frame Roll", [
                Self.makeStandardFrame(seed: 0),
                Self.makeStandardFrame(seed: 1),
                Self.makeStandardFrame(seed: 2),
                Self.makeStandardFrame(seed: 3),
                Self.makeStandardFrame(seed: 4),
                Self.makeStandardFrame(castR: 0.72, castG: 1.02, castB: 1.34, seed: 5),
            ], false),
        ]

        print("\n=== OpenPakon Auto Grade Benchmark (Pakon Flavor) ===")
        print("Scenario             | PreCast | PostCast | MidErr | HiClip% | ShCrush% | CastStd | MidStd")
        print("---------------------+---------+----------+--------+---------+----------+---------+-------")

        var byName: [String: (ScenarioMetrics, [Int: AutoGrade.Result])] = [:]
        for scenario in scenarios {
            let eval = Self.evaluateScenario(name: scenario.name, frames: scenario.frames, isGrey: scenario.isGrey)
            byName[scenario.name] = eval
            let m = eval.metrics
            let padded = m.name.padding(toLength: 20, withPad: " ", startingAt: 0)
            print(String(
                format: "%@ | %7.4f | %8.4f | %6.1f | %7.2f | %8.2f | %7.4f | %6.2f",
                padded,
                m.preCastResidual,
                m.postCastResidual,
                m.lumaMidError,
                m.highlightClipPct,
                m.shadowCrushPct,
                m.interFrameCastStd,
                m.interFrameMidStd
            ))

            #expect(m.postCastResidual.isFinite)
            #expect(m.lumaMidError.isFinite)
            #expect(m.highlightClipPct < 15.0)
            #expect(m.shadowCrushPct < 18.0)

            for (_, g) in eval.grades {
                #expect(g.red + g.green + g.blue == 0)
                #expect(g.highlightRed + g.highlightGreen + g.highlightBlue == 0)
                #expect(g.shadowRed + g.shadowGreen + g.shadowBlue == 0)
            }
        }
        print("======================================================\n")

        // Strong color casts must improve strictly versus ungraded input.
        let tungsten = byName["Warm Tungsten"]!.0
        #expect(tungsten.postCastResidual < tungsten.preCastResidual)

        let fluorescent = byName["Green Fluorescent"]!.0
        #expect(fluorescent.postCastResidual < fluorescent.preCastResidual)

        // B&W must remain strictly monochrome with zero color adjustments (allow fp rounding noise on log10).
        let bw = byName["Black & White"]!
        #expect(bw.0.postCastResidual < 1e-12)
        for (_, g) in bw.1 {
            #expect(g.red == 0 && g.green == 0 && g.blue == 0)
            #expect(g.saturation == 0)
            #expect(g.highlightRed == 0 && g.highlightGreen == 0 && g.highlightBlue == 0)
            #expect(g.shadowRed == 0 && g.shadowGreen == 0 && g.shadowBlue == 0)
        }

        // Heavy Tungsten is tracked as a diagnostic baseline for WS-1 V2 (V1 neutral pool starves when relChroma > 0.30).
        let heavyTungsten = byName["Heavy Tungsten"]!.0
        #expect(heavyTungsten.postCastResidual < 0.25)

        // Outlier frame roll should keep pooled grades tightly consistent with the roll.
        let outlierGrades = byName["Outlier Frame Roll"]!.1
        let standardRed = outlierGrades[0]!.red
        let outlierSingle = AutoGrade.solve(
            frames: [(index: 5, stats: AutoGrade.analyze(image: scenarios[8].frames[5].image))],
            isGrey: false,
            flavor: .pakon
        )[5]!
        #expect(abs(outlierGrades[5]!.red - standardRed) <= abs(outlierSingle.red - standardRed))

        // Flat hazy frames must receive positive contrast expansion.
        let hazyGrades = byName["Flat Hazy"]!.1
        #expect(hazyGrades[0]!.contrast > 0)
    }

    @Test func autoGradeAllFlavorsStayBalancedAndFinite() {
        let frames = (0..<4).map { Self.makeStandardFrame(castR: 0.90, castG: 1.05, castB: 1.12, seed: $0) }
        for flavor in AutoGrade.Flavor.allCases {
            let (m, grades) = Self.evaluateScenario(name: flavor.displayName, frames: frames, isGrey: false, flavor: flavor)
            #expect(m.postCastResidual.isFinite && m.postCastResidual < 0.09)
            #expect(m.highlightClipPct < 15.0)
            for (_, g) in grades {
                #expect(g.red + g.green + g.blue == 0)
                #expect(abs(g.whites) <= 180)
                #expect(abs(g.blacks) <= 180)
            }
        }
    }

    @Test func autoGradeV2ContractsDecodeIfPresentCompatibility() throws {
        // Legacy Adjust JSON without labLook or whites/blacks must decode cleanly.
        let legacyAdjustJSON = #"{"red":10,"green":-5,"blue":-5,"brightness":15,"contrast":20}"#
        let decodedAdj = try JSONDecoder().decode(Adjust.self, from: Data(legacyAdjustJSON.utf8))
        #expect(decodedAdj.labLook == .none)
        #expect(decodedAdj.whites == 0)
        #expect(decodedAdj.blacks == 0)

        // TasteBias JSON missing fields defaults cleanly to zero offsets.
        let partialTasteJSON = #"{"whitesOffset":12.5,"blacksOffset":-8.0}"#
        let decodedBias = try JSONDecoder().decode(AutoGrade.TasteBias.self, from: Data(partialTasteJSON.utf8))
        #expect(decodedBias.whitesOffset == 12.5)
        #expect(decodedBias.blacksOffset == -8.0)
        #expect(decodedBias.redOffset == 0.0)

        // LearnedStockTasteSummary preserves whitesDelta & blacksDelta with resilient decoding.
        let partialStockJSON = #"{"stockKey":"portra_400","whitesDelta":7.5,"blacksDelta":-4.0}"#
        let decodedStock = try JSONDecoder().decode(AutoGrade.LearnedStockTasteSummary.self, from: Data(partialStockJSON.utf8))
        #expect(decodedStock.displayName == "portra_400")
        #expect(decodedStock.whitesDelta == 7.5)
        #expect(decodedStock.blacksDelta == -4.0)
        #expect(decodedStock.sampleCount == 0)
    }

    private static func evaluateScenarioV2(
        name: String,
        frames: [SyntheticFrame],
        isGrey: Bool,
        isSlide: Bool = false,
        flavor: AutoGrade.Flavor = .pakon,
        moodMode: AutoGrade.MoodMode = .natural
    ) -> (metrics: ScenarioMetrics, results: [Int: AutoGrade.AutoGradeResultV2]) {
        let options = AutoGrade.SolveOptions(
            flavor: flavor,
            isGrey: isGrey,
            isSlide: isSlide,
            moodMode: moodMode,
            bwGrade: .classic25,
            scope: .all,
            useClosedLoop: true,
            useSessionGraph: true,
            useLabLookDNA: !isGrey && !isSlide
        )

        let results: [Int: AutoGrade.AutoGradeResultV2]
        if isGrey {
            var map: [Int: AutoGrade.AutoGradeResultV2] = [:]
            for (i, f) in frames.enumerated() {
                map[i] = BWZoneSystem.solve(image: f.image, grade: .classic25, moodMode: moodMode)
            }
            results = map
        } else if isSlide {
            var map: [Int: AutoGrade.AutoGradeResultV2] = [:]
            for (i, f) in frames.enumerated() {
                map[i] = SlideAutoGrade.solve(image: f.image, moodMode: moodMode)
            }
            results = map
        } else {
            let inputTuples = frames.enumerated().map { (index: $0.offset, image: $0.element.image, semantic: AutoGrade.SemanticFrameContext?.none) }
            results = AutoGrade.solveV2(images: inputTuples, options: options).results
        }

        var preCasts: [Double] = []
        var postCasts: [Double] = []
        var midErrors: [Double] = []
        var postMids: [Double] = []
        var hiClips: [Double] = []
        var loCrushes: [Double] = []

        for (i, frame) in frames.enumerated() {
            let grade = results[i]?.result ?? AutoGrade.Result()
            let post = simulateAdjust(frame.image, grade: grade)
            preCasts.append(neutralCastResidual(frame.image, mask: frame.neutralMask))
            postCasts.append(neutralCastResidual(post, mask: frame.neutralMask))
            let fm = frameMetrics(post)
            postMids.append(fm.y50)
            midErrors.append(abs(fm.y50 - frame.targetMid))
            hiClips.append(fm.clipHighPct)
            loCrushes.append(fm.crushLowPct)
        }

        let n = Double(max(1, frames.count))
        let metrics = ScenarioMetrics(
            name: name,
            preCastResidual: preCasts.reduce(0, +) / n,
            postCastResidual: postCasts.reduce(0, +) / n,
            lumaMidError: midErrors.reduce(0, +) / n,
            highlightClipPct: hiClips.reduce(0, +) / n,
            shadowCrushPct: loCrushes.reduce(0, +) / n,
            interFrameCastStd: stddev(postCasts),
            interFrameMidStd: stddev(postMids)
        )
        return (metrics, results)
    }

    @Test func syntheticRollBenchmarkSuiteV2() {
        let scenarios: [(name: String, frames: [SyntheticFrame], isGrey: Bool, isSlide: Bool)] = [
            ("Standard Daylight", (0..<6).map { Self.makeStandardFrame(seed: $0) }, false, false),
            ("Warm Tungsten", (0..<6).map { Self.makeStandardFrame(castR: 1.16, castG: 1.03, castB: 0.84, seed: $0) }, false, false),
            ("Heavy Tungsten", (0..<6).map { Self.makeStandardFrame(castR: 1.32, castG: 1.06, castB: 0.68, seed: $0) }, false, false),
            ("Green Fluorescent", (0..<6).map { Self.makeStandardFrame(castR: 0.88, castG: 1.24, castB: 0.90, seed: $0) }, false, false),
            ("Backlit Silhouette", (0..<4).map { Self.makeBacklitFrame(seed: $0) }, false, false),
            ("Snow / Cloud", (0..<4).map { Self.makeSnowFrame(seed: $0) }, false, false),
            ("Flat Hazy", (0..<6).map { Self.makeFlatHazyFrame(seed: $0) }, false, false),
            ("Black & White", (0..<6).map { Self.makeBWFrame(seed: $0) }, true, false),
            ("Slide Reversal", (0..<4).map { Self.makeStandardFrame(castR: 0.92, castG: 1.02, castB: 1.10, seed: $0) }, false, true),
            ("Outlier Frame Roll", [
                Self.makeStandardFrame(seed: 0),
                Self.makeStandardFrame(seed: 1),
                Self.makeStandardFrame(seed: 2),
                Self.makeStandardFrame(seed: 3),
                Self.makeStandardFrame(seed: 4),
                Self.makeStandardFrame(castR: 0.72, castG: 1.02, castB: 1.34, seed: 5),
            ], false, false),
        ]

        print("\n=== OpenPakon Auto Grade V2 Benchmark (Pakon · Natural Mood) ===")
        print("Scenario             | PreCast | PostCast | MidErr | HiClip% | ShCrush% | CastStd | MidStd | RGB (R/G/B)      | HiRGB")
        print("---------------------+---------+----------+--------+---------+----------+---------+--------+------------------+-------------")

        var byName: [String: (ScenarioMetrics, [Int: AutoGrade.AutoGradeResultV2])] = [:]
        for scenario in scenarios {
            let eval = Self.evaluateScenarioV2(
                name: scenario.name,
                frames: scenario.frames,
                isGrey: scenario.isGrey,
                isSlide: scenario.isSlide,
                flavor: .pakon,
                moodMode: .natural
            )
            byName[scenario.name] = eval
            let m = eval.metrics
            let g0 = eval.results[0]?.result ?? AutoGrade.Result()
            let padded = m.name.padding(toLength: 20, withPad: " ", startingAt: 0)
            let rgbStr = String(format: "%+4d/%+4d/%+4d", g0.red, g0.green, g0.blue).padding(toLength: 16, withPad: " ", startingAt: 0)
            let hiStr = String(format: "%+3d/%+3d/%+3d", g0.highlightRed, g0.highlightGreen, g0.highlightBlue)
            print(String(
                format: "%@ | %7.4f | %8.4f | %6.1f | %7.2f | %8.2f | %7.4f | %6.2f | %@ | %@",
                padded,
                m.preCastResidual,
                m.postCastResidual,
                m.lumaMidError,
                m.highlightClipPct,
                m.shadowCrushPct,
                m.interFrameCastStd,
                m.interFrameMidStd,
                rgbStr,
                hiStr
            ))

            #expect(m.postCastResidual.isFinite)
            #expect(m.lumaMidError.isFinite)
            #expect(m.highlightClipPct < 15.0)
            #expect(m.shadowCrushPct < 18.0)

            for (_, v2) in eval.results {
                let g = v2.result
                #expect(g.red + g.green + g.blue == 0)
                #expect(g.highlightRed + g.highlightGreen + g.highlightBlue == 0)
                #expect(g.shadowRed + g.shadowGreen + g.shadowBlue == 0)
                #expect(!v2.diagnosis.summary.isEmpty)
            }
        }
        print("================================================================\n")

        // V2 Shades of Grey + Grey Edge + Oklab solver must strongly reduce Heavy Tungsten cast (unlike V1 which regressed to 0.1675).
        let warmTungsten = byName["Warm Tungsten"]!.0
        #expect(warmTungsten.postCastResidual < warmTungsten.preCastResidual)

        let heavyTungsten = byName["Heavy Tungsten"]!.0
        #expect(heavyTungsten.postCastResidual < heavyTungsten.preCastResidual * 0.72)

        // MoodMode ordering on Heavy Tungsten: Neutral removes >40% of cast strictly via WB/highlights (zero spurious shadow tinting); Natural sits between Neutral and Preserve Mood.
        let heavyNeutral = Self.evaluateScenarioV2(
            name: "Heavy Tungsten (Neutral)",
            frames: scenarios[2].frames,
            isGrey: false,
            flavor: .pakon,
            moodMode: .neutral
        ).metrics
        let heavyPreserve = Self.evaluateScenarioV2(
            name: "Heavy Tungsten (Preserve)",
            frames: scenarios[2].frames,
            isGrey: false,
            flavor: .pakon,
            moodMode: .preserveMood
        ).metrics
        #expect(heavyNeutral.postCastResidual < heavyTungsten.preCastResidual * 0.60)
        #expect(heavyNeutral.postCastResidual < heavyTungsten.postCastResidual)
        #expect(heavyTungsten.postCastResidual < heavyPreserve.postCastResidual)

        let fluorescent = byName["Green Fluorescent"]!.0
        #expect(fluorescent.postCastResidual < fluorescent.preCastResidual)

        // B&W Zone System keeps zero color and .none labLook.
        let bw = byName["Black & White"]!
        #expect(bw.0.postCastResidual < 1e-12)
        for (_, v2) in bw.1 {
            #expect(v2.labLook == .none)
            #expect(v2.result.red == 0 && v2.result.green == 0 && v2.result.blue == 0)
            #expect(v2.result.saturation == 0)
        }

        // Slide CP solver preserves reversal .none labLook and reduces UV/cool cast.
        let slide = byName["Slide Reversal"]!
        #expect(slide.0.postCastResidual < slide.0.preCastResidual)
        for (_, v2) in slide.1 {
            #expect(v2.labLook == .none)
        }
    }

    @Test func rollSessionGraphUsesVisionFeaturePrintAndAlignsZeroBasedSessionIDs() async {
        let dayA = Self.makeStandardFrame(castR: 1.0, castG: 1.0, castB: 1.0, seed: 1).image
        let dayB = Self.makeStandardFrame(castR: 1.0, castG: 1.0, castB: 1.0, seed: 2).image
        let tungA = Self.makeStandardFrame(castR: 1.30, castG: 1.05, castB: 0.70, seed: 3).image
        let tungB = Self.makeStandardFrame(castR: 1.30, castG: 1.05, castB: 0.70, seed: 4).image

        let hints = [
            await VisionSemanticsAnalyzer.analyze(image: dayA),
            await VisionSemanticsAnalyzer.analyze(image: dayB),
            await VisionSemanticsAnalyzer.analyze(image: tungA),
            await VisionSemanticsAnalyzer.analyze(image: tungB),
        ]
        let images = [dayA, dayB, tungA, tungB]
        let inputs: [AutoGrade.FrameInputV2] = (0..<4).map { i in
            AutoGrade.FrameInputV2(
                index: i,
                stats: AutoGrade.analyze(image: images[i]),
                image: images[i],
                semantic: AutoGrade.SemanticFrameContext.from(visionHints: hints[i])
            )
        }

        let summary = AutoGrade.buildSessionSummary(frames: inputs, options: AutoGrade.SolveOptions())
        #expect(summary.sessions.count == 2)
        #expect(summary.sessions[0].sessionID == 0)
        #expect(summary.sessions[1].sessionID == 1)
        #expect(summary.sessions[0].label.hasPrefix("S1"))
        #expect(summary.sessions[1].label.hasPrefix("S2"))
        #expect(Set(summary.sessions[0].frameIndices) == Set([0, 1]))
        #expect(Set(summary.sessions[1].frameIndices) == Set([2, 3]))
    }
}
