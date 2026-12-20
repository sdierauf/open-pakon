import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonProto
import PakonImage

@MainActor
private final class FramesLocalState: ObservableObject {
    @Published var zoomScale: CGFloat = 1.0
    @Published var showLeader: Bool = false
    @Published var frozenStartRow: Int? = nil
    @Published var isRippleDragging: Bool = false
    @Published var activeDragBoxID: UUID? = nil

    var dragStartBoxes: [UUID: (r0: Int, c0: Int, r1: Int, c1: Int)] = [:]
    var dragStartOrder: [UUID] = []
    var suppressNextSelectionScroll: Bool = false
    var lastAutoScrolledPreview: URL? = nil
    var keyMonitor: Any? = nil
}

private enum FrameDragKind {
    case move
    case resizeLeft
    case resizeRight
    case resizeTop
    case resizeBottom
}

private struct StripAnchorItem: Identifiable {
    let id: String
    let gap: CGFloat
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
    let isRippleActive: Bool
    let onSelect: () -> Void
    let onDragChanged: (CGSize, FrameDragKind) -> Void
    let onDragEnded: (FrameDragKind) -> Void

    static func == (lhs: FrameOverlayView, rhs: FrameOverlayView) -> Bool {
        lhs.index == rhs.index
            && lhs.box == rhs.box
            && lhs.totalRows == rhs.totalRows
            && lhs.totalCols == rhs.totalCols
            && lhs.fullWidth == rhs.fullWidth
            && lhs.hiddenLeftPx == rhs.hiddenLeftPx
            && lhs.height == rhs.height
            && lhs.isSelected == rhs.isSelected
            && lhs.isRippleActive == rhs.isRippleActive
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
        let sideHandleH = boxH > 24 ? boxH - 16 : boxH
        let sideHandleY: CGFloat = boxH > 24 ? 8 : 0
        let vertHandleW = boxW > 28 ? boxW - 20 : boxW
        let vertHandleX: CGFloat = boxW > 28 ? 10 : 0

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(isSelected ? BrutalTheme.accent.opacity(0.20) : Color.white.opacity(0.08))
                .overlay(
                    Rectangle()
                        .stroke(isSelected ? BrutalTheme.accent : BrutalTheme.surface, lineWidth: isSelected ? 2.5 : 1.5)
                )
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelect)
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named("framesStrip"))
                        .onChanged { value in
                            onDragChanged(value.translation, .move)
                        }
                        .onEnded { _ in
                            onDragEnded(.move)
                        }
                )

            // Frame index & ripple badges
            HStack(spacing: 4) {
                Text("#\(String(index + 1))")
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundColor(BrutalTheme.ink)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(isSelected ? BrutalTheme.accent : BrutalTheme.surface)
                    .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1.5))

                if isRippleActive {
                    Text("⌥ RIPPLE")
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundColor(BrutalTheme.ink)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(BrutalTheme.accent)
                        .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1.5))
                }
            }
            .offset(x: 6, y: 6)
            .allowsHitTesting(false)

            // Left resize edge handle (r0)
            ZStack(alignment: .leading) {
                Color.clear
                if isSelected {
                    Rectangle()
                        .fill(BrutalTheme.accent)
                        .frame(width: 4, height: sideHandleH)
                }
            }
            .frame(width: 10, height: sideHandleH)
            .offset(x: 0, y: sideHandleY)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("framesStrip"))
                    .onChanged { value in
                        onDragChanged(value.translation, .resizeLeft)
                    }
                    .onEnded { _ in
                        onDragEnded(.resizeLeft)
                    }
            )

            // Right resize edge handle (r1)
            ZStack(alignment: .trailing) {
                Color.clear
                if isSelected {
                    Rectangle()
                        .fill(BrutalTheme.accent)
                        .frame(width: 4, height: sideHandleH)
                }
            }
            .frame(width: 10, height: sideHandleH)
            .offset(x: max(0, boxW - 10), y: sideHandleY)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("framesStrip"))
                    .onChanged { value in
                        onDragChanged(value.translation, .resizeRight)
                    }
                    .onEnded { _ in
                        onDragEnded(.resizeRight)
                    }
            )

            // Top vertical crop handle (c1)
            ZStack(alignment: .top) {
                Color.clear
                if isSelected {
                    HStack {
                        Spacer()
                        Rectangle()
                            .fill(BrutalTheme.accent)
                            .frame(width: min(36, vertHandleW), height: 4)
                            .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1))
                        Spacer()
                    }
                }
            }
            .frame(width: vertHandleW, height: 10)
            .offset(x: vertHandleX, y: 0)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("framesStrip"))
                    .onChanged { value in
                        onDragChanged(value.translation, .resizeTop)
                    }
                    .onEnded { _ in
                        onDragEnded(.resizeTop)
                    }
            )

            // Bottom vertical crop handle (c0)
            ZStack(alignment: .bottom) {
                Color.clear
                if isSelected {
                    HStack {
                        Spacer()
                        Rectangle()
                            .fill(BrutalTheme.accent)
                            .frame(width: min(36, vertHandleW), height: 4)
                            .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1))
                        Spacer()
                    }
                }
            }
            .frame(width: vertHandleW, height: 10)
            .offset(x: vertHandleX, y: max(0, boxH - 10))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("framesStrip"))
                    .onChanged { value in
                        onDragChanged(value.translation, .resizeBottom)
                    }
                    .onEnded { _ in
                        onDragEnded(.resizeBottom)
                    }
            )
        }
        .frame(width: boxW, height: boxH)
        .padding(.leading, x0)
        .padding(.top, y0)
    }
}

