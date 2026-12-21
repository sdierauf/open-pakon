import Foundation
import PakonImageCore

public struct BWZoneMetrics: Equatable, Hashable, Codable, Sendable {
    /// Coverage fraction `[0, 1]` for Zones 0–II (deep black & barely textured shadow, luma 0..63).
    public var zone0ToII: Double
    /// Coverage fraction `[0, 1]` for Zones III–IV (textured shadows & dark values, luma 64..114).
    public var zoneIIIToIV: Double
    /// Coverage fraction `[0, 1]` for Zone V (middle grey, luma 115..140).
    public var zoneV: Double
    /// Coverage fraction `[0, 1]` for Zones VI–VII (textured light values & bright skin, luma 141..198).
    public var zoneVIToVII: Double
    /// Coverage fraction `[0, 1]` for Zones VIII–X (delicate highlights & specular white, luma 199..255).
    public var zoneVIIIToX: Double

    /// Estimated anchor luminances on the 0..255 scale.
    public var zoneILuma: Double
    public var zoneIIILuma: Double
    public var zoneVLuma: Double
    public var zoneVIIILuma: Double

    /// Estimated usable tonal spread in photographic stops/zones (`0...10`).
    public var dynamicRangeZones: Double

    public init(
        zone0ToII: Double = 0,
        zoneIIIToIV: Double = 0,
        zoneV: Double = 0,
        zoneVIToVII: Double = 0,
        zoneVIIIToX: Double = 0,
        zoneILuma: Double = 0,
        zoneIIILuma: Double = 64,
        zoneVLuma: Double = 128,
        zoneVIIILuma: Double = 224,
        dynamicRangeZones: Double = 0
    ) {
        self.zone0ToII = zone0ToII
        self.zoneIIIToIV = zoneIIIToIV
        self.zoneV = zoneV
        self.zoneVIToVII = zoneVIToVII
        self.zoneVIIIToX = zoneVIIIToX
        self.zoneILuma = zoneILuma
        self.zoneIIILuma = zoneIIILuma
        self.zoneVLuma = zoneVLuma
        self.zoneVIIILuma = zoneVIIILuma
        self.dynamicRangeZones = dynamicRangeZones
    }

    public static func compute(from image: ImageU8) -> BWZoneMetrics {
        let rows = image.rows
        let cols = image.cols
        let ch = image.channels
        guard rows > 0, cols > 0, ch > 0, image.data.count >= rows * cols * ch else {
            return BWZoneMetrics()
        }

        let insetX = min(cols / 4, Int((Double(cols) * 0.06).rounded()))
        let insetY = min(rows / 4, Int((Double(rows) * 0.06).rounded()))
        let x0 = insetX
        let x1 = max(x0 + 1, cols - insetX)
        let y0 = insetY
        let y1 = max(y0 + 1, rows - insetY)
        let strideStep = ((x1 - x0) * (y1 - y0) > 120_000) ? 2 : 1

        var hist = [Int](repeating: 0, count: 256)
        var z02 = 0
        var z34 = 0
        var z5 = 0
        var z67 = 0
        var z810 = 0
        var total = 0

        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var y = y0
            while y < y1 {
                let rowOff = y * cols * ch
                var x = x0
                while x < x1 {
                    let off = rowOff + x * ch
                    let luma: Int
                    if ch >= 3 {
                        let r = Int(ptr[off])
                        let g = Int(ptr[off + 1])
                        let b = Int(ptr[off + 2])
                        luma = min(255, (54 * r + 183 * g + 19 * b) >> 8)
                    } else {
                        luma = Int(ptr[off])
                    }
                    hist[luma] += 1
                    if luma <= 63 {
                        z02 += 1
                    } else if luma <= 114 {
                        z34 += 1
                    } else if luma <= 140 {
                        z5 += 1
                    } else if luma <= 198 {
                        z67 += 1
                    } else {
                        z810 += 1
                    }
                    total += 1
                    x += strideStep
                }
                y += strideStep
            }
        }

