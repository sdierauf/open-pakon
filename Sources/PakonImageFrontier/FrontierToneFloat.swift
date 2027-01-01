import Foundation

package enum FrontierToneFloat {
    /// `x`: `n * 3` `Float` codes; `l`: the 1024-entry `Double` table (`tone_lut` as float64). Returns `n * 3` `Float`.
    package static func toneFloatCodes(_ x: [Float], _ l: [Double]) throws -> [Float] {
        guard x.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("toneFloat: x must be n*3")
        }
        guard l.count == 1024 else {
            throw FrontierError.invalidData("toneFloat: L must have 1024 entries, got \(l.count)")
        }
        let lut = try FrontierLut(l)
        let n = x.count / 3
        var out = [Float](repeating: 0.0, count: x.count)
        x.withUnsafeBufferPointer { xb in
            out.withUnsafeMutableBufferPointer { ob in
                guard let xp = xb.baseAddress, let op = ob.baseAddress else { return }
                for i in 0..<n {
                    let b = i * 3
                    let x0 = xp[b], x1 = xp[b + 1], x2 = xp[b + 2]
                    let y: Float = (40.0 * x0 + 48.0 * x1 + 40.0 * x2) / 128.0
                    let v = lut.at(Double(y))
                    let add = Float(v / 4.0)
                    op[b]     = Float.minimum(Float.maximum(x0 + add, 0.0), 1023.0)
                    op[b + 1] = Float.minimum(Float.maximum(x1 + add, 0.0), 1023.0)
                    op[b + 2] = Float.minimum(Float.maximum(x2 + add, 0.0), 1023.0)
                }
            }
        }
        return out
    }
}
