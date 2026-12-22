import Foundation
import PakonImageCore

public enum SlideAutoGrade {
    public struct CPFilterReading: Equatable, Hashable, Codable, Sendable {
        public var cyan: Int
        public var magenta: Int
        public var yellow: Int

        public init(cyan: Int = 0, magenta: Int = 0, yellow: Int = 0) {
            self.cyan = cyan
            self.magenta = magenta
            self.yellow = yellow
        }

        public var isNeutral: Bool {
            cyan == 0 && magenta == 0 && yellow == 0
        }

        public var formatted: String {
            var parts: [String] = []
            if cyan != 0 { parts.append(String(format: "%+dC", cyan)) }
            if magenta != 0 { parts.append(String(format: "%+dM", magenta)) }
            if yellow != 0 { parts.append(String(format: "%+dY", yellow)) }
            return parts.isEmpty ? "CP Neutral" : "CP " + parts.joined(separator: " / ")
        }
    }

    public static func solve(
        image: ImageU8,
        moodMode: AutoGrade.MoodMode = .natural,
        scope: AutoGrade.AutoGradeScope = .all,
        filmPhysics: AutoGrade.FilmPhysicsInput? = nil,
        tasteBias: AutoGrade.TasteBias? = nil,
        semanticContext: AutoGrade.SemanticFrameContext? = nil
    ) -> AutoGrade.AutoGradeResultV2 {
        let stats = AutoGrade.analyze(image: image)
        return solve(
            stats: stats,
            moodMode: moodMode,
            scope: scope,
            filmPhysics: filmPhysics,
            tasteBias: tasteBias,
            semanticContext: semanticContext
        )
    }