public struct FramesView: View {
    private let app: AppState
    @ObservedObject private var roll: RollManager
    @StateObject private var local = FramesLocalState()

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

    private var computedStartRow: Int {
        guard !local.showLeader else { return 0 }
        let minBoxR0 = boxes.map(\.r0).min() ?? 0
        return minBoxR0 > 0 ? max(0, minBoxR0 - 450) : 0
    }

    private var activeStartRow: Int {
        local.frozenStartRow ?? computedStartRow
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
        .onAppear {
            installKeyMonitor()
        }
        .onDisappear {
            removeKeyMonitor()
            local.frozenStartRow = nil
            local.isRippleDragging = false
            local.activeDragBoxID = nil
            local.dragStartBoxes.removeAll()
            local.dragStartOrder.removeAll()
        }
    }

    private var toolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("FRAME CROPS (\(String(boxes.count)))")
                            .font(.system(size: 12, weight: .bold, design: .monospaced))
                            .foregroundColor(BrutalTheme.ink)
                        if let url = roll.openedURL {
                            Text(app.rollDisplayName(for: url, isPlanar: roll.isPlanarRoll))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(BrutalTheme.surface)
                                .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1))
                        }
                    }
                    if let m = meta {
                        Text("\(String(m.rows)) × \(String(m.cols)) ribbon px · \(roll.film.name.uppercased()) · \(roll.format.rawValue)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                    } else {
                        Text("No roll loaded")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                    }
                }

                Spacer(minLength: 8)

                HStack(spacing: 4) {
                    BrutalButton("−", kind: .ghost, disabled: local.zoomScale <= 0.5) {
                        local.zoomScale = max(0.5, local.zoomScale - 0.25)
                    }
                    Text("\(String(Int((local.zoomScale * 100).rounded())))%")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.ink)
                        .frame(width: 44)
                    BrutalButton("+", kind: .ghost, disabled: local.zoomScale >= 2.5) {
                        local.zoomScale = min(2.5, local.zoomScale + 0.25)
                    }
                }

                BrutalButton("Undo", kind: .ghost, disabled: !roll.canUndoFrames || roll.isBusy) {
                    roll.undoFrames()
                }

                BrutalButton("Redo", kind: .ghost, disabled: !roll.canRedoFrames || roll.isBusy) {
                    roll.redoFrames()
                }

                BrutalButton("Auto-Frame", disabled: roll.isBusy || meta == nil) {
                    roll.autoframeBoxes()
                }

                BrutalButton("+ Add", disabled: roll.isBusy || meta == nil) {
                    roll.addDefaultBox()
                }

                BrutalButton("Delete", kind: .danger, disabled: roll.selectedBoxID == nil || roll.isBusy) {
                    roll.deleteSelectedBox()
                }

                BrutalButton(roll.isBusy ? "Loading..." : "Next: Adjust →", kind: .primary, disabled: boxes.isEmpty || roll.isBusy) {
                    proceedToAdjust()
                }
            }

            HStack(spacing: 14) {
                HStack(spacing: 6) {
                    Text("FILM")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                    BrutalSegmentedControl(
                        options: [
                            (FilmKind.c41, "C-41"),
                            (FilmKind.bw, "B&W"),
                            (FilmKind.bwc41, "B&W C-41"),
                            (FilmKind.slide, "Slide")
                        ],
                        selection: Binding(
                            get: { roll.film },
                            set: { newFilm in
                                guard !roll.isBusy, newFilm != roll.film else { return }
                                roll.changeFilmKind(newFilm)
                            }
                        ),
                        compact: true
                    )
                    .frame(width: 304)
                    .disabled(roll.isBusy || meta == nil)
                }

                HStack(spacing: 6) {
                    Text("FORMAT")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                    BrutalSegmentedControl(
                        options: [
                            (FrameFormat.full, "Full"),
                            (FrameFormat.half, "Half"),
                            (FrameFormat.pano, "Panorama")
                        ],
                        selection: Binding(
                            get: { roll.format },
                            set: { newFormat in
                                guard !roll.isBusy, newFormat != roll.format else { return }
                                roll.reframeForFormat(newFormat)
                            }
                        ),
                        compact: true
                    )
                    .frame(width: 228)
                    .disabled(roll.isBusy || meta == nil)
                }

                HStack(spacing: 5) {
                    Text("EDGE INSET")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                    BrutalButton("−", kind: .ghost, disabled: roll.isBusy || meta == nil || roll.rollEdgeInset <= 0) {
                        let step = NSEvent.modifierFlags.contains(.option) ? 5 : 1
                        roll.applyRollEdgeInset(max(0, roll.rollEdgeInset - step))
                    }
                    Text("\(String(roll.rollEdgeInset)) px")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.ink)
                        .frame(width: 44)
                    BrutalButton("+", kind: .ghost, disabled: roll.isBusy || meta == nil || roll.rollEdgeInset >= 40) {
                        let step = NSEvent.modifierFlags.contains(.option) ? 5 : 1
                        roll.applyRollEdgeInset(min(40, roll.rollEdgeInset + step))
                    }
                }

                BrutalCheckbox("Show Leader", isOn: $local.showLeader)
                    .disabled(meta == nil)

                Spacer()

                if local.isRippleDragging {
                    Text("⌥ RIPPLE")
                        .font(.system(size: 11, weight: .black, design: .monospaced))
                        .foregroundColor(BrutalTheme.ink)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(BrutalTheme.accent)
                        .overlay(Rectangle().stroke(BrutalTheme.ink, lineWidth: 1.5))
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(BrutalTheme.surface2)
    }

    @ViewBuilder
    private var stripWorkspace: some View {
        if roll.isBusy {
            busyProgressView
        } else if let cg = roll.previewStripImage, let m = meta {
            GeometryReader { geo in
                let naturalW = max(CGFloat(cg.width), 1)
                let naturalH = max(CGFloat(cg.height), 1)
                let aspect = naturalW / naturalH
                let baseH = min(max(geo.size.height - 96, 220), 340)
                let displayH = baseH * local.zoomScale
                let fullDisplayW = max(200, displayH * aspect)
                let rows = max(CGFloat(m.rows), 1)
                let viewStartRow = activeStartRow
                let hiddenLeftPx = CGFloat(viewStartRow) / rows * fullDisplayW
                let visibleW = max(200, fullDisplayW - hiddenLeftPx)
                let anchors = buildScrollAnchors(
                    boxes: boxes,
                    rows: rows,
                    fullWidth: fullDisplayW,
                    hiddenLeftPx: hiddenLeftPx,
                    visibleWidth: visibleW
                )

                ScrollViewReader { proxy in
                    ScrollView([.horizontal, .vertical]) {
                        VStack(alignment: .leading, spacing: 12) {
                            ZStack(alignment: .topLeading) {
                                // Linear zero-width anchor strip for reliable ScrollViewReader positioning
                                HStack(alignment: .top, spacing: 0) {
                                    ForEach(anchors) { item in
                                        if item.gap > 0 {
                                            Color.clear.frame(width: item.gap, height: 1)
                                        }
                                        Color.clear
                                            .frame(width: 0, height: 1)
                                            .id(item.id)
                                    }
                                }
                                .frame(width: visibleW, height: 1, alignment: .topLeading)
                                .allowsHitTesting(false)

                                Image(decorative: cg, scale: 1.0)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: fullDisplayW, height: displayH)
                                    .offset(x: -hiddenLeftPx)
                                    .frame(width: visibleW, height: displayH, alignment: .leading)
                                    .clipped()
                                    .border(BrutalTheme.ink, width: 2)
                                    .contentShape(Rectangle())
                                    .gesture(
                                        SpatialTapGesture(coordinateSpace: .named("framesStrip"))
                                            .onEnded { value in
                                                handleStripTap(
                                                    location: value.location,
                                                    meta: m,
                                                    fullWidth: fullDisplayW,
                                                    hiddenLeftPx: hiddenLeftPx,
                                                    height: displayH
                                                )
                                            }
                                    )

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
                                        isRippleActive: local.isRippleDragging && local.activeDragBoxID == box.id,
                                        onSelect: {
                                            local.suppressNextSelectionScroll = true
                                            roll.selectedBoxID = box.id
                                        },
                                        onDragChanged: { translation, kind in
                                            handleDragChanged(
                                                boxID: box.id,
                                                meta: m,
                                                fullWidth: fullDisplayW,
                                                height: displayH,
                                                rows: rows,
                                                translation: translation,
                                                kind: kind
                                            )
                                        },
                                        onDragEnded: { kind in
                                            handleDragEnded(boxID: box.id, meta: m, kind: kind)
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
                        scrollInitialFrameIfNeeded(proxy: proxy, previewURL: m.preview)
                    }
                    .onChange(of: m.preview) { _, newPreview in
                        local.frozenStartRow = nil
                        scrollInitialFrameIfNeeded(proxy: proxy, previewURL: newPreview, force: true)
                    }
                    .onChange(of: local.showLeader) { _, _ in
                        local.frozenStartRow = nil
                        if let sid = roll.selectedBoxID {
                            DispatchQueue.main.async {
                                proxy.scrollTo(centerAnchorID(for: sid), anchor: .center)
                            }
                        }
                    }
                    .onChange(of: roll.selectedBoxID) { _, newID in
                        if local.suppressNextSelectionScroll {
                            local.suppressNextSelectionScroll = false
                            return
                        }
                        if let newID, local.dragStartBoxes.isEmpty {
                            let isFirst = (newID == boxes.first?.id)
                            DispatchQueue.main.async {
                                if isFirst {
                                    proxy.scrollTo(leadAnchorID(for: newID), anchor: .leading)
                                } else {
                                    proxy.scrollTo(centerAnchorID(for: newID), anchor: .center)
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            emptyStateView
        }
    }

    private var busyProgressView: some View {
        ZStack {
            BrutalTheme.paper.ignoresSafeArea()
            BrutalCard(roll.busyTitle) {
                VStack(alignment: .leading, spacing: 12) {
                    BrutalProgressBar(
                        fraction: roll.progressFraction,
                        label: roll.progressStep.isEmpty ? "Working..." : roll.progressStep
                    )
                    HStack {
                        Text(roll.busyTitle == "PREPARING PREVIEWS"
                             ? "Please wait while OpenPakon prepares frame previews."
                             : "Please wait while OpenPakon prepares the roll strip.")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                        Spacer()
                        BrutalButton("Cancel", kind: .danger) {
                            roll.cancelPrescan()
                        }
                    }
                }
            }
            .frame(maxWidth: 460)
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyStateView: some View {
        ZStack {
            BrutalTheme.paper.ignoresSafeArea()
            BrutalCard("NO ROLL LOADED") {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Open a .raw roll file or a planar folder to inspect the prescan strip and refine frame crops.")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    if let err = roll.lastError, !err.isEmpty {
                        Text(err)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(BrutalTheme.danger)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(BrutalTheme.surface2)
                            .overlay(Rectangle().stroke(BrutalTheme.danger, lineWidth: 1.5))
                    }

                    HStack(spacing: 10) {
                        BrutalButton("Open .raw…", kind: .primary) {
                            pickAndOpenRaw()
                        }
                        BrutalButton("Open Planar Folder…") {
                            pickAndOpenPlanar()
                        }
                        Spacer()
                        BrutalButton("Home", kind: .ghost) {
                            app.space = .home
                        }
                    }
                }
            }
            .frame(maxWidth: 480)
            .padding(24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func leadAnchorID(for id: UUID) -> String {
        "strip-lead-\(id.uuidString)"
    }

    private func centerAnchorID(for id: UUID) -> String {
        "strip-center-\(id.uuidString)"
    }

    private func buildScrollAnchors(
        boxes: [FrameBox],
        rows: CGFloat,
        fullWidth: CGFloat,
        hiddenLeftPx: CGFloat,
        visibleWidth: CGFloat
    ) -> [StripAnchorItem] {
        var rawPoints: [(id: String, x: CGFloat)] = []
        rawPoints.reserveCapacity(boxes.count * 2)
        for box in boxes {
            let x0 = max(0, CGFloat(box.r0) / rows * fullWidth - hiddenLeftPx)
            let x1 = max(x0 + 8, CGFloat(box.r1) / rows * fullWidth - hiddenLeftPx)
            let leadX = min(visibleWidth, max(0, x0 - 16))
            let centerX = min(visibleWidth, max(0, (x0 + x1) * 0.5))
            rawPoints.append((leadAnchorID(for: box.id), leadX))
            rawPoints.append((centerAnchorID(for: box.id), centerX))
        }
        rawPoints.sort { $0.x < $1.x }

        var items: [StripAnchorItem] = []
        items.reserveCapacity(rawPoints.count)
        var prevX: CGFloat = 0
        for pt in rawPoints {
            let gap = max(0, pt.x - prevX)
            items.append(StripAnchorItem(id: pt.id, gap: gap))
            prevX = max(prevX, pt.x)
        }
        return items
    }

    private func scrollInitialFrameIfNeeded(proxy: ScrollViewProxy, previewURL: URL, force: Bool = false) {
        if !force, local.lastAutoScrolledPreview == previewURL { return }
        guard let firstID = boxes.first?.id ?? roll.selectedBoxID else { return }
        local.lastAutoScrolledPreview = previewURL
        DispatchQueue.main.async {
            proxy.scrollTo(leadAnchorID(for: firstID), anchor: .leading)
        }
    }

    private func handleStripTap(
        location: CGPoint,
        meta m: RollMeta,
        fullWidth: CGFloat,
        hiddenLeftPx: CGFloat,
        height: CGFloat
    ) {
        guard !roll.isBusy else { return }
        let rows = max(CGFloat(m.rows), 1)
        let cols = max(CGFloat(m.cols), 1)
        let clickedRow = Int(((location.x + hiddenLeftPx) / fullWidth) * rows)
        let clampedRow = min(max(0, clickedRow), max(0, m.rows - 1))
        let clickedCol = m.cols - Int((location.y / max(height, 1)) * cols)

        let insideExisting = boxes.contains { box in
            clampedRow >= box.r0 && clampedRow <= box.r1 && clickedCol >= box.c0 && clickedCol <= box.c1
        }
        guard !insideExisting else { return }

        roll.addBox(atRow: clampedRow)
    }

    private func handleDragChanged(
        boxID: UUID,
        meta m: RollMeta,
        fullWidth: CGFloat,
        height: CGFloat,
        rows: CGFloat,
        translation: CGSize,
        kind: FrameDragKind
    ) {
        guard !roll.isBusy else { return }

        if local.activeDragBoxID != boxID || local.dragStartBoxes.isEmpty {
            local.activeDragBoxID = boxID
            local.frozenStartRow = activeStartRow
            local.dragStartOrder = roll.boxes.map(\.id)
            local.dragStartBoxes = Dictionary(uniqueKeysWithValues: roll.boxes.map {
                ($0.id, (r0: $0.r0, c0: $0.c0, r1: $0.r1, c1: $0.c1))
            })
        }

        guard let initial = local.dragStartBoxes[boxID] else { return }

        if roll.selectedBoxID != boxID {
            local.suppressNextSelectionScroll = true
            roll.selectedBoxID = boxID
        }

        let deltaRows = Int((translation.width / max(fullWidth, 1)) * rows)
        let cols = max(CGFloat(m.cols), 1)
        let deltaCols = Int((translation.height / max(height, 1)) * cols)
        let minSpan = min(64, m.cols)

        switch kind {
        case .move:
            let isOption = NSEvent.modifierFlags.contains(.option)
            local.isRippleDragging = isOption
            if let dragIdx = local.dragStartOrder.firstIndex(of: boxID) {
                if isOption {
                    for i in dragIdx..<local.dragStartOrder.count {
                        let id = local.dragStartOrder[i]
                        guard let start = local.dragStartBoxes[id] else { continue }
                        let len = start.r1 - start.r0
                        let maxR0 = max(0, m.rows - len)
                        let newR0 = min(max(0, start.r0 + deltaRows), maxR0)
                        updateBoxHorizontal(id: id, r0: newR0, r1: min(m.rows, newR0 + len))
                    }
                } else {
                    let len = initial.r1 - initial.r0
                    let maxR0 = max(0, m.rows - len)
                    let newR0 = min(max(0, initial.r0 + deltaRows), maxR0)
                    updateBoxHorizontal(id: boxID, r0: newR0, r1: min(m.rows, newR0 + len))
                    // Restore subsequent boxes if Option was released mid-drag
                    if dragIdx + 1 < local.dragStartOrder.count {
                        for i in (dragIdx + 1)..<local.dragStartOrder.count {
                            let id = local.dragStartOrder[i]
                            if let start = local.dragStartBoxes[id] {
                                updateBoxHorizontal(id: id, r0: start.r0, r1: start.r1)
                            }
                        }
                    }
                }
            }

        case .resizeLeft:
            local.isRippleDragging = false
            let newR0 = max(0, min(initial.r0 + deltaRows, max(0, initial.r1 - 100)))
            updateBoxHorizontal(id: boxID, r0: newR0, r1: initial.r1)

        case .resizeRight:
            local.isRippleDragging = false
            let newR1 = min(m.rows, max(initial.r1 + deltaRows, min(m.rows, initial.r0 + 100)))
            updateBoxHorizontal(id: boxID, r0: initial.r0, r1: newR1)

        case .resizeTop:
            local.isRippleDragging = false
            let newC1 = min(m.cols, max(initial.c1 - deltaCols, initial.c0 + minSpan))
            updateBoxVertical(id: boxID, c0: initial.c0, c1: newC1)

        case .resizeBottom:
            local.isRippleDragging = false
            let newC0 = max(0, min(initial.c0 - deltaCols, initial.c1 - minSpan))
            updateBoxVertical(id: boxID, c0: newC0, c1: initial.c1)
        }
    }

    private func handleDragEnded(boxID: UUID, meta m: RollMeta, kind: FrameDragKind) {
        let wasRipple = local.isRippleDragging
        let startBoxes = local.dragStartBoxes
        let startOrder = local.dragStartOrder

        local.isRippleDragging = false
        local.frozenStartRow = nil
        local.activeDragBoxID = nil
        local.dragStartBoxes.removeAll()
        local.dragStartOrder.removeAll()

        guard let initial = startBoxes[boxID],
              let currentIdx = roll.boxes.firstIndex(where: { $0.id == boxID }) else {
            return
        }
        let current = roll.boxes[currentIdx]

        switch kind {
        case .resizeTop, .resizeBottom:
            if current.c0 != initial.c0 || current.c1 != initial.c1 {
                let finalC0 = current.c0
                let finalC1 = current.c1
                // Restore pre-drag vertical bounds so updateBoxVerticalCrop records a clean undo snapshot
                roll.boxes[currentIdx].c0 = initial.c0
                roll.boxes[currentIdx].c1 = initial.c1
                roll.updateBoxVerticalCrop(at: currentIdx, c0: finalC0, c1: finalC1)
            }

        case .move:
            if wasRipple, let dragIdx = startOrder.firstIndex(of: boxID) {
                let deltaRow = current.r0 - initial.r0
                if deltaRow != 0 {
                    // Restore pre-drag coordinates so rippleMoveBox records one clean undo snapshot
                    for i in roll.boxes.indices {
                        let id = roll.boxes[i].id
                        if let s = startBoxes[id] {
                            roll.boxes[i].r0 = s.r0
                            roll.boxes[i].r1 = s.r1
                        }
                    }
                    roll.rippleMoveBox(at: dragIdx, deltaRow: deltaRow)
                }
            } else if current.r0 != initial.r0 || current.r1 != initial.r1 {
                let finalR0 = current.r0
                let finalR1 = current.r1
                roll.boxes[currentIdx].r0 = initial.r0
                roll.boxes[currentIdx].r1 = initial.r1
                roll.recordFrameUndoSnapshot()
                roll.boxes[currentIdx].r0 = finalR0
                roll.boxes[currentIdx].r1 = finalR1
                roll.boxesDirty = true
                roll.persistBoxes()
            }

        case .resizeLeft, .resizeRight:
            if current.r0 != initial.r0 || current.r1 != initial.r1 {
                let finalR0 = current.r0
                let finalR1 = current.r1
                roll.boxes[currentIdx].r0 = initial.r0
                roll.boxes[currentIdx].r1 = initial.r1
                roll.recordFrameUndoSnapshot()
                roll.boxes[currentIdx].r0 = finalR0
                roll.boxes[currentIdx].r1 = finalR1
                roll.boxesDirty = true
                roll.persistBoxes()
            }
        }

        _ = m
    }

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let idx = selectedIndex, idx < boxes.count {
                let b = boxes[idx]
                Text("SELECTED: #\(String(idx + 1))  rows \(String(b.r0))…\(String(b.r1)) (\(String(b.r1 - b.r0)) px)  cols \(String(b.c0))…\(String(b.c1)) (\(String(b.c1 - b.c0)) px)")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("Click empty strip to insert frame, click frame to select, drag edges to crop.")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                KeyHintChip("← / →", "Prev/Next")
                KeyHintChip("⇧← / ⇧→", "10px")
                KeyHintChip(", / .", "Nudge")
                KeyHintChip("⌥-Drag", "Ripple")
                KeyHintChip("⌘Z", "Undo")
                KeyHintChip("⌫", "Delete")
                KeyHintChip("↩", "Adjust")
            }
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(BrutalTheme.surface2)
    }

    private func updateBoxHorizontal(id: UUID, r0: Int, r1: Int) {
        guard let idx = roll.boxes.firstIndex(where: { $0.id == id }) else { return }
        var updated = roll.boxes[idx]
        if updated.r0 == r0 && updated.r1 == r1 { return }
        updated.r0 = r0
        updated.r1 = r1
        roll.boxes[idx] = updated
        roll.boxesDirty = true
    }

    private func updateBoxVertical(id: UUID, c0: Int, c1: Int) {
        guard let idx = roll.boxes.firstIndex(where: { $0.id == id }) else { return }
        var updated = roll.boxes[idx]
        if updated.c0 == c0 && updated.c1 == c1 { return }
        updated.c0 = c0
        updated.c1 = c1
        roll.boxes[idx] = updated
        roll.boxesDirty = true
    }

    private func selectAdjacent(delta: Int) {
        guard !boxes.isEmpty else { return }
        let cur = selectedIndex ?? 0
        let next = min(max(0, cur + delta), boxes.count - 1)
        roll.selectedBoxID = boxes[next].id
    }

    private func nudgeSelectedBox(deltaRow: Int) {
        guard !roll.isBusy,
              let m = meta,
              let idx = selectedIndex,
              roll.boxes.indices.contains(idx) else { return }
        let cur = roll.boxes[idx]
        let len = cur.r1 - cur.r0
        let maxR0 = max(0, m.rows - len)
        let newR0 = min(max(0, cur.r0 + deltaRow), maxR0)
        let newR1 = min(m.rows, newR0 + len)
        guard newR0 != cur.r0 || newR1 != cur.r1 else { return }
        roll.recordFrameUndoSnapshot()
        var updated = cur
        updated.r0 = newR0
        updated.r1 = newR1
        roll.boxes[idx] = updated
        roll.boxesDirty = true
        roll.persistBoxes()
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

    private func pickAndOpenRaw() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "raw") ?? .data]
        panel.directoryURL = app.settings.resolvedWorkDir
        if panel.runModal() == .OK, let u = panel.url {
            app.openRawAndProcess(u)
        }
    }

    private func pickAndOpenPlanar() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = app.settings.resolvedWorkDir
        if panel.runModal() == .OK, let u = panel.url {
            app.openPlanarAndProcess(u)
        }
    }

    private func installKeyMonitor() {
        guard local.keyMonitor == nil else { return }
        local.keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak local] event in
            guard local != nil else { return event }
            return handleKeyDown(event)
        }
    }

    private func removeKeyMonitor() {
        if let monitor = local.keyMonitor {
            NSEvent.removeMonitor(monitor)
            local.keyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard app.space == .frames else { return event }
        guard NSApp.modalWindow == nil else { return event }
        if NSApp.keyWindow?.firstResponder is NSTextView {
            return event
        }

        let mods = event.modifierFlags.intersection([.shift, .option, .command, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Undo / Redo fallback if not already handled by menu
        if chars == "z" && mods == [.command] {
            if !roll.isBusy && roll.canUndoFrames {
                roll.undoFrames()
            }
            return nil
        }
        if chars == "z" && mods == [.command, .shift] {
            if !roll.isBusy && roll.canRedoFrames {
                roll.redoFrames()
            }
            return nil
        }

        guard !roll.isBusy else { return event }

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
                roll.deleteSelectedBox()
                return nil
            }
        case 36, 76: // Return / Keypad Enter
            if mods.isEmpty {
                proceedToAdjust()
                return nil
            }
        default:
            break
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

        return event
    }
}
