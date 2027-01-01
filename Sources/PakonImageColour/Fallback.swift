import Foundation
import Synchronization
import PakonImageCore

package enum Fallback {
    @inline(__always)
    private static func srgbEncode(_ x: Float) -> Float {
        if x <= 0.0031308 {
            return x * 12.92
        } else {
            return 1.055 * pow(min(max(x, 0.0), 1.0), Float(1.0 / 2.4)) - 0.055
        }
    }

    private static let cachedC41SrgbU16Lut: [UInt16] = makeSrgbU16Lut(from: Colour.cachedC41Lut)

    private static func makeSrgbU16Lut(from lut: [Float]) -> [UInt16] {
        var out = [UInt16](repeating: 0, count: lut.count)
        for i in 0..<lut.count {
            let enc = srgbEncode(lut[i] / 16383.0) * 16383.0
            out[i] = UInt16(min(max(enc * 4.0, 0.0), 65535.0))
        }
        return out
    }

    package static func invertC41(rgb: ImageU16, base: [Float], lut: [Float]) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        guard h > 0, w > 0 else { return ImageU16(rows: h, cols: w, channels: 3) }

        let lutPtr = lut.withUnsafeBufferPointer { $0.baseAddress }
        let cachedPtr = Colour.cachedC41Lut.withUnsafeBufferPointer { $0.baseAddress }
        let isCached = lut.count == Colour.cachedC41Lut.count && lutPtr == cachedPtr
        let srgbLut = isCached ? cachedC41SrgbU16Lut : makeSrgbU16Lut(from: lut)
        guard !srgbLut.isEmpty, base.count >= 3 else {
            return ImageU16(rows: h, cols: w, channels: 3)
        }
        let maxIdx = Float(srgbLut.count - 1)
        let s0 = 16383.0 / max(base[0], 1e-6)
        let s1 = 16383.0 / max(base[1], 1e-6)
        let s2 = 16383.0 / max(base[2], 1e-6)

        var out = ImageU16(uninitializedRows: h, cols: w, channels: 3)
        rgb.data.withUnsafeBufferPointer { srcBuf in
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                srgbLut.withUnsafeBufferPointer { lutBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress, let lPtr = lutBuf.baseAddress else { return }
                    parallelRowRanges(h) { yRange in
                        for y in yRange {
                            let rowOff = y * w * 3
                            for x in 0..<w {
                                let p = rowOff + 3 * x
                                let i0 = Int(UInt16(min(max(Float(src[p]) * s0, 0.0), maxIdx)))
                                let i1 = Int(UInt16(min(max(Float(src[p + 1]) * s1, 0.0), maxIdx)))
                                let i2 = Int(UInt16(min(max(Float(src[p + 2]) * s2, 0.0), maxIdx)))
                                dst[p] = lPtr[i0]
                                dst[p + 1] = lPtr[i1]
                                dst[p + 2] = lPtr[i2]
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    private static let u8To01: [Float] = (0..<256).map { Float($0) / 255.0 }

    private static func histPercentile(_ hist: [Int], count n: Int, q: Double) -> Float {
        guard n > 0 else { return .nan }
        let vi = Double(n - 1) * (q / 100.0)
        let loIdx = Int(floor(vi))
        let hiIdx = min(loIdx + 1, n - 1)
        let g = vi - Double(loIdx)

        var acc = 0
        var loBin = 255
        var hiBin = 255
        var foundLo = false
        for b in 0..<256 {
            acc += hist[b]
            if !foundLo && acc > loIdx {
                loBin = b
                foundLo = true
            }
            if acc > hiIdx {
                hiBin = b
                break
            }
        }
        let lo = u8To01[loBin]
        let hi = u8To01[hiBin]
        let d = hi - lo
        return g >= 0.5 ? hi - d * Float(1.0 - g) : lo + d * Float(g)
    }

    package static func renderJpeg(rgb: ImageU16, rpdTable: Table3D, gamma: Float = 1.5, loPct: Double = 0.5, hiPct: Double = 99.7, knee: Float = 0.85) -> ImageU8 {
        let h = rgb.rows
        let w = rgb.cols
        let n = h * w
        guard n > 0 else { return ImageU8(rows: h, cols: w, channels: 3) }

        var out = ImageU8(uninitializedRows: h, cols: w, channels: 3)
        struct RGBHist: Sendable {
            var h0 = [Int](repeating: 0, count: 256)
            var h1 = [Int](repeating: 0, count: 256)
            var h2 = [Int](repeating: 0, count: 256)
        }
        let histMutex = Mutex<RGBHist>(RGBHist())
        let tblN = rpdTable.n

        rgb.data.withUnsafeBufferPointer { srcBuf in
            out.data.withUnsafeMutableBufferPointer { dstBuf in
                rpdTable.data4.withUnsafeBufferPointer { tblBuf in
                    u8To01.withUnsafeBufferPointer { fBuf in
                        guard let src = srcBuf.baseAddress,
                              let dst = dstBuf.baseAddress,
                              let tblPtr = tblBuf.baseAddress,
                              let fPtr = fBuf.baseAddress else { return }
                        parallelRowRanges(h) { yRange in
                            var lh0 = [Int](repeating: 0, count: 256)
                            var lh1 = [Int](repeating: 0, count: 256)
                            var lh2 = [Int](repeating: 0, count: 256)
                            for y in yRange {
                                let rowOff = y * w * 3
                                for x in 0..<w {
                                    let p = rowOff + 3 * x
                                    let s = Table3D.lookup4(
                                        ptr: tblPtr,
                                        n: tblN,
                                        fPtr[Int(src[p] >> 8)],
                                        fPtr[Int(src[p + 1] >> 8)],
                                        fPtr[Int(src[p + 2] >> 8)]
                                    )
                                    let b0 = Int(min(max(s.0 * 255.0 + 0.5, 0.0), 255.0))
                                    let b1 = Int(min(max(s.1 * 255.0 + 0.5, 0.0), 255.0))
                                    let b2 = Int(min(max(s.2 * 255.0 + 0.5, 0.0), 255.0))
                                    dst[p] = UInt8(b0)
                                    dst[p + 1] = UInt8(b1)
                                    dst[p + 2] = UInt8(b2)
                                    lh0[b0] &+= 1
                                    lh1[b1] &+= 1
                                    lh2[b2] &+= 1
                                }
                            }
                            histMutex.withLock { hist in
                                for b in 0..<256 {
                                    hist.h0[b] &+= lh0[b]
                                    hist.h1[b] &+= lh1[b]
                                    hist.h2[b] &+= lh2[b]
                                }
                            }
                        }
                    }
                }
            }
        }

        let (hist0, hist1, hist2) = histMutex.withLock { ($0.h0, $0.h1, $0.h2) }

        let invGamma = 1.0 / gamma
        func buildLut(_ hist: [Int]) -> [UInt8] {
            let lo = histPercentile(hist, count: n, q: loPct)
            let hi = histPercentile(hist, count: n, q: hiPct)
            let span = max(hi - lo, 1e-3)
            var lut = [UInt8](repeating: 0, count: 256)
            for b in 0..<256 {
                var v = max((u8To01[b] - lo) / span, 0.0)
                v = v <= 0.0 ? 0.0 : pow(v, invGamma)
                if v > knee {
                    v = knee + (1.0 - knee) * (1.0 - exp(-(v - knee) / (1.0 - knee)))
                }
                lut[b] = UInt8(min(max(v * 255.0, 0.0), 255.0))
            }
            return lut
        }

        let lut0 = buildLut(hist0)
        let lut1 = buildLut(hist1)
        let lut2 = buildLut(hist2)

        out.data.withUnsafeMutableBufferPointer { dstBuf in
            lut0.withUnsafeBufferPointer { l0 in
                lut1.withUnsafeBufferPointer { l1 in
                    lut2.withUnsafeBufferPointer { l2 in
                        guard let dst = dstBuf.baseAddress,
                              let p0 = l0.baseAddress,
                              let p1 = l1.baseAddress,
                              let p2 = l2.baseAddress else { return }
                        parallelRowRanges(h) { yRange in
                            for y in yRange {
                                let rowOff = y * w * 3
                                for x in 0..<w {
                                    let p = rowOff + 3 * x
                                    dst[p] = p0[Int(dst[p])]
                                    dst[p + 1] = p1[Int(dst[p + 1])]
                                    dst[p + 2] = p2[Int(dst[p + 2])]
                                }
                            }
                        }
                    }
                }
            }
        }
        return out
    }
}
