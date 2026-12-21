import SwiftUI
import AppKit
import PakonCore
import PakonImage
import PakonProto
import PakonUITheme

@MainActor
private final class ExportLocalState: ObservableObject {
    @Published var selectedFormats: Set<ExportFormat> = [.jpeg, .contact]
    @Published var hoveredFileURL: URL? = nil
    var didInitFormats: Bool = false
}

public struct ExportView: View {
    @ObservedObject var app: AppState
    @ObservedObject private var roll: RollManager
    @StateObject private var local = ExportLocalState()

    public init(app: AppState) {
        self.app = app
        self._roll = ObservedObject(wrappedValue: app.roll)
    }

    private var activeFrameCount: Int {
        roll.frameEdits.filter { !$0.skip }.count
    }

    private var skippedFrameCount: Int {
        max(0, roll.frameEdits.count - activeFrameCount)
    }

    private var frameSummaryText: String {
        guard roll.meta != nil else { return "No roll loaded" }
        return "\(activeFrameCount) active · \(skippedFrameCount) skipped"
    }

    private var exportCTATitle: String {
        if roll.isExporting { return "Exporting..." }
        return activeFrameCount == 1 ? "Export 1 Frame" : "Export \(activeFrameCount) Frames"
    }

    private var dxFilmPlaceholder: String {
        if let name = roll.meta?.dx?.name, !name.isEmpty {
            return name
        }
        return "Auto from DX"
    }

    private var dxIsoPlaceholder: String {
        if let iso = roll.meta?.dx?.iso, iso > 0 {
            return String(iso)
        }
        return "Auto"
    }

    private var isExportingIntoRollFolder: Bool {
        roll.exportIntoRollFolder && roll.rollContainerFolder != nil
    }

    private var orderNameValidationError: String? {
        let trimmed = roll.exportOrderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            _ = try OrderManager.validateCustomName(trimmed)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private var activeOrderNameValidationError: String? {
        guard !isExportingIntoRollFolder else { return nil }
        return orderNameValidationError
    }

    private var destinationPreview: ExportDestinationPreview {
        if let rollFolder = roll.rollContainerFolder, roll.exportIntoRollFolder {
            return roll.previewExportDestination(
                baseDir: rollFolder.deletingLastPathComponent(),
                customName: rollFolder.lastPathComponent,
                overwriteExisting: true
            )
        }
        return roll.previewExportDestination(
            baseDir: app.settings.resolvedExportDir,
            customName: roll.exportOrderName,
            overwriteExisting: false
        )
    }

    private var advancedFormatsBadge: String? {
        let advanced: [ExportFormat] = [.nlp, .rawTiff, .planar]
        let count = advanced.filter { local.selectedFormats.contains($0) }.count
        return count > 0 ? "\(count) selected" : nil
    }

    private var iceUnavailableReason: String? {
        guard let meta = roll.meta else { return "No roll loaded" }
        if !meta.ir { return "No IR channel in scan" }
        return nil
    }

    private var resolvedFilmLine: String {
        let ovrName = roll.dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let ovrIso = UInt32(roll.dxIsoOverride.trimmingCharacters(in: .whitespacesAndNewlines))
        if !ovrName.isEmpty {
            let iso = ovrIso ?? roll.meta?.dx?.iso ?? 0
            return iso > 0 ? "\(ovrName) (\(iso))" : ovrName
        }
        if let dx = roll.meta?.dx, let name = dx.name, !name.isEmpty {
            let iso = ovrIso ?? dx.iso
            return iso > 0 ? "\(name) (\(iso))" : name
        }
        let fallbackFilm = roll.film.isGrey ? "B&W" : roll.film.name.uppercased()
        if let iso = ovrIso, iso > 0 {
            return "\(fallbackFilm) (\(iso))"
        }
        return fallbackFilm
    }

    private var contactHeaderSummary: String {
        if let outDir = roll.exportedOrderDir, roll.contactSheetImage != nil {
            return "\(outDir.lastPathComponent) · \(resolvedFilmLine) · \(activeFrameCount) \(activeFrameCount == 1 ? "frame" : "frames")"
        }
        guard roll.meta != nil else { return "No roll loaded" }
        return "\(destinationPreview.directory.lastPathComponent) · \(resolvedFilmLine) · \(activeFrameCount) \(activeFrameCount == 1 ? "frame" : "frames")"
    }

    private var contactPlaceholderSubtitle: String {
        if roll.meta == nil {
            return "Open a .raw scan or planar folder to export a contact sheet."
        }
        if roll.isExporting && local.selectedFormats.contains(.contact) {
            return "Generating contact_sheet.jpg..."
        }
        if !local.selectedFormats.contains(.contact) {
            return "Enable Contact Sheet above to generate contact_sheet.jpg on export."
        }
        return "Generated contact_sheet.jpg will appear here after export."
    }

    private var jpegQualityBinding: Binding<Int> {
        Binding(
            get: {
                let presets = [85, 92, 95, 98]
                if presets.contains(roll.jpegQuality) {
                    return roll.jpegQuality
                }
                return presets.min(by: { abs($0 - roll.jpegQuality) < abs($1 - roll.jpegQuality) }) ?? 95
            },
            set: { newValue in
                roll.jpegQuality = newValue
                app.settings.jpegQuality = newValue
                app.saveSettings()
            }
        )
    }

    private var rawBordersBinding: Binding<Bool> {
        Binding(
            get: { roll.rawBorders },
            set: { newValue in
                roll.rawBorders = newValue
                app.settings.rawBorders = newValue
                app.saveSettings()
            }
        )
    }

    private func formatBinding(_ format: ExportFormat) -> Binding<Bool> {
        Binding(
            get: { local.selectedFormats.contains(format) },
            set: { isOn in
                if isOn {
                    local.selectedFormats.insert(format)
                } else {
                    local.selectedFormats.remove(format)
                }
                app.settings.lastExportFormats = local.selectedFormats.map(\.rawValue).sorted()
                app.saveSettings()
            }
        )
    }

    public var body: some View {
        GeometryReader { geo in
            let outerPadding: CGFloat = 16
            let columnSpacing: CGFloat = 14
            let innerWidth = max(680, geo.size.width - outerPadding * 2)
            let leftWidth = floor((innerWidth - columnSpacing) * 0.44)
            let contactPreviewHeight = max(230, min(400, geo.size.height - 390))

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: columnSpacing) {
                        orderOutputCard
                            .frame(width: leftWidth)

                        exportFormatsCard
                            .frame(maxWidth: .infinity)
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    contactSheetCard(previewHeight: contactPreviewHeight)

                    if !roll.exportedFrames.isEmpty, let outDir = roll.exportedOrderDir {
                        exportedFramesCard(outDir: outDir)
                    }
                }
                .padding(outerPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BrutalTheme.paper)
        }
        .background(BrutalTheme.paper)
        .onAppear {
            if !local.didInitFormats {
                local.selectedFormats = app.settings.exportFormatSet
                local.didInitFormats = true
            }
        }
    }

