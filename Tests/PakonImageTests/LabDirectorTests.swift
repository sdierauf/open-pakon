import Foundation
import CoreGraphics
import Testing
@testable import PakonImageAutoGrade
@testable import PakonImageCore
@testable import PakonImageLabDirector

@Suite("Lab Director")
struct LabDirectorTests {
    private func sampleColorContext() -> AutoGrade.RollContextPacket {
        AutoGrade.RollContextPacket(
            frameCount: 36,
            filmStockName: "Kodak Portra 400",
            iso: 400,
            isGrey: false,
            isSlide: false,
            currentMoodMode: .natural,
            medianY50: 132,
            medianSpan: 214,
            medianCastR: -0.02,
            medianCastG: 0.03,
            medianCastB: -0.01,
            faceFrameCount: 9,
            sessionCount: 3,
            sceneSummaries: ["portrait", "outdoor", "daylight"],
            aestheticsAverage: 0.72
        )
    }

    private func sampleGreyContext() -> AutoGrade.RollContextPacket {
        AutoGrade.RollContextPacket(
            frameCount: 36,
            filmStockName: "Ilford HP5 Plus",
            iso: 400,
            isGrey: true,
            isSlide: false,
            currentMoodMode: .neutral,
            medianY50: 124,
            medianSpan: 205,
            faceFrameCount: 4,
            sessionCount: 2,
            sceneSummaries: ["street", "architecture"]
        )
    }

    @Test func availabilityNeverThrowsAndReportsExplicitState() {
        let status = LabDirector.availability()
        switch status {
        case .available:
            #expect(status.isAvailable)
        case .unavailable(let reason):
            #expect(!status.isAvailable)
            #expect(!reason.isEmpty)
        }
    }

    @Test func deterministicWarmAndCoolParsing() {
        let ctx = sampleColorContext()
        let warm = LabDirector.parseDeterministicDirective(prompt: "make this warmer", context: ctx)
        #expect(warm.redDelta > 0)
        #expect(warm.blueDelta < 0)
        #expect(warm.redDelta + warm.greenDelta + warm.blueDelta == 0)
        #expect(!warm.usedAppleIntelligence)
        #expect(warm.confidence > 0.5)

        let cool = LabDirector.parseDeterministicDirective(prompt: "a bit cooler please", context: ctx)
        #expect(cool.redDelta < 0)
        #expect(cool.blueDelta > 0)
        #expect(cool.redDelta + cool.greenDelta + cool.blueDelta == 0)
        #expect(abs(cool.blueDelta) < abs(warm.blueDelta))
    }

    @Test func deterministicTintAndCrossoverParsing() {
        let ctx = sampleColorContext()
        let lessGreen = LabDirector.parseDeterministicDirective(prompt: "less green and more magenta", context: ctx)
        #expect(lessGreen.greenDelta < 0)
        #expect(lessGreen.redDelta > 0)
        #expect(lessGreen.blueDelta > 0)

        let cyanSh = LabDirector.parseDeterministicDirective(prompt: "cyan shadows with warm highlights", context: ctx)
        #expect(cyanSh.shadowRedDelta < 0)
        #expect(cyanSh.shadowGreenDelta > 0)
        #expect(cyanSh.shadowBlueDelta > 0)
        #expect(cyanSh.highlightRedDelta > 0)
        #expect(cyanSh.highlightBlueDelta < 0)
    }

    @Test func deterministicToneAndEndpointParsing() {
        let ctx = sampleColorContext()
        let punch = LabDirector.parseDeterministicDirective(
            prompt: "punchier, brighter, open shadows, deeper blacks, crisper whites, protect highlights",
            context: ctx
        )
        #expect(punch.contrastDelta > 0)
        #expect(punch.brightnessDelta > 0)
        #expect(punch.darksDelta > 0)
        #expect(punch.blacksDelta < 0)
        #expect(punch.whitesDelta > 0)
        #expect(punch.lightsDelta < 0)

        let soft = LabDirector.parseDeterministicDirective(
            prompt: "softer flatter darker with lifted blacks and softer whites",
            context: ctx
        )
        #expect(soft.contrastDelta < 0)
        #expect(soft.brightnessDelta < 0)
        #expect(soft.blacksDelta > 0)
        #expect(soft.whitesDelta < 0)
    }

    @Test func deterministicMoodAndBWGradeParsing() {
        let ctx = sampleColorContext()
        #expect(LabDirector.parseDeterministicDirective(prompt: "keep it moody", context: ctx).suggestedMoodMode == .preserveMood)
        #expect(LabDirector.parseDeterministicDirective(prompt: "preserve mood", context: ctx).suggestedMoodMode == .preserveMood)
        #expect(LabDirector.parseDeterministicDirective(prompt: "neutral wb", context: ctx).suggestedMoodMode == .neutral)

        let bw = sampleGreyContext()
        let g35 = LabDirector.parseDeterministicDirective(prompt: "grade 3.5", context: bw)
        #expect(g35.suggestedBWGrade == .punch35)
        #expect(g35.contrastDelta > 0)

        let se = LabDirector.parseDeterministicDirective(prompt: "selenium split", context: bw)
        #expect(se.suggestedBWGrade == .seleniumSplit)

        let hk = LabDirector.parseDeterministicDirective(prompt: "high key", context: bw)
        #expect(hk.suggestedBWGrade == .highKey)
        #expect(hk.brightnessDelta > 0)
        #expect(hk.whitesDelta > 0)
    }

