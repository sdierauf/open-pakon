import SwiftUI
import CoreGraphics
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme

public enum AutoGradeUIHelpers {
    public static let ringAroundShortcutLabel = "⌥A"
    public static let labDirectorShortcutLabel = "⌘L"
    public static let autoGradeShortcutLabel = "⇧A"
    public static let debugLogShortcutLabel = "⌥⌘L"

    public static let labDirectorPresets: [String] = [
        "Warmer editorial",
        "Open shadows",
        "Cooler tungsten fix",
        "Punchy Frontier",
        "Protect highlights",
        "High-key B&W"
    ]

    public static func normalizedTapPoint(_ location: CGPoint, in size: CGSize) -> CGPoint {
        let w = max(size.width, 1.0)
        let h = max(size.height, 1.0)
        let nx = min(max(location.x / w, 0.0), 1.0)
        let ny = min(max(location.y / h, 0.0), 1.0)
        return CGPoint(x: nx, y: ny)
    }
}

public struct AutoGradeControlsView: View {
    @Environment(\.brutalPalette) private var palette
    @ObservedObject private var roll: RollManager
    @ObservedObject private var autoGrade: AutoGradeStore
    private let activeFrameIndex: Int?
    private let onFocusCanvas: () -> Void
    private let onSaveFlavor: ((AutoGrade.Flavor) -> Void)?

    public init(
        roll: RollManager,
        activeFrameIndex: Int?,
        onFocusCanvas: @escaping () -> Void = {},
        onSaveFlavor: ((AutoGrade.Flavor) -> Void)? = nil
    ) {
        self._roll = ObservedObject(wrappedValue: roll)
        self._autoGrade = ObservedObject(wrappedValue: roll.autoGrade)
        self.activeFrameIndex = activeFrameIndex
        self.onFocusCanvas = onFocusCanvas
        self.onSaveFlavor = onSaveFlavor
    }

    private var selCount: Int { roll.selectedFrameIndices.count }
    private var autoDisabled: Bool { !roll.canAutoGrade }
    private var hasActiveFrame: Bool { activeFrameIndex != nil && !roll.boxes.isEmpty }
    private var isActiveAnchored: Bool {
        guard let idx = activeFrameIndex else { return false }
        return autoGrade.anchorFrames.contains(idx)
    }

    private var activeSessionID: Int? {
        guard let idx = activeFrameIndex else { return nil }
        return autoGrade.diagnoses[idx]?.sessionID
    }

    private var canPropagate: Bool {
        guard let idx = activeFrameIndex, hasActiveFrame, !roll.isBusy else { return false }
        return autoGrade.anchorFrames.contains(idx) || activeSessionID != nil
    }

    private var autoButtonLabel: String {
        if autoGrade.isAutoGrading { return "Auto…" }
        return selCount > 1 ? "Auto (\(selCount))" : "Auto"
    }

