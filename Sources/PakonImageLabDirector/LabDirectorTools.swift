import Foundation
import FoundationModels
import PakonImageCore
import PakonImageContracts
import PakonImageAutoGrade

// MARK: - Delta Safety Bounds

public enum DirectorDeltaLimits {
    public static let globalRGB: ClosedRange<Int> = -200...200
    public static let brightness: ClosedRange<Int> = -250...250
    public static let contrast: ClosedRange<Int> = -200...200
    public static let saturation: ClosedRange<Int> = -3...3
    public static let lights: ClosedRange<Int> = -250...250
    public static let darks: ClosedRange<Int> = -250...250
    public static let whites: ClosedRange<Int> = -250...250
    public static let blacks: ClosedRange<Int> = -250...250
    public static let crossoverRGB: ClosedRange<Int> = -120...120

    public static let appliedStandard: ClosedRange<Int32> = -1000...1000
    public static let appliedEndpoint: ClosedRange<Int32> = -500...500
    public static let appliedSaturation: ClosedRange<Int32> = Adjust.saturationRange
}

// MARK: - Shared 16-Control Payload & Declarative Control Descriptor Table

/// Shared 16-control grading delta payload used by `DirectorDirectiveOutput`,
/// `FrameDirectiveOutput`, and the deterministic darkroom rule engine.
public struct GradingDeltas: Equatable, Sendable {
    public var red: Int = 0
    public var green: Int = 0
    public var blue: Int = 0
    public var brightness: Int = 0
    public var contrast: Int = 0
    public var saturation: Int = 0
    public var lights: Int = 0
    public var darks: Int = 0
    public var whites: Int = 0
    public var blacks: Int = 0
    public var highlightRed: Int = 0
    public var highlightGreen: Int = 0
    public var highlightBlue: Int = 0
    public var shadowRed: Int = 0
    public var shadowGreen: Int = 0
    public var shadowBlue: Int = 0

    public init(
        red: Int = 0, green: Int = 0, blue: Int = 0,
        brightness: Int = 0, contrast: Int = 0, saturation: Int = 0,
        lights: Int = 0, darks: Int = 0, whites: Int = 0, blacks: Int = 0,
        highlightRed: Int = 0, highlightGreen: Int = 0, highlightBlue: Int = 0,
        shadowRed: Int = 0, shadowGreen: Int = 0, shadowBlue: Int = 0
    ) {
        self.red = red; self.green = green; self.blue = blue
        self.brightness = brightness; self.contrast = contrast; self.saturation = saturation
        self.lights = lights; self.darks = darks; self.whites = whites; self.blacks = blacks
        self.highlightRed = highlightRed; self.highlightGreen = highlightGreen; self.highlightBlue = highlightBlue
        self.shadowRed = shadowRed; self.shadowGreen = shadowGreen; self.shadowBlue = shadowBlue
    }

    init(from content: GeneratedContent) throws {
        self.init()
        for spec in DirectorControlSpec.all {
            self[keyPath: spec.deltasKeyPath] = try content.value(Int.self, forProperty: spec.schemaKey)
        }
    }

    static func schemaProperties(compact: Bool) -> [GenerationSchema.Property] {
        DirectorControlSpec.all.map { spec in
            .init(
                name: spec.schemaKey,
                description: compact ? spec.frameSchemaDescription : spec.schemaDescription,
                type: Int.self,
                guides: [.range(spec.deltaRange)]
            )
        }
    }

    func contentPairs() -> [(String, any ConvertibleToGeneratedContent)] {
        DirectorControlSpec.all.map { ($0.schemaKey, self[keyPath: $0.deltasKeyPath]) }
    }
}

/// Declarative single-source-of-truth specification for each of the 16 Lab Director grading controls.
/// Drives schema generation, `GeneratedContent` serialization, directive validation, B&W sanitization,
/// clamping, intensity scaling, adjustment application, slider state formatting, and delta badge rendering.
public struct DirectorControlSpec: Sendable {
    public let schemaKey: String
    public let badgeLabel: String
    public let schemaDescription: String
    public let frameSchemaDescription: String
    public let deltaRange: ClosedRange<Int>
    public let appliedRange: ClosedRange<Int32>
    public let isColor: Bool
    public let isStepScaled: Bool
    public let adjustKeyPath: WritableKeyPath<Adjust, Int32> & Sendable
    public let directiveKeyPath: WritableKeyPath<AutoGrade.DirectorRollDirective, Int> & Sendable
    public let deltasKeyPath: WritableKeyPath<GradingDeltas, Int> & Sendable

    private init(
        _ schemaKey: String,
        badge: String,
        rollDesc: String,
        frameDesc: String,
        delta: ClosedRange<Int>,
        applied: ClosedRange<Int32> = DirectorDeltaLimits.appliedStandard,
        isColor: Bool,
        isStepScaled: Bool = true,
        adjust: WritableKeyPath<Adjust, Int32> & Sendable,
        directive: WritableKeyPath<AutoGrade.DirectorRollDirective, Int> & Sendable,
        deltas: WritableKeyPath<GradingDeltas, Int> & Sendable
    ) {
        self.schemaKey = schemaKey
        self.badgeLabel = badge
        self.schemaDescription = rollDesc
        self.frameSchemaDescription = frameDesc
        self.deltaRange = delta
        self.appliedRange = applied
        self.isColor = isColor
        self.isStepScaled = isStepScaled
        self.adjustKeyPath = adjust
        self.directiveKeyPath = directive
        self.deltasKeyPath = deltas
    }

