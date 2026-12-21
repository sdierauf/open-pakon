import SwiftUI
import AppKit
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme

public enum AdjustShortcut {
    public static let handledCharacters = CharacterSet(charactersIn: "qQwWeErRtTyYoOpPaAsSdDfFgGhHlL;-=,.[]mMvV")

    public static func handles(_ key: String) -> Bool {
        switch key.lowercased() {
        case "q", "a", "w", "s", "e", "d", "r", "f", "t", "g", "y", "h", "o", "l", "p", ";", "=", "-", ".", ",", "[", "]", "m", "v":
            return true
        default:
            return false
        }
    }

    @discardableResult
    public static func applyKey(_ key: String, to edit: inout FrameEdit, colorZone: ColorBalanceZone = .global) -> Bool {
        switch key.lowercased() {
        case "q":
            switch colorZone {
            case .global: edit.adjust.red = min(edit.adjust.red + 25, 500)
            case .highlights: edit.adjust.highlightRed = min(edit.adjust.highlightRed + 25, 500)
            case .shadows: edit.adjust.shadowRed = min(edit.adjust.shadowRed + 25, 500)
            }
            return true
        case "a":
            switch colorZone {
            case .global: edit.adjust.red = max(edit.adjust.red - 25, -500)
            case .highlights: edit.adjust.highlightRed = max(edit.adjust.highlightRed - 25, -500)
            case .shadows: edit.adjust.shadowRed = max(edit.adjust.shadowRed - 25, -500)
            }
            return true
        case "w":
            switch colorZone {
            case .global: edit.adjust.green = min(edit.adjust.green + 25, 500)
            case .highlights: edit.adjust.highlightGreen = min(edit.adjust.highlightGreen + 25, 500)
            case .shadows: edit.adjust.shadowGreen = min(edit.adjust.shadowGreen + 25, 500)
            }
            return true
        case "s":
            switch colorZone {
            case .global: edit.adjust.green = max(edit.adjust.green - 25, -500)
            case .highlights: edit.adjust.highlightGreen = max(edit.adjust.highlightGreen - 25, -500)
            case .shadows: edit.adjust.shadowGreen = max(edit.adjust.shadowGreen - 25, -500)
            }
            return true
        case "e":
            switch colorZone {
            case .global: edit.adjust.blue = min(edit.adjust.blue + 25, 500)
            case .highlights: edit.adjust.highlightBlue = min(edit.adjust.highlightBlue + 25, 500)
            case .shadows: edit.adjust.shadowBlue = min(edit.adjust.shadowBlue + 25, 500)
            }
            return true
        case "d":
            switch colorZone {
            case .global: edit.adjust.blue = max(edit.adjust.blue - 25, -500)
            case .highlights: edit.adjust.highlightBlue = max(edit.adjust.highlightBlue - 25, -500)
            case .shadows: edit.adjust.shadowBlue = max(edit.adjust.shadowBlue - 25, -500)
            }
            return true
        case "r": edit.adjust.brightness = min(edit.adjust.brightness + 25, 500); return true
        case "f": edit.adjust.brightness = max(edit.adjust.brightness - 25, -500); return true
        case "o": edit.adjust.lights = min(edit.adjust.lights + 25, 500); return true
        case "l": edit.adjust.lights = max(edit.adjust.lights - 25, -500); return true
        case "p": edit.adjust.darks = min(edit.adjust.darks + 25, 500); return true
        case ";": edit.adjust.darks = max(edit.adjust.darks - 25, -500); return true
        case "=": edit.adjust.whites = min(edit.adjust.whites + 25, 500); return true
        case "-": edit.adjust.whites = max(edit.adjust.whites - 25, -500); return true
        case ".": edit.adjust.blacks = min(edit.adjust.blacks + 25, 500); return true
        case ",": edit.adjust.blacks = max(edit.adjust.blacks - 25, -500); return true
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

@MainActor
private final class AdjustLocalState: ObservableObject {
    @Published var isEyedropperMode: Bool = false
    @Published var isTapToBalanceArmed: Bool = false
    @Published var isLoupeMode: Bool = false
    @Published var isLoupeLoading: Bool = false
    @Published var loupeImage: CGImage? = nil
    @Published var loupeFrameIndex: Int? = nil
    @Published var loupePanOffset: CGSize = .zero
    @Published var loupeDragStartOffset: CGSize = .zero
    @Published var colorZone: ColorBalanceZone = .global
    @Published var histogram: HistogramData = HistogramData()
    @Published var clippingOverlayCG: CGImage? = nil

    var isScrubbing: Bool = false
    var histogramCacheKey: String = ""
    var clippingCacheKey: String = ""
    var lastVisualFrameIndex: Int? = nil
    var lastGridCols: Int = 1
    var shiftSelectionAnchor: Int? = nil
}

private struct FrameTileView: View, Equatable {
    let index: Int
    let image: CGImage?
    let hasError: Bool
    let isSelected: Bool
    let isPrimary: Bool
    let isSkipped: Bool
    let isEdited: Bool
    let width: CGFloat
    let height: CGFloat
    let onTap: () -> Void
    let onDoubleTap: () -> Void

    static func == (lhs: FrameTileView, rhs: FrameTileView) -> Bool {
        lhs.index == rhs.index
            && lhs.image === rhs.image
            && lhs.hasError == rhs.hasError
            && lhs.isSelected == rhs.isSelected
            && lhs.isPrimary == rhs.isPrimary
            && lhs.isSkipped == rhs.isSkipped
            && lhs.isEdited == rhs.isEdited
            && lhs.width == rhs.width
            && lhs.height == rhs.height
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color(red: 0.13, green: 0.13, blue: 0.13))

            if let cg = image {
                Image(decorative: cg, scale: 1.0)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: max(1, width - 8), maxHeight: max(1, height - 24))
                    .opacity(isSkipped ? 0.32 : 1.0)
                    .frame(width: width, height: height)
            } else if hasError {
                Text("PREVIEW ERR")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.danger)
                    .frame(width: width, height: height)
            } else {
                ProgressView()
                    .colorScheme(.dark)
                    .frame(width: width, height: height)
            }

            HStack(spacing: 4) {
                Text("#\(index + 1)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(isPrimary ? BrutalTheme.accentInk : BrutalTheme.ink)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(isPrimary ? BrutalTheme.accent : BrutalTheme.surface)
                    .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1))

                if isEdited {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(BrutalTheme.accent)
                            .frame(width: 6, height: 6)
                            .overlay(Circle().stroke(BrutalTheme.border, lineWidth: 1))
                        if width >= 125 {
                            Text("EDITED")
                                .font(.system(size: 8, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(BrutalTheme.surface)
                    .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1))
                }

                if isSkipped {
                    Text("SKIP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.dangerInk)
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
                .stroke(isSelected ? BrutalTheme.accent : Color(white: 0.30), lineWidth: isSelected ? 3 : 1.5)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onDoubleTap)
        .onTapGesture(count: 1, perform: onTap)
    }
}

public struct AdjustView: View {
    private static let stageNeutralBackdrop = Color(red: 0.18, green: 0.18, blue: 0.18)
    private static let viewShortcutCharacters = AdjustShortcut.handledCharacters
        .union(CharacterSet(charactersIn: "\\1240xXjJzZiIåÅ"))
    private static let defaultEdit = FrameEdit()

    private let app: AppState
    @ObservedObject private var roll: RollManager
    @StateObject private var local = AdjustLocalState()
    @FocusState private var canvasFocused: Bool

    public init(app: AppState) {
        self.app = app
        self._roll = ObservedObject(wrappedValue: app.roll)
    }

    private var frameCount: Int { roll.boxes.count }

    private var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSTextView
    }

    private var activeFrameIndex: Int? {
        guard frameCount > 0 else { return nil }
        if roll.adjustViewMode == .one {
            return min(max(0, roll.primarySelectedFrameIndex ?? roll.adjustPageStart), frameCount - 1)
        }
        if let p = roll.primarySelectedFrameIndex, p >= 0, p < frameCount {
            return p
        }
        return 0
    }

    private var primaryEdit: FrameEdit {
        if let idx = roll.primarySelectedFrameIndex, idx < roll.frameEdits.count {
            return roll.frameEdits[idx]
        }
        return roll.frameEdits.first ?? FrameEdit()
    }

    private var activeVisualKey: String {
        guard let idx = activeFrameIndex else { return "none" }
        let cg = roll.displayImage(for: idx)
        let cgPtr: Int = cg.map {
            Int(bitPattern: Unmanaged.passUnretained($0).toOpaque())
        } ?? 0
        let cgW = cg?.width ?? 0
        let cgH = cg?.height ?? 0
        return [
            "\(idx)",
            "\(roll.adjustViewMode.rawValue)",
            "\(roll.showOriginal)",
            "\(roll.showClippingOverlay)",
            "\(cgPtr):\(cgW)x\(cgH)"
        ].joined(separator: "|")
    }

    private var activeLoupeKey: String {
        guard roll.adjustViewMode == .one, local.isLoupeMode, let idx = activeFrameIndex else {
            return "off"
        }
        let edit = idx < roll.frameEdits.count ? roll.frameEdits[idx] : Self.defaultEdit
        return [
            "\(idx)",
            "\(roll.effectivePreviewICE)",
            "\(roll.colourLock)",
            "\(roll.engine.rawValue)",
            "\(roll.blackPoint)",
            "\(edit.adjust.red),\(edit.adjust.green),\(edit.adjust.blue),\(edit.adjust.highlightRed),\(edit.adjust.highlightGreen),\(edit.adjust.highlightBlue),\(edit.adjust.shadowRed),\(edit.adjust.shadowGreen),\(edit.adjust.shadowBlue),\(edit.adjust.brightness),\(edit.adjust.lights),\(edit.adjust.darks),\(edit.adjust.whites),\(edit.adjust.blacks),\(edit.adjust.contrast),\(edit.adjust.saturation),\(edit.adjust.sharpness),\(edit.adjust.tone.rawValue)",
            "\(edit.orient.rotate),\(edit.orient.flipH),\(edit.orient.flipV)"
        ].joined(separator: "|")
    }

    public static func frameDisplayAspect(box: FrameBox, orient: Orient, baseK: Int = 1) -> CGFloat {
        let rows = max(1, box.r1 - box.r0)
        let cols = max(1, box.c1 - box.c0)
        let cw = ((Int(orient.rotate) / 90) % 4 + 4) % 4
        let k = (baseK + 4 - cw) % 4
        if (k & 1) != 0 {
            return CGFloat(rows) / CGFloat(cols)
        }
        return CGFloat(cols) / CGFloat(rows)
    }

    public static func medianAspectRatio(of aspects: [CGFloat]) -> CGFloat {
        let valid = aspects.filter { $0.isFinite && $0 > 0.05 }.sorted()
        guard !valid.isEmpty else { return 1.5 }
        let mid = valid.count / 2
        if valid.count % 2 == 1 {
            return valid[mid]
        }
        return (valid[mid - 1] + valid[mid]) * 0.5
    }

    public static func gridLayout(
        for count: Int,
        in size: CGSize,
        viewMode: AdjustViewMode = .roll,
        medianAspect: CGFloat = 1.5
    ) -> (cols: Int, rows: Int) {
        switch viewMode {
        case .one:
            return (1, 1)
        case .two:
            return (2, 1)
        case .four:
            return (2, 2)
        case .roll:
            if count <= 1 { return (1, 1) }
            let safeAspect = (medianAspect.isFinite && medianAspect > 0.05) ? medianAspect : 1.5
            let pad: CGFloat = 14
            let spacing: CGFloat = 8
            let viewportW = max(size.width, 80)
            let viewportH = max(size.height, 80)

            var bestCols = 1
            var bestRows = count
            var bestArea: CGFloat = -1

            for cols in 1...count {
                let rows = (count + cols - 1) / cols
                let cellW = (viewportW - pad * 2 - spacing * CGFloat(cols - 1)) / CGFloat(cols)
                let cellH = (viewportH - pad * 2 - spacing * CGFloat(rows - 1)) / CGFloat(rows)
                guard cellW > 8, cellH > 24 else { continue }

                let imgAvailW = max(1, cellW - 8)
                let imgAvailH = max(1, cellH - 24)
                let fitW = min(imgAvailW, imgAvailH * safeAspect)
                let fitH = fitW / safeAspect
                let area = fitW * fitH

                if area > bestArea + 0.5 {
                    bestArea = area
                    bestCols = cols
                    bestRows = rows
                }
            }

            if bestArea < 0 {
                let aspect = max(0.5, viewportW / max(viewportH, 1))
                let cols = max(2, min(8, Int((sqrt(Double(count) * aspect)).rounded(.up))))
                let rows = max(1, (count + cols - 1) / cols)
                return (cols, rows)
            }
            return (bestCols, bestRows)
        }
    }

    public var body: some View {
        mainLayout
            .modifier(AdjustObserversModifier(
                roll: roll,
                local: local,
                activeVisualKey: activeVisualKey,
                activeLoupeKey: activeLoupeKey,
                onAppearAction: handleOnAppear,
                onDisappearAction: handleOnDisappear,
                onModeChange: handleModeChange,
                onPrimaryChange: handlePrimaryChange,
                onSyncVisuals: syncActiveFrameVisuals,
                onRefreshLoupe: refreshLoupeImage
            ))
            .focusable()
            .focused($canvasFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .escape, .space, .return]) { press in
                handleSpecialKey(press)
            }
            .onKeyPress(characters: Self.viewShortcutCharacters) { press in
                handleCharacterKey(press)
            }
            .sheet(isPresented: $roll.showRingAroundSheet) {
                RingAroundSheetView(roll: roll, frameIndex: activeFrameIndex)
            }
    }

