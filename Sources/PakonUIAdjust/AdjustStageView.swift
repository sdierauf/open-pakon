import SwiftUI
import AppKit
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme


struct FrameTileView: View, Equatable {
    let index: Int
    let image: CGImage?
    let hasError: Bool
    let isSelected: Bool
    let isPrimary: Bool
    let isSkipped: Bool
    let isEdited: Bool
    let width: CGFloat
    let height: CGFloat
    let palette: ThemePalette
    let onTap: () -> Void
    let onDoubleTap: () -> Void

    nonisolated static func == (lhs: FrameTileView, rhs: FrameTileView) -> Bool {
        lhs.index == rhs.index
            && lhs.image === rhs.image
            && lhs.hasError == rhs.hasError
            && lhs.isSelected == rhs.isSelected
            && lhs.isPrimary == rhs.isPrimary
            && lhs.isSkipped == rhs.isSkipped
            && lhs.isEdited == rhs.isEdited
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.palette == rhs.palette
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
                    .foregroundColor(Color(hex: 0xF87171))
                    .frame(width: width, height: height)
            } else {
                ProgressView()
                    .colorScheme(.dark)
                    .frame(width: width, height: height)
            }

            HStack(spacing: 4) {
                Text("#\(index + 1)")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(isPrimary ? palette.accentInk : palette.ink)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(isPrimary ? palette.accent : palette.surface)
                    .overlay(Rectangle().stroke(palette.border, lineWidth: 1))

                if isEdited {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 6, height: 6)
                            .overlay(Circle().stroke(palette.border, lineWidth: 1))
                        if width >= 125 {
                            Text("EDITED")
                                .font(.system(size: 8, weight: .bold, design: .monospaced))
                                .foregroundColor(palette.ink)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(palette.surface)
                    .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
                }

                if isSkipped {
                    Text("SKIP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.dangerInk)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(palette.danger)
                }
            }
            .padding(4)
        }
        .frame(width: width, height: height)
        .overlay(
            Rectangle()
                .stroke(isSelected ? palette.stageHighlight : Color(white: 0.30), lineWidth: isSelected ? 3 : 1.5)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onDoubleTap)
        .onTapGesture(count: 1, perform: onTap)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Frame \(index + 1)\(isEdited ? ", edited" : "")\(isSkipped ? ", skipped" : "")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}


struct AdjustStageAreaView: View {
    @Environment(\.brutalPalette) private var palette
    let app: AppState
    let roll: RollManager
    let autoGrade: AutoGradeStore
    let local: AdjustLocalState
    let onFocusCanvas: () -> Void

    private var frameCount: Int { roll.boxes.count }

    private var visibleIndices: [Int] {
        guard frameCount > 0 else { return [] }
        switch roll.adjustViewMode {
        case .roll:
            return Array(0..<frameCount)
        case .one:
            let idx = min(max(0, roll.primarySelectedFrameIndex ?? roll.adjustPageStart), frameCount - 1)
            return [idx]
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
            return AdjustView.frameDisplayAspect(box: roll.boxes[idx], orient: orient, baseK: baseK)
        }
        return AdjustView.medianAspectRatio(of: aspects)
    }