    private var orderOutputCard: some View {
        let preview = destinationPreview
        let previewExists = FileManager.default.fileExists(atPath: preview.directory.path)
        return BrutalCard("Order Output", padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    fieldLabel("ORDER NAME")
                    BrutalTextField("Blank for sequential (e.g. 000001)", text: $roll.exportOrderName)
                        .disabled(isExportingIntoRollFolder)
                        .opacity(isExportingIntoRollFolder ? 0.55 : 1.0)
                    if let rollFolder = roll.rollContainerFolder {
                        BrutalCheckbox(
                            "Export into roll folder",
                            subtitle: rollFolder.lastPathComponent,
                            isOn: $roll.exportIntoRollFolder
                        )
                        .disabled(roll.isExporting)
                        .opacity(roll.isExporting ? 0.55 : 1.0)
                        .padding(.top, 2)
                    }
                    if let err = activeOrderNameValidationError {
                        Text(err)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(BrutalTheme.danger)
                            .lineLimit(2)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        fieldLabel("DESTINATION")
                        Spacer(minLength: 4)
                        compactActionButton("Reveal") {
                            revealDestination(preview.directory)
                        }
                        .help(previewExists ? "Reveal destination folder in Finder" : "Reveal parent folder in Finder")
                        compactActionButton("Change...", disabled: roll.isExporting) {
                            chooseExportDirectory()
                        }
                        if app.settings.hasCustomExportDir && !isExportingIntoRollFolder {
                            compactActionButton("Reset", disabled: roll.isExporting) {
                                app.settings.exportDir = nil
                                app.saveSettings()
                            }
                        }
                    }
                    Text(preview.directory.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(BrutalTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(BrutalTheme.surface2)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(BrutalTheme.border, lineWidth: 1.5))
                    if preview.willReplaceExisting {
                        destinationWarning("Existing exports in \(preview.directory.lastPathComponent) will be replaced.")
                    } else if preview.hasCollisionSuffix {
                        destinationWarning("Name exists — exporting to \(preview.directory.lastPathComponent) to avoid overwriting.")
                    }
                }

                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("DX FILM STOCK")
                        BrutalTextField(dxFilmPlaceholder, text: $roll.dxFilmOverride)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("ISO")
                        BrutalTextField(dxIsoPlaceholder, text: $roll.dxIsoOverride)
                    }
                    .frame(width: 92)
                }