    @Test func greyRollZeroesAllColorDeltas() {
        let bw = sampleGreyContext()
        let directive = LabDirector.parseDeterministicDirective(
            prompt: "warmer, less green, cyan shadows, warm highlights, more saturated, punchier, deeper blacks, crisper whites",
            context: bw
        )
        #expect(directive.redDelta == 0)
        #expect(directive.greenDelta == 0)
        #expect(directive.blueDelta == 0)
        #expect(directive.saturationDelta == 0)
        #expect(directive.highlightRedDelta == 0)
        #expect(directive.highlightGreenDelta == 0)
        #expect(directive.highlightBlueDelta == 0)
        #expect(directive.shadowRedDelta == 0)
        #expect(directive.shadowGreenDelta == 0)
        #expect(directive.shadowBlueDelta == 0)
        #expect(directive.contrastDelta > 0)
        #expect(directive.blacksDelta < 0)
        #expect(directive.whitesDelta > 0)
        #expect(directive.rationale.contains { $0.localizedCaseInsensitiveContains("monochrome") })
    }

    @Test func resetInstructionReturnsZeroDeltas() {
        let reset = LabDirector.parseDeterministicDirective(prompt: "reset", context: sampleColorContext())
        #expect(reset.redDelta == 0)
        #expect(reset.contrastDelta == 0)
        #expect(reset.whitesDelta == 0)
        #expect(reset.blacksDelta == 0)
        #expect(reset.confidence >= 0.85)
    }

    @Test func validateDirectiveOutputClampsOutOfRangeAndInvalidEnums() {
        let wild = DirectorDirectiveOutput(
            summary: "   ",
            suggestedMoodMode: "bogus",
            suggestedBWGrade: "grade 99",
            redDelta: 999,
            greenDelta: -999,
            blueDelta: 500,
            brightnessDelta: 1200,
            contrastDelta: -1200,
            saturationDelta: 12,
            lightsDelta: 800,
            darksDelta: -800,
            whitesDelta: 900,
            blacksDelta: -900,
            highlightRedDelta: 400,
            highlightGreenDelta: -400,
            highlightBlueDelta: 400,
            shadowRedDelta: -400,
            shadowGreenDelta: 400,
            shadowBlueDelta: -400,
            rationale: ["", "  Valid reason  "],
            confidence: .nan
        )

        let clampedColor = LabDirectorTools.validateDirectiveOutput(wild, isGrey: false, usedAppleIntelligence: true)
        #expect(!clampedColor.summary.isEmpty)
        #expect(clampedColor.suggestedMoodMode == nil)
        #expect(clampedColor.suggestedBWGrade == nil)
        #expect(clampedColor.redDelta == DirectorDeltaLimits.globalRGB.upperBound)
        #expect(clampedColor.greenDelta == DirectorDeltaLimits.globalRGB.lowerBound)
        #expect(clampedColor.blueDelta == DirectorDeltaLimits.globalRGB.upperBound)
        #expect(clampedColor.brightnessDelta == DirectorDeltaLimits.brightness.upperBound)
        #expect(clampedColor.contrastDelta == DirectorDeltaLimits.contrast.lowerBound)
        #expect(clampedColor.saturationDelta == DirectorDeltaLimits.saturation.upperBound)
        #expect(clampedColor.lightsDelta == DirectorDeltaLimits.lights.upperBound)
        #expect(clampedColor.darksDelta == DirectorDeltaLimits.darks.lowerBound)
        #expect(clampedColor.whitesDelta == DirectorDeltaLimits.whites.upperBound)
        #expect(clampedColor.blacksDelta == DirectorDeltaLimits.blacks.lowerBound)
        #expect(clampedColor.highlightRedDelta == DirectorDeltaLimits.crossoverRGB.upperBound)
        #expect(clampedColor.highlightGreenDelta == DirectorDeltaLimits.crossoverRGB.lowerBound)
        #expect(clampedColor.shadowRedDelta == DirectorDeltaLimits.crossoverRGB.lowerBound)
        #expect(clampedColor.shadowGreenDelta == DirectorDeltaLimits.crossoverRGB.upperBound)
        #expect(clampedColor.rationale == ["Valid reason"])
        #expect(clampedColor.confidence == 0.0)
        #expect(clampedColor.usedAppleIntelligence)

        let clampedGrey = LabDirectorTools.validateDirectiveOutput(wild, isGrey: true, usedAppleIntelligence: false)
        #expect(clampedGrey.redDelta == 0)
        #expect(clampedGrey.greenDelta == 0)
        #expect(clampedGrey.blueDelta == 0)
        #expect(clampedGrey.saturationDelta == 0)
        #expect(clampedGrey.highlightRedDelta == 0)
        #expect(clampedGrey.shadowBlueDelta == 0)
        #expect(clampedGrey.whitesDelta == DirectorDeltaLimits.whites.upperBound)
        #expect(clampedGrey.blacksDelta == DirectorDeltaLimits.blacks.lowerBound)
    }