    public static let all: [DirectorControlSpec] = [
        .init("redDelta", badge: "C/R",
              rollDesc: "Global cyan-red balance delta (-200 to 200; POSITIVE adds red/warmer/less cyan; NEGATIVE adds cyan/cooler/less red). 10 units = 1 slider step. Zero if not requested or B&W.",
              frameDesc: "Global cyan-red delta. 0 = keep current. POSITIVE adds red/warmer/less cyan; NEGATIVE adds cyan/cooler/less red. Zero for B&W.",
              delta: DirectorDeltaLimits.globalRGB, isColor: true,
              adjust: \.red, directive: \.redDelta, deltas: \.red),
        .init("greenDelta", badge: "M/G",
              rollDesc: "Global magenta-green balance delta (-200 to 200; POSITIVE adds green and REMOVES magenta/pink/purple cast; NEGATIVE adds magenta and removes green cast). 10 units = 1 slider step. Zero if not requested or B&W.",
              frameDesc: "Global magenta-green delta. 0 = keep current. POSITIVE adds green and removes magenta/pink/purple cast; NEGATIVE adds magenta and removes green cast. Zero for B&W.",
              delta: DirectorDeltaLimits.globalRGB, isColor: true,
              adjust: \.green, directive: \.greenDelta, deltas: \.green),
        .init("blueDelta", badge: "Y/B",
              rollDesc: "Global yellow-blue balance delta (-200 to 200; POSITIVE adds blue/cooler/removes warm yellow cast; NEGATIVE adds yellow/warmer/less blue). 10 units = 1 slider step. Zero if not requested or B&W.",
              frameDesc: "Global yellow-blue delta. 0 = keep current. POSITIVE adds blue/cooler/removes yellow/warm cast; NEGATIVE adds yellow/warmer/less blue. Zero for B&W.",
              delta: DirectorDeltaLimits.globalRGB, isColor: true,
              adjust: \.blue, directive: \.blueDelta, deltas: \.blue),
        .init("brightnessDelta", badge: "DENS",
              rollDesc: "Exposure/brightness delta (-250 to 250; POSITIVE brighter, NEGATIVE darker). 0 if exposure change not requested.",
              frameDesc: "Exposure/density delta. 0 = keep current. POSITIVE brighter; NEGATIVE darker.",
              delta: DirectorDeltaLimits.brightness, isColor: false,
              adjust: \.brightness, directive: \.brightnessDelta, deltas: \.brightness),
        .init("contrastDelta", badge: "CONT",
              rollDesc: "Contrast delta (-200 to 200; POSITIVE punchier, NEGATIVE softer/flatter). 0 if contrast change not requested.",
              frameDesc: "Contrast delta. 0 = keep current. POSITIVE punchier; NEGATIVE softer/flatter.",
              delta: DirectorDeltaLimits.contrast, isColor: false,
              adjust: \.contrast, directive: \.contrastDelta, deltas: \.contrast),
        .init("saturationDelta", badge: "SAT",
              rollDesc: "Saturation delta (-3 to 3; POSITIVE more vivid, NEGATIVE more muted). Zero if not requested or B&W.",
              frameDesc: "Saturation delta. 0 = keep current. POSITIVE more vivid; NEGATIVE more muted. Zero for B&W.",
              delta: DirectorDeltaLimits.saturation, applied: DirectorDeltaLimits.appliedSaturation, isColor: true, isStepScaled: false,
              adjust: \.saturation, directive: \.saturationDelta, deltas: \.saturation),
        .init("lightsDelta", badge: "LIGHTS",
              rollDesc: "Highlights/lights tonal delta (-250 to 250; NEGATIVE protects/recovers highlights, POSITIVE lifts highlights). 0 if not requested.",
              frameDesc: "Highlights/lights tonal delta. 0 = keep current. NEGATIVE protects/recovers highlights; POSITIVE lifts highlights.",
              delta: DirectorDeltaLimits.lights, isColor: false,
              adjust: \.lights, directive: \.lightsDelta, deltas: \.lights),
        .init("darksDelta", badge: "DARKS",
              rollDesc: "Shadows/darks tonal delta (-250 to 250; POSITIVE opens shadows, NEGATIVE deepens shadows). 0 if not requested.",
              frameDesc: "Shadows/darks tonal delta. 0 = keep current. POSITIVE opens shadows; NEGATIVE deepens shadows.",
              delta: DirectorDeltaLimits.darks, isColor: false,
              adjust: \.darks, directive: \.darksDelta, deltas: \.darks),
        .init("whitesDelta", badge: "WHITES",
              rollDesc: "White-point endpoint delta (-250 to 250; POSITIVE crisper whites, NEGATIVE softer roll-off). 0 if not requested.",
              frameDesc: "White-point endpoint delta. 0 = keep current. POSITIVE crisper whites; NEGATIVE softer roll-off.",
              delta: DirectorDeltaLimits.whites, applied: DirectorDeltaLimits.appliedEndpoint, isColor: false,
              adjust: \.whites, directive: \.whitesDelta, deltas: \.whites),
        .init("blacksDelta", badge: "BLACKS",
              rollDesc: "Black-point endpoint delta (-250 to 250; NEGATIVE deeper blacks, POSITIVE lifted/matte blacks). 0 if not requested.",
              frameDesc: "Black-point endpoint delta. 0 = keep current. NEGATIVE deeper blacks; POSITIVE lifted/matte blacks.",
              delta: DirectorDeltaLimits.blacks, applied: DirectorDeltaLimits.appliedEndpoint, isColor: false,
              adjust: \.blacks, directive: \.blacksDelta, deltas: \.blacks),
        .init("highlightRedDelta", badge: "HI C/R",
              rollDesc: "Highlight cyan-red crossover (-120 to 120; POSITIVE warms highlights/adds red; NEGATIVE cools highlights/adds cyan). Zero for B&W.",
              frameDesc: "Highlight cyan-red crossover delta. 0 = keep current. POSITIVE warms highlights/adds red; NEGATIVE cools highlights/adds cyan. Zero for B&W.",
              delta: DirectorDeltaLimits.crossoverRGB, isColor: true,
              adjust: \.highlightRed, directive: \.highlightRedDelta, deltas: \.highlightRed),
        .init("highlightGreenDelta", badge: "HI M/G",
              rollDesc: "Highlight magenta-green crossover (-120 to 120; POSITIVE adds green and REMOVES magenta/pink highlights; NEGATIVE adds magenta). Zero for B&W.",
              frameDesc: "Highlight magenta-green crossover delta. 0 = keep current. POSITIVE adds green and removes magenta/pink highlights; NEGATIVE adds magenta. Zero for B&W.",
              delta: DirectorDeltaLimits.crossoverRGB, isColor: true,
              adjust: \.highlightGreen, directive: \.highlightGreenDelta, deltas: \.highlightGreen),
        .init("highlightBlueDelta", badge: "HI Y/B",
              rollDesc: "Highlight yellow-blue crossover (-120 to 120; POSITIVE cools/adds blue to highlights; NEGATIVE warms/adds yellow). Zero for B&W.",
              frameDesc: "Highlight yellow-blue crossover delta. 0 = keep current. POSITIVE cools/adds blue to highlights; NEGATIVE warms/adds yellow. Zero for B&W.",
              delta: DirectorDeltaLimits.crossoverRGB, isColor: true,
              adjust: \.highlightBlue, directive: \.highlightBlueDelta, deltas: \.highlightBlue),
        .init("shadowRedDelta", badge: "SH C/R",
              rollDesc: "Shadow cyan-red crossover (-120 to 120; POSITIVE warms shadows/adds red; NEGATIVE cools shadows/adds cyan). Zero for B&W.",
              frameDesc: "Shadow cyan-red crossover delta. 0 = keep current. POSITIVE warms shadows/adds red; NEGATIVE cools shadows/adds cyan. Zero for B&W.",
              delta: DirectorDeltaLimits.crossoverRGB, isColor: true,
              adjust: \.shadowRed, directive: \.shadowRedDelta, deltas: \.shadowRed),
        .init("shadowGreenDelta", badge: "SH M/G",
              rollDesc: "Shadow magenta-green crossover (-120 to 120; POSITIVE adds green and REMOVES magenta/pink shadows; NEGATIVE adds magenta). Zero for B&W.",
              frameDesc: "Shadow magenta-green crossover delta. 0 = keep current. POSITIVE adds green and removes magenta/pink shadows; NEGATIVE adds magenta. Zero for B&W.",
              delta: DirectorDeltaLimits.crossoverRGB, isColor: true,
              adjust: \.shadowGreen, directive: \.shadowGreenDelta, deltas: \.shadowGreen),
        .init("shadowBlueDelta", badge: "SH Y/B",
              rollDesc: "Shadow yellow-blue crossover (-120 to 120; POSITIVE cools/adds blue to shadows; NEGATIVE warms/adds yellow). Zero for B&W.",
              frameDesc: "Shadow yellow-blue crossover delta. 0 = keep current. POSITIVE cools/adds blue to shadows; NEGATIVE warms/adds yellow. Zero for B&W.",
              delta: DirectorDeltaLimits.crossoverRGB, isColor: true,
              adjust: \.shadowBlue, directive: \.shadowBlueDelta, deltas: \.shadowBlue),
    ]

    public static let colorControls: [DirectorControlSpec] = all.filter(\.isColor)
    public static let colorRGBControls: [DirectorControlSpec] = all.filter { $0.isColor && $0.isStepScaled }
    public static let toneControls: [DirectorControlSpec] = all.filter { !$0.isColor }

    public static func activeControls(isGrey: Bool) -> [DirectorControlSpec] {
        isGrey ? toneControls : all
    }
}

// MARK: - RGB Triplet Helpers

enum RGBZone: Sendable {
    case global
    case highlight
    case shadow
}

struct RGBTripletSpec: Sendable {
    let zone: RGBZone
    let r: WritableKeyPath<AutoGrade.DirectorRollDirective, Int> & Sendable
    let g: WritableKeyPath<AutoGrade.DirectorRollDirective, Int> & Sendable
    let b: WritableKeyPath<AutoGrade.DirectorRollDirective, Int> & Sendable
    let deltasR: WritableKeyPath<GradingDeltas, Int> & Sendable
    let deltasG: WritableKeyPath<GradingDeltas, Int> & Sendable
    let deltasB: WritableKeyPath<GradingDeltas, Int> & Sendable
    let limit: ClosedRange<Int>

