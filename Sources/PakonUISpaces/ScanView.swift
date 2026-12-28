import SwiftUI
import UniformTypeIdentifiers
import PakonCore
import PakonProto
import PakonUITheme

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
    struct RequestKey: Equatable {
        let workDirPath: String
        let film: FilmKind
        let trimmedRollName: String
    }

    @Published var logExpanded: Bool = false
    @Published var cachedDestinationPreview: ScanDestinationPreview? = nil
    @Published var cachedRequestKey: RequestKey? = nil
    @Published var lastSequentialNumber: String = "000001"

    private let previewQueue = DispatchQueue(label: "pakon.scan.dest-preview", qos: .utility)
    private var previewDebounceItem: DispatchWorkItem?
    private var previewGen: UInt64 = 0

    func scheduleDestinationPreviewRefresh(
        workDir: URL,
        film: FilmKind,
        rollName: String,
        debounceSeconds: TimeInterval = 0.0
    ) {
        previewGen &+= 1
        let gen = previewGen
        let key = RequestKey(
            workDirPath: workDir.standardizedFileURL.path,
            film: film,
            trimmedRollName: rollName.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        previewDebounceItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            let preview = ScannerManager.computeNextScanDestinationPreview(
                workDir: workDir,
                film: film,
                base: 16,
                rollName: rollName
            )
            Task { @MainActor [weak self] in
                guard let self, self.previewGen == gen else { return }
                if self.lastSequentialNumber != preview.nextSequentialNumber {
                    self.lastSequentialNumber = preview.nextSequentialNumber
                }
                if self.cachedRequestKey != key || self.cachedDestinationPreview != preview {
                    self.cachedRequestKey = key
                    self.cachedDestinationPreview = preview
                }
            }
        }
        previewDebounceItem = item
        if debounceSeconds > 0 {
            previewQueue.asyncAfter(deadline: .now() + debounceSeconds, execute: item)
        } else {
            previewQueue.async(execute: item)
        }
    }
}

public struct ScanView: View {
    @Environment(\.brutalPalette) private var palette
    @ObservedObject private var app: AppState
    @ObservedObject private var scanner: ScannerManager
    @StateObject private var local = ScanLocalState()

    public init(app: AppState) {
        self._app = ObservedObject(wrappedValue: app)
        self._scanner = ObservedObject(wrappedValue: app.scanner)
    }

