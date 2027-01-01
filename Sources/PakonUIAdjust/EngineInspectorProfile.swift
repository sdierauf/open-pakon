import SwiftUI
import PakonCore
import PakonImage
import PakonProto
import PakonUITheme

/// Declarative UI specification for a single adjustment slider in the inspector.
public struct AdjustFieldSpec: Identifiable, @unchecked Sendable {
    public let id: String
    public let field: AdjustField
    public let keyPath: WritableKeyPath<Adjust, Int32>
    public let title: String
    public let shortcut: String?
    public let range: ClosedRange<Double>
    public let step: Double
    public let scaleToInternal: Double
    public let nudgeInternalDelta: Int
    public let isBipolar: Bool
    public let paletteColors: @Sendable (ThemePalette) -> (positive: Color, negative: Color?)

    public init(
        field: AdjustField,
        keyPath: WritableKeyPath<Adjust, Int32>,
        title: String,
        shortcut: String? = nil,
        range: ClosedRange<Double>,
        step: Double,
        scaleToInternal: Double,
        nudgeInternalDelta: Int,
        isBipolar: Bool,
        paletteColors: @escaping @Sendable (ThemePalette) -> (positive: Color, negative: Color?)
    ) {
        self.id = field.rawValue
        self.field = field
        self.keyPath = keyPath
        self.title = title
        self.shortcut = shortcut
        self.range = range
        self.step = step
        self.scaleToInternal = scaleToInternal
        self.nudgeInternalDelta = nudgeInternalDelta
        self.isBipolar = isBipolar
        self.paletteColors = paletteColors
    }
}

/// Control item rendered inside an inspector adjustment section.
public enum InspectorControlItem: Identifiable, Sendable {
    case slider(AdjustFieldSpec)
    case frontierHyperSharpness

    public var id: String {
        switch self {
        case .slider(let spec): return spec.id
        case .frontierHyperSharpness: return "frontierHyperSharpness"
        }
    }
}

/// Declarative section of controls in the Adjust inspector.
public struct InspectorSectionSpec: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let items: [InspectorControlItem]

    public init(id: String? = nil, title: String, items: [InspectorControlItem]) {
        self.id = id ?? title
        self.title = title
        self.items = items
    }

    public var sliderSpecs: [AdjustFieldSpec] {
        items.compactMap {
            if case .slider(let spec) = $0 { return spec }
            return nil
        }
    }
}

/// Engine-specific declarative schema driving the Adjust inspector.
public protocol EngineInspectorProfile: Sendable {
    var engine: ColorEngineKind { get }
    var showsFrontierRollSettings: Bool { get }
    var showsPrintLutControl: Bool { get }

    func colorBalanceSpecs(for zone: ColorBalanceZone) -> [AdjustFieldSpec]
    func adjustmentSections(for film: FilmKind) -> [InspectorSectionSpec]
}

public extension EngineInspectorProfile {
    var showsFrontierRollSettings: Bool { false }
    var showsPrintLutControl: Bool { true }

    func colorBalanceSpecs(for zone: ColorBalanceZone) -> [AdjustFieldSpec] {
        let fields = zone.fields
        return [
            AdjustFieldSpec(
                field: fields.cyan,
                keyPath: AdjustFieldOps.descriptor(for: fields.cyan).keyPath,
                title: "CYAN – RED",
                shortcut: "a/q",
                range: -50...50,
                step: 0.5,
                scaleToInternal: 10,
                nudgeInternalDelta: 10,
                isBipolar: true,
                paletteColors: { _ in
                    (Color(red: 0.86, green: 0.22, blue: 0.18), Color(red: 0.00, green: 0.66, blue: 0.78))
                }
            ),
            AdjustFieldSpec(
                field: fields.magenta,
                keyPath: AdjustFieldOps.descriptor(for: fields.magenta).keyPath,
                title: "MAGENTA – GREEN",
                shortcut: "s/w",
                range: -50...50,
                step: 0.5,
                scaleToInternal: 10,
                nudgeInternalDelta: 10,
                isBipolar: true,
                paletteColors: { _ in
                    (Color(red: 0.16, green: 0.68, blue: 0.32), Color(red: 0.80, green: 0.18, blue: 0.64))
                }
            ),
            AdjustFieldSpec(
                field: fields.yellow,
                keyPath: AdjustFieldOps.descriptor(for: fields.yellow).keyPath,
                title: "YELLOW – BLUE",
                shortcut: "d/e",
                range: -50...50,
                step: 0.5,
                scaleToInternal: 10,
                nudgeInternalDelta: 10,
                isBipolar: true,
                paletteColors: { _ in
                    (Color(red: 0.20, green: 0.44, blue: 0.88), Color(red: 0.88, green: 0.68, blue: 0.06))
                }
            ),
        ]
    }
}

