import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme

final class LocalKeyMonitor {
    var monitor: Any?

    var isActive: Bool { monitor != nil }

    func start(matching mask: NSEvent.EventTypeMask, handler: @escaping (NSEvent) -> NSEvent?) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: handler)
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

enum FramesZoom {
    static let minScale: CGFloat = 0.5
    static let maxScale: CGFloat = 4.0
    static let step: CGFloat = 0.25
}

@MainActor
final class FramesLocalState: ObservableObject {
    @Published var zoomScale: CGFloat = 1.0
    @Published var showLeader: Bool = false
    @Published var frozenStartRow: Int? = nil
    @Published var isRippleDragging: Bool = false
    @Published var activeDragBoxID: UUID? = nil

    var dragStartBoxes: [UUID: (r0: Int, c0: Int, r1: Int, c1: Int)] = [:]
    var dragStartOrder: [UUID] = []
    var suppressNextSelectionScroll: Bool = false
    var lastAutoScrolledPreview: URL? = nil
    var lastNudgeTime: Date? = nil
    var lastNudgeBoxID: UUID? = nil
    var persistDebounceItem: DispatchWorkItem? = nil

    private var cachedStripSource: CGImage? = nil
    private var cachedStripTiles: [StripTile] = []
    private var cachedVisibleTrimX: Int? = nil
    private var cachedVisibleTiles: [StripTile] = []

    func visibleStripTiles(for cg: CGImage, trimSrcX: Int) -> [StripTile] {
        let clampedTrim = min(max(0, trimSrcX), cg.width)
        if let src = cachedStripSource, src === cg {
            if cachedVisibleTrimX == clampedTrim {
                return cachedVisibleTiles
            }
        } else {
            cachedStripSource = cg
            cachedStripTiles = StripTileLayout.slice(image: cg)
            cachedVisibleTrimX = nil
            cachedVisibleTiles.removeAll(keepingCapacity: false)
        }
        let visible = StripTileLayout.visibleTiles(from: cachedStripTiles, trimSrcX: clampedTrim)
        cachedVisibleTrimX = clampedTrim
        cachedVisibleTiles = visible
        return visible
    }

    func clearStripTileCache() {
        cachedStripSource = nil
        cachedStripTiles.removeAll(keepingCapacity: false)
        cachedVisibleTrimX = nil
        cachedVisibleTiles.removeAll(keepingCapacity: false)
    }

    func clearPendingNudge() {
        lastNudgeBoxID = nil
        lastNudgeTime = nil
        persistDebounceItem?.cancel()
        persistDebounceItem = nil
    }
    let keyMonitor = LocalKeyMonitor()
}

enum FrameDragKind {
    case move
    case resizeLeft
    case resizeRight
}

struct StripAnchorItem: Identifiable {
    let id: String
    let gap: CGFloat
}

public struct FramesView: View {
    @Environment(\.brutalPalette) var palette
    let app: AppState
    @ObservedObject var roll: RollManager
    @ObservedObject var export: RollExportStore
    @StateObject var local = FramesLocalState()

    public init(app: AppState) {
        self.app = app
        self._roll = ObservedObject(wrappedValue: app.roll)
        self._export = ObservedObject(wrappedValue: app.roll.export)
    }

    var boxes: [FrameBox] { roll.boxes }
    var meta: RollMeta? { roll.meta }

    var selectedIndex: Int? {
        guard let sid = roll.selectedBoxID else { return nil }
        return boxes.firstIndex(where: { $0.id == sid })
    }

    var computedStartRow: Int {
        guard !local.showLeader else { return 0 }
        let minBoxR0 = boxes.map(\.r0).min() ?? 0
        return minBoxR0 > 0 ? max(0, minBoxR0 - 450) : 0
    }

    var activeStartRow: Int {
        local.frozenStartRow ?? computedStartRow
    }

