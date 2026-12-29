import Foundation

/// Selects the 52^3 RPD-to-sRGB print rendering lookup table used at the end of the
/// PSI 3 / PSI 3 Premium (and B&W) pipeline.
public enum PrintLutKind: String, Codable, CaseIterable, Sendable, Hashable {
    case modern
    case kodak

    public var displayName: String {
        switch self {
        case .modern: return "Modern"
        case .kodak: return "Kodak RA-4"
        }
    }

    public var about: String {
        switch self {
        case .modern:
            return "Open lower midtones, soft photographic highlight shoulder, and cleaner warm separation."
        case .kodak:
            return "Original Kodak Endura RA-4 paper profile (rpd.srgb52.u8)."
        }
    }

    /// Stable cache identity token distinguishing this print LUT for a given engine's base RPD table.
    public func tableIdentity(for engine: ColorEngineKind) -> String {
        switch self {
        case .kodak:
            return engine.rpdTableResource
        case .modern:
            return "\(engine.rpdTableResource)#modern_v1"
        }
    }
}