    @Test func toolsExecuteWithNonEmptyArguments() async throws {
        let statsTool = InspectRollStatsTool(context: sampleColorContext())
        let allOutput = try await statsTool.call(arguments: InspectRollStatsTool.Arguments(aspect: "all"))
        #expect(allOutput.contains("Kodak Portra 400"))
        #expect(allOutput.contains("36 frames"))

        let castOutput = try await statsTool.call(arguments: InspectRollStatsTool.Arguments(aspect: "color_cast"))
        #expect(castOutput.contains("0.030"))

        let bwStatsTool = InspectRollStatsTool(context: sampleGreyContext())
        let bwCast = try await bwStatsTool.call(arguments: InspectRollStatsTool.Arguments(aspect: "color_cast"))
        #expect(bwCast.localizedCaseInsensitiveContains("monochrome"))

        #expect(statsTool.parameters.debugDescription.contains("aspect"))
    }

    @Test func directorDirectiveOutputGenerableRoundTripAndSchema() throws {
        let original = DirectorDirectiveOutput(
            summary: "Warmed midtones with crisper whites.",
            suggestedMoodMode: nil,
            suggestedBWGrade: "punch35",
            redDelta: 24,
            greenDelta: 6,
            blueDelta: -30,
            brightnessDelta: 15,
            contrastDelta: 35,
            saturationDelta: 1,
            lightsDelta: -20,
            darksDelta: 25,
            whitesDelta: 30,
            blacksDelta: -20,
            highlightRedDelta: 10,
            highlightGreenDelta: 0,
            highlightBlueDelta: -10,
            shadowRedDelta: -12,
            shadowGreenDelta: 6,
            shadowBlueDelta: 6,
            rationale: ["Balanced warmth", "Protected highlights"],
            confidence: 0.82
        )
        let decoded = try DirectorDirectiveOutput(original.generatedContent)
        #expect(decoded.summary == original.summary)
        #expect(decoded.suggestedMoodMode == nil)
        #expect(decoded.suggestedBWGrade == "punch35")
        #expect(decoded.redDelta == 24)
        #expect(decoded.blueDelta == -30)
        #expect(decoded.whitesDelta == 30)
        #expect(decoded.blacksDelta == -20)
        #expect(decoded.shadowBlueDelta == 6)
        #expect(decoded.rationale == ["Balanced warmth", "Protected highlights"])
        #expect(abs(decoded.confidence - 0.82) < 1e-6)
        let schemaDesc = DirectorDirectiveOutput.generationSchema.debugDescription
        #expect(schemaDesc.contains("whitesDelta"))
        #expect(schemaDesc.contains("blacksDelta"))
    }

    @Test func applyDirectiveClampsEndpointsAndSaturationAndPreservesMetadata() {
        let base = Adjust(
            red: 10,
            green: 0,
            blue: -10,
            brightness: 20,
            contrast: 30,
            sharpness: 42,
            saturation: 9,
            tone: .sepia,
            lights: 0,
            darks: 0,
            whites: 400,
            blacks: -420,
            highlightRed: 5,
            highlightGreen: 0,
            highlightBlue: -5,
            shadowRed: 0,
            shadowGreen: 5,
            shadowBlue: -5
        )
        let directive = AutoGrade.DirectorRollDirective(
            summary: "Big push",
            redDelta: 50,
            brightnessDelta: 100,
            contrastDelta: 80,
            saturationDelta: 3,
            whitesDelta: 200,
            blacksDelta: -200,
            shadowGreenDelta: 20
        )

        let updated = LabDirector.applyDirective(directive, to: base, isGrey: false)
        #expect(updated.red == 60)
        #expect(updated.brightness == 120)
        #expect(updated.contrast == 110)
        #expect(updated.saturation == 10)
        #expect(updated.whites == 500)
        #expect(updated.blacks == -500)
        #expect(updated.shadowGreen == 25)
        #expect(updated.sharpness == 42)
        #expect(updated.tone == .sepia)

        let greyUpdated = LabDirector.applyDirective(directive, to: base, isGrey: true)
        #expect(greyUpdated.red == base.red)
        #expect(greyUpdated.saturation == base.saturation)
        #expect(greyUpdated.shadowGreen == base.shadowGreen)
        #expect(greyUpdated.whites == 500)
        #expect(greyUpdated.blacks == -500)
        #expect(greyUpdated.sharpness == 42)
        #expect(greyUpdated.tone == .sepia)
    }

