import Foundation

/// Pure histogram & clipping-overlay RGBA generator with zero `CoreGraphics` dependency.
public enum ImageVisuals {
    public struct HistogramStats: Equatable, Sendable {
        public let r: [Int]
        public let g: [Int]
        public let b: [Int]
        public let luma: [Int]
        public let isGrey: Bool
        public let shadowClipPct: Double
        public let highlightClipPct: Double

        public init(
            r: [Int],
            g: [Int],
            b: [Int],
            luma: [Int],
            isGrey: Bool,
            shadowClipPct: Double,
            highlightClipPct: Double
        ) {
            self.r = r
            self.g = g
            self.b = b
            self.luma = luma
            self.isGrey = isGrey
            self.shadowClipPct = shadowClipPct
            self.highlightClipPct = highlightClipPct
        }
    }

    /// Computes 64-bin RGB/luma histograms and shadow/highlight clip percentages from `img`.
    public static func computeHistogram(from img: ImageU8, bins: Int = 64) -> HistogramStats? {
        let w = img.cols, h = img.rows, ch = img.channels
        guard w > 0, h > 0, ch >= 1, bins > 0, img.data.count >= w * h * ch else { return nil }
        var hr = [Int](repeating: 0, count: bins)
        var hg = [Int](repeating: 0, count: bins)
        var hb = [Int](repeating: 0, count: bins)
        var hy = [Int](repeating: 0, count: bins)
        var loClip = 0
        var hiClip = 0
        let total = w * h
        let binScale = Double(bins - 1) / 255.0

        img.data.withUnsafeBufferPointer { buf in
            for i in 0..<total {
                let off = i * ch
                if ch == 1 {
                    let y = buf[off]
                    let by = Int((Double(y) * binScale).rounded())
                    hy[by] += 1
                    if y <= 2 { loClip += 1 }
                    if y >= 253 { hiClip += 1 }
                } else {
                    let r = buf[off], g = buf[off + 1], b = buf[off + 2]
                    hr[Int((Double(r) * binScale).rounded())] += 1
                    hg[Int((Double(g) * binScale).rounded())] += 1
                    hb[Int((Double(b) * binScale).rounded())] += 1
                    let y = Int((0.2126 * Double(r) + 0.7152 * Double(g) + 0.0722 * Double(b)).rounded())
                    hy[Int((Double(y) * binScale).rounded())] += 1
                    if r <= 2 && g <= 2 && b <= 2 { loClip += 1 }
                    if r >= 253 || g >= 253 || b >= 253 { hiClip += 1 }
                }
            }
        }
        let inv = 100.0 / Double(total)
        return HistogramStats(
            r: hr, g: hg, b: hb, luma: hy,
            isGrey: ch == 1,
            shadowClipPct: Double(loClip) * inv,
            highlightClipPct: Double(hiClip) * inv
        )
    }

    /// Produces a 4-channel RGBA clipping overlay (`ImageU8` with `channels == 4`) highlighting
    /// clipped highlights in red and crushed shadows in blue. Returns `nil` when no pixels clip.
    public static func makeClippingOverlayRGBA(
        from img: ImageU8,
        lowThreshold: UInt8 = 1,
        highThreshold: UInt8 = 254
    ) -> ImageU8? {
        let w = img.cols, h = img.rows, ch = img.channels
        guard w > 0, h > 0, ch >= 1, img.data.count >= w * h * ch else { return nil }
        let total = w * h
        var rgba = [UInt8](repeating: 0, count: total * 4)
        var anyClipped = false

        img.data.withUnsafeBufferPointer { buf in
            rgba.withUnsafeMutableBufferPointer { dst in
                for i in 0..<total {
                    let off = i * ch
                    let d = i * 4
                    let lo: Bool
                    let hi: Bool
                    if ch >= 3 {
                        let r = buf[off], g = buf[off + 1], b = buf[off + 2]
                        lo = r <= lowThreshold && g <= lowThreshold && b <= lowThreshold
                        hi = r >= highThreshold && g >= highThreshold && b >= highThreshold
                    } else {
                        let y = buf[off]
                        lo = y <= lowThreshold
                        hi = y >= highThreshold
                    }
                    if hi {
                        dst[d] = 210; dst[d + 1] = 28; dst[d + 2] = 36; dst[d + 3] = 210
                        anyClipped = true
                    } else if lo {
                        dst[d] = 24; dst[d + 1] = 92; dst[d + 2] = 210; dst[d + 3] = 210
                        anyClipped = true
                    }
                }
            }
        }
        return anyClipped ? ImageU8(rows: h, cols: w, channels: 4, data: rgba) : nil
    }
}
