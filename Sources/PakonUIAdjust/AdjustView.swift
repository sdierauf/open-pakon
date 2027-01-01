import SwiftUI
import AppKit
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme

public enum AdjustNudgeStep: Equatable, Sendable {
    case fine
    case normal
    case coarse

    public var standardDelta: Int {
        switch self {
        case .fine: return 5
        case .normal: return 25
        case .coarse: return 50
        }
    }

    public var saturationDelta: Int {
        switch self {
        case .fine: return 1
        case .normal: return 1
        case .coarse: return 2
        }
    }
}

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

    public static func fieldDelta(
        for key: String,
        colorZone: ColorBalanceZone = .global,
        step: AdjustNudgeStep = .normal
    ) -> (field: AdjustField, delta: Int)? {
        func zoneField(global: AdjustField, hi: AdjustField, sh: AdjustField) -> AdjustField {
            switch colorZone {
            case .global: return global
            case .highlights: return hi
            case .shadows: return sh
            }
        }
        let d = step.standardDelta
        let sat = step.saturationDelta
        switch key.lowercased() {
        case "q": return (zoneField(global: .cyan, hi: .highlightCyan, sh: .shadowCyan), d)
        case "a": return (zoneField(global: .cyan, hi: .highlightCyan, sh: .shadowCyan), -d)
        case "w": return (zoneField(global: .magenta, hi: .highlightMagenta, sh: .shadowMagenta), d)
        case "s": return (zoneField(global: .magenta, hi: .highlightMagenta, sh: .shadowMagenta), -d)
        case "e": return (zoneField(global: .yellow, hi: .highlightYellow, sh: .shadowYellow), d)
        case "d": return (zoneField(global: .yellow, hi: .highlightYellow, sh: .shadowYellow), -d)
        case "r": return (.density, d)
        case "f": return (.density, -d)
        case "t": return (.contrast, d)
        case "g": return (.contrast, -d)
        case "y": return (.saturation, sat)
        case "h": return (.saturation, -sat)
        default: return nil
        }
    }

    @discardableResult
    public static func applyKey(
        _ key: String,
        to edit: inout FrameEdit,
        colorZone: ColorBalanceZone = .global,
        step: AdjustNudgeStep? = nil,
        engine: ColorEngineKind = .psi3
    ) -> Bool {
        let resolvedStep: AdjustNudgeStep = {
            if let step { return step }
            if key.count == 1, let scalar = key.unicodeScalars.first, CharacterSet.uppercaseLetters.contains(scalar) {
                return .coarse
            }
            return .normal
        }()
        if let fd = fieldDelta(for: key, colorZone: colorZone, step: resolvedStep) {
            AdjustFieldOps.nudge(fd.field, by: fd.delta, in: &edit, engine: engine)
            return true
        }
        switch key.lowercased() {
        case "[": edit.orient.rotate = (edit.orient.rotate + 270) % 360; return true
        case "]": edit.orient.rotate = (edit.orient.rotate + 90) % 360; return true
        case "m": edit.orient.flipH.toggle(); return true
        case "v": edit.orient.flipV.toggle(); return true
        default: return false
        }
    }
}

final class AdjustKeyMonitor {
    private var monitor: Any?

    func start(handler: @escaping (NSEvent) -> NSEvent?) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: handler)
    }

    func stop() {
        if let m = monitor {
            NSEvent.removeMonitor(m)
            monitor = nil
        }
    }

    deinit {
        stop()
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
    let keyMonitor = AdjustKeyMonitor()
}

