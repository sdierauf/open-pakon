import SwiftUI
import PakonCore
import PakonImage
import PakonUITheme

public struct LabDirectorBarView: View {
    @Environment(\.brutalPalette) private var palette
    @ObservedObject private var roll: RollManager
    @ObservedObject private var autoGrade: AutoGradeStore
    private let onDismissFocus: (() -> Void)?
    @FocusState private var promptFocused: Bool

    public init(roll: RollManager, onDismissFocus: (() -> Void)? = nil) {
        self._roll = ObservedObject(wrappedValue: roll)
        self._autoGrade = ObservedObject(wrappedValue: roll.autoGrade)
        self.onDismissFocus = onDismissFocus
    }

    private var trimmedPrompt: String {
        autoGrade.labDirectorPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var availabilityLabel: String {
        let trimmed = autoGrade.labDirectorAvailabilityText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "On-Device Ready" : trimmed
    }

    private var availabilityDotColor: Color {
        let lower = availabilityLabel.lowercased()
        if lower.contains("unavailable") || lower.contains("disabled") || lower.contains("offline") {
            return palette.warn
        }
        return palette.ok
    }

    private var targetScopeLabel: String {
        let sel = roll.selectedFrameIndices.count
        if sel > 1 { return "\(sel) SELECTED" }
        if let p = roll.primarySelectedFrameIndex { return "FRAME #\(p + 1)" }
        return "ROLL"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Header row: title, shortcut badge, availability, spinner, dismiss
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Text("LAB DIRECTOR")
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .tracking(0.8)
                        .foregroundColor(palette.ink)
                    Text(AutoGradeUIHelpers.labDirectorShortcutLabel)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(palette.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(palette.border.opacity(0.65), lineWidth: 1)
                        )
                }

                BrutalPill(targetScopeLabel, fill: palette.surface, foreground: palette.ink)

                HStack(spacing: 4) {
                    Circle()
                        .fill(availabilityDotColor)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(palette.border, lineWidth: 0.75))
                    Text(availabilityLabel)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(palette.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if autoGrade.isRunningLabDirector {
                    let progressLabel: String = {
                        if autoGrade.labDirectorTotalCount > 1 {
                            if let active = autoGrade.labDirectorActiveFrameNumber {
                                return "Directing #\(active) (\(autoGrade.labDirectorCompletedCount)/\(autoGrade.labDirectorTotalCount))…"
                            }
                            return "Frame \(autoGrade.labDirectorCompletedCount)/\(autoGrade.labDirectorTotalCount)"
                        }
                        return "Directing…"
                    }()
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.mini)
                        Text(progressLabel)
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(palette.ink)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(progressLabel)
                    .layoutPriority(1)
                }

                if autoGrade.hasLabDirectorCompare {
                    let isBefore = autoGrade.isShowingLabDirectorBefore
                    Button {
                        roll.toggleLabDirectorBefore()
                        onDismissFocus?()
                    } label: {
                        Text(isBefore ? "Showing Before (\(AppShortcuts.toggleLabBefore))" : "Before / After (\(AppShortcuts.toggleLabBefore))")
                            .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                            .foregroundColor(isBefore ? palette.accentInk : palette.ink)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(isBefore ? palette.accent : palette.surface)
                            .overlay(RoundedRectangle(cornerRadius: 2.5).stroke(palette.border, lineWidth: 1.5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .layoutPriority(1)
                    .accessibilityLabel(isBefore ? "Showing before Lab Director grade" : "Toggle before and after Lab Director grade")
                    .accessibilityAddTraits(isBefore ? .isSelected : [])
                    .help("Toggle Before / After Lab Director (\(AppShortcuts.toggleLabBefore))")
                }

                Button {
                    promptFocused = false
                    roll.toggleLabDirectorBar()
                    onDismissFocus?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(palette.ink)
                        .frame(width: 20, height: 20)
                        .background(palette.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2.5)
                                .stroke(palette.border, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide Lab Director")
                .help("Hide Lab Director (\(AutoGradeUIHelpers.labDirectorShortcutLabel))")
            }

            // Prompt entry row
            HStack(spacing: 6) {
                TextField("Direct the grade (e.g. \"Even contrast, cooler highlights\")", text: $autoGrade.labDirectorPrompt)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(palette.ink)
                    .focused($promptFocused)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(palette.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                            .stroke(palette.border, lineWidth: 1.5)
                    )
                    .preferredColorScheme(palette.isDark ? .dark : .light)
                    .onSubmit {
                        submitCurrentPrompt()
                    }
                    .onExitCommand {
                        promptFocused = false
                        roll.toggleLabDirectorBar()
                        onDismissFocus?()
                    }

                if autoGrade.isRunningLabDirector {
                    BrutalButton(
                        "Cancel",
                        kind: .danger,
                        disabled: false
                    ) {
                        roll.cancelLabDirector()
                        promptFocused = false
                        onDismissFocus?()
                    }
                    .accessibilityLabel("Cancel Lab Director")
                    .help("Cancel in-progress Lab Director run (keeps completed frames)")
                    .layoutPriority(1)
                } else {
                    BrutalButton(
                        "Submit",
                        kind: .primary,
                        disabled: trimmedPrompt.isEmpty
                    ) {
                        submitCurrentPrompt()
                    }
                    .accessibilityLabel("Submit Lab Director prompt")
                }
            }

            // Quick-chip presets row
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(AutoGradeUIHelpers.labDirectorPresets, id: \.self) { preset in
                        Button {
                            autoGrade.labDirectorPrompt = preset
                            roll.submitLabDirectorPrompt(preset)
                            promptFocused = false
                            onDismissFocus?()
                        } label: {
                            Text(preset)
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(palette.ink)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(palette.surface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3)
                                        .stroke(palette.tab, lineWidth: 1)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(autoGrade.isRunningLabDirector)
                        .transaction { $0.animation = nil }
                    }
                }
            }

            // Last LabDirectorNote display
            if let note = autoGrade.lastLabDirectorNote {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(note.usedAppleIntelligence ? "APPLE INTELLIGENCE" : "HEURISTIC")
                            .font(.system(size: 8.5, weight: .black, design: .monospaced))
                            .foregroundColor(note.usedAppleIntelligence ? palette.accentInk : palette.ink)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(note.usedAppleIntelligence ? palette.accent : palette.surface2)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2)
                                    .stroke(palette.border, lineWidth: 1)
                            )

                        Text(note.summary)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(palette.ink)
                            .lineLimit(2)

                        Spacer(minLength: 4)

                        Text("\"\(note.prompt)\"")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(palette.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if roll.canUndoAdjust {
                            Button("Undo") {
                                roll.undoAdjust()
                                onDismissFocus?()
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.ink)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(palette.surface2)
                            .overlay(RoundedRectangle(cornerRadius: 2).stroke(palette.border, lineWidth: 1))
                            .opacity(autoGrade.isRunningLabDirector ? 0.5 : 1.0)
                            .disabled(autoGrade.isRunningLabDirector)
                            .help("Undo last Lab Director grade")
                        }
                    }

                    if !note.appliedDeltaBadges.isEmpty || !note.rationale.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(note.appliedDeltaBadges, id: \.self) { badge in
                                    Text(badge)
                                        .font(.system(size: 9, weight: .black, design: .monospaced))
                                        .foregroundColor(palette.ink)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(palette.surface2)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 2)
                                                .stroke(palette.border, lineWidth: 1)
                                        )
                                }
                                ForEach(note.rationale, id: \.self) { item in
                                    Text(item)
                                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                        .foregroundColor(palette.muted)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(palette.surface)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 2)
                                                .stroke(palette.tab.opacity(0.8), lineWidth: 1)
                                        )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(palette.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(palette.border.opacity(0.8), lineWidth: 1)
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.surface2)
        .onAppear {
            promptFocused = true
        }
    }

    private func submitCurrentPrompt() {
        guard !autoGrade.isRunningLabDirector, !trimmedPrompt.isEmpty else { return }
        roll.submitLabDirectorPrompt(trimmedPrompt)
        promptFocused = false
        onDismissFocus?()
    }
}
