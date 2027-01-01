import Foundation
import PakonImage

/// Declarative descriptor tying an `AdjustField` to its `Adjust` storage keyPath, default, and engine-aware range.
public struct AdjustAxisDescriptor: Sendable {
    private enum RangeSpec: Sendable {
        case fixed(ClosedRange<Int32>)
        case perEngine(@Sendable (ColorEngineKind) -> ClosedRange<Int32>)
    }

    public let keyPath: WritableKeyPath<Adjust, Int32> & Sendable
    public let defaultValue: Int32
    private let rangeSpec: RangeSpec

    public init(
        keyPath: WritableKeyPath<Adjust, Int32> & Sendable,
        range: ClosedRange<Int32>,
        defaultValue: Int32 = 0
    ) {
        self.keyPath = keyPath
        self.defaultValue = defaultValue
        self.rangeSpec = .fixed(range)
    }

    public init(
        keyPath: WritableKeyPath<Adjust, Int32> & Sendable,
        defaultValue: Int32 = 0,
        rangeForEngine: @escaping @Sendable (ColorEngineKind) -> ClosedRange<Int32>
    ) {
        self.keyPath = keyPath
        self.defaultValue = defaultValue
        self.rangeSpec = .perEngine(rangeForEngine)
    }

    public func range(for engine: ColorEngineKind) -> ClosedRange<Int32> {
        switch rangeSpec {
        case .fixed(let r):
            return r
        case .perEngine(let resolve):
            return resolve(engine)
        }
    }
}

/// Single source of truth for `AdjustField` clamping, defaults, read/write, and diffs.
public enum AdjustFieldOps {
    private static let standardRange: ClosedRange<Int32> = -500...500

    /// Exhaustive descriptor lookup backed by `WritableKeyPath<Adjust, Int32>` and `ColorEngineKind.profile`.
    public static func descriptor(for field: AdjustField) -> AdjustAxisDescriptor {
        switch field {
        case .cyan:
            return AdjustAxisDescriptor(keyPath: \.red, range: standardRange)
        case .magenta:
            return AdjustAxisDescriptor(keyPath: \.green, range: standardRange)
        case .yellow:
            return AdjustAxisDescriptor(keyPath: \.blue, range: standardRange)
        case .highlightCyan:
            return AdjustAxisDescriptor(keyPath: \.highlightRed, range: standardRange)
        case .highlightMagenta:
            return AdjustAxisDescriptor(keyPath: \.highlightGreen, range: standardRange)
        case .highlightYellow:
            return AdjustAxisDescriptor(keyPath: \.highlightBlue, range: standardRange)
        case .shadowCyan:
            return AdjustAxisDescriptor(keyPath: \.shadowRed, range: standardRange)
        case .shadowMagenta:
            return AdjustAxisDescriptor(keyPath: \.shadowGreen, range: standardRange)
        case .shadowYellow:
            return AdjustAxisDescriptor(keyPath: \.shadowBlue, range: standardRange)
        case .density:
            return AdjustAxisDescriptor(keyPath: \.brightness, range: standardRange)
        case .lights:
            return AdjustAxisDescriptor(keyPath: \.lights, range: standardRange)
        case .darks:
            return AdjustAxisDescriptor(keyPath: \.darks, range: standardRange)
        case .whites:
            return AdjustAxisDescriptor(keyPath: \.whites, range: standardRange)
        case .blacks:
            return AdjustAxisDescriptor(keyPath: \.blacks, range: standardRange)
        case .contrast:
            return AdjustAxisDescriptor(keyPath: \.contrast, range: standardRange)
        case .clahe:
            return AdjustAxisDescriptor(keyPath: \.clahe, range: 0...100, defaultValue: FrameEdit.defaultClahe)
        case .saturation:
            return AdjustAxisDescriptor(keyPath: \.saturation, rangeForEngine: { $0.profile.saturationRange })
        case .sharpness:
            return AdjustAxisDescriptor(keyPath: \.sharpness, range: 0...200, defaultValue: FrameEdit.defaultSharpness)
        case .frontierHighlights:
            return AdjustAxisDescriptor(keyPath: \.frontierHighlights, range: Adjust.frontierHyperToneRange)
        case .frontierShadows:
            return AdjustAxisDescriptor(keyPath: \.frontierShadows, range: Adjust.frontierHyperToneRange)
        case .frontierShadowSlope:
            return AdjustAxisDescriptor(keyPath: \.frontierShadowSlope, range: Adjust.frontierSlopeRange)
        case .frontierMidtoneSlope:
            return AdjustAxisDescriptor(keyPath: \.frontierMidtoneSlope, range: Adjust.frontierSlopeRange)
        case .frontierHighlightSlope:
            return AdjustAxisDescriptor(keyPath: \.frontierHighlightSlope, range: Adjust.frontierSlopeRange)
        }
    }

    public static func range(for field: AdjustField, engine: ColorEngineKind = .psi3) -> ClosedRange<Int32> {
        descriptor(for: field).range(for: engine)
    }

    public static func defaultValue(for field: AdjustField) -> Int {
        Int(descriptor(for: field).defaultValue)
    }

    public static func clamp(_ value: Int32, for field: AdjustField, engine: ColorEngineKind = .psi3) -> Int32 {
        let r = range(for: field, engine: engine)
        return min(max(value, r.lowerBound), r.upperBound)
    }

    public static func value(for field: AdjustField, in edit: FrameEdit) -> Int {
        Int(edit.adjust[keyPath: descriptor(for: field).keyPath])
    }

    public static func setValue(_ val: Int32, for field: AdjustField, in edit: inout FrameEdit, engine: ColorEngineKind = .psi3) {
        let desc = descriptor(for: field)
        let r = desc.range(for: engine)
        edit.adjust[keyPath: desc.keyPath] = min(max(val, r.lowerBound), r.upperBound)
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
