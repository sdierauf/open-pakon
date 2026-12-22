import SwiftUI
import AppKit
import PakonCore
import PakonImage
import PakonProto
import PakonUITheme

@MainActor
private final class SettingsLocalState: ObservableObject {
    @Published var firmwareHistory: [FirmwareLoadRecord] = []
    @Published var recentLogLines: [String] = []
    @Published var advancedAutoGradeExpanded: Bool = false
    @Published var firmwareHistoryExpanded: Bool = false
    @Published var diagnosticsExpanded: Bool = false
    @Published var copiedLogPath: Bool = false
}

@MainActor
private final class ThemeCardHoverState: ObservableObject {
    @Published var isHovered: Bool = false
}

private struct ThemeSwatchCard: View {
    @Environment(\.brutalPalette) private var palette
    let theme: AppTheme
    let isActive: Bool
    let action: () -> Void
    @StateObject private var hover = ThemeCardHoverState()

    var body: some View {
        let p = BrutalTheme.palette(for: theme)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                // Miniature live UI preview swatch
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(p.paper)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(p.border.opacity(0.55), lineWidth: 1)
                        )

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(p.accent)
                                .frame(width: 34, height: 9)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 0.75)
                                        .fill(p.accentInk)
                                        .frame(width: 18, height: 2.5)
                                )
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(p.surface2)
                                .frame(width: 24, height: 9)
                                .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(p.border, lineWidth: 0.75))
                            Spacer(minLength: 0)
                            Circle()
                                .fill(p.ok)
                                .frame(width: 6, height: 6)
                                .overlay(Circle().stroke(p.border, lineWidth: 0.75))
                        }

                        HStack(spacing: 6) {
                            VStack(alignment: .leading, spacing: 4) {
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(p.ink)
                                    .frame(height: 3.5)
                                RoundedRectangle(cornerRadius: 1)
                                    .fill(p.muted)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 2.5)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(p.surface2)
                                .frame(width: 38, height: 14)
                                .overlay(RoundedRectangle(cornerRadius: 1.5).stroke(p.border, lineWidth: 0.75))
                        }
                    }
                    .padding(6)
                    .background(p.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2.5)
                            .stroke(p.border, lineWidth: 1.5)
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 2.5)
                            .fill(p.shadow)
                            .offset(x: 2, y: 2)
                    )
                    .padding(7)
                }
                .frame(height: 54)
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 2) {
                    Text(theme.displayName)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(theme.subtitle)
                        .font(.system(size: 10))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                HStack(spacing: 4) {
                    Text(theme.isDark ? "DARK" : "LIGHT")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.ink)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1.5)
                        .background(palette.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(palette.border, lineWidth: 1)
                        )

                    Spacer(minLength: 2)

                    if isActive {
                        Text("ACTIVE")
                            .font(.system(size: 9, weight: .black, design: .monospaced))
                            .foregroundColor(palette.accentInk)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(palette.accent)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2)
                                    .stroke(palette.border, lineWidth: 1)
                            )
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isActive ? palette.surface : (hover.isHovered ? palette.surface : palette.surface2))
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .inset(by: 1.5)
                    .stroke(isActive ? palette.accent : Color.clear, lineWidth: 2.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(palette.border, lineWidth: isActive ? 2 : 1.5)
            )
            .background(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .fill(palette.shadow)
                    .offset(x: isActive ? 3 : 2, y: isActive ? 3 : 2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .onHover { hover.isHovered = $0 }
        .transaction { $0.animation = nil }
    }
}

public struct SettingsView: View {
    @Environment(\.brutalPalette) private var palette
    @ObservedObject var app: AppState
    @ObservedObject var autoGrade: AutoGradeStore
    @StateObject private var local = SettingsLocalState()

