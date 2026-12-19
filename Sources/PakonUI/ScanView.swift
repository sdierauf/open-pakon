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
    @Published var selectedFilm: FilmKind = .c41
    @Published var chromogenicBW: Bool = false
    @Published var irEnabled: Bool = true
    @Published var stripMode: Bool = false
    @Published var recalibrate: Bool = false
    @Published var ignoreLamp: Bool = false
    var didInitFromSettings = false
}

public struct ScanView: View {
    @ObservedObject var app: AppState
    @StateObject private var local = ScanLocalState()

    public init(app: AppState) {
        self.app = app
    }

    private let filmOptions: [(FilmTab, String)] = [
        (.c41, "C-41 Color"),
        (.bw, "B&W"),
        (.slide, "Slide (E-6)"),
    ]

    private var filmTabBinding: Binding<FilmTab> {
        Binding(
            get: { FilmTab(film: local.selectedFilm) },
            set: { tab in
                switch tab {
                case .c41:
                    local.selectedFilm = .c41
                    local.irEnabled = true
                case .bw:
                    local.selectedFilm = local.chromogenicBW ? .bwc41 : .bw
                    local.irEnabled = local.chromogenicBW
                case .slide:
                    local.selectedFilm = .slide
                    local.irEnabled = true
                }
            }
        )
    }

    private var chromogenicBinding: Binding<Bool> {
        Binding(
            get: { local.selectedFilm == .bwc41 },
            set: { isChromogenic in
                local.chromogenicBW = isChromogenic
                local.selectedFilm = isChromogenic ? .bwc41 : .bw
                local.irEnabled = isChromogenic
            }
        )
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if case .cold = app.scanner.presence {
                    firmwareCard(title: "Scanner Bootloader Detected — Firmware Required", isForeign: false)
                } else if case .warm(_, _, _, _, true) = app.scanner.presence {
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
                                .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1))
                        }
                        BrutalSegmentedControl(options: filmOptions, selection: filmTabBinding)
                        if local.selectedFilm.isGrey {
                            BrutalCheckbox("Chromogenic B&W (C-41 / XP2 — enables IR dust removal)", isOn: chromogenicBinding)
                                .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity)

                    HStack(spacing: 20) {
                        BrutalCheckbox("Infrared Dust Channel (IR)", isOn: $local.irEnabled)
                        BrutalCheckbox("Strip Mode (cut film)", isOn: $local.stripMode)
                        BrutalCheckbox("Force Calibration", isOn: $local.recalibrate)
                        BrutalCheckbox("Skip Lamp Warmup", isOn: $local.ignoreLamp)
                    }
                    .padding(.vertical, 4)

                    HStack(spacing: 10) {
                        let scanning = app.scanner.operation == .scanning
                        let busy = app.scanner.hasActiveHardwareOperation
                        let warm = app.scanner.presence.isWarm

                        BrutalButton(scanning ? "Scanning..." : "Start Scan", kind: .primary, disabled: !warm || busy) {
                            app.settings.lastFilm = local.selectedFilm.name
                            app.settings.lastBase = 16
                            app.settings.lastIce = local.irEnabled
                            app.saveSettings()
                            app.scanner.startScan(
                                film: local.selectedFilm,
                                base: 16,
                                ir: local.irEnabled,
                                strips: local.stripMode,
                                recalibrate: local.recalibrate,
                                ignoreLamp: local.ignoreLamp
                            ) { savedURL in
                                app.refreshWorkDirListings()
                                app.openRawAndProcess(savedURL)
                            }
                        }

                        BrutalButton("Stop Scan", kind: .danger, disabled: !busy) {
                            app.scanner.stopActiveOperation()
                        }

                        BrutalButton("Eject Film", kind: .normal, disabled: !warm || busy) {
                            app.scanner.ejectFilm()
                        }

                        BrutalButton("Calibrate", kind: .normal, disabled: !warm || busy) {
                            app.scanner.calibrate(
                                film: local.selectedFilm,
                                base: 16,
                                ir: local.irEnabled,
                                ignoreLamp: local.ignoreLamp
                            )
                        }

                        BrutalButton("Read EEPROM", kind: .normal, disabled: !warm || busy) {
                            app.scanner.readEEPROM()
                        }

                        Spacer()

                        Text(app.scanner.statusText)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                            .lineLimit(1)
                    }
                }

                BrutalCard("Live Strip Preview") {
                    if let cg = app.scanner.liveImage {
                        ScrollViewReader { proxy in
                            ScrollView(.horizontal) {
                                HStack(spacing: 0) {
                                    Image(decorative: cg, scale: 1.0)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .frame(height: 180)
                                    Color.clear
                                        .frame(width: 1, height: 180)
                                        .id("live-tail")
                                }
                            }
                            .onChange(of: app.scanner.liveSeq) { _, _ in
                                proxy.scrollTo("live-tail", anchor: .trailing)
                            }
                        }
                        .background(Color.black)
                        .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 2))
                    } else {
                        ZStack {
                            Rectangle().fill(BrutalTheme.surface2).frame(height: 150)
                            Text(app.scanner.operation == .scanning ? "Waiting for film rows..." : "Live rolling strip appears here during scan")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(BrutalTheme.muted)
                        }
                        .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 2))
                    }
                }

                BrutalCard {
                    HStack {
                        Text("HARDWARE LOG")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .tracking(0.8)
                            .foregroundColor(BrutalTheme.muted)
                        Spacer()
                        BrutalButton("Clear Log", kind: .ghost) { app.scanner.clearLogs() }
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if app.scanner.logs.isEmpty {
                                Text("No hardware messages yet.")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(BrutalTheme.muted)
                            } else {
                                ForEach(Array(app.scanner.logs.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(BrutalTheme.ink)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 160)
                    .padding(8)
                    .background(BrutalTheme.surface2)
                    .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1.5))
                }
            }
            .padding(20)
        }
        .background(BrutalTheme.paper)
        .onAppear {
            if !local.didInitFromSettings {
                local.selectedFilm = app.settings.filmKind
                local.chromogenicBW = (app.settings.filmKind == .bwc41)
                local.irEnabled = app.settings.lastIce
                local.didInitFromSettings = true
            }
        }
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
                BrutalButton("Load Bundled Firmware", kind: .primary, disabled: app.scanner.hasActiveHardwareOperation) {
                    app.scanner.loadDefaultFirmware()
                }
                BrutalButton("Load Custom .pakfw...") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let u = panel.url {
                        app.scanner.loadDefaultFirmware(pakfwURL: u)
                    }
                }
            }
        }
    }
}
