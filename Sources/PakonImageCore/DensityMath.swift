import Foundation

/// Pure stateless density & polynomial primitives shared across `PakonImageCore`,
/// `PakonImageColour`, `PakonImageMetal`, and `PakonImageOutput` (avoids pulling
/// `PakonImageColour`/`Metal` into `PakonImageOutput`).
public enum DensityMath {
    @inline(__always)
    public static func poly(_ k: [Float], _ r: Float, _ g: Float, _ b: Float) -> Float {
        k[0] * r + k[1] * g + k[2] * b
            + k[3] * r * r + k[4] * g * g + k[5] * b * b
            + k[6] * r * g + k[7] * b * r + k[8] * g * b
            + k[9]
    }

    @inline(__always)
    public static func densityLut(_ v: Float, _ lut: [Float]) -> Float {
        let x = min(max((v - rawBlack) / 4.0, 1.0), 16383.0)
        return lut[Int(UInt16(x))]
    }

    @inline(__always)
    public static func densityExact(_ v: Float) -> Float {
        let x = min(max((v - rawBlack) / 4.0, 0.25), 16383.0)
        return 3500.0 * log10(16383.0 / x)
    }
}
