import Foundation

/// Namespace for Auto Grade contracts, profiles, analyzers, and solvers.
/// Pure Foundation contracts live in `PakonImageContracts`; math/solvers live in `PakonImageAutoGrade`.
public enum AutoGrade {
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
        public var highKeyWeight: Double
        public var backlitWeight: Double
        public var lowKeyWeight: Double
        public var flatHazyWeight: Double
        public var subjectLumaGap: Double

        public init(
            kind: SceneKind,
            targetMidOffset: Double = 0,
            targetSpanOffset: Double = 0,
            contrastScale: Double = 1.0,
            maxContrastCap: Double? = nil,
            lightsOffset: Double = 0,
            darksOffset: Double = 0,
            highKeyWeight: Double = 0,
            backlitWeight: Double = 0,
            lowKeyWeight: Double = 0,
            flatHazyWeight: Double = 0,
            subjectLumaGap: Double = 0
        ) {
            self.kind = kind
            self.targetMidOffset = targetMidOffset
            self.targetSpanOffset = targetSpanOffset
            self.contrastScale = contrastScale
            self.maxContrastCap = maxContrastCap
            self.lightsOffset = lightsOffset
            self.darksOffset = darksOffset
            self.highKeyWeight = highKeyWeight
            self.backlitWeight = backlitWeight
            self.lowKeyWeight = lowKeyWeight
            self.flatHazyWeight = flatHazyWeight
            self.subjectLumaGap = subjectLumaGap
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
        public var shadowToe: ShadowToe?
        public var frontierShadowSlope: Int32
        public var frontierMidtoneSlope: Int32
        public var frontierHighlightSlope: Int32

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
            shadowBlue: Int32 = 0,
            shadowToe: ShadowToe? = nil,
            frontierShadowSlope: Int32 = 0,
            frontierMidtoneSlope: Int32 = 0,
            frontierHighlightSlope: Int32 = 0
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
            self.shadowToe = shadowToe
            self.frontierShadowSlope = frontierShadowSlope
            self.frontierMidtoneSlope = frontierMidtoneSlope
            self.frontierHighlightSlope = frontierHighlightSlope
        }
    }
}
