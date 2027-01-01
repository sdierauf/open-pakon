import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import Testing
import PakonTestFixtures
@testable import PakonCore
import PakonUI
import PakonUISpaces
import PakonUITheme
import PakonImage
import PakonProto

@Suite("Export View Click & Shortcut Tests", .serialized)
@MainActor
struct ExportViewClickTests {
    private static var nextEventNumber = 1000

    private static func findViews(in root: NSView, matching predicate: (NSView) -> Bool) -> [NSView] {
        var out: [NSView] = []
        if predicate(root) { out.append(root) }
        for sub in root.subviews {
            out.append(contentsOf: findViews(in: sub, matching: predicate))
        }
        return out
    }

    private static func findButtonView(in hosting: NSView, identifier: String) -> NSView? {
        findViews(in: hosting) { view in
            view.identifier?.rawValue == identifier
        }.first
    }

    /// Right-column format checkboxes sorted top-to-bottom in window coordinates.
    private static func findRightCardCheckboxRects(in hosting: NSView) -> [NSRect] {
        let minX = hosting.bounds.width * 0.44
        return findViews(in: hosting) { view in
            String(describing: type(of: view)) == "_FocusRingView"
        }
        .map { $0.convert($0.bounds, to: nil) }
        .filter { rect in
            rect.minX >= minX
                && rect.height >= 14
                && rect.height <= 20
                && rect.width >= 60
        }
        .sorted { $0.midY > $1.midY }
    }

