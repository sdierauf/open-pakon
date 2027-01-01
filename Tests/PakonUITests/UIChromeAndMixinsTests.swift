import AppKit
import Observation
import SwiftUI
import Testing
import PakonCore
import PakonProto
import PakonUITheme
import PakonUISpaces
@testable import PakonUIAdjust

@MainActor
private final class MockConfirmationDialogService: ConfirmationDialogService {
    var nextResult: Bool = true
    private(set) var recordedPrompts: [ConfirmationPrompt] = []

    func confirm(_ prompt: ConfirmationPrompt) -> Bool {
        recordedPrompts.append(prompt)
        return nextResult
    }
}

@MainActor
@Observable
private final class LazyStateTestParentModel {
    var tick: Int = 0
}

@MainActor
@Observable
private final class LazyStateTestChildState {
    var label: String = "initial"
}

@MainActor
private final class LazyStateTestProbe {
    var factoryCalls = 0
    var childBodyCalls = 0
    var observedIDs: [ObjectIdentifier] = []

    func makeChildState() -> LazyStateTestChildState {
        factoryCalls += 1
        return LazyStateTestChildState()
    }
}

private struct LazyStateTestChildView: View {
    let tick: Int
    let probe: LazyStateTestProbe
    @LazyViewState private var state: LazyStateTestChildState

    init(tick: Int, probe: LazyStateTestProbe) {
        self.tick = tick
        self.probe = probe
        self._state = LazyViewState(wrappedValue: probe.makeChildState())
    }

    var body: some View {
        probe.childBodyCalls += 1
        probe.observedIDs.append(ObjectIdentifier(state))
        return Text("\(tick)-\(state.label)")
    }
}

private struct LazyStateTestParentView: View {
    let model: LazyStateTestParentModel
    let probe: LazyStateTestProbe

    var body: some View {
        LazyStateTestChildView(tick: model.tick, probe: probe)
    }
}

@Suite("UI Chrome, Confirmations & Presentation Mixins")
struct UIChromeAndMixinsTests {
    @Test("ConfirmationPrompt produces accurate copy and ConfirmationDialogService gates appropriately")
    @MainActor
    func confirmationPromptsAndGating() {
        let mock = MockConfirmationDialogService()

        // Not exporting -> does not prompt
        #expect(mock.confirmCancelExportIfNeeded(isExporting: false, targetName: "roll_01"))
        #expect(mock.recordedPrompts.isEmpty)

        // Exporting -> prompts with targetName
        mock.nextResult = false
        #expect(!mock.confirmCancelExportIfNeeded(isExporting: true, targetName: "roll_01"))
        #expect(mock.recordedPrompts == [.cancelActiveExport(targetName: "roll_01")])
        #expect(mock.recordedPrompts[0].title == "Cancel Active Export?")
        #expect(mock.recordedPrompts[0].message.contains("roll_01"))
        #expect(mock.recordedPrompts[0].confirmTitle == "Cancel Export & Open")
        #expect(mock.recordedPrompts[0].cancelTitle == "Keep Exporting")

        // Reset <= 1 edited frame -> does not prompt
        mock.nextResult = false
        #expect(mock.confirmResetEditedFramesIfNeeded(editedCount: 0))
        #expect(mock.confirmResetEditedFramesIfNeeded(editedCount: 1))
        #expect(mock.recordedPrompts.count == 1)

        // Reset > 1 edited frames -> prompts
        mock.nextResult = true
        #expect(mock.confirmResetEditedFramesIfNeeded(editedCount: 4))
        #expect(mock.recordedPrompts.last == .resetEditedFrames(count: 4))
        #expect(ConfirmationPrompt.resetEditedFrames(count: 4).title == "Reset 4 Edited Frames?")

        // Pluralization for resetLearnedTaste
        let singularTaste = ConfirmationPrompt.resetLearnedTaste(samples: 1, stocks: 1)
        #expect(singularTaste.message.contains("1 learned sample across 1 film stock."))
        let pluralTaste = ConfirmationPrompt.resetLearnedTaste(samples: 5, stocks: 2)
        #expect(pluralTaste.message.contains("5 learned samples across 2 film stocks."))

        // Clear calibration cache & destructive reframe
        let calPrompt = ConfirmationPrompt.clearCalibrationCache(sizeDescription: "12 KB")
        #expect(calPrompt.title == "Clear Calibration Cache?")
        #expect(calPrompt.message.contains("12 KB"))

        let reframePrompt = ConfirmationPrompt.destructiveReframe(title: "Re-run Auto-Frame?", detail: "Replaces crops.")
        #expect(reframePrompt.title == "Re-run Auto-Frame?")
        #expect(reframePrompt.message == "Replaces crops.")
        #expect(reframePrompt.confirmTitle == "Continue")
    }

