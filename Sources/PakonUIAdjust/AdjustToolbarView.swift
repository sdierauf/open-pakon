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
                .frame(width: 152)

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
                                roll.adjustPageStart = max(0, roll.adjustPageStart - perPageCount)
                            }
                        }
                        Text(
                            roll.adjustViewMode == .one
                                ? "\(curOneIdx + 1) / \(frameCount)"
                                : "\(roll.adjustPageStart + 1)…\(min(frameCount, roll.adjustPageStart + perPageCount)) / \(frameCount)"
                        )
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.ink)
                        .frame(minWidth: 54)
                        compactToolButton("▶", disabled: !canNext) {
                            if roll.adjustViewMode == .one {
                                stepPrimarySelection(delta: 1)
                            } else {
                                roll.adjustPageStart = min(max(0, frameCount - perPageCount), roll.adjustPageStart + perPageCount)
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Text("\(roll.selectedFrameIndices.count) of \(frameCount) sel")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundColor(palette.ink)

                compactToolButton("All", disabled: frameCount == 0) {
                    local.shiftSelectionAnchor = nil
                    roll.selectAllFrames()
                }
                .keyboardShortcut("a", modifiers: .command)

                HStack(spacing: 4) {
                    compactToolButton("Undo", disabled: !roll.canUndoAdjust) {
                        roll.undoAdjust()
                    }
                    compactToolButton("Redo", disabled: !roll.canRedoAdjust) {
                        roll.redoAdjust()
                    }
                }

                HStack(spacing: 4) {
                    compactToolButton("Copy", disabled: roll.selectedFrameIndices.isEmpty || roll.frameEdits.isEmpty) {
                        roll.copyGradeFromSelection()
                    }
                    .help("Copy Grade (⌘C)")
                    compactToolButton("Paste", disabled: !roll.hasCopiedGrade || roll.selectedFrameIndices.isEmpty) {
                        roll.pasteGradeToSelection(colourOnly: false)
                    }
                    .help("Paste Grade (⌘V) · ⌥⌘V for Colour Only")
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

                Rectangle()
                    .fill(palette.ink.opacity(0.25))
                    .frame(width: 1, height: 18)

                if isOneUp {
                    Text("1-UP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)

                    compactToolButton("Clip (J)", active: roll.showClippingOverlay, disabled: frameCount == 0) {
                        roll.showClippingOverlay.toggle()
                    }
                    .help("Highlight clipped shadows (blue) and highlights (red) (1-Up mode)")

                    compactToolButton("Loupe 100% (Z)", active: local.isLoupeMode, disabled: frameCount == 0) {
                        toggleLoupeMode()
                    }
                    .help("Inspect full-resolution 100% preview (1-Up mode)")

                    compactToolButton("WB Dropper (I)", active: local.isEyedropperMode, disabled: frameCount == 0) {
                        local.isEyedropperMode.toggle()
                    }
                    .help("Click a neutral area to balance colour (1-Up mode, I)")

                    compactToolButton("Tap Bal", active: local.isTapToBalanceArmed, disabled: frameCount == 0 || roll.isBusy) {
                        toggleTapToBalance()
                    }
                    .help("Click a subject or neutral region to segment and balance (1-Up mode)")
                } else {
                    Text("1-Up (↩): Clip (J) · Loupe (Z) · WB (I) · Tap Bal")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                        .padding(.vertical, 4)
                        .help("Switch to 1-Up view (press Return, 1, or double-click a frame) to use Clip, Loupe, and WB Dropper")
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
        HStack(spacing: 7) {
            if roll.adjustViewMode == .one {
                KeyHintChip("←→", "Nav")
                KeyHintChip("Esc", "Roll")
                KeyHintChip("Space", "Orig")
                KeyHintChip("⇧A", "Auto")
                KeyHintChip("⌥A", "Ring")
                KeyHintChip("⌘L", "Lab")
                KeyHintChip("J", "Clip")
                KeyHintChip("Z", "100%")
                KeyHintChip("I", "WB")
                KeyHintChip("X", "Skip")
                KeyHintChip("⌘Z", "Undo")
            } else {
                KeyHintChip("←→↑↓", "Nav")
                KeyHintChip("⇧←→", "Range")
                KeyHintChip("↩", "1-Up")
                KeyHintChip("Space", "Orig")
                KeyHintChip("⇧A", "Auto")
                KeyHintChip("⌥A", "Ring")
                KeyHintChip("⌘L", "Lab")
                KeyHintChip("X", "Skip")
                KeyHintChip("1/2/4/0", "View")
                KeyHintChip("⌘Z", "Undo")
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(palette.surface2)
    }


}
