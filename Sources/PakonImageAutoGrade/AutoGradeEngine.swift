import Foundation
import simd
import PakonImageCore
@_exported import PakonImageContracts

// MARK: - Core AutoGrade Engine Protocol & Default Mixins

/// Unified Auto Grade engine interface shared by Pakon (C-41/ECN-2), Fuji Frontier (FDIA),
/// E-6 Slide, and B&W Zone System implementations.
///
/// Engine-specific capabilities, calibration gains, roll solving, scope application, anchor
/// propagation, and Lab Director sanitization live on concrete engine types rather than
/// scattered `if isFrontier` / `if isSlide` / `if isGrey` branches.
public protocol AutoGradeEngine: Sendable {
    var isGrey: Bool { get }
    var isSlide: Bool { get }
    var usesPreLutRpdInputs: Bool { get }
    var saturationRange: ClosedRange<Int32> { get }
    var supportsShadowToe: Bool { get }
    var supportsZoneTone: Bool { get }
    var supportsCrossover: Bool { get }
    var supportsProDIToneOption: Bool { get }
    var requiresNonEmptyDirectiveDelta: Bool { get }

    /// Solve a roll of frames using this engine's pipeline.
    func solveRoll(
        frames: [AutoGrade.FrameInputV2],
        options: AutoGrade.SolveOptions
    ) -> AutoGrade.SolveOutputV2

    /// Apply engine-specific tone controls (Pakon zone tone + shadowToe vs Frontier resets).
    func applyToneExtras(grade: AutoGrade.Result, to adjust: inout Adjust)

    /// Optional post-hook invoked after `.all` scope application (e.g. B&W print tone).
    func afterApplyAll(to adjust: inout Adjust, bwGrade: BWGrade?)

    /// Propagate engine-specific tone extras during anchor-to-session matching.
    func propagateAnchorToneExtras(
        from anchor: Adjust,
        relativeTo base: AutoGrade.Result?,
        to adjust: inout Adjust
    )

    /// Sanitize an `Adjust` in place to clear controls unsupported by this engine.
    func sanitize(_ adjust: inout Adjust)

    /// Sanitize a Lab Director roll directive for this engine's supported axes.
    func sanitize(directive: AutoGrade.DirectorRollDirective) -> AutoGrade.DirectorRollDirective
}

public extension AutoGradeEngine {
    var isGrey: Bool { false }
    var isSlide: Bool { false }
    var usesPreLutRpdInputs: Bool { false }
    var saturationRange: ClosedRange<Int32> { Adjust.saturationRange }
    var supportsShadowToe: Bool { false }
    var supportsZoneTone: Bool { true }
    var supportsCrossover: Bool { true }
    var supportsProDIToneOption: Bool { false }
    var requiresNonEmptyDirectiveDelta: Bool { false }

    @inline(__always)
    func clamp500(_ v: Int32) -> Int32 {
        min(max(v, -500), 500)
    }

    @inline(__always)
    func clampSaturation(_ v: Int32) -> Int32 {
        min(max(v, saturationRange.lowerBound), saturationRange.upperBound)
    }

    func applyToneExtras(grade: AutoGrade.Result, to adjust: inout Adjust) {
        adjust.lights = clamp500(grade.lights)
        adjust.darks = clamp500(grade.darks)
        adjust.whites = clamp500(grade.whites)
        adjust.blacks = clamp500(grade.blacks)
        adjust.shadowToe = supportsShadowToe ? grade.shadowToe : nil
    }

    func afterApplyAll(to adjust: inout Adjust, bwGrade: BWGrade?) {}

    func propagateAnchorToneExtras(
        from anchor: Adjust,
        relativeTo base: AutoGrade.Result?,
        to adjust: inout Adjust
    ) {
        if let base {
            adjust.lights = clamp500(adjust.lights + (anchor.lights - base.lights))
            adjust.darks = clamp500(adjust.darks + (anchor.darks - base.darks))
            adjust.whites = clamp500(adjust.whites + (anchor.whites - base.whites))
            adjust.blacks = clamp500(adjust.blacks + (anchor.blacks - base.blacks))
        } else {
            adjust.lights = clamp500(anchor.lights)
            adjust.darks = clamp500(anchor.darks)
            adjust.whites = clamp500(anchor.whites)
            adjust.blacks = clamp500(anchor.blacks)
        }
    }

    func sanitize(_ adjust: inout Adjust) {
        adjust.saturation = clampSaturation(adjust.saturation)
    }

    func sanitize(directive: AutoGrade.DirectorRollDirective) -> AutoGrade.DirectorRollDirective {
        directive
    }

    func solveRoll(
        frames: [AutoGrade.FrameInputV2],
        options: AutoGrade.SolveOptions
    ) -> AutoGrade.SolveOutputV2 {
        AutoGrade.solveV2(frames: frames, options: options)
    }

