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
                .init(name: "redDelta", description: "Global cyan-red balance delta (-200 to 200; POSITIVE adds red/warmer/less cyan; NEGATIVE adds cyan/cooler/less red). 10 units = 1 slider step. Zero if not requested or B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.globalRGB)]),
                .init(name: "greenDelta", description: "Global magenta-green balance delta (-200 to 200; POSITIVE adds green and REMOVES magenta/pink/purple cast; NEGATIVE adds magenta and removes green cast). 10 units = 1 slider step. Zero if not requested or B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.globalRGB)]),
                .init(name: "blueDelta", description: "Global yellow-blue balance delta (-200 to 200; POSITIVE adds blue/cooler/removes warm yellow cast; NEGATIVE adds yellow/warmer/less blue). 10 units = 1 slider step. Zero if not requested or B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.globalRGB)]),
                .init(name: "brightnessDelta", description: "Exposure/brightness delta (-250 to 250; POSITIVE brighter, NEGATIVE darker). 0 if exposure change not requested.", type: Int.self, guides: [.range(DirectorDeltaLimits.brightness)]),
                .init(name: "contrastDelta", description: "Contrast delta (-200 to 200; POSITIVE punchier, NEGATIVE softer/flatter). 0 if contrast change not requested.", type: Int.self, guides: [.range(DirectorDeltaLimits.contrast)]),
                .init(name: "saturationDelta", description: "Saturation delta (-3 to 3; POSITIVE more vivid, NEGATIVE more muted). Zero if not requested or B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.saturation)]),
                .init(name: "lightsDelta", description: "Highlights/lights tonal delta (-250 to 250; NEGATIVE protects/recovers highlights, POSITIVE lifts highlights). 0 if not requested.", type: Int.self, guides: [.range(DirectorDeltaLimits.lights)]),
                .init(name: "darksDelta", description: "Shadows/darks tonal delta (-250 to 250; POSITIVE opens shadows, NEGATIVE deepens shadows). 0 if not requested.", type: Int.self, guides: [.range(DirectorDeltaLimits.darks)]),
                .init(name: "whitesDelta", description: "White-point endpoint delta (-250 to 250; POSITIVE crisper whites, NEGATIVE softer roll-off). 0 if not requested.", type: Int.self, guides: [.range(DirectorDeltaLimits.whites)]),
                .init(name: "blacksDelta", description: "Black-point endpoint delta (-250 to 250; NEGATIVE deeper blacks, POSITIVE lifted/matte blacks). 0 if not requested.", type: Int.self, guides: [.range(DirectorDeltaLimits.blacks)]),
                .init(name: "highlightRedDelta", description: "Highlight cyan-red crossover (-120 to 120; POSITIVE warms highlights/adds red; NEGATIVE cools highlights/adds cyan). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "highlightGreenDelta", description: "Highlight magenta-green crossover (-120 to 120; POSITIVE adds green and REMOVES magenta/pink highlights; NEGATIVE adds magenta). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "highlightBlueDelta", description: "Highlight yellow-blue crossover (-120 to 120; POSITIVE cools/adds blue to highlights; NEGATIVE warms/adds yellow). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "shadowRedDelta", description: "Shadow cyan-red crossover (-120 to 120; POSITIVE warms shadows/adds red; NEGATIVE cools shadows/adds cyan). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "shadowGreenDelta", description: "Shadow magenta-green crossover (-120 to 120; POSITIVE adds green and REMOVES magenta/pink shadows; NEGATIVE adds magenta). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "shadowBlueDelta", description: "Shadow yellow-blue crossover (-120 to 120; POSITIVE cools/adds blue to shadows; NEGATIVE warms/adds yellow). Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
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

/// Low-token manual Generable schema tailored for fast per-frame Apple Intelligence grading.
/// Intentionally omits macro attributes (@Generable/@Guide) for CLT-only Swift 6.0 builds.
public struct FrameDirectiveOutput: Generable, Sendable {
    public var note: String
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
    public var confidence: Double

    public static var generationSchema: GenerationSchema {
        GenerationSchema(
            type: Self.self,
            description: "Per-frame relative darkroom delta adjustments for a single film frame.",
            properties: [
                .init(name: "note", description: "Concise 5 to 12 word darkroom note describing the change for this frame.", type: String.self),
                .init(name: "suggestedFlavor", description: "Optional lab flavor key: pakon, frontier, noritsu, nlp, carmencita, ecn2, or nil to keep current.", type: String?.self),
                .init(name: "suggestedMoodMode", description: "Optional mood mode key: neutral, natural, preserveMood, exactMatch, or nil to keep current.", type: String?.self),
                .init(name: "suggestedBWGrade", description: "Optional B&W paper grade key: soft15, classic25, punch35, highKey, seleniumSplit, or nil to keep current.", type: String?.self),
                .init(name: "redDelta", description: "Global cyan-red delta. 0 = keep current. POSITIVE adds red/warmer/less cyan; NEGATIVE adds cyan/cooler/less red. Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.globalRGB)]),
                .init(name: "greenDelta", description: "Global magenta-green delta. 0 = keep current. POSITIVE adds green and removes magenta/pink/purple cast; NEGATIVE adds magenta and removes green cast. Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.globalRGB)]),
                .init(name: "blueDelta", description: "Global yellow-blue delta. 0 = keep current. POSITIVE adds blue/cooler/removes yellow/warm cast; NEGATIVE adds yellow/warmer/less blue. Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.globalRGB)]),
                .init(name: "brightnessDelta", description: "Exposure/density delta. 0 = keep current. POSITIVE brighter; NEGATIVE darker.", type: Int.self, guides: [.range(DirectorDeltaLimits.brightness)]),
                .init(name: "contrastDelta", description: "Contrast delta. 0 = keep current. POSITIVE punchier; NEGATIVE softer/flatter.", type: Int.self, guides: [.range(DirectorDeltaLimits.contrast)]),
                .init(name: "saturationDelta", description: "Saturation delta. 0 = keep current. POSITIVE more vivid; NEGATIVE more muted. Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.saturation)]),
                .init(name: "lightsDelta", description: "Highlights/lights tonal delta. 0 = keep current. NEGATIVE protects/recovers highlights; POSITIVE lifts highlights.", type: Int.self, guides: [.range(DirectorDeltaLimits.lights)]),
                .init(name: "darksDelta", description: "Shadows/darks tonal delta. 0 = keep current. POSITIVE opens shadows; NEGATIVE deepens shadows.", type: Int.self, guides: [.range(DirectorDeltaLimits.darks)]),
                .init(name: "whitesDelta", description: "White-point endpoint delta. 0 = keep current. POSITIVE crisper whites; NEGATIVE softer roll-off.", type: Int.self, guides: [.range(DirectorDeltaLimits.whites)]),
                .init(name: "blacksDelta", description: "Black-point endpoint delta. 0 = keep current. NEGATIVE deeper blacks; POSITIVE lifted/matte blacks.", type: Int.self, guides: [.range(DirectorDeltaLimits.blacks)]),
                .init(name: "highlightRedDelta", description: "Highlight cyan-red crossover delta. 0 = keep current. POSITIVE warms highlights/adds red; NEGATIVE cools highlights/adds cyan. Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "highlightGreenDelta", description: "Highlight magenta-green crossover delta. 0 = keep current. POSITIVE adds green and removes magenta/pink highlights; NEGATIVE adds magenta. Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "highlightBlueDelta", description: "Highlight yellow-blue crossover delta. 0 = keep current. POSITIVE cools/adds blue to highlights; NEGATIVE warms/adds yellow. Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "shadowRedDelta", description: "Shadow cyan-red crossover delta. 0 = keep current. POSITIVE warms shadows/adds red; NEGATIVE cools shadows/adds cyan. Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "shadowGreenDelta", description: "Shadow magenta-green crossover delta. 0 = keep current. POSITIVE adds green and removes magenta/pink shadows; NEGATIVE adds magenta. Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "shadowBlueDelta", description: "Shadow yellow-blue crossover delta. 0 = keep current. POSITIVE cools/adds blue to shadows; NEGATIVE warms/adds yellow. Zero for B&W.", type: Int.self, guides: [.range(DirectorDeltaLimits.crossoverRGB)]),
                .init(name: "confidence", description: "Confidence score for this frame adjustment between 0.0 and 1.0.", type: Double.self, guides: [.range(0.0...1.0)]),
            ]
        )
    }

    public var generatedContent: GeneratedContent {
        GeneratedContent(properties: [
            "note": note,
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
            "confidence": confidence,
        ])
    }

    public init(_ content: GeneratedContent) throws {
        self.note = try content.value(String.self, forProperty: "note")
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
        self.confidence = try content.value(Double.self, forProperty: "confidence")
    }

    public init(
        note: String,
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
        confidence: Double = 0.5
    ) {
        self.note = note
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
        self.confidence = confidence
    }

    public func toDirectiveOutput() -> DirectorDirectiveOutput {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return DirectorDirectiveOutput(
            summary: trimmed,
            suggestedFlavor: suggestedFlavor,
            suggestedMoodMode: suggestedMoodMode,
            suggestedBWGrade: suggestedBWGrade,
            redDelta: redDelta,
            greenDelta: greenDelta,
            blueDelta: blueDelta,
            brightnessDelta: brightnessDelta,
            contrastDelta: contrastDelta,
            saturationDelta: saturationDelta,
            lightsDelta: lightsDelta,
            darksDelta: darksDelta,
            whitesDelta: whitesDelta,
            blacksDelta: blacksDelta,
            highlightRedDelta: highlightRedDelta,
            highlightGreenDelta: highlightGreenDelta,
            highlightBlueDelta: highlightBlueDelta,
            shadowRedDelta: shadowRedDelta,
            shadowGreenDelta: shadowGreenDelta,
            shadowBlueDelta: shadowBlueDelta,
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
        let filmKind = context.isGrey ? "monochrome B&W" : (context.isSlide ? "color reversal slide" : "color negative")
        let aestheticsLabel = context.aestheticsAverage.map { String(format: "%.2f", $0) } ?? "n/a"
        let scenesLabel = context.sceneSummaries.isEmpty ? "none" : context.sceneSummaries.prefix(8).joined(separator: ", ")

        switch aspect {
        case "exposure", "tone":
            let toneDiag = LabDirectorTools.describeLiveTone(context)
            var line = String(
                format: "Roll exposure (%@): %d frames (%@), y02=%.1f, y25=%.1f, y50=%.1f, y98=%.1f, span=%.1f, hiClip=%.1f%%, shClip=%.1f%%, currentFlavor=%@, currentMood=%@. Tone: %@",
                context.hasLivePreviewTelemetry ? "LIVE rendered frames" : "pre-edit stats",
                context.frameCount,
                filmKind,
                context.medianY02,
                context.medianY25,
                context.medianY50,
                context.medianY98,
                context.medianSpan,
                context.highlightClipPct,
                context.shadowClipPct,
                context.currentFlavor.rawValue,
                context.currentMoodMode.rawValue,
                toneDiag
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
            let castDiag = context.isGrey ? "monochrome" : LabDirectorTools.describeLiveCast(context)
            let toneDiag = LabDirectorTools.describeLiveTone(context)
            var summary = String(
                format: "Roll summary (%@): %d frames, %@, %@, %@, flavor=%@, mood=%@, y02=%.1f, y25=%.1f, y50=%.1f, y98=%.1f, span=%.1f, hiClip=%.1f%%, shClip=%.1f%%, toneDiag=%@, cast=(R %.3f, G %.3f, B %.3f), hiCast=(R %.3f, G %.3f, B %.3f), shCast=(R %.3f, G %.3f, B %.3f), diag=%@, faceFrames=%d, sessions=%d, aesthetics=%@, scenes=[%@]",
                context.hasLivePreviewTelemetry ? "LIVE rendered frames" : "pre-edit stats",
                context.frameCount,
                stockLabel,
                isoLabel,
                filmKind,
                context.currentFlavor.rawValue,
                context.currentMoodMode.rawValue,
                context.medianY02,
                context.medianY25,
                context.medianY50,
                context.medianY98,
                context.medianSpan,
                context.highlightClipPct,
                context.shadowClipPct,
                toneDiag,
                context.medianCastR, context.medianCastG, context.medianCastB,
                context.highlightCastR, context.highlightCastG, context.highlightCastB,
                context.shadowCastR, context.shadowCastG, context.shadowCastB,
                castDiag,
                context.faceFrameCount,
                context.sessionCount,
                aestheticsLabel,
                scenesLabel
            )
            if let adj = context.currentAdjustSummary, !adj.isEmpty {
                summary += ", currentAdjust=\(adj)"
            }
            return summary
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
        let p = AutoGrade.profile(for: flavor)
        func fmt(_ v: Double) -> String {
            let i = Int(v.rounded())
            return i >= 0 ? "+\(i)" : "\(i)"
        }
        let warm = "(\(fmt(p.warmBias.r)),\(fmt(p.warmBias.g)),\(fmt(p.warmBias.b)))"
        let hi = "(\(fmt(p.highlightBias.r)),\(fmt(p.highlightBias.g)),\(fmt(p.highlightBias.b)))"
        let sh = "(\(fmt(p.shadowBias.r)),\(fmt(p.shadowBias.g)),\(fmt(p.shadowBias.b)))"
        return "\(flavor.rawValue): \(flavor.subtitle). targetMid=\(Int(p.targetMid.rounded())), targetSpan=\(Int(p.targetSpan.rounded())), lightsBias=\(fmt(p.lightsBias)), darksBias=\(fmt(p.darksBias)), whitesBias=\(fmt(p.whitesBias)), blacksBias=\(fmt(p.blacksBias)), contrastBoost=\(Int(p.baseContrastBoost.rounded())), warmBias=\(warm), highlightBias=\(hi), shadowBias=\(sh)."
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

    public static func describeLiveCast(_ context: AutoGrade.RollContextPacket) -> String {
        guard !context.isGrey else { return "monochrome B&W (keep color deltas 0)" }
        func diagnoseZone(_ label: String, r: Double, g: Double, b: Double) -> String? {
            let mean = (r + g + b) / 3.0
            let dr = r - mean
            let dg = g - mean
            let db = b - mean
            var notes: [String] = []
            if dg < -0.015 {
                notes.append("MAGENTA/PINK cast (counter with POSITIVE \(label == "midtones" ? "greenDelta" : "\(label)GreenDelta"))")
            } else if dg > 0.015 {
                notes.append("GREEN cast (counter with NEGATIVE \(label == "midtones" ? "greenDelta" : "\(label)GreenDelta"))")
            }
            if dr - db > 0.025 {
                notes.append("WARM/ORANGE cast (counter with NEGATIVE \(label == "midtones" ? "redDelta" : "\(label)RedDelta") and POSITIVE \(label == "midtones" ? "blueDelta" : "\(label)BlueDelta"))")
            } else if db - dr > 0.025 {
                notes.append("COOL/BLUE cast (counter with POSITIVE \(label == "midtones" ? "redDelta" : "\(label)RedDelta") and NEGATIVE \(label == "midtones" ? "blueDelta" : "\(label)BlueDelta"))")
            }
            guard !notes.isEmpty else { return nil }
            return "\(label): \(notes.joined(separator: ", "))"
        }
        var parts: [String] = []
        if let m = diagnoseZone("midtones", r: context.medianCastR, g: context.medianCastG, b: context.medianCastB) {
            parts.append(m)
        }
        if let h = diagnoseZone("highlight", r: context.highlightCastR, g: context.highlightCastG, b: context.highlightCastB) {
            parts.append(h)
        }
        if let s = diagnoseZone("shadow", r: context.shadowCastR, g: context.shadowCastG, b: context.shadowCastB) {
            parts.append(s)
        }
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
        func fmtSlider(_ raw: Int32) -> String {
            let ui = Double(raw) / 10.0
            let uiStr = ui >= 0 ? String(format: "+%.1f", ui) : String(format: "%.1f", ui)
            let rawStr = raw >= 0 ? "+\(raw)" : "\(raw)"
            return "\(uiStr) (raw \(rawStr))"
        }
        let satStr = adjust.saturation >= 0 ? "+\(adjust.saturation)" : "\(adjust.saturation)"
        return [
            "C/R=\(fmtSlider(adjust.red))",
            "M/G=\(fmtSlider(adjust.green))",
            "Y/B=\(fmtSlider(adjust.blue))",
            "DENS=\(fmtSlider(adjust.brightness))",
            "LIGHTS=\(fmtSlider(adjust.lights))",
            "DARKS=\(fmtSlider(adjust.darks))",
            "WHITES=\(fmtSlider(adjust.whites))",
            "BLACKS=\(fmtSlider(adjust.blacks))",
            "CONT=\(fmtSlider(adjust.contrast))",
            "SAT=\(satStr)",
            "HI C/R=\(fmtSlider(adjust.highlightRed))",
            "HI M/G=\(fmtSlider(adjust.highlightGreen))",
            "HI Y/B=\(fmtSlider(adjust.highlightBlue))",
            "SH C/R=\(fmtSlider(adjust.shadowRed))",
            "SH M/G=\(fmtSlider(adjust.shadowGreen))",
            "SH Y/B=\(fmtSlider(adjust.shadowBlue))",
        ].joined(separator: ", ")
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
        var out: [String] = []
        let items: [(String, Int)] = [
            ("C/R", directive.redDelta),
            ("M/G", directive.greenDelta),
            ("Y/B", directive.blueDelta),
            ("DENS", directive.brightnessDelta),
            ("LIGHTS", directive.lightsDelta),
            ("DARKS", directive.darksDelta),
            ("WHITES", directive.whitesDelta),
            ("BLACKS", directive.blacksDelta),
            ("CONT", directive.contrastDelta),
            ("HI C/R", directive.highlightRedDelta),
            ("HI M/G", directive.highlightGreenDelta),
            ("HI Y/B", directive.highlightBlueDelta),
            ("SH C/R", directive.shadowRedDelta),
            ("SH M/G", directive.shadowGreenDelta),
            ("SH Y/B", directive.shadowBlueDelta),
        ]
        for (label, val) in items where val != 0 {
            out.append("\(label) \(fmtStep(val))")
        }
        if directive.saturationDelta != 0 {
            let s = directive.saturationDelta
            out.append(s >= 0 ? "SAT +\(s)" : "SAT \(s)")
        }
        return out
    }

    static func asksRollWideScope(_ lower: String) -> Bool {
        let phrases = ["adjust all", "all frames", "whole roll", "entire roll", "every frame", "apply to all", "all photos", "all shots"]
        return phrases.contains { lower.contains($0) }
    }

    static func asksLessMagenta(_ lower: String) -> Bool {
        let phrases = ["less magenta", "remove magenta", "cut magenta", "reduce magenta", "magenta cast", "magenta spill", "magenta tint", "too magenta", "too pink", "too purple", "pinkish", "purplish", "more green", "add green", "push green", "no magenta"]
        return phrases.contains { lower.contains($0) }
    }

    static func asksLessGreen(_ lower: String) -> Bool {
        let phrases = ["less green", "remove green", "no green", "de-green", "cut green", "reduce green", "green cast", "green tint", "too green", "greenish", "too lime", "more magenta", "add magenta", "push magenta"]
        return phrases.contains { lower.contains($0) }
    }

    static func asksCooler(_ lower: String) -> Bool {
        let phrases = ["cooler", "cool down", "bluer", "icier", "less warm", "too warm", "overly warm", "way too warm", "too orange", "too yellow", "less yellow", "more blue", "warm cast", "orange cast", "yellow cast"]
        if phrases.contains(where: { lower.contains($0) }) { return true }
        let tokens = lower.split { !$0.isLetter && !$0.isNumber && $0 != "-" }
        guard let idx = tokens.firstIndex(of: "cool") else { return false }
        let prev = idx > 0 ? String(tokens[idx - 1]) : ""
        let next = idx + 1 < tokens.count ? String(tokens[idx + 1]) : ""
        if ["less", "not", "too", "overly"].contains(prev) { return false }
        if next.hasPrefix("highlight") || next.hasPrefix("shadow") { return false }
        return true
    }

    static func asksWarmer(_ lower: String) -> Bool {
        let phrases = ["warmer", "warm up", "golden", "amber", "less blue", "more warm", "too cool", "too blue", "too cold", "too icy", "cool cast", "blue cast"]
        if phrases.contains(where: { lower.contains($0) }) { return true }
        let tokens = lower.split { !$0.isLetter && !$0.isNumber && $0 != "-" }
        guard let idx = tokens.firstIndex(of: "warm") else { return false }
        let prev = idx > 0 ? String(tokens[idx - 1]) : ""
        let next = idx + 1 < tokens.count ? String(tokens[idx + 1]) : ""
        if ["less", "not", "too", "overly"].contains(prev) { return false }
        if next.hasPrefix("highlight") || next.hasPrefix("shadow") { return false }
        return true
    }

    static func asksNaturalRealLife(_ lower: String) -> Bool {
        let phrases = ["real life", "true to life", "realistic", "look at the frames", "natural", "neutralize", "fix cast", "remove cast", "color cast"]
        return phrases.contains { lower.contains($0) }
    }

    private static func hasNegationPrefix(_ prefix: String) -> Bool {
        var trimmed = prefix
        if trimmed.hasSuffix("the ") {
            trimmed = String(trimmed.dropLast(4))
        }
        let negativePrefixes = [
            "too ", "fix ", "less ", "no ", "not ", "remove ", "reduce ",
            "don't ", "dont ", "never ", "avoid ", "without ", "stop ",
        ]
        return negativePrefixes.contains(where: { trimmed.hasSuffix($0) })
    }

    static func asksOpenShadows(_ lower: String) -> Bool {
        let phrases = [
            "open shadows", "open the shadows", "opened shadows",
            "lift shadows", "lift the shadows", "lifted shadows",
            "brighter shadows", "more shadow detail", "shadow detail",
            "recover shadows", "open darks", "lift darks", "lifted darks",
            "brighter darks", "raise shadows", "raised shadows",
            "lift blacks", "lifted blacks", "faded blacks", "milky blacks",
            "open blacks", "matte blacks", "matte shadows", "softer blacks",
            "raised blacks", "raise blacks", "flat fade", "faded look",
            "lifted look", "fade the blacks",
        ]
        // Avoid treating complaints/negations ("don't open shadows", "fix the lifted shadows") as requests to lift.
        for phrase in phrases {
            if let range = lower.range(of: phrase) {
                let prefix = String(lower[..<range.lowerBound])
                if !hasNegationPrefix(prefix) {
                    return true
                }
            }
        }
        return false
    }

    static func asksDeeperContrastOrBlacks(_ lower: String) -> Bool {
        let phrases = [
            "even contrast", "balanced contrast", "crisp contrast", "full dynamic range", "more depth",
            "deeper blacks", "darker blacks", "richer blacks", "anchor blacks", "inky blacks", "punchier blacks",
            "deeper shadows", "darker shadows", "richer shadows", "lower blacks", "lower darks", "drop shadows",
            "washed out", "too flat", "too washed out", "milky shadows", "too lifted", "fix lifted shadows",
            "punchier", "more contrast", "higher contrast", "boost contrast", "raise contrast",
            "snappier", "dramatic", "contrastier", "crunchy",
        ]
        let complaintPhrases: Set<String> = [
            "washed out", "too flat", "too washed out", "milky shadows", "too lifted", "fix lifted shadows",
        ]
        for phrase in phrases {
            if let range = lower.range(of: phrase) {
                let prefix = String(lower[..<range.lowerBound])
                if complaintPhrases.contains(phrase) || !hasNegationPrefix(prefix) {
                    return true
                }
            }
        }
        let tokens = lower.split { !$0.isLetter && !$0.isNumber }
        if let idx = tokens.firstIndex(of: "punchy") {
            let prev = idx > 0 ? "\(tokens[idx - 1]) " : ""
            if !hasNegationPrefix(prev) { return true }
        }
        return false
    }

    private static func centerZeroSum(_ r: inout Int, _ g: inout Int, _ b: inout Int, limit: ClosedRange<Int>) {
        guard r != 0 || g != 0 || b != 0 else { return }
        let mean = Int((Double(r + g + b) / 3.0).rounded())
        if mean != 0 {
            r -= mean
            g -= mean
            b -= mean
        }
        r = clamp(r, to: limit)
        g = clamp(g, to: limit)
        b = clamp(b, to: limit)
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
            "density", "dense",
            "light", "lighter", "lights",
            "shadow", "shadows",
            "highlight", "highlights",
            "white", "whites", "whiter",
            "black", "blacks", "blacker",
            "contrast", "contrasty", "contrastier",
            "punch", "punchy", "punchier",
            "flat", "flatter",
            "soft", "softer",
            "matte", "faded", "airy", "airier",
            "clip", "clipped", "clipping",
            "crush", "crushed", "crunchy",
            "shoulder", "toe",
            "lift", "lifted",
            "recover", "recovery",
            "deepen", "deepened", "deeper",
            "moody", "dim", "dimmer", "snappy", "snappier", "harsh",
        ]
        let askedTone = !words.isDisjoint(with: exactToneWords)
        let toneValues = [out.brightnessDelta, out.lightsDelta, out.darksDelta, out.whitesDelta, out.blacksDelta, out.contrastDelta]
        let nonZeroTones = toneValues.filter { $0 != 0 }
        if !askedTone {
            var droppedUniform = false
            if nonZeroTones.count >= 3 {
                var counts: [Int: Int] = [:]
                for v in nonZeroTones { counts[v, default: 0] += 1 }
                if let mostCommonCount = counts.values.max(), mostCommonCount >= 3 {
                    out.brightnessDelta = 0
                    out.lightsDelta = 0
                    out.darksDelta = 0
                    out.whitesDelta = 0
                    out.blacksDelta = 0
                    out.contrastDelta = 0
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
                    // Even when shadows clip, never allow unrequested negative deepening nudges.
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
            func centerIfSameSign(_ r: inout Int, _ g: inout Int, _ b: inout Int, limit: ClosedRange<Int>) {
                let allPos = r > 0 && g > 0 && b > 0
                let allNeg = r < 0 && g < 0 && b < 0
                if allPos || allNeg {
                    centerZeroSum(&r, &g, &b, limit: limit)
                }
            }
            centerIfSameSign(&out.redDelta, &out.greenDelta, &out.blueDelta, limit: DirectorDeltaLimits.globalRGB)
            centerIfSameSign(&out.highlightRedDelta, &out.highlightGreenDelta, &out.highlightBlueDelta, limit: DirectorDeltaLimits.crossoverRGB)
            centerIfSameSign(&out.shadowRedDelta, &out.shadowGreenDelta, &out.shadowBlueDelta, limit: DirectorDeltaLimits.crossoverRGB)

            // 3. Sign-flip guards (fixes 3B model inverting magenta/green or warm/cool signs)
            let lessMag = asksLessMagenta(lower)
            let lessGrn = asksLessGreen(lower)
            if lessMag && !lessGrn {
                if out.greenDelta < 0 {
                    out.redDelta = -out.redDelta
                    out.greenDelta = -out.greenDelta
                    out.blueDelta = -out.blueDelta
                    out.rationale.append("Corrected global magenta/green sign (+G removes magenta).")
                }
                if out.highlightGreenDelta < 0 {
                    out.highlightRedDelta = -out.highlightRedDelta
                    out.highlightGreenDelta = -out.highlightGreenDelta
                    out.highlightBlueDelta = -out.highlightBlueDelta
                }
                if out.shadowGreenDelta < 0 {
                    out.shadowRedDelta = -out.shadowRedDelta
                    out.shadowGreenDelta = -out.shadowGreenDelta
                    out.shadowBlueDelta = -out.shadowBlueDelta
                }
                if out.greenDelta == 0 {
                    let gBoost = 50
                    out.greenDelta += gBoost
                    out.redDelta -= gBoost / 2
                    out.blueDelta -= gBoost / 2
                    centerZeroSum(&out.redDelta, &out.greenDelta, &out.blueDelta, limit: DirectorDeltaLimits.globalRGB)
                }
            } else if lessGrn && !lessMag {
                if out.greenDelta > 0 {
                    out.redDelta = -out.redDelta
                    out.greenDelta = -out.greenDelta
                    out.blueDelta = -out.blueDelta
                    out.rationale.append("Corrected global green/magenta sign (-G removes green).")
                }
                if out.highlightGreenDelta > 0 {
                    out.highlightRedDelta = -out.highlightRedDelta
                    out.highlightGreenDelta = -out.highlightGreenDelta
                    out.highlightBlueDelta = -out.highlightBlueDelta
                }
                if out.shadowGreenDelta > 0 {
                    out.shadowRedDelta = -out.shadowRedDelta
                    out.shadowGreenDelta = -out.shadowGreenDelta
                    out.shadowBlueDelta = -out.shadowBlueDelta
                }
            }

            let cooler = asksCooler(lower)
            let warmer = asksWarmer(lower)
            if cooler && !warmer {
                if out.redDelta > 0 && out.blueDelta < 0 {
                    let swapR = -out.redDelta
                    let swapB = -out.blueDelta
                    out.redDelta = swapR
                    out.blueDelta = swapB
                    out.rationale.append("Corrected warm/cool sign (-R/+B cools image).")
                } else if out.blueDelta <= 0 {
                    out.redDelta -= 45
                    out.blueDelta += 45
                    centerZeroSum(&out.redDelta, &out.greenDelta, &out.blueDelta, limit: DirectorDeltaLimits.globalRGB)
                    out.rationale.append("Added cool shift (-R/+B) to counter excess warmth.")
                }
            } else if warmer && !cooler {
                if out.redDelta < 0 && out.blueDelta > 0 {
                    let swapR = -out.redDelta
                    let swapB = -out.blueDelta
                    out.redDelta = swapR
                    out.blueDelta = swapB
                    out.rationale.append("Corrected cool/warm sign (+R/-B warms image).")
                } else if out.redDelta <= 0 {
                    out.redDelta += 40
                    out.blueDelta -= 40
                    centerZeroSum(&out.redDelta, &out.greenDelta, &out.blueDelta, limit: DirectorDeltaLimits.globalRGB)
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
                let scale = 900.0
                var mr = Int((-context.medianCastR * scale).rounded())
                var mg = Int((-context.medianCastG * scale).rounded())
                var mb = Int((-context.medianCastB * scale).rounded())
                centerZeroSum(&mr, &mg, &mb, limit: DirectorDeltaLimits.globalRGB)
                out.redDelta = clamp(out.redDelta + mr, to: DirectorDeltaLimits.globalRGB)
                out.greenDelta = clamp(out.greenDelta + mg, to: DirectorDeltaLimits.globalRGB)
                out.blueDelta = clamp(out.blueDelta + mb, to: DirectorDeltaLimits.globalRGB)

                var hr = Int((-context.highlightCastR * 650.0).rounded())
                var hg = Int((-context.highlightCastG * 650.0).rounded())
                var hb = Int((-context.highlightCastB * 650.0).rounded())
                centerZeroSum(&hr, &hg, &hb, limit: DirectorDeltaLimits.crossoverRGB)
                out.highlightRedDelta = clamp(out.highlightRedDelta + hr, to: DirectorDeltaLimits.crossoverRGB)
                out.highlightGreenDelta = clamp(out.highlightGreenDelta + hg, to: DirectorDeltaLimits.crossoverRGB)
                out.highlightBlueDelta = clamp(out.highlightBlueDelta + hb, to: DirectorDeltaLimits.crossoverRGB)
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
            let colorMags = [
                abs(out.redDelta), abs(out.greenDelta), abs(out.blueDelta),
                abs(out.highlightRedDelta), abs(out.highlightGreenDelta), abs(out.highlightBlueDelta),
                abs(out.shadowRedDelta), abs(out.shadowGreenDelta), abs(out.shadowBlueDelta),
            ]
            let toneMags = [
                abs(out.brightnessDelta), abs(out.contrastDelta),
                abs(out.lightsDelta), abs(out.darksDelta),
                abs(out.whitesDelta), abs(out.blacksDelta),
            ]
            let targetFloor = intensity >= 2.0 ? 125.0 : 95.0
            let maxColorAbs = colorMags.max() ?? 0
            if !context.isGrey && maxColorAbs > 0 && Double(maxColorAbs) < min(targetFloor, 85.0) {
                let factor = min(8.0, targetFloor / Double(maxColorAbs))
                func boost(_ v: Int, _ range: ClosedRange<Int>) -> Int {
                    clamp(Int((Double(v) * factor).rounded()), to: range)
                }
                out.redDelta = boost(out.redDelta, DirectorDeltaLimits.globalRGB)
                out.greenDelta = boost(out.greenDelta, DirectorDeltaLimits.globalRGB)
                out.blueDelta = boost(out.blueDelta, DirectorDeltaLimits.globalRGB)
                out.highlightRedDelta = boost(out.highlightRedDelta, DirectorDeltaLimits.crossoverRGB)
                out.highlightGreenDelta = boost(out.highlightGreenDelta, DirectorDeltaLimits.crossoverRGB)
                out.highlightBlueDelta = boost(out.highlightBlueDelta, DirectorDeltaLimits.crossoverRGB)
                out.shadowRedDelta = boost(out.shadowRedDelta, DirectorDeltaLimits.crossoverRGB)
                out.shadowGreenDelta = boost(out.shadowGreenDelta, DirectorDeltaLimits.crossoverRGB)
                out.shadowBlueDelta = boost(out.shadowBlueDelta, DirectorDeltaLimits.crossoverRGB)
                centerZeroSum(&out.redDelta, &out.greenDelta, &out.blueDelta, limit: DirectorDeltaLimits.globalRGB)
                centerZeroSum(&out.highlightRedDelta, &out.highlightGreenDelta, &out.highlightBlueDelta, limit: DirectorDeltaLimits.crossoverRGB)
                centerZeroSum(&out.shadowRedDelta, &out.shadowGreenDelta, &out.shadowBlueDelta, limit: DirectorDeltaLimits.crossoverRGB)
                out.rationale.append("Boosted color correction strength to match instruction.")
            }
            let maxToneAbs = toneMags.max() ?? 0
            if askedTone && maxToneAbs > 0 && Double(maxToneAbs) < min(targetFloor, 85.0) {
                let factor = min(8.0, targetFloor / Double(maxToneAbs))
                func boost(_ v: Int, _ range: ClosedRange<Int>) -> Int {
                    clamp(Int((Double(v) * factor).rounded()), to: range)
                }
                out.brightnessDelta = boost(out.brightnessDelta, DirectorDeltaLimits.brightness)
                out.contrastDelta = boost(out.contrastDelta, DirectorDeltaLimits.contrast)
                out.lightsDelta = boost(out.lightsDelta, DirectorDeltaLimits.lights)
                out.darksDelta = boost(out.darksDelta, DirectorDeltaLimits.darks)
                out.whitesDelta = boost(out.whitesDelta, DirectorDeltaLimits.whites)
                out.blacksDelta = boost(out.blacksDelta, DirectorDeltaLimits.blacks)
                out.rationale.append("Boosted tone strength to match instruction.")
            }
        }

        // Enforce B&W safety after all adjustments
        if context.isGrey {
            out.redDelta = 0
            out.greenDelta = 0
            out.blueDelta = 0
            out.saturationDelta = 0
            out.highlightRedDelta = 0
            out.highlightGreenDelta = 0
            out.highlightBlueDelta = 0
            out.shadowRedDelta = 0
            out.shadowGreenDelta = 0
            out.shadowBlueDelta = 0
        }

        // Final clamp safety
        out.redDelta = clamp(out.redDelta, to: DirectorDeltaLimits.globalRGB)
        out.greenDelta = clamp(out.greenDelta, to: DirectorDeltaLimits.globalRGB)
        out.blueDelta = clamp(out.blueDelta, to: DirectorDeltaLimits.globalRGB)
        out.brightnessDelta = clamp(out.brightnessDelta, to: DirectorDeltaLimits.brightness)
        out.contrastDelta = clamp(out.contrastDelta, to: DirectorDeltaLimits.contrast)
        out.saturationDelta = clamp(out.saturationDelta, to: DirectorDeltaLimits.saturation)
        out.lightsDelta = clamp(out.lightsDelta, to: DirectorDeltaLimits.lights)
        out.darksDelta = clamp(out.darksDelta, to: DirectorDeltaLimits.darks)
        out.whitesDelta = clamp(out.whitesDelta, to: DirectorDeltaLimits.whites)
        out.blacksDelta = clamp(out.blacksDelta, to: DirectorDeltaLimits.blacks)
        out.highlightRedDelta = clamp(out.highlightRedDelta, to: DirectorDeltaLimits.crossoverRGB)
        out.highlightGreenDelta = clamp(out.highlightGreenDelta, to: DirectorDeltaLimits.crossoverRGB)
        out.highlightBlueDelta = clamp(out.highlightBlueDelta, to: DirectorDeltaLimits.crossoverRGB)
        out.shadowRedDelta = clamp(out.shadowRedDelta, to: DirectorDeltaLimits.crossoverRGB)
        out.shadowGreenDelta = clamp(out.shadowGreenDelta, to: DirectorDeltaLimits.crossoverRGB)
        out.shadowBlueDelta = clamp(out.shadowBlueDelta, to: DirectorDeltaLimits.crossoverRGB)
        return out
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
