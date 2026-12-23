import Foundation

/// Output density-to-display transfer curve used by the PSI 3 / PSI 3 Premium color pipeline
/// and mirrored inside `AutoGrade`'s closed-loop solver.
public enum RpdOutputCurve: String, Codable, CaseIterable, Sendable, Hashable {
    case kodakRA4
    case linearDensity

    public var displayName: String {
        switch self {
        case .kodakRA4: return "Kodak RA-4 LUT"
        case .linearDensity: return "Linear Density"
        }
    }

    public var subtitle: String {
        switch self {
        case .kodakRA4:
            return "Kodak print-paper LUT (rpd.srgb52.u8) — classic lab contrast (Default)"
        case .linearDensity:
            return "Bypasses Kodak's steep RA-4 S-curve for open NLP-like shadows & highlight latitude (PSI 3 / Premium)"
        }
    }

    public static func fromStored(_ raw: String?) -> RpdOutputCurve {
        guard let raw, let parsed = RpdOutputCurve(rawValue: raw) else {
            return .kodakRA4
        }
        return parsed
    }
}
