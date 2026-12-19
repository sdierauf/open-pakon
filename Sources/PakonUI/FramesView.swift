import SwiftUI
import AppKit
import PakonCore
import PakonProto
import PakonImage

@MainActor
private final class FramesLocalState: ObservableObject {
    @Published var zoomScale: CGFloat = 1.0
    var dragStartBoxes: [UUID: (r0: Int, r1: Int)] = [:]
}

private enum FrameDragKind {
    case move
    case resizeLeft
    case resizeRight
}

private struct FrameOverlayView: View, Equatable {
    let index: Int
    let box: FrameBox
    let totalRows: Int
    let totalCols: Int
    let fullWidth: CGFloat
    let hiddenLeftPx: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let onSelect: () -> Void
    let onDragChanged: (CGFloat, FrameDragKind) -> Void
    let onDragEnded: () -> Void

    static func == (lhs: FrameOverlayView, rhs: FrameOverlayView) -> Bool {
        lhs.index == rhs.index
            && lhs.box == rhs.box
            && lhs.totalRows == rhs.totalRows
            && lhs.totalCols == rhs.totalCols
            && lhs.fullWidth == rhs.fullWidth
            && lhs.hiddenLeftPx == rhs.hiddenLeftPx
            && lhs.height == rhs.height
            && lhs.isSelected == rhs.isSelected
    }

    var body: some View {
        let rows = max(CGFloat(totalRows), 1)
        let cols = max(CGFloat(totalCols), 1)
        let x0 = max(0, CGFloat(box.r0) / rows * fullWidth - hiddenLeftPx)
        let x1 = max(x0 + 8, CGFloat(box.r1) / rows * fullWidth - hiddenLeftPx)
        let y0 = CGFloat(totalCols - box.c1) / cols * height
        let y1 = CGFloat(totalCols - box.c0) / cols * height
        let boxW = max(8, x1 - x0)
        let boxH = max(8, y1 - y0)

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(isSelected ? BrutalTheme.accent.opacity(0.22) : Color.white.opacity(0.10))
                .overlay(
                    Rectangle()
                        .stroke(isSelected ? BrutalTheme.accent : BrutalTheme.surface, lineWidth: isSelected ? 3 : 1.5)
                )
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("framesStrip"))
                        .onChanged { value in
                            onDragChanged(value.translation.width, .move)
                        }
                        .onEnded { _ in
                            onDragEnded()
                        }
                )

            // Frame index badge
            Text("#\(index + 1)")
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .lineLimit(1)
                .fixedSize()
                .foregroundColor(BrutalTheme.ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(isSelected ? BrutalTheme.accent : BrutalTheme.surface)
                .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1.5))
                .offset(x: 6, y: 6)

            // Left resize edge handle
            Rectangle()
                .fill(isSelected ? BrutalTheme.accent : Color.clear)
                .frame(width: 10, height: boxH)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("framesStrip"))
                        .onChanged { value in
                            onDragChanged(value.translation.width, .resizeLeft)
                        }
                        .onEnded { _ in
                            onDragEnded()
                        }
                )

            // Right resize edge handle
            Rectangle()
                .fill(isSelected ? BrutalTheme.accent : Color.clear)
                .frame(width: 10, height: boxH)
                .offset(x: max(0, boxW - 10), y: 0)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1, coordinateSpace: .named("framesStrip"))
                        .onChanged { value in
                            onDragChanged(value.translation.width, .resizeRight)
                        }
                        .onEnded { _ in
                            onDragEnded()
                        }
                )
        }
        .frame(width: boxW, height: boxH)
        .id(box.id)
        .padding(.leading, x0)
        .padding(.top, y0)
    }
}

public struct FramesView: View {
    private let app: AppState
    @ObservedObject private var roll: RollManager
    @StateObject private var local = FramesLocalState()
    @FocusState private var stripFocused: Bool

    public init(app: AppState) {
        self.app = app
        self._roll = ObservedObject(wrappedValue: app.roll)
    }

    private var boxes: [FrameBox] { roll.boxes }
    private var meta: RollMeta? { roll.meta }