    /// Apply a solved grade to a frame's `Adjust` for `scope`, preserving unrelated axes and
    /// sanitizing unsupported controls for this engine.
    func apply(
        grade: AutoGrade.Result,
        scope: AutoGrade.AutoGradeScope,
        to adjust: inout Adjust,
        bwGrade: BWGrade? = nil
    ) {
        switch scope {
        case .all:
            adjust.red = clamp500(grade.red)
            adjust.green = clamp500(grade.green)
            adjust.blue = clamp500(grade.blue)
            adjust.brightness = clamp500(grade.brightness)
            adjust.contrast = clamp500(grade.contrast)
            adjust.saturation = clampSaturation(grade.saturation)
            adjust.highlightRed = clamp500(grade.highlightRed)
            adjust.highlightGreen = clamp500(grade.highlightGreen)
            adjust.highlightBlue = clamp500(grade.highlightBlue)
            adjust.shadowRed = clamp500(grade.shadowRed)
            adjust.shadowGreen = clamp500(grade.shadowGreen)
            adjust.shadowBlue = clamp500(grade.shadowBlue)
            applyToneExtras(grade: grade, to: &adjust)
            afterApplyAll(to: &adjust, bwGrade: bwGrade)

        case .colorOnly:
            adjust.red = clamp500(grade.red)
            adjust.green = clamp500(grade.green)
            adjust.blue = clamp500(grade.blue)
            adjust.saturation = clampSaturation(grade.saturation)

        case .toneOnly:
            adjust.brightness = clamp500(grade.brightness)
            adjust.contrast = clamp500(grade.contrast)
            applyToneExtras(grade: grade, to: &adjust)

        case .crossoverOnly:
            adjust.highlightRed = clamp500(grade.highlightRed)
            adjust.highlightGreen = clamp500(grade.highlightGreen)
            adjust.highlightBlue = clamp500(grade.highlightBlue)
            adjust.shadowRed = clamp500(grade.shadowRed)
            adjust.shadowGreen = clamp500(grade.shadowGreen)
            adjust.shadowBlue = clamp500(grade.shadowBlue)

        case .wbOnly:
            adjust.red = clamp500(grade.red)
            adjust.green = clamp500(grade.green)
            adjust.blue = clamp500(grade.blue)
        }
        sanitize(&adjust)
    }

    /// Propagate an anchor frame's adjustments (relative to its Auto Grade baseline if present)
    /// onto a target frame in the same lighting session.
    func propagateAnchor(
        from anchor: Adjust,
        relativeTo base: AutoGrade.Result?,
        to adjust: inout Adjust
    ) {
        if let base {
            if !isGrey {
                adjust.red = clamp500(adjust.red + (anchor.red - base.red))
                adjust.green = clamp500(adjust.green + (anchor.green - base.green))
                adjust.blue = clamp500(adjust.blue + (anchor.blue - base.blue))
                adjust.saturation = clampSaturation(adjust.saturation + (anchor.saturation - base.saturation))
                adjust.highlightRed = clamp500(adjust.highlightRed + (anchor.highlightRed - base.highlightRed))
                adjust.highlightGreen = clamp500(adjust.highlightGreen + (anchor.highlightGreen - base.highlightGreen))
                adjust.highlightBlue = clamp500(adjust.highlightBlue + (anchor.highlightBlue - base.highlightBlue))
                adjust.shadowRed = clamp500(adjust.shadowRed + (anchor.shadowRed - base.shadowRed))
                adjust.shadowGreen = clamp500(adjust.shadowGreen + (anchor.shadowGreen - base.shadowGreen))
                adjust.shadowBlue = clamp500(adjust.shadowBlue + (anchor.shadowBlue - base.shadowBlue))
            }
            adjust.brightness = clamp500(adjust.brightness + (anchor.brightness - base.brightness))
            adjust.contrast = clamp500(adjust.contrast + (anchor.contrast - base.contrast))
        } else {
            if !isGrey {
                adjust.red = clamp500(anchor.red)
                adjust.green = clamp500(anchor.green)
                adjust.blue = clamp500(anchor.blue)
                adjust.saturation = clampSaturation(anchor.saturation)
                adjust.highlightRed = clamp500(anchor.highlightRed)
                adjust.highlightGreen = clamp500(anchor.highlightGreen)
                adjust.highlightBlue = clamp500(anchor.highlightBlue)
                adjust.shadowRed = clamp500(anchor.shadowRed)
                adjust.shadowGreen = clamp500(anchor.shadowGreen)
                adjust.shadowBlue = clamp500(anchor.shadowBlue)
            }
            adjust.brightness = clamp500(anchor.brightness)
            adjust.contrast = clamp500(anchor.contrast)
        }
        propagateAnchorToneExtras(from: anchor, relativeTo: base, to: &adjust)
        sanitize(&adjust)
    }
}

// MARK: - Closed-Loop Solver Policy Mixin