    private var mainLayout: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                topBar
                Divider().background(BrutalTheme.border)
                if roll.labDirectorBarVisible {
                    LabDirectorBarView(roll: roll, onDismissFocus: { canvasFocused = true })
                    Divider().background(BrutalTheme.border)
                }
                if let idx = activeFrameIndex, let diagnosis = roll.autoGradeDiagnoses[idx] {
                    diagnosisStrip(diagnosis: diagnosis, frameIndex: idx)
                    Divider().background(BrutalTheme.border)
                }
                stageArea
                    .background(Self.stageNeutralBackdrop)
                Divider().background(BrutalTheme.border)
                bottomHintBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().background(BrutalTheme.border)

            inspectorSidebar
                .frame(width: 320)
                .background(BrutalTheme.surface2)
        }
        .background(BrutalTheme.paper)
    }

    private func handleOnAppear() {
        canvasFocused = true
        snapPageStart(to: roll.primarySelectedFrameIndex)
        roll.preferBigSinglePreview = true
        roll.ensurePreviewerReady()
        syncActiveFrameVisuals()
    }

    private func handleOnDisappear() {
        if local.isScrubbing {
            local.isScrubbing = false
            roll.commitContinuousEdit()
        }
        local.isEyedropperMode = false
        local.isTapToBalanceArmed = false
        local.shiftSelectionAnchor = nil
        exitLoupeMode()
        NSCursor.arrow.set()
        roll.preferBigSinglePreview = true
        if roll.showOriginal {
            roll.setShowOriginal(false)
        }
    }

    private func handleModeChange(_ newMode: AdjustViewMode) {
        local.shiftSelectionAnchor = nil
        if newMode != .one {
            local.isEyedropperMode = false
            local.isTapToBalanceArmed = false
            exitLoupeMode()
            NSCursor.arrow.set()
        }
        snapPageStart(to: roll.primarySelectedFrameIndex)
        roll.preferBigSinglePreview = true
        if newMode == .one {
            roll.refreshSelectedPreviews(preferBig: true)
        } else {
            roll.reprioritizeVisiblePreviewsIfDirty()
        }
        syncActiveFrameVisuals()
    }

    private func handlePrimaryChange(_ newIdx: Int?) {
        snapPageStart(to: newIdx)
        if roll.adjustViewMode == .one {
            roll.preferBigSinglePreview = true
            roll.refreshSelectedPreviews(preferBig: true)
        }
        syncActiveFrameVisuals()
    }

    private func handleSpecialKey(_ press: KeyPress) -> KeyPress.Result {
        guard !isEditingText else { return .ignored }
        if press.key == .escape {
            return handleEscapeKey()
        }
        guard !hasSystemModifiers(press.modifiers) else { return .ignored }
        let extendSelection = press.modifiers.contains(.shift) && roll.adjustViewMode != .one
        switch press.key {
        case .leftArrow:
            stepPrimarySelection(delta: -1, extendSelection: extendSelection)
            return .handled
        case .rightArrow:
            stepPrimarySelection(delta: 1, extendSelection: extendSelection)
            return .handled
        case .upArrow:
            stepGridVertical(up: true, extendSelection: extendSelection)
            return .handled
        case .downArrow:
            stepGridVertical(up: false, extendSelection: extendSelection)
            return .handled
        case .return:
            guard roll.adjustViewMode != .one, frameCount > 0, let idx = activeFrameIndex else {
                return .ignored
            }
            local.shiftSelectionAnchor = nil
            roll.selectFrame(index: idx, shift: false, command: false)
            roll.adjustViewMode = .one
            roll.adjustPageStart = idx
            return .handled
        case .space:
            roll.setShowOriginal(!roll.showOriginal)
            return .handled
        default:
            return .ignored
        }
    }

    private func handleEscapeKey() -> KeyPress.Result {
        guard !isEditingText else { return .ignored }
        if local.isEyedropperMode {
            local.isEyedropperMode = false
            return .handled
        }
        if local.isTapToBalanceArmed {
            local.isTapToBalanceArmed = false
            return .handled
        }
        if local.isLoupeMode {
            exitLoupeMode()
            return .handled
        }
        if roll.adjustViewMode != .roll {
            roll.adjustViewMode = .roll
            return .handled
        }
        return .ignored
    }

    private func handleCharacterKey(_ press: KeyPress) -> KeyPress.Result {
        guard !isEditingText else { return .ignored }
        let ch = press.characters.lowercased()
        if press.modifiers.contains(.command) {
            if press.modifiers.contains(.control) || press.modifiers.contains(.option) {
                return .ignored
            }
            let hasShift = press.modifiers.contains(.shift)
            if ch == "a" && !hasShift {
                local.shiftSelectionAnchor = nil
                roll.selectAllFrames()
                return .handled
            }
            if ch == "l" && !hasShift {
                roll.toggleLabDirectorBar()
                return .handled
            }
            if ch == "z" && !hasShift {
                if !roll.isBusy && roll.canUndoAdjust {
                    roll.undoAdjust()
                }
                return .handled
            }
            if ch == "z" && hasShift {
                if !roll.isBusy && roll.canRedoAdjust {
                    roll.redoAdjust()
                }
                return .handled
            }
            return .ignored
        }
        if press.modifiers.contains(.control) || press.modifiers.contains(.option) {
            if !press.modifiers.contains(.control),
               press.modifiers.contains(.option),
               (ch == "a" || ch == "å") {
                guard frameCount > 0, !roll.isBusy else { return .ignored }
                roll.openRingAroundSheet(for: activeFrameIndex)
                return .handled
            }
            return .ignored
        }
        if press.modifiers.contains(.shift) && ch == "a" {
            guard roll.canAutoGrade else { return .ignored }
            roll.autoGradeSelectedFrames(
                flavor: roll.autoGradeFlavor,
                scope: roll.autoGradeScope,
                moodMode: roll.autoGradeMoodMode,
                bwGrade: roll.autoGradeBWGrade
            )
            return .handled
        }
        switch ch {
        case "\\":
            roll.setShowOriginal(!roll.showOriginal)
            return .handled
        case "1":
            roll.adjustViewMode = .one
            return .handled
        case "2":
            roll.adjustViewMode = .two
            return .handled
        case "4":
            roll.adjustViewMode = .four
            return .handled
        case "0":
            roll.adjustViewMode = .roll
            return .handled
        case "x":
            guard !roll.selectedFrameIndices.isEmpty else { return .ignored }
            roll.setSkipForSelection(!primaryEdit.skip)
            return .handled
        case "j":
            guard roll.adjustViewMode == .one else { return .ignored }
            roll.showClippingOverlay.toggle()
            return .handled
        case "z":
            guard roll.adjustViewMode == .one else { return .ignored }
            toggleLoupeMode()
            return .handled
        case "i":
            guard roll.adjustViewMode == .one, frameCount > 0 else { return .ignored }
            local.isEyedropperMode.toggle()
            return .handled
        default:
            guard !roll.selectedFrameIndices.isEmpty, AdjustShortcut.handles(ch) else {
                return .ignored
            }
            let activeZone = local.colorZone
            roll.applyEditToSelection { edit in
                _ = AdjustShortcut.applyKey(ch, to: &edit, colorZone: activeZone)
            }
            return .handled
        }
    }

    private func hasSystemModifiers(_ modifiers: EventModifiers) -> Bool {
        modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option)
    }

    private static func modeLabel(_ mode: AdjustViewMode) -> String {
        switch mode {
        case .one: return "1"
        case .two: return "2"
        case .four: return "4"
        case .roll: return "Roll"
        }
    }

    private var topBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("VIEW")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)

                BrutalSegmentedControl(
                    options: AdjustViewMode.allCases.map { ($0, Self.modeLabel($0)) },
                    selection: Binding(
                        get: { roll.adjustViewMode },
                        set: { newMode in
                            roll.adjustViewMode = newMode
                            canvasFocused = true
                        }
                    ),
                    compact: true
                )
                .frame(width: 152)

                if roll.adjustViewMode != .roll && frameCount > perPageCount {
                    let curOneIdx = roll.primarySelectedFrameIndex ?? roll.adjustPageStart
                    let canPrev = roll.adjustViewMode == .one ? curOneIdx > 0 : roll.adjustPageStart > 0
                    let canNext = roll.adjustViewMode == .one
                        ? curOneIdx + 1 < frameCount
                        : roll.adjustPageStart + perPageCount < frameCount
                    HStack(spacing: 4) {
                        compactToolButton("◀", disabled: !canPrev) {
                            if roll.adjustViewMode == .one {
                                stepPrimarySelection(delta: -1)
                            } else {
                                roll.adjustPageStart = max(0, roll.adjustPageStart - perPageCount)
                            }
                        }
                        Text(
                            roll.adjustViewMode == .one
                                ? "\(curOneIdx + 1) / \(frameCount)"
                                : "\(roll.adjustPageStart + 1)…\(min(frameCount, roll.adjustPageStart + perPageCount)) / \(frameCount)"
                        )
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.ink)
                        .frame(minWidth: 54)
                        compactToolButton("▶", disabled: !canNext) {
                            if roll.adjustViewMode == .one {
                                stepPrimarySelection(delta: 1)
                            } else {
                                roll.adjustPageStart = min(max(0, frameCount - perPageCount), roll.adjustPageStart + perPageCount)
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Text("\(roll.selectedFrameIndices.count) of \(frameCount) sel")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)

                compactToolButton("All", disabled: frameCount == 0) {
                    local.shiftSelectionAnchor = nil
                    roll.selectAllFrames()
                }
                .keyboardShortcut("a", modifiers: .command)

                HStack(spacing: 4) {
                    compactToolButton("Undo", disabled: !roll.canUndoAdjust) {
                        roll.undoAdjust()
                    }
                    compactToolButton("Redo", disabled: !roll.canRedoAdjust) {
                        roll.redoAdjust()
                    }
                }

                HStack(spacing: 4) {
                    compactToolButton("Copy", disabled: roll.selectedFrameIndices.isEmpty || roll.frameEdits.isEmpty) {
                        roll.copyGradeFromSelection()
                    }
                    .help("Copy Grade (⌘C)")
                    compactToolButton("Paste", disabled: !roll.hasCopiedGrade || roll.selectedFrameIndices.isEmpty) {
                        roll.pasteGradeToSelection(colourOnly: false)
                    }
                    .help("Paste Grade (⌘V) · ⌥⌘V for Colour Only")
                }
            }

            HStack(spacing: 6) {
                let isOneUp = roll.adjustViewMode == .one
                compactToolButton(
                    roll.showOriginal ? "ORIGINAL" : "Original (Space)",
                    active: roll.showOriginal,
                    disabled: frameCount == 0
                ) {
                    roll.setShowOriginal(!roll.showOriginal)
                }

                Rectangle()
                    .fill(BrutalTheme.ink.opacity(0.25))
                    .frame(width: 1, height: 18)

                if isOneUp {
                    Text("1-UP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)

                    compactToolButton("Clip (J)", active: roll.showClippingOverlay, disabled: frameCount == 0) {
                        roll.showClippingOverlay.toggle()
                    }
                    .help("Highlight clipped shadows (blue) and highlights (red) (1-Up mode)")

                    compactToolButton("Loupe 100% (Z)", active: local.isLoupeMode, disabled: frameCount == 0) {
                        toggleLoupeMode()
                    }
                    .help("Inspect full-resolution 100% preview (1-Up mode)")

                    compactToolButton("WB Dropper (I)", active: local.isEyedropperMode, disabled: frameCount == 0) {
                        local.isEyedropperMode.toggle()
                    }
                    .help("Click a neutral area to balance colour (1-Up mode, I)")

                    compactToolButton("Tap Bal", active: local.isTapToBalanceArmed, disabled: frameCount == 0 || roll.isBusy) {
                        toggleTapToBalance()
                    }
                    .help("Click a subject or neutral region to segment and balance (1-Up mode)")
                } else {
                    Text("1-Up (↩): Clip (J) · Loupe (Z) · WB (I) · Tap Bal")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                        .lineLimit(1)
                        .padding(.vertical, 4)
                        .help("Switch to 1-Up view (press Return, 1, or double-click a frame) to use Clip, Loupe, and WB Dropper")
                }

                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(BrutalTheme.surface2)
    }

    private func compactToolButton(
        _ title: String,
        active: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: {
            action()
            canvasFocused = true
        }) {
            Text(title)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(disabled ? BrutalTheme.muted : (active ? BrutalTheme.accentInk : BrutalTheme.ink))
                .lineLimit(1)
                .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(disabled ? BrutalTheme.surface2 : (active ? BrutalTheme.accent : BrutalTheme.surface))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(disabled ? BrutalTheme.tab : BrutalTheme.border, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .transaction { $0.animation = nil }
    }

    private var perPageCount: Int {
        switch roll.adjustViewMode {
        case .roll: return max(frameCount, 1)
        case .four: return 4
        case .two: return 2
        case .one: return 1
        }
    }

    private var visibleIndices: [Int] {
        guard frameCount > 0 else { return [] }
        switch roll.adjustViewMode {
        case .roll:
            return Array(0..<frameCount)
        case .one:
            let idx = min(max(0, roll.primarySelectedFrameIndex ?? roll.adjustPageStart), frameCount - 1)
            return [idx]
        case .two, .four:
            let start = min(max(0, roll.adjustPageStart), max(0, frameCount - 1))
            let end = min(frameCount, start + perPageCount)
            return Array(start..<end)
        }
    }

    private func currentMedianAspect(for indices: [Int]) -> CGFloat {
        let baseK = roll.meta?.baseK ?? 1
        let aspects: [CGFloat] = indices.compactMap { idx in
            if let cg = roll.displayImage(for: idx), cg.width > 0, cg.height > 0 {
                return CGFloat(cg.width) / CGFloat(cg.height)
            }
            guard idx < roll.boxes.count else { return nil }
            let orient = idx < roll.frameEdits.count ? roll.frameEdits[idx].orient : Orient()
            return Self.frameDisplayAspect(box: roll.boxes[idx], orient: orient, baseK: baseK)
        }
        return Self.medianAspectRatio(of: aspects)
    }

    @ViewBuilder
    private var stageArea: some View {
        let errorMessage = (roll.lastError?.isEmpty == false) ? roll.lastError : nil
        let indices = visibleIndices
        let hasAnyVisibleImage = indices.contains { roll.displayImage(for: $0) != nil }

        if frameCount == 0 {
            VStack(spacing: 12) {
                if let err = errorMessage {
                    previewErrorCard(err)
                } else {
                    Text("No frames available.")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundColor(Color(white: 0.78))
                    BrutalButton("Go to Frames") { app.space = .frames }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if roll.isBusy {
            VStack(spacing: 12) {
                BrutalProgressBar(fraction: roll.progressFraction, label: roll.progressStep)
                    .frame(width: 320)
            }
            .colorScheme(.dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let err = errorMessage, !hasAnyVisibleImage {
            VStack(spacing: 12) {
                previewErrorCard(err)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                if let err = errorMessage {
                    previewErrorBanner(err)
                }

                if roll.adjustViewMode == .one, let idx = indices.first {
                    singleFrameStage(index: idx)
                } else {
                    GeometryReader { geo in
                        let medianAspect = currentMedianAspect(for: indices)
                        let layout = Self.gridLayout(
                            for: indices.count,
                            in: geo.size,
                            viewMode: roll.adjustViewMode,
                            medianAspect: medianAspect
                        )
                        let _ = { local.lastGridCols = layout.cols }()
                        let spacing: CGFloat = roll.adjustViewMode == .roll ? 8 : 14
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
                                            let edit = idx < roll.frameEdits.count ? roll.frameEdits[idx] : Self.defaultEdit
                                            let isEdited = (edit.adjust != Self.defaultEdit.adjust) || (edit.orient != Self.defaultEdit.orient)
                                            FrameTileView(
                                                index: idx,
                                                image: roll.displayImage(for: idx),
                                                hasError: errorMessage != nil,
                                                isSelected: roll.selectedFrameIndices.contains(idx),
                                                isPrimary: roll.primarySelectedFrameIndex == idx,
                                                isSkipped: edit.skip,
                                                isEdited: isEdited,
                                                width: cellW,
                                                height: cellH,
                                                onTap: {
                                                    let flags = NSEvent.modifierFlags
                                                    local.shiftSelectionAnchor = nil
                                                    roll.selectFrame(index: idx, shift: flags.contains(.shift), command: flags.contains(.command))
                                                    canvasFocused = true
                                                },
                                                onDoubleTap: {
                                                    local.shiftSelectionAnchor = nil
                                                    roll.selectFrame(index: idx, shift: false, command: false)
                                                    roll.adjustViewMode = .one
                                                    roll.adjustPageStart = idx
                                                    canvasFocused = true
                                                }
                                            )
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
        }
    }

    private func previewErrorCard(_ message: String) -> some View {
        BrutalCard("PREVIEW ERROR") {
            VStack(alignment: .leading, spacing: 12) {
                Text(message)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.danger)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BrutalTheme.surface2)
                    .overlay(Rectangle().stroke(BrutalTheme.danger, lineWidth: 1.5))

                HStack(spacing: 8) {
                    BrutalButton("Retry", kind: .primary, disabled: roll.isBusy || roll.meta == nil) {
                        retryPreviews()
                    }
                    BrutalButton("Frames", kind: .ghost) {
                        app.space = .frames
                    }
                    Spacer()
                }
            }
        }
        .frame(maxWidth: 460)
        .padding(24)
    }

    private func previewErrorBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Text("ERROR")
                .font(.system(size: 9, weight: .black, design: .monospaced))
                .foregroundColor(BrutalTheme.dangerInk)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(BrutalTheme.danger)
                .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1))
            Text(message)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(BrutalTheme.danger)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            compactToolButton("Retry", disabled: roll.isBusy || roll.meta == nil) {
                retryPreviews()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(BrutalTheme.surface2)
        .overlay(
            Rectangle()
                .fill(BrutalTheme.danger)
                .frame(height: 1.5),
            alignment: .bottom
        )
    }

    private func retryPreviews() {
        roll.preparePreviewer()
        canvasFocused = true
    }

    @ViewBuilder
    private func singleFrameStage(index idx: Int) -> some View {
        let edit = idx < roll.frameEdits.count ? roll.frameEdits[idx] : Self.defaultEdit
        let isEdited = (edit.adjust != Self.defaultEdit.adjust) || (edit.orient != Self.defaultEdit.orient)
        let activeLoupeCG: CGImage? = (!roll.showOriginal && local.isLoupeMode) ? (local.loupeImage ?? roll.displayImage(for: idx)) : nil

        GeometryReader { geo in
            let pad: CGFloat = 16
            let availW = max(80, geo.size.width - pad * 2)
            let availH = max(80, geo.size.height - pad * 2)

            ZStack {
                if let loupeCG = activeLoupeCG {
                    let imgW = CGFloat(loupeCG.width)
                    let imgH = CGFloat(loupeCG.height)
                    let maxX = max(0, (imgW - availW) * 0.5)
                    let maxY = max(0, (imgH - availH) * 0.5)
                    let clampedX = min(max(local.loupePanOffset.width, -maxX), maxX)
                    let clampedY = min(max(local.loupePanOffset.height, -maxY), maxY)

                    Image(decorative: loupeCG, scale: 1.0)
                        .interpolation(.none)
                        .offset(x: clampedX, y: clampedY)
                        .frame(width: availW, height: availH)
                        .clipped()
                        .opacity(edit.skip ? 0.35 : 1.0)
                        .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1.5))
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture()
                                .onChanged { g in
                                    let rawX = local.loupeDragStartOffset.width + g.translation.width
                                    let rawY = local.loupeDragStartOffset.height + g.translation.height
                                    local.loupePanOffset = CGSize(
                                        width: min(max(rawX, -maxX), maxX),
                                        height: min(max(rawY, -maxY), maxY)
                                    )
                                }
                                .onEnded { _ in
                                    local.loupeDragStartOffset = local.loupePanOffset
                                }
                        )
                } else if let cg = roll.displayImage(for: idx) {
                    let scale = min(availW / CGFloat(max(cg.width, 1)), availH / CGFloat(max(cg.height, 1)))
                    let fitW = max(1, CGFloat(cg.width) * scale)
                    let fitH = max(1, CGFloat(cg.height) * scale)

                    ZStack {
                        Image(decorative: cg, scale: 1.0)
                            .resizable()
                            .frame(width: fitW, height: fitH)
                            .opacity(edit.skip ? 0.35 : 1.0)

                        if roll.showClippingOverlay, let clipCG = local.clippingOverlayCG {
                            Image(decorative: clipCG, scale: 1.0)
                                .resizable()
                                .interpolation(.none)
                                .frame(width: fitW, height: fitH)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: fitW, height: fitH)
                    .overlay(
                        Rectangle()
                            .stroke(
                                (local.isEyedropperMode || local.isTapToBalanceArmed) ? BrutalTheme.accent : BrutalTheme.border,
                                lineWidth: (local.isEyedropperMode || local.isTapToBalanceArmed) ? 2.5 : 1.5
                            )
                    )
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        guard local.isEyedropperMode || local.isTapToBalanceArmed else { return }
                        switch phase {
                        case .active:
                            NSCursor.crosshair.set()
                        case .ended:
                            NSCursor.arrow.set()
                        }
                    }
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { event in
                                canvasFocused = true
                                let pt = AutoGradeUIHelpers.normalizedTapPoint(
                                    event.location,
                                    in: CGSize(width: fitW, height: fitH)
                                )
                                if local.isTapToBalanceArmed {
                                    roll.tapToBalanceRegion(at: pt, frameIndex: idx)
                                    local.isTapToBalanceArmed = false
                                    return
                                }
                                guard local.isEyedropperMode else { return }
                                roll.applyNeutralEyedropper(normalizedPoint: pt, for: idx)
                                local.isEyedropperMode = false
                            }
                    )
                } else if let err = roll.lastError, !err.isEmpty {
                    previewErrorCard(err)
                } else {
                    ProgressView()
                        .colorScheme(.dark)
                }
            }
            .frame(width: availW, height: availH)
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6) {
                    stageBadge("#\(idx + 1)", bg: BrutalTheme.accent, fg: BrutalTheme.accentInk)
                    if isEdited {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(BrutalTheme.accent)
                                .frame(width: 6, height: 6)
                                .overlay(Circle().stroke(BrutalTheme.border, lineWidth: 1))
                            Text("EDITED")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(BrutalTheme.surface)
                        .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1.5))
                    }
                    if edit.skip {
                        stageBadge("SKIP", bg: BrutalTheme.danger, fg: BrutalTheme.dangerInk)
                    }
                }
                .padding(8)
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    if roll.showOriginal {
                        stageBadge("ORIGINAL", bg: BrutalTheme.accent, fg: BrutalTheme.accentInk)
                    }
                    if local.isLoupeMode && !roll.showOriginal {
                        if local.isLoupeLoading {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("100%")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(BrutalTheme.accentInk)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(BrutalTheme.accent)
                            .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1.5))
                        } else {
                            stageBadge("100%", bg: BrutalTheme.accent, fg: BrutalTheme.accentInk)
                        }
                    }
                    if roll.showClippingOverlay {
                        stageBadge("CLIP", bg: BrutalTheme.surface, fg: BrutalTheme.ink)
                    }
                    if local.isEyedropperMode {
                        stageBadge("CLICK NEUTRAL WB", bg: BrutalTheme.accent, fg: BrutalTheme.accentInk)
                    }
                    if roll.isSegmentingTapTarget {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("SEGMENTING…")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(BrutalTheme.accentInk)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(BrutalTheme.accent)
                        .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1.5))
                    } else if local.isTapToBalanceArmed {
                        stageBadge("CLICK REGION TO BALANCE", bg: BrutalTheme.accent, fg: BrutalTheme.accentInk)
                    }
                    if let tapText = roll.tapBalanceOverlayText, !tapText.isEmpty, !roll.isSegmentingTapTarget {
                        stageBadge(tapText, bg: BrutalTheme.surface, fg: BrutalTheme.ink)
                    }
                }
                .padding(8)
            }
            .padding(pad)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func diagnosisStrip(diagnosis: AutoGrade.AutoGradeDiagnosis, frameIndex idx: Int) -> some View {
        HStack(spacing: 8) {
            AutoGradeDiagnosisPillView(
                diagnosis: diagnosis,
                isAnchored: roll.autoGradeAnchorFrames.contains(idx)
            )
            Spacer(minLength: 4)
            if let summary = roll.autoGradeSessionSummary, !summary.sessions.isEmpty {
                Text("\(summary.sessions.count) session\(summary.sessions.count == 1 ? "" : "s")")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(BrutalTheme.surface2)
    }

    private func toggleTapToBalance() {
        guard frameCount > 0, !roll.isBusy else { return }
        if local.isTapToBalanceArmed {
            local.isTapToBalanceArmed = false
            return
        }
        if roll.adjustViewMode != .one, let idx = activeFrameIndex {
            roll.selectFrame(index: idx, shift: false, command: false)
            roll.adjustViewMode = .one
            roll.adjustPageStart = idx
        }
        local.isEyedropperMode = false
        exitLoupeMode()
        local.isTapToBalanceArmed = true
    }

    private func stageBadge(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(bg)
            .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1.5))
    }

    private func compactInspectorCard<Trailing: View, Content: View>(
        _ title: String,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(title.uppercased())
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(BrutalTheme.muted)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                trailing()
            }
            content()
        }
        .foregroundColor(BrutalTheme.ink)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrutalTheme.surface)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(BrutalTheme.border, lineWidth: BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(BrutalTheme.shadow)
                .offset(x: 3, y: 3)
        )
    }

    private func compactInspectorCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        compactInspectorCard(title, trailing: { EmptyView() }, content: content)
    }

    private var inspectorSidebar: some View {
        let noSelection = roll.selectedFrameIndices.isEmpty
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 7) {
                    compactInspectorCard("Histogram") {
                        VStack(alignment: .leading, spacing: 3) {
                            BrutalHistogramView(
                                r: local.histogram.r,
                                g: local.histogram.g,
                                b: local.histogram.b,
                                luma: local.histogram.luma,
                                clippedLowPct: local.histogram.clippedLowPct,
                                clippedHighPct: local.histogram.clippedHighPct,
                                height: 58
                            )

                            HStack {
                                Text(String(format: "LO %.1f%%", local.histogram.clippedLowPct))
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .foregroundColor(local.histogram.clippedLowPct > 0.5 ? BrutalTheme.ink : BrutalTheme.muted)
                                Spacer()
                                if let idx = activeFrameIndex {
                                    Text("FRAME #\(idx + 1)")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .foregroundColor(BrutalTheme.muted)
                                }
                                Spacer()
                                Text(String(format: "HI %.1f%%", local.histogram.clippedHighPct))
                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    .foregroundColor(local.histogram.clippedHighPct > 0.5 ? BrutalTheme.ink : BrutalTheme.muted)
                            }
                        }
                    }

                    compactInspectorCard("Auto Grade") {
                        AutoGradeControlsView(
                            roll: roll,
                            activeFrameIndex: activeFrameIndex,
                            isTapToBalanceArmed: $local.isTapToBalanceArmed,
                            onFocusCanvas: { canvasFocused = true },
                            onSaveFlavor: { flavor in
                                app.settings.autoGradeFlavor = flavor.rawValue
                                app.saveSettings()
                            },
                            onToggleTapToBalance: { toggleTapToBalance() }
                        )
                    }

                    compactInspectorCard("Adjustments") {
                        VStack(alignment: .leading, spacing: 2) {
                            let zoneFields = local.colorZone.fields
                            let isZoneScoped = local.colorZone != .global
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 4) {
                                    Text("COLOR BALANCE")
                                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                                        .tracking(0.7)
                                        .foregroundColor(BrutalTheme.muted)
                                    Spacer(minLength: 4)
                                    if isZoneScoped {
                                        Text(local.colorZone.displayName.uppercased())
                                            .font(.system(size: 8, weight: .black, design: .monospaced))
                                            .foregroundColor(BrutalTheme.accentInk)
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1)
                                            .background(BrutalTheme.accent)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 2)
                                                    .stroke(BrutalTheme.border, lineWidth: 1)
                                            )
                                    }
                                }

                                HStack(spacing: 3) {
                                    ForEach(ColorBalanceZone.allCases) { zone in
                                        let isSelected = local.colorZone == zone
                                        let hasActive = roll.selectionHasActiveColor(in: zone)
                                        Button {
                                            local.colorZone = zone
                                            canvasFocused = true
                                        } label: {
                                            HStack(spacing: 3) {
                                                Text(zone.displayName)
                                                    .font(.system(size: 8.5, weight: isSelected ? .bold : .semibold, design: .monospaced))
                                                    .foregroundColor(isSelected ? BrutalTheme.accentInk : BrutalTheme.ink)
                                                    .lineLimit(1)
                                                if hasActive {
                                                    Circle()
                                                        .fill(isSelected ? BrutalTheme.accentInk : BrutalTheme.accent)
                                                        .frame(width: 5, height: 5)
                                                }
                                            }
                                            .frame(maxWidth: .infinity)
                                            .padding(.horizontal, 2)
                                            .padding(.vertical, 2.5)
                                            .background(isSelected ? BrutalTheme.accent : BrutalTheme.surface)
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 2.5)
                                                    .stroke(isSelected ? BrutalTheme.border : BrutalTheme.tab, lineWidth: isSelected ? 1.5 : 1)
                                            )
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .highPriorityGesture(TapGesture(count: 2).onEnded {
                                            roll.resetSelectedColorZone(zone)
                                            canvasFocused = true
                                        })
                                        .transaction { $0.animation = nil }
                                        .help("\(zone.displayName) color balance (double-click to reset)")
                                    }
                                }
                                .padding(.bottom, 1)

                                bipolarFieldSlider(
                                    title: "CYAN – RED",
                                    shortcut: "a/q",
                                    field: zoneFields.cyan,
                                    range: -50...50,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 10,
                                    isBipolar: true,
                                    tint: Color(red: 0.86, green: 0.22, blue: 0.18),
                                    negativeTint: Color(red: 0.00, green: 0.66, blue: 0.78)
                                )
                                bipolarFieldSlider(
                                    title: "MAGENTA – GREEN",
                                    shortcut: "s/w",
                                    field: zoneFields.magenta,
                                    range: -50...50,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 10,
                                    isBipolar: true,
                                    tint: Color(red: 0.16, green: 0.68, blue: 0.32),
                                    negativeTint: Color(red: 0.80, green: 0.18, blue: 0.64)
                                )
                                bipolarFieldSlider(
                                    title: "YELLOW – BLUE",
                                    shortcut: "d/e",
                                    field: zoneFields.yellow,
                                    range: -50...50,
                                    step: 0.5,
                                    scaleToInternal: 10,
                                    nudgeInternalDelta: 10,
                                    isBipolar: true,
                                    tint: Color(red: 0.20, green: 0.44, blue: 0.88),
                                    negativeTint: Color(red: 0.88, green: 0.68, blue: 0.06)
                                )
                            }
                            .padding(6)
                            .background(BrutalTheme.surface2)
                            .overlay(
                                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                    .stroke(isZoneScoped ? BrutalTheme.border : BrutalTheme.tab, lineWidth: isZoneScoped ? 1.5 : 1)
                            )

                            HStack(spacing: 6) {
                                Text("TONE & DETAIL")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .tracking(0.7)
                                    .foregroundColor(BrutalTheme.muted)
                                Rectangle()
                                    .fill(BrutalTheme.tab.opacity(0.65))
                                    .frame(height: 1)
                            }
                            .padding(.top, 5)
                            .padding(.bottom, 1)

                            bipolarFieldSlider(
                                title: "DENSITY",
                                shortcut: "f/r",
                                field: .density,
                                range: -50...50,
                                step: 0.5,
                                scaleToInternal: 10,
                                nudgeInternalDelta: 10,
                                isBipolar: true,
                                tint: BrutalTheme.isDark
                                    ? Color(red: 0.90, green: 0.88, blue: 0.80)
                                    : Color(red: 0.84, green: 0.66, blue: 0.18),
                                negativeTint: BrutalTheme.isDark
                                    ? Color(red: 0.36, green: 0.40, blue: 0.48)
                                    : Color(red: 0.18, green: 0.20, blue: 0.24)
                            )
                            bipolarFieldSlider(
                                title: "LIGHTS",
                                shortcut: "l/o",
                                field: .lights,
                                range: -50...50,
                                step: 0.5,
                                scaleToInternal: 10,
                                nudgeInternalDelta: 10,
                                isBipolar: true,
                                tint: BrutalTheme.isDark
                                    ? Color(red: 0.94, green: 0.92, blue: 0.84)
                                    : Color(red: 0.86, green: 0.70, blue: 0.22),
                                negativeTint: BrutalTheme.muted
                            )
                            bipolarFieldSlider(
                                title: "DARKS",
                                shortcut: ";/p",
                                field: .darks,
                                range: -50...50,
                                step: 0.5,
                                scaleToInternal: 10,
                                nudgeInternalDelta: 10,
                                isBipolar: true,
                                tint: BrutalTheme.isDark
                                    ? Color(red: 0.78, green: 0.80, blue: 0.86)
                                    : Color(red: 0.32, green: 0.34, blue: 0.40),
                                negativeTint: BrutalTheme.isDark
                                    ? Color(red: 0.28, green: 0.30, blue: 0.36)
                                    : Color(red: 0.12, green: 0.14, blue: 0.18)
                            )
                            bipolarFieldSlider(
                                title: "WHITES",
                                shortcut: "-/=",
                                field: .whites,
                                range: -50...50,
                                step: 0.5,
                                scaleToInternal: 10,
                                nudgeInternalDelta: 10,
                                isBipolar: true,
                                tint: BrutalTheme.isDark
                                    ? Color(red: 0.96, green: 0.96, blue: 0.92)
                                    : Color(red: 0.78, green: 0.64, blue: 0.24),
                                negativeTint: BrutalTheme.muted
                            )
                            bipolarFieldSlider(
                                title: "BLACKS",
                                shortcut: ",/.",
                                field: .blacks,
                                range: -50...50,
                                step: 0.5,
                                scaleToInternal: 10,
                                nudgeInternalDelta: 10,
                                isBipolar: true,
                                tint: BrutalTheme.isDark
                                    ? Color(red: 0.68, green: 0.70, blue: 0.76)
                                    : Color(red: 0.26, green: 0.28, blue: 0.34),
                                negativeTint: BrutalTheme.isDark
                                    ? Color(red: 0.20, green: 0.22, blue: 0.28)
                                    : Color(red: 0.08, green: 0.10, blue: 0.14)
                            )
                            bipolarFieldSlider(
                                title: "CONTRAST",
                                shortcut: "g/t",
                                field: .contrast,
                                range: -50...50,
                                step: 0.5,
                                scaleToInternal: 10,
                                nudgeInternalDelta: 10,
                                isBipolar: true,
                                tint: BrutalTheme.ink,
                                negativeTint: BrutalTheme.muted
                            )
                            bipolarFieldSlider(
                                title: "SATURATION",
                                shortcut: "h/y",
                                field: .saturation,
                                range: -5...5,
                                step: 1,
                                scaleToInternal: 1,
                                nudgeInternalDelta: 1,
                                isBipolar: true,
                                tint: Color(red: 0.90, green: 0.45, blue: 0.14),
                                negativeTint: BrutalTheme.muted
                            )
                            bipolarFieldSlider(
                                title: "SHARPNESS",
                                shortcut: nil,
                                field: .sharpness,
                                range: 0...100,
                                step: 1,
                                scaleToInternal: 2,
                                nudgeInternalDelta: 10,
                                isBipolar: false,
                                tint: BrutalTheme.ink
                            )

                            if roll.film.isGrey {
                                Text("B&W TONE")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(BrutalTheme.muted)
                                    .padding(.top, 4)
                                BrutalSegmentedControl(
                                    options: [(Tone.none, "None"), (Tone.warm, "Warm"), (Tone.cold, "Cold"), (Tone.sepia, "Sepia")],
                                    selection: Binding(
                                        get: { primaryEdit.adjust.tone },
                                        set: { v in
                                            roll.applyEditToSelection { $0.adjust.tone = v }
                                            canvasFocused = true
                                        }
                                    ),
                                    compact: true
                                )
                            }
                        }
                        .disabled(noSelection)
                        .opacity(noSelection ? 0.55 : 1.0)
                    }

                    compactInspectorCard("Orientation & Frame Options") {
                        VStack(alignment: .leading, spacing: 5) {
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

                            Rectangle()
                                .fill(BrutalTheme.ink.opacity(0.15))
                                .frame(height: 1)

                            BrutalCheckbox("Skip frame on export (X)", isOn: Binding(
                                get: { primaryEdit.skip },
                                set: { v in
                                    roll.setSkipForSelection(v)
                                    canvasFocused = true
                                }
                            ))
                            .disabled(noSelection)
                            .opacity(noSelection ? 0.55 : 1.0)

                            Button {
                                roll.resetSelectedEdits()
                                canvasFocused = true
                            } label: {
                                Text("Reset Selected Frame(s)")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(noSelection ? BrutalTheme.muted : BrutalTheme.dangerInk)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(noSelection ? BrutalTheme.surface2 : BrutalTheme.danger)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                            .stroke(noSelection ? BrutalTheme.tab : BrutalTheme.border, lineWidth: BrutalTheme.borderWidth)
                                    )
                                    .background(
                                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                            .fill(noSelection ? Color.clear : BrutalTheme.shadow)
                                            .offset(x: noSelection ? 0 : 1.5, y: noSelection ? 0 : 1.5)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(noSelection)
                        }
                    }

                    rollSettingsCard
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }

            Divider().background(BrutalTheme.border)
            HStack {
                BrutalButton("← Frames") { app.space = .frames }
                Spacer()
                BrutalButton("Export →", kind: .primary) { app.space = .export }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var rollSettingsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("ROLL SETTINGS")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(BrutalTheme.ink)
                Spacer()
                Text("ENTIRE ROLL")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(BrutalTheme.surface)
                    .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: 1))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(BrutalTheme.accent.opacity(0.35))

            Rectangle()
                .fill(BrutalTheme.border)
                .frame(height: 1.5)

            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("COLOUR ENGINE")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)

                    HStack(spacing: 4) {
                        ForEach(ColorEngineKind.allCases, id: \.self) { kind in
                            let selected = roll.engine == kind
                            Button {
                                defer { canvasFocused = true }
                                guard roll.engine != kind else { return }
                                roll.engine = kind
                                app.settings.lastEngine = kind.rawValue
                                app.saveSettings()
                                roll.ensurePreviewerReady()
                            } label: {
                                Text(kind.displayName)
                                    .font(.system(size: 10, weight: selected ? .bold : .semibold, design: .monospaced))
                                    .foregroundColor(selected ? BrutalTheme.accentInk : BrutalTheme.ink)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 5)
                                    .background(selected ? BrutalTheme.accent : BrutalTheme.surface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 3)
                                            .stroke(selected ? BrutalTheme.border : BrutalTheme.tab, lineWidth: selected ? 1.5 : 1)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .transaction { $0.animation = nil }
                        }
                    }
                }

                BrutalCheckbox("Roll Colour Lock", isOn: Binding(
                    get: { roll.colourLock },
                    set: { v in
                        app.settings.colourLock = v
                        app.saveSettings()
                        roll.setColourLock(v)
                        canvasFocused = true
                    }
                ))

                BrutalCheckbox("Anchor black point", isOn: Binding(
                    get: { roll.blackPoint },
                    set: { v in
                        roll.blackPoint = v
                        roll.ensurePreviewerReady()
                        canvasFocused = true
                    }
                ))
            }
            .padding(8)
        }
        .foregroundColor(BrutalTheme.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BrutalTheme.surface)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(BrutalTheme.border, lineWidth: 2.5)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(BrutalTheme.shadow)
                .offset(x: 3, y: 3)
        )
    }

    private func orientButton(
        _ label: String,
        shortcut: String,
        active: Bool = false,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let bgColor = disabled ? BrutalTheme.surface2 : (active ? BrutalTheme.accent : BrutalTheme.surface2)
        return Button(action: {
            action()
            canvasFocused = true
        }) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(disabled ? BrutalTheme.muted : (active ? BrutalTheme.accentInk : BrutalTheme.ink))
                Text("(\(shortcut))")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(active && !disabled ? BrutalTheme.accentInk.opacity(0.75) : BrutalTheme.muted)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(bgColor)
            .overlay(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .stroke(disabled ? BrutalTheme.tab : BrutalTheme.border, lineWidth: BrutalTheme.borderWidth)
            )
            .background(
                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                    .fill(disabled ? Color.clear : BrutalTheme.shadow)
                    .offset(x: disabled ? 0 : 1.5, y: disabled ? 0 : 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .transaction { $0.animation = nil }
    }

    private func bipolarFieldSlider(
        title: String,
        shortcut: String?,
        field: AdjustField,
        range: ClosedRange<Double>,
        step: Double,
        scaleToInternal: Double,
        nudgeInternalDelta: Int,
        isBipolar: Bool,
        tint: Color,
        negativeTint: Color? = nil
    ) -> some View {
        let state = roll.selectionFieldState(for: field)
        let isMixed: Bool
        let primaryInternal: Int
        switch state {
        case .uniform(let v):
            isMixed = false
            primaryInternal = v
        case .mixed(let p):
            isMixed = true
            primaryInternal = p
        }

        let readout: String = {
            if isMixed { return "Mixed" }
            let scaled = Double(primaryInternal) / scaleToInternal
            if !isBipolar {
                if Int(scaleToInternal) == 2 && primaryInternal % 2 != 0 {
                    return String(format: "%.1f", scaled)
                }
                return "\(Int(scaled.rounded()))"
            }
            if primaryInternal == 0 { return "0" }
            if Int(scaleToInternal) == 10 && primaryInternal % 10 != 0 {
                return String(format: "%+.1f", scaled)
            }
            let rounded = Int(scaled.rounded())
            return rounded > 0 ? "+\(rounded)" : "\(rounded)"
        }()

        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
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
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    roll.resetSelectedField(field)
                    canvasFocused = true
                }

                Spacer()

                Button("−") {
                    roll.nudgeSelectedFrames(field: field, delta: -nudgeInternalDelta)
                    canvasFocused = true
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)
                .frame(width: 16, height: 14)
                .contentShape(Rectangle())

                Text(readout)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(isMixed ? BrutalTheme.warn : BrutalTheme.ink)
                    .frame(width: 46, alignment: .center)

                Button("+") {
                    roll.nudgeSelectedFrames(field: field, delta: nudgeInternalDelta)
                    canvasFocused = true
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)
                .frame(width: 16, height: 14)
                .contentShape(Rectangle())
            }

            BrutalBipolarSlider(
                value: Binding(
                    get: { Double(primaryInternal) / scaleToInternal },
                    set: { newDisplay in
                        let newInternal = Int32((newDisplay * scaleToInternal).rounded())
                        Self.applyFieldValue(newInternal, for: field, on: roll)
                    }
                ),
                range: range,
                step: step,
                isBipolar: isBipolar,
                isMixed: isMixed,
                accentColor: tint,
                negativeColor: negativeTint,
                onEditingChanged: { editing in
                    local.isScrubbing = editing
                    if editing {
                        roll.beginContinuousEdit()
                    } else {
                        roll.commitContinuousEdit()
                    }
                    roll.preferBigSinglePreview = true
                    if !editing {
                        canvasFocused = true
                        if roll.adjustViewMode == .one {
                            roll.refreshSelectedPreviews(preferBig: true)
                            if local.isLoupeMode {
                                refreshLoupeImage()
                            }
                        }
                    }
                },
                onReset: {
                    roll.resetSelectedField(field)
                    canvasFocused = true
                }
            )
        }
    }

    private static func applyFieldValue(_ value: Int32, for field: AdjustField, on roll: RollManager) {
        roll.applyEditToSelection { edit in
            switch field {
            case .cyan: edit.adjust.red = min(max(value, -500), 500)
            case .magenta: edit.adjust.green = min(max(value, -500), 500)
            case .yellow: edit.adjust.blue = min(max(value, -500), 500)
            case .highlightCyan: edit.adjust.highlightRed = min(max(value, -500), 500)
            case .highlightMagenta: edit.adjust.highlightGreen = min(max(value, -500), 500)
            case .highlightYellow: edit.adjust.highlightBlue = min(max(value, -500), 500)
            case .shadowCyan: edit.adjust.shadowRed = min(max(value, -500), 500)
            case .shadowMagenta: edit.adjust.shadowGreen = min(max(value, -500), 500)
            case .shadowYellow: edit.adjust.shadowBlue = min(max(value, -500), 500)
            case .density: edit.adjust.brightness = min(max(value, -500), 500)
            case .lights: edit.adjust.lights = min(max(value, -500), 500)
            case .darks: edit.adjust.darks = min(max(value, -500), 500)
            case .whites: edit.adjust.whites = min(max(value, -500), 500)
            case .blacks: edit.adjust.blacks = min(max(value, -500), 500)
            case .contrast: edit.adjust.contrast = min(max(value, -500), 500)
            case .saturation: edit.adjust.saturation = min(max(value, -5), 5)
            case .sharpness: edit.adjust.sharpness = min(max(value, 0), 200)
            }
        }
    }

    private var bottomHintBar: some View {
        HStack(spacing: 7) {
            if roll.adjustViewMode == .one {
                KeyHintChip("←→", "Nav")
                KeyHintChip("Esc", "Roll")
                KeyHintChip("Space", "Orig")
                KeyHintChip("⇧A", "Auto")
                KeyHintChip("⌥A", "Ring")
                KeyHintChip("⌘L", "Lab")
                KeyHintChip("J", "Clip")
                KeyHintChip("Z", "100%")
                KeyHintChip("I", "WB")
                KeyHintChip("X", "Skip")
                KeyHintChip("⌘Z", "Undo")
            } else {
                KeyHintChip("←→↑↓", "Nav")
                KeyHintChip("⇧←→", "Range")
                KeyHintChip("↩", "1-Up")
                KeyHintChip("Space", "Orig")
                KeyHintChip("⇧A", "Auto")
                KeyHintChip("⌥A", "Ring")
                KeyHintChip("⌘L", "Lab")
                KeyHintChip("X", "Skip")
                KeyHintChip("1/2/4/0", "View")
                KeyHintChip("⌘Z", "Undo")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(BrutalTheme.surface2)
    }

    private func toggleLoupeMode() {
        guard roll.adjustViewMode == .one else { return }
        if local.isLoupeMode {
            exitLoupeMode()
        } else {
            local.isEyedropperMode = false
            local.isLoupeMode = true
            local.loupePanOffset = .zero
            local.loupeDragStartOffset = .zero
            refreshLoupeImage()
        }
    }

    private func exitLoupeMode() {
        local.isLoupeMode = false
        local.isLoupeLoading = false
        local.loupeImage = nil
        local.loupeFrameIndex = nil
        local.loupePanOffset = .zero
        local.loupeDragStartOffset = .zero
        roll.cancelLoupeRequests()
    }

    private func refreshLoupeImage() {
        guard roll.adjustViewMode == .one, local.isLoupeMode, let idx = activeFrameIndex else { return }
        if local.loupeFrameIndex != idx {
            local.loupeImage = nil
            local.loupePanOffset = .zero
            local.loupeDragStartOffset = .zero
        }
        if !roll.showOriginal, let existing = roll.displayImage(for: idx) {
            roll.cancelLoupeRequests()
            local.loupeImage = existing
            local.loupeFrameIndex = idx
            local.isLoupeLoading = false
            return
        }
        local.loupeFrameIndex = idx
        local.isLoupeLoading = true
        let requestedKey = activeLoupeKey
        roll.requestLoupeImage(for: idx) { cg in
            guard local.isLoupeMode, activeFrameIndex == idx else {
                local.isLoupeLoading = false
                return
            }
            local.loupeImage = cg
            if activeLoupeKey == requestedKey || cg != nil {
                local.isLoupeLoading = false
            }
        }
    }

    private func syncActiveFrameVisuals() {
        guard let idx = activeFrameIndex else {
            roll.cancelActiveVisuals()
            local.lastVisualFrameIndex = nil
            local.histogram = HistogramData()
            local.histogramCacheKey = ""
            local.clippingOverlayCG = nil
            local.clippingCacheKey = ""
            return
        }

        if roll.adjustViewMode == .one, local.isLoupeMode, !roll.showOriginal,
           let existing = roll.displayImage(for: idx),
           (local.loupeImage !== existing || local.loupeFrameIndex != idx || local.isLoupeLoading) {
            local.loupeImage = existing
            local.loupeFrameIndex = idx
            local.isLoupeLoading = false
        }

        if local.lastVisualFrameIndex != idx {
            local.lastVisualFrameIndex = idx
            local.clippingOverlayCG = nil
            local.clippingCacheKey = ""
        }

        let key = activeVisualKey
        let needHist = (local.histogramCacheKey != key)
        let wantClip = (roll.adjustViewMode == .one && roll.showClippingOverlay)
        let needClip = wantClip && (local.clippingCacheKey != key)
        if !wantClip {
            local.clippingOverlayCG = nil
            local.clippingCacheKey = ""
        }
        guard needHist || needClip else { return }

        guard let cg = roll.displayImage(for: idx) else {
            roll.cancelActiveVisuals()
            return
        }

        roll.requestActiveVisuals(
            image: cg,
            computeHistogram: needHist,
            computeClipping: needClip
        ) { hist, clip in
            if needHist, let hist {
                local.histogram = hist
                local.histogramCacheKey = key
            }
            if needClip && roll.adjustViewMode == .one && roll.showClippingOverlay {
                local.clippingOverlayCG = clip
                local.clippingCacheKey = key
            }
        }
    }

    private func snapPageStart(to index: Int?) {
        guard frameCount > 0, roll.adjustViewMode != .roll else {
            if roll.adjustPageStart != 0 {
                roll.adjustPageStart = 0
            }
            return
        }
        let target = min(max(0, index ?? roll.adjustPageStart), frameCount - 1)
        let per = perPageCount
        let snapped: Int
        if roll.adjustViewMode == .one {
            snapped = target
        } else {
            let maxStart = max(0, frameCount - per)
            snapped = min((target / per) * per, maxStart)
        }
        if roll.adjustPageStart != snapped {
            roll.adjustPageStart = snapped
        }
    }

    private func stepPrimarySelection(delta: Int, extendSelection: Bool = false) {
        guard frameCount > 0 else { return }
        let cur = roll.primarySelectedFrameIndex ?? 0
        let next = min(max(0, cur + delta), frameCount - 1)
        if extendSelection {
            let anchor = local.shiftSelectionAnchor ?? cur
            local.shiftSelectionAnchor = anchor
            roll.selectFrameRange(anchor: anchor, active: next)
        } else {
            local.shiftSelectionAnchor = nil
            roll.selectFrame(index: next, shift: false, command: false)
        }
        snapPageStart(to: next)
    }

    private func stepGridVertical(up: Bool, extendSelection: Bool = false) {
        guard frameCount > 0 else { return }
        let cols: Int
        switch roll.adjustViewMode {
        case .one, .two:
            cols = 1
        case .four:
            cols = 2
        case .roll:
            cols = max(1, local.lastGridCols)
        }
        let cur = roll.primarySelectedFrameIndex ?? 0
        let candidate = up ? (cur - cols) : (cur + cols)
        guard candidate >= 0 && candidate < frameCount else { return }
        if extendSelection {
            let anchor = local.shiftSelectionAnchor ?? cur
            local.shiftSelectionAnchor = anchor
            roll.selectFrameRange(anchor: anchor, active: candidate)
        } else {
            local.shiftSelectionAnchor = nil
            roll.selectFrame(index: candidate, shift: false, command: false)
        }
        snapPageStart(to: candidate)
    }
}

private struct AdjustObserversModifier: ViewModifier {
    @ObservedObject var roll: RollManager
    @ObservedObject var local: AdjustLocalState
    let activeVisualKey: String
    let activeLoupeKey: String
    let onAppearAction: () -> Void
    let onDisappearAction: () -> Void
    let onModeChange: (AdjustViewMode) -> Void
    let onPrimaryChange: (Int?) -> Void
    let onSyncVisuals: () -> Void
    let onRefreshLoupe: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear(perform: onAppearAction)
            .onDisappear(perform: onDisappearAction)
            .onChange(of: roll.adjustViewMode) { _, newMode in
                onModeChange(newMode)
            }
            .onChange(of: roll.primarySelectedFrameIndex) { _, newIdx in
                onPrimaryChange(newIdx)
            }
            .onChange(of: roll.adjustPageStart) { _, _ in
                roll.reprioritizeVisiblePreviewsIfDirty()
            }
            .onChange(of: roll.engine) { _, _ in
                roll.ensurePreviewerReady()
            }
            .onChange(of: roll.blackPoint) { _, _ in
                roll.ensurePreviewerReady()
            }
            .onChange(of: local.isEyedropperMode) { _, on in
                if on {
                    local.isTapToBalanceArmed = false
                    local.isLoupeMode = false
                    local.isLoupeLoading = false
                    local.loupeImage = nil
                    local.loupeFrameIndex = nil
                    local.loupePanOffset = .zero
                    local.loupeDragStartOffset = .zero
                    roll.cancelLoupeRequests()
                } else if !local.isTapToBalanceArmed {
                    NSCursor.arrow.set()
                }
            }
            .onChange(of: local.isTapToBalanceArmed) { _, on in
                if on {
                    local.isEyedropperMode = false
                    local.isLoupeMode = false
                    local.isLoupeLoading = false
                    local.loupeImage = nil
                    local.loupeFrameIndex = nil
                    local.loupePanOffset = .zero
                    local.loupeDragStartOffset = .zero
                    roll.cancelLoupeRequests()
                } else if !local.isEyedropperMode {
                    NSCursor.arrow.set()
                }
            }
            .onChange(of: activeVisualKey) { _, _ in
                onSyncVisuals()
            }
            .onChange(of: activeLoupeKey) { _, _ in
                if local.isLoupeMode && !local.isScrubbing {
                    onRefreshLoupe()
                }
            }
    }
}
