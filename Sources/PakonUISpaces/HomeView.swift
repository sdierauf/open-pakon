import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import PakonCore
import PakonImage
import PakonUITheme

@MainActor
private final class HomeLocalState: ObservableObject {
    @Published var showAllRecentRaws: Bool = false
    static let defaultRecentCap = 12
}

public struct HomeView: View {
    @Environment(\.brutalPalette) private var palette
    @ObservedObject var app: AppState
    @ObservedObject private var scanner: ScannerManager
    @ObservedObject private var roll: RollManager
    @StateObject private var local = HomeLocalState()

    public init(app: AppState) {
        self.app = app
        self._scanner = ObservedObject(wrappedValue: app.scanner)
        self._roll = ObservedObject(wrappedValue: app.roll)
    }

    private var scannerDotColor: Color {
        switch scanner.presence {
        case .disconnected: return palette.tab
        case .cold: return palette.warn
        case .warm(_, _, _, _, let foreign): return foreign ? palette.warn : palette.ok
        }
    }

    private var activeRollFilmBadge: String {
        switch roll.film {
        case .c41: return "C-41"
        case .bw, .bwc41: return "B&W"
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
                workFolderBar

                if !app.workDirExists {
                    missingWorkDirBanner
                }

                resumeActiveRollBanner

                HStack(alignment: .top, spacing: 14) {
                    BrutalCard("Open Roll") {
                        Text("Native macOS Film Scanner & Imaging Workstation")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundColor(palette.ink)
                        Text("Direct IOKit USB scanner control, Metal/Accelerate 16-bit pipeline, and Kodak Ansel / PSI 2.4 color rendering.")
                            .font(.system(size: 13))
                            .foregroundColor(palette.muted)
                        Spacer(minLength: 0)
                        HStack(spacing: 10) {
                            BrutalButton("Open Roll…", kind: .primary) {
                                OpenRollPanel.openRollOrFolder(app: app)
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
                                .foregroundColor(palette.ink)
                        }
                        Text(scanner.statusText)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(palette.muted)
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
                            VStack(alignment: .leading, spacing: 10) {
                                Text(
                                    app.workDirExists
                                        ? "No .raw rolls (top-level or in roll subfolders) or planar RAW folders found in \(app.settings.resolvedWorkDir.path)."
                                        : "Work folder is missing or unavailable. Choose a valid folder or refresh."
                                )
                                .font(.system(size: 12))
                                .foregroundColor(palette.muted)

                                HStack(spacing: 8) {
                                    BrutalButton("Change Folder…", kind: .normal) {
                                        pickWorkDir()
                                    }
                                    BrutalButton("Refresh", kind: .normal) {
                                        app.refreshWorkDirListings()
                                    }
                                }
                            }
                        } else {
                            let cap = HomeLocalState.defaultRecentCap
                            let visibleRaws = local.showAllRecentRaws
                                ? app.recentRaws
                                : Array(app.recentRaws.prefix(cap))
                            VStack(spacing: 6) {
                                ForEach(visibleRaws) { item in
                                    RecentScanRow(
                                        item: item,
                                        onOpen: {
                                            if item.isPlanarFolder {
                                                app.openPlanarAndProcess(item.url)
                                            } else {
                                                app.openRawAndProcess(item.url)
                                            }
                                        },
                                        onReveal: {
                                            MacPlatformServices.revealInFinder(item.containerURL ?? item.url)
                                        }
                                    )
                                }

                                if app.recentRaws.count > cap {
                                    HStack {
                                        Spacer()
                                        BrutalButton(
                                            local.showAllRecentRaws
                                                ? "Show less"
                                                : "Show all (\(app.recentRaws.count))",
                                            kind: .ghost
                                        ) {
                                            local.showAllRecentRaws.toggle()
                                        }
                                    }
                                    .padding(.top, 4)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)

                    BrutalCard("Recent Export Orders") {
                        if app.recentOrders.isEmpty {
                            Text("No exported order folders yet.")
                                .font(.system(size: 12))
                                .foregroundColor(palette.muted)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(app.recentOrders.prefix(12)) { item in
                                    RecentOrderRow(item: item) {
                                        MacPlatformServices.revealInFinder(item.url)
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
        .background(palette.paper)
        .onAppear { app.refreshWorkDirListingsAsync() }
    }

    private var workFolderBar: some View {
        HStack(spacing: 10) {
            Text("WORK FOLDER")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .tracking(0.8)
                .foregroundColor(palette.muted)

            Text(app.settings.resolvedWorkDir.path)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(app.workDirExists ? palette.ink : palette.warn)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(app.settings.resolvedWorkDir.path)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                BrutalButton("Change Folder…", kind: .normal) {
                    pickWorkDir()
                }
                BrutalButton("Reveal", kind: .ghost, disabled: !app.workDirExists) {
                    MacPlatformServices.revealInFinder(app.settings.resolvedWorkDir)
                }
                BrutalButton("Refresh", kind: .ghost) {
                    app.refreshWorkDirListings()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(app.workDirExists ? palette.border : palette.warn, lineWidth: BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(palette.shadow)
                .offset(x: 2, y: 2)
        )
    }

    private var missingWorkDirBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(palette.warn)

            VStack(alignment: .leading, spacing: 2) {
                Text("WORK FOLDER UNAVAILABLE")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .tracking(0.7)
                    .foregroundColor(palette.warn)
                Text("The directory \(app.settings.resolvedWorkDir.path) could not be found. Mount the drive, choose another folder, or refresh.")
                    .font(.system(size: 12))
                    .foregroundColor(palette.ink)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                BrutalButton("Change Folder…", kind: .primary) {
                    pickWorkDir()
                }
                BrutalButton("Refresh", kind: .normal) {
                    app.refreshWorkDirListings()
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface2)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(palette.warn, lineWidth: BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(palette.shadow)
                .offset(x: 2, y: 2)
        )
    }

    @ViewBuilder
    private var resumeActiveRollBanner: some View {
        let errorText = roll.lastError?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasError = !(errorText?.isEmpty ?? true)

        if roll.meta != nil || roll.isBusy || hasError {
            let displayName = roll.openedURL.map {
                app.rollDisplayName(for: $0, isPlanar: roll.isPlanarRoll)
            } ?? "Active Roll"
            let borderColor = hasError && !roll.isBusy ? palette.danger : palette.accent

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            if roll.isBusy {
                                StatusDot(color: palette.accent, pulsing: true)
                                Text(roll.busyTitle.uppercased())
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .tracking(0.8)
                                    .foregroundColor(palette.ink)
                            } else {
                                Text(roll.meta != nil ? "RESUME ACTIVE ROLL" : "ROLL STATUS")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .tracking(0.8)
                                    .foregroundColor(palette.muted)
                            }
                        }

                        Text(displayName)
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if roll.meta != nil {
                            HStack(spacing: 6) {
                                BrutalPill(activeRollFilmBadge, fill: palette.accent, foreground: palette.accentInk)
                                if let dxName = activeRollDXName {
                                    BrutalPill(dxName, fill: palette.paper)
                                }
                                if roll.isPlanarRoll {
                                    BrutalPill("Planar", fill: palette.paper)
                                }
                                BrutalPill("\(roll.boxes.count) frames", fill: palette.surface2)
                            }
                        }
                    }

                    Spacer(minLength: 12)

                    if roll.meta != nil || roll.isBusy {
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
                }

                if roll.isBusy {
                    VStack(alignment: .leading, spacing: 4) {
                        if !roll.progressStep.isEmpty {
                            Text(roll.progressStep)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(palette.muted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(palette.paper)
                                Rectangle()
                                    .fill(palette.accent)
                                    .frame(width: geo.size.width * min(max(roll.progressFraction, 0), 1))
                            }
                        }
                        .frame(height: 6)
                        .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
                    }
                }

                if let errorText, !errorText.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "xmark.octagon.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(palette.danger)
                        Text(errorText)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.danger)
                            .lineLimit(2)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surface2)
                    .overlay(Rectangle().stroke(palette.danger, lineWidth: 1))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface)
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(borderColor, lineWidth: 2.5)
            )
            .background(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .fill(palette.shadow)
                    .offset(x: 3, y: 3)
            )
        }
    }

    private func pickWorkDir() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if app.workDirExists {
            panel.directoryURL = app.settings.resolvedWorkDir
        }
        if panel.runModal() == .OK, let u = panel.url {
            app.setWorkDir(u)
        }
    }

    private func pickPlanarFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if app.workDirExists {
            panel.directoryURL = app.settings.resolvedWorkDir
        }
        if panel.runModal() == .OK, let u = panel.url {
            app.openPlanarAndProcess(u)
        }
    }
}

public enum OpenRollPanel {
    @MainActor
    public static func openRollOrFolder(app: AppState) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "raw") ?? .data, .folder]
        if app.workDirExists {
            panel.directoryURL = app.settings.resolvedWorkDir
        }
        if panel.runModal() == .OK, let url = panel.url {
            handleOpenURL(url, app: app)
        }
    }

