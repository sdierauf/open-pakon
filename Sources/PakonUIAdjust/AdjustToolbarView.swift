import SwiftUI
import AppKit
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme


struct AdjustCompactToolButton: View {
    @Environment(\.brutalPalette) private var palette
    let title: String
    var active: Bool = false
    var disabled: Bool = false
    let onFocusCanvas: () -> Void
    let action: () -> Void

    var body: some View {
        Button(action: {
            action()
            onFocusCanvas()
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
}

struct AdjustTopBarView: View {
    @Environment(\.brutalPalette) private var palette
    let roll: RollManager
    let autoGrade: AutoGradeStore
    let local: AdjustLocalState
    let onStepSelection: (Int) -> Void
    let onToggleLoupe: () -> Void
    let onToggleTapToBalance: () -> Void
    let onFocusCanvas: () -> Void

    private var frameCount: Int { roll.boxes.count }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("VIEW")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(palette.muted)

                BrutalSegmentedControl(
                    options: AdjustViewMode.allCases.map { ($0, AdjustView.modeLabel($0)) },
                    selection: Binding(
                        get: { roll.adjustViewMode },
                        set: { newMode in
                            roll.adjustViewMode = newMode
                            onFocusCanvas()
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
                        AdjustCompactToolButton(title: "◀", disabled: !canPrev, onFocusCanvas: onFocusCanvas) {
                            onStepSelection(-1)
                        }
                        .accessibilityLabel("Previous frame")
                        .help("Previous frame (←)")
                        Text("\(curOneIdx + 1) / \(frameCount)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.ink)
                            .frame(minWidth: 50)
                        AdjustCompactToolButton(title: "▶", disabled: !canNext, onFocusCanvas: onFocusCanvas) {
                            onStepSelection(1)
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

                AdjustCompactToolButton(title: "All", disabled: frameCount == 0, onFocusCanvas: onFocusCanvas) {
                    local.shiftSelectionAnchor = nil
                    roll.selectAllFrames()
                }
                .help("Select All Frames (⌘A)")

                HStack(spacing: 4) {
                    AdjustCompactToolButton(title: "Undo", disabled: !roll.canUndoAdjust || roll.isBusy, onFocusCanvas: onFocusCanvas) {
                        roll.undoAdjust()
                    }
                    .help("Undo (⌘Z)")
                    AdjustCompactToolButton(title: "Redo", disabled: !roll.canRedoAdjust || roll.isBusy, onFocusCanvas: onFocusCanvas) {
                        roll.redoAdjust()
                    }
                    .help("Redo (⇧⌘Z)")
                }

                HStack(spacing: 4) {
                    AdjustCompactToolButton(title: "Copy", disabled: roll.selectedFrameIndices.isEmpty || roll.frameEdits.isEmpty, onFocusCanvas: onFocusCanvas) {
                        roll.copyGradeFromSelection()
                    }
                    .help("Copy Grade (⇧⌘C)")
                    AdjustCompactToolButton(title: "Paste", disabled: !roll.hasCopiedGrade || roll.selectedFrameIndices.isEmpty, onFocusCanvas: onFocusCanvas) {
                        roll.pasteGradeToSelection(colourOnly: false)
                    }
                    .help("Paste Grade (⇧⌘V) · ⌥⇧⌘V for Color Only")
                }
            }

            HStack(spacing: 6) {
                let isOneUp = roll.adjustViewMode == .one
                AdjustCompactToolButton(
                    title: roll.showOriginal ? "ORIGINAL (\(AppShortcuts.toggleOriginal))" : "Original (\(AppShortcuts.toggleOriginal))",
                    active: roll.showOriginal,
                    disabled: frameCount == 0,
                    onFocusCanvas: onFocusCanvas
                ) {
                    roll.setShowOriginal(!roll.showOriginal)
                }
                .help("Toggle before/after original preview (\(AppShortcuts.toggleOriginal))")

                if autoGrade.hasLabDirectorCompare {
                    AdjustCompactToolButton(
                        title: autoGrade.isShowingLabDirectorBefore ? "BEFORE LAB (\(AppShortcuts.toggleLabBefore))" : "Before Lab (\(AppShortcuts.toggleLabBefore))",
                        active: autoGrade.isShowingLabDirectorBefore,
                        disabled: frameCount == 0,
                        onFocusCanvas: onFocusCanvas
                    ) {
                        roll.toggleLabDirectorBefore()
                    }
                    .help("Toggle Before / After last Lab Director edit (\(AppShortcuts.toggleLabBefore))")
                }

                BrutalDivider(axis: .vertical, thickness: 1, subtle: true)
                    .frame(height: 18)

                if isOneUp {
                    let supportsColorWB = roll.film.supportsColorWBTools
                    Text("1-UP")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)

                    AdjustCompactToolButton(title: "Clip (J)", active: roll.showClippingOverlay, disabled: frameCount == 0, onFocusCanvas: onFocusCanvas) {
                        roll.showClippingOverlay.toggle()
                    }
                    .help("Highlight clipped shadows (blue) and highlights (red) (1-Up mode, J)")

                    AdjustCompactToolButton(title: "Loupe 100% (Z)", active: local.isLoupeMode, disabled: frameCount == 0, onFocusCanvas: onFocusCanvas) {
                        onToggleLoupe()
                    }
                    .help("Inspect full-resolution 100% preview (1-Up mode, Z)")

                    AdjustCompactToolButton(title: "WB Dropper (I)", active: local.isEyedropperMode, disabled: frameCount == 0 || !supportsColorWB, onFocusCanvas: onFocusCanvas) {
                        if !local.isEyedropperMode && roll.showOriginal {
                            roll.setShowOriginal(false)
                        }
                        local.isEyedropperMode.toggle()
                    }
                    .help(!supportsColorWB ? "WB Dropper is disabled for B&W film" : "Click a neutral area to balance color (1-Up mode, I)")

                    AdjustCompactToolButton(title: "Region WB (B)", active: local.isTapToBalanceArmed, disabled: frameCount == 0 || roll.isBusy || !supportsColorWB, onFocusCanvas: onFocusCanvas) {
                        if !local.isTapToBalanceArmed && roll.showOriginal {
                            roll.setShowOriginal(false)
                        }
                        onToggleTapToBalance()
                    }
                    .help(!supportsColorWB ? "Region WB is disabled for B&W film" : "Click a neutral object or surface to segment the region and balance color (1-Up mode, B)")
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
}

struct AdjustHintBarView: View {
    @Environment(\.brutalPalette) private var palette
    let roll: RollManager
    let autoGrade: AutoGradeStore
    let local: AdjustLocalState

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                if roll.adjustViewMode == .one {
                    KeyHintChip("←→", "Nav")
                    KeyHintChip("Space", "Roll")
                    KeyHintChip("Esc", local.hasActiveTool ? "Cancel Tool" : (autoGrade.labDirectorBarVisible ? "Close Lab" : "Roll"))
                    KeyHintChip(AppShortcuts.toggleOriginal, "Orig")
                    if autoGrade.hasLabDirectorCompare {
                        KeyHintChip(AppShortcuts.toggleLabBefore, "Lab B/A")
                    }
                    KeyHintChip(AppShortcuts.cycleColorZone, "Zone")
                    KeyHintChip(AppShortcuts.autoGrade, "Auto")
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
