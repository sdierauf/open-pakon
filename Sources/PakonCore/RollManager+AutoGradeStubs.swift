import Foundation
import CoreGraphics
@preconcurrency import PakonImage

// Wave 0 compilation stubs for WS-6 UI workstream.
// WS-5 replaces and deletes this file with Sources/PakonCore/RollManager+AutoGrade.swift.
@MainActor
extension RollManager {
    public func autoGradeSelectedFrames(
        flavor: AutoGrade.Flavor? = nil,
        scope: AutoGrade.AutoGradeScope? = nil,
        moodMode: AutoGrade.MoodMode? = nil,
        bwGrade: BWGrade? = nil,
        onComplete: (() -> Void)? = nil
    ) {
        _ = scope
        _ = moodMode
        _ = bwGrade
        autoGradeSelectedFrames(flavor: flavor, onComplete: onComplete)
    }

    public func toggleAnchorFrame(_ index: Int) {
        if autoGradeAnchorFrames.contains(index) {
            autoGradeAnchorFrames.remove(index)
        } else {
            autoGradeAnchorFrames.insert(index)
        }
    }

    public func propagateAnchorToSession(_ index: Int) {
        _ = index
    }

    public func openRingAroundSheet(for index: Int? = nil) {
        _ = index
        showRingAroundSheet = true
        isGeneratingRingAround = false
    }

    public func dismissRingAroundSheet() {
        showRingAroundSheet = false
    }

    public func applyRingAroundCandidate(_ candidate: AutoGrade.RingAroundCandidate, applyToSelection: Bool = false) {
        _ = applyToSelection
        applyEditToSelection { edit in
            edit.adjust = candidate.adjust
        }
        showRingAroundSheet = false
    }

    public func submitLabDirectorPrompt(_ prompt: String? = nil) {
        let trimmed = (prompt ?? labDirectorPrompt).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        lastLabDirectorNote = AutoGrade.LabDirectorNote(
            prompt: trimmed,
            summary: "Lab Director stub ready (awaiting WS-3/WS-5 integration)",
            rationale: [],
            usedAppleIntelligence: false
        )
    }

    public func toggleLabDirectorBar() {
        labDirectorBarVisible.toggle()
    }

    public func tapToBalanceRegion(at normalizedPoint: CGPoint, frameIndex: Int) {
        _ = normalizedPoint
        _ = frameIndex
    }

    public func autoOrientSelectedFrames() {}

    public func refreshLearnedTasteSummary() {
        learnedTasteSummary = .empty
    }

    public func resetLearnedTasteProfile() {
        learnedTasteSummary = .empty
    }

    public func recordTasteFeedbackForSelectedFrames() {}

    public func setAutoGradeSettings(
        moodMode: AutoGrade.MoodMode? = nil,
        bwGrade: BWGrade? = nil,
        useVision: Bool? = nil,
        useLabDirector: Bool? = nil,
        enableLabLookDNA: Bool? = nil,
        personalTasteEnabled: Bool? = nil
    ) {
        if let moodMode { autoGradeMoodMode = moodMode }
        if let bwGrade { autoGradeBWGrade = bwGrade }
        if let useVision { autoGradeUseVision = useVision }
        if let useLabDirector { autoGradeUseLabDirector = useLabDirector }
        if let enableLabLookDNA { autoGradeEnableLabLookDNA = enableLabLookDNA }
        if let personalTasteEnabled { autoGradePersonalTasteEnabled = personalTasteEnabled }
    }
}