    static let global = RGBTripletSpec(
        zone: .global, r: \.redDelta, g: \.greenDelta, b: \.blueDelta,
        deltasR: \.red, deltasG: \.green, deltasB: \.blue, limit: DirectorDeltaLimits.globalRGB
    )
    static let highlight = RGBTripletSpec(
        zone: .highlight, r: \.highlightRedDelta, g: \.highlightGreenDelta, b: \.highlightBlueDelta,
        deltasR: \.highlightRed, deltasG: \.highlightGreen, deltasB: \.highlightBlue, limit: DirectorDeltaLimits.crossoverRGB
    )
    static let shadow = RGBTripletSpec(
        zone: .shadow, r: \.shadowRedDelta, g: \.shadowGreenDelta, b: \.shadowBlueDelta,
        deltasR: \.shadowRed, deltasG: \.shadowGreen, deltasB: \.shadowBlue, limit: DirectorDeltaLimits.crossoverRGB
    )

    static let all: [RGBTripletSpec] = [global, highlight, shadow]

    static func spec(for zone: RGBZone) -> RGBTripletSpec {
        switch zone {
        case .global: return global
        case .highlight: return highlight
        case .shadow: return shadow
        }
    }

    func centerZeroSum(on directive: inout AutoGrade.DirectorRollDirective) {
        var rv = directive[keyPath: r]
        var gv = directive[keyPath: g]
        var bv = directive[keyPath: b]
        LabDirectorTools.centerZeroSum(&rv, &gv, &bv, limit: limit)
        directive[keyPath: r] = rv
        directive[keyPath: g] = gv
        directive[keyPath: b] = bv
    }

    func centerIfSameSign(on directive: inout AutoGrade.DirectorRollDirective) {
        let rv = directive[keyPath: r]
        let gv = directive[keyPath: g]
        let bv = directive[keyPath: b]
        if (rv > 0 && gv > 0 && bv > 0) || (rv < 0 && gv < 0 && bv < 0) {
            centerZeroSum(on: &directive)
        }
    }

    func negate(on directive: inout AutoGrade.DirectorRollDirective) {
        directive[keyPath: r] = -directive[keyPath: r]
        directive[keyPath: g] = -directive[keyPath: g]
        directive[keyPath: b] = -directive[keyPath: b]
    }
}

// MARK: - Guided Generation Schema Protocol & Outputs

/// Common contract shared by `DirectorDirectiveOutput` (roll-level) and `FrameDirectiveOutput` (per-frame).
public protocol DirectiveSchemaOutput: Generable, Sendable {
    var summaryText: String { get }
    var suggestedMoodMode: String? { get }
    var suggestedBWGrade: String? { get }
    var deltas: GradingDeltas { get set }
    var rationaleItems: [String] { get }
    var confidence: Double { get }
}

/// Mixin forwarding all 16 legacy `*Delta` properties to the shared `GradingDeltas` payload.
public extension DirectiveSchemaOutput {
    var redDelta: Int { get { deltas.red } set { deltas.red = newValue } }
    var greenDelta: Int { get { deltas.green } set { deltas.green = newValue } }
    var blueDelta: Int { get { deltas.blue } set { deltas.blue = newValue } }
    var brightnessDelta: Int { get { deltas.brightness } set { deltas.brightness = newValue } }
    var contrastDelta: Int { get { deltas.contrast } set { deltas.contrast = newValue } }
    var saturationDelta: Int { get { deltas.saturation } set { deltas.saturation = newValue } }
    var lightsDelta: Int { get { deltas.lights } set { deltas.lights = newValue } }
    var darksDelta: Int { get { deltas.darks } set { deltas.darks = newValue } }
    var whitesDelta: Int { get { deltas.whites } set { deltas.whites = newValue } }
    var blacksDelta: Int { get { deltas.blacks } set { deltas.blacks = newValue } }
    var highlightRedDelta: Int { get { deltas.highlightRed } set { deltas.highlightRed = newValue } }
    var highlightGreenDelta: Int { get { deltas.highlightGreen } set { deltas.highlightGreen = newValue } }
    var highlightBlueDelta: Int { get { deltas.highlightBlue } set { deltas.highlightBlue = newValue } }
    var shadowRedDelta: Int { get { deltas.shadowRed } set { deltas.shadowRed = newValue } }
    var shadowGreenDelta: Int { get { deltas.shadowGreen } set { deltas.shadowGreen = newValue } }
    var shadowBlueDelta: Int { get { deltas.shadowBlue } set { deltas.shadowBlue = newValue } }
}

private enum DirectiveSchemaBuilder {
    static let moodModeProperty = GenerationSchema.Property(
        name: "suggestedMoodMode",
        description: "Optional mood mode key: neutral, natural, preserveMood, exactMatch, or nil to keep current.",
        type: String?.self
    )
    static let bwGradeProperty = GenerationSchema.Property(
        name: "suggestedBWGrade",
        description: "Optional B&W paper grade key: soft15, classic25, punch35, highKey, seleniumSplit, or nil to keep current.",
        type: String?.self
    )

    static func makeSchema<T: Generable>(
        type: T.Type,
        description: String,
        leading: [GenerationSchema.Property],
        compact: Bool,
        trailing: [GenerationSchema.Property]
    ) -> GenerationSchema {
        var properties = leading
        properties.append(moodModeProperty)
        properties.append(bwGradeProperty)
        properties.append(contentsOf: GradingDeltas.schemaProperties(compact: compact))
        properties.append(contentsOf: trailing)
        return GenerationSchema(type: type, description: description, properties: properties)
    }

    static func makeContent(
        leading: [(String, any ConvertibleToGeneratedContent)],
        suggestedMoodMode: String?,
        suggestedBWGrade: String?,
        deltas: GradingDeltas,
        trailing: [(String, any ConvertibleToGeneratedContent)]
    ) -> GeneratedContent {
        var pairs = leading
        pairs.append(("suggestedMoodMode", suggestedMoodMode))
        pairs.append(("suggestedBWGrade", suggestedBWGrade))
        pairs.append(contentsOf: deltas.contentPairs())
        pairs.append(contentsOf: trailing)
        return GeneratedContent(properties: pairs, uniquingKeysWith: { _, latest in latest })
    }
}

// INTEGRATION_HOOK: Manual Generable conformance (via GenerationSchema + GeneratedContent) is used instead of
// @Generable/@Guide macros because CommandLineTools-only toolchains do not ship libFoundationModelsMacros.
// Identical guided-generation schema and runtime behavior work on both CLT and Xcode.
public struct DirectorDirectiveOutput: DirectiveSchemaOutput {
    public var summary: String
    public var suggestedMoodMode: String?
    public var suggestedBWGrade: String?
    public var deltas: GradingDeltas
    public var rationale: [String]
    public var confidence: Double

    public var summaryText: String { summary }
    public var rationaleItems: [String] { rationale }

    public static var generationSchema: GenerationSchema {
        DirectiveSchemaBuilder.makeSchema(
            type: Self.self,
            description: "Structured darkroom grading adjustments and rationale for a film roll.",
            leading: [.init(name: "summary", description: "Concise one-sentence summary of the darkroom grade change.", type: String.self)],
            compact: false,
            trailing: [
                .init(name: "rationale", description: "Short darkroom rationale bullets (up to 5).", type: [String].self, guides: [.maximumCount(5)]),
                .init(name: "confidence", description: "Confidence score between 0.0 and 1.0.", type: Double.self, guides: [.range(0.0...1.0)]),
            ]
        )
    }

    public var generatedContent: GeneratedContent {
        DirectiveSchemaBuilder.makeContent(
            leading: [("summary", summary)],
            suggestedMoodMode: suggestedMoodMode,
            suggestedBWGrade: suggestedBWGrade,
            deltas: deltas,
            trailing: [("rationale", rationale), ("confidence", confidence)]
        )
    }

    public init(_ content: GeneratedContent) throws {
        self.summary = try content.value(String.self, forProperty: "summary")
        self.suggestedMoodMode = try content.value(String?.self, forProperty: "suggestedMoodMode")
        self.suggestedBWGrade = try content.value(String?.self, forProperty: "suggestedBWGrade")
        self.deltas = try GradingDeltas(from: content)
        self.rationale = try content.value([String].self, forProperty: "rationale")
        self.confidence = try content.value(Double.self, forProperty: "confidence")
    }

