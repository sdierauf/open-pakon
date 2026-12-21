import SwiftUI
import PakonCore
import PakonImage
import PakonUITheme

@MainActor
private final class SpaceBarLocalState: ObservableObject {
    @Published var showScannerPopover: Bool = false
}

public struct SpaceBarView: View {
    @Environment(\.brutalPalette) private var palette
    private let app: AppState
    @ObservedObject private var state: SpaceBarState
    @StateObject private var local = SpaceBarLocalState()

    public init(app: AppState) {
        self.app = app
        self._state = ObservedObject(wrappedValue: app.spaceBarState)
    }

    private var scannerDotColor: Color {
        switch state.scannerPresence {
        case .disconnected: return palette.tab
        case .cold: return palette.warn
        case .warm(_, _, _, _, let foreign): return foreign ? palette.warn : palette.ok
        }
    }

    private func disabledTooltip(for sp: AppSpace) -> String? {
        guard !state.isSpaceAvailable(sp) else { return nil }
        switch sp {
        case .adjust:
            return state.rollHasMeta
                ? "Prescan a roll to adjust frames"
                : "Open a roll to adjust frames"
        case .export:
            return state.rollHasMeta
                ? "Prescan a roll to export"
                : "Open and prescan a roll to export"
        default:
            return nil
        }
    }

    public var body: some View {
        HStack(spacing: 8) {
            Button {
                local.showScannerPopover.toggle()
            } label: {
                HStack(spacing: 6) {
                    StatusDot(color: scannerDotColor, pulsing: state.scannerBusy)
                    Text(state.scannerPresence.label)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(local.showScannerPopover ? palette.accentInk : palette.ink)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(local.showScannerPopover ? palette.accent : palette.surface)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(palette.border, lineWidth: 1.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $local.showScannerPopover, arrowEdge: .top) {
                ScannerPopoverContent(app: app)
                    .environment(\.brutalPalette, palette)
                    .preferredColorScheme(palette.isDark ? .dark : .light)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                ForEach(AppSpace.allCases) { sp in
                    let active = state.space == sp
                    let enabled = state.isSpaceAvailable(sp)
                    let busy = state.isSpaceBusy(sp)
                    let tabButton = Button {
                        app.space = sp
                    } label: {
                        HStack(spacing: 5) {
                            if busy {
                                StatusDot(color: active ? palette.accentInk : palette.accent, pulsing: true)
                            }
                            Text(sp.title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(active ? palette.accentInk : (enabled ? palette.ink : palette.muted))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(active ? palette.accent : (enabled ? palette.surface : palette.paper))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(enabled ? palette.border : palette.tab, lineWidth: 2)
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 3)
                                .fill(active ? palette.shadow : Color.clear)
                                .offset(x: 2, y: 2)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .transaction { $0.animation = nil }
                    .accessibilityIdentifier("space-tab-\(sp.rawValue)")

                    if let tip = disabledTooltip(for: sp) {
                        tabButton
                            .disabled(true)
                            .overlay(Color.clear.contentShape(Rectangle()))
                            .help(tip)
                    } else {
                        tabButton
                    }
                }
            }

            Spacer(minLength: 8)

            if state.activeRollURL != nil {
                ActiveRollPill(app: app, state: state)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(palette.surface2)
        .overlay(
            Rectangle()
                .frame(height: 2)
                .foregroundColor(palette.border),
            alignment: .top
        )
    }
}

private struct ScannerPopoverContent: View {
    @Environment(\.brutalPalette) private var palette
    @ObservedObject var app: AppState
    @ObservedObject private var scanner: ScannerManager

    init(app: AppState) {
        self.app = app
        self._scanner = ObservedObject(wrappedValue: app.scanner)
    }

    private var dotColor: Color {
        switch scanner.presence {
        case .disconnected: return palette.tab
        case .cold: return palette.warn
        case .warm(_, _, _, _, let foreign): return foreign ? palette.warn : palette.ok
        }
    }

    private var modelText: String {
        switch scanner.presence {
        case .disconnected:
            return "None"
        case .cold:
            return "Cold bootloader"
        case .warm(_, _, let model, _, let foreign):
            let name = model?.name ?? "Pakon"
            return foreign ? "\(name) (Foreign FW)" : name
        }
    }

    private var serialText: String {
        switch scanner.presence {
        case .disconnected:
            return "—"
        case .cold:
            return "Pending firmware"
        case .warm(_, _, _, let serial, _):
            return serial.map { "#\($0)" } ?? "Unknown"
        }
    }

    private var eepromStatus: (text: String, color: Color) {
        if case .warm(_, _, _, let serial?, _) = scanner.presence {
            if app.eepromSummaries.contains(where: { $0.decodable && $0.serial == serial }) {
                return ("Archived (#\(serial))", palette.ok)
            }
            return ("Not archived", palette.warn)
        }
        if app.eepromSummaries.isEmpty {
            return ("None archived", palette.muted)
        }
        let count = app.eepromSummaries.count
        return ("\(count) archive\(count == 1 ? "" : "s") saved", palette.ok)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                StatusDot(color: dotColor, pulsing: scanner.hasActiveHardwareOperation)
                Text(scanner.presence.label)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(palette.ink)
                Spacer()
            }

            VStack(alignment: .leading, spacing: 5) {
                popoverRow("MODEL", value: modelText, valueColor: palette.ink)
                popoverRow("SERIAL", value: serialText, valueColor: palette.ink)
                popoverRow("EEPROM", value: eepromStatus.text, valueColor: eepromStatus.color)
            }
            .padding(8)
            .background(palette.surface)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(palette.border, lineWidth: 1.5))

            Text(scanner.statusText)
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(palette.muted)
                .lineLimit(2)

            HStack {
                BrutalButton("Rescan USB", kind: .normal) {
                    scanner.refreshDevices(verbose: true)
                }
                Spacer()
            }
        }
        .padding(12)
        .frame(width: 270)
        .background(palette.paper)
        .foregroundColor(palette.ink)
        .preferredColorScheme(palette.isDark ? .dark : .light)
    }

    private func popoverRow(_ key: String, value: String, valueColor: Color) -> some View {
        HStack(spacing: 8) {
            Text(key)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(palette.muted)
                .frame(width: 52, alignment: .leading)
            Text(value)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(valueColor)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
    }
}

private struct ActiveRollPill: View {
    @Environment(\.brutalPalette) private var palette
    private let app: AppState
    @ObservedObject private var state: SpaceBarState

    init(app: AppState, state: SpaceBarState) {
        self.app = app
        self._state = ObservedObject(wrappedValue: state)
    }

    var body: some View {
        if let displayName = state.activeRollName {
            Button {
                if state.space == .adjust {
                    return
                }
                if state.isSpaceAvailable(.adjust) {
                    app.space = .adjust
                } else {
                    app.space = .frames
                }
            } label: {
                HStack(spacing: 6) {
                    Text(displayName)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 150, alignment: .leading)
                    Text(state.activeRollBadge)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.accentInk)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 120)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(palette.accent)
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.border, lineWidth: 1))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(palette.surface)
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(palette.border, lineWidth: 1.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(state.space == .adjust ? "\(displayName) (current)" : "Jump to \(displayName)")
        }
    }
}
