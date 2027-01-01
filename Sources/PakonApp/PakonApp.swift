import SwiftUI
import AppKit
import PakonCore
import PakonImage
import PakonUI
import PakonUISpaces

@MainActor
final class PakonAppDelegate: NSObject, NSApplicationDelegate {
    weak var appState: AppState?
    private var focusObservers: [NSObjectProtocol] = []
    private var sleepObserver: NSObjectProtocol?
    private var firstResponderObservation: NSKeyValueObservation?
    private weak var observedKeyWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let isDark = appState?.activeTheme.isDark {
            NSApp.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        installTextEditingObservers()
        installSleepObserver()
        AppLogger.shared.info("applicationDidFinishLaunching", category: "app")
    }

    private func installSleepObserver() {
        guard sleepObserver == nil else { return }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let scanner = self.appState?.scanner else { return }
                if scanner.hasActiveHardwareOperation {
                    AppLogger.shared.warn(
                        "system will sleep while hardware operation \(scanner.operation.rawValue) active; stopping",
                        category: "app"
                    )
                    scanner.stopActiveOperation()
                }
            }
        }
    }

    private func removeSleepObserver() {
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
            self.sleepObserver = nil
        }
    }

    private func installTextEditingObservers() {
        guard focusObservers.isEmpty else { return }
        let nc = NotificationCenter.default
        let names: [Notification.Name] = [
            NSText.didBeginEditingNotification,
            NSText.didEndEditingNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification
        ]
        for name in names {
            let token = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.attachFirstResponderObserver()
                    self?.syncTextEditingState()
                }
            }
            focusObservers.append(token)
        }
        attachFirstResponderObserver()
    }

    private func attachFirstResponderObserver() {
        let keyWindow = NSApp.keyWindow
        if observedKeyWindow === keyWindow && firstResponderObservation != nil {
            return
        }
        firstResponderObservation?.invalidate()
        firstResponderObservation = nil
        observedKeyWindow = keyWindow
        guard let keyWindow else { return }
        firstResponderObservation = keyWindow.observe(\.firstResponder, options: [.initial, .new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.syncTextEditingState()
            }
        }
    }

    func syncTextEditingState() {
        guard let app = appState else { return }
        let editing = NSApp.keyWindow?.firstResponder is NSTextView
        if app.commandMenu.isEditingText != editing {
            app.commandMenu.isEditingText = editing
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppLogger.shared.info("applicationShouldTerminate started", category: "app")
        guard let app = appState else {
            AppLogger.shared.flush()
            return .terminateNow
        }
        app.scanner.stopMonitoring()
        removeSleepObserver()
        app.roll.prepareSidecarFlushOnQuit()
        let roll = app.roll
        let needsRollDrain = roll.hasActiveRollJob
        let tempDir = app.paths.tempDir
        let sidecarStore = roll.sidecarStore
        let tasteStore = roll.tasteProfileStore
        let transport = app.scanner.transport
        if let group = app.scanner.beginTeardownWait() {
            AppLogger.shared.warn("waiting up to 120s for hardware teardown on quit", category: "app")
            app.isQuittingHardwareTeardown = true
            let queue = DispatchQueue(label: "pakon.quit.teardown")
            queue.async {
                let rollDrained = roll.waitForRollJobs(timeout: 5.0)
                _ = sidecarStore.flushAndWait(timeout: 2.0)
                tasteStore.flushPersistence()
                _ = group.wait(timeout: .now() + 120.0)
                if rollDrained {
                    AppPaths.clearTempDir(tempDir, full: true)
                } else {
                    AppLogger.shared.warn("rollJobQueue did not drain within 5.0s; skipping tempDir cleanup on quit", category: "app")
                }
                AppLogger.shared.info("hardware teardown finished; terminating", category: "app")
                transport.flushTrace()
                AppLogger.shared.flush()
                DispatchQueue.main.async {
                    app.isQuittingHardwareTeardown = false
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        if needsRollDrain {
            AppLogger.shared.warn("waiting up to 5s for active roll job drain on quit", category: "app")
            let queue = DispatchQueue(label: "pakon.quit.roll-drain")
            queue.async {
                let rollDrained = roll.waitForRollJobs(timeout: 5.0)
                _ = sidecarStore.flushAndWait(timeout: 2.0)
                tasteStore.flushPersistence()
                if rollDrained {
                    AppPaths.clearTempDir(tempDir, full: true)
                } else {
                    AppLogger.shared.warn("rollJobQueue did not drain within 5.0s; skipping tempDir cleanup on quit", category: "app")
                }
                AppLogger.shared.info("roll job drain finished; terminating", category: "app")
                transport.flushTrace()
                AppLogger.shared.flush()
                DispatchQueue.main.async {
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
            return .terminateLater
        }
        let rollDrained = roll.waitForRollJobs(timeout: 1.0)
        _ = sidecarStore.flushAndWait(timeout: 2.0)
        tasteStore.flushPersistence()
        if rollDrained {
            AppPaths.clearTempDir(tempDir, full: true)
        } else {
            AppLogger.shared.warn("rollJobQueue did not drain within 1.0s; skipping tempDir cleanup on quit", category: "app")
        }
        AppLogger.shared.info("terminating cleanly", category: "app")
        transport.flushTrace()
        AppLogger.shared.flush()
        return .terminateNow
    }
}

private struct AppKitAudioCuePlayer: AudioCuePlaying {
    func playCue(named name: String) {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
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
        Window("OpenPakon", id: "main") {
            ContentRootView(app: app)
                .frame(minWidth: 1080, minHeight: 720)
                .onAppear {
                    delegate.appState = app
                    NSApp.appearance = NSAppearance(named: app.activeTheme.isDark ? .darkAqua : .aqua)
                    delegate.syncTextEditingState()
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
            PakonCommands(app: app, menu: app.commandMenu)
        }
    }
}

@MainActor
private struct PakonCommands: Commands {
    let app: AppState
    @ObservedObject var menu: CommandMenuStore

    private var roll: RollManager { app.roll }
    private var autoGrade: AutoGradeStore { app.roll.autoGrade }

    private var isEditingText: Bool {
        (NSApp.keyWindow?.firstResponder is NSTextView) || menu.isEditingText
    }

    private var menuState: CommandMenuState {
        menu.state(isEditingText: isEditingText)
    }

    private var canUndo: Bool { menuState.canUndo }
    private var canRedo: Bool { menuState.canRedo }
    private var canAutoGrade: Bool { menuState.canAutoGrade }
    private var canOpenRingAround: Bool { menuState.canOpenRingAround }
    private var canToggleLabDirector: Bool { menuState.canToggleLabDirector }
    private var canAutoOrient: Bool { menuState.canAutoOrient }
    private var canResetSelection: Bool { menuState.canResetSelection }
    private var canCopyGrade: Bool { menuState.canCopyGrade }
    private var canPasteGrade: Bool { menuState.canPasteGrade }
    private var canToggleSkip: Bool { menuState.canToggleSkip }

    private func switchSpace(_ space: AppSpace) {
        if app.isSpaceAvailable(space) {
            app.space = space
        }
    }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                app.space = .settings
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandGroup(replacing: .newItem) {
            Button("Open Roll or Folder…") {
                guard confirmCancelExportIfNeeded(app: app, targetName: "another roll") else { return }
                OpenRollPanel.openRollOrFolder(app: app)
            }
            .keyboardShortcut("o", modifiers: .command)

            Button("Open Planar Folder…") {
                guard confirmCancelExportIfNeeded(app: app, targetName: "a planar folder") else { return }
                OpenRollPanel.openPlanarFolder(app: app)
            }
            .keyboardShortcut("o", modifiers: [.command, .shift])

            Button("Close Roll") {
                app.closeActiveRoll()
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(!menu.hasOpenedRoll || menu.isBusy || menu.isExporting)

            Divider()

            Button("Reveal Debug Log in Finder") {
                MacPlatformServices.revealInFinder(app.paths.logFileURL)
            }
            .keyboardShortcut("l", modifiers: [.command, .option])
        }

        CommandMenu("View") {
            Button("Home") { switchSpace(.home) }
                .keyboardShortcut("1", modifiers: .command)
            Button("Scan") { switchSpace(.scan) }
                .keyboardShortcut("2", modifiers: .command)
            Button("Frames") { switchSpace(.frames) }
                .keyboardShortcut("3", modifiers: .command)
            Button("Adjust") { switchSpace(.adjust) }
                .keyboardShortcut("4", modifiers: .command)
                .disabled(!menu.canAccessAdjust)
            Button("Export") { switchSpace(.export) }
                .keyboardShortcut("5", modifiers: .command)
                .disabled(!menu.canAccessExport)
            Button("Settings") { switchSpace(.settings) }
                .keyboardShortcut("6", modifiers: .command)

            Divider()

            Menu("Theme") {
                ForEach(AppTheme.allCases) { theme in
                    Toggle(
                        theme.displayName,
                        isOn: Binding(
                            get: { menu.activeTheme == theme },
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
                app.refreshWorkDirListingsAsync()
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
                    roll.autoGradeSelectedFrames(bwGrade: autoGrade.bwGrade)
                }
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(!canAutoGrade)

            Button("Ring-Around…") {
                guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return }
                if app.space == .adjust && !roll.boxes.isEmpty && !autoGrade.showRingAroundSheet {
                    roll.openRingAroundSheet(for: roll.primarySelectedFrameIndex)
                }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(!canOpenRingAround)

            Button(menu.labDirectorBarVisible ? "Hide Lab Director" : "Show Lab Director") {
                if app.space == .adjust {
                    roll.toggleLabDirectorBar()
                }
            }
            .keyboardShortcut("l", modifiers: .command)
            .disabled(!canToggleLabDirector)

            Button("Auto-Orient Selected") {
                guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return }
                if app.space == .adjust {
                    roll.autoOrientSelectedFrames()
                }
            }
            .keyboardShortcut("o", modifiers: [.command, .option])
            .disabled(!canAutoOrient)

            Divider()

            Button("Copy Grade") {
                if app.space == .adjust {
                    roll.copyGradeFromSelection()
                }
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!canCopyGrade)

            Button("Paste Grade") {
                if app.space == .adjust {
                    roll.pasteGradeToSelection(colourOnly: false)
                }
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .disabled(!canPasteGrade)

            Button("Paste Color Only") {
                if app.space == .adjust {
                    roll.pasteGradeToSelection(colourOnly: true)
                }
            }
            .keyboardShortcut("v", modifiers: [.command, .option, .shift])
            .disabled(!canPasteGrade)

            Divider()

            Button("Toggle Skip on Export") {
                guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return }
                guard app.space == .adjust, !roll.isBusy else { return }
                roll.toggleSkipForSelection()
            }
            .disabled(!canToggleSkip)

            Button("Reset Selected Frame(s)") {
                guard !(NSApp.keyWindow?.firstResponder is NSTextView) else { return }
                guard app.space == .adjust, confirmResetSelectionIfNeeded(roll: roll) else { return }
                roll.resetSelectedEdits()
            }
            .keyboardShortcut(.delete, modifiers: [.command, .shift])
            .disabled(!canResetSelection)
        }

        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts…") {
                guard !autoGrade.showRingAroundSheet else { return }
                app.showShortcutsSheet.toggle()
            }
            .keyboardShortcut("/", modifiers: .command)
        }
    }

    private func confirmResetSelectionIfNeeded(roll: RollManager) -> Bool {
        let def = FrameEdit()
        let editedCount = roll.selectedFrameIndices.filter { idx in
            idx < roll.frameEdits.count && roll.frameEdits[idx] != def
        }.count
        guard editedCount > 1 else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Reset \(editedCount) Edited Frames?"
        alert.informativeText = "Resets color, tone, orientation, and skip flags to defaults. You can undo with ⌘Z."
        alert.addButton(withTitle: "Reset Frames")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func confirmCancelExportIfNeeded(app: AppState, targetName: String) -> Bool {
        guard app.roll.export.isExporting else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Cancel Active Export?"
        alert.informativeText = "An export is currently running. Opening \(targetName) will cancel it."
        alert.addButton(withTitle: "Cancel Export & Open")
        alert.addButton(withTitle: "Keep Exporting")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
