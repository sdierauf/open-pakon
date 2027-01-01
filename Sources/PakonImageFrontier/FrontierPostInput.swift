import Foundation

package enum FrontierPostInput {
    /// NegaInput.prf on 12-bit codes: `x` (`n*3` UInt16), `k` (9 Int64 row-major), `gain` (3 Double).
    package static func postInput(x: [UInt16], k: [Int64], gain: [Double]) throws -> [UInt16] {
        guard x.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("post_input: x must be n*3, got \(x.count) values")
        }
        guard k.count == 9 else {
            throw FrontierError.invalidDimensions("post_input: k must be 9 i64")
        }
        guard gain.count == 3 else {
            throw FrontierError.invalidDimensions("post_input: gain must be 3 f64")
        }
        let n = x.count / 3
        var out = [UInt16](repeating: 0, count: x.count)
        x.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for p in 0..<n {
                    let base = p * 3
                    let p0 = Int64(src[base])
                    let p1 = Int64(src[base + 1])
                    let p2 = Int64(src[base + 2])
                    for c in 0..<3 {
                        let s = p0 * k[c * 3] + p1 * k[c * 3 + 1] + p2 * k[c * 3 + 2]
                        let m = min(max((s + 4096) >> 13, 0), 4095)
                        let v = ((gain[c] * Double(m)) + 0.0) + 0.5
                        let fv = floor(v)
                        dst[base + c] = fv.isNaN ? 0 : UInt16(min(max(fv, 0.0), 4095.0))
                    }
                }
            }
        }
        return out
    }
}