    @Test("ScannerPresence presentation helpers cover disconnected, cold, warm, and foreign firmware states")
    func scannerPresencePresentation() {
        let palette = BrutalTheme.palette(for: .kodak)

        let disconnected = ScannerPresence.disconnected
        #expect(disconnected.dotColor(in: palette) == palette.tab)
        #expect(!disconnected.needsFirmwareAction)
        #expect(disconnected.cardTitle == "Scanner · Disconnected")
        #expect(disconnected.modelDisplay == "None")
        #expect(disconnected.serialDisplay == "—")

        let cold = ScannerPresence.cold(bus: "1", address: 2)
        #expect(cold.dotColor(in: palette) == palette.warn)
        #expect(cold.needsFirmwareAction)
        #expect(cold.cardTitle == "Scanner · Bootloader")
        #expect(cold.modelDisplay == "Cold bootloader")
        #expect(cold.serialDisplay == "Pending firmware")

        let warm = ScannerPresence.warm(bus: "1", address: 3, model: .f135Plus, serial: 12345, foreignFirmware: false)
        #expect(warm.dotColor(in: palette) == palette.ok)
        #expect(!warm.needsFirmwareAction)
        #expect(warm.cardTitle == "Scanner · Ready")
        #expect(warm.modelDisplay == ScannerModel.f135Plus.name)
        #expect(warm.serialDisplay == "#12345")

        let foreign = ScannerPresence.warm(bus: "1", address: 4, model: .f135, serial: nil, foreignFirmware: true)
        #expect(foreign.dotColor(in: palette) == palette.warn)
        #expect(foreign.needsFirmwareAction)
        #expect(foreign.cardTitle == "Scanner · Foreign Firmware")
        #expect(foreign.modelDisplay == "\(ScannerModel.f135.name) (Foreign FW)")
        #expect(foreign.serialDisplay == "Unknown")
    }

    @Test("BrutalCard trailing header, BrutalBanner styles, BrutalDismissButton, and LocalKeyMonitorModifier render cleanly")
    @MainActor
    func brutalChromeComponentsOffscreenRender() throws {
        let nsApp = NSApplication.shared
        nsApp.setActivationPolicy(.prohibited)

        for theme in [AppTheme.kodak, AppTheme.noritsu] {
            let palette = BrutalTheme.palette(for: theme)
            let showcase = VStack(spacing: 12) {
                BrutalCard("Card With Trailing", padding: 10, spacing: 6) {
                    BrutalPill("BADGE", accent: true)
                } content: {
                    Text("Card body")
                }

                BrutalBanner(tone: .warning, style: .boxed(shadowOffset: 2)) {
                    StatusDot(color: palette.warn)
                } content: {
                    Text("Boxed warning banner")
                } trailing: {
                    BrutalDismissButton(accessibilityLabel: "Dismiss warning") {}
                }

                BrutalBanner(tone: .error, style: .edgeBar) {
                    StatusDot(color: palette.dangerText)
                } content: {
                    Text("Edge bar error banner")
                } trailing: {
                    BrutalDismissButton(size: 18, accessibilityLabel: "Dismiss error") {}
                }
            }
            .padding(16)
            .background(palette.paper)
            .environment(\.brutalPalette, palette)
            .localKeyDownMonitor(matching: [.keyDown]) { $0 }
            .frame(width: 520, height: 320)

            let hosting = NSHostingView(rootView: showcase)
            hosting.frame = NSRect(origin: .zero, size: CGSize(width: 520, height: 320))
            let window = NSWindow(
                contentRect: hosting.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
            window.contentView = hosting
            window.layoutIfNeeded()
            hosting.layoutSubtreeIfNeeded()
            hosting.displayIfNeeded()
            defer { window.orderOut(nil) }

            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            #expect(rep.pixelsWide > 0 && rep.pixelsHigh > 0)
        }
    }

    @Test("AdjustLocalState isolates loupe pan updates from activeToolKind and @ObservationIgnored scrubbing flags")
    @MainActor
    func adjustLocalStateObservationIsolation() {
        let local = AdjustLocalState()
        local.toolMode = .loupe(LoupeSession(isLoading: false, frameIndex: 0, panOffset: .zero))

        let toolbarInvalidated = AtomicFlag(false)
        withObservationTracking {
            _ = local.isLoupeMode
            _ = local.hasActiveTool
            _ = local.isScrubbing
        } onChange: {
            toolbarInvalidated.value = true
        }

        // High-frequency loupe pan & scrubbing flag mutations must NOT invalidate toolbar tool-kind observers
        local.isScrubbing = true
        local.updateLoupeSession { $0.panOffset = CGSize(width: 42, height: -18) }
        #expect(!toolbarInvalidated.value)

        // Switching tool kind DOES invalidate
        local.isEyedropperMode = true
        #expect(toolbarInvalidated.value)
        #expect(local.activeToolKind == .eyedropper)
    }

    @Test("@LazyViewState evaluates its factory closure only once across parent re-renders")
    @MainActor
    func lazyViewStateConstructsOnceAcrossParentRerenders() async throws {
        let nsApp = NSApplication.shared
        nsApp.setActivationPolicy(.prohibited)

        let model = LazyStateTestParentModel()
        let probe = LazyStateTestProbe()
        let hosting = NSHostingView(rootView: LazyStateTestParentView(model: model, probe: probe))
        hosting.frame = NSRect(origin: .zero, size: CGSize(width: 240, height: 60))
        let window = NSWindow(
            contentRect: hosting.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        defer { window.orderOut(nil) }

        #expect(probe.factoryCalls == 1)
        let firstID = try #require(probe.observedIDs.first)

        // Force multiple parent re-renders that re-instantiate LazyStateTestChildView structs
        for nextTick in 1...4 {
            model.tick = nextTick
            let updated = await TestWindowCapture.waitUntil(timeout: 2.0) {
                hosting.layoutSubtreeIfNeeded()
                return probe.childBodyCalls >= nextTick + 1
            }
            #expect(updated)
        }

        #expect(probe.factoryCalls == 1)
        #expect(probe.observedIDs.count >= 5)
        #expect(probe.observedIDs.allSatisfy { $0 == firstID })
    }
}
