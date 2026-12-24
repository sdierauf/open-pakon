import Foundation
import simd
import PakonImageCore

/// Film stock & emulsion aging physics model consuming `AutoGrade.FilmPhysicsInput`.
/// Detects base-fog / orange-mask drift, classifies process priors, and estimates frame EV shift.
public enum FilmPhysics {
    public enum EmulsionClass: String, Codable, Equatable, Hashable, Sendable {
        case c41ColorNegative, ecn2CinemaNegative, bwNegative, reversalSlide, experimental
    }

    public struct FilmPhysicsProfile: Equatable, Sendable {
        public var emulsionClass: EmulsionClass
        public var stockLabel: String
        public var nominalISO: UInt32?
        /// Base-fog / orange-mask aging score in `[0.0, 1.0]` (`0` = fresh, `>= 0.35` = aged, `>= 0.65` = expired).
        public var agingScore: Double
        public var baseFogNote: String?
        public var dminMaskRatio: SIMD3<Double>?
        public var highlightCrossoverPrior, shadowCrossoverPrior: SIMD3<Double>
        public var contrastPriorScale, saturationPriorOffset: Double
        public var recommendedCCTKelvin: Double?
        public var isTungstenBalanced: Bool
        public var thinNegativeNoiseFloor: Double
        public var maxSafeShadowLift: Int32

        public init(
            emulsionClass: EmulsionClass, stockLabel: String, nominalISO: UInt32? = nil,
            agingScore: Double = 0, baseFogNote: String? = nil, dminMaskRatio: SIMD3<Double>? = nil,
            highlightCrossoverPrior: SIMD3<Double> = .zero, shadowCrossoverPrior: SIMD3<Double> = .zero,
            contrastPriorScale: Double = 1.0, saturationPriorOffset: Double = 0.0,
            recommendedCCTKelvin: Double? = 5500.0,
            isTungstenBalanced: Bool = false, thinNegativeNoiseFloor: Double = 0.0, maxSafeShadowLift: Int32 = 120
        ) {
            self.emulsionClass = emulsionClass; self.stockLabel = stockLabel; self.nominalISO = nominalISO
            self.agingScore = agingScore; self.baseFogNote = baseFogNote; self.dminMaskRatio = dminMaskRatio
            self.highlightCrossoverPrior = highlightCrossoverPrior; self.shadowCrossoverPrior = shadowCrossoverPrior
            self.contrastPriorScale = contrastPriorScale; self.saturationPriorOffset = saturationPriorOffset
            self.recommendedCCTKelvin = recommendedCCTKelvin
            self.isTungstenBalanced = isTungstenBalanced; self.thinNegativeNoiseFloor = thinNegativeNoiseFloor
            self.maxSafeShadowLift = maxSafeShadowLift
        }
    }

    /// Returns true if `dmin` is missing, malformed, non-positive, or the placeholder sentinel `[1, 1, 1]`.
    public static func isSentinelDmin(_ dmin: [Float]?) -> Bool {
        guard let d = dmin, d.count >= 3, d[0].isFinite, d[1].isFinite, d[2].isFinite,
              d[0] > 0, d[1] > 0, d[2] > 0 else { return true }
        return abs(d[0] - 1) < 1e-4 && abs(d[1] - 1) < 1e-4 && abs(d[2] - 1) < 1e-4
    }

    /// Estimates exposure shift in stops (EV) from median sRGB luma `y50` relative to `targetMidLuma`.
    public static func estimateEVShift(stats: AutoGrade.FrameStats, targetMidLuma: Double = 136.0) -> Double {
        let yLin = max(Double(Oklab.srgbToLinear(Float(min(max(stats.y50, 1), 255) / 255))), 1e-4)
        let tLin = max(Double(Oklab.srgbToLinear(Float(targetMidLuma / 255))), 1e-4)
        let ev = log2(yLin / tLin)
        return ev.isFinite ? min(max(ev, -4), 4) : 0
    }