    @MainActor
    public static func handleOpenURL(_ url: URL, app: AppState) {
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

    @MainActor
    private static func showUnsupportedAlert(for url: URL) {
        AppLogger.shared.warn("unsupported open selection: \(url.path)", category: "ui")
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Cannot Open \"\(url.lastPathComponent)\""
        alert.informativeText = "Select a .raw scan file, a folder containing .raw roll files, or a planar RAW folder."
        alert.addButton(withTitle: "OK")
        alert.runModal()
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
    @Environment(\.brutalPalette) private var palette
    let action: () -> Void
    @ViewBuilder let content: (_ isHovered: Bool) -> Content
    @StateObject private var hover = RowHoverState()

    var body: some View {
        Button(action: action) {
            content(hover.isHovered)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hover.isHovered ? palette.paper : palette.surface2)
                .overlay(
                    Rectangle()
                        .stroke(palette.border, lineWidth: hover.isHovered ? 1.5 : 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovered = $0 }
        .transaction { $0.animation = nil }
    }
}

private struct BrutalPill: View {
    @Environment(\.brutalPalette) private var palette
    let text: String
    let fill: Color?
    let foreground: Color?

    init(_ text: String, fill: Color? = nil, foreground: Color? = nil) {
        self.text = text
        self.fill = fill
        self.foreground = foreground
    }

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(foreground ?? palette.ink)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(fill ?? palette.surface2)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(palette.border, lineWidth: 1)
            )
    }
}

private struct RecentScanRow: View {
    @Environment(\.brutalPalette) private var palette
    let item: RecentFileItem
    let onOpen: () -> Void
    let onReveal: () -> Void
    @StateObject private var openHover = RowHoverState()
    @StateObject private var revealHover = RowHoverState()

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

