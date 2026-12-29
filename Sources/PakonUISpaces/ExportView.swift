import SwiftUI
import AppKit
import PakonCore
import PakonImage
import PakonProto
import PakonUITheme

public enum ExportOverwriteChoice: Equatable, Sendable {
    case overwrite
    case saveAsNew
    case cancel
}

@MainActor
private final class ExportLocalState: ObservableObject {
    @Published var selectedFormats: Set<ExportFormat> = [.jpeg, .contact]
    @Published var hoveredFileURL: URL? = nil
    @Published var exportedFilesExpanded: Bool = false
    var didInitFormats: Bool = false
}

public struct ExportView: View {
    @Environment(\.brutalPalette) private var palette
    @ObservedObject var app: AppState
    @ObservedObject private var roll: RollManager
    @ObservedObject private var export: RollExportStore
    @StateObject private var local = ExportLocalState()
    private let confirmOverwrite: (@MainActor (ExportDestinationPreview) -> ExportOverwriteChoice)?

    public init(
        app: AppState,
        confirmOverwrite: (@MainActor (ExportDestinationPreview) -> ExportOverwriteChoice)? = nil
    ) {
        self.app = app
        self._roll = ObservedObject(wrappedValue: app.roll)
        self._export = ObservedObject(wrappedValue: app.roll.export)
        self.confirmOverwrite = confirmOverwrite
    }

    private var activeFrameCount: Int {
        roll.boxes.indices.reduce(0) { count, idx in
            let skipped = idx < roll.frameEdits.count ? roll.frameEdits[idx].skip : false
            return count + (skipped ? 0 : 1)
        }
    }

    private var skippedFrameCount: Int {
        max(0, roll.boxes.count - activeFrameCount)
    }

    private var frameSummaryText: String {
        guard roll.meta != nil else { return "No roll loaded" }
        return "\(activeFrameCount) active · \(skippedFrameCount) skipped"
    }

    private var exportCTATitle: String {
        if export.isExporting { return "Exporting…" }
        let noun = activeFrameCount == 1 ? "Frame" : "Frames"
        if destinationPreview.willOverwriteExisting {
            return "Overwrite \(activeFrameCount) \(noun)"
        }
        return "Export \(activeFrameCount) \(noun)"
    }

    private var dxIsoValidationError: String? {
        let trimmed = roll.dxIsoOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let v = UInt32(trimmed), v > 0 else {
            return "ISO must be a positive number (e.g. 400)."
        }
        return nil
    }

    private var exportDisabledReason: String? {
        if roll.meta == nil { return "Open a roll to export." }
        if roll.isBusy { return "Waiting for roll processing…" }
        if orderNameValidationError != nil { return "Fix Order Name above." }
        if dxIsoValidationError != nil { return "Fix ISO override above." }
        if local.selectedFormats.isEmpty { return "Select at least one output format." }
        if roll.boxes.isEmpty { return "No frame crops to export." }
        if activeFrameCount == 0 { return "All frames are skipped." }
        return nil
    }

