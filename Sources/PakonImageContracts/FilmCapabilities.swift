import Foundation
import PakonProto

public extension FilmKind {
    /// Short badge displayed in roll pills, contact sheet headers, and lists.
    var shortBadge: String {
        switch self {
        case .c41: return "C-41"
        case .bw, .bwc41: return "B&W"
        case .slide: return "Slide"
        }
    }

    /// Descriptive label for inspectors, settings, and accessibility.
    var detailedLabel: String {
        switch self {
        case .c41: return "Color Negative (C-41)"
        case .bw: return "Black & White (Silver)"
        case .bwc41: return "Black & White (C-41 Chromogenic)"
        case .slide: return "Slide (E-6 Positive)"
        }
    }

    /// Whether infrared Digital ICE scratch removal is physically compatible with this emulsion.
    /// Traditional silver-halide B&W absorbs IR light and must never run ICE.
    var supportsICE: Bool {
        self != .bw
    }

    /// Default ICE toggle state when loading or switching to this film kind.
    func defaultICE(userPreference: Bool) -> Bool {
        switch self {
        case .bw: return false
        case .bwc41: return true
        case .c41, .slide: return userPreference
        }
    }

    /// Effective ICE state taking into account user toggle, IR channel presence, and emulsion support.
    func effectiveICE(requested: Bool, hasIR: Bool) -> Bool {
        requested && hasIR && supportsICE
    }

    /// Whether color white-balance tools (WB Dropper, Region WB) apply to this film.
    var supportsColorWBTools: Bool {
        !isGrey
    }

    /// Whether B&W toning controls (Warm/Cold/Sepia) apply to this film.
    var supportsBWToneControls: Bool {
        isGrey
    }

    /// Human-readable title for the scratch removal control.
    var scratchRemovalTitle: String {
        switch self {
        case .bw: return "Scratch Removal (Unavailable for Silver B&W)"
        case .c41, .bwc41, .slide: return "Scratch Removal (ICE)"
        }
    }

    /// Reason why ICE cannot be used for this film / scan combination, or `nil` if available.
    func iceUnavailableReason(hasIR: Bool) -> String? {
        if !supportsICE {
            return "Silver B&W film absorbs infrared light — Digital ICE scratch removal is disabled."
        }
        if !hasIR {
            return "This roll was scanned without an infrared channel."
        }
        return nil
    }
}