    public init(app: AppState) {
        self.app = app
        self._autoGrade = ObservedObject(wrappedValue: app.roll.autoGrade)
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BrutalCard("Appearance & Theme") {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                        spacing: 10
                    ) {
                        ForEach(AppTheme.allCases) { theme in
                            ThemeSwatchCard(
                                theme: theme,
                                isActive: app.activeTheme == theme
                            ) {
                                app.setTheme(theme)
                            }
                        }
                    }
                }

                autoGradeUnifiedCard

                BrutalCard("Work & Export Folders") {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("WORK FOLDER")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(app.workDirExists ? palette.muted : palette.warn)
                                Text(app.settings.resolvedWorkDir.path)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundColor(app.workDirExists ? palette.ink : palette.warn)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(app.workDirExists
                                    ? "Scanned RAW rolls live here (and exported rolls by default)."
                                    : "Work Folder is missing or unavailable. Choose an accessible folder.")
                                    .font(.system(size: 11))
                                    .foregroundColor(app.workDirExists ? palette.muted : palette.warn)
                            }
                            Spacer()
                            BrutalButton("Change Folder…") {
                                if let u = MacPlatformServices.pickDirectory(
                                    initialDirectory: app.settings.resolvedWorkDir,
                                    canCreateDirectories: true
                                ) {
                                    app.setWorkDir(u)
                                }
                            }
                        }

                        BrutalDivider(thickness: 1, subtle: true)

                        let hasExportOverride = app.settings.hasCustomExportDir
                        let exportDisplayPath = app.settings.resolvedExportDir.path

                        HStack(alignment: .center, spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("EXPORT FOLDER")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(palette.muted)
                                Text(exportDisplayPath)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundColor(hasExportOverride ? palette.ink : palette.muted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(hasExportOverride ? "Custom base folder for exported rolls." : "Defaulting to Work Folder for exported rolls.")
                                    .font(.system(size: 11))
                                    .foregroundColor(palette.muted)
                            }
                            Spacer()
                            HStack(spacing: 8) {
                                BrutalButton("Choose…") {
                                    if let u = MacPlatformServices.pickDirectory(
                                        initialDirectory: app.settings.resolvedExportDir,
                                        canCreateDirectories: true
                                    ) {
                                        app.setExportDir(u)
                                    }
                                }
                                BrutalButton("Reset Default", kind: .ghost, disabled: !hasExportOverride) {
                                    app.setExportDir(nil)
                                }
                            }
                        }
                    }
                }

                BrutalCard("Workflow & Audio Cues") {
                    VStack(alignment: .leading, spacing: 10) {
                        BrutalCheckbox(
                            "Audio cues (chime on Feed Film & Scan Complete)",
                            isOn: Binding(
                                get: { app.settings.audioCuesEnabled },
                                set: { enabled in
                                    app.settings.audioCuesEnabled = enabled
                                    app.saveSettings()
                                }
                            )
                        )
                        BrutalCheckbox(
                            "Batch scan: stay in Scan after roll finishes",
                            isOn: Binding(
                                get: { app.settings.batchScanStayInScan },
                                set: { stay in
                                    app.settings.batchScanStayInScan = stay
                                    app.saveSettings()
                                }
                            )
                        )
                    }
                }

                BrutalCard("EEPROM Archives (\(app.eepromSummaries.count))") {
                    if app.eepromSummaries.isEmpty {
                        Text("No EEPROM archives found in \(app.paths.eepromDir.path). Connect a warm scanner or read EEPROM in Scan.")
                            .font(.system(size: 12))
                            .foregroundColor(palette.muted)
                    } else {
                        ForEach(app.eepromSummaries) { item in
                            HStack {
                                Text(item.name)
                                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                    .foregroundColor(palette.ink)
                                Spacer()
                                if item.decodable {
                                    Text("\(item.modelName) · Serial \(item.serial)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(palette.ok)
                                } else {
                                    Text("Unparsed EEPROM")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(palette.muted)
                                }
                            }
                        }
                    }
                    BrutalButton("Reveal EEPROM Folder") {
                        MacPlatformServices.revealInFinder(app.paths.eepromDir)
                    }
                }

                BrutalCard("Calibration Cache") {
                    HStack {
                        let sizeStr = ByteCountFormatter.string(fromByteCount: app.calCacheBytes, countStyle: .file)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(sizeStr) of cached lamp/channel calibration files")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(palette.ink)
                            Text("Scanner EEPROM backups are preserved.")
                                .font(.system(size: 11))
                                .foregroundColor(palette.muted)
                        }
                        Spacer()
                        BrutalButton("Clear Cache", kind: .danger, disabled: app.calCacheBytes == 0) {
                            let alert = NSAlert()
                            alert.alertStyle = .warning
                            alert.messageText = "Clear Calibration Cache?"
                            alert.informativeText = "Deletes \(sizeStr) of cached lamp/channel calibration files. Your scanner EEPROM backups will be preserved; the next scan will recalibrate."
                            alert.addButton(withTitle: "Clear Cache")
                            alert.addButton(withTitle: "Cancel")
                            if alert.runModal() == .alertFirstButtonReturn {
                                app.clearCalCacheAsync()
                            }
                        }
                    }
                }

                BrutalDisclosureCard(
                    "Firmware Load History",
                    badge: "\(local.firmwareHistory.count)",
                    padding: 12,
                    isExpanded: $local.firmwareHistoryExpanded
                ) {
                    if local.firmwareHistory.isEmpty {
                        Text("No firmware loads recorded yet.")
                            .font(.system(size: 12))
                            .foregroundColor(palette.muted)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(local.firmwareHistory.enumerated()), id: \.offset) { _, rec in
                                HStack {
                                    Text(rec.timestamp.formatted(date: .abbreviated, time: .shortened))
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(palette.muted)
                                    Text(rec.kind.uppercased())
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(palette.ink)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(palette.surface2)
                                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.border, lineWidth: 1))
                                    Text(rec.source)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(palette.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(String(rec.sha256.prefix(12)))
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(palette.muted)
                                }
                            }
                        }
                    }
                }

                BrutalDisclosureCard(
                    "Diagnostics & Live Debug Logs",
                    badge: app.metalDeviceName,
                    padding: 12,
                    isExpanded: $local.diagnosticsExpanded
                ) {
                    let logURL = app.paths.logFileURL
                    let effectiveLogLevel = LogLevel(name: app.settings.logLevel) ?? .info

                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Metal GPU: \(app.metalDeviceName)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(palette.ink)
                            Text("Resource Root: \(app.paths.resourceRoot.path)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(palette.ink)
                            Text("Log File: \(logURL.path)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(palette.ink)
                            Text("Temp Scratch: \(app.paths.tempDir.path)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(palette.ink)

                            HStack(spacing: 12) {
                                Text("LOG LEVEL")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(palette.ink)
                                BrutalSegmentedControl(
                                    options: LogLevel.allCases.map { ($0, $0.label) },
                                    selection: Binding(
                                        get: { effectiveLogLevel },
                                        set: { lvl in
                                            app.settings.logLevel = lvl.name
                                            app.saveSettings()
                                            reloadLogTail()
                                        }
                                    ),
                                    compact: true
                                )
                                .frame(width: 280)
                                Text("Default: \"info\" · Active: \(effectiveLogLevel.name)")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(palette.muted)
                            }
                        }

                        HStack(spacing: 8) {
                            BrutalButton("Refresh") {
                                app.refreshWorkDirListingsAsync()
                                reloadFirmwareHistory()
                                reloadLogTail()
                            }
                            BrutalButton("Open Log") {
                                MacPlatformServices.openURL(logURL)
                            }
                            BrutalButton("Reveal in Finder") {
                                MacPlatformServices.revealInFinder(logURL)
                            }
                            BrutalButton(local.copiedLogPath ? "Copied" : "Copy Log Path", kind: .ghost) {
                                MacPlatformServices.copyToPasteboard(logURL.path)
                                local.copiedLogPath = true
                                Task { @MainActor in
                                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                                    local.copiedLogPath = false
                                }
                            }
                            BrutalButton("Clear Log", kind: .danger) {
                                AppLogger.shared.clearLogFileAsync()
                                local.recentLogLines = []
                            }
                        }

                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                if local.recentLogLines.isEmpty {
                                    Text("No log lines captured in this session yet.")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(palette.muted)
                                } else {
                                    ForEach(Array(local.recentLogLines.enumerated()), id: \.offset) { _, line in
                                        Text(line)
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundColor(palette.ink)
                                            .textSelection(.enabled)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(height: 180)
                        .padding(6)
                        .background(palette.surface2)
                        .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))
                    }
                }
            }
            .padding(20)
        }
        .background(palette.paper)
        .onAppear {
            app.refreshWorkDirListingsAsync()
            app.roll.refreshLearnedTasteSummary()
            reloadFirmwareHistory()
            reloadLogTail()
        }
    }

    private var autoGradeUnifiedCard: some View {
        let activeFlavor = AutoGrade.Flavor.fromStored(app.settings.autoGradeFlavor)
        let activeMood = app.settings.resolvedAutoGradeMoodMode
        let activeBWGrade = app.settings.resolvedAutoGradeBWGrade
        let taste = autoGrade.learnedTasteSummary

        return BrutalCard("Auto Grade") {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("AUTO GRADE PROFILE")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)
                    BrutalSegmentedControl(
                        options: AutoGrade.Flavor.allCases.map { ($0, $0.menuDisplayName) },
                        selection: Binding(
                            get: { activeFlavor },
                            set: { flavor in
                                app.settings.autoGradeFlavor = flavor.rawValue
                                autoGrade.flavor = flavor
                                app.saveSettings()
                            }
                        ),
                        compact: true
                    )
                    Text(activeFlavor == .pakon
                        ? "\(activeFlavor.subtitle) (Default)"
                        : activeFlavor.subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(palette.muted)
                }

                BrutalDivider(thickness: 1, subtle: true)

                HStack(spacing: 10) {
                    BrutalCheckbox(
                        "Personal Lab Tech Taste",
                        subtitle: "learn per-stock offsets from tweaks",
                        isOn: Binding(
                            get: { app.settings.autoGradePersonalTasteEnabled },
                            set: { enabled in
                                app.settings.autoGradePersonalTasteEnabled = enabled
                                app.settings.autoGradeFlavor = autoGrade.flavor.rawValue
                                app.roll.setAutoGradeSettings(personalTasteEnabled: enabled, persist: false)
                                app.saveSettings()
                            }
                        )
                    )
                    Spacer()
                    if taste.totalSamples > 0 || !taste.stocks.isEmpty {
                        tasteStatBadge("\(taste.totalSamples) sample\(taste.totalSamples == 1 ? "" : "s") · \(taste.stocks.count) stock\(taste.stocks.count == 1 ? "" : "s")")
                        BrutalButton("Reset Taste", kind: .danger) {
                            let alert = NSAlert()
                            alert.alertStyle = .warning
                            alert.messageText = "Reset Learned Lab Taste?"
                            alert.informativeText = "Permanently deletes \(taste.totalSamples) learned sample\(taste.totalSamples == 1 ? "" : "s") across \(taste.stocks.count) film stock\(taste.stocks.count == 1 ? "" : "s"). This cannot be undone."
                            alert.addButton(withTitle: "Reset Taste")
                            alert.addButton(withTitle: "Cancel")
                            if alert.runModal() == .alertFirstButtonReturn {
                                app.roll.resetLearnedTasteProfile()
                            }
                        }
                    }
                }

                if !taste.stocks.isEmpty {
                    ScrollView(.horizontal, showsIndicators: true) {
                        VStack(alignment: .leading, spacing: 0) {
                            tasteTableHeader
                            BrutalDivider(thickness: 1, subtle: true)
                            ForEach(Array(taste.stocks.enumerated()), id: \.element.id) { idx, stock in
                                tasteTableRow(stock, zebra: idx.isMultiple(of: 2))
                            }
                        }
                        .background(palette.surface)
                        .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
                    }
                }

                BrutalDisclosureCard(
                    "Advanced Auto Grade",
                    padding: 10,
                    isExpanded: $local.advancedAutoGradeExpanded
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("DEFAULT MOOD MODE")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(palette.muted)
                            BrutalSegmentedControl(
                                options: AutoGrade.MoodMode.uiCases.map { ($0, $0.displayName) },
                                selection: Binding(
                                    get: { AutoGrade.MoodMode.uiCases.contains(activeMood) ? activeMood : .natural },
                                    set: { mood in
                                        app.settings.autoGradeMoodMode = mood.rawValue
                                        app.settings.autoGradeFlavor = autoGrade.flavor.rawValue
                                        app.roll.setAutoGradeSettings(moodMode: mood, persist: false)
                                        app.saveSettings()
                                    }
                                ),
                                compact: true
                            )
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("DEFAULT B&W GRADE")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(palette.muted)
                            BrutalSegmentedControl(
                                options: BWGrade.allCases.map { ($0, $0.displayName) },
                                selection: Binding(
                                    get: { activeBWGrade },
                                    set: { grade in
                                        app.settings.autoGradeBWGrade = grade.rawValue
                                        app.settings.autoGradeFlavor = autoGrade.flavor.rawValue
                                        app.roll.setAutoGradeSettings(bwGrade: grade, persist: false)
                                        app.saveSettings()
                                    }
                                ),
                                compact: true
                            )
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            BrutalCheckbox(
                                "Vision Semantics",
                                subtitle: "faces, sky, foliage, horizon, auto-orient",
                                isOn: Binding(
                                    get: { app.settings.autoGradeUseVision },
                                    set: { enabled in
                                        app.settings.autoGradeUseVision = enabled
                                        app.settings.autoGradeFlavor = autoGrade.flavor.rawValue
                                        app.roll.setAutoGradeSettings(useVision: enabled, persist: false)
                                        app.saveSettings()
                                    }
                                )
                            )
                            BrutalCheckbox(
                                "Auto-Orient on Adjust",
                                subtitle: "detect upright rotation when entering Adjust from Frames",
                                isOn: Binding(
                                    get: { app.settings.autoOrientOnAdjust },
                                    set: { enabled in
                                        app.settings.autoOrientOnAdjust = enabled
                                        app.settings.autoGradeFlavor = autoGrade.flavor.rawValue
                                        app.roll.setAutoGradeSettings(autoOrientOnAdjust: enabled, persist: false)
                                        app.saveSettings()
                                    }
                                )
                            )
                            BrutalCheckbox(
                                "Lab Director (Apple Intelligence)",
                                subtitle: "natural-language roll direction (⌘L)",
                                isOn: Binding(
                                    get: { app.settings.autoGradeUseLabDirector },
                                    set: { enabled in
                                        app.settings.autoGradeUseLabDirector = enabled
                                        app.settings.autoGradeFlavor = autoGrade.flavor.rawValue
                                        app.roll.setAutoGradeSettings(useLabDirector: enabled, persist: false)
                                        app.saveSettings()
                                    }
                                )
                            )
                            BrutalCheckbox(
                                "3D Lab Look DNA (experimental)",
                                subtitle: "opt-in print-paper curve outside sliders",
                                isOn: Binding(
                                    get: { app.settings.autoGradeEnableLabLookDNA },
                                    set: { enabled in
                                        app.settings.autoGradeEnableLabLookDNA = enabled
                                        app.settings.autoGradeFlavor = autoGrade.flavor.rawValue
                                        app.roll.setAutoGradeSettings(enableLabLookDNA: enabled, persist: false)
                                        app.saveSettings()
                                    }
                                )
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func tasteStatBadge(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundColor(palette.ink)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(palette.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(palette.border, lineWidth: 1)
            )
    }

    private var tasteTableHeader: some View {
        HStack(spacing: 4) {
            Text("STOCK").frame(width: 140, alignment: .leading).help("Film stock name")
            Text("N").frame(width: 34, alignment: .trailing).help("Sample count")
            Text("R").frame(width: 44, alignment: .trailing).help("Learned Cyan–Red offset")
            Text("G").frame(width: 44, alignment: .trailing).help("Learned Magenta–Green offset")
            Text("B").frame(width: 44, alignment: .trailing).help("Learned Yellow–Blue offset")
            Text("DENS").frame(width: 46, alignment: .trailing).help("Learned Density offset")
            Text("CON").frame(width: 44, alignment: .trailing).help("Learned Contrast offset")
            Text("SAT").frame(width: 40, alignment: .trailing).help("Learned Saturation offset")
            Text("LT").frame(width: 44, alignment: .trailing).help("Learned Lights offset")
            Text("DK").frame(width: 44, alignment: .trailing).help("Learned Darks offset")
            Text("WH").frame(width: 44, alignment: .trailing).help("Learned Whites offset")
            Text("BK").frame(width: 44, alignment: .trailing).help("Learned Blacks offset")
        }
        .font(.system(size: 9.5, weight: .black, design: .monospaced))
        .foregroundColor(palette.muted)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(palette.surface2)
    }

    private func tasteTableRow(_ stock: AutoGrade.LearnedStockTasteSummary, zebra: Bool) -> some View {
        HStack(spacing: 4) {
            Text(stock.displayName)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(width: 140, alignment: .leading)
            Text("\(stock.sampleCount)").frame(width: 34, alignment: .trailing)
            Text(Self.formatTasteDelta(stock.redDelta)).frame(width: 44, alignment: .trailing)
            Text(Self.formatTasteDelta(stock.greenDelta)).frame(width: 44, alignment: .trailing)
            Text(Self.formatTasteDelta(stock.blueDelta)).frame(width: 44, alignment: .trailing)
            Text(Self.formatTasteDelta(stock.brightnessDelta)).frame(width: 46, alignment: .trailing)
            Text(Self.formatTasteDelta(stock.contrastDelta)).frame(width: 44, alignment: .trailing)
            Text(Self.formatTasteDelta(stock.saturationDelta)).frame(width: 40, alignment: .trailing)
            Text(Self.formatTasteDelta(stock.lightsDelta)).frame(width: 44, alignment: .trailing)
            Text(Self.formatTasteDelta(stock.darksDelta)).frame(width: 44, alignment: .trailing)
            Text(Self.formatTasteDelta(stock.whitesDelta)).frame(width: 44, alignment: .trailing)
            Text(Self.formatTasteDelta(stock.blacksDelta)).frame(width: 44, alignment: .trailing)
        }
        .font(.system(size: 10, weight: .semibold, design: .monospaced))
        .foregroundColor(palette.ink)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(zebra ? palette.surface : palette.surface2.opacity(0.6))
    }

    private static func formatTasteDelta(_ value: Double) -> String {
        guard value.isFinite, abs(value) >= 0.05 else { return "0" }
        let roundedInt = value.rounded()
        if abs(value - roundedInt) < 0.05 {
            return String(format: "%+.0f", roundedInt)
        }
        return String(format: "%+.1f", value)
    }

    private func reloadFirmwareHistory() {
        let store = app.settingsStore
        DispatchQueue.global(qos: .utility).async {
            let history = store.loadFirmwareHistory()
            Task { @MainActor in
                local.firmwareHistory = history
            }
        }
    }

    private func reloadLogTail() {
        let ring = AppLogger.shared.recentLines(limit: 120)
        if !ring.isEmpty {
            local.recentLogLines = ring
        } else {
            AppLogger.shared.readFileTailAsync(maxBytes: 32768) { tail in
                let lines = tail.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
                Task { @MainActor in
                    local.recentLogLines = Array(lines.suffix(120))
                }
            }
        }
    }
}
