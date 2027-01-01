import Foundation

/// Typed Pakon resolution base (Base 4, Base 8, Base 16).
public enum ScanBase: UInt32, CaseIterable, Codable, Hashable, Sendable {
    case b4 = 4
    case b8 = 8
    case b16 = 16

    public var eepromBase: EepromBase {
        switch self {
        case .b4: return .b4
        case .b8: return .b8
        case .b16: return .b16
        }
    }

    public var eepromIndex: Int {
        eepromBase.rawValue
    }

    public var dualTap: Bool {
        self == .b4
    }

    public var low89: UInt8 {
        self == .b8 ? 1 : 0
    }

    public var scanPx: UInt32 {
        switch self {
        case .b16: return 2000
        case .b8: return 1500
        case .b4: return 1000
        }
    }

    public var pitchRows: Int {
        switch self {
        case .b4: return 1603
        case .b8: return 2405
        case .b16: return 3206
        }
    }

    public var cacheSuffix: String {
        switch self {
        case .b16: return ""
        case .b4, .b8: return "-base\(rawValue)"
        }
    }
}