    @Test func directCompletesRapidlyOfflineAndReportsSourceAccurately() async {
        let directive = await LabDirector.direct(
            prompt: "warmer, punchier, crisper whites",
            context: sampleColorContext(),
            contactSheetImage: nil,
            enableAppleIntelligence: false
        )
        #expect(!directive.usedAppleIntelligence)
        #expect(directive.redDelta > 0)
        #expect(directive.contrastDelta > 0)
        #expect(directive.whitesDelta > 0)

        let empty = await LabDirector.direct(
            prompt: "   ",
            context: sampleColorContext(),
            enableAppleIntelligence: false
        )
        #expect(!empty.usedAppleIntelligence)
        #expect(empty.contrastDelta == 0)
    }

    @Test func userScreenshotPromptFixesMagentaWarmDirectionScopeAndStrength() {
        var ctx = sampleColorContext()
        ctx.frameCount = 21
        ctx.hasLivePreviewTelemetry = true
        ctx.highlightCastG = -0.04
        ctx.medianCastR = 0.04
        ctx.medianCastG = -0.03
        ctx.medianCastB = -0.01

        let prompt = "frames too magenta and too warm, adjust all. go way stronger. look at the frames. they should look more like real life"
        let d = LabDirector.parseDeterministicDirective(prompt: prompt, context: ctx)
        #expect(d.greenDelta > 50)
        #expect(d.redDelta < -40)
        #expect(d.blueDelta > 40)
        #expect(d.highlightGreenDelta > 0)
        #expect(d.targetFrameIndices == Array(0..<21))
        let maxAbs = max(abs(d.redDelta), max(abs(d.greenDelta), abs(d.blueDelta)))
        #expect(maxAbs >= 80)

        let tooWarm = LabDirector.parseDeterministicDirective(prompt: "too warm", context: ctx)
        #expect(tooWarm.redDelta < 0)
        #expect(tooWarm.blueDelta > 0)
    }

    @Test func refineDirectiveFixesInvertedSignsBoostsStrongRequestsAndFormatsBadges() {
        var ctx = sampleColorContext()
        ctx.frameCount = 21
        ctx.hasLivePreviewTelemetry = true
        let invertedTimid = AutoGrade.DirectorRollDirective(
            summary: "Trim magenta spill",
            redDelta: 15,
            greenDelta: -15,
            blueDelta: -15,
            brightnessDelta: 110,
            contrastDelta: 110,
            lightsDelta: 110,
            darksDelta: 110,
            whitesDelta: 110,
            blacksDelta: 110,
            highlightRedDelta: 10,
            highlightGreenDelta: -15,
            highlightBlueDelta: 5
        )
        let refined = LabDirectorTools.refineDirectiveForPrompt(
            invertedTimid,
            prompt: "frames too magenta and too warm, adjust all. go way stronger.",
            context: ctx
        )
        #expect(refined.greenDelta > 0)
        #expect(refined.highlightGreenDelta > 0)
        #expect(refined.redDelta < 0)
        #expect(refined.blueDelta > 0)
        #expect(refined.brightnessDelta == 0)
        #expect(refined.contrastDelta == 0)
        #expect(refined.lightsDelta == 0)
        #expect(refined.darksDelta == 0)
        #expect(refined.whitesDelta == 0)
        #expect(refined.blacksDelta == 0)
        #expect(refined.targetFrameIndices == Array(0..<21))
        let maxAbs = max(abs(refined.redDelta), max(abs(refined.greenDelta), abs(refined.blueDelta)))
        #expect(maxAbs >= 95)

        let badges = LabDirectorTools.formatAppliedDeltaBadges(
            AutoGrade.DirectorRollDirective(
                summary: "Test",
                redDelta: -80,
                greenDelta: 110,
                blueDelta: 60,
                saturationDelta: -1,
                lightsDelta: -55,
                highlightGreenDelta: 70
            )
        )
        #expect(badges.contains("C/R -8"))
        #expect(badges.contains("M/G +11"))
        #expect(badges.contains("Y/B +6"))
        #expect(badges.contains("SAT -1"))
        #expect(badges.contains("LIGHTS -5.5"))
        #expect(badges.contains("HI M/G +7"))
    }