    private var hasNonDefaultMode: Bool {
        autoGrade.scope != .all || (!roll.film.isGrey && autoGrade.moodMode != .natural) || (roll.film.isGrey && autoGrade.bwGrade != .classic25)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Single clean darkroom row: Flavor Menu + primary Auto button + compact `⋯` tools menu
            HStack(spacing: 5) {
                Menu {
                    ForEach(AutoGrade.Flavor.allCases) { flavor in
                        Button {
                            autoGrade.flavor = flavor
                            onSaveFlavor?(flavor)
                            onFocusCanvas()
                        } label: {
                            HStack {
                                Text(flavor.menuDisplayName)
                                if autoGrade.flavor == flavor {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(autoGrade.flavor.menuDisplayName)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(palette.muted)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.surface2)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(palette.border, lineWidth: 1.5)
                    )
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help(autoGrade.flavor.subtitle)

                Button {
                    roll.autoGradeSelectedFrames(
                        flavor: autoGrade.flavor,
                        scope: autoGrade.scope,
                        moodMode: autoGrade.moodMode,
                        bwGrade: autoGrade.bwGrade
                    )
                    onFocusCanvas()
                } label: {
                    HStack(spacing: 4) {
                        Text(autoButtonLabel)
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                            .foregroundColor(autoDisabled ? palette.muted : palette.accentInk)
                            .lineLimit(1)
                        if !autoGrade.isAutoGrading {
                            Text(AutoGradeUIHelpers.autoGradeShortcutLabel)
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundColor(autoDisabled ? palette.muted.opacity(0.7) : palette.accentInk.opacity(0.78))
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .fixedSize()
                    .background(autoDisabled ? palette.surface2 : palette.accent)
                    .overlay(
                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                            .stroke(autoDisabled ? palette.tab : palette.border, lineWidth: BrutalTheme.borderWidth)
                    )
                    .background(
                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                            .fill(autoDisabled ? Color.clear : palette.shadow)
                            .offset(x: autoDisabled ? 0 : 1.5, y: autoDisabled ? 0 : 1.5)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(autoDisabled)
                .transaction { $0.animation = nil }
                .help(selCount > 1
                    ? "Auto-grade \(selCount) selected frames with \(autoGrade.flavor.menuDisplayName) (\(AutoGradeUIHelpers.autoGradeShortcutLabel))"
                    : "Auto-grade selected frame with \(autoGrade.flavor.menuDisplayName) (\(AutoGradeUIHelpers.autoGradeShortcutLabel))")

                Menu {
                    Button {
                        roll.openRingAroundSheet(for: activeFrameIndex)
                        onFocusCanvas()
                    } label: {
                        Text("Ring-Around… (\(AutoGradeUIHelpers.ringAroundShortcutLabel))")
                    }
                    .disabled(!hasActiveFrame || roll.isBusy)

                    Button {
                        roll.toggleLabDirectorBar()
                        onFocusCanvas()
                    } label: {
                        Text("Lab Director… (\(AutoGradeUIHelpers.labDirectorShortcutLabel))")
                    }

                    Button {
                        roll.autoOrientSelectedFrames()
                        onFocusCanvas()
                    } label: {
                        Text("Auto-Orient Selected")
                    }
                    .disabled(selCount == 0 || roll.isBusy)

                    Divider()

                    Menu("Scope") {
                        ForEach(AutoGrade.AutoGradeScope.uiCases) { scope in
                            Button {
                                autoGrade.scope = scope
                                onFocusCanvas()
                            } label: {
                                HStack {
                                    Text(scope.displayName)
                                    if autoGrade.scope == scope {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }

                    if roll.film.isGrey {
                        Menu("B&W Paper Grade") {
                            ForEach(BWGrade.allCases) { grade in
                                Button {
                                    autoGrade.bwGrade = grade
                                    onFocusCanvas()
                                } label: {
                                    HStack {
                                        Text(grade.displayName)
                                        if autoGrade.bwGrade == grade {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        Menu("Mood") {
                            ForEach(AutoGrade.MoodMode.uiCases) { mood in
                                Button {
                                    autoGrade.moodMode = mood
                                    onFocusCanvas()
                                } label: {
                                    HStack {
                                        Text(mood.displayName)
                                        if autoGrade.moodMode == mood {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Divider()

                    Button {
                        guard let idx = activeFrameIndex else { return }
                        roll.toggleAnchorFrame(idx)
                        onFocusCanvas()
                    } label: {
                        Text(isActiveAnchored ? "Unpin Session Anchor" : "Pin as Session Anchor")
                    }
                    .disabled(!hasActiveFrame || roll.isBusy)

                    Button {
                        guard let idx = activeFrameIndex else { return }
                        roll.propagateAnchorToSession(idx)
                        onFocusCanvas()
                    } label: {
                        Text("Propagate Anchor to Session")
                    }
                    .disabled(!canPropagate)

                    Button {
                        roll.recordTasteFeedbackForSelectedFrames()
                        onFocusCanvas()
                    } label: {
                        Text("Learn Taste from Frame")
                    }
                    .disabled(!hasActiveFrame || roll.isBusy)
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(palette.ink)
                            .frame(width: 24, height: 22)
                            .background(palette.surface2)
                            .overlay(
                                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                    .stroke(palette.border, lineWidth: 1.5)
                            )
                        if hasNonDefaultMode {
                            Circle()
                                .fill(palette.accent)
                                .frame(width: 6, height: 6)
                                .overlay(Circle().stroke(palette.border, lineWidth: 1))
                                .offset(x: 2, y: -2)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More Auto Grade tools (Ring-Around, Lab Director, Auto-Orient, Scope, Mood, Anchor)")
            }

            // Compact active-mode chip only when non-default Scope/Mood/B&W Grade is active
            if hasNonDefaultMode {
                HStack(spacing: 4) {
                    Text(nonDefaultModeLabel)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.accentInk)
                        .lineLimit(1)
                    Button {
                        autoGrade.scope = .all
                        autoGrade.moodMode = .natural
                        autoGrade.bwGrade = .classic25
                        onFocusCanvas()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 7.5, weight: .black))
                            .foregroundColor(palette.accentInk.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .help("Reset Scope and Mood back to defaults")
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(palette.accent.opacity(0.9))
                .overlay(
                    RoundedRectangle(cornerRadius: 2.5)
                        .stroke(palette.border, lineWidth: 1)
                )
            }

            // Quiet single-line status caption only when relevant
            if let status = autoGrade.statusText, !status.isEmpty {
                Text(status)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(palette.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .transaction { $0.animation = nil }
    }

    private var nonDefaultModeLabel: String {
        var parts: [String] = []
        if autoGrade.scope != .all { parts.append(autoGrade.scope.displayName) }
        if !roll.film.isGrey && autoGrade.moodMode != .natural { parts.append(autoGrade.moodMode.displayName) }
        if roll.film.isGrey && autoGrade.bwGrade != .classic25 { parts.append(autoGrade.bwGrade.displayName) }
        return parts.joined(separator: " · ")
    }
}
