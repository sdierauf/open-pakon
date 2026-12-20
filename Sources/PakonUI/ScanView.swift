import SwiftUI
import AppKit
import PakonCore
import PakonProto

private enum FilmTab: Hashable {
    case c41
    case bw
    case slide

    init(film: FilmKind) {
        switch film {
        case .c41: self = .c41
        case .bw, .bwc41: self = .bw
        case .slide: self = .slide
        }
    }
}

@MainActor
private final class ScanLocalState: ObservableObject {
    @Published var chromogenicBW: Bool = false
    @Published var logExpanded: Bool = false
    var didInitFromSettings = false
}

public struct ScanView: View {
    @ObservedObject private var app: AppState
    @ObservedObject private var scanner: ScannerManager
    @StateObject private var local = ScanLocalState()

    public init(app: AppState) {
        self._app = ObservedObject(wrappedValue: app)
        self._scanner = ObservedObject(wrappedValue: app.scanner)
    }

    private let filmOptions: [(FilmTab, String)] = [
        (.c41, "C-41 Color"),
        (.bw, "B&W"),
        (.slide, "Slide (E-6)"),
    ]

    private var filmTabBinding: Binding<FilmTab> {
        Binding(
            get: { FilmTab(film: scanner.scanFilm) },
            set: { tab in
                switch tab {
                case .c41:
                    scanner.scanFilm = .c41
                    scanner.scanIr = true
                case .bw:
                    scanner.scanFilm = local.chromogenicBW ? .bwc41 : .bw
                    scanner.scanIr = local.chromogenicBW
                case .slide:
                    scanner.scanFilm = .slide
                    scanner.scanIr = true
                }
            }
        )
    }

    private var chromogenicBinding: Binding<Bool> {
        Binding(
            get: { scanner.scanFilm == .bwc41 },
            set: { isChromogenic in
                local.chromogenicBW = isChromogenic
                scanner.scanFilm = isChromogenic ? .bwc41 : .bw
                scanner.scanIr = isChromogenic
            }
        )
    }

    private var stayInScanBinding: Binding<Bool> {
        Binding(
            get: { app.settings.batchScanStayInScan },
            set: { stayInScan in
                app.settings.batchScanStayInScan = stayInScan
                app.saveSettings()
            }
        )
    }

    private var nextRawDestinationPreview: URL {
        scanner.previewNextRawDestination(
            workDir: app.settings.resolvedWorkDir,
            film: scanner.scanFilm,
            base: 16,
            prefix: scanner.scanRollPrefix
        )
    }

