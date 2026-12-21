import Foundation
import PakonImageCore

public enum AutoGrade {
    public enum Flavor: String, CaseIterable, Identifiable, Codable, Sendable {
        case pakon
        case frontier
        case noritsu
        case nlp
        case carmencita
        case ecn2

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .pakon: return "Pakon"
            case .frontier: return "Frontier"
            case .noritsu: return "Noritsu"
            case .nlp: return "NLP"
            case .carmencita: return "Carmencita"
            case .ecn2: return "ECN-2 Cinema"
            }
        }

        public var menuDisplayName: String {
            displayName
        }

        public var labLookKind: LabLookKind {
            switch self {
            case .pakon: return .pakon
            case .frontier: return .frontier
            case .noritsu: return .noritsu
            case .nlp: return .nlp
            case .carmencita: return .carmencita
            case .ecn2: return .ecn2Cinema
            }
        }

        public var subtitle: String {
            switch self {
            case .pakon: return "Clean, punchy modern lab standard — rich color density & creamy highlights"
            case .frontier: return "Fuji SP-3000 punchy contrast & golden-green pop"
            case .noritsu: return "Noritsu HS-1800 airy open shadows & clean peach"
            case .nlp: return "Negative Lab Pro crisp stretch & Auto-Warm"
            case .carmencita: return "Carmencita Film Lab luminous warm editorial"
            case .ecn2: return "Motion picture ECN-2 soft shoulder & balanced teal-warm shadows"
            }
        }

        public static func fromStored(_ raw: String?) -> Flavor {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  let found = Flavor(rawValue: raw) else {
                return .pakon
            }
            return found
        }
    }

    public enum SceneKind: String, Codable, Equatable, Sendable {
        case standard
        case brightCloudOrSnow
        case backlitSilhouette
        case lowKeyShadow
        case flatHazy
    }

    public struct SceneProfile: Equatable, Sendable {
        public var kind: SceneKind
        public var targetMidOffset: Double
        public var targetSpanOffset: Double
        public var contrastScale: Double
        public var maxContrastCap: Double?
        public var lightsOffset: Double
        public var darksOffset: Double

        public init(
            kind: SceneKind,
            targetMidOffset: Double = 0,
            targetSpanOffset: Double = 0,
            contrastScale: Double = 1.0,
            maxContrastCap: Double? = nil,
            lightsOffset: Double = 0,
            darksOffset: Double = 0
        ) {
            self.kind = kind
            self.targetMidOffset = targetMidOffset
            self.targetSpanOffset = targetSpanOffset
            self.contrastScale = contrastScale
            self.maxContrastCap = maxContrastCap
            self.lightsOffset = lightsOffset
            self.darksOffset = darksOffset
        }
    }

    private struct FlavorProfile {
        let targetMid: Double
        let targetWhite: Double
        let targetBlack: Double
        let hiCeiling: Double
        let brightGain: Double
        let warmBias: (r: Double, g: Double, b: Double)
        let highlightBias: (r: Double, g: Double, b: Double)
        let shadowBias: (r: Double, g: Double, b: Double)
        let lightsBias: Double
        let darksBias: Double
        let whitesBias: Double
        let blacksBias: Double
        let targetSpan: Double
        let baseContrastBoost: Double
        let maxContrast: Double
        let baseSaturation: Int32
        let vividSaturationThreshold: Double
        let mutedSaturationThreshold: Double
    }

    private static func profile(for flavor: Flavor) -> FlavorProfile {
        switch flavor {
        case .pakon:
            return FlavorProfile(
                targetMid: 138.0,
                targetWhite: 236.0,
                targetBlack: 9.0,
                hiCeiling: 248.0,
                brightGain: 475.0,
                warmBias: (r: 10.0, g: 2.0, b: -12.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: -2.0, g: 2.0, b: 0.0),
                lightsBias: -10.0,
                darksBias: -8.0,
                whitesBias: 0.0,
                blacksBias: -6.0,
                targetSpan: 240.0,
                baseContrastBoost: 72.0,
                maxContrast: 205.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.44,
                mutedSaturationThreshold: 0.27
            )
        case .frontier:
            return FlavorProfile(
                targetMid: 136.0,
                targetWhite: 238.0,
                targetBlack: 7.0,
                hiCeiling: 250.0,
                brightGain: 470.0,
                warmBias: (r: 8.0, g: 5.0, b: -13.0),
                highlightBias: (r: 2.0, g: 0.0, b: -2.0),
                shadowBias: (r: -5.0, g: 6.0, b: -1.0),
                lightsBias: -14.0,
                darksBias: -14.0,
                whitesBias: 8.0,
                blacksBias: -14.0,
                targetSpan: 246.0,
                baseContrastBoost: 88.0,
                maxContrast: 210.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.48,
                mutedSaturationThreshold: 0.30
            )
        case .noritsu:
            return FlavorProfile(
                targetMid: 141.0,
                targetWhite: 235.0,
                targetBlack: 13.0,
                hiCeiling: 247.0,
                brightGain: 485.0,
                warmBias: (r: 9.0, g: 1.0, b: -10.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: 2.0, g: 1.0, b: -3.0),
                lightsBias: -12.0,
                darksBias: 14.0,
                whitesBias: -6.0,
                blacksBias: 10.0,
                targetSpan: 232.0,
                baseContrastBoost: 36.0,
                maxContrast: 155.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.42,
                mutedSaturationThreshold: 0.23
            )
        case .nlp:
            return FlavorProfile(
                targetMid: 137.0,
                targetWhite: 236.0,
                targetBlack: 8.0,
                hiCeiling: 248.0,
                brightGain: 475.0,
                warmBias: (r: 9.0, g: 2.0, b: -11.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: -2.0, g: 2.0, b: 0.0),
                lightsBias: -12.0,
                darksBias: -10.0,
                whitesBias: 6.0,
                blacksBias: -10.0,
                targetSpan: 242.0,
                baseContrastBoost: 76.0,
                maxContrast: 205.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.45,
                mutedSaturationThreshold: 0.28
            )
        case .carmencita:
            return FlavorProfile(
                targetMid: 143.0,
                targetWhite: 237.0,
                targetBlack: 11.0,
                hiCeiling: 249.0,
                brightGain: 495.0,
                warmBias: (r: 13.0, g: 2.0, b: -15.0),
                highlightBias: (r: 4.0, g: 0.0, b: -4.0),
                shadowBias: (r: 0.0, g: 2.0, b: -2.0),
                lightsBias: -8.0,
                darksBias: 6.0,
                whitesBias: 4.0,
                blacksBias: 4.0,
                targetSpan: 238.0,
                baseContrastBoost: 56.0,
                maxContrast: 190.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.46,
                mutedSaturationThreshold: 0.26
            )
        case .ecn2:
            return FlavorProfile(
                targetMid: 134.0,
                targetWhite: 232.0,
                targetBlack: 10.0,
                hiCeiling: 245.0,
                brightGain: 465.0,
                warmBias: (r: 8.0, g: 1.0, b: -9.0),
                highlightBias: (r: 4.0, g: 0.0, b: -4.0),
                shadowBias: (r: -4.0, g: 2.0, b: 2.0),
                lightsBias: -16.0,
                darksBias: 8.0,
                whitesBias: -8.0,
                blacksBias: 6.0,
                targetSpan: 230.0,
                baseContrastBoost: 42.0,
                maxContrast: 165.0,
                baseSaturation: 1,
                vividSaturationThreshold: 0.44,
                mutedSaturationThreshold: 0.25
            )
        }
    }

    public struct FrameStats: Equatable, Sendable {
        public var y01: Double
        public var y02: Double
        public var y05: Double
        public var y10: Double
        public var y25: Double
        public var y50: Double
        public var y75: Double
        public var y90: Double
        public var y95: Double
        public var y98: Double
        public var y99: Double

        public var r50: Double
        public var g50: Double
        public var b50: Double

        public var r98: Double
        public var g98: Double
        public var b98: Double

        public var c50: Double
        public var c85: Double

        /// Estimated zero-centered log10 color cast (positive = channel is currently too strong).
        public var castR: Double
        public var castG: Double
        public var castB: Double

        /// Confidence in `[0.15, 1.0]` proportional to neutral midtone & highlight coverage.
        public var wbConfidence: Double

        /// Shadow-zone neutral color cast and confidence.
        public var shadowCastR: Double
        public var shadowCastG: Double
        public var shadowCastB: Double
        public var shadowWbConfidence: Double

        /// Highlight-zone neutral color cast and confidence.
        public var highlightCastR: Double
        public var highlightCastG: Double
        public var highlightCastB: Double
        public var highlightWbConfidence: Double

        /// Scene composition fractions.
        public var brightNeutralFrac: Double
        public var darkFrac: Double
        public var skyCoolFrac: Double
        public var warmSubjectFrac: Double
        public var foliageFrac: Double

        /// Spatial luma means for scene understanding.
        public var upperHalfMeanY: Double
        public var lowerHalfMeanY: Double
        public var centerMeanY: Double

        public init(
            y01: Double = 0,
            y02: Double = 0,
            y05: Double = 0,
            y10: Double = 0,
            y25: Double = 0,
            y50: Double = 128,
            y75: Double = 128,
            y90: Double = 255,
            y95: Double = 255,
            y98: Double = 255,
            y99: Double = 255,
            r50: Double = 128,
            g50: Double = 128,
            b50: Double = 128,
            r98: Double = 255,
            g98: Double = 255,
            b98: Double = 255,
            c50: Double = 0,
            c85: Double = 0,
            castR: Double = 0,
            castG: Double = 0,
            castB: Double = 0,
            wbConfidence: Double = 0.15,
            shadowCastR: Double = 0,
            shadowCastG: Double = 0,
            shadowCastB: Double = 0,
            shadowWbConfidence: Double = 0,
            highlightCastR: Double = 0,
            highlightCastG: Double = 0,
            highlightCastB: Double = 0,
            highlightWbConfidence: Double = 0,
            brightNeutralFrac: Double = 0,
            darkFrac: Double = 0,
            skyCoolFrac: Double = 0,
            warmSubjectFrac: Double = 0,
            foliageFrac: Double = 0,
            upperHalfMeanY: Double = 128,
            lowerHalfMeanY: Double = 128,
            centerMeanY: Double = 128
        ) {
            self.y01 = y01
            self.y02 = y02
            self.y05 = y05
            self.y10 = y10
            self.y25 = y25
            self.y50 = y50
            self.y75 = y75
            self.y90 = y90
            self.y95 = y95
            self.y98 = y98
            self.y99 = y99
            self.r50 = r50
            self.g50 = g50
            self.b50 = b50
            self.r98 = r98
            self.g98 = g98
            self.b98 = b98
            self.c50 = c50
            self.c85 = c85
            self.castR = castR
            self.castG = castG
            self.castB = castB
            self.wbConfidence = wbConfidence
            self.shadowCastR = shadowCastR
            self.shadowCastG = shadowCastG
            self.shadowCastB = shadowCastB
            self.shadowWbConfidence = shadowWbConfidence
            self.highlightCastR = highlightCastR
            self.highlightCastG = highlightCastG
            self.highlightCastB = highlightCastB
            self.highlightWbConfidence = highlightWbConfidence
            self.brightNeutralFrac = brightNeutralFrac
            self.darkFrac = darkFrac
            self.skyCoolFrac = skyCoolFrac
            self.warmSubjectFrac = warmSubjectFrac
            self.foliageFrac = foliageFrac
            self.upperHalfMeanY = upperHalfMeanY
            self.lowerHalfMeanY = lowerHalfMeanY
            self.centerMeanY = centerMeanY
        }
    }

    public struct Result: Equatable, Hashable, Sendable {
        public var red: Int32
        public var green: Int32
        public var blue: Int32
        public var brightness: Int32
        public var contrast: Int32
        public var saturation: Int32
        public var lights: Int32
        public var darks: Int32
        public var whites: Int32
        public var blacks: Int32
        public var highlightRed: Int32
        public var highlightGreen: Int32
        public var highlightBlue: Int32
        public var shadowRed: Int32
        public var shadowGreen: Int32
        public var shadowBlue: Int32

        public init(
            red: Int32 = 0,
            green: Int32 = 0,
            blue: Int32 = 0,
            brightness: Int32 = 0,
            contrast: Int32 = 0,
            saturation: Int32 = 0,
            lights: Int32 = 0,
            darks: Int32 = 0,
            whites: Int32 = 0,
            blacks: Int32 = 0,
            highlightRed: Int32 = 0,
            highlightGreen: Int32 = 0,
            highlightBlue: Int32 = 0,
            shadowRed: Int32 = 0,
            shadowGreen: Int32 = 0,
            shadowBlue: Int32 = 0
        ) {
            self.red = red
            self.green = green
            self.blue = blue
            self.brightness = brightness
            self.contrast = contrast
            self.saturation = saturation
            self.lights = lights
            self.darks = darks
            self.whites = whites
            self.blacks = blacks
            self.highlightRed = highlightRed
            self.highlightGreen = highlightGreen
            self.highlightBlue = highlightBlue
            self.shadowRed = shadowRed
            self.shadowGreen = shadowGreen
            self.shadowBlue = shadowBlue
        }
    }

    public static func understandScene(_ s: FrameStats) -> SceneProfile {
        let span = max(24.0, s.y98 - s.y02)
        let isCloudOrSnow = (s.brightNeutralFrac >= 0.30 && s.y50 >= 155.0 && s.y75 >= 172.0 && s.y95 >= 180.0)
            || (s.brightNeutralFrac >= 0.20 && s.y50 >= 134.0 && s.y75 >= 158.0 && s.y95 >= 178.0 && (s.skyCoolFrac >= 0.12 || s.darkFrac >= 0.10))
        if isCloudOrSnow {
            return SceneProfile(
                kind: .brightCloudOrSnow,
                targetMidOffset: 56.0,
                targetSpanOffset: -20.0,
                contrastScale: 0.45,
                maxContrastCap: 85.0,
                lightsOffset: 55.0,
                darksOffset: (s.darkFrac >= 0.10 || s.y02 <= 12.0) ? -40.0 : -15.0
            )
        }
        let isBacklit = (s.upperHalfMeanY - s.lowerHalfMeanY >= 45.0)
            && s.darkFrac >= 0.18
            && s.y95 >= 185.0
        if isBacklit {
            return SceneProfile(
                kind: .backlitSilhouette,
                targetMidOffset: 18.0,
                targetSpanOffset: -10.0,
                contrastScale: 0.55,
                maxContrastCap: 95.0,
                lightsOffset: -45.0,
                darksOffset: 65.0
            )
        }
        let isLowKey = s.y50 < 92.0 && s.darkFrac >= 0.28
        if isLowKey {
            return SceneProfile(
                kind: .lowKeyShadow,
                targetMidOffset: -36.0,
                targetSpanOffset: -10.0,
                contrastScale: 0.60,
                maxContrastCap: 115.0,
                lightsOffset: 20.0,
                darksOffset: 35.0
            )
        }
        let isFlatHazy = span < 165.0 && s.darkFrac < 0.08
        if isFlatHazy {
            return SceneProfile(
                kind: .flatHazy,
                targetMidOffset: 0.0,
                targetSpanOffset: 0.0,
                contrastScale: 0.92,
                maxContrastCap: nil,
                lightsOffset: 25.0,
                darksOffset: -45.0
            )
        }
        return SceneProfile(kind: .standard)
    }

    private static func histogramPercentile(_ hist: [Int], total: Int, pct: Double) -> Double {
        guard total > 0 else { return 0 }
        let clampedPct = min(max(pct, 0.0), 100.0)
        let target = clampedPct / 100.0 * Double(total - 1)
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

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let mid = s.count / 2
        if s.count % 2 == 1 {
            return s[mid]
        }
        return (s[mid - 1] + s[mid]) * 0.5
    }

    private static func weightedMedian(_ pairs: [(value: Double, weight: Double)]) -> Double {
        guard !pairs.isEmpty else { return 0 }
        let valid = pairs.filter { $0.value.isFinite && $0.weight > 0 }
        guard !valid.isEmpty else { return 0 }
        let sorted = valid.sorted { $0.value < $1.value }
        let totalW = sorted.reduce(0.0) { $0 + $1.weight }
        guard totalW > 0 else { return 0 }
        let half = totalW * 0.5
        var cum = 0.0
        for p in sorted {
            cum += p.weight
            if cum >= half {
                return p.value
            }
        }
        return sorted.last!.value
    }

    private static func snapTo5(_ value: Double, deadzone: Double = 8.0, range: ClosedRange<Int32>) -> Int32 {
        if abs(value) < deadzone { return 0 }
        let snapped = Int32((value / 5.0).rounded()) * 5
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    private static func snapZeroCenteredRGB(
        _ r: Double,
        _ g: Double,
        _ b: Double,
        limit: Int32 = 200,
        deadzone: Double = 8.0
    ) -> (Int32, Int32, Int32) {
        let mean = (r + g + b) / 3.0
        let cr = min(max(r - mean, Double(-limit)), Double(limit))
        let cg = min(max(g - mean, Double(-limit)), Double(limit))
        let cb = min(max(b - mean, Double(-limit)), Double(limit))

        // Re-center after clamping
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

        // Preserve exact zero-sum by adjusting the channel with largest rounding residual in the needed direction.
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

    public static func analyze(image: ImageU8) -> FrameStats {
        let rows = image.rows
        let cols = image.cols
        let ch = image.channels
        guard rows > 0, cols > 0, ch > 0, image.data.count >= rows * cols * ch else {
            return FrameStats()
        }

        let insetX = min(cols / 4, Int((Double(cols) * 0.06).rounded()))
        let insetY = min(rows / 4, Int((Double(rows) * 0.06).rounded()))
        let x0 = insetX
        let x1 = max(x0 + 1, cols - insetX)
        let y0 = insetY
        let y1 = max(y0 + 1, rows - insetY)
        let roiW = x1 - x0
        let roiH = y1 - y0
        let strideStep = (roiW * roiH > 120_000) ? 2 : 1

        let upperEnd = y0 + Int((Double(roiH) * 0.45).rounded())
        let lowerStart = y1 - Int((Double(roiH) * 0.45).rounded())
        let centerX0 = x0 + roiW / 4
        let centerX1 = x1 - roiW / 4
        let centerY0 = y0 + roiH / 4
        let centerY1 = y1 - roiH / 4

        var yHist = [Int](repeating: 0, count: 256)
        var rHist = [Int](repeating: 0, count: 256)
        var gHist = [Int](repeating: 0, count: 256)
        var bHist = [Int](repeating: 0, count: 256)
        var cHist = [Int](repeating: 0, count: 256)
        var neutralYHist = [Int](repeating: 0, count: 16)

        // Non-sky neutral accumulators (preferred when non-sky neutrals are present so blue sky doesn't tint WB magenta)
        var sumShR = 0.0, sumShG = 0.0, sumShB = 0.0, sumShW = 0.0
        var sumMidR = 0.0, sumMidG = 0.0, sumMidB = 0.0, sumMidW = 0.0
        var sumHiR = 0.0, sumHiG = 0.0, sumHiB = 0.0, sumHiW = 0.0

        // Full low-chroma accumulators (fallback when the entire frame carries a strong cool/cyan cast)
        var sumMidAllR = 0.0, sumMidAllG = 0.0, sumMidAllB = 0.0, sumMidAllW = 0.0
        var sumHiAllR = 0.0, sumHiAllG = 0.0, sumHiAllB = 0.0, sumHiAllW = 0.0

        var brightNeutralCount = 0
        var darkCount = 0
        var skyCoolCount = 0
        var warmSubjectCount = 0
        var foliageCount = 0

        var upperYSum = 0.0, upperCount = 0
        var lowerYSum = 0.0, lowerCount = 0
        var centerYSum = 0.0, centerCount = 0

        var samples = 0
        let inv255 = 1.0 / 255.0

        image.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            var y = y0
            while y < y1 {
                let rowOff = y * cols * ch
                let inUpper = y < upperEnd
                let inLower = y >= lowerStart
                let inCenterY = y >= centerY0 && y < centerY1
                var x = x0
                while x < x1 {
                    let off = rowOff + x * ch
                    let r: Int
                    let g: Int
                    let b: Int
                    let luma: Int
                    let chroma: Int
                    if ch >= 3 {
                        r = Int(ptr[off])
                        g = Int(ptr[off + 1])
                        b = Int(ptr[off + 2])
                        luma = min(255, (54 * r + 183 * g + 19 * b) >> 8)
                        let mx = max(r, max(g, b))
                        let mn = min(r, min(g, b))
                        chroma = mx - mn

                        let relChroma = Double(chroma) / Double(max(mx, 24))
                        let isSkyHue = (b > r + 20 && g > r + 10)
                        if relChroma < 0.18 {
                            neutralYHist[min(15, luma >> 4)] += 1
                        }
                        if luma >= 148 && relChroma < 0.11 && abs(r - b) <= 18 && abs(g - r) <= 14 {
                            brightNeutralCount += 1
                        }
                        if luma < 45 {
                            darkCount += 1
                        }
                        if isSkyHue && luma >= 60 {
                            skyCoolCount += 1
                        } else if r > g + 12 && r > b + 20 && luma >= 50 && luma <= 230 {
                            warmSubjectCount += 1
                        } else if g > r + 8 && g > b + 12 && luma >= 35 && luma <= 200 {
                            foliageCount += 1
                        }

                        let inSh = (luma >= 18 && luma <= 95)
                        let inMid = (luma >= 45 && luma <= 215)
                        let inHigh = (luma >= 160 && luma <= 248 && mx < 253)
                        if inSh || inMid || inHigh {
                            let lr = log10(max(Double(r), 2.0) * inv255)
                            let lg = log10(max(Double(g), 2.0) * inv255)
                            let lb = log10(max(Double(b), 2.0) * inv255)
                            if inSh {
                                let ts = relChroma / 0.18
                                let ws = exp(-(ts * ts))
                                sumShR += ws * lr
                                sumShG += ws * lg
                                sumShB += ws * lb
                                sumShW += ws
                            }
                            if inMid {
                                let tm = relChroma / 0.18
                                let wm = exp(-(tm * tm))
                                sumMidAllR += wm * lr
                                sumMidAllG += wm * lg
                                sumMidAllB += wm * lb
                                sumMidAllW += wm
                                if !isSkyHue {
                                    sumMidR += wm * lr
                                    sumMidG += wm * lg
                                    sumMidB += wm * lb
                                    sumMidW += wm
                                }
                            }
                            if inHigh {
                                let th = relChroma / 0.20
                                let wh = exp(-(th * th))
                                sumHiAllR += wh * lr
                                sumHiAllG += wh * lg
                                sumHiAllB += wh * lb
                                sumHiAllW += wh
                                if !isSkyHue {
                                    sumHiR += wh * lr
                                    sumHiG += wh * lg
                                    sumHiB += wh * lb
                                    sumHiW += wh
                                }
                            }
                        }
                    } else {
                        let v = Int(ptr[off])
                        r = v
                        g = v
                        b = v
                        luma = v
                        chroma = 0
                        neutralYHist[min(15, luma >> 4)] += 1
                        if luma >= 145 { brightNeutralCount += 1 }
                        if luma < 45 { darkCount += 1 }
                    }
                    if inUpper { upperYSum += Double(luma); upperCount += 1 }
                    if inLower { lowerYSum += Double(luma); lowerCount += 1 }
                    if inCenterY && x >= centerX0 && x < centerX1 {
                        centerYSum += Double(luma)
                        centerCount += 1
                    }
                    yHist[luma] += 1
                    rHist[r] += 1
                    gHist[g] += 1
                    bHist[b] += 1
                    cHist[chroma] += 1
                    samples += 1
                    x += strideStep
                }
                y += strideStep
            }
        }

        guard samples > 0 else { return FrameStats() }
        _ = neutralYHist

        let y01 = histogramPercentile(yHist, total: samples, pct: 1.0)
        let y02 = histogramPercentile(yHist, total: samples, pct: 2.0)
        let y05 = histogramPercentile(yHist, total: samples, pct: 5.0)
        let y10 = histogramPercentile(yHist, total: samples, pct: 10.0)
        let y25 = histogramPercentile(yHist, total: samples, pct: 25.0)
        let y50 = histogramPercentile(yHist, total: samples, pct: 50.0)
        let y75 = histogramPercentile(yHist, total: samples, pct: 75.0)
        let y90 = histogramPercentile(yHist, total: samples, pct: 90.0)
        let y95 = histogramPercentile(yHist, total: samples, pct: 95.0)
        let y98 = histogramPercentile(yHist, total: samples, pct: 98.0)
        let y99 = histogramPercentile(yHist, total: samples, pct: 99.0)

        let r50 = histogramPercentile(rHist, total: samples, pct: 50.0)
        let g50 = histogramPercentile(gHist, total: samples, pct: 50.0)
        let b50 = histogramPercentile(bHist, total: samples, pct: 50.0)

        let r98 = histogramPercentile(rHist, total: samples, pct: 98.0)
        let g98 = histogramPercentile(gHist, total: samples, pct: 98.0)
        let b98 = histogramPercentile(bHist, total: samples, pct: 98.0)

        let c50 = histogramPercentile(cHist, total: samples, pct: 50.0) * inv255
        let c85 = histogramPercentile(cHist, total: samples, pct: 85.0) * inv255

        let invSamples = 1.0 / Double(samples)
        let brightNeutralFrac = Double(brightNeutralCount) * invSamples
        let darkFrac = Double(darkCount) * invSamples
        let skyCoolFrac = Double(skyCoolCount) * invSamples
        let warmSubjectFrac = Double(warmSubjectCount) * invSamples
        let foliageFrac = Double(foliageCount) * invSamples
        let upperMeanY = upperCount > 0 ? upperYSum / Double(upperCount) : y50
        let lowerMeanY = lowerCount > 0 ? lowerYSum / Double(lowerCount) : y50
        let centerMeanY = centerCount > 0 ? centerYSum / Double(centerCount) : y50

        let castR: Double
        let castG: Double
        let castB: Double
        let wbConfidence: Double
        var shadowCastR = 0.0, shadowCastG = 0.0, shadowCastB = 0.0, shadowWbConfidence = 0.0
        var highlightCastR = 0.0, highlightCastG = 0.0, highlightCastB = 0.0, highlightWbConfidence = 0.0

        if ch >= 3 {
            // Prefer sky-excluded neutral pools when populated so bright blue sky never tints clouds magenta;
            // fall back to full low-chroma pools when the entire frame carries a global cyan/blue cast.
            let useNonSkyMid = (sumMidW * invSamples) >= 0.04
            let effMidR = useNonSkyMid ? sumMidR : sumMidAllR
            let effMidG = useNonSkyMid ? sumMidG : sumMidAllG
            let effMidB = useNonSkyMid ? sumMidB : sumMidAllB
            let effMidW = useNonSkyMid ? sumMidW : sumMidAllW

            let useNonSkyHi = (sumHiW * invSamples) >= 0.02
            let effHiR = useNonSkyHi ? sumHiR : sumHiAllR
            let effHiG = useNonSkyHi ? sumHiG : sumHiAllG
            let effHiB = useNonSkyHi ? sumHiB : sumHiAllB
            let effHiW = useNonSkyHi ? sumHiW : sumHiAllW

            let shFrac = sumShW * invSamples
            let midFrac = effMidW * invSamples
            let highFrac = effHiW * invSamples

            if shFrac >= 0.015 {
                let sr = sumShR / sumShW
                let sg = sumShG / sumShW
                let sb = sumShB / sumShW
                let sMean = (sr + sg + sb) / 3.0
                shadowCastR = sr - sMean
                shadowCastG = sg - sMean
                shadowCastB = sb - sMean
                shadowWbConfidence = min(1.0, shFrac / 0.12)
            }

            let midValid = midFrac >= 0.02
            let highValid = highFrac >= 0.008

            if highValid {
                let hr = effHiR / effHiW
                let hg = effHiG / effHiW
                let hb = effHiB / effHiW
                let hMean = (hr + hg + hb) / 3.0
                highlightCastR = hr - hMean
                highlightCastG = hg - hMean
                highlightCastB = hb - hMean
                highlightWbConfidence = min(1.0, highFrac / 0.08)
            }

            if midValid && highValid {
                let mr = effMidR / effMidW
                let mg = effMidG / effMidW
                let mb = effMidB / effMidW
                let mMean = (mr + mg + mb) / 3.0

                castR = 0.60 * (mr - mMean) + 0.40 * highlightCastR
                castG = 0.60 * (mg - mMean) + 0.40 * highlightCastG
                castB = 0.60 * (mb - mMean) + 0.40 * highlightCastB
                wbConfidence = min(1.0, max(0.15, min(1.0, midFrac / 0.22) * 0.70 + min(1.0, highFrac / 0.05) * 0.30))
            } else if midValid {
                let mr = effMidR / effMidW
                let mg = effMidG / effMidW
                let mb = effMidB / effMidW
                let mMean = (mr + mg + mb) / 3.0
                castR = mr - mMean
                castG = mg - mMean
                castB = mb - mMean
                wbConfidence = min(1.0, max(0.15, min(1.0, midFrac / 0.22) * 0.70 + min(1.0, highFrac / 0.05) * 0.30))
            } else if highValid {
                castR = highlightCastR
                castG = highlightCastG
                castB = highlightCastB
                wbConfidence = min(1.0, max(0.15, min(1.0, midFrac / 0.22) * 0.70 + min(1.0, highFrac / 0.05) * 0.30))
            } else {
                let lr = log10(max(r50, 4.0) * inv255)
                let lg = log10(max(g50, 4.0) * inv255)
                let lb = log10(max(b50, 4.0) * inv255)
                let mean = (lr + lg + lb) / 3.0
                castR = (lr - mean) * 0.5
                castG = (lg - mean) * 0.5
                castB = (lb - mean) * 0.5
                wbConfidence = 0.15
            }
        } else {
            castR = 0
            castG = 0
            castB = 0
            wbConfidence = 0.15
        }

        return FrameStats(
            y01: y01,
            y02: y02,
            y05: y05,
            y10: y10,
            y25: y25,
            y50: y50,
            y75: y75,
            y90: y90,
            y95: y95,
            y98: y98,
            y99: y99,
            r50: r50,
            g50: g50,
            b50: b50,
            r98: r98,
            g98: g98,
            b98: b98,
            c50: c50,
            c85: c85,
            castR: castR,
            castG: castG,
            castB: castB,
            wbConfidence: wbConfidence,
            shadowCastR: shadowCastR,
            shadowCastG: shadowCastG,
            shadowCastB: shadowCastB,
            shadowWbConfidence: shadowWbConfidence,
            highlightCastR: highlightCastR,
            highlightCastG: highlightCastG,
            highlightCastB: highlightCastB,
            highlightWbConfidence: highlightWbConfidence,
            brightNeutralFrac: brightNeutralFrac,
            darkFrac: darkFrac,
            skyCoolFrac: skyCoolFrac,
            warmSubjectFrac: warmSubjectFrac,
            foliageFrac: foliageFrac,
            upperHalfMeanY: upperMeanY,
            lowerHalfMeanY: lowerMeanY,
            centerMeanY: centerMeanY
        )
    }

    public static func solve(
        frames: [(index: Int, stats: FrameStats)],
        isGrey: Bool,
        flavor: Flavor = .pakon
    ) -> [Int: Result] {
        guard !frames.isEmpty else { return [:] }
        let n = frames.count
        let p = profile(for: flavor)
        let scenes = frames.map { understandScene($0.stats) }

        // Pooled White Balance & Highlight Crossover (color only)
        let pooledCastR: Double
        let pooledCastG: Double
        let pooledCastB: Double
        if !isGrey && n > 1 {
            let pr = weightedMedian(frames.map { ($0.stats.castR, $0.stats.wbConfidence) })
            let pg = weightedMedian(frames.map { ($0.stats.castG, $0.stats.wbConfidence) })
            let pb = weightedMedian(frames.map { ($0.stats.castB, $0.stats.wbConfidence) })
            let pMean = (pr + pg + pb) / 3.0
            pooledCastR = pr - pMean
            pooledCastG = pg - pMean
            pooledCastB = pb - pMean
        } else {
            pooledCastR = 0
            pooledCastG = 0
            pooledCastB = 0
        }

        // Precompute per-frame effective global cast and pooled residual highlight crossover
        var effCasts = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: n)
        var hiResRaw = [(r: Double, g: Double, b: Double, w: Double)](repeating: (0, 0, 0, 0), count: n)
        if !isGrey {
            for i in 0..<n {
                let s = frames[i].stats
                let ecR: Double
                let ecG: Double
                let ecB: Double
                if n == 1 {
                    let damping = 0.80 * (0.45 + 0.55 * s.wbConfidence)
                    ecR = s.castR * damping
                    ecG = s.castG * damping
                    ecB = s.castB * damping
                } else {
                    let basePool = min(0.76, 0.48 + 0.056 * Double(min(n - 1, 5)))
                    let diff = max(
                        abs(s.castR - pooledCastR),
                        max(abs(s.castG - pooledCastG), abs(s.castB - pooledCastB))
                    )
                    let lightingShiftRelax = min(0.32, max(0.0, (diff - 0.035) * 2.6))
                    let poolWeight = min(
                        0.92,
                        max(0.38, basePool + (1.0 - s.wbConfidence) * 0.22 - lightingShiftRelax * s.wbConfidence)
                    )
                    let bR = poolWeight * pooledCastR + (1.0 - poolWeight) * s.castR
                    let bG = poolWeight * pooledCastG + (1.0 - poolWeight) * s.castG
                    let bB = poolWeight * pooledCastB + (1.0 - poolWeight) * s.castB
                    ecR = bR * 0.80
                    ecG = bG * 0.80
                    ecB = bB * 0.80
                }
                effCasts[i] = (ecR, ecG, ecB)
                hiResRaw[i] = (
                    s.highlightCastR - ecR,
                    s.highlightCastG - ecG,
                    s.highlightCastB - ecB,
                    s.highlightWbConfidence
                )
            }
        }
        let hasPooledHiRes = !isGrey && n > 1 && hiResRaw.contains { $0.w > 0.05 }
        let pooledHiResR: Double
        let pooledHiResG: Double
        let pooledHiResB: Double
        if hasPooledHiRes {
            let phr = weightedMedian(hiResRaw.map { ($0.r, $0.w) })
            let phg = weightedMedian(hiResRaw.map { ($0.g, $0.w) })
            let phb = weightedMedian(hiResRaw.map { ($0.b, $0.w) })
            let phm = (phr + phg + phb) / 3.0
            pooledHiResR = phr - phm
            pooledHiResG = phg - phm
            pooledHiResB = phb - phm
        } else {
            pooledHiResR = 0
            pooledHiResG = 0
            pooledHiResB = 0
        }

        // Scene-guided Contrast
        let targetSpanBase = isGrey ? max(p.targetSpan, 240.0) : p.targetSpan
        let maxContrast = isGrey ? max(p.maxContrast, 220.0) : p.maxContrast
        var rawContrasts = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let s = frames[i].stats
            let sc = scenes[i]
            let span = max(24.0, s.y98 - s.y02)
            let targetSpan = targetSpanBase + sc.targetSpanOffset
            let spanStretch = (span < targetSpan) ? ((targetSpan / span) - 1.0) * 580.0 : 0.0
            var rawC: Double
            switch sc.kind {
            case .brightCloudOrSnow:
                rawC = p.baseContrastBoost * sc.contrastScale + spanStretch * 0.35
            case .backlitSilhouette:
                rawC = p.baseContrastBoost * sc.contrastScale
            case .lowKeyShadow:
                rawC = p.baseContrastBoost * sc.contrastScale + spanStretch * 0.50
            case .flatHazy:
                rawC = p.baseContrastBoost + spanStretch * sc.contrastScale
            case .standard:
                rawC = p.baseContrastBoost + spanStretch
                if s.y02 <= 2.0 && s.y98 >= 254.0 {
                    rawC = min(rawC, p.baseContrastBoost * 0.5)
                }
            }
            let cap = min(maxContrast, sc.maxContrastCap ?? maxContrast)
            rawContrasts[i] = min(max(rawC, -60.0), cap)
        }
        let pooledC = (n > 1) ? median(rawContrasts) : 0.0

        var solvedContrasts = [Int32](repeating: 0, count: n)
        for i in 0..<n {
            let sc = scenes[i]
            let cap = min(maxContrast, sc.maxContrastCap ?? maxContrast)
            let poolW = (sc.kind == .brightCloudOrSnow || sc.kind == .backlitSilhouette) ? 0.15 : 0.38
            let effC = (n > 1) ? (poolW * pooledC + (1.0 - poolW) * rawContrasts[i]) : rawContrasts[i]
            solvedContrasts[i] = snapTo5(min(effC, cap), deadzone: 8.0, range: -60...Int32(cap))
        }

        // Scene-guided Density (brightness), Lights, Darks, Whites, and Blacks
        var rawBrights = [Double](repeating: 0, count: n)
        var rawLights = [Double](repeating: 0, count: n)
        var rawDarks = [Double](repeating: 0, count: n)
        var estY02s = [Double](repeating: 0, count: n)
        var estY95s = [Double](repeating: 0, count: n)
        var estY98s = [Double](repeating: 0, count: n)
        for i in 0..<n {
            let s = frames[i].stats
            let sc = scenes[i]
            let effC = solvedContrasts[i]
            let slopeApprox = 1.0 + 0.65 * (Double(effC) / 2000.0)
            let estY02 = min(max(124.0 + (s.y02 - 124.0) * slopeApprox, 1.0), 254.0)
            let estY75 = min(max(124.0 + (s.y75 - 124.0) * slopeApprox, 4.0), 252.0)
            let estY95 = min(max(124.0 + (s.y95 - 124.0) * slopeApprox, 2.0), 255.0)
            let estY98 = min(max(124.0 + (s.y98 - 124.0) * slopeApprox, 2.0), 255.0)
            let estMid = min(max(124.0 + (s.y50 - 124.0) * slopeApprox, 4.0), 250.0)
            estY02s[i] = estY02
            estY95s[i] = estY95
            estY98s[i] = estY98

            var rawB: Double
            var lights: Double
            var darks: Double

            switch sc.kind {
            case .brightCloudOrSnow:
                // Lift bright neutral clouds/snow toward targetWhite instead of crushing midtones to 135.
                let bWhite = 2.2 * log10((p.targetWhite - 6.0) / max(estY95, 24.0)) * p.brightGain
                let cloudMass = 0.55 * estMid + 0.45 * estY75
                let bMid = 2.2 * log10((p.targetMid + 48.0) / max(cloudMass, 24.0)) * p.brightGain
                rawB = 0.65 * bWhite + 0.35 * bMid
                let maxSafeB = 2.2 * log10(p.hiCeiling / max(estY98, 24.0)) * p.brightGain + 15.0
                rawB = min(max(min(rawB, maxSafeB), -60.0), 200.0)
                if estY95 < p.targetWhite - 8.0 {
                    lights = max(25.0, (p.targetWhite - estY95) * 1.4)
                } else if estY95 > p.targetWhite + 4.0 || estY98 > 246.0 {
                    lights = -(max(0.0, estY95 - p.targetWhite) * 2.0 + max(0.0, estY98 - 245.0) * 2.5)
                } else {
                    lights = 15.0
                }
                darks = p.darksBias + sc.darksOffset

            case .backlitSilhouette:
                rawB = 2.2 * log10((p.targetMid + sc.targetMidOffset) / max(estMid, 20.0)) * p.brightGain
                let maxSafeB = 2.2 * log10(p.hiCeiling / max(estY95, 24.0)) * p.brightGain + 20.0
                rawB = min(max(min(rawB, maxSafeB), -80.0), 180.0)
                lights = p.lightsBias + sc.lightsOffset
                darks = p.darksBias + sc.darksOffset

            case .lowKeyShadow:
                let targetLow = max(estMid + 20.0, p.targetMid + sc.targetMidOffset)
                rawB = 2.2 * log10(targetLow / max(estMid, 18.0)) * p.brightGain
                let maxSafeB = 2.2 * log10(p.hiCeiling / max(estY95, 24.0)) * p.brightGain + 35.0
                rawB = min(max(min(rawB, maxSafeB), -100.0), 120.0)
                lights = p.lightsBias + sc.lightsOffset
                darks = p.darksBias + sc.darksOffset

            case .flatHazy:
                let sceneMid = 0.65 * estMid + 0.35 * ((estY02 + estY98) * 0.5)
                rawB = 2.2 * log10(p.targetMid / max(sceneMid, 16.0)) * p.brightGain
                let maxSafeB = 2.2 * log10(p.hiCeiling / max(estY95, 24.0)) * p.brightGain + 22.0
                rawB = min(max(min(rawB, maxSafeB), -140.0), 200.0)
                let hiAdj: Double
                if estY95 > p.targetWhite || estY98 > 246.0 {
                    hiAdj = -(max(0.0, estY95 - p.targetWhite) * 1.8 + max(0.0, estY98 - 246.0) * 2.2)
                } else if estY95 < 212.0 {
                    hiAdj = min(50.0, (218.0 - estY95) * 1.0)
                } else {
                    hiAdj = 0.0
                }
                let shAdj: Double
                if estY02 > 14.0 {
                    shAdj = -min(65.0, (estY02 - 12.0) * 1.8)
                } else if estY02 < 7.0 && s.y25 < 52.0 {
                    shAdj = min(45.0, (54.0 - s.y25) * 0.9)
                } else {
                    shAdj = -25.0
                }
                lights = p.lightsBias + hiAdj
                darks = p.darksBias + shAdj

            case .standard:
                let sceneMid = 0.65 * estMid + 0.35 * ((estY02 + estY98) * 0.5)
                rawB = 2.2 * log10(p.targetMid / max(sceneMid, 16.0)) * p.brightGain
                let maxSafeB = 2.2 * log10(p.hiCeiling / max(estY95, 24.0)) * p.brightGain + 22.0
                if rawB > maxSafeB {
                    rawB = maxSafeB
                }
                if s.y99 >= 253.0 && estMid > 175.0 {
                    rawB = min(rawB, -20.0)
                }
                if rawB < 0.0 && estY02 < 14.0 {
                    rawB *= 0.45
                }
                rawB = min(max(rawB, -180.0), 240.0)
                let hiAdj: Double
                if estY95 > p.targetWhite || estY98 > 246.0 {
                    hiAdj = -(max(0.0, estY95 - p.targetWhite) * 1.8 + max(0.0, estY98 - 246.0) * 2.2)
                } else if estY95 < 212.0 {
                    hiAdj = min(50.0, (218.0 - estY95) * 1.0)
                } else {
                    hiAdj = 0.0
                }
                let shAdj: Double
                if estY02 > 14.0 {
                    shAdj = -min(65.0, (estY02 - 12.0) * 1.8)
                } else if estY02 < 7.0 && s.y25 < 52.0 {
                    shAdj = min(45.0, (54.0 - s.y25) * 0.9)
                } else {
                    shAdj = 0.0
                }
                lights = p.lightsBias + hiAdj
                darks = p.darksBias + shAdj
            }

            rawBrights[i] = rawB
            rawLights[i] = min(max(lights, -220.0), 180.0)
            rawDarks[i] = min(max(darks, -180.0), 180.0)
        }
        let pooledB = (n > 1) ? median(rawBrights) : 0.0

        // Pooled saturation metric
        let pooledC85 = (!isGrey && n > 1) ? median(frames.map(\.stats.c85)) : 0.0

        var results: [Int: Result] = [:]
        results.reserveCapacity(n)
        for i in 0..<n {
            let item = frames[i]
            let s = item.stats
            let sc = scenes[i]

            let red: Int32
            let green: Int32
            let blue: Int32
            let hiRGB: (Int32, Int32, Int32)
            let shRGB: (Int32, Int32, Int32)

            if isGrey {
                red = 0; green = 0; blue = 0
                hiRGB = (0, 0, 0)
                shRGB = (0, 0, 0)
            } else {
                let ec = effCasts[i]
                let rgb = snapZeroCenteredRGB(
                    -ec.r * 1100.0 + p.warmBias.r,
                    -ec.g * 1100.0 + p.warmBias.g,
                    -ec.b * 1100.0 + p.warmBias.b,
                    limit: 200
                )
                red = rgb.0
                green = rgb.1
                blue = rgb.2

                // Split highlight/shadow color balance (residual relative to applied global WB + roll-pooled highlight crossover)
                let hiW = s.highlightWbConfidence
                let hiRaw = hiResRaw[i]
                let effHiR: Double
                let effHiG: Double
                let effHiB: Double
                if hasPooledHiRes {
                    let poolHiW = 0.55 + (1.0 - hiW) * 0.35
                    let hiScale = 0.50 + 0.50 * hiW
                    effHiR = (poolHiW * pooledHiResR + (1.0 - poolHiW) * hiRaw.r) * hiScale
                    effHiG = (poolHiW * pooledHiResG + (1.0 - poolHiW) * hiRaw.g) * hiScale
                    effHiB = (poolHiW * pooledHiResB + (1.0 - poolHiW) * hiRaw.b) * hiScale
                } else {
                    let hiScale = 0.85 * hiW
                    effHiR = hiRaw.r * hiScale
                    effHiG = hiRaw.g * hiScale
                    effHiB = hiRaw.b * hiScale
                }
                hiRGB = snapZeroCenteredRGB(
                    -effHiR * 2800.0 + p.highlightBias.r,
                    -effHiG * 2800.0 + p.highlightBias.g,
                    -effHiB * 2800.0 + p.highlightBias.b,
                    limit: 120,
                    deadzone: 6.0
                )

                let shW = s.shadowWbConfidence
                let shResR = (s.shadowCastR - ec.r) * shW * 0.55
                let shResG = (s.shadowCastG - ec.g) * shW * 0.55
                let shResB = (s.shadowCastB - ec.b) * shW * 0.55
                shRGB = snapZeroCenteredRGB(
                    -shResR * 650.0 + p.shadowBias.r,
                    -shResG * 650.0 + p.shadowBias.g,
                    -shResB * 650.0 + p.shadowBias.b,
                    limit: 100,
                    deadzone: 6.0
                )
            }

            let effC = solvedContrasts[i]
            let bPoolW = (sc.kind == .brightCloudOrSnow || sc.kind == .backlitSilhouette) ? 0.10 : 0.30
            let effB = (n > 1) ? (bPoolW * pooledB + (1.0 - bPoolW) * rawBrights[i]) : rawBrights[i]
            let brightness = snapTo5(effB, deadzone: 8.0, range: -180...240)
            let lights = snapTo5(rawLights[i], deadzone: 6.0, range: -220...180)
            let darks = snapTo5(rawDarks[i], deadzone: 6.0, range: -180...180)

            // Endpoint white-point & black-point anchoring (NLP-style Whites / Blacks)
            let postY98 = min(max(estY98s[i] + Double(brightness) * 0.12, 2.0), 255.0)
            let postY95 = min(max(estY95s[i] + Double(brightness) * 0.16, 2.0), 255.0)
            let postY02 = min(max(estY02s[i] + Double(brightness) * 0.08, 1.0), 254.0)

            let rawWhite: Double
            let rawBlack: Double
            switch sc.kind {
            case .brightCloudOrSnow:
                if postY98 < p.targetWhite + 2.0 {
                    rawWhite = p.whitesBias + min(110.0, (p.targetWhite + 5.0 - postY98) * 2.2)
                } else if postY98 > 247.0 {
                    rawWhite = p.whitesBias - min(110.0, (postY98 - 245.0) * 7.5)
                } else {
                    rawWhite = p.whitesBias + 10.0
                }
                if postY02 > p.targetBlack + 4.0 {
                    rawBlack = p.blacksBias - min(110.0, (postY02 - p.targetBlack) * 3.2)
                } else if s.darkFrac >= 0.10 || postY02 <= 12.0 {
                    rawBlack = p.blacksBias - 15.0
                } else {
                    rawBlack = p.blacksBias
                }
            case .backlitSilhouette:
                rawWhite = p.whitesBias - min(130.0, max(35.0, (postY98 - 236.0) * 5.5))
                if postY02 < 5.0 {
                    rawBlack = p.blacksBias + min(55.0, (7.0 - postY02) * 6.0)
                } else if postY02 > p.targetBlack + 8.0 {
                    rawBlack = p.blacksBias - min(75.0, (postY02 - p.targetBlack - 4.0) * 2.6)
                } else {
                    rawBlack = p.blacksBias
                }
            case .lowKeyShadow:
                if postY98 > 246.0 {
                    rawWhite = p.whitesBias - min(100.0, (postY98 - 244.0) * 6.0)
                } else if postY98 < 220.0 {
                    rawWhite = p.whitesBias + min(65.0, (224.0 - postY98) * 1.2)
                } else {
                    rawWhite = p.whitesBias
                }
                if postY02 < 5.0 {
                    rawBlack = p.blacksBias + min(65.0, (8.0 - postY02) * 6.5)
                } else if postY02 > p.targetBlack + 6.0 {
                    rawBlack = p.blacksBias - min(80.0, (postY02 - p.targetBlack) * 2.8)
                } else {
                    rawBlack = p.blacksBias
                }
            case .flatHazy, .standard:
                if postY98 > 246.0 || postY95 > p.targetWhite + 4.0 {
                    rawWhite = p.whitesBias - min(150.0, max(0.0, postY98 - 244.0) * 7.5 + max(0.0, postY95 - p.targetWhite) * 1.8)
                } else if postY98 < p.targetWhite - 2.0 {
                    rawWhite = p.whitesBias + min(115.0, (p.targetWhite + 3.0 - postY98) * 2.2)
                } else {
                    rawWhite = p.whitesBias
                }
                if postY02 > p.targetBlack + 3.0 {
                    rawBlack = p.blacksBias - min(135.0, (postY02 - p.targetBlack) * 3.6)
                } else if postY02 < p.targetBlack - 4.0 {
                    rawBlack = p.blacksBias + min(60.0, (p.targetBlack - postY02) * 5.0)
                } else {
                    rawBlack = p.blacksBias + (sc.kind == .flatHazy ? -25.0 : 0.0)
                }
            }
            let whites = snapTo5(min(max(rawWhite, -180.0), 150.0), deadzone: 6.0, range: -180...150)
            let blacks = snapTo5(min(max(rawBlack, -180.0), 140.0), deadzone: 6.0, range: -180...140)

            let saturation: Int32
            if isGrey {
                saturation = 0
            } else {
                let effC85 = (n > 1) ? (0.5 * pooledC85 + 0.5 * s.c85) : s.c85
                let rawSat: Int32
                if effC85 < p.mutedSaturationThreshold {
                    rawSat = min(3, p.baseSaturation + 1)
                } else if effC85 > p.vividSaturationThreshold {
                    rawSat = max(1, p.baseSaturation - 1)
                } else {
                    rawSat = p.baseSaturation
                }
                saturation = min(max(rawSat, 0), 3)
            }

            results[item.index] = Result(
                red: red,
                green: green,
                blue: blue,
                brightness: brightness,
                contrast: effC,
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
        }
        return results
    }
}
