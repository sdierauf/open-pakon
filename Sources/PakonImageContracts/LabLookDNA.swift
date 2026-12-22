import Foundation

/// Parametric print-paper density & dye-crossover curve shared by `PakonImageColour` (`ICC`)
/// and `PakonImageAutoGrade` (`ClosedLoopSolver`) so the solver sees the exact post-DNA tone curve.
public struct LabLookDNA: Sendable, Equatable {
    public let contrast: Float
    public let toe: Float
    public let shoulder: Float
    public let midLift: Float
    public let shA: Float
    public let shB: Float
    public let midA: Float
    public let midB: Float
    public let hiA: Float
    public let hiB: Float
    public let chromaScale: Float
    public let skinPeachA: Float
    public let skinPeachB: Float
    public let greenTwist: Float

    public init(
        contrast: Float,
        toe: Float,
        shoulder: Float,
        midLift: Float,
        shA: Float,
        shB: Float,
        midA: Float,
        midB: Float,
        hiA: Float,
        hiB: Float,
        chromaScale: Float,
        skinPeachA: Float,
        skinPeachB: Float,
        greenTwist: Float
    ) {
        self.contrast = contrast
        self.toe = toe
        self.shoulder = shoulder
        self.midLift = midLift
        self.shA = shA
        self.shB = shB
        self.midA = midA
        self.midB = midB
        self.hiA = hiA
        self.hiB = hiB
        self.chromaScale = chromaScale
        self.skinPeachA = skinPeachA
        self.skinPeachB = skinPeachB
        self.greenTwist = greenTwist
    }

    /// Strictly monotonic print-paper lightness curve mapping CIE `L*/100` in `[0, 1]` -> `[0, 1]`,
    /// pinning `0 -> 0` and `1 -> 1`.
    @inline(__always)
    public func applyToneL(_ t: Float) -> Float {
        let c = min(max(t, 0.0), 1.0)
        let om = 1.0 - c
        let sCurve = -contrast * sinf(2.0 * Float.pi * c) / (2.0 * Float.pi)
        let toeCurve = toe * c * om * om
        let shoulderCurve = -shoulder * c * c * om
        let midCurve = midLift * 4.0 * c * om
        return min(max(c + sCurve + toeCurve + shoulderCurve + midCurve, 0.0), 1.0)
    }

    public static func preset(for kind: LabLookKind) -> LabLookDNA? {
        switch kind {
        case .none:
            return nil
        case .pakon:
            return LabLookDNA(
                contrast: -0.18, toe: 0.10, shoulder: 0.20, midLift: 0.020,
                shA: -0.3, shB: -0.1, midA: -0.1, midB: 0.4, hiA: 0.0, hiB: 0.4,
                chromaScale: 0.05, skinPeachA: 0.4, skinPeachB: 0.5, greenTwist: 0.0
            )
        case .frontier:
            return LabLookDNA(
                contrast: 0.06, toe: -0.02, shoulder: 0.12, midLift: 0.000,
                shA: -0.7, shB: -0.8, midA: 0.5, midB: 1.8, hiA: 0.1, hiB: 0.5,
                chromaScale: 0.09, skinPeachA: 0.5, skinPeachB: 0.8, greenTwist: 0.06
            )
        case .noritsu:
            return LabLookDNA(
                contrast: -0.18, toe: 0.14, shoulder: 0.14, midLift: 0.025,
                shA: 0.3, shB: 0.5, midA: 0.5, midB: 0.7, hiA: 0.2, hiB: 0.3,
                chromaScale: 0.03, skinPeachA: 1.1, skinPeachB: 0.9, greenTwist: -0.02
            )
        case .nlp:
            return LabLookDNA(
                contrast: -0.32, toe: 0.20, shoulder: 0.28, midLift: 0.032,
                shA: -0.4, shB: -0.3, midA: -0.4, midB: 0.0, hiA: -0.5, hiB: -0.5,
                chromaScale: 0.05, skinPeachA: 0.3, skinPeachB: 0.4, greenTwist: 0.01
            )
        case .carmencita:
            return LabLookDNA(
                contrast: -0.12, toe: 0.08, shoulder: 0.20, midLift: 0.022,
                shA: 0.3, shB: 0.8, midA: 1.1, midB: 2.2, hiA: 0.6, hiB: 1.4,
                chromaScale: 0.06, skinPeachA: 0.9, skinPeachB: 1.0, greenTwist: 0.01
            )
        case .ecn2Cinema:
            return LabLookDNA(
                contrast: -0.16, toe: 0.12, shoulder: 0.24, midLift: 0.010,
                shA: -2.4, shB: -3.0, midA: 0.1, midB: 0.3, hiA: 1.4, hiB: 2.4,
                chromaScale: -0.05, skinPeachA: 0.6, skinPeachB: 0.7, greenTwist: -0.04
            )
        }
    }
}
