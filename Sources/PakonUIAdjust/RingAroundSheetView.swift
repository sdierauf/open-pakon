import SwiftUI
import PakonCore
import PakonImage
import PakonUITheme

@MainActor
private final class RingAroundLocalState: ObservableObject {
    @Published var focusedIndex: Int = 0
}

public struct RingAroundSheetView: View {
    @Environment(\.brutalPalette) private var palette
    @ObservedObject private var roll: RollManager
    @ObservedObject private var autoGrade: AutoGradeStore
    private let frameIndex: Int?
    @StateObject private var local = RingAroundLocalState()
    @FocusState private var sheetFocused: Bool

    public init(roll: RollManager, frameIndex: Int? = nil) {
        self._roll = ObservedObject(wrappedValue: roll)
        self._autoGrade = ObservedObject(wrappedValue: roll.autoGrade)
        self.frameIndex = frameIndex
    }

    private var tileAspect: CGFloat {
        guard let idx = frameIndex,
              let cg = roll.displayImage(for: idx),
              cg.width > 0, cg.height > 0 else {
            return 3.0 / 2.0
        }
        return min(max(CGFloat(cg.width) / CGFloat(cg.height), 1.0), 2.4)
    }

    private var selectionCount: Int {
        roll.selectedFrameIndices.count
    }