    public static func solve(
        stats: AutoGrade.FrameStats,
        moodMode: AutoGrade.MoodMode = .natural,
        scope: AutoGrade.AutoGradeScope = .all,
        filmPhysics: AutoGrade.FilmPhysicsInput? = nil,
        tasteBias: AutoGrade.TasteBias? = nil,
        semanticContext: AutoGrade.SemanticFrameContext? = nil
    ) -> AutoGrade.AutoGradeResultV2 {
        let scene = AutoGrade.understandScene(stats)
        let hasSkin = (semanticContext?.hasFaces == true) || (stats.warmSubjectFrac >= 0.08)

        // Subtractive aging / UV veil detection:
        // Slides frequently exhibit cyan/UV shadow-highlight shifts, magenta dye shift, and lifted faded Dmax.
        let globalCastMag = max(abs(stats.castR), max(abs(stats.castG), abs(stats.castB)))
        let crossoverDiffR = stats.highlightCastR - stats.shadowCastR
        let crossoverDiffG = stats.highlightCastG - stats.shadowCastG
        let crossoverDiffB = stats.highlightCastB - stats.shadowCastB
        let crossoverMag = max(abs(crossoverDiffR), max(abs(crossoverDiffG), abs(crossoverDiffB)))
        let uvCyanCast = max(0.0, (stats.castB + stats.castG) * 0.5 - stats.castR)
        let magentaDyeShift = max(0.0, (stats.castR + stats.castB) * 0.5 - stats.castG)
        let fadedDmax = min(1.0, max(0.0, (stats.y02 - 14.0) / 36.0))
        let filmAgingScore = min(
            1.0,
            max(0.0, (uvCyanCast * 5.2 + magentaDyeShift * 4.5 + crossoverMag * 2.8 + fadedDmax * 0.45))
        )

        // Mood-respecting CP filtration adaptation.
        // Separate CCT (R<->B) vs Tint (G<->M) axes so golden-hour / twilight slides retain atmosphere.
        let cctScale = moodMode.cctAdaptationFactor
        let tintScale = moodMode.tintAdaptationFactor
        let skinBoost = hasSkin ? 1.08 : 1.0
        let confidenceDamp = 0.35 + 0.65 * stats.wbConfidence
        let baseDamp = 0.62 * confidenceDamp * skinBoost

        // Orthogonal decomposition into warm-cool (R - B) and green-magenta (G - (R+B)/2)
        let rawRB = (stats.castR - stats.castB) * 0.5
        let rawGM = stats.castG - (stats.castR + stats.castB) * 0.5
        let adjRB = rawRB * baseDamp * cctScale
        let adjGM = rawGM * baseDamp * tintScale

        let effCastR = adjRB - adjGM * 0.5
        let effCastG = adjGM
        let effCastB = -adjRB - adjGM * 0.5

        // Convert applied correction into Kodak-style subtractive CP filtration units:
        // Too much B -> +Y filter; too much G -> +M filter; too much R -> +C filter.
        let cpReading = computeCPReading(corrR: -effCastR, corrG: -effCastG, corrB: -effCastB)

        let includeColor = (scope == .all || scope == .colorOnly || scope == .wbOnly)
        let includeCrossover = (scope == .all || scope == .crossoverOnly)
        let includeTone = (scope == .all || scope == .toneOnly)

        var red: Int32 = 0
        var green: Int32 = 0
        var blue: Int32 = 0
        var saturation: Int32 = 0
        if includeColor {
            let rgb = snapZeroCenteredRGB(
                -effCastR * 820.0 + (tasteBias?.redOffset ?? 0.0),
                -effCastG * 820.0 + (tasteBias?.greenOffset ?? 0.0),
                -effCastB * 820.0 + (tasteBias?.blueOffset ?? 0.0),
                limit: 110,
                deadzone: 6.0
            )
            red = rgb.0
            green = rgb.1
            blue = rgb.2

            // Preserve original reversal saturation! Only nudge faded archival slides (+1).
            if scope == .all || scope == .colorOnly {
                let rawSat: Int32 = stats.c85 < 0.20 ? 1 : 0
                let biasedSat = rawSat + Int32((tasteBias?.saturationOffset ?? 0.0).rounded())
                saturation = min(max(biasedSat, -2), 2)
            }
        }

        // Subtle crossover compensation (UV/highlight cast & aged shadow shift).
        var hiRGB: (Int32, Int32, Int32) = (0, 0, 0)
        var shRGB: (Int32, Int32, Int32) = (0, 0, 0)
        var crossoverCorrected = false
        if includeCrossover {
            let hiConf = stats.highlightWbConfidence * tintScale
            let hiResR = (stats.highlightCastR - effCastR) * hiConf * 0.55
            let hiResG = (stats.highlightCastG - effCastG) * hiConf * 0.55
            let hiResB = (stats.highlightCastB - effCastB) * hiConf * 0.55
            hiRGB = snapZeroCenteredRGB(
                -hiResR * 1350.0 + (tasteBias?.highlightRedOffset ?? 0.0),
                -hiResG * 1350.0 + (tasteBias?.highlightGreenOffset ?? 0.0),
                -hiResB * 1350.0 + (tasteBias?.highlightBlueOffset ?? 0.0),
                limit: 60,
                deadzone: 6.0
            )

            let shConf = stats.shadowWbConfidence * cctScale
            let shResR = (stats.shadowCastR - effCastR) * shConf * 0.42
            let shResG = (stats.shadowCastG - effCastG) * shConf * 0.42
            let shResB = (stats.shadowCastB - effCastB) * shConf * 0.42
            shRGB = snapZeroCenteredRGB(
                -shResR * 700.0 + (tasteBias?.shadowRedOffset ?? 0.0),
                -shResG * 700.0 + (tasteBias?.shadowGreenOffset ?? 0.0),
                -shResB * 700.0 + (tasteBias?.shadowBlueOffset ?? 0.0),
                limit: 55,
                deadzone: 6.0
            )

            crossoverCorrected = (hiRGB != (0, 0, 0)) || (shRGB != (0, 0, 0))
        }

        // Conservative tonal correction preserving reversal contrast & deep Dmax.
        var brightness: Int32 = 0
        var contrast: Int32 = 0
        var lights: Int32 = 0
        var darks: Int32 = 0
        var whites: Int32 = 0
        var blacks: Int32 = 0
        var evShift = 0.0
        let dmaxAlreadyDeep = stats.y02 <= 12.0

        if includeTone {
            let toneDamp = moodMode == .exactMatch ? 0.0 : (moodMode == .preserveMood ? 0.55 : 0.85)
            let span = max(24.0, stats.y98 - stats.y02)

            // Minimal contrast adjustment: slides already carry projection contrast!
            var rawContrast = 0.0
            if span < 185.0 {
                // Gently rescue faded/veiled reversal film without crushing blacks.
                rawContrast = min(45.0, (195.0 - span) * 0.55) * toneDamp
            } else if stats.y02 <= 3.0 && stats.y98 >= 252.0 {
                // Slightly ease harsh high-contrast projection scans.
                rawContrast = -20.0 * toneDamp
            }
            rawContrast += (tasteBias?.contrastOffset ?? 0.0)
            contrast = snapTo5(min(max(rawContrast, -35.0), 50.0), deadzone: 6.0, range: -35...50)

            // Conservative density (brightness) centered gently without blowing delicate slide highlights.
            let sumSpecial = scene.highKeyWeight + scene.backlitWeight + scene.lowKeyWeight
            let wStd = max(0.0, 1.0 - sumSpecial)
            let totalW = max(sumSpecial + wStd, 1e-9)
            let targetMid = (162.0 * scene.highKeyWeight
                + 136.0 * scene.backlitWeight
                + 104.0 * scene.lowKeyWeight
                + 132.0 * wStd) / totalW
            var rawBright = 1.6 * log10(targetMid / max(stats.y50, 20.0)) * 320.0 * toneDamp
            let highlightHeadroom = 1.6 * log10(242.0 / max(stats.y95, 28.0)) * 320.0
            rawBright = min(rawBright, highlightHeadroom + 8.0)
            if rawBright < 0.0 && dmaxAlreadyDeep {
                // Do not bury rich slide shadows further.
                rawBright *= 0.40
            }
            rawBright += (tasteBias?.brightnessOffset ?? 0.0)
            brightness = snapTo5(min(max(rawBright, -85.0), 85.0), deadzone: 8.0, range: -85...85)
            evShift = log2(max(targetMid, 8.0) / max(stats.y50, 8.0)) * toneDamp * 0.5

            let postY95 = min(max(stats.y95 + Double(brightness) * 0.14, 1.0), 255.0)
            let postY98 = min(max(stats.y98 + Double(brightness) * 0.12, 1.0), 255.0)
            let postY02 = min(max(stats.y02 + Double(brightness) * 0.08, 1.0), 254.0)

            // Protect delicate slide highlights first (reversal film has no highlight shoulder).
            var rawLights = 0.0
            if postY95 > 232.0 || postY98 > 243.0 {
                rawLights = -(max(0.0, postY95 - 230.0) * 2.2 + max(0.0, postY98 - 242.0) * 2.8) * max(toneDamp, 0.4)
            } else if postY95 < 200.0 && span < 185.0 {
                rawLights = min(35.0, (206.0 - postY95) * 0.8) * toneDamp
            }
            rawLights += (tasteBias?.lightsOffset ?? 0.0)
            lights = snapTo5(min(max(rawLights, -110.0), 50.0), deadzone: 5.0, range: -110...50)

            var rawWhites = 0.0
            if postY98 > 241.0 {
                rawWhites = -min(90.0, (postY98 - 239.0) * 4.5) * max(toneDamp, 0.4)
            } else if postY98 < 220.0 && span < 190.0 {
                rawWhites = min(40.0, (226.0 - postY98) * 1.1) * toneDamp
            }
            rawWhites += (tasteBias?.whitesOffset ?? 0.0)
            whites = snapTo5(min(max(rawWhites, -90.0), 45.0), deadzone: 5.0, range: -90...45)

            // Dmax protection: never wash out deep slide blacks, only gently open crushed shadow detail or anchor faded haze.
            var rawDarks = 0.0
            if stats.y05 < 10.0 && stats.y25 < 44.0 {
                rawDarks = min(35.0, (48.0 - stats.y25) * 0.7) * toneDamp
            } else if postY02 > 22.0 {
                rawDarks = -min(40.0, (postY02 - 18.0) * 1.4) * toneDamp
            }
            rawDarks += (tasteBias?.darksOffset ?? 0.0)
            darks = snapTo5(min(max(rawDarks, -60.0), 45.0), deadzone: 5.0, range: -60...45)

            var rawBlacks = 0.0
            if dmaxAlreadyDeep {
                // Keep rich Dmax intact; tiny safety lift only if truly crushed at <= 2.
                rawBlacks = stats.y02 <= 2.0 ? 15.0 * toneDamp : 0.0
            } else if postY02 > 22.0 {
                rawBlacks = -min(55.0, (postY02 - 18.0) * 1.8) * toneDamp
            }
            rawBlacks += (tasteBias?.blacksOffset ?? 0.0)
            blacks = snapTo5(
                min(max(rawBlacks, dmaxAlreadyDeep ? -10.0 : -60.0), 35.0),
                deadzone: 5.0,
                range: (dmaxAlreadyDeep ? -10 : -60)...35
            )
        }

        let result = AutoGrade.Result(
            red: red,
            green: green,
            blue: blue,
            brightness: brightness,
            contrast: contrast,
            saturation: saturation,
            lights: lights,
            darks: darks,
            whites: whites,
            blacks: blacks,
            highlightRed: hiRGB.0,
            highlightGreen: hiRGB.1,
            highlightBlue: hiRGB.2,
            shadowRed: shRGB.0,
            shadowGreen: shRGB.1,
            shadowBlue: shRGB.2
        )

        let dmaxNote = dmaxAlreadyDeep ? "Dmax preserved" : (stats.y02 > 22.0 ? "faded Dmax anchored" : "Dmax balanced")
        let summary = "Slide \(cpReading.formatted) · \(dmaxNote)"
        let cctEstimate = estimateCCTKelvin(castR: stats.castR, castB: stats.castB)

        var detailLines: [String] = [
            "Filtration: \(cpReading.formatted) (mood: \(moodMode.displayName))",
            "Slide Dmax Y02: \(Int(stats.y02.rounded())) · Highlights Y98: \(Int(stats.y98.rounded()))",
        ]
        if filmAgingScore > 0.25 {
            var agingKinds: [String] = []
            if uvCyanCast > 0.025 { agingKinds.append("UV/cyan veil") }
            if magentaDyeShift > 0.025 { agingKinds.append("magenta dye shift") }
            if fadedDmax > 0.25 { agingKinds.append("lifted Dmax") }
            let kindText = agingKinds.isEmpty ? "mild aging cast" : agingKinds.joined(separator: ", ")
            detailLines.append(String(format: "Aging detected: %.0f%% (%@)", filmAgingScore * 100.0, kindText))
        }
        if let stock = filmPhysics?.filmStockName, !stock.isEmpty {
            detailLines.append("Stock: \(stock) (reversal)")
        }

        var tags = ["slide", "reversal", "dmax-safe"]
        if !cpReading.isNeutral { tags.append("cp-balanced") }
        if filmAgingScore > 0.35 { tags.append("aged-slide") }
        if crossoverCorrected { tags.append("crossover") }
        if hasSkin { tags.append("skin-safe") }

        let diagnosis = AutoGrade.AutoGradeDiagnosis(
            summary: summary,
            exposureNote: "Reversal exposure \(String(format: "%+.2f EV", evShift)) (conservative highlight guard)",
            illuminantNote: "\(cpReading.formatted) · \(moodMode.displayName) adaptation",
            crossoverNote: crossoverCorrected ? "Subtle highlight/shadow crossover tamed" : nil,
            skinNote: hasSkin ? "Warm subject/skin preserved" : nil,
            stockNote: filmPhysics?.filmStockName ?? "Color Reversal / Slide",
            detailLines: detailLines,
            tags: tags,
            confidence: min(0.95, max(0.35, 0.50 + 0.45 * stats.wbConfidence - 0.12 * min(1.0, globalCastMag * 4.0))),
            estimatedEVShift: (evShift * 100.0).rounded() / 100.0,
            estimatedCCTKelvin: cctEstimate,
            skinProtected: hasSkin,
            filmAgingScore: (filmAgingScore * 100.0).rounded() / 100.0,
            crossoverCorrected: crossoverCorrected
        )

        return AutoGrade.AutoGradeResultV2(result: result, labLook: .none, diagnosis: diagnosis)
    }