/// Strategy mixin consumed by `AutoGrade.solveV2` to parameterize engine calibration, warm start,
/// TasteBias target folding, and open-loop clamping without engine conditionals.
protocol ClosedLoopAutoGradePolicy: AutoGradeEngine {
    var rpdGain: Float { get }
    var crossoverGain: Float { get }
    var saturationStepScale: Float { get }
    var highlightCrossLimit: Int32 { get }
    var shadowCrossLimit: Int32 { get }
    var globalOnlySolver: Bool { get }
    var allowCrossoverOverride: Bool? { get }
    var cleanCoolCast: Bool { get }
    var printProfile: AutoGrade.PrintProfile { get }
    var maxToneDeltaFromInitial: Int32 { get }
    var lightsRange: ClosedRange<Int32> { get }
    var whitesRange: ClosedRange<Int32> { get }
    var blacksRange: ClosedRange<Int32> { get }
    var defaultContrastRange: ClosedRange<Int32> { get }
    var supportsFrontierProDITone: Bool { get }
    var frontierShadowSlopeRange: ClosedRange<Int32> { get }
    var frontierMidtoneSlopeRange: ClosedRange<Int32> { get }
    var frontierHighlightSlopeRange: ClosedRange<Int32> { get }
    var frontierProDISlopeGain: Float { get }

    func darksRange(hasFaces: Bool, darkFrac: Double, maxSafeShadowLift: Int32) -> ClosedRange<Int32>
    func maxShadowGreen(base: Int32) -> Int32
    func loadRpdTable() -> Table3D?
    func loadColorConstancyBaseTable() -> Table3D?
    func buildWarmStart(
        base: AutoGrade.Result,
        balance: AutoGrade.BalanceSeed,
        sessionBias: Double,
        bwMod: AutoGrade.BWGradeModifiers
    ) -> AutoGrade.Result
    func applyTasteBiasToTargets(
        _ tb: AutoGrade.TasteBias,
        scope: AutoGrade.AutoGradeScope,
        stats: AutoGrade.FrameStats,
        midL: inout Float, hiL: inout Float, shL: inout Float, whtL: inout Float, blkL: inout Float,
        preferredContrast: inout Int32?,
        contrastRange: inout ClosedRange<Int32>,
        targetGlobalAB: inout SIMD2<Float>,
        targetHiAB: inout SIMD2<Float>,
        targetShAB: inout SIMD2<Float>,
        prefSat: inout Int32, minSat: inout Int32, maxSat: inout Int32,
        baseC85: inout Float
    )
    func clampOpenLoopResult(
        _ result: AutoGrade.Result,
        scope: AutoGrade.AutoGradeScope,
        baseMaxShadowGreen: Int32
    ) -> AutoGrade.Result
}

extension ClosedLoopAutoGradePolicy {
    var rpdGain: Float { 1.0 }
    var crossoverGain: Float { 1.0 }
    var saturationStepScale: Float { 1.0 }
    var highlightCrossLimit: Int32 { 150 }
    var shadowCrossLimit: Int32 { 25 }
    var globalOnlySolver: Bool { false }
    var allowCrossoverOverride: Bool? { nil }
    var cleanCoolCast: Bool { false }
    var printProfile: AutoGrade.PrintProfile { AutoGrade.defaultProfile }
    var maxToneDeltaFromInitial: Int32 { 95 }
    var lightsRange: ClosedRange<Int32> { -95...45 }
    var whitesRange: ClosedRange<Int32> { -100...55 }
    var blacksRange: ClosedRange<Int32> { -85...0 }
    var defaultContrastRange: ClosedRange<Int32> { -60...110 }
    var supportsFrontierProDITone: Bool { false }
    var frontierShadowSlopeRange: ClosedRange<Int32> { 0...0 }
    var frontierMidtoneSlopeRange: ClosedRange<Int32> { 0...0 }
    var frontierHighlightSlopeRange: ClosedRange<Int32> { 0...0 }
    var frontierProDISlopeGain: Float { 1.0 }

    public func solveRoll(
        frames: [AutoGrade.FrameInputV2],
        options: AutoGrade.SolveOptions
    ) -> AutoGrade.SolveOutputV2 {
        AutoGrade.solveV2(frames: frames, options: options, shadowOpennessOverride: nil, policyOverride: self)
    }

    func applyTasteBiasToFrontierSlopes(
        _ tb: AutoGrade.TasteBias,
        scope: AutoGrade.AutoGradeScope,
        preferredShadow: inout Int32,
        preferredMidtone: inout Int32,
        preferredHighlight: inout Int32
    ) {
        guard supportsFrontierProDITone && !isGrey && (scope == .all || scope == .toneOnly) else { return }
        preferredShadow = ClosedLoopSolver.clampToInt32(tb.frontierShadowSlopeOffset, in: frontierShadowSlopeRange)
        preferredMidtone = ClosedLoopSolver.clampToInt32(tb.frontierMidtoneSlopeOffset, in: frontierMidtoneSlopeRange)
        preferredHighlight = ClosedLoopSolver.clampToInt32(tb.frontierHighlightSlopeOffset, in: frontierHighlightSlopeRange)
    }

    func darksRange(hasFaces: Bool, darkFrac: Double, maxSafeShadowLift: Int32) -> ClosedRange<Int32> {
        let darksUpper: Int32 = hasFaces ? 45 : (darkFrac >= 0.22 ? 20 : 30)
        return -25...min(darksUpper, maxSafeShadowLift)
    }

    func maxShadowGreen(base: Int32) -> Int32 { base }
    func loadRpdTable() -> Table3D? { nil }
    func loadColorConstancyBaseTable() -> Table3D? { nil }

