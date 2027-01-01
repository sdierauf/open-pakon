import Foundation
import PakonImageCore

/// Luminance-preserving, edge-aware chroma-only smoothing for Frontier/Carmencita-style grain suppression.
///
/// Operates exclusively on Rec.709 color-difference planes `(Cb = B - Y, Cr = R - Y)` in 16-bit sRGB space,
/// leaving luminance `Y` strictly untouched so grain texture and fine detail never blur.
/// - Stronger smoothing in noisy shadows (`Y < 0.35`), tapering gently through midtones and vanishing at pure black/white.
/// - Bilateral edge weight `exp(-|dY| / sigmaY)` prevents chroma bleeding across high-contrast boundaries.
/// - Exact identity on monochrome/neutral pixels and when `strength <= 0`.
package enum ChromaDenoise {
    private static let wR: Float = 0.2126
    private static let wG: Float = 0.7152
    private static let wB: Float = 0.0722
    private static let invWG: Float = 1.0 / 0.7152

    @inline(__always)
    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / (edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Applies subtle edge-aware chroma-only denoising in place on a 16-bit 3-channel RGB image.
    /// - Parameters:
    ///   - img: 3-channel 16-bit sRGB image modified in place.
    ///   - strength: Normalized blend strength in `[0, 1]` (clamped). Values `<= 0` are an exact no-op.
    package static func apply(_ img: inout ImageU16, strength: Float) {
        let clampedStrength = min(max(strength, 0.0), 1.0)
        guard clampedStrength > 0.0, img.channels == 3, img.rows >= 3, img.cols >= 3 else { return }

        let h = img.rows
        let w = img.cols
        let count = h * w
        let inv65535: Float = 1.0 / 65535.0
        let invSigmaY: Float = 1.0 / 0.045

        var yPlane = [Float](repeating: 0.0, count: count)
        var cbPlane = [Float](repeating: 0.0, count: count)
        var crPlane = [Float](repeating: 0.0, count: count)

        img.data.withUnsafeBufferPointer { src in
            guard let sp = src.baseAddress else { return }
            for i in 0..<count {
                let p = i * 3
                let r = Float(sp[p]) * inv65535
                let g = Float(sp[p + 1]) * inv65535
                let b = Float(sp[p + 2]) * inv65535
                let y = wR * r + wG * g + wB * b
                yPlane[i] = y
                cbPlane[i] = b - y
                crPlane[i] = r - y
            }
        }

        // Edge-aware 3x3 cross/box bilateral pass on (Cb, Cr) only — Y is strictly preserved.
        img.data.withUnsafeMutableBufferPointer { dst in
            guard let dp = dst.baseAddress else { return }
            yPlane.withUnsafeBufferPointer { yp in
                cbPlane.withUnsafeBufferPointer { cbp in
                    crPlane.withUnsafeBufferPointer { crp in
                        guard let yPtr = yp.baseAddress,
                              let cbPtr = cbp.baseAddress,
                              let crPtr = crp.baseAddress else { return }

                        parallelRows(h) { row in
                            let yMin = max(0, row - 1)
                            let yMax = min(h - 1, row + 1)
                            let rowBase = row * w
                            for col in 0..<w {
                                let i = rowBase + col
                                let yc = yPtr[i]
                                // Smooth shadow-weighted mask: full in shadows (Y 0.04..0.28), gentle across midtones,
                                // fading cleanly to 0 at clipped black/white to avoid endpoint tint shift.
                                let shadowW = smoothstep(0.005, 0.05, yc)
                                    * (0.35 + 0.65 * smoothstep(0.68, 0.20, yc))
                                    * smoothstep(0.98, 0.86, yc)
                                let mix = clampedStrength * shadowW
                                guard mix > 1e-4 else { continue }

                                let xMin = max(0, col - 1)
                                let xMax = min(w - 1, col + 1)
                                var sumW: Float = 0.0
                                var sumCb: Float = 0.0
                                var sumCr: Float = 0.0

                                for ny in yMin...yMax {
                                    let nBase = ny * w
                                    for nx in xMin...xMax {
                                        let ni = nBase + nx
                                        let dY = abs(yPtr[ni] - yc)
                                        let wt = expf(-dY * invSigmaY)
                                        sumW += wt
                                        sumCb += wt * cbPtr[ni]
                                        sumCr += wt * crPtr[ni]
                                    }
                                }

                                let invW = 1.0 / max(sumW, 1e-6)
                                let cbOut = cbPtr[i] + (sumCb * invW - cbPtr[i]) * mix
                                let crOut = crPtr[i] + (sumCr * invW - crPtr[i]) * mix

                                let rOut = yc + crOut
                                let bOut = yc + cbOut
                                let gOut = (yc - wR * rOut - wB * bOut) * invWG

                                // Prevent out-of-gamut clipping from altering perceived luminance.
                                guard rOut >= 0.0, rOut <= 1.0,
                                      gOut >= 0.0, gOut <= 1.0,
                                      bOut >= 0.0, bOut <= 1.0 else { continue }

                                let p = i * 3
                                dp[p] = UInt16(min(max((rOut * 65535.0).rounded(), 0.0), 65535.0))
                                dp[p + 1] = UInt16(min(max((gOut * 65535.0).rounded(), 0.0), 65535.0))
                                dp[p + 2] = UInt16(min(max((bOut * 65535.0).rounded(), 0.0), 65535.0))
                            }
                        }
                    }
                }
            }
        }
    }
}
