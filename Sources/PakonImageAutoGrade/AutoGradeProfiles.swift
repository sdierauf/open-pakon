import Foundation
import simd
import PakonImageCore
// Intentional re-export so callers of `PakonImageAutoGrade` receive the shared contract types directly.
@_exported import PakonImageContracts

extension AutoGrade {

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
        public let contrastRange: ClosedRange<Int32>
        public let baseC85: Float
        public let darksLower: Int32
        public let maxBlacksLift: Int32
        public let recommendedClahe: Int32
    }

    public static func profile(for flavor: Flavor) -> FlavorProfile {
        switch flavor {
        case .pakon:
            return FlavorProfile(
                targetMid: 139.0,
                targetWhite: 235.0,
                targetBlack: 6.0,
                hiCeiling: 244.0,
                brightGain: 475.0,
                warmBias: (r: 8.0, g: 0.0, b: -8.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -10.0,
                darksBias: -4.0,
                whitesBias: -8.0,
                blacksBias: -6.0,
                targetSpan: 228.0,
                baseContrastBoost: 10.0,
                maxContrast: 155.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.44,
                mutedSaturationThreshold: 0.27,
                contrastRange: -50...70,
                baseC85: 0.158,
                darksLower: -25,
                maxBlacksLift: 0,
                recommendedClahe: 20
            )
        case .frontier:
            return FlavorProfile(
                targetMid: 136.0,
                targetWhite: 238.0,
                targetBlack: 5.0,
                hiCeiling: 247.0,
                brightGain: 470.0,
                warmBias: (r: 10.0, g: 0.0, b: -10.0),
                highlightBias: (r: 4.0, g: 0.0, b: -4.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -12.0,
                darksBias: -12.0,
                whitesBias: 0.0,
                blacksBias: -12.0,
                targetSpan: 236.0,
                baseContrastBoost: 42.0,
                maxContrast: 175.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.48,
                mutedSaturationThreshold: 0.30,
                contrastRange: -30...110,
                baseC85: 0.174,
                darksLower: -35,
                maxBlacksLift: 0,
                recommendedClahe: 26
            )
        case .noritsu:
            return FlavorProfile(
                targetMid: 144.0,
                targetWhite: 236.0,
                targetBlack: 7.5,
                hiCeiling: 245.0,
                brightGain: 485.0,
                warmBias: (r: 8.0, g: 0.0, b: -8.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -10.0,
                darksBias: 4.0,
                whitesBias: -8.0,
                blacksBias: 0.0,
                targetSpan: 224.0,
                baseContrastBoost: -5.0,
                maxContrast: 130.0,
                baseSaturation: 1,
                vividSaturationThreshold: 0.42,
                mutedSaturationThreshold: 0.23,
                contrastRange: -60...55,
                baseC85: 0.142,
                darksLower: -20,
                maxBlacksLift: 0,
                recommendedClahe: 12
            )
        case .nlp:
            return FlavorProfile(
                targetMid: 144.0,
                targetWhite: 226.0,
                targetBlack: 3.5,
                hiCeiling: 235.0,
                brightGain: 475.0,
                warmBias: (r: 8.0, g: 0.0, b: -8.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -16.0,
                darksBias: 0.0,
                whitesBias: -18.0,
                blacksBias: -4.0,
                targetSpan: 218.0,
                baseContrastBoost: -20.0,
                maxContrast: 140.0,
                baseSaturation: 1,
                vividSaturationThreshold: 0.45,
                mutedSaturationThreshold: 0.26,
                contrastRange: -50...25,
                baseC85: 0.158,
                darksLower: -5,
                maxBlacksLift: 0,
                recommendedClahe: 16
            )
        case .carmencita:
            return FlavorProfile(
                targetMid: 144.0,
                targetWhite: 232.0,
                targetBlack: 9.0,
                hiCeiling: 242.0,
                brightGain: 490.0,
                warmBias: (r: 14.0, g: 0.0, b: -14.0),
                highlightBias: (r: 6.0, g: 0.0, b: -6.0),
                shadowBias: (r: 2.0, g: 0.0, b: -2.0),
                lightsBias: -10.0,
                darksBias: 0.0,
                whitesBias: -10.0,
                blacksBias: 0.0,
                targetSpan: 218.0,
                baseContrastBoost: 0.0,
                maxContrast: 135.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.46,
                mutedSaturationThreshold: 0.26,
                contrastRange: -50...65,
                baseC85: 0.155,
                darksLower: -20,
                maxBlacksLift: 10,
                recommendedClahe: 8
            )
        case .ecn2:
            return FlavorProfile(
                targetMid: 135.0,
                targetWhite: 229.0,
                targetBlack: 9.0,
                hiCeiling: 242.0,
                brightGain: 465.0,
                warmBias: (r: 8.0, g: 0.0, b: -8.0),
                highlightBias: (r: 8.0, g: 0.0, b: -8.0),
                shadowBias: (r: -6.0, g: 0.0, b: 6.0),
                lightsBias: -14.0,
                darksBias: 2.0,
                whitesBias: -10.0,
                blacksBias: 0.0,
                targetSpan: 222.0,
                baseContrastBoost: -5.0,
                maxContrast: 125.0,
                baseSaturation: 1,
                vividSaturationThreshold: 0.44,
                mutedSaturationThreshold: 0.25,
                contrastRange: -60...50,
                baseC85: 0.125,
                darksLower: -20,
                maxBlacksLift: 0,
                recommendedClahe: 10
            )
        }
    }


}
