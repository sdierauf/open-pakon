import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme


public struct StripTile: Identifiable, Equatable {
    public let id: Int
    public let srcX0: Int
    public let srcWidth: Int
    public let image: CGImage

    public static func == (lhs: StripTile, rhs: StripTile) -> Bool {
        lhs.id == rhs.id
            && lhs.srcX0 == rhs.srcX0
            && lhs.srcWidth == rhs.srcWidth
            && lhs.image === rhs.image
    }
}

public struct StripVisibleLayout: Equatable {
    public let leadingPartialTile: StripTile?
    public let lazyTiles: [StripTile]

    public var firstSrcX0: Int? {
        leadingPartialTile?.srcX0 ?? lazyTiles.first?.srcX0
    }
}

public enum StripTileLayout {
    public static let maxTileSourceWidth = 2048

    public static func slice(image cg: CGImage, maxTileWidth: Int = maxTileSourceWidth) -> [StripTile] {
        let totalW = cg.width
        let totalH = cg.height
        guard totalW > 0, totalH > 0 else { return [] }
        let step = max(1, maxTileWidth)
        if totalW <= step {
            return [StripTile(id: 0, srcX0: 0, srcWidth: totalW, image: cg)]
        }
        var tiles: [StripTile] = []
        tiles.reserveCapacity((totalW / step) + 1)
        var x = 0
        var idx = 0
        while x < totalW {
            let w = min(step, totalW - x)
            guard let sub = cg.cropping(to: CGRect(x: x, y: 0, width: w, height: totalH)) else {
                // Never drop an interior tile and shift downstream tiles out of alignment.
                return [StripTile(id: 0, srcX0: 0, srcWidth: totalW, image: cg)]
            }
            tiles.append(StripTile(id: idx, srcX0: x, srcWidth: w, image: sub))
            x += w
            idx += 1
        }
        return tiles
    }

    public static func visibleTiles(from tiles: [StripTile], trimSrcX: Int) -> [StripTile] {
        let trim = max(0, trimSrcX)
        guard trim > 0 else { return tiles }
        var result: [StripTile] = []
        result.reserveCapacity(tiles.count)
        for tile in tiles {
            let tileEnd = tile.srcX0 + tile.srcWidth
            if tileEnd <= trim {
                continue
            }
            if tile.srcX0 < trim {
                let localX = trim - tile.srcX0
                let remW = tile.srcWidth - localX
                if remW > 0,
                   let cropped = tile.image.cropping(to: CGRect(x: localX, y: 0, width: remW, height: tile.image.height)) {
                    result.append(StripTile(id: tile.id, srcX0: trim, srcWidth: remW, image: cropped))
                } else {
                    // Preserve original boundary tile so outer leadingTrimPx keeps downstream alignment intact.
                    result.append(tile)
                }
            } else {
                result.append(tile)
            }
        }
        return result
    }

    /// Splits visible tiles into an optional partial leading tile (rendered eagerly outside
    /// `LazyHStack`) and uniform-stride tiles for `LazyHStack`, so SwiftUI's lazy layout
    /// never misestimates unrealized tile positions during `ScrollViewReader` jumps.
    public static func partitionForLazyStrip(
        visibleTiles: [StripTile],
        tileWidth: Int = maxTileSourceWidth
    ) -> StripVisibleLayout {
        guard let first = visibleTiles.first else {
            return StripVisibleLayout(leadingPartialTile: nil, lazyTiles: [])
        }
        let step = max(1, tileWidth)
        if visibleTiles.count == 1 || first.srcX0 % step != 0 || first.srcWidth != step {
            return StripVisibleLayout(
                leadingPartialTile: first,
                lazyTiles: Array(visibleTiles.dropFirst())
            )
        }
        return StripVisibleLayout(leadingPartialTile: nil, lazyTiles: visibleTiles)
    }
}

private struct StripTileImageView: View, Equatable {
    let image: CGImage
    let width: CGFloat
    let height: CGFloat

    nonisolated static func == (lhs: StripTileImageView, rhs: StripTileImageView) -> Bool {
        lhs.image === rhs.image
            && lhs.width == rhs.width
            && lhs.height == rhs.height
    }

    var body: some View {
        Image(decorative: image, scale: 1.0)
            .resizable()
            .interpolation(.high)
            .frame(width: width, height: height)
    }
}