    private var latestLogSnippet: String? {
        guard let raw = scanner.logLines.last?.text.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        if raw.count > 48 {
            return String(raw.prefix(45)) + "..."
        }
        return raw
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if case .cold = scanner.presence {
                    firmwareCard(title: "Scanner Bootloader Detected — Firmware Required", isForeign: false)
                } else if case .warm(_, _, _, _, true) = scanner.presence {
                    firmwareCard(title: "Foreign Firmware Detected — Reload Recommended", isForeign: true)
                }

                BrutalCard("Scan Settings & Controls") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("FILM TYPE")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                            Spacer()
                            Text("MAX RES · BASE 16 (2000px)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.muted)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(BrutalTheme.surface2)
                                .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1))
                        }
                        BrutalSegmentedControl(options: filmOptions, selection: filmTabBinding)
                        if scanner.scanFilm.isGrey {
                            BrutalCheckbox("Chromogenic B&W (C-41 / XP2 — enables IR dust removal)", isOn: chromogenicBinding)
                                .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity)

                    let isSilverBW = scanner.scanFilm == .bw
                    HStack(alignment: .top, spacing: 20) {
                        VStack(alignment: .leading, spacing: 3) {
                            BrutalCheckbox("Infrared Dust Channel (IR)", isOn: $scanner.scanIr)
                                .disabled(isSilverBW)
                                .opacity(isSilverBW ? 0.45 : 1.0)
                            if isSilverBW {
                                Text("Disabled for silver B&W (metallic silver absorbs IR)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundColor(BrutalTheme.muted)
                            }
                        }
                        BrutalCheckbox("Strip Mode (cut film)", isOn: $scanner.scanStrips)
                        BrutalCheckbox("Force Calibration", isOn: $scanner.scanRecalibrate)
                        BrutalCheckbox("Skip Lamp Warmup", isOn: $scanner.scanIgnoreLamp)
                    }
                    .padding(.vertical, 4)

                    HStack(spacing: 14) {
                        BrutalCheckbox("Stay in Scan (Batch Mode)", isOn: stayInScanBinding)

                        HStack(spacing: 6) {
                            Text("ROLL PREFIX")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.muted)
                            BrutalTextField("e.g. portra-tokyo", text: $scanner.scanRollPrefix)
                                .frame(width: 190)
                        }

                        Spacer()

                        audioCuesToggleButton
                    }

                    HStack(spacing: 8) {
                        Text("NEXT FILE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                        Text(nextRawDestinationPreview.path)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(app.workDirExists ? BrutalTheme.ink : BrutalTheme.warn)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(nextRawDestinationPreview.path)
                        if !app.workDirExists {
                            Text("FOLDER MISSING")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.warn)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(BrutalTheme.surface)
                                .overlay(Rectangle().stroke(BrutalTheme.warn, lineWidth: 1))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(BrutalTheme.surface2)
                    .overlay(Rectangle().stroke(app.workDirExists ? BrutalTheme.tab : BrutalTheme.warn, lineWidth: 1))

                    HStack(spacing: 10) {
                        let scanning = scanner.operation == .scanning
                        let busy = scanner.hasActiveHardwareOperation
                        let warm = scanner.presence.isWarm

                        BrutalButton(scanning ? "Scanning..." : "Start Scan", kind: .primary, disabled: !warm || busy) {
                            let effectiveIr = (scanner.scanFilm == .bw) ? false : scanner.scanIr
                            if scanner.scanFilm == .bw && scanner.scanIr {
                                scanner.scanIr = false
                            }
                            app.settings.lastFilm = scanner.scanFilm.name
                            app.settings.lastBase = 16
                            app.settings.lastIce = effectiveIr
                            app.saveSettings()
                            app.lastCompletedScanURL = nil
                            let trimmedPrefix = scanner.scanRollPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
                            scanner.startScan(
                                film: scanner.scanFilm,
                                base: 16,
                                ir: effectiveIr,
                                strips: scanner.scanStrips,
                                recalibrate: scanner.scanRecalibrate,
                                ignoreLamp: scanner.scanIgnoreLamp,
                                rollNamePrefix: trimmedPrefix.isEmpty ? nil : trimmedPrefix
                            ) { savedURL in
                                app.completeScan(savedURL)
                            }
                        }

                        BrutalButton("Stop Scan", kind: .danger, disabled: !busy) {
                            scanner.stopActiveOperation()
                        }

                        BrutalButton("Eject Film", kind: .normal, disabled: !warm || busy) {
                            scanner.ejectFilm()
                        }

                        BrutalButton("Calibrate", kind: .normal, disabled: !warm || busy) {
                            let effectiveIr = (scanner.scanFilm == .bw) ? false : scanner.scanIr
                            scanner.calibrate(
                                film: scanner.scanFilm,
                                base: 16,
                                ir: effectiveIr,
                                ignoreLamp: scanner.scanIgnoreLamp
                            )
                        }

                        BrutalButton("Read EEPROM", kind: .normal, disabled: !warm || busy) {
                            scanner.readEEPROM()
                        }

                        Spacer()

                        Text(scanner.statusText)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                            .lineLimit(1)
                    }
                }

                ScanTelemetryBar(
                    telemetry: scanner.telemetry,
                    scanStrips: scanner.scanStrips,
                    calibrationStatus: scanner.calibrationStatus
                )

                if let completedURL = app.lastCompletedScanURL {
                    batchCompleteBanner(for: completedURL)
                }

                LiveStripPreviewCard(
                    livePreview: scanner.livePreview,
                    isScanning: scanner.operation == .scanning
                )

                BrutalDisclosureCard("Hardware Log", badge: latestLogSnippet, isExpanded: $local.logExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("\(scanner.logLines.count) lines")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.muted)
                            Spacer()
                            BrutalButton("Clear Log", kind: .ghost, disabled: scanner.logLines.isEmpty) {
                                scanner.clearLogs()
                            }
                        }
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 2) {
                                    if scanner.logLines.isEmpty {
                                        Text("No hardware messages yet.")
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundColor(BrutalTheme.muted)
                                    } else {
                                        ForEach(scanner.logLines) { line in
                                            Text(line.text)
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundColor(BrutalTheme.ink)
                                                .textSelection(.enabled)
                                                .id(line.id)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: 160)
                            .padding(8)
                            .background(BrutalTheme.surface2)
                            .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1.5))
                            .onChange(of: scanner.logLines.last?.id) { _, newId in
                                if let newId {
                                    proxy.scrollTo(newId, anchor: .bottom)
                                }
                            }
                            .onAppear {
                                if let lastId = scanner.logLines.last?.id {
                                    proxy.scrollTo(lastId, anchor: .bottom)
                                }
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(BrutalTheme.paper)
        .onAppear {
            if !local.didInitFromSettings {
                local.chromogenicBW = (scanner.scanFilm == .bwc41)
                local.didInitFromSettings = true
            }
            if scanner.scanFilm == .bw && scanner.scanIr {
                scanner.scanIr = false
            }
            scanner.refreshCalibrationStatus()
        }
        .onChange(of: scanner.scanFilm) { _, newFilm in
            if newFilm == .bw && scanner.scanIr {
                scanner.scanIr = false
            }
            if newFilm == .bwc41 {
                local.chromogenicBW = true
            } else if newFilm == .bw {
                local.chromogenicBW = false
            }
            scanner.refreshCalibrationStatus()
        }
        .onChange(of: scanner.scanIr) { _, newIr in
            if scanner.scanFilm == .bw && newIr {
                scanner.scanIr = false
            }
            scanner.refreshCalibrationStatus()
        }
    }

    private var audioCuesToggleButton: some View {
        let enabled = app.settings.audioCuesEnabled
        return Button {
            app.settings.audioCuesEnabled.toggle()
            app.saveSettings()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: enabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(enabled ? BrutalTheme.ink : BrutalTheme.muted)
                Text(enabled ? "AUDIO CUES ON" : "AUDIO CUES OFF")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(enabled ? BrutalTheme.ink : BrutalTheme.muted)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(enabled ? BrutalTheme.surface2 : BrutalTheme.paper)
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(enabled ? BrutalTheme.border : BrutalTheme.tab, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .transaction { $0.animation = nil }
    }

    private func batchCompleteBanner(for url: URL) -> some View {
        HStack(spacing: 10) {
            StatusDot(color: BrutalTheme.ok)
            Text("Scan Complete: \(url.lastPathComponent)")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            BrutalButton("Reveal in Finder", kind: .normal) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            BrutalButton("Open in Frames →", kind: .primary) {
                app.openRawAndProcess(url)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(BrutalTheme.surface2)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(BrutalTheme.ok, lineWidth: BrutalTheme.borderWidth)
        )
    }

    @ViewBuilder
    private func firmwareCard(title: String, isForeign: Bool) -> some View {
        BrutalCard(isForeign ? "Warning" : "Bootloader Ready") {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(BrutalTheme.warn)
            Text("Loads bundled PknLdr.hex + Pakon7.hex or a custom .pakfw bundle over USB.")
                .font(.system(size: 12))
                .foregroundColor(BrutalTheme.muted)
            HStack(spacing: 10) {
                BrutalButton("Load Bundled Firmware", kind: .primary, disabled: scanner.hasActiveHardwareOperation) {
                    scanner.loadDefaultFirmware()
                }
                BrutalButton("Load Custom .pakfw...", disabled: scanner.hasActiveHardwareOperation) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let u = panel.url {
                        scanner.loadDefaultFirmware(pakfwURL: u)
                    }
                }
            }
        }
    }
}

private struct ScanTelemetryBar: View {
    @ObservedObject var telemetry: ScanTelemetryState
    let scanStrips: Bool
    let calibrationStatus: CalibrationCacheStatus

    var body: some View {
        BrutalCard(padding: 10) {
            HStack(spacing: 12) {
                phasePill

                HStack(spacing: 14) {
                    telemetryCounter(
                        label: "WRITTEN",
                        value: String(format: "%.1f MB", Double(telemetry.scanBytesWritten) / 1_048_576.0)
                    )
                    telemetryCounter(
                        label: "ROWS",
                        value: String(telemetry.scanRowsApprox)
                    )
                    if telemetry.scanStripCount > 0 || scanStrips {
                        telemetryCounter(
                            label: "STRIP",
                            value: String(telemetry.scanStripCount)
                        )
                    }
                }

                if let dxLabel = telemetry.liveDxLabel, !dxLabel.isEmpty {
                    Text(dxLabel)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.ink)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(BrutalTheme.accent.opacity(0.28))
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(BrutalTheme.border, lineWidth: 1)
                        )
                }

                Spacer(minLength: 8)

                calibrationStatusBadge
            }
        }
    }

    private var phasePill: some View {
        let phase = telemetry.scanPhase
        let bg: Color
        let fg: Color
        let border: Color
        switch phase {
        case .scanning, .waitingForFilm, .stripReady:
            bg = BrutalTheme.accent
            fg = BrutalTheme.accentInk
            border = BrutalTheme.border
        case .calibrating, .warmingLamp, .ejecting:
            bg = BrutalTheme.ink
            fg = BrutalTheme.paper
            border = BrutalTheme.border
        case .idle:
            bg = BrutalTheme.surface2
            fg = BrutalTheme.muted
            border = BrutalTheme.tab
        }
        return Text(phase.displayLabel.uppercased())
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(fg)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(bg)
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(border, lineWidth: 1.5)
            )
    }

    private func telemetryCounter(label: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(BrutalTheme.muted)
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)
        }
    }

    private var calibrationStatusBadge: some View {
        let status = calibrationStatus
        let dotColor: Color
        let bg: Color
        let fg: Color
        let border: Color

        switch status {
        case .cached(_, let refreshDue):
            if refreshDue {
                dotColor = BrutalTheme.warn
                bg = BrutalTheme.accent.opacity(0.22)
                fg = BrutalTheme.ink
                border = BrutalTheme.border
            } else {
                dotColor = BrutalTheme.ok
                bg = BrutalTheme.ok.opacity(0.12)
                fg = BrutalTheme.ink
                border = BrutalTheme.ok
            }
        case .missing, .unavailable:
            dotColor = BrutalTheme.tab
            bg = BrutalTheme.surface2
            fg = BrutalTheme.muted
            border = BrutalTheme.tab
        }

        return HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .overlay(Circle().stroke(BrutalTheme.border, lineWidth: 1))
            Text(status.displayLabel)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(fg)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(bg)
        .overlay(
            RoundedRectangle(cornerRadius: 3)
                .stroke(border, lineWidth: 1.5)
        )
    }
}

private struct LiveStripPreviewCard: View {
    @ObservedObject var livePreview: LivePreviewState
    let isScanning: Bool

    var body: some View {
        BrutalCard("Live Strip Preview") {
            if let cg = livePreview.image {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            Image(decorative: cg, scale: 1.0)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(height: 280)
                            Color.clear
                                .frame(width: 1, height: 280)
                                .id("live-tail")
                        }
                    }
                    .frame(minHeight: 260, maxHeight: 300)
                    .onChange(of: livePreview.seq) { _, _ in
                        proxy.scrollTo("live-tail", anchor: .trailing)
                    }
                }
                .background(Color.black)
                .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 2))
            } else {
                ZStack {
                    Rectangle()
                        .fill(BrutalTheme.surface2)
                        .frame(minHeight: 260, maxHeight: 300)
                    Text(isScanning ? "Waiting for film rows..." : "Live rolling strip appears here during scan")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                }
                .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 2))
            }
        }
    }
}
