import SwiftUI
import AppKit

/// Declarative confirmation prompts presented before destructive or export-interrupting actions.
public enum ConfirmationPrompt: Equatable, Sendable {
    case cancelActiveExport(targetName: String)
    case resetEditedFrames(count: Int)
    case destructiveReframe(title: String, detail: String)
    case clearCalibrationCache(sizeDescription: String)
    case resetLearnedTaste(samples: Int, stocks: Int)

    public var title: String {
        switch self {
        case .cancelActiveExport:
            return "Cancel Active Export?"
        case .resetEditedFrames(let count):
            return "Reset \(count) Edited Frames?"
        case .destructiveReframe(let title, _):
            return title
        case .clearCalibrationCache:
            return "Clear Calibration Cache?"
        case .resetLearnedTaste:
            return "Reset Learned Lab Taste?"
        }
    }

    public var message: String {
        switch self {
        case .cancelActiveExport(let targetName):
            return "An export is currently running. Opening \(targetName) will cancel it."
        case .resetEditedFrames:
            return "Resets color, tone, orientation, and skip flags to defaults. You can undo with ⌘Z."
        case .destructiveReframe(_, let detail):
            return detail
        case .clearCalibrationCache(let sizeDescription):
            return "Deletes \(sizeDescription) of cached lamp/channel calibration files. Your scanner EEPROM backups will be preserved; the next scan will recalibrate."
        case .resetLearnedTaste(let samples, let stocks):
            return "Permanently deletes \(samples) learned sample\(samples == 1 ? "" : "s") across \(stocks) film stock\(stocks == 1 ? "" : "s"). This cannot be undone."
        }
    }

    public var confirmTitle: String {
        switch self {
        case .cancelActiveExport:
            return "Cancel Export & Open"
        case .resetEditedFrames:
            return "Reset Frames"
        case .destructiveReframe:
            return "Continue"
        case .clearCalibrationCache:
            return "Clear Cache"
        case .resetLearnedTaste:
            return "Reset Taste"
        }
    }

    public var cancelTitle: String {
        switch self {
        case .cancelActiveExport:
            return "Keep Exporting"
        case .resetEditedFrames, .destructiveReframe, .clearCalibrationCache, .resetLearnedTaste:
            return "Cancel"
        }
    }
}

/// Injectable confirmation prompt service (live AppKit `NSAlert` implementation in production, mockable in tests).
@MainActor
public protocol ConfirmationDialogService: Sendable {
    func confirm(_ prompt: ConfirmationPrompt) -> Bool
}

public extension ConfirmationDialogService {
    func confirmCancelExportIfNeeded(isExporting: Bool, targetName: String) -> Bool {
        guard isExporting else { return true }
        return confirm(.cancelActiveExport(targetName: targetName))
    }

    func confirmResetEditedFramesIfNeeded(editedCount: Int) -> Bool {
        guard editedCount > 1 else { return true }
        return confirm(.resetEditedFrames(count: editedCount))
    }
}

/// Default live `ConfirmationDialogService` backed by modal AppKit `NSAlert`.
@MainActor
public struct AppKitConfirmationDialogService: ConfirmationDialogService {
    nonisolated public static let shared = AppKitConfirmationDialogService()

    nonisolated public init() {}

    public func confirm(_ prompt: ConfirmationPrompt) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.message
        alert.addButton(withTitle: prompt.confirmTitle)
        alert.addButton(withTitle: prompt.cancelTitle)
        return alert.runModal() == .alertFirstButtonReturn
    }
}

public struct ConfirmationDialogServiceKey: EnvironmentKey {
    public static let defaultValue: any ConfirmationDialogService = AppKitConfirmationDialogService.shared
}

public extension EnvironmentValues {
    var confirmationDialogs: any ConfirmationDialogService {
        get { self[ConfirmationDialogServiceKey.self] }
        set { self[ConfirmationDialogServiceKey.self] = newValue }
    }
}
