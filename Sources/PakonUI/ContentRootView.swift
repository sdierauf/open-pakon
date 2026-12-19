import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonImage

public struct ContentRootView: View {
    @ObservedObject public var app: AppState

    public init(app: AppState) {
        self.app = app
    }

    public var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch app.space {
                case .home:
                    HomeView(app: app)
                case .scan:
                    ScanView(app: app)
                case .process:
                    ProcessView(app: app)
                case .frames:
                    FramesView(app: app)
                case .adjust:
                    AdjustView(app: app)
                case .export:
                    ExportView(app: app)
                case .settings:
                    SettingsView(app: app)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transaction { $0.animation = nil }

            SpaceBarView(app: app)
        }
        .background(BrutalTheme.paper)
        .foregroundColor(BrutalTheme.ink)
        .preferredColorScheme(.light)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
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
                var isDir: ObjCBool = false
                let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                let openAsPlanar = exists && isDir.boolValue && !PlanarFolder.planarFiles(in: url).isEmpty
                let openAsRaw = exists && !isDir.boolValue && url.pathExtension.lowercased() == "raw"
                guard openAsPlanar || openAsRaw else { return }
                Task { @MainActor in
                    if openAsPlanar {
                        app.openPlanarAndProcess(url)
                    } else if openAsRaw {
                        app.openRawAndProcess(url)
                    }
                }
            }
            return true
        }
    }
}
