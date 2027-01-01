import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
import PakonTestFixtures
@testable import PakonCore
import PakonUI
import PakonUITheme
import PakonImage
import PakonProto
import PakonScan
import PakonSidecar

@Suite("UI Screenshot Tests (Mock Scanner & Dark Mode Host)", .serialized)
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

    private static func writeImage(_ image: CGImage, type: UTType, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
            throw NSError(domain: "UIScreenshotTests", code: 1)
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "UIScreenshotTests", code: 2)
        }
    }

    private static func renderWindowScreenshot(
        app: AppState,
        size: CGSize = CGSize(width: 1280, height: 820),
        hostAppearance: NSAppearance.Name = .darkAqua,
        outURL: URL? = nil
    ) async throws -> TestRenderMetrics {
        try await TestWindowCapture.renderWindowScreenshot(
            app: app,
            size: size,
            hostAppearance: hostAppearance,
            outURL: outURL
        )
    }

    @Test("Renders all 6 spaces with mock scanner & roll under Dark Mode host without white-on-white regressions")
    func renderAllScreensWithMockScanner() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-ui-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let envOut = ProcessInfo.processInfo.environment["PAKON_UI_SNAPSHOT_DIR"]
        let writeUISnapshots = envOut != nil && !envOut!.isEmpty
        let snapshotDir = writeUISnapshots ? URL(fileURLWithPath: envOut!) : root.appendingPathComponent("snapshots")
        if writeUISnapshots {
            try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        }

        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp_web"),
            resourceRoot: TestFixtures.repoRoot
        )
        paths.ensureDirectories()

        // Seed realistic workspace files, sidecars, planar roll, export orders & non-order folder
        let rawURL = paths.defaultWorkDir.appendingPathComponent("portra400-tokyo-20261217.raw")
        try Data(repeating: 0x42, count: 16384).write(to: rawURL)
        try Sidecar.set(rawURL, section: .flat, value: ["film": "c41", "cols": 2000])
        try Sidecar.set(rawURL, section: .crops, value: [
            "rows": 12000,
            "cols": 2000,
            "boxes": [[400, 0, 3000, 2000], [3300, 0, 5900, 2000], [6200, 0, 8800, 2000], [9100, 0, 11700, 2000]]
        ])
        try Sidecar.set(rawURL, section: .edits, value: [
            "colorEngine": "psi3",
            "colourLock": false,
            "anchorBlackPoint": false,
            "dxFilmOverride": "Portra 400",
            "frames": []
        ])

        let bwRawURL = paths.defaultWorkDir.appendingPathComponent("trix400-street-20261216.raw")
        try Data(repeating: 0x33, count: 8192).write(to: bwRawURL)
        try Sidecar.set(bwRawURL, section: .film, value: "bw")
        try Sidecar.set(bwRawURL, section: .edits, value: [
            "colorEngine": "psi3",
            "colourLock": false,
            "anchorBlackPoint": false,
            "dxFilmOverride": "Tri-X 400",
            "frames": []
        ])
        let dummyBoxes36 = (0..<36).map { i in [600 + i * 2400, 0, 2800 + i * 2400, 2000] }
        try Sidecar.set(bwRawURL, section: .crops, value: [
            "rows": 90000,
            "cols": 2000,
            "boxes": dummyBoxes36
        ])

        let planarDir = paths.defaultWorkDir.appendingPathComponent("ilford-hp5-planar")
        try FileManager.default.createDirectory(at: planarDir, withIntermediateDirectories: true)
        for i in 1...4 {
            try Data(repeating: 0x24, count: 512).write(to: planarDir.appendingPathComponent("frame_\(i).raw"))
        }

        // Unrelated non-order folder should be filtered out by AppState.isExportOrderDirectory
        let nonOrderDir = paths.defaultWorkDir.appendingPathComponent("scratch_notes")
        try FileManager.default.createDirectory(at: nonOrderDir, withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: nonOrderDir.appendingPathComponent("notes.txt"))

        let orderDir = paths.defaultWorkDir.appendingPathComponent("tokyo-portra-01")
        try FileManager.default.createDirectory(at: orderDir.appendingPathComponent("jpeg"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: orderDir.appendingPathComponent("raw"), withIntermediateDirectories: true)
        let csURL = orderDir.appendingPathComponent("contact_sheet.jpg")
        try Self.writeImage(Self.makeGradientCGImage(width: 960, height: 320, seed: 2), type: .jpeg, to: csURL)
        for i in 1...4 {
            try Data(repeating: 0xFF, count: 256).write(to: orderDir.appendingPathComponent(String(format: "jpeg/frame_%02d.jpg", i)))
            try Data(repeating: 0xAA, count: 256).write(to: orderDir.appendingPathComponent(String(format: "raw/frame_%02d.dng", i)))
        }

        let orderDir2 = paths.defaultWorkDir.appendingPathComponent("000002")
        try FileManager.default.createDirectory(at: orderDir2.appendingPathComponent("jpeg"), withIntermediateDirectories: true)
        try Self.writeImage(Self.makeGradientCGImage(width: 960, height: 320, seed: 3), type: .jpeg, to: orderDir2.appendingPathComponent("contact_sheet.jpg"))
        for i in 1...6 {
            try Data(repeating: 0xEE, count: 128).write(to: orderDir2.appendingPathComponent(String(format: "jpeg/frame_%02d.jpg", i)))
        }

        let eepromArchive = paths.eepromDir.appendingPathComponent("F135plus-16421-20261217-180000")
        try FileManager.default.createDirectory(at: eepromArchive, withIntermediateDirectories: true)
        try Data(repeating: 0, count: 398).write(to: eepromArchive.appendingPathComponent(EEPROMReader.filename(for: "sectionA_primary")))
        try Data(repeating: 0x11, count: 2048).write(to: eepromArchive.appendingPathComponent("calibration-c41-base16.bin"))

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.settings.exportDir = paths.defaultWorkDir.path
        app.settings.audioCuesEnabled = true
        app.saveSettings()
        try app.settingsStore.appendFirmwareLoad(
            FirmwareLoadRecord(scannerModel: "F-135+", serial: 16421, source: "PknLdr.hex+Pakon7.hex", kind: "hex", sha256: "a1b2c3d4e5f60718293a4b5c")
        )
        app.refreshWorkDirListings()

        let liveStrip = Self.makeGradientCGImage(width: 1400, height: 280, seed: 0)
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
            FrameEdit(adjust: Adjust(red: 40, green: -20, blue: 15, brightness: 30, contrast: 25, sharpness: 67, saturation: 2, tone: .none)),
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
        app.roll.dxFilmOverride = "Kodak Portra 400"
        app.roll.dxIsoOverride = "400"
        app.roll.export.exportOrderName = "tokyo-portra-01"

        // 1. Home (Resume Active Roll banner + Recent Scans + Recent Export Orders)
        app.scanner.applyMockState(
            presence: .warm(bus: "0x01100000", address: 2, model: .f135Plus, serial: 16421, foreignFirmware: false),
            statusText: "Ready",
            logs: mockLogs,
            liveImage: liveStrip,
            eepromArchives: [eepromArchive],
            calibrationStatus: .cached(ageMinutes: 12, refreshDue: false)
        )
        app.space = .home
        let mHome = try await Self.renderWindowScreenshot(app: app, outURL: writeUISnapshots ? snapshotDir.appendingPathComponent("01_home.png") : nil)
        #expect(mHome.width >= 1280 && mHome.height >= 820)
        #expect(mHome.meanLuminance > 0.60)
        #expect(mHome.luminanceStdDev > 0.05)

        // 2. Scan (Cold bootloader)
        app.scanner.applyMockState(
            presence: .cold(bus: "0x01100000", address: 1),
            statusText: "Bootloader detected — load firmware",
            logs: ["usb enumerate: 1 device(s) [0f05:f100@0x01100000:1]"],
            liveImage: nil,
            eepromArchives: [eepromArchive],
            calibrationStatus: .unavailable
        )
        app.space = .scan
        let mScanCold = try await Self.renderWindowScreenshot(app: app, outURL: writeUISnapshots ? snapshotDir.appendingPathComponent("02_scan_cold.png") : nil)
        #expect(mScanCold.meanLuminance > 0.60)
        #expect(mScanCold.luminanceStdDev > 0.05)

        // 3. Scan (Live scanning telemetry, DX badge, cal badge, taller live strip, collapsed Hardware Log)
        app.scanner.applyMockState(
            presence: .warm(bus: "0x01100000", address: 2, model: .f135Plus, serial: 16421, foreignFirmware: false),
            operation: .scanning,
            statusText: "Scanning film...",
            logs: mockLogs,
            liveImage: liveStrip,
            eepromArchives: [eepromArchive],
            scanPhase: .scanning,
            calibrationStatus: .cached(ageMinutes: 12, refreshDue: false),
            liveDxLabel: "DX: Portra 400",
            scanBytesWritten: 48_549_888,
            scanRowsApprox: 14_200,
            scanStripCount: 2
        )
        app.space = .scan
        let mScanLive = try await Self.renderWindowScreenshot(app: app, outURL: writeUISnapshots ? snapshotDir.appendingPathComponent("03_scan_live.png") : nil)
        #expect(mScanLive.meanLuminance > 0.60)
        #expect(mScanLive.luminanceStdDev > 0.05)

        // 4. Reset scanner operation to idle so subsequent screenshots don't show a stale busy dot on Scan tab.
        app.scanner.applyMockState(
            presence: .warm(bus: "0x01100000", address: 2, model: .f135Plus, serial: 16421, foreignFirmware: false),
            operation: .idle,
            statusText: "Ready",
            logs: mockLogs,
            liveImage: liveStrip,
            eepromArchives: [eepromArchive],
            scanPhase: .idle,
            calibrationStatus: .cached(ageMinutes: 12, refreshDue: false)
        )

        // 4. Frames (36-frame Base-16 strip with boxes starting past leader so #1 is visible)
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
        let mFrames = try await Self.renderWindowScreenshot(app: app, outURL: writeUISnapshots ? snapshotDir.appendingPathComponent("04_frames.png") : nil)
        #expect(mFrames.meanLuminance > 0.25)
        #expect(mFrames.luminanceStdDev > 0.05)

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
        app.roll.dxFilmOverride = "Kodak Portra 400"
        app.roll.dxIsoOverride = "400"
        app.roll.export.exportOrderName = "tokyo-portra-01"
        app.roll.adjustViewMode = .roll

        // 5. Adjust (bipolar sliders, histogram, separated Roll Settings)
        app.space = .adjust
        let mAdjust = try await Self.renderWindowScreenshot(app: app, outURL: writeUISnapshots ? snapshotDir.appendingPathComponent("05_adjust.png") : nil)
        #expect(mAdjust.meanLuminance > 0.25)
        #expect(mAdjust.luminanceStdDev > 0.05)

        // 6. Adjust Panoramic (2.7:1 aspect-aware gridLayout)
        let panoBoxes = (0..<8).map { i -> FrameBox in
            let r0 = 400 + i * 5800
            return FrameBox(r0: r0, c0: 0, r1: r0 + 5400, c1: 2000)
        }
        let panoMeta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon_pano.npy"),
            ir: true,
            rows: 48000,
            cols: 2000,
            previewScale: 4,
            previewRows: 220,
            previewCols: 1200,
            dmin: [1.0, 1.0, 1.0],
            boxes: panoBoxes.map(\.asArray),
            oem: true,
            preview: paths.tempDir.appendingPathComponent("preview_pano.jpg")
        )
        let panoImgs: [Int: CGImage] = Dictionary(uniqueKeysWithValues: (0..<8).map { i in
            (i, Self.makeGradientCGImage(width: 540, height: 200, seed: i))
        })
        app.roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: panoMeta,
            previewStripImage: previewStrip,
            boxes: panoBoxes,
            frameEdits: (0..<8).map { _ in FrameEdit() },
            adjustImages: panoImgs,
            exportedFrames: exported,
            exportedOrderDir: orderDir,
            contactSheetURL: csURL
        )
        app.roll.format = .pano
        app.roll.adjustViewMode = .roll
        let mAdjustPano = try await Self.renderWindowScreenshot(app: app, outURL: writeUISnapshots ? snapshotDir.appendingPathComponent("06_adjust_pano.png") : nil)
        #expect(mAdjustPano.meanLuminance > 0.25)
        #expect(mAdjustPano.luminanceStdDev > 0.05)

        // Restore 4-frame roll for Export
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
        app.roll.format = .full
        app.roll.dxFilmOverride = "Kodak Portra 400"
        app.roll.dxIsoOverride = "400"
        app.roll.export.exportOrderName = "tokyo-portra-01"

        // 7. Export (2-column top layout with Contact Sheet visible above the fold)
        app.space = .export
        let mExport = try await Self.renderWindowScreenshot(app: app, outURL: writeUISnapshots ? snapshotDir.appendingPathComponent("07_export.png") : nil)
        #expect(mExport.meanLuminance > 0.60)
        #expect(mExport.luminanceStdDev > 0.05)

        // 8. Settings (Export Directory + Audio Cues toggle)
        let customExportDir = root.appendingPathComponent("custom-exports")
        try FileManager.default.createDirectory(at: customExportDir, withIntermediateDirectories: true)
        app.settings.exportDir = customExportDir.path
        app.settings.audioCuesEnabled = true
        app.saveSettings()
        app.space = .settings
        let mSettings = try await Self.renderWindowScreenshot(app: app, outURL: writeUISnapshots ? snapshotDir.appendingPathComponent("08_settings.png") : nil)
        #expect(mSettings.meanLuminance > 0.60)
        #expect(mSettings.luminanceStdDev > 0.05)
    }

    @Test("Renders Settings and Adjust across all 6 AppThemes cleanly")
    func renderAllSixThemes() async throws {

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-theme-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let envOut = ProcessInfo.processInfo.environment["PAKON_THEME_SNAPSHOT_DIR"]
        let writeThemeSnapshots = envOut != nil && !envOut!.isEmpty
        let snapshotDir = writeThemeSnapshots ? URL(fileURLWithPath: envOut!) : root.appendingPathComponent("theme-snapshots")
        if writeThemeSnapshots {
            try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        }

        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp_web"),
            resourceRoot: TestFixtures.repoRoot
        )
        paths.ensureDirectories()

        let rawURL = paths.defaultWorkDir.appendingPathComponent("portra400-theme-check.raw")
        try Data(repeating: 0x42, count: 4096).write(to: rawURL)
        try Sidecar.set(rawURL, section: .flat, value: ["film": "c41", "cols": 2000])

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.settings.exportDir = paths.defaultWorkDir.path
        app.settings.audioCuesEnabled = true
        app.saveSettings()

        let liveStrip = Self.makeGradientCGImage(width: 1200, height: 240, seed: 0)
        let previewStrip = Self.makeGradientCGImage(width: 1200, height: 220, seed: 1)
        let frameImgs: [Int: CGImage] = [
            0: Self.makeGradientCGImage(width: 480, height: 320, seed: 0),
            1: Self.makeGradientCGImage(width: 480, height: 320, seed: 1),
            2: Self.makeGradientCGImage(width: 480, height: 320, seed: 2),
            3: Self.makeGradientCGImage(width: 480, height: 320, seed: 3),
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
            FrameEdit(adjust: Adjust(red: 40, green: -20, blue: 15, brightness: 30, contrast: 25, sharpness: 67, saturation: 2, tone: .none)),
            FrameEdit(),
            FrameEdit(orient: Orient(rotate: 90)),
            FrameEdit(skip: true),
        ]

        app.scanner.applyMockState(
            presence: .warm(bus: "0x01100000", address: 2, model: .f135Plus, serial: 16421, foreignFirmware: false),
            statusText: "Ready",
            logs: ["theme audit"],
            liveImage: liveStrip,
            eepromArchives: [],
            calibrationStatus: .cached(ageMinutes: 12, refreshDue: false)
        )
        app.roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: mockMeta,
            previewStripImage: previewStrip,
            boxes: boxes,
            frameEdits: edits,
            adjustImages: frameImgs,
            exportedFrames: [],
            exportedOrderDir: nil,
            contactSheetURL: nil
        )
        app.roll.adjustViewMode = .roll

        for theme in AppTheme.allCases {
            app.setTheme(theme)
            let hostAppearance: NSAppearance.Name = theme.isDark ? .darkAqua : .aqua

            app.space = .settings
            let mSettings = try await Self.renderWindowScreenshot(
                app: app,
                hostAppearance: hostAppearance,
                outURL: writeThemeSnapshots ? snapshotDir.appendingPathComponent("theme_\(theme.rawValue)_settings.png") : nil
            )
            #expect(mSettings.width > 0 && mSettings.height > 0)
            if theme.isDark {
                #expect(mSettings.meanLuminance < 0.35)
            } else {
                #expect(mSettings.meanLuminance > 0.60)
            }
            #expect(mSettings.luminanceStdDev > 0.05)

            app.space = .adjust
            let mAdjust = try await Self.renderWindowScreenshot(
                app: app,
                hostAppearance: hostAppearance,
                outURL: writeThemeSnapshots ? snapshotDir.appendingPathComponent("theme_\(theme.rawValue)_adjust.png") : nil
            )
            #expect(mAdjust.width > 0 && mAdjust.height > 0)
            if theme.isDark {
                #expect(mAdjust.meanLuminance < 0.40)
            } else {
                #expect(mAdjust.meanLuminance > 0.25)
            }
            #expect(mAdjust.luminanceStdDev > 0.05)
        }
    }

    @Test("Minimum window size (1080x720) renders Adjust 1-Up + Lab Director, Frames error banner, and Export cleanly")
    func minimumWindowSizeRenders() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-minwin-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let envOut = ProcessInfo.processInfo.environment["PAKON_UI_SNAPSHOT_DIR"]
        let writeSnapshots = envOut != nil && !envOut!.isEmpty
        let snapshotDir = writeSnapshots ? URL(fileURLWithPath: envOut!) : root
        if writeSnapshots {
            try FileManager.default.createDirectory(at: snapshotDir, withIntermediateDirectories: true)
        }

        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("support"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp_web"),
            resourceRoot: TestFixtures.repoRoot
        )
        paths.ensureDirectories()

        let app = AppState(paths: paths, configureSharedLogger: false)
        app.setWorkDir(paths.defaultWorkDir)
        let minSize = CGSize(width: 1080, height: 720)
        let rawURL = paths.defaultWorkDir.appendingPathComponent("portra400-tokyo-long-roll-name-20261221.raw")
        let previewStrip = Self.makeGradientCGImage(width: 1200, height: 220, seed: 0)
        let frameImgs: [Int: CGImage] = [
            0: Self.makeGradientCGImage(width: 480, height: 320, seed: 0),
            1: Self.makeGradientCGImage(width: 480, height: 320, seed: 1),
            2: Self.makeGradientCGImage(width: 480, height: 320, seed: 2),
            3: Self.makeGradientCGImage(width: 480, height: 320, seed: 3),
        ]
        let mockBoxes: [FrameBox] = [
            FrameBox(r0: 400, c0: 0, r1: 2600, c1: 2000),
            FrameBox(r0: 2800, c0: 0, r1: 5000, c1: 2000),
            FrameBox(r0: 5200, c0: 0, r1: 7400, c1: 2000),
            FrameBox(r0: 7600, c0: 0, r1: 9800, c1: 2000),
        ]
        let mockMeta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: true,
            rows: 10200,
            cols: 2000,
            previewScale: 4,
            previewRows: 220,
            previewCols: 1200,
            dmin: [1.0, 1.0, 1.0],
            boxes: mockBoxes.map { [$0.r0, $0.c0, $0.r1, $0.c1] },
            oem: true,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        app.roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: mockMeta,
            previewStripImage: previewStrip,
            boxes: mockBoxes,
            frameEdits: Array(repeating: FrameEdit(), count: mockBoxes.count),
            adjustImages: frameImgs,
            exportedFrames: [],
            exportedOrderDir: nil,
            contactSheetURL: nil
        )
        app.setTheme(.kodak)
        app.roll.adjustViewMode = .one
        app.roll.autoGrade.labDirectorBarVisible = true
        app.space = .adjust
        let mAdj = try await Self.renderWindowScreenshot(
            app: app,
            size: minSize,
            hostAppearance: .aqua,
            outURL: writeSnapshots ? snapshotDir.appendingPathComponent("09_minwin_adjust_1up_lab.png") : nil
        )
        #expect(mAdj.width > 0 && mAdj.height > 0 && mAdj.luminanceStdDev > 0.05)

        app.roll.autoGrade.labDirectorBarVisible = false
        app.space = .export
        let mExp = try await Self.renderWindowScreenshot(
            app: app,
            size: minSize,
            hostAppearance: .aqua,
            outURL: writeSnapshots ? snapshotDir.appendingPathComponent("10_minwin_export.png") : nil
        )
        #expect(mExp.width > 0 && mExp.height > 0 && mExp.luminanceStdDev > 0.05)

        app.setTheme(.noritsu)
        app.roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: mockMeta,
            previewStripImage: previewStrip,
            boxes: mockBoxes,
            frameEdits: Array(repeating: FrameEdit(), count: mockBoxes.count),
            adjustImages: frameImgs,
            exportedFrames: [],
            exportedOrderDir: nil,
            contactSheetURL: nil,
            lastError: "Sample prescan error: unable to decode frame crop metadata"
        )
        app.space = .frames
        let mFrm = try await Self.renderWindowScreenshot(
            app: app,
            size: minSize,
            hostAppearance: .darkAqua,
            outURL: writeSnapshots ? snapshotDir.appendingPathComponent("11_minwin_frames_dark.png") : nil
        )
        app.roll.clearLastError()
        #expect(mFrm.width > 0 && mFrm.height > 0 && mFrm.luminanceStdDev > 0.05)
    }

    @Test("StripTileLayout slices wide strips below GPU texture limits and trims leader cleanly")
    func stripTileLayoutSlicesAndTrimsAccurately() {
        // Single-tile strip passes through unsplit and bypasses LazyHStack.
        let narrow = Self.makeGradientCGImage(width: 1200, height: 120, seed: 2)
        let narrowTiles = StripTileLayout.slice(image: narrow, maxTileWidth: 2048)
        #expect(narrowTiles.count == 1)
        #expect(narrowTiles[0].srcX0 == 0 && narrowTiles[0].srcWidth == 1200)
        let narrowPartition = StripTileLayout.partitionForLazyStrip(visibleTiles: narrowTiles, tileWidth: 2048)
        #expect(narrowPartition.leadingPartialTile?.srcWidth == 1200)
        #expect(narrowPartition.lazyTiles.isEmpty)

        let wide = Self.makeGradientCGImage(width: 20_000, height: 120, seed: 3)
        let tiles = StripTileLayout.slice(image: wide, maxTileWidth: 2048)
        #expect(tiles.count == 10)
        var cursor = 0
        for tile in tiles {
            #expect(tile.srcX0 == cursor)
            #expect(tile.srcWidth > 0 && tile.srcWidth <= 2048)
            #expect(tile.image.width == tile.srcWidth)
            #expect(tile.image.height == 120)
            cursor += tile.srcWidth
        }
        #expect(cursor == 20_000)

        // Zero and negative trim keep all tiles verbatim.
        #expect(StripTileLayout.visibleTiles(from: tiles, trimSrcX: 0) == tiles)
        #expect(StripTileLayout.visibleTiles(from: tiles, trimSrcX: -50) == tiles)

        // Exact tile-boundary trim produces zero partial leading tile.
        let boundaryTrimmed = StripTileLayout.visibleTiles(from: tiles, trimSrcX: 4096)
        #expect(boundaryTrimmed.count == 8)
        #expect(boundaryTrimmed.first?.srcX0 == 4096)
        let boundaryPartition = StripTileLayout.partitionForLazyStrip(visibleTiles: boundaryTrimmed, tileWidth: 2048)
        #expect(boundaryPartition.leadingPartialTile == nil)
        #expect(boundaryPartition.lazyTiles.count == 8)

        // Mid-tile trim splits out the partial leading tile so LazyHStack sees uniform stride.
        let trimmed = StripTileLayout.visibleTiles(from: tiles, trimSrcX: 3000)
        #expect(trimmed.count == 9)
        #expect(trimmed.first?.srcX0 == 3000)
        #expect(trimmed.first?.srcWidth == 4096 - 3000)
        #expect(trimmed.first?.image.width == 4096 - 3000)
        var trimCursor = 3000
        for tile in trimmed {
            #expect(tile.srcX0 == trimCursor)
            #expect(tile.image.width == tile.srcWidth)
            trimCursor += tile.srcWidth
        }
        #expect(trimCursor == 20_000)

        let partition = StripTileLayout.partitionForLazyStrip(visibleTiles: trimmed, tileWidth: 2048)
        #expect(partition.leadingPartialTile?.srcX0 == 3000)
        #expect(partition.leadingPartialTile?.srcWidth == 1096)
        #expect(partition.lazyTiles.count == 8)
        #expect(partition.lazyTiles.first?.srcX0 == 4096)
        for tile in partition.lazyTiles.dropLast() {
            #expect(tile.srcWidth == 2048)
        }

        // At or past end returns empty cleanly.
        #expect(StripTileLayout.visibleTiles(from: tiles, trimSrcX: 20_000).isEmpty)
        #expect(StripTileLayout.visibleTiles(from: tiles, trimSrcX: 25_000).isEmpty)
    }

    @Test("FramesView renders tiled strip wider than 16384 px cleanly")
    func renderHighResTiledFramesStrip() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("pakon-tiled-strip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppPaths(
            appSupportDir: root.appendingPathComponent("appSupport"),
            logFileURL: root.appendingPathComponent("logs/pakon.log"),
            defaultWorkDir: root.appendingPathComponent("work"),
            tempDir: root.appendingPathComponent("tmp"),
            resourceRoot: root
        )
        let app = AppState(paths: paths, configureSharedLogger: false)
        let rawURL = root.appendingPathComponent("work/highres_roll.raw")
        let highResStrip = Self.makeGradientCGImage(width: 24_000, height: 600, seed: 5)
        let boxes = (0..<12).map { i -> [Int] in
            let r0 = 4000 + i * 3200
            return [r0, 0, r0 + 3000, 2000]
        }
        let meta = RollMeta(
            ribbon: paths.tempDir.appendingPathComponent("ribbon.npy"),
            ir: true,
            rows: 48_000,
            cols: 2000,
            previewScale: 2,
            previewRows: 24_000,
            previewCols: 600,
            dmin: [1.0, 1.0, 1.0],
            boxes: boxes,
            oem: true,
            preview: paths.tempDir.appendingPathComponent("preview.jpg")
        )
        let frameBoxes = boxes.map { FrameBox(r0: $0[0], c0: $0[1], r1: $0[2], c1: $0[3]) }
        app.roll.applyMockState(
            openedURL: rawURL,
            inferredFilm: .c41,
            meta: meta,
            previewStripImage: highResStrip,
            boxes: frameBoxes,
            frameEdits: Array(repeating: FrameEdit(), count: boxes.count),
            adjustImages: [:],
            exportedFrames: [],
            exportedOrderDir: nil,
            contactSheetURL: nil
        )
        app.space = .frames
        let metricsStart = try await Self.renderWindowScreenshot(app: app, outURL: nil)
        #expect(metricsStart.width > 0 && metricsStart.height > 0)
        #expect(metricsStart.meanLuminance > 0.25)
        #expect(metricsStart.luminanceStdDev > 0.05)

        // Jump to the last frame to exercise uniform-stride LazyHStack scroll targeting.
        app.roll.selectedBoxID = frameBoxes.last?.id
        let metricsEnd = try await Self.renderWindowScreenshot(app: app, outURL: nil)
        #expect(metricsEnd.width > 0 && metricsEnd.height > 0)
        #expect(metricsEnd.meanLuminance > 0.25)
        #expect(metricsEnd.luminanceStdDev > 0.05)
    }

    @Test("All 6 AppThemes expose palettes matching isDark")
    func paletteMatchesIsDark() {
        for theme in AppTheme.allCases {
            #expect(BrutalTheme.palette(for: theme).isDark == theme.isDark)
        }
    }
}
