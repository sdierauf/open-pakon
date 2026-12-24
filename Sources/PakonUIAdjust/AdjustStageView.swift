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


extension AdjustView {
    @ViewBuilder
    var stageArea: some View {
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
                    .onTapGesture { canvasFocused = true }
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
                        let layout = Self.gridLayout(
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
                                                palette: palette,
                                                onTap: {
                                                    let flags = NSEvent.modifierFlags
                                                    local.shiftSelectionAnchor = nil
                                                    roll.selectFrame(index: idx, shift: flags.contains(.shift), command: flags.contains(.command))
                                                    canvasFocused = true
                                                },
                                                onDoubleTap: {
                                                    let flags = NSEvent.modifierFlags
                                                    guard !flags.contains(.command) && !flags.contains(.shift) else { return }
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
                        .overlay(alignment: .top) {
                            if autoGrade.isShowingLabDirectorBefore {
                                Button {
                                    roll.toggleLabDirectorBefore()
                                    canvasFocused = true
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
                        .onTapGesture { canvasFocused = true }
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
        HStack(spacing: 10) {
            Text("ERROR")
                .font(.system(size: 9, weight: .black, design: .monospaced))
                .foregroundColor(palette.dangerInk)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(palette.danger)
                .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
            Text(message)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundColor(palette.dangerText)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            compactToolButton("Retry", disabled: roll.isBusy || roll.meta == nil) {
                retryPreviews()
            }
            Button {
                roll.clearLastError()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .black))
                    .foregroundColor(palette.ink)
                    .frame(width: 18, height: 18)
                    .background(palette.surface)
                    .overlay(Rectangle().stroke(palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss preview error")
            .help("Dismiss")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(palette.surface2)
        .overlay(
            Rectangle()
                .fill(palette.danger)
                .frame(height: 1.5),
            alignment: .bottom
        )
    }

    func retryPreviews() {
        roll.preparePreviewer()
        canvasFocused = true
    }

    @ViewBuilder
    func singleFrameStage(index idx: Int) -> some View {
        let edit = idx < roll.frameEdits.count ? roll.frameEdits[idx] : Self.defaultEdit
        let isEdited = (edit.adjust != Self.defaultEdit.adjust) || (edit.orient != Self.defaultEdit.orient)
        let activeLoupeCG: CGImage? = local.isLoupeMode
            ? ((roll.showOriginal || autoGrade.isShowingLabDirectorBefore) ? roll.displayImage(for: idx) : (local.loupeImage ?? roll.displayImage(for: idx)))
            : nil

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
                        canvasFocused = true
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case .active: NSCursor.openHand.set()
                        case .ended: NSCursor.arrow.set()
                        }
                    }
                    .gesture(
                        DragGesture()
                            .onChanged { g in
                                canvasFocused = true
                                NSCursor.closedHand.set()
                                let rawX = local.loupeDragStartOffset.width + g.translation.width
                                let rawY = local.loupeDragStartOffset.height + g.translation.height
                                local.loupePanOffset = CGSize(
                                    width: min(max(rawX, -maxX), maxX),
                                    height: min(max(rawY, -maxY), maxY)
                                )
                            }
                            .onEnded { _ in
                                NSCursor.openHand.set()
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
                                (local.isEyedropperMode || local.isTapToBalanceArmed) ? palette.stageHighlight : palette.border,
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
                canvasFocused = true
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
                    if local.isLoupeMode {
                        if local.isLoupeLoading {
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

    func toggleTapToBalance() {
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

    func stageBadge(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundColor(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(bg)
            .overlay(Rectangle().stroke(palette.border, lineWidth: 1.5))
    }


    func toggleLoupeMode() {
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

    func exitLoupeMode() {
        local.isLoupeMode = false
        local.isLoupeLoading = false
        local.loupeImage = nil
        local.loupeFrameIndex = nil
        local.loupePanOffset = .zero
        local.loupeDragStartOffset = .zero
        roll.cancelLoupeRequests()
    }

    func refreshLoupeImage() {
        guard roll.adjustViewMode == .one, local.isLoupeMode, let idx = activeFrameIndex else { return }
        if local.loupeFrameIndex != idx {
            local.loupeImage = nil
            local.loupePanOffset = .zero
            local.loupeDragStartOffset = .zero
        }
        if roll.showOriginal || autoGrade.isShowingLabDirectorBefore {
            roll.cancelLoupeRequests()
            local.loupeFrameIndex = idx
            local.isLoupeLoading = false
            return
        }
        if let existing = roll.displayImage(for: idx) {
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


}
