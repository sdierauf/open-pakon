import SwiftUI
import AppKit
import PakonCore
import PakonImage
import PakonProto

@MainActor
private final class SettingsLocalState: ObservableObject {
    @Published var firmwareHistory: [FirmwareLoadRecord] = []
    @Published var recentLogLines: [String] = []
}

public struct SettingsView: View {
    @ObservedObject var app: AppState
    @StateObject private var local = SettingsLocalState()

    public init(app: AppState) {
        self.app = app
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BrutalCard("Workspace & Output Directory") {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.settings.resolvedWorkDir.path)
                                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            Text("Scanned RAW rolls and numbered export orders live here.")
                                .font(.system(size: 11))
                                .foregroundColor(BrutalTheme.muted)
                        }
                        Spacer()
                        BrutalButton("Change Folder...") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.directoryURL = app.settings.resolvedWorkDir
                            if panel.runModal() == .OK, let u = panel.url {
                                app.settings.workDir = u.path
                                app.saveSettings()
                            }
                        }
                    }
                }

                BrutalCard("EEPROM Archives (\(app.scanner.eepromArchives.count))") {
                    if app.scanner.eepromArchives.isEmpty {
                        Text("No EEPROM archives found in \(app.paths.eepromDir.path). Connect a warm scanner or read EEPROM in Scan.")
                            .font(.system(size: 12))
                            .foregroundColor(BrutalTheme.muted)
                    } else {
                        ForEach(app.scanner.eepromArchives, id: \.path) { dir in
                            let eep = EepromLayout.decode(EepromLayout.loadDir(dir))
                            HStack {
                                Text(dir.lastPathComponent)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                Spacer()
                                if eep.decodable {
                                    Text("\(eep.modelName) · Serial \(eep.serial)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(BrutalTheme.ok)
                                } else {
                                    Text("Unparsed EEPROM")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(BrutalTheme.muted)
                                }
                            }
                        }
                    }
                    BrutalButton("Reveal EEPROM Folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([app.paths.eepromDir])
                    }
                }

                BrutalCard("Calibration Cache") {
                    HStack {
                        let sizeStr = ByteCountFormatter.string(fromByteCount: app.calCacheBytes, countStyle: .file)
                        Text("\(sizeStr) stored across EEPROM archives & \(app.paths.calCacheDir.lastPathComponent)")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(BrutalTheme.ink)
                        Spacer()
                        BrutalButton("Clear Cache", kind: .danger, disabled: app.calCacheBytes == 0) {
                            app.clearCalCache()
                        }
                    }
                }

                BrutalCard("Firmware Load History") {
                    if local.firmwareHistory.isEmpty {
                        Text("No firmware loads recorded yet.")
                            .font(.system(size: 12))
                            .foregroundColor(BrutalTheme.muted)
                    } else {
                        ForEach(Array(local.firmwareHistory.enumerated()), id: \.offset) { _, rec in
                            HStack {
                                Text(rec.timestamp.formatted(date: .abbreviated, time: .shortened))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(BrutalTheme.muted)
                                Text(rec.kind.uppercased())
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(BrutalTheme.surface2)
                                    .overlay(RoundedRectangle(cornerRadius: 2).stroke(BrutalTheme.ink, lineWidth: 1))
                                Text(rec.source)
                                    .font(.system(size: 11, design: .monospaced))
                                    .lineLimit(1)
                                Spacer()
                                Text(String(rec.sha256.prefix(12)))
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(BrutalTheme.muted)
                            }
                        }
                    }
                }

                BrutalCard("Diagnostics & Live Debug Logs") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Metal GPU: \(MetalEngine.shared?.device.name ?? "CPU fallback (Metal unavailable)")")
                            .font(.system(size: 11, design: .monospaced))
                        Text("Resource Root: \(app.paths.resourceRoot.path)")
                            .font(.system(size: 11, design: .monospaced))
                        Text("Log File: \(app.paths.logFileURL.path)")
                            .font(.system(size: 11, design: .monospaced))
                        Text("Temp Scratch: \(app.paths.tempDir.path)")
                            .font(.system(size: 11, design: .monospaced))

                        HStack(spacing: 12) {
                            Text("LOG LEVEL")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                            BrutalSegmentedControl(
                                options: LogLevel.allCases.map { ($0, $0.label) },
                                selection: Binding(
                                    get: { app.settings.parsedLogLevel },
                                    set: { lvl in
                                        app.settings.logLevel = lvl.name
                                        app.saveSettings()
                                        local.recentLogLines = AppLogger.shared.recentLines(limit: 120)
                                    }
                                ),
                                compact: true
                            )
                            .frame(width: 280)
                        }
                    }

                    HStack(spacing: 8) {
                        BrutalButton("Refresh") {
                            app.refreshWorkDirListings()
                            local.firmwareHistory = app.settingsStore.loadFirmwareHistory()
                            local.recentLogLines = AppLogger.shared.recentLines(limit: 120)
                        }
                        BrutalButton("Open Log") {
                            NSWorkspace.shared.open(app.paths.logFileURL)
                        }
                        BrutalButton("Reveal Log") {
                            NSWorkspace.shared.activateFileViewerSelecting([app.paths.logFileURL])
                        }
                        BrutalButton("Copy Log Path", kind: .ghost) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(app.paths.logFileURL.path, forType: .string)
                        }
                        BrutalButton("Clear Log", kind: .danger) {
                            AppLogger.shared.clearLogFile()
                            local.recentLogLines = []
                        }
                    }

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if local.recentLogLines.isEmpty {
                                Text("No log lines captured in this session yet.")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(BrutalTheme.muted)
                            } else {
                                ForEach(Array(local.recentLogLines.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundColor(BrutalTheme.ink)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 180)
                    .padding(6)
                    .background(BrutalTheme.surface2)
                    .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1.5))
                }
            }
            .padding(20)
        }
        .background(BrutalTheme.paper)
        .onAppear {
            app.refreshWorkDirListings()
            local.firmwareHistory = app.settingsStore.loadFirmwareHistory()
            local.recentLogLines = AppLogger.shared.recentLines(limit: 120)
        }
    }
}