    private static func sendClick(
        windowPoint: NSPoint,
        in window: NSWindow,
        holdSeconds: TimeInterval = 0.04,
        dragDelta: CGPoint = .zero
    ) async {
        let t0 = ProcessInfo.processInfo.systemUptime
        nextEventNumber += 1
        let down = NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: windowPoint,
            modifierFlags: [],
            timestamp: t0,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: nextEventNumber,
            clickCount: 1,
            pressure: 1.0
        )!
        window.sendEvent(down)
        if holdSeconds > 0 {
            await TestWindowCapture.pumpRunLoop(seconds: holdSeconds)
        }
        if dragDelta != .zero {
            nextEventNumber += 1
            let drag = NSEvent.mouseEvent(
                with: .leftMouseDragged,
                location: NSPoint(x: windowPoint.x + dragDelta.x, y: windowPoint.y + dragDelta.y),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: nextEventNumber,
                clickCount: 1,
                pressure: 1.0
            )!
            window.sendEvent(drag)
            await TestWindowCapture.pumpRunLoop(seconds: 0.02)
        }
        nextEventNumber += 1
        let up = NSEvent.mouseEvent(
            with: .leftMouseUp,
            location: NSPoint(x: windowPoint.x + dragDelta.x, y: windowPoint.y + dragDelta.y),
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: nextEventNumber,
            clickCount: 1,
            pressure: 0.0
        )!
        window.sendEvent(up)
    }

    @discardableResult
    private static func sendCmdReturn(in window: NSWindow) -> Bool {
        let keyDown = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.command],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\r",
            charactersIgnoringModifiers: "\r",
            isARepeat: false,
            keyCode: 36
        )!
        return window.performKeyEquivalent(with: keyDown)
    }

    private static func makeSyntheticRollFixture(
        prefix: String,
        orderName: String = "000002",
        frameCount: Int = 2,
        frameWidth: Int = 120,
        frameHeight: Int = 140,
        includeStaleExportDir: Bool = false
    ) throws -> (root: URL, paths: AppPaths, app: AppState, rollDir: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp"),
            resourceRoot: TestFixtures.repoRoot
        )
        paths.ensureDirectories()

        let rollDir = paths.defaultWorkDir.appendingPathComponent(orderName)
        try FileManager.default.createDirectory(at: rollDir, withIntermediateDirectories: true)
        let rawURL = rollDir.appendingPathComponent("scan-c41-base16.raw")
        try Data(repeating: 0x11, count: 1024).write(to: rawURL)

        let gap = 20
        let rows = gap + frameCount * (frameHeight + gap)
        var img = ImageU16(rows: rows, cols: frameWidth, channels: 3)
        for r in 0..<rows {
            for c in 0..<frameWidth {
                img[r, c, 0] = UInt16(18000 + (r * 37 + c * 19) % 12000)
                img[r, c, 1] = UInt16(14000 + (r * 23 + c * 29) % 10000)
                img[r, c, 2] = UInt16(10000 + (r * 17 + c * 31) % 8000)
            }
        }
        let ribbonURL = paths.tempDir.appendingPathComponent("ribbon.npy")
        try Npy.writeImageU16(ribbonURL, img)

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.setTheme(.kodak)
        if includeStaleExportDir {
            let staleRollDir = paths.defaultWorkDir.appendingPathComponent("previous-roll")
            try FileManager.default.createDirectory(at: staleRollDir, withIntermediateDirectories: true)
            try Data([0x01]).write(to: staleRollDir.appendingPathComponent("old.raw"))
            app.setExportDir(staleRollDir)
        }
        app.settings.lastExportFormats = ["jpeg", "contact"]
        app.saveSettings()

        let boxes = (0..<frameCount).map { i in
            let r0 = gap + i * (frameHeight + gap)
            return FrameBox(r0: r0, c0: 0, r1: r0 + frameHeight, c1: frameWidth)
        }
        let meta = RollMeta(
            ribbon: ribbonURL,
            ir: false,
            rows: rows,
            cols: frameWidth,
            previewScale: 1,
            previewRows: rows,
            previewCols: frameWidth,
            dmin: [42000.0, 31000.0, 20000.0],
            boxes: boxes.map(\.asArray),
            oem: false,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        app.roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: meta,
            previewStripImage: nil,
            boxes: boxes,
            frameEdits: Array(repeating: FrameEdit(), count: frameCount),
            adjustImages: [:]
        )
        app.roll.engine = .psi24
        app.roll.export.exportOrderName = orderName
        app.space = .export
        return (root, paths, app, rollDir)
    }

    private static func hostView<V: View>(_ view: V, size: CGSize = CGSize(width: 1440, height: 900)) async -> (NSWindow, NSHostingView<AnyView>) {
        let nsApp = NSApplication.shared
        nsApp.setActivationPolicy(.prohibited)

        let hosting = NSHostingView(rootView: AnyView(view.frame(width: size.width, height: size.height)))
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: size.width, height: size.height),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.orderBack(nil)
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
        await TestWindowCapture.pumpRunLoop(seconds: 0.2)
        return (window, hosting)
    }

    @Test("Toggling Raw DNG / Contact Sheet then clicking Export CTA runs real export and writes selected formats")
    func toggleFormatsThenClickExportWritesRealFiles() async throws {
        let (root, _, app, rollDir) = try Self.makeSyntheticRollFixture(
            prefix: "pakon-export-click-real",
            orderName: "000002",
            frameCount: 2,
            includeStaleExportDir: true
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let (window, hosting) = await Self.hostView(ContentRootView(app: app), size: CGSize(width: 1440, height: 900))
        defer { window.orderOut(nil) }

        // Toggle Raw DNG on (index 2: JPEG, TIFF, Raw DNG, Contact Sheet)
        let checksBefore = Self.findRightCardCheckboxRects(in: hosting)
        try #require(checksBefore.count >= 4)
        let rawRect = checksBefore[2]
        await Self.sendClick(windowPoint: NSPoint(x: rawRect.midX, y: rawRect.midY), in: window)
        await TestWindowCapture.pumpRunLoop(seconds: 0.15)
        #expect(app.settings.lastExportFormats.contains("raw"))

        // Toggle Contact Sheet off (index 3: JPEG, TIFF, Raw DNG, Contact Sheet)
        let checksAfterRaw = Self.findRightCardCheckboxRects(in: hosting)
        try #require(checksAfterRaw.count >= 4)
        let csRect = checksAfterRaw[3]
        await Self.sendClick(windowPoint: NSPoint(x: csRect.midX, y: csRect.midY), in: window)
        await TestWindowCapture.pumpRunLoop(seconds: 0.15)
        #expect(app.settings.lastExportFormats == ["jpeg", "raw"])

        // Click Export CTA via its AppKit NSUserInterfaceItemIdentifier view
        let exportBtn = try #require(Self.findButtonView(in: hosting, identifier: "export-cta-button"))
        #expect(exportBtn.acceptsFirstMouse(for: nil))
        let btnRect = exportBtn.convert(exportBtn.bounds, to: nil)
        #expect(btnRect.width >= 90 && btnRect.height >= 24)
        await Self.sendClick(windowPoint: NSPoint(x: btnRect.midX, y: btnRect.midY), in: window)

        let finished = await TestWindowCapture.waitUntil(timeout: 20.0) {
            !app.roll.export.isExporting && (!app.roll.export.exportedFrames.isEmpty || app.roll.export.lastExportError != nil)
        }
        #expect(finished)
        #expect(app.roll.export.lastExportError == nil)
        #expect(app.roll.export.exportedOrderDir?.standardizedFileURL == rollDir.standardizedFileURL)
        #expect(app.roll.export.exportedFrames.count == 2)
        #expect(FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("jpeg/frame_01.jpg").path))
        #expect(FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("jpeg/frame_02.jpg").path))
        #expect(FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("raw/frame_01.dng").path))
        #expect(FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("raw/frame_02.dng").path))
        #expect(!FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("contact_sheet.jpg").path))
    }

    @Test("Export button responds to edges, trackpad drift, drag-out cancel, focused text field, scrolled view, and Cmd+Return")
    func exportButtonHitMatrixAndShortcut() async throws {
        let (root, _, app, rollDir) = try Self.makeSyntheticRollFixture(
            prefix: "pakon-export-hit-matrix",
            orderName: "000003",
            frameCount: 1
        )
        defer { try? FileManager.default.removeItem(at: root) }

        app.settings.lastExportFormats = ["jpeg"]
        app.saveSettings()

        let (window, hosting) = await Self.hostView(
            ExportView(app: app, confirmOverwrite: { _ in .overwrite })
                .environment(\.brutalPalette, BrutalTheme.palette(for: .kodak)),
            size: CGSize(width: 1080, height: 560)
        )
        defer { window.orderOut(nil) }

        let clickCases: [(String, CGFloat, CGFloat, CGPoint)] = [
            ("center", 0.5, 0.5, .zero),
            ("top-left-edge", 0.02, 0.98, .zero),
            ("top-center-edge", 0.5, 0.98, .zero),
            ("bottom-right-edge", 0.98, 0.02, .zero),
            ("micro-drag", 0.5, 0.5, CGPoint(x: 4, y: 2)),
            ("in-bounds-trackpad-drift", 0.5, 0.5, CGPoint(x: 12, y: 6)),
        ]

        for (label, fx, fy, drag) in clickCases {
            app.roll.export.clearExportError()
            try? FileManager.default.removeItem(at: rollDir.appendingPathComponent("jpeg"))
            await TestWindowCapture.pumpRunLoop(seconds: 0.1)
            let btn = try #require(Self.findButtonView(in: hosting, identifier: "export-cta-button"), "Missing Export CTA for case \(label)")
            let rect = btn.convert(btn.bounds, to: nil)
            let pt = NSPoint(x: rect.minX + rect.width * fx, y: rect.minY + rect.height * fy)
            await Self.sendClick(windowPoint: pt, in: window, holdSeconds: 0.05, dragDelta: drag)
            let done = await TestWindowCapture.waitUntil(timeout: 15.0) {
                !app.roll.export.isExporting && FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("jpeg/frame_01.jpg").path)
            }
            #expect(done, "Export did not complete for click case '\(label)'")
            #expect(app.roll.export.lastExportError == nil)
        }

        // Drag well outside the button before releasing -> must cancel and NOT export
        try? FileManager.default.removeItem(at: rollDir.appendingPathComponent("jpeg"))
        await TestWindowCapture.pumpRunLoop(seconds: 0.08)
        let dragOutBtn = try #require(Self.findButtonView(in: hosting, identifier: "export-cta-button"))
        let dragOutRect = dragOutBtn.convert(dragOutBtn.bounds, to: nil)
        await Self.sendClick(
            windowPoint: NSPoint(x: dragOutRect.midX, y: dragOutRect.midY),
            in: window,
            holdSeconds: 0.05,
            dragDelta: CGPoint(x: 0, y: 80)
        )
        await TestWindowCapture.pumpRunLoop(seconds: 0.2)
        #expect(!app.roll.export.isExporting)
        #expect(!FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("jpeg/frame_01.jpg").path))

        // Focus Order Name text field and verify BOTH click and Cmd+Return work while focused
        let textField = try #require(Self.findViews(in: hosting, matching: { $0 is NSTextField }).first as? NSTextField)
        #expect(window.makeFirstResponder(textField))
        await TestWindowCapture.pumpRunLoop(seconds: 0.05)
        #expect(window.firstResponder != nil)

        try? FileManager.default.removeItem(at: rollDir.appendingPathComponent("jpeg"))
        let focusedBtn = try #require(Self.findButtonView(in: hosting, identifier: "export-cta-button"))
        let focusedRect = focusedBtn.convert(focusedBtn.bounds, to: nil)
        await Self.sendClick(windowPoint: NSPoint(x: focusedRect.midX, y: focusedRect.midY), in: window)
        let focusedDone = await TestWindowCapture.waitUntil(timeout: 15.0) {
            !app.roll.export.isExporting && FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("jpeg/frame_01.jpg").path)
        }
        #expect(focusedDone)

        // Cmd+Return while Order Name text field is focused
        #expect(window.makeFirstResponder(textField))
        await TestWindowCapture.pumpRunLoop(seconds: 0.05)
        try? FileManager.default.removeItem(at: rollDir.appendingPathComponent("jpeg"))
        #expect(Self.sendCmdReturn(in: window))
        let shortcutDone = await TestWindowCapture.waitUntil(timeout: 15.0) {
            !app.roll.export.isExporting && FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("jpeg/frame_01.jpg").path)
        }
        #expect(shortcutDone)

        // Expand Advanced Formats, scroll ScrollView to a verified non-zero offset, and click Export CTA
        try? FileManager.default.removeItem(at: rollDir.appendingPathComponent("jpeg"))
        app.roll.export.advancedFormatsExpanded = true
        await TestWindowCapture.pumpRunLoop(seconds: 0.15)
        let sv = try #require(Self.findViews(in: hosting, matching: { $0 is NSScrollView }).first as? NSScrollView)
        sv.contentView.scroll(to: NSPoint(x: 0, y: 40))
        sv.reflectScrolledClipView(sv.contentView)
        await TestWindowCapture.pumpRunLoop(seconds: 0.1)
        #expect(sv.contentView.bounds.origin.y > 0)

        let scrolledBtn = try #require(Self.findButtonView(in: hosting, identifier: "export-cta-button"))
        let scrolledRect = scrolledBtn.convert(scrolledBtn.bounds, to: nil)
        await Self.sendClick(windowPoint: NSPoint(x: scrolledRect.midX, y: scrolledRect.midY), in: window)
        let scrolledDone = await TestWindowCapture.waitUntil(timeout: 15.0) {
            !app.roll.export.isExporting && FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("jpeg/frame_01.jpg").path)
        }
        #expect(scrolledDone)
    }

    @Test("Overwrite confirmation prompt handles Cancel, Save as New, and Overwrite choices")
    func overwriteConfirmationChoices() async throws {
        let (root, paths, app, rollDir) = try Self.makeSyntheticRollFixture(
            prefix: "pakon-export-overwrite",
            orderName: "000004",
            frameCount: 1
        )
        defer { try? FileManager.default.removeItem(at: root) }

        app.settings.lastExportFormats = ["jpeg"]
        app.saveSettings()

        let jpegDir = rollDir.appendingPathComponent("jpeg")
        try FileManager.default.createDirectory(at: jpegDir, withIntermediateDirectories: true)
        let sentinelURL = jpegDir.appendingPathComponent("frame_01.jpg")
        let sentinelBytes = Data("sentinel-prior-export".utf8)
        try sentinelBytes.write(to: sentinelURL)

        @MainActor
        final class PromptHarness {
            var nextChoice: ExportOverwriteChoice = .cancel
            var promptCount = 0
        }
        let harness = PromptHarness()

        let (window, hosting) = await Self.hostView(
            ExportView(app: app, confirmOverwrite: { _ in
                harness.promptCount += 1
                return harness.nextChoice
            })
            .environment(\.brutalPalette, BrutalTheme.palette(for: .kodak)),
            size: CGSize(width: 1280, height: 820)
        )
        defer { window.orderOut(nil) }

        // 1. Cancel: preserves sentinel bytes and does not start export
        harness.nextChoice = .cancel
        let btn1 = try #require(Self.findButtonView(in: hosting, identifier: "export-cta-button"))
        let r1 = btn1.convert(btn1.bounds, to: nil)
        await Self.sendClick(windowPoint: NSPoint(x: r1.midX, y: r1.midY), in: window)
        await TestWindowCapture.pumpRunLoop(seconds: 0.2)
        #expect(harness.promptCount == 1)
        #expect(!app.roll.export.isExporting)
        #expect(try Data(contentsOf: sentinelURL) == sentinelBytes)

        // 2. Save as New: preserves original 000004 sentinel and writes to 000004-2
        harness.nextChoice = .saveAsNew
        let btn2 = try #require(Self.findButtonView(in: hosting, identifier: "export-cta-button"))
        let r2 = btn2.convert(btn2.bounds, to: nil)
        await Self.sendClick(windowPoint: NSPoint(x: r2.midX, y: r2.midY), in: window)
        let saveAsNewDir = paths.defaultWorkDir.appendingPathComponent("000004-2")
        let savedNew = await TestWindowCapture.waitUntil(timeout: 15.0) {
            !app.roll.export.isExporting && FileManager.default.fileExists(atPath: saveAsNewDir.appendingPathComponent("jpeg/frame_01.jpg").path)
        }
        #expect(harness.promptCount == 2)
        #expect(savedNew)
        #expect(try Data(contentsOf: sentinelURL) == sentinelBytes)

        // 3. Overwrite: replaces sentinel in place inside 000004
        harness.nextChoice = .overwrite
        let ctaRestored = await TestWindowCapture.waitUntil(timeout: 2.0) {
            hosting.layoutSubtreeIfNeeded()
            return Self.findButtonView(in: hosting, identifier: "export-cta-button") != nil
        }
        #expect(ctaRestored)
        let btn3 = try #require(Self.findButtonView(in: hosting, identifier: "export-cta-button"))
        let r3 = btn3.convert(btn3.bounds, to: nil)
        await Self.sendClick(windowPoint: NSPoint(x: r3.midX, y: r3.midY), in: window)
        let overwritten = await TestWindowCapture.waitUntil(timeout: 15.0) {
            !app.roll.export.isExporting && ((try? Data(contentsOf: sentinelURL)) != sentinelBytes)
        }
        #expect(harness.promptCount == 3)
        #expect(overwritten)
        #expect(app.roll.export.lastExportError == nil)
    }

    @Test("Disabled states genuinely block Export clicks and Cmd+Return (order name, ISO, skipped frames, zero formats)")
    func disabledStatesBlockExportClicks() async throws {
        let (root, _, app, rollDir) = try Self.makeSyntheticRollFixture(
            prefix: "pakon-export-disabled",
            orderName: "000005",
            frameCount: 1
        )
        defer { try? FileManager.default.removeItem(at: root) }

        app.settings.lastExportFormats = ["jpeg"]
        app.saveSettings()

        let (window, hosting) = await Self.hostView(
            ExportView(app: app)
                .environment(\.brutalPalette, BrutalTheme.palette(for: .kodak)),
            size: CGSize(width: 1280, height: 820)
        )
        defer { window.orderOut(nil) }

        func verifyDisabledClickAndShortcutBlocked(_ label: String) async throws {
            await TestWindowCapture.pumpRunLoop(seconds: 0.15)
            let btn = try #require(
                Self.findButtonView(in: hosting, identifier: "export-cta-button"),
                "Export CTA NSView missing in disabled state '\(label)'"
            )
            let rect = btn.convert(btn.bounds, to: nil)
            #expect(rect.width >= 90 && rect.height >= 24)
            await Self.sendClick(windowPoint: NSPoint(x: rect.midX, y: rect.midY), in: window)
            _ = Self.sendCmdReturn(in: window)
            await TestWindowCapture.pumpRunLoop(seconds: 0.2)
            #expect(!app.roll.export.isExporting, "Export should not start for '\(label)'")
            #expect(!FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("jpeg").path))
        }

        // 1. Invalid order name
        app.roll.export.exportOrderName = "../bad"
        try await verifyDisabledClickAndShortcutBlocked("invalid-order-name")

        // 2. Invalid ISO override
        app.roll.export.exportOrderName = "000005"
        app.roll.dxIsoOverride = "not-a-number"
        try await verifyDisabledClickAndShortcutBlocked("invalid-iso")

        // 3. All frames skipped
        app.roll.dxIsoOverride = ""
        app.roll.frameEdits[0].skip = true
        try await verifyDisabledClickAndShortcutBlocked("all-skipped")

        // 4. Uncheck the last remaining format via UI checkbox (index 0 = JPEG)
        app.roll.frameEdits[0].skip = false
        await TestWindowCapture.pumpRunLoop(seconds: 0.1)
        let checks = Self.findRightCardCheckboxRects(in: hosting)
        try #require(checks.count >= 4)
        let jpegRect = checks[0]
        await Self.sendClick(windowPoint: NSPoint(x: jpegRect.midX, y: jpegRect.midY), in: window)
        await TestWindowCapture.pumpRunLoop(seconds: 0.15)
        #expect(app.settings.lastExportFormats.isEmpty)
        try await verifyDisabledClickAndShortcutBlocked("no-formats-selected")
    }

    @Test("Clicking Cancel button while exporting stops an active export cleanly")
    func cancelExportButtonClickStopsActiveExport() async throws {
        let (root, _, app, rollDir) = try Self.makeSyntheticRollFixture(
            prefix: "pakon-export-cancel-click",
            orderName: "000006",
            frameCount: 24,
            frameWidth: 800,
            frameHeight: 1000
        )
        defer { try? FileManager.default.removeItem(at: root) }

        app.settings.lastExportFormats = ["jpeg", "tiff", "raw"]
        app.saveSettings()

        let (window, hosting) = await Self.hostView(
            ExportView(app: app)
                .environment(\.brutalPalette, BrutalTheme.palette(for: .kodak)),
            size: CGSize(width: 1280, height: 820)
        )
        defer { window.orderOut(nil) }

        let exportBtn = try #require(Self.findButtonView(in: hosting, identifier: "export-cta-button"))
        let exportRect = exportBtn.convert(exportBtn.bounds, to: nil)
        await Self.sendClick(windowPoint: NSPoint(x: exportRect.midX, y: exportRect.midY), in: window, holdSeconds: 0.01)

        let started = await TestWindowCapture.waitUntil(timeout: 5.0, pollSeconds: 0.005) {
            app.roll.export.isExporting
        }
        #expect(started)

        let cancelAppeared = await TestWindowCapture.waitUntil(timeout: 5.0, pollSeconds: 0.005) {
            Self.findButtonView(in: hosting, identifier: "export-cancel-button") != nil
        }
        #expect(cancelAppeared)

        let cancelBtn = try #require(Self.findButtonView(in: hosting, identifier: "export-cancel-button"))
        let cancelRect = cancelBtn.convert(cancelBtn.bounds, to: nil)
        #expect(cancelRect.width >= 40 && cancelRect.height >= 24)
        await Self.sendClick(windowPoint: NSPoint(x: cancelRect.midX, y: cancelRect.midY), in: window, holdSeconds: 0.01)

        let stopped = await TestWindowCapture.waitUntil(timeout: 15.0, pollSeconds: 0.01) {
            !app.roll.export.isExporting
        }
        #expect(stopped)
        #expect(app.roll.export.exportProgressStep == "Cancelled")
        #expect(app.roll.export.exportedFrames.isEmpty)
        #expect(app.roll.export.lastExportError == nil)
        #expect(!FileManager.default.fileExists(atPath: rollDir.appendingPathComponent("jpeg").path))
    }
}
