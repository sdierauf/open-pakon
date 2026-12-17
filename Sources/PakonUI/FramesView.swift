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

public struct FramesView: View {
    @ObservedObject var app: AppState
    @StateObject private var local = FramesLocalState()

    public init(app: AppState) {
        self.app = app
    }

    private var boxes: [FrameBox] { app.roll.boxes }
    private var meta: RollMeta? { app.roll.meta }

    private var selectedIndex: Int? {
        guard let sid = app.roll.selectedBoxID else { return nil }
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
        .onKeyPress(.leftArrow) {
            selectAdjacent(delta: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            selectAdjacent(delta: 1)
            return .handled
        }
        .onKeyPress(.delete) {
            app.roll.deleteSelectedBox()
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
                    Text("\(m.rows) × \(m.cols) ribbon px · \(app.roll.film.name.uppercased()) · \(app.roll.format.rawValue)")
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
                app.roll.addDefaultBox()
            }

            BrutalButton("Delete Frame", kind: .danger, disabled: app.roll.selectedBoxID == nil) {
                app.roll.deleteSelectedBox()
            }

            BrutalButton("Auto-Frame", disabled: app.roll.isBusy || meta == nil) {
                app.roll.autoframeBoxes()
            }

            BrutalButton(app.roll.isBusy ? "Loading..." : "Next: Adjust →", kind: .primary, disabled: boxes.isEmpty || app.roll.isBusy) {
                proceedToAdjust()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(BrutalTheme.surface2)
    }

    @ViewBuilder
    private var stripWorkspace: some View {
        if let cg = app.roll.previewStripImage, let m = meta {
            GeometryReader { geo in
                let naturalW = max(CGFloat(cg.width), 1)
                let naturalH = max(CGFloat(cg.height), 1)
                let aspect = naturalW / naturalH
                let baseH = min(max(geo.size.height - 96, 220), 340)
                let displayH = baseH * local.zoomScale
                let fullDisplayW = max(200, displayH * aspect)
                let rows = max(CGFloat(m.rows), 1)
                let viewStartRow = max(0, (boxes.map(\.r0).min() ?? 0) - 450)
                let hiddenLeftPx = CGFloat(viewStartRow) / rows * fullDisplayW
                let visibleW = max(200, fullDisplayW - hiddenLeftPx)

                ScrollViewReader { proxy in
                    ScrollView([.horizontal, .vertical]) {
                        VStack(alignment: .leading, spacing: 12) {
                            ZStack(alignment: .topLeading) {
                                Image(nsImage: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)))
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: fullDisplayW, height: displayH)
                                    .offset(x: -hiddenLeftPx)
                                    .frame(width: visibleW, height: displayH, alignment: .leading)
                                    .clipped()
                                    .border(BrutalTheme.ink, width: 2)

                                ForEach(Array(boxes.enumerated()), id: \.element.id) { idx, box in
                                    frameOverlay(
                                        index: idx,
                                        box: box,
                                        meta: m,
                                        fullWidth: fullDisplayW,
                                        hiddenLeftPx: hiddenLeftPx,
                                        height: displayH
                                    )
                                }
                            }
                            .frame(width: visibleW, height: displayH, alignment: .topLeading)
                            .padding(20)
                        }
                        .frame(minHeight: geo.size.height, alignment: .center)
                    }
                    .onAppear {
                        if let sid = app.roll.selectedBoxID {
                            proxy.scrollTo(sid, anchor: .leading)
                        }
                    }
                    .onChange(of: app.roll.selectedBoxID) { _, newID in
                        if let newID {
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

    private func frameOverlay(index: Int, box: FrameBox, meta m: RollMeta, fullWidth: CGFloat, hiddenLeftPx: CGFloat, height: CGFloat) -> some View {
        let rows = max(CGFloat(m.rows), 1)
        let cols = max(CGFloat(m.cols), 1)
        let x0 = max(0, CGFloat(box.r0) / rows * fullWidth - hiddenLeftPx)
        let x1 = max(x0 + 8, CGFloat(box.r1) / rows * fullWidth - hiddenLeftPx)
        let y0 = CGFloat(m.cols - box.c1) / cols * height
        let y1 = CGFloat(m.cols - box.c0) / cols * height
        let boxW = max(8, x1 - x0)
        let boxH = max(8, y1 - y0)
        let isSelected = app.roll.selectedBoxID == box.id

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(isSelected ? BrutalTheme.accent.opacity(0.22) : Color.white.opacity(0.10))
                .overlay(
                    Rectangle()
                        .stroke(isSelected ? BrutalTheme.accent : BrutalTheme.surface, lineWidth: isSelected ? 3 : 1.5)
                )
                .contentShape(Rectangle())
                .onTapGesture {
                    app.roll.selectedBoxID = box.id
                }
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            app.roll.selectedBoxID = box.id
                            let initial = local.dragStartBoxes[box.id] ?? (box.r0, box.r1)
                            if local.dragStartBoxes[box.id] == nil {
                                local.dragStartBoxes[box.id] = initial
                            }
                            let deltaRows = Int((value.translation.width / fullWidth) * rows)
                            let len = initial.r1 - initial.r0
                            let newR0 = min(max(0, initial.r0 + deltaRows), max(0, m.rows - len))
                            updateBox(id: box.id, r0: newR0, r1: newR0 + len)
                        }
                        .onEnded { _ in
                            local.dragStartBoxes.removeValue(forKey: box.id)
                            app.roll.persistBoxes()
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
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            app.roll.selectedBoxID = box.id
                            let initial = local.dragStartBoxes[box.id] ?? (box.r0, box.r1)
                            if local.dragStartBoxes[box.id] == nil {
                                local.dragStartBoxes[box.id] = initial
                            }
                            let deltaRows = Int((value.translation.width / fullWidth) * rows)
                            let newR0 = min(max(0, initial.r0 + deltaRows), initial.r1 - 100)
                            updateBox(id: box.id, r0: newR0, r1: initial.r1)
                        }
                        .onEnded { _ in
                            local.dragStartBoxes.removeValue(forKey: box.id)
                            app.roll.persistBoxes()
                        }
                )

            // Right resize edge handle
            Rectangle()
                .fill(isSelected ? BrutalTheme.accent : Color.clear)
                .frame(width: 10, height: boxH)
                .offset(x: max(0, boxW - 10), y: 0)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            app.roll.selectedBoxID = box.id
                            let initial = local.dragStartBoxes[box.id] ?? (box.r0, box.r1)
                            if local.dragStartBoxes[box.id] == nil {
                                local.dragStartBoxes[box.id] = initial
                            }
                            let deltaRows = Int((value.translation.width / fullWidth) * rows)
                            let newR1 = max(initial.r0 + 100, min(m.rows, initial.r1 + deltaRows))
                            updateBox(id: box.id, r0: initial.r0, r1: newR1)
                        }
                        .onEnded { _ in
                            local.dragStartBoxes.removeValue(forKey: box.id)
                            app.roll.persistBoxes()
                        }
                )
        }
        .frame(width: boxW, height: boxH)
        .padding(.leading, x0)
        .padding(.top, y0)
        .id(box.id)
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

            if app.roll.isBusy {
                Spacer()
                BrutalProgressBar(fraction: app.roll.progressFraction, label: app.roll.progressStep)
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
        guard let idx = app.roll.boxes.firstIndex(where: { $0.id == id }) else { return }
        app.roll.boxes[idx].r0 = r0
        app.roll.boxes[idx].r1 = r1
    }

    private func selectAdjacent(delta: Int) {
        guard !boxes.isEmpty else { return }
        let cur = selectedIndex ?? 0
        let next = min(max(0, cur + delta), boxes.count - 1)
        app.roll.selectedBoxID = boxes[next].id
    }

    private func proceedToAdjust() {
        guard !boxes.isEmpty, !app.roll.isBusy else { return }
        app.roll.persistBoxes()
        app.roll.preparePreviewer {
            app.space = .adjust
        }
    }
}
