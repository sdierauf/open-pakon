import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Centralized macOS platform helpers (panels, Finder reveal, pasteboard, and thread-safe CGImageSource thumbnail cache).
@MainActor
public enum MacPlatformServices {
    public static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public static func openURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    public static func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    public static func pickDirectory(
        initialDirectory: URL? = nil,
        canCreateDirectories: Bool = false,
        prompt: String = "Choose",
        message: String? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = canCreateDirectories
        panel.allowsMultipleSelection = false
        panel.directoryURL = initialDirectory
        panel.prompt = prompt
        if let message { panel.message = message }
        return panel.runModal() == .OK ? panel.url : nil
    }

    public static func pickFile(
        initialDirectory: URL? = nil,
        allowedContentTypes: [UTType] = [],
        prompt: String = "Open",
        message: String? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = initialDirectory
        if !allowedContentTypes.isEmpty {
            panel.allowedContentTypes = allowedContentTypes
        }
        panel.prompt = prompt
        if let message { panel.message = message }
        return panel.runModal() == .OK ? panel.url : nil
    }

    public static func pickOpenURL(
        initialDirectory: URL? = nil,
        allowedContentTypes: [UTType] = [],
        prompt: String = "Open",
        message: String? = nil
    ) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = initialDirectory
        if !allowedContentTypes.isEmpty {
            panel.allowedContentTypes = allowedContentTypes
        }
        panel.prompt = prompt
        if let message { panel.message = message }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Thread-safe thumbnail decoder & cache backed exclusively by `CGImageSource` (never background `NSImage`).
public final class ContactSheetThumbnailCache: @unchecked Sendable {
    public static let shared = ContactSheetThumbnailCache()

    private let cache = NSCache<NSString, CGImageBox>()
    private let queue = DispatchQueue(label: "pakon.ui.thumb-cache", qos: .userInitiated)

    private final class CGImageBox {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    public init(countLimit: Int = 128) {
        cache.countLimit = countLimit
    }

    public func cachedCGImage(url: URL, modified: Date) -> CGImage? {
        cache.object(forKey: Self.keyString(url: url, modified: modified) as NSString)?.image
    }

    public func loadCGImage(
        url: URL,
        modified: Date,
        maxPixelSize: Int = 160,
        completion: @escaping @MainActor (CGImage?) -> Void
    ) {
        let keyString = Self.keyString(url: url, modified: modified)
        if let hit = cache.object(forKey: keyString as NSString)?.image {
            Task { @MainActor in completion(hit) }
            return
        }
        queue.async { [weak self] in
            let cg = Self.decodeThumbnailCGImage(url: url, maxPixelSize: maxPixelSize)
            if let cg {
                self?.cache.setObject(CGImageBox(cg), forKey: keyString as NSString)
            }
            Task { @MainActor in completion(cg) }
        }
    }

    private static func keyString(url: URL, modified: Date) -> String {
        "\(url.path)#\(modified.timeIntervalSince1970)"
    }

    private static func decodeThumbnailCGImage(url: URL, maxPixelSize: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