    private var selectedIndex: Int? {
        guard let sid = roll.selectedBoxID else { return nil }
        return boxes.firstIndex(where: { $0.id == sid })
    }

    public var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().background(BrutalTheme.ink)
            stripWorkspace
            Divider().background(BrutalTheme.ink)
            footerBar
        }
        .background(BrutalTheme.paper)
        .focusable()
        .focused($stripFocused)
        .focusEffectDisabled()
        .onAppear {
            stripFocused = true
        }
        .onKeyPress(.leftArrow) {
            selectAdjacent(delta: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            selectAdjacent(delta: 1)
            return .handled
        }
        .onKeyPress(.delete) {
            roll.deleteSelectedBox()
            return .handled
        }
        .onKeyPress(.return) {
            proceedToAdjust()
            return .handled
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("FRAME CROPS (\(boxes.count))")
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                if let m = meta {
                    Text("\(m.rows) × \(m.cols) ribbon px · \(roll.film.name.uppercased()) · \(roll.format.rawValue)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                }
            }

            Spacer()

            HStack(spacing: 4) {
                BrutalButton("−", kind: .ghost, disabled: local.zoomScale <= 0.5) {
                    local.zoomScale = max(0.5, local.zoomScale - 0.25)
                }
                Text("\(Int((local.zoomScale * 100).rounded()))%")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .frame(width: 44)
                BrutalButton("+", kind: .ghost, disabled: local.zoomScale >= 2.5) {
                    local.zoomScale = min(2.5, local.zoomScale + 0.25)
                }
            }

            BrutalButton("+ Add Frame") {
                roll.addDefaultBox()
            }

            BrutalButton("Delete Frame", kind: .danger, disabled: roll.selectedBoxID == nil) {
                roll.deleteSelectedBox()
            }

            BrutalButton("Auto-Frame", disabled: roll.isBusy || meta == nil) {
                roll.autoframeBoxes()
            }

            BrutalButton(roll.isBusy ? "Loading..." : "Next: Adjust →", kind: .primary, disabled: boxes.isEmpty || roll.isBusy) {
                proceedToAdjust()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(BrutalTheme.surface2)
    }

    @ViewBuilder
    private var stripWorkspace: some View {
        if let cg = roll.previewStripImage, let m = meta {
            GeometryReader { geo in
                let naturalW = max(CGFloat(cg.width), 1)
                let naturalH = max(CGFloat(cg.height), 1)
                let aspect = naturalW / naturalH
                let baseH = min(max(geo.size.height - 96, 220), 340)
                let displayH = baseH * local.zoomScale
                let fullDisplayW = max(200, displayH * aspect)
                let rows = max(CGFloat(m.rows), 1)
                let viewStartRow = 0
                let hiddenLeftPx = CGFloat(viewStartRow) / rows * fullDisplayW
                let visibleW = max(200, fullDisplayW - hiddenLeftPx)

                ScrollViewReader { proxy in
                    ScrollView([.horizontal, .vertical]) {
                        VStack(alignment: .leading, spacing: 12) {
                            ZStack(alignment: .topLeading) {
                                Image(decorative: cg, scale: 1.0)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: fullDisplayW, height: displayH)
                                    .offset(x: -hiddenLeftPx)
                                    .frame(width: visibleW, height: displayH, alignment: .leading)
                                    .clipped()
                                    .border(BrutalTheme.ink, width: 2)

                                ForEach(Array(boxes.enumerated()), id: \.element.id) { idx, box in
                                    FrameOverlayView(
                                        index: idx,
                                        box: box,
                                        totalRows: m.rows,
                                        totalCols: m.cols,
                                        fullWidth: fullDisplayW,
                                        hiddenLeftPx: hiddenLeftPx,
                                        height: displayH,
                                        isSelected: roll.selectedBoxID == box.id,
                                        onSelect: {
                                            roll.selectedBoxID = box.id
                                            stripFocused = true
                                        },
                                        onDragChanged: { translationWidth, kind in
                                            handleDragChanged(
                                                boxID: box.id,
                                                meta: m,
                                                fullWidth: fullDisplayW,
                                                rows: rows,
                                                translationWidth: translationWidth,
                                                kind: kind
                                            )
                                        },
                                        onDragEnded: {
                                            handleDragEnded(boxID: box.id)
                                        }
                                    )
                                    .equatable()
                                }
                            }
                            .frame(width: visibleW, height: displayH, alignment: .topLeading)
                            .coordinateSpace(name: "framesStrip")
                            .padding(20)
                        }
                        .frame(minHeight: geo.size.height, alignment: .center)
                    }
                    .onAppear {
                        if let sid = roll.selectedBoxID {
                            proxy.scrollTo(sid, anchor: .leading)
                        }
                    }
                    .onChange(of: roll.selectedBoxID) { _, newID in
                        if let newID, local.dragStartBoxes.isEmpty {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            VStack(spacing: 12) {
                Text("No prescan preview loaded.")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)
                BrutalButton("Go to Process") { app.space = .process }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func handleDragChanged(
        boxID: UUID,
        meta m: RollMeta,
        fullWidth: CGFloat,
        rows: CGFloat,
        translationWidth: CGFloat,
        kind: FrameDragKind
    ) {
        guard let currentBox = roll.boxes.first(where: { $0.id == boxID }) else { return }
        let initial = local.dragStartBoxes[boxID] ?? (currentBox.r0, currentBox.r1)
        if local.dragStartBoxes[boxID] == nil {
            local.dragStartBoxes[boxID] = initial
        }
        if roll.selectedBoxID != boxID {
            roll.selectedBoxID = boxID
        }
        let deltaRows = Int((translationWidth / fullWidth) * rows)
        switch kind {
        case .move:
            let len = initial.r1 - initial.r0
            let newR0 = min(max(0, initial.r0 + deltaRows), max(0, m.rows - len))
            updateBox(id: boxID, r0: newR0, r1: newR0 + len)
        case .resizeLeft:
            let newR0 = max(0, min(initial.r0 + deltaRows, max(0, initial.r1 - 100)))
            updateBox(id: boxID, r0: newR0, r1: initial.r1)
        case .resizeRight:
            let newR1 = min(m.rows, max(initial.r1 + deltaRows, min(m.rows, initial.r0 + 100)))
            updateBox(id: boxID, r0: initial.r0, r1: newR1)
        }
    }

    private func handleDragEnded(boxID: UUID) {
        local.dragStartBoxes.removeValue(forKey: boxID)
        if roll.boxesDirty {
            roll.persistBoxes()
        }
    }

    private var footerBar: some View {
        HStack(spacing: 12) {
            if let idx = selectedIndex, idx < boxes.count {
                let b = boxes[idx]
                Text("SELECTED: #\(idx + 1)  rows \(b.r0)…\(b.r1) (\(b.r1 - b.r0) px)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
            } else {
                Text("Click any frame on the strip to select, drag center to slide, drag edges to trim.")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)
            }

            if roll.isBusy {
                Spacer()
                BrutalProgressBar(fraction: roll.progressFraction, label: roll.progressStep)
                    .frame(width: 260)
            }

            Spacer()

            KeyHintChip("← / →", "Prev/Next")
            KeyHintChip("⌫", "Delete")
            KeyHintChip("↩", "Adjust")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(BrutalTheme.surface2)
    }

    private func updateBox(id: UUID, r0: Int, r1: Int) {
        guard let idx = roll.boxes.firstIndex(where: { $0.id == id }) else { return }
        var updated = roll.boxes[idx]
        if updated.r0 == r0 && updated.r1 == r1 { return }
        updated.r0 = r0
        updated.r1 = r1
        roll.boxes[idx] = updated
        roll.boxesDirty = true
    }

    private func selectAdjacent(delta: Int) {
        guard !boxes.isEmpty else { return }
        let cur = selectedIndex ?? 0
        let next = min(max(0, cur + delta), boxes.count - 1)
        roll.selectedBoxID = boxes[next].id
    }

    private func proceedToAdjust() {
        guard !boxes.isEmpty, !roll.isBusy else { return }
        if roll.boxesDirty {
            roll.persistBoxes()
        }
        roll.preparePreviewer {
            if app.space == .frames {
                app.space = .adjust
            }
        }
    }
}
