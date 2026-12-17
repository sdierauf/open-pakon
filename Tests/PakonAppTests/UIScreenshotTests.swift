import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import PakonCore
import PakonUI
import PakonImage
import PakonProto
import PakonScan

@Suite("UI Screenshot Tests (Mock Scanner & Dark Mode Host)")
@MainActor
struct UIScreenshotTests {
    private static func makeGradientCGImage(width: Int, height: Int, seed: Int) -> CGImage {
        let cs = CGColorSpaceCreateDeviceRGB()
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                let fx = Double(x) / Double(max(width - 1, 1))
                let fy = Double(y) / Double(max(height - 1, 1))
                let frameBand = ((x / max(width / 4, 1)) + seed) % 4
                let r: Double
                let g: Double
                let b: Double
                switch frameBand {
                case 0: (r, g, b) = (0.85 * fx + 0.12, 0.55 * fy + 0.25, 0.35)
                case 1: (r, g, b) = (0.30, 0.65 * fx + 0.20, 0.80 * (1.0 - fy) + 0.15)
                case 2: (r, g, b) = (0.75 * (1.0 - fy) + 0.20, 0.45 * fx + 0.30, 0.65)
                default: (r, g, b) = (0.50 + 0.4 * fx, 0.65 + 0.25 * fy, 0.45)
                }
                rgba[idx] = UInt8(min(max(r * 255.0, 0), 255))
                rgba[idx + 1] = UInt8(min(max(g * 255.0, 0), 255))
                rgba[idx + 2] = UInt8(min(max(b * 255.0, 0), 255))
                rgba[idx + 3] = 255
            }
        }
        let ctx = CGContext(
            data: &rgba,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return ctx.makeImage()!
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "UIScreenshotTests", code: 1)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "UIScreenshotTests", code: 2)
        }
    }

    private struct RenderMetrics {
        let width: Int
        let height: Int
        let darkInkRatio: Double
        let accentRatio: Double
        let topControlsInkRatio: Double
    }

    private static func renderWindowScreenshot(
        app: AppState,
        size: CGSize = CGSize(width: 1280, height: 820),
        hostAppearance: NSAppearance.Name = .darkAqua,
        outURL: URL
    ) throws -> RenderMetrics {
        let nsApp = NSApplication.shared
        nsApp.setActivationPolicy(.prohibited)

        let root = ContentRootView(app: app)
            .frame(width: size.width, height: size.height)
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(origin: .zero, size: size)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: hostAppearance)
        window.contentView = hosting
        window.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()

        // Pump the RunLoop briefly so SwiftUI layout & onAppear settle cleanly
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            throw NSError(domain: "UIScreenshotTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not create bitmapImageRep"])
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "UIScreenshotTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not encode PNG"])
        }
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pngData.write(to: outURL)

        let w = rep.pixelsWide
        let h = rep.pixelsHigh
        var darkInk = 0
        var accent = 0
        var topInk = 0
        var topTotal = 0
        let total = max(w * h, 1)
        let yTopMin = Int(Double(h) * 0.05)
        let yTopMax = Int(Double(h) * 0.30)

        if let ptr = rep.bitmapData, rep.bitsPerPixel >= 24 {
            let bpp = rep.bitsPerPixel / 8
            let bpr = rep.bytesPerRow
            for y in 0..<h {
                let row = ptr.advanced(by: y * bpr)
                let inTop = (y >= yTopMin && y < yTopMax)
                for x in 0..<w {
                    let px = row.advanced(by: x * bpp)
                    let r = Double(px[0]) / 255.0
                    let g = Double(px[1]) / 255.0
                    let b = Double(px[2]) / 255.0
                    let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    if lum < 0.30 {
                        darkInk += 1
                        if inTop { topInk += 1 }
                    }
                    if r > 0.80 && g > 0.55 && b < 0.40 && (r - b) > 0.45 {
                        accent += 1
                    }
                    if inTop { topTotal += 1 }
                }
            }
        }

        window.orderOut(nil)
        return RenderMetrics(
            width: w,
            height: h,
            darkInkRatio: Double(darkInk) / Double(total),
            accentRatio: Double(accent) / Double(total),
            topControlsInkRatio: Double(topInk) / Double(max(topTotal, 1))
        )
    }

    @Test("Renders all 7 spaces with mock scanner & roll under Dark Mode host without white-on-white regressions")
    func renderAllScreensWithMockScanner() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-ui-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let envOut = ProcessInfo.processInfo.environment["PAKON_UI_SNAPSHOT_DIR"]
        let snapshotDir = (envOut != nil && !envOut!.isEmpty)
            ? URL(fileURLWithPath: envOut!)
            : root.appendingPathComponent("snapshots")
        try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)

        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp_web"),
            resourceRoot: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        )
        paths.ensureDirectories()

        // Seed realistic workspace files & EEPROM archive
        let rawURL = paths.defaultWorkDir.appendingPathComponent("scan-c41-base8-20261217-180500.raw")
        try Data(repeating: 0x42, count: 16384).write(to: rawURL)

        let orderDir = paths.defaultWorkDir.appendingPathComponent("000001")
        try FileManager.default.createDirectory(at: orderDir.appendingPathComponent("jpeg"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: orderDir.appendingPathComponent("raw"), withIntermediateDirectories: true)
        let csURL = orderDir.appendingPathComponent("contact_sheet.jpg")
        try Self.writePNG(Self.makeGradientCGImage(width: 960, height: 320, seed: 2), to: csURL)

        let eepromArchive = paths.eepromDir.appendingPathComponent("F135plus-16421-20261217-180000")
        try FileManager.default.createDirectory(at: eepromArchive, withIntermediateDirectories: true)
        try Data(repeating: 0, count: 398).write(to: eepromArchive.appendingPathComponent(EEPROMReader.filename(for: "sectionA_primary")))
        try Data(repeating: 0x11, count: 2048).write(to: eepromArchive.appendingPathComponent("calibration-c41-base8.bin"))

        let app = AppState(paths: paths)
        try app.settingsStore.appendFirmwareLoad(
            FirmwareLoadRecord(scannerModel: "F-135+", serial: 16421, source: "PknLdr.hex+Pakon7.hex", kind: "hex", sha256: "a1b2c3d4e5f60718293a4b5c")
        )
        app.refreshWorkDirListings()

        let liveStrip = Self.makeGradientCGImage(width: 1120, height: 180, seed: 0)
        let previewStrip = Self.makeGradientCGImage(width: 1200, height: 220, seed: 1)
        let frameImgs: [Int: CGImage] = [
            0: Self.makeGradientCGImage(width: 480, height: 320, seed: 0),
            1: Self.makeGradientCGImage(width: 480, height: 320, seed: 1),
            2: Self.makeGradientCGImage(width: 480, height: 320, seed: 2),
            3: Self.makeGradientCGImage(width: 480, height: 320, seed: 3),
        ]

        let mockLogs = [
            "firmware: built 1104 transfers from HEX",
            "firmware: personality verified (F235_AA07)",
            "firmware: scanner re-enumerated warm (0F05:F135)",
            "[open                ] send 04 03 10 00 85  recv 07 02 10 00  OK",
            "[probe PICM_PLUS (0x44)] present",
            "model detected: F-135+ (Plus PICs at 0x40/0x44)",
            "Archived EEPROM to F135plus-16421-20261217-180000",
        ]

        let mockMeta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: true,
            rows: 12000,
            cols: 2000,
            previewScale: 4,
            previewRows: 220,
            previewCols: 1200,
            dmin: [1.0, 1.0, 1.0],
            boxes: [
                [400, 0, 3000, 2000],
                [3300, 0, 5900, 2000],
                [6200, 0, 8800, 2000],
                [9100, 0, 11700, 2000],
            ],
            oem: true,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        let boxes = mockMeta.boxes.map { FrameBox(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) }
        let edits = [
            FrameEdit(adjust: Adjust(red: 25, green: 0, blue: -25, brightness: 50, contrast: 25, sharpness: 67, saturation: 1, tone: .none)),
            FrameEdit(),
            FrameEdit(orient: Orient(rotate: 90)),
            FrameEdit(skip: true),
        ]
        let exported = (1...3).map { i in
            FrameFiles(
                index: i,
                jpegURL: orderDir.appendingPathComponent(String(format: "jpeg/frame_%02d.jpg", i)),
                rawURL: orderDir.appendingPathComponent(String(format: "raw/frame_%02d.dng", i))
            )
        }

        app.roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: mockMeta,
            previewStripImage: previewStrip,
            boxes: boxes,
            frameEdits: edits,
            adjustImages: frameImgs,
            exportedFrames: exported,
            exportedOrderDir: orderDir,
            contactSheetURL: csURL
        )

        // 1. Home (Warm mock scanner)
        app.scanner.applyMockState(
            presence: .warm(bus: "0x01100000", address: 2, model: .f135Plus, serial: 16421, foreignFirmware: false),
            statusText: "Ready",
            logs: mockLogs,
            liveImage: liveStrip,
            eepromArchives: [eepromArchive]
        )
        app.space = .home
        let mHome = try Self.renderWindowScreenshot(app: app, outURL: snapshotDir.appendingPathComponent("01_home.png"))
        #expect(mHome.width >= 1280 && mHome.height >= 820)
        #expect(mHome.darkInkRatio > 0.02)
        #expect(mHome.accentRatio > 0.002)

        // 2. Scan (Cold bootloader)
        app.scanner.applyMockState(
            presence: .cold(bus: "0x01100000", address: 1),
            statusText: "Bootloader detected — load firmware",
            logs: ["usb enumerate: 1 device(s) [0f05:f100@0x01100000:1]"],
            liveImage: nil,
            eepromArchives: [eepromArchive]
        )
        app.space = .scan
        let mScanCold = try Self.renderWindowScreenshot(app: app, outURL: snapshotDir.appendingPathComponent("02_scan_cold.png"))
        #expect(mScanCold.darkInkRatio > 0.02)
        #expect(mScanCold.topControlsInkRatio > 0.015)

        // 3. Scan (Warm + Live Strip — direct regression test for white-on-white controls)
        app.scanner.applyMockState(
            presence: .warm(bus: "0x01100000", address: 2, model: .f135Plus, serial: 16421, foreignFirmware: false),
            statusText: "Ready",
            logs: mockLogs,
            liveImage: liveStrip,
            eepromArchives: [eepromArchive]
        )
        app.space = .scan
        let mScanWarm = try Self.renderWindowScreenshot(app: app, outURL: snapshotDir.appendingPathComponent("03_scan_warm_live.png"))
        #expect(mScanWarm.darkInkRatio > 0.025)
        #expect(mScanWarm.topControlsInkRatio > 0.02)
        #expect(mScanWarm.accentRatio > 0.008)

        // 4. Process
        app.space = .process
        let mProcess = try Self.renderWindowScreenshot(app: app, outURL: snapshotDir.appendingPathComponent("04_process.png"))
        #expect(mProcess.darkInkRatio > 0.02)
        #expect(mProcess.accentRatio > 0.008)

        // 5. Frames (test realistic 36-frame Base-8 strip proportions: 95569 x 1500)
        let wideStrip = Self.makeGradientCGImage(width: 11946, height: 187, seed: 1)
        let boxes36 = (0..<36).map { i -> [Int] in
            let r0 = 6654 + i * 2450
            return [r0, 0, r0 + 2250, 1500]
        }
        let wideMeta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: true,
            rows: 95569,
            cols: 1500,
            previewScale: 8,
            previewRows: 187,
            previewCols: 11946,
            dmin: [1.0, 1.0, 1.0],
            boxes: boxes36,
            oem: true,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        app.roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: wideMeta,
            previewStripImage: wideStrip,
            boxes: boxes36.map { FrameBox(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) },
            frameEdits: (0..<36).map { _ in FrameEdit() },
            adjustImages: frameImgs,
            exportedFrames: exported,
            exportedOrderDir: orderDir,
            contactSheetURL: csURL
        )
        app.space = .frames
        let mFrames = try Self.renderWindowScreenshot(app: app, outURL: snapshotDir.appendingPathComponent("05_frames.png"))
        #expect(mFrames.darkInkRatio > 0.01)
        #expect(mFrames.accentRatio > 0.002)

        // Restore 4-frame roll for Adjust & Export screenshots
        app.roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: mockMeta,
            previewStripImage: previewStrip,
            boxes: boxes,
            frameEdits: edits,
            adjustImages: frameImgs,
            exportedFrames: exported,
            exportedOrderDir: orderDir,
            contactSheetURL: csURL
        )

        // 6. Adjust
        app.space = .adjust
        let mAdjust = try Self.renderWindowScreenshot(app: app, outURL: snapshotDir.appendingPathComponent("06_adjust_roll.png"))
        #expect(mAdjust.darkInkRatio > 0.02)
        #expect(mAdjust.accentRatio > 0.005)

        // 7. Export
        app.space = .export
        let mExport = try Self.renderWindowScreenshot(app: app, outURL: snapshotDir.appendingPathComponent("07_export.png"))
        #expect(mExport.darkInkRatio > 0.02)
        #expect(mExport.accentRatio > 0.002)

        // 8. Settings
        app.space = .settings
        let mSettings = try Self.renderWindowScreenshot(app: app, outURL: snapshotDir.appendingPathComponent("08_settings.png"))
        #expect(mSettings.darkInkRatio > 0.02)
        #expect(mSettings.accentRatio > 0.002)
    }
}
