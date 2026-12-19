import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonProto
import PakonImage

public struct ProcessView: View {
    private let app: AppState
    @ObservedObject private var roll: RollManager

    public init(app: AppState) {
        self.app = app
        self._roll = ObservedObject(wrappedValue: app.roll)
    }

    private let filmOptions: [(FilmKind, String)] = [
        (.c41, "C-41"),
        (.bw, "B&W"),
        (.bwc41, "B&W C-41"),
        (.slide, "Slide"),
    ]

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
                    let loadingDisabled = roll.isBusy || roll.isExporting
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(roll.openedURL?.path ?? "No roll selected")
                                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                .foregroundColor(roll.openedURL == nil ? BrutalTheme.muted : BrutalTheme.ink)
                            if let inf = roll.inferredFilm {
                                Text("Detected film signature: \(inf.name.uppercased())")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(BrutalTheme.ok)
                            } else if roll.isPlanarRoll {
                                Text("Planar RAW folder ready")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundColor(BrutalTheme.ok)
                            }
                        }
                        Spacer()
                        BrutalButton("Open .raw...", disabled: loadingDisabled) {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [UTType(filenameExtension: "raw") ?? .data]
                            panel.directoryURL = app.settings.resolvedWorkDir
                            if panel.runModal() == .OK, let u = panel.url {
                                roll.openRaw(u)
                            }
                        }
                        BrutalButton("Open planar folder...", disabled: loadingDisabled) {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.directoryURL = app.settings.resolvedWorkDir
                            if panel.runModal() == .OK, let u = panel.url {
                                roll.openPlanarFolder(u)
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
                                    selection: Binding(get: { roll.film }, set: { roll.film = $0 })
                                )
                            }
                            .frame(maxWidth: .infinity)

                            VStack(alignment: .leading, spacing: 6) {
                                Text("FRAME FORMAT")
                                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                                    .foregroundColor(BrutalTheme.ink)
                                BrutalSegmentedControl(
                                    options: formatOptions,
                                    selection: Binding(get: { roll.format }, set: { roll.format = $0 })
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
                                selection: Binding(get: { roll.engine }, set: { roll.engine = $0 })
                            )
                            Text(roll.engine.about)
                                .font(.system(size: 11))
                                .foregroundColor(BrutalTheme.muted)
                        }

                        BrutalCheckbox(
                            "Digital ICE infrared dust & scratch removal",
                            isOn: Binding(get: { roll.useICE }, set: { roll.useICE = $0 })
                        )
                    }
                }

                BrutalCard("Process Roll") {
                    if roll.isBusy {
                        BrutalProgressBar(fraction: roll.progressFraction, label: roll.progressStep)
                    } else if let err = roll.lastError {
                        Text(err)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundColor(BrutalTheme.danger)
                    }

                    HStack(spacing: 10) {
                        BrutalButton(roll.isBusy ? "Processing..." : "Process Roll", kind: .primary, disabled: roll.openedURL == nil || roll.isBusy) {
                            app.settings.lastFilm = roll.film.name
                            app.settings.lastFormat = roll.format.rawValue
                            app.settings.lastEngine = roll.engine.rawValue
                            app.settings.lastIce = roll.useICE
                            app.saveSettings()
                            roll.runPrescan {
                                if app.space == .process {
                                    app.space = .frames
                                }
                            }
                        }
                        if roll.meta != nil {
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
