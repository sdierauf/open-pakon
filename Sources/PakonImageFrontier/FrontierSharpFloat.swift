import Foundation

package enum FrontierSharpFloat {
    @inline(__always)
    private static func getI16(_ p: [UInt8], _ off: Int) -> Double {
        let u = UInt16(p[off]) | (UInt16(p[off + 1]) << 8)
        return Double(Int16(bitPattern: u))
    }

    @inline(__always)
    private static func npMax(_ a: Double, _ b: Double) -> Double {
        a >= b ? a : b
    }

    @inline(__always)
    private static func clip(_ x: Double, _ lo: Double, _ hi: Double) -> Double {
        let t = x < lo ? lo : x
        return t > hi ? hi : t
    }

    @inline(__always)
    private static func roundI32TiesEven(_ v: Double) -> Int32 {
        if !v.isFinite {
            if v.isNaN { return 0 }
            return v > 0 ? Int32.max : Int32.min
        }
        let r = v.rounded(.toNearestOrEven)
        if r >= Double(Int32.max) { return Int32.max }
        if r <= Double(Int32.min) { return Int32.min }
        return Int32(r)
    }

    /// `_lpf9_f`: 9-tap separable symmetric LPF on one plane (`h * w`, row-major), plain `*` and `+` (no `fma`).
    private static func lpf9F(_ x: [Double], h: Int, w: Int, wt: [Double]) -> [Double] {
        var v = x
        let wt0 = wt[0], wt1 = wt[1], wt2 = wt[2], wt3 = wt[3], wt4 = wt[4]
        if h > 8 {
            x.withUnsafeBufferPointer { xb in
                v.withUnsafeMutableBufferPointer { vb in
                    guard let xp = xb.baseAddress, let vp = vb.baseAddress else { return }
                    for r in 4..<(h - 4) {
                        let rm4 = (r - 4) * w
                        let rm3 = (r - 3) * w
                        let rm2 = (r - 2) * w
                        let rm1 = (r - 1) * w
                        let r0  = r * w
                        let rp1 = (r + 1) * w
                        let rp2 = (r + 2) * w
                        let rp3 = (r + 3) * w
                        let rp4 = (r + 4) * w
                        for c in 0..<w {
                            vp[r0 + c] = (xp[r0 + c] * wt0
                                + (xp[rm1 + c] + xp[rp1 + c]) * wt1
                                + (xp[rm2 + c] + xp[rp2 + c]) * wt2
                                + (xp[rm3 + c] + xp[rp3 + c]) * wt3
                                + (xp[rm4 + c] + xp[rp4 + c]) * wt4) / 256.0
                        }
                    }
                }
            }
        }
        var out = v
        if w > 8 && h > 4 {
            v.withUnsafeBufferPointer { vb in
                out.withUnsafeMutableBufferPointer { ob in
                    guard let sp = vb.baseAddress, let op = ob.baseAddress else { return }
                    for r in 2..<(h - 2) {
                        let r0 = r * w
                        for c in 4..<(w - 4) {
                            let idx = r0 + c
                            op[idx] = (sp[idx] * wt0
                                + (sp[idx - 1] + sp[idx + 1]) * wt1
                                + (sp[idx - 2] + sp[idx + 2]) * wt2
                                + (sp[idx - 3] + sp[idx + 3]) * wt3
                                + (sp[idx - 4] + sp[idx + 4]) * wt4) / 256.0
                        }
                    }
                }
            }
        }
        return out
    }

    /// `_lpf3_f`: 3-tap separable LPF on one plane; horizontal unshifted, vertical `/ 16.0`, plain `*` and `+`.
    private static func lpf3F(_ ch: [Double], h: Int, w: Int, w0: Double, w1: Double) -> [Double] {
        var hh = ch
        if w > 8 {
            ch.withUnsafeBufferPointer { cb in
                hh.withUnsafeMutableBufferPointer { hb in
                    guard let cp = cb.baseAddress, let hp = hb.baseAddress else { return }
                    for r in 0..<h {
                        let r0 = r * w
                        for c in 4..<(w - 4) {
                            let idx = r0 + c
                            hp[idx] = w0 * cp[idx] + w1 * (cp[idx - 1] + cp[idx + 1])
                        }
                    }
                }
            }
        }
        var v = hh
        if h > 2 && w > 8 {
            hh.withUnsafeBufferPointer { hb in
                v.withUnsafeMutableBufferPointer { vb in
                    guard let hp = hb.baseAddress, let vp = vb.baseAddress else { return }
                    for r in 1..<(h - 1) {
                        let rm1 = (r - 1) * w
                        let r0  = r * w
                        let rp1 = (r + 1) * w
                        for c in 4..<(w - 4) {
                            vp[r0 + c] = (w0 * hp[r0 + c] + w1 * (hp[rm1 + c] + hp[rp1 + c])) / 16.0
                        }
                    }
                }
            }
        }
        return v
    }

    package static func ymixFloat(
        _ src: ArraySlice<Float>,
        h: Int,
        w: Int,
        level: Int64,
        tables t: FrontierSharp.Tables
    ) throws -> [Float] {
        try ymixFloat(Array(src), h: h, w: w, level: level, tables: t)
    }

    /// `sharpness_ymix_float` for one band: `src` is `h * w * 3` `Float` codes (row-major, interleaved RGB).
    /// Returns `h * w * 3` `Float`. Uses plain `*` and `+` (no `fma`).
    package static func ymixFloat(
        _ src: [Float],
        h: Int,
        w: Int,
        level: Int64,
        tables t: FrontierSharp.Tables
    ) throws -> [Float] {
        guard src.count == h * w * 3 else {
            throw FrontierError.invalidDimensions("ValueError: cannot reshape array of size \(src.count) into shape (\(h),\(w),3)")
        }
        if h <= 12 || w <= 12 {
            return src
        }
        let n = h * w
        var orig: [[Double]] = (0..<3).map { _ in [Double](repeating: 0.0, count: n) }
        src.withUnsafeBufferPointer { sb in
            guard let sp = sb.baseAddress else { return }
            for c in 0..<3 {
                orig[c].withUnsafeMutableBufferPointer { ob in
                    guard let op = ob.baseAddress else { return }
                    for i in 0..<n {
                        op[i] = Double(sp[i * 3 + c])
                    }
                }
            }
        }

        let p = try FrontierSharp.paramFor(code: level, tables: t)
        let w9 = [0, 1, 2, 3, 4].map { getI16(p, 0x26b8 + 2 * $0) }
        let qLut = p[0..<0x800]
        let dirLut = p[0x7ff..<(0x7ff + 55 * 55)]
        var tapOffsets = [Int](repeating: 0, count: 6 * 8 * 10)
        for j in 0..<6 {
            for o in 0..<8 {
                for k in 0..<10 {
                    let b = p[0x13d0 + j * 80 + o * 10 + k]
                    tapOffsets[(j * 8 + o) * 10 + k] = Int(Int8(bitPattern: b)) - 4
                }
            }
        }

        let w3_0 = getI16(p, 0x26ce)
        let w3_1 = getI16(p, 0x26d0)
        let clipLo = getI16(p, 0x26d8)
        let clipHi = getI16(p, 0x26da)
        func u8Tab(_ off: Int) -> [Double] {
            p[off..<(off + 512)].map { Double($0) }
        }
        func i16Tab(_ off: Int) throws -> FrontierLut {
            try FrontierLut((0..<256).map { getI16(p, off + 2 * $0) })
        }

        let lp9 = orig.map { lpf9F($0, h: h, w: w, wt: w9) }
        let lp3 = orig.map { lpf3F($0, h: h, w: w, w0: w3_0, w1: w3_1) }
        var hp9 = [[Double]](repeating: [Double](repeating: 0.0, count: n), count: 3)
        var hp3 = [[Double]](repeating: [Double](repeating: 0.0, count: n), count: 3)
        for c in 0..<3 {
            orig[c].withUnsafeBufferPointer { ob in
                lp9[c].withUnsafeBufferPointer { l9b in
                    lp3[c].withUnsafeBufferPointer { l3b in
                        hp9[c].withUnsafeMutableBufferPointer { h9b in
                            hp3[c].withUnsafeMutableBufferPointer { h3b in
                                guard let op = ob.baseAddress, let l9p = l9b.baseAddress, let l3p = l3b.baseAddress,
                                      let h9p = h9b.baseAddress, let h3p = h3b.baseAddress else { return }
                                for i in 0..<n {
                                    let ov = op[i]
                                    h9p[i] = ov - l9p[i]
                                    h3p[i] = ov - l3p[i]
                                }
                            }
                        }
                    }
                }
            }
        }

        func lum(_ q: [[Double]]) -> [Double] {
            var y = [Double](repeating: 0.0, count: n)
            q[0].withUnsafeBufferPointer { q0b in
                q[1].withUnsafeBufferPointer { q1b in
                    q[2].withUnsafeBufferPointer { q2b in
                        y.withUnsafeMutableBufferPointer { yb in
                            guard let p0 = q0b.baseAddress, let p1 = q1b.baseAddress,
                                  let p2 = q2b.baseAddress, let yp = yb.baseAddress else { return }
                            for i in 0..<n {
                                yp[i] = (p0[i] + 2.0 * p1[i] + p2[i]) * 0.25
                            }
                        }
                    }
                }
            }
            return y
        }

        let y9 = lum(hp9)
        let y3 = lum(hp3)

        let ymMed = try FrontierLut(u8Tab(0x21b0))
        let ymFin = try FrontierLut(u8Tab(0x23b0))
        let thY = try i16Tab(0x2cdc)

        for c in 0..<3 {
            let planeD = hp9[c].map(roundI32TiesEven)
            let ori = FrontierSharp.classify(FrontierSharp.Plane(h: h, w: w, d: planeD), qLut: qLut, dirLut: dirLut)
            let thC = try i16Tab(0x26dc + c * 0x200)
            let gMed = try FrontierLut(u8Tab(0x15b0 + c * 0x200))
            let gFin = try FrontierLut(u8Tab(0x1bb0 + c * 0x200))

            hp9[c].withUnsafeBufferPointer { hcb in
                hp3[c].withUnsafeBufferPointer { h3b in
                    lp9[c].withUnsafeBufferPointer { l9b in
                        y9.withUnsafeBufferPointer { y9b in
                            y3.withUnsafeBufferPointer { y3b in
                                ori.withUnsafeBufferPointer { orib in
                                    tapOffsets.withUnsafeBufferPointer { tapb in
                                        orig[c].withUnsafeMutableBufferPointer { ob in
                                            guard let hc = hcb.baseAddress, let h3p = h3b.baseAddress,
                                                  let l9p = l9b.baseAddress, let y9p = y9b.baseAddress,
                                                  let y3p = y3b.baseAddress, let orip = orib.baseAddress,
                                                  let tapp = tapb.baseAddress, let op = ob.baseAddress else { return }

                                            let dxYBase = 4 * 80
                                            let dyYBase = 5 * 80

                                            for r in 4..<(h - 4) {
                                                let rOff = r * w
                                                for col in 4..<(w - 4) {
                                                    let i = rOff + col
                                                    let o = Int(orip[i])
                                                    var ap = 0.0
                                                    var an = 0.0
                                                    var et = 0.0
                                                    let o10 = o * 10
                                                    let b0 = 0 * 80 + o10
                                                    let b1 = 1 * 80 + o10
                                                    let b2 = 2 * 80 + o10
                                                    let b3 = 3 * 80 + o10
                                                    for k in 0..<10 {
                                                        let apIdx = (r + tapp[b1 + k]) * w + (col + tapp[b0 + k])
                                                        let anIdx = (r + tapp[b3 + k]) * w + (col + tapp[b2 + k])
                                                        let tyIdx = (r + tapp[dyYBase + k]) * w + (col + tapp[dxYBase + k])
                                                        ap += hc[apIdx]
                                                        an += hc[anIdx]
                                                        et += abs(y9p[tyIdx])
                                                    }
                                                    let eDir = abs(ap - an)
                                                    let l9 = l9p[i]
                                                    let or_ = op[i]
                                                    let h3 = h3p[i]
                                                    let q = l9 / 4.0
                                                    let i5 = clip(eDir - thC.at(q), 0.0, 511.0)
                                                    let i6 = clip(npMax(et - thY.at(q), i5), 0.0, 511.0)
                                                    let wf = ymFin.at(i5)
                                                    let wm = ymMed.at(i5)
                                                    let yh9 = y9p[i]
                                                    let yh3 = y3p[i]
                                                    let fine = clip(gFin.at(i6) / 16.0 * ((yh3 * (64.0 - wf) + wf * h3) / 64.0), clipLo, clipHi)
                                                    let med = gMed.at(i6) / 64.0 * (((yh9 - yh3) * (64.0 - wm) + wm * ((or_ - h3) - l9)) / 64.0)
                                                    op[i] = clip(l9 + h3 + med + fine, 0.0, 1023.0)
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

        var res = [Float](repeating: 0.0, count: n * 3)
        orig[0].withUnsafeBufferPointer { o0b in
            orig[1].withUnsafeBufferPointer { o1b in
                orig[2].withUnsafeBufferPointer { o2b in
                    res.withUnsafeMutableBufferPointer { rb in
                        guard let o0 = o0b.baseAddress, let o1 = o1b.baseAddress,
                              let o2 = o2b.baseAddress, let rp = rb.baseAddress else { return }
                        for i in 0..<n {
                            let idx = i * 3
                            rp[idx]     = Float(o0[i])
                            rp[idx + 1] = Float(o1[i])
                            rp[idx + 2] = Float(o2[i])
                        }
                    }
                }
            }
        }
        return res
    }
}