    private var isContactSheetStale: Bool {
        guard let sig = export.exportedRollSignature, export.contactSheetImage != nil else { return false }
        return sig != roll.currentExportSignature()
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

    private var orderNameValidationError: String? {
        let trimmed = export.exportOrderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            _ = try OrderManager.validateCustomName(trimmed)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private var destinationPreview: ExportDestinationPreview {
        if let cached = export.destinationPreview {
            return cached
        }
        let trimmed = export.exportOrderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = trimmed.isEmpty ? "000001" : trimmed
        return ExportDestinationPreview(
            directory: roll.resolvedExportBaseDir.appendingPathComponent(fallbackName),
            directoryExists: false,
            existingFormats: [],
            overwrittenFormats: [],
            label: "New folder: \(fallbackName)"
        )
    }

    private func scheduleDestinationPreviewRefresh(debounceSeconds: TimeInterval = 0.15) {
        let baseDir = roll.resolvedExportBaseDir
        let customName = export.exportOrderName
        let formats = local.selectedFormats
        export.refreshDestinationPreviewAsync(
            baseDir: baseDir,
            customName: customName,
            selectedFormats: formats,
            debounceSeconds: debounceSeconds
        ) { base, name, fmts in
            RollManager.computeExportDestinationPreview(baseDir: base, customName: name, selectedFormats: fmts)
        }
    }

    private var advancedFormatsBadge: String? {
        let advanced: [ExportFormat] = [.nlp, .rawTiff, .planar]
        let count = advanced.filter { local.selectedFormats.contains($0) }.count
        return count > 0 ? "\(count) selected" : nil
    }

    private var iceUnavailableReason: String? {
        guard let meta = roll.meta else { return "No roll loaded" }
        if roll.film == .bw { return "Unavailable for silver-halide B&W (only C-41 chromogenic B&W supports ICE)" }
        if !meta.ir { return "No IR channel in scan" }
        return nil
    }

    private var resolvedFilmLine: String {
        let ovrName = roll.dxFilmOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let ovrIso = UInt32(roll.dxIsoOverride.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 > 0 ? $0 : nil }
        if !ovrName.isEmpty {
            let iso = ovrIso ?? roll.meta?.dx?.iso ?? 0
            return iso > 0 ? "\(ovrName) (\(iso))" : ovrName
        }
        if let dx = roll.meta?.dx, let name = dx.name, !name.isEmpty {
            let iso = ovrIso ?? dx.iso
            return iso > 0 ? "\(name) (\(iso))" : name
        }
        let fallbackFilm: String = {
            switch roll.film {
            case .c41: return "C-41"
            case .bw, .bwc41: return "B&W"
            case .slide: return "Slide"
            }
        }()
        if let iso = ovrIso, iso > 0 {
            return "\(fallbackFilm) (\(iso))"
        }
        return fallbackFilm
    }

    private var contactHeaderSummary: String {
        if let outDir = export.exportedOrderDir, export.contactSheetImage != nil {
            return "\(outDir.lastPathComponent) · \(resolvedFilmLine) · \(activeFrameCount) \(activeFrameCount == 1 ? "frame" : "frames")"
        }
        guard roll.meta != nil else { return "No roll loaded" }
        return "\(destinationPreview.directory.lastPathComponent) · \(resolvedFilmLine) · \(activeFrameCount) \(activeFrameCount == 1 ? "frame" : "frames")"
    }

    private var contactPlaceholderSubtitle: String {
        if roll.meta == nil {
            return "Open a .raw scan or planar folder to export a contact sheet."
        }
        if export.isExporting && local.selectedFormats.contains(.contact) {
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
                if presets.contains(export.jpegQuality) {
                    return export.jpegQuality
                }
                return presets.min(by: { abs($0 - export.jpegQuality) < abs($1 - export.jpegQuality) }) ?? 95
            },
            set: { newValue in
                export.jpegQuality = newValue
                app.settings.jpegQuality = newValue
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
            let leftWidth = max(470, floor((innerWidth - columnSpacing) * 0.44))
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

                    if !export.exportedFrames.isEmpty, let outDir = export.exportedOrderDir {
                        exportedFramesCard(outDir: outDir)
                    }
                }
                .padding(outerPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.paper)
        }
        .background(palette.paper)
        .onAppear {
            if !local.didInitFormats {
                local.selectedFormats = app.settings.exportFormatSet
                local.didInitFormats = true
            }
            scheduleDestinationPreviewRefresh(debounceSeconds: 0)
        }
        .onChange(of: export.exportOrderName) { _, _ in
            scheduleDestinationPreviewRefresh()
        }
        .onChange(of: local.selectedFormats) { _, _ in
            scheduleDestinationPreviewRefresh(debounceSeconds: 0)
        }
        .onChange(of: export.exportDestinationRootOverride) { _, _ in
            scheduleDestinationPreviewRefresh(debounceSeconds: 0)
        }
        .onChange(of: app.settings.exportDir) { _, _ in
            scheduleDestinationPreviewRefresh(debounceSeconds: 0)
        }
        .onChange(of: app.settings.workDir) { _, _ in
            scheduleDestinationPreviewRefresh(debounceSeconds: 0)
        }
        .onChange(of: export.exportedOrderDir) { _, _ in
            scheduleDestinationPreviewRefresh(debounceSeconds: 0)
        }
        .onChange(of: roll.openedURL) { _, _ in
            scheduleDestinationPreviewRefresh(debounceSeconds: 0)
        }
    }

    private var orderOutputCard: some View {
        let preview = destinationPreview
        return BrutalCard("Order Output", padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    fieldLabel("ORDER NAME")
                    BrutalTextField("Blank for sequential (e.g. 000001)", text: $export.exportOrderName)
                        .disabled(export.isExporting)
                        .opacity(export.isExporting ? 0.55 : 1.0)
                    if let err = orderNameValidationError {
                        Text(err)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(palette.dangerText)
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
                        .help(preview.directoryExists ? "Reveal destination folder in Finder" : "Reveal parent folder in Finder")
                        compactActionButton("Folder…", disabled: export.isExporting) {
                            chooseExportDirectory()
                        }
                        .help("Choose export folder for this roll")
                        if export.exportDestinationRootOverride != nil || app.settings.hasCustomExportDir {
                            compactActionButton("Reset", disabled: export.isExporting) {
                                if export.exportDestinationRootOverride != nil {
                                    export.exportDestinationRootOverride = nil
                                } else if app.settings.hasCustomExportDir {
                                    app.setExportDir(nil)
                                }
                            }
                            .help(export.exportDestinationRootOverride != nil ? "Reset export folder override for this roll" : "Reset export folder to Work Folder")
                        }
                    }
                    Text(preview.directory.path)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(palette.surface2)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(palette.border, lineWidth: 1.5))
                    if preview.willOverwriteExisting {
                        destinationNotice(preview.label, isWarning: true)
                    } else if !preview.existingFormats.isEmpty {
                        destinationNotice(preview.label, isWarning: false)
                    }
                }

                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("DX FILM STOCK")
                        BrutalTextField(dxFilmPlaceholder, text: $roll.dxFilmOverride)
                            .disabled(export.isExporting)
                            .opacity(export.isExporting ? 0.55 : 1.0)
                    }
                    .frame(maxWidth: .infinity)

