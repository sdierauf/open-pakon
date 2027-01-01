import Foundation

package enum FrontierInputCodes {
    /// Area-average `img` (`h * w * 3` Double) into non-overlapping `f x f` blocks so long side <= `longSide`.
    package static func prescan(
        img: [Double],
        h: Int,
        w: Int,
        longSide: Int
    ) throws -> (img: [Double], h: Int, w: Int) {
        guard h >= 0, w >= 0, img.count == h * w * 3 else {
            throw FrontierError.invalidDimensions("prescan: expected \(h)x\(w)x3 values, got \(img.count)")
        }
        guard longSide > 0 else {
            throw FrontierError.invalidDimensions("prescan: long_side must be > 0")
        }
        let long = max(h, w)
        let f = max(1, (long + longSide - 1) / longSide)
        let h2 = h / f
        let w2 = w / f
        let area = Double(f * f)
        var out = [Double](repeating: 0.0, count: h2 * w2 * 3)

        img.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                for by in 0..<h2 {
                    let y0 = by * f
                    for bx in 0..<w2 {
                        let x0 = bx * f
                        var s0 = 0.0, s1 = 0.0, s2 = 0.0
                        for dy in 0..<f {
                            let rowBase = (y0 + dy) * w + x0
                            for dx in 0..<f {
                                let idx = (rowBase + dx) * 3
                                s0 += src[idx]
                                s1 += src[idx + 1]
                                s2 += src[idx + 2]
                            }
                        }
                        let dstIdx = (by * w2 + bx) * 3
                        dst[dstIdx] = s0 / area
                        dst[dstIdx + 1] = s1 / area
                        dst[dstIdx + 2] = s2 / area
                    }
                }
            }
        }
        return (out, h2, w2)
    }

    private static func rowDensityScaled(
        _ row: ArraySlice<Double>,
        white: [Double],
        matrix: [Double]?,
        base: [Double],
        codesPerD: Double
    ) -> [Double] {
        var d = [Double](repeating: 0.0, count: row.count)
        let pxCount = row.count / 3
        let baseIdx = row.startIndex
        for p in 0..<pxCount {
            let idx = baseIdx + p * 3
            for c in 0..<3 {
                let ratio = row[idx + c] / white[c]
                let clamped = ratio < 1e-9 ? 1e-9 : ratio
                d[p * 3 + c] = -log10(clamped)
            }
        }
        if let m = matrix {
            for p in 0..<pxCount {
                d[p * 3 + 0] -= base[0]
                d[p * 3 + 1] -= base[1]
                d[p * 3 + 2] -= base[2]
            }
            FrontierChainFloat.matmul(&d, m)
            for p in 0..<pxCount {
                d[p * 3 + 0] += base[0]
                d[p * 3 + 1] += base[1]
                d[p * 3 + 2] += base[2]
            }
        }
        for i in 0..<d.count {
            d[i] *= codesPerD
        }
        return d
    }

    private static func checkRowCount(count: Int, w: Int) throws -> Int {
        guard w >= 0 else {
            throw FrontierError.invalidDimensions("density_codes: negative w \(w)")
        }
        if w == 0 {
            if count == 0 { return 0 }
            throw FrontierError.invalidDimensions("density_codes: w is 0")
        }
        guard count % (w * 3) == 0 else {
            throw FrontierError.invalidDimensions("density_codes: \(count) values is not rows of \(w)x3")
        }
        return count / (w * 3)
    }

    package static func densityCodes(
        lin: [Double],
        w: Int,
        white: [Double],
        codesPerD: Double,
        matrix: [Double]? = nil,
        base: [Double]? = nil
    ) throws -> [UInt16] {
        let rows = try checkRowCount(count: lin.count, w: w)
        let b = base ?? [0.0, 0.0, 0.0]
        let rowLen = w * 3
        var out = [UInt16]()
        out.reserveCapacity(lin.count)
        for r in 0..<rows {
            let d = rowDensityScaled(lin[r * rowLen..<(r + 1) * rowLen], white: white, matrix: matrix, base: b, codesPerD: codesPerD)
            for v in d {
                let c = floor(v + 0.5)
                out.append(c.isNaN ? 0 : UInt16(min(max(c, 0.0), 4095.0)))
            }
        }
        return out
    }

    package static func densityCodesExact(
        lin: [Double],
        w: Int,
        white: [Double],
        codesPerD: Double,
        matrix: [Double]? = nil,
        base: [Double]? = nil
    ) throws -> [Float] {
        let rows = try checkRowCount(count: lin.count, w: w)
        let b = base ?? [0.0, 0.0, 0.0]
        let rowLen = w * 3
        var out = [Float]()
        out.reserveCapacity(lin.count)
        for r in 0..<rows {
            let d = rowDensityScaled(lin[r * rowLen..<(r + 1) * rowLen], white: white, matrix: matrix, base: b, codesPerD: codesPerD)
            for v in d {
                // Match Rust `v.clamp(0.0, 4095.0) as f32` (min(max(v, 0), 4095) preserves 0..4095; NaN stays NaN in Rust or 0? In Rust `f64::clamp` keeps NaN).
                let c = v < 0.0 ? 0.0 : (v > 4095.0 ? 4095.0 : v)
                out.append(Float(c))
            }
        }
        return out
    }

    package static func densityLut(white: [Double], toLin: (UInt16) -> Double) -> [[Double]] {
        var lut = [[Double]](repeating: [Double](repeating: 0.0, count: 65536), count: 3)
        for v in 0...65535 {
            let lin = toLin(UInt16(v))
            for c in 0..<3 {
                let ratio = lin / white[c]
                let clamped = ratio < 1e-9 ? 1e-9 : ratio
                lut[c][v] = -log10(clamped)
            }
        }
        return lut
    }

    private static func rowDensityScaledU16(
        _ raw: UnsafeBufferPointer<UInt16>,
        rowOffset: Int,
        pxCount: Int,
        l0: UnsafeBufferPointer<Double>,
        l1: UnsafeBufferPointer<Double>,
        l2: UnsafeBufferPointer<Double>,
        matrix: [Double]?,
        base: [Double],
        codesPerD: Double,
        d: inout [Double]
    ) {
        d.withUnsafeMutableBufferPointer { dst in
            for p in 0..<pxCount {
                let s = rowOffset + p * 3
                let o = p * 3
                dst[o] = l0[Int(raw[s])]
                dst[o + 1] = l1[Int(raw[s + 1])]
                dst[o + 2] = l2[Int(raw[s + 2])]
            }
        }
        if let m = matrix {
            d.withUnsafeMutableBufferPointer { dst in
                for p in 0..<pxCount {
                    let o = p * 3
                    dst[o] -= base[0]
                    dst[o + 1] -= base[1]
                    dst[o + 2] -= base[2]
                }
            }
            FrontierChainFloat.matmul(&d, m)
            d.withUnsafeMutableBufferPointer { dst in
                for p in 0..<pxCount {
                    let o = p * 3
                    dst[o] += base[0]
                    dst[o + 1] += base[1]
                    dst[o + 2] += base[2]
                }
            }
        }
        d.withUnsafeMutableBufferPointer { dst in
            for i in 0..<dst.count {
                dst[i] *= codesPerD
            }
        }
    }

    package static func densityCodesFromU16(
        raw: [UInt16],
        w: Int,
        lut: [[Double]],
        codesPerD: Double,
        matrix: [Double]? = nil,
        base: [Double]? = nil
    ) throws -> [UInt16] {
        guard lut.count == 3, lut[0].count == 65536, lut[1].count == 65536, lut[2].count == 65536 else {
            throw FrontierError.invalidDimensions("density_lut must be 3x65536")
        }
        let rows = try checkRowCount(count: raw.count, w: w)
        let b = base ?? [0.0, 0.0, 0.0]
        let rowLen = w * 3
        var out = [UInt16](repeating: 0, count: raw.count)
        var d = [Double](repeating: 0.0, count: rowLen)
        raw.withUnsafeBufferPointer { src in
            lut[0].withUnsafeBufferPointer { l0 in
                lut[1].withUnsafeBufferPointer { l1 in
                    lut[2].withUnsafeBufferPointer { l2 in
                        out.withUnsafeMutableBufferPointer { dst in
                            for r in 0..<rows {
                                let rowStart = r * rowLen
                                rowDensityScaledU16(
                                    src,
                                    rowOffset: rowStart,
                                    pxCount: w,
                                    l0: l0, l1: l1, l2: l2,
                                    matrix: matrix,
                                    base: b,
                                    codesPerD: codesPerD,
                                    d: &d
                                )
                                for i in 0..<rowLen {
                                    let c = floor(d[i] + 0.5)
                                    dst[rowStart + i] = c.isNaN ? 0 : UInt16(min(max(c, 0.0), 4095.0))
                                }
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    package static func densityCodesExactFromU16(
        raw: [UInt16],
        w: Int,
        lut: [[Double]],
        codesPerD: Double,
        matrix: [Double]? = nil,
        base: [Double]? = nil
    ) throws -> [Float] {
        guard lut.count == 3, lut[0].count == 65536, lut[1].count == 65536, lut[2].count == 65536 else {
            throw FrontierError.invalidDimensions("density_lut must be 3x65536")
        }
        let rows = try checkRowCount(count: raw.count, w: w)
        let b = base ?? [0.0, 0.0, 0.0]
        let rowLen = w * 3
        var out = [Float](repeating: 0.0, count: raw.count)
        var d = [Double](repeating: 0.0, count: rowLen)
        raw.withUnsafeBufferPointer { src in
            lut[0].withUnsafeBufferPointer { l0 in
                lut[1].withUnsafeBufferPointer { l1 in
                    lut[2].withUnsafeBufferPointer { l2 in
                        out.withUnsafeMutableBufferPointer { dst in
                            for r in 0..<rows {
                                let rowStart = r * rowLen
                                rowDensityScaledU16(
                                    src,
                                    rowOffset: rowStart,
                                    pxCount: w,
                                    l0: l0, l1: l1, l2: l2,
                                    matrix: matrix,
                                    base: b,
                                    codesPerD: codesPerD,
                                    d: &d
                                )
                                for i in 0..<rowLen {
                                    let v = d[i]
                                    let c = v < 0.0 ? 0.0 : (v > 4095.0 ? 4095.0 : v)
                                    dst[rowStart + i] = Float(c)
                                }
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    package static func prescanCodes(
        scan: [Double],
        h: Int,
        w: Int,
        white: [Double],
        base: [Double],
        matrix: [Double]? = nil
    ) throws -> (codes: [UInt16], h: Int, w: Int) {
        let (p, h2, w2) = try prescan(img: scan, h: h, w: w, longSide: 480)
        let codes = try densityCodes(lin: p, w: w2, white: white, codesPerD: 512.0, matrix: matrix, base: base)
        return (codes, h2, w2)
    }

    package static func frameLattice(
        scan: [Double],
        h: Int,
        w: Int,
        white: [Double],
        base: [Double],
        matrix: [Double]?,
        k: [Int64],
        gain: [Double]
    ) throws -> (px: [FrontierPx], dims: (Int64, Int64)) {
        let (codes, h2, w2) = try prescanCodes(scan: scan, h: h, w: w, white: white, base: base, matrix: matrix)
        let post = try FrontierPostInput.postInput(x: codes, k: k, gain: gain)
        let l = try FrontierUnits.lattice(h: Int64(h2), w: Int64(w2), pct: 5)
        var px = [FrontierPx]()
        px.reserveCapacity(l.ys.count)
        post.withUnsafeBufferPointer { buf in
            for idx in 0..<l.ys.count {
                let y = Int(l.ys[idx])
                let x = Int(l.xs[idx])
                let o = (y * w2 + x) * 3
                px.append(FrontierPx(Int64(buf[o]), Int64(buf[o + 1]), Int64(buf[o + 2])))
            }
        }
        return (px, (l.shape.1, l.shape.0))
    }
}
