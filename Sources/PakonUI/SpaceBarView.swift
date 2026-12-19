import SwiftUI
import PakonCore

public struct SpaceBarView: View {
    private let app: AppState
    @ObservedObject private var state: SpaceBarState

    public init(app: AppState) {
        self.app = app
        self._state = ObservedObject(wrappedValue: app.spaceBarState)
    }

    private var scannerDotColor: Color {
        switch state.scannerPresence {
        case .disconnected: return BrutalTheme.tab
        case .cold: return BrutalTheme.warn
        case .warm(_, _, _, _, let foreign): return foreign ? BrutalTheme.warn : BrutalTheme.ok
        }
    }

    public var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                StatusDot(color: scannerDotColor, pulsing: state.scannerBusy)
                Text(state.scannerPresence.label)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .lineLimit(1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(BrutalTheme.surface)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(BrutalTheme.ink, lineWidth: 1.5))

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                ForEach(AppSpace.allCases) { sp in
                    let active = state.space == sp
                    let enabled = state.isSpaceAvailable(sp)
                    let busy = state.isSpaceBusy(sp)
                    Button {
                        app.space = sp
                    } label: {
                        HStack(spacing: 5) {
                            if busy {
                                StatusDot(color: BrutalTheme.accent, pulsing: true)
                            }
                            Text(sp.title)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(enabled ? BrutalTheme.ink : BrutalTheme.muted)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(active ? BrutalTheme.accent : (enabled ? BrutalTheme.surface : BrutalTheme.paper))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(enabled ? BrutalTheme.ink : BrutalTheme.tab, lineWidth: 2)
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 3)
                                .fill(active ? BrutalTheme.ink : Color.clear)
                                .offset(x: 2, y: 2)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!enabled)
                    .transaction { $0.animation = nil }
                }
            }

            Spacer(minLength: 8)

            BrutalButton("Rescan USB", kind: .normal) {
                app.scanner.refreshDevices(verbose: true)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(BrutalTheme.surface2)
        .overlay(
            Rectangle()
                .frame(height: 2)
                .foregroundColor(BrutalTheme.ink),
            alignment: .top
        )
    }
}
