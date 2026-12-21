import Foundation

public enum ColorEngineKind: String, Codable, CaseIterable, Sendable, Hashable {
    case psi3
    case psi3premium
    case psi24

    public var displayName: String {
        switch self {
        case .psi3: return "PSI 3"
        case .psi3premium: return "PSI 3 Premium"
        case .psi24: return "PSI 2.4"
        }
    }

    public var about: String {
        switch self {
        case .psi3: return "Scene balance per frame. Same as TLX with Color Correction and Scene Balance on."
        case .psi3premium: return "Contrast and range fitted to each frame."
        case .psi24: return "Better for non traditional rolls like Phoenix or expired film."
        }
    }

    public var rpdProfileFilename: String {
        switch self {
        case .psi3, .psi3premium: return "rpd.pf"
        case .psi24: return "rpd_24.pf"
        }
    }

    public var rpdTableResource: String {
        switch self {
        case .psi3, .psi3premium: return "rpd.srgb52.u8"
        case .psi24: return "rpd_24.srgb52.u8"
        }
    }
}