    private var hasExportBadges: Bool {
        !item.exportedFormats.isEmpty || item.exportedFrameCount != nil
    }

    private func formatExportLabel(_ raw: String) -> String {
        raw.uppercased().replacingOccurrences(of: "_", with: " ")
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    if let csURL = item.contactSheetURL {
                        ContactSheetThumbView(url: csURL, modified: item.modified)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(item.name)
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundColor(palette.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let badge = item.filmBadge, !badge.isEmpty {
                                BrutalPill(
                                    badge,
                                    fill: item.isPlanarFolder ? palette.paper : palette.accent,
                                    foreground: item.isPlanarFolder ? palette.ink : palette.accentInk
                                )
                            }
                            if let frames = item.frameCount {
                                BrutalPill("\(frames) fr", fill: palette.surface)
                            }
                        }

                        if hasExportBadges {
                            HStack(spacing: 4) {
                                ForEach(item.exportedFormats, id: \.self) { fmt in
                                    BrutalPill(formatExportLabel(fmt), fill: palette.surface)
                                }
                                if let expFrames = item.exportedFrameCount {
                                    BrutalPill(
                                        item.frameCount == nil ? "\(expFrames) fr" : "\(expFrames) exp",
                                        fill: palette.paper
                                    )
                                }
                            }
                        }

                        if !metadataLine.isEmpty {
                            Text(metadataLine)
                                .font(.system(size: 11))
                                .foregroundColor(palette.muted)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                    }

                    Spacer(minLength: 6)

                    Text("Open")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(openHover.isHovered ? palette.accentInk : palette.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(openHover.isHovered ? palette.accent : palette.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(palette.border, lineWidth: 1)
                        )
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { openHover.isHovered = $0 }

            Button(action: onReveal) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(revealHover.isHovered ? palette.accentInk : palette.ink)
                    Text("Reveal")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(revealHover.isHovered ? palette.accentInk : palette.ink)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(revealHover.isHovered ? palette.accent : palette.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .stroke(palette.border, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { revealHover.isHovered = $0 }
            .help("Reveal in Finder")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((openHover.isHovered || revealHover.isHovered) ? palette.paper : palette.surface2)
        .overlay(
            Rectangle()
                .stroke(palette.border, lineWidth: (openHover.isHovered || revealHover.isHovered) ? 1.5 : 1)
        )
        .transaction { $0.animation = nil }
    }
}

private struct RecentOrderRow: View {
    @Environment(\.brutalPalette) private var palette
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
                            .foregroundColor(palette.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let frames = item.frameCount {
                            BrutalPill("\(frames) fr", fill: palette.surface)
                        }
                    }
                    if !metadataLine.isEmpty {
                        Text(metadataLine)
                            .font(.system(size: 11))
                            .foregroundColor(palette.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 6)

                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.forward.square")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(isHovered ? palette.accentInk : palette.ink)
                    Text("Reveal")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(isHovered ? palette.accentInk : palette.ink)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(isHovered ? palette.accent : palette.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .stroke(palette.border, lineWidth: 1)
                )
            }
        }
    }
}

@MainActor
private final class ContactSheetThumbLoader: ObservableObject {
    @Published var image: CGImage?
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
        if let cached = ContactSheetThumbnailCache.shared.cachedCGImage(url: url, modified: modified) {
            image = cached
            return
        }
        image = nil
        ContactSheetThumbnailCache.shared.loadCGImage(url: url, modified: modified) { [weak self] loaded in
            guard let self, self.activeKey == key else { return }
            self.image = loaded
        }
    }
}

private struct ContactSheetThumbView: View {
    @Environment(\.brutalPalette) private var palette
    let url: URL?
    let modified: Date
    @StateObject private var loader = ContactSheetThumbLoader()

    var body: some View {
        Group {
            if let cg = loader.image {
                Image(decorative: cg, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 30)
                    .clipped()
            } else {
                ZStack {
                    Rectangle().fill(palette.paper)
                    Image(systemName: "folder.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(palette.ink)
                }
                .frame(width: 40, height: 30)
            }
        }
        .background(palette.paper)
        .overlay(
            Rectangle()
                .stroke(palette.border, lineWidth: 1)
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
