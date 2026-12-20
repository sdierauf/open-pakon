import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonImage

@MainActor
private final class ContentRootLocalState: ObservableObject {
    @Published var isDropTargeted: Bool = false
    @Published var dropNotice: String? = nil
    private var clearTask: Task<Void, Never>?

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
    @ObservedObject public var app: AppState
    @StateObject private var local = ContentRootLocalState()

    public init(app: AppState) {
        self.app = app
    }

    public var body: some View {
        let _ = BrutalTheme.apply(app.activeTheme)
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
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(BrutalTheme.warn)
                            Text(notice)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                                .lineLimit(2)
                                .truncationMode(.tail)
                            Spacer(minLength: 6)
                            Button {
                                local.dismissNotice()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 10, weight: .black))
                                    .foregroundColor(BrutalTheme.ink)
                                    .padding(4)
                                    .background(BrutalTheme.surface2)
                                    .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(maxWidth: 640)
                        .background(BrutalTheme.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                .stroke(BrutalTheme.warn, lineWidth: BrutalTheme.borderWidth)
                        )
                        .background(
                            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                .fill(BrutalTheme.shadow)
                                .offset(x: 2, y: 2)
                        )
                        .padding(14)
                    }
                }

                if local.isDropTargeted {
                    ZStack {
                        Rectangle()
                            .fill(BrutalTheme.accent.opacity(0.08))
                        Rectangle()
                            .strokeBorder(BrutalTheme.accent, lineWidth: 4)
                        Rectangle()
                            .inset(by: 4)
                            .strokeBorder(BrutalTheme.border, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                        Text("DROP .RAW, ROLL FOLDER, OR PLANAR FOLDER")
                            .font(.system(size: 12, weight: .black, design: .monospaced))
                            .tracking(0.8)
                            .foregroundColor(BrutalTheme.accentInk)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(BrutalTheme.accent)
                            .overlay(
                                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                    .stroke(BrutalTheme.border, lineWidth: BrutalTheme.borderWidth)
                            )
                            .background(
                                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                    .fill(BrutalTheme.shadow)
                                    .offset(x: 3, y: 3)
                            )
                    }
                    .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transaction { $0.animation = nil }

            SpaceBarView(app: app)
        }
        .id(app.activeTheme)
        .background(BrutalTheme.paper)
        .foregroundColor(BrutalTheme.ink)
        .preferredColorScheme(BrutalTheme.isDark ? .dark : .light)
        .onDrop(of: [.fileURL], isTargeted: $local.isDropTargeted) { providers in
            guard let first = providers.first else { return false }
            first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let resolvedURL: URL?
                if let data = item as? Data {
                    resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                } else if let directURL = item as? URL {
                    resolvedURL = directURL
                } else {
                    resolvedURL = nil
                }
                guard let url = resolvedURL else { return }
                Task { @MainActor in
                    handleDroppedURL(url)
                }
            }
            return true
        }
    }

    @MainActor
    private func handleDroppedURL(_ url: URL) {
        switch app.openRollOrFolder(url) {
        case .openedRaw, .openedPlanar:
            local.dismissNotice()
        case .needsChoice(let folder, let raws):
            local.dismissNotice()
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = [UTType(filenameExtension: "raw") ?? .data]
            panel.directoryURL = folder
            panel.prompt = "Open Roll"
            panel.message = "Found \(raws.count) .raw files in \(folder.lastPathComponent). Choose one to open."
            if panel.runModal() == .OK, let chosen = panel.url {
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