    public init(
        summary: String,
        suggestedMoodMode: String? = nil,
        suggestedBWGrade: String? = nil,
        deltas: GradingDeltas,
        rationale: [String] = [],
        confidence: Double = 0.5
    ) {
        self.summary = summary
        self.suggestedMoodMode = suggestedMoodMode
        self.suggestedBWGrade = suggestedBWGrade
        self.deltas = deltas
        self.rationale = rationale
        self.confidence = confidence
    }

    public init(
        summary: String,
        suggestedMoodMode: String? = nil,
        suggestedBWGrade: String? = nil,
        redDelta: Int = 0, greenDelta: Int = 0, blueDelta: Int = 0,
        brightnessDelta: Int = 0, contrastDelta: Int = 0, saturationDelta: Int = 0,
        lightsDelta: Int = 0, darksDelta: Int = 0, whitesDelta: Int = 0, blacksDelta: Int = 0,
        highlightRedDelta: Int = 0, highlightGreenDelta: Int = 0, highlightBlueDelta: Int = 0,
        shadowRedDelta: Int = 0, shadowGreenDelta: Int = 0, shadowBlueDelta: Int = 0,
        rationale: [String] = [],
        confidence: Double = 0.5
    ) {
        self.init(
            summary: summary,
            suggestedMoodMode: suggestedMoodMode,
            suggestedBWGrade: suggestedBWGrade,
            deltas: GradingDeltas(
                red: redDelta, green: greenDelta, blue: blueDelta,
                brightness: brightnessDelta, contrast: contrastDelta, saturation: saturationDelta,
                lights: lightsDelta, darks: darksDelta, whites: whitesDelta, blacks: blacksDelta,
                highlightRed: highlightRedDelta, highlightGreen: highlightGreenDelta, highlightBlue: highlightBlueDelta,
                shadowRed: shadowRedDelta, shadowGreen: shadowGreenDelta, shadowBlue: shadowBlueDelta
            ),
            rationale: rationale,
            confidence: confidence
        )
    }
}

/// Low-token manual Generable schema tailored for fast per-frame Apple Intelligence grading.
/// Intentionally omits macro attributes (@Generable/@Guide) for CLT-only Swift 6.0 builds.
public struct FrameDirectiveOutput: DirectiveSchemaOutput {
    public var note: String
    public var suggestedMoodMode: String?
    public var suggestedBWGrade: String?
    public var deltas: GradingDeltas
    public var confidence: Double

    public var summaryText: String { note }
    public var rationaleItems: [String] {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [trimmed]
    }

    public static var generationSchema: GenerationSchema {
        DirectiveSchemaBuilder.makeSchema(
            type: Self.self,
            description: "Per-frame relative darkroom delta adjustments for a single film frame.",
            leading: [.init(name: "note", description: "Concise 5 to 12 word darkroom note describing the change for this frame.", type: String.self)],
            compact: true,
            trailing: [.init(name: "confidence", description: "Confidence score for this frame adjustment between 0.0 and 1.0.", type: Double.self, guides: [.range(0.0...1.0)])]
        )
    }

    public var generatedContent: GeneratedContent {
        DirectiveSchemaBuilder.makeContent(
            leading: [("note", note)],
            suggestedMoodMode: suggestedMoodMode,
            suggestedBWGrade: suggestedBWGrade,
            deltas: deltas,
            trailing: [("confidence", confidence)]
        )
    }

    public init(_ content: GeneratedContent) throws {
        self.note = try content.value(String.self, forProperty: "note")
        self.suggestedMoodMode = try content.value(String?.self, forProperty: "suggestedMoodMode")
        self.suggestedBWGrade = try content.value(String?.self, forProperty: "suggestedBWGrade")
        self.deltas = try GradingDeltas(from: content)
        self.confidence = try content.value(Double.self, forProperty: "confidence")
    }

    public init(
        note: String,
        suggestedMoodMode: String? = nil,
        suggestedBWGrade: String? = nil,
        deltas: GradingDeltas,
        confidence: Double = 0.5
    ) {
        self.note = note
        self.suggestedMoodMode = suggestedMoodMode
        self.suggestedBWGrade = suggestedBWGrade
        self.deltas = deltas
        self.confidence = confidence
    }

    public init(
        note: String,
        suggestedMoodMode: String? = nil,
        suggestedBWGrade: String? = nil,
        redDelta: Int = 0, greenDelta: Int = 0, blueDelta: Int = 0,
        brightnessDelta: Int = 0, contrastDelta: Int = 0, saturationDelta: Int = 0,
        lightsDelta: Int = 0, darksDelta: Int = 0, whitesDelta: Int = 0, blacksDelta: Int = 0,
        highlightRedDelta: Int = 0, highlightGreenDelta: Int = 0, highlightBlueDelta: Int = 0,
        shadowRedDelta: Int = 0, shadowGreenDelta: Int = 0, shadowBlueDelta: Int = 0,
        confidence: Double = 0.5
    ) {
        self.init(
            note: note,
            suggestedMoodMode: suggestedMoodMode,
            suggestedBWGrade: suggestedBWGrade,
            deltas: GradingDeltas(
                red: redDelta, green: greenDelta, blue: blueDelta,
                brightness: brightnessDelta, contrast: contrastDelta, saturation: saturationDelta,
                lights: lightsDelta, darks: darksDelta, whites: whitesDelta, blacks: blacksDelta,
                highlightRed: highlightRedDelta, highlightGreen: highlightGreenDelta, highlightBlue: highlightBlueDelta,
                shadowRed: shadowRedDelta, shadowGreen: shadowGreenDelta, shadowBlue: shadowBlueDelta
            ),
            confidence: confidence
        )
    }

    public func toDirectiveOutput() -> DirectorDirectiveOutput {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return DirectorDirectiveOutput(
            summary: trimmed,
            suggestedMoodMode: suggestedMoodMode,
            suggestedBWGrade: suggestedBWGrade,
            deltas: deltas,
            rationale: trimmed.isEmpty ? [] : [trimmed],
            confidence: confidence
        )
    }
}

// MARK: - Tool Implementations

public struct InspectRollStatsTool: Tool {
    public let name = "inspect_roll_stats"
    public let description = "Returns measured exposure, tonal span, color cast, face count, session count, and scene tags for the current film roll."

    private let context: AutoGrade.RollContextPacket