    func buildWarmStart(
        base: AutoGrade.Result,
        balance: AutoGrade.BalanceSeed,
        sessionBias: Double,
        bwMod: AutoGrade.BWGradeModifiers
    ) -> AutoGrade.Result {
        var warm = base
        (warm.red, warm.green, warm.blue) = balance.wbRGB
        (warm.highlightRed, warm.highlightGreen, warm.highlightBlue) = balance.hiRGB
        (warm.shadowRed, warm.shadowGreen, warm.shadowBlue) = balance.shRGB
        warm.brightness = AutoGrade.snapTo5(Double(warm.brightness) + sessionBias, range: -130...155)
        return warm
    }

    func applyTasteBiasToTargets(
        _ tb: AutoGrade.TasteBias,
        scope: AutoGrade.AutoGradeScope,
        stats: AutoGrade.FrameStats,
        midL: inout Float, hiL: inout Float, shL: inout Float, whtL: inout Float, blkL: inout Float,
        preferredContrast: inout Int32?,
        contrastRange: inout ClosedRange<Int32>,
        targetGlobalAB: inout SIMD2<Float>,
        targetHiAB: inout SIMD2<Float>,
        targetShAB: inout SIMD2<Float>,
        prefSat: inout Int32, minSat: inout Int32, maxSat: inout Int32,
        baseC85: inout Float
    ) {
        let rg = Double(rpdGain)
        let cg = Double(crossoverGain)
        @inline(__always) func finite(_ v: Double) -> Double { v.isFinite ? v : 0 }
        if scope == .all || scope == .toneOnly {
            midL = min(max(midL + Float(finite(tb.brightnessOffset) / (1200.0 / rg)), 0.22), 0.88)
            if supportsZoneTone {
                hiL = min(max(hiL + Float(finite(tb.lightsOffset) / 1400.0), 0.62), 0.96)
                shL = min(max(shL + Float(finite(tb.darksOffset) / 1400.0), 0.06), 0.55)
                whtL = min(max(whtL + Float(finite(tb.whitesOffset) / 1600.0), 0.72), 0.98)
                blkL = min(max(blkL + Float(finite(tb.blacksOffset) / 1600.0), 0.015), stats.darkFrac >= 0.22 ? max(blkL, 0.035) : 0.25)
            }
            let cOff = finite(tb.contrastOffset)
            if cOff != 0 {
                let shifted = ClosedLoopSolver.clampToInt32(Double(preferredContrast ?? 0) + cOff, in: -180...260, fallback: preferredContrast ?? 0)
                preferredContrast = shifted
                contrastRange = max(-180, min(contrastRange.lowerBound, shifted))...min(260, max(contrastRange.upperBound, shifted))
            }
        }
        func fold(_ r: Double, _ g: Double, _ b: Double, scale: Double, base: Double, into t: inout SIMD2<Float>) {
            let fr = finite(r), fg = finite(g), fb = finite(b)
            let m = (fr + fg + fb) / 3.0
            let v = SIMD3<Double>((fr - m) / scale, (fg - m) / scale, (fb - m) / scale)
            if simd_length(v) > 1e-9 { t += AutoGrade.logCastToOklabShift(v, base: base) }
        }
        if !isGrey && (scope == .all || scope == .colorOnly || scope == .wbOnly) {
            fold(tb.redOffset, tb.greenOffset, tb.blueOffset, scale: 1100.0 / rg, base: 0.184, into: &targetGlobalAB)
        }
        if !isGrey && supportsCrossover && (scope == .all || scope == .crossoverOnly) {
            fold(tb.highlightRedOffset, tb.highlightGreenOffset, tb.highlightBlueOffset, scale: 2100.0 / cg, base: 0.604, into: &targetHiAB)
            fold(tb.shadowRedOffset, tb.shadowGreenOffset, tb.shadowBlueOffset, scale: 1860.0 / cg, base: 0.0467, into: &targetShAB)
        }
        let satOff = finite(tb.saturationOffset)
        if !isGrey && (scope == .all || scope == .colorOnly) && satOff != 0 {
            let satLo = saturationRange.lowerBound
            let satHi = saturationRange.upperBound
            let shifted = ClosedLoopSolver.clampToInt32(Double(prefSat) + satOff, in: satLo...satHi, fallback: prefSat)
            prefSat = shifted
            minSat = max(satLo, min(minSat, shifted))
            maxSat = satOff < 0 ? max(satLo, min(maxSat, shifted)) : min(satHi, max(maxSat, shifted))
            baseC85 = min(max(baseC85 + Float(satOff * 0.025), 0.02), 0.32)
        }
    }

