import Foundation
import Darwin

package enum FrontierSmooth {
    @inline(__always)
    private static func clipNp(_ a: Double, _ lo: Double, _ hi: Double) -> Double {
        let m = (a.isNaN || !(a < lo)) ? a : lo
        return (m.isNaN || !(hi < m)) ? m : hi
    }

    /// `_dequantize(t, n)` for odd `n >= 1`: moving average of `n` entries with edge values held,
    /// using sequential `Darwin.fma` accumulation matching `np.convolve`, clamped to `t[i] +/- 0.5`.
    package static func dequantize(_ t: [Double], n: Int) throws -> [Double] {
        guard n > 0 && n % 2 == 1 else {
            throw FrontierError.invalidData("smooth: n must be odd, got \(n)")
        }
        guard !t.isEmpty else {
            throw FrontierError.invalidData("smooth: empty table")
        }
        let h = n / 2
        let c = 1.0 / Double(n)
        let last = t.count - 1
        var out = [Double](repeating: 0.0, count: t.count)
        t.withUnsafeBufferPointer { tp in
            out.withUnsafeMutableBufferPointer { op in
                guard let src = tp.baseAddress, let dst = op.baseAddress else { return }
                for i in 0..<t.count {
                    var s = 0.0
                    for j in 0..<n {
                        let rawK = i + j - h
                        let k = rawK < 0 ? 0 : (rawK > last ? last : rawK)
                        s = Darwin.fma(src[k], c, s)
                    }
                    let ti = src[i]
                    dst[i] = clipNp(s, ti - 0.5, ti + 0.5)
                }
            }
        }
        return out
    }
}
