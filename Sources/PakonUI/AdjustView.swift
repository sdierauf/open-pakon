import SwiftUI
import AppKit
import PakonCore
import PakonProto
import PakonImage

public enum AdjustShortcut {
    public static let handledCharacters = CharacterSet(charactersIn: "qQwWeErRtTyYaAsSdDfFgGhH[]mMvV")

    public static func handles(_ key: String) -> Bool {
        switch key.lowercased() {
        case "q", "a", "w", "s", "e", "d", "r", "f", "t", "g", "y", "h", "[", "]", "m", "v":
            return true
        default:
            return false
        }
    }

    @discardableResult
    public static func applyKey(_ key: String, to edit: inout FrameEdit) -> Bool {
        switch key.lowercased() {
        case "q": edit.adjust.red = min(edit.adjust.red + 25, 500); return true
        case "a": edit.adjust.red = max(edit.adjust.red - 25, -500); return true
        case "w": edit.adjust.green = min(edit.adjust.green + 25, 500); return true
        case "s": edit.adjust.green = max(edit.adjust.green - 25, -500); return true
        case "e": edit.adjust.blue = min(edit.adjust.blue + 25, 500); return true
        case "d": edit.adjust.blue = max(edit.adjust.blue - 25, -500); return true
        case "r": edit.adjust.brightness = min(edit.adjust.brightness + 25, 500); return true
        case "f": edit.adjust.brightness = max(edit.adjust.brightness - 25, -500); return true
        case "t": edit.adjust.contrast = min(edit.adjust.contrast + 25, 500); return true
        case "g": edit.adjust.contrast = max(edit.adjust.contrast - 25, -500); return true
        case "y": edit.adjust.saturation = min(edit.adjust.saturation + 1, 5); return true
        case "h": edit.adjust.saturation = max(edit.adjust.saturation - 1, -5); return true
        case "[": edit.orient.rotate = (edit.orient.rotate + 270) % 360; return true
        case "]": edit.orient.rotate = (edit.orient.rotate + 90) % 360; return true
        case "m": edit.orient.flipH.toggle(); return true
        case "v": edit.orient.flipV.toggle(); return true
        default: return false
        }
    }
}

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
    var isScrubbing: Bool = false
}

private struct FrameTileView: View, Equatable {
    let index: Int
    let image: CGImage?
    let isSelected: Bool
    let isPrimary: Bool
    let isSkipped: Bool
    let width: CGFloat
    let height: CGFloat
    let onTap: () -> Void

    static func == (lhs: FrameTileView, rhs: FrameTileView) -> Bool {
        lhs.index == rhs.index
            && lhs.image === rhs.image
            && lhs.isSelected == rhs.isSelected
            && lhs.isPrimary == rhs.isPrimary
            && lhs.isSkipped == rhs.isSkipped
            && lhs.width == rhs.width
            && lhs.height == rhs.height
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(BrutalTheme.ink.opacity(0.08))

            if let cg = image {
                Image(decorative: cg, scale: 1.0)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: width - 8, maxHeight: height - 24)
                    .opacity(isSkipped ? 0.32 : 1.0)
                    .frame(width: width, height: height)
            } else {
                ProgressView()
                    .frame(width: width, height: height)
            }

            HStack(spacing: 4) {
                Text("#\(index + 1)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(isPrimary ? BrutalTheme.accent : BrutalTheme.surface)
                    .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1))

                if isSkipped {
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
        .onTapGesture(perform: onTap)
    }
}

public struct AdjustView: View {
    private let app: AppState
    @ObservedObject private var roll: RollManager
    @StateObject private var local = AdjustLocalState()
    @FocusState private var canvasFocused: Bool
    @GestureState private var isHoldingOriginal: Bool = false

    public init(app: AppState) {
        self.app = app
        self._roll = ObservedObject(wrappedValue: app.roll)
    }

    private var frameCount: Int { roll.boxes.count }

