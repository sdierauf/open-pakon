import Foundation
import PakonImage

/// Pure, unit-testable menu-bar command enablement rules.
/// Keeps text-field focus suppression and space/busy guards out of SwiftUI `Commands`.
public struct CommandMenuState: Equatable, Sendable {
    public let space: AppSpace
    public let isEditingText: Bool
    public let isBusy: Bool
    public let canUndoFrames: Bool
    public let canRedoFrames: Bool
    public let canUndoAdjust: Bool
    public let canRedoAdjust: Bool
    public let canAutoGradeRoll: Bool
    public let hasBoxes: Bool
    public let hasSelectedFrames: Bool
    public let hasFrameEdits: Bool
    public let hasSelectedEditsToReset: Bool
    public let hasCopiedGrade: Bool
    public let hasOpenedRoll: Bool

    public init(
        space: AppSpace,
        isEditingText: Bool,
        isBusy: Bool,
        canUndoFrames: Bool,
        canRedoFrames: Bool,
        canUndoAdjust: Bool,
        canRedoAdjust: Bool,
        canAutoGradeRoll: Bool,
        hasBoxes: Bool,
        hasSelectedFrames: Bool,
        hasFrameEdits: Bool,
        hasSelectedEditsToReset: Bool = false,
        hasCopiedGrade: Bool,
        hasOpenedRoll: Bool = false
    ) {
        self.space = space
        self.isEditingText = isEditingText
        self.isBusy = isBusy
        self.canUndoFrames = canUndoFrames
        self.canRedoFrames = canRedoFrames
        self.canUndoAdjust = canUndoAdjust
        self.canRedoAdjust = canRedoAdjust
        self.canAutoGradeRoll = canAutoGradeRoll
        self.hasBoxes = hasBoxes
        self.hasSelectedFrames = hasSelectedFrames
        self.hasFrameEdits = hasFrameEdits
        self.hasSelectedEditsToReset = hasSelectedEditsToReset
        self.hasCopiedGrade = hasCopiedGrade
        self.hasOpenedRoll = hasOpenedRoll
    }

    public var canUndo: Bool {
        if isEditingText { return true }
        switch space {
        case .frames: return !isBusy && canUndoFrames
        case .adjust: return !isBusy && canUndoAdjust
        default: return false
        }
    }

    public var canRedo: Bool {
        if isEditingText { return true }
        switch space {
        case .frames: return !isBusy && canRedoFrames
        case .adjust: return !isBusy && canRedoAdjust
        default: return false
        }
    }

    public var canAutoGrade: Bool {
        !isEditingText && space == .adjust && canAutoGradeRoll && hasSelectedFrames
    }

    public var canToggleLabDirector: Bool {
        space == .adjust
    }

    public var canAutoOrient: Bool {
        !isEditingText && space == .adjust && hasSelectedFrames && !isBusy
    }

    public var canResetSelection: Bool {
        !isEditingText && space == .adjust && hasSelectedFrames && hasSelectedEditsToReset && !isBusy
    }

    public var canCopyGrade: Bool {
        !isEditingText && space == .adjust && hasSelectedFrames && hasFrameEdits
    }

    public var canToggleSkip: Bool {
        !isEditingText && space == .adjust && hasSelectedFrames && hasFrameEdits && !isBusy
    }

    public var canPasteGrade: Bool {
        !isEditingText && space == .adjust && hasCopiedGrade && hasSelectedFrames
    }

    public var canRefreshWorkFolder: Bool {
        space == .home
    }
}
