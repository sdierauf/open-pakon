import Testing
import PakonImageCore
@testable import PakonImageAutoGrade

@Suite struct AutoGradeShadowOpennessTests {
    @Test("Shadow openness is monotone and isolated from p02 through p50")
    func shadowOpennessIsolationAndMonotonicity() {
        let stats = AutoGrade.FrameStats(
            y02: 14, y05: 20, y10: 28, y25: 50, y50: 128, y75: 180, y95: 224, y98: 238
        )
        let scene = AutoGrade.understandScene(stats)
        let profile = AutoGrade.defaultProfile
        let low = AutoGrade.PrintTone(stats: stats, scene: scene, profile: profile, shadowOpenness: 7)
        let neutral = AutoGrade.PrintTone(stats: stats, scene: scene, profile: profile, shadowOpenness: 11)
        let high = AutoGrade.PrintTone(stats: stats, scene: scene, profile: profile, shadowOpenness: 15)

        for code in stride(from: 0.0, through: 255.0, by: 0.25)
        where code <= stats.y02 || code >= stats.y25 {
            #expect(abs(low.curve.evaluateCode(code) - neutral.curve.evaluateCode(code)) < 1e-7)
            #expect(abs(high.curve.evaluateCode(code) - neutral.curve.evaluateCode(code)) < 1e-7)
        }
        for tone in [low, neutral, high] {
            var previous = tone.curve.evaluateCode(0)
            for code in stride(from: 0.25, through: 255.0, by: 0.25) {
                let value = tone.curve.evaluateCode(code)
                #expect(value.isFinite && value >= previous - 1e-9 && value >= 0 && value <= 255)
                previous = value
            }
        }
        let lowToe = low.curve.evaluateCode(stats.y05) - low.curve.evaluateCode(stats.y02)
        let highToe = high.curve.evaluateCode(stats.y05) - high.curve.evaluateCode(stats.y02)
        let lowShadow = low.curve.evaluateCode(stats.y10) - low.curve.evaluateCode(stats.y05)
        let highShadow = high.curve.evaluateCode(stats.y10) - high.curve.evaluateCode(stats.y05)
        #expect(highToe > lowToe)
        #expect(highShadow > lowShadow)
        #expect(abs(high.curve.evaluateCode(stats.y02) - low.curve.evaluateCode(stats.y02)) < 1e-7)
        #expect(abs(high.curve.evaluateCode(stats.y25) - low.curve.evaluateCode(stats.y25)) < 1e-7)
    }

    @Test("Local toe leaves scanner sliders fixed and respects tone scope")
    func fittedToeIsSeparateFromScannerSliders() throws {
        let width = 160, height = 48
        var image = ImageU8(rows: height, cols: width, channels: 3)
        for y in 0..<height {
            for x in 0..<width {
                let v = UInt8(12 + x * 232 / (width - 1))
                for c in 0..<3 { image[y, x, c] = v }
            }
        }
        let frame = AutoGrade.FrameInputV2(index: 0, stats: AutoGrade.analyze(image: image), image: image)
        let opts = AutoGrade.SolveOptions(scope: .toneOnly, useSessionGraph: false)
        let low = try #require(AutoGrade.solveV2(frames: [frame], options: opts, shadowOpennessOverride: 7).results[0]?.result)
        var high = try #require(AutoGrade.solveV2(frames: [frame], options: opts, shadowOpennessOverride: 15).results[0]?.result)
        #expect(low.shadowToe == nil)
        let toe = try #require(high.shadowToe)
        #expect(toe.ceiling > toe.floor && toe.lift > 0)
        high.shadowToe = nil
        #expect(high == low)

        var colorOnly = opts
        colorOnly.scope = .colorOnly
        #expect(AutoGrade.solveV2(frames: [frame], options: colorOnly, shadowOpennessOverride: 15).results[0]?.result.shadowToe == nil)
        var grey = opts
        grey.isGrey = true
        #expect(AutoGrade.solveV2(frames: [frame], options: grey, shadowOpennessOverride: 15).results[0]?.result.shadowToe == nil)
        var slide = opts
        slide.isSlide = true
        #expect(AutoGrade.solveV2(frames: [frame], options: slide, shadowOpennessOverride: 15).results[0]?.result.shadowToe == nil)
    }
}