    func clampOpenLoopResult(
        _ result: AutoGrade.Result,
        scope: AutoGrade.AutoGradeScope,
        baseMaxShadowGreen: Int32
    ) -> AutoGrade.Result {
        var out = result
        if !isGrey && supportsCrossover && (scope == .all || scope == .crossoverOnly) {
            (out.highlightRed, out.highlightGreen, out.highlightBlue) = ClosedLoopSolver.projectHighlightCrossoverRGB(
                (Double(out.highlightRed), Double(out.highlightGreen), Double(out.highlightBlue)),
                limit: highlightCrossLimit
            )
            (out.shadowRed, out.shadowGreen, out.shadowBlue) = ClosedLoopSolver.projectShadowCrossoverRGB(
                (Double(out.shadowRed), Double(out.shadowGreen), Double(out.shadowBlue)),
                limit: shadowCrossLimit,
                maxGreen: maxShadowGreen(base: baseMaxShadowGreen)
            )
        }
        if supportsFrontierProDITone && !isGrey && (scope == .all || scope == .toneOnly) {
            out.frontierShadowSlope = min(max(out.frontierShadowSlope, frontierShadowSlopeRange.lowerBound), frontierShadowSlopeRange.upperBound)
            out.frontierMidtoneSlope = min(max(out.frontierMidtoneSlope, frontierMidtoneSlopeRange.lowerBound), frontierMidtoneSlopeRange.upperBound)
            out.frontierHighlightSlope = min(max(out.frontierHighlightSlope, frontierHighlightSlopeRange.lowerBound), frontierHighlightSlopeRange.upperBound)
        } else {
            out.frontierShadowSlope = 0
            out.frontierMidtoneSlope = 0
            out.frontierHighlightSlope = 0
        }
        return out
    }
}

// MARK: - Concrete Engines (Pakon, Frontier, Slide, B&W)

/// Pakon C-41 / ECN-2 Auto Grade engine (PSI 2.4, PSI 3, PSI 3 Premium; Kodak RA-4 & Modern print LUTs).
public struct PakonAutoGradeEngine: ClosedLoopAutoGradePolicy {
    public let engineKind: ColorEngineKind
    public let printLut: PrintLutKind

    public init(engineKind: ColorEngineKind = .psi3premium, printLut: PrintLutKind = .kodak) {
        self.engineKind = engineKind
        self.printLut = printLut
    }

    public var usesModernRpd: Bool { engineKind.usesRpdTable && printLut == .modern }
    public var usesPreLutRpdInputs: Bool { true }
    public var supportsShadowToe: Bool { true }
    public var cleanCoolCast: Bool { usesModernRpd }
    public var maxToneDeltaFromInitial: Int32 { usesModernRpd ? 130 : 95 }
    public var lightsRange: ClosedRange<Int32> { usesModernRpd ? -95...120 : -95...45 }
    public var whitesRange: ClosedRange<Int32> { usesModernRpd ? -100...120 : -100...55 }
    public var blacksRange: ClosedRange<Int32> { usesModernRpd ? -115...0 : -85...0 }

    public var printProfile: AutoGrade.PrintProfile {
        // Soft-shoulder Modern LUT safely holds a cleaner luminous white point (239) and airy
        // midtone density (142) without blowing out backlit sun flares or hitting Kodak's hard clip wall.
        usesModernRpd
            ? AutoGrade.PrintProfile(
                blackPoint: 3.5, shadowOpenness: 0.0, midtoneBrightness: 142.0, midtoneContrast: 15,
                highlightRolloff: 10.0, whitePoint: 239.0, warmth: 8.0 / 14.0, chroma: 0.190, skinWarmth: 0.10
            )
            : AutoGrade.defaultProfile
    }

    public func loadRpdTable() -> Table3D? {
        guard engineKind.usesRpdTable else { return nil }
        return try? ResourceTableCache.shared.rpdTable(for: engineKind, printLut: printLut)
    }

    public func loadColorConstancyBaseTable() -> Table3D? {
        guard usesModernRpd else { return nil }
        return try? ResourceTableCache.shared.rpdTable(for: engineKind, printLut: .kodak)
    }
}

/// Fuji Frontier (FDIA) C-41 Auto Grade engine with Pro-DI highlight/shadow crossover calibration
/// and optional Pro-DI Gradation slope shaping (`ps`, `pm`, `ph`, enabled by default).
public struct FrontierAutoGradeEngine: ClosedLoopAutoGradePolicy {
    public let proDITone: Bool
    public let look: FrontierLook

    public init(proDITone: Bool = true, look: FrontierLook = .standard) {
        self.proDITone = proDITone
        self.look = look
    }

    public var saturationRange: ClosedRange<Int32> { Adjust.frontierSaturationRange }
    public var supportsZoneTone: Bool { false }
    public var supportsCrossover: Bool { true }
    public var supportsProDIToneOption: Bool { true }
    public var supportsShadowToe: Bool { false }
    public var requiresNonEmptyDirectiveDelta: Bool { true }

    public var rpdGain: Float { 0.52 }
    public var crossoverGain: Float { 0.45 }
    public var saturationStepScale: Float { 1.0 }
    public var highlightCrossLimit: Int32 { 320 }
    public var shadowCrossLimit: Int32 { 60 }
    public var globalOnlySolver: Bool { true }
    public var allowCrossoverOverride: Bool? { true }
    public var maxToneDeltaFromInitial: Int32 { 180 }

    public var supportsFrontierProDITone: Bool { proDITone }
    public var frontierProDISlopeGain: Float { 1.0 }