    public static func solveBatch(
        frames: [(index: Int, stats: AutoGrade.FrameStats)],
        moodMode: AutoGrade.MoodMode = .natural,
        scope: AutoGrade.AutoGradeScope = .all,
        filmPhysics: AutoGrade.FilmPhysicsInput? = nil,
        tasteBias: AutoGrade.TasteBias? = nil
    ) -> [Int: AutoGrade.AutoGradeResultV2] {
        guard !frames.isEmpty else { return [:] }
        var out: [Int: AutoGrade.AutoGradeResultV2] = [:]
        out.reserveCapacity(frames.count)
        for item in frames {
            out[item.index] = solve(
                stats: item.stats,
                moodMode: moodMode,
                scope: scope,
                filmPhysics: filmPhysics,
                tasteBias: tasteBias
            )
        }
        return out
    }

    /// Computes subtractive CP filtration units from the applied additive correction.
    /// Negative red correction (removing red) corresponds to +C; removing green -> +M; removing blue -> +Y.
    private static func computeCPReading(corrR: Double, corrG: Double, corrB: Double) -> CPFilterReading {
        let scale = 42.0
        let rawC = -corrR * scale
        let rawM = -corrG * scale
        let rawY = -corrB * scale
        let base = min(rawC, min(rawM, rawY))
        let c = Int((rawC - base).rounded())
        let m = Int((rawM - base).rounded())
        let y = Int((rawY - base).rounded())
        return CPFilterReading(
            cyan: c >= 1 ? min(c, 25) : 0,
            magenta: m >= 1 ? min(m, 25) : 0,
            yellow: y >= 1 ? min(y, 25) : 0
        )
    }

