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


}
