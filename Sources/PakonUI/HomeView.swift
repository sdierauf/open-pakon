import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonImage

public struct HomeView: View {
    @ObservedObject var app: AppState
    @ObservedObject private var scanner: ScannerManager

    public init(app: AppState) {
        self.app = app
        self._scanner = ObservedObject(wrappedValue: app.scanner)
    }

    private var scannerDotColor: Color {
        switch scanner.presence {
        case .disconnected: return BrutalTheme.tab
        case .cold: return BrutalTheme.warn
        case .warm(_, _, _, _, let foreign): return foreign ? BrutalTheme.warn : BrutalTheme.ok
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 16) {
                    BrutalCard("OpenPakon Minilab") {
                        Text("Native macOS Film Scanner & Imaging Workstation")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundColor(BrutalTheme.ink)
                        Text("Direct IOKit USB scanner control, Metal/Accelerate 16-bit pipeline, and Kodak Ansel / PSI 2.4 color rendering.")
                            .font(.system(size: 13))
                            .foregroundColor(BrutalTheme.muted)
                        HStack(spacing: 10) {
                            BrutalButton("Scan film", kind: .primary) {
                                app.space = .scan
                            }
                            BrutalButton("Open .raw", kind: .normal) {
                                pickRawFile()
                            }
                            BrutalButton("Open planar RAWs", kind: .normal) {
                                pickPlanarFolder()
                            }
                        }
                        .padding(.top, 4)
                    }

                    BrutalCard("Scanner Status") {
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
                        HStack(spacing: 8) {
                            BrutalButton("Go to Scan") { app.space = .scan }
                            BrutalButton("Settings") { app.space = .settings }
                        }
                    }
                    .frame(maxWidth: 340)
                }

                HStack(alignment: .top, spacing: 16) {
                    BrutalCard("Recent Scans & Planar Rolls") {
                        if app.recentRaws.isEmpty {
                            Text("No .raw scans found in \(app.settings.resolvedWorkDir.path).")
                                .font(.system(size: 12))
                                .foregroundColor(BrutalTheme.muted)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(app.recentRaws.prefix(12)) { item in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.name)
                                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                                .foregroundColor(BrutalTheme.ink)
                                            Text(item.isPlanarFolder ? "Planar RAW folder" : formatBytes(item.sizeBytes))
                                                .font(.system(size: 11))
                                                .foregroundColor(BrutalTheme.muted)
                                        }
                                        Spacer()
                                        BrutalButton("Open", kind: .primary) {
                                            if item.isPlanarFolder {
                                                app.openPlanarAndProcess(item.url)
                                            } else {
                                                app.openRawAndProcess(item.url)
                                            }
                                        }
                                    }
                                    .padding(8)
                                    .background(BrutalTheme.surface2)
                                    .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1))
                                }
                            }
                        }
                    }

                    BrutalCard("Recent Export Orders") {
                        if app.recentOrders.isEmpty {
                            Text("No exported order folders yet.")
                                .font(.system(size: 12))
                                .foregroundColor(BrutalTheme.muted)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(app.recentOrders.prefix(12)) { item in
                                    HStack {
                                        Text(item.name)
                                            .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                            .foregroundColor(BrutalTheme.ink)
                                        Spacer()
                                        BrutalButton("Reveal") {
                                            NSWorkspace.shared.activateFileViewerSelecting([item.url])
                                        }
                                    }
                                    .padding(8)
                                    .background(BrutalTheme.surface2)
                                    .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1))
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(BrutalTheme.paper)
        .onAppear { app.refreshWorkDirListingsAsync() }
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

    private func formatBytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }
}