    private static func estimateCCTKelvin(castR: Double, castB: Double) -> Double {
        let rb = castR - castB
        // Positive R-B (warm) corresponds to lower Kelvin; cool (negative) to higher Kelvin.
        let kelvin = 5500.0 - rb * 14_000.0
        return min(max(kelvin.rounded(), 2200.0), 12_000.0)
    }

    private static func snapTo5(_ value: Double, deadzone: Double, range: ClosedRange<Int32>) -> Int32 {
        if abs(value) < deadzone { return 0 }
        let snapped = Int32((value / 5.0).rounded()) * 5
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    private static func snapZeroCenteredRGB(
        _ r: Double,
        _ g: Double,
        _ b: Double,
        limit: Int32,
        deadzone: Double
    ) -> (Int32, Int32, Int32) {
        let mean = (r + g + b) / 3.0
        let cr = min(max(r - mean, Double(-limit)), Double(limit))
        let cg = min(max(g - mean, Double(-limit)), Double(limit))
        let cb = min(max(b - mean, Double(-limit)), Double(limit))

        let mean2 = (cr + cg + cb) / 3.0
        let zr = cr - mean2
        let zg = cg - mean2
        let zb = cb - mean2

        if max(abs(zr), max(abs(zg), abs(zb))) < deadzone {
            return (0, 0, 0)
        }

        let raw = [zr, zg, zb]
        var snapped: [Int32] = raw.map { v in
            let s = Int32((v / 5.0).rounded()) * 5
            return min(max(s, -limit), limit)
        }

        var sum = snapped[0] + snapped[1] + snapped[2]
        var guardCount = 0
        while sum != 0 && guardCount < 16 {
            guardCount += 1
            let step: Int32 = sum > 0 ? -5 : 5
            var bestIdx = -1
            var bestScore = -Double.infinity
            for i in 0..<3 {
                let candidate = snapped[i] + step
                if candidate < -limit || candidate > limit { continue }
                let residual = Double(snapped[i]) - raw[i]
                let score = (step < 0) ? residual : -residual
                if score > bestScore {
                    bestScore = score
                    bestIdx = i
                }
            }
            guard bestIdx >= 0 else { break }
            snapped[bestIdx] += step
            sum += step
        }

        return (snapped[0], snapped[1], snapped[2])
    }
}