    @Test func frameDirectiveOutputGenerableRoundTripAndSchema() throws {
        let schema = FrameDirectiveOutput.generationSchema
        let original = FrameDirectiveOutput(
            note: "Cut magenta highlight cast cleanly",
            suggestedMoodMode: "natural",
            suggestedBWGrade: nil,
            redDelta: -30,
            greenDelta: 60,
            blueDelta: -30,
            brightnessDelta: 10,
            contrastDelta: 20,
            saturationDelta: -1,
            lightsDelta: -25,
            darksDelta: 15,
            whitesDelta: 10,
            blacksDelta: -5,
            highlightRedDelta: -15,
            highlightGreenDelta: 30,
            highlightBlueDelta: -15,
            shadowRedDelta: 0,
            shadowGreenDelta: 0,
            shadowBlueDelta: 0,
            confidence: 0.84
        )
        let content = original.generatedContent
        let decoded = try FrameDirectiveOutput(content)
        #expect(!schema.debugDescription.isEmpty)
        #expect(decoded.note == original.note)
        #expect(decoded.suggestedMoodMode == "natural")
        #expect(decoded.suggestedBWGrade == nil)
        #expect(decoded.redDelta == -30)
        #expect(decoded.greenDelta == 60)
        #expect(decoded.blueDelta == -30)
        #expect(decoded.highlightGreenDelta == 30)
        #expect(decoded.whitesDelta == 10)
        #expect(decoded.blacksDelta == -5)
        #expect(decoded.saturationDelta == -1)
        #expect(abs(decoded.confidence - 0.84) < 0.0001)

        let dirOut = decoded.toDirectiveOutput()
        #expect(dirOut.summary == original.note)
        #expect(dirOut.rationale == [original.note])

        let formatted = LabDirectorTools.formatAdjustState(Adjust(red: 15, green: -20, saturation: 2, whites: 100, blacks: -50))
        #expect(formatted.contains("C/R=+1.5 (raw +15)"))
        #expect(formatted.contains("M/G=-2.0 (raw -20)"))
        #expect(formatted.contains("SAT=+2"))
        #expect(formatted.contains("WHITES=+10.0 (raw +100)"))
        #expect(formatted.contains("BLACKS=-5.0 (raw -50)"))
    }

    @Test func directFrameTailorsPerFrameCastAndPreservesMetadataAndUntouchedSliders() async throws {
        let rollCtx = AutoGrade.RollContextPacket(
            frameCount: 2,
            filmStockName: "Kodak Portra 400",
            iso: 400,
            isGrey: false,
            isSlide: false,
            currentMoodMode: .natural,
            hasLivePreviewTelemetry: true
        )

        let baseAdjust1 = Adjust(
            sharpness: 37,
            tone: .warm,
            whites: 40,
            blacks: -25
        )
        let magentaFrame = AutoGrade.FrameDirectorContext(
            frameIndex: 0,
            frameNumber: 1,
            positionInBatch: 1,
            totalTargets: 2,
            currentAdjust: baseAdjust1,
            y50: 128,
            span: 205,
            midCastR: 0.03,
            midCastG: -0.06,
            midCastB: 0.03,
            hiCastR: 0.02,
            hiCastG: -0.05,
            hiCastB: 0.03,
            hasLivePreviewTelemetry: true,
            rollContext: rollCtx
        )

        let neutralFrame = AutoGrade.FrameDirectorContext(
            frameIndex: 1,
            frameNumber: 2,
            positionInBatch: 2,
            totalTargets: 2,
            currentAdjust: Adjust(sharpness: 12, tone: .none, whites: 15, blacks: -10),
            y50: 128,
            span: 205,
            midCastR: 0.0,
            midCastG: 0.0,
            midCastB: 0.0,
            hiCastR: 0.0,
            hiCastG: 0.0,
            hiCastB: 0.0,
            hasLivePreviewTelemetry: true,
            rollContext: rollCtx
        )

        let res1 = await LabDirector.directFrame(
            prompt: "make it look natural and true to life",
            frameContext: magentaFrame,
            frameImage: nil,
            enableAppleIntelligence: false
        )
        let res2 = await LabDirector.directFrame(
            prompt: "make it look natural and true to life",
            frameContext: neutralFrame,
            frameImage: nil,
            enableAppleIntelligence: false
        )

        #expect(!res1.usedAppleIntelligence)
        #expect(!res2.usedAppleIntelligence)
        #expect(res1.frameIndex == 0)
        #expect(res2.frameIndex == 1)
        // Magenta frame receives strong positive green correction; neutral frame stays untouched/minimal.
        #expect(res1.appliedDelta.greenDelta >= 30)
        #expect(res1.appliedDelta.highlightGreenDelta >= 15)
        #expect(abs(res2.appliedDelta.greenDelta) < abs(res1.appliedDelta.greenDelta))
        #expect(res2.appliedDelta.greenDelta == 0)

        // Preserves untouched sharpness, tone, whites, and blacks.
        #expect(res1.updatedAdjust.sharpness == 37)
        #expect(res1.updatedAdjust.tone == .warm)
        #expect(res1.updatedAdjust.whites == 40)
        #expect(res1.updatedAdjust.blacks == -25)

        // FrameDirectorContext Codable backwards compatibility
        let minimalJSON = #"{"frameIndex": 3}"#.data(using: .utf8)!
        let decodedMinimal = try JSONDecoder().decode(AutoGrade.FrameDirectorContext.self, from: minimalJSON)
        #expect(decodedMinimal.frameIndex == 3)
        #expect(decodedMinimal.frameNumber == 4)
        #expect(decodedMinimal.currentAdjust == Adjust())
    }

