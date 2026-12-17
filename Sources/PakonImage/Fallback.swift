import Foundation

public enum Fallback {
    @inline(__always)
    private static func srgbEncode(_ x: Float) -> Float {
        if x <= 0.0031308 {
            return x * 12.92
        } else {
            return 1.055 * pow(min(max(x, 0.0), 1.0), Float(1.0 / 2.4)) - 0.055
        }
    }

    public static func invertC41(rgb: ImageU16, base: [Float], lut: [Float]) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        var out = ImageU16(rows: h, cols: w, channels: 3)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w * 3
                for x in 0..<w {
                    let p = off + 3 * x
                    for c in 0..<3 {
                        let in14 = min(max(Float(rgb.data[p + c]) / base[c] * 16383.0, 0.0), 16383.0)
                        let pos = lut[Int(UInt16(in14))]
                        let enc = srgbEncode(pos / 16383.0) * 16383.0
                        dst[p + c] = UInt16(min(max(enc * 4.0, 0.0), 65535.0))
                    }
                }
            }
        }
        return out
    }

    public static func renderJpeg(rgb: ImageU16, rpdTable: Table3D, gamma: Float = 1.5, loPct: Double = 0.5, hiPct: Double = 99.7, knee: Float = 0.85) -> ImageU8 {
        let h = rgb.rows
        let w = rgb.cols
        let n = h * w
        var a0 = [Float](repeating: 0, count: n)
        var a1 = [Float](repeating: 0, count: n)
        var a2 = [Float](repeating: 0, count: n)

        for i in 0..<n {
            let p = i * 3
            let s = rpdTable.lookup(
                Float(rgb.data[p] >> 8) / 255.0,
                Float(rgb.data[p + 1] >> 8) / 255.0,
                Float(rgb.data[p + 2] >> 8) / 255.0
            )
            a0[i] = Float(floor(min(max(s.0 * 255.0 + 0.5, 0.0), 255.0))) / 255.0
            a1[i] = Float(floor(min(max(s.1 * 255.0 + 0.5, 0.0), 255.0))) / 255.0
            a2[i] = Float(floor(min(max(s.2 * 255.0 + 0.5, 0.0), 255.0))) / 255.0
        }

        var out = ImageU8(rows: h, cols: w, channels: 3)
        let planes = [a0, a1, a2]
        for c in 0..<3 {
            var copy = planes[c]
            let lo = Stats.percentile(&copy, loPct)
            let hi = Stats.percentile(&copy, hiPct)
            let span = max(hi - lo, 1e-3)
            let ch = planes[c]
            let invGamma = 1.0 / gamma
            out.data.withUnsafeMutableBufferPointer { dst in
                parallelRows(h) { y in
                    let rOff = y * w
                    for x in 0..<w {
                        let i = rOff + x
                        var v = max((ch[i] - lo) / span, 0.0)
                        v = v <= 0.0 ? 0.0 : pow(v, invGamma)
                        if v > knee {
                            v = knee + (1.0 - knee) * (1.0 - exp(-(v - knee) / (1.0 - knee)))
                        }
                        dst[3 * i + c] = UInt8(min(max(v * 255.0, 0.0), 255.0))
                    }
                }
            }
        }
        return out
    }
}
