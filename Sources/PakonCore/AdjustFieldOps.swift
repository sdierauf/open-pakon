import Foundation
import PakonImage

/// Single source of truth for `AdjustField` clamping, defaults, read/write, and diffs.
public enum AdjustFieldOps {
    public static func range(for field: AdjustField, engine: ColorEngineKind = .psi3) -> ClosedRange<Int32> {
        switch field {
        case .cyan, .magenta, .yellow,
             .highlightCyan, .highlightMagenta, .highlightYellow,
             .shadowCyan, .shadowMagenta, .shadowYellow,
             .density, .lights, .darks, .whites, .blacks, .contrast:
            return -500...500
        case .saturation:
            return engine == .frontier ? Adjust.frontierSaturationRange : Adjust.saturationRange
        case .clahe:
            return 0...100
        case .sharpness:
            return 0...200
        case .frontierHighlights, .frontierShadows:
            return Adjust.frontierHyperToneRange
        case .frontierShadowSlope, .frontierMidtoneSlope, .frontierHighlightSlope:
            return Adjust.frontierSlopeRange
        }
    }

    public static func defaultValue(for field: AdjustField) -> Int {
        switch field {
        case .sharpness: return Int(FrameEdit.defaultSharpness)
        case .clahe: return Int(FrameEdit.defaultClahe)
        default: return 0
        }
    }

    public static func clamp(_ value: Int32, for field: AdjustField, engine: ColorEngineKind = .psi3) -> Int32 {
        let r = range(for: field, engine: engine)
        return min(max(value, r.lowerBound), r.upperBound)
    }

    public static func value(for field: AdjustField, in edit: FrameEdit) -> Int {
        switch field {
        case .cyan: return Int(edit.adjust.red)
        case .magenta: return Int(edit.adjust.green)
        case .yellow: return Int(edit.adjust.blue)
        case .highlightCyan: return Int(edit.adjust.highlightRed)
        case .highlightMagenta: return Int(edit.adjust.highlightGreen)
        case .highlightYellow: return Int(edit.adjust.highlightBlue)
        case .shadowCyan: return Int(edit.adjust.shadowRed)
        case .shadowMagenta: return Int(edit.adjust.shadowGreen)
        case .shadowYellow: return Int(edit.adjust.shadowBlue)
        case .density: return Int(edit.adjust.brightness)
        case .lights: return Int(edit.adjust.lights)
        case .darks: return Int(edit.adjust.darks)
        case .whites: return Int(edit.adjust.whites)
        case .blacks: return Int(edit.adjust.blacks)
        case .contrast: return Int(edit.adjust.contrast)
        case .clahe: return Int(edit.adjust.clahe)
        case .saturation: return Int(edit.adjust.saturation)
        case .sharpness: return Int(edit.adjust.sharpness)
        case .frontierHighlights: return Int(edit.adjust.frontierHighlights)
        case .frontierShadows: return Int(edit.adjust.frontierShadows)
        case .frontierShadowSlope: return Int(edit.adjust.frontierShadowSlope)
        case .frontierMidtoneSlope: return Int(edit.adjust.frontierMidtoneSlope)
        case .frontierHighlightSlope: return Int(edit.adjust.frontierHighlightSlope)
        }
    }

    public static func setValue(_ val: Int32, for field: AdjustField, in edit: inout FrameEdit, engine: ColorEngineKind = .psi3) {
        let clamped = clamp(val, for: field, engine: engine)
        switch field {
        case .cyan: edit.adjust.red = clamped
        case .magenta: edit.adjust.green = clamped
        case .yellow: edit.adjust.blue = clamped
        case .highlightCyan: edit.adjust.highlightRed = clamped
        case .highlightMagenta: edit.adjust.highlightGreen = clamped
        case .highlightYellow: edit.adjust.highlightBlue = clamped
        case .shadowCyan: edit.adjust.shadowRed = clamped
        case .shadowMagenta: edit.adjust.shadowGreen = clamped
        case .shadowYellow: edit.adjust.shadowBlue = clamped
        case .density: edit.adjust.brightness = clamped
        case .lights: edit.adjust.lights = clamped
        case .darks: edit.adjust.darks = clamped
        case .whites: edit.adjust.whites = clamped
        case .blacks: edit.adjust.blacks = clamped
        case .contrast: edit.adjust.contrast = clamped
        case .clahe: edit.adjust.clahe = clamped
        case .saturation: edit.adjust.saturation = clamped
        case .sharpness: edit.adjust.sharpness = clamped
        case .frontierHighlights: edit.adjust.frontierHighlights = clamped
        case .frontierShadows: edit.adjust.frontierShadows = clamped
        case .frontierShadowSlope: edit.adjust.frontierShadowSlope = clamped
        case .frontierMidtoneSlope: edit.adjust.frontierMidtoneSlope = clamped
        case .frontierHighlightSlope: edit.adjust.frontierHighlightSlope = clamped
        }
    }

    public static func nudge(_ field: AdjustField, by delta: Int, in edit: inout FrameEdit, engine: ColorEngineKind = .psi3) {
        let cur = Int32(value(for: field, in: edit))
        setValue(cur + Int32(delta), for: field, in: &edit, engine: engine)
    }

    public static func reset(_ field: AdjustField, in edit: inout FrameEdit, engine: ColorEngineKind = .psi3) {
        setValue(Int32(defaultValue(for: field)), for: field, in: &edit, engine: engine)
    }

    public static func changedFields(from lhs: FrameEdit, to rhs: FrameEdit) -> [AdjustField] {
        AdjustField.allCases.filter { value(for: $0, in: lhs) != value(for: $0, in: rhs) }
    }
}