    public struct Arguments: Generable, Sendable {
        public var aspect: String

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Selects which roll telemetry fields to inspect.",
                properties: [
                    .init(name: "aspect", description: "Telemetry slice: all, exposure, color_cast, scenes, or stock.", type: String.self),
                ]
            )
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: ["aspect": aspect])
        }

        public init(_ content: GeneratedContent) throws {
            self.aspect = try content.value(String.self, forProperty: "aspect")
        }

        public init(aspect: String) {
            self.aspect = aspect
        }
    }

    public init(context: AutoGrade.RollContextPacket) {
        self.context = context
    }

    public func call(arguments: Arguments) async throws -> String {
        let aspect = arguments.aspect.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stockLabel = context.filmStockName ?? "Unknown stock"
        let isoLabel = context.iso.map { "ISO \($0)" } ?? "ISO unknown"
        let filmKind = LabDirectorTools.describeFilmKind(context, verbose: true)
        let aestheticsLabel = context.aestheticsAverage.map { String(format: "%.2f", $0) } ?? "n/a"
        let scenesLabel = context.sceneSummaries.isEmpty ? "none" : context.sceneSummaries.prefix(8).joined(separator: ", ")

        switch aspect {
        case "exposure", "tone":
            let toneDiag = LabDirectorTools.describeLiveTone(context)
            var line = String(
                format: "Roll exposure (%@): %d frames (%@), y02=%.1f, y25=%.1f, y50=%.1f, y98=%.1f, span=%.1f, hiClip=%.1f%%, shClip=%.1f%%, currentMood=%@. Tone: %@",
                context.hasLivePreviewTelemetry ? "LIVE rendered frames" : "pre-edit stats",
                context.frameCount, filmKind,
                context.medianY02, context.medianY25, context.medianY50, context.medianY98,
                context.medianSpan, context.highlightClipPct, context.shadowClipPct,
                context.currentMoodMode.rawValue, toneDiag
            )
            if let adj = context.currentAdjustSummary, !adj.isEmpty {
                line += ", currentAdjust=\(adj)"
            }
            return line
        case "color", "color_cast", "cast":
            if context.isGrey {
                return "Roll color cast: monochrome B&W roll — keep all color and saturation deltas at zero."
            }
            let castDiag = LabDirectorTools.describeLiveCast(context)
            return String(
                format: "Roll median log10 cast (%@, positive = excess): global=(R %.3f, G %.3f, B %.3f), highlights=(R %.3f, G %.3f, B %.3f), shadows=(R %.3f, G %.3f, B %.3f). Diagnosis: %@",
                context.hasLivePreviewTelemetry ? "LIVE rendered frames" : "pre-edit stats",
                context.medianCastR, context.medianCastG, context.medianCastB,
                context.highlightCastR, context.highlightCastG, context.highlightCastB,
                context.shadowCastR, context.shadowCastG, context.shadowCastB,
                castDiag
            )
        case "scenes", "scene", "faces":
            return "Roll scenes: \(context.frameCount) frames across \(context.sessionCount) session(s), faceFrames=\(context.faceFrameCount), aestheticsAvg=\(aestheticsLabel), tags=[\(scenesLabel)]"
        case "stock", "film":
            return "Roll stock: \(stockLabel), \(isoLabel), kind=\(filmKind), frames=\(context.frameCount)"
        default:
            let castDiag = LabDirectorTools.describeCastSummary(context)
            let toneDiag = LabDirectorTools.describeLiveTone(context)
            var summary = String(
                format: "Roll summary (%@): %d frames, %@, %@, %@, mood=%@, y02=%.1f, y25=%.1f, y50=%.1f, y98=%.1f, span=%.1f, hiClip=%.1f%%, shClip=%.1f%%, toneDiag=%@, cast=(R %.3f, G %.3f, B %.3f), hiCast=(R %.3f, G %.3f, B %.3f), shCast=(R %.3f, G %.3f, B %.3f), diag=%@, faceFrames=%d, sessions=%d, aesthetics=%@, scenes=[%@]",
                context.hasLivePreviewTelemetry ? "LIVE rendered frames" : "pre-edit stats",
                context.frameCount, stockLabel, isoLabel, filmKind,
                context.currentMoodMode.rawValue,
                context.medianY02, context.medianY25, context.medianY50, context.medianY98,
                context.medianSpan, context.highlightClipPct, context.shadowClipPct, toneDiag,
                context.medianCastR, context.medianCastG, context.medianCastB,
                context.highlightCastR, context.highlightCastG, context.highlightCastB,
                context.shadowCastR, context.shadowCastG, context.shadowCastB,
                castDiag, context.faceFrameCount, context.sessionCount, aestheticsLabel, scenesLabel
            )
            if let adj = context.currentAdjustSummary, !adj.isEmpty {
                summary += ", currentAdjust=\(adj)"
            }
            return summary
        }
    }
}

// MARK: - Shared Darkroom Keyword Tables

enum DarkroomKeywords {
    static let openShadowPhrases: [String] = [
        "open shadows", "open the shadows", "opened shadows",
        "lift shadows", "lift the shadows", "lifted shadows",
        "brighter shadows", "more shadow detail", "shadow detail",
        "recover shadows", "open darks", "lift darks", "lifted darks",
        "brighter darks", "raise shadows", "raised shadows",
    ]
    static let liftedBlackPhrases: [String] = [
        "lift blacks", "lifted blacks", "faded blacks", "milky blacks",
        "open blacks", "matte blacks", "softer blacks", "raised blacks", "raise blacks",
    ]
    static let fadedLookExtraPhrases: [String] = [
        "matte shadows", "flat fade", "faded look", "lifted look", "fade the blacks",
    ]
    static let allOpenShadowPhrases: [String] =
        openShadowPhrases + liftedBlackPhrases + fadedLookExtraPhrases

    static let evenDepthPhrases: [String] = [
        "even contrast", "balanced contrast", "crisp contrast",
        "full dynamic range", "more depth", "washed out",
        "milky shadows", "too lifted", "fix lifted shadows",
    ]
    static let deeperBlackCorePhrases: [String] = [
        "deeper blacks", "darker blacks", "richer blacks",
        "anchor blacks", "inky blacks", "punchier blacks", "lower blacks",
    ]
    static let deeperBlackPhrases: [String] =
        deeperBlackCorePhrases + ["crushed blacks", "crush blacks", "blacker"]

    static let deeperShadowCorePhrases: [String] = [
        "deeper shadows", "darker shadows", "richer shadows", "lower darks", "drop shadows",
    ]
    static let deeperShadowPhrases: [String] =
        deeperShadowCorePhrases + ["crush shadows", "crushed shadows", "darker darks"]

    static let punchierContrastPhrases: [String] = [
        "punchier", "more contrast", "higher contrast", "boost contrast", "raise contrast",
        "snappier", "dramatic", "contrastier", "crunchy", "too flat", "too washed out",
    ]
    static let softerContrastPhrases: [String] = [
        "less contrast", "lower contrast", "reduce contrast", "softer", "flatter",
        "gentler", "low contrast", "too contrasty", "too harsh",
    ]
    static let complaintDepthPhrases: Set<String> = [
        "washed out", "too flat", "too washed out", "milky shadows", "too lifted", "fix lifted shadows",
    ]
    static let allDeeperContrastOrBlacksPhrases: [String] =
        evenDepthPhrases + deeperBlackCorePhrases + deeperShadowCorePhrases + punchierContrastPhrases
}

// MARK: - Validation, Clamping & Spec Helpers

public enum LabDirectorTools {
    static func describeFilmKind(_ context: AutoGrade.RollContextPacket, verbose: Bool = false) -> String {
        if context.isGrey { return verbose ? "monochrome B&W" : "B&W monochrome" }
        if context.isSlide { return verbose ? "color reversal slide" : "slide" }
        return "color negative"
    }

    static func describeCastSummary(_ context: AutoGrade.RollContextPacket) -> String {
        context.isGrey ? "monochrome" : describeLiveCast(context)
    }

    public static func parseMoodMode(_ raw: String?) -> AutoGrade.MoodMode? {
        guard let normalized = normalizeEnumToken(raw) else { return nil }
        switch normalized {
        case "neutral": return .neutral
        case "natural": return .natural
        case "preservemood", "preserve", "moody": return .preserveMood
        case "exactmatch", "exact": return .exactMatch
        default: return AutoGrade.MoodMode(rawValue: normalized)
        }
    }

    public static func parseBWGrade(_ raw: String?) -> BWGrade? {
        guard let normalized = normalizeEnumToken(raw) else { return nil }
        switch normalized {
        case "soft15", "grade15", "15", "soft": return .soft15
        case "classic25", "grade25", "25", "classic": return .classic25
        case "punch35", "grade35", "35", "punch", "hard": return .punch35
        case "highkey", "hk": return .highKey
        case "seleniumsplit", "selenium", "se", "splittone": return .seleniumSplit
        default: return BWGrade(rawValue: normalized)
        }
    }

    public static func describeLiveCast(_ context: AutoGrade.RollContextPacket) -> String {
        guard !context.isGrey else { return "monochrome B&W (keep color deltas 0)" }
        func diagnoseZone(_ label: String, r: Double, g: Double, b: Double) -> String? {
            let mean = (r + g + b) / 3.0
            let dr = r - mean
            let dg = g - mean
            let db = b - mean
            let prefix = label == "midtones" ? "" : label
            func key(_ suffix: String) -> String {
                prefix.isEmpty ? suffix.prefix(1).lowercased() + suffix.dropFirst() : "\(prefix)\(suffix)"
            }
            var notes: [String] = []
            if dg < -0.015 {
                notes.append("MAGENTA/PINK cast (counter with POSITIVE \(key("GreenDelta")))")
            } else if dg > 0.015 {
                notes.append("GREEN cast (counter with NEGATIVE \(key("GreenDelta")))")
            }
            if dr - db > 0.025 {
                notes.append("WARM/ORANGE cast (counter with NEGATIVE \(key("RedDelta")) and POSITIVE \(key("BlueDelta")))")
            } else if db - dr > 0.025 {
                notes.append("COOL/BLUE cast (counter with POSITIVE \(key("RedDelta")) and NEGATIVE \(key("BlueDelta")))")
            }
            return notes.isEmpty ? nil : "\(label): \(notes.joined(separator: ", "))"
        }
        let parts = [
            diagnoseZone("midtones", r: context.medianCastR, g: context.medianCastG, b: context.medianCastB),
            diagnoseZone("highlight", r: context.highlightCastR, g: context.highlightCastG, b: context.highlightCastB),
            diagnoseZone("shadow", r: context.shadowCastR, g: context.shadowCastG, b: context.shadowCastB),
        ].compactMap { $0 }
        return parts.isEmpty ? "balanced / near-neutral" : parts.joined(separator: "; ")
    }

