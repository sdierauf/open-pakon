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
                .frame(width: 120)

                if roll.adjustViewMode == .one && frameCount > 1 {
                    let curOneIdx = roll.primarySelectedFrameIndex ?? roll.adjustPageStart
                    let canPrev = curOneIdx > 0
                    let canNext = curOneIdx + 1 < frameCount
                    HStack(spacing: 4) {
                        compactToolButton("◀", disabled: !canPrev) {
                            stepPrimarySelection(delta: -1)
                        }
                        .accessibilityLabel("Previous frame")
                        .help("Previous frame (←)")
                        Text("\(curOneIdx + 1) / \(frameCount)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.ink)
                            .frame(minWidth: 50)
                        compactToolButton("▶", disabled: !canNext) {
                            stepPrimarySelection(delta: 1)
                        }
                        .accessibilityLabel("Next frame")
                        .help("Next frame (→)")
                    }
                }

                Spacer(minLength: 4)

                Text(roll.adjustViewMode == .one && frameCount > 1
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
                    roll.showOriginal ? "ORIGINAL (\(AppShortcuts.toggleOriginal))" : "Original (\(AppShortcuts.toggleOriginal))",
                    active: roll.showOriginal,
                    disabled: frameCount == 0
                ) {
                    roll.setShowOriginal(!roll.showOriginal)
                }
                .help("Toggle before/after original preview (\(AppShortcuts.toggleOriginal))")

                if autoGrade.hasLabDirectorCompare {
                    compactToolButton(
                        autoGrade.isShowingLabDirectorBefore ? "BEFORE LAB (\(AppShortcuts.toggleLabBefore))" : "Before Lab (\(AppShortcuts.toggleLabBefore))",
                        active: autoGrade.isShowingLabDirectorBefore,
                        disabled: frameCount == 0
                    ) {
                        roll.toggleLabDirectorBefore()
                        canvasFocused = true
                    }
                    .help("Toggle Before / After last Lab Director edit (\(AppShortcuts.toggleLabBefore))")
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
                    Text("1-Up (Space / ↩): Clip (J) · Loupe (Z) · WB (I) · Region WB (B)")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                        .padding(.vertical, 4)
                        .help("Switch to 1-Up view (press Space, Return, 1, or double-click a frame) to use Clip, Loupe, WB Dropper, and Region WB")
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
                    KeyHintChip("Space", "Roll")
                    KeyHintChip("Esc", local.toolMode != .none ? "Cancel Tool" : (autoGrade.labDirectorBarVisible ? "Close Lab" : "Roll"))
                    KeyHintChip(AppShortcuts.toggleOriginal, "Orig")
                    if autoGrade.hasLabDirectorCompare {
                        KeyHintChip(AppShortcuts.toggleLabBefore, "Lab B/A")
                    }
                    KeyHintChip(AppShortcuts.cycleColorZone, "Zone")
                    KeyHintChip(AppShortcuts.autoGrade, "Auto")
                    KeyHintChip(AppShortcuts.ringAround, "Ring")
                    KeyHintChip(AppShortcuts.labDirector, "Lab")
                    KeyHintChip(AppShortcuts.clipOverlay, "Clip")
                    KeyHintChip(AppShortcuts.loupe, "100%")
                    KeyHintChip(AppShortcuts.wbDropper, "WB")
                    KeyHintChip(AppShortcuts.regionWB, "Region WB")
                    KeyHintChip(AppShortcuts.skipFrame, "Skip")
                    KeyHintChip(AppShortcuts.shortcutsSheetQuick, "Keys")
                } else {
                    KeyHintChip("←→↑↓", "Nav")
                    KeyHintChip("⇧←→", "Range")
                    KeyHintChip("Space", "1-Up")
                    KeyHintChip(AppShortcuts.toggleOriginal, "Orig")
                    if autoGrade.hasLabDirectorCompare {
                        KeyHintChip(AppShortcuts.toggleLabBefore, "Lab B/A")
                    }
                    KeyHintChip(AppShortcuts.cycleColorZone, "Zone")
                    KeyHintChip(AppShortcuts.autoGrade, "Auto")
                    KeyHintChip(AppShortcuts.ringAround, "Ring")
                    KeyHintChip(AppShortcuts.labDirector, "Lab")
                    KeyHintChip(AppShortcuts.skipFrame, "Skip")
                    KeyHintChip(AppShortcuts.shortcutsSheetQuick, "Keys")
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(palette.surface2)
    }


}
