import Foundation
import PakonProto

public enum ColorEngineKind: String, Codable, CaseIterable, Sendable, Hashable {
    case psi3
    case psi3premium
    case psi24
    case frontier

    public var displayName: String {
        switch self {
        case .psi3: return "PSI 3"
        case .psi3premium: return "PSI 3 Premium"
        case .psi24: return "PSI 2.4"
        case .frontier: return "Frontier"
        }
    }

    public var about: String {
        switch self {
        case .psi3: return "Scene balance per frame. Same as TLX with Color Correction and Scene Balance on."
        case .psi3premium: return "Contrast and range fitted to each frame."
        case .psi24: return "Better for non traditional rolls like Phoenix or expired film."
        case .frontier: return "Fuji Frontier (FDIA) negative colour engine, for colour negatives."
        }
    }

    public var usesRpdTable: Bool {
        self == .psi3 || self == .psi3premium
    }

    public var isColorNegativeOnly: Bool {
        self == .frontier
    }

    public func supportsPrintLut(for film: FilmKind) -> Bool {
        switch self {
        case .frontier:
            return false
        case .psi24:
            return film.isGrey
        case .psi3, .psi3premium:
            return film != .slide
        }
    }

    public var rpdProfileFilename: String {
        switch self {
        case .psi3, .psi3premium, .frontier: return "rpd.pf"
        case .psi24: return "rpd_24.pf"
        }
    }

    public var rpdTableResource: String {
        switch self {
        case .psi3, .psi3premium, .frontier: return "rpd.srgb52.u8"
        case .psi24: return "rpd_24.srgb52.u8"
        }
    }

    public var profile: any ColorEngineProfile {
        switch self {
        case .psi3, .psi3premium, .psi24:
            return PSIEngineProfile(kind: self)
        case .frontier:
            return FrontierEngineProfile()
        }
    }
}

public protocol ColorEngineProfile: Sendable {
    var kind: ColorEngineKind { get }
    var saturationRange: ClosedRange<Int32> { get }

    func isAvailable(for film: FilmKind, frontierAssetsPresent: Bool) -> Bool
    func sanitize(_ adjust: inout Adjust)
    func copyingRelevantFields(from source: Adjust, into destination: Adjust) -> Adjust
}

public extension ColorEngineProfile {
    var saturationRange: ClosedRange<Int32> { Adjust.saturationRange }

    func isAvailable(for film: FilmKind, frontierAssetsPresent: Bool) -> Bool {
        true
    }

    func copyingRelevantFields(from source: Adjust, into destination: Adjust) -> Adjust {
        var copy = source
        sanitize(&copy)
        return copy
    }
}

public struct PSIEngineProfile: ColorEngineProfile, Sendable {
    public let kind: ColorEngineKind

    public init(kind: ColorEngineKind) {
        self.kind = kind
    }

    public func sanitize(_ adjust: inout Adjust) {
        adjust.saturation = min(
            max(adjust.saturation, saturationRange.lowerBound),
            saturationRange.upperBound
        )
        adjust.frontierHighlights = 0
        adjust.frontierShadows = 0
        adjust.frontierShadowSlope = 0
        adjust.frontierMidtoneSlope = 0
        adjust.frontierHighlightSlope = 0
    }
}

public struct FrontierEngineProfile: ColorEngineProfile, Sendable {
    public var kind: ColorEngineKind { .frontier }
    public var saturationRange: ClosedRange<Int32> { Adjust.frontierSaturationRange }

    public init() {}

    public func isAvailable(for film: FilmKind, frontierAssetsPresent: Bool) -> Bool {
        film == .c41 && frontierAssetsPresent
    }

    public func sanitize(_ adjust: inout Adjust) {
        adjust.lights = 0
        adjust.darks = 0
        adjust.whites = 0
        adjust.blacks = 0
        adjust.clahe = 0
        adjust.shadowToe = nil
        adjust.saturation = min(
            max(adjust.saturation, saturationRange.lowerBound),
            saturationRange.upperBound
        )
        adjust.frontierHighlights = min(
            max(adjust.frontierHighlights, Adjust.frontierHyperToneRange.lowerBound),
            Adjust.frontierHyperToneRange.upperBound
        )
        adjust.frontierShadows = min(
            max(adjust.frontierShadows, Adjust.frontierHyperToneRange.lowerBound),
            Adjust.frontierHyperToneRange.upperBound
        )
        adjust.frontierShadowSlope = min(
            max(adjust.frontierShadowSlope, Adjust.frontierSlopeRange.lowerBound),
            Adjust.frontierSlopeRange.upperBound
        )
        adjust.frontierMidtoneSlope = min(
            max(adjust.frontierMidtoneSlope, Adjust.frontierSlopeRange.lowerBound),
            Adjust.frontierSlopeRange.upperBound
        )
        adjust.frontierHighlightSlope = min(
            max(adjust.frontierHighlightSlope, Adjust.frontierSlopeRange.lowerBound),
            Adjust.frontierSlopeRange.upperBound
        )
    }
}
