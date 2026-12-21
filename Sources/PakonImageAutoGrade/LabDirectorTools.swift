import Foundation
import FoundationModels
import PakonImageCore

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
    public static let appliedSaturation: ClosedRange<Int32> = -5...5
}

// MARK: - Guided Generation Schema

// INTEGRATION_HOOK: Manual Generable conformance (via GenerationSchema + GeneratedContent) is used instead of
// @Generable/@Guide macros because CommandLineTools-only toolchains do not ship libFoundationModelsMacros.
// Identical guided-generation schema and runtime behavior work on both CLT and Xcode.
public struct DirectorDirectiveOutput: Generable, Sendable {
    public var summary: String
    public var suggestedFlavor: String?
    public var suggestedMoodMode: String?
    public var suggestedBWGrade: String?
    public var redDelta: Int
    public var greenDelta: Int
    public var blueDelta: Int
    public var brightnessDelta: Int
    public var contrastDelta: Int
    public var saturationDelta: Int
    public var lightsDelta: Int
    public var darksDelta: Int
    public var whitesDelta: Int
    public var blacksDelta: Int
    public var highlightRedDelta: Int
    public var highlightGreenDelta: Int
    public var highlightBlueDelta: Int
    public var shadowRedDelta: Int
    public var shadowGreenDelta: Int
    public var shadowBlueDelta: Int
    public var rationale: [String]
    public var confidence: Double

