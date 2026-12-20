import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonImage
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
                    NSApp.appearance = NSAppearance(named: app.activeTheme.isDark ? .darkAqua : .aqua)
                    delegate.appState = app
                    if !app.didBootstrap {
                        app.didBootstrap = true
                        app.roll.clearTempDirAsync(full: true)
                        app.scanner.startMonitoring()
                    }
                }
                .onChange(of: app.activeTheme) { _, newTheme in
                    NSApp.appearance = NSAppearance(named: newTheme.isDark ? .darkAqua : .aqua)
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
        if isEditingText { return true }
        switch app.space {
        case .frames: return !roll.isBusy && roll.canUndoFrames
        case .adjust: return !roll.isBusy && roll.canUndoAdjust
        default: return false
        }
    }

    private var canRedo: Bool {
        if isEditingText { return true }
        switch app.space {
        case .frames: return !roll.isBusy && roll.canRedoFrames
        case .adjust: return !roll.isBusy && roll.canRedoAdjust
        default: return false
        }
    }

    private var canAutoGrade: Bool {
        !isEditingText && app.space == .adjust && roll.canAutoGrade
    }

    private var canCopyGrade: Bool {
        !isEditingText && app.space == .adjust && !roll.selectedFrameIndices.isEmpty && !roll.frameEdits.isEmpty
    }

    private var canPasteGrade: Bool {
        !isEditingText && app.space == .adjust && roll.hasCopiedGrade && !roll.selectedFrameIndices.isEmpty
    }

    private func openRollOrFolderFromPanel(_ url: URL) {
        switch app.openRollOrFolder(url) {
        case .openedRaw, .openedPlanar:
            break
        case .needsChoice(let folder, let raws):
            let picker = NSOpenPanel()
            picker.canChooseFiles = true
            picker.canChooseDirectories = false
            picker.allowsMultipleSelection = false
            picker.allowedContentTypes = [UTType(filenameExtension: "raw") ?? .data]
            picker.directoryURL = folder
            picker.prompt = "Open Roll"
            picker.message = "Found \(raws.count) .raw files in \(folder.lastPathComponent). Choose one to open."
            if picker.runModal() == .OK, let chosen = picker.url {
                if case .unsupported(let bad) = app.openRollOrFolder(chosen) {
                    showUnsupportedAlert(for: bad)
                }
            }
        case .unsupported(let bad):
            showUnsupportedAlert(for: bad)
        }
    }

    private func showUnsupportedAlert(for url: URL) {
        AppLogger.shared.warn("unsupported open selection: \(url.path)", category: "ui")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Cannot Open \"\(url.lastPathComponent)\""
        alert.informativeText = "Select a .raw scan file, a folder containing .raw roll files, or a planar RAW folder."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func switchSpace(_ space: AppSpace) {
        if app.isSpaceAvailable(space) {
            app.space = space
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings...") {
                app.space = .settings
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button("Open Roll or Folder...") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = true
                panel.canChooseDirectories = true
                panel.allowsMultipleSelection = false
                panel.allowedContentTypes = [UTType(filenameExtension: "raw") ?? .data, .folder]
                if app.workDirExists {
                    panel.directoryURL = app.settings.resolvedWorkDir
                }
                if panel.runModal() == .OK, let u = panel.url {
                    openRollOrFolderFromPanel(u)
                }
            }
            .keyboardShortcut("o", modifiers: .command)

            Button("Open Planar Folder...") {
                let panel = NSOpenPanel()
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                if app.workDirExists {
                    panel.directoryURL = app.settings.resolvedWorkDir
                }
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

        CommandMenu("View") {
            Button("Home") { switchSpace(.home) }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(!app.isSpaceAvailable(.home))
            Button("Scan") { switchSpace(.scan) }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(!app.isSpaceAvailable(.scan))
            Button("Frames") { switchSpace(.frames) }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(!app.isSpaceAvailable(.frames))
            Button("Adjust") { switchSpace(.adjust) }
                .keyboardShortcut("4", modifiers: .command)
                .disabled(!app.isSpaceAvailable(.adjust))
            Button("Export") { switchSpace(.export) }
                .keyboardShortcut("5", modifiers: .command)
                .disabled(!app.isSpaceAvailable(.export))
            Button("Settings") { switchSpace(.settings) }
                .keyboardShortcut("6", modifiers: .command)
                .disabled(!app.isSpaceAvailable(.settings))

            Divider()

            Menu("Theme") {
                ForEach(AppTheme.allCases) { theme in
                    Toggle(
                        theme.displayName,
                        isOn: Binding(
                            get: { app.activeTheme == theme },
                            set: { isOn in
                                if isOn {
                                    app.setTheme(theme)
                                }
                            }
                        )
                    )
                }
            }

            Divider()

            Button("Refresh Work Folder") {
                app.refreshWorkDirListings()
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(app.space != .home)
        }

        CommandGroup(replacing: .undoRedo) {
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
            Button("Auto Grade") {
                guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return }
                if app.space == .adjust {
                    roll.autoGradeSelectedFrames()
                }
            }
            .keyboardShortcut("a", modifiers: [.command, .option])
            .disabled(!canAutoGrade)

            Menu("Auto Grade Flavor") {
                ForEach(AutoGrade.Flavor.allCases) { flavor in
                    Toggle(
                        flavor.displayName,
                        isOn: Binding(
                            get: { roll.autoGradeFlavor == flavor },
                            set: { isOn in
                                guard isOn else { return }
                                roll.autoGradeFlavor = flavor
                                app.settings.autoGradeFlavor = flavor.rawValue
                                app.saveSettings()
                                if app.space == .adjust && roll.canAutoGrade {
                                    roll.autoGradeSelectedFrames(flavor: flavor)
                                }
                            }
                        )
                    )
                }
            }

            Divider()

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