        guard total > 0 else { return BWZoneMetrics() }
        let inv = 1.0 / Double(total)
        let zI = percentile(hist: hist, total: total, pct: 2.0)
        let zIII = percentile(hist: hist, total: total, pct: 12.0)
        let zV = percentile(hist: hist, total: total, pct: 50.0)
        let zVIII = percentile(hist: hist, total: total, pct: 95.0)
        let span = max(0.0, percentile(hist: hist, total: total, pct: 98.0) - zI)

        return BWZoneMetrics(
            zone0ToII: Double(z02) * inv,
            zoneIIIToIV: Double(z34) * inv,
            zoneV: Double(z5) * inv,
            zoneVIToVII: Double(z67) * inv,
            zoneVIIIToX: Double(z810) * inv,
            zoneILuma: zI,
            zoneIIILuma: zIII,
            zoneVLuma: zV,
            zoneVIIILuma: zVIII,
            dynamicRangeZones: min(10.0, max(0.0, (span / 255.0) * 10.0))
        )
    }

    public static func compute(from stats: AutoGrade.FrameStats) -> BWZoneMetrics {
        let anchors: [(y: Double, p: Double)] = [
            (0.0, 0.0),
            (max(0.0, stats.y01), 0.01),
            (max(stats.y01, stats.y02), 0.02),
            (max(stats.y02, stats.y05), 0.05),
            (max(stats.y05, stats.y10), 0.10),
            (max(stats.y10, stats.y25), 0.25),
            (max(stats.y25, stats.y50), 0.50),
            (max(stats.y50, stats.y75), 0.75),
            (max(stats.y75, stats.y90), 0.90),
            (max(stats.y90, stats.y95), 0.95),
            (max(stats.y95, stats.y98), 0.98),
            (max(stats.y98, stats.y99), 0.99),
            (255.0, 1.0),
        ]

        func cdf(at luma: Double) -> Double {
            if luma <= 0 { return 0 }
            if luma >= 255 { return 1 }
            var i = 0
            while i < anchors.count - 1 {
                let a = anchors[i]
                let b = anchors[i + 1]
                if luma <= b.y {
                    let dy = b.y - a.y
                    if dy <= 1e-6 { return b.p }
                    let frac = min(max((luma - a.y) / dy, 0.0), 1.0)
                    return a.p + frac * (b.p - a.p)
                }
                i += 1
            }
            return 1.0
        }

        let c63 = cdf(at: 63.5)
        let c114 = max(c63, cdf(at: 114.5))
        let c140 = max(c114, cdf(at: 140.5))
        let c198 = max(c140, cdf(at: 198.5))
        let zIII = stats.y10 + (2.0 / 15.0) * (stats.y25 - stats.y10)
        let span = max(0.0, stats.y98 - stats.y02)

        return BWZoneMetrics(
            zone0ToII: c63,
            zoneIIIToIV: c114 - c63,
            zoneV: c140 - c114,
            zoneVIToVII: c198 - c140,
            zoneVIIIToX: max(0.0, 1.0 - c198),
            zoneILuma: stats.y02,
            zoneIIILuma: zIII,
            zoneVLuma: stats.y50,
            zoneVIIILuma: stats.y95,
            dynamicRangeZones: min(10.0, max(0.0, (span / 255.0) * 10.0))
        )
    }

    public var formattedCoverage: String {
        let z02 = Int((zone0ToII * 100.0).rounded())
        let z34 = Int((zoneIIIToIV * 100.0).rounded())
        let z5 = Int((zoneV * 100.0).rounded())
        let z67 = Int((zoneVIToVII * 100.0).rounded())
        let z810 = Int((zoneVIIIToX * 100.0).rounded())
        return "Zones 0–II: \(z02)% · III–IV: \(z34)% · V: \(z5)% · VI–VII: \(z67)% · VIII–X: \(z810)%"
    }

    private static func percentile(hist: [Int], total: Int, pct: Double) -> Double {
        let clamped = min(max(pct, 0.0), 100.0)
        let target = clamped / 100.0 * Double(total - 1)
        let loRank = Int(floor(target))
        let hiRank = min(total - 1, loRank + 1)
        let frac = target - Double(loRank)

        var cum = 0
        var loVal = 0
        var hiVal = 0
        var gotLo = false
        for v in 0..<hist.count {
            let c = hist[v]
            guard c > 0 else { continue }
            cum += c
            if !gotLo && cum > loRank {
                loVal = v
                gotLo = true
            }
            if cum > hiRank {
                hiVal = v
                break
            }
        }
        return Double(loVal) + frac * Double(hiVal - loVal)
    }
}

