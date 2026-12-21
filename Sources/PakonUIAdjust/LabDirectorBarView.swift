import SwiftUI
import PakonCore
import PakonImage
import PakonUITheme

public struct LabDirectorBarView: View {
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
            return BrutalTheme.warn
        }
        return BrutalTheme.ok
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Header row: title, shortcut badge, availability, spinner, dismiss
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Text("LAB DIRECTOR")
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .tracking(0.8)
                        .foregroundColor(BrutalTheme.ink)
                    Text(AutoGradeUIHelpers.labDirectorShortcutLabel)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(BrutalTheme.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(BrutalTheme.border.opacity(0.65), lineWidth: 1)
                        )
                }

                HStack(spacing: 4) {
                    Circle()
                        .fill(availabilityDotColor)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(BrutalTheme.border, lineWidth: 0.75))
                    Text(availabilityLabel)
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                if autoGrade.isRunningLabDirector {
                    HStack(spacing: 4) {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Directing…")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(BrutalTheme.ink)
                    }
                }

                Button {
                    promptFocused = false
                    roll.toggleLabDirectorBar()
                    onDismissFocus?()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(BrutalTheme.ink)
                        .frame(width: 20, height: 20)
                        .background(BrutalTheme.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2.5)
                                .stroke(BrutalTheme.border, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Hide Lab Director (\(AutoGradeUIHelpers.labDirectorShortcutLabel))")
            }

            // Prompt entry row
            HStack(spacing: 6) {
                TextField("Direct the grade (e.g. \"Warmer editorial portraits, open shadows\")", text: $autoGrade.labDirectorPrompt)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .focused($promptFocused)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(BrutalTheme.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                            .stroke(BrutalTheme.border, lineWidth: 1.5)
                    )
                    .preferredColorScheme(BrutalTheme.isDark ? .dark : .light)
                    .onSubmit {
                        submitCurrentPrompt()
                    }

                BrutalButton(
                    autoGrade.isRunningLabDirector ? "Running…" : "Submit",
                    kind: .primary,
                    disabled: autoGrade.isRunningLabDirector || trimmedPrompt.isEmpty
                ) {
                    submitCurrentPrompt()
                }
            }

            // Quick-chip presets row
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(AutoGradeUIHelpers.labDirectorPresets, id: \.self) { preset in
                        Button {
                            autoGrade.labDirectorPrompt = preset
                            roll.submitLabDirectorPrompt(preset)
                        } label: {
                            Text(preset)
                                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                                .foregroundColor(BrutalTheme.ink)
                                .lineLimit(1)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(BrutalTheme.surface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 3)
                                        .stroke(BrutalTheme.tab, lineWidth: 1)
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
                            .foregroundColor(note.usedAppleIntelligence ? BrutalTheme.accentInk : BrutalTheme.ink)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1.5)
                            .background(note.usedAppleIntelligence ? BrutalTheme.accent : BrutalTheme.surface2)
                            .overlay(
                                RoundedRectangle(cornerRadius: 2)
                                    .stroke(BrutalTheme.border, lineWidth: 1)
                            )

                        Text(note.summary)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(BrutalTheme.ink)
                            .lineLimit(2)

                        Spacer(minLength: 4)

                        Text("\"\(note.prompt)\"")
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundColor(BrutalTheme.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    if !note.rationale.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 4) {
                                ForEach(note.rationale, id: \.self) { item in
                                    Text(item)
                                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                        .foregroundColor(BrutalTheme.muted)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(BrutalTheme.surface)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 2)
                                                .stroke(BrutalTheme.tab.opacity(0.8), lineWidth: 1)
                                        )
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(BrutalTheme.surface)
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .stroke(BrutalTheme.border.opacity(0.8), lineWidth: 1)
                )
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(BrutalTheme.surface2)
        .onAppear {
            promptFocused = true
        }
    }

    private func submitCurrentPrompt() {
        guard !autoGrade.isRunningLabDirector, !trimmedPrompt.isEmpty else { return }
        roll.submitLabDirectorPrompt(trimmedPrompt)
    }
}
