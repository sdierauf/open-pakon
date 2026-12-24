import Foundation

/// Single source of truth for OpenPakon keyboard shortcuts across menus, tooltips,
/// inspector hints, footer chips, the in-app cheat sheet, and contract tests.
public enum AppShortcuts {
    public struct Entry: Identifiable, Equatable, Sendable {
        public let id: String
        public let keys: String
        public let label: String
        public let detail: String?

        public init(id: String, keys: String, label: String, detail: String? = nil) {
            self.id = id
            self.keys = keys
            self.label = label
            self.detail = detail
        }
    }

    public struct Section: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let entries: [Entry]

        public init(id: String, title: String, entries: [Entry]) {
            self.id = id
            self.title = title
            self.entries = entries
        }
    }

    public struct GradingPadColumn: Identifiable, Equatable, Sendable {
        public let id: String
        public let upperKey: String
        public let lowerKey: String
        public let title: String
        public let upperLabel: String
        public let lowerLabel: String

        public init(
            id: String,
            upperKey: String,
            lowerKey: String,
            title: String,
            upperLabel: String,
            lowerLabel: String
        ) {
            self.id = id
            self.upperKey = upperKey
            self.lowerKey = lowerKey
            self.title = title
            self.upperLabel = upperLabel
            self.lowerLabel = lowerLabel
        }
    }

    // MARK: - Canonical Shortcut Display Labels

    public static let settings = "⌘,"
    public static let openRoll = "⌘O"
    public static let openPlanar = "⇧⌘O"
    public static let closeRoll = "⇧⌘W"
    public static let debugLog = "⌥⌘L"
    public static let refreshWorkFolder = "⌘R"
    public static let shortcutsSheet = "⌘/"
    public static let shortcutsSheetQuick = "?"

    public static let undo = "⌘Z"
    public static let redo = "⇧⌘Z"
    public static let selectAll = "⌘A"

    public static let autoGrade = "⇧⌘A"
    public static let ringAround = "⇧⌘R"
    public static let labDirector = "⌘L"
    public static let autoOrient = "⌥⌘O"
    public static let copyGrade = "⇧⌘C"
    public static let pasteGrade = "⇧⌘V"
    public static let pasteColorOnly = "⌥⇧⌘V"
    public static let resetSelection = "⇧⌘⌫"

    public static let toggleOriginal = "\\"
    public static let toggleLabBefore = "⇧\\"
    public static let toggleOneUp = "Space"
    public static let cycleColorZone = "Tab"
    public static let clipOverlay = "J"
    public static let loupe = "Z"
    public static let wbDropper = "I"
    public static let regionWB = "B"
    public static let skipFrame = "X"
    public static let rotateCCW = "["
    public static let rotateCW = "]"
    public static let flipH = "M"
    public static let flipV = "V"

    public static let exportRun = "⌘↩"

    // MARK: - Left-Hand Lab Grading Pad

    public static let gradingPadColumns: [GradingPadColumn] = [
        GradingPadColumn(id: "cyan-red", upperKey: "Q", lowerKey: "A", title: "C–R", upperLabel: "Red +", lowerLabel: "Cyan −"),
        GradingPadColumn(id: "magenta-green", upperKey: "W", lowerKey: "S", title: "M–G", upperLabel: "Green +", lowerLabel: "Mag −"),
        GradingPadColumn(id: "yellow-blue", upperKey: "E", lowerKey: "D", title: "Y–B", upperLabel: "Blue +", lowerLabel: "Yel −"),
        GradingPadColumn(id: "density", upperKey: "R", lowerKey: "F", title: "Density", upperLabel: "Lighter +", lowerLabel: "Darker −"),
        GradingPadColumn(id: "contrast", upperKey: "T", lowerKey: "G", title: "Contrast", upperLabel: "More +", lowerLabel: "Less −"),
        GradingPadColumn(id: "saturation", upperKey: "Y", lowerKey: "H", title: "Sat", upperLabel: "More +", lowerLabel: "Less −")
    ]

    // MARK: - Cheat Sheet Sections

    public static let sections: [Section] = [
        Section(
            id: "global",
            title: "Global & Navigation",
            entries: [
                Entry(id: "spaces", keys: "⌘1 – ⌘6", label: "Switch Space", detail: "Home, Scan, Frames, Adjust, Export, Settings"),
                Entry(id: "open", keys: openRoll, label: "Open Roll or Folder…"),
                Entry(id: "open-planar", keys: openPlanar, label: "Open Planar Folder…"),
                Entry(id: "close-roll", keys: closeRoll, label: "Close Active Roll"),
                Entry(id: "refresh", keys: refreshWorkFolder, label: "Refresh Work Folder", detail: "Home"),
                Entry(id: "undo-redo", keys: "\(undo) / \(redo)", label: "Undo / Redo", detail: "Frames & Adjust"),
                Entry(id: "settings", keys: settings, label: "Settings…"),
                Entry(id: "shortcuts", keys: "\(shortcutsSheet) or \(shortcutsSheetQuick)", label: "Keyboard Shortcuts"),
                Entry(id: "debug-log", keys: debugLog, label: "Reveal Debug Log in Finder")
            ]
        ),
        Section(
            id: "adjust-views",
            title: "Adjust — Views & Selection",
            entries: [
                Entry(id: "quick-one-up", keys: toggleOneUp, label: "Toggle 1-Up ↔ Roll", detail: "Quick Look style"),
                Entry(id: "view-modes", keys: "1 / 0", label: "Switch to 1-Up / Roll"),
                Entry(id: "enter-one-up", keys: "↩", label: "Open Frame in 1-Up"),
                Entry(id: "escape", keys: "Esc", label: "Cancel Tool → Close Lab → Roll"),
                Entry(id: "nav-arrows", keys: "← → ↑ ↓", label: "Navigate Frames"),
                Entry(id: "range-arrows", keys: "⇧ + Arrows", label: "Extend Range Selection", detail: "Roll view"),
                Entry(id: "select-all", keys: selectAll, label: "Select All Frames"),
                Entry(id: "orig", keys: toggleOriginal, label: "Toggle Original", detail: "Unadjusted scan"),
                Entry(id: "lab-before", keys: toggleLabBefore, label: "Toggle Before / After Lab Director")
            ]
        ),
        Section(
            id: "adjust-tools",
            title: "Adjust — Tools & Orientation",
            entries: [
                Entry(id: "zone", keys: "\(cycleColorZone) / ⇧\(cycleColorZone)", label: "Cycle Color Balance Zone", detail: "Global → Highlights → Shadows"),
                Entry(id: "clip", keys: clipOverlay, label: "Toggle Clipping Overlay", detail: "1-Up"),
                Entry(id: "loupe", keys: loupe, label: "Toggle 100% Loupe", detail: "1-Up"),
                Entry(id: "wb", keys: wbDropper, label: "WB Eyedropper", detail: "1-Up"),
                Entry(id: "region-wb", keys: regionWB, label: "Region WB", detail: "1-Up"),
                Entry(id: "rotate", keys: "\(rotateCCW) / \(rotateCW)", label: "Rotate −90° / +90°"),
                Entry(id: "flip", keys: "\(flipH) / \(flipV)", label: "Flip Horizontal / Vertical"),
                Entry(id: "skip", keys: skipFrame, label: "Skip Frame on Export")
            ]
        ),
        Section(
            id: "roll-commands",
            title: "Roll & Grade Commands",
            entries: [
                Entry(id: "auto-grade", keys: autoGrade, label: "Auto Grade Selected"),
                Entry(id: "ring-around", keys: ringAround, label: "Ring-Around Proofs…"),
                Entry(id: "lab-director", keys: labDirector, label: "Show / Hide Lab Director"),
                Entry(id: "auto-orient", keys: autoOrient, label: "Auto-Orient Selected"),
                Entry(id: "copy-grade", keys: copyGrade, label: "Copy Grade"),
                Entry(id: "paste-grade", keys: pasteGrade, label: "Paste Grade"),
                Entry(id: "paste-color", keys: pasteColorOnly, label: "Paste Color Only"),
                Entry(id: "reset-frame", keys: resetSelection, label: "Reset Selected Frame(s)")
            ]
        ),
        Section(
            id: "frames",
            title: "Frames — Crop Strip",
            entries: [
                Entry(id: "frames-nav", keys: "← / →", label: "Select Previous / Next Frame"),
                Entry(id: "frames-nudge", keys: "⇧← / ⇧→ or , / .", label: "Nudge Frame ±10 px", detail: "Add ⌥ for ±1 px"),
                Entry(id: "frames-ripple", keys: "⌥-Drag", label: "Ripple Shift Subsequent Frames"),
                Entry(id: "frames-zoom", keys: "+ / − / 0", label: "Zoom Strip In / Out / 100%", detail: "Works with or without ⌘"),
                Entry(id: "frames-add", keys: "N", label: "Add New Frame Box"),
                Entry(id: "frames-leader", keys: "L", label: "Toggle Show Leader"),
                Entry(id: "frames-delete", keys: "⌫", label: "Delete Selected Frame"),
                Entry(id: "frames-next", keys: "↩", label: "Save Crops & Open Adjust")
            ]
        ),
        Section(
            id: "export-ring",
            title: "Export & Ring-Around",
            entries: [
                Entry(id: "export-start", keys: exportRun, label: "Start Export", detail: "Export space"),
                Entry(id: "ring-pick", keys: "1 – 9", label: "Apply Ring-Around Proof", detail: "Ring-Around sheet"),
                Entry(id: "ring-nav", keys: "← → ↑ ↓", label: "Move Focus in Ring-Around"),
                Entry(id: "ring-apply", keys: "↩ / ⇧↩", label: "Apply Focused / Apply to Selection", detail: "Ring-Around sheet"),
                Entry(id: "ring-close", keys: "Esc", label: "Close Sheet")
            ]
        )
    ]
}