public enum BWZoneSystem {
    private struct GradeSpec {
        let baseContrast: Double
        let targetSpan: Double
        let minContrast: Double
        let maxContrast: Double
        let zoneIIITarget: Double
        let zoneVTarget: Double
        let zoneVIIITarget: Double
        let whitePointTarget: Double
        let blackPointTarget: Double
        let lightsBias: Double
        let darksBias: Double
        let whitesBias: Double
        let blacksBias: Double
        let brightGain: Double
    }

    private static func spec(for grade: BWGrade) -> GradeSpec {
        switch grade {
        case .soft15:
            return GradeSpec(
                baseContrast: -35.0,
                targetSpan: 212.0,
                minContrast: -95.0,
                maxContrast: 90.0,
                zoneIIITarget: 66.0,
                zoneVTarget: 132.0,
                zoneVIIITarget: 216.0,
                whitePointTarget: 228.0,
                blackPointTarget: 18.0,
                lightsBias: -24.0,
                darksBias: 32.0,
                whitesBias: -22.0,
                blacksBias: 24.0,
                brightGain: 455.0
            )
        case .classic25:
            return GradeSpec(
                baseContrast: 42.0,
                targetSpan: 238.0,
                minContrast: -60.0,
                maxContrast: 190.0,
                zoneIIITarget: 52.0,
                zoneVTarget: 128.0,
                zoneVIIITarget: 226.0,
                whitePointTarget: 236.0,
                blackPointTarget: 10.0,
                lightsBias: -10.0,
                darksBias: -4.0,
                whitesBias: 0.0,
                blacksBias: -10.0,
                brightGain: 475.0
            )
        case .punch35:
            return GradeSpec(
                baseContrast: 130.0,
                targetSpan: 252.0,
                minContrast: 10.0,
                maxContrast: 265.0,
                zoneIIITarget: 38.0,
                zoneVTarget: 124.0,
                zoneVIIITarget: 234.0,
                whitePointTarget: 242.0,
                blackPointTarget: 5.0,
                lightsBias: 16.0,
                darksBias: -36.0,
                whitesBias: 34.0,
                blacksBias: -42.0,
                brightGain: 485.0
            )
        case .highKey:
            return GradeSpec(
                baseContrast: -12.0,
                targetSpan: 204.0,
                minContrast: -80.0,
                maxContrast: 115.0,
                zoneIIITarget: 80.0,
                zoneVTarget: 158.0,
                zoneVIIITarget: 236.0,
                whitePointTarget: 244.0,
                blackPointTarget: 22.0,
                lightsBias: 30.0,
                darksBias: 54.0,
                whitesBias: 20.0,
                blacksBias: 36.0,
                brightGain: 505.0
            )
        case .seleniumSplit:
            return GradeSpec(
                baseContrast: 86.0,
                targetSpan: 248.0,
                minContrast: -25.0,
                maxContrast: 230.0,
                zoneIIITarget: 44.0,
                zoneVTarget: 130.0,
                zoneVIIITarget: 229.0,
                whitePointTarget: 239.0,
                blackPointTarget: 7.0,
                lightsBias: -6.0,
                darksBias: -18.0,
                whitesBias: 12.0,
                blacksBias: -28.0,
                brightGain: 480.0
            )
        }
    }

