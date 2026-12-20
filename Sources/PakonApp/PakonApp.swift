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
        guard let app = appState else {
            AppLogger.shared.flush()
            return .terminateNow
        }
        app.scanner.stopMonitoring()
        let tempDir = app.paths.tempDir
        if let group = app.scanner.beginTeardownWait() {
            AppLogger.shared.warn("waiting up to 120s for hardware teardown on quit", category: "app")
            let queue = DispatchQueue(label: "pakon.quit.teardown")
            queue.async {
                _ = group.wait(timeout: .now() + 120.0)
                AppPaths.clearTempDir(tempDir, full: true)
                AppLogger.shared.info("hardware teardown finished; terminating", category: "app")
                AppLogger.shared.flush()
                DispatchQueue.main.async {
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        AppPaths.clearTempDir(tempDir, full: true)
        AppLogger.shared.info("terminating cleanly", category: "app")
        AppLogger.shared.flush()
        return .terminateNow
    }
}

@main
struct PakonApp: App {
    @NSApplicationDelegateAdaptor(PakonAppDelegate.self) private var delegate
    @StateObject private var app = AppState()

    var body: some Scene {
        Window("Pakon", id: "main") {
            ContentRootView(app: app)
                .frame(minWidth: 1080, minHeight: 720)
                .onAppear {
                    NSApp.appearance = NSAppearance(named: .aqua)
                    delegate.appState = app
                    if !app.didBootstrap {
                        app.didBootstrap = true
                        app.roll.clearTempDirAsync(full: true)
                        app.scanner.startMonitoring()
                    }
                }
        }
        .windowStyle(.titleBar)
        .commands {
            PakonCommands(app: app, roll: app.roll)
        }
    }
}

@MainActor
private struct PakonCommands: Commands {
    @ObservedObject var app: AppState
    @ObservedObject var roll: RollManager

    private var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSTextView
    }

    private var canUndo: Bool {
        guard !isEditingText else { return false }
        switch app.space {
        case .frames: return roll.canUndoFrames
        case .adjust: return roll.canUndoAdjust
        default: return false
        }
    }

    private var canRedo: Bool {
        guard !isEditingText else { return false }
        switch app.space {
        case .frames: return roll.canRedoFrames
        case .adjust: return roll.canRedoAdjust
        default: return false
        }
    }

    private var canCopyGrade: Bool {
        !isEditingText && app.space == .adjust && !roll.selectedFrameIndices.isEmpty && !roll.frameEdits.isEmpty
    }

    private var canPasteGrade: Bool {
        !isEditingText && app.space == .adjust && roll.hasCopiedGrade && !roll.selectedFrameIndices.isEmpty
    }

    var body: some Commands {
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

        CommandGroup(after: .undoRedo) {
            Divider()

            Button("Undo") {
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
                    return
                }
                switch app.space {
                case .frames: roll.undoFrames()
                case .adjust: roll.undoAdjust()
                default: break
                }
            }
            .keyboardShortcut("z", modifiers: .command)
            .disabled(!canUndo)

            Button("Redo") {
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
                    return
                }
                switch app.space {
                case .frames: roll.redoFrames()
                case .adjust: roll.redoAdjust()
                default: break
                }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(!canRedo)
        }

        CommandMenu("Roll") {
            Button("Copy Grade") {
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                    return
                }
                if app.space == .adjust {
                    roll.copyGradeFromSelection()
                }
            }
            .keyboardShortcut("c", modifiers: .command)
            .disabled(!canCopyGrade)

            Button("Paste Grade") {
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                    return
                }
                if app.space == .adjust {
                    roll.pasteGradeToSelection(colourOnly: false)
                }
            }
            .keyboardShortcut("v", modifiers: .command)
            .disabled(!canPasteGrade)

            Button("Paste Colour Only") {
                guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return }
                if app.space == .adjust {
                    roll.pasteGradeToSelection(colourOnly: true)
                }
            }
            .keyboardShortcut("v", modifiers: [.command, .option])
            .disabled(!canPasteGrade)
        }
    }
}
