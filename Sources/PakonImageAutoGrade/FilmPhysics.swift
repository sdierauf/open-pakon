import Foundation
import simd
import PakonImageCore

/// Film stock & emulsion aging physics model consuming `AutoGrade.FilmPhysicsInput`.
/// Detects base-fog / orange-mask drift, classifies process priors (C-41, ECN-2, B&W, Slide, Experimental),
/// and estimates frame exposure EV shift.
public enum FilmPhysics {
    public enum EmulsionClass: String, Codable, Equatable, Hashable, Sendable {
        case c41ColorNegative
        case ecn2CinemaNegative
        case bwNegative
        case reversalSlide
        case experimental
    }

    public struct FilmPhysicsProfile: Equatable, Sendable {
        public var emulsionClass: EmulsionClass
        public var stockLabel: String
        public var nominalISO: UInt32?
        /// Base-fog / orange-mask aging score in `[0.0, 1.0]` (`0` = fresh, `>= 0.35` = aged, `>= 0.65` = expired/fogged).
        public var agingScore: Double
        public var baseFogNote: String?
        /// Normalized `dmin / dmin.g` ratio when valid non-sentinel `dmin` is supplied.
        public var dminMaskRatio: SIMD3<Double>?
        /// Zero-centered log10 highlight crossover compensation prior.
        public var highlightCrossoverPrior: SIMD3<Double>
        /// Zero-centered log10 shadow crossover compensation prior.
        public var shadowCrossoverPrior: SIMD3<Double>
        /// Multiplicative contrast prior (`< 1` softer ECN-2/fogged shoulder, `> 1` punchier slide/classic).
        public var contrastPriorScale: Double
        /// Additive saturation bias prior (in slider steps, e.g. `-0.25` ECN-2, `+0.25` Ektar).
        public var saturationPriorOffset: Double
        public var preferredLabLook: LabLookKind
        public var recommendedCCTKelvin: Double?
        public var isTungstenBalanced: Bool
        /// Estimated shadow noise floor risk in `[0.0, 1.0]` combining aging, high ISO, and thin density.
        public var thinNegativeNoiseFloor: Double
        /// Recommended maximum safe shadow lift (slider units in `[35, 120]`).
        public var maxSafeShadowLift: Int32

        public init(
            emulsionClass: EmulsionClass,
            stockLabel: String,
            nominalISO: UInt32? = nil,
            agingScore: Double = 0.0,
            baseFogNote: String? = nil,
            dminMaskRatio: SIMD3<Double>? = nil,
            highlightCrossoverPrior: SIMD3<Double> = .zero,
            shadowCrossoverPrior: SIMD3<Double> = .zero,
            contrastPriorScale: Double = 1.0,
            saturationPriorOffset: Double = 0.0,
            preferredLabLook: LabLookKind = .pakon,
            recommendedCCTKelvin: Double? = 5500.0,
            isTungstenBalanced: Bool = false,
            thinNegativeNoiseFloor: Double = 0.0,
            maxSafeShadowLift: Int32 = 120
        ) {
            self.emulsionClass = emulsionClass
            self.stockLabel = stockLabel
            self.nominalISO = nominalISO
            self.agingScore = agingScore
            self.baseFogNote = baseFogNote
            self.dminMaskRatio = dminMaskRatio
            self.highlightCrossoverPrior = highlightCrossoverPrior
            self.shadowCrossoverPrior = shadowCrossoverPrior
            self.contrastPriorScale = contrastPriorScale
            self.saturationPriorOffset = saturationPriorOffset
            self.preferredLabLook = preferredLabLook
            self.recommendedCCTKelvin = recommendedCCTKelvin
            self.isTungstenBalanced = isTungstenBalanced
            self.thinNegativeNoiseFloor = thinNegativeNoiseFloor
            self.maxSafeShadowLift = maxSafeShadowLift
        }
    }

