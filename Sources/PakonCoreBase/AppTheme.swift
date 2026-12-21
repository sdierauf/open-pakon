import Foundation

public enum AppTheme: String, Codable, CaseIterable, Identifiable, Sendable {
    case kodak = "kodak"
    case fuji = "fuji"
    case noritsu = "noritsu"
    case windowsXP = "windows_xp"
    case ilford = "ilford"
    case cinestill = "cinestill"

    public static let defaultTheme: AppTheme = .kodak

    public init(storedValue: String) {
        if let exact = AppTheme(rawValue: storedValue) {
            self = exact
            return
        }
        switch storedValue {
        case "kodak_paper": self = .kodak
        case "neutral_lab": self = .fuji
        case "darkroom_slate": self = .ilford
        case "safelight_red": self = .cinestill
        case "cyanotype": self = .noritsu
        default: self = .kodak
        }
    }

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .kodak: return "Kodak"
        case .fuji: return "Fuji"
        case .noritsu: return "Noritsu"
        case .windowsXP: return "Windows XP"
        case .ilford: return "Ilford"
        case .cinestill: return "CineStill"
        }
    }

    public var subtitle: String {
        switch self {
        case .kodak: return "Warm proof paper"
        case .fuji: return "Frontier lab green"
        case .noritsu: return "QSS dark console"
        case .windowsXP: return "Luna PSI classic"
        case .ilford: return "HP5+ silver darkroom"
        case .cinestill: return "800T halation night"
        }
    }

    public var isDark: Bool {
        switch self {
        case .kodak, .fuji, .windowsXP:
            return false
        case .noritsu, .ilford, .cinestill:
            return true
        }
    }
}
