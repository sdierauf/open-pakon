import SwiftUI
import PakonCore
import PakonUITheme

/// Presentation helpers for `ScannerPresence` shared across SpaceBar, Home, and Scan spaces.
public extension ScannerPresence {
    func dotColor(in palette: ThemePalette) -> Color {
        switch self {
        case .disconnected:
            return palette.tab
        case .cold:
            return palette.warn
        case .warm(_, _, _, _, let foreign):
            return foreign ? palette.warn : palette.ok
        }
    }

    var needsFirmwareAction: Bool {
        switch self {
        case .cold:
            return true
        case .warm(_, _, _, _, let foreign):
            return foreign
        case .disconnected:
            return false
        }
    }

    var cardTitle: String {
        switch self {
        case .disconnected:
            return "Scanner · Disconnected"
        case .cold:
            return "Scanner · Bootloader"
        case .warm(_, _, _, _, let foreign):
            return foreign ? "Scanner · Foreign Firmware" : "Scanner · Ready"
        }
    }

    var modelDisplay: String {
        switch self {
        case .disconnected:
            return "None"
        case .cold:
            return "Cold bootloader"
        case .warm(_, _, let model, _, let foreign):
            let name = model?.name ?? "Pakon"
            return foreign ? "\(name) (Foreign FW)" : name
        }
    }

    var serialDisplay: String {
        switch self {
        case .disconnected:
            return "—"
        case .cold:
            return "Pending firmware"
        case .warm(_, _, _, let serial, _):
            return serial.map { "#\($0)" } ?? "Unknown"
        }
    }
}