    public static func describeLiveTone(_ context: AutoGrade.RollContextPacket) -> String {
        let y02 = Int(context.medianY02.rounded())
        let span = Int(context.medianSpan.rounded())
        if context.medianY02 <= 2.0 && context.shadowClipPct >= 10.0 {
            return "genuinely crushed shadows (y02=\(y02), shClip=\(String(format: "%.1f", context.shadowClipPct))%)"
        }
        if context.medianY02 >= 10.0 {
            return "lifted/milky blacks (y02=\(y02), span=\(span))"
        }
        if context.medianY02 >= 5.0 && context.shadowClipPct < 5.0 {
            return "well-anchored dark-to-light range (y02=\(y02), span=\(span))"
        }
        return "deep shadows (y02=\(y02), span=\(span), shClip=\(String(format: "%.1f", context.shadowClipPct))%)"
    }

    public static func formatAdjustState(_ adjust: Adjust) -> String {
        var parts = DirectorControlSpec.all.map { spec in
            let raw = adjust[keyPath: spec.adjustKeyPath]
            let rawStr = raw >= 0 ? "+\(raw)" : "\(raw)"
            guard spec.isStepScaled else { return "\(spec.badgeLabel)=\(rawStr)" }
            let ui = Double(raw) / 10.0
            let uiStr = ui >= 0 ? String(format: "+%.1f", ui) : String(format: "%.1f", ui)
            return "\(spec.badgeLabel)=\(uiStr) (raw \(rawStr))"
        }
        if adjust.frontierShadowSlope != 0 || adjust.frontierMidtoneSlope != 0 || adjust.frontierHighlightSlope != 0 {
            parts.append(String(
                format: "PRODI(S=%+.1f,M=%+.1f,H=%+.1f)",
                Double(adjust.frontierShadowSlope) / 10.0,
                Double(adjust.frontierMidtoneSlope) / 10.0,
                Double(adjust.frontierHighlightSlope) / 10.0
            ))
        }
        if adjust.frontierHighlights != 0 || adjust.frontierShadows != 0 {
            parts.append(String(
                format: "HT(H=%+.1f,S=%+.1f)",
                Double(adjust.frontierHighlights) / 2.0,
                Double(adjust.frontierShadows) / 2.0
            ))
        }
        return parts.joined(separator: ", ")
    }

    public static func formatAppliedDeltaBadges(_ directive: AutoGrade.DirectorRollDirective) -> [String] {
        func fmtStep(_ raw: Int) -> String {
            let v = Double(raw) / 10.0
            if abs(v - v.rounded()) < 0.01 {
                let i = Int(v.rounded())
                return i >= 0 ? "+\(i)" : "\(i)"
            }
            return v >= 0 ? String(format: "+%.1f", v) : String(format: "%.1f", v)
        }
        return DirectorControlSpec.all.compactMap { spec in
            let val = directive[keyPath: spec.directiveKeyPath]
            guard val != 0 else { return nil }
            if spec.isStepScaled { return "\(spec.badgeLabel) \(fmtStep(val))" }
            return val >= 0 ? "\(spec.badgeLabel) +\(val)" : "\(spec.badgeLabel) \(val)"
        }
    }

    static func asksRollWideScope(_ lower: String) -> Bool {
        ["adjust all", "all frames", "whole roll", "entire roll", "every frame", "apply to all", "all photos", "all shots"]
            .contains { lower.contains($0) }
    }

    static func asksLessMagenta(_ lower: String) -> Bool {
        ["less magenta", "remove magenta", "cut magenta", "reduce magenta", "magenta cast", "magenta spill", "magenta tint", "too magenta", "too pink", "too purple", "pinkish", "purplish", "more green", "add green", "push green", "no magenta"]
            .contains { lower.contains($0) }
    }

    static func asksLessGreen(_ lower: String) -> Bool {
        ["less green", "remove green", "no green", "de-green", "cut green", "reduce green", "green cast", "green tint", "too green", "greenish", "too lime", "more magenta", "add magenta", "push magenta"]
            .contains { lower.contains($0) }
    }

    static func asksCooler(_ lower: String) -> Bool {
        let phrases = ["cooler", "cool down", "bluer", "icier", "less warm", "too warm", "overly warm", "way too warm", "too orange", "too yellow", "less yellow", "more blue", "warm cast", "orange cast", "yellow cast"]
        return phrases.contains(where: { lower.contains($0) }) || matchesStandaloneColorKeyword("cool", in: lower)
    }

    static func asksWarmer(_ lower: String) -> Bool {
        let phrases = ["warmer", "warm up", "golden", "amber", "less blue", "more warm", "too cool", "too blue", "too cold", "too icy", "cool cast", "blue cast"]
        return phrases.contains(where: { lower.contains($0) }) || matchesStandaloneColorKeyword("warm", in: lower)
    }

    private static func matchesStandaloneColorKeyword(_ word: String, in lower: String) -> Bool {
        let tokens = lower.split { !$0.isLetter && !$0.isNumber && $0 != "-" }
        guard let idx = tokens.firstIndex(of: Substring(word)) else { return false }
        let prev = idx > 0 ? String(tokens[idx - 1]) : ""
        let next = idx + 1 < tokens.count ? String(tokens[idx + 1]) : ""
        if ["less", "not", "too", "overly"].contains(prev) { return false }
        return !next.hasPrefix("highlight") && !next.hasPrefix("shadow")
    }

    static func asksNaturalRealLife(_ lower: String) -> Bool {
        ["real life", "true to life", "realistic", "look at the frames", "natural", "neutralize", "fix cast", "remove cast", "color cast"]
            .contains { lower.contains($0) }
    }

    private static func hasNegationPrefix(_ prefix: String) -> Bool {
        let trimmed = prefix.hasSuffix("the ") ? String(prefix.dropLast(4)) : prefix
        let negativePrefixes = [
            "too ", "fix ", "less ", "no ", "not ", "remove ", "reduce ",
            "don't ", "dont ", "never ", "avoid ", "without ", "stop ",
        ]
        return negativePrefixes.contains { trimmed.hasSuffix($0) }
    }

    static func asksOpenShadows(_ lower: String) -> Bool {
        for phrase in DarkroomKeywords.allOpenShadowPhrases {
            if let range = lower.range(of: phrase), !hasNegationPrefix(String(lower[..<range.lowerBound])) {
                return true
            }
        }
        return false
    }

    static func asksDeeperContrastOrBlacks(_ lower: String) -> Bool {
        for phrase in DarkroomKeywords.allDeeperContrastOrBlacksPhrases {
            if let range = lower.range(of: phrase),
               DarkroomKeywords.complaintDepthPhrases.contains(phrase) || !hasNegationPrefix(String(lower[..<range.lowerBound])) {
                return true
            }
        }
        let tokens = lower.split { !$0.isLetter && !$0.isNumber }
        if let idx = tokens.firstIndex(of: "punchy") {
            let prev = idx > 0 ? "\(tokens[idx - 1]) " : ""
            if !hasNegationPrefix(prev) { return true }
        }
        return false
    }

    static func centerZeroSum(_ r: inout Int, _ g: inout Int, _ b: inout Int, limit: ClosedRange<Int>) {
        guard r != 0 || g != 0 || b != 0 else { return }
        let mean = Int((Double(r + g + b) / 3.0).rounded())
        if mean != 0 {
            r -= mean; g -= mean; b -= mean
        }
        r = clamp(r, to: limit)
        g = clamp(g, to: limit)
        b = clamp(b, to: limit)
    }

