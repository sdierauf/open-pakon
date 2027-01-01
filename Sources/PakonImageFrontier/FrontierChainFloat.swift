import Foundation
import Darwin

package enum FrontierChainFloat {
    package struct Chain: Sendable {
        package var a: [[Double]]
        package var b: [[Double]]
        package var mid: [Double]?
        package var x23: Double
        package var fe: (m: [Double], g: [Double])?
        package var m: [Double]?

        package init(
            a: [[Double]],
            b: [[Double]],
            mid: [Double]? = nil,
            x23: Double = 1.0,
            fe: (m: [Double], g: [Double])? = nil,
            m: [Double]? = nil
        ) {
            self.a = a
            self.b = b
            self.mid = mid
            self.x23 = x23
            self.fe = fe
            self.m = m
        }
    }

    @inline(__always)
    private static func clip(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        Double.minimum(Double.maximum(v, lo), hi)
    }

    /// Rows of `v` (`n * 3`) times `m^T` (`m` row-major 3x3), in place, matching Accelerate `dgemm` rounding on Apple Silicon:
    /// scalar `Darwin.fma(x[2], c, Darwin.fma(x[1], b, x[0] * a))` for all rows EXCEPT when `n % 2 == 1 && r == n - 1`,
    /// which computes `(x[0] * a + x[1] * b) + x[2] * c`.
    package static func matmul(_ v: inout [Double], _ m: [Double]) {
        precondition(m.count == 9, "matmul: matrix must have 9 entries")
        let n = v.count / 3
        v.withUnsafeMutableBufferPointer { vb in
            m.withUnsafeBufferPointer { mb in
                guard let vp = vb.baseAddress, let mp = mb.baseAddress else { return }
                let m0 = mp[0], m1 = mp[1], m2 = mp[2]
                let m3 = mp[3], m4 = mp[4], m5 = mp[5]
                let m6 = mp[6], m7 = mp[7], m8 = mp[8]
                let isOdd = (n % 2) == 1
                let lastRow = n - 1
                for r in 0..<n {
                    let base = r * 3
                    let x0 = vp[base]
                    let x1 = vp[base + 1]
                    let x2 = vp[base + 2]
                    if isOdd && r == lastRow {
                        vp[base]     = (x0 * m0 + x1 * m1) + x2 * m2
                        vp[base + 1] = (x0 * m3 + x1 * m4) + x2 * m5
                        vp[base + 2] = (x0 * m6 + x1 * m7) + x2 * m8
                    } else {
                        vp[base]     = Darwin.fma(x2, m2, Darwin.fma(x1, m1, x0 * m0))
                        vp[base + 1] = Darwin.fma(x2, m5, Darwin.fma(x1, m4, x0 * m3))
                        vp[base + 2] = Darwin.fma(x2, m8, Darwin.fma(x1, m7, x0 * m6))
                    }
                }
            }
        }
    }

    package static func diffs(_ t: [Double]) -> [Double] {
        var d = [Double](repeating: 0.0, count: t.count)
        if t.count > 1 {
            for i in 0..<(t.count - 1) {
                d[i] = t[i + 1] - t[i]
            }
        }
        return d
    }

    @inline(__always)
    package static func lut(_ t: UnsafePointer<Double>, _ d: UnsafePointer<Double>, count: Int, _ v: Double) -> Double {
        let hi = Double(count - 1)
        let vc = v < 0.0 ? 0.0 : (v > hi ? hi : v)
        if vc.isNaN {
            return vc
        }
        let i = Int(vc)
        return d[i] * (vc - Double(i)) + t[i]
    }

    @inline(__always)
    package static func lut(_ t: [Double], _ d: [Double], _ v: Double) -> Double {
        let hi = Double(t.count - 1)
        let vc = v < 0.0 ? 0.0 : (v > hi ? hi : v)
        if vc.isNaN {
            return vc
        }
        let i = Int(vc)
        return d[i] * (vc - Double(i)) + t[i]
    }

    /// `post_input_float` band: `x` `n*3` `Float` -> `Float(clip(clip(x @ K^T, 0, 4095) * gain, 0, 4095))`.
    package static func postInputF32(_ x: [Float], k: [Double], gain: [Double]) throws -> [Float] {
        guard x.count % 3 == 0, k.count == 9, gain.count == 3 else {
            throw FrontierError.invalidDimensions("postInputF32: bad input sizes")
        }
        var v = [Double](repeating: 0.0, count: x.count)
        x.withUnsafeBufferPointer { xb in
            v.withUnsafeMutableBufferPointer { vb in
                guard let xp = xb.baseAddress, let vp = vb.baseAddress else { return }
                for i in 0..<x.count {
                    vp[i] = Double(xp[i])
                }
            }
        }
        matmul(&v, k)
        let g0 = gain[0], g1 = gain[1], g2 = gain[2]
        var out = [Float](repeating: 0.0, count: x.count)
        v.withUnsafeBufferPointer { vb in
            out.withUnsafeMutableBufferPointer { ob in
                guard let vp = vb.baseAddress, let op = ob.baseAddress else { return }
                let n = x.count / 3
                for r in 0..<n {
                    let b = r * 3
                    op[b]     = Float(clip(clip(vp[b],     0.0, 4095.0) * g0, 0.0, 4095.0))
                    op[b + 1] = Float(clip(clip(vp[b + 1], 0.0, 4095.0) * g1, 0.0, 4095.0))
                    op[b + 2] = Float(clip(clip(vp[b + 2], 0.0, 4095.0) * g2, 0.0, 4095.0))
                }
            }
        }
        return out
    }

    package static func chainF32(_ x: ArraySlice<Float>, _ p: Chain) throws -> [Float] {
        try chainF32(Array(x), p)
    }

    /// `chain_float` band: `x` `n*3` `Float` (post-NegaInput codes) -> `n*3` `Float` 10-bit image.
    package static func chainF32(_ x: [Float], _ p: Chain) throws -> [Float] {
        guard x.count % 3 == 0, p.a.count == 3, p.b.count == 3,
              !p.a[0].isEmpty, !p.a[1].isEmpty, !p.a[2].isEmpty,
              !p.b[0].isEmpty, !p.b[1].isEmpty, !p.b[2].isEmpty else {
            throw FrontierError.invalidDimensions("chainF32: bad input sizes")
        }
        if let mid = p.mid, mid.count != 3 {
            throw FrontierError.invalidDimensions("chainF32: mid must have 3 elements")
        }
        if let fe = p.fe, fe.m.count != 9 || fe.g.count != 3 {
            throw FrontierError.invalidDimensions("chainF32: bad fe params")
        }
        if let m = p.m, m.count != 9 {
            throw FrontierError.invalidDimensions("chainF32: bad post matrix")
        }

        let da0 = diffs(p.a[0]), da1 = diffs(p.a[1]), da2 = diffs(p.a[2])
        let db0 = diffs(p.b[0]), db1 = diffs(p.b[1]), db2 = diffs(p.b[2])
        let n = x.count / 3
        var v = [Double](repeating: 0.0, count: x.count)
        x.withUnsafeBufferPointer { xb in
            v.withUnsafeMutableBufferPointer { vb in
                guard let xp = xb.baseAddress, let vp = vb.baseAddress else { return }
                for i in 0..<x.count {
                    vp[i] = Double(xp[i])
                }
                if let mid = p.mid {
                    let c0 = mid[0], c1 = mid[1], c2 = mid[2]
                    let x23 = p.x23
                    for r in 0..<n {
                        let b = r * 3
                        vp[b]     = clip(c0 + x23 * (vp[b]     - c0), 0.0, 4095.0)
                        vp[b + 1] = clip(c1 + x23 * (vp[b + 1] - c1), 0.0, 4095.0)
                        vp[b + 2] = clip(c2 + x23 * (vp[b + 2] - c2), 0.0, 4095.0)
                    }
                }
            }
        }
        if let fe = p.fe {
            matmul(&v, fe.m)
            let fg0 = fe.g[0], fg1 = fe.g[1], fg2 = fe.g[2]
            v.withUnsafeMutableBufferPointer { vb in
                guard let vp = vb.baseAddress else { return }
                for r in 0..<n {
                    let b = r * 3
                    vp[b]     = clip(vp[b]     * fg0, 0.0, 4095.0)
                    vp[b + 1] = clip(vp[b + 1] * fg1, 0.0, 4095.0)
                    vp[b + 2] = clip(vp[b + 2] * fg2, 0.0, 4095.0)
                }
            }
        }
        p.a[0].withUnsafeBufferPointer { a0p in
            p.a[1].withUnsafeBufferPointer { a1p in
                p.a[2].withUnsafeBufferPointer { a2p in
                    da0.withUnsafeBufferPointer { da0p in
                        da1.withUnsafeBufferPointer { da1p in
                            da2.withUnsafeBufferPointer { da2p in
                                v.withUnsafeMutableBufferPointer { vb in
                                    guard let vp = vb.baseAddress else { return }
                                    let ca0 = p.a[0].count, ca1 = p.a[1].count, ca2 = p.a[2].count
                                    for r in 0..<n {
                                        let b = r * 3
                                        vp[b]     = lut(a0p.baseAddress!, da0p.baseAddress!, count: ca0, vp[b])
                                        vp[b + 1] = lut(a1p.baseAddress!, da1p.baseAddress!, count: ca1, vp[b + 1])
                                        vp[b + 2] = lut(a2p.baseAddress!, da2p.baseAddress!, count: ca2, vp[b + 2])
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if let m = p.m {
            matmul(&v, m)
        }
        var out = [Float](repeating: 0.0, count: x.count)
        p.b[0].withUnsafeBufferPointer { b0p in
            p.b[1].withUnsafeBufferPointer { b1p in
                p.b[2].withUnsafeBufferPointer { b2p in
                    db0.withUnsafeBufferPointer { db0p in
                        db1.withUnsafeBufferPointer { db1p in
                            db2.withUnsafeBufferPointer { db2p in
                                v.withUnsafeBufferPointer { vb in
                                    out.withUnsafeMutableBufferPointer { ob in
                                        guard let vp = vb.baseAddress, let op = ob.baseAddress else { return }
                                        let cb0 = p.b[0].count, cb1 = p.b[1].count, cb2 = p.b[2].count
                                        for r in 0..<n {
                                            let b = r * 3
                                            op[b]     = Float(lut(b0p.baseAddress!, db0p.baseAddress!, count: cb0, clip(vp[b],     0.0, 4095.0)))
                                            op[b + 1] = Float(lut(b1p.baseAddress!, db1p.baseAddress!, count: cb1, clip(vp[b + 1], 0.0, 4095.0)))
                                            op[b + 2] = Float(lut(b2p.baseAddress!, db2p.baseAddress!, count: cb2, clip(vp[b + 2], 0.0, 4095.0)))
                                        }
                                    }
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
