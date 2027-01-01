import Foundation

package enum FrontierCiFloat {
    package static func apply(
        _ x: ArraySlice<Float>,
        aza: FrontierFloatCube,
        dsat: Double
    ) throws -> [Float] {
        try apply(Array(x), aza: aza, dsat: dsat)
    }

    /// `x`: `n * 3` `Float` values (the 8-bit scale, one band), `aza`: the AZA cube on `0...255`.
    /// Returns `n * 3` `Float`.
    package static func apply(
        _ x: [Float],
        aza: FrontierFloatCube,
        dsat: Double
    ) throws -> [Float] {
        guard x.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("ciFloat: x must be n*3 Float")
        }
        let d = Float(dsat)
        let n = x.count / 3
        var out = [Float](repeating: 0.0, count: x.count)
        x.withUnsafeBufferPointer { xb in
            out.withUnsafeMutableBufferPointer { ob in
                aza.k.withUnsafeBufferPointer { ak in
                    aza.idx.withUnsafeBufferPointer { ai in
                        aza.base.withUnsafeBufferPointer { ab in
                            aza.inv.withUnsafeBufferPointer { av in
                                guard let xp = xb.baseAddress, let op = ob.baseAddress else { return }
                                for i in 0..<n {
                                    let b = i * 3
                                    let p0 = Double(xp[b])
                                    let p1 = Double(xp[b + 1])
                                    let p2 = Double(xp[b + 2])
                                    let q0 = Float(Double.minimum(Double.maximum(p0, 0.0), 1023.0))
                                    let q1 = Float(Double.minimum(Double.maximum(p1, 0.0), 1023.0))
                                    let q2 = Float(Double.minimum(Double.maximum(p2, 0.0), 1023.0))
                                    let a = FrontierFloatCube.px(
                                        p0: q0, p1: q1, p2: q2,
                                        kp: ak.baseAddress!, idxp: ai.baseAddress!,
                                        basep: ab.baseAddress!, invp: av.baseAddress!,
                                        n1: aza.n1, outmax: aza.outmax
                                    )
                                    let term0 = (a.0 - 128.0) * d
                                    let term1 = (a.1 - 128.0) * d
                                    let term2 = (a.2 - 128.0) * d
                                    op[b]     = Float(Double.minimum(Double.maximum(p0 + Double(term0), 0.0), 255.0))
                                    op[b + 1] = Float(Double.minimum(Double.maximum(p1 + Double(term1), 0.0), 255.0))
                                    op[b + 2] = Float(Double.minimum(Double.maximum(p2 + Double(term2), 0.0), 255.0))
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
