import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import PakonCore
import PakonImage

public struct HomeView: View {
    @ObservedObject var app: AppState
    @ObservedObject private var scanner: ScannerManager
    @ObservedObject private var roll: RollManager

    public init(app: AppState) {
        self.app = app
        self._scanner = ObservedObject(wrappedValue: app.scanner)
        self._roll = ObservedObject(wrappedValue: app.roll)
    }

    private var scannerDotColor: Color {
        switch scanner.presence {
        case .disconnected: return BrutalTheme.tab
        case .cold: return BrutalTheme.warn
        case .warm(_, _, _, _, let foreign): return foreign ? BrutalTheme.warn : BrutalTheme.ok
        }
    }

    private var activeRollFilmBadge: String {
        switch roll.film {
        case .c41: return "C-41"
        case .bw: return "B&W"
        case .bwc41: return "B&W C-41"
        case .slide: return "Slide"
        }
    }

    private var activeRollDXName: String? {
        let ovr = roll.dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ovr.isEmpty { return ovr }
        let dx = roll.meta?.dx?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return dx.isEmpty ? nil : dx
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                resumeActiveRollBanner

                HStack(alignment: .top, spacing: 14) {
                    BrutalCard("Open Roll") {
                        Text("Native macOS Film Scanner & Imaging Workstation")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(BrutalTheme.ink)
                        Text("Direct IOKit USB scanner control, Metal/Accelerate 16-bit pipeline, and Kodak Ansel / PSI 2.4 color rendering.")
                            .font(.system(size: 13))
                            .foregroundColor(BrutalTheme.muted)
                        Spacer(minLength: 0)
                        HStack(spacing: 10) {
                            BrutalButton("Open .raw", kind: .primary) {
                                pickRawFile()
                            }
                            BrutalButton("Open planar RAWs", kind: .normal) {
                                pickPlanarFolder()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    BrutalCard("Scanner Ready") {
                        HStack(spacing: 8) {
                            StatusDot(
                                color: scannerDotColor,
                                pulsing: scanner.hasActiveHardwareOperation
                            )
                            Text(scanner.presence.label)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundColor(BrutalTheme.ink)
                        }
                        Text(scanner.statusText)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                        Text("Work folder: \(app.settings.resolvedWorkDir.path)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        HStack(spacing: 8) {
                            BrutalButton("Go to Scan") { app.space = .scan }
                            BrutalButton("Settings") { app.space = .settings }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
                .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .top, spacing: 14) {
                    BrutalCard("Recent Scans & Planar Rolls") {
                        if app.recentRaws.isEmpty {
                            Text("No .raw scans found in \(app.settings.resolvedWorkDir.path).")
                                .font(.system(size: 12))
                                .foregroundColor(BrutalTheme.muted)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(app.recentRaws.prefix(12)) { item in
                                    RecentScanRow(item: item) {
                                        if item.isPlanarFolder {
                                            app.openPlanarAndProcess(item.url)
                                        } else {
                                            app.openRawAndProcess(item.url)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)

                    BrutalCard("Recent Export Orders") {
                        if app.recentOrders.isEmpty {
                            Text("No exported order folders yet.")
                                .font(.system(size: 12))
                                .foregroundColor(BrutalTheme.muted)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(app.recentOrders.prefix(12)) { item in
                                    RecentOrderRow(item: item) {
                                        NSWorkspace.shared.activateFileViewerSelecting([item.url])
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
            }
            .padding(20)
        }
        .background(BrutalTheme.paper)
        .onAppear { app.refreshWorkDirListingsAsync() }
    }

    @ViewBuilder
    private var resumeActiveRollBanner: some View {
        if roll.meta != nil {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("RESUME ACTIVE ROLL")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundColor(BrutalTheme.muted)

                    Text(roll.openedURL?.lastPathComponent ?? "Active Roll")
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 6) {
                        BrutalPill(activeRollFilmBadge, fill: BrutalTheme.accent)
                        if let dxName = activeRollDXName {
                            BrutalPill(dxName, fill: BrutalTheme.paper)
                        }
                        if roll.isPlanarRoll {
                            BrutalPill("Planar", fill: BrutalTheme.paper)
                        }
                        BrutalPill("\(roll.boxes.count) frames", fill: BrutalTheme.surface2)
                    }
                }

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    BrutalButton("Frames", kind: app.isSpaceAvailable(.adjust) ? .normal : .primary) {
                        app.space = .frames
                    }
                    BrutalButton("Adjust", kind: .primary, disabled: !app.isSpaceAvailable(.adjust)) {
                        app.space = .adjust
                    }
                    BrutalButton("Export", kind: .normal, disabled: !app.isSpaceAvailable(.export)) {
                        app.space = .export
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BrutalTheme.surface)
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(BrutalTheme.accent, lineWidth: 2.5)
            )
            .background(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .fill(BrutalTheme.ink)
                    .offset(x: 3, y: 3)
            )
        }
    }

    private func pickRawFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "raw") ?? .data]
        panel.directoryURL = app.settings.resolvedWorkDir
        if panel.runModal() == .OK, let u = panel.url {
            app.openRawAndProcess(u)
        }
    }

    private func pickPlanarFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = app.settings.resolvedWorkDir
        if panel.runModal() == .OK, let u = panel.url {
            app.openPlanarAndProcess(u)
        }
    }
}

private enum HomeFormatting {
    static let relativeDateFormatter: RelativeDateTimeFormatter = {
        let fmt = RelativeDateTimeFormatter()
        fmt.unitsStyle = .abbreviated
        return fmt
    }()

    static func relativeDate(_ date: Date, relativeTo now: Date = Date()) -> String? {
        guard date != .distantPast else { return nil }
        return relativeDateFormatter.localizedString(for: date, relativeTo: now)
    }

    static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
}

private final class RowHoverState: ObservableObject {
    @Published var isHovered = false
}

private struct BrutalListRow<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: (_ isHovered: Bool) -> Content
    @StateObject private var hover = RowHoverState()

    var body: some View {
        Button(action: action) {
            content(hover.isHovered)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hover.isHovered ? BrutalTheme.paper : BrutalTheme.surface2)
                .overlay(
                    Rectangle()
                        .stroke(BrutalTheme.ink, lineWidth: hover.isHovered ? 1.5 : 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
        .transaction { $0.animation = nil }
    }
}

private struct BrutalPill: View {
    let text: String
    let fill: Color

    init(_ text: String, fill: Color = BrutalTheme.surface2) {
        self.text = text
        self.fill = fill
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(BrutalTheme.ink)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(fill)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(BrutalTheme.ink, lineWidth: 1)
            )
    }
}

private struct RecentScanRow: View {
    let item: RecentFileItem
    let action: () -> Void

    private var metadataLine: String {
        var parts: [String] = []
        if let sub = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty {
            parts.append(sub)
        } else if item.isPlanarFolder {
            parts.append("Planar RAW folder")
        }
        if !item.isPlanarFolder && item.sizeBytes > 0 {
            parts.append(HomeFormatting.bytes(item.sizeBytes))
        }
        if let rel = HomeFormatting.relativeDate(item.modified) {
            parts.append(rel)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        BrutalListRow(action: action) { isHovered in
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor(BrutalTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let badge = item.filmBadge, !badge.isEmpty {
                            BrutalPill(badge, fill: item.isPlanarFolder ? BrutalTheme.paper : BrutalTheme.accent)
                        }
                        if let frames = item.frameCount {
                            BrutalPill("\(frames) fr", fill: BrutalTheme.surface)
                        }
                    }
                    if !metadataLine.isEmpty {
                        Text(metadataLine)
                            .font(.system(size: 11))
                            .foregroundColor(BrutalTheme.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 6)
                Text("Open")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(isHovered ? BrutalTheme.accent : BrutalTheme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2)
                            .stroke(BrutalTheme.ink, lineWidth: 1)
                    )
            }
        }
    }
}

private struct RecentOrderRow: View {
    let item: RecentFileItem
    let action: () -> Void

    private var metadataLine: String {
        var parts: [String] = []
        if let sub = item.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !sub.isEmpty {
            parts.append(sub)
        }
        if let rel = HomeFormatting.relativeDate(item.modified) {
            parts.append(rel)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        BrutalListRow(action: action) { isHovered in
            HStack(spacing: 10) {
                ContactSheetThumbView(url: item.contactSheetURL, modified: item.modified)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(item.name)
                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                            .foregroundColor(BrutalTheme.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let frames = item.frameCount {
                            BrutalPill("\(frames) fr", fill: BrutalTheme.surface)
                        }
                    }
                    if !metadataLine.isEmpty {
                        Text(metadataLine)
                            .font(.system(size: 11))
                            .foregroundColor(BrutalTheme.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(BrutalTheme.ink)
                    Text("Reveal")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.ink)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(isHovered ? BrutalTheme.accent : BrutalTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .stroke(BrutalTheme.ink, lineWidth: 1)
                )
            }
        }
    }
}

private final class ContactSheetThumbCache {
    static let shared = ContactSheetThumbCache()
    private let cache = NSCache<NSString, NSImage>()
    private let queue = DispatchQueue(label: "pakon.ui.contactthumb", qos: .utility)

    private init() {
        cache.countLimit = 64
    }

    func cachedImage(url: URL, modified: Date) -> NSImage? {
        cache.object(forKey: Self.key(url: url, modified: modified))
    }

    func load(url: URL, modified: Date, completion: @escaping @MainActor (NSImage?) -> Void) {
        let key = Self.key(url: url, modified: modified)
        if let hit = cache.object(forKey: key) {
            Task { @MainActor in
                completion(hit)
            }
            return
        }
        queue.async { [weak self] in
            let cg = Self.decodeThumbnailCGImage(url: url)
            Task { @MainActor [weak self] in
                guard let cg else {
                    completion(nil)
                    return
                }
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                self?.cache.setObject(img, forKey: key)
                completion(img)
            }
        }
    }

    private static func key(url: URL, modified: Date) -> NSString {
        "\(url.path)#\(modified.timeIntervalSince1970)" as NSString
    }

    private static func decodeThumbnailCGImage(url: URL) -> CGImage? {
        if let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let opts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 160,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) {
                return cg
            }
        }
        if let ns = NSImage(contentsOf: url) {
            return ns.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        return nil
    }
}

@MainActor
private final class ContactSheetThumbLoader: ObservableObject {
    @Published var image: NSImage?
    private var activeKey: String?

    func sync(url: URL?, modified: Date) {
        guard let url else {
            activeKey = nil
            if image != nil { image = nil }
            return
        }
        let key = "\(url.path)#\(modified.timeIntervalSince1970)"
        if activeKey == key, image != nil {
            return
        }
        activeKey = key
        if let cached = ContactSheetThumbCache.shared.cachedImage(url: url, modified: modified) {
            image = cached
            return
        }
        image = nil
        ContactSheetThumbCache.shared.load(url: url, modified: modified) { [weak self] loaded in
            guard let self, self.activeKey == key else { return }
            self.image = loaded
        }
    }
}

private struct ContactSheetThumbView: View {
    let url: URL?
    let modified: Date
    @StateObject private var loader = ContactSheetThumbLoader()

    var body: some View {
        Group {
            if let img = loader.image {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 30)
                    .clipped()
            } else {
                ZStack {
                    Rectangle().fill(BrutalTheme.paper)
                    Image(systemName: "folder.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(BrutalTheme.ink)
                }
                .frame(width: 40, height: 30)
            }
        }
        .background(BrutalTheme.paper)
        .overlay(
            Rectangle()
                .stroke(BrutalTheme.ink, lineWidth: 1)
        )
        .onAppear {
            loader.sync(url: url, modified: modified)
        }
        .onChange(of: url) { _, newURL in
            loader.sync(url: newURL, modified: modified)
        }
        .onChange(of: modified) { _, newMod in
            loader.sync(url: url, modified: newMod)
        }
    }
}
