import Foundation

/// Pure histogram & clipping-overlay RGBA generator with zero `CoreGraphics` dependency.
package enum ImageVisuals {
    package struct HistogramStats: Equatable, Sendable {
        package let r: [Int]
        package let g: [Int]
        package let b: [Int]
        package let luma: [Int]
        package let isGrey: Bool
        package let shadowClipPct: Double
        package let highlightClipPct: Double

        package init(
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

    /// Computes 64-bin RGB/luma histograms and exact `0`/`255` shadow/highlight clip percentages from `img`.
    package static func computeHistogram(from img: ImageU8, stride: Int = 1) -> HistogramStats? {
        let w = img.cols, h = img.rows, ch = img.channels
        guard w > 0, h > 0, ch >= 1, img.data.count >= w * h * ch else { return nil }
        return img.data.withUnsafeBufferPointer { buf -> HistogramStats? in
            guard let ptr = buf.baseAddress else { return nil }
            return computeHistogram(
                bytes: ptr,
                byteCount: buf.count,
                width: w,
                height: h,
                bytesPerRow: w * ch,
                bytesPerPixel: ch,
                isGrey: ch < 3,
                stride: stride
            )
        }
    }

    /// Computes 64-bin RGB/luma histograms and exact `0`/`255` shadow/highlight clip percentages
    /// directly from a raw 8-bit pixel buffer (Grayscale or RGB/RGBX with R,G,B in bytes 0,1,2).
    package static func computeHistogram(
        bytes ptr: UnsafePointer<UInt8>,
        byteCount: Int,
        width w: Int,
        height h: Int,
        bytesPerRow: Int,
        bytesPerPixel bpp: Int,
        isGrey: Bool,
        stride: Int = 1
    ) -> HistogramStats? {
        let minBpp = isGrey ? 1 : 3
        guard w > 0, h > 0, bpp >= minBpp, bytesPerRow >= w * bpp else { return nil }
        let requiredBytes = (h - 1) * bytesPerRow + w * bpp
        guard byteCount >= requiredBytes else { return nil }
        let step = max(1, stride)
        var hr = [Int](repeating: 0, count: 64)
        var hg = [Int](repeating: 0, count: 64)
        var hb = [Int](repeating: 0, count: 64)
        var hy = [Int](repeating: 0, count: 64)
        var loClip = 0
        var hiClip = 0
        var samples = 0

        var y = 0
        while y < h {
            let rowOff = y * bytesPerRow
            var x = 0
            while x < w {
                let off = rowOff + x * bpp
                let r: Int
                let g: Int
                let b: Int
                let luma: Int
                if !isGrey {
                    r = Int(ptr[off])
                    g = Int(ptr[off + 1])
                    b = Int(ptr[off + 2])
                    luma = min(255, (54 * r + 183 * g + 19 * b) >> 8)
                } else {
                    let v = Int(ptr[off])
                    r = v; g = v; b = v; luma = v
                }
                hr[r >> 2] += 1
                hg[g >> 2] += 1
                hb[b >> 2] += 1
                hy[luma >> 2] += 1
                if r == 0 && g == 0 && b == 0 { loClip += 1 }
                if r == 255 && g == 255 && b == 255 { hiClip += 1 }
                samples += 1
                x += step
            }
            y += step
        }
        guard samples > 0 else { return nil }
        let inv = 100.0 / Double(samples)
        return HistogramStats(
            r: hr, g: hg, b: hb, luma: hy,
            isGrey: isGrey,
            shadowClipPct: Double(loClip) * inv,
            highlightClipPct: Double(hiClip) * inv
        )
    }

    /// Produces a 4-channel RGBA clipping overlay (`ImageU8` with `channels == 4`) highlighting
    /// clipped highlights in red and crushed shadows in blue. Returns `nil` when no pixels clip.
    package static func makeClippingOverlayRGBA(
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
