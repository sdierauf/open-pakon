import Foundation
import simd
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

        public var displayName: String {
            switch self {
            case .standard: return "Balanced"
            case .brightCloudOrSnow: return "Bright Cloud / Snow"
            case .backlitSilhouette: return "Backlit"
            case .lowKeyShadow: return "Low Key"
            case .flatHazy: return "Flat / Hazy"
            }
        }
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

    public struct FlavorProfile: Sendable {
        public let targetMid: Double
        public let targetWhite: Double
        public let targetBlack: Double
        public let hiCeiling: Double
        public let brightGain: Double
        public let warmBias: (r: Double, g: Double, b: Double)
        public let highlightBias: (r: Double, g: Double, b: Double)
        public let shadowBias: (r: Double, g: Double, b: Double)
        public let lightsBias: Double
        public let darksBias: Double
        public let whitesBias: Double
        public let blacksBias: Double
        public let targetSpan: Double
        public let baseContrastBoost: Double
        public let maxContrast: Double
        public let baseSaturation: Int32
        public let vividSaturationThreshold: Double
        public let mutedSaturationThreshold: Double
    }

    public static func profile(for flavor: Flavor) -> FlavorProfile {
        switch flavor {
        case .pakon:
            return FlavorProfile(
                targetMid: 138.0,
                targetWhite: 236.0,
                targetBlack: 9.0,
                hiCeiling: 248.0,
                brightGain: 475.0,
                warmBias: (r: 10.0, g: 0.0, b: -10.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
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
                targetWhite: 239.0,
                targetBlack: 6.0,
                hiCeiling: 250.0,
                brightGain: 470.0,
                warmBias: (r: 12.0, g: 0.0, b: -12.0),
                highlightBias: (r: 6.0, g: 0.0, b: -6.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -18.0,
                darksBias: -22.0,
                whitesBias: 14.0,
                blacksBias: -22.0,
                targetSpan: 248.0,
                baseContrastBoost: 112.0,
                maxContrast: 210.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.48,
                mutedSaturationThreshold: 0.30
            )
        case .noritsu:
            return FlavorProfile(
                targetMid: 144.0,
                targetWhite: 236.0,
                targetBlack: 15.0,
                hiCeiling: 247.0,
                brightGain: 490.0,
                warmBias: (r: 8.0, g: 0.0, b: -8.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -10.0,
                darksBias: 24.0,
                whitesBias: -6.0,
                blacksBias: 12.0,
                targetSpan: 230.0,
                baseContrastBoost: 36.0,
                maxContrast: 145.0,
                baseSaturation: 1,
                vividSaturationThreshold: 0.42,
                mutedSaturationThreshold: 0.23
            )
        case .nlp:
            return FlavorProfile(
                targetMid: 139.0,
                targetWhite: 240.0,
                targetBlack: 6.0,
                hiCeiling: 249.0,
                brightGain: 478.0,
                warmBias: (r: 8.0, g: 0.0, b: -8.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -14.0,
                darksBias: -12.0,
                whitesBias: 12.0,
                blacksBias: -14.0,
                targetSpan: 245.0,
                baseContrastBoost: 88.0,
                maxContrast: 205.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.45,
                mutedSaturationThreshold: 0.28
            )
        case .carmencita:
            return FlavorProfile(
                targetMid: 148.0,
                targetWhite: 238.0,
                targetBlack: 10.0,
                hiCeiling: 249.0,
                brightGain: 500.0,
                warmBias: (r: 20.0, g: 0.0, b: -20.0),
                highlightBias: (r: 10.0, g: 0.0, b: -10.0),
                shadowBias: (r: 4.0, g: 0.0, b: -4.0),
                lightsBias: -4.0,
                darksBias: 14.0,
                whitesBias: 8.0,
                blacksBias: 6.0,
                targetSpan: 238.0,
                baseContrastBoost: 56.0,
                maxContrast: 180.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.46,
                mutedSaturationThreshold: 0.26
            )
        case .ecn2:
            return FlavorProfile(
                targetMid: 134.0,
                targetWhite: 229.0,
                targetBlack: 14.0,
                hiCeiling: 244.0,
                brightGain: 465.0,
                warmBias: (r: 8.0, g: 0.0, b: -8.0),
                highlightBias: (r: 8.0, g: 0.0, b: -8.0),
                shadowBias: (r: -6.0, g: 0.0, b: 6.0),
                lightsBias: -24.0,
                darksBias: 16.0,
                whitesBias: -16.0,
                blacksBias: 14.0,
                targetSpan: 226.0,
                baseContrastBoost: 34.0,
                maxContrast: 140.0,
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
                                let isWarmChroma = (r > b + 28 && relChroma > 0.36 && luma >= 45)
                                if !isSkyHue && !isWarmChroma {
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

    // MARK: - V2 Engine (Physics + Color Constancy + Session Graph + Closed-Loop Oklab Solver)

    /// Input frame descriptor for `AutoGrade.solveV2`.
    public struct FrameInputV2: Sendable {
        public var index: Int
        public var stats: FrameStats
        public var image: ImageU8?
        public var semantic: SemanticFrameContext?

        public init(
            index: Int,
            stats: FrameStats,
            image: ImageU8? = nil,
            semantic: SemanticFrameContext? = nil
        ) {
            self.index = index
            self.stats = stats
            self.image = image
            self.semantic = semantic
        }
    }

    /// Convenience overload analyzing thumbnail images (with optional Vision semantic hints).
    /// // INTEGRATION_HOOK: WS-5 RollManager+AutoGrade can pass `frameImageU8` batches directly here.
    public static func solveV2(
        images: [(index: Int, image: ImageU8, semantic: SemanticFrameContext?)],
        options: SolveOptions = SolveOptions()
    ) -> SolveOutputV2 {
        let inputs = images.map { item in
            FrameInputV2(
                index: item.index,
                stats: analyze(image: item.image),
                image: item.image,
                semantic: item.semantic
            )
        }
        return solveV2(frames: inputs, options: options)
    }

    /// Convenience overload accepting stats-only frames (matching legacy `solve` tuple shape).
    public static func solveV2(
        frames: [(index: Int, stats: FrameStats)],
        options: SolveOptions = SolveOptions()
    ) -> SolveOutputV2 {
        let inputs = frames.map { FrameInputV2(index: $0.index, stats: $0.stats) }
        return solveV2(frames: inputs, options: options)
    }

    /// Builds a lighting-session summary without re-running the closed-loop pixel solver.
    /// // INTEGRATION_HOOK: WS-5 can use this to populate `RollManager.autoGradeSessionSummary`.
    public static func buildSessionSummary(
        frames: [FrameInputV2],
        options: SolveOptions = SolveOptions()
    ) -> AutoGradeSessionSummary {
        guard !frames.isEmpty else { return AutoGradeSessionSummary(sessions: []) }
        let p = profile(for: options.flavor)
        let physics = FilmPhysics.analyze(
            input: options.filmPhysics,
            stats: frames.first?.stats,
            fallbackFlavor: options.flavor,
            isGrey: options.isGrey,
            isSlide: options.isSlide
        )
        let effectiveGrey = options.isGrey || physics.emulsionClass == .bwNegative
        let nodes: [RollSessionGraph.FrameNode] = frames.map { f in
            let illum = f.image.map {
                ColorConstancy.estimate(image: $0, stats: f.stats, semantic: f.semantic)
            } ?? ColorConstancy.estimate(from: f.stats)
            let ev = FilmPhysics.estimateEVShift(stats: f.stats, targetMidLuma: p.targetMid)
            return RollSessionGraph.FrameNode(
                index: f.index,
                stats: f.stats,
                illuminant: illum,
                evShift: ev,
                semantic: f.semantic
            )
        }
        return RollSessionGraph.cluster(
            nodes: nodes,
            isGrey: effectiveGrey,
            enabled: options.useSessionGraph,
            anchorFrameIndices: options.anchorFrameIndices
        ).summary
    }

    /// Full Auto Grade V2 pipeline:
    /// 1. Multi-illuminant color constancy (Shades of Grey + Grey Edge + specular anchor + CCT/Duv + skin/sky exclusion)
    /// 2. Film stock & aging physics (`dmin` orange-mask/base-fog score, ECN-2/C-41/B&W/Slide priors, EV shift)
    /// 3. Lighting-session graph clustering & anchor selection (illuminant + EV + optional FeaturePrint/embedding)
    /// 4. Analytical warm-start respecting `MoodMode` & `BWGrade`
    /// 5. Closed-loop Oklab coordinate-descent optimizer matching `Colour.applyZoneAdjust` (including `whites`/`blacks`),
    ///    skin-hue protection, `AutoGradeScope` masking, `TasteBias`, and `-500...500` / `-5...5` safety clamps.
    public static func solveV2(
        frames: [FrameInputV2],
        options: SolveOptions = SolveOptions()
    ) -> SolveOutputV2 {
        guard !frames.isEmpty else { return SolveOutputV2() }

        let n = frames.count
        let p = profile(for: options.flavor)
        let basePhysics = FilmPhysics.analyze(
            input: options.filmPhysics,
            stats: frames[0].stats,
            fallbackFlavor: options.flavor,
            isGrey: options.isGrey,
            isSlide: options.isSlide
        )
        let effectiveGrey = options.isGrey || basePhysics.emulsionClass == .bwNegative
        let mood = options.moodMode
        let scope = options.scope

        // 1. Per-frame illuminant estimation, EV shift, and scene classification
        let illuminants: [ColorConstancy.IlluminantEstimate] = frames.map { f in
            if effectiveGrey {
                return ColorConstancy.IlluminantEstimate(
                    cctKelvin: 5500, tintDuv: 0, confidence: 1.0
                )
            }
            if let img = f.image {
                return ColorConstancy.estimate(image: img, stats: f.stats, semantic: f.semantic)
            }
            return ColorConstancy.estimate(from: f.stats)
        }
        let evShifts: [Double] = frames.map { FilmPhysics.estimateEVShift(stats: $0.stats, targetMidLuma: p.targetMid) }
        let scenes: [SceneProfile] = frames.map { understandScene($0.stats) }

        // 2. Roll lighting-session graph clustering
        let graphNodes: [RollSessionGraph.FrameNode] = (0..<n).map { i in
            RollSessionGraph.FrameNode(
                index: frames[i].index,
                stats: frames[i].stats,
                illuminant: illuminants[i],
                evShift: evShifts[i],
                semantic: frames[i].semantic
            )
        }
        let graph = RollSessionGraph.cluster(
            nodes: graphNodes,
            isGrey: effectiveGrey,
            enabled: options.useSessionGraph,
            anchorFrameIndices: options.anchorFrameIndices
        )

        // 3. Analytical warm-start (per lighting-session cluster so each session pools its own exposure/contrast/WB baseline)
        var legacyBase: [Int: Result] = [:]
        legacyBase.reserveCapacity(n)
        let framesBySession = Dictionary(grouping: frames) { graph.sessionAssignments[$0.index] ?? 0 }
        for (_, sessionFrames) in framesBySession {
            let sRes = solve(
                frames: sessionFrames.map { ($0.index, $0.stats) },
                isGrey: effectiveGrey,
                flavor: options.flavor
            )
            for (k, v) in sRes { legacyBase[k] = v }
        }

        let bwGradeMod = bwGradeParameters(options.bwGrade, isGrey: effectiveGrey)
        let selectedLabLook: LabLookKind = (options.useLabLookDNA && !effectiveGrey && !options.isSlide)
            ? options.flavor.labLookKind
            : .none

        var outResults: [Int: AutoGradeResultV2] = [:]
        outResults.reserveCapacity(n)

        var allDeltaEs: [Double] = []
        var allCCTs: [Double] = []
        var maxAging = basePhysics.agingScore
        var maxAgingPhysics = basePhysics
        var skinFrameCount = 0

        for i in 0..<n {
            let f = frames[i]
            let s = f.stats
            let sc = scenes[i]
            let illum = illuminants[i]
            let ev = evShifts[i]
            let sid = graph.sessionAssignments[f.index] ?? 0
            let sessionCast = graph.pooledCastBySession[sid] ?? illum.logCast
            let sessionHiRes = graph.pooledHighlightResBySession[sid] ?? .zero
            let sessionShRes = graph.pooledShadowResBySession[sid] ?? .zero
            let sessionSize = graph.sessions.first(where: { $0.sessionID == sid })?.frameIndices.count ?? 1

            let framePhysics = FilmPhysics.analyze(
                input: options.filmPhysics,
                stats: s,
                fallbackFlavor: options.flavor,
                isGrey: effectiveGrey,
                isSlide: options.isSlide
            )
            if framePhysics.agingScore > maxAging {
                maxAging = framePhysics.agingScore
                maxAgingPhysics = framePhysics
            }

            let hasSkin: Bool
            if effectiveGrey {
                hasSkin = false
            } else if let sem = f.semantic {
                hasSkin = sem.hasFaces && sem.skinFraction >= 0.005
            } else {
                hasSkin = illum.skinExcludedFraction >= 0.06 || s.warmSubjectFrac >= 0.22
            }
            if hasSkin { skinFrameCount += 1 }

            // Compute mood-adapted illuminant cast (session-pooled with lighting-shift relaxation so fog isn't pulled pink by sky/snow)
            let blendedRawCast: SIMD3<Double>
            if effectiveGrey {
                blendedRawCast = .zero
            } else if sessionSize > 1 {
                let diff = max(
                    abs(illum.logCastR - sessionCast.x),
                    max(abs(illum.logCastG - sessionCast.y), abs(illum.logCastB - sessionCast.z))
                )
                let lightingShiftRelax = min(0.38, max(0.0, (diff - 0.025) * 3.0))
                let poolW = min(0.84, max(0.28, 0.56 + (1.0 - illum.confidence) * 0.22 - lightingShiftRelax * illum.confidence))
                blendedRawCast = sessionCast * poolW + illum.logCast * (1.0 - poolW)
            } else {
                let damp = 0.85 * (0.45 + 0.55 * illum.confidence)
                blendedRawCast = illum.logCast * damp
            }
            // Preserve golden daylight warmth (4800K–6500K) continuously in Natural/Preserve Mood so golden sunlight
            // and autumn larches are not cooled toward sterile D65. Gate on min(frame CCT, session-pooled CCT)
            // so noisy dark frames inside a tungsten session always keep full tungsten correction.
            let cctAxis = SIMD3<Double>(1.0 / 2.0.squareRoot(), 0.0, -1.0 / 2.0.squareRoot())
            let tintAxis = SIMD3<Double>(-1.0 / 6.0.squareRoot(), 2.0 / 6.0.squareRoot(), -1.0 / 6.0.squareRoot())
            var daylightRampT = 0.0
            let daylightBalancedCast: SIMD3<Double>
            if !effectiveGrey && (mood == .natural || mood == .preserveMood) {
                let blendedLinLog = blendedRawCast * 2.2
                let blendedLinRGB = SIMD3<Float>(
                    Float(pow(10.0, blendedLinLog.x)),
                    Float(pow(10.0, blendedLinLog.y)),
                    Float(pow(10.0, blendedLinLog.z))
                )
                let blendedCCT = ColorConstancy.estimateCCTKelvin(fromLinearRGB: blendedLinRGB)
                let effCCT = min(illum.cctKelvin, blendedCCT)
                if effCCT > 4800.0 {
                    daylightRampT = min(max((effCCT - 4800.0) / 600.0, 0.0), 1.0)
                }
                if daylightRampT > 0.0 && blendedRawCast.x > blendedRawCast.z {
                    let t = daylightRampT
                    let floorFactor = (s.warmSubjectFrac >= 0.22 || s.skyCoolFrac >= 0.04) ? 0.22 : 0.35
                    let cctScale = 1.0 - t * (1.0 - floorFactor)
                    let warmProj = max(0.0, simd_dot(blendedRawCast, cctAxis))
                    let tintProj = simd_dot(blendedRawCast, tintAxis)
                    let tintScale = tintProj < 0.0 ? (1.0 - t * 0.65) : 1.0
                    let recombined = cctAxis * (warmProj * cctScale) + tintAxis * (tintProj * tintScale)
                    let m = (recombined.x + recombined.y + recombined.z) / 3.0
                    daylightBalancedCast = SIMD3<Double>(recombined.x - m, recombined.y - m, recombined.z - m)
                } else {
                    daylightBalancedCast = blendedRawCast
                }
            } else {
                daylightBalancedCast = blendedRawCast
            }
            let adaptedCast = effectiveGrey
                ? SIMD3<Double>.zero
                : ColorConstancy.applyMoodAdaptation(logCast: daylightBalancedCast, moodMode: mood)

            // Flavor warm bias disabled in neutral/exactMatch modes and scaled down on preserveMood
            let warmScale: Double = effectiveGrey ? 0.0 : ((mood == .exactMatch || mood == .neutral) ? 0.0 : mood.cctAdaptationFactor)
            let warmRGB = (
                p.warmBias.r * warmScale,
                p.warmBias.g * warmScale,
                p.warmBias.b * warmScale
            )

            // Analytical warm-start anchored on V1's proven filmic curve + session-pooled constancy & anti-green shadow guard
            var warmStart = legacyBase[f.index] ?? Result()
            var frameMaxShadowGreen: Int32 = 5
            let moodCross = mood.tintAdaptationFactor
            var useMeasuredHi = false
            var hiMeasured = SIMD3<Double>.zero
            var useMeasuredSh = false
            var shEffMix = SIMD3<Double>.zero
            let hiGain: Double = 920.0
            let hasHiPrior = simd_length(framePhysics.highlightCrossoverPrior) >= 1e-4
            let hasShadowPrior = simd_length(framePhysics.shadowCrossoverPrior) >= 1e-4
            if !effectiveGrey {
                let wbRGB = snapZeroCenteredRGB(
                    -adaptedCast.x * 1100.0 + warmRGB.0,
                    -adaptedCast.y * 1100.0 + warmRGB.1,
                    -adaptedCast.z * 1100.0 + warmRGB.2,
                    limit: 220
                )
                warmStart.red = wbRGB.0
                warmStart.green = wbRGB.1
                warmStart.blue = wbRGB.2

                // Vision face-only gentle backlit portrait lift (never fires on landscapes/golden foliage)
                if let sem = f.semantic, sem.hasFaces,
                   (sc.kind == .backlitSilhouette || sc.kind == .lowKeyShadow || s.y50 < 95.0) {
                    warmStart.brightness = snapTo5(Double(warmStart.brightness) + 20.0, deadzone: 5.0, range: -180...240)
                    warmStart.darks = snapTo5(Double(warmStart.darks) + 20.0, deadzone: 5.0, range: -45...75)
                }

                let frameHiRes = (illum.highlightCast - blendedRawCast) * (0.65 * illum.highlightConfidence)
                let hasSessionHi = max(abs(sessionHiRes.x), max(abs(sessionHiRes.y), abs(sessionHiRes.z))) > 1e-6
                let rawHiMeasured = (sessionSize > 1 && hasSessionHi) ? (0.65 * sessionHiRes + 0.35 * frameHiRes) : frameHiRes
                if daylightRampT > 0.0 && rawHiMeasured.x > rawHiMeasured.z {
                    let warmHiProj = max(0.0, simd_dot(rawHiMeasured, cctAxis))
                    let tintHiProj = simd_dot(rawHiMeasured, tintAxis)
                    let hiCctScale = 1.0 - daylightRampT * 0.78
                    let hiTintScale = tintHiProj < 0.0 ? (1.0 - daylightRampT * 0.65) : 1.0
                    let recombined = cctAxis * (warmHiProj * hiCctScale) + tintAxis * (tintHiProj * hiTintScale)
                    let m = (recombined.x + recombined.y + recombined.z) / 3.0
                    hiMeasured = SIMD3<Double>(recombined.x - m, recombined.y - m, recombined.z - m)
                } else {
                    hiMeasured = rawHiMeasured
                }
                let measuredHiMag = max(abs(hiMeasured.x), max(abs(hiMeasured.y), abs(hiMeasured.z))) * hiGain * moodCross
                useMeasuredHi = measuredHiMag >= 7.0
                let hiMix = (useMeasuredHi ? (hiMeasured * hiGain) : .zero)
                    + (hasHiPrior ? (framePhysics.highlightCrossoverPrior * 2000.0) : .zero)
                let hiRGB = snapZeroCenteredRGB(
                    (-hiMix.x + p.highlightBias.r) * moodCross,
                    (-hiMix.y + p.highlightBias.g) * moodCross,
                    (-hiMix.z + p.highlightBias.b) * moodCross,
                    limit: 90,
                    deadzone: 7.0
                )

                // Session-pooled, heavily damped shadow crossover with anti-green guard to prevent milky green shadows.
                let frameShRes = (illum.shadowCast - blendedRawCast) * illum.shadowConfidence
                let hasSessionSh = max(abs(sessionShRes.x), max(abs(sessionShRes.y), abs(sessionShRes.z))) > 1e-6
                let shPooled = (sessionSize > 1 && hasSessionSh)
                    ? (0.70 * sessionShRes + 0.30 * frameShRes)
                    : (frameShRes * 0.50)
                let measuredShMag = max(abs(shPooled.x), max(abs(shPooled.y), abs(shPooled.z))) * 0.25 * 420.0 * moodCross
                useMeasuredSh = measuredShMag >= 8.0
                shEffMix = (useMeasuredSh ? (shPooled * 0.25) : .zero)
                    + (hasShadowPrior ? framePhysics.shadowCrossoverPrior : .zero)
                let rawShG = (-shEffMix.y * 420.0 + p.shadowBias.g) * moodCross
                let isConfirmedRollMagenta = (sessionSize >= 4 && sessionShRes.y < -0.055)
                    || (sessionSize >= 3 && sessionShRes.y < -0.035 && framePhysics.agingScore >= 0.35)
                frameMaxShadowGreen = isConfirmedRollMagenta ? 15 : 5
                let clampedShG = min(rawShG, Double(frameMaxShadowGreen))
                let shGExcess = rawShG - clampedShG
                var shRGB = snapZeroCenteredRGB(
                    (-shEffMix.x * 420.0 + p.shadowBias.r) * moodCross + shGExcess * 0.5,
                    clampedShG,
                    (-shEffMix.z * 420.0 + p.shadowBias.b) * moodCross + shGExcess * 0.5,
                    limit: 25,
                    deadzone: 8.0
                )
                // Preserve zero-sum invariant if snapping pushed shadowGreen past frameMaxShadowGreen.
                if shRGB.1 > frameMaxShadowGreen {
                    let excess = shRGB.1 - frameMaxShadowGreen
                    shRGB.1 = frameMaxShadowGreen
                    let half = excess / 2
                    shRGB.0 = min(max(shRGB.0 + half, -25), 25)
                    shRGB.2 = min(max(shRGB.2 + (excess - half), -25), 25)
                    let rem = shRGB.0 + shRGB.1 + shRGB.2
                    if rem != 0 {
                        if abs(shRGB.0 - rem) <= 25 { shRGB.0 -= rem }
                        else if abs(shRGB.2 - rem) <= 25 { shRGB.2 -= rem }
                    }
                }
                warmStart.highlightRed = hiRGB.0
                warmStart.highlightGreen = hiRGB.1
                warmStart.highlightBlue = hiRGB.2
                warmStart.shadowRed = shRGB.0
                warmStart.shadowGreen = shRGB.1
                warmStart.shadowBlue = shRGB.2

                if framePhysics.emulsionClass == .ecn2CinemaNegative {
                    warmStart.contrast = snapTo5(Double(warmStart.contrast) * framePhysics.contrastPriorScale, deadzone: 8.0, range: 10...140)
                }
                if sc.kind == .backlitSilhouette {
                    let minL = snapTo5(-35.0 + p.lightsBias * 0.5, deadzone: 0.0, range: -75...40)
                    let maxD = snapTo5(40.0 + p.darksBias * 0.6, deadzone: 0.0, range: -45...75)
                    let minW = snapTo5(-50.0 + p.whitesBias * 0.5, deadzone: 0.0, range: -90...55)
                    warmStart.lights = max(warmStart.lights, minL)
                    warmStart.darks = min(warmStart.darks, maxD)
                    warmStart.whites = max(warmStart.whites, minW)
                }
            } else {
                warmStart.contrast = snapTo5(
                    Double(warmStart.contrast) * bwGradeMod.contrastScale + bwGradeMod.contrastOffset,
                    deadzone: 8.0,
                    range: -80...260
                )
                warmStart.brightness = snapTo5(
                    Double(warmStart.brightness) + bwGradeMod.brightnessOffset,
                    deadzone: 8.0,
                    range: -200...240
                )
                warmStart.whites = snapTo5(Double(warmStart.whites) + bwGradeMod.whitesOffset, deadzone: 6.0, range: -200...180)
                warmStart.blacks = snapTo5(Double(warmStart.blacks) + bwGradeMod.blacksOffset, deadzone: 6.0, range: -200...160)
            }

            let finalResult: Result
            let residualDeltaE: Double?
            let skinProtected: Bool
            let crossoverCorrected: Bool

            if options.useClosedLoop {
                let samples: [ClosedLoopSolver.SamplePixel]
                if let img = f.image {
                    samples = ClosedLoopSolver.samplePixels(from: img, semantic: f.semantic, maxSamples: 144)
                } else {
                    samples = ClosedLoopSolver.samplePixels(fromStats: s)
                }

                // Build perceptual Oklab targets honoring scene understanding, flavor, BWGrade, and film physics
                let rawMidTarget: Double
                switch sc.kind {
                case .brightCloudOrSnow:
                    // Keep snow/bright clouds luminous (~185–205) rather than pulling them down to mid-grey.
                    rawMidTarget = max(p.targetMid + 48.0, min(208.0, s.y50 + 6.0))
                case .backlitSilhouette:
                    // Gentle shadow lift preserving each flavor's midtone character without forcing silhouettes to mid-grey.
                    let flavorMidDelta = (p.targetMid - 138.0) * 0.5
                    rawMidTarget = min(p.targetMid + sc.targetMidOffset, s.y50 + (s.y50 < 35.0 ? 14.0 : 20.0) + flavorMidDelta)
                case .lowKeyShadow:
                    rawMidTarget = min(p.targetMid + sc.targetMidOffset, s.y50 + (s.y50 < 35.0 ? 14.0 : 22.0))
                case .flatHazy, .standard:
                    rawMidTarget = p.targetMid + sc.targetMidOffset
                }
                let midSrgb = min(max((rawMidTarget + bwGradeMod.midOffset) / 255.0, 0.25), 0.85)
                var whtSrgb = min(max((p.targetWhite + (sc.kind == .brightCloudOrSnow ? 6.0 : 0.0) + bwGradeMod.whiteOffset) / 255.0, 0.78), 0.98)
                var blkSrgb = min(max((p.targetBlack + bwGradeMod.blackOffset) / 255.0, 0.015), 0.20)
                // Relax endpoint targets for naturally high-DR frames (bright sky/sun or rich silhouettes)
                // so the closed-loop solver doesn't slam lights/whites/contrast to their floor.
                let origP98 = min(max(s.y98 / 255.0, 0.0), 1.0)
                let origP02 = min(max(s.y02 / 255.0, 0.0), 1.0)
                if origP98 > whtSrgb && (sc.kind == .backlitSilhouette || s.y02 < 24.0) {
                    whtSrgb = min(0.985, whtSrgb + (min(origP98, 0.985) - whtSrgb) * 0.75)
                }
                if origP02 < blkSrgb && (sc.kind == .backlitSilhouette || sc.kind == .lowKeyShadow || s.y98 > 220.0) {
                    blkSrgb = max(0.025, blkSrgb - (blkSrgb - max(origP02, 0.025)) * 0.75)
                }
                var hiSrgb = min(max((min(p.targetWhite, p.hiCeiling - 8.0) - 6.0) / 255.0, 0.72), 0.95)
                let origP95 = min(max(s.y95 / 255.0, 0.0), 1.0)
                if origP95 > hiSrgb && (sc.kind == .backlitSilhouette || sc.kind == .lowKeyShadow || s.y02 < 24.0) {
                    hiSrgb = min(0.96, hiSrgb + (min(origP95, 0.96) - hiSrgb) * 0.80)
                }
                // Anchor shadow target near the scene's own shifted lower quartile while preserving flavor shadow bias.
                let estPostY25 = min(max(s.y25 + Double(warmStart.brightness) * 0.14 + Double(warmStart.darks) * 0.10 + p.darksBias * 0.25, 8.0), 120.0)
                let shSrgb = min(max(estPostY25 / 255.0, 0.04), 0.45)

                let midL = Oklab.srgbToOklab(SIMD3<Float>(Float(midSrgb), Float(midSrgb), Float(midSrgb))).L
                let whtL = Oklab.srgbToOklab(SIMD3<Float>(Float(whtSrgb), Float(whtSrgb), Float(whtSrgb))).L
                let blkL = Oklab.srgbToOklab(SIMD3<Float>(Float(blkSrgb), Float(blkSrgb), Float(blkSrgb))).L
                let hiL = Oklab.srgbToOklab(SIMD3<Float>(Float(hiSrgb), Float(hiSrgb), Float(hiSrgb))).L
                let shL = Oklab.srgbToOklab(SIMD3<Float>(Float(shSrgb), Float(shSrgb), Float(shSrgb))).L

                // Convert mood-adapted log10 correction + warmBias into target Oklab (da, db) shift
                let targetGlobalAB = logCastToOklabShift(
                    SIMD3<Double>(
                        -adaptedCast.x + warmRGB.0 / 1100.0,
                        -adaptedCast.y + warmRGB.1 / 1100.0,
                        -adaptedCast.z + warmRGB.2 / 1100.0
                    )
                )
                let hiBiasLog = SIMD3<Double>(p.highlightBias.r / 2100.0, p.highlightBias.g / 2100.0, p.highlightBias.b / 2100.0)
                let shBiasLog = SIMD3<Double>(p.shadowBias.r / 1860.0, p.shadowBias.g / 1860.0, p.shadowBias.b / 1860.0)
                let hasHiBias = p.highlightBias.r != 0 || p.highlightBias.g != 0 || p.highlightBias.b != 0
                let hasShadowBias = p.shadowBias.r != 0 || p.shadowBias.g != 0 || p.shadowBias.b != 0
                // Evaluate highlight/shadow shift targets at the matching zone probe linear luminance
                // (sRGB 0.80 -> 0.604, ~2100 units/log10; sRGB 0.24 -> 0.0467, ~1860 units/log10)
                // with measured crossover deadzone gated independently of flavor biases.
                let hiMeasuredLog = (useMeasuredHi ? (-hiMeasured * (hiGain / 2100.0)) : .zero)
                    + (hasHiPrior ? (-framePhysics.highlightCrossoverPrior * (2000.0 / 2100.0)) : .zero)
                let targetHiAB: SIMD2<Float>
                if useMeasuredHi || hasHiPrior || hasHiBias {
                    targetHiAB = logCastToOklabShift((hiMeasuredLog + hiBiasLog) * mood.tintAdaptationFactor, base: 0.604)
                } else {
                    targetHiAB = .zero
                }
                let effShLog = ((useMeasuredSh || hasShadowPrior) ? (-shEffMix * (420.0 / 1860.0)) : .zero) + shBiasLog
                let targetShAB: SIMD2<Float>
                if useMeasuredSh || hasShadowPrior || hasShadowBias {
                    targetShAB = logCastToOklabShift(effShLog * mood.tintAdaptationFactor, base: 0.0467)
                } else {
                    targetShAB = .zero
                }

                // Flavor-specific positive filmic contrast bounds preserving visible lab separation.
                let flavorContrastRange: ClosedRange<Int32>
                if effectiveGrey {
                    flavorContrastRange = -60...240
                } else {
                    switch options.flavor {
                    case .noritsu:    flavorContrastRange = 15...95
                    case .ecn2:       flavorContrastRange = 10...95
                    case .carmencita: flavorContrastRange = 25...135
                    case .pakon:      flavorContrastRange = 45...165
                    case .nlp:        flavorContrastRange = 55...175
                    case .frontier:   flavorContrastRange = 80...185
                    }
                }
                let preferredContrast: Int32? = effectiveGrey
                    ? nil
                    : min(max(Int32(p.baseContrastBoost.rounded()), flavorContrastRange.lowerBound), flavorContrastRange.upperBound)

                // Calibrated saturation targets & bounds per flavor (capped at +2 max; +1 max on fog/mist overcast frames).
                let isFogOrOvercastMist = s.c85 < 0.14 || s.brightNeutralFrac >= 0.20
                let baseC85: Float
                let prefSat: Int32
                let minSat: Int32
                let maxSat: Int32
                if mood == .exactMatch {
                    baseC85 = Float(max(0.08, s.c85 * 0.35))
                    prefSat = 0
                    minSat = 0
                    maxSat = 1
                } else {
                    let flavorBaseC85: Float
                    let flavorPrefSat: Int32
                    let flavorMinSat: Int32
                    let flavorMaxSat: Int32
                    switch options.flavor {
                    case .frontier:
                        flavorBaseC85 = 0.168; flavorPrefSat = 2
                        flavorMinSat = s.c85 > 0.30 ? 0 : 1
                        flavorMaxSat = 2
                    case .pakon, .nlp, .carmencita:
                        flavorBaseC85 = options.flavor == .nlp ? 0.158 : (options.flavor == .carmencita ? 0.156 : 0.150)
                        flavorPrefSat = s.c85 > 0.34 ? 1 : 2
                        flavorMinSat = 0
                        flavorMaxSat = 2
                    case .noritsu:
                        flavorBaseC85 = 0.142; flavorPrefSat = 1
                        flavorMinSat = 0
                        flavorMaxSat = 2
                    case .ecn2:
                        flavorBaseC85 = 0.125; flavorPrefSat = 1
                        flavorMinSat = 0
                        flavorMaxSat = 1
                    }
                    let stockChromaAdj = Float(framePhysics.saturationPriorOffset * 0.015)
                    baseC85 = min(max(flavorBaseC85 + stockChromaAdj, 0.10), 0.20)
                    let effFlavorMax: Int32 = isFogOrOvercastMist ? min(flavorMaxSat, 1) : flavorMaxSat
                    let effFlavorMin: Int32 = min(flavorMinSat, effFlavorMax)
                    let stockSatShift = Int32(framePhysics.saturationPriorOffset.rounded())
                    prefSat = min(max(flavorPrefSat + stockSatShift, effFlavorMin), effFlavorMax)
                    minSat = effFlavorMin
                    maxSat = effFlavorMax
                }

                let target = ClosedLoopSolver.TargetSpec(
                    targetMidL: midL,
                    targetWhiteL: whtL,
                    targetBlackL: blkL,
                    targetHighL: hiL,
                    targetShadowL: shL,
                    targetNeutralShiftAB: effectiveGrey ? .zero : targetGlobalAB,
                    targetHighlightShiftAB: effectiveGrey ? .zero : targetHiAB,
                    targetShadowShiftAB: effectiveGrey ? .zero : targetShAB,
                    targetChroma85: effectiveGrey ? 0.0 : baseC85,
                    preferredSaturation: effectiveGrey ? 0 : prefSat,
                    minSaturation: effectiveGrey ? 0 : minSat,
                    maxSaturation: effectiveGrey ? 0 : maxSat,
                    preferredSkinHueRadians: Oklab.preferredSkinHueRadians,
                    protectSkin: hasSkin,
                    isGrey: effectiveGrey,
                    scope: scope,
                    moodMode: mood,
                    wbConfidence: Float(illum.confidence),
                    highlightConfidence: Float(illum.highlightConfidence),
                    shadowConfidence: Float(illum.shadowConfidence),
                    contrastRegularization: Float(1.0 / max(framePhysics.contrastPriorScale, 0.7)),
                    contrastRange: flavorContrastRange,
                    lightsRange: effectiveGrey ? -220...180 : -75...40,
                    darksRange: effectiveGrey ? -180...180 : -45...75,
                    whitesRange: effectiveGrey ? -200...180 : -90...55,
                    blacksRange: effectiveGrey ? -200...160 : -75...35,
                    shadowCrossLimit: 25,
                    maxShadowGreen: frameMaxShadowGreen,
                    maxToneDeltaFromInitial: effectiveGrey ? 35 : 25,
                    preferredContrast: preferredContrast
                )

                let sol = ClosedLoopSolver.solve(
                    samples: samples,
                    initial: warmStart,
                    target: target,
                    tasteBias: options.tasteBias
                )
                finalResult = sol.result
                residualDeltaE = sol.residualDeltaE
                skinProtected = sol.skinProtected
                crossoverCorrected = sol.crossoverCorrected
                allDeltaEs.append(sol.residualDeltaE)
            } else {
                let biased = ClosedLoopSolver.applyTasteBiasAndClamp(
                    warmStart,
                    bias: options.tasteBias,
                    scope: scope,
                    isGrey: effectiveGrey
                )
                finalResult = biased
                residualDeltaE = nil
                skinProtected = hasSkin
                crossoverCorrected = biased.highlightRed != 0 || biased.highlightGreen != 0 || biased.highlightBlue != 0
                    || biased.shadowRed != 0 || biased.shadowGreen != 0 || biased.shadowBlue != 0
            }

            if !effectiveGrey { allCCTs.append(illum.cctKelvin) }

            let diagnosis = buildFrameDiagnosis(
                result: finalResult,
                scene: sc,
                illuminant: illum,
                physics: framePhysics,
                evShift: ev,
                sessionID: sid,
                mood: mood,
                scope: scope,
                bwGrade: options.bwGrade,
                isGrey: effectiveGrey,
                skinProtected: skinProtected,
                crossoverCorrected: crossoverCorrected,
                residualDeltaE: residualDeltaE,
                semantic: f.semantic
            )
            outResults[f.index] = AutoGradeResultV2(
                result: finalResult,
                labLook: selectedLabLook,
                diagnosis: diagnosis
            )
        }

        // 4. Roll-level diagnosis summary
        let medEV = median(evShifts)
        let medCCT: Double? = effectiveGrey || allCCTs.isEmpty ? nil : median(allCCTs)
        let meanDE: Double? = allDeltaEs.isEmpty ? nil : allDeltaEs.reduce(0.0, +) / Double(allDeltaEs.count)
        let sessionCount = graph.sessions.count
        let rollSummaryText: String
        if effectiveGrey {
            rollSummaryText = "B&W \(options.bwGrade.shortName) · \(n) frames across \(sessionCount) \(sessionCount == 1 ? "session" : "sessions")"
        } else {
            let cctStr = medCCT.map { " · ~\(Int(($0 / 50.0).rounded()) * 50)K" } ?? ""
            rollSummaryText = "\(options.flavor.displayName) (\(mood.displayName)) · \(n) frames, \(sessionCount) \(sessionCount == 1 ? "session" : "sessions")\(cctStr)"
        }
        var rollTags: [String] = [options.flavor.displayName, mood.displayName]
        if maxAging >= 0.35 { rollTags.append("Aged Base") }
        if skinFrameCount > 0 { rollTags.append("\(skinFrameCount) Portraits") }
        if options.useClosedLoop { rollTags.append("Closed-Loop") }

        let rollDiag = AutoGradeDiagnosis(
            summary: rollSummaryText,
            exposureNote: formatExposureNote(ev: medEV),
            illuminantNote: medCCT.map { "Median CCT ~\(Int(($0 / 50.0).rounded()) * 50)K across \(sessionCount) lighting \(sessionCount == 1 ? "session" : "sessions")" },
            crossoverNote: nil,
            skinNote: skinFrameCount > 0 ? "Skin hue protection active on \(skinFrameCount)/\(n) frames" : nil,
            stockNote: maxAgingPhysics.stockLabel + (maxAgingPhysics.baseFogNote.map { " · \($0)" } ?? ""),
            detailLines: graph.sessions.map { "\($0.label) (\($0.frameIndices.count) frames)" },
            tags: rollTags,
            confidence: allCCTs.isEmpty ? 0.8 : illuminants.reduce(0.0) { $0 + $1.confidence } / Double(max(n, 1)),
            sessionID: nil,
            estimatedEVShift: medEV,
            estimatedCCTKelvin: medCCT,
            skinProtected: skinFrameCount > 0,
            filmAgingScore: maxAging,
            crossoverCorrected: outResults.values.contains { $0.diagnosis.crossoverCorrected },
            closedLoopResidualDeltaE: meanDE
        )

        let directorNotes: String? = (sessionCount > 1)
            ? "Detected \(sessionCount) lighting sessions: " + graph.sessions.map(\.label).joined(separator: ", ")
            : nil

        return SolveOutputV2(
            results: outResults,
            sessionAssignments: graph.sessionAssignments,
            rollSummary: rollDiag,
            labDirectorNotes: directorNotes,
            sessionSummary: graph.summary
        )
    }

    // MARK: - V2 Helpers

    private struct BWGradeModifiers {
        var contrastScale: Double = 1.0
        var contrastOffset: Double = 0.0
        var brightnessOffset: Double = 0.0
        var midOffset: Double = 0.0
        var whiteOffset: Double = 0.0
        var blackOffset: Double = 0.0
        var whitesOffset: Double = 0.0
        var blacksOffset: Double = 0.0
    }

    private static func bwGradeParameters(_ grade: BWGrade, isGrey: Bool) -> BWGradeModifiers {
        guard isGrey else { return BWGradeModifiers() }
        switch grade {
        case .soft15:
            return BWGradeModifiers(contrastScale: 0.72, contrastOffset: -15, midOffset: 4, whiteOffset: -4, blackOffset: 4, whitesOffset: -10, blacksOffset: 15)
        case .classic25:
            return BWGradeModifiers()
        case .punch35:
            return BWGradeModifiers(contrastScale: 1.25, contrastOffset: 25, midOffset: -4, whiteOffset: 4, blackOffset: -3, whitesOffset: 15, blacksOffset: -15)
        case .highKey:
            return BWGradeModifiers(contrastScale: 0.90, brightnessOffset: 30, midOffset: 20, whiteOffset: 5, blackOffset: 6, whitesOffset: 15, blacksOffset: 20)
        case .seleniumSplit:
            return BWGradeModifiers(contrastScale: 1.12, contrastOffset: 12, blackOffset: -3, blacksOffset: -12)
        }
    }

    /// Converts a small zero-centered log10 RGB shift into an approximate Oklab `(da, db)` shift around `base` linear reflectance.
    private static func logCastToOklabShift(_ logShift: SIMD3<Double>, base: Double = 0.184) -> SIMD2<Float> {
        let r = Float(min(max(base * pow(10.0, logShift.x * 2.2), 0.0), 1.0))
        let g = Float(min(max(base * pow(10.0, logShift.y * 2.2), 0.0), 1.0))
        let b = Float(min(max(base * pow(10.0, logShift.z * 2.2), 0.0), 1.0))
        let lab = Oklab.linearToOklab(SIMD3<Float>(r, g, b))
        return SIMD2<Float>(lab.a, lab.b)
    }

    private static func formatExposureNote(ev: Double) -> String {
        let rounded = String(format: "%+.1f EV", ev)
        if ev <= -0.6 {
            return "\(rounded) (underexposed) — lifted midtones while protecting highlights"
        } else if ev >= 0.6 {
            return "\(rounded) (overexposed) — anchored highlights and shadow depth"
        }
        return "\(rounded) (balanced)"
    }

    private static func buildFrameDiagnosis(
        result: Result,
        scene: SceneProfile,
        illuminant: ColorConstancy.IlluminantEstimate,
        physics: FilmPhysics.FilmPhysicsProfile,
        evShift: Double,
        sessionID: Int,
        mood: MoodMode,
        scope: AutoGradeScope,
        bwGrade: BWGrade,
        isGrey: Bool,
        skinProtected: Bool,
        crossoverCorrected: Bool,
        residualDeltaE: Double?,
        semantic: SemanticFrameContext?
    ) -> AutoGradeDiagnosis {
        let exposureNote = formatExposureNote(ev: evShift)
        let cctRounded = Int((illuminant.cctKelvin / 50.0).rounded()) * 50
        let illumNote: String? = isGrey ? nil : String(
            format: "~%dK (Duv %+.003f) · %@ (%.0f%% CCT / %.0f%% tint)",
            cctRounded,
            illuminant.tintDuv,
            mood.displayName,
            mood.cctAdaptationFactor * 100.0,
            mood.tintAdaptationFactor * 100.0
        )
        let crossNote: String? = crossoverCorrected
            ? "Corrected highlight/shadow crossover (Hi \(result.highlightRed)/\(result.highlightGreen)/\(result.highlightBlue), Sh \(result.shadowRed)/\(result.shadowGreen)/\(result.shadowBlue))"
            : nil
        let skinNote: String?
        if let faces = semantic?.faceCount, faces > 0 {
            skinNote = "Protected \(faces) \(faces == 1 ? "face" : "faces") from hue/chroma drift"
        } else if skinProtected {
            skinNote = "Protected skin-locus midtones"
        } else {
            skinNote = nil
        }
        let stockNote = physics.baseFogNote.map { "\(physics.stockLabel) · \($0)" } ?? physics.stockLabel

        var tags: [String] = []
        if scope != .all { tags.append(scope.displayName) }
        if isGrey {
            tags.append(bwGrade.shortName)
        } else {
            tags.append(cctRounded < 4000 ? "Tungsten" : (cctRounded > 6500 ? "Cool" : "Daylight"))
        }
        if skinProtected { tags.append("Skin Safe") }
        if physics.agingScore >= 0.35 { tags.append("Aged Base") }
        if crossoverCorrected { tags.append("X-Over") }
        if residualDeltaE != nil { tags.append("Closed-Loop") }

        var details: [String] = [
            "Scene: \(scene.kind.displayName) · Session S\(sessionID + 1)",
            "Endpoints: W \(result.whites >= 0 ? "+" : "")\(result.whites) / B \(result.blacks >= 0 ? "+" : "")\(result.blacks)",
        ]
        if let de = residualDeltaE {
            details.append(String(format: "Oklab residual ΔE OK: %.4f (%.1f ΔE×100)", de, de * 100.0))
        }
        if let fog = physics.baseFogNote {
            details.append(fog)
        }

        let summary: String
        if isGrey {
            summary = "B&W \(bwGrade.shortName) · \(String(format: "%+.1f EV", evShift)) · C \(result.contrast)"
        } else if scope == .wbOnly {
            summary = "WB ~\(cctRounded)K · RGB \(result.red)/\(result.green)/\(result.blue)"
        } else {
            summary = "\(scene.kind.displayName) · \(String(format: "%+.1f EV", evShift)), ~\(cctRounded)K\(skinProtected ? ", skin safe" : "")"
        }

        let confidence: Double
        if let de = residualDeltaE {
            let conv = max(0.0, min(1.0, 1.0 - de * 4.0))
            confidence = min(1.0, max(0.15, 0.55 * illuminant.confidence + 0.45 * conv))
        } else {
            confidence = illuminant.confidence
        }

        return AutoGradeDiagnosis(
            summary: summary,
            exposureNote: exposureNote,
            illuminantNote: illumNote,
            crossoverNote: crossNote,
            skinNote: skinNote,
            stockNote: stockNote,
            detailLines: details,
            tags: tags,
            confidence: confidence,
            sessionID: sessionID,
            estimatedEVShift: evShift,
            estimatedCCTKelvin: isGrey ? nil : illuminant.cctKelvin,
            skinProtected: skinProtected,
            filmAgingScore: physics.agingScore,
            crossoverCorrected: crossoverCorrected,
            closedLoopResidualDeltaE: residualDeltaE
        )
    }
}
