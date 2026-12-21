import Foundation
import AppKit
import SwiftUI
import CoreGraphics
import PakonCore
import PakonUI

public struct TestRenderMetrics {
    public let width: Int
    public let height: Int
    public let darkInkRatio: Double
    public let accentRatio: Double
    public let topControlsInkRatio: Double
    public let meanLuminance: Double
    public let luminanceStdDev: Double
}

@MainActor
public enum TestWindowCapture {
    public static func pumpRunLoop(seconds: TimeInterval = 0.08) async {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    public static func waitUntil(
        timeout: TimeInterval = 30.0,
        pollSeconds: TimeInterval = 0.02,
        description: String = "condition",
        condition: () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        let ns = UInt64(max(0.005, pollSeconds) * 1_000_000_000)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: ns)
        }
        return condition()
    }

    public static func renderWindowScreenshot(
        app: AppState,
        size: CGSize = CGSize(width: 1280, height: 820),
        hostAppearance: NSAppearance.Name = .darkAqua,
        settleSeconds: TimeInterval = 0.08,
        outURL: URL? = nil
    ) async throws -> TestRenderMetrics {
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

        await pumpRunLoop(seconds: settleSeconds)
        await Task.yield()
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        guard let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) else {
            throw NSError(domain: "TestWindowCapture", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not create bitmapImageRep"])
        }
        hosting.cacheDisplay(in: hosting.bounds, to: rep)

        if let outURL {
            guard let pngData = rep.representation(using: .png, properties: [:]) else {
                throw NSError(domain: "TestWindowCapture", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not encode PNG"])
            }
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try pngData.write(to: outURL)
        }

        let w = rep.pixelsWide
        let h = rep.pixelsHigh
        var darkInk = 0
        var accent = 0
        var topInk = 0
        var topTotal = 0
        var sumLum = 0.0
        var sumLum2 = 0.0
        var sampled = 0
        let yTopMin = Int(Double(h) * 0.05)
        let yTopMax = Int(Double(h) * 0.30)
        let step = 2

        if let ptr = rep.bitmapData, rep.bitsPerPixel >= 24 {
            let bpp = rep.bitsPerPixel / 8
            let bpr = rep.bytesPerRow
            var y = 0
            while y < h {
                let row = ptr.advanced(by: y * bpr)
                let inTop = (y >= yTopMin && y < yTopMax)
                var x = 0
                while x < w {
                    let px = row.advanced(by: x * bpp)
                    let r = Double(px[0]) / 255.0
                    let g = Double(px[1]) / 255.0
                    let b = Double(px[2]) / 255.0
                    let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    sumLum += lum
                    sumLum2 += lum * lum
                    sampled += 1
                    if lum < 0.30 {
                        darkInk += 1
                        if inTop { topInk += 1 }
                    }
                    if r > 0.80 && g > 0.55 && b < 0.40 && (r - b) > 0.45 {
                        accent += 1
                    }
                    if inTop { topTotal += 1 }
                    x += step
                }
                y += step
            }
        }

        let total = max(sampled, 1)

        let mean = sumLum / Double(total)
        let variance = max(0.0, (sumLum2 / Double(total)) - (mean * mean))

        window.orderOut(nil)
        return TestRenderMetrics(
            width: w,
            height: h,
            darkInkRatio: Double(darkInk) / Double(total),
            accentRatio: Double(accent) / Double(total),
            topControlsInkRatio: Double(topInk) / Double(max(topTotal, 1)),
            meanLuminance: mean,
            luminanceStdDev: sqrt(variance)
        )
    }
}
