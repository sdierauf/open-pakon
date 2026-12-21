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
                            .foregroundColor(autoDisabled ? BrutalTheme.muted : BrutalTheme.accentInk)
                            .lineLimit(1)
                        if !autoGrade.isAutoGrading {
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
                            .foregroundColor(BrutalTheme.ink)
                            .frame(width: 24, height: 22)
                            .background(BrutalTheme.surface2)
                            .overlay(
                                RoundedRectangle(cornerRadius: BrutalTheme.radius)
                                    .stroke(BrutalTheme.border, lineWidth: 1.5)
                            )
                        if hasNonDefaultMode {
                            Circle()
                                .fill(BrutalTheme.accent)
                                .frame(width: 6, height: 6)
                                .overlay(Circle().stroke(BrutalTheme.border, lineWidth: 1))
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
                        .foregroundColor(BrutalTheme.accentInk)
                        .lineLimit(1)
                    Button {
                        autoGrade.scope = .all
                        autoGrade.moodMode = .natural
                        autoGrade.bwGrade = .classic25
                        onFocusCanvas()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 7.5, weight: .black))
                            .foregroundColor(BrutalTheme.accentInk.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .help("Reset Scope and Mood back to defaults")
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(BrutalTheme.accent.opacity(0.9))
                .overlay(
                    RoundedRectangle(cornerRadius: 2.5)
                        .stroke(BrutalTheme.border, lineWidth: 1)
                )
            }

            // Quiet single-line status caption only when relevant
            if let status = autoGrade.statusText, !status.isEmpty {
                Text(status)
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundColor(BrutalTheme.muted)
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

                if hasEVShift && !diagnosis.summary.contains("EV") {
                    pillTag(
                        AutoGradeUIHelpers.formatEVShift(diagnosis.estimatedEVShift),
                        bg: BrutalTheme.surface2,
                        fg: BrutalTheme.muted
                    )
                }

                if let cctText, diagnosis.summary.range(of: #"\d+K"#, options: .regularExpression) == nil {
                    pillTag(cctText, bg: BrutalTheme.surface2, fg: BrutalTheme.muted)
                }

                if diagnosis.skinProtected && !diagnosis.summary.localizedCaseInsensitiveContains("skin") {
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
                    pillTag(String(format: "ΔE %.1f", deltaE * 100.0), bg: BrutalTheme.surface2, fg: BrutalTheme.ink)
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
