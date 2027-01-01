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
}