    private var primaryEdit: FrameEdit {
        if let idx = roll.primarySelectedFrameIndex, idx < roll.frameEdits.count {
            return roll.frameEdits[idx]
        }
        return roll.frameEdits.first ?? FrameEdit()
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
            canvasFocused = true
            roll.preferBigSinglePreview = (local.viewMode == .one) && !local.isScrubbing
            roll.ensurePreviewerReady()
        }
        .onDisappear {
            local.isScrubbing = false
            roll.preferBigSinglePreview = false
            if roll.showOriginal {
                roll.setShowOriginal(false)
            }
        }
        .onChange(of: local.viewMode) { _, newMode in
            snapPageStart(to: roll.primarySelectedFrameIndex)
            let wantBig = (newMode == .one) && !local.isScrubbing
            roll.preferBigSinglePreview = wantBig
            if wantBig {
                roll.refreshSelectedPreviews(preferBig: true)
            }
        }
        .onChange(of: roll.primarySelectedFrameIndex) { _, newIdx in
            snapPageStart(to: newIdx)
            if local.viewMode == .one && !local.isScrubbing {
                roll.preferBigSinglePreview = true
                roll.refreshSelectedPreviews(preferBig: true)
            }
        }
        .onChange(of: isHoldingOriginal) { _, holding in
            roll.setShowOriginal(holding)
        }
        .focusable()
        .focused($canvasFocused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) {
            stepPrimarySelection(delta: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            stepPrimarySelection(delta: 1)
            return .handled
        }
        .onKeyPress(characters: AdjustShortcut.handledCharacters) { press in
            let ch = press.characters.lowercased()
            if press.modifiers.contains(.command) {
                if ch == "a" {
                    roll.selectAllFrames()
                    return .handled
                }
                return .ignored
            }
            if press.modifiers.contains(.control) || press.modifiers.contains(.option) {
                return .ignored
            }
            guard !roll.selectedFrameIndices.isEmpty, AdjustShortcut.handles(ch) else {
                return .ignored
            }
            roll.applyEditToSelection { edit in
                _ = AdjustShortcut.applyKey(ch, to: &edit)
            }
            return .handled
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Text("VIEW")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(BrutalTheme.muted)

            BrutalSegmentedControl(
                options: AdjustViewMode.allCases.map { ($0, $0.rawValue) },
                selection: $local.viewMode,
                compact: true
            )
            .frame(width: 210)

            if local.viewMode != .roll && frameCount > perPageCount {
                let canPrev = local.viewMode == .one
                    ? (roll.primarySelectedFrameIndex ?? local.pageStart) > 0
                    : local.pageStart > 0
                let canNext = local.viewMode == .one
                    ? (roll.primarySelectedFrameIndex ?? local.pageStart) + 1 < frameCount
                    : local.pageStart + perPageCount < frameCount
                HStack(spacing: 4) {
                    BrutalButton("◀", kind: .ghost, disabled: !canPrev) {
                        if local.viewMode == .one {
                            stepPrimarySelection(delta: -1)
                        } else {
                            local.pageStart = max(0, local.pageStart - perPageCount)
                        }
                    }
                    Text(
                        local.viewMode == .one
                            ? "\(local.pageStart + 1) / \(frameCount)"
                            : "\(local.pageStart + 1)…\(min(frameCount, local.pageStart + perPageCount)) / \(frameCount)"
                    )
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .frame(minWidth: 70)
                    BrutalButton("▶", kind: .ghost, disabled: !canNext) {
                        if local.viewMode == .one {
                            stepPrimarySelection(delta: 1)
                        } else {
                            local.pageStart = min(max(0, frameCount - perPageCount), local.pageStart + perPageCount)
                        }
                    }
                }
            }

            Spacer()

            Text("\(roll.selectedFrameIndices.count) of \(frameCount) selected")
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)

            BrutalButton("Select All", kind: .ghost) {
                roll.selectAllFrames()
            }
            .keyboardShortcut("a", modifiers: .command)

            holdOriginalButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(BrutalTheme.surface2)
    }

