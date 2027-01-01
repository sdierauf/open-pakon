import Foundation

package struct FrontierLut: Sendable {
    package let t: [Double]
    package let d: [Double]

    package init(_ t: [Double]) throws {
        guard !t.isEmpty else {
            throw FrontierError.invalidData("lut: empty table")
        }
        self.t = t
        var d = [Double](repeating: 0.0, count: t.count)
        if t.count > 1 {
            for i in 0..<(t.count - 1) {
                d[i] = t[i + 1] - t[i]
            }
        }
        self.d = d
    }

    @inline(__always)
    package func at(_ x: Double) -> Double {
        let hi = Double(t.count - 1)
        let v = x < 0.0 ? 0.0 : (x > hi ? hi : x)
        if v.isNaN {
            return v
        }
        let i = Int(v)
        return d[i] * (v - Double(i)) + t[i]
    }
}

package enum FrontierFloatMisc {
    package static func lutInterp(_ table: [Double], _ x: [Double]) throws -> [Double] {
        let lut = try FrontierLut(table)
        return x.map { lut.at($0) }
    }

    /// `_iir_axis0` on `Float` values: `ext` is `(rows, cols)` row-major (the replicate-extended array),
    /// returns `(l, cols)` `Float`.
    /// Per column: `s = x[0] * initS`; forward `s = s * p + x[i]`, `f[i] = s * g`;
    /// then the same backward over `f`; keep the first `l` rows.
    package static func iirAxis0F32(
        ext: [Float],
        rows: Int,
        cols: Int,
        l: Int,
        p: Float,
        initS: Float,
        g: Float
    ) throws -> [Float] {
        guard rows > 0, cols >= 0, l >= 0, l <= rows, ext.count == rows * cols else {
            throw FrontierError.invalidDimensions("iirAxis0F32: ext has the wrong size")
        }
        if l == 0 || cols == 0 {
            return []
        }
        var f = [Float](repeating: 0.0, count: rows * cols)
        var out = [Float](repeating: 0.0, count: l * cols)
        var s = [Float](repeating: 0.0, count: cols)

        ext.withUnsafeBufferPointer { ep in
            f.withUnsafeMutableBufferPointer { fp in
                out.withUnsafeMutableBufferPointer { op in
                    s.withUnsafeMutableBufferPointer { sp in
                        guard let e = ep.baseAddress,
                              let fb = fp.baseAddress,
                              let ob = op.baseAddress,
                              let sb = sp.baseAddress else { return }

                        for c in 0..<cols {
                            sb[c] = e[c] * initS
                        }
                        for i in 0..<rows {
                            let rowOff = i * cols
                            for c in 0..<cols {
                                let ns = sb[c] * p + e[rowOff + c]
                                sb[c] = ns
                                fb[rowOff + c] = ns * g
                            }
                        }

                        let lastOff = (rows - 1) * cols
                        for c in 0..<cols {
                            sb[c] = fb[lastOff + c] * initS
                        }
                        for i in stride(from: rows - 1, through: 0, by: -1) {
                            let rowOff = i * cols
                            for c in 0..<cols {
                                let ns = sb[c] * p + fb[rowOff + c]
                                sb[c] = ns
                                if i < l {
                                    ob[rowOff + c] = ns * g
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
