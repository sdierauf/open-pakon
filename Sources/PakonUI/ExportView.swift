import SwiftUI
import AppKit
import ImageIO
import PakonCore
import PakonImage

@MainActor
private final class ExportLocalState: ObservableObject {
    @Published var orderName: String = ""
    @Published var selectedFormats: Set<ExportFormat> = [.jpeg, .contact]
    var didInitFormats: Bool = false
}

public struct ExportView: View {
    @ObservedObject var app: AppState
    @StateObject private var local = ExportLocalState()

    public init(app: AppState) {
        self.app = app
    }

    private let formatLabels: [(ExportFormat, String, String)] = [
        (.jpeg, "JPEGs", "8-bit sRGB JPEG (frame_XX.jpg)"),
        (.tiff, "TIFFs", "16-bit color-balanced TIFF"),
        (.raw, "Raw DNGs", "Camera-adapted 16-bit Linear DNG"),
        (.contact, "Contact sheet", "Roll contact_sheet.jpg overview"),
    ]

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BrutalCard("Order Output") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("ORDER NAME")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                                .frame(width: 110, alignment: .leading)
                            BrutalTextField("Leave blank for sequential (e.g. 000001)", text: $local.orderName)
                        }
                        HStack(spacing: 8) {
                            Text("DESTINATION")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                                .frame(width: 110, alignment: .leading)
                            Text(app.settings.resolvedExportDir.path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(BrutalTheme.surface2)
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(BrutalTheme.ink, lineWidth: 1.5))
                            BrutalButton("Change...", disabled: app.roll.isExporting) {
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
                            if app.settings.hasCustomExportDir {
                                BrutalButton("Reset", disabled: app.roll.isExporting) {
                                    app.settings.exportDir = nil
                                    app.saveSettings()
                                }
                            }
                        }
                    }
                }

                BrutalCard("Export Formats") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(formatLabels, id: \.0) { fmt, title, desc in
                            BrutalCheckbox(
                                title,
                                subtitle: desc,
                                isOn: Binding(
                                    get: { local.selectedFormats.contains(fmt) },
                                    set: { on in
                                        if on { local.selectedFormats.insert(fmt) } else { local.selectedFormats.remove(fmt) }
                                        app.settings.lastExportFormats = local.selectedFormats.map(\.rawValue).sorted()
                                        app.saveSettings()
                                    }
                                )
                            )
                        }

                        Divider().padding(.vertical, 4)

                        BrutalCheckbox("Raw borders (±24px along roll)", isOn: Binding(get: { app.roll.rawBorders }, set: { app.roll.rawBorders = $0 }))
                        BrutalCheckbox("Anchor black point", isOn: Binding(get: { app.roll.blackPoint }, set: { app.roll.blackPoint = $0 }))
                    }
                }

                BrutalCard("Run Export") {
                    let activeCount = app.roll.frameEdits.filter { !$0.skip }.count
                    if app.roll.isExporting {
                        BrutalProgressBar(fraction: app.roll.exportProgressFraction, label: app.roll.exportProgressStep)
                    } else if let err = app.roll.lastError {
                        Text(err)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(BrutalTheme.danger)
                    }

                    HStack {
                        BrutalButton(
                            app.roll.isExporting ? "Exporting..." : "Export \(activeCount) Frame(s)",
                            kind: .primary,
                            disabled: app.roll.meta == nil || local.selectedFormats.isEmpty || activeCount == 0 || app.roll.isExporting
                        ) {
                            app.settings.rawBorders = app.roll.rawBorders
                            app.saveSettings()
                            app.roll.runExport(
                                requestedOrderName: local.orderName,
                                formats: local.selectedFormats,
                                destinationRoot: app.settings.resolvedExportDir
                            )
                        }

                        if let outDir = app.roll.exportedOrderDir {
                            BrutalButton("Reveal in Finder") {
                                NSWorkspace.shared.activateFileViewerSelecting([outDir])
                            }
                        }
                    }
                }

                if let outDir = app.roll.exportedOrderDir {
                    BrutalCard("Exported Order: \(outDir.lastPathComponent)") {
                        if let cs = app.roll.contactSheetURL,
                           let src = CGImageSourceCreateWithURL(cs as CFURL, nil),
                           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                            Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                                .resizable()
                                .scaledToFit()
                                .frame(maxHeight: 360)
                                .border(BrutalTheme.ink, width: 2)
                        }

                        ForEach(app.roll.exportedFrames, id: \.index) { ff in
                            HStack(spacing: 8) {
                                Text(String(format: "Frame %02d", ff.index))
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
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
            .padding(20)
        }
        .background(BrutalTheme.paper)
        .onAppear {
            if !local.didInitFormats {
                local.selectedFormats = app.settings.exportFormatSet
                local.didInitFormats = true
            }
        }
    }

    private func fileChip(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 10, design: .monospaced))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(BrutalTheme.surface2)
            .overlay(RoundedRectangle(cornerRadius: 2).stroke(BrutalTheme.ink, lineWidth: 1))
    }
}