private enum SharedInspectorSpecs {
    static let density = AdjustFieldSpec(
        field: .density,
        keyPath: \.brightness,
        title: "DENSITY",
        shortcut: "f/r",
        range: -50...50,
        step: 0.5,
        scaleToInternal: 10,
        nudgeInternalDelta: 10,
        isBipolar: true,
        paletteColors: { palette in
            let positive = palette.isDark
                ? Color(red: 0.90, green: 0.88, blue: 0.80)
                : Color(red: 0.84, green: 0.66, blue: 0.18)
            let negative = palette.isDark
                ? Color(red: 0.36, green: 0.40, blue: 0.48)
                : Color(red: 0.18, green: 0.20, blue: 0.24)
            return (positive, negative)
        }
    )

    static let contrast = AdjustFieldSpec(
        field: .contrast,
        keyPath: \.contrast,
        title: "CONTRAST",
        shortcut: "g/t",
        range: -50...50,
        step: 0.5,
        scaleToInternal: 10,
        nudgeInternalDelta: 10,
        isBipolar: true,
        paletteColors: { ($0.ink, $0.muted) }
    )

    static let saturation = AdjustFieldSpec(
        field: .saturation,
        keyPath: \.saturation,
        title: "SATURATION",
        shortcut: "h/y",
        range: -10...10,
        step: 1,
        scaleToInternal: 1,
        nudgeInternalDelta: 1,
        isBipolar: true,
        paletteColors: { (Color(red: 0.90, green: 0.45, blue: 0.14), $0.muted) }
    )
}

public struct PSIInspectorProfile: EngineInspectorProfile, Sendable {
    public let engine: ColorEngineKind

    public init(engine: ColorEngineKind) {
        self.engine = engine
    }

    public func adjustmentSections(for film: FilmKind) -> [InspectorSectionSpec] {
        let lights = AdjustFieldSpec(
            field: .lights,
            keyPath: \.lights,
            title: "LIGHTS",
            range: -50...50,
            step: 0.5,
            scaleToInternal: 10,
            nudgeInternalDelta: 10,
            isBipolar: true,
            paletteColors: { palette in
                let positive = palette.isDark
                    ? Color(red: 0.94, green: 0.92, blue: 0.84)
                    : Color(red: 0.86, green: 0.70, blue: 0.22)
                return (positive, palette.muted)
            }
        )
        let darks = AdjustFieldSpec(
            field: .darks,
            keyPath: \.darks,
            title: "DARKS",
            range: -50...50,
            step: 0.5,
            scaleToInternal: 10,
            nudgeInternalDelta: 10,
            isBipolar: true,
            paletteColors: { palette in
                let positive = palette.isDark
                    ? Color(red: 0.78, green: 0.80, blue: 0.86)
                    : Color(red: 0.32, green: 0.34, blue: 0.40)
                let negative = palette.isDark
                    ? Color(red: 0.28, green: 0.30, blue: 0.36)
                    : Color(red: 0.12, green: 0.14, blue: 0.18)
                return (positive, negative)
            }
        )
        let whites = AdjustFieldSpec(
            field: .whites,
            keyPath: \.whites,
            title: "WHITES",
            range: -50...50,
            step: 0.5,
            scaleToInternal: 10,
            nudgeInternalDelta: 10,
            isBipolar: true,
            paletteColors: { palette in
                let positive = palette.isDark
                    ? Color(red: 0.96, green: 0.96, blue: 0.92)
                    : Color(red: 0.78, green: 0.64, blue: 0.24)
                return (positive, palette.muted)
            }
        )
        let blacks = AdjustFieldSpec(
            field: .blacks,
            keyPath: \.blacks,
            title: "BLACKS",
            range: -50...50,
            step: 0.5,
            scaleToInternal: 10,
            nudgeInternalDelta: 10,
            isBipolar: true,
            paletteColors: { palette in
                let positive = palette.isDark
                    ? Color(red: 0.68, green: 0.70, blue: 0.76)
                    : Color(red: 0.26, green: 0.28, blue: 0.34)
                let negative = palette.isDark
                    ? Color(red: 0.20, green: 0.22, blue: 0.28)
                    : Color(red: 0.08, green: 0.10, blue: 0.14)
                return (positive, negative)
            }
        )
        let clahe = AdjustFieldSpec(
            field: .clahe,
            keyPath: \.clahe,
            title: "LOCAL CONTRAST",
            range: 0...100,
            step: 1,
            scaleToInternal: 1,
            nudgeInternalDelta: 5,
            isBipolar: false,
            paletteColors: { ($0.ink, nil) }
        )
        let sharpness = AdjustFieldSpec(
            field: .sharpness,
            keyPath: \.sharpness,
            title: "SHARPNESS",
            range: 0...100,
            step: 0.5,
            scaleToInternal: 2,
            nudgeInternalDelta: 10,
            isBipolar: false,
            paletteColors: { ($0.ink, nil) }
        )

        return [
            InspectorSectionSpec(
                title: "TONE & DETAIL",
                items: [
                    .slider(SharedInspectorSpecs.density),
                    .slider(lights),
                    .slider(darks),
                    .slider(whites),
                    .slider(blacks),
                    .slider(SharedInspectorSpecs.contrast),
                    .slider(clahe),
                    .slider(SharedInspectorSpecs.saturation),
                    .slider(sharpness),
                ]
            )
        ]
    }
}

