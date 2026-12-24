import SwiftUI
import AppKit
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme


extension AdjustView {
    var topBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("VIEW")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(palette.muted)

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
                .frame(width: 180)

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
                                let nextStart = max(0, roll.adjustPageStart - perPageCount)
                                roll.adjustPageStart = nextStart
                                let visible = nextStart..<min(frameCount, nextStart + perPageCount)
                                if let p = roll.primarySelectedFrameIndex, !visible.contains(p) {
                                    roll.selectFrame(index: nextStart, shift: false, command: false)
                                }
                            }
                        }
                        .accessibilityLabel("Previous page")
                        .help("Previous frame or page")
                        Text(
                            roll.adjustViewMode == .one
                                ? "\(curOneIdx + 1) / \(frameCount)"
                                : "\(roll.adjustPageStart + 1)…\(min(frameCount, roll.adjustPageStart + perPageCount)) / \(frameCount)"
                        )
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.ink)
                        .frame(minWidth: 50)
                        compactToolButton("▶", disabled: !canNext) {
                            if roll.adjustViewMode == .one {
                                stepPrimarySelection(delta: 1)
                            } else {
                                let nextStart = min(max(0, frameCount - perPageCount), roll.adjustPageStart + perPageCount)
                                roll.adjustPageStart = nextStart
                                let visible = nextStart..<min(frameCount, nextStart + perPageCount)
                                if let p = roll.primarySelectedFrameIndex, !visible.contains(p) {
                                    roll.selectFrame(index: nextStart, shift: false, command: false)
                                }
                            }
                        }
                        .accessibilityLabel("Next page")
                        .help("Next frame or page")
                    }
                }

                Spacer(minLength: 4)

                Text(roll.adjustViewMode != .roll && frameCount > perPageCount
                    ? "\(roll.selectedFrameIndices.count)/\(frameCount) sel"
                    : "\(roll.selectedFrameIndices.count) of \(frameCount) sel")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(palette.ink)
                    .lineLimit(1)

                compactToolButton("All", disabled: frameCount == 0) {
                    local.shiftSelectionAnchor = nil
                    roll.selectAllFrames()
                }
                .help("Select All Frames (⌘A)")

                HStack(spacing: 4) {
                    compactToolButton("Undo", disabled: !roll.canUndoAdjust || roll.isBusy) {
                        roll.undoAdjust()
                    }
                    .help("Undo (⌘Z)")
                    compactToolButton("Redo", disabled: !roll.canRedoAdjust || roll.isBusy) {
                        roll.redoAdjust()
                    }
                    .help("Redo (⇧⌘Z)")
                }

                HStack(spacing: 4) {
                    compactToolButton("Copy", disabled: roll.selectedFrameIndices.isEmpty || roll.frameEdits.isEmpty) {
                        roll.copyGradeFromSelection()
                    }
                    .help("Copy Grade (⇧⌘C)")
                    compactToolButton("Paste", disabled: !roll.hasCopiedGrade || roll.selectedFrameIndices.isEmpty) {
                        roll.pasteGradeToSelection(colourOnly: false)
                    }
                    .help("Paste Grade (⇧⌘V) · ⌥⇧⌘V for Color Only")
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
                .help("Toggle before/after original preview (Space)")

                if autoGrade.hasLabDirectorCompare {
                    compactToolButton(
                        autoGrade.isShowingLabDirectorBefore ? "BEFORE LAB (\\)" : "Before Lab (\\)",
                        active: autoGrade.isShowingLabDirectorBefore,
                        disabled: frameCount == 0
                    ) {
                        roll.toggleLabDirectorBefore()
                        canvasFocused = true
                    }
                    .help("Toggle Before / After last Lab Director edit (\\)")
                }

                BrutalDivider(axis: .vertical, thickness: 1, subtle: true)
                    .frame(height: 18)

                if isOneUp {
                    let isGrey = roll.film.isGrey
                    Text("1-UP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)

                    compactToolButton("Clip (J)", active: roll.showClippingOverlay, disabled: frameCount == 0) {
                        roll.showClippingOverlay.toggle()
                    }
                    .help("Highlight clipped shadows (blue) and highlights (red) (1-Up mode, J)")

                    compactToolButton("Loupe 100% (Z)", active: local.isLoupeMode, disabled: frameCount == 0) {
                        toggleLoupeMode()
                    }
                    .help("Inspect full-resolution 100% preview (1-Up mode, Z)")

                    compactToolButton("WB Dropper (I)", active: local.isEyedropperMode, disabled: frameCount == 0 || isGrey) {
                        if !local.isEyedropperMode && roll.showOriginal {
                            roll.setShowOriginal(false)
                        }
                        local.isEyedropperMode.toggle()
                    }
                    .help(isGrey ? "WB Dropper is disabled for B&W film" : "Click a neutral area to balance color (1-Up mode, I)")

                    compactToolButton("Region WB (B)", active: local.isTapToBalanceArmed, disabled: frameCount == 0 || roll.isBusy || isGrey) {
                        if !local.isTapToBalanceArmed && roll.showOriginal {
                            roll.setShowOriginal(false)
                        }
                        toggleTapToBalance()
                    }
                    .help(isGrey ? "Region WB is disabled for B&W film" : "Click a neutral object or surface to segment the region and balance color (1-Up mode, B)")
                } else {
                    Text("1-Up (↩): Clip (J) · Loupe (Z) · WB (I) · Region WB (B)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                        .padding(.vertical, 4)
                        .help("Switch to 1-Up view (press Return, 1, or double-click a frame) to use Clip, Loupe, WB Dropper, and Region WB")
                }

                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.surface2)
    }

    func compactToolButton(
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
                .foregroundColor(disabled ? palette.muted : (active ? palette.accentInk : palette.ink))
                .lineLimit(1)
                .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(disabled ? palette.surface2 : (active ? palette.accent : palette.surface))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(disabled ? palette.tab : palette.border, lineWidth: 1.5)
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .transaction { $0.animation = nil }
    }


    var bottomHintBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                if roll.adjustViewMode == .one {
                    KeyHintChip("←→", "Nav")
                    KeyHintChip("Esc", local.toolMode != .none ? "Cancel Tool" : (autoGrade.labDirectorBarVisible ? "Close Lab" : "Roll"))
                    KeyHintChip("Space", "Orig")
                    KeyHintChip("⌥⌘A", "Auto")
                    KeyHintChip("⌥A", "Ring")
                    KeyHintChip("⌘L", "Lab")
                    if autoGrade.hasLabDirectorCompare {
                        KeyHintChip("\\", "Before/After")
                    }
                    KeyHintChip("J", "Clip")
                    KeyHintChip("Z", "100%")
                    KeyHintChip("I", "WB")
                    KeyHintChip("B", "Region WB")
                    KeyHintChip("X", "Skip")
                    KeyHintChip("⌘Z", "Undo")
                } else {
                    KeyHintChip("←→↑↓", "Nav")
                    KeyHintChip("⇧←→", "Range")
                    KeyHintChip("↩", "1-Up")
                    KeyHintChip("Space", "Orig")
                    KeyHintChip("⌥⌘A", "Auto")
                    KeyHintChip("⌥A", "Ring")
                    KeyHintChip("⌘L", "Lab")
                    if autoGrade.hasLabDirectorCompare {
                        KeyHintChip("\\", "Before/After")
                    }
                    KeyHintChip("X", "Skip")
                    KeyHintChip("1/2/4/0", "View")
                    KeyHintChip("⌘Z", "Undo")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(palette.surface2)
    }


}