    /// Suggested print toning hint for the chosen B&W grade.
    /// Selenium split suggests `Tone.cold` without ever mutating RGB sliders.
    public static func recommendedTone(for grade: BWGrade) -> Tone {
        switch grade {
        case .seleniumSplit:
            return .cold
        case .soft15, .classic25, .punch35, .highKey:
            return .none
        }
    }

    public static func solve(
        image: ImageU8,
        grade: BWGrade = .classic25,
        moodMode: AutoGrade.MoodMode = .natural,
        scope: AutoGrade.AutoGradeScope = .all,
        tasteBias: AutoGrade.TasteBias? = nil
    ) -> AutoGrade.AutoGradeResultV2 {
        let stats = AutoGrade.analyze(image: image)
        let metrics = BWZoneMetrics.compute(from: image)
        return solve(
            stats: stats,
            grade: grade,
            moodMode: moodMode,
            scope: scope,
            tasteBias: tasteBias,
            zoneMetrics: metrics
        )
    }

    public static func solve(
        stats: AutoGrade.FrameStats,
        grade: BWGrade = .classic25,
        moodMode: AutoGrade.MoodMode = .natural,
        scope: AutoGrade.AutoGradeScope = .all,
        tasteBias: AutoGrade.TasteBias? = nil,
        zoneMetrics providedMetrics: BWZoneMetrics? = nil
    ) -> AutoGrade.AutoGradeResultV2 {
        let metrics = providedMetrics ?? BWZoneMetrics.compute(from: stats)
        let hintTone = recommendedTone(for: grade)

        // Color-only / WB / Crossover scopes do not touch monochrome tone controls.
        guard scope == .all || scope == .toneOnly else {
            var tags = ["bw", "zone-system", grade.rawValue]
            if hintTone == .cold { tags.append("tone:cold") }
            let diag = AutoGrade.AutoGradeDiagnosis(
                summary: "Zone System skipped (\(scope.displayName) scope) · \(grade.displayName)",
                exposureNote: "No tonal edits applied for \(scope.displayName.lowercased()) scope",
                stockNote: grade == .seleniumSplit ? "\(grade.displayName) · Tone.cold hint" : grade.displayName,
                detailLines: [metrics.formattedCoverage],
                tags: tags,
                confidence: 0.9,
                estimatedEVShift: 0.0,
                skinProtected: false,
                filmAgingScore: 0.0,
                crossoverCorrected: false
            )
            return AutoGrade.AutoGradeResultV2(result: AutoGrade.Result(), labLook: .none, diagnosis: diag)
        }

        let sp = spec(for: grade)
        let scene = AutoGrade.understandScene(stats)
        let moodDamp: Double
        switch moodMode {
        case .neutral: moodDamp = 1.0
        case .natural: moodDamp = 0.88
        case .preserveMood: moodDamp = 0.62
        case .exactMatch: moodDamp = 0.0
        }

        let span = max(20.0, stats.y98 - stats.y02)
        let spanStretch = (span < sp.targetSpan)
            ? ((sp.targetSpan / span) - 1.0) * 420.0 * moodDamp
            : 0.0

        var rawContrast = sp.baseContrast + spanStretch * scene.contrastScale
        if grade != .punch35 && grade != .seleniumSplit && stats.y02 <= 3.0 && stats.y98 >= 253.0 {
            rawContrast = min(rawContrast, sp.baseContrast * 0.65)
        }
        if let maxCap = scene.maxContrastCap, grade != .punch35 {
            rawContrast = min(rawContrast, max(sp.baseContrast, maxCap + 35.0))
        }
        rawContrast += (tasteBias?.contrastOffset ?? 0.0)
        let contrast = snapTo5(
            min(max(rawContrast, sp.minContrast), sp.maxContrast),
            deadzone: 4.0,
            range: Int32(sp.minContrast)...Int32(sp.maxContrast)
        )

        let slopeApprox = 1.0 + 0.65 * (Double(contrast) / 2000.0)
        let estZ1 = min(max(124.0 + (metrics.zoneILuma - 124.0) * slopeApprox, 1.0), 254.0)
        let estZ3 = min(max(124.0 + (metrics.zoneIIILuma - 124.0) * slopeApprox, 2.0), 254.0)
        let estZ5 = min(max(124.0 + (metrics.zoneVLuma - 124.0) * slopeApprox, 4.0), 250.0)
        let estZ8 = min(max(124.0 + (metrics.zoneVIIILuma - 124.0) * slopeApprox, 4.0), 255.0)
        let estY98 = min(max(124.0 + (stats.y98 - 124.0) * slopeApprox, 4.0), 255.0)

        // Exposure placement anchored primarily on Zone V with scene-aware offset.
        let targetV = min(max(sp.zoneVTarget + scene.targetMidOffset * 0.45 * moodDamp, 78.0), 192.0)
        let rawBrightMid = 2.2 * log10(targetV / max(estZ5, 16.0)) * sp.brightGain * max(moodDamp, 0.35)
        let maxSafeBright = 2.2 * log10(246.0 / max(estZ8, 24.0)) * sp.brightGain + 18.0
        var rawBrightness = min(rawBrightMid, maxSafeBright)
        if rawBrightness < 0.0 && estZ1 < 12.0 && grade != .punch35 {
            rawBrightness *= 0.55
        }
        rawBrightness += (tasteBias?.brightnessOffset ?? 0.0)
        let brightness = snapTo5(
            min(max(rawBrightness, -180.0), 240.0),
            deadzone: 6.0,
            range: -180...240
        )

        // Zone III shadow anchor -> Darks
        let postZ3 = min(max(estZ3 + Double(brightness) * 0.14, 1.0), 254.0)
        let rawDarks = sp.darksBias
            + (sp.zoneIIITarget - postZ3) * 1.45 * max(moodDamp, 0.35)
            + scene.darksOffset * 0.35
            + (tasteBias?.darksOffset ?? 0.0)
        let darks = snapTo5(min(max(rawDarks, -200.0), 180.0), deadzone: 5.0, range: -200...180)

        // Zone VIII highlight protection -> Lights
        let postZ8 = min(max(estZ8 + Double(brightness) * 0.16, 1.0), 255.0)
        let postY98 = min(max(estY98 + Double(brightness) * 0.12, 1.0), 255.0)
        let rawLights = sp.lightsBias
            + (sp.zoneVIIITarget - postZ8) * 1.65 * max(moodDamp, 0.35)
            + scene.lightsOffset * 0.35
            + (tasteBias?.lightsOffset ?? 0.0)
        let lights = snapTo5(min(max(rawLights, -220.0), 180.0), deadzone: 5.0, range: -220...180)

        // Endpoints anchored on Zone I/II (Blacks) and Zone IX/X (Whites)
        let postZ1 = min(max(estZ1 + Double(brightness) * 0.08, 1.0), 254.0)
        let rawBlacks = sp.blacksBias
            + (sp.blackPointTarget - postZ1) * 2.8 * max(moodDamp, 0.35)
            + (tasteBias?.blacksOffset ?? 0.0)
        let blacks = snapTo5(min(max(rawBlacks, -180.0), 140.0), deadzone: 5.0, range: -180...140)

        let rawWhites = sp.whitesBias
            + (sp.whitePointTarget - postY98) * 2.4 * max(moodDamp, 0.35)
            + (tasteBias?.whitesOffset ?? 0.0)
        let whites = snapTo5(min(max(rawWhites, -180.0), 150.0), deadzone: 5.0, range: -180...150)

        // Strictly zero ALL color sliders for monochrome prints.
        let result = AutoGrade.Result(
            red: 0,
            green: 0,
            blue: 0,
            brightness: brightness,
            contrast: contrast,
            saturation: 0,
            lights: lights,
            darks: darks,
            whites: whites,
            blacks: blacks,
            highlightRed: 0,
            highlightGreen: 0,
            highlightBlue: 0,
            shadowRed: 0,
            shadowGreen: 0,
            shadowBlue: 0
        )

        let evShift = log2(max(targetV, 8.0) / max(stats.y50, 8.0)) * (moodDamp > 0 ? 1.0 : 0.0)
        let z3Status = abs(postZ3 - sp.zoneIIITarget) < 16.0 ? "Zone III anchored" : (postZ3 < sp.zoneIIITarget ? "Zone III lifted" : "Zone III deepened")
        let z8Status = postZ8 > sp.zoneVIIITarget + 6.0 ? "Zone VIII recovered" : "Zone VIII protected"
        let toneHintSuffix = (hintTone == .cold) ? " · Tone.cold hint" : ""
        let summary = "\(z3Status), \(z8Status) · \(grade.displayName)\(toneHintSuffix)"

        let drText = String(format: "%.1f", metrics.dynamicRangeZones)
        let evText = String(format: "%+.2f EV", evShift)
        var detailLines: [String] = [
            metrics.formattedCoverage,
            "Dynamic range: ~\(drText) zones (Zone I \(Int(metrics.zoneILuma.rounded())), III \(Int(metrics.zoneIIILuma.rounded())), V \(Int(metrics.zoneVLuma.rounded())), VIII \(Int(metrics.zoneVIIILuma.rounded())))",
            "Targets: Zone III \(Int(sp.zoneIIITarget)), Zone V \(Int(targetV)), Zone VIII \(Int(sp.zoneVIIITarget))",
        ]
        if hintTone == .cold {
            detailLines.append("Recommended print tone: Tone.cold (selenium split shadow cool bias)")
        }

        var tags = ["bw", "zone-system", grade.rawValue]
        if hintTone == .cold { tags.append("tone:cold") }
        if metrics.zone0ToII > 0.35 { tags.append("low-key") }
        if metrics.zoneVIIIToX > 0.35 { tags.append("high-key") }

        let diagnosis = AutoGrade.AutoGradeDiagnosis(
            summary: summary,
            exposureNote: "Zone V placement \(evText) (Y50 \(Int(stats.y50.rounded())) → \(Int(targetV.rounded())))",
            illuminantNote: nil,
            crossoverNote: nil,
            skinNote: nil,
            stockNote: hintTone == .cold ? "\(grade.displayName) (recommended tone: cold)" : grade.displayName,
            detailLines: detailLines,
            tags: tags,
            confidence: min(0.96, max(0.55, 0.72 + (metrics.dynamicRangeZones / 40.0))),
            estimatedEVShift: (evShift * 100.0).rounded() / 100.0,
            estimatedCCTKelvin: nil,
            skinProtected: false,
            filmAgingScore: 0.0,
            crossoverCorrected: false
        )

        return AutoGrade.AutoGradeResultV2(result: result, labLook: .none, diagnosis: diagnosis)
    }

    public static func solveBatch(
        frames: [(index: Int, stats: AutoGrade.FrameStats)],
        grade: BWGrade = .classic25,
        moodMode: AutoGrade.MoodMode = .natural,
        scope: AutoGrade.AutoGradeScope = .all,
        tasteBias: AutoGrade.TasteBias? = nil
    ) -> [Int: AutoGrade.AutoGradeResultV2] {
        guard !frames.isEmpty else { return [:] }
        var out: [Int: AutoGrade.AutoGradeResultV2] = [:]
        out.reserveCapacity(frames.count)
        for item in frames {
            out[item.index] = solve(
                stats: item.stats,
                grade: grade,
                moodMode: moodMode,
                scope: scope,
                tasteBias: tasteBias
            )
        }
        return out
    }

    private static func snapTo5(_ value: Double, deadzone: Double, range: ClosedRange<Int32>) -> Int32 {
        if abs(value) < deadzone { return 0 }
        let snapped = Int32((value / 5.0).rounded()) * 5
        return min(max(snapped, range.lowerBound), range.upperBound)
    }
}