    @Test func refineDirectiveUsesWordBoundaryToneCheckAndDropsSmallUnrequestedToneDrift() {
        var ctx = sampleColorContext()
        ctx.highlightClipPct = 0.2
        ctx.shadowClipPct = 0.1

        let drifted = AutoGrade.DirectorRollDirective(
            summary: "Trim magenta",
            redDelta: -30,
            greenDelta: 60,
            blueDelta: -30,
            brightnessDelta: -10,
            contrastDelta: -15,
            lightsDelta: -12,
            darksDelta: -20,
            whitesDelta: -5,
            blacksDelta: -18
        )

        for prompt in [
            "slightly warmer",
            "slightly less magenta",
            "natural daylight portrait",
            "moonlight mood",
            "clean darkroom balance",
        ] {
            let refined = LabDirectorTools.refineDirectiveForPrompt(drifted, prompt: prompt, context: ctx)
            #expect(refined.brightnessDelta == 0)
            #expect(refined.contrastDelta == 0)
            #expect(refined.lightsDelta == 0)
            #expect(refined.darksDelta == 0)
            #expect(refined.whitesDelta == 0)
            #expect(refined.blacksDelta == 0)
            #expect(refined.redDelta != 0 || refined.greenDelta != 0 || refined.blueDelta != 0)
        }

        // Explicit highlight clipping (>= 8%) preserves highlight tone adjustments even without tone words,
        // while STILL dropping unrequested darks/blacks/brightness/contrast nudges.
        var clippedCtx = ctx
        clippedCtx.highlightClipPct = 9.0
        let keptForClip = LabDirectorTools.refineDirectiveForPrompt(drifted, prompt: "slightly less magenta", context: clippedCtx)
        #expect(keptForClip.lightsDelta == -12)
        #expect(keptForClip.whitesDelta == -5)
        #expect(keptForClip.brightnessDelta == 0)
        #expect(keptForClip.contrastDelta == 0)
        #expect(keptForClip.darksDelta == 0)
        #expect(keptForClip.blacksDelta == 0)
    }

    @Test func directFrameOnGreyRollZeroesAllColorSaturationAndCrossoverDeltas() async {
        let greyCtx = AutoGrade.FrameDirectorContext(
            frameIndex: 0,
            frameNumber: 1,
            positionInBatch: 1,
            totalTargets: 1,
            currentAdjust: Adjust(sharpness: 25, tone: .cold, whites: 30, blacks: -20),
            y50: 122,
            span: 195,
            midCastR: 0.04,
            midCastG: -0.05,
            midCastB: 0.01,
            hasLivePreviewTelemetry: true,
            rollContext: sampleGreyContext()
        )
        let res = await LabDirector.directFrame(
            prompt: "much warmer, less magenta, more saturated, cyan shadows, punchier",
            frameContext: greyCtx,
            frameImage: nil,
            enableAppleIntelligence: false
        )
        #expect(res.appliedDelta.redDelta == 0)
        #expect(res.appliedDelta.greenDelta == 0)
        #expect(res.appliedDelta.blueDelta == 0)
        #expect(res.appliedDelta.saturationDelta == 0)
        #expect(res.appliedDelta.highlightRedDelta == 0)
        #expect(res.appliedDelta.highlightGreenDelta == 0)
        #expect(res.appliedDelta.highlightBlueDelta == 0)
        #expect(res.appliedDelta.shadowRedDelta == 0)
        #expect(res.appliedDelta.shadowGreenDelta == 0)
        #expect(res.appliedDelta.shadowBlueDelta == 0)
        #expect(res.appliedDelta.contrastDelta > 0)
        #expect(res.updatedAdjust.contrast > 0)
        #expect(res.updatedAdjust.sharpness == 25)
        #expect(res.updatedAdjust.tone == .cold)
    }

