import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonImage

@MainActor
final class PakonAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        AppLogger.shared.info("applicationDidFinishLaunching", category: "app")
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppLogger.shared.info("applicationShouldTerminate started", category: "app")
        guard let app = appState else { return .terminateNow }
        app.scanner.stopMonitoring()
        let tempDir = app.paths.tempDir
        if let sem = app.scanner.beginTeardownWait() {
            AppLogger.shared.warn("waiting up to 120s for hardware teardown on quit", category: "app")
            let queue = DispatchQueue(label: "pakon.quit.teardown")
            queue.async {
                _ = sem.wait(timeout: .now() + 120.0)
                AppPaths.clearTempDir(tempDir, full: true)
                AppLogger.shared.info("hardware teardown finished; terminating", category: "app")
                DispatchQueue.main.async {
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        AppPaths.clearTempDir(tempDir, full: true)
        AppLogger.shared.info("terminating cleanly", category: "app")
        return .terminateNow
    }
}

@main
struct PakonApp: App {
    @NSApplicationDelegateAdaptor(PakonAppDelegate.self) private var delegate
    @StateObject private var app = AppState()

    var body: some Scene {
        WindowGroup("Pakon") {
            ContentRootView(app: app)
                .frame(minWidth: 1080, minHeight: 720)
                .onAppear {
                    delegate.appState = app
                    AppPaths.clearTempDir(app.paths.tempDir, full: true)
                    app.scanner.startMonitoring()
                }
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open .raw...") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.allowedContentTypes = [UTType(filenameExtension: "raw") ?? .data]
                    panel.directoryURL = app.settings.resolvedWorkDir
                    if panel.runModal() == .OK, let u = panel.url {
                        app.openRawAndProcess(u)
                    }
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Open Planar Folder...") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.directoryURL = app.settings.resolvedWorkDir
                    if panel.runModal() == .OK, let u = panel.url {
                        app.openPlanarAndProcess(u)
                    }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button("Reveal Debug Log in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([app.paths.logFileURL])
                }
                .keyboardShortcut("l", modifiers: [.command, .option])
            }
        }
    }
}

private struct ContentRootView: View {
    @ObservedObject var app: AppState

    var body: some View {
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

            SpaceBarView(app: app)
        }
        .background(BrutalTheme.paper)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let first = providers.first else { return false }
            first.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    var isDir: ObjCBool = false
                    if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                        if !PlanarFolder.planarFiles(in: url).isEmpty {
                            app.openPlanarAndProcess(url)
                        }
                    } else if url.pathExtension.lowercased() == "raw" {
                        app.openRawAndProcess(url)
                    }
                }
            }
            return true
        }
    }
}
