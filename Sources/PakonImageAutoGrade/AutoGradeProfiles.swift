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
    }

    public static func profile(for flavor: Flavor) -> FlavorProfile {
        switch flavor {
        case .pakon:
            return FlavorProfile(
                targetMid: 138.0,
                targetWhite: 236.0,
                targetBlack: 5.0,
                hiCeiling: 248.0,
                brightGain: 475.0,
                warmBias: (r: 10.0, g: 0.0, b: -10.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -5.0,
                darksBias: -10.0,
                whitesBias: 5.0,
                blacksBias: -10.0,
                targetSpan: 244.0,
                baseContrastBoost: 76.0,
                maxContrast: 205.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.44,
                mutedSaturationThreshold: 0.27
            )
        case .frontier:
            return FlavorProfile(
                targetMid: 136.0,
                targetWhite: 239.0,
                targetBlack: 3.0,
                hiCeiling: 250.0,
                brightGain: 470.0,
                warmBias: (r: 12.0, g: 0.0, b: -12.0),
                highlightBias: (r: 6.0, g: 0.0, b: -6.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -10.0,
                darksBias: -20.0,
                whitesBias: 15.0,
                blacksBias: -20.0,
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
                targetBlack: 8.0,
                hiCeiling: 247.0,
                brightGain: 490.0,
                warmBias: (r: 8.0, g: 0.0, b: -8.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -6.0,
                darksBias: 5.0,
                whitesBias: 0.0,
                blacksBias: 0.0,
                targetSpan: 236.0,
                baseContrastBoost: 48.0,
                maxContrast: 160.0,
                baseSaturation: 1,
                vividSaturationThreshold: 0.42,
                mutedSaturationThreshold: 0.23
            )
        case .nlp:
            return FlavorProfile(
                targetMid: 139.0,
                targetWhite: 240.0,
                targetBlack: 4.0,
                hiCeiling: 249.0,
                brightGain: 478.0,
                warmBias: (r: 8.0, g: 0.0, b: -8.0),
                highlightBias: (r: 0.0, g: 0.0, b: 0.0),
                shadowBias: (r: 0.0, g: 0.0, b: 0.0),
                lightsBias: -8.0,
                darksBias: -14.0,
                whitesBias: 12.0,
                blacksBias: -16.0,
                targetSpan: 246.0,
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
                targetBlack: 6.0,
                hiCeiling: 249.0,
                brightGain: 500.0,
                warmBias: (r: 20.0, g: 0.0, b: -20.0),
                highlightBias: (r: 10.0, g: 0.0, b: -10.0),
                shadowBias: (r: 4.0, g: 0.0, b: -4.0),
                lightsBias: -4.0,
                darksBias: 0.0,
                whitesBias: 8.0,
                blacksBias: -4.0,
                targetSpan: 240.0,
                baseContrastBoost: 60.0,
                maxContrast: 180.0,
                baseSaturation: 2,
                vividSaturationThreshold: 0.46,
                mutedSaturationThreshold: 0.26
            )
        case .ecn2:
            return FlavorProfile(
                targetMid: 134.0,
                targetWhite: 229.0,
                targetBlack: 9.0,
                hiCeiling: 244.0,
                brightGain: 465.0,
                warmBias: (r: 8.0, g: 0.0, b: -8.0),
                highlightBias: (r: 8.0, g: 0.0, b: -8.0),
                shadowBias: (r: -6.0, g: 0.0, b: 6.0),
                lightsBias: -14.0,
                darksBias: 4.0,
                whitesBias: -8.0,
                blacksBias: 2.0,
                targetSpan: 232.0,
                baseContrastBoost: 42.0,
                maxContrast: 150.0,
                baseSaturation: 1,
                vividSaturationThreshold: 0.44,
                mutedSaturationThreshold: 0.25
            )
        }
    }


}
