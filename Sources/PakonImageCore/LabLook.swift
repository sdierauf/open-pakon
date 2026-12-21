import Foundation

public enum LabLookKind: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case none
    case pakon
    case frontier
    case noritsu
    case nlp
    case carmencita
    case ecn2Cinema

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none: return "None"
        case .pakon: return "Pakon"
        case .frontier: return "Frontier"
        case .noritsu: return "Noritsu"
        case .nlp: return "NLP"
        case .carmencita: return "Carmencita"
        case .ecn2Cinema: return "ECN-2 Cinema"
        }
    }

    public var subtitle: String {
        switch self {
        case .none: return "Clean uncolored print transform"
        case .pakon: return "Neutral lab print DNA with creamy highlights"
        case .frontier: return "Fuji SP-3000 cyan-green shadow depth and punch"
        case .noritsu: return "Noritsu HS-1800 open shadows and clean peach skin"
        case .nlp: return "Balanced crisp roll-off for modern negative work"
        case .carmencita: return "Luminous editorial warmth with soft highlight shoulder"
        case .ecn2Cinema: return "Subtle cinema tungsten/teal print-curve DNA"
        }
    }
}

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
