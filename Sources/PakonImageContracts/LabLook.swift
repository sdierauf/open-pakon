import Foundation

public enum BWGrade: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case soft15
    case classic25
    case punch35
    case highKey
    case seleniumSplit

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .soft15: return "Grade 1.5 Soft"
        case .classic25: return "Grade 2.5 Classic"
        case .punch35: return "Grade 3.5 Punch"
        case .highKey: return "High Key"
        case .seleniumSplit: return "Selenium Split"
        }
    }

    public var shortName: String {
        switch self {
        case .soft15: return "1.5"
        case .classic25: return "2.5"
        case .punch35: return "3.5"
        case .highKey: return "HK"
        case .seleniumSplit: return "Se"
        }
    }

    public static func fromStored(_ raw: String?) -> BWGrade {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let found = BWGrade(rawValue: raw) else {
            return .classic25
        }
        return found
    }
}