    /// Classifies film stock, aging score, and crossover/tone priors from `FilmPhysicsInput`.
    public static func analyze(
        input: AutoGrade.FilmPhysicsInput?, stats: AutoGrade.FrameStats? = nil,
        isGrey: Bool = false, isSlide: Bool = false
    ) -> FilmPhysicsProfile {
        let rawName = input?.filmStockName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lower = rawName.lowercased(), iso = input?.nominalISO
        let effGrey = isGrey || (input?.isGrey ?? false)
        let effSlide = !effGrey && (isSlide || (input?.isSlide ?? false))
        let isTungsten = matches(lower, ["500t", "800t", "200t", "320t", "160t", "tungsten"])

        let emulsion: EmulsionClass
        var contrastScale = 1.0, satOffset = 0.0
        var hiPrior = SIMD3<Double>.zero, shPrior = SIMD3<Double>.zero

        if effGrey || matches(lower, ["hp5", "fp4", "tri-x", "trix", "t-max", "tmax", "delta", "acros", "xp2", "fomapan", "kentmere", "double-x", "pan ", "panf", "ortho", "b&w", "bw"]) {
            emulsion = .bwNegative; contrastScale = 1.05
        } else if effSlide || matches(lower, ["ektachrome", "velvia", "provia", "kodachrome", "e-6", "e6", "slide", "chrome"]) {
            emulsion = .reversalSlide; contrastScale = 1.08; satOffset = 0.1
        } else if matches(lower, ["phoenix", "redscale", "purple", "metropolis", "turquoise", "aerochrome", "harman"]) {
            emulsion = .experimental; contrastScale = 0.96
        } else if (input?.isECN2 ?? false) || matches(lower, ["ecn", "vision3", "500t", "250d", "200t", "50d", "cinestill", "800t", "400d", "320t"]) {
            emulsion = .ecn2CinemaNegative; contrastScale = 0.86; satOffset = -0.20
        } else {
            emulsion = .c41ColorNegative
        }

        var aging = 0.0
        var ratioVec: SIMD3<Double>?
        var note: String?
        if !isSentinelDmin(input?.dmin), let d = input?.dmin {
            let dv = SIMD3<Double>(Double(d[0]), Double(d[1]), Double(d[2]))
            let scale = dv.max() > 2 ? 65535.0 : 1.0
            let meanNorm = ((dv.x + dv.y + dv.z) / 3) / scale
            let rg = dv.x / max(dv.y, 1e-6), bg = dv.z / max(dv.y, 1e-6)
            ratioVec = SIMD3<Double>(rg, 1, bg)

            let fog: Double, drift: Double
            switch emulsion {
            case .c41ColorNegative, .ecn2CinemaNegative:
                fog = min(max((0.44 - meanNorm) / 0.26, 0), 1)
                drift = min(max(0.55 * (max(0, 1.15 - rg) / 0.35 + max(0, rg - 1.90) / 0.60
                    + max(0, 0.50 - bg) / 0.25 + max(0, bg - 0.96) / 0.35), 0), 1)
            case .bwNegative:
                fog = min(max((0.55 - meanNorm) / 0.30, 0), 1)
                drift = min(max((abs(rg - 1) + abs(bg - 1)) * 0.8, 0), 1)
            case .reversalSlide:
                fog = min(max((0.68 - meanNorm) / 0.35, 0), 1)
                drift = min(max((abs(rg - 1) + abs(bg - 1)) * 1.2, 0), 1)
            case .experimental:
                fog = min(max((0.35 - meanNorm) / 0.22, 0), 0.8)
                drift = 0
            }
            aging = min(max(0.62 * fog + 0.38 * drift, 0), 1)
            if aging > 0.15, let s = stats, s.y02 > 18, (s.y98 - s.y02) < 175 { aging = min(1, aging + 0.12) }
            if aging >= 0.65 { note = "Heavy base fog / expired mask shift (\(Int((aging * 100).rounded()))%)" }
            else if aging >= 0.35 { note = "Moderate emulsion aging / mask drift (\(Int((aging * 100).rounded()))%)" }

            if aging >= 0.30 && (emulsion == .c41ColorNegative || emulsion == .ecn2CinemaNegative) {
                let sev = (aging - 0.30) / 0.70
                let bgSkew = min(max(0.70 - bg, -0.35), 0.35)
                let shR = -0.010 * sev, shG = 0.012 * sev + 0.008 * max(0, bgSkew)
                shPrior += SIMD3<Double>(shR, shG, -(shR + shG))
                let hiR = 0.008 * sev, hiG = -0.010 * sev
                hiPrior += SIMD3<Double>(hiR, hiG, -(hiR + hiG))
                contrastScale = min(1.12, contrastScale + 0.08 * sev)
            }
        }
        if let iso, iso >= 800, emulsion != .bwNegative { contrastScale = min(contrastScale, 0.96) }

        let label: String = !rawName.isEmpty ? rawName : {
            switch emulsion {
            case .bwNegative: return iso.map { "B&W ISO \($0)" } ?? "B&W Negative"
            case .reversalSlide: return iso.map { "Slide ISO \($0)" } ?? "Reversal Slide"
            case .ecn2CinemaNegative: return iso.map { "ECN-2 Cinema ISO \($0)" } ?? "ECN-2 Cinema"
            case .experimental: return "Experimental Negative"
            case .c41ColorNegative: return iso.map { "C-41 ISO \($0)" } ?? "C-41 Negative"
            }
        }()
        let isoTerm: Double = iso.map { $0 >= 1600 ? 0.40 : ($0 >= 800 ? 0.25 : ($0 >= 400 ? 0.10 : 0)) } ?? 0
        let thinTerm = stats.map { smoothstep(95, 55, $0.y50) * smoothstep(22, 6, $0.y05) * 0.45 } ?? 0
        let noiseFloor = min(max(aging * 0.45 + isoTerm + thinTerm, 0), 1)
        return FilmPhysicsProfile(
            emulsionClass: emulsion, stockLabel: label, nominalISO: iso,
            agingScore: aging, baseFogNote: note, dminMaskRatio: ratioVec,
            highlightCrossoverPrior: hiPrior, shadowCrossoverPrior: shPrior,
            contrastPriorScale: contrastScale, saturationPriorOffset: satOffset,
            recommendedCCTKelvin: emulsion == .bwNegative ? nil : (isTungsten ? 3200 : 5500),
            isTungstenBalanced: isTungsten, thinNegativeNoiseFloor: noiseFloor,
            maxSafeShadowLift: min(max(Int32((120 - 80 * noiseFloor).rounded()), 35), 120)
        )
    }

    private static func smoothstep(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let d = e1 - e0
        guard abs(d) >= 1e-12 else { return x >= e1 ? 1 : 0 }
        let t = min(max((x - e0) / d, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func matches(_ s: String, _ needles: [String]) -> Bool {
        !s.isEmpty && needles.contains { s.contains($0) }
    }
}