    /// Computes a conservative solver range for one Pro-DI slope axis (internal units, 10 = 1.0 UI)
    /// that respects the active `FrontierLook`'s baked slope without double-stacking or undoing it.
    static func lookHeadroomRange(
        base: ClosedRange<Int32>,
        lookSlope: Double,
        totalEnvelope: ClosedRange<Int32>
    ) -> ClosedRange<Int32> {
        let baked = Int32((lookSlope * 10.0).rounded())
        var lo = max(base.lowerBound, totalEnvelope.lowerBound - baked)
        var hi = min(base.upperBound, totalEnvelope.upperBound - baked)
        // Restrain counter-look swings so Auto Grade refines rather than negates an intentional look.
        if baked > 0 {
            lo = max(lo, -max(10, 35 - baked))
        } else if baked < 0 {
            hi = min(hi, max(10, 35 + baked))
        }
        guard lo <= hi else { return 0...0 }
        return min(lo, 0)...max(hi, 0)
    }

    public var frontierShadowSlopeRange: ClosedRange<Int32> {
        guard proDITone else { return 0...0 }
        return Self.lookHeadroomRange(
            base: -35...55,
            lookSlope: look.proDISlopes.shadow,
            totalEnvelope: -45...60
        )
    }

    public var frontierMidtoneSlopeRange: ClosedRange<Int32> {
        guard proDITone else { return 0...0 }
        return Self.lookHeadroomRange(
            base: -25...30,
            lookSlope: look.proDISlopes.midtone,
            totalEnvelope: -35...40
        )
    }

    public var frontierHighlightSlopeRange: ClosedRange<Int32> {
        guard proDITone else { return 0...0 }
        return Self.lookHeadroomRange(
            base: -50...25,
            lookSlope: look.proDISlopes.highlight,
            totalEnvelope: -60...35
        )
    }

    public func maxShadowGreen(base: Int32) -> Int32 {
        min(shadowCrossLimit, Int32((Double(base) / Double(crossoverGain)).rounded()))
    }

    func buildWarmStart(
        base: AutoGrade.Result,
        balance: AutoGrade.BalanceSeed,
        sessionBias: Double,
        bwMod: AutoGrade.BWGradeModifiers
    ) -> AutoGrade.Result {
        var warm = base
        let rg = Double(rpdGain)
        let cg = Double(crossoverGain)
        (warm.red, warm.green, warm.blue) = AutoGrade.zeroSumQuantize(
            Double(balance.wbRGB.0) / rg,
            Double(balance.wbRGB.1) / rg,
            Double(balance.wbRGB.2) / rg,
            limit: 420,
            step: 5
        )
        (warm.highlightRed, warm.highlightGreen, warm.highlightBlue) = AutoGrade.zeroSumQuantize(
            Double(balance.hiRGB.0) / cg,
            Double(balance.hiRGB.1) / cg,
            Double(balance.hiRGB.2) / cg,
            limit: 250,
            step: 5
        )
        let rawSh = AutoGrade.zeroSumQuantize(
            Double(balance.shRGB.0) / cg,
            Double(balance.shRGB.1) / cg,
            Double(balance.shRGB.2) / cg,
            limit: shadowCrossLimit,
            step: 5
        )
        (warm.shadowRed, warm.shadowGreen, warm.shadowBlue) = ClosedLoopSolver.projectShadowCrossoverRGB(
            (Double(rawSh.0), Double(rawSh.1), Double(rawSh.2)),
            limit: shadowCrossLimit,
            maxGreen: maxShadowGreen(base: balance.maxShadowGreen)
        )
        warm.brightness = AutoGrade.snapTo5((Double(warm.brightness) + sessionBias) / rg, range: -250...300)
        warm.lights = 0
        warm.darks = 0
        warm.whites = 0
        warm.blacks = 0
        warm.frontierShadowSlope = 0
        warm.frontierMidtoneSlope = 0
        warm.frontierHighlightSlope = 0
        return warm
    }

    public func applyToneExtras(grade: AutoGrade.Result, to adjust: inout Adjust) {
        // Leave Fuji's automatic Hyper-Tone (`ht = .auto`) undisturbed by manual Hyper-Tone offsets.
        adjust.frontierHighlights = 0
        adjust.frontierShadows = 0
        if proDITone {
            let slR = Adjust.frontierSlopeRange
            adjust.frontierShadowSlope = min(max(grade.frontierShadowSlope, slR.lowerBound), slR.upperBound)
            adjust.frontierMidtoneSlope = min(max(grade.frontierMidtoneSlope, slR.lowerBound), slR.upperBound)
            adjust.frontierHighlightSlope = min(max(grade.frontierHighlightSlope, slR.lowerBound), slR.upperBound)
        } else {
            adjust.frontierShadowSlope = 0
            adjust.frontierMidtoneSlope = 0
            adjust.frontierHighlightSlope = 0
        }
    }

