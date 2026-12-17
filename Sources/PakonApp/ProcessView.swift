import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonProto
import PakonImage

public struct ProcessView: View {
    @ObservedObject var app: AppState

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
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 24) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("FILM").font(.system(size: 11, weight: .bold, design: .monospaced))
                                Picker("Film", selection: Binding(get: { app.roll.film }, set: { app.roll.film = $0 })) {
                                    Text("C-41").tag(FilmKind.c41)
                                    Text("B&W").tag(FilmKind.bw)
                                    Text("B&W C-41").tag(FilmKind.bwc41)
                                    Text("Slide").tag(FilmKind.slide)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                Text("FRAME FORMAT").font(.system(size: 11, weight: .bold, design: .monospaced))
                                Picker("Format", selection: Binding(get: { app.roll.format }, set: { app.roll.format = $0 })) {
                                    Text("Full (24×36)").tag(FrameFormat.full)
                                    Text("Half (18×24)").tag(FrameFormat.half)
                                    Text("Panorama").tag(FrameFormat.pano)
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("COLOUR ENGINE").font(.system(size: 11, weight: .bold, design: .monospaced))
                            Picker("Engine", selection: Binding(get: { app.roll.engine }, set: { app.roll.engine = $0 })) {
                                ForEach(ColorEngineKind.allCases, id: \.self) { eng in
                                    Text(eng.displayName).tag(eng)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            Text(app.roll.engine.about)
                                .font(.system(size: 11))
                                .foregroundColor(BrutalTheme.muted)
                        }

                        Toggle("Digital ICE infrared dust & scratch removal", isOn: Binding(get: { app.roll.useICE }, set: { app.roll.useICE = $0 }))
                            .font(.system(size: 12))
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

                    HStack {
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