    static func clampAndSanitize(_ directive: inout AutoGrade.DirectorRollDirective, isGrey: Bool) {
        for spec in DirectorControlSpec.all {
            directive[keyPath: spec.directiveKeyPath] = (isGrey && spec.isColor)
                ? 0
                : clamp(directive[keyPath: spec.directiveKeyPath], to: spec.deltaRange)
        }
    }

    private static func boostControls(
        _ specs: [DirectorControlSpec],
        on directive: inout AutoGrade.DirectorRollDirective,
        factor: Double
    ) {
        for spec in specs {
            let v = directive[keyPath: spec.directiveKeyPath]
            directive[keyPath: spec.directiveKeyPath] = clamp(Int((Double(v) * factor).rounded()), to: spec.deltaRange)
        }
    }

    public static func refineDirectiveForPrompt(
        _ directive: AutoGrade.DirectorRollDirective,
        prompt: String,
        context: AutoGrade.RollContextPacket
    ) -> AutoGrade.DirectorRollDirective {
        var out = directive
        let lower = prompt.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        // 1. Roll-wide scope detection
        if asksRollWideScope(lower), context.frameCount > 0 {
            out.targetFrameIndices = Array(0..<context.frameCount)
        }

        // 1b. Guard against 3B model mode-collapse and unrequested small tone drift.
        let wordList = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let words = Set(wordList)
        let exactToneWords: Set<String> = [
            "bright", "brighter", "brightest", "brighten",
            "dark", "darker", "darkest", "darken", "darks",
            "exposure", "expose", "exposed", "overexposed", "underexposed", "overexpose", "underexpose",
            "density", "dense", "light", "lighter", "lights",
            "shadow", "shadows", "highlight", "highlights",
            "white", "whites", "whiter", "black", "blacks", "blacker",
            "contrast", "contrasty", "contrastier", "punch", "punchy", "punchier",
            "flat", "flatter", "soft", "softer", "matte", "faded", "airy", "airier",
            "clip", "clipped", "clipping", "crush", "crushed", "crunchy",
            "shoulder", "toe", "lift", "lifted", "recover", "recovery",
            "deepen", "deepened", "deeper", "moody", "dim", "dimmer", "snappy", "snappier", "harsh",
        ]
        let askedTone = !words.isDisjoint(with: exactToneWords)
        let nonZeroTones = DirectorControlSpec.toneControls
            .map { out[keyPath: $0.directiveKeyPath] }
            .filter { $0 != 0 }
        if !askedTone {
            var droppedUniform = false
            if nonZeroTones.count >= 3 {
                var counts: [Int: Int] = [:]
                for v in nonZeroTones { counts[v, default: 0] += 1 }
                if let mostCommonCount = counts.values.max(), mostCommonCount >= 3 {
                    for spec in DirectorControlSpec.toneControls {
                        out[keyPath: spec.directiveKeyPath] = 0
                    }
                    droppedUniform = true
                    out.rationale.append("Dropped unrequested uniform tone deltas so exposure stays balanced.")
                }
            }
            if !droppedUniform {
                var droppedSmall = false
                let severeBothClips = context.highlightClipPct >= 8.0 && context.shadowClipPct >= 12.0
                if context.highlightClipPct < 8.0 {
                    if out.lightsDelta != 0 && abs(out.lightsDelta) <= 25 { out.lightsDelta = 0; droppedSmall = true }
                    if out.whitesDelta != 0 && abs(out.whitesDelta) <= 25 { out.whitesDelta = 0; droppedSmall = true }
                }
                if !severeBothClips {
                    if out.brightnessDelta != 0 && abs(out.brightnessDelta) <= 25 { out.brightnessDelta = 0; droppedSmall = true }
                    if out.contrastDelta != 0 && abs(out.contrastDelta) <= 25 { out.contrastDelta = 0; droppedSmall = true }
                }
                if context.shadowClipPct < 12.0 {
                    if out.darksDelta != 0 && abs(out.darksDelta) <= 25 { out.darksDelta = 0; droppedSmall = true }
                    if out.blacksDelta != 0 && abs(out.blacksDelta) <= 25 { out.blacksDelta = 0; droppedSmall = true }
                } else {
                    if out.darksDelta < 0 && abs(out.darksDelta) <= 25 { out.darksDelta = 0; droppedSmall = true }
                    if out.blacksDelta < 0 && abs(out.blacksDelta) <= 25 { out.blacksDelta = 0; droppedSmall = true }
                }
                if droppedSmall {
                    out.rationale.append("Dropped small unrequested tone nudges to preserve exposure.")
                }
            }
        }

        // 1c. Shadow-lift guardrail: prevent flattening contrast unless the user explicitly asked to open/lift shadows
        // or the frame is genuinely crushed.
        let openShadows = asksOpenShadows(lower)
        let deeperContrast = asksDeeperContrastOrBlacks(lower)
        let highlightWords: Set<String> = [
            "highlight", "highlights", "light", "lights", "sky", "skies",
            "cloud", "clouds", "clip", "clipped", "clipping",
            "bright", "brighter", "blown", "overexposed", "shoulder",
        ]
        let askedHighlights = !words.isDisjoint(with: highlightWords)
        let exposureWords: Set<String> = [
            "exposure", "expose", "exposed", "overexposed", "underexposed",
            "overexpose", "underexpose", "brightness", "brighter", "brighten",
            "darker", "darken", "dim", "dimmer", "density", "dense",
        ]
        let shadowScopeWords: Set<String> = ["shadow", "shadows", "black", "blacks", "dark", "darks"]
        let askedExposure = wordList.indices.contains { i in
            let w = wordList[i]
            guard exposureWords.contains(w) else { return false }
            if (w == "darker" || w == "darken"), i + 1 < wordList.count, shadowScopeWords.contains(wordList[i + 1]) {
                return false
            }
            return true
        }
        if openShadows && !deeperContrast {
            var cleanedOpen = false
            if out.blacksDelta < 0 { out.blacksDelta = 0; cleanedOpen = true }
            if !askedHighlights && out.lightsDelta < 0 { out.lightsDelta = 0; cleanedOpen = true }
            if cleanedOpen {
                out.rationale.append("Preserved anchored blacks and highlights while opening shadows.")
            }
        } else if !openShadows {
            if deeperContrast {
                var flipped = false
                if out.darksDelta > 0 { out.darksDelta = -out.darksDelta; flipped = true }
                if out.blacksDelta > 0 { out.blacksDelta = -out.blacksDelta; flipped = true }
                if out.contrastDelta < 0 { out.contrastDelta = -out.contrastDelta; flipped = true }
                var clampedBrightOrLight = false
                if !askedExposure && out.brightnessDelta < 0 {
                    out.brightnessDelta = 0
                    clampedBrightOrLight = true
                }
                if !askedHighlights && out.lightsDelta < 0 {
                    if context.highlightClipPct < 8.0 {
                        out.lightsDelta = 0
                        clampedBrightOrLight = true
                    } else if out.lightsDelta < -25 {
                        out.lightsDelta = -25
                        clampedBrightOrLight = true
                    }
                }
                let canAnchorBlacks = context.medianY02 >= 4.0 && context.shadowClipPct < 10.0
                if canAnchorBlacks && out.blacksDelta == 0 && (lower.contains("black") || lower.contains("washed out") || lower.contains("milky") || lower.contains("even contrast") || lower.contains("balanced contrast") || lower.contains("full dynamic range") || lower.contains("more depth") || lower.contains("too lifted") || lower.contains("fix lifted")) {
                    out.blacksDelta = -25
                }
                if out.contrastDelta == 0 && (lower.contains("contrast") || lower.contains("punch") || lower.contains("washed out") || lower.contains("flat") || lower.contains("full dynamic range") || lower.contains("more depth")) {
                    out.contrastDelta = 25
                }
                if flipped {
                    out.rationale.append("Grounded shadows/blacks and kept contrast positive for requested depth.")
                }
                if clampedBrightOrLight {
                    out.rationale.append("Preserved overall exposure and highlights while deepening shadows/contrast.")
                }
            } else if context.medianY02 >= 5.0 && context.shadowClipPct < 10.0 {
                var clampedShadow = false
                if out.darksDelta > 0 { out.darksDelta = 0; clampedShadow = true }
                if out.blacksDelta > 0 { out.blacksDelta = 0; clampedShadow = true }
                if clampedShadow {
                    out.rationale.append("Suppressed unrequested shadow/black lift to preserve anchored contrast.")
                }
            }
        }

        if !context.isGrey {
            // 2. Zero-sum center same-sign triplets so luminance doesn't jump
            for triplet in RGBTripletSpec.all {
                triplet.centerIfSameSign(on: &out)
            }

            // 3. Sign-flip guards (fixes 3B model inverting magenta/green or warm/cool signs)
            let lessMag = asksLessMagenta(lower)
            let lessGrn = asksLessGreen(lower)
            if lessMag && !lessGrn {
                for triplet in RGBTripletSpec.all where out[keyPath: triplet.g] < 0 {
                    triplet.negate(on: &out)
                    if triplet.zone == .global {
                        out.rationale.append("Corrected global magenta/green sign (+G removes magenta).")
                    }
                }
                if out.greenDelta == 0 {
                    let gBoost = 50
                    out.greenDelta += gBoost
                    out.redDelta -= gBoost / 2
                    out.blueDelta -= gBoost / 2
                    RGBTripletSpec.global.centerZeroSum(on: &out)
                }
            } else if lessGrn && !lessMag {
                for triplet in RGBTripletSpec.all where out[keyPath: triplet.g] > 0 {
                    triplet.negate(on: &out)
                    if triplet.zone == .global {
                        out.rationale.append("Corrected global green/magenta sign (-G removes green).")
                    }
                }
            }

            let cooler = asksCooler(lower)
            let warmer = asksWarmer(lower)
            if cooler && !warmer {
                if out.redDelta > 0 && out.blueDelta < 0 {
                    out.redDelta = -out.redDelta
                    out.blueDelta = -out.blueDelta
                    out.rationale.append("Corrected warm/cool sign (-R/+B cools image).")
                } else if out.blueDelta <= 0 {
                    out.redDelta -= 45
                    out.blueDelta += 45
                    RGBTripletSpec.global.centerZeroSum(on: &out)
                    out.rationale.append("Added cool shift (-R/+B) to counter excess warmth.")
                }
            } else if warmer && !cooler {
                if out.redDelta < 0 && out.blueDelta > 0 {
                    out.redDelta = -out.redDelta
                    out.blueDelta = -out.blueDelta
                    out.rationale.append("Corrected cool/warm sign (+R/-B warms image).")
                } else if out.redDelta <= 0 {
                    out.redDelta += 40
                    out.blueDelta -= 40
                    RGBTripletSpec.global.centerZeroSum(on: &out)
                }
            }

            // 4. Live-cast neutralization assist when user asks for natural/real-life look
            let maxColorAbs = max(
                abs(out.redDelta), abs(out.greenDelta), abs(out.blueDelta),
                max(abs(out.highlightRedDelta), max(abs(out.highlightGreenDelta), abs(out.highlightBlueDelta)))
            )
            let maxMeasuredCast = max(
                abs(context.medianCastR), abs(context.medianCastG), abs(context.medianCastB),
                max(abs(context.highlightCastR), max(abs(context.highlightCastG), abs(context.highlightCastB)))
            )
            if asksNaturalRealLife(lower) && maxColorAbs < 45 && maxMeasuredCast >= 0.02 {
                func blendCast(_ triplet: RGBTripletSpec, r: Double, g: Double, b: Double, scale: Double) {
                    var cr = Int((-r * scale).rounded())
                    var cg = Int((-g * scale).rounded())
                    var cb = Int((-b * scale).rounded())
                    centerZeroSum(&cr, &cg, &cb, limit: triplet.limit)
                    out[keyPath: triplet.r] = clamp(out[keyPath: triplet.r] + cr, to: triplet.limit)
                    out[keyPath: triplet.g] = clamp(out[keyPath: triplet.g] + cg, to: triplet.limit)
                    out[keyPath: triplet.b] = clamp(out[keyPath: triplet.b] + cb, to: triplet.limit)
                }
                blendCast(.global, r: context.medianCastR, g: context.medianCastG, b: context.medianCastB, scale: 900.0)
                blendCast(.highlight, r: context.highlightCastR, g: context.highlightCastG, b: context.highlightCastB, scale: 650.0)
                out.rationale.append("Blended measured live-preview cast correction.")
            }

            if lessMag && !lessGrn && out.highlightGreenDelta == 0 && context.highlightCastG < -0.015 {
                let hg = clamp(Int((-context.highlightCastG * 800.0).rounded()), to: 30...90)
                var hr = -hg / 2
                var hgv = hg
                var hb = -hg / 2
                centerZeroSum(&hr, &hgv, &hb, limit: DirectorDeltaLimits.crossoverRGB)
                out.highlightRedDelta = hr
                out.highlightGreenDelta = hgv
                out.highlightBlueDelta = hb
            }
        }

        // 5. Intensity floor for emphatic requests — measure color & tone independently
        let intensity = LabDirector.detectIntensity(lower)
        if intensity >= 1.5 {
            let targetFloor = intensity >= 2.0 ? 125.0 : 95.0
            let maxColorAbs = DirectorControlSpec.colorRGBControls
                .map { abs(out[keyPath: $0.directiveKeyPath]) }
                .max() ?? 0
            if !context.isGrey && maxColorAbs > 0 && Double(maxColorAbs) < min(targetFloor, 85.0) {
                let factor = min(8.0, targetFloor / Double(maxColorAbs))
                boostControls(DirectorControlSpec.colorRGBControls, on: &out, factor: factor)
                for triplet in RGBTripletSpec.all {
                    triplet.centerZeroSum(on: &out)
                }
                out.rationale.append("Boosted color correction strength to match instruction.")
            }
            let maxToneAbs = DirectorControlSpec.toneControls
                .map { abs(out[keyPath: $0.directiveKeyPath]) }
                .max() ?? 0
            if askedTone && maxToneAbs > 0 && Double(maxToneAbs) < min(targetFloor, 85.0) {
                let factor = min(8.0, targetFloor / Double(maxToneAbs))
                boostControls(DirectorControlSpec.toneControls, on: &out, factor: factor)
                out.rationale.append("Boosted tone strength to match instruction.")
            }
        }

        // Enforce B&W safety and final clamp bounds across all 16 controls in one pass.
        clampAndSanitize(&out, isGrey: context.isGrey)
        return out
    }

