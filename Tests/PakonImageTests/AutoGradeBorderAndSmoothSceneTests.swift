import Foundation
import Testing
@testable import PakonImageAutoGrade
@testable import PakonImageContracts
@testable import PakonImageCore

@Suite("AutoGrade Active ROI & Smooth Scene Wiring")
struct AutoGradeBorderAndSmoothSceneTests {
    /// Builds a textured, balanced 240×160 color scene containing sky, midtone neutrals,
    /// warm texture, and modest shadows so stats, ColorConstancy, and B&W metrics are well-conditioned.
    private static func makeBalancedScene(cols: Int = 240, rows: Int = 160) -> ImageU8 {
        var data = [UInt8](repeating: 0, count: cols * rows * 3)
        for y in 0..<rows {
            let v = Double(y) / Double(max(1, rows - 1))
            for x in 0..<cols {
                let u = Double(x) / Double(max(1, cols - 1))
                // Deterministic gentle texture
                let wave = 10.0 * sin(u * 29.0) * cos(v * 23.0) + 6.0 * sin((u + v) * 47.0)
                let r: Double
                let g: Double
                let b: Double
                if v < 0.32 {
                    // Cool sky band (spans beyond top bar so trimming keeps sky proportion representative)
                    r = 128.0 + 24.0 * (v / 0.32) + wave * 0.6
                    g = 158.0 + 22.0 * (v / 0.32) + wave * 0.6
                    b = 205.0 + 16.0 * (v / 0.32) + wave * 0.6
                } else {
                    // Balanced textured neutral midtones with symmetric shadow strips inside the active area
                    let isShadow = (u >= 0.22 && u < 0.36) || (u >= 0.64 && u < 0.78)
                    if isShadow && v >= 0.45 && v < 0.80 {
                        let base = 36.0 + 24.0 * sin((u + v) * 19.0).magnitude + wave * 0.6
                        r = base + 2.0
                        g = base + 1.0
                        b = base - 1.0
                    } else {
                        let base = 118.0 + 52.0 * (0.5 + 0.5 * sin(u * 13.0)) + wave
                        r = base
                        g = base
                        b = base
                    }
                }
                let off = (y * cols + x) * 3
                data[off] = UInt8(min(max(r.rounded(), 0.0), 255.0))
                data[off + 1] = UInt8(min(max(g.rounded(), 0.0), 255.0))
                data[off + 2] = UInt8(min(max(b.rounded(), 0.0), 255.0))
            }
        }
        return ImageU8(rows: rows, cols: cols, channels: 3, data: data)
    }

    private static func addHorizontalBars(to image: ImageU8, barFraction: Double = 0.14, value: UInt8) -> ImageU8 {
        var data = image.data
        let barRows = Int((Double(image.rows) * barFraction).rounded())
        for y in 0..<image.rows where y < barRows || y >= image.rows - barRows {
            let rowOff = y * image.cols * image.channels
            for i in 0..<(image.cols * image.channels) {
                data[rowOff + i] = value
            }
        }
        return ImageU8(rows: image.rows, cols: image.cols, channels: image.channels, data: data)
    }

    private static func addVerticalBars(to image: ImageU8, barFraction: Double = 0.14, value: UInt8) -> ImageU8 {
        var data = image.data
        let barCols = Int((Double(image.cols) * barFraction).rounded())
        for y in 0..<image.rows {
            let rowOff = y * image.cols * image.channels
            for x in 0..<image.cols where x < barCols || x >= image.cols - barCols {
                let off = rowOff + x * image.channels
                for c in 0..<image.channels {
                    data[off + c] = value
                }
            }
        }
        return ImageU8(rows: image.rows, cols: image.cols, channels: image.channels, data: data)
    }

    @Test("Black letterbox bars do not poison stats, ColorConstancy, or B&W zone metrics")
    func blackBarsDoNotPoisonStatsColorConstancyOrBW() {
        let clean = Self.makeBalancedScene()
        let bordered = Self.addHorizontalBars(to: clean, barFraction: 0.14, value: 0)

        let cleanStats = AutoGrade.analyze(image: clean)
        let borderedStats = AutoGrade.analyze(image: bordered)

        #expect(abs(borderedStats.y50 - cleanStats.y50) < 4.0)
        #expect(abs(borderedStats.darkFrac - cleanStats.darkFrac) < 0.03)
        #expect(abs(borderedStats.y02 - cleanStats.y02) < 6.0)

        let cleanIllum = ColorConstancy.estimate(image: clean, stats: cleanStats)
        let borderedIllum = ColorConstancy.estimate(image: bordered, stats: borderedStats)
        #expect(abs(borderedIllum.logCastR - cleanIllum.logCastR) < 0.025)
        #expect(abs(borderedIllum.logCastG - cleanIllum.logCastG) < 0.025)
        #expect(abs(borderedIllum.logCastB - cleanIllum.logCastB) < 0.025)

        let cleanBW = BWZoneMetrics.compute(from: clean)
        let borderedBW = BWZoneMetrics.compute(from: bordered)
        #expect(abs(borderedBW.zone0ToII - cleanBW.zone0ToII) < 0.03)
    }