    private let filmOptions: [(FilmTab, String)] = [
        (.c41, "C-41"),
        (.bw, "B&W"),
        (.slide, "Slide"),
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
                    if !scanner.scanFilm.isGrey {
                        scanner.scanFilm = .bw
                        scanner.scanIr = false
                    }
                case .slide:
                    scanner.scanFilm = .slide
                    scanner.scanIr = true
                }
            }
        )
    }

    private var scratchRemovalBinding: Binding<Bool> {
        Binding(
            get: { scanner.scanFilm == .bw ? false : scanner.scanIr },
            set: { enabled in
                if scanner.scanFilm.isGrey {
                    scanner.scanFilm = enabled ? .bwc41 : .bw
                    scanner.scanIr = enabled
                } else {
                    scanner.scanIr = enabled
                }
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

    private var liveRollNameValidationError: String? {
        let trimmed = scanner.scanRollName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            _ = try RollFolderNaming.validateScanRollName(trimmed)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private var nextScanDestinationPreview: ScanDestinationPreview {
        let workDir = app.settings.resolvedWorkDir
        let trimmed = scanner.scanRollName.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = ScanLocalState.RequestKey(
            workDirPath: workDir.standardizedFileURL.path,
            film: scanner.scanFilm,
            trimmedRollName: trimmed
        )
        if let cached = local.cachedDestinationPreview, local.cachedRequestKey == key {
            return cached
        }
        let fallbackSeq = local.lastSequentialNumber
        if let err = liveRollNameValidationError {
            return ScanDestinationPreview(
                nextSequentialNumber: fallbackSeq,
                folderURL: nil,
                rawURL: nil,
                folderName: "",
                collidedFrom: nil,
                validationError: err
            )
        }
        let folderName = trimmed.isEmpty ? fallbackSeq : trimmed
        let folderURL = workDir.appendingPathComponent(folderName)
        let rawURL = folderURL.appendingPathComponent(ScannerManager.rawFilename(film: scanner.scanFilm, base: 16))
        return ScanDestinationPreview(
            nextSequentialNumber: fallbackSeq,
            folderURL: folderURL,
            rawURL: rawURL,
            folderName: folderName,
            collidedFrom: nil,
            validationError: nil
        )
    }

    private func refreshNextScanDestinationPreview(debounceSeconds: TimeInterval = 0.0) {
        local.scheduleDestinationPreviewRefresh(
            workDir: app.settings.resolvedWorkDir,
            film: scanner.scanFilm,
            rollName: scanner.scanRollName,
            debounceSeconds: debounceSeconds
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

    private var stopButtonLabel: String {
        switch scanner.operation {
        case .calibrating: return "Stop Calibration"
        case .ejecting: return "Stop Eject"
        default: return "Stop Scan"
        }
    }

    private var canStopActiveOperation: Bool {
        switch scanner.operation {
        case .scanning, .calibrating, .ejecting: return true
        default: return false
        }
    }

    private var statusLooksLikeError: Bool {
        let lower = scanner.statusText.lowercased()
        return lower.contains("failed") || lower.contains("error") || lower.contains("aborted") || lower.contains("no eeprom")
    }

    private func traceModeBanner(_ mode: ScannerTraceMode) -> some View {
        let iconName: String
        let fg: Color
        let textFg: Color
        let border: Color
        switch mode {
        case .recording:
            iconName = "record.circle.fill"
            fg = palette.dangerText
            textFg = palette.dangerText
            border = palette.danger
        case .failed:
            iconName = "exclamationmark.triangle.fill"
            fg = palette.dangerText
            textFg = palette.dangerText
            border = palette.danger
        case .replaying:
            iconName = "play.circle.fill"
            fg = palette.ink
            textFg = palette.ink
            border = palette.border
        }
        return HStack(spacing: 10) {
            Image(systemName: iconName)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(fg)
            Text(mode.description)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(textFg)
                .lineLimit(2)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.surface)
        .overlay(RoundedRectangle(cornerRadius: BrutalTheme.radius).stroke(border, lineWidth: BrutalTheme.borderWidth))
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let traceMode = scanner.transport.traceMode {
                    traceModeBanner(traceMode)
                }

                if case .disconnected = scanner.presence {
                    disconnectedBanner
                } else if case .cold = scanner.presence {
                    firmwareCard(title: "Scanner Bootloader Detected — Firmware Required", isForeign: false)
                } else if case .warm(_, _, _, _, true) = scanner.presence {
                    firmwareCard(title: "Foreign Firmware Detected — Reload Recommended", isForeign: true)
                }

                if statusLooksLikeError {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(palette.dangerText)
                        Text(scanner.statusText)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(palette.dangerText)
                            .lineLimit(3)
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(palette.surface)
                    .overlay(RoundedRectangle(cornerRadius: BrutalTheme.radius).stroke(palette.danger, lineWidth: BrutalTheme.borderWidth))
                }

                BrutalCard("Scan Settings & Controls") {
                    let configLocked = scanner.hasActiveHardwareOperation
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("FILM TYPE")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(palette.ink)
                            Spacer()
                            Text("MAX RES · BASE 16 (2000px)")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(palette.muted)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(palette.surface2)
                                .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
                                .help("Native maximum optical resolution on Pakon F-135+ (Base 16, 2000×3000px)")
                        }
                        BrutalSegmentedControl(options: filmOptions, selection: filmTabBinding)
                            .disabled(configLocked)
                    }
                    .frame(maxWidth: .infinity)

                    let isBW = scanner.scanFilm.isGrey
                    HStack(alignment: .center, spacing: 20) {
                        BrutalCheckbox(
                            isBW ? "Scratch Removal (C-41 B&W only)" : "Scratch Removal",
                            isOn: scratchRemovalBinding
                        )
                        .help(isBW
                            ? "Enable IR dust & scratch removal for chromogenic C-41 B&W films (e.g. Ilford XP2). Leave off for traditional silver B&W."
                            : "Capture infrared channel for Digital ICE dust & scratch removal")
                        BrutalCheckbox("Strip Mode (cut film)", isOn: $scanner.scanStrips)
                            .help("Pause between cut film strips instead of expecting a single uncut roll")
                        BrutalCheckbox("Force Calibration", isOn: $scanner.scanRecalibrate)
                            .help("Discard cached lamp/channel calibration and run a fresh calibration before scanning")
                        BrutalCheckbox("Skip Lamp Warmup", isOn: $scanner.scanIgnoreLamp)
                            .help("Warning: bypasses lamp stabilization and lamp-fault safety checks. Use only when the lamp is already warmed.")
                    }
                    .disabled(configLocked)
                    .opacity(configLocked ? 0.65 : 1.0)
                    .padding(.vertical, 4)

                    let isWriting = scanner.operation == .scanning
                    let destPreview = nextScanDestinationPreview
                    let effectiveValidationError = liveRollNameValidationError ?? destPreview.validationError
                    let hasCustomRollName = !scanner.scanRollName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                    HStack(spacing: 14) {
                        BrutalCheckbox("Stay in Scan (Batch Mode)", isOn: stayInScanBinding)
                            .help("Stay on the Scan screen after each roll finishes so you can immediately scan another roll")

                        HStack(spacing: 6) {
                            Text("ROLL # / NAME")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(palette.muted)
                            BrutalTextField("Auto (\(destPreview.nextSequentialNumber))", text: $scanner.scanRollName)
                                .frame(width: 210)
                                .disabled(configLocked)
                            if hasCustomRollName && !configLocked {
                                Button {
                                    scanner.scanRollName = ""
                                } label: {
                                    Text("Auto")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(palette.ink)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 4)
                                        .background(palette.surface2)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 3)
                                                .stroke(palette.border, lineWidth: 1)
                                        )
                                }
                                .buttonStyle(.plain)
                                .help("Reset to next sequential roll number (\(destPreview.nextSequentialNumber))")
                            }
                        }
                        .opacity(configLocked ? 0.65 : 1.0)
                        .help("Roll folder inside Work Folder. Leave blank for auto-numbering (\(destPreview.nextSequentialNumber)), type a roll number (e.g. 000042), or name the roll (e.g. portra-tokyo).")

                        Spacer()

                        audioCuesToggleButton
                    }

                    if !isWriting {
                        if let err = effectiveValidationError {
                            Text(err)
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundColor(palette.dangerText)
                                .lineLimit(2)
                        } else if let collided = destPreview.collidedFrom {
                            Text("\"\(collided)\" already exists — will save into \"\(destPreview.folderName)\"")
                                .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                                .foregroundColor(palette.warn)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    let displayedPath = isWriting
                        ? (scanner.activeScanURL?.path ?? destPreview.rawURL?.path ?? "")
                        : (destPreview.rawURL?.path ?? "")
                    let pathHasError = !isWriting && effectiveValidationError != nil
                    let pathErrorPlaceholder = liveRollNameValidationError != nil ? "Fix roll name above" : "Fix work folder"
                    HStack(spacing: 8) {
                        Text(isWriting ? "WRITING" : "NEXT FILE")
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.muted)
                        Text(pathHasError ? pathErrorPlaceholder : displayedPath)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(pathHasError ? palette.dangerText : (app.workDirExists ? palette.ink : palette.warn))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help(pathHasError ? (effectiveValidationError ?? "Invalid roll name") : displayedPath)
                        if !app.workDirExists {
                            Button {
                                let initial = app.workDirExists ? app.settings.resolvedWorkDir : nil
                                if let u = MacPlatformServices.pickDirectory(initialDirectory: initial, canCreateDirectories: true) {
                                    app.setWorkDir(u)
                                }
                            } label: {
                                Text("FOLDER MISSING · Change…")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundColor(palette.warn)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 2)
                                    .background(palette.surface)
                                    .overlay(Rectangle().stroke(palette.warn, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .help("Choose an available Work Folder")
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(palette.surface2)
                    .overlay(Rectangle().stroke(pathHasError ? palette.danger : (app.workDirExists ? palette.tab : palette.warn), lineWidth: 1))

                    HStack(spacing: 10) {
                        let scanning = scanner.operation == .scanning
                        let busy = scanner.hasActiveHardwareOperation
                        let warm = scanner.presence.isWarm
                        let needsEeprom: Bool = {
                            if case .unavailable = scanner.calibrationStatus { return true }
                            return false
                        }()
                        let invalidRollName = effectiveValidationError != nil

                        BrutalButton(scanning ? "Scanning…" : "Start Scan", kind: .primary, disabled: !warm || busy || needsEeprom || invalidRollName) {
                            let effectiveIr = (scanner.scanFilm == .bw) ? false : scanner.scanIr
                            if scanner.scanFilm == .bw && scanner.scanIr {
                                scanner.scanIr = false
                            }
                            app.settings.lastFilm = scanner.scanFilm.name
                            app.settings.lastBase = 16
                            app.settings.lastIce = effectiveIr
                            app.saveSettings()
                            app.lastCompletedScanURL = nil
                            let trimmedRoll = scanner.scanRollName.trimmingCharacters(in: .whitespacesAndNewlines)
                            scanner.startScan(
                                film: scanner.scanFilm,
                                base: 16,
                                ir: effectiveIr,
                                strips: scanner.scanStrips,
                                recalibrate: scanner.scanRecalibrate,
                                ignoreLamp: scanner.scanIgnoreLamp,
                                rollName: trimmedRoll.isEmpty ? nil : trimmedRoll
                            ) { savedURL in
                                app.completeScan(savedURL)
                            }
                        }
                        .help(needsEeprom
                            ? "Click Read EEPROM first to archive scanner calibration data"
                            : (invalidRollName ? (effectiveValidationError ?? "Fix roll name above") : "Begin scanning film into roll folder inside Work Folder"))

                        BrutalButton(stopButtonLabel, kind: .danger, disabled: !canStopActiveOperation) {
                            scanner.stopActiveOperation()
                        }
                        .help(busy && !canStopActiveOperation ? "Firmware and EEPROM transfers cannot be safely interrupted" : "Safely stop the active scanner operation")

                        BrutalButton("Eject Film", kind: .normal, disabled: !warm || busy || needsEeprom) {
                            scanner.ejectFilm()
                        }
                        .help("Feed film out of the scanner transport")

                        BrutalButton("Calibrate", kind: .normal, disabled: !warm || busy || needsEeprom) {
                            let effectiveIr = (scanner.scanFilm == .bw) ? false : scanner.scanIr
                            scanner.calibrate(
                                film: scanner.scanFilm,
                                base: 16,
                                ir: effectiveIr,
                                ignoreLamp: scanner.scanIgnoreLamp
                            )
                        }
                        .help("Run a fresh lamp and channel gain calibration for the selected film type")

                        BrutalButton("Read EEPROM", kind: .normal, disabled: !warm || busy) {
                            scanner.readEEPROM()
                        }
                        .help("Read and archive scanner optical EEPROM calibration data")

                        Spacer()

                        if !statusLooksLikeError {
                            Text(scanner.statusText)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(palette.muted)
                                .lineLimit(1)
                        }
                    }
                }

                ScanTelemetryBar(
                    telemetry: scanner.telemetry,
                    scanStrips: scanner.scanStrips,
                    calibrationStatus: scanner.calibrationStatus,
                    isWarm: scanner.presence.isWarm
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
                                .foregroundColor(palette.muted)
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
                                            .foregroundColor(palette.muted)
                                    } else {
                                        ForEach(scanner.logLines) { line in
                                            Text(line.text)
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundColor(palette.ink)
                                                .textSelection(.enabled)
                                                .id(line.id)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(height: 160)
                            .padding(8)
                            .background(palette.surface2)
                            .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))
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
        .background(palette.paper)
        .onAppear {
            if scanner.operation == .idle {
                scanner.refreshCalibrationStatus()
            }
            refreshNextScanDestinationPreview()
        }
        .onChange(of: scanner.scanFilm) { _, _ in
            refreshNextScanDestinationPreview()
        }
        .onChange(of: app.settings.workDir) { _, _ in
            refreshNextScanDestinationPreview()
        }
        .onChange(of: scanner.scanRollName) { _, _ in
            refreshNextScanDestinationPreview(debounceSeconds: 0.15)
        }
        .onChange(of: scanner.lastScanURL) { _, _ in
            refreshNextScanDestinationPreview()
        }
        .onChange(of: scanner.operation) { _, _ in
            refreshNextScanDestinationPreview()
        }
        .onChange(of: app.recentRaws) { _, _ in
            refreshNextScanDestinationPreview()
        }
        .onChange(of: app.recentOrders) { _, _ in
            refreshNextScanDestinationPreview()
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
                    .foregroundColor(enabled ? palette.ink : palette.muted)
                Text(enabled ? "AUDIO CUES ON" : "AUDIO CUES OFF")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(enabled ? palette.ink : palette.muted)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(enabled ? palette.surface2 : palette.paper)
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(enabled ? palette.border : palette.tab, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .transaction { $0.animation = nil }
    }

    private func batchCompleteBanner(for url: URL) -> some View {
        let rollDisplay = app.rollDisplayName(for: url)
        return HStack(spacing: 10) {
            StatusDot(color: palette.ok)
            Text("Scan Complete: \(rollDisplay)")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundColor(palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            BrutalButton("Reveal in Finder", kind: .normal) {
                MacPlatformServices.revealInFinder(url)
            }
            BrutalButton("Open in Frames →", kind: .primary) {
                if app.roll.export.isExporting {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "Cancel Active Export?"
                    alert.informativeText = "An export is currently running. Opening \(rollDisplay) will cancel it."
                    alert.addButton(withTitle: "Cancel Export & Open")
                    alert.addButton(withTitle: "Keep Exporting")
                    guard alert.runModal() == .alertFirstButtonReturn else { return }
                }
                app.openRawAndProcess(url)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(palette.surface2)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(palette.ok, lineWidth: BrutalTheme.borderWidth)
        )
    }

    private var disconnectedBanner: some View {
        BrutalCard("No Scanner Connected") {
            HStack(spacing: 12) {
                StatusDot(color: palette.tab)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Connect a Pakon F-135 / F-135+ scanner over USB to begin scanning.")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(palette.ink)
                    Text("You can still open and grade existing .raw rolls from Home.")
                        .font(.system(size: 12))
                        .foregroundColor(palette.muted)
                }
                Spacer(minLength: 8)
                BrutalButton("Rescan USB", kind: .primary, disabled: scanner.hasActiveHardwareOperation) {
                    scanner.refreshDevices(verbose: true)
                }
            }
        }
    }

    @ViewBuilder
    private func firmwareCard(title: String, isForeign: Bool) -> some View {
        BrutalCard(isForeign ? "Warning" : "Bootloader Ready") {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(palette.warn)
            if isForeign {
                Text("Unplug or power-cycle the scanner so it re-enters bootloader mode (0F05:F235), then load firmware.")
                    .font(.system(size: 12))
                    .foregroundColor(palette.muted)
                HStack(spacing: 10) {
                    BrutalButton("Rescan USB", kind: .primary, disabled: scanner.hasActiveHardwareOperation) {
                        scanner.refreshDevices(verbose: true)
                    }
                }
            } else {
                Text("Loads bundled PknLdr.hex + Pakon7.hex or a custom .pakfw bundle over USB.")
                    .font(.system(size: 12))
                    .foregroundColor(palette.muted)
                if scanner.operation == .firmware {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(scanner.statusText)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(palette.ink)
                    }
                    .padding(.vertical, 2)
                }
                HStack(spacing: 10) {
                    BrutalButton("Load Bundled Firmware", kind: .primary, disabled: scanner.hasActiveHardwareOperation) {
                        scanner.loadDefaultFirmware()
                    }
                    BrutalButton("Load Custom .pakfw…", disabled: scanner.hasActiveHardwareOperation) {
                        let pakfwType = UTType(filenameExtension: "pakfw") ?? .data
                        if let u = MacPlatformServices.pickFile(allowedContentTypes: [pakfwType]) {
                            scanner.loadDefaultFirmware(pakfwURL: u)
                        }
                    }
                }
            }
        }
    }
}

private struct ScanTelemetryBar: View {
    @Environment(\.brutalPalette) private var palette
    @ObservedObject var telemetry: ScanTelemetryState
    let scanStrips: Bool
    let calibrationStatus: CalibrationCacheStatus
    let isWarm: Bool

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
                        .foregroundColor(palette.ink)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(palette.accent.opacity(0.28))
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(palette.border, lineWidth: 1)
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
            bg = palette.accent
            fg = palette.accentInk
            border = palette.border
        case .calibrating, .warmingLamp, .ejecting:
            bg = palette.ink
            fg = palette.paper
            border = palette.border
        case .idle:
            bg = palette.surface2
            fg = palette.muted
            border = palette.tab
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
                .foregroundColor(palette.muted)
            Text(value)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(palette.ink)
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
                dotColor = palette.warn
                bg = palette.accent.opacity(0.22)
                fg = palette.ink
                border = palette.border
            } else {
                dotColor = palette.ok
                bg = palette.ok.opacity(0.12)
                fg = palette.ink
                border = palette.ok
            }
        case .unavailable:
            if isWarm {
                dotColor = palette.warn
                bg = palette.surface2
                fg = palette.warn
                border = palette.warn
            } else {
                dotColor = palette.tab
                bg = palette.surface2
                fg = palette.muted
                border = palette.tab
            }
        case .missing:
            dotColor = palette.tab
            bg = palette.surface2
            fg = palette.muted
            border = palette.tab
        }

        return HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .overlay(Circle().stroke(palette.border, lineWidth: 1))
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
    @Environment(\.brutalPalette) private var palette
    @ObservedObject var livePreview: LivePreviewState
    let isScanning: Bool

    var body: some View {
        BrutalCard("Live Strip Preview") {
            if let cg = livePreview.image {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 0) {
                            Image(decorative: cg, scale: 1.0)
                                .interpolation(.high)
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
                .overlay(Rectangle().stroke(palette.border, lineWidth: 2))
            } else {
                ZStack {
                    Rectangle()
                        .fill(palette.surface2)
                        .frame(minHeight: 260, maxHeight: 300)
                    Text(isScanning ? "Waiting for film rows..." : "Live rolling strip appears here during scan")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(palette.muted)
                }
                .overlay(Rectangle().stroke(palette.border, lineWidth: 2))
            }
        }
    }
}