    public static func validateDirectiveOutput<Output: DirectiveSchemaOutput>(
        _ output: Output,
        isGrey: Bool,
        usedAppleIntelligence: Bool = true
    ) -> AutoGrade.DirectorRollDirective {
        let trimmedSummary = output.summaryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = trimmedSummary.isEmpty ? "Adjusted roll look per Lab Director." : trimmedSummary

        let cleanedRationale = output.rationaleItems
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(8)

        let safeConfidence: Double = output.confidence.isFinite
            ? min(max(output.confidence, 0.0), 1.0)
            : 0.0

        var directive = AutoGrade.DirectorRollDirective(
            summary: summary,
            suggestedMoodMode: parseMoodMode(output.suggestedMoodMode),
            suggestedBWGrade: parseBWGrade(output.suggestedBWGrade),
            targetFrameIndices: nil,
            rationale: Array(cleanedRationale),
            usedAppleIntelligence: usedAppleIntelligence,
            confidence: safeConfidence
        )
        for spec in DirectorControlSpec.all {
            directive[keyPath: spec.directiveKeyPath] = output.deltas[keyPath: spec.deltasKeyPath]
        }
        clampAndSanitize(&directive, isGrey: isGrey)
        return directive
    }

    private static func clamp(_ value: Int, to range: ClosedRange<Int>) -> Int {
        min(max(value, range.lowerBound), range.upperBound)
    }

    private static func normalizeEnumToken(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, trimmed != "nil", trimmed != "none", trimmed != "null" else {
            return nil
        }
        return trimmed
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: " ", with: "")
    }
}
