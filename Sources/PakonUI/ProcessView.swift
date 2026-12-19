import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonProto
import PakonImage

private enum ProcessFilmTab: Hashable {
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

public struct ProcessView: View {
    @ObservedObject var app: AppState

    public init(app: AppState) {
        self.app = app
    }

    private let filmOptions: [(ProcessFilmTab, String)] = [
        (.c41, "C-41"),
        (.bw, "B&W"),
        (.slide, "Slide"),
    ]

    private var filmTabBinding: Binding<ProcessFilmTab> {
        Binding(
            get: { ProcessFilmTab(film: app.roll.film) },
            set: { tab in
                switch tab {
                case .c41:
                    app.roll.film = .c41
                case .bw:
                    if !app.roll.film.isGrey {
                        app.roll.film = .bw
                        app.roll.useICE = false
                    }
                case .slide:
                    app.roll.film = .slide
                }
            }
        )
    }

    private let formatOptions: [(FrameFormat, String)] = [
        (.full, "Full (24×36)"),
        (.half, "Half (18×24)"),
        (.pano, "Panorama"),
    ]

    private var engineOptions: [(ColorEngineKind, String)] {
        ColorEngineKind.allCases.map { ($0, $0.displayName) }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BrutalCard("Source Roll") {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(app.roll.openedURL?.path ?? "No roll selected")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundColor(app.roll.openedURL == nil ? BrutalTheme.muted : BrutalTheme.ink)
                            if let inf = app.roll.inferredFilm {
                                Text("Detected film signature: \(inf.name.uppercased())")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(BrutalTheme.ok)
                            } else if app.roll.isPlanarRoll {
                                Text("Planar RAW folder ready")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(BrutalTheme.ok)
                            }
                        }
                        Spacer()
                        BrutalButton("Open .raw...") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [UTType(filenameExtension: "raw") ?? .data]
                            panel.directoryURL = app.settings.resolvedWorkDir
                            if panel.runModal() == .OK, let u = panel.url {
                                app.roll.openRaw(u)
                            }
                        }
                        BrutalButton("Open planar folder...") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.directoryURL = app.settings.resolvedWorkDir
                            if panel.runModal() == .OK, let u = panel.url {
                                app.roll.openPlanarFolder(u)
                            }
                        }
                    }
                }

                BrutalCard("Decode & Colour Options") {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .top, spacing: 20) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("FILM")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(BrutalTheme.ink)
                                BrutalSegmentedControl(
                                    options: filmOptions,
                                    selection: filmTabBinding
                                )
                                if app.roll.film.isGrey {
                                    BrutalCheckbox(
                                        "Chromogenic (C-41 / XP2)",
                                        isOn: Binding(
                                            get: { app.roll.film == .bwc41 },
                                            set: { isChromogenic in
                                                app.roll.film = isChromogenic ? .bwc41 : .bw
                                                app.roll.useICE = isChromogenic
                                            }
                                        )
                                    )
                                    .padding(.top, 2)
                                }
                            }
                            .frame(maxWidth: .infinity)

                            VStack(alignment: .leading, spacing: 6) {
                                Text("FRAME FORMAT")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(BrutalTheme.ink)
                                BrutalSegmentedControl(
                                    options: formatOptions,
                                    selection: Binding(get: { app.roll.format }, set: { app.roll.format = $0 })
                                )
                            }
                            .frame(maxWidth: .infinity)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("COLOUR ENGINE")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                            BrutalSegmentedControl(
                                options: engineOptions,
                                selection: Binding(get: { app.roll.engine }, set: { app.roll.engine = $0 })
                            )
                            Text(app.roll.engine.about)
                                .font(.system(size: 11))
                                .foregroundColor(BrutalTheme.muted)
                        }

                        BrutalCheckbox(
                            "Digital ICE infrared dust & scratch removal",
                            isOn: Binding(get: { app.roll.useICE }, set: { app.roll.useICE = $0 })
                        )
                    }
                }

                BrutalCard("Process Roll") {
                    if app.roll.isBusy {
                        BrutalProgressBar(fraction: app.roll.progressFraction, label: app.roll.progressStep)
                    } else if let err = app.roll.lastError {
                        Text(err)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(BrutalTheme.danger)
                    }

                    HStack(spacing: 10) {
                        BrutalButton(app.roll.isBusy ? "Processing..." : "Process Roll", kind: .primary, disabled: app.roll.openedURL == nil || app.roll.isBusy) {
                            app.settings.lastFilm = app.roll.film.name
                            app.settings.lastFormat = app.roll.format.rawValue
                            app.settings.lastEngine = app.roll.engine.rawValue
                            app.settings.lastIce = app.roll.useICE
                            app.saveSettings()
                            app.roll.runPrescan {
                                app.space = .frames
                            }
                        }
                        if app.roll.meta != nil {
                            BrutalButton("Go to Frames →") { app.space = .frames }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(BrutalTheme.paper)
    }
}
