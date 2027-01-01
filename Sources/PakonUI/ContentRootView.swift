import SwiftUI
import Observation
import PakonUITheme
import AppKit
import UniformTypeIdentifiers
import PakonCore

@MainActor
@Observable
private final class ContentRootLocalState {
    var isDropTargeted: Bool = false
    var dropNotice: String? = nil
    @ObservationIgnored private var clearTask: Task<Void, Never>?

    func showNotice(_ message: String) {
        clearTask?.cancel()
        dropNotice = message
        clearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            self?.dropNotice = nil
        }
    }

    func dismissNotice() {
        clearTask?.cancel()
        dropNotice = nil
    }
}

public struct ContentRootView: View {
    @Environment(\.confirmationDialogs) private var confirmationDialogs
    public let app: AppState
    @LazyViewState private var local = ContentRootLocalState()

    public init(app: AppState) {
        self.app = app
    }

    public var body: some View {
        @Bindable var app = app
        @Bindable var local = local
        let palette = BrutalTheme.palette(for: app.activeTheme)
        VStack(spacing: 0) {
            ZStack {
                switch app.space {
                case .home:
                    HomeView(app: app)
                case .scan:
                    ScanView(app: app)
                case .frames:
                    FramesView(app: app)
                case .adjust:
                    AdjustView(app: app)
                case .export:
                    ExportView(app: app)
                case .settings:
                    SettingsView(app: app)
                }

                if let notice = local.dropNotice {
                    VStack {
                        Spacer()
                        BrutalBanner(tone: .warning, style: .boxed(shadowOffset: 2)) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(palette.warn)
                        } content: {
                            Text(notice)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(palette.ink)
                                .lineLimit(2)
                                .truncationMode(.tail)
                        } trailing: {
                            BrutalDismissButton(accessibilityLabel: "Dismiss notice") {
                                local.dismissNotice()
                            }
                        }
                        .frame(maxWidth: 640)
                        .padding(14)
                    }
                }

                if let scanURL = app.completedScanNotice, local.dropNotice == nil, app.space != .scan {
                    let scanDisplay = app.rollDisplayName(for: scanURL)
                    VStack {
                        Spacer()
                        BrutalBanner(tone: .success, style: .boxed(shadowOffset: 2), verticalPadding: 8) {
                            StatusDot(color: palette.ok, pulsing: false)
                        } content: {
                            Text("Scan complete: \(scanDisplay)")
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                .foregroundColor(palette.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } trailing: {
                            HStack(spacing: 10) {
                                BrutalButton("Open in Frames", kind: .primary) {
                                    guard confirmationDialogs.confirmCancelExportIfNeeded(
                                        isExporting: app.roll.export.isExporting,
                                        targetName: scanDisplay
                                    ) else { return }
                                    app.dismissCompletedScanNotice()
                                    app.openRawAndProcess(scanURL)
                                }
                                BrutalDismissButton(accessibilityLabel: "Dismiss scan notice") {
                                    app.dismissCompletedScanNotice()
                                }
                            }
                        }
                        .frame(maxWidth: 640)
                        .padding(14)
                    }
                }

                if app.isQuittingHardwareTeardown {
                    ZStack {
                        palette.paper.opacity(0.92)
                        BrutalCard("Safely Shutting Down Scanner", padding: 20) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 10) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Parking scanner and cooling lamp before quit…")
                                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                                        .foregroundColor(palette.ink)
                                }
                                Text("Please do not unplug the scanner or force quit while hardware teardown finishes.")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(palette.muted)
                            }
                        }
                        .frame(maxWidth: 500)
                    }
                }

                if local.isDropTargeted {
                    ZStack {
                        Rectangle()
                            .fill(palette.accent.opacity(0.08))
                        Rectangle()
                            .strokeBorder(palette.accent, lineWidth: 4)
                        Rectangle()
                            .inset(by: 4)
                            .strokeBorder(palette.border, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        Text("DROP .RAW, ROLL FOLDER, OR PLANAR FOLDER")
                            .font(.system(size: 12, weight: .black, design: .monospaced))
                            .tracking(0.8)
                            .foregroundColor(palette.accentInk)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .brutalChrome(fill: palette.accent)
                    }
                    .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transaction { $0.animation = nil }

            SpaceBarView(app: app)
        }
        .background(palette.paper)
        .foregroundColor(palette.ink)
        .environment(\.brutalPalette, palette)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .localKeyDownMonitor { event in
            guard NSApp.modalWindow == nil else { return event }
            if NSApp.keyWindow?.firstResponder is NSTextView {
                return event
            }
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let chars = event.charactersIgnoringModifiers ?? ""
            if chars == "?" && mods.isDisjoint(with: [.command, .option, .control]) {
                app.showShortcutsSheet.toggle()
                return nil
            }
            return event
        }
        .sheet(isPresented: $app.showShortcutsSheet) {
            KeyboardShortcutsSheetView(isPresented: $app.showShortcutsSheet)
                .environment(\.brutalPalette, palette)
                .preferredColorScheme(palette.isDark ? .dark : .light)
        }
        .onDrop(of: [.fileURL], isTargeted: $local.isDropTargeted) { providers in
            guard let first = providers.first else { return false }
            _ = first.loadObject(ofClass: URL.self) { @Sendable url, _ in
                guard let url else { return }
                Task { @MainActor in
                    handleDroppedURL(url)
                }
            }
            return true
        }
    }

    @MainActor
    private func handleDroppedURL(_ url: URL) {
        guard confirmationDialogs.confirmCancelExportIfNeeded(
            isExporting: app.roll.export.isExporting,
            targetName: url.lastPathComponent
        ) else { return }
        switch app.openRollOrFolder(url) {
        case .openedRaw, .openedPlanar:
            local.dismissNotice()
        case .needsChoice(let folder, let raws):
            local.dismissNotice()
            let rawType = UTType(filenameExtension: "raw") ?? .data
            if let chosen = MacPlatformServices.pickFile(
                initialDirectory: folder,
                allowedContentTypes: [rawType],
                prompt: "Open Roll",
                message: "Found \(raws.count) .raw files in \(folder.lastPathComponent). Choose one to open."
            ) {
                if case .unsupported(let bad) = app.openRollOrFolder(chosen) {
                    local.showNotice("Unsupported file: \(bad.lastPathComponent).")
                }
            }
        case .unsupported(let badURL):
            AppLogger.shared.warn("unsupported drop: \(badURL.path)", category: "ui")
            local.showNotice("Unsupported item: \(badURL.lastPathComponent). Drop a .raw file, roll folder, or planar RAW folder.")
        }
    }
}