    @Test func shadowLiftGuardrailAndEvenContrastParsing() {
        var ctx = sampleColorContext()
        ctx.medianY02 = 12
        ctx.medianY25 = 48
        ctx.medianY50 = 132
        ctx.medianY98 = 240
        ctx.medianSpan = 228
        ctx.highlightClipPct = 0.2
        ctx.shadowClipPct = 0.4
        ctx.hasLivePreviewTelemetry = true

        // Unrequested positive darks/blacks are suppressed when y02 >= 5 and user didn't ask to open shadows
        let liftedAI = AutoGrade.DirectorRollDirective(
            summary: "Balance image",
            contrastDelta: 20,
            darksDelta: 45,
            blacksDelta: 30
        )
        let suppressed = LabDirectorTools.refineDirectiveForPrompt(liftedAI, prompt: "make it look more natural", context: ctx)
        #expect(suppressed.darksDelta <= 0)
        #expect(suppressed.blacksDelta <= 0)

        // Inverted signs for "even contrast", "milky shadows", "deeper blacks" are corrected downward
        for prompt in ["even contrast", "fix milky shadows", "deeper blacks"] {
            let fixed = LabDirectorTools.refineDirectiveForPrompt(liftedAI, prompt: prompt, context: ctx)
            #expect(fixed.darksDelta <= 0, "Expected non-positive darksDelta for '\(prompt)', got \(fixed.darksDelta)")
            #expect(fixed.blacksDelta < 0, "Expected negative blacksDelta for '\(prompt)', got \(fixed.blacksDelta)")
        }

        // Explicit open shadows / matte blacks requests are STILL honored;
        // conflicting negative blacksDelta and unrequested negative lightsDelta are suppressed on "open shadows".
        let openWithConflict = AutoGrade.DirectorRollDirective(
            summary: "Open shadows",
            lightsDelta: -20,
            darksDelta: 45,
            blacksDelta: -15
        )
        let openCleaned = LabDirectorTools.refineDirectiveForPrompt(openWithConflict, prompt: "open shadows", context: ctx)
        #expect(openCleaned.darksDelta == 45)
        #expect(openCleaned.blacksDelta == 0)
        #expect(openCleaned.lightsDelta == 0)
        let openRes = LabDirectorTools.refineDirectiveForPrompt(liftedAI, prompt: "open shadows and matte blacks", context: ctx)
        #expect(openRes.darksDelta == 45)
        #expect(openRes.blacksDelta == 30)

        // Negated phrases in asksOpenShadows & asksDeeperContrastOrBlacks must return false
        for negatedOpen in ["don't open shadows", "fix the lifted shadows", "remove the faded look", "avoid lifted blacks"] {
            #expect(!LabDirectorTools.asksOpenShadows(negatedOpen), "Expected asksOpenShadows=false for '\(negatedOpen)'")
        }
        for negatedDeep in ["not too dramatic", "less dramatic", "not punchy"] {
            #expect(!LabDirectorTools.asksDeeperContrastOrBlacks(negatedDeep), "Expected asksDeeperContrastOrBlacks=false for '\(negatedDeep)'")
        }

        // Forced blacksDelta = -25 is suppressed on genuinely crushed frames
        var crushedDeeperCtx = ctx
        crushedDeeperCtx.medianY02 = 1
        crushedDeeperCtx.shadowClipPct = 15
        let noCrush = LabDirectorTools.refineDirectiveForPrompt(
            AutoGrade.DirectorRollDirective(summary: "Even contrast"),
            prompt: "even contrast",
            context: crushedDeeperCtx
        )
        #expect(noCrush.blacksDelta == 0)
        #expect(noCrush.contrastDelta == 25)

        // Deterministic parser recognizes "even contrast" and "milky shadows", and balances "open shadows" at +45
        let detEven = LabDirector.parseDeterministicDirective(prompt: "even contrast", context: ctx)
        #expect(detEven.contrastDelta == 30)
        #expect(detEven.darksDelta == -20)
        #expect(detEven.blacksDelta == -30)
        let detOpen = LabDirector.parseDeterministicDirective(prompt: "open shadows", context: ctx)
        #expect(detOpen.darksDelta == 45)

        // Tone diagnosis accurately labels lifted blacks, well-anchored, deep shadows (not dead code!), and crushed
        var anchoredCtx = ctx
        anchoredCtx.medianY02 = 7
        anchoredCtx.shadowClipPct = 1.0
        let anchoredDiag = LabDirectorTools.describeLiveTone(anchoredCtx)
        #expect(anchoredDiag.contains("well-anchored"))
        #expect(!anchoredDiag.contains("do NOT lift"))

        var liftedCtx = ctx
        liftedCtx.medianY02 = 12
        liftedCtx.medianSpan = 200
        #expect(LabDirectorTools.describeLiveTone(liftedCtx).contains("lifted/milky"))

        var deepCtx = ctx
        deepCtx.medianY02 = 0
        deepCtx.shadowClipPct = 9.5
        #expect(LabDirectorTools.describeLiveTone(deepCtx).contains("deep shadows"))

        var crushedCtx = ctx
        crushedCtx.medianY02 = 1
        crushedCtx.shadowClipPct = 15
        #expect(LabDirectorTools.describeLiveTone(crushedCtx).contains("crushed"))
    }

    @Test func deeperBlacksSuppressesUnrequestedExposureAndHighlightCrashes() {
        var ctx = sampleColorContext()
        ctx.medianY02 = 12
        ctx.medianY25 = 48
        ctx.medianY50 = 132
        ctx.medianY98 = 240
        ctx.medianSpan = 228
        ctx.highlightClipPct = 0.5
        ctx.shadowClipPct = 0.2
        ctx.hasLivePreviewTelemetry = true

        let extremeAI = AutoGrade.DirectorRollDirective(
            summary: "Deeper blacks",
            brightnessDelta: -100,
            contrastDelta: 20,
            lightsDelta: -50,
            darksDelta: -30,
            blacksDelta: -15
        )

        // Blacks-only prompt with low highlight clipping suppresses Br=-100 and L=-50 while keeping D/Bk/C intact.
        let blacksOnly = LabDirectorTools.refineDirectiveForPrompt(extremeAI, prompt: "deeper blacks", context: ctx)
        #expect(blacksOnly.brightnessDelta == 0)
        #expect(blacksOnly.lightsDelta == 0)
        #expect(blacksOnly.darksDelta == -30)
        #expect(blacksOnly.blacksDelta == -15)
        #expect(blacksOnly.contrastDelta == 20)

        // Explicit "darker exposure, protect highlights" still allows negative brightnessDelta and lightsDelta.
        let explicitExposure = LabDirectorTools.refineDirectiveForPrompt(
            extremeAI,
            prompt: "deeper blacks, darker exposure, protect highlights",
            context: ctx
        )
        #expect(explicitExposure.brightnessDelta == -100)
        #expect(explicitExposure.lightsDelta == -50)

        // High highlight clipping (>= 8%) still zeroes unrequested global brightnessDelta
        // and gently caps unrequested negative lightsDelta at -25, while keeping D/Bk/C intact.
        var clippedCtx = ctx
        clippedCtx.highlightClipPct = 12.1
        let clipped = LabDirectorTools.refineDirectiveForPrompt(extremeAI, prompt: "deeper blacks", context: clippedCtx)
        #expect(clipped.brightnessDelta == 0)
        #expect(clipped.lightsDelta == -25)
        #expect(clipped.darksDelta == -30)
        #expect(clipped.blacksDelta == -15)
        #expect(clipped.contrastDelta == 20)

        // "darker shadows" is scoped to shadows, not global exposure.
        let darkerShadows = LabDirectorTools.refineDirectiveForPrompt(extremeAI, prompt: "deeper blacks, darker shadows", context: ctx)
        #expect(darkerShadows.brightnessDelta == 0)
        #expect(darkerShadows.lightsDelta == 0)
    }