    public func propagateAnchorToneExtras(
        from anchor: Adjust,
        relativeTo base: AutoGrade.Result?,
        to adjust: inout Adjust
    ) {
        let htR = Adjust.frontierHyperToneRange
        let slR = Adjust.frontierSlopeRange
        adjust.frontierHighlights = min(max(anchor.frontierHighlights, htR.lowerBound), htR.upperBound)
        adjust.frontierShadows = min(max(anchor.frontierShadows, htR.lowerBound), htR.upperBound)
        if let base {
            func relClamp(_ target: Int32, _ anchorVal: Int32, _ baseVal: Int32) -> Int32 {
                let sum = Int64(target) + (Int64(anchorVal) - Int64(baseVal))
                return Int32(min(max(sum, Int64(slR.lowerBound)), Int64(slR.upperBound)))
            }
            adjust.frontierShadowSlope = relClamp(adjust.frontierShadowSlope, anchor.frontierShadowSlope, base.frontierShadowSlope)
            adjust.frontierMidtoneSlope = relClamp(adjust.frontierMidtoneSlope, anchor.frontierMidtoneSlope, base.frontierMidtoneSlope)
            adjust.frontierHighlightSlope = relClamp(adjust.frontierHighlightSlope, anchor.frontierHighlightSlope, base.frontierHighlightSlope)
        } else {
            adjust.frontierShadowSlope = min(max(anchor.frontierShadowSlope, slR.lowerBound), slR.upperBound)
            adjust.frontierMidtoneSlope = min(max(anchor.frontierMidtoneSlope, slR.lowerBound), slR.upperBound)
            adjust.frontierHighlightSlope = min(max(anchor.frontierHighlightSlope, slR.lowerBound), slR.upperBound)
        }
    }

    public func sanitize(_ adjust: inout Adjust) {
        adjust.lights = 0
        adjust.darks = 0
        adjust.whites = 0
        adjust.blacks = 0
        adjust.clahe = 0
        adjust.shadowToe = nil
        adjust.saturation = clampSaturation(adjust.saturation)
    }

    public func sanitize(directive: AutoGrade.DirectorRollDirective) -> AutoGrade.DirectorRollDirective {
        var out = directive
        out.lightsDelta = 0
        out.darksDelta = 0
        out.whitesDelta = 0
        out.blacksDelta = 0
        out.saturationDelta = min(
            max(out.saturationDelta, Int(Adjust.frontierSaturationRange.lowerBound)),
            Int(Adjust.frontierSaturationRange.upperBound)
        )
        return out
    }
}

/// E-6 Reversal Slide Auto Grade engine delegating to `SlideAutoGrade` with roll-wide median saturation.
public struct SlideAutoGradeEngine: AutoGradeEngine {
    public init() {}

    public var isSlide: Bool { true }
    public var supportsShadowToe: Bool { false }

    public func solveRoll(
        frames: [AutoGrade.FrameInputV2],
        options: AutoGrade.SolveOptions
    ) -> AutoGrade.SolveOutputV2 {
        guard !frames.isEmpty else { return AutoGrade.SolveOutputV2() }
        let sessionSummary = AutoGrade.buildSessionSummary(frames: frames, options: options)
        var sessionByFrame: [Int: Int] = [:]
        for cluster in sessionSummary.sessions {
            for frameIdx in cluster.frameIndices { sessionByFrame[frameIdx] = cluster.sessionID }
        }
        var results: [Int: AutoGrade.AutoGradeResultV2] = [:]
        results.reserveCapacity(frames.count)
        for input in frames {
            var v2 = SlideAutoGrade.solve(
                stats: input.stats,
                moodMode: options.moodMode,
                scope: options.scope,
                filmPhysics: options.filmPhysics,
                tasteBias: options.tasteBias,
                semanticContext: input.semantic
            )
            v2.diagnosis.sessionID = sessionByFrame[input.index] ?? 0
            results[input.index] = v2
        }
        if frames.count >= 2 && (options.scope == .all || options.scope == .colorOnly) {
            let sats = frames.compactMap { results[$0.index]?.result.saturation }.sorted()
            if !sats.isEmpty {
                let rollSlideSat = sats[sats.count / 2]
                for input in frames {
                    results[input.index]?.result.saturation = rollSlideSat
                }
            }
        }
        return AutoGrade.SolveOutputV2(
            results: results,
            sessionAssignments: sessionByFrame,
            sessionSummary: sessionSummary
        )
    }
}

/// B&W Zone System Auto Grade engine delegating to `BWZoneSystem`.
public struct BWAutoGradeEngine: AutoGradeEngine {
    public init() {}

    public var isGrey: Bool { true }
    public var supportsShadowToe: Bool { false }
    public var supportsCrossover: Bool { false }

    public func afterApplyAll(to adjust: inout Adjust, bwGrade: BWGrade?) {
        if let bwGrade {
            adjust.tone = BWZoneSystem.recommendedTone(for: bwGrade)
        }
    }

