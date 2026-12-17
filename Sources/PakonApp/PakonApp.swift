import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonUI

@MainActor
final class PakonAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        AppLogger.shared.info("applicationDidFinishLaunching (forced light aqua appearance)", category: "app")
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
                    NSApp.appearance = NSAppearance(named: .aqua)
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