    @Test("White borders do not poison stats or ColorConstancy")
    func whiteBordersDoNotPoisonStatsOrColorConstancy() {
        let clean = Self.makeBalancedScene()
        let bordered = Self.addVerticalBars(to: clean, barFraction: 0.14, value: 255)

        let cleanStats = AutoGrade.analyze(image: clean)
        let borderedStats = AutoGrade.analyze(image: bordered)

        #expect(abs(borderedStats.y50 - cleanStats.y50) < 4.0)
        #expect(abs(borderedStats.darkFrac - cleanStats.darkFrac) < 0.03)
        #expect(abs(borderedStats.y02 - cleanStats.y02) < 6.0)

        let cleanIllum = ColorConstancy.estimate(image: clean, stats: cleanStats)
        let borderedIllum = ColorConstancy.estimate(image: bordered, stats: borderedStats)
        #expect(abs(borderedIllum.logCastR - cleanIllum.logCastR) < 0.025)
        #expect(abs(borderedIllum.logCastG - cleanIllum.logCastG) < 0.025)
        #expect(abs(borderedIllum.logCastB - cleanIllum.logCastB) < 0.025)
    }

    @Test("Warm-start solve is smooth across former cliff boundaries")
    func warmStartIsSmoothAcrossFormerCliffBoundaries() {
        // 1. High-key brightNeutralFrac cliff around 0.30
        let bnSteps: [Double] = [0.28, 0.29, 0.30, 0.31, 0.32]
        var bnResults: [AutoGrade.Result] = []
        for bn in bnSteps {
            let s = AutoGrade.FrameStats(
                y01: 12, y02: 18, y05: 40, y10: 75, y25: 120,
                y50: 158, y75: 178, y90: 205, y95: 220, y98: 232, y99: 240,
                r50: 158, g50: 158, b50: 158,
                r98: 232, g98: 232, b98: 232,
                c50: 0.08, c85: 0.16,
                wbConfidence: 0.8,
                brightNeutralFrac: bn,
                darkFrac: 0.05,
                skyCoolFrac: 0.04,
                upperHalfMeanY: 168,
                lowerHalfMeanY: 148,
                centerMeanY: 156
            )
            let res = AutoGrade.solve(frames: [(index: 0, stats: s)], isGrey: false, flavor: .pakon)[0]!
            bnResults.append(res)
        }
        for i in 1..<bnResults.count {
            let dB = abs(bnResults[i].brightness - bnResults[i - 1].brightness)
            let dC = abs(bnResults[i].contrast - bnResults[i - 1].contrast)
            #expect(dB <= 25, "brightNeutralFrac step \(bnSteps[i - 1])->\(bnSteps[i]) jumped brightness by \(dB)")
            #expect(dC <= 25, "brightNeutralFrac step \(bnSteps[i - 1])->\(bnSteps[i]) jumped contrast by \(dC)")
        }

        // 2. Low-key y50 cliff around 82
        let y50Steps: [Double] = [80, 81, 82, 83, 84]
        var y50Results: [AutoGrade.Result] = []
        for y50 in y50Steps {
            let s = AutoGrade.FrameStats(
                y01: 4, y02: 6, y05: 10, y10: 16, y25: 32,
                y50: y50, y75: 130, y90: 185, y95: 210, y98: 228, y99: 236,
                r50: y50, g50: y50, b50: y50,
                r98: 228, g98: 228, b98: 228,
                c50: 0.12, c85: 0.22,
                wbConfidence: 0.7,
                brightNeutralFrac: 0.04,
                darkFrac: 0.38,
                skyCoolFrac: 0.02,
                upperHalfMeanY: 96,
                lowerHalfMeanY: 70,
                centerMeanY: y50
            )
            let res = AutoGrade.solve(frames: [(index: 0, stats: s)], isGrey: false, flavor: .pakon)[0]!
            y50Results.append(res)
        }
        for i in 1..<y50Results.count {
            let dB = abs(y50Results[i].brightness - y50Results[i - 1].brightness)
            let dC = abs(y50Results[i].contrast - y50Results[i - 1].contrast)
            #expect(dB <= 25, "y50 step \(y50Steps[i - 1])->\(y50Steps[i]) jumped brightness by \(dB)")
            #expect(dC <= 25, "y50 step \(y50Steps[i - 1])->\(y50Steps[i]) jumped contrast by \(dC)")
        }
    }
}