    private var holdOriginalButton: some View {
        Text(roll.showOriginal ? "SHOWING ORIGINAL" : "Hold: Original")
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundColor(BrutalTheme.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(roll.showOriginal ? BrutalTheme.accent : BrutalTheme.surface)
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(BrutalTheme.ink, lineWidth: 2))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isHoldingOriginal) { _, state, _ in
                        state = true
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
            let idx = min(max(0, roll.primarySelectedFrameIndex ?? local.pageStart), frameCount - 1)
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
        } else if roll.isBusy {
            VStack(spacing: 12) {
                BrutalProgressBar(fraction: roll.progressFraction, label: roll.progressStep)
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
                                    let idx = indices[pos]
                                    let edit = idx < roll.frameEdits.count ? roll.frameEdits[idx] : FrameEdit()
                                    FrameTileView(
                                        index: idx,
                                        image: roll.displayImage(for: idx),
                                        isSelected: roll.selectedFrameIndices.contains(idx),
                                        isPrimary: roll.primarySelectedFrameIndex == idx,
                                        isSkipped: edit.skip,
                                        width: cellW,
                                        height: cellH
                                    ) {
                                        let flags = NSEvent.modifierFlags
                                        roll.selectFrame(index: idx, shift: flags.contains(.shift), command: flags.contains(.command))
                                        canvasFocused = true
                                    }
                                    .equatable()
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

    private var inspectorSidebar: some View {
        let noSelection = roll.selectedFrameIndices.isEmpty
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    BrutalCard("Colour & Density", padding: 10) {
                        VStack(spacing: 8) {
                            tlxSlider(title: "RED / CYAN", shortcut: "q/a", value: primaryEdit.adjust.red, range: -500...500, step: 25, tint: .red) { v in
                                roll.applyEditToSelection { $0.adjust.red = v }
                            }
                            tlxSlider(title: "GREEN / MAGENTA", shortcut: "w/s", value: primaryEdit.adjust.green, range: -500...500, step: 25, tint: .green) { v in
                                roll.applyEditToSelection { $0.adjust.green = v }
                            }
                            tlxSlider(title: "BLUE / YELLOW", shortcut: "e/d", value: primaryEdit.adjust.blue, range: -500...500, step: 25, tint: .blue) { v in
                                roll.applyEditToSelection { $0.adjust.blue = v }
                            }
                            tlxSlider(title: "DENSITY", shortcut: "r/f", value: primaryEdit.adjust.brightness, range: -500...500, step: 25, tint: BrutalTheme.ink) { v in
                                roll.applyEditToSelection { $0.adjust.brightness = v }
                            }
                            tlxSlider(title: "CONTRAST", shortcut: "t/g", value: primaryEdit.adjust.contrast, range: -500...500, step: 25, tint: BrutalTheme.ink) { v in
                                roll.applyEditToSelection { $0.adjust.contrast = v }
                            }
                            tlxSlider(title: "SATURATION", shortcut: "y/h", value: primaryEdit.adjust.saturation, range: -5...5, step: 1, tint: BrutalTheme.warn) { v in
                                roll.applyEditToSelection { $0.adjust.saturation = v }
                            }
                        }
                    }
                    .disabled(noSelection)
                    .opacity(noSelection ? 0.55 : 1.0)

                    BrutalCard(roll.film.isGrey ? "Sharpness & B&W Tone" : "Sharpness", padding: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            if roll.film.isGrey {
                                Text("SHARPNESS")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(BrutalTheme.ink)
                            }
                            BrutalSegmentedControl(
                                options: [(Int32(0), "Off"), (Int32(67), "Low"), (Int32(133), "Med"), (Int32(200), "High")],
                                selection: Binding(
                                    get: { primaryEdit.adjust.sharpness },
                                    set: { v in roll.applyEditToSelection { $0.adjust.sharpness = v } }
                                ),
                                compact: true
                            )
                            Text("Applies to rendered and Raw DNG exports")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(BrutalTheme.muted)

                            if roll.film.isGrey {
                                Text("B&W TONE")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(BrutalTheme.ink)
                                BrutalSegmentedControl(
                                    options: [(Tone.none, "None"), (Tone.warm, "Warm"), (Tone.cold, "Cold"), (Tone.sepia, "Sepia")],
                                    selection: Binding(
                                        get: { primaryEdit.adjust.tone },
                                        set: { v in roll.applyEditToSelection { $0.adjust.tone = v } }
                                    ),
                                    compact: true
                                )
                            }
                        }
                    }
                    .disabled(noSelection)
                    .opacity(noSelection ? 0.55 : 1.0)

                    BrutalCard("Orientation", padding: 10) {
                        VStack(spacing: 6) {
                            HStack(spacing: 6) {
                                orientButton("↺ −90°", shortcut: "[", disabled: noSelection) {
                                    roll.applyEditToSelection { $0.orient.rotate = ($0.orient.rotate + 270) % 360 }
                                }
                                orientButton("↻ +90°", shortcut: "]", disabled: noSelection) {
                                    roll.applyEditToSelection { $0.orient.rotate = ($0.orient.rotate + 90) % 360 }
                                }
                            }
                            HStack(spacing: 6) {
                                orientButton("Flip H", shortcut: "m", active: primaryEdit.orient.flipH, disabled: noSelection) {
                                    let next = !primaryEdit.orient.flipH
                                    roll.applyEditToSelection { $0.orient.flipH = next }
                                }
                                orientButton("Flip V", shortcut: "v", active: primaryEdit.orient.flipV, disabled: noSelection) {
                                    let next = !primaryEdit.orient.flipV
                                    roll.applyEditToSelection { $0.orient.flipV = next }
                                }
                            }
                        }
                    }
                    .opacity(noSelection ? 0.55 : 1.0)

                    BrutalCard("Frame Options", padding: 10) {
                        VStack(alignment: .leading, spacing: 8) {
                            BrutalCheckbox("Skip frame on export", isOn: Binding(
                                get: { primaryEdit.skip },
                                set: { v in roll.setSkipForSelection(v) }
                            ))
                            .disabled(noSelection)
                            .opacity(noSelection ? 0.55 : 1.0)

                            BrutalCheckbox("Roll Colour Lock", isOn: Binding(
                                get: { roll.colourLock },
                                set: { v in
                                    app.settings.colourLock = v
                                    app.saveSettings()
                                    roll.setColourLock(v)
                                }
                            ))

                            BrutalButton("Reset Selected Frame(s)", kind: .danger, disabled: noSelection) {
                                roll.resetSelectedEdits()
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

    private func orientButton(
        _ label: String,
        shortcut: String,
        active: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                Text("(\(shortcut))")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(BrutalButtonStyle(kind: active ? .primary : .ghost, disabled: disabled))
        .disabled(disabled)
    }

    private func tlxSlider(
        title: String,
        shortcut: String? = nil,
        value: Int32,
        range: ClosedRange<Int32>,
        step: Int32,
        tint: Color,
        onCommit: @escaping (Int32) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                HStack(spacing: 4) {
                    Text(title)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                    if let shortcut {
                        Text("(\(shortcut))")
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted.opacity(0.75))
                    }
                }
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
                step: Double(step),
                onEditingChanged: { editing in
                    local.isScrubbing = editing
                    roll.preferBigSinglePreview = (local.viewMode == .one) && !editing
                    if !editing && local.viewMode == .one {
                        roll.refreshSelectedPreviews(preferBig: true)
                    }
                }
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

    private func snapPageStart(to index: Int?) {
        guard frameCount > 0, local.viewMode != .roll else {
            local.pageStart = 0
            return
        }
        let target = min(max(0, index ?? local.pageStart), frameCount - 1)
        let per = perPageCount
        let snapped: Int
        if local.viewMode == .one {
            snapped = target
        } else {
            let maxStart = max(0, frameCount - per)
            snapped = min((target / per) * per, maxStart)
        }
        if local.pageStart != snapped {
            local.pageStart = snapped
        }
    }

    private func stepPrimarySelection(delta: Int) {
        guard frameCount > 0 else { return }
        let cur = roll.primarySelectedFrameIndex ?? 0
        let next = min(max(0, cur + delta), frameCount - 1)
        roll.selectFrame(index: next, shift: false, command: false)
        snapPageStart(to: next)
    }
}
