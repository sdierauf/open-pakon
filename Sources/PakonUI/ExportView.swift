import SwiftUI
import AppKit
import PakonCore
import PakonImage
import PakonProto

@MainActor
private final class ExportLocalState: ObservableObject {
    @Published var selectedFormats: Set<ExportFormat> = [.jpeg, .contact]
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

    private var sanitizedOrderName: String {
        let trimmed = roll.exportOrderName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return OrderManager.nextSequentialOrderURL(in: app.settings.resolvedExportDir).lastPathComponent
        }
        if let valid = try? OrderManager.validateCustomName(trimmed) {
            return valid
        }
        let scalars = trimmed.unicodeScalars.map { scalar -> UnicodeScalar in
            if CharacterSet.alphanumerics.contains(scalar) || scalar == " " || scalar == "-" || scalar == "_" || scalar == "." {
                return scalar
            }
            return "_"
        }
        let cleaned = String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r"))
        let capped = String(cleaned.prefix(64))
            .trimmingCharacters(in: CharacterSet(charactersIn: ". \t\n\r"))
        return capped.isEmpty ? "000001" : capped
    }

    private var resolvedDestinationPreviewPath: String {
        app.settings.resolvedExportDir.appendingPathComponent(sanitizedOrderName).path
    }

    private var advancedFormatsBadge: String? {
        let advanced: [ExportFormat] = [.nlp, .rawTiff, .planar]
        let count = advanced.filter { local.selectedFormats.contains($0) }.count
        return count > 0 ? "\(count) selected" : nil
    }

    private var iceUnavailableReason: String? {
        guard let meta = roll.meta else { return "No roll loaded" }
        if roll.film == .bw { return "Disabled for B&W film" }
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
        if let iso = ovrIso, iso > 0 {
            return "\(roll.film.name.uppercased()) (\(iso))"
        }
        return roll.film.name.uppercased()
    }

    private var contactHeaderSummary: String {
        if let outDir = roll.exportedOrderDir, roll.contactSheetImage != nil {
            return "\(outDir.lastPathComponent) · \(resolvedFilmLine) · \(activeFrameCount) \(activeFrameCount == 1 ? "frame" : "frames")"
        }
        guard roll.meta != nil else { return "No roll loaded" }
        return "\(sanitizedOrderName) · \(resolvedFilmLine) · \(activeFrameCount) \(activeFrameCount == 1 ? "frame" : "frames")"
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
        BrutalCard("Order Output", padding: 12) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    fieldLabel("ORDER NAME")
                    BrutalTextField("Blank for sequential (e.g. 000001)", text: $roll.exportOrderName)
                    if let err = orderNameValidationError {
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
                        compactActionButton("Change...", disabled: roll.isExporting) {
                            chooseExportDirectory()
                        }
                        if app.settings.hasCustomExportDir {
                            compactActionButton("Reset", disabled: roll.isExporting) {
                                app.settings.exportDir = nil
                                app.saveSettings()
                            }
                        }
                    }
                    Text(resolvedDestinationPreviewPath)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(BrutalTheme.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(BrutalTheme.surface2)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(BrutalTheme.ink, lineWidth: 1.5))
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
                            disabled: roll.meta == nil || local.selectedFormats.isEmpty || activeFrameCount == 0 || roll.isExporting || roll.isBusy
                        ) {
                            app.settings.rawBorders = roll.rawBorders
                            app.settings.jpegQuality = roll.jpegQuality
                            app.saveSettings()
                            roll.runExport(
                                requestedOrderName: roll.exportOrderName,
                                formats: local.selectedFormats,
                                destinationRoot: app.settings.resolvedExportDir
                            )
                        }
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
                        BrutalSegmentedControl(
                            options: [(85, "85"), (92, "92"), (95, "95"), (98, "98")],
                            selection: jpegQualityBinding,
                            compact: true
                        )
                        .frame(width: 172)
                        .disabled(!jpegSelected)
                        .opacity(jpegSelected ? 1.0 : 0.45)
                    }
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
                        "Digital ICE (IR dust removal)",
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
                        .background(BrutalTheme.surface2)
                        .overlay(
                            Rectangle()
                                .stroke(BrutalTheme.ink, lineWidth: 2)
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
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(BrutalTheme.ink, lineWidth: 1))

                Text(filmText)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(BrutalTheme.surface)
                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(BrutalTheme.ink, lineWidth: 1))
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
                        if let j = ff.jpegURL { fileChip(j.lastPathComponent) }
                        if let t = ff.tiffURL { fileChip(t.lastPathComponent) }
                        if let r = ff.rawURL { fileChip(r.lastPathComponent) }
                        if let n = ff.nlpURL { fileChip(n.lastPathComponent) }
                        if let rt = ff.rawTiffURL { fileChip(rt.lastPathComponent) }
                        if let p = ff.planarURL { fileChip(p.lastPathComponent) }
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
                        .stroke(disabled ? BrutalTheme.tab : BrutalTheme.ink, lineWidth: 1.5)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .transaction { $0.animation = nil }
    }

    private func chooseExportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = app.settings.resolvedExportDir
        if panel.runModal() == .OK, let u = panel.url {
            app.settings.exportDir = u.path
            app.saveSettings()
        }
    }

    private func fileChip(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 10, design: .monospaced))
            .foregroundColor(BrutalTheme.ink)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(BrutalTheme.surface2)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(BrutalTheme.ink, lineWidth: 1))
    }
}
