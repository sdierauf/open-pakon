import Foundation

package enum FrontierHypertoneFloat {
    package struct Params: Sendable {
        package var w: [Int32]
        package var n: Int
        package var f1: (Int32, Int32)
        package var f2: (Int32, Int32)
        package var tb: [Double]

        package init(w: [Int32], n: Int, f1: (Int32, Int32), f2: (Int32, Int32), tb: [Double]) {
            self.w = w
            self.n = n
            self.f1 = f1
            self.f2 = f2
            self.tb = tb
        }
    }

    @inline(__always)
    private static func clip32(_ v: Float, _ hi: Float) -> Float {
        let t = v < 0.0 ? 0.0 : v
        return t > hi ? hi : t
    }

    @inline(__always)
    private static func clip64(_ v: Double, _ hi: Double) -> Double {
        let t = v < 0.0 ? 0.0 : v
        return t > hi ? hi : t
    }

    private static func transpose(_ src: [Float], rows: Int, cols: Int) -> [Float] {
        var t = [Float](repeating: 0.0, count: src.count)
        src.withUnsafeBufferPointer { sp in
            t.withUnsafeMutableBufferPointer { tp in
                guard let sb = sp.baseAddress, let tb = tp.baseAddress else { return }
                for r in 0..<rows {
                    let rowOff = r * cols
                    for c in 0..<cols {
                        tb[c * rows + r] = sb[rowOff + c]
                    }
                }
            }
        }
        return t
    }

    private static func iirAxis0(
        _ x: [Float],
        rows: Int,
        cols: Int,
        n: Int,
        p: Float,
        initS: Float,
        g: Float
    ) throws -> [Float] {
        var ext = [Float](repeating: 0.0, count: (rows + n) * cols)
        ext.withUnsafeMutableBufferPointer { ep in
            x.withUnsafeBufferPointer { xp in
                guard let dst = ep.baseAddress, let src = xp.baseAddress else { return }
                memcpy(dst, src, rows * cols * MemoryLayout<Float>.stride)
                let lastSrc = src.advanced(by: (rows - 1) * cols)
                let rowBytes = cols * MemoryLayout<Float>.stride
                for k in 0..<n {
                    memcpy(dst.advanced(by: (rows + k) * cols), lastSrc, rowBytes)
                }
            }
        }
        return try FrontierFloatMisc.iirAxis0F32(
            ext: ext,
            rows: rows + n,
            cols: cols,
            l: rows,
            p: p,
            initS: initS,
            g: g
        )
    }

    private static func blur(
        _ y: [Float],
        h: Int,
        w: Int,
        n: Int,
        filt: (Int32, Int32)
    ) throws -> [Float] {
        let (a, initVal) = filt
        if a == 0 {
            return y
        }
        let p64 = Double(a) / 128.0
        let p = Float(p64)
        let g = Float(1.0 - p64)
        let initS = Float(Double(initVal) / 128.0)
        let yt = transpose(y, rows: h, cols: w)
        let zt = try iirAxis0(yt, rows: w, cols: h, n: n, p: p, initS: initS, g: g)
        let z = transpose(zt, rows: w, cols: h)
        return try iirAxis0(z, rows: h, cols: w, n: n, p: p, initS: initS, g: g)
    }

    /// `x`: `h * w * 3` `Float` 10-bit image (row-major, RGB). Returns `h * w * 3` `Float`, clipped to `0...1023`.
    package static func hypertoneFloat(
        _ x: [Float],
        h: Int,
        w: Int,
        params p: Params,
        ta: [Double]
    ) throws -> [Float] {
        guard h > 0, w > 0, p.n >= 0, p.w.count == 3, x.count == h * w * 3 else {
            throw FrontierError.invalidDimensions("hypertoneFloat: bad image size")
        }
        guard !p.tb.isEmpty, !ta.isEmpty else {
            throw FrontierError.invalidData("hypertoneFloat: empty table")
        }
        let n = h * w
        let wf0 = Float(p.w[0])
        let wf1 = Float(p.w[1])
        let wf2 = Float(p.w[2])

        var y = [Float](repeating: 0.0, count: n)
        x.withUnsafeBufferPointer { xb in
            y.withUnsafeMutableBufferPointer { yb in
                guard let xp = xb.baseAddress, let yp = yb.baseAddress else { return }
                for i in 0..<n {
                    let b = i * 3
                    yp[i] = (wf0 * xp[b] + wf1 * xp[b + 1] + wf2 * xp[b + 2]) / 128.0
                }
            }
        }

        let y1 = try blur(y, h: h, w: w, n: p.n, filt: p.f1)
        let y2 = try blur(y, h: h, w: w, n: p.n, filt: p.f2)
        let tb = try FrontierLut(p.tb)
        let taL = try FrontierLut(ta)

        var corr = [Float](repeating: 0.0, count: n)
        y1.withUnsafeBufferPointer { y1b in
            y2.withUnsafeBufferPointer { y2b in
                corr.withUnsafeMutableBufferPointer { cb in
                    guard let p1 = y1b.baseAddress, let p2 = y2b.baseAddress, let cp = cb.baseAddress else { return }
                    for i in 0..<n {
                        let y1v = p1[i]
                        let d = y1v - p2[i]
                        let sg: Double = d > 0.0 ? 1.0 : (d < 0.0 ? -1.0 : 0.0)
                        let m = Float.minimum(abs(d), 511.0)
                        let t = sg * tb.at(Double(m))
                        let z = clip64(Double(y1v) - t, 1023.0)
                        cp[i] = Float(taL.at(z) / 4.0)
                    }
                }
            }
        }

        var out = [Float](repeating: 0.0, count: n * 3)
        x.withUnsafeBufferPointer { xb in
            corr.withUnsafeBufferPointer { cb in
                out.withUnsafeMutableBufferPointer { ob in
                    guard let xp = xb.baseAddress, let cp = cb.baseAddress, let op = ob.baseAddress else { return }
                    for i in 0..<n {
                        let b = i * 3
                        let c = cp[i]
                        op[b]     = clip32(xp[b]     + c, 1023.0)
                        op[b + 1] = clip32(xp[b + 1] + c, 1023.0)
                        op[b + 2] = clip32(xp[b + 2] + c, 1023.0)
                    }
                }
            }
        }
        return out
    }
}
