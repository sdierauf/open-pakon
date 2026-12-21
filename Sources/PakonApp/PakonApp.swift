import SwiftUI
import AppKit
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
        let sidecarStore = app.roll.sidecarStore
        let tasteStore = app.roll.tasteProfileStore
        if let group = app.scanner.beginTeardownWait() {
            AppLogger.shared.warn("waiting up to 120s for hardware teardown on quit", category: "app")
            app.roll.prepareSidecarFlushOnQuit()
            let queue = DispatchQueue(label: "pakon.quit.teardown")
            queue.async {
                _ = sidecarStore.flushAndWait(timeout: 2.0)
                tasteStore.flushPersistence()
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
        _ = app.roll.flushPendingSidecarWritesAndWait(timeout: 2.0)
        tasteStore.flushPersistence()
        AppPaths.clearTempDir(tempDir, full: true)
        AppLogger.shared.info("terminating cleanly", category: "app")
        AppLogger.shared.flush()
        return .terminateNow
    }
}

private struct AppKitAudioCuePlayer: AudioCuePlaying {
    func playCue(named name: String) {
        DispatchQueue.main.async {
            guard NSApp != nil else { return }
            NSSound(named: NSSound.Name(name))?.play()
        }
    }
}

@main
struct PakonApp: App {
    @NSApplicationDelegateAdaptor(PakonAppDelegate.self) private var delegate
    @StateObject private var app = AppState(audioCuePlayer: AppKitAudioCuePlayer())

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
            PakonCommands(app: app, roll: app.roll, autoGrade: app.roll.autoGrade)
        }
    }
}

@MainActor
private struct PakonCommands: Commands {
    @ObservedObject var app: AppState
    @ObservedObject var roll: RollManager
    @ObservedObject var autoGrade: AutoGradeStore

    private var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSTextView
    }

    private var menuState: CommandMenuState {
        CommandMenuState(
            space: app.space,
            isEditingText: isEditingText,
            isBusy: roll.isBusy,
            canUndoFrames: roll.canUndoFrames,
            canRedoFrames: roll.canRedoFrames,
            canUndoAdjust: roll.canUndoAdjust,
            canRedoAdjust: roll.canRedoAdjust,
            canAutoGradeRoll: roll.canAutoGrade,
            hasBoxes: !roll.boxes.isEmpty,
            hasSelectedFrames: !roll.selectedFrameIndices.isEmpty,
            hasFrameEdits: !roll.frameEdits.isEmpty,
            hasCopiedGrade: roll.hasCopiedGrade
        )
    }

    private var canUndo: Bool { menuState.canUndo }
    private var canRedo: Bool { menuState.canRedo }
    private var canAutoGrade: Bool { menuState.canAutoGrade }
    private var canOpenRingAround: Bool { menuState.canOpenRingAround }
    private var canToggleLabDirector: Bool { menuState.canToggleLabDirector }
    private var canCopyGrade: Bool { menuState.canCopyGrade }
    private var canPasteGrade: Bool { menuState.canPasteGrade }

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
                OpenRollPanel.openRollOrFolder(app: app)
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
            .disabled(!menuState.canRefreshWorkFolder)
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
                    roll.autoGradeSelectedFrames(
                        flavor: autoGrade.flavor,
                        scope: autoGrade.scope,
                        moodMode: autoGrade.moodMode,
                        bwGrade: autoGrade.bwGrade
                    )
                }
            }
            .keyboardShortcut("a", modifiers: [.command, .option])
            .disabled(!canAutoGrade)

            Button("Ring-Around...") {
                guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return }
                if app.space == .adjust && !roll.boxes.isEmpty {
                    roll.openRingAroundSheet(for: roll.primarySelectedFrameIndex)
                }
            }
            .keyboardShortcut("a", modifiers: .option)
            .disabled(!canOpenRingAround)

            Button(autoGrade.labDirectorBarVisible ? "Hide Lab Director" : "Show Lab Director") {
                if app.space == .adjust {
                    roll.toggleLabDirectorBar()
                }
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(!canToggleLabDirector)

            Menu("Auto Grade Flavor") {
                ForEach(AutoGrade.Flavor.allCases) { flavor in
                    Toggle(
                        flavor.menuDisplayName,
                        isOn: Binding(
                            get: { autoGrade.flavor == flavor },
                            set: { isOn in
                                guard isOn else { return }
                                autoGrade.flavor = flavor
                                app.settings.autoGradeFlavor = flavor.rawValue
                                app.saveSettings()
                                if app.space == .adjust && roll.canAutoGrade {
                                    roll.autoGradeSelectedFrames(
                                        flavor: flavor,
                                        scope: autoGrade.scope,
                                        moodMode: autoGrade.moodMode,
                                        bwGrade: autoGrade.bwGrade
                                    )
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