public struct FrontierInspectorProfile: EngineInspectorProfile, Sendable {
    public var engine: ColorEngineKind { .frontier }
    public var showsFrontierRollSettings: Bool { true }
    public var showsPrintLutControl: Bool { false }

    public init() {}

    public func adjustmentSections(for film: FilmKind) -> [InspectorSectionSpec] {
        let hyperHighlights = AdjustFieldSpec(
            field: .frontierHighlights,
            keyPath: \.frontierHighlights,
            title: "HIGHLIGHTS",
            range: -25...25,
            step: 0.5,
            scaleToInternal: 2,
            nudgeInternalDelta: 2,
            isBipolar: true,
            paletteColors: { ($0.ink, $0.muted) }
        )
        let hyperShadows = AdjustFieldSpec(
            field: .frontierShadows,
            keyPath: \.frontierShadows,
            title: "SHADOWS",
            range: -25...25,
            step: 0.5,
            scaleToInternal: 2,
            nudgeInternalDelta: 2,
            isBipolar: true,
            paletteColors: { ($0.ink, $0.muted) }
        )
        let highlightSlope = AdjustFieldSpec(
            field: .frontierHighlightSlope,
            keyPath: \.frontierHighlightSlope,
            title: "HIGHLIGHT SLOPE",
            range: -10...10,
            step: 0.5,
            scaleToInternal: 10,
            nudgeInternalDelta: 5,
            isBipolar: true,
            paletteColors: { ($0.ink, $0.muted) }
        )
        let midtoneSlope = AdjustFieldSpec(
            field: .frontierMidtoneSlope,
            keyPath: \.frontierMidtoneSlope,
            title: "MIDTONE SLOPE",
            range: -10...10,
            step: 0.5,
            scaleToInternal: 10,
            nudgeInternalDelta: 5,
            isBipolar: true,
            paletteColors: { ($0.ink, $0.muted) }
        )
        let shadowSlope = AdjustFieldSpec(
            field: .frontierShadowSlope,
            keyPath: \.frontierShadowSlope,
            title: "SHADOW SLOPE",
            range: -10...10,
            step: 0.5,
            scaleToInternal: 10,
            nudgeInternalDelta: 5,
            isBipolar: true,
            paletteColors: { ($0.ink, $0.muted) }
        )

        return [
            InspectorSectionSpec(
                title: "FRONTIER HYPER-TONE",
                items: [
                    .slider(hyperHighlights),
                    .slider(hyperShadows),
                ]
            ),
            InspectorSectionSpec(
                title: "PRO-DI GRADATION",
                items: [
                    .slider(highlightSlope),
                    .slider(midtoneSlope),
                    .slider(shadowSlope),
                ]
            ),
            InspectorSectionSpec(
                title: "TONE & DETAIL",
                items: [
                    .slider(SharedInspectorSpecs.density),
                    .slider(SharedInspectorSpecs.contrast),
                    .slider(SharedInspectorSpecs.saturation),
                    .frontierHyperSharpness,
                ]
            ),
        ]
    }
}

public extension ColorEngineKind {
    var inspectorProfile: any EngineInspectorProfile {
        switch self {
        case .psi3, .psi3premium, .psi24:
            return PSIInspectorProfile(engine: self)
        case .frontier:
            return FrontierInspectorProfile()
        }
    }
}
