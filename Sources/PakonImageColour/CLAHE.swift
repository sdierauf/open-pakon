import Foundation
import PakonImageCore
import PakonImageMetal

/// L*-only Contrast Limited Adaptive Histogram Equalization (CLAHE) on 16-bit sRGB images.
///
/// Mirrors NegPy's CLAHE architecture adapted to OpenPakon's sRGB D65 rendered output:
/// - Fixed 8x8 tile grid at every render scale (scale-invariant preview vs export).
/// - Operates strictly on CIE L* lightness derived from linear sRGB, preserving a*/b* chroma.
/// - Clip limit `max(1, floor(strength * 2.5 * tilePixels / 256))`, excess distributed evenly.
/// - Continuous piecewise-linear CDF lookup with smoothstep-weighted bilinear tile blending,
///   avoiding 8-bit posterization on 16-bit TIFF exports while pinning pure black and white.
/// - CPU and Metal GPU paths mirror each other bin-for-bin.
package enum CLAHE {
    package static let gridSize: Int = 8
    package static let binCount: Int = 256

    private static let srgbToLinLut: [Float] = (0..<65536).map { i in
        let s = Float(i) / 65535.0
        return s <= 0.04045 ? s * (1.0 / 12.92) : powf((s + 0.055) * (1.0 / 1.055), 2.4)
    }

    @inline(__always)
    private static func linearToSrgb(_ lin: Float) -> Float {
        let v = min(max(lin, 0.0), 1.0)
        return v <= 0.0031308 ? 12.92 * v : 1.055 * powf(v, 1.0 / 2.4) - 0.055
    }

    @inline(__always)
    private static func labF(_ t: Float) -> Float {
        t > 0.00885645168 ? powf(t, 1.0 / 3.0) : (7.787037037 * t + (16.0 / 116.0))
    }

    @inline(__always)
    private static func labFInv(_ t: Float) -> Float {
        let thresh: Float = 6.0 / 29.0
        let k: Float = 3.0 * (6.0 / 29.0) * (6.0 / 29.0)
        return t > thresh ? (t * t * t) : (k * (t - (4.0 / 29.0)))
    }

    @inline(__always)
    private static func labLFromY(_ y: Float) -> Float {
        116.0 * labF(max(y, 0.0)) - 16.0
    }

    @inline(__always)
    private static func linearSrgbToLab(_ r: Float, _ g: Float, _ b: Float) -> (L: Float, a: Float, b: Float) {
        let x = (r * 0.4124564 + g * 0.3575761 + b * 0.1804375) * (1.0 / 0.95047)
        let y = r * 0.2126729 + g * 0.7151522 + b * 0.0721750
        let z = (r * 0.0193339 + g * 0.1191920 + b * 0.9503041) * (1.0 / 1.08883)
        let fx = labF(max(x, 0.0))
        let fy = labF(max(y, 0.0))
        let fz = labF(max(z, 0.0))
        return (116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))
    }

    @inline(__always)
    private static func labToLinearSrgb(_ L: Float, _ a: Float, _ b: Float) -> (Float, Float, Float) {
        let fy = (L + 16.0) * (1.0 / 116.0)
        let fx = fy + a * (1.0 / 500.0)
        let fz = fy - b * (1.0 / 200.0)
        let x = 0.95047 * labFInv(fx)
        let y = labFInv(fy)
        let z = 1.08883 * labFInv(fz)
        let r = 3.2404542 * x - 1.5371385 * y - 0.4985314 * z
        let g = -0.9692660 * x + 1.8760108 * y + 0.0415560 * z
        let bl = 0.0556434 * x - 0.2040259 * y + 1.0572252 * z
        return (min(max(r, 0.0), 1.0), min(max(g, 0.0), 1.0), min(max(bl, 0.0), 1.0))
    }

    private struct AxisWeight {
        let lo: Int
        let hi: Int
        let frac: Float
    }

    private static func buildAxis(_ n: Int) -> [AxisWeight] {
        let invN = 1.0 / Float(n)
        return (0..<n).map { i in
            let tp = Float(i) * invN * Float(gridSize) - 0.5
            let tf = floorf(tp)
            let rf = tp - tf
            let t = Int(tf)
            let lo = max(t, 0)
            let hi = min(t + 1, gridSize - 1)
            return AxisWeight(lo: lo, hi: hi, frac: rf * rf * (3.0 - 2.0 * rf))
        }
    }

    @inline(__always)
    private static func sampleTileCdf(
        _ cdfs: UnsafePointer<Float>,
        tx: Int,
        ty: Int,
        bin: Int,
        bFrac: Float
    ) -> Float {
        let base = (ty * gridSize + tx) * binCount
        let cPrev: Float = bin == 0 ? 0.0 : cdfs[base + bin - 1]
        let cCurr = cdfs[base + bin]
        return cPrev + (cCurr - cPrev) * bFrac
    }

    /// Applies L*-only 8x8 tile CLAHE in-place to a 16-bit sRGB `ImageU16`.
    /// - Parameters:
    ///   - img: 3-channel 16-bit sRGB image modified in-place.
    ///   - strength: Blend & clip strength in `[0, 1]`; values `<= 0` are a no-op.
    ///   - preferGPU: Uses Metal compute kernels when available and pixel count >= 16,384.
    package static func apply(_ img: inout ImageU16, strength rawStrength: Float, preferGPU: Bool = true) {
        let strength = min(max(rawStrength, 0.0), 1.0)
        guard strength > 0, img.rows > 0, img.cols > 0, img.channels == 3 else { return }
        guard img.data.count == img.rows * img.cols * 3 else { return }
        Stage(strength: strength, preferGPU: preferGPU).execute(&img)
    }

    private struct Stage: AcceleratableImageStage {
        typealias Input = ImageU16
        typealias Output = Void
        typealias Accelerator = MetalEngine

        static let minGPUPixels = 16_384
        let strength: Float
        let preferGPU: Bool

        func runGPU(_ img: inout ImageU16, using metal: MetalEngine) -> Void? {
            metal.applyClahe(&img, strength: strength) ? () : nil
        }

        func runCPU(_ img: inout ImageU16) {
            CLAHE.applyCPU(&img, strength: strength)
        }
    }

    private static func applyCPU(_ img: inout ImageU16, strength: Float) {
        let h = img.rows
        let w = img.cols

        let tiles = gridSize * gridSize
        let totalBins = tiles * binCount
        let tsy = (h + gridSize - 1) / gridSize
        let tsx = (w + gridSize - 1) / gridSize

        // Pass 1: Parallel row-chunk 8x8 tile histogram accumulation
        let chunks = max(1, min(ProcessInfo.processInfo.activeProcessorCount, h))
        let rowsPerChunk = (h + chunks - 1) / chunks
        let actualChunks = (h + rowsPerChunk - 1) / rowsPerChunk
        var perChunkHists = [[UInt32]](repeating: [UInt32](repeating: 0, count: totalBins), count: actualChunks)

        srgbToLinLut.withUnsafeBufferPointer { lutBuf in
            img.data.withUnsafeBufferPointer { srcBuf in
                guard let lut = lutBuf.baseAddress, let src = srcBuf.baseAddress else { return }
                perChunkHists.withUnsafeMutableBufferPointer { chunkBuf in
                    parallelRows(actualChunks, minChunk: 1) { cIdx in
                        let y0 = cIdx * rowsPerChunk
                        let y1 = min(y0 + rowsPerChunk, h)
                        chunkBuf[cIdx].withUnsafeMutableBufferPointer { hBuf in
                            guard let hp = hBuf.baseAddress else { return }
                            for y in y0..<y1 {
                                let tileRowBase = (y / tsy) * gridSize
                                let rowOff = y * w * 3
                                for x in 0..<w {
                                    let p = rowOff + x * 3
                                    let r = lut[Int(src[p])]
                                    let g = lut[Int(src[p + 1])]
                                    let b = lut[Int(src[p + 2])]
                                    let yLum = r * 0.2126729 + g * 0.7151522 + b * 0.0721750
                                    let l = labLFromY(yLum)
                                    let bin = Int(min(max(l * (255.0 / 100.0), 0.0), 255.0))
                                    let tileIdx = tileRowBase + (x / tsx)
                                    hp[tileIdx * binCount + bin] &+= 1
                                }
                            }
                        }
                    }
                }
            }
        }

        var hist = [UInt32](repeating: 0, count: totalBins)
        for cIdx in 0..<actualChunks {
            let chunk = perChunkHists[cIdx]
            for i in 0..<totalBins {
                hist[i] &+= chunk[i]
            }
        }

        // Pass 2: Build 64 clipped tile CDFs
        let clipLimit = strength * 2.5
        var cdfs = [Float](repeating: 0, count: totalBins)
        for tileIdx in 0..<tiles {
            let off = tileIdx * binCount
            var total: UInt32 = 0
            for i in 0..<binCount {
                total &+= hist[off + i]
            }
            if total == 0 {
                for i in 0..<binCount {
                    cdfs[off + i] = Float(i + 1) * (1.0 / 256.0)
                }
                continue
            }
            let limit = max(UInt32(1), UInt32(clipLimit * Float(total) * (1.0 / 256.0)))
            var excess: UInt32 = 0
            for i in 0..<binCount {
                let c = hist[off + i]
                if c > limit {
                    excess &+= (c - limit)
                }
            }
            let inc = excess / UInt32(binCount)
            let rem = excess % UInt32(binCount)
            var run: UInt32 = 0
            let invTotal = 1.0 / Float(total)
            for i in 0..<binCount {
                let c = min(hist[off + i], limit) + inc + (UInt32(i) < rem ? 1 : 0)
                run &+= c
                cdfs[off + i] = Float(run) * invTotal
            }
        }

        // Pass 3: Smoothstep bilinear continuous-CDF L*-only remap
        let ys = buildAxis(h)
        let xs = buildAxis(w)

        srgbToLinLut.withUnsafeBufferPointer { lutBuf in
            cdfs.withUnsafeBufferPointer { cdfBuf in
                img.data.withUnsafeMutableBufferPointer { dstBuf in
                    guard let lut = lutBuf.baseAddress,
                          let cdfPtr = cdfBuf.baseAddress,
                          let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let ay = ys[y]
                        let y0 = ay.lo, y1 = ay.hi, fy = ay.frac
                        let rowOff = y * w * 3
                        for x in 0..<w {
                            let ax = xs[x]
                            let x0 = ax.lo, x1 = ax.hi, fx = ax.frac
                            let p = rowOff + x * 3
                            let r = lut[Int(dst[p])]
                            let g = lut[Int(dst[p + 1])]
                            let b = lut[Int(dst[p + 2])]
                            let lab = linearSrgbToLab(r, g, b)
                            let binF = min(max(lab.L * (256.0 / 100.0), 0.0), 256.0)
                            let bin = min(Int(binF), 255)
                            let bFrac = binF - Float(bin)

                            let v00 = sampleTileCdf(cdfPtr, tx: x0, ty: y0, bin: bin, bFrac: bFrac)
                            let v10 = sampleTileCdf(cdfPtr, tx: x1, ty: y0, bin: bin, bFrac: bFrac)
                            let v01 = sampleTileCdf(cdfPtr, tx: x0, ty: y1, bin: bin, bFrac: bFrac)
                            let v11 = sampleTileCdf(cdfPtr, tx: x1, ty: y1, bin: bin, bFrac: bFrac)
                            let top = v00 + (v10 - v00) * fx
                            let bot = v01 + (v11 - v01) * fx
                            let cdfL = top + (bot - top) * fy
                            let lNew = min(max(lab.L + (cdfL * 100.0 - lab.L) * strength, 0.0), 100.0)

                            let linOut = labToLinearSrgb(lNew, lab.a, lab.b)
                            dst[p] = UInt16(min(max(linearToSrgb(linOut.0) * 65535.0 + 0.5, 0.0), 65535.0))
                            dst[p + 1] = UInt16(min(max(linearToSrgb(linOut.1) * 65535.0 + 0.5, 0.0), 65535.0))
                            dst[p + 2] = UInt16(min(max(linearToSrgb(linOut.2) * 65535.0 + 0.5, 0.0), 65535.0))
                        }
                    }
                }
            }
        }
    }
}