    @ViewBuilder
    var body: some View {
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
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { onFocusCanvas() }
                BrutalCard(roll.busyTitle, padding: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        BrutalProgressBar(
                            fraction: roll.progressFraction,
                            label: roll.progressStep.isEmpty ? "Preparing previews…" : roll.progressStep
                        )
                        HStack {
                            Text("Preparing frame previews for grading.")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(palette.muted)
                            Spacer()
                            BrutalButton("Cancel", kind: .danger) {
                                roll.cancelPrescan()
                            }
                        }
                    }
                }
                .frame(maxWidth: 420)
                .padding(24)
            }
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
                        let layout = AdjustView.gridLayout(
                            for: indices.count,
                            in: geo.size,
                            viewMode: roll.adjustViewMode,
                            medianAspect: medianAspect
                        )
                        let spacing: CGFloat = 8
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
                                            let edit = idx < roll.frameEdits.count ? roll.frameEdits[idx] : AdjustView.defaultEdit
                                            let isEdited = (edit.adjust != AdjustView.defaultEdit.adjust) || (edit.orient != AdjustView.defaultEdit.orient)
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
                                                palette: palette,
                                                onTap: {
                                                    let flags = NSEvent.modifierFlags
                                                    local.shiftSelectionAnchor = nil
                                                    roll.selectFrame(index: idx, shift: flags.contains(.shift), command: flags.contains(.command))
                                                    onFocusCanvas()
                                                },
                                                onDoubleTap: {
                                                    let flags = NSEvent.modifierFlags
                                                    guard !flags.contains(.command) && !flags.contains(.shift) else { return }
                                                    local.shiftSelectionAnchor = nil
                                                    roll.selectFrame(index: idx, shift: false, command: false)
                                                    roll.adjustViewMode = .one
                                                    roll.adjustPageStart = idx
                                                    onFocusCanvas()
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
                        .overlay(alignment: .top) {
                            if autoGrade.isShowingLabDirectorBefore {
                                Button {
                                    roll.toggleLabDirectorBefore()
                                    onFocusCanvas()
                                } label: {
                                    stageBadge("BEFORE LAB DIRECTOR  ·  PRESS \(AppShortcuts.toggleLabBefore) TO RETURN", bg: palette.accent, fg: palette.accentInk)
                                }
                                .buttonStyle(.plain)
                                .padding(.top, 10)
                            }
                        }
                        .overlay(alignment: .topLeading) {
                            if local.colorZone != .global {
                                stageBadge(local.colorZone == .highlights ? "ZONE: HI" : "ZONE: SH", bg: palette.accent, fg: palette.accentInk)
                                    .padding(12)
                                    .allowsHitTesting(false)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if roll.showOriginal {
                                stageBadge("ORIGINAL", bg: palette.accent, fg: palette.accentInk)
                                    .padding(12)
                                    .allowsHitTesting(false)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { onFocusCanvas() }
                        .onAppear { local.lastGridCols = layout.cols }
                        .onChange(of: layout.cols) { _, cols in local.lastGridCols = cols }
                    }
                }
            }
        }
    }

    func previewErrorCard(_ message: String) -> some View {
        BrutalCard("PREVIEW ERROR") {
            VStack(alignment: .leading, spacing: 12) {
                Text(message)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(palette.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surface2)
                    .overlay(Rectangle().stroke(palette.danger, lineWidth: 1.5))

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

    func previewErrorBanner(_ message: String) -> some View {
        BrutalBanner(
            tone: .error,
            style: .edgeBar,
            fill: palette.surface2,
            horizontalPadding: 14,
            verticalPadding: 7
        ) {
            Text("ERROR")
                .font(.system(size: 9, weight: .black, design: .monospaced))
                .foregroundColor(palette.dangerInk)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(palette.danger)
                .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
        } content: {
            Text(message)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(palette.dangerText)
                .lineLimit(2)
                .truncationMode(.middle)
        } trailing: {
            HStack(spacing: 10) {
                AdjustCompactToolButton(title: "Retry", disabled: roll.isBusy || roll.meta == nil, onFocusCanvas: onFocusCanvas) {
                    retryPreviews()
                }
                BrutalDismissButton(
                    size: 18,
                    fill: palette.surface,
                    accessibilityLabel: "Dismiss preview error",
                    helpText: "Dismiss"
                ) {
                    roll.clearLastError()
                }
            }
        }
    }

    func retryPreviews() {
        roll.preparePreviewer()
        onFocusCanvas()
    }

    @ViewBuilder
    func singleFrameStage(index idx: Int) -> some View {
        let edit = idx < roll.frameEdits.count ? roll.frameEdits[idx] : AdjustView.defaultEdit
        let isEdited = (edit.adjust != AdjustView.defaultEdit.adjust) || (edit.orient != AdjustView.defaultEdit.orient)
        let loupeSession = local.loupeSession
        let activeLoupeCG: CGImage? = loupeSession.flatMap { session in
            (roll.showOriginal || autoGrade.isShowingLabDirectorBefore)
                ? roll.displayImage(for: idx)
                : (session.image ?? roll.displayImage(for: idx))
        }

        GeometryReader { geo in
            let pad: CGFloat = 16
            let availW = max(80, geo.size.width - pad * 2)
            let availH = max(80, geo.size.height - pad * 2)

            ZStack {
                if let loupeCG = activeLoupeCG, let session = loupeSession {
                    let imgW = CGFloat(loupeCG.width)
                    let imgH = CGFloat(loupeCG.height)
                    let maxX = max(0, (imgW - availW) * 0.5)
                    let maxY = max(0, (imgH - availH) * 0.5)
                    let clampedX = min(max(session.panOffset.width, -maxX), maxX)
                    let clampedY = min(max(session.panOffset.height, -maxY), maxY)

                    ZStack {
                        Image(decorative: loupeCG, scale: 1.0)
                            .interpolation(.none)
                        if roll.showClippingOverlay, let clipCG = local.clippingOverlayCG {
                            Image(decorative: clipCG, scale: 1.0)
                                .resizable()
                                .interpolation(.none)
                                .frame(width: imgW, height: imgH)
                                .allowsHitTesting(false)
                        }
                    }
                    .offset(x: clampedX, y: clampedY)
                    .frame(width: availW, height: availH)
                    .clipped()
                    .opacity(edit.skip ? 0.35 : 1.0)
                    .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        onFocusCanvas()
                    }
                    .hoverCursor(.openHand)
                    .gesture(
                        DragGesture()
                            .onChanged { g in
                                onFocusCanvas()
                                NSCursor.closedHand.set()
                                local.updateLoupeSession { s in
                                    let rawX = s.dragStartOffset.width + g.translation.width
                                    let rawY = s.dragStartOffset.height + g.translation.height
                                    s.panOffset = CGSize(
                                        width: min(max(rawX, -maxX), maxX),
                                        height: min(max(rawY, -maxY), maxY)
                                    )
                                }
                            }
                            .onEnded { _ in
                                NSCursor.openHand.set()
                                local.updateLoupeSession { s in
                                    s.dragStartOffset = s.panOffset
                                }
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
                                (local.isEyedropperMode || local.isTapToBalanceArmed) ? palette.stageHighlight : palette.border,
                                lineWidth: (local.isEyedropperMode || local.isTapToBalanceArmed) ? 2.5 : 1.5
                            )
                    )
                    .contentShape(Rectangle())
                    .hoverCursor((local.isEyedropperMode || local.isTapToBalanceArmed) ? .crosshair : nil)
                    .gesture(
                        SpatialTapGesture()
                            .onEnded { event in
                                onFocusCanvas()
                                let pt = AutoGradeUIHelpers.normalizedTapPoint(
                                    event.location,
                                    in: CGSize(width: fitW, height: fitH)
                                )
                                if local.isTapToBalanceArmed {
                                    roll.tapToBalanceRegion(at: pt, frameIndex: idx)
                                    local.isTapToBalanceArmed = false
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                                        if !autoGrade.isSegmentingTapTarget {
                                            autoGrade.tapBalanceOverlayText = nil
                                        }
                                    }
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
            .contentShape(Rectangle())
            .onTapGesture {
                onFocusCanvas()
            }
            .overlay(alignment: .topLeading) {
                HStack(spacing: 6) {
                    stageBadge("#\(idx + 1)", bg: palette.accent, fg: palette.accentInk)
                    if isEdited {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(palette.accent)
                                .frame(width: 6, height: 6)
                                .overlay(Circle().stroke(palette.border, lineWidth: 1))
                            Text("EDITED")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(palette.ink)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(palette.surface)
                        .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))
                    }
                    if edit.skip {
                        stageBadge("SKIP", bg: palette.danger, fg: palette.dangerInk)
                    }
                    if roll.selectedFrameIndices.count > 1 {
                        stageBadge("EDITING \(roll.selectedFrameIndices.count) FRAMES", bg: palette.surface, fg: palette.warn)
                    }
                    if local.colorZone != .global {
                        stageBadge(local.colorZone == .highlights ? "HI" : "SH", bg: palette.surface, fg: palette.ink)
                    }
                }
                .padding(8)
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 6) {
                    if roll.showOriginal {
                        stageBadge("ORIGINAL", bg: palette.accent, fg: palette.accentInk)
                    } else if autoGrade.isShowingLabDirectorBefore {
                        stageBadge("BEFORE LAB", bg: palette.accent, fg: palette.accentInk)
                    }
                    if let session = loupeSession {
                        if session.isLoading {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("100%")
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(palette.accentInk)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(palette.accent)
                            .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))
                        } else {
                            stageBadge("100%", bg: palette.accent, fg: palette.accentInk)
                        }
                    }
                    if roll.showClippingOverlay {
                        stageBadge("CLIP", bg: palette.surface, fg: palette.ink)
                    }
                    if local.isEyedropperMode {
                        stageBadge("CLICK NEUTRAL WB", bg: palette.accent, fg: palette.accentInk)
                    }
                    if autoGrade.isSegmentingTapTarget {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("SEGMENTING…")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(palette.accentInk)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(palette.accent)
                        .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))
                    } else if local.isTapToBalanceArmed {
                        stageBadge("CLICK REGION FOR WB", bg: palette.accent, fg: palette.accentInk)
                    }
                    if let tapText = autoGrade.tapBalanceOverlayText, !tapText.isEmpty, !autoGrade.isSegmentingTapTarget {
                        stageBadge(tapText, bg: palette.surface, fg: palette.ink)
                    }
                }
                .padding(8)
            }
            .padding(pad)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    func stageBadge(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(bg)
            .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))
    }
}