    /// Returns true if `dmin` is missing, malformed, non-positive, or the placeholder sentinel `[1, 1, 1]`.
    public static func isSentinelDmin(_ dmin: [Float]?) -> Bool {
        guard let d = dmin, d.count >= 3,
              d[0].isFinite, d[1].isFinite, d[2].isFinite,
              d[0] > 0, d[1] > 0, d[2] > 0 else {
            return true
        }
        return abs(d[0] - 1.0) < 1e-4 && abs(d[1] - 1.0) < 1e-4 && abs(d[2] - 1.0) < 1e-4
    }

    /// Estimates exposure shift in stops (EV) from median sRGB luma `y50` relative to `targetMidLuma`.
    /// Negative = underexposed (frame darker than target), positive = overexposed (frame brighter than target).
    public static func estimateEVShift(stats: AutoGrade.FrameStats, targetMidLuma: Double = 136.0) -> Double {
        let yLin = max(Double(Oklab.srgbToLinear(Float(min(max(stats.y50, 1.0), 255.0) / 255.0))), 1e-4)
        let tLin = max(Double(Oklab.srgbToLinear(Float(targetMidLuma / 255.0))), 1e-4)
        let ev = log2(yLin / tLin)
        guard ev.isFinite else { return 0.0 }
        return min(max(ev, -4.0), 4.0)
    }

