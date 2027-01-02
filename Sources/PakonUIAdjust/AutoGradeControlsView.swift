import SwiftUI
import CoreGraphics
import PakonCore
import PakonProto
import PakonImage
import PakonUITheme

public enum AutoGradeUIHelpers {
    public static let labDirectorShortcutLabel = AppShortcuts.labDirector
    public static let autoGradeShortcutLabel = AppShortcuts.autoGrade
    public static let autoOrientShortcutLabel = AppShortcuts.autoOrient
    public static let debugLogShortcutLabel = AppShortcuts.debugLog

    public static let labDirectorPresets: [String] = [
        "Even contrast",
        "Warmer editorial",
        "Open shadows",
        "Cooler tungsten fix",
        "Punchier contrast",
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
    private let roll: RollManager
    private let autoGrade: AutoGradeStore
    private let activeFrameIndex: Int?
    private let onFocusCanvas: () -> Void

    public init(
        roll: RollManager,
        activeFrameIndex: Int?,
        onFocusCanvas: @escaping () -> Void = {}
    ) {
        self.roll = roll
        self.autoGrade = roll.autoGrade
        self.activeFrameIndex = activeFrameIndex
        self.onFocusCanvas = onFocusCanvas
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

    private enum NonDefaultMode {
        case bwGrade(BWGrade)
        case frontierProDIToneOff

        var chipLabel: String {
            switch self {
            case .bwGrade(let grade): return grade.displayName
            case .frontierProDIToneOff: return "Pro-DI Tone Off"
            }
        }

        var resetAccessibilityLabel: String {
            switch self {
            case .bwGrade: return "Reset B&W paper grade to default"
            case .frontierProDIToneOff: return "Re-enable Frontier Pro-DI tone shaping"
            }
        }
    }

    private var isFrontierColorRoll: Bool {
        roll.engine.inspectorProfile.showsFrontierRollSettings && roll.film == .c41
    }

    private var activeNonDefaultMode: NonDefaultMode? {
        if roll.film.isGrey && autoGrade.bwGrade != .classic25 {
            return .bwGrade(autoGrade.bwGrade)
        }
        if isFrontierColorRoll && !autoGrade.frontierProDITone {
            return .frontierProDIToneOff
        }
        return nil
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            // Single clean darkroom row: primary Auto button + compact `⋯` tools menu
            HStack(spacing: 5) {
                Button {
                    roll.autoGradeSelectedFrames(bwGrade: autoGrade.bwGrade)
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
                                .foregroundColor(autoDisabled ? palette.muted : palette.accentInk)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .brutalChrome(
                        fill: autoDisabled ? palette.surface2 : palette.accent,
                        border: autoDisabled ? palette.tab : palette.border,
                        shadowOffset: autoDisabled ? 0 : 1.5
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(autoDisabled)
                .transaction { $0.animation = nil }
                .help(selCount > 1
                    ? "Auto-grade \(selCount) selected frames (\(AppShortcuts.autoGrade))"
                    : "Auto-grade selected frame (\(AppShortcuts.autoGrade))")

                ZStack(alignment: .topTrailing) {
                    Menu {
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
                            Text("Auto-Orient Selected (\(AppShortcuts.autoOrient))")
                        }
                        .disabled(selCount == 0 || roll.isBusy)

                        if roll.film.isGrey {
                            Divider()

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
                        }

                        if isFrontierColorRoll {
                            Divider()

                            Button {
                                roll.setAutoGradeSettings(frontierProDITone: !autoGrade.frontierProDITone)
                                onFocusCanvas()
                            } label: {
                                HStack {
                                    Text("Pro-DI Tone Shaping")
                                    if autoGrade.frontierProDITone {
                                        Image(systemName: "checkmark")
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
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(palette.ink)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .accessibilityLabel("More Auto Grade tools")
                    .frame(width: 24, height: 22)
                    .background(palette.surface2)
                    .overlay(
                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                            .stroke(palette.border, lineWidth: 1.5)
                    )
                    .contentShape(Rectangle())

                    if activeNonDefaultMode != nil {
                        Circle()
                            .fill(palette.accent)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().stroke(palette.border, lineWidth: 1))
                            .offset(x: 2.5, y: -2.5)
                            .allowsHitTesting(false)
                    }
                }
                .fixedSize()
                .help("More Auto Grade tools (Lab Director, Auto-Orient, Anchor)")
            }

            // Compact active-mode chip when a non-default B&W Paper Grade or Frontier Pro-DI toggle is active
            if let mode = activeNonDefaultMode {
                HStack(spacing: 4) {
                    Text(mode.chipLabel)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(palette.accentInk)
                        .lineLimit(1)
                    Button {
                        resetNonDefaultMode(mode)
                        onFocusCanvas()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 7.5, weight: .black))
                            .foregroundColor(palette.accentInk)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mode.resetAccessibilityLabel)
                    .help(mode.resetAccessibilityLabel)
                }
                .padding(.leading, 6)
                .padding(.trailing, 2)
                .background(palette.accent.opacity(0.95))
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

    private func resetNonDefaultMode(_ mode: NonDefaultMode) {
        switch mode {
        case .bwGrade:
            autoGrade.bwGrade = .classic25
        case .frontierProDIToneOff:
            roll.setAutoGradeSettings(frontierProDITone: true)
        }
    }
}