    public static var generationSchema: GenerationSchema {
        GenerationSchema(
            type: Self.self,
            description: "Structured darkroom grading adjustments and rationale for a film roll.",
            properties: [
                .init(name: "summary", description: "Concise one-sentence summary of the darkroom grade change.", type: String.self),
                .init(name: "suggestedFlavor", description: "Optional lab flavor key: pakon, frontier, noritsu, nlp, carmencita, ecn2, or nil to keep current.", type: String?.self),
                .init(name: "suggestedMoodMode", description: "Optional mood mode key: neutral, natural, preserveMood, exactMatch, or nil to keep current.", type: String?.self),
                .init(name: "suggestedBWGrade", description: "Optional B&W paper grade key: soft15, classic25, punch35, highKey, seleniumSplit, or nil to keep current.", type: String?.self),
                .init(name: "redDelta", description: "Global red balance delta (-200 to 200; positive warms/adds red). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.globalRGB)]),
                .init(name: "greenDelta", description: "Global green balance delta (-200 to 200; negative removes green cast/adds magenta). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.globalRGB)]),
                .init(name: "blueDelta", description: "Global blue balance delta (-200 to 200; negative warms/adds yellow, positive cools). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.globalRGB)]),
                .init(name: "brightnessDelta", description: "Exposure/brightness delta (-250 to 250; positive brighter).", type: Int.self, guides: [.range(DirectorDeltaLimits.brightness)]),
                .init(name: "contrastDelta", description: "Contrast delta (-200 to 200; positive punchier, negative softer/flatter).", type: Int.self, guides: [.range(DirectorDeltaLimits.contrast)]),
                .init(name: "saturationDelta", description: "Saturation delta (-3 to 3; positive more vivid). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.saturation)]),
                .init(name: "lightsDelta", description: "Highlights/lights tonal delta (-250 to 250; negative protects/recovers highlights).", type: Int.self, guides: [.range(DirectorDeltaLimits.lights)]),
                .init(name: "darksDelta", description: "Shadows/darks tonal delta (-250 to 250; positive opens shadows).", type: Int.self, guides: [.range(DirectorDeltaLimits.darks)]),
                .init(name: "whitesDelta", description: "White-point endpoint delta (-250 to 250; positive crisper whites, negative softer roll-off).", type: Int.self, guides: [.range(DirectorDeltaLimits.whites)]),
                .init(name: "blacksDelta", description: "Black-point endpoint delta (-250 to 250; negative deeper blacks, positive lifted/matte blacks).", type: Int.self, guides: [.range(DirectorDeltaLimits.blacks)]),
                .init(name: "highlightRedDelta", description: "Highlight crossover red delta (-120 to 120). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "highlightGreenDelta", description: "Highlight crossover green delta (-120 to 120). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "highlightBlueDelta", description: "Highlight crossover blue delta (-120 to 120). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "shadowRedDelta", description: "Shadow crossover red delta (-120 to 120). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "shadowGreenDelta", description: "Shadow crossover green delta (-120 to 120). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "shadowBlueDelta", description: "Shadow crossover blue delta (-120 to 120). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "rationale", description: "Short darkroom rationale bullets (up to 5).", type: [String].self, guides: [.maximumCount(5)]),
                .init(name: "confidence", description: "Confidence score between 0.0 and 1.0.", type: Double.self, guides: [.range(0.0...1.0)]),
            ]
        )
    }

    public var generatedContent: GeneratedContent {
        GeneratedContent(properties: [
            "summary": summary,
            "suggestedFlavor": suggestedFlavor,
            "suggestedMoodMode": suggestedMoodMode,
            "suggestedBWGrade": suggestedBWGrade,
            "redDelta": redDelta,
            "greenDelta": greenDelta,
            "blueDelta": blueDelta,
            "brightnessDelta": brightnessDelta,
            "contrastDelta": contrastDelta,
            "saturationDelta": saturationDelta,
            "lightsDelta": lightsDelta,
            "darksDelta": darksDelta,
            "whitesDelta": whitesDelta,
            "blacksDelta": blacksDelta,
            "highlightRedDelta": highlightRedDelta,
            "highlightGreenDelta": highlightGreenDelta,
            "highlightBlueDelta": highlightBlueDelta,
            "shadowRedDelta": shadowRedDelta,
            "shadowGreenDelta": shadowGreenDelta,
            "shadowBlueDelta": shadowBlueDelta,
            "rationale": rationale,
            "confidence": confidence,
        ])
    }

    public init(_ content: GeneratedContent) throws {
        self.summary = try content.value(String.self, forProperty: "summary")
        self.suggestedFlavor = try content.value(String?.self, forProperty: "suggestedFlavor")
        self.suggestedMoodMode = try content.value(String?.self, forProperty: "suggestedMoodMode")
        self.suggestedBWGrade = try content.value(String?.self, forProperty: "suggestedBWGrade")
        self.redDelta = try content.value(Int.self, forProperty: "redDelta")
        self.greenDelta = try content.value(Int.self, forProperty: "greenDelta")
        self.blueDelta = try content.value(Int.self, forProperty: "blueDelta")
        self.brightnessDelta = try content.value(Int.self, forProperty: "brightnessDelta")
        self.contrastDelta = try content.value(Int.self, forProperty: "contrastDelta")
        self.saturationDelta = try content.value(Int.self, forProperty: "saturationDelta")
        self.lightsDelta = try content.value(Int.self, forProperty: "lightsDelta")
        self.darksDelta = try content.value(Int.self, forProperty: "darksDelta")
        self.whitesDelta = try content.value(Int.self, forProperty: "whitesDelta")
        self.blacksDelta = try content.value(Int.self, forProperty: "blacksDelta")
        self.highlightRedDelta = try content.value(Int.self, forProperty: "highlightRedDelta")
        self.highlightGreenDelta = try content.value(Int.self, forProperty: "highlightGreenDelta")
        self.highlightBlueDelta = try content.value(Int.self, forProperty: "highlightBlueDelta")
        self.shadowRedDelta = try content.value(Int.self, forProperty: "shadowRedDelta")
        self.shadowGreenDelta = try content.value(Int.self, forProperty: "shadowGreenDelta")
        self.shadowBlueDelta = try content.value(Int.self, forProperty: "shadowBlueDelta")
        self.rationale = try content.value([String].self, forProperty: "rationale")
        self.confidence = try content.value(Double.self, forProperty: "confidence")
    }

    public init(
        summary: String,
        suggestedFlavor: String? = nil,
        suggestedMoodMode: String? = nil,
        suggestedBWGrade: String? = nil,
        redDelta: Int = 0,
        greenDelta: Int = 0,
        blueDelta: Int = 0,
        brightnessDelta: Int = 0,
        contrastDelta: Int = 0,
        saturationDelta: Int = 0,
        lightsDelta: Int = 0,
        darksDelta: Int = 0,
        whitesDelta: Int = 0,
        blacksDelta: Int = 0,
        highlightRedDelta: Int = 0,
        highlightGreenDelta: Int = 0,
        highlightBlueDelta: Int = 0,
        shadowRedDelta: Int = 0,
        shadowGreenDelta: Int = 0,
        shadowBlueDelta: Int = 0,
        rationale: [String] = [],
        confidence: Double = 0.5
    ) {
        self.summary = summary
        self.suggestedFlavor = suggestedFlavor
        self.suggestedMoodMode = suggestedMoodMode
        self.suggestedBWGrade = suggestedBWGrade
        self.redDelta = redDelta
        self.greenDelta = greenDelta
        self.blueDelta = blueDelta
        self.brightnessDelta = brightnessDelta
        self.contrastDelta = contrastDelta
        self.saturationDelta = saturationDelta
        self.lightsDelta = lightsDelta
        self.darksDelta = darksDelta
        self.whitesDelta = whitesDelta
        self.blacksDelta = blacksDelta
        self.highlightRedDelta = highlightRedDelta
        self.highlightGreenDelta = highlightGreenDelta
        self.highlightBlueDelta = highlightBlueDelta
        self.shadowRedDelta = shadowRedDelta
        self.shadowGreenDelta = shadowGreenDelta
        self.shadowBlueDelta = shadowBlueDelta
        self.rationale = rationale
        self.confidence = confidence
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
        let filmKind = context.isGrey ? "monochrome B&W" : (context.isSlide ? "color reversal slide" : "color negative")
        let aestheticsLabel = context.aestheticsAverage.map { String(format: "%.2f", $0) } ?? "n/a"
        let scenesLabel = context.sceneSummaries.isEmpty ? "none" : context.sceneSummaries.prefix(8).joined(separator: ", ")

        switch aspect {
        case "exposure", "tone":
            return String(
                format: "Roll exposure: %d frames (%@), medianY50=%.1f/255, medianSpan=%.1f, currentFlavor=%@, currentMood=%@",
                context.frameCount,
                filmKind,
                context.medianY50,
                context.medianSpan,
                context.currentFlavor.rawValue,
                context.currentMoodMode.rawValue
            )
        case "color", "color_cast", "cast":
            if context.isGrey {
                return "Roll color cast: monochrome B&W roll — keep all color and saturation deltas at zero."
            }
            return String(
                format: "Roll median log10 cast (positive = excess): R=%.3f, G=%.3f, B=%.3f, currentFlavor=%@, currentMood=%@",
                context.medianCastR,
                context.medianCastG,
                context.medianCastB,
                context.currentFlavor.rawValue,
                context.currentMoodMode.rawValue
            )
        case "scenes", "scene", "faces":
            return "Roll scenes: \(context.frameCount) frames across \(context.sessionCount) session(s), faceFrames=\(context.faceFrameCount), aestheticsAvg=\(aestheticsLabel), tags=[\(scenesLabel)]"
        case "stock", "film":
            return "Roll stock: \(stockLabel), \(isoLabel), kind=\(filmKind), frames=\(context.frameCount)"
        default:
            return String(
                format: "Roll summary: %d frames, %@, %@, %@, flavor=%@, mood=%@, medianY50=%.1f, span=%.1f, cast=(R %.3f, G %.3f, B %.3f), faceFrames=%d, sessions=%d, aesthetics=%@, scenes=[%@]",
                context.frameCount,
                stockLabel,
                isoLabel,
                filmKind,
                context.currentFlavor.rawValue,
                context.currentMoodMode.rawValue,
                context.medianY50,
                context.medianSpan,
                context.medianCastR,
                context.medianCastG,
                context.medianCastB,
                context.faceFrameCount,
                context.sessionCount,
                aestheticsLabel,
                scenesLabel
            )
        }
    }
}

public struct LookupFlavorSpecTool: Tool {
    public let name = "lookup_flavor_spec"
    public let description = "Returns target tonal balance, highlight/shadow crossover character, and saturation posture for a lab flavor."

    public struct Arguments: Generable, Sendable {
        public var flavor: String

        public static var generationSchema: GenerationSchema {
            GenerationSchema(
                type: Self.self,
                description: "Selects a lab flavor to look up.",
                properties: [
                    .init(name: "flavor", description: "Flavor name: pakon, frontier, noritsu, nlp, carmencita, or ecn2.", type: String.self),
                ]
            )
        }

        public var generatedContent: GeneratedContent {
            GeneratedContent(properties: ["flavor": flavor])
        }

        public init(_ content: GeneratedContent) throws {
            self.flavor = try content.value(String.self, forProperty: "flavor")
        }

        public init(flavor: String) {
            self.flavor = flavor
        }
    }

    public init() {}

    public func call(arguments: Arguments) async throws -> String {
        guard let flavor = LabDirectorTools.parseFlavor(arguments.flavor) else {
            return "Unknown flavor '\(arguments.flavor)'. Valid flavors: pakon, frontier, noritsu, nlp, carmencita, ecn2."
        }
        return LabDirectorTools.flavorSpecification(for: flavor)
    }
}

// MARK: - Validation, Clamping & Spec Helpers

public enum LabDirectorTools {
    public static func flavorSpecification(for flavor: AutoGrade.Flavor) -> String {
        switch flavor {
        case .pakon:
            return "pakon: \(flavor.subtitle). targetMid=138, targetSpan=240, blacksBias=-6, whitesBias=0, contrastBoost=72, warmBias=(+10,+2,-12), shadowBias=(-2,+2,0), baseSat=+2."
        case .frontier:
            return "frontier: \(flavor.subtitle). targetMid=136, targetSpan=246, blacksBias=-14, whitesBias=+8, contrastBoost=88, warmBias=(+8,+5,-13), highlightBias=(+2,0,-2), shadowBias=(-5,+6,-1), baseSat=+2."
        case .noritsu:
            return "noritsu: \(flavor.subtitle). targetMid=141, targetSpan=232, darksBias=+14, blacksBias=+10, whitesBias=-6, contrastBoost=36, warmBias=(+9,+1,-10), shadowBias=(+2,+1,-3), baseSat=+2."
        case .nlp:
            return "nlp: \(flavor.subtitle). targetMid=137, targetSpan=242, blacksBias=-10, whitesBias=+6, contrastBoost=76, warmBias=(+9,+2,-11), shadowBias=(-2,+2,0), baseSat=+2."
        case .carmencita:
            return "carmencita: \(flavor.subtitle). targetMid=143, targetSpan=238, darksBias=+6, blacksBias=+4, whitesBias=+4, contrastBoost=56, warmBias=(+13,+2,-15), highlightBias=(+4,0,-4), shadowBias=(0,+2,-2), baseSat=+2."
        case .ecn2:
            return "ecn2: \(flavor.subtitle). targetMid=134, targetSpan=230, lightsBias=-16, darksBias=+8, whitesBias=-8, blacksBias=+6, contrastBoost=42, warmBias=(+8,+1,-9), highlightBias=(+4,0,-4), shadowBias=(-4,+2,+2), baseSat=+1."
        }
    }

    public static func parseFlavor(_ raw: String?) -> AutoGrade.Flavor? {
        guard let normalized = normalizeEnumToken(raw) else { return nil }
        switch normalized {
        case "pakon":
            return .pakon
        case "frontier", "sp3000", "fuji", "fujifrontier":
            return .frontier
        case "noritsu", "hs1800":
            return .noritsu
        case "nlp", "negativelab", "negativelabpro":
            return .nlp
        case "carmencita", "carmencitafilmlab":
            return .carmencita
        case "ecn2", "ecn2cinema", "cinema":
            return .ecn2
        default:
            return AutoGrade.Flavor(rawValue: normalized)
        }
    }

    public static func parseMoodMode(_ raw: String?) -> AutoGrade.MoodMode? {
        guard let normalized = normalizeEnumToken(raw) else { return nil }
        switch normalized {
        case "neutral":
            return .neutral
        case "natural":
            return .natural
        case "preservemood", "preserve", "moody":
            return .preserveMood
        case "exactmatch", "exact":
            return .exactMatch
        default:
            return AutoGrade.MoodMode(rawValue: normalized)
        }
    }

    public static func parseBWGrade(_ raw: String?) -> BWGrade? {
        guard let normalized = normalizeEnumToken(raw) else { return nil }
        switch normalized {
        case "soft15", "grade15", "15", "soft":
            return .soft15
        case "classic25", "grade25", "25", "classic":
            return .classic25
        case "punch35", "grade35", "35", "punch", "hard":
            return .punch35
        case "highkey", "hk":
            return .highKey
        case "seleniumsplit", "selenium", "se", "splittone":
            return .seleniumSplit
        default:
            return BWGrade(rawValue: normalized)
        }
    }

    public static func validateDirectiveOutput(
        _ output: DirectorDirectiveOutput,
        isGrey: Bool,
        usedAppleIntelligence: Bool = true
    ) -> AutoGrade.DirectorRollDirective {
        let trimmedSummary = output.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = trimmedSummary.isEmpty ? "Adjusted roll look per Lab Director." : trimmedSummary

        let flavor = parseFlavor(output.suggestedFlavor)
        let moodMode = parseMoodMode(output.suggestedMoodMode)
        let bwGrade = parseBWGrade(output.suggestedBWGrade)

        let red = isGrey ? 0 : clamp(output.redDelta, to: DirectorDeltaLimits.globalRGB)
        let green = isGrey ? 0 : clamp(output.greenDelta, to: DirectorDeltaLimits.globalRGB)
        let blue = isGrey ? 0 : clamp(output.blueDelta, to: DirectorDeltaLimits.globalRGB)
        let saturation = isGrey ? 0 : clamp(output.saturationDelta, to: DirectorDeltaLimits.saturation)

        let hiRed = isGrey ? 0 : clamp(output.highlightRedDelta, to: DirectorDeltaLimits.crossoverRGB)
        let hiGreen = isGrey ? 0 : clamp(output.highlightGreenDelta, to: DirectorDeltaLimits.crossoverRGB)
        let hiBlue = isGrey ? 0 : clamp(output.highlightBlueDelta, to: DirectorDeltaLimits.crossoverRGB)
        let shRed = isGrey ? 0 : clamp(output.shadowRedDelta, to: DirectorDeltaLimits.crossoverRGB)
        let shGreen = isGrey ? 0 : clamp(output.shadowGreenDelta, to: DirectorDeltaLimits.crossoverRGB)
        let shBlue = isGrey ? 0 : clamp(output.shadowBlueDelta, to: DirectorDeltaLimits.crossoverRGB)

        let brightness = clamp(output.brightnessDelta, to: DirectorDeltaLimits.brightness)
        let contrast = clamp(output.contrastDelta, to: DirectorDeltaLimits.contrast)
        let lights = clamp(output.lightsDelta, to: DirectorDeltaLimits.lights)
        let darks = clamp(output.darksDelta, to: DirectorDeltaLimits.darks)
        let whites = clamp(output.whitesDelta, to: DirectorDeltaLimits.whites)
        let blacks = clamp(output.blacksDelta, to: DirectorDeltaLimits.blacks)

        let cleanedRationale = output.rationale
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .prefix(8)

        let safeConfidence: Double
        if output.confidence.isFinite {
            safeConfidence = min(max(output.confidence, 0.0), 1.0)
        } else {
            safeConfidence = 0.0
        }

        return AutoGrade.DirectorRollDirective(
            summary: summary,
            suggestedFlavor: flavor,
            suggestedMoodMode: moodMode,
            suggestedBWGrade: bwGrade,
            redDelta: red,
            greenDelta: green,
            blueDelta: blue,
            brightnessDelta: brightness,
            contrastDelta: contrast,
            saturationDelta: saturation,
            lightsDelta: lights,
            darksDelta: darks,
            whitesDelta: whites,
            blacksDelta: blacks,
            highlightRedDelta: hiRed,
            highlightGreenDelta: hiGreen,
            highlightBlueDelta: hiBlue,
            shadowRedDelta: shRed,
            shadowGreenDelta: shGreen,
            shadowBlueDelta: shBlue,
            targetFrameIndices: nil,
            rationale: Array(cleanedRationale),
            usedAppleIntelligence: usedAppleIntelligence,
            confidence: safeConfidence
        )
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