struct FrameOverlayView: View, Equatable {
    let index: Int
    let box: FrameBox
    let totalRows: Int
    let totalCols: Int
    let fullWidth: CGFloat
    let hiddenLeftPx: CGFloat
    let height: CGFloat
    let isSelected: Bool
    let isRippleActive: Bool
    let palette: ThemePalette
    let onSelect: () -> Void
    let onDragChanged: (CGSize, FrameDragKind) -> Void
    let onDragEnded: (FrameDragKind) -> Void

    nonisolated static func == (lhs: FrameOverlayView, rhs: FrameOverlayView) -> Bool {
        lhs.index == rhs.index
            && lhs.box == rhs.box
            && lhs.totalRows == rhs.totalRows
            && lhs.totalCols == rhs.totalCols
            && lhs.fullWidth == rhs.fullWidth
            && lhs.hiddenLeftPx == rhs.hiddenLeftPx
            && lhs.height == rhs.height
            && lhs.isSelected == rhs.isSelected
            && lhs.isRippleActive == rhs.isRippleActive
            && lhs.palette == rhs.palette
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
        let sideHandleH = boxH
        let sideHandleY: CGFloat = 0

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(isSelected ? palette.accent.opacity(0.20) : palette.ink.opacity(0.04))
                .overlay(
                    Rectangle()
                        .stroke(isSelected ? palette.stageHighlight : Color.white.opacity(0.85), lineWidth: isSelected ? 2.5 : 1.5)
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
                    .foregroundColor(isSelected ? palette.accentInk : palette.ink)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(isSelected ? palette.accent : palette.surface)
                    .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))