    public func solveRoll(
        frames: [AutoGrade.FrameInputV2],
        options: AutoGrade.SolveOptions
    ) -> AutoGrade.SolveOutputV2 {
        guard !frames.isEmpty else { return AutoGrade.SolveOutputV2() }
        let sessionSummary = AutoGrade.buildSessionSummary(frames: frames, options: options)
        var sessionByFrame: [Int: Int] = [:]
        for cluster in sessionSummary.sessions {
            for frameIdx in cluster.frameIndices { sessionByFrame[frameIdx] = cluster.sessionID }
        }
        var results: [Int: AutoGrade.AutoGradeResultV2] = [:]
        results.reserveCapacity(frames.count)
        for input in frames {
            let zoneMetrics = input.image.map { BWZoneMetrics.compute(from: $0) }
            var v2 = BWZoneSystem.solve(
                stats: input.stats,
                grade: options.bwGrade,
                moodMode: options.moodMode,
                scope: options.scope,
                tasteBias: options.tasteBias,
                zoneMetrics: zoneMetrics
            )
            v2.diagnosis.sessionID = sessionByFrame[input.index] ?? 0
            results[input.index] = v2
        }
        return AutoGrade.SolveOutputV2(
            results: results,
            sessionAssignments: sessionByFrame,
            sessionSummary: sessionSummary
        )
    }
}

/// Internal closed-loop policy used when `AutoGrade.solveV2` is invoked directly on B&W frames.
struct BWClosedLoopPolicy: ClosedLoopAutoGradePolicy {
    var isGrey: Bool { true }
    var supportsCrossover: Bool { false }
    var supportsShadowToe: Bool { false }
    var maxToneDeltaFromInitial: Int32 { 75 }
    var lightsRange: ClosedRange<Int32> { -220...180 }
    var whitesRange: ClosedRange<Int32> { -200...180 }
    var blacksRange: ClosedRange<Int32> { -200...160 }
    var defaultContrastRange: ClosedRange<Int32> { -60...240 }

    func darksRange(hasFaces: Bool, darkFrac: Double, maxSafeShadowLift: Int32) -> ClosedRange<Int32> {
        -180...maxSafeShadowLift
    }

    func buildWarmStart(
        base: AutoGrade.Result,
        balance: AutoGrade.BalanceSeed,
        sessionBias: Double,
        bwMod: AutoGrade.BWGradeModifiers
    ) -> AutoGrade.Result {
        var warm = base
        warm.contrast = AutoGrade.snapTo5(Double(warm.contrast) * bwMod.contrastScale + bwMod.contrastOffset, range: -80...260)
        warm.brightness = AutoGrade.snapTo5(Double(warm.brightness) + bwMod.brightnessOffset, range: -200...240)
        warm.whites = AutoGrade.snapTo5(Double(warm.whites) + bwMod.whitesOffset, deadzone: 6.0, range: -200...180)
        warm.blacks = AutoGrade.snapTo5(Double(warm.blacks) + bwMod.blacksOffset, deadzone: 6.0, range: -200...160)
        return warm
    }
}

/// Internal closed-loop policy used when `AutoGrade.solveV2` is invoked directly on Slide frames.
struct SlideClosedLoopPolicy: ClosedLoopAutoGradePolicy {
    var isSlide: Bool { true }
    var supportsShadowToe: Bool { false }
}

// MARK: - Single Engine Factory

public enum AutoGradeEngines {
    public static func directiveHasAnyDelta(_ d: AutoGrade.DirectorRollDirective) -> Bool {
        d.suggestedBWGrade != nil
            || d.redDelta != 0 || d.greenDelta != 0 || d.blueDelta != 0
            || d.brightnessDelta != 0 || d.contrastDelta != 0 || d.saturationDelta != 0
            || d.lightsDelta != 0 || d.darksDelta != 0 || d.whitesDelta != 0 || d.blacksDelta != 0
            || d.highlightRedDelta != 0 || d.highlightGreenDelta != 0 || d.highlightBlueDelta != 0
            || d.shadowRedDelta != 0 || d.shadowGreenDelta != 0 || d.shadowBlueDelta != 0
    }

    /// Resolve the top-level Auto Grade engine for a roll (`BW`, `Slide`, `Frontier`, or `Pakon`).
    public static func resolve(
        isGrey: Bool,
        isSlide: Bool,
        engineKind: ColorEngineKind,
        printLut: PrintLutKind = .kodak,
        frontierProDITone: Bool = true,
        frontierLook: FrontierLook = .standard
    ) -> any AutoGradeEngine {
        if isGrey { return BWAutoGradeEngine() }
        if isSlide { return SlideAutoGradeEngine() }
        if engineKind == .frontier {
            return FrontierAutoGradeEngine(proDITone: frontierProDITone, look: frontierLook)
        }
        return PakonAutoGradeEngine(engineKind: engineKind, printLut: printLut)
    }

    /// Resolve the closed-loop policy used inside `AutoGrade.solveV2`.
    static func resolveClosedLoop(
        isGrey: Bool,
        isSlide: Bool,
        engineKind: ColorEngineKind,
        printLut: PrintLutKind = .kodak,
        frontierProDITone: Bool = true,
        frontierLook: FrontierLook = .standard
    ) -> any ClosedLoopAutoGradePolicy {
        if isGrey { return BWClosedLoopPolicy() }
        if isSlide { return SlideClosedLoopPolicy() }
        if engineKind == .frontier {
            return FrontierAutoGradeEngine(proDITone: frontierProDITone, look: frontierLook)
        }
        return PakonAutoGradeEngine(engineKind: engineKind, printLut: printLut)
    }
}