                Spacer(minLength: 0)

                Rectangle()
                    .fill(BrutalTheme.ink.opacity(0.15))
                    .frame(height: 1)

                if roll.isExporting {
                    VStack(alignment: .leading, spacing: 8) {
                        BrutalProgressBar(fraction: roll.exportProgressFraction, label: roll.exportProgressStep)
                        HStack(spacing: 8) {
                            Text(frameSummaryText)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(BrutalTheme.muted)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            BrutalButton("Cancel", kind: .danger) {
                                roll.cancelExport()
                            }
                        }
                    }
                } else {
                    if let err = roll.lastError {
                        Text(err)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(BrutalTheme.danger)
                            .lineLimit(2)
                    }

                    HStack(spacing: 8) {
                        Text(frameSummaryText)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                            .lineLimit(1)

                        Spacer(minLength: 6)

                        if let outDir = roll.exportedOrderDir {
                            BrutalButton("Open Folder") {
                                NSWorkspace.shared.activateFileViewerSelecting([outDir])
                            }
                        }

                        BrutalButton(
                            exportCTATitle,
                            kind: .primary,
                            disabled: roll.meta == nil || local.selectedFormats.isEmpty || activeFrameCount == 0 || roll.isExporting || roll.isBusy || activeOrderNameValidationError != nil
                        ) {
                            app.settings.rawBorders = roll.rawBorders
                            app.settings.jpegQuality = roll.jpegQuality
                            app.saveSettings()
                            roll.runExport(
                                requestedOrderName: roll.exportOrderName,
                                formats: local.selectedFormats,
                                destinationRoot: isExportingIntoRollFolder ? nil : app.settings.resolvedExportDir
                            )
                        }
                        .keyboardShortcut(.return, modifiers: .command)
                        .help("Export selected formats (⌘↩)")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var exportFormatsCard: some View {
        let jpegSelected = local.selectedFormats.contains(.jpeg)
        let dngSelected = local.selectedFormats.contains(.raw)
        let iceUnavailable = iceUnavailableReason
        let iceEnabled = iceUnavailable == nil

        return BrutalCard("Export Formats", padding: 12) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 10) {
                    BrutalCheckbox("JPEG (8-bit sRGB)", isOn: formatBinding(.jpeg))
                    Spacer(minLength: 8)
                    HStack(spacing: 6) {
                        Text("Quality")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(jpegSelected ? BrutalTheme.muted : BrutalTheme.tab)
                            .lineLimit(1)
                            .fixedSize()
                        BrutalSegmentedControl(
                            options: [(85, "85"), (92, "92"), (95, "95"), (98, "98")],
                            selection: jpegQualityBinding,
                            compact: true
                        )
                        .frame(width: 172)
                        .disabled(!jpegSelected)
                        .opacity(jpegSelected ? 1.0 : 0.45)
                    }
                    .fixedSize()
                }

                BrutalCheckbox("TIFF (16-bit sRGB)", isOn: formatBinding(.tiff))

                VStack(alignment: .leading, spacing: 6) {
                    BrutalCheckbox("Raw DNG (16-bit linear)", isOn: formatBinding(.raw))
                    if dngSelected {
                        BrutalCheckbox("Raw borders (±24px)", isOn: rawBordersBinding)
                            .padding(.leading, 24)
                    }
                }

                HStack(spacing: 8) {
                    BrutalCheckbox(
                        roll.film.isGrey ? "Scratch Removal (only for C-41 B&W)" : "Scratch Removal",
                        isOn: Binding(
                            get: { iceEnabled && roll.useICE },
                            set: { if iceEnabled { roll.useICE = $0 } }
                        )
                    )
                    .disabled(!iceEnabled)
                    .opacity(iceEnabled ? 1.0 : 0.45)

                    if let reason = iceUnavailable {
                        Text(reason)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                            .lineLimit(1)
                    }
                }

                BrutalCheckbox("Contact Sheet", isOn: formatBinding(.contact))

                Spacer(minLength: 0)

                BrutalDisclosureCard(
                    "Advanced Formats",
                    badge: advancedFormatsBadge,
                    padding: 10,
                    isExpanded: $roll.advancedFormatsExpanded
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        BrutalCheckbox("NLP ProPhoto 16-bit TIFF", isOn: formatBinding(.nlp))
                        BrutalCheckbox("Raw Linear 16-bit TIFF", isOn: formatBinding(.rawTiff))
                        BrutalCheckbox("Pakon Planar RAW", isOn: formatBinding(.planar))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func contactSheetCard(previewHeight: CGFloat) -> some View {
        BrutalCard("Contact Sheet", padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(contactHeaderSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let csURL = roll.contactSheetURL, roll.contactSheetImage != nil {
                        compactActionButton("Reveal JPEG") {
                            NSWorkspace.shared.activateFileViewerSelecting([csURL])
                        }
                    }
                }

                if let cg = roll.contactSheetImage {
                    Image(decorative: cg, scale: 1.0)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .frame(maxHeight: previewHeight)
                        .background(Color(red: 0.13, green: 0.13, blue: 0.13))
                        .overlay(
                            Rectangle()
                                .stroke(BrutalTheme.border, lineWidth: 2)
                        )
                } else {
                    contactSheetPlaceholder(height: min(previewHeight, 280))
                }
            }
        }
    }

    private func contactSheetPlaceholder(height: CGFloat) -> some View {
        let countText = roll.meta == nil ? "No roll loaded" : "\(activeFrameCount) \(activeFrameCount == 1 ? "frame" : "frames")"
        let filmText = resolvedFilmLine

        return VStack(spacing: 8) {
            Text("CONTACT SHEET PREVIEW")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .tracking(0.8)
                .foregroundColor(BrutalTheme.ink)

            HStack(spacing: 10) {
                Text(countText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(BrutalTheme.surface)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(BrutalTheme.border, lineWidth: 1))

                Text(filmText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(BrutalTheme.surface)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(BrutalTheme.border, lineWidth: 1))
            }

            Text(contactPlaceholderSubtitle)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(BrutalTheme.muted)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(BrutalTheme.surface2)
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(BrutalTheme.tab, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        )
    }

    private func exportedFramesCard(outDir: URL) -> some View {
        BrutalCard("Exported Files: \(outDir.lastPathComponent)", padding: 12) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(roll.exportedFrames, id: \.index) { ff in
                    HStack(spacing: 8) {
                        Text(String(format: "Frame %02d", ff.index))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(BrutalTheme.ink)
                        if let j = ff.jpegURL { fileChip(j) }
                        if let t = ff.tiffURL { fileChip(t) }
                        if let r = ff.rawURL { fileChip(r) }
                        if let n = ff.nlpURL { fileChip(n) }
                        if let rt = ff.rawTiffURL { fileChip(rt) }
                        if let p = ff.planarURL { fileChip(p) }
                    }
                }
            }
        }
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(0.6)
            .foregroundColor(BrutalTheme.muted)
    }

    private func compactActionButton(_ title: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(disabled ? BrutalTheme.muted : BrutalTheme.ink)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(BrutalTheme.surface2)
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(disabled ? BrutalTheme.tab : BrutalTheme.border, lineWidth: 1.5)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .transaction { $0.animation = nil }
    }

    private func destinationWarning(_ text: String) -> some View {
        HStack(spacing: 6) {
            Text("!")
                .font(.system(size: 10, weight: .black, design: .monospaced))
                .foregroundColor(BrutalTheme.surface)
                .frame(width: 14, height: 14)
                .background(BrutalTheme.warn)
                .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1))
            Text(text)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrutalTheme.warn.opacity(0.14))
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(BrutalTheme.warn, lineWidth: 1.5))
    }

    private func revealDestination(_ url: URL) {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return
        }
        var parent = url.deletingLastPathComponent()
        while !fm.fileExists(atPath: parent.path) && parent.path != "/" {
            let next = parent.deletingLastPathComponent()
            if next == parent { break }
            parent = next
        }
        NSWorkspace.shared.activateFileViewerSelecting([parent])
    }

    private func chooseExportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = app.settings.resolvedExportDir
        if panel.runModal() == .OK, let u = panel.url {
            roll.exportIntoRollFolder = false
            app.settings.exportDir = u.path
            app.saveSettings()
        }
    }

    private func fileChip(_ url: URL) -> some View {
        let isHovered = local.hoveredFileURL == url
        return Button {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } label: {
            Text(url.lastPathComponent)
                .font(.system(size: 10, design: .monospaced))
                .underline(isHovered)
                .foregroundColor(BrutalTheme.ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(isHovered ? BrutalTheme.accent.opacity(0.35) : BrutalTheme.surface2)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(BrutalTheme.border, lineWidth: isHovered ? 1.5 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Reveal in Finder")
        .onHover { hovering in
            if hovering {
                local.hoveredFileURL = url
                NSCursor.pointingHand.set()
            } else if local.hoveredFileURL == url {
                local.hoveredFileURL = nil
                NSCursor.arrow.set()
            }
        }
        .onDisappear {
            if local.hoveredFileURL == url {
                local.hoveredFileURL = nil
                NSCursor.arrow.set()
            }
        }
        .transaction { $0.animation = nil }
    }
}