                    VStack(alignment: .leading, spacing: 4) {
                        fieldLabel("ISO")
                        BrutalTextField(dxIsoPlaceholder, text: $roll.dxIsoOverride)
                            .disabled(export.isExporting)
                            .opacity(export.isExporting ? 0.55 : 1.0)
                    }
                    .frame(width: 92)
                }
                if let isoErr = dxIsoValidationError {
                    Text(isoErr)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(palette.dangerText)
                }

                Spacer(minLength: 0)

                BrutalDivider(thickness: 1, subtle: true)

                if export.isExporting {
                    VStack(alignment: .leading, spacing: 8) {
                        BrutalProgressBar(fraction: export.exportProgressFraction, label: export.exportProgressStep)
                        HStack(spacing: 8) {
                            Text(frameSummaryText)
                                .font(.system(size: 11, weight: .medium, design: .monospaced))
                                .foregroundColor(palette.muted)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            BrutalButton("Cancel", kind: .danger, identifier: "export-cancel-button") {
                                roll.cancelExport()
                            }
                        }
                    }
                } else {
                    if let err = export.lastExportError {
                        HStack(spacing: 8) {
                            Text(err)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(palette.dangerText)
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            Button {
                                export.clearExportError()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .black))
                                    .foregroundColor(palette.ink)
                                    .frame(width: 18, height: 18)
                                    .background(palette.surface2)
                                    .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss export error")
                        }
                    }

                    if let reason = exportDisabledReason {
                        Text(reason)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.warn)
                    }

                    HStack(spacing: 8) {
                        Text(frameSummaryText)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.muted)
                            .lineLimit(1)

                        Spacer(minLength: 6)

                        if let exportedDir = export.exportedOrderDir {
                            compactActionButton("Reveal Export") {
                                revealDestination(exportedDir)
                            }
                            .help("Reveal last exported order (\(exportedDir.lastPathComponent)) in Finder")
                        }

                        BrutalButton(
                            exportCTATitle,
                            kind: destinationPreview.willOverwriteExisting ? .danger : .primary,
                            disabled: exportDisabledReason != nil || export.isExporting,
                            shortcut: KeyboardShortcut(.return, modifiers: .command),
                            identifier: "export-cta-button"
                        ) {
                            triggerExport()
                        }
                        .help("Export selected formats (⌘↩)")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var exportFormatsCard: some View {
        let jpegSelected = local.selectedFormats.contains(.jpeg)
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
                            .foregroundColor(palette.muted)
                            .lineLimit(1)
                            .fixedSize()
                        BrutalSegmentedControl(
                            options: [(85, "85"), (92, "92"), (95, "95"), (98, "98")],
                            selection: jpegQualityBinding,
                            compact: true
                        )
                        .frame(width: 172)
                        .disabled(!jpegSelected || export.isExporting)
                    }
                    .fixedSize()
                }

                BrutalCheckbox("TIFF (16-bit sRGB)", isOn: formatBinding(.tiff))

                BrutalCheckbox("Raw DNG (16-bit linear)", isOn: formatBinding(.raw))

                BrutalCheckbox("Contact Sheet", isOn: formatBinding(.contact))

                BrutalDivider(thickness: 1, subtle: true)

                VStack(alignment: .leading, spacing: 6) {
                    fieldLabel("PROCESSING")
                    HStack(spacing: 8) {
                        BrutalCheckbox(
                            roll.film.isGrey ? "Scratch Removal (C-41 B&W only)" : "Scratch Removal",
                            isOn: Binding(
                                get: { iceEnabled && roll.useICE },
                                set: { if iceEnabled { roll.useICE = $0 } }
                            )
                        )
                        .disabled(!iceEnabled || export.isExporting)
                        .opacity(iceEnabled ? 1.0 : 0.45)

                        if let reason = iceUnavailable {
                            Text(reason)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(palette.muted)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 0)

                BrutalDisclosureCard(
                    "Advanced Formats",
                    badge: advancedFormatsBadge,
                    padding: 10,
                    isExpanded: $export.advancedFormatsExpanded
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        BrutalCheckbox("NLP ProPhoto 16-bit TIFF", isOn: formatBinding(.nlp))
                            .help("Uninverted linear 16-bit ProPhoto TIFF for Negative Lab Pro workflows")
                        BrutalCheckbox("Raw Linear 16-bit TIFF", isOn: formatBinding(.rawTiff))
                            .help("Unprocessed linear 16-bit scanner RGB TIFF")
                        BrutalCheckbox("Pakon Planar RAW", isOn: formatBinding(.planar))
                            .help("Raw planar per-frame binary files for archival backup")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .disabled(export.isExporting)
            .opacity(export.isExporting ? 0.65 : 1.0)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func contactSheetCard(previewHeight: CGFloat) -> some View {
        BrutalCard("Contact Sheet", padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(contactHeaderSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if isContactSheetStale {
                        BrutalPill("STALE — RE-EXPORT", fill: palette.surface2, foreground: palette.warn)
                    }
                    Spacer(minLength: 8)
                    if let csURL = export.contactSheetURL, export.contactSheetImage != nil {
                        compactActionButton("Reveal JPEG") {
                            MacPlatformServices.revealInFinder(csURL)
                        }
                    }
                }

                if let cg = export.contactSheetImage {
                    Image(decorative: cg, scale: 1.0)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .frame(maxHeight: previewHeight)
                        .background(Color(red: 0.13, green: 0.13, blue: 0.13))
                        .overlay(
                            Rectangle()
                                .stroke(palette.border, lineWidth: 2)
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
                .foregroundColor(palette.ink)

            HStack(spacing: 10) {
                Text(countText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(palette.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(palette.surface)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.border, lineWidth: 1))

                Text(filmText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(palette.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(palette.surface)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.border, lineWidth: 1))
            }

            Text(contactPlaceholderSubtitle)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(palette.muted)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(palette.surface2)
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(palette.tab, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        )
    }

    private func exportedFramesCard(outDir: URL) -> some View {
        BrutalDisclosureCard(
            "Exported Files: \(outDir.lastPathComponent)",
            badge: "\(export.exportedFrames.count)",
            padding: 12,
            isExpanded: $local.exportedFilesExpanded
        ) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(export.exportedFrames, id: \.index) { ff in
                    HStack(spacing: 8) {
                        Text(String(format: "Frame %02d", ff.index))
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.ink)
                            .frame(width: 64, alignment: .leading)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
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
        }
    }

    private func triggerExport() {
        if let reason = exportDisabledReason {
            AppLogger.shared.warn("export trigger ignored: \(reason)", category: "ui")
            return
        }
        guard !export.isExporting else {
            AppLogger.shared.warn("export trigger ignored: export already in progress", category: "ui")
            return
        }
        let baseDir = roll.resolvedExportBaseDir
        let livePreview = roll.previewExportDestination(
            baseDir: baseDir,
            customName: export.exportOrderName,
            selectedFormats: local.selectedFormats
        )
        export.destinationPreview = livePreview
        var overwrite = true
        if livePreview.willOverwriteExisting {
            let choice: ExportOverwriteChoice
            if let confirmOverwrite {
                choice = confirmOverwrite(livePreview)
            } else {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Overwrite Existing Export?"
                alert.informativeText = livePreview.label
                alert.addButton(withTitle: "Overwrite")
                alert.addButton(withTitle: "Save as New")
                alert.addButton(withTitle: "Cancel")
                let response = alert.runModal()
                if response == .alertThirdButtonReturn {
                    choice = .cancel
                } else if response == .alertSecondButtonReturn {
                    choice = .saveAsNew
                } else {
                    choice = .overwrite
                }
            }
            switch choice {
            case .cancel:
                AppLogger.shared.info("export cancelled at overwrite prompt", category: "ui")
                return
            case .saveAsNew:
                overwrite = false
            case .overwrite:
                overwrite = true
            }
        }
        let fmtList = local.selectedFormats.map(\.rawValue).sorted().joined(separator: ",")
        AppLogger.shared.info(
            "export triggered order=\"\(export.exportOrderName)\" formats=[\(fmtList)] destRoot=\(baseDir.path) overwrite=\(overwrite)",
            category: "ui"
        )
        app.settings.jpegQuality = export.jpegQuality
        app.saveSettings()
        roll.runExport(
            requestedOrderName: export.exportOrderName,
            formats: local.selectedFormats,
            destinationRoot: baseDir,
            overwriteExisting: overwrite
        )
    }

    private func fieldLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .tracking(0.6)
            .foregroundColor(palette.muted)
    }

    private func compactActionButton(_ title: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(disabled ? palette.muted : palette.ink)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(palette.surface2)
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(disabled ? palette.tab : palette.border, lineWidth: 1.5)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .transaction { $0.animation = nil }
    }

    private func destinationNotice(_ text: String, isWarning: Bool) -> some View {
        let badgeText = isWarning ? "!" : "i"
        let badgeFill = isWarning ? palette.warn : palette.muted
        let bgFill = isWarning ? palette.warn.opacity(0.14) : palette.surface2
        let strokeColor = isWarning ? palette.warn : palette.border
        return HStack(spacing: 6) {
            Text(badgeText)
                .font(.system(size: 10, weight: .black, design: .monospaced))
                .foregroundColor(palette.surface)
                .frame(width: 14, height: 14)
                .background(badgeFill)
                .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
            Text(text)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bgFill)
        .overlay(RoundedRectangle(cornerRadius: 3).stroke(strokeColor, lineWidth: 1.5))
    }

    private func revealDestination(_ url: URL) {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            MacPlatformServices.revealInFinder(url)
            return
        }
        var parent = url.deletingLastPathComponent()
        while !fm.fileExists(atPath: parent.path) && parent.path != "/" {
            let next = parent.deletingLastPathComponent()
            if next == parent { break }
            parent = next
        }
        MacPlatformServices.revealInFinder(parent)
    }

    private func chooseExportDirectory() {
        if let u = MacPlatformServices.pickDirectory(
            initialDirectory: roll.resolvedExportBaseDir,
            canCreateDirectories: true,
            prompt: "Choose Export Folder",
            message: "Exports are saved in a folder named after Order Name inside this directory."
        ) {
            export.exportDestinationRootOverride = u
        }
    }

    private func fileChip(_ url: URL) -> some View {
        let isHovered = local.hoveredFileURL == url
        return Button {
            MacPlatformServices.revealInFinder(url)
        } label: {
            Text(url.lastPathComponent)
                .font(.system(size: 10, design: .monospaced))
                .underline(isHovered)
                .foregroundColor(palette.ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(isHovered ? palette.accent.opacity(0.35) : palette.surface2)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.border, lineWidth: isHovered ? 1.5 : 1))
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