                if isRippleActive {
                    Text("⌥ RIPPLE")
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundColor(palette.accentInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.accent)
                        .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))
                }
            }
            .offset(x: 6, y: 6)
            .allowsHitTesting(false)

            // Left resize edge handle (r0) — straddles frame border with resize cursor
            ZStack {
                Color.clear
                if isSelected {
                    Rectangle()
                        .fill(palette.stageHighlight)
                        .frame(width: 4, height: sideHandleH)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(palette.surface)
                        .frame(width: 4, height: min(26, sideHandleH * 0.28))
                        .overlay(RoundedRectangle(cornerRadius: 1).stroke(palette.border, lineWidth: 1))
                }
            }
            .frame(width: 12, height: sideHandleH)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active: NSCursor.resizeLeftRight.set()
                case .ended: NSCursor.arrow.set()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("framesStrip"))
                    .onChanged { value in
                        onDragChanged(value.translation, .resizeLeft)
                    }
                    .onEnded { _ in
                        onDragEnded(.resizeLeft)
                    }
            )
            .offset(x: -6, y: sideHandleY)

            // Right resize edge handle (r1) — straddles frame border with resize cursor
            ZStack {
                Color.clear
                if isSelected {
                    Rectangle()
                        .fill(palette.stageHighlight)
                        .frame(width: 4, height: sideHandleH)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(palette.surface)
                        .frame(width: 4, height: min(26, sideHandleH * 0.28))
                        .overlay(RoundedRectangle(cornerRadius: 1).stroke(palette.border, lineWidth: 1))
                }
            }
            .frame(width: 12, height: sideHandleH)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active: NSCursor.resizeLeftRight.set()
                case .ended: NSCursor.arrow.set()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("framesStrip"))
                    .onChanged { value in
                        onDragChanged(value.translation, .resizeRight)
                    }
                    .onEnded { _ in
                        onDragEnded(.resizeRight)
                    }
            )
            .offset(x: max(0, boxW - 6), y: sideHandleY)
        }
        .frame(width: boxW, height: boxH)
        .padding(.leading, x0)
        .padding(.top, y0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Frame \(index + 1)")
        .accessibilityValue("rows \(box.r0) to \(box.r1)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}


extension FramesView {
    @ViewBuilder
    var stripWorkspace: some View {
        if roll.isBusy {
            busyProgressView
        } else if let cg = roll.previewStripImage, let m = meta {
            GeometryReader { geo in
                let naturalW = max(CGFloat(cg.width), 1)
                let naturalH = max(CGFloat(cg.height), 1)
                let aspect = naturalW / naturalH
                let baseH = min(max(geo.size.height - 96, 220), 480)
                let displayH = baseH * local.zoomScale
                let fullDisplayW = max(200, displayH * aspect)
                let rows = max(CGFloat(m.rows), 1)
                let viewStartRow = activeStartRow
                let hiddenLeftPx = CGFloat(viewStartRow) / rows * fullDisplayW
                let visibleW = max(200, fullDisplayW - hiddenLeftPx)
                let trimRatio = min(1.0, max(0.0, Double(hiddenLeftPx) / Double(fullDisplayW)))
                let trimSrcX = min(cg.width, max(0, Int(floor(trimRatio * Double(cg.width)))))
                let visibleTiles = local.visibleStripTiles(for: cg, trimSrcX: trimSrcX)
                let tilePartition = StripTileLayout.partitionForLazyStrip(visibleTiles: visibleTiles)
                let firstTileX0 = tilePartition.firstSrcX0.map { CGFloat($0) / naturalW * fullDisplayW } ?? 0
                let leadingTrimPx = max(0, hiddenLeftPx - firstTileX0)
                let fullTileDisplayW = CGFloat(StripTileLayout.maxTileSourceWidth) / naturalW * fullDisplayW
                let leadingPartialW: CGFloat = tilePartition.leadingPartialTile.map {
                    CGFloat($0.srcWidth) / naturalW * fullDisplayW
                } ?? 0
                let lazyStackW = CGFloat(tilePartition.lazyTiles.count) * fullTileDisplayW
                let totalStripStackW = leadingPartialW + lazyStackW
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

                                HStack(alignment: .top, spacing: 0) {
                                    if let leadingTile = tilePartition.leadingPartialTile {
                                        StripTileImageView(
                                            image: leadingTile.image,
                                            width: max(0, leadingPartialW),
                                            height: displayH
                                        )
                                        .equatable()
                                    }
                                    if !tilePartition.lazyTiles.isEmpty {
                                        LazyHStack(spacing: 0) {
                                            ForEach(tilePartition.lazyTiles) { tile in
                                                let tileDisplayW = CGFloat(tile.srcWidth) / naturalW * fullDisplayW
                                                StripTileImageView(
                                                    image: tile.image,
                                                    width: max(0, tileDisplayW),
                                                    height: displayH
                                                )
                                                .equatable()
                                                .frame(width: fullTileDisplayW, height: displayH, alignment: .leading)
                                            }
                                        }
                                        .frame(width: lazyStackW, height: displayH, alignment: .leading)
                                    }
                                }
                                .frame(width: totalStripStackW, height: displayH, alignment: .leading)
                                .offset(x: -leadingTrimPx)
                                .frame(width: visibleW, height: displayH, alignment: .leading)
                                .clipped()
                                .border(palette.border, width: 2)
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
                                        palette: palette,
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
                    .background(Color(red: 0.18, green: 0.18, blue: 0.18))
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

    var busyProgressView: some View {
        ZStack {
            palette.paper.ignoresSafeArea()
            BrutalCard(roll.busyTitle) {
                VStack(alignment: .leading, spacing: 12) {
                    BrutalProgressBar(
                        fraction: roll.progressFraction,
                        label: roll.progressStep.isEmpty ? "Working..." : roll.progressStep
                    )
                    HStack {
                        Text(roll.activityPhase == .preparingPreviews
                             ? "Please wait while OpenPakon prepares frame previews."
                             : "Please wait while OpenPakon prepares the roll strip.")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(palette.muted)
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

    var emptyStateView: some View {
        ZStack {
            palette.paper.ignoresSafeArea()
            BrutalCard("NO ROLL LOADED") {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Open a .raw roll file or a planar folder to inspect the prescan strip and refine frame crops.")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    if let err = roll.lastError, !err.isEmpty {
                        Text(err)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundColor(palette.dangerText)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(palette.surface2)
                            .overlay(Rectangle().stroke(palette.danger, lineWidth: 1.5))
                    }

                    HStack(spacing: 10) {
                        BrutalButton("Open Roll…", kind: .primary) {
                            OpenRollPanel.openRollOrFolder(app: app)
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

    func leadAnchorID(for id: UUID) -> String {
        "strip-lead-\(id.uuidString)"
    }

    func centerAnchorID(for id: UUID) -> String {
        "strip-center-\(id.uuidString)"
    }

    func buildScrollAnchors(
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

    func scrollInitialFrameIfNeeded(proxy: ScrollViewProxy, previewURL: URL, force: Bool = false) {
        if !force, local.lastAutoScrolledPreview == previewURL { return }
        guard let firstID = boxes.first?.id ?? roll.selectedBoxID else { return }
        local.lastAutoScrolledPreview = previewURL
        DispatchQueue.main.async {
            proxy.scrollTo(leadAnchorID(for: firstID), anchor: .leading)
        }
    }

    func handleStripTap(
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

        // Avoid spawning accidental overlapping boxes when missing a narrow gap resize handle.
        let nominalLen = boxes.map { $0.r1 - $0.r0 }.sorted().dropFirst(boxes.count / 2).first ?? (m.cols * 3 / 2)
        let prevEnd = boxes.filter { $0.r1 <= clampedRow }.map(\.r1).max() ?? 0
        let nextStart = boxes.filter { $0.r0 >= clampedRow }.map(\.r0).min() ?? m.rows
        let availableGap = nextStart - prevEnd
        guard boxes.isEmpty || availableGap >= max(300, Int(Double(nominalLen) * 0.4)) else { return }

        roll.addBox(atRow: clampedRow)
    }

    func handleDragChanged(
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

        switch kind {
        case .move:
            let isOption = NSEvent.modifierFlags.contains(.option)
            local.isRippleDragging = isOption
            if let dragIdx = local.dragStartOrder.firstIndex(of: boxID) {
                if isOption {
                    var updated = roll.boxes
                    var changed = false
                    for i in dragIdx..<local.dragStartOrder.count {
                        let id = local.dragStartOrder[i]
                        guard let start = local.dragStartBoxes[id],
                              let bIdx = updated.firstIndex(where: { $0.id == id }) else { continue }
                        let len = start.r1 - start.r0
                        let maxR0 = max(0, m.rows - len)
                        let newR0 = min(max(0, start.r0 + deltaRows), maxR0)
                        let newR1 = min(m.rows, newR0 + len)
                        if updated[bIdx].r0 != newR0 || updated[bIdx].r1 != newR1 {
                            updated[bIdx].r0 = newR0
                            updated[bIdx].r1 = newR1
                            changed = true
                        }
                    }
                    if changed {
                        roll.boxes = updated
                        roll.boxesDirty = true
                    }
                } else {
                    var updated = roll.boxes
                    var changed = false
                    let len = initial.r1 - initial.r0
                    let maxR0 = max(0, m.rows - len)
                    let newR0 = min(max(0, initial.r0 + deltaRows), maxR0)
                    let newR1 = min(m.rows, newR0 + len)
                    if let bIdx = updated.firstIndex(where: { $0.id == boxID }),
                       updated[bIdx].r0 != newR0 || updated[bIdx].r1 != newR1 {
                        updated[bIdx].r0 = newR0
                        updated[bIdx].r1 = newR1
                        changed = true
                    }
                    // Restore subsequent boxes if Option was released mid-drag
                    if dragIdx + 1 < local.dragStartOrder.count {
                        for i in (dragIdx + 1)..<local.dragStartOrder.count {
                            let id = local.dragStartOrder[i]
                            if let start = local.dragStartBoxes[id],
                               let bIdx = updated.firstIndex(where: { $0.id == id }),
                               updated[bIdx].r0 != start.r0 || updated[bIdx].r1 != start.r1 {
                                updated[bIdx].r0 = start.r0
                                updated[bIdx].r1 = start.r1
                                changed = true
                            }
                        }
                    }
                    if changed {
                        roll.boxes = updated
                        roll.boxesDirty = true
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
        }
    }

    func handleDragEnded(boxID: UUID, meta m: RollMeta, kind: FrameDragKind) {
        let wasRipple = local.isRippleDragging
        let startBoxes = local.dragStartBoxes
        let startOrder = local.dragStartOrder
        local.clearPendingNudge()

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
        case .move:
            if wasRipple, let dragIdx = startOrder.firstIndex(of: boxID) {
                let deltaRow = current.r0 - initial.r0
                if deltaRow != 0 {
                    // Restore pre-drag coordinates so rippleMoveBox records one clean undo snapshot
                    var restored = roll.boxes
                    var didRestore = false
                    for i in restored.indices {
                        let id = restored[i].id
                        if let s = startBoxes[id], (restored[i].r0 != s.r0 || restored[i].r1 != s.r1) {
                            restored[i].r0 = s.r0
                            restored[i].r1 = s.r1
                            didRestore = true
                        }
                    }
                    if didRestore {
                        roll.boxes = restored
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


}
