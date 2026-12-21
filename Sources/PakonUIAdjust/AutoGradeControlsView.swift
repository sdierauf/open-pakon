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

    public static func formatConfidence(_ value: Double) -> String {
        guard value.isFinite else { return "0%" }
        let clamped = min(max(value, 0.0), 1.0)
        return "\(Int((clamped * 100.0).rounded()))%"
    }

    public static func formatEVShift(_ ev: Double) -> String {
        guard ev.isFinite, abs(ev) >= 0.05 else { return "0.0 EV" }
        return String(format: "%+.1f EV", ev)
    }

    public static func formatCCT(_ kelvin: Double?) -> String? {
        guard let kelvin, kelvin.isFinite, kelvin > 0 else { return nil }
        return "\(Int(kelvin.rounded()))K"
    }

    public static func formatSessionBadge(_ sessionID: Int?) -> String? {
        guard let sessionID, sessionID >= 0 else { return nil }
        return "S\(sessionID + 1)"
    }

    public static func formatTasteDelta(_ value: Double) -> String {
        guard value.isFinite, abs(value) >= 0.05 else { return "0" }
        let roundedInt = value.rounded()
        if abs(value - roundedInt) < 0.05 {
            return String(format: "%+.0f", roundedInt)
        }
        return String(format: "%+.1f", value)
    }

    public static func normalizedTapPoint(_ location: CGPoint, in size: CGSize) -> CGPoint {
        let w = max(size.width, 1.0)
        let h = max(size.height, 1.0)
        let nx = min(max(location.x / w, 0.0), 1.0)
        let ny = min(max(location.y / h, 0.0), 1.0)
        return CGPoint(x: nx, y: ny)
    }
}

public struct AutoGradeControlsView: View {
    @ObservedObject private var roll: RollManager
    private let activeFrameIndex: Int?
    @Binding private var isTapToBalanceArmed: Bool
    private let onFocusCanvas: () -> Void
    private let onSaveFlavor: ((AutoGrade.Flavor) -> Void)?
    private let onToggleTapToBalance: (() -> Void)?

    public init(
        roll: RollManager,
        activeFrameIndex: Int?,
        isTapToBalanceArmed: Binding<Bool>,
        onFocusCanvas: @escaping () -> Void = {},
        onSaveFlavor: ((AutoGrade.Flavor) -> Void)? = nil,
        onToggleTapToBalance: (() -> Void)? = nil
    ) {
        self._roll = ObservedObject(wrappedValue: roll)
        self.activeFrameIndex = activeFrameIndex
        self._isTapToBalanceArmed = isTapToBalanceArmed
        self.onFocusCanvas = onFocusCanvas
        self.onSaveFlavor = onSaveFlavor
        self.onToggleTapToBalance = onToggleTapToBalance
    }

    private var selCount: Int { roll.selectedFrameIndices.count }
    private var autoDisabled: Bool { !roll.canAutoGrade }
    private var hasActiveFrame: Bool { activeFrameIndex != nil && !roll.boxes.isEmpty }
    private var isActiveAnchored: Bool {
        guard let idx = activeFrameIndex else { return false }
        return roll.autoGradeAnchorFrames.contains(idx)
    }

    private var activeSessionID: Int? {
        guard let idx = activeFrameIndex else { return nil }
        return roll.autoGradeDiagnoses[idx]?.sessionID
    }

    private var canPropagate: Bool {
        guard let idx = activeFrameIndex, hasActiveFrame, !roll.isBusy else { return false }
        return roll.autoGradeAnchorFrames.contains(idx) || activeSessionID != nil
    }

