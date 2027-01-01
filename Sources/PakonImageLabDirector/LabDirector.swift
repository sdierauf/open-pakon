import Foundation
import CoreGraphics
import FoundationModels
import PakonImageCore
import PakonImageContracts
import PakonImageAutoGrade

// INTEGRATION_HOOK: WS-5 replaces RollManager+AutoGradeStubs.swift and calls LabDirector.availability(), LabDirector.direct(prompt:context:contactSheetImage:enableAppleIntelligence:), and LabDirector.applyDirective(_:to:isGrey:).
public enum LabDirector {
    // MARK: - Availability

    public static func availability() -> AutoGrade.LabDirectorAvailability {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            guard model.capabilities.contains(.guidedGeneration) else {
                return .unavailable(reason: "On-device model does not support guided generation.")
            }
            return .available
        case .unavailable(.deviceNotEligible):
            return .unavailable(reason: "This Mac is not eligible for Apple Intelligence.")
        case .unavailable(.appleIntelligenceNotEnabled):
            return .unavailable(reason: "Apple Intelligence is disabled in System Settings.")
        case .unavailable(.modelNotReady):
            return .unavailable(reason: "On-device Apple Intelligence model is not ready yet.")
        @unknown default:
            return .unavailable(reason: "Apple Intelligence is currently unavailable.")
        }
    }

    // MARK: - Primary Entrypoints

    public static func direct(
        prompt: String,
        context: AutoGrade.RollContextPacket,
        contactSheetImage: CGImage? = nil,
        enableAppleIntelligence: Bool = true
    ) async -> AutoGrade.DirectorRollDirective {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AutoGrade.DirectorRollDirective(
                summary: "No instruction provided — keeping current grade.",
                rationale: ["Enter a darkroom instruction such as 'warmer with open shadows' or 'punchier contrast'."],
                usedAppleIntelligence: false,
                confidence: 1.0
            )
        }

        if enableAppleIntelligence, availability().isAvailable {
            return await directWithAppleIntelligence(
                prompt: trimmed,
                context: context,
                contactSheetImage: contactSheetImage
            )
        }

        return parseDeterministicDirective(prompt: trimmed, context: context)
    }

    public static func directFrame(
        prompt: String,
        frameContext: AutoGrade.FrameDirectorContext,
        frameImage: CGImage? = nil,
        enableAppleIntelligence: Bool = true
    ) async -> AutoGrade.DirectorFrameResult {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let noop = AutoGrade.DirectorRollDirective(
                summary: "No instruction provided — keeping frame #\(frameContext.frameNumber) unchanged.",
                targetFrameIndices: [frameContext.frameIndex],
                rationale: [],
                usedAppleIntelligence: false,
                confidence: 1.0
            )
            return AutoGrade.DirectorFrameResult(
                frameIndex: frameContext.frameIndex,
                updatedAdjust: frameContext.currentAdjust,
                appliedDelta: noop,
                summary: noop.summary,
                usedAppleIntelligence: false,
                confidence: 1.0
            )
        }

        let framePacket = buildFrameContextPacket(from: frameContext)

        if enableAppleIntelligence, availability().isAvailable {
            return await directFrameWithAppleIntelligence(
                prompt: trimmed,
                frameContext: frameContext,
                framePacket: framePacket,
                frameImage: frameImage
            )
        }

        var directive = parseDeterministicDirective(prompt: trimmed, context: framePacket)
        directive.targetFrameIndices = [frameContext.frameIndex]
        return buildFrameResult(directive, frameContext: frameContext, isGrey: framePacket.isGrey)
    }

    // MARK: - Apply Directive

    public static func applyDirective(
        _ directive: AutoGrade.DirectorRollDirective,
        to adjust: Adjust,
        isGrey: Bool = false
    ) -> Adjust {
        var out = adjust
        for spec in DirectorControlSpec.activeControls(isGrey: isGrey) {
            let base = out[keyPath: spec.adjustKeyPath]
            let delta = directive[keyPath: spec.directiveKeyPath]
            out[keyPath: spec.adjustKeyPath] = addClamped(base, delta, range: spec.appliedRange)
        }
        // Sharpness, clahe, and tone are intentionally preserved.
        return out
    }

    // MARK: - Unified Apple Intelligence Path (macOS 27 FoundationModels)

    private struct AppleIntelligenceRequest<Output: DirectiveSchemaOutput> {
        let prompt: String
        let context: AutoGrade.RollContextPacket
        let image: CGImage?
        let attachmentLabel: String
        let allowTools: Bool
        let maxResponseTokens: Int
        let useLightReasoning: Bool
        let instructions: (_ isGrey: Bool, _ hasVision: Bool) -> String
        let promptText: String
    }

    private static func runAppleIntelligence<Output: DirectiveSchemaOutput>(
        _ request: AppleIntelligenceRequest<Output>
    ) async -> AutoGrade.DirectorRollDirective {
        let model = SystemLanguageModel.default
        let capabilities = model.capabilities
        let supportsVision = capabilities.contains(.vision)
        let supportsToolCalling = request.allowTools && capabilities.contains(.toolCalling)
        let supportsReasoning = request.useLightReasoning && capabilities.contains(.reasoning)

        guard capabilities.contains(.guidedGeneration) else {
            return fallbackWithNote(
                prompt: request.prompt,
                context: request.context,
                note: "Guided generation unavailable; used deterministic darkroom parser."
            )
        }

        let tools: [any Tool] = supportsToolCalling ? [InspectRollStatsTool(context: request.context)] : []

        // Always create a fresh LanguageModelSession per call.
        let session = LanguageModelSession(
            model: model,
            tools: tools,
            instructions: Instructions(
                request.instructions(request.context.isGrey, supportsVision && request.image != nil)
            )
        )

        let builtPrompt = Prompt {
            if let image = request.image, supportsVision {
                Attachment(image).label(request.attachmentLabel)
            }
            request.promptText
        }

        let generationOptions = GenerationOptions(
            samplingMode: .greedy,
            temperature: nil,
            maximumResponseTokens: request.maxResponseTokens,
            toolCallingMode: supportsToolCalling ? .allowed : .disallowed
        )

        let contextOptions = ContextOptions(
            includeSchemaInPrompt: true,
            reasoningLevel: supportsReasoning ? .light : nil
        )

        do {
            let response = try await session.respond(
                to: builtPrompt,
                generating: Output.self,
                options: generationOptions,
                contextOptions: contextOptions
            )
            let validated = LabDirectorTools.validateDirectiveOutput(
                response.content,
                isGrey: request.context.isGrey,
                usedAppleIntelligence: true
            )
            return LabDirectorTools.refineDirectiveForPrompt(
                validated,
                prompt: request.prompt,
                context: request.context
            )
        } catch let error as LanguageModelError {
            return fallbackWithNote(
                prompt: request.prompt,
                context: request.context,
                note: "Apple Intelligence fallback (\(describeLanguageModelError(error)))."
            )
        } catch {
            return fallbackWithNote(
                prompt: request.prompt,
                context: request.context,
                note: "Apple Intelligence fallback (\(error.localizedDescription))."
            )
        }
    }

    private static func directWithAppleIntelligence(
        prompt: String,
        context: AutoGrade.RollContextPacket,
        contactSheetImage: CGImage?
    ) async -> AutoGrade.DirectorRollDirective {
        let contextText = formatContextSummary(context)
        let fullPromptText = """
        \(contextText)

        User darkroom direction: "\(prompt)"

        Return integer deltas across the 16 controls (10 units = 1.0 slider step).
        IMPORTANT: Set a control to 0 unless the user asked to change it OR the measured live cast/clipping clearly requires it. Do NOT repeat the same number across unrelated tone sliders.
        SIGN RULES:
        - "too magenta" / "less magenta" / "too pink" => POSITIVE greenDelta (and POSITIVE highlightGreenDelta for magenta skies).
        - "too green" / "less green" => NEGATIVE greenDelta.
        - "too warm" / "cooler" / "less orange" / "less yellow" => NEGATIVE redDelta and POSITIVE blueDelta.
        - "too cool" / "warmer" / "less blue" => POSITIVE redDelta and NEGATIVE blueDelta.
        Use nil for moodMode or bwGrade when the user did not ask to change them.
        """

        return await runAppleIntelligence(
            AppleIntelligenceRequest<DirectorDirectiveOutput>(
                prompt: prompt,
                context: context,
                image: contactSheetImage,
                attachmentLabel: "roll_contact_sheet",
                allowTools: true,
                maxResponseTokens: 1024,
                useLightReasoning: true,
                instructions: masterPrinterInstructions(isGrey:hasVision:),
                promptText: fullPromptText
            )
        )
    }

    private static func directFrameWithAppleIntelligence(
        prompt: String,
        frameContext: AutoGrade.FrameDirectorContext,
        framePacket: AutoGrade.RollContextPacket,
        frameImage: CGImage?
    ) async -> AutoGrade.DirectorFrameResult {
        var directive = await runAppleIntelligence(
            AppleIntelligenceRequest<FrameDirectiveOutput>(
                prompt: prompt,
                context: framePacket,
                image: frameImage,
                attachmentLabel: "frame_\(frameContext.frameNumber)",
                allowTools: false,
                maxResponseTokens: 320,
                useLightReasoning: false,
                instructions: perFramePrinterInstructions(isGrey:hasVision:),
                promptText: formatFramePromptText(prompt: prompt, frameContext: frameContext, framePacket: framePacket)
            )
        )
        directive.targetFrameIndices = [frameContext.frameIndex]
        return buildFrameResult(directive, frameContext: frameContext, isGrey: framePacket.isGrey)
    }

    private static func buildFrameResult(
        _ directive: AutoGrade.DirectorRollDirective,
        frameContext: AutoGrade.FrameDirectorContext,
        isGrey: Bool
    ) -> AutoGrade.DirectorFrameResult {
        let updated = applyDirective(directive, to: frameContext.currentAdjust, isGrey: isGrey)
        return AutoGrade.DirectorFrameResult(
            frameIndex: frameContext.frameIndex,
            updatedAdjust: updated,
            appliedDelta: directive,
            summary: directive.summary,
            usedAppleIntelligence: directive.usedAppleIntelligence,
            confidence: directive.confidence
        )
    }

    // MARK: - Prompt & Context Formatting

    private static func masterPrinterInstructions(isGrey: Bool, hasVision: Bool) -> String {
        var lines = [
            "You are a master film darkroom and minilab colorist translating natural-language direction into precise, visible relative adjustments for OpenPakon.",
            "Scale: 10 units = 1.0 UI slider step. Leave unrelated sliders at 0 instead of copying one number across multiple sliders.",
            "Match the user's intensity literally: make subtle tweaks gentle, and make strong complaints ('way stronger', 'way too') clearly visible.",
            "EXACT SIGN CONVENTIONS: redDelta (+ = red/warmer, - = cyan/cooler), greenDelta (+ = green / REMOVES MAGENTA/PINK, - = magenta / removes green), blueDelta (+ = blue/cooler / removes yellow/warmth, - = yellow/warmer). Same signs apply to highlightRed/Green/BlueDelta and shadowRed/Green/BlueDelta.",
            "Keep RGB triplets near zero-sum so luminance does not jump unintentionally; only adjust brightnessDelta, lightsDelta, darksDelta, whitesDelta, blacksDelta, or contrastDelta when asked or when clipping/exposure clearly requires it.",
            "Aim for balanced dark-to-light contrast; set unrelated tone sliders to 0; do NOT routinely apply negative lightsDelta or blacksDelta when highlights/blacks are not clipped and the user did not ask.",
            "Valid suggestedMoodMode values: neutral, natural, preserveMood, exactMatch.",
            "Valid suggestedBWGrade values: soft15, classic25, punch35, highKey, seleniumSplit."
        ]
        if isGrey {
            lines.append("This roll is monochrome black-and-white. ALL color deltas (red, green, blue, saturation, highlightRed/Green/Blue, shadowRed/Green/Blue) MUST be 0.")
        }
        if hasVision {
            lines.append("A fresh contact sheet of the LIVE currently-rendered frames is attached. Examine the actual visible color casts, washed-out/lifted blacks, flat contrast, or blown highlights and correct what you see.")
        }
        return lines.joined(separator: " ")
    }

    private static func perFramePrinterInstructions(isGrey: Bool, hasVision: Bool) -> String {
        var lines = [
            "You are a master film darkroom colorist grading ONE specific frame at a time.",
            "Return relative integer deltas across the 16 controls where 0 = keep current value unchanged.",
            "Only adjust controls needed for THIS frame and the user's instruction; leave unrelated tone sliders at 0.",
            "Do NOT repeat the same number across unrelated controls.",
            "EXACT SIGN CONVENTIONS: redDelta (+ adds red/warmer, - adds cyan/cooler), greenDelta (+ adds green and removes magenta/pink, - adds magenta and removes green), blueDelta (+ adds blue/cooler and removes yellow/warm, - adds yellow/warmer). Same signs apply to highlightRed/Green/BlueDelta and shadowRed/Green/BlueDelta.",
            "Keep RGB triplets near zero-sum so luminance does not shift unintentionally.",
            "Aim for balanced dark-to-light contrast; set unrelated tone sliders to 0; do NOT routinely apply negative lightsDelta or blacksDelta when highlights/blacks are not clipped and the user did not ask."
        ]
        if isGrey {
            lines.append("Monochrome B&W frame: ALL color and saturation deltas MUST be 0.")
        }
        if hasVision {
            lines.append("Examine the attached rendered image of THIS frame and tailor your correction to its actual visible color casts, washed-out/lifted blacks, flat contrast, or blown highlights.")
        }
        return lines.joined(separator: " ")
    }

    private static func formatContextSummary(_ context: AutoGrade.RollContextPacket) -> String {
        let stock = context.filmStockName ?? "Unknown stock"
        let iso = context.iso.map { "ISO \($0)" } ?? "ISO unknown"
        let kind = LabDirectorTools.describeFilmKind(context)
        let scenes = context.sceneSummaries.isEmpty ? "none" : context.sceneSummaries.prefix(6).joined(separator: ", ")
        let aesthetics = context.aestheticsAverage.map { String(format: "%.2f", $0) } ?? "n/a"
        let sourceTag = context.hasLivePreviewTelemetry ? "Live rendered frames" : "Pre-edit stats"
        let castDiag = LabDirectorTools.describeCastSummary(context)
        let toneDiag = LabDirectorTools.describeLiveTone(context)
        var lines: [String] = [
            String(
                format: "%@: %d frames | %@ (%@) | %@ | mood=%@ | y02=%.1f | y25=%.1f | y50=%.1f | y98=%.1f | span=%.1f | hiClip=%.1f%% | shClip=%.1f%% | faces=%d | sessions=%d | aesthetics=%@",
                sourceTag, context.frameCount, stock, iso, kind, context.currentMoodMode.rawValue,
                context.medianY02, context.medianY25, context.medianY50, context.medianY98,
                context.medianSpan, context.highlightClipPct, context.shadowClipPct,
                context.faceFrameCount, context.sessionCount, aesthetics
            ),
            "Tone diagnosis: \(toneDiag)"
        ]
        if !context.isGrey {
            lines.append(
                String(
                    format: "Measured live log10 casts (+ = excess): mid=(R %.3f, G %.3f, B %.3f), hi=(R %.3f, G %.3f, B %.3f), sh=(R %.3f, G %.3f, B %.3f) | Cast diagnosis: %@",
                    context.medianCastR, context.medianCastG, context.medianCastB,
                    context.highlightCastR, context.highlightCastG, context.highlightCastB,
                    context.shadowCastR, context.shadowCastG, context.shadowCastB,
                    castDiag
                )
            )
        }
        if let adj = context.currentAdjustSummary, !adj.isEmpty {
            lines.append("Current slider state: \(adj)")
        }
        lines.append("Scenes: [\(scenes)]")
        return lines.joined(separator: "\n")
    }

    private static func buildFrameContextPacket(from fc: AutoGrade.FrameDirectorContext) -> AutoGrade.RollContextPacket {
        var packet = fc.rollContext
        packet.medianY02 = fc.y02; packet.medianY25 = fc.y25; packet.medianY50 = fc.y50; packet.medianY98 = fc.y98
        packet.medianSpan = fc.span; packet.highlightClipPct = fc.hiClipPct; packet.shadowClipPct = fc.shClipPct
        packet.medianCastR = fc.midCastR; packet.medianCastG = fc.midCastG; packet.medianCastB = fc.midCastB
        packet.highlightCastR = fc.hiCastR; packet.highlightCastG = fc.hiCastG; packet.highlightCastB = fc.hiCastB
        packet.shadowCastR = fc.shCastR; packet.shadowCastG = fc.shCastG; packet.shadowCastB = fc.shCastB
        packet.hasLivePreviewTelemetry = fc.hasLivePreviewTelemetry
        packet.currentAdjustSummary = LabDirectorTools.formatAdjustState(fc.currentAdjust)
        if let scene = fc.sceneSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !scene.isEmpty {
            var scenes = packet.sceneSummaries.filter { $0 != scene }
            scenes.insert(scene, at: 0)
            packet.sceneSummaries = Array(scenes.prefix(6))
        }
        return packet
    }

    private static func formatFramePromptText(
        prompt: String,
        frameContext: AutoGrade.FrameDirectorContext,
        framePacket: AutoGrade.RollContextPacket
    ) -> String {
        let stock = framePacket.filmStockName ?? "Unknown stock"
        let kind = LabDirectorTools.describeFilmKind(framePacket)
        let sourceTag = frameContext.hasLivePreviewTelemetry ? "live preview" : "pre-edit stats"
        let toneDiag = LabDirectorTools.describeLiveTone(framePacket)
        var lines: [String] = [
            "Frame #\(frameContext.frameNumber) (\(frameContext.positionInBatch)/\(frameContext.totalTargets)) | \(stock) | \(kind) | mood=\(framePacket.currentMoodMode.rawValue)",
            String(
                format: "This frame (%@): y02=%.1f, y25=%.1f, y50=%.1f, y98=%.1f, span=%.1f, hiClip=%.1f%%, shClip=%.1f%%",
                sourceTag, frameContext.y02, frameContext.y25, frameContext.y50, frameContext.y98,
                frameContext.span, frameContext.hiClipPct, frameContext.shClipPct
            ),
            "This frame tone diagnosis: \(toneDiag)",
            "Current 16 sliders for this frame: \(LabDirectorTools.formatAdjustState(frameContext.currentAdjust))",
        ]
        if let scene = frameContext.sceneSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !scene.isEmpty {
            lines.append("Frame scene: \(scene)")
        }
        if !framePacket.isGrey {
            let castDiag = LabDirectorTools.describeLiveCast(framePacket)
            lines.append(
                String(
                    format: "This frame log10 casts (+ = excess): mid=(R %.3f, G %.3f, B %.3f), hi=(R %.3f, G %.3f, B %.3f), sh=(R %.3f, G %.3f, B %.3f)",
                    frameContext.midCastR, frameContext.midCastG, frameContext.midCastB,
                    frameContext.hiCastR, frameContext.hiCastG, frameContext.hiCastB,
                    frameContext.shCastR, frameContext.shCastG, frameContext.shCastB
                )
            )
            lines.append("This frame cast diagnosis: \(castDiag)")
            let rc = frameContext.rollContext
            lines.append(
                String(
                    format: "Roll median context (%d frames): y50=%.1f, span=%.1f, midCast=(R %.3f, G %.3f, B %.3f)",
                    rc.frameCount, rc.medianY50, rc.medianSpan,
                    rc.medianCastR, rc.medianCastG, rc.medianCastB
                )
            )
        }
        if let anchor = frameContext.previousFrameAnchor?.trimmingCharacters(in: .whitespacesAndNewlines), !anchor.isEmpty {
            lines.append("Previous frame anchor (cohesion reference): \(anchor)")
        }
        lines.append("")
        lines.append("User darkroom direction: \"\(prompt)\"")
        lines.append("")
        lines.append("Return concise note and integer deltas for THIS frame only. Set 0 = keep current for every unrelated control. Use nil for moodMode and bwGrade unless requested.")
        return lines.joined(separator: "\n")
    }

    private static func describeLanguageModelError(_ error: LanguageModelError) -> String {
        switch error {
        case .contextSizeExceeded: return "context size exceeded"
        case .rateLimited: return "rate limited"
        case .guardrailViolation: return "guardrail violation"
        case .refusal: return "model refusal"
        case .unsupportedCapability: return "unsupported capability"
        case .unsupportedTranscriptContent: return "unsupported transcript content"
        case .unsupportedGenerationGuide: return "unsupported generation guide"
        case .unsupportedLanguageOrLocale: return "unsupported language or locale"
        case .timeout: return "timed out"
        @unknown default: return "language model error"
        }
    }

    private static func fallbackWithNote(
        prompt: String,
        context: AutoGrade.RollContextPacket,
        note: String
    ) -> AutoGrade.DirectorRollDirective {
        var directive = parseDeterministicDirective(prompt: prompt, context: context)
        directive.rationale.append(note)
        return directive
    }

    // MARK: - Declarative Darkroom Rule Engine

    private enum ZeroSumShift: Sendable {
        case redGreen(Double, Double)    // r = +dr, g = +dg, b = -(dr + dg)
        case greenBlue(Double, Double)   // r = -(dg + db), g = +dg, b = +db
        case cyanAxis(Double)            // r = -2d, g = +d, b = +d
        case magentaAxis(Double)         // r = +d, g = -2d, b = +d
        case yellowAxis(Double)          // r = +d, g = +d, b = -2d
    }

    private enum RuleEffect: Sendable {
        case mood(AutoGrade.MoodMode)
        case bwGrade(BWGrade)
        case delta(WritableKeyPath<GradingDeltas, Int> & Sendable, Double)
        case saturationStep(Int)
        case zeroSum(RGBZone, ZeroSumShift)
    }

    private enum RuleMatcher: Sendable {
        case phrases([String])
        case phrasesOrWords([String], [String])
        case phrasesExcluding([String], excluding: [String])
        case predicate(@Sendable (_ lower: String, _ context: AutoGrade.RollContextPacket) -> Bool)

        func matches(_ lower: String, context: AutoGrade.RollContextPacket) -> Bool {
            switch self {
            case .phrases(let list):
                return LabDirector.containsAny(lower, list)
            case .phrasesOrWords(let list, let words):
                return LabDirector.containsAny(lower, list) || words.contains { LabDirector.containsWord(lower, $0) }
            case .phrasesExcluding(let list, let excluded):
                return LabDirector.containsAny(lower, list) && !LabDirector.containsAny(lower, excluded)
            case .predicate(let fn):
                return fn(lower, context)
            }
        }
    }

    private struct RuleAccumulator {
        var deltas = GradingDeltas()
        var suggestedMoodMode: String?
        var suggestedBWGrade: String?
        var actions: [String] = []
        var rationale: [String] = []
        var requestedColorChange = false
        var matchedRules = 0

        mutating func record(_ action: String, reason: String) {
            actions.append(action)
            rationale.append(reason)
            matchedRules += 1
        }

        mutating func apply(_ effect: RuleEffect, intensity: Double) {
            func scaled(_ base: Double) -> Int { Int((base * intensity).rounded()) }
            switch effect {
            case .mood(let mode): suggestedMoodMode = mode.rawValue
            case .bwGrade(let grade): suggestedBWGrade = grade.rawValue
            case .delta(let kp, let base): deltas[keyPath: kp] += scaled(base)
            case .saturationStep(let sign): deltas.saturation += sign * (intensity >= 1.3 ? 2 : 1)
            case .zeroSum(let zone, let shift):
                let spec = RGBTripletSpec.spec(for: zone)
                let (dr, dg, db): (Int, Int, Int)
                switch shift {
                case .redGreen(let rBase, let gBase):
                    let r = scaled(rBase); let g = scaled(gBase); (dr, dg, db) = (r, g, -(r + g))
                case .greenBlue(let gBase, let bBase):
                    let g = scaled(gBase); let b = scaled(bBase); (dr, dg, db) = (-(g + b), g, b)
                case .cyanAxis(let base):
                    let d = scaled(base); (dr, dg, db) = (-d * 2, d, d)
                case .magentaAxis(let base):
                    let d = scaled(base); (dr, dg, db) = (d, -d * 2, d)
                case .yellowAxis(let base):
                    let d = scaled(base); (dr, dg, db) = (d, d, -d * 2)
                }
                deltas[keyPath: spec.deltasR] += dr
                deltas[keyPath: spec.deltasG] += dg
                deltas[keyPath: spec.deltasB] += db
            }
        }
    }

    private struct DarkroomRule: Sendable {
        typealias ExtraHandler = @Sendable (_ lower: String, _ context: AutoGrade.RollContextPacket, _ intensity: Double, _ acc: inout RuleAccumulator) -> Void
        let match: RuleMatcher
        let isColor: Bool
        let action: String
        let reason: String
        let effects: [RuleEffect]
        let extra: ExtraHandler?

        init(
            _ match: RuleMatcher,
            isColor: Bool = false,
            action: String,
            reason: String,
            effects: [RuleEffect] = [],
            extra: ExtraHandler? = nil
        ) {
            self.match = match; self.isColor = isColor; self.action = action
            self.reason = reason; self.effects = effects; self.extra = extra
        }
    }

    private struct DarkroomRuleGroup: Sendable {
        enum Mode: Sendable { case firstMatch, allMatching }
        let mode: Mode
        let rules: [DarkroomRule]
        init(_ mode: Mode, _ rules: [DarkroomRule]) {
            self.mode = mode; self.rules = rules
        }
        init(_ rules: [DarkroomRule]) {
            self.mode = .firstMatch; self.rules = rules
        }
    }

    private static let resetPhrases = [
        "reset", "clear grade", "clear tweaks", "default grade", "undo director", "start over",
    ]

    private static func asksSofterContrast(_ lower: String) -> Bool {
        containsAny(lower, DarkroomKeywords.softerContrastPhrases) || containsWord(lower, "flat") || containsWord(lower, "soft")
    }

    private static func asksPunchierContrast(_ lower: String) -> Bool {
        containsAny(lower, DarkroomKeywords.punchierContrastPhrases) || containsWord(lower, "punchy")
    }

    private static func maxMeasuredCast(_ context: AutoGrade.RollContextPacket) -> Double {
        max(
            abs(context.medianCastR), abs(context.medianCastG), abs(context.medianCastB),
            max(abs(context.highlightCastR), max(abs(context.highlightCastG), abs(context.highlightCastB)))
        )
    }

    private static let darkroomRuleGroups: [DarkroomRuleGroup] = [
        moodRules,
        bwGradeRules,
        warmCoolRules,
        greenMagentaRules,
        redCyanRules,
        yellowRules,
        liveCastRules,
        shadowCrossoverRules,
        highlightCrossoverRules,
        saturationRules,
        exposureRules,
        contrastRules,
        darksRules,
        blacksRules,
        whitesRules,
        lightsRules,
    ]

    private static let moodRules = DarkroomRuleGroup([
        DarkroomRule(.phrases(["preserve mood", "keep mood", "moody", "keep warmth", "keep lighting", "keep ambient", "keep the mood"]),
                     action: "preserve mood", reason: "Set mood mode to Preserve Mood to retain scene illuminant character.", effects: [.mood(.preserveMood)]),
        DarkroomRule(.phrases(["exact match", "lock wb", "lock white balance"]),
                     action: "exact match WB", reason: "Set mood mode to Exact Match.", effects: [.mood(.exactMatch)]),
        DarkroomRule(.phrasesOrWords(["neutral wb", "neutral white", "clean wb", "neutralize"], ["neutral"]),
                     action: "neutral mood", reason: "Set mood mode to Neutral for full illuminant correction.", effects: [.mood(.neutral)]),
    ])

    private static let bwGradeRules = DarkroomRuleGroup([
        DarkroomRule(.phrases(["grade 1.5", "1.5 grade", "soft grade", "grade soft"]),
                     action: "Grade 1.5 Soft", reason: "Selected B&W Grade 1.5 Soft paper curve.", effects: [.bwGrade(.soft15), .delta(\.contrast, -25)]),
        DarkroomRule(.phrases(["grade 2.5", "2.5 grade", "classic grade"]),
                     action: "Grade 2.5 Classic", reason: "Selected B&W Grade 2.5 Classic paper curve.", effects: [.bwGrade(.classic25)]),
        DarkroomRule(.phrases(["grade 3.5", "3.5 grade", "punch grade", "hard grade"]),
                     action: "Grade 3.5 Punch", reason: "Selected B&W Grade 3.5 Punch paper curve with stronger contrast.", effects: [.bwGrade(.punch35), .delta(\.contrast, 35)]),
        DarkroomRule(.phrases(["high key", "high-key"]),
                     action: "High Key grade", reason: "Selected High Key grade with lifted midtones and luminous whites.",
                     effects: [.bwGrade(.highKey), .delta(\.brightness, 40), .delta(\.whites, 25), .delta(\.contrast, -20)]),
        DarkroomRule(.phrases(["selenium", "split tone", "split-tone"]),
                     action: "Selenium Split grade", reason: "Selected Selenium Split monochrome toning profile.", effects: [.bwGrade(.seleniumSplit)]),
    ])

    private static let warmCoolRules = DarkroomRuleGroup([
        DarkroomRule(.predicate { lower, _ in LabDirectorTools.asksWarmer(lower) && !LabDirectorTools.asksCooler(lower) },
                     isColor: true, action: "warmer balance", reason: "Shifted global balance warmer (+R/-B).", effects: [.zeroSum(.global, .redGreen(34, 6))]),
        DarkroomRule(.predicate { lower, _ in LabDirectorTools.asksCooler(lower) && !LabDirectorTools.asksWarmer(lower) },
                     isColor: true, action: "cooler balance", reason: "Shifted global balance cooler (-R/+B).", effects: [.zeroSum(.global, .redGreen(-38, -4))]),
    ])

    private static let greenMagentaRules = DarkroomRuleGroup([
        DarkroomRule(.predicate { lower, _ in LabDirectorTools.asksLessGreen(lower) && !LabDirectorTools.asksLessMagenta(lower) },
                     isColor: true, action: "less green / more magenta", reason: "Countered green bias by pulling G negative and balancing R/B.",
                     effects: [.zeroSum(.global, .magentaAxis(22))]),
        DarkroomRule(.predicate { lower, _ in LabDirectorTools.asksLessMagenta(lower) && !LabDirectorTools.asksLessGreen(lower) },
                     isColor: true, action: "less magenta / more green", reason: "Countered magenta bias by lifting G positive relative to R/B.",
                     effects: [.zeroSum(.global, .magentaAxis(-22))],
                     extra: { lower, context, intensity, acc in
                         if LabDirector.containsAny(lower, ["highlight", "sky", "skies", "cloud", "bright"]) || context.highlightCastG < -0.01 || !context.hasLivePreviewTelemetry {
                             acc.apply(.zeroSum(.highlight, .magentaAxis(-14)), intensity: intensity)
                             acc.record("cleaner highlights", reason: "Added positive green crossover in highlights to clear magenta spill.")
                         }
                     }),
    ])

    private static let redCyanRules = DarkroomRuleGroup([
        DarkroomRule(.phrasesExcluding(["less red", "reduce red", "more cyan", "add cyan", "too red"], excluding: ["cyan shadow", "cyan highlight"]),
                     isColor: true, action: "less red / more cyan", reason: "Shifted global balance toward cyan (-R/+G/+B).", effects: [.zeroSum(.global, .cyanAxis(18))]),
        DarkroomRule(.phrases(["more red", "less cyan", "reduce cyan", "too cyan"]),
                     isColor: true, action: "more red", reason: "Shifted global balance toward red (+R/-G/-B).", effects: [.zeroSum(.global, .cyanAxis(-18))]),
    ])

    private static let yellowRules = DarkroomRuleGroup([
        DarkroomRule(.phrases(["less yellow", "too yellow"]),
                     isColor: true, action: "less yellow", reason: "Pulled global yellow back (-R/-G/+B).", effects: [.zeroSum(.global, .yellowAxis(-18))]),
        DarkroomRule(.phrases(["more yellow", "add yellow"]),
                     isColor: true, action: "more yellow", reason: "Warmed global balance toward yellow (+R/+G/-B).", effects: [.zeroSum(.global, .yellowAxis(18))]),
    ])

    private static let liveCastRules = DarkroomRuleGroup([
        DarkroomRule(.predicate { lower, ctx in !ctx.isGrey && LabDirectorTools.asksNaturalRealLife(lower) && maxMeasuredCast(ctx) >= 0.015 },
                     isColor: true, action: "neutralized live cast", reason: "Countered measured live-preview color cast for a truer-to-life balance.",
                     extra: { _, context, intensity, acc in
                         func addZeroSumCast(_ zone: RGBZone, r: Double, g: Double, b: Double, scale: Double) {
                             let cr = Int((-r * scale).rounded()); let cg = Int((-g * scale).rounded()); let cb = Int((-b * scale).rounded())
                             let mean = Int((Double(cr + cg + cb) / 3.0).rounded())
                             let spec = RGBTripletSpec.spec(for: zone)
                             acc.deltas[keyPath: spec.deltasR] += cr - mean
                             acc.deltas[keyPath: spec.deltasG] += cg - mean
                             acc.deltas[keyPath: spec.deltasB] += cb - mean
                         }
                         addZeroSumCast(.global, r: context.medianCastR, g: context.medianCastG, b: context.medianCastB, scale: 700.0 * min(intensity, 1.8))
                         addZeroSumCast(.highlight, r: context.highlightCastR, g: context.highlightCastG, b: context.highlightCastB, scale: 500.0 * min(intensity, 1.6))
                     }),
    ])

    private static let shadowCrossoverRules = DarkroomRuleGroup([
        DarkroomRule(.phrases(["cyan shadows", "cyan shadow"]), isColor: true, action: "cyan shadows",
                     reason: "Introduced subtle cyan shadow crossover (-R/+G/+B in shadows).", effects: [.zeroSum(.shadow, .cyanAxis(10))]),
        DarkroomRule(.phrases(["teal shadows", "teal shadow"]), isColor: true, action: "teal shadows",
                     reason: "Introduced subtle teal shadow crossover.", effects: [.zeroSum(.shadow, .greenBlue(8, 14))]),
        DarkroomRule(.phrases(["cool shadows", "cool shadow", "blue shadows", "blue shadow"]), isColor: true, action: "cool shadows",
                     reason: "Shifted shadows slightly cooler (+B).", effects: [.zeroSum(.shadow, .redGreen(-14, -4))]),
        DarkroomRule(.phrases(["green shadows", "green shadow"]), isColor: true, action: "green shadows",
                     reason: "Shifted shadows slightly greener.", effects: [.zeroSum(.shadow, .magentaAxis(-10))]),
        DarkroomRule(.phrases(["warm shadows", "warm shadow", "golden shadows", "golden shadow"]), isColor: true, action: "warm shadows",
                     reason: "Warmed shadow crossover (+R/-B).", effects: [.zeroSum(.shadow, .redGreen(18, 2))]),
        DarkroomRule(.phrases(["magenta shadows", "magenta shadow"]), isColor: true, action: "magenta shadows",
                     reason: "Shifted shadows slightly magenta.", effects: [.zeroSum(.shadow, .magentaAxis(10))]),
    ])

    private static let highlightCrossoverRules = DarkroomRuleGroup([
        DarkroomRule(.phrases(["warm highlights", "warm highlight", "creamy highlights", "golden highlights"]), isColor: true, action: "warm highlights",
                     reason: "Warmed highlight crossover (+R/-B).", effects: [.zeroSum(.highlight, .redGreen(18, 2))]),
        DarkroomRule(.phrases(["cool highlights", "cool highlight", "blue highlights", "blue highlight"]), isColor: true, action: "cool highlights",
                     reason: "Cooled highlight crossover (+B).", effects: [.zeroSum(.highlight, .redGreen(-14, -4))]),
        DarkroomRule(.phrases(["cyan highlights", "cyan highlight"]), isColor: true, action: "cyan highlights",
                     reason: "Shifted highlight crossover toward cyan.", effects: [.zeroSum(.highlight, .cyanAxis(9))]),
        DarkroomRule(.phrases(["magenta highlights", "magenta highlight"]), isColor: true, action: "magenta highlights",
                     reason: "Shifted highlight crossover toward magenta.", effects: [.zeroSum(.highlight, .magentaAxis(10))]),
    ])

    private static let saturationRules = DarkroomRuleGroup([
        DarkroomRule(.phrases(["less saturated", "desaturat", "lower saturation", "reduce saturation", "muted", "pastel", "softer color", "calm color", "less vivid", "less color", "too saturated", "too vivid"]),
                     isColor: true, action: "lower saturation", reason: "Reduced color saturation for a gentler palette.", effects: [.saturationStep(-1)]),
        DarkroomRule(.phrases(["more saturated", "boost saturation", "higher saturation", "more vivid", "vibrant", "richer color", "more color", "vivid"]),
                     isColor: true, action: "higher saturation", reason: "Boosted color saturation for richer film density.", effects: [.saturationStep(1)]),
    ])

    private static let exposureRules = DarkroomRuleGroup(.allMatching, [
        DarkroomRule(.phrases(["brighter", "lighter", "open up", "raise exposure", "lift exposure", "bump exposure", "more exposure", "airier", "airy", "overexpose", "too dark", "too underexposed"]),
                     action: "brighter exposure", reason: "Lifted overall brightness/exposure.", effects: [.delta(\.brightness, 45)]),
        DarkroomRule(.phrases(["darker", "dimmer", "lower exposure", "pull down", "drop exposure", "less exposure", "underexpose", "too bright", "too overexposed"]),
                     action: "darker exposure", reason: "Lowered overall brightness/exposure.", effects: [.delta(\.brightness, -45)]),
    ])

    private static let contrastRules = DarkroomRuleGroup([
        DarkroomRule(.predicate { lower, _ in LabDirector.containsAny(lower, DarkroomKeywords.evenDepthPhrases) && !asksSofterContrast(lower) },
                     action: "even contrast & grounded blacks", reason: "Added balanced contrast and grounded darks/blacks for full dark-to-light depth.",
                     effects: [.delta(\.contrast, 30), .delta(\.darks, -20), .delta(\.blacks, -30)]),
        DarkroomRule(.predicate { lower, _ in asksSofterContrast(lower) && !asksPunchierContrast(lower) },
                     action: "softer contrast", reason: "Reduced contrast for a gentler tonal curve.", effects: [.delta(\.contrast, -45)]),
        DarkroomRule(.predicate { lower, _ in asksPunchierContrast(lower) },
                     action: "punchier contrast", reason: "Increased contrast for stronger midtone punch.", effects: [.delta(\.contrast, 45)]),
    ])

    private static let darksRules = DarkroomRuleGroup([
        DarkroomRule(.predicate { lower, _ in LabDirectorTools.asksOpenShadows(lower) && LabDirector.containsAny(lower, DarkroomKeywords.openShadowPhrases) },
                     action: "open shadows", reason: "Lifted darks to recover shadow detail.", effects: [.delta(\.darks, 45)]),
        DarkroomRule(.phrases(DarkroomKeywords.deeperShadowPhrases),
                     action: "deeper shadows", reason: "Deepened darks for heavier shadow weight.", effects: [.delta(\.darks, -45)]),
    ])

    private static let blacksRules = DarkroomRuleGroup([
        DarkroomRule(.phrases(DarkroomKeywords.deeperBlackPhrases),
                     action: "deeper blacks", reason: "Lowered black-point endpoint for richer D-max.", effects: [.delta(\.blacks, -45)]),
        DarkroomRule(.phrases(DarkroomKeywords.liftedBlackPhrases),
                     action: "lifted blacks", reason: "Raised black-point endpoint for an open/matte toe.", effects: [.delta(\.blacks, 45)]),
    ])

    private static let whitesRules = DarkroomRuleGroup([
        DarkroomRule(.phrases(["crisper whites", "crisp whites", "brighter whites", "cleaner whites", "lift whites", "lifted whites", "raise whites", "raised whites", "higher whites", "boost whites", "punchier whites", "pop whites"]),
                     action: "crisper whites", reason: "Raised white-point endpoint for cleaner, crisper peaks.", effects: [.delta(\.whites, 45)]),
        DarkroomRule(.phrases(["softer whites", "lower whites", "pull whites", "pulled whites", "mute whites", "roll off whites", "tame whites", "darker whites", "drop whites"]),
                     action: "softer whites", reason: "Pulled white-point endpoint down for gentler highlight peaks.", effects: [.delta(\.whites, -45)]),
    ])

    private static let lightsRules = DarkroomRuleGroup([
        DarkroomRule(.phrases(["protect highlights", "protected highlights", "save highlights", "recover highlights", "lower highlights", "tame highlights", "pull highlights", "softer highlights", "keep highlights", "roll off highlights", "soft shoulder", "creamy shoulder", "lower lights", "pull lights"]),
                     action: "protected highlights", reason: "Pulled lights down to protect highlight texture.", effects: [.delta(\.lights, -50)]),
        DarkroomRule(.phrases(["brighter highlights", "open highlights", "lift highlights", "lifted highlights", "boost lights", "raise lights", "raised lights", "brighter lights"]),
                     action: "lifted highlights", reason: "Raised lights to brighten upper tones.", effects: [.delta(\.lights, 45)]),
    ])

    // MARK: - Deterministic Rule-Based Darkroom Parser

    public static func parseDeterministicDirective(
        prompt: String,
        context: AutoGrade.RollContextPacket
    ) -> AutoGrade.DirectorRollDirective {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return AutoGrade.DirectorRollDirective(
                summary: "No instruction provided — keeping current grade.",
                usedAppleIntelligence: false,
                confidence: 1.0
            )
        }

        let lower = normalizePrompt(trimmed)
        let intensity = detectIntensity(lower)

        if containsAny(lower, resetPhrases) {
            return AutoGrade.DirectorRollDirective(
                summary: "Reset Lab Director adjustments to neutral baseline.",
                suggestedMoodMode: nil,
                suggestedBWGrade: nil,
                rationale: ["Matched reset instruction; returned zero deltas."],
                usedAppleIntelligence: false,
                confidence: 0.90
            )
        }

        var acc = RuleAccumulator()
        for group in darkroomRuleGroups {
            for rule in group.rules {
                guard rule.match.matches(lower, context: context) else { continue }
                if rule.isColor { acc.requestedColorChange = true }
                for effect in rule.effects { acc.apply(effect, intensity: intensity) }
                acc.record(rule.action, reason: rule.reason)
                rule.extra?(lower, context, intensity, &acc)
                if group.mode == .firstMatch { break }
            }
        }

        if context.isGrey && acc.requestedColorChange {
            // Insert first so it is never truncated by validateDirectiveOutput's rationale cap.
            acc.rationale.insert("Monochrome roll: ignored color/saturation shifts and kept all color deltas at zero.", at: 0)
        }

        let summary: String
        let confidence: Double
        if acc.matchedRules == 0 {
            summary = "No specific darkroom adjustment matched '\(trimmed)' — kept current grade."
            acc.rationale.append("Try instructions like 'warmer', 'punchier', 'open shadows', 'deeper blacks', 'crisper whites', or 'grade 3.5'.")
            confidence = 0.25
        } else {
            let joined = acc.actions.prefix(4).joined(separator: ", ")
            let suffix = acc.actions.count > 4 ? " (+\(acc.actions.count - 4) more)" : ""
            summary = "Applied \(joined)\(suffix)."
            confidence = min(0.88, 0.62 + 0.06 * Double(acc.matchedRules))
        }

        let rawOutput = DirectorDirectiveOutput(
            summary: summary,
            suggestedMoodMode: acc.suggestedMoodMode,
            suggestedBWGrade: acc.suggestedBWGrade,
            deltas: acc.deltas,
            rationale: acc.rationale,
            confidence: confidence
        )

        var validated = LabDirectorTools.validateDirectiveOutput(
            rawOutput,
            isGrey: context.isGrey,
            usedAppleIntelligence: false
        )
        if LabDirectorTools.asksRollWideScope(lower), context.frameCount > 0 {
            validated.targetFrameIndices = Array(0..<context.frameCount)
        }
        return validated
    }

    // MARK: - Helpers

    private static func addClamped(_ base: Int32, _ delta: Int, range: ClosedRange<Int32>) -> Int32 {
        let sum = Int(base) + delta
        return Int32(min(max(sum, Int(range.lowerBound)), Int(range.upperBound)))
    }

    private static func normalizePrompt(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func detectIntensity(_ lower: String) -> Double {
        if containsAny(lower, ["slightly", "subtle", "subtly", "a bit", "a touch", "a little", "tiny bit", "mildly", "gently"]) {
            return 0.6
        }
        if containsAny(lower, ["way stronger", "much stronger", "way too", "way more", "go harder", "dramatically", "extremely", "heavily", "a lot"]) {
            return 2.2
        }
        if containsAny(lower, ["much ", "very ", "way ", "stronger", "strongly", "really ", "super ", "harder", "more aggressive"]) {
            return 1.6
        }
        return 1.0
    }

    private static func containsAny(_ text: String, _ phrases: [String]) -> Bool {
        phrases.contains { text.contains($0) }
    }

    private static func containsWord(_ text: String, _ word: String) -> Bool {
        text.split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "." }
            .contains { $0 == word }
    }
}
