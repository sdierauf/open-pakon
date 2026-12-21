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

enum StageToolMode: Equatable {
    case none
    case loupe
    case eyedropper
    case tapBalance
}

@MainActor
final class AdjustLocalState: ObservableObject {
    @Published var toolMode: StageToolMode = .none

    var isEyedropperMode: Bool {
        get { toolMode == .eyedropper }
        set {
            if newValue {
                toolMode = .eyedropper
            } else if toolMode == .eyedropper {
                toolMode = .none
            }
        }
    }
    var isTapToBalanceArmed: Bool {
        get { toolMode == .tapBalance }
        set {
            if newValue {
                toolMode = .tapBalance
            } else if toolMode == .tapBalance {
                toolMode = .none
            }
        }
    }
    var isLoupeMode: Bool {
        get { toolMode == .loupe }
        set {
            if newValue {
                toolMode = .loupe
            } else if toolMode == .loupe {
                toolMode = .none
            }
        }
    }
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

public struct AdjustView: View {
    @Environment(\.brutalPalette) var palette
    static let stageNeutralBackdrop = Color(red: 0.18, green: 0.18, blue: 0.18)
    static let viewShortcutCharacters = AdjustShortcut.handledCharacters
        .union(CharacterSet(charactersIn: "\\1240xXjJzZiIåÅ"))
    static let defaultEdit = FrameEdit()

    let app: AppState
    @ObservedObject var roll: RollManager
    @ObservedObject var autoGrade: AutoGradeStore
    @StateObject var local = AdjustLocalState()
    @FocusState var canvasFocused: Bool

    public init(app: AppState) {
        self.app = app
        self._roll = ObservedObject(wrappedValue: app.roll)
        self._autoGrade = ObservedObject(wrappedValue: app.roll.autoGrade)
    }

    var frameCount: Int { roll.boxes.count }

    var isEditingText: Bool {
        NSApp.keyWindow?.firstResponder is NSTextView
    }

    var activeFrameIndex: Int? {
        guard frameCount > 0 else { return nil }
        if roll.adjustViewMode == .one {
            return min(max(0, roll.primarySelectedFrameIndex ?? roll.adjustPageStart), frameCount - 1)
        }
        if let p = roll.primarySelectedFrameIndex, p >= 0, p < frameCount {
            return p
        }
        return 0
    }

    var primaryEdit: FrameEdit {
        if let idx = roll.primarySelectedFrameIndex, idx < roll.frameEdits.count {
            return roll.frameEdits[idx]
        }
        return roll.frameEdits.first ?? FrameEdit()
    }

    var activeVisualKey: String {
        guard let idx = activeFrameIndex else { return "none" }
        let rev = roll.imageRevisions[idx] ?? 0
        return [
            "\(idx)",
            "\(roll.adjustViewMode.rawValue)",
            "\(roll.showOriginal)",
            "\(roll.showClippingOverlay)",
            "rev:\(rev)"
        ].joined(separator: "|")
    }

    var activeLoupeKey: String {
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
            .sheet(isPresented: $autoGrade.showRingAroundSheet, onDismiss: {
                roll.dismissRingAroundSheet()
            }) {
                RingAroundSheetView(roll: roll, frameIndex: activeFrameIndex)
                    .environment(\.brutalPalette, palette)
                    .preferredColorScheme(palette.isDark ? .dark : .light)
            }
    }

    var mainLayout: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                topBar
                Divider().background(palette.border)
                if autoGrade.labDirectorBarVisible {
                    LabDirectorBarView(roll: roll, onDismissFocus: { canvasFocused = true })
                    Divider().background(palette.border)
                }
                stageArea
                    .background(Self.stageNeutralBackdrop)
                Divider().background(palette.border)
                bottomHintBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().background(palette.border)

            inspectorSidebar
                .frame(width: 320)
                .background(palette.surface2)
        }
        .background(palette.paper)
    }

    func handleOnAppear() {
        canvasFocused = true
        snapPageStart(to: roll.primarySelectedFrameIndex)
        roll.preferBigSinglePreview = true
        roll.ensurePreviewerReady()
        syncActiveFrameVisuals()
    }

    func handleOnDisappear() {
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

    func handleModeChange(_ newMode: AdjustViewMode) {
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

    func handlePrimaryChange(_ newIdx: Int?) {
        snapPageStart(to: newIdx)
        if roll.adjustViewMode == .one {
            roll.preferBigSinglePreview = true
            roll.refreshSelectedPreviews(preferBig: true)
        }
        syncActiveFrameVisuals()
    }

    func handleSpecialKey(_ press: KeyPress) -> KeyPress.Result {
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

    func handleEscapeKey() -> KeyPress.Result {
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

    func handleCharacterKey(_ press: KeyPress) -> KeyPress.Result {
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
                flavor: autoGrade.flavor,
                scope: autoGrade.scope,
                moodMode: autoGrade.moodMode,
                bwGrade: autoGrade.bwGrade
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

    func hasSystemModifiers(_ modifiers: EventModifiers) -> Bool {
        modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.option)
    }

    static func modeLabel(_ mode: AdjustViewMode) -> String {
        switch mode {
        case .one: return "1"
        case .two: return "2"
        case .four: return "4"
        case .roll: return "Roll"
        }
    }

    var perPageCount: Int {
        switch roll.adjustViewMode {
        case .roll: return max(frameCount, 1)
        case .four: return 4
        case .two: return 2
        case .one: return 1
        }
    }

    var visibleIndices: [Int] {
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

    func currentMedianAspect(for indices: [Int]) -> CGFloat {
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

    func syncActiveFrameVisuals() {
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

    func snapPageStart(to index: Int?) {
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

    func stepPrimarySelection(delta: Int, extendSelection: Bool = false) {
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

    func stepGridVertical(up: Bool, extendSelection: Bool = false) {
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
