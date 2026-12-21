import SwiftUI
import PakonCore
import PakonImage
import PakonUITheme

public struct RingAroundSheetView: View {
    @ObservedObject private var roll: RollManager
    @ObservedObject private var autoGrade: AutoGradeStore
    private let frameIndex: Int?

    public init(roll: RollManager, frameIndex: Int? = nil) {
        self._roll = ObservedObject(wrappedValue: roll)
        self._autoGrade = ObservedObject(wrappedValue: roll.autoGrade)
        self.frameIndex = frameIndex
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
            Divider().background(BrutalTheme.border)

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
            .background(BrutalTheme.paper)

            Divider().background(BrutalTheme.border)
            footerBar
        }
        .frame(minWidth: 760, idealWidth: 920, minHeight: 520, idealHeight: 640)
        .background(BrutalTheme.paper)
        .preferredColorScheme(BrutalTheme.isDark ? .dark : .light)
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("RING-AROUND CONTACT PROOF")
                        .font(.system(size: 13, weight: .black, design: .monospaced))
                        .tracking(0.8)
                        .foregroundColor(BrutalTheme.ink)
                    if let frameIndex {
                        badge("FRAME #\(frameIndex + 1)", bg: BrutalTheme.accent, fg: BrutalTheme.accentInk)
                    }
                    badge(AutoGradeUIHelpers.ringAroundShortcutLabel, bg: BrutalTheme.surface2, fg: BrutalTheme.muted)
                }
                Text("Compare candidate looks side-by-side. Click a proof to apply to the current frame, or apply across your selection.")
                    .font(.system(size: 11))
                    .foregroundColor(BrutalTheme.muted)
            }

            Spacer()

            if autoGrade.isGeneratingRingAround && !autoGrade.ringAroundCandidates.isEmpty {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Rendering…")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                }
            }

            BrutalButton("Close", kind: .ghost) {
                roll.dismissRingAroundSheet()
            }
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(BrutalTheme.surface2)
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("Generating Ring-Around proofs…")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.grid.3x2")
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(BrutalTheme.muted)
            Text("No Ring-Around candidates available yet.")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)
            Text("Select a graded frame with an active previewer to compare lab flavors, Lab Look DNA, and B&W grades.")
                .font(.system(size: 11))
                .foregroundColor(BrutalTheme.muted)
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
                ForEach(autoGrade.ringAroundCandidates) { candidate in
                    candidateCard(candidate)
                }
            }
            .padding(16)
        }
    }

    private func candidateCard(_ candidate: AutoGrade.RingAroundCandidate) -> some View {
        let isBaseline = candidate.isCurrentBaseline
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
                    badge("CURRENT", bg: BrutalTheme.accent, fg: BrutalTheme.accentInk)
                        .padding(6)
                }
            }
            .aspectRatio(3.0 / 2.0, contentMode: .fit)
            .overlay(
                Rectangle()
                    .stroke(isBaseline ? BrutalTheme.accent : BrutalTheme.border, lineWidth: isBaseline ? 2 : 1.5)
            )
            .contentShape(Rectangle())
            .onTapGesture {
                roll.applyRingAroundCandidate(candidate, applyToSelection: false)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(candidate.title)
                    .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .lineLimit(1)

                if !candidate.subtitle.isEmpty {
                    Text(candidate.subtitle)
                        .font(.system(size: 10))
                        .foregroundColor(BrutalTheme.muted)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            // Metadata badges
            HStack(spacing: 4) {
                if let flavor = candidate.flavor {
                    badge(flavor.menuDisplayName, bg: BrutalTheme.surface2, fg: BrutalTheme.ink)
                }
                if let labLook = candidate.labLook, labLook != .none {
                    badge(labLook.displayName, bg: BrutalTheme.surface2, fg: BrutalTheme.ink)
                }
                if let bwGrade = candidate.bwGrade {
                    badge(bwGrade.displayName, bg: BrutalTheme.surface2, fg: BrutalTheme.ink)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 6) {
                Button {
                    roll.applyRingAroundCandidate(candidate, applyToSelection: false)
                } label: {
                    Text(isBaseline ? "Keep Baseline" : "Apply")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(isBaseline ? BrutalTheme.ink : BrutalTheme.accentInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(isBaseline ? BrutalTheme.surface2 : BrutalTheme.accent)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(BrutalTheme.border, lineWidth: 1.5)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    roll.applyRingAroundCandidate(candidate, applyToSelection: true)
                } label: {
                    Text(canApplyToSelection ? "Apply to Selection (\(selectionCount))" : "Apply to Selection")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(canApplyToSelection ? BrutalTheme.ink : BrutalTheme.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(BrutalTheme.surface2)
                        .overlay(
                            RoundedRectangle(cornerRadius: 3)
                                .stroke(canApplyToSelection ? BrutalTheme.border : BrutalTheme.tab, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canApplyToSelection)
            }
        }
        .padding(10)
        .background(BrutalTheme.surface)
        .overlay(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .stroke(isBaseline ? BrutalTheme.accent : BrutalTheme.border, lineWidth: isBaseline ? 2.5 : BrutalTheme.borderWidth)
        )
        .background(
            RoundedRectangle(cornerRadius: BrutalTheme.radius)
                .fill(BrutalTheme.shadow)
                .offset(x: isBaseline ? 3 : 2, y: isBaseline ? 3 : 2)
        )
    }

    private var footerBar: some View {
        HStack {
            Text("\(autoGrade.ringAroundCandidates.count) candidate\(autoGrade.ringAroundCandidates.count == 1 ? "" : "s")")
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundColor(BrutalTheme.muted)
            Spacer()
            if selectionCount > 1 {
                Text("\(selectionCount) frames selected")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(BrutalTheme.surface2)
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
                    .stroke(BrutalTheme.border, lineWidth: 1)
            )
    }
}