    public var body: some View {
        VStack(spacing: 0) {
            toolbar
            BrutalDivider(thickness: 1.5)
            if let err = roll.lastError, !err.isEmpty, roll.previewStripImage != nil {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.octagon.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(palette.dangerText)
                    Text(err)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(palette.dangerText)
                        .lineLimit(2)
                    Spacer(minLength: 8)
                    Button {
                        roll.clearLastError()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .black))
                            .foregroundColor(palette.ink)
                            .frame(width: 20, height: 20)
                            .background(palette.surface2)
                            .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss error")
                    .help("Dismiss error")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                .background(palette.surface)
                .overlay(Rectangle().frame(height: 1.5).foregroundColor(palette.danger), alignment: .bottom)
            }
            stripWorkspace
            BrutalDivider(thickness: 1.5)
            footerBar
        }
        .background(palette.paper)
        .onAppear {
            installKeyMonitor()
        }
        .onChange(of: roll.isBusy) { _, busy in
            if busy {
                local.clearStripTileCache()
            }
        }
        .onChange(of: roll.previewStripImage.map(ObjectIdentifier.init)) { _, newID in
            if newID == nil {
                local.clearStripTileCache()
            }
        }
        .onDisappear {
            removeKeyMonitor()
            local.clearPendingNudge()
            local.clearStripTileCache()
            NSCursor.arrow.set()
            if roll.boxesDirty {
                roll.persistBoxes()
            }
            local.frozenStartRow = nil
            local.isRippleDragging = false
            local.activeDragBoxID = nil
            local.dragStartBoxes.removeAll()
            local.dragStartOrder.removeAll()
        }
    }

    var toolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("FRAME CROPS (\(String(boxes.count)))")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.ink)
                        if let url = roll.openedURL {
                            Text(app.rollDisplayName(for: url, isPlanar: roll.isPlanarRoll))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(palette.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(palette.surface)
                                .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
                                .layoutPriority(-1)
                        }
                    }
                    if let m = meta {
                        let filmText = roll.film == .bwc41 ? "B&W (C-41)" : (roll.film == .bw ? "Silver B&W" : (roll.film == .c41 ? "C-41" : "Slide"))
                        let fmtText = roll.format == .pano ? "Panorama" : (roll.format == .half ? "Half" : "Full")
                        Text("\(String(m.rows)) × \(String(m.cols)) ribbon px · \(filmText) · \(fmtText)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(palette.muted)
                            .lineLimit(1)
                    } else {
                        Text("No roll loaded")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(palette.muted)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    BrutalButton("−", kind: .ghost, disabled: local.zoomScale <= FramesZoom.minScale) {
                        local.zoomScale = max(FramesZoom.minScale, local.zoomScale - FramesZoom.step)
                    }
                    .accessibilityLabel("Zoom out")
                    .help("Zoom Out (−)")
                    Button {
                        local.zoomScale = 1.0
                    } label: {
                        Text("\(String(Int((local.zoomScale * 100).rounded())))%")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.ink)
                            .frame(width: 44)
                    }
                    .buttonStyle(.plain)
                    .help("Reset zoom to 100% (0)")
                    .accessibilityLabel("Reset zoom to 100 percent")
                    BrutalButton("+", kind: .ghost, disabled: local.zoomScale >= FramesZoom.maxScale) {
                        local.zoomScale = min(FramesZoom.maxScale, local.zoomScale + FramesZoom.step)
                    }
                    .accessibilityLabel("Zoom in")
                    .help("Zoom In (+)")
                }

                BrutalButton("Undo", kind: .ghost, disabled: !roll.canUndoFrames || roll.isBusy) {
                    local.clearPendingNudge()
                    roll.undoFrames()
                }
                .help("Undo frame crop change (⌘Z)")

                BrutalButton("Redo", kind: .ghost, disabled: !roll.canRedoFrames || roll.isBusy) {
                    local.clearPendingNudge()
                    roll.redoFrames()
                }
                .help("Redo frame crop change (⇧⌘Z)")

                BrutalButton("Auto-Frame", disabled: roll.isBusy || export.isExporting || meta == nil || roll.isPlanarRoll) {
                    guard confirmDestructiveReframe(title: "Re-run Auto-Frame?", detail: "This replaces current frame crops and resets any existing Adjust grades for this roll. You can undo in Frames with ⌘Z.") else { return }
                    local.clearPendingNudge()
                    roll.autoframeBoxes()
                }
                .help(roll.isPlanarRoll ? "Auto-Frame is disabled for pre-cropped planar folders" : "Re-detect frame boundaries (resets grades; undoable with ⌘Z)")

                BrutalButton("+ Add", disabled: roll.isBusy || meta == nil) {
                    local.clearPendingNudge()
                    roll.addDefaultBox()
                }
                .help("Add a new frame crop box (N)")

                BrutalButton("Delete", kind: .danger, disabled: roll.selectedBoxID == nil || roll.isBusy) {
                    local.clearPendingNudge()
                    roll.deleteSelectedBox()
                }
                .help("Delete selected frame crop box (⌫)")

                BrutalButton(roll.isBusy ? "Loading…" : "Next: Adjust →", kind: .primary, disabled: boxes.isEmpty || roll.isBusy) {
                    FramesKeyRouter.proceedToAdjust(app: app, roll: roll)
                }
                .help("Prepare frame previews and open Adjust (↩)")
            }

            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("FILM")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                        .fixedSize()
                    BrutalSegmentedControl(
                        options: [
                            (FilmKind.c41, "C-41"),
                            (FilmKind.bw, "Silver B&W"),
                            (FilmKind.bwc41, "C-41 B&W"),
                            (FilmKind.slide, "Slide")
                        ],
                        selection: Binding(
                            get: { roll.film },
                            set: { newFilm in
                                guard !roll.isBusy, newFilm != roll.film else { return }
                                let polarityFlip = (roll.film == .slide) != (newFilm == .slide)
                                if polarityFlip && hasNonDefaultGradesOrDirtyCrops {
                                    guard confirmDestructiveReframe(title: "Switch Film Type?", detail: "Switching between negative and slide re-renders the roll and may reset manual crops or grades.") else { return }
                                }
                                roll.changeFilmKind(newFilm)
                            }
                        ),
                        compact: true
                    )
                    .frame(width: 320)
                    .disabled(roll.isBusy || export.isExporting || meta == nil)
                }
                .fixedSize()

                HStack(spacing: 6) {
                    Text("FORMAT")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                        .fixedSize()
                    BrutalSegmentedControl(
                        options: [
                            (FrameFormat.full, "Full"),
                            (FrameFormat.half, "Half"),
                            (FrameFormat.pano, "Panorama")
                        ],
                        selection: Binding(
                            get: { roll.format },
                            set: { newFormat in
                                guard !roll.isBusy, !roll.isPlanarRoll, newFormat != roll.format else { return }
                                if hasNonDefaultGradesOrDirtyCrops {
                                    guard confirmDestructiveReframe(title: "Change Frame Format?", detail: "Reframing to \(newFormat == .pano ? "Panorama" : (newFormat == .half ? "Half" : "Full")) replaces current frame crops.") else { return }
                                }
                                roll.reframeForFormat(newFormat)
                            }
                        ),
                        compact: true
                    )
                    .frame(width: 228)
                    .disabled(roll.isBusy || export.isExporting || meta == nil || roll.isPlanarRoll)
                }
                .fixedSize()

                HStack(spacing: 5) {
                    Text("EDGE INSET")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                        .fixedSize()
                    BrutalButton("−", kind: .ghost, disabled: roll.isBusy || meta == nil || roll.rollEdgeInset <= 0) {
                        local.clearPendingNudge()
                        let step = NSEvent.modifierFlags.contains(.option) ? 5 : 1
                        roll.applyRollEdgeInset(max(0, roll.rollEdgeInset - step))
                    }
                    .accessibilityLabel("Decrease edge inset")
                    .help("Click: −1 px · ⌥-Click: −5 px")
                    Text("\(String(roll.rollEdgeInset)) px")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.ink)
                        .frame(width: 44)
                    BrutalButton("+", kind: .ghost, disabled: roll.isBusy || meta == nil || roll.rollEdgeInset >= 40) {
                        local.clearPendingNudge()
                        let step = NSEvent.modifierFlags.contains(.option) ? 5 : 1
                        roll.applyRollEdgeInset(min(40, roll.rollEdgeInset + step))
                    }
                    .accessibilityLabel("Increase edge inset")
                    .help("Click: +1 px · ⌥-Click: +5 px")
                }
                .fixedSize()

                BrutalCheckbox("Show Leader", isOn: $local.showLeader)
                    .fixedSize()
                    .disabled(meta == nil || roll.isPlanarRoll)
                    .help("Include unexposed film leader rows at the start of the strip (L)")

                if roll.isPlanarRoll {
                    BrutalPill("Planar — session only (export to save)", fill: palette.surface, foreground: palette.warn)
                }

                Spacer(minLength: 0)

                if local.isRippleDragging {
                    Text("⌥ RIPPLE")
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundColor(palette.accentInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.accent)
                        .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(palette.surface2)
    }

    @ViewBuilder
    var footerBar: some View {
        HStack(spacing: 8) {
            if let idx = selectedIndex, idx < boxes.count {
                let b = boxes[idx]
                Text("SELECTED: #\(String(idx + 1))  rows \(String(b.r0))…\(String(b.r1)) (\(String(b.r1 - b.r0)) px)  cols \(String(b.c0))…\(String(b.c1)) (\(String(b.c1 - b.c0)) px)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("Click empty strip to insert frame, click frame to select, drag edges to crop.")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(palette.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    KeyHintChip("←/→", "Prev/Next")
                    KeyHintChip("⇧←/→", "10px")
                    KeyHintChip("⌥⇧←/→", "1px")
                    KeyHintChip("⌥-Drag", "Ripple")
                    KeyHintChip("N", "Add")
                    KeyHintChip("⌫", "Delete")
                    KeyHintChip("↩", "Adjust")
                    KeyHintChip("?", "Keys")
                }
                .fixedSize()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        KeyHintChip("←/→", "Prev/Next")
                        KeyHintChip("⇧←/→", "10px")
                        KeyHintChip("⌥⇧←/→", "1px")
                        KeyHintChip("⌥-Drag", "Ripple")
                        KeyHintChip("N", "Add")
                        KeyHintChip("⌫", "Delete")
                        KeyHintChip("↩", "Adjust")
                        KeyHintChip("?", "Keys")
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(palette.surface2)
    }

    func updateBoxHorizontal(id: UUID, r0: Int, r1: Int) {
        guard let idx = roll.boxes.firstIndex(where: { $0.id == id }) else { return }
        var updated = roll.boxes[idx]
        if updated.r0 == r0 && updated.r1 == r1 { return }
        updated.r0 = r0
        updated.r1 = r1
        roll.boxes[idx] = updated
        roll.boxesDirty = true
    }

    var hasNonDefaultGradesOrDirtyCrops: Bool {
        if roll.boxesDirty || roll.canUndoFrames || roll.rollEdgeInset != 0 { return true }
        let def = FrameEdit()
        return roll.frameEdits.contains { $0 != def }
    }

    func confirmDestructiveReframe(title: String, detail: String) -> Bool {
        guard hasNonDefaultGradesOrDirtyCrops else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    func pickAndOpenPlanar() {
        OpenRollPanel.openPlanarFolder(app: app)
    }

    func installKeyMonitor() {
        let appRef = app
        let rollRef = roll
        let localRef = local
        local.keyMonitor.start(matching: .keyDown) { [weak appRef, weak rollRef, weak localRef] event in
            guard let appRef, let rollRef, let localRef else { return event }
            return FramesKeyRouter.handle(event, app: appRef, roll: rollRef, local: localRef)
        }
    }

    func removeKeyMonitor() {
        local.keyMonitor.stop()
    }
}

private enum FramesKeyRouter {
    @MainActor
    static func proceedToAdjust(app: AppState, roll: RollManager) {
        guard !roll.boxes.isEmpty, !roll.isBusy else { return }
        if roll.boxesDirty {
            roll.persistBoxes()
        }
        roll.preparePreviewer {
            if app.space == .frames {
                app.space = .adjust
            }
            roll.autoOrientFramesOnEnterAdjust()
        }
    }

    @MainActor
    static func handle(_ event: NSEvent, app: AppState, roll: RollManager, local: FramesLocalState) -> NSEvent? {
        guard app.space == .frames else { return event }
        guard NSApp.modalWindow == nil, NSApp.keyWindow?.isMainWindow == true else { return event }
        guard !app.showShortcutsSheet else { return event }
        if NSApp.keyWindow?.firstResponder is NSTextView {
            return event
        }

        let mods = event.modifierFlags.intersection([.shift, .option, .command, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if chars == "z" && mods == [.command] {
            if !roll.isBusy && roll.canUndoFrames {
                local.clearPendingNudge()
                roll.undoFrames()
            }
            return nil
        }
        if chars == "z" && mods == [.command, .shift] {
            if !roll.isBusy && roll.canRedoFrames {
                local.clearPendingNudge()
                roll.redoFrames()
            }
            return nil
        }

        guard !roll.isBusy else { return event }

        let boxes = roll.boxes
        let selectedIndex = roll.selectedBoxID.flatMap { id in boxes.firstIndex(where: { $0.id == id }) }

        func selectAdjacent(delta: Int) {
            guard !boxes.isEmpty else { return }
            let cur = selectedIndex ?? 0
            let next = min(max(0, cur + delta), boxes.count - 1)
            roll.selectedBoxID = boxes[next].id
        }

        func nudgeSelectedBox(deltaRow: Int) {
            guard let m = roll.meta,
                  let idx = selectedIndex,
                  roll.boxes.indices.contains(idx) else { return }
            let cur = roll.boxes[idx]
            let len = cur.r1 - cur.r0
            let maxR0 = max(0, m.rows - len)
            let newR0 = min(max(0, cur.r0 + deltaRow), maxR0)
            let newR1 = min(m.rows, newR0 + len)
            guard newR0 != cur.r0 || newR1 != cur.r1 else { return }
            let now = Date()
            let shouldCoalesce = local.lastNudgeBoxID == cur.id
                && (local.lastNudgeTime.map { now.timeIntervalSince($0) < 0.6 } ?? false)
            if !shouldCoalesce {
                roll.recordFrameUndoSnapshot()
            }
            local.lastNudgeBoxID = cur.id
            local.lastNudgeTime = now
            var updated = cur
            updated.r0 = newR0
            updated.r1 = newR1
            roll.boxes[idx] = updated
            roll.boxesDirty = true
            local.persistDebounceItem?.cancel()
            let item = DispatchWorkItem { [weak roll] in
                Task { @MainActor [weak roll] in
                    roll?.persistBoxes()
                }
            }
            local.persistDebounceItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
        }

        switch event.keyCode {
        case 123: // Left Arrow
            if mods.isEmpty {
                selectAdjacent(delta: -1)
                return nil
            } else if mods == [.shift] {
                nudgeSelectedBox(deltaRow: -10)
                return nil
            } else if mods == [.shift, .option] {
                nudgeSelectedBox(deltaRow: -1)
                return nil
            }
        case 124: // Right Arrow
            if mods.isEmpty {
                selectAdjacent(delta: 1)
                return nil
            } else if mods == [.shift] {
                nudgeSelectedBox(deltaRow: 10)
                return nil
            } else if mods == [.shift, .option] {
                nudgeSelectedBox(deltaRow: 1)
                return nil
            }
        case 51, 117: // Backspace / Forward Delete
            if mods.isEmpty {
                local.clearPendingNudge()
                roll.deleteSelectedBox()
                return nil
            }
        case 36, 76: // Return / Keypad Enter
            if mods.isEmpty {
                proceedToAdjust(app: app, roll: roll)
                return nil
            }
        default:
            break
        }

        if mods.isEmpty {
            if chars == "n", roll.meta != nil {
                local.clearPendingNudge()
                roll.addDefaultBox()
                return nil
            } else if chars == "l", roll.meta != nil, !roll.isPlanarRoll {
                local.showLeader.toggle()
                return nil
            }
        }

        if mods.isDisjoint(with: [.command, .control]) {
            if chars == "," {
                nudgeSelectedBox(deltaRow: mods.contains(.option) ? -1 : -10)
                return nil
            } else if chars == "." {
                nudgeSelectedBox(deltaRow: mods.contains(.option) ? 1 : 10)
                return nil
            }
        }

        if mods.isDisjoint(with: [.control, .option]) {
            if chars == "=" || chars == "+" {
                local.zoomScale = min(FramesZoom.maxScale, local.zoomScale + FramesZoom.step)
                return nil
            } else if chars == "-" {
                local.zoomScale = max(FramesZoom.minScale, local.zoomScale - FramesZoom.step)
                return nil
            } else if chars == "0" {
                local.zoomScale = 1.0
                return nil
            }
        }

        return event
    }
}
