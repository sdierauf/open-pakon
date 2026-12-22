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

    // MARK: - Primary Entrypoint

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
                rationale: ["Enter a darkroom instruction such as 'warmer with open shadows' or 'frontier'."],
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
        let updated = applyDirective(directive, to: frameContext.currentAdjust, isGrey: framePacket.isGrey)
        return AutoGrade.DirectorFrameResult(
            frameIndex: frameContext.frameIndex,
            updatedAdjust: updated,
            appliedDelta: directive,
            summary: directive.summary,
            usedAppleIntelligence: false,
            confidence: directive.confidence
        )
    }

    // MARK: - Apply Directive

    public static func applyDirective(
        _ directive: AutoGrade.DirectorRollDirective,
        to adjust: Adjust,
        isGrey: Bool = false
    ) -> Adjust {
        var out = adjust
        if !isGrey {
            out.red = addClamped(out.red, directive.redDelta, range: DirectorDeltaLimits.appliedStandard)
            out.green = addClamped(out.green, directive.greenDelta, range: DirectorDeltaLimits.appliedStandard)
            out.blue = addClamped(out.blue, directive.blueDelta, range: DirectorDeltaLimits.appliedStandard)
            out.saturation = addClamped(out.saturation, directive.saturationDelta, range: DirectorDeltaLimits.appliedSaturation)
            out.highlightRed = addClamped(out.highlightRed, directive.highlightRedDelta, range: DirectorDeltaLimits.appliedStandard)
            out.highlightGreen = addClamped(out.highlightGreen, directive.highlightGreenDelta, range: DirectorDeltaLimits.appliedStandard)
            out.highlightBlue = addClamped(out.highlightBlue, directive.highlightBlueDelta, range: DirectorDeltaLimits.appliedStandard)
            out.shadowRed = addClamped(out.shadowRed, directive.shadowRedDelta, range: DirectorDeltaLimits.appliedStandard)
            out.shadowGreen = addClamped(out.shadowGreen, directive.shadowGreenDelta, range: DirectorDeltaLimits.appliedStandard)
            out.shadowBlue = addClamped(out.shadowBlue, directive.shadowBlueDelta, range: DirectorDeltaLimits.appliedStandard)
        }
        out.brightness = addClamped(out.brightness, directive.brightnessDelta, range: DirectorDeltaLimits.appliedStandard)
        out.contrast = addClamped(out.contrast, directive.contrastDelta, range: DirectorDeltaLimits.appliedStandard)
        out.lights = addClamped(out.lights, directive.lightsDelta, range: DirectorDeltaLimits.appliedStandard)
        out.darks = addClamped(out.darks, directive.darksDelta, range: DirectorDeltaLimits.appliedStandard)
        out.whites = addClamped(out.whites, directive.whitesDelta, range: DirectorDeltaLimits.appliedEndpoint)
        out.blacks = addClamped(out.blacks, directive.blacksDelta, range: DirectorDeltaLimits.appliedEndpoint)
        // Sharpness, tone, and labLook are intentionally preserved.
        return out
    }

    // MARK: - Apple Intelligence Path (macOS 27 FoundationModels)

    private static func directWithAppleIntelligence(
        prompt: String,
        context: AutoGrade.RollContextPacket,
        contactSheetImage: CGImage?
    ) async -> AutoGrade.DirectorRollDirective {
        let model = SystemLanguageModel.default
        let capabilities = model.capabilities
        let supportsVision = capabilities.contains(.vision)
        let supportsToolCalling = capabilities.contains(.toolCalling)
        let supportsReasoning = capabilities.contains(.reasoning)

        guard capabilities.contains(.guidedGeneration) else {
            return fallbackWithNote(
                prompt: prompt,
                context: context,
                note: "Guided generation unavailable; used deterministic darkroom parser."
            )
        }

        let tools: [any Tool] = supportsToolCalling
            ? [InspectRollStatsTool(context: context), LookupFlavorSpecTool()]
            : []

        // Always create a fresh LanguageModelSession per call.
        let session = LanguageModelSession(
            model: model,
            tools: tools,
            instructions: Instructions(masterPrinterInstructions(isGrey: context.isGrey, hasVision: supportsVision && contactSheetImage != nil))
        )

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
        Use nil for flavor, moodMode, or bwGrade when the user did not ask to change them.
        """

        let builtPrompt = Prompt {
            if let contactSheetImage, supportsVision {
                Attachment(contactSheetImage).label("roll_contact_sheet")
            }
            fullPromptText
        }

        let generationOptions = GenerationOptions(
            samplingMode: .greedy,
            temperature: nil,
            maximumResponseTokens: 1024,
            toolCallingMode: supportsToolCalling ? .allowed : .disallowed
        )

        let contextOptions = ContextOptions(
            includeSchemaInPrompt: true,
            reasoningLevel: supportsReasoning ? .light : nil
        )

        do {
            let response = try await session.respond(
                to: builtPrompt,
                generating: DirectorDirectiveOutput.self,
                options: generationOptions,
                contextOptions: contextOptions
            )
            let validated = LabDirectorTools.validateDirectiveOutput(
                response.content,
                isGrey: context.isGrey,
                usedAppleIntelligence: true
            )
            return LabDirectorTools.refineDirectiveForPrompt(
                validated,
                prompt: prompt,
                context: context
            )
        } catch let error as LanguageModelError {
            return fallbackWithNote(
                prompt: prompt,
                context: context,
                note: "Apple Intelligence fallback (\(describeLanguageModelError(error)))."
            )
        } catch {
            return fallbackWithNote(
                prompt: prompt,
                context: context,
                note: "Apple Intelligence fallback (\(error.localizedDescription))."
            )
        }
    }

    private static func masterPrinterInstructions(isGrey: Bool, hasVision: Bool) -> String {
        var lines = [
            "You are a master film darkroom and minilab colorist translating natural-language direction into precise, visible relative adjustments for OpenPakon.",
            "Scale: 10 units = 1.0 UI slider step. Leave unrelated sliders at 0 instead of copying one number across multiple sliders.",
            "Match the user's intensity literally: make subtle tweaks gentle, and make strong complaints ('way stronger', 'way too') clearly visible.",
            "EXACT SIGN CONVENTIONS: redDelta (+ = red/warmer, - = cyan/cooler), greenDelta (+ = green / REMOVES MAGENTA/PINK, - = magenta / removes green), blueDelta (+ = blue/cooler / removes yellow/warmth, - = yellow/warmer). Same signs apply to highlightRed/Green/BlueDelta and shadowRed/Green/BlueDelta.",
            "Keep RGB triplets near zero-sum so luminance does not jump unintentionally; only adjust brightnessDelta, lightsDelta, darksDelta, whitesDelta, blacksDelta, or contrastDelta when asked or when clipping/exposure clearly requires it.",
            "Aim for clean, even dark-to-light contrast with grounded blacks and crisp whites. Do NOT lift darksDelta or blacksDelta positive unless the user explicitly asks for open/lifted/matte shadows OR y02 <= 2 with high shadow clipping. Never flatten contrast by lifting darks while pulling lights down unless explicitly asked.",
            "Valid suggestedFlavor values: pakon, frontier, noritsu, nlp, carmencita, ecn2.",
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

    private static func formatContextSummary(_ context: AutoGrade.RollContextPacket) -> String {
        let stock = context.filmStockName ?? "Unknown stock"
        let iso = context.iso.map { "ISO \($0)" } ?? "ISO unknown"
        let kind = context.isGrey ? "B&W monochrome" : (context.isSlide ? "slide" : "color negative")
        let scenes = context.sceneSummaries.isEmpty ? "none" : context.sceneSummaries.prefix(6).joined(separator: ", ")
        let aesthetics = context.aestheticsAverage.map { String(format: "%.2f", $0) } ?? "n/a"
        let sourceTag = context.hasLivePreviewTelemetry ? "Live rendered frames" : "Pre-edit stats"
        let castDiag = context.isGrey ? "monochrome" : LabDirectorTools.describeLiveCast(context)
        let toneDiag = LabDirectorTools.describeLiveTone(context)
        var lines: [String] = [
            String(
                format: "%@: %d frames | %@ (%@) | %@ | flavor=%@ | mood=%@ | y02=%.1f | y25=%.1f | y50=%.1f | y98=%.1f | span=%.1f | hiClip=%.1f%% | shClip=%.1f%% | faces=%d | sessions=%d | aesthetics=%@",
                sourceTag,
                context.frameCount,
                stock,
                iso,
                kind,
                context.currentFlavor.rawValue,
                context.currentMoodMode.rawValue,
                context.medianY02,
                context.medianY25,
                context.medianY50,
                context.medianY98,
                context.medianSpan,
                context.highlightClipPct,
                context.shadowClipPct,
                context.faceFrameCount,
                context.sessionCount,
                aesthetics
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
        packet.medianY02 = fc.y02
        packet.medianY25 = fc.y25
        packet.medianY50 = fc.y50
        packet.medianY98 = fc.y98
        packet.medianSpan = fc.span
        packet.highlightClipPct = fc.hiClipPct
        packet.shadowClipPct = fc.shClipPct
        packet.medianCastR = fc.midCastR
        packet.medianCastG = fc.midCastG
        packet.medianCastB = fc.midCastB
        packet.highlightCastR = fc.hiCastR
        packet.highlightCastG = fc.hiCastG
        packet.highlightCastB = fc.hiCastB
        packet.shadowCastR = fc.shCastR
        packet.shadowCastG = fc.shCastG
        packet.shadowCastB = fc.shCastB
        packet.hasLivePreviewTelemetry = fc.hasLivePreviewTelemetry
        packet.currentAdjustSummary = LabDirectorTools.formatAdjustState(fc.currentAdjust)
        if let scene = fc.sceneSummary?.trimmingCharacters(in: .whitespacesAndNewlines), !scene.isEmpty {
            var scenes = packet.sceneSummaries.filter { $0 != scene }
            scenes.insert(scene, at: 0)
            packet.sceneSummaries = Array(scenes.prefix(6))
        }
        return packet
    }

    private static func directFrameWithAppleIntelligence(
        prompt: String,
        frameContext: AutoGrade.FrameDirectorContext,
        framePacket: AutoGrade.RollContextPacket,
        frameImage: CGImage?
    ) async -> AutoGrade.DirectorFrameResult {
        let model = SystemLanguageModel.default
        let capabilities = model.capabilities
        let supportsVision = capabilities.contains(.vision)
        let hasVisionImage = supportsVision && frameImage != nil

        guard capabilities.contains(.guidedGeneration) else {
            var directive = fallbackWithNote(
                prompt: prompt,
                context: framePacket,
                note: "Guided generation unavailable; used deterministic darkroom parser."
            )
            directive.targetFrameIndices = [frameContext.frameIndex]
            let updated = applyDirective(directive, to: frameContext.currentAdjust, isGrey: framePacket.isGrey)
            return AutoGrade.DirectorFrameResult(
                frameIndex: frameContext.frameIndex,
                updatedAdjust: updated,
                appliedDelta: directive,
                summary: directive.summary,
                usedAppleIntelligence: false,
                confidence: directive.confidence
            )
        }

        // Fast per-frame path: fresh session, no tool calls, compact token budget.
        let session = LanguageModelSession(
            model: model,
            tools: [],
            instructions: Instructions(perFramePrinterInstructions(isGrey: framePacket.isGrey, hasVision: hasVisionImage))
        )

        let promptText = formatFramePromptText(
            prompt: prompt,
            frameContext: frameContext,
            framePacket: framePacket
        )
        let builtPrompt = Prompt {
            if let frameImage, supportsVision {
                Attachment(frameImage).label("frame_\(frameContext.frameNumber)")
            }
            promptText
        }

        let generationOptions = GenerationOptions(
            samplingMode: .greedy,
            temperature: nil,
            maximumResponseTokens: 320,
            toolCallingMode: .disallowed
        )

        let contextOptions = ContextOptions(
            includeSchemaInPrompt: true,
            reasoningLevel: nil
        )

        do {
            let response = try await session.respond(
                to: builtPrompt,
                generating: FrameDirectiveOutput.self,
                options: generationOptions,
                contextOptions: contextOptions
            )
            let validated = LabDirectorTools.validateDirectiveOutput(
                response.content.toDirectiveOutput(),
                isGrey: framePacket.isGrey,
                usedAppleIntelligence: true
            )
            var refined = LabDirectorTools.refineDirectiveForPrompt(
                validated,
                prompt: prompt,
                context: framePacket
            )
            refined.targetFrameIndices = [frameContext.frameIndex]
            let updated = applyDirective(refined, to: frameContext.currentAdjust, isGrey: framePacket.isGrey)
            return AutoGrade.DirectorFrameResult(
                frameIndex: frameContext.frameIndex,
                updatedAdjust: updated,
                appliedDelta: refined,
                summary: refined.summary,
                usedAppleIntelligence: true,
                confidence: refined.confidence
            )
        } catch let error as LanguageModelError {
            var directive = fallbackWithNote(
                prompt: prompt,
                context: framePacket,
                note: "Apple Intelligence fallback (\(describeLanguageModelError(error)))."
            )
            directive.targetFrameIndices = [frameContext.frameIndex]
            let updated = applyDirective(directive, to: frameContext.currentAdjust, isGrey: framePacket.isGrey)
            return AutoGrade.DirectorFrameResult(
                frameIndex: frameContext.frameIndex,
                updatedAdjust: updated,
                appliedDelta: directive,
                summary: directive.summary,
                usedAppleIntelligence: false,
                confidence: directive.confidence
            )
        } catch {
            var directive = fallbackWithNote(
                prompt: prompt,
                context: framePacket,
                note: "Apple Intelligence fallback (\(error.localizedDescription))."
            )
            directive.targetFrameIndices = [frameContext.frameIndex]
            let updated = applyDirective(directive, to: frameContext.currentAdjust, isGrey: framePacket.isGrey)
            return AutoGrade.DirectorFrameResult(
                frameIndex: frameContext.frameIndex,
                updatedAdjust: updated,
                appliedDelta: directive,
                summary: directive.summary,
                usedAppleIntelligence: false,
                confidence: directive.confidence
            )
        }
    }

    private static func perFramePrinterInstructions(isGrey: Bool, hasVision: Bool) -> String {
        var lines = [
            "You are a master film darkroom colorist grading ONE specific frame at a time.",
            "Return relative integer deltas across the 16 controls where 0 = keep current value unchanged.",
            "Only adjust controls needed for THIS frame and the user's instruction; leave unrelated tone sliders at 0.",
            "Do NOT repeat the same number across unrelated controls.",
            "EXACT SIGN CONVENTIONS: redDelta (+ adds red/warmer, - adds cyan/cooler), greenDelta (+ adds green and removes magenta/pink, - adds magenta and removes green), blueDelta (+ adds blue/cooler and removes yellow/warm, - adds yellow/warmer). Same signs apply to highlightRed/Green/BlueDelta and shadowRed/Green/BlueDelta.",
            "Keep RGB triplets near zero-sum so luminance does not shift unintentionally.",
            "Aim for clean, even dark-to-light contrast with grounded blacks and crisp whites. Do NOT lift darksDelta or blacksDelta positive unless the user explicitly asks for open/lifted/matte shadows OR y02 <= 2 with high shadow clipping. Never flatten contrast by lifting darks while pulling lights down unless explicitly asked."
        ]
        if isGrey {
            lines.append("Monochrome B&W frame: ALL color and saturation deltas MUST be 0.")
        }
        if hasVision {
            lines.append("Examine the attached rendered image of THIS frame and tailor your correction to its actual visible color casts, washed-out/lifted blacks, flat contrast, or blown highlights.")
        }
        return lines.joined(separator: " ")
    }

    private static func formatFramePromptText(
        prompt: String,
        frameContext: AutoGrade.FrameDirectorContext,
        framePacket: AutoGrade.RollContextPacket
    ) -> String {
        let stock = framePacket.filmStockName ?? "Unknown stock"
        let kind = framePacket.isGrey ? "B&W monochrome" : (framePacket.isSlide ? "slide" : "color negative")
        let sourceTag = frameContext.hasLivePreviewTelemetry ? "live preview" : "pre-edit stats"
        let toneDiag = LabDirectorTools.describeLiveTone(framePacket)
        var lines: [String] = [
            "Frame #\(frameContext.frameNumber) (\(frameContext.positionInBatch)/\(frameContext.totalTargets)) | \(stock) | \(kind) | flavor=\(framePacket.currentFlavor.rawValue) | mood=\(framePacket.currentMoodMode.rawValue)",
            String(
                format: "This frame (%@): y02=%.1f, y25=%.1f, y50=%.1f, y98=%.1f, span=%.1f, hiClip=%.1f%%, shClip=%.1f%%",
                sourceTag,
                frameContext.y02,
                frameContext.y25,
                frameContext.y50,
                frameContext.y98,
                frameContext.span,
                frameContext.hiClipPct,
                frameContext.shClipPct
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
        lines.append("Return concise note and integer deltas for THIS frame only. Set 0 = keep current for every unrelated control. Use nil for flavor, moodMode, and bwGrade unless requested.")
        return lines.joined(separator: "\n")
    }

    private static func describeLanguageModelError(_ error: LanguageModelError) -> String {
        switch error {
        case .contextSizeExceeded:
            return "context size exceeded"
        case .rateLimited:
            return "rate limited"
        case .guardrailViolation:
            return "guardrail violation"
        case .refusal:
            return "model refusal"
        case .unsupportedCapability:
            return "unsupported capability"
        case .unsupportedTranscriptContent:
            return "unsupported transcript content"
        case .unsupportedGenerationGuide:
            return "unsupported generation guide"
        case .unsupportedLanguageOrLocale:
            return "unsupported language or locale"
        case .timeout:
            return "timed out"
        @unknown default:
            return "language model error"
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
        func scaled(_ base: Double) -> Int {
            Int((base * intensity).rounded())
        }

        if containsAny(lower, ["reset", "clear grade", "clear tweaks", "default grade", "undo director", "start over"]) {
            return AutoGrade.DirectorRollDirective(
                summary: "Reset Lab Director adjustments to neutral baseline.",
                suggestedFlavor: nil,
                suggestedMoodMode: nil,
                suggestedBWGrade: nil,
                rationale: ["Matched reset instruction; returned zero deltas."],
                usedAppleIntelligence: false,
                confidence: 0.90
            )
        }

        var suggestedFlavor: String?
        var suggestedMoodMode: String?
        var suggestedBWGrade: String?

        var red = 0
        var green = 0
        var blue = 0
        var brightness = 0
        var contrast = 0
        var saturation = 0
        var lights = 0
        var darks = 0
        var whites = 0
        var blacks = 0
        var hiRed = 0
        var hiGreen = 0
        var hiBlue = 0
        var shRed = 0
        var shGreen = 0
        var shBlue = 0

        var actions: [String] = []
        var rationale: [String] = []
        var requestedColorChange = false
        var matchedRules = 0

        func record(_ action: String, reason: String) {
            actions.append(action)
            rationale.append(reason)
            matchedRules += 1
        }

        // --- Flavors ---
        if containsAny(lower, ["frontier", "sp-3000", "sp3000", "fuji lab"]) {
            suggestedFlavor = AutoGrade.Flavor.frontier.rawValue
            record("Frontier flavor", reason: "Switched flavor to Fuji SP-3000 Frontier look.")
        } else if containsAny(lower, ["noritsu", "hs-1800", "hs1800"]) {
            suggestedFlavor = AutoGrade.Flavor.noritsu.rawValue
            record("Noritsu flavor", reason: "Switched flavor to Noritsu HS-1800 open-shadow look.")
        } else if containsAny(lower, ["pakon"]) {
            suggestedFlavor = AutoGrade.Flavor.pakon.rawValue
            record("Pakon flavor", reason: "Switched flavor to Pakon clean modern lab look.")
        } else if containsAny(lower, ["nlp", "negative lab"]) {
            suggestedFlavor = AutoGrade.Flavor.nlp.rawValue
            record("NLP flavor", reason: "Switched flavor to Negative Lab Pro crisp stretch.")
        } else if containsAny(lower, ["carmencita"]) {
            suggestedFlavor = AutoGrade.Flavor.carmencita.rawValue
            record("Carmencita flavor", reason: "Switched flavor to Carmencita luminous editorial warmth.")
        } else if containsAny(lower, ["ecn-2", "ecn2", "cinema", "cinematic", "motion picture", "vision3"]) {
            suggestedFlavor = AutoGrade.Flavor.ecn2.rawValue
            record("ECN-2 flavor", reason: "Switched flavor to ECN-2 Cinema soft-shoulder look.")
        }

        // --- Mood Mode ---
        if containsAny(lower, ["preserve mood", "keep mood", "moody", "keep warmth", "keep lighting", "keep ambient", "keep the mood"]) {
            suggestedMoodMode = AutoGrade.MoodMode.preserveMood.rawValue
            record("preserve mood", reason: "Set mood mode to Preserve Mood to retain scene illuminant character.")
        } else if containsAny(lower, ["exact match", "lock wb", "lock white balance"]) {
            suggestedMoodMode = AutoGrade.MoodMode.exactMatch.rawValue
            record("exact match WB", reason: "Set mood mode to Exact Match.")
        } else if containsAny(lower, ["neutral wb", "neutral white", "clean wb", "neutralize"]) || containsWord(lower, "neutral") {
            suggestedMoodMode = AutoGrade.MoodMode.neutral.rawValue
            record("neutral mood", reason: "Set mood mode to Neutral for full illuminant correction.")
        }

        // --- B&W Grades ---
        if containsAny(lower, ["grade 1.5", "1.5 grade", "soft grade", "grade soft"]) {
            suggestedBWGrade = BWGrade.soft15.rawValue
            contrast += scaled(-25)
            record("Grade 1.5 Soft", reason: "Selected B&W Grade 1.5 Soft paper curve.")
        } else if containsAny(lower, ["grade 2.5", "2.5 grade", "classic grade"]) {
            suggestedBWGrade = BWGrade.classic25.rawValue
            record("Grade 2.5 Classic", reason: "Selected B&W Grade 2.5 Classic paper curve.")
        } else if containsAny(lower, ["grade 3.5", "3.5 grade", "punch grade", "hard grade"]) {
            suggestedBWGrade = BWGrade.punch35.rawValue
            contrast += scaled(35)
            record("Grade 3.5 Punch", reason: "Selected B&W Grade 3.5 Punch paper curve with stronger contrast.")
        } else if containsAny(lower, ["high key", "high-key"]) {
            suggestedBWGrade = BWGrade.highKey.rawValue
            brightness += scaled(40)
            whites += scaled(25)
            contrast += scaled(-20)
            record("High Key grade", reason: "Selected High Key grade with lifted midtones and luminous whites.")
        } else if containsAny(lower, ["selenium", "split tone", "split-tone"]) {
            suggestedBWGrade = BWGrade.seleniumSplit.rawValue
            record("Selenium Split grade", reason: "Selected Selenium Split monochrome toning profile.")
        }

        // --- Global Color Balance --- (exact zero-sum at all intensities, handles "too <X>" complaints)
        let wantsWarmer = LabDirectorTools.asksWarmer(lower)
        let wantsCooler = LabDirectorTools.asksCooler(lower)
        if wantsWarmer && !wantsCooler {
            requestedColorChange = true
            let dr = scaled(34)
            let dg = scaled(6)
            red += dr
            green += dg
            blue -= (dr + dg)
            record("warmer balance", reason: "Shifted global balance warmer (+R/-B).")
        } else if wantsCooler && !wantsWarmer {
            requestedColorChange = true
            let dr = scaled(-38)
            let dg = scaled(-4)
            red += dr
            green += dg
            blue -= (dr + dg)
            record("cooler balance", reason: "Shifted global balance cooler (-R/+B).")
        }

        let asksLessGreen = LabDirectorTools.asksLessGreen(lower)
        let asksLessMagenta = LabDirectorTools.asksLessMagenta(lower)
        if asksLessGreen && !asksLessMagenta {
            requestedColorChange = true
            let dr = scaled(22)
            red += dr
            green -= dr * 2
            blue += dr
            record("less green / more magenta", reason: "Countered green bias by pulling G negative and balancing R/B.")
        } else if asksLessMagenta && !asksLessGreen {
            requestedColorChange = true
            let dr = scaled(-22)
            red += dr
            green -= dr * 2
            blue += dr
            record("less magenta / more green", reason: "Countered magenta bias by lifting G positive relative to R/B.")
            let mentionsHighlights = containsAny(lower, ["highlight", "sky", "skies", "cloud", "bright"])
            if mentionsHighlights || context.highlightCastG < -0.01 || !context.hasLivePreviewTelemetry {
                let hd = scaled(-14)
                hiRed += hd
                hiGreen -= hd * 2
                hiBlue += hd
                record("cleaner highlights", reason: "Added positive green crossover in highlights to clear magenta spill.")
            }
        }

        if containsAny(lower, ["less red", "reduce red", "more cyan", "add cyan", "too red"]) && !containsAny(lower, ["cyan shadow", "cyan highlight"]) {
            requestedColorChange = true
            let dg = scaled(18)
            red -= dg * 2
            green += dg
            blue += dg
            record("less red / more cyan", reason: "Shifted global balance toward cyan (-R/+G/+B).")
        } else if containsAny(lower, ["more red", "less cyan", "reduce cyan", "too cyan"]) {
            requestedColorChange = true
            let dg = scaled(-18)
            red -= dg * 2
            green += dg
            blue += dg
            record("more red", reason: "Shifted global balance toward red (+R/-G/-B).")
        }

        if containsAny(lower, ["more yellow", "add yellow", "less yellow", "too yellow"]) {
            requestedColorChange = true
            if containsAny(lower, ["less yellow", "too yellow"]) {
                let d = scaled(-18)
                red += d
                green += d
                blue -= d * 2
                record("less yellow", reason: "Pulled global yellow back (-R/-G/+B).")
            } else {
                let d = scaled(18)
                red += d
                green += d
                blue -= d * 2
                record("more yellow", reason: "Warmed global balance toward yellow (+R/+G/-B).")
            }
        }

        // --- Live Cast Neutralization for "real life" / "natural" / "look at the frames" ---
        if !context.isGrey && LabDirectorTools.asksNaturalRealLife(lower) {
            let maxMeasuredCast = max(
                abs(context.medianCastR), abs(context.medianCastG), abs(context.medianCastB),
                max(abs(context.highlightCastR), max(abs(context.highlightCastG), abs(context.highlightCastB)))
            )
            if maxMeasuredCast >= 0.015 {
                requestedColorChange = true
                let castScale = 700.0 * min(intensity, 1.8)
                let mr = Int((-context.medianCastR * castScale).rounded())
                let mg = Int((-context.medianCastG * castScale).rounded())
                let mb = Int((-context.medianCastB * castScale).rounded())
                let mMean = Int((Double(mr + mg + mb) / 3.0).rounded())
                red += mr - mMean
                green += mg - mMean
                blue += mb - mMean

                let hScale = 500.0 * min(intensity, 1.6)
                let hr = Int((-context.highlightCastR * hScale).rounded())
                let hg = Int((-context.highlightCastG * hScale).rounded())
                let hb = Int((-context.highlightCastB * hScale).rounded())
                let hMean = Int((Double(hr + hg + hb) / 3.0).rounded())
                hiRed += hr - hMean
                hiGreen += hg - hMean
                hiBlue += hb - hMean
                record("neutralized live cast", reason: "Countered measured live-preview color cast for a truer-to-life balance.")
            }
        }

        // --- Crossover (Shadows & Highlights) --- (exact zero-sum)
        if containsAny(lower, ["cyan shadows", "cyan shadow"]) {
            requestedColorChange = true
            let d = scaled(10)
            shRed -= d * 2
            shGreen += d
            shBlue += d
            record("cyan shadows", reason: "Introduced subtle cyan shadow crossover (-R/+G/+B in shadows).")
        } else if containsAny(lower, ["teal shadows", "teal shadow"]) {
            requestedColorChange = true
            let dg = scaled(8)
            let db = scaled(14)
            shRed -= (dg + db)
            shGreen += dg
            shBlue += db
            record("teal shadows", reason: "Introduced subtle teal shadow crossover.")
        } else if containsAny(lower, ["cool shadows", "cool shadow", "blue shadows", "blue shadow"]) {
            requestedColorChange = true
            let dr = scaled(-14)
            let dg = scaled(-4)
            shRed += dr
            shGreen += dg
            shBlue -= (dr + dg)
            record("cool shadows", reason: "Shifted shadows slightly cooler (+B).")
        } else if containsAny(lower, ["green shadows", "green shadow"]) {
            requestedColorChange = true
            let d = scaled(-10)
            shRed += d
            shGreen -= d * 2
            shBlue += d
            record("green shadows", reason: "Shifted shadows slightly greener.")
        } else if containsAny(lower, ["warm shadows", "warm shadow", "golden shadows", "golden shadow"]) {
            requestedColorChange = true
            let dr = scaled(18)
            let dg = scaled(2)
            shRed += dr
            shGreen += dg
            shBlue -= (dr + dg)
            record("warm shadows", reason: "Warmed shadow crossover (+R/-B).")
        } else if containsAny(lower, ["magenta shadows", "magenta shadow"]) {
            requestedColorChange = true
            let d = scaled(10)
            shRed += d
            shGreen -= d * 2
            shBlue += d
            record("magenta shadows", reason: "Shifted shadows slightly magenta.")
        }

        if containsAny(lower, ["warm highlights", "warm highlight", "creamy highlights", "golden highlights"]) {
            requestedColorChange = true
            let dr = scaled(18)
            let dg = scaled(2)
            hiRed += dr
            hiGreen += dg
            hiBlue -= (dr + dg)
            record("warm highlights", reason: "Warmed highlight crossover (+R/-B).")
        } else if containsAny(lower, ["cool highlights", "cool highlight", "blue highlights", "blue highlight"]) {
            requestedColorChange = true
            let dr = scaled(-14)
            let dg = scaled(-4)
            hiRed += dr
            hiGreen += dg
            hiBlue -= (dr + dg)
            record("cool highlights", reason: "Cooled highlight crossover (+B).")
        } else if containsAny(lower, ["cyan highlights", "cyan highlight"]) {
            requestedColorChange = true
            let d = scaled(9)
            hiRed -= d * 2
            hiGreen += d
            hiBlue += d
            record("cyan highlights", reason: "Shifted highlight crossover toward cyan.")
        } else if containsAny(lower, ["magenta highlights", "magenta highlight"]) {
            requestedColorChange = true
            let d = scaled(10)
            hiRed += d
            hiGreen -= d * 2
            hiBlue += d
            record("magenta highlights", reason: "Shifted highlight crossover toward magenta.")
        }

        // --- Saturation ---
        let asksDesat = containsAny(lower, ["less saturated", "desaturat", "lower saturation", "reduce saturation", "muted", "pastel", "softer color", "calm color", "less vivid", "less color", "too saturated", "too vivid"])
        let asksSat = containsAny(lower, ["more saturated", "boost saturation", "higher saturation", "more vivid", "vibrant", "richer color", "more color", "vivid"])
        if asksDesat {
            requestedColorChange = true
            saturation += intensity >= 1.3 ? -2 : -1
            record("lower saturation", reason: "Reduced color saturation for a gentler palette.")
        } else if asksSat {
            requestedColorChange = true
            saturation += intensity >= 1.3 ? 2 : 1
            record("higher saturation", reason: "Boosted color saturation for richer film density.")
        }

        // --- Brightness / Exposure ---
        if containsAny(lower, ["brighter", "lighter", "open up", "raise exposure", "lift exposure", "bump exposure", "more exposure", "airier", "airy", "overexpose", "too dark", "too underexposed"]) {
            brightness += scaled(45)
            record("brighter exposure", reason: "Lifted overall brightness/exposure.")
        }
        if containsAny(lower, ["darker", "dimmer", "lower exposure", "pull down", "drop exposure", "less exposure", "underexpose", "too bright", "too overexposed"]) {
            brightness += scaled(-45)
            record("darker exposure", reason: "Lowered overall brightness/exposure.")
        }

        // --- Contrast ---
        let asksEvenDepth = containsAny(lower, ["even contrast", "balanced contrast", "crisp contrast", "full dynamic range", "more depth", "washed out", "milky shadows", "too lifted", "fix lifted shadows"])
        let asksSofter = containsAny(lower, ["less contrast", "lower contrast", "reduce contrast", "softer", "flatter", "gentler", "low contrast", "too contrasty", "too harsh"]) || containsWord(lower, "flat") || containsWord(lower, "soft")
        let asksPunchier = containsAny(lower, ["punchier", "more contrast", "higher contrast", "boost contrast", "raise contrast", "snappier", "contrastier", "dramatic", "crunchy", "too flat", "too washed out"]) || containsWord(lower, "punchy")
        if asksEvenDepth && !asksSofter {
            contrast += scaled(30)
            darks += scaled(-20)
            blacks += scaled(-30)
            record("even contrast & grounded blacks", reason: "Added balanced contrast and grounded darks/blacks for full dark-to-light depth.")
        } else if asksSofter && !asksPunchier {
            contrast += scaled(-45)
            record("softer contrast", reason: "Reduced contrast for a gentler tonal curve.")
        } else if asksPunchier {
            contrast += scaled(45)
            record("punchier contrast", reason: "Increased contrast for stronger midtone punch.")
        }

        // --- Darks / Shadows ---
        if LabDirectorTools.asksOpenShadows(lower) && containsAny(lower, ["open shadows", "open the shadows", "opened shadows", "lift shadows", "lift the shadows", "lifted shadows", "brighter shadows", "more shadow detail", "shadow detail", "recover shadows", "open darks", "lift darks", "lifted darks", "brighter darks", "raise shadows", "raised shadows"]) {
            darks += scaled(45)
            record("open shadows", reason: "Lifted darks to recover shadow detail.")
        } else if containsAny(lower, ["deeper shadows", "darker shadows", "crush shadows", "crushed shadows", "richer shadows", "darker darks", "drop shadows", "lower darks"]) {
            darks += scaled(-45)
            record("deeper shadows", reason: "Deepened darks for heavier shadow weight.")
        }

        // --- Blacks Endpoint ---
        if containsAny(lower, ["deeper blacks", "darker blacks", "richer blacks", "crushed blacks", "crush blacks", "lower blacks", "anchor blacks", "inky blacks", "blacker", "punchier blacks"]) {
            blacks += scaled(-45)
            record("deeper blacks", reason: "Lowered black-point endpoint for richer D-max.")
        } else if containsAny(lower, ["lift blacks", "lifted blacks", "faded blacks", "milky blacks", "open blacks", "matte blacks", "softer blacks", "raised blacks", "raise blacks"]) {
            blacks += scaled(45)
            record("lifted blacks", reason: "Raised black-point endpoint for an open/matte toe.")
        }

        // --- Whites Endpoint ---
        if containsAny(lower, ["crisper whites", "crisp whites", "brighter whites", "cleaner whites", "lift whites", "lifted whites", "raise whites", "raised whites", "higher whites", "boost whites", "punchier whites", "pop whites"]) {
            whites += scaled(45)
            record("crisper whites", reason: "Raised white-point endpoint for cleaner, crisper peaks.")
        } else if containsAny(lower, ["softer whites", "lower whites", "pull whites", "pulled whites", "mute whites", "roll off whites", "tame whites", "darker whites", "drop whites"]) {
            whites += scaled(-45)
            record("softer whites", reason: "Pulled white-point endpoint down for gentler highlight peaks.")
        }

        // --- Lights / Highlights ---
        if containsAny(lower, ["protect highlights", "protected highlights", "save highlights", "recover highlights", "lower highlights", "tame highlights", "pull highlights", "softer highlights", "keep highlights", "roll off highlights", "soft shoulder", "creamy shoulder", "lower lights", "pull lights"]) {
            lights += scaled(-50)
            record("protected highlights", reason: "Pulled lights down to protect highlight texture.")
        } else if containsAny(lower, ["brighter highlights", "open highlights", "lift highlights", "lifted highlights", "boost lights", "raise lights", "raised lights", "brighter lights"]) {
            lights += scaled(45)
            record("lifted highlights", reason: "Raised lights to brighten upper tones.")
        }

        if context.isGrey && requestedColorChange {
            // Insert first so it is never truncated by validateDirectiveOutput's rationale cap.
            rationale.insert("Monochrome roll: ignored color/saturation shifts and kept all color deltas at zero.", at: 0)
        }

        let summary: String
        let confidence: Double
        if matchedRules == 0 {
            summary = "No specific darkroom adjustment matched '\(trimmed)' — kept current grade."
            rationale.append("Try instructions like 'warmer', 'punchier', 'open shadows', 'deeper blacks', 'crisper whites', 'frontier', or 'grade 3.5'.")
            confidence = 0.25
        } else {
            let joined = actions.prefix(4).joined(separator: ", ")
            let suffix = actions.count > 4 ? " (+\(actions.count - 4) more)" : ""
            summary = "Applied \(joined)\(suffix)."
            confidence = min(0.88, 0.62 + 0.06 * Double(matchedRules))
        }

        let rawOutput = DirectorDirectiveOutput(
            summary: summary,
            suggestedFlavor: suggestedFlavor,
            suggestedMoodMode: suggestedMoodMode,
            suggestedBWGrade: suggestedBWGrade,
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
            rationale: rationale,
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
        let clamped = min(max(sum, Int(range.lowerBound)), Int(range.upperBound))
        return Int32(clamped)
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
        for phrase in phrases where text.contains(phrase) {
            return true
        }
        return false
    }

    private static func containsWord(_ text: String, _ word: String) -> Bool {
        let tokens = text.split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "." }
        return tokens.contains { $0 == word }
    }
}