    private var autoButtonLabel: String {
        if roll.isAutoGrading { return "Auto…" }
        return selCount > 1 ? "Auto (\(selCount))" : "Auto"
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Row 1: Flavor menu + primary Auto Grade button
            HStack(spacing: 5) {
                Menu {
                    ForEach(AutoGrade.Flavor.allCases) { flavor in
                        Button {
                            roll.autoGradeFlavor = flavor
                            onSaveFlavor?(flavor)
                            onFocusCanvas()
                        } label: {
                            HStack {
                                Text(flavor.menuDisplayName)
                                if roll.autoGradeFlavor == flavor {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(roll.autoGradeFlavor.menuDisplayName)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(BrutalTheme.ink)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(BrutalTheme.muted)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BrutalTheme.surface2)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(BrutalTheme.border, lineWidth: 1.5)
                    )
                    .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .help(roll.autoGradeFlavor.subtitle)

                Button {
                    roll.autoGradeSelectedFrames(
                        flavor: roll.autoGradeFlavor,
                        scope: roll.autoGradeScope,
                        moodMode: roll.autoGradeMoodMode,
                        bwGrade: roll.autoGradeBWGrade
                    )
                    onFocusCanvas()
                } label: {
                    HStack(spacing: 4) {
                        Text(autoButtonLabel)
                            .font(.system(size: 10, weight: .black, design: .monospaced))
                            .foregroundColor(autoDisabled ? BrutalTheme.muted : BrutalTheme.accentInk)
                            .lineLimit(1)
                        if !roll.isAutoGrading {
                            Text(AutoGradeUIHelpers.autoGradeShortcutLabel)
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundColor(autoDisabled ? BrutalTheme.muted.opacity(0.7) : BrutalTheme.accentInk.opacity(0.78))
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .fixedSize()
                    .background(autoDisabled ? BrutalTheme.surface2 : BrutalTheme.accent)
                    .overlay(
                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                            .stroke(autoDisabled ? BrutalTheme.tab : BrutalTheme.border, lineWidth: BrutalTheme.borderWidth)
                    )
                    .background(
                        RoundedRectangle(cornerRadius: BrutalTheme.radius)
                            .fill(autoDisabled ? Color.clear : BrutalTheme.shadow)
                            .offset(x: autoDisabled ? 0 : 1.5, y: autoDisabled ? 0 : 1.5)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(autoDisabled)
                .transaction { $0.animation = nil }
                .help(selCount > 1
                    ? "Auto-grade \(selCount) selected frames with \(roll.autoGradeFlavor.menuDisplayName) (\(AutoGradeUIHelpers.autoGradeShortcutLabel))"
                    : "Auto-grade selected frame with \(roll.autoGradeFlavor.menuDisplayName) (\(AutoGradeUIHelpers.autoGradeShortcutLabel))")
            }

            // Row 2: Scope selector (All / Color / Tone / X-Over)
            HStack(spacing: 4) {
                Text("SCOPE")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)
                    .frame(width: 38, alignment: .leading)

                HStack(spacing: 2) {
                    ForEach(AutoGrade.AutoGradeScope.uiCases) { scope in
                        microChoicePill(
                            label: scope.displayName,
                            isSelected: roll.autoGradeScope == scope,
                            tooltip: scope.subtitle
                        ) {
                            roll.autoGradeScope = scope
                            onFocusCanvas()
                        }
                    }
                }
            }

            // Row 3: Mood mode (color) OR B&W Grade (grey)
            if roll.film.isGrey {
                HStack(spacing: 4) {
                    Text("GRADE")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                        .frame(width: 38, alignment: .leading)

                    HStack(spacing: 2) {
                        ForEach(BWGrade.allCases) { grade in
                            microChoicePill(
                                label: grade.shortName,
                                isSelected: roll.autoGradeBWGrade == grade,
                                tooltip: grade.displayName
                            ) {
                                roll.autoGradeBWGrade = grade
                                onFocusCanvas()
                            }
                        }
                    }
                }
            } else {
                HStack(spacing: 4) {
                    Text("MOOD")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                        .frame(width: 38, alignment: .leading)

                    HStack(spacing: 2) {
                        ForEach(AutoGrade.MoodMode.uiCases) { mood in
                            microChoicePill(
                                label: mood == .preserveMood ? "Preserve" : mood.displayName,
                                isSelected: roll.autoGradeMoodMode == mood,
                                tooltip: mood.displayName
                            ) {
                                roll.autoGradeMoodMode = mood
                                onFocusCanvas()
                            }
                        }
                    }
                }
            }

            // Row 4a: Ring-Around, Lab Director, Auto-Orient
            HStack(spacing: 4) {
                microActionButton(
                    title: "Ring",
                    shortcut: AutoGradeUIHelpers.ringAroundShortcutLabel,
                    active: roll.showRingAroundSheet,
                    disabled: !hasActiveFrame || roll.isBusy,
                    tooltip: "Open Ring-Around contact-proof comparison sheet (\(AutoGradeUIHelpers.ringAroundShortcutLabel))"
                ) {
                    roll.openRingAroundSheet(for: activeFrameIndex)
                    onFocusCanvas()
                }

                microActionButton(
                    title: "Director",
                    shortcut: AutoGradeUIHelpers.labDirectorShortcutLabel,
                    active: roll.labDirectorBarVisible,
                    disabled: false,
                    tooltip: "Toggle Lab Director command bar (\(AutoGradeUIHelpers.labDirectorShortcutLabel))"
                ) {
                    roll.toggleLabDirectorBar()
                    onFocusCanvas()
                }

                microActionButton(
                    title: "Orient",
                    shortcut: nil,
                    active: false,
                    disabled: selCount == 0 || roll.isBusy,
                    tooltip: "Auto-orient selected frames using Vision horizon & face orientation hints"
                ) {
                    roll.autoOrientSelectedFrames()
                    onFocusCanvas()
                }
            }

            // Row 4b: Anchor, Propagate, Tap-to-Balance
            HStack(spacing: 4) {
                microActionButton(
                    title: isActiveAnchored ? "Anchored" : "Anchor",
                    shortcut: nil,
                    active: isActiveAnchored,
                    disabled: !hasActiveFrame || roll.isBusy,
                    tooltip: "Mark or unmark the active frame as a session grading anchor"
                ) {
                    guard let idx = activeFrameIndex else { return }
                    roll.toggleAnchorFrame(idx)
                    onFocusCanvas()
                }

                microActionButton(
                    title: "Propagate",
                    shortcut: nil,
                    active: false,
                    disabled: !canPropagate,
                    tooltip: "Propagate this anchor frame's grade across its lighting session"
                ) {
                    guard let idx = activeFrameIndex else { return }
                    roll.propagateAnchorToSession(idx)
                    onFocusCanvas()
                }

                microActionButton(
                    title: isTapToBalanceArmed ? "Tap…" : "Tap Bal",
                    shortcut: nil,
                    active: isTapToBalanceArmed,
                    disabled: !hasActiveFrame || roll.isBusy,
                    tooltip: "Arm Tap-to-Balance in 1-Up view: click a subject or neutral region to segment and balance"
                ) {
                    if let onToggleTapToBalance {
                        onToggleTapToBalance()
                    } else {
                        isTapToBalanceArmed.toggle()
                    }
                    onFocusCanvas()
                }
            }

            if let status = roll.autoGradeStatusText, !status.isEmpty {
                Text(status)
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)
                    .lineLimit(2)
            }
            if let tapStatus = roll.tapBalanceOverlayText, !tapStatus.isEmpty {
                Text(tapStatus)
                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .lineLimit(2)
            }
        }
    }

    private func microChoicePill(
        label: String,
        isSelected: Bool,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 8.5, weight: isSelected ? .bold : .semibold, design: .monospaced))
                .foregroundColor(isSelected ? BrutalTheme.accentInk : BrutalTheme.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 3)
                .padding(.vertical, 3)
                .background(isSelected ? BrutalTheme.accent : BrutalTheme.surface2)
                .overlay(
                    RoundedRectangle(cornerRadius: 2.5)
                        .stroke(isSelected ? BrutalTheme.border : BrutalTheme.tab, lineWidth: isSelected ? 1.5 : 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .transaction { $0.animation = nil }
        .help(tooltip)
    }

    private func microActionButton(
        title: String,
        shortcut: String?,
        active: Bool,
        disabled: Bool,
        tooltip: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(disabled ? BrutalTheme.muted : (active ? BrutalTheme.accentInk : BrutalTheme.ink))
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                if let shortcut {
                    Text(shortcut)
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundColor(disabled ? BrutalTheme.muted.opacity(0.65) : (active ? BrutalTheme.accentInk.opacity(0.78) : BrutalTheme.muted))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 4)
            .padding(.vertical, 3.5)
            .background(disabled ? BrutalTheme.surface2 : (active ? BrutalTheme.accent : BrutalTheme.surface))
            .overlay(
                RoundedRectangle(cornerRadius: 2.5)
                    .stroke(disabled ? BrutalTheme.tab : BrutalTheme.border, lineWidth: active && !disabled ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .transaction { $0.animation = nil }
        .help(tooltip)
    }
}

@MainActor
private final class DiagnosisPillState: ObservableObject {
    @Published var showPopover: Bool = false
}

public struct AutoGradeDiagnosisPillView: View {
    public let diagnosis: AutoGrade.AutoGradeDiagnosis
    public let isAnchored: Bool
    @StateObject private var state = DiagnosisPillState()

    public init(diagnosis: AutoGrade.AutoGradeDiagnosis, isAnchored: Bool = false) {
        self.diagnosis = diagnosis
        self.isAnchored = isAnchored
    }

    private var sessionBadge: String? {
        AutoGradeUIHelpers.formatSessionBadge(diagnosis.sessionID)
    }

    private var cctText: String? {
        AutoGradeUIHelpers.formatCCT(diagnosis.estimatedCCTKelvin)
    }

    private var hasEVShift: Bool {
        diagnosis.estimatedEVShift.isFinite && abs(diagnosis.estimatedEVShift) >= 0.05
    }

    private var hasAgingBadge: Bool {
        diagnosis.filmAgingScore.isFinite && diagnosis.filmAgingScore >= 0.25
    }

    public var body: some View {
        Button {
            state.showPopover.toggle()
        } label: {
            HStack(spacing: 5) {
                if let sessionBadge {
                    pillTag(sessionBadge, bg: BrutalTheme.accent, fg: BrutalTheme.accentInk)
                }

                if isAnchored {
                    pillTag("ANCHOR", bg: BrutalTheme.ok, fg: BrutalTheme.surface)
                }

                Text(diagnosis.summary.isEmpty ? "Auto Grade V2" : diagnosis.summary)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundColor(BrutalTheme.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if diagnosis.confidence > 0 {
                    pillTag(
                        AutoGradeUIHelpers.formatConfidence(diagnosis.confidence),
                        bg: BrutalTheme.surface2,
                        fg: BrutalTheme.ink
                    )
                }

                if hasEVShift {
                    pillTag(
                        AutoGradeUIHelpers.formatEVShift(diagnosis.estimatedEVShift),
                        bg: BrutalTheme.surface2,
                        fg: BrutalTheme.muted
                    )
                }

                if let cctText {
                    pillTag(cctText, bg: BrutalTheme.surface2, fg: BrutalTheme.muted)
                }

                if diagnosis.skinProtected {
                    pillTag("SKIN", bg: BrutalTheme.ok.opacity(0.22), fg: BrutalTheme.ink)
                }

                if hasAgingBadge {
                    pillTag("AGED", bg: BrutalTheme.warn.opacity(0.25), fg: BrutalTheme.ink)
                }

                if diagnosis.crossoverCorrected {
                    pillTag("X-OVR", bg: BrutalTheme.surface2, fg: BrutalTheme.ink)
                }

                Image(systemName: "info.circle")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(BrutalTheme.muted)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(BrutalTheme.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(BrutalTheme.border, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $state.showPopover, arrowEdge: .bottom) {
            popoverContent
        }
        .help("Click to inspect full Auto Grade V2 diagnosis details")
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("AUTO GRADE DIAGNOSIS")
                    .font(.system(size: 10, weight: .black, design: .monospaced))
                    .tracking(0.8)
                    .foregroundColor(BrutalTheme.muted)
                Spacer()
                if let sessionBadge {
                    pillTag(sessionBadge, bg: BrutalTheme.accent, fg: BrutalTheme.accentInk)
                }
                if diagnosis.confidence > 0 {
                    pillTag(
                        "CONF \(AutoGradeUIHelpers.formatConfidence(diagnosis.confidence))",
                        bg: BrutalTheme.surface2,
                        fg: BrutalTheme.ink
                    )
                }
            }

            Text(diagnosis.summary.isEmpty ? "No summary recorded." : diagnosis.summary)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                pillTag(AutoGradeUIHelpers.formatEVShift(diagnosis.estimatedEVShift), bg: BrutalTheme.surface2, fg: BrutalTheme.ink)
                if let cctText {
                    pillTag(cctText, bg: BrutalTheme.surface2, fg: BrutalTheme.ink)
                }
                if diagnosis.skinProtected {
                    pillTag("SKIN PROTECTED", bg: BrutalTheme.ok.opacity(0.22), fg: BrutalTheme.ink)
                }
                if diagnosis.filmAgingScore > 0.01 {
                    pillTag(String(format: "AGE %.2f", diagnosis.filmAgingScore), bg: BrutalTheme.warn.opacity(0.25), fg: BrutalTheme.ink)
                }
                if let deltaE = diagnosis.closedLoopResidualDeltaE, deltaE.isFinite {
                    pillTag(String(format: "ΔE %.2f", deltaE), bg: BrutalTheme.surface2, fg: BrutalTheme.ink)
                }
            }

            Divider().background(BrutalTheme.border.opacity(0.4))

            if let note = nonEmpty(diagnosis.exposureNote) {
                noteRow("EXPOSURE", note)
            }
            if let note = nonEmpty(diagnosis.illuminantNote) {
                noteRow("ILLUMINANT", note)
            }
            if let note = nonEmpty(diagnosis.crossoverNote) {
                noteRow("CROSSOVER", note)
            }
            if let note = nonEmpty(diagnosis.skinNote) {
                noteRow("SKIN", note)
            }
            if let note = nonEmpty(diagnosis.stockNote) {
                noteRow("STOCK", note)
            }

            if !diagnosis.tags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(diagnosis.tags, id: \.self) { tag in
                            pillTag(tag.uppercased(), bg: BrutalTheme.surface2, fg: BrutalTheme.muted)
                        }
                    }
                }
            }

            if !diagnosis.detailLines.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("DETAILS")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(BrutalTheme.muted)
                    ForEach(Array(diagnosis.detailLines.enumerated()), id: \.offset) { _, line in
                        Text("• \(line)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(BrutalTheme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .frame(width: 340, alignment: .leading)
        .background(BrutalTheme.surface)
        .overlay(Rectangle().stroke(BrutalTheme.border, lineWidth: BrutalTheme.borderWidth))
        .preferredColorScheme(BrutalTheme.isDark ? .dark : .light)
    }

    private func nonEmpty(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func noteRow(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 1.5) {
            Text(label)
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .tracking(0.6)
                .foregroundColor(BrutalTheme.muted)
            Text(text)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundColor(BrutalTheme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pillTag(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text)
            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
            .foregroundColor(fg)
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(bg)
            .overlay(
                RoundedRectangle(cornerRadius: 2)
                    .stroke(BrutalTheme.border.opacity(0.65), lineWidth: 1)
            )
    }
}
