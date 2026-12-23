import Foundation

/// Scene-linear RPD-to-sRGB 3D LUT bypassing Kodak's steep RA-4 print-paper S-curve
/// (`rpd.srgb52.u8`) while preserving RPD neutral balance and primary crosstalk.
public enum RpdLinearTable {
    public static let pivotRpd: Float = 1550.0
    public static let pivotLin: Float = 0.184
    public static let rpdPerStop: Float = 215.0
    public static let blackFloorRpd: Float = 540.0
    public static let shoulderKnee: Float = 0.72
    public static let shoulderRoom: Float = 0.28

    /// Shared 52³ RPD -> sRGB (`0...1`) table matching `rpd.srgb52.u8` layout.
    public static let shared: Table3D = build(n: 52)

    @inline(__always)
    private static func linearToSrgb(_ c: Float) -> Float {
        let clamped = min(max(c, 0.0), 1.0)
        if clamped <= 0.0031308 {
            return clamped * 12.92
        }
        return 1.055 * powf(clamped, 1.0 / 2.4) - 0.055
    }

    @inline(__always)
    private static func applyShoulder(_ x: Float) -> Float {
        if x <= shoulderKnee { return x }
        let over = x - shoulderKnee
        return shoulderKnee + shoulderRoom * over / (over + shoulderRoom)
    }

    public static func build(n: Int = 52) -> Table3D {
        precondition(n >= 2, "RpdLinearTable grid size must be >= 2")
        let blackLin = pivotLin * exp2f((blackFloorRpd - pivotRpd) / rpdPerStop)
        let normDenom = 1.0 - blackLin
        let invNorm = 1.0 / max(normDenom, 1e-6)
        let invRpdPerStop = 1.0 / rpdPerStop
        let stepScale: Float = 4095.0 / Float(n - 1)

        @inline(__always) func rpdToLin(_ v: Float) -> Float {
            let raw = pivotLin * exp2f((v - pivotRpd) * invRpdPerStop)
            return max(0.0, (raw - blackLin) * invNorm)
        }

        // Precompute 1D RPD -> linear ramp for the n grid steps.
        let ramp = (0..<n).map { rpdToLin(Float($0) * stepScale) }

        var data = [Float](repeating: 0.0, count: n * n * n * 3)
        data.withUnsafeMutableBufferPointer { buf in
            for rIdx in 0..<n {
                let lr = ramp[rIdx]
                for gIdx in 0..<n {
                    let lg = ramp[gIdx]
                    for bIdx in 0..<n {
                        let lb = ramp[bIdx]

                        // Row-normalized Kodak RPD -> linear sRGB matrix (row sums == 1.0000).
                        let mr = max(0.0, 1.0581 * lr - 0.0191 * lg - 0.0390 * lb)
                        let mg = max(0.0, 0.1500 * lr + 0.7750 * lg + 0.0750 * lb)
                        let mb = max(0.0, 0.0390 * lr + 0.1156 * lg + 0.8454 * lb)

                        let sr = linearToSrgb(applyShoulder(mr))
                        let sg = linearToSrgb(applyShoulder(mg))
                        let sb = linearToSrgb(applyShoulder(mb))

                        let idx = 3 * ((rIdx * n + gIdx) * n + bIdx)
                        buf[idx] = sr
                        buf[idx + 1] = sg
                        buf[idx + 2] = sb
                    }
                }
            }
        }
        return Table3D(n: n, data: data)
    }
}