    private var canApplyToSelection: Bool {
        selectionCount > 1
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            BrutalDivider(thickness: 1.5)

            Group {
                if autoGrade.isGeneratingRingAround && autoGrade.ringAroundCandidates.isEmpty {
                    loadingState
                } else if autoGrade.ringAroundCandidates.isEmpty {
                    emptyState
                } else {
                    candidateGrid
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.paper)

            BrutalDivider(thickness: 1.5)
            footerBar
        }
        .frame(minWidth: 760, idealWidth: 920, minHeight: 520, idealHeight: 640)
        .background(palette.paper)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .focusable()
        .focused($sheetFocused)
        .focusEffectDisabled()
        .onAppear { sheetFocused = true }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .return]) { press in
            let count = autoGrade.ringAroundCandidates.count
            guard count > 0 else { return .ignored }
            switch press.key {
            case .leftArrow, .upArrow:
                local.focusedIndex = max(0, local.focusedIndex - 1)
                return .handled
            case .rightArrow, .downArrow:
                local.focusedIndex = min(count - 1, local.focusedIndex + 1)
                return .handled
            case .return:
                let cand = autoGrade.ringAroundCandidates[min(max(0, local.focusedIndex), count - 1)]
                if cand.isCurrentBaseline {
                    roll.dismissRingAroundSheet()
                } else {
                    roll.applyRingAroundCandidate(cand, applyToSelection: press.modifiers.contains(.shift) && canApplyToSelection)
                }
                return .handled
            default:
                return .ignored
            }
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "123456789")) { press in
            guard let digit = Int(press.characters),
                  digit >= 1,
                  digit <= autoGrade.ringAroundCandidates.count else { return .ignored }
            let idx = digit - 1
            local.focusedIndex = idx
            let cand = autoGrade.ringAroundCandidates[idx]
            if cand.isCurrentBaseline {
                roll.dismissRingAroundSheet()
            } else {
                roll.applyRingAroundCandidate(cand, applyToSelection: false)
            }
            return .handled
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("RING-AROUND CONTACT PROOF")
                        .font(.system(size: 13, weight: .black, design: .monospaced))
                        .tracking(0.8)
                        .foregroundColor(palette.ink)
                    if let frameIndex {
                        badge("FRAME #\(frameIndex + 1)", bg: palette.accent, fg: palette.accentInk)
                    }
                    badge(AutoGradeUIHelpers.ringAroundShortcutLabel, bg: palette.surface2, fg: palette.muted)
                }
                Text("Compare candidate looks side-by-side. Click a proof to apply to the current frame, or apply across your selection.")
                    .font(.system(size: 11))
                    .foregroundColor(palette.muted)
            }

            Spacer()

            if autoGrade.isGeneratingRingAround && !autoGrade.ringAroundCandidates.isEmpty {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Rendering…")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(palette.muted)
                }
            }

            BrutalButton("Close", kind: .ghost) {
                roll.dismissRingAroundSheet()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(palette.surface2)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("Generating Ring-Around proofs…")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(palette.ink)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.grid.3x2")
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(palette.muted)
            Text("No Ring-Around candidates available yet.")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(palette.ink)
            Text("Select a graded frame with an active previewer to compare lab flavors, Lab Look DNA, and B&W grades.")
                .font(.system(size: 11))
                .foregroundColor(palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var candidateGrid: some View {
        ScrollView {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 240, maximum: 320), spacing: 14)],
                spacing: 14
            ) {
                ForEach(Array(autoGrade.ringAroundCandidates.enumerated()), id: \.element.id) { idx, candidate in
                    candidateCard(candidate, position: idx)
                }
            }
            .padding(16)
        }
    }

    private func candidateCard(_ candidate: AutoGrade.RingAroundCandidate, position: Int) -> some View {
        let isBaseline = candidate.isCurrentBaseline
        let isFocusedCard = (position == local.focusedIndex)
        return VStack(alignment: .leading, spacing: 8) {
            // Proof preview well
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color(red: 0.14, green: 0.14, blue: 0.14))

                if let cg = candidate.image {
                    Image(decorative: cg, scale: 1.0)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(6)
                } else {
                    VStack(spacing: 6) {
                        if autoGrade.isGeneratingRingAround {
                            ProgressView()
                                .colorScheme(.dark)
                                .controlSize(.small)
                        } else {
                            Image(systemName: "photo")
                                .font(.system(size: 20, weight: .medium))
                                .foregroundColor(Color(white: 0.58))
                        }
                        Text(autoGrade.isGeneratingRingAround ? "RENDERING" : "PREVIEW UNAVAILABLE")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(Color(white: 0.68))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if isBaseline {
                    badge("CURRENT", bg: palette.accent, fg: palette.accentInk)
                        .padding(6)
                }

                if position < 9 {
                    VStack {
                        HStack {
                            Spacer()
                            badge("\(position + 1)", bg: isFocusedCard ? palette.accent : palette.surface, fg: isFocusedCard ? palette.accentInk : palette.ink)
                                .padding(6)
                        }
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }
            }
            .aspectRatio(tileAspect, contentMode: .fit)
            .overlay(
                Rectangle()
                    .stroke((isBaseline || isFocusedCard) ? palette.stageHighlight : palette.border, lineWidth: (isBaseline || isFocusedCard) ? 2 : 1.5)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                if isBaseline {
                    roll.dismissRingAroundSheet()
                } else {
                    roll.applyRingAroundCandidate(candidate, applyToSelection: false)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(candidate.title)
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundColor(palette.ink)
                    .lineLimit(1)

                if !candidate.subtitle.isEmpty {
                    Text(candidate.subtitle)
                        .font(.system(size: 10))
                        .foregroundColor(palette.muted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Metadata badges
            HStack(spacing: 4) {
                if let flavor = candidate.flavor {
                    badge(flavor.menuDisplayName, bg: palette.surface2, fg: palette.ink)
                }
                if let labLook = candidate.labLook, labLook != .none {
                    badge(labLook.displayName, bg: palette.surface2, fg: palette.ink)
                }
                if let bwGrade = candidate.bwGrade {
                    badge(bwGrade.displayName, bg: palette.surface2, fg: palette.ink)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Button {
                    if isBaseline {
                        roll.dismissRingAroundSheet()
                    } else {
                        roll.applyRingAroundCandidate(candidate, applyToSelection: false)
                    }
                } label: {
                    Text(isBaseline ? "Keep Baseline" : "Apply")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(isBaseline ? palette.ink : palette.accentInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(isBaseline ? palette.surface2 : palette.accent)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(palette.border, lineWidth: 1.5)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    roll.applyRingAroundCandidate(candidate, applyToSelection: true)
                } label: {
                    Text(canApplyToSelection ? "Apply to Selection (\(selectionCount))" : "Apply to Selection")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(canApplyToSelection ? palette.ink : palette.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(palette.surface2)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(canApplyToSelection ? palette.border : palette.tab, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canApplyToSelection)
            }
        }
        .padding(10)
        .background(palette.surface)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .inset(by: 1.5)
                .stroke((isBaseline || isFocusedCard) ? palette.accent : Color.clear, lineWidth: 2.5)
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(palette.border, lineWidth: (isBaseline || isFocusedCard) ? 2 : BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(palette.shadow)
                .offset(x: (isBaseline || isFocusedCard) ? 3 : 2, y: (isBaseline || isFocusedCard) ? 3 : 2)
        )
    }

    private var footerBar: some View {
        HStack {
            Text("\(autoGrade.ringAroundCandidates.count) candidate\(autoGrade.ringAroundCandidates.count == 1 ? "" : "s") · Keys: 1–9, ←→, ↩ Apply, ⇧↩ Selection, Esc Close")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundColor(palette.muted)
            Spacer()
            if selectionCount > 1 {
                Text("\(selectionCount) frames selected")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(palette.ink)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(palette.surface2)
    }

    private func badge(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text)
            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
            .foregroundColor(fg)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(bg)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(palette.border, lineWidth: 1)
            )
    }
}