    @Test func directorControlSpecTableAndDirectiveSchemaOutputParity() {
        #expect(DirectorControlSpec.all.count == 16)
        #expect(Set(DirectorControlSpec.all.map(\.schemaKey)).count == 16)
        #expect(Set(DirectorControlSpec.all.map(\.badgeLabel)).count == 16)
        #expect(DirectorControlSpec.colorControls.count == 10)
        #expect(DirectorControlSpec.colorRGBControls.count == 9)
        #expect(DirectorControlSpec.toneControls.count == 6)
        #expect(DirectorControlSpec.activeControls(isGrey: true).count == 6)
        #expect(DirectorControlSpec.activeControls(isGrey: false).count == 16)

        // FrameDirectiveOutput conforms to DirectiveSchemaOutput and validates directly without toDirectiveOutput().
        var frameOut = FrameDirectiveOutput(note: "Boost punch on frame", redDelta: 999, contrastDelta: 45, confidence: 0.9)
        frameOut.blacksDelta = -20
        let colorValidated = LabDirectorTools.validateDirectiveOutput(frameOut, isGrey: false, usedAppleIntelligence: true)
        #expect(colorValidated.summary == "Boost punch on frame")
        #expect(colorValidated.contrastDelta == 45)
        #expect(colorValidated.blacksDelta == -20)
        #expect(colorValidated.redDelta == DirectorDeltaLimits.globalRGB.upperBound)
        #expect(colorValidated.rationale == ["Boost punch on frame"])

        let greyValidated = LabDirectorTools.validateDirectiveOutput(frameOut, isGrey: true, usedAppleIntelligence: true)
        #expect(greyValidated.redDelta == 0)
        #expect(greyValidated.contrastDelta == 45)
        #expect(greyValidated.blacksDelta == -20)
    }

    @Test func darkroomRuleTableCoversCrossoversSaturationAndGuards() {
        let ctx = sampleColorContext()

        let teal = LabDirector.parseDeterministicDirective(prompt: "teal shadows and cool highlights", context: ctx)
        #expect(teal.shadowRedDelta < 0)
        #expect(teal.shadowGreenDelta > 0)
        #expect(teal.shadowBlueDelta > 0)
        #expect(teal.shadowRedDelta + teal.shadowGreenDelta + teal.shadowBlueDelta == 0)
        #expect(teal.highlightRedDelta < 0)
        #expect(teal.highlightBlueDelta > 0)
        #expect(teal.highlightRedDelta + teal.highlightGreenDelta + teal.highlightBlueDelta == 0)

        // "cyan shadows" must NOT trigger global red/cyan rule.
        let cyanOnly = LabDirector.parseDeterministicDirective(prompt: "cyan shadows", context: ctx)
        #expect(cyanOnly.redDelta == 0)
        #expect(cyanOnly.shadowRedDelta < 0)

        // Saturation scales with intensity.
        let muted = LabDirector.parseDeterministicDirective(prompt: "more muted", context: ctx)
        #expect(muted.saturationDelta == -1)
        let veryVivid = LabDirector.parseDeterministicDirective(prompt: "much more vibrant", context: ctx)
        #expect(veryVivid.saturationDelta == 2)

        // Yellow & Red/Cyan axes stay zero-sum.
        let lessYellow = LabDirector.parseDeterministicDirective(prompt: "less yellow", context: ctx)
        #expect(lessYellow.blueDelta > 0)
        #expect(lessYellow.redDelta + lessYellow.greenDelta + lessYellow.blueDelta == 0)

        let moreRed = LabDirector.parseDeterministicDirective(prompt: "more red", context: ctx)
        #expect(moreRed.redDelta > 0)
        #expect(moreRed.redDelta + moreRed.greenDelta + moreRed.blueDelta == 0)
    }
}
