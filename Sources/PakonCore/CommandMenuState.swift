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
    public let showRingAroundSheet: Bool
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
        showRingAroundSheet: Bool = false,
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
        self.showRingAroundSheet = showRingAroundSheet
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

    public var canOpenRingAround: Bool {
        !isEditingText && !showRingAroundSheet && space == .adjust && hasBoxes && !isBusy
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

/// Narrow `@MainActor` store backing `PakonCommands` so the macOS menu bar only rebuilds when
/// menu-relevant booleans/enums actually change — never on preview decode or slider drag ticks.
@MainActor
public final class CommandMenuStore: ObservableObject {
    @Published public var space: AppSpace = .home
    @Published public var activeTheme: AppTheme = .kodak
    @Published public var isBusy: Bool = false
    @Published public var isExporting: Bool = false
    @Published public var canUndoFrames: Bool = false
    @Published public var canRedoFrames: Bool = false
    @Published public var canUndoAdjust: Bool = false
    @Published public var canRedoAdjust: Bool = false
    @Published public var canAutoGradeRoll: Bool = false
    @Published public var hasBoxes: Bool = false
    @Published public var hasSelectedFrames: Bool = false
    @Published public var hasFrameEdits: Bool = false
    @Published public var hasSelectedEditsToReset: Bool = false
    @Published public var hasCopiedGrade: Bool = false
    @Published public var isEditingText: Bool = false
    @Published public var showRingAroundSheet: Bool = false
    @Published public var hasOpenedRoll: Bool = false
    @Published public var labDirectorBarVisible: Bool = false
    @Published public var canAccessAdjust: Bool = false
    @Published public var canAccessExport: Bool = false

    public init() {}

    public func state() -> CommandMenuState {
        state(isEditingText: isEditingText)
    }

    public func state(isEditingText: Bool) -> CommandMenuState {
        CommandMenuState(
            space: space,
            isEditingText: isEditingText,
            isBusy: isBusy,
            canUndoFrames: canUndoFrames,
            canRedoFrames: canRedoFrames,
            canUndoAdjust: canUndoAdjust,
            canRedoAdjust: canRedoAdjust,
            canAutoGradeRoll: canAutoGradeRoll,
            hasBoxes: hasBoxes,
            hasSelectedFrames: hasSelectedFrames,
            hasFrameEdits: hasFrameEdits,
            hasSelectedEditsToReset: hasSelectedEditsToReset,
            hasCopiedGrade: hasCopiedGrade,
            showRingAroundSheet: showRingAroundSheet,
            hasOpenedRoll: hasOpenedRoll
        )
    }
}
