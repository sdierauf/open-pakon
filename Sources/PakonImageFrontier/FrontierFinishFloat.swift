import Foundation

package enum FrontierFinishFloat {
    package struct Finish: Sendable {
        package var st: [[Double]]
        package var cm: [Double]?
        package var c3d: FrontierFloatCube
        package var out: FrontierFloatCube

        package init(st: [[Double]], cm: [Double]? = nil, c3d: FrontierFloatCube, out: FrontierFloatCube) {
            self.st = st
            self.cm = cm
            self.c3d = c3d
            self.out = out
        }
    }

    package static func applyF32(
        _ x: ArraySlice<Float>,
        st: [[Double]],
        cm: [Double]?,
        c3d: FrontierFloatCube,
        out: FrontierFloatCube
    ) throws -> [Float] {
        try applyF32(Array(x), st: st, cm: cm, c3d: c3d, out: out)
    }

    /// `x`: `n * 3` `Float` 10-bit values, one band. Returns `n * 3` `Float` on the 8-bit scale.
    package static func applyF32(
        _ x: [Float],
        st: [[Double]],
        cm: [Double]?,
        c3d: FrontierFloatCube,
        out: FrontierFloatCube
    ) throws -> [Float] {
        guard x.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("finishFloat: x must be n*3 Float")
        }
        guard st.count == 3, st[0].count == 1024, st[1].count == 1024, st[2].count == 1024 else {
            throw FrontierError.invalidData("finishFloat: STDTONE must be 3x1024 Double")
        }
        if let cm = cm, cm.count != 9 {
            throw FrontierError.invalidDimensions("finishFloat: cm must have 9 entries")
        }

        let d0 = FrontierChainFloat.diffs(st[0])
        let d1 = FrontierChainFloat.diffs(st[1])
        let d2 = FrontierChainFloat.diffs(st[2])
        let n = x.count / 3
        var t = [Double](repeating: 0.0, count: x.count)

        st[0].withUnsafeBufferPointer { s0b in
            st[1].withUnsafeBufferPointer { s1b in
                st[2].withUnsafeBufferPointer { s2b in
                    d0.withUnsafeBufferPointer { d0b in
                        d1.withUnsafeBufferPointer { d1b in
                            d2.withUnsafeBufferPointer { d2b in
                                x.withUnsafeBufferPointer { xb in
                                    t.withUnsafeMutableBufferPointer { tb in
                                        guard let s0 = s0b.baseAddress, let s1 = s1b.baseAddress, let s2 = s2b.baseAddress,
                                              let dd0 = d0b.baseAddress, let dd1 = d1b.baseAddress, let dd2 = d2b.baseAddress,
                                              let xp = xp_or_nil(xb), let tp = tb.baseAddress else { return }
                                        for i in 0..<n {
                                            let b = i * 3
                                            tp[b]     = FrontierChainFloat.lut(s0, dd0, count: 1024, Double(xp[b]))
                                            tp[b + 1] = FrontierChainFloat.lut(s1, dd1, count: 1024, Double(xp[b + 1]))
                                            tp[b + 2] = FrontierChainFloat.lut(s2, dd2, count: 1024, Double(xp[b + 2]))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        if let m = cm {
            FrontierChainFloat.matmul(&t, m)
        }

        var res = [Float](repeating: 0.0, count: x.count)
        t.withUnsafeBufferPointer { tb in
            res.withUnsafeMutableBufferPointer { rb in
                c3d.k.withUnsafeBufferPointer { c3k in
                    c3d.idx.withUnsafeBufferPointer { c3i in
                        c3d.base.withUnsafeBufferPointer { c3b in
                            c3d.inv.withUnsafeBufferPointer { c3v in
                                out.k.withUnsafeBufferPointer { ok in
                                    out.idx.withUnsafeBufferPointer { oi in
                                        out.base.withUnsafeBufferPointer { ob in
                                            out.inv.withUnsafeBufferPointer { ov in
                                                guard let tp = tb.baseAddress, let rp = rb.baseAddress else { return }
                                                for i in 0..<n {
                                                    let b = i * 3
                                                    let t0 = Float(Double.minimum(Double.maximum(tp[b],     0.0), 1023.0))
                                                    let t1 = Float(Double.minimum(Double.maximum(tp[b + 1], 0.0), 1023.0))
                                                    let t2 = Float(Double(Double.minimum(Double.maximum(tp[b + 2], 0.0), 1023.0)))
                                                    let a = FrontierFloatCube.px(
                                                        p0: t0, p1: t1, p2: t2,
                                                        kp: c3k.baseAddress!, idxp: c3i.baseAddress!,
                                                        basep: c3b.baseAddress!, invp: c3v.baseAddress!,
                                                        n1: c3d.n1, outmax: c3d.outmax
                                                    )
                                                    let b0 = Float.minimum(Float.maximum(a.0, 0.0), 1023.0)
                                                    let b1 = Float.minimum(Float.maximum(a.1, 0.0), 1023.0)
                                                    let b2 = Float.minimum(Float.maximum(a.2, 0.0), 1023.0)
                                                    let fin = FrontierFloatCube.px(
                                                        p0: b0, p1: b1, p2: b2,
                                                        kp: ok.baseAddress!, idxp: oi.baseAddress!,
                                                        basep: ob.baseAddress!, invp: ov.baseAddress!,
                                                        n1: out.n1, outmax: out.outmax
                                                    )
                                                    rp[b]     = fin.0
                                                    rp[b + 1] = fin.1
                                                    rp[b + 2] = fin.2
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return res
    }

    @inline(__always)
    private static func xp_or_nil(_ buf: UnsafeBufferPointer<Float>) -> UnsafePointer<Float>? {
        buf.baseAddress
    }
}
