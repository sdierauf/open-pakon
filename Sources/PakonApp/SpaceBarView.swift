import SwiftUI
import PakonCore

public struct SpaceBarView: View {
    @ObservedObject var app: AppState

    private var scannerDotColor: Color {
        switch app.scanner.presence {
        case .disconnected: return BrutalTheme.tab
        case .cold: return BrutalTheme.warn
        case .warm(_, _, _, _, let foreign): return foreign ? BrutalTheme.warn : BrutalTheme.ok
        }
    }

    public var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                StatusDot(color: scannerDotColor, pulsing: app.scanner.hasActiveHardwareOperation)
                Text(app.scanner.presence.label)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(BrutalTheme.surface2)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(BrutalTheme.ink, lineWidth: 1.5))

            Spacer()

            HStack(spacing: 6) {
                ForEach(AppSpace.allCases) { sp in
                    let active = app.space == sp
                    let enabled = app.isSpaceAvailable(sp)
                    let busy = app.isSpaceBusy(sp)
                    Button {
                        app.space = sp
                    } label: {
                        HStack(spacing: 5) {
                            if busy {
                                StatusDot(color: BrutalTheme.accent, pulsing: true)
                            }
                            Text(sp.title)
                                .font(.system(size: 12, weight: active ? .bold : .medium))
                        }
                        .foregroundColor(active ? BrutalTheme.ink : (enabled ? BrutalTheme.ink : BrutalTheme.muted))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(active ? BrutalTheme.accent : (enabled ? BrutalTheme.surface : BrutalTheme.paper))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(BrutalTheme.ink, lineWidth: active ? 2 : 1.5)
                        )
                        .background(
                            RoundedRectangle(cornerRadius: 3)
                                .fill(active ? BrutalTheme.ink : Color.clear)
                                .offset(x: 2, y: 2)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!enabled)
                }
            }

            Spacer()

            Button {
                app.scanner.refreshDevices(verbose: true)
            } label: {
                Text("Rescan USB")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(BrutalTheme.surface)
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(BrutalTheme.ink, lineWidth: 1.5))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(BrutalTheme.surface2)
        .overlay(
            Rectangle()
                .frame(height: 2)
                .foregroundColor(BrutalTheme.ink),
            alignment: .top
        )
    }
}