    /// Classifies film stock, aging score, and crossover/tone priors from `FilmPhysicsInput`.
    public static func analyze(
        input: AutoGrade.FilmPhysicsInput?,
        stats: AutoGrade.FrameStats? = nil,
        fallbackFlavor: AutoGrade.Flavor = .pakon,
        isGrey: Bool = false,
        isSlide: Bool = false
    ) -> FilmPhysicsProfile {
        let rawName = input?.filmStockName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = rawName.lowercased()
        let iso = input?.nominalISO
        let effectiveGrey = isGrey || (input?.isGrey ?? false)
        let effectiveSlide = !effectiveGrey && (isSlide || (input?.isSlide ?? false))
        let explicitECN2 = (input?.isECN2 ?? false) || fallbackFlavor == .ecn2

        // Classify emulsion family
        let emulsionClass: EmulsionClass
        let isTungsten: Bool
        var preferredLook: LabLookKind = fallbackFlavor.labLookKind
        var contrastScale: Double = 1.0
        var satOffset: Double = 0.0
        var hiPrior = SIMD3<Double>.zero
        var shPrior = SIMD3<Double>.zero

        let looksLikeBW = effectiveGrey || matchesAny(lower, [
            "hp5", "fp4", "tri-x", "trix", "t-max", "tmax", "delta", "acros",
            "xp2", "fomapan", "kentmere", "double-x", "pan ", "panf", "ortho", "b&w", "bw"
        ])
        let looksLikeECN2 = explicitECN2 || matchesAny(lower, [
            "ecn", "vision3", "500t", "250d", "200t", "50d", "cinestill", "800t", "400d", "320t"
        ])
        let looksLikeSlide = effectiveSlide || matchesAny(lower, [
            "ektachrome", "velvia", "provia", "kodachrome", "e-6", "e6", "slide", "chrome"
        ])
        let looksLikeExperimental = matchesAny(lower, [
            "phoenix", "redscale", "purple", "metropolis", "turquoise", "aerochrome", "harman"
        ])

        isTungsten = matchesAny(lower, ["500t", "800t", "200t", "320t", "160t", "tungsten"])

        if looksLikeBW {
            emulsionClass = .bwNegative
            preferredLook = .none
            contrastScale = 1.05
        } else if looksLikeSlide {
            emulsionClass = .reversalSlide
            preferredLook = .pakon
            contrastScale = 1.08
            satOffset = 0.1
        } else if looksLikeExperimental {
            emulsionClass = .experimental
            preferredLook = .nlp
            contrastScale = 0.96
            hiPrior = SIMD3<Double>(0.0, 0.0, 0.0)
            shPrior = SIMD3<Double>(0.0, 0.0, 0.0)
        } else if looksLikeECN2 {
            emulsionClass = .ecn2CinemaNegative
            preferredLook = .ecn2Cinema
            contrastScale = 0.86
            satOffset = -0.20
            // Creative ECN-2 split-toning lives in FlavorProfile(.ecn2) and LabLookKind.ecn2Cinema;
            // keep fresh physics crossover priors zero (aging crossover is added below when agingScore >= 0.30).
            hiPrior = .zero
            shPrior = .zero
        } else {
            emulsionClass = .c41ColorNegative
            if matchesAny(lower, ["portra", "400h", "pro400h"]) {
                preferredLook = .noritsu
                contrastScale = 0.95
            } else if matchesAny(lower, ["ektar"]) {
                preferredLook = .frontier
                contrastScale = 1.06
                satOffset = 0.60
            } else if matchesAny(lower, ["superia", "ultramax"]) {
                preferredLook = .pakon
                contrastScale = 1.02
                satOffset = 0.25
            } else if matchesAny(lower, ["gold", "colorplus"]) {
                preferredLook = .pakon
                satOffset = 0.10
            }
        }

        // Aging & orange-mask base-fog analysis from `dmin`
        var agingScore = 0.0
        var ratioVec: SIMD3<Double>? = nil
        var baseFogNote: String? = nil

        if !isSentinelDmin(input?.dmin), let d = input?.dmin {
            let dr = Double(d[0])
            let dg = Double(d[1])
            let db = Double(d[2])
            let maxChan = max(dr, max(dg, db))
            let scale = maxChan > 2.0 ? 65535.0 : 1.0
            let meanNorm = ((dr + dg + db) / 3.0) / scale
            let rOverG = dr / max(dg, 1e-6)
            let bOverG = db / max(dg, 1e-6)
            ratioVec = SIMD3<Double>(rOverG, 1.0, bOverG)

            var fogDrop = 0.0
            var maskDrift = 0.0
            switch emulsionClass {
            case .c41ColorNegative, .ecn2CinemaNegative:
                // Fresh C-41/ECN-2 orange mask typically shows high base transmittance (~0.45–0.85)
                // with R/G in [1.20, 1.85] and B/G in [0.52, 0.90].
                fogDrop = min(max((0.44 - meanNorm) / 0.26, 0.0), 1.0)
                let rgDrift = max(0.0, 1.15 - rOverG) / 0.35 + max(0.0, rOverG - 1.90) / 0.60
                let bgDrift = max(0.0, 0.50 - bOverG) / 0.25 + max(0.0, bOverG - 0.96) / 0.35
                maskDrift = min(max(0.55 * (rgDrift + bgDrift), 0.0), 1.0)
            case .bwNegative:
                fogDrop = min(max((0.55 - meanNorm) / 0.30, 0.0), 1.0)
                maskDrift = min(max((abs(rOverG - 1.0) + abs(bOverG - 1.0)) * 0.8, 0.0), 1.0)
            case .reversalSlide:
                fogDrop = min(max((0.68 - meanNorm) / 0.35, 0.0), 1.0)
                maskDrift = min(max((abs(rOverG - 1.0) + abs(bOverG - 1.0)) * 1.2, 0.0), 1.0)
            case .experimental:
                // Experimental stocks intentionally alter base color; use transmittance drop only.
                fogDrop = min(max((0.35 - meanNorm) / 0.22, 0.0), 0.8)
                maskDrift = 0.0
            }

            agingScore = min(max(0.62 * fogDrop + 0.38 * maskDrift, 0.0), 1.0)

            // Corroborate with heavily lifted toe / foggy contrast only if dmin already hints aging
            if agingScore > 0.15, let s = stats, s.y02 > 18.0, (s.y98 - s.y02) < 175.0 {
                agingScore = min(1.0, agingScore + 0.12)
            }

            if agingScore >= 0.65 {
                baseFogNote = "Heavy base fog / expired mask shift (\(Int((agingScore * 100).rounded()))%)"
            } else if agingScore >= 0.35 {
                baseFogNote = "Moderate emulsion aging / mask drift (\(Int((agingScore * 100).rounded()))%)"
            }

            // Aging crossover priors (expired C-41/ECN-2 shifts green/cyan in shadows, magenta/warm in highlights)
            if agingScore >= 0.30 && (emulsionClass == .c41ColorNegative || emulsionClass == .ecn2CinemaNegative) {
                let sev = (agingScore - 0.30) / 0.70
                let bgSkew = min(max(0.70 - bOverG, -0.35), 0.35)
                let shR = -0.010 * sev
                let shG = 0.012 * sev + 0.008 * max(0.0, bgSkew)
                let shB = -(shR + shG)
                shPrior += SIMD3<Double>(shR, shG, shB)

                let hiR = 0.008 * sev
                let hiG = -0.010 * sev
                let hiB = -(hiR + hiG)
                hiPrior += SIMD3<Double>(hiR, hiG, hiB)

                // Aged/fogged negatives often benefit from slight contrast recovery without clipping fog toe
                contrastScale = min(1.12, contrastScale + 0.08 * sev)
            }
        }

        // High-ISO stocks benefit from slightly gentler shadow push & contrast curve
        if let iso = iso, iso >= 800, emulsionClass != .bwNegative {
            contrastScale = min(contrastScale, 0.96)
        }

        let label: String
        if !rawName.isEmpty {
            label = rawName
        } else {
            switch emulsionClass {
            case .bwNegative: label = iso.map { "B&W ISO \($0)" } ?? "B&W Negative"
            case .reversalSlide: label = iso.map { "Slide ISO \($0)" } ?? "Reversal Slide"
            case .ecn2CinemaNegative: label = iso.map { "ECN-2 Cinema ISO \($0)" } ?? "ECN-2 Cinema"
            case .experimental: label = "Experimental Negative"
            case .c41ColorNegative: label = iso.map { "C-41 ISO \($0)" } ?? "C-41 Negative"
            }
        }

        let recCCT: Double? = (emulsionClass == .bwNegative) ? nil : (isTungsten ? 3200.0 : 5500.0)

        let ageTerm = agingScore * 0.45
        let isoTerm: Double = {
            guard let iso else { return 0.0 }
            if iso >= 1600 { return 0.40 }
            if iso >= 800 { return 0.25 }
            if iso >= 400 { return 0.10 }
            return 0.0
        }()
        let thinTerm: Double = {
            guard let s = stats else { return 0.0 }
            return smoothstep(95.0, 55.0, s.y50) * smoothstep(22.0, 6.0, s.y05) * 0.45
        }()
        let thinNoiseFloor = min(max(ageTerm + isoTerm + thinTerm, 0.0), 1.0)
        let maxSafeShadowLift = min(max(Int32((120.0 - 80.0 * thinNoiseFloor).rounded()), 35), 120)

        return FilmPhysicsProfile(
            emulsionClass: emulsionClass,
            stockLabel: label,
            nominalISO: iso,
            agingScore: agingScore,
            baseFogNote: baseFogNote,
            dminMaskRatio: ratioVec,
            highlightCrossoverPrior: hiPrior,
            shadowCrossoverPrior: shPrior,
            contrastPriorScale: contrastScale,
            saturationPriorOffset: satOffset,
            preferredLabLook: preferredLook,
            recommendedCCTKelvin: recCCT,
            isTungstenBalanced: isTungsten,
            thinNegativeNoiseFloor: thinNoiseFloor,
            maxSafeShadowLift: maxSafeShadowLift
        )
    }

    private static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let denom = e1 - e0
        guard abs(denom) >= 1e-12 else { return x >= e1 ? 1.0 : 0.0 }
        let t = min(max((x - e0) / denom, 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    private static func matchesAny(_ haystack: String, _ needles: [String]) -> Bool {
        guard !haystack.isEmpty else { return false }
        for needle in needles {
            if haystack.contains(needle) { return true }
        }
        return false
    }
}
