import SwiftUI
import AppKit
import PakonCore
import PakonProto
import PakonImage

public enum AdjustViewMode: String, CaseIterable, Identifiable {
    case roll = "Roll"
    case four = "4"
    case two = "2"
    case one = "1"

    public var id: String { rawValue }
}

@MainActor
private final class AdjustLocalState: ObservableObject {
    @Published var viewMode: AdjustViewMode = .roll
    @Published var pageStart: Int = 0
}

public struct AdjustView: View {
    @ObservedObject var app: AppState
    @StateObject private var local = AdjustLocalState()

    private var frameCount: Int { app.roll.boxes.count }

    private var primaryEdit: FrameEdit {
        if let idx = app.roll.primarySelectedFrameIndex, idx < app.roll.frameEdits.count {
            return app.roll.frameEdits[idx]
        }
        return app.roll.frameEdits.first ?? FrameEdit()
    }

    public var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                topBar
                Divider().background(BrutalTheme.ink)
                stageArea
                Divider().background(BrutalTheme.ink)
                bottomHintBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().background(BrutalTheme.ink)

            inspectorSidebar
                .frame(width: 320)
                .background(BrutalTheme.surface2)
        }
        .background(BrutalTheme.paper)
        .onAppear {
            app.roll.ensurePreviewerReady()
        }
        .focusable()
        .onKeyPress(.leftArrow) {
            stepPrimarySelection(delta: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            stepPrimarySelection(delta: 1)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "aA")) { press in
            if press.modifiers.contains(.command) {
                app.roll.selectAllFrames()
                return .handled
            }
            return .ignored
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Text("VIEW")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(BrutalTheme.muted)

            Picker("View Mode", selection: $local.viewMode) {
                ForEach(AdjustViewMode.allCases) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 200)

            if local.viewMode != .roll && frameCount > perPageCount {
                HStack(spacing: 4) {
                    BrutalButton("◀", kind: .ghost, disabled: local.pageStart <= 0) {
                        local.pageStart = max(0, local.pageStart - perPageCount)
                    }
                    Text("\(local.pageStart + 1)…\(min(frameCount, local.pageStart + perPageCount)) / \(frameCount)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .frame(minWidth: 70)
                    BrutalButton("▶", kind: .ghost, disabled: local.pageStart + perPageCount >= frameCount) {
                        local.pageStart = min(max(0, frameCount - perPageCount), local.pageStart + perPageCount)
                    }
                }
            }

            Spacer()

            Text("\(app.roll.selectedFrameIndices.count) of \(frameCount) selected")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)

            BrutalButton("Select All", kind: .ghost) {
                app.roll.selectAllFrames()
            }

            holdOriginalButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(BrutalTheme.surface2)
    }

    private var holdOriginalButton: some View {
        Text(app.roll.showOriginal ? "SHOWING ORIGINAL" : "Hold: Original")
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundColor(BrutalTheme.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(app.roll.showOriginal ? BrutalTheme.accent : BrutalTheme.surface)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(BrutalTheme.ink, lineWidth: 2))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !app.roll.showOriginal {
                            app.roll.showOriginal = true
                            app.roll.refreshAllPreviews()
                        }
                    }
                    .onEnded { _ in
                        app.roll.showOriginal = false
                        app.roll.refreshAllPreviews()
                    }
            )
    }

    private var perPageCount: Int {
        switch local.viewMode {
        case .roll: return max(frameCount, 1)
        case .four: return 4
        case .two: return 2
        case .one: return 1
        }
    }

    private var visibleIndices: [Int] {
        guard frameCount > 0 else { return [] }
        switch local.viewMode {
        case .roll:
            return Array(0..<frameCount)
        case .one:
            let idx = min(max(0, app.roll.primarySelectedFrameIndex ?? local.pageStart), frameCount - 1)
            return [idx]
        case .two, .four:
            let start = min(max(0, local.pageStart), max(0, frameCount - 1))
            let end = min(frameCount, start + perPageCount)
            return Array(start..<end)
        }
    }

    private func gridLayout(for count: Int, in size: CGSize) -> (cols: Int, rows: Int) {
        switch local.viewMode {
        case .one: return (1, 1)
        case .two: return (2, 1)
        case .four: return (2, 2)
        case .roll:
            if count <= 1 { return (1, 1) }
            let aspect = max(0.5, size.width / max(size.height, 1))
            let cols = max(2, min(8, Int((sqrt(Double(count) * aspect)).rounded(.up))))
            let rows = max(1, (count + cols - 1) / cols)
            return (cols, rows)
        }
    }

    @ViewBuilder
    private var stageArea: some View {
        if frameCount == 0 {
            VStack(spacing: 12) {
                Text("No frames available.")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)
                BrutalButton("Go to Frames") { app.space = .frames }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if app.roll.isBusy {
            VStack(spacing: 12) {
                BrutalProgressBar(fraction: app.roll.progressFraction, label: app.roll.progressStep)
                    .frame(width: 320)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { geo in
                let indices = visibleIndices
                let layout = gridLayout(for: indices.count, in: geo.size)
                let spacing: CGFloat = local.viewMode == .roll ? 8 : 14
                let pad: CGFloat = 14
                let cellW = max(40, (geo.size.width - pad * 2 - spacing * CGFloat(layout.cols - 1)) / CGFloat(layout.cols))
                let cellH = max(40, (geo.size.height - pad * 2 - spacing * CGFloat(layout.rows - 1)) / CGFloat(layout.rows))

                VStack(spacing: spacing) {
                    ForEach(0..<layout.rows, id: \.self) { r in
                        HStack(spacing: spacing) {
                            ForEach(0..<layout.cols, id: \.self) { c in
                                let pos = r * layout.cols + c
                                if pos < indices.count {
                                    frameTile(index: indices[pos], width: cellW, height: cellH)
                                } else {
                                    Color.clear.frame(width: cellW, height: cellH)
                                }
                            }
                        }
                    }
                }
                .padding(pad)
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
    }

    private func frameTile(index i: Int, width: CGFloat, height: CGFloat) -> some View {
        let isSelected = app.roll.selectedFrameIndices.contains(i)
        let isPrimary = app.roll.primarySelectedFrameIndex == i
        let edit = i < app.roll.frameEdits.count ? app.roll.frameEdits[i] : FrameEdit()
        let cg = app.roll.adjustImages[i]

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(BrutalTheme.ink.opacity(0.08))

            if let cg {
                Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: width - 8, maxHeight: height - 24)
                    .opacity(edit.skip ? 0.32 : 1.0)
                    .frame(width: width, height: height)
            } else {
                ProgressView()
                    .frame(width: width, height: height)
            }

            HStack(spacing: 4) {
                Text("#\(i + 1)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(isPrimary ? BrutalTheme.accent : BrutalTheme.surface)
                    .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1))

                if edit.skip {
                    Text("SKIP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(BrutalTheme.danger)
                }
            }
            .padding(4)
        }
        .frame(width: width, height: height)
        .overlay(
            Rectangle()
                .stroke(isSelected ? BrutalTheme.accent : BrutalTheme.ink, lineWidth: isSelected ? 3 : 1.5)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            let flags = NSEvent.modifierFlags
            app.roll.selectFrame(index: i, shift: flags.contains(.shift), command: flags.contains(.command))
        }
    }

    private var inspectorSidebar: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    BrutalCard("Colour & Density", padding: 10) {
                        VStack(spacing: 8) {
                            tlxSlider(title: "RED / CYAN", value: primaryEdit.adjust.red, range: -500...500, step: 25, tint: .red) { v in
                                app.roll.applyEditToSelection { $0.adjust.red = v }
                            }
                            tlxSlider(title: "GREEN / MAGENTA", value: primaryEdit.adjust.green, range: -500...500, step: 25, tint: .green) { v in
                                app.roll.applyEditToSelection { $0.adjust.green = v }
                            }
                            tlxSlider(title: "BLUE / YELLOW", value: primaryEdit.adjust.blue, range: -500...500, step: 25, tint: .blue) { v in
                                app.roll.applyEditToSelection { $0.adjust.blue = v }
                            }
                            tlxSlider(title: "DENSITY", value: primaryEdit.adjust.brightness, range: -500...500, step: 25, tint: BrutalTheme.ink) { v in
                                app.roll.applyEditToSelection { $0.adjust.brightness = v }
                            }
                            tlxSlider(title: "CONTRAST", value: primaryEdit.adjust.contrast, range: -500...500, step: 25, tint: BrutalTheme.ink) { v in
                                app.roll.applyEditToSelection { $0.adjust.contrast = v }
                            }
                            tlxSlider(title: "SATURATION", value: primaryEdit.adjust.saturation, range: -5...5, step: 1, tint: BrutalTheme.warn) { v in
                                app.roll.applyEditToSelection { $0.adjust.saturation = v }
                            }
                        }
                    }

                    BrutalCard("Sharpness & B&W Tone", padding: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("SHARPNESS").font(.system(size: 10, weight: .bold, design: .monospaced))
                            Picker("Sharpness", selection: Binding(
                                get: { primaryEdit.adjust.sharpness },
                                set: { v in app.roll.applyEditToSelection { $0.adjust.sharpness = v } }
                            )) {
                                Text("Off").tag(Int32(0))
                                Text("Low").tag(Int32(67))
                                Text("Med").tag(Int32(133))
                                Text("High").tag(Int32(200))
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)

                            Text("B&W TONE").font(.system(size: 10, weight: .bold, design: .monospaced))
                            Picker("Tone", selection: Binding(
                                get: { primaryEdit.adjust.tone },
                                set: { v in app.roll.applyEditToSelection { $0.adjust.tone = v } }
                            )) {
                                Text("None").tag(Tone.none)
                                Text("Warm").tag(Tone.warm)
                                Text("Cold").tag(Tone.cold)
                                Text("Sepia").tag(Tone.sepia)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }
                    }

                    BrutalCard("Orient & Frame Options", padding: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                BrutalButton("↺ −90°", kind: .ghost) {
                                    app.roll.applyEditToSelection { $0.orient.rotate = ($0.orient.rotate + 270) % 360 }
                                }
                                BrutalButton("↻ +90°", kind: .ghost) {
                                    app.roll.applyEditToSelection { $0.orient.rotate = ($0.orient.rotate + 90) % 360 }
                                }
                                BrutalButton("Flip H", kind: primaryEdit.orient.flipH ? .primary : .ghost) {
                                    let next = !primaryEdit.orient.flipH
                                    app.roll.applyEditToSelection { $0.orient.flipH = next }
                                }
                                BrutalButton("Flip V", kind: primaryEdit.orient.flipV ? .primary : .ghost) {
                                    let next = !primaryEdit.orient.flipV
                                    app.roll.applyEditToSelection { $0.orient.flipV = next }
                                }
                            }

                            Toggle("Skip frame on export", isOn: Binding(
                                get: { primaryEdit.skip },
                                set: { v in app.roll.applyEditToSelection { $0.skip = v } }
                            ))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))

                            Toggle("Roll Colour Lock", isOn: Binding(
                                get: { app.roll.colourLock },
                                set: { v in
                                    app.settings.colourLock = v
                                    app.saveSettings()
                                    app.roll.setColourLock(v)
                                }
                            ))
                            .font(.system(size: 11, weight: .medium, design: .monospaced))

                            BrutalButton("Reset Selected Frame(s)", kind: .danger, disabled: app.roll.selectedFrameIndices.isEmpty) {
                                app.roll.resetSelectedEdits()
                            }
                        }
                    }
                }
                .padding(12)
            }

            Divider().background(BrutalTheme.ink)
            HStack {
                BrutalButton("← Frames") { app.space = .frames }
                Spacer()
                BrutalButton("Export →", kind: .primary) { app.space = .export }
            }
            .padding(12)
        }
    }

    private func tlxSlider(
        title: String,
        value: Int32,
        range: ClosedRange<Int32>,
        step: Int32,
        tint: Color,
        onCommit: @escaping (Int32) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)
                Spacer()
                Button("−") {
                    onCommit(max(range.lowerBound, value - step))
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                Text(value > 0 ? "+\(value)" : "\(value)")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .frame(width: 44, alignment: .center)
                Button("+") {
                    onCommit(min(range.upperBound, value + step))
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
            }

            Slider(
                value: Binding(
                    get: { Double(value) },
                    set: { raw in
                        let snapped = Int32((raw / Double(step)).rounded()) * step
                        let clamped = min(max(snapped, range.lowerBound), range.upperBound)
                        if clamped != value {
                            onCommit(clamped)
                        }
                    }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: Double(step)
            )
            .tint(tint)
        }
    }

    private var bottomHintBar: some View {
        HStack(spacing: 12) {
            KeyHintChip("Click", "Select")
            KeyHintChip("⇧ Click", "Range")
            KeyHintChip("⌘ Click", "Multi")
            KeyHintChip("⌘A", "All")
            KeyHintChip("← / →", "Step")
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(BrutalTheme.surface2)
    }

    private func stepPrimarySelection(delta: Int) {
        guard frameCount > 0 else { return }
        let cur = app.roll.primarySelectedFrameIndex ?? 0
        let next = min(max(0, cur + delta), frameCount - 1)
        app.roll.selectFrame(index: next, shift: false, command: false)
        if local.viewMode == .one {
            local.pageStart = next
        } else if next < local.pageStart || next >= local.pageStart + perPageCount {
            local.pageStart = (next / perPageCount) * perPageCount
        }
    }
}