public struct AdjustView: View {
    @Environment(\.brutalPalette) var palette
    static let stageNeutralBackdrop = Color(red: 0.18, green: 0.18, blue: 0.18)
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
            "\(autoGrade.isShowingLabDirectorBefore)",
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
            "\(roll.engine.rawValue)",
            "\(roll.printLut.rawValue)",
            "\(roll.frontierSettings.faceDetector)",
            "\(roll.frontierSettings.underOver.rawValue)",
            "\(edit.adjust.red),\(edit.adjust.green),\(edit.adjust.blue),\(edit.adjust.highlightRed),\(edit.adjust.highlightGreen),\(edit.adjust.highlightBlue),\(edit.adjust.shadowRed),\(edit.adjust.shadowGreen),\(edit.adjust.shadowBlue),\(edit.adjust.brightness),\(edit.adjust.lights),\(edit.adjust.darks),\(edit.adjust.whites),\(edit.adjust.blacks),\(edit.adjust.contrast),\(edit.adjust.clahe),\(edit.adjust.saturation),\(edit.adjust.sharpness),\(edit.adjust.frontierHighlights),\(edit.adjust.frontierShadows),\(edit.adjust.tone.rawValue)",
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
            .onChange(of: autoGrade.labDirectorBarVisible) { _, visible in
                if !visible {
                    canvasFocused = true
                }
            }
    }

    var mainLayout: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                topBar
                BrutalDivider(thickness: 1.5)
                if autoGrade.labDirectorBarVisible {
                    LabDirectorBarView(roll: roll, onDismissFocus: { canvasFocused = true })
                    BrutalDivider(thickness: 1.5)
                }
                stageArea
                    .background(Self.stageNeutralBackdrop)
                BrutalDivider(thickness: 1.5)
                bottomHintBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            BrutalDivider(axis: .vertical, thickness: 1.5)

            inspectorSidebar
                .frame(width: 320)
                .background(palette.surface2)
        }
        .background(palette.paper)
    }

    func handleOnAppear() {
        canvasFocused = true
        installKeyMonitor()
        snapPageStart(to: roll.primarySelectedFrameIndex)
        roll.ensurePreviewerReady()
        syncActiveFrameVisuals()
    }

    func handleOnDisappear() {
        local.keyMonitor.stop()
        if local.isScrubbing {
            local.isScrubbing = false
            roll.commitContinuousEdit()
        }
        local.isEyedropperMode = false
        local.isTapToBalanceArmed = false
        local.shiftSelectionAnchor = nil
        if autoGrade.labDirectorBarVisible {
            autoGrade.labDirectorBarVisible = false
        }
        exitLoupeMode()
        NSCursor.arrow.set()
        if roll.showOriginal {
            roll.setShowOriginal(false)
        }
        if autoGrade.isShowingLabDirectorBefore {
            roll.setLabDirectorBefore(false)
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
        if newMode == .one {
            roll.refreshSelectedPreviews(focused: true)
        } else {
            roll.reprioritizeVisiblePreviewsIfDirty()
        }
        if roll.showOriginal {
            roll.ensureOriginalPreviewsLoaded()
        }
        syncActiveFrameVisuals()
    }

    func handlePrimaryChange(_ newIdx: Int?) {
        autoGrade.tapBalanceOverlayText = nil
        snapPageStart(to: newIdx)
        if roll.adjustViewMode == .one {
            roll.refreshSelectedPreviews(focused: true)
        }
        if roll.showOriginal {
            roll.ensureOriginalPreviewsLoaded()
        }
        syncActiveFrameVisuals()
    }

    func installKeyMonitor() {
        let appRef = app
        let rollRef = roll
        let autoGradeRef = autoGrade
        let localRef = local
        local.keyMonitor.start { [weak appRef, weak rollRef, weak autoGradeRef, weak localRef] event in
            guard let appRef, let rollRef, let autoGradeRef, let localRef else { return event }
            return handleKeyDownEvent(
                event,
                app: appRef,
                roll: rollRef,
                autoGrade: autoGradeRef,
                local: localRef
            )
        }
    }

    func handleKeyDownEvent(
        _ event: NSEvent,
        app: AppState,
        roll: RollManager,
        autoGrade: AutoGradeStore,
        local: AdjustLocalState
    ) -> NSEvent? {
        guard app.space == .adjust else { return event }
        guard NSApp.modalWindow == nil, NSApp.keyWindow?.isMainWindow == true else { return event }
        guard !app.showShortcutsSheet else { return event }
        if NSApp.keyWindow?.firstResponder is NSTextView {
            return event
        }

        let mods = event.modifierFlags.intersection([.shift, .option, .command, .control])
        let ch = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Command shortcuts handled directly on canvas (all other ⌘ shortcuts flow to PakonCommands)
        if mods.contains(.command) {
            if mods == [.command] && ch == "a" {
                local.shiftSelectionAnchor = nil
                roll.selectAllFrames()
                return nil
            }
            return event
        }
        if mods.contains(.control) {
            return event
        }

        // Special keyCodes (unaffected by Shift/Option character substitution)
        switch event.keyCode {
        case 53: // Escape
            if handleEscapeKey() {
                return nil
            }
            return event
        case 48: // Tab / Shift+Tab -> Cycle Color Balance zone
            if roll.engine == .frontier {
                local.colorZone = .global
                return nil
            }
            if mods.isEmpty {
                local.colorZone = local.colorZone.next
                return nil
            } else if mods == [.shift] {
                local.colorZone = local.colorZone.previous
                return nil
            }
            return event
        case 49: // Space -> Quick Look toggle 1-Up <-> Grid
            guard mods.isEmpty, frameCount > 0 else { return event }
            toggleQuickOneUp()
            return nil
        case 36, 76: // Return / Keypad Enter -> Open 1-Up from grid
            guard mods.isEmpty, roll.adjustViewMode != .one, frameCount > 0, let idx = activeFrameIndex else {
                return event
            }
            local.shiftSelectionAnchor = nil
            roll.selectFrame(index: idx, shift: false, command: false)
            roll.adjustViewMode = .one
            roll.adjustPageStart = idx
            return nil
        case 123: // Left Arrow
            guard mods.isEmpty || mods == [.shift] else { return event }
            stepPrimarySelection(delta: -1, extendSelection: mods == [.shift] && roll.adjustViewMode != .one)
            return nil
        case 124: // Right Arrow
            guard mods.isEmpty || mods == [.shift] else { return event }
            stepPrimarySelection(delta: 1, extendSelection: mods == [.shift] && roll.adjustViewMode != .one)
            return nil
        case 126: // Up Arrow
            guard mods.isEmpty || mods == [.shift] else { return event }
            stepGridVertical(up: true, extendSelection: mods == [.shift] && roll.adjustViewMode != .one)
            return nil
        case 125: // Down Arrow
            guard mods.isEmpty || mods == [.shift] else { return event }
            stepGridVertical(up: false, extendSelection: mods == [.shift] && roll.adjustViewMode != .one)
            return nil
        default:
            break
        }

        // Backslash (\): Original; Shift+Backslash (⇧\): Before / After Lab Director
        if event.keyCode == 42 || ch == "\\" || ch == "|" {
            if mods.isEmpty {
                roll.setShowOriginal(!roll.showOriginal)
                return nil
            } else if mods == [.shift], autoGrade.hasLabDirectorCompare {
                roll.toggleLabDirectorBefore()
                return nil
            }
            return event
        }

        // Left-hand Lab Grading Pad (Q/A, W/S, E/D, R/F, T/G, Y/H):
        // Bare = normal (±2.5 / ±1), ⇧ = coarse (±5.0 / ±2), ⌥ = fine (±0.5 / ±1)
        if mods.isSubset(of: [.shift, .option]) {
            let step: AdjustNudgeStep = mods.contains(.option) ? .fine : (mods.contains(.shift) ? .coarse : .normal)
            let activeZone = roll.engine == .frontier ? .global : local.colorZone
            if let fd = AdjustShortcut.fieldDelta(for: ch, colorZone: activeZone, step: step) {
                guard !roll.selectedFrameIndices.isEmpty else { return event }
                roll.nudgeSelectedFrames(field: fd.field, delta: fd.delta)
                return nil
            }
        }

        // Bare view, tool, and orientation shortcuts
        guard mods.isEmpty else { return event }
        switch ch {
        case "1":
            roll.adjustViewMode = .one
            return nil
        case "0":
            roll.adjustViewMode = .roll
            return nil
        case "x":
            guard !roll.isBusy, !roll.selectedFrameIndices.isEmpty else { return event }
            roll.toggleSkipForSelection()
            return nil
        case "j":
            guard roll.adjustViewMode == .one else { return event }
            roll.showClippingOverlay.toggle()
            return nil
        case "z":
            guard roll.adjustViewMode == .one else { return event }
            toggleLoupeMode()
            return nil
        case "i":
            guard roll.adjustViewMode == .one, frameCount > 0, !roll.film.isGrey else { return event }
            if !local.isEyedropperMode && roll.showOriginal {
                roll.setShowOriginal(false)
            }
            local.isEyedropperMode.toggle()
            return nil
        case "b":
            guard roll.adjustViewMode == .one, frameCount > 0, !roll.isBusy, !roll.film.isGrey else { return event }
            if !local.isTapToBalanceArmed && roll.showOriginal {
                roll.setShowOriginal(false)
            }
            toggleTapToBalance()
            return nil
        case "[", "]", "m", "v":
            guard !roll.selectedFrameIndices.isEmpty else { return event }
            let activeZone = roll.engine == .frontier ? .global : local.colorZone
            let activeEngine = roll.engine
            roll.applyEditToSelection { edit in
                _ = AdjustShortcut.applyKey(ch, to: &edit, colorZone: activeZone, engine: activeEngine)
            }
            return nil
        default:
            return event
        }
    }

    func toggleQuickOneUp() {
        guard frameCount > 0 else { return }
        if roll.adjustViewMode == .one {
            roll.adjustViewMode = .roll
        } else if let idx = activeFrameIndex {
            local.shiftSelectionAnchor = nil
            roll.selectFrame(index: idx, shift: false, command: false)
            roll.adjustViewMode = .one
            roll.adjustPageStart = idx
        }
    }

    @discardableResult
    func handleEscapeKey() -> Bool {
        if autoGrade.tapBalanceOverlayText != nil {
            autoGrade.tapBalanceOverlayText = nil
        }
        if local.isEyedropperMode {
            local.isEyedropperMode = false
            return true
        }
        if local.isTapToBalanceArmed {
            local.isTapToBalanceArmed = false
            return true
        }
        if local.isLoupeMode {
            exitLoupeMode()
            return true
        }
        if autoGrade.isShowingLabDirectorBefore {
            roll.setLabDirectorBefore(false)
            canvasFocused = true
            return true
        }
        if autoGrade.labDirectorBarVisible {
            roll.toggleLabDirectorBar()
            canvasFocused = true
            return true
        }
        if roll.adjustViewMode != .roll {
            roll.adjustViewMode = .roll
            return true
        }
        return false
    }

    static func modeLabel(_ mode: AdjustViewMode) -> String {
        switch mode {
        case .one: return "1-Up"
        case .roll: return "Roll"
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

    static func visualsComputationPlan(
        key: String,
        histogramCacheKey: String,
        clippingCacheKey: String,
        wantClipping: Bool,
        isScrubbing: Bool
    ) -> (needHistogram: Bool, needClipping: Bool) {
        let needHist = (histogramCacheKey != key)
        let needClip = wantClipping && !isScrubbing && (clippingCacheKey != key)
        return (needHist, needClip)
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

        if roll.adjustViewMode == .one, local.isLoupeMode {
            if local.loupeFrameIndex != idx {
                local.loupePanOffset = .zero
                local.loupeDragStartOffset = .zero
                local.loupeImage = nil
                local.loupeFrameIndex = idx
            }
            if !roll.showOriginal,
               let existing = roll.displayImage(for: idx),
               (local.loupeImage !== existing || local.isLoupeLoading) {
                local.loupeImage = existing
                local.isLoupeLoading = false
            }
        }

        if local.lastVisualFrameIndex != idx {
            roll.cancelActiveVisuals()
            local.lastVisualFrameIndex = idx
            local.clippingOverlayCG = nil
            local.clippingCacheKey = ""
        }

        let key = activeVisualKey
        let wantClip = (roll.adjustViewMode == .one && roll.showClippingOverlay)
        let plan = Self.visualsComputationPlan(
            key: key,
            histogramCacheKey: local.histogramCacheKey,
            clippingCacheKey: local.clippingCacheKey,
            wantClipping: wantClip,
            isScrubbing: local.isScrubbing
        )
        let needHist = plan.needHistogram
        let needClip = plan.needClipping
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
            guard activeFrameIndex == idx else { return }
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
        guard frameCount > 0, roll.adjustViewMode == .one else {
            if roll.adjustPageStart != 0 {
                roll.adjustPageStart = 0
            }
            return
        }
        let target = min(max(0, index ?? roll.adjustPageStart), frameCount - 1)
        if roll.adjustPageStart != target {
            roll.adjustPageStart = target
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
        case .one:
            cols = 1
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
                if roll.showOriginal {
                    roll.ensureOriginalPreviewsLoaded()
                }
            }
            .onChange(of: roll.engine) { _, newEngine in
                if newEngine == .frontier && local.colorZone != .global {
                    local.colorZone = .global
                }
                roll.ensurePreviewerReady()
            }
            .onChange(of: local.toolMode) { _, mode in
                switch mode {
                case .eyedropper, .tapBalance:
                    local.isLoupeLoading = false
                    local.loupeImage = nil
                    local.loupeFrameIndex = nil
                    local.loupePanOffset = .zero
                    local.loupeDragStartOffset = .zero
                    roll.cancelLoupeRequests()
                case .loupe:
                    break
                case .none:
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
