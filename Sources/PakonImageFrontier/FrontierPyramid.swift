import Foundation

/// The face detector's image pyramid (`pyramid.rs`). Integer maths; `tdiv` truncates toward zero.
package enum FrontierPyramid {
    package struct Grey: Equatable, Sendable {
        package var p: [UInt8]
        package var h: Int
        package var w: Int

        package init(p: [UInt8], h: Int, w: Int) {
            self.p = p
            self.h = h
            self.w = w
        }
    }

    package static let cScale: Double = 0.7936

    @inline(__always)
    private static func tdiv(_ a: Int64, _ b: Int64) -> Int64 {
        a / b
    }

    @inline(__always)
    private static func divEuclid(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        let r = a % b
        if r < 0 {
            return b > 0 ? q - 1 : q + 1
        }
        return q
    }

    /// One 4-tap pass along axis 0 of a `(len, inner)` `Int64` array. `wt` is flat `(n, 4)` row-major.
    private static func pass(
        a: [Int64],
        len: Int,
        inner: Int,
        idx: [Int16],
        wt: [Int16],
        n: Int
    ) throws -> [Int64] {
        guard len > 0 else {
            throw FrontierError.invalidDimensions("resize of an empty axis")
        }
        let wtRows = wt.count / 4
        guard idx.count >= n && wtRows >= n else {
            throw FrontierError.invalidDimensions("resize tables have \(min(idx.count, wtRows)) rows, \(n) needed")
        }
        var out = [Int64](repeating: 0, count: n * inner)
        let maxR = Int64(len - 1)
        let ds: (Int64, Int64, Int64, Int64) = (-1, 0, 1, 2)
        a.withUnsafeBufferPointer { srcBuf in
            out.withUnsafeMutableBufferPointer { outBuf in
                idx.withUnsafeBufferPointer { idxBuf in
                    wt.withUnsafeBufferPointer { wtBuf in
                        for j in 0..<n {
                            let s = Int64(idxBuf[j])
                            let outOff = j * inner
                            let wtOff = j * 4
                            let r0 = Int(min(max(s + ds.0, 0), maxR)) * inner
                            let r1 = Int(min(max(s + ds.1, 0), maxR)) * inner
                            let r2 = Int(min(max(s + ds.2, 0), maxR)) * inner
                            let r3 = Int(min(max(s + ds.3, 0), maxR)) * inner
                            let w0 = Int64(wtBuf[wtOff])
                            let w1 = Int64(wtBuf[wtOff + 1])
                            let w2 = Int64(wtBuf[wtOff + 2])
                            let w3 = Int64(wtBuf[wtOff + 3])
                            for m in 0..<inner {
                                outBuf[outOff + m] =
                                    w0 * srcBuf[r0 + m]
                                    + w1 * srcBuf[r1 + m]
                                    + w2 * srcBuf[r2 + m]
                                    + w3 * srcBuf[r3 + m]
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// `pyramid.resize_rgb(src (h, w, 3) u8, W, IDX, outw, outh) -> (outh, outw, 3) u8`
    /// `wt` is flat `(rows * 4)` `Int16`.
    package static func resizeRgb(
        src: [UInt8],
        w: Int,
        h: Int,
        wt: [Int16],
        idx: [Int16],
        outw: Int,
        outh: Int
    ) throws -> [UInt8] {
        guard w >= 0 && h >= 0 && outw >= 0 && outh >= 0 && src.count == w * h * 3 else {
            throw FrontierError.invalidDimensions("resize source size")
        }
        var t = [Int64](repeating: 0, count: w * h * 3)
        src.withUnsafeBufferPointer { srcBuf in
            t.withUnsafeMutableBufferPointer { tBuf in
                for y in 0..<h {
                    for x in 0..<w {
                        let sOff = (y * w + x) * 3
                        let dOff = (x * h + y) * 3
                        tBuf[dOff] = Int64(srcBuf[sOff])
                        tBuf[dOff + 1] = Int64(srcBuf[sOff + 1])
                        tBuf[dOff + 2] = Int64(srcBuf[sOff + 2])
                    }
                }
            }
        }
        var hp = try pass(a: t, len: w, inner: h * 3, idx: idx, wt: wt, n: outw)
        hp.withUnsafeMutableBufferPointer { hpBuf in
            for i in 0..<hpBuf.count {
                let v = hpBuf[i]
                hpBuf[i] = ((((v + 0x20) >> 6) + 0x8000) & 0xffff) - 0x8000
            }
        }
        var t2 = [Int64](repeating: 0, count: h * outw * 3)
        hp.withUnsafeBufferPointer { hpBuf in
            t2.withUnsafeMutableBufferPointer { t2Buf in
                for x in 0..<outw {
                    for y in 0..<h {
                        let sOff = (x * h + y) * 3
                        let dOff = (y * outw + x) * 3
                        t2Buf[dOff] = hpBuf[sOff]
                        t2Buf[dOff + 1] = hpBuf[sOff + 1]
                        t2Buf[dOff + 2] = hpBuf[sOff + 2]
                    }
                }
            }
        }
        let v = try pass(a: t2, len: h, inner: outw * 3, idx: idx, wt: wt, n: outh)
        var out = [UInt8](repeating: 0, count: v.count)
        v.withUnsafeBufferPointer { vBuf in
            out.withUnsafeMutableBufferPointer { outBuf in
                for i in 0..<vBuf.count {
                    let q = (vBuf[i] + 0x2000) >> 14
                    outBuf[i] = UInt8(min(max(q, 0), 255))
                }
            }
        }
        return out
    }

    /// `pyramid.luma(rgb)` on the first `cols` columns of an `(h, w, 3)` image
    package static func luma(rgb: [UInt8], w: Int, h: Int, cols: Int) throws -> Grey {
        guard w >= 0 && h >= 0 && cols >= 0 && rgb.count == w * h * 3 && cols <= w else {
            throw FrontierError.invalidDimensions("luma size")
        }
        var p = [UInt8](repeating: 0, count: h * cols)
        rgb.withUnsafeBufferPointer { src in
            p.withUnsafeMutableBufferPointer { dst in
                for y in 0..<h {
                    let sRow = y * w
                    let dRow = y * cols
                    for x in 0..<cols {
                        let o = (sRow + x) * 3
                        let v = (77 * Int64(src[o]) + 151 * Int64(src[o + 1]) + 28 * Int64(src[o + 2])) >> 8
                        dst[dRow + x] = UInt8(min(max(v, 0), 255))
                    }
                }
            }
        }
        return Grey(p: p, h: h, w: cols)
    }

    /// `pyramid.bilinear_q10(src, dstw, dsth, scale, cx16, cy16)`
    package static func bilinearQ10(
        src: Grey,
        dstw: Int,
        dsth: Int,
        scale: Int64,
        cx16: Int64,
        cy16: Int64
    ) throws -> Grey {
        guard dstw >= 0 && dsth >= 0 else {
            throw FrontierError.invalidDimensions("negative bilinear destination size")
        }
        let srch = Int64(src.h)
        let srcw = Int64(src.w)
        guard srch >= 2 && srcw >= 2 else {
            throw FrontierError.invalidDimensions("bilinear source smaller than 2x2")
        }
        guard scale != 0 else {
            throw FrontierError.invalidData("bilinear scale 0")
        }
        let cxd = 8 * (Int64(dstw) - 1)
        let cyd = 8 * (Int64(dsth) - 1)
        @inline(__always)
        func split(_ s: Int64) -> (Int64, Int64) {
            let i0 = tdiv(s, 16)
            return (i0, tdiv(s << 10, 16) - (i0 << 10))
        }
        var xs = [(ok: Bool, ixc: Int, fx: Int64)]()
        xs.reserveCapacity(dstw)
        for i in 0..<Int64(dstw) {
            let sx = tdiv((16 * i - cxd) << 10, scale) + cx16
            let (ix, fx) = split(sx)
            let ok = sx >= 0 && sx <= 16 * srcw - 32
            let ixc = Int(min(max(ix, 0), srcw - 2))
            xs.append((ok, ixc, fx))
        }
        var p = [UInt8](repeating: 0, count: dstw * dsth)
        let srcWInt = src.w
        src.p.withUnsafeBufferPointer { sBuf in
            p.withUnsafeMutableBufferPointer { pBuf in
                xs.withUnsafeBufferPointer { xBuf in
                    for j in 0..<Int64(dsth) {
                        let sy = tdiv((16 * j - cyd) << 10, scale) + cy16
                        let (iy, fy) = split(sy)
                        let oky = sy >= 0 && sy <= 16 * srch - 32
                        let iyc = Int(min(max(iy, 0), srch - 2))
                        let r0Off = iyc * srcWInt
                        let r1Off = (iyc + 1) * srcWInt
                        let dOff = Int(j) * dstw
                        let oneMinusFy = 1024 - fy
                        if !oky {
                            continue
                        }
                        for i in 0..<dstw {
                            let xItem = xBuf[i]
                            if !xItem.ok { continue }
                            let ixc = xItem.ixc
                            let fx = xItem.fx
                            let oneMinusFx = 1024 - fx
                            let row1 = Int64(sBuf[r1Off + ixc]) * oneMinusFx + Int64(sBuf[r1Off + ixc + 1]) * fx
                            let row0 = Int64(sBuf[r0Off + ixc]) * oneMinusFx + Int64(sBuf[r0Off + ixc + 1]) * fx
                            let t = row1 * fy + row0 * oneMinusFy
                            pBuf[dOff + i] = UInt8(truncatingIfNeeded: t >> 20)
                        }
                    }
                }
            }
        }
        return Grey(p: p, h: dsth, w: dstw)
    }

    /// `pyramid.halve(img)`: 2x2 box mean (`>> 2`) on the `floor(h/2) x floor(w/2)` grid
    package static func halve(_ a: Grey) -> Grey {
        let h2 = a.h / 2
        let w2 = a.w / 2
        var p = [UInt8](repeating: 0, count: h2 * w2)
        let aw = a.w
        a.p.withUnsafeBufferPointer { sBuf in
            p.withUnsafeMutableBufferPointer { dBuf in
                for j in 0..<h2 {
                    let r0 = (2 * j) * aw
                    let r1 = (2 * j + 1) * aw
                    let dRow = j * w2
                    for i in 0..<w2 {
                        let c0 = 2 * i
                        let sum = Int64(sBuf[r0 + c0])
                            + Int64(sBuf[r0 + c0 + 1])
                            + Int64(sBuf[r1 + c0])
                            + Int64(sBuf[r1 + c0 + 1])
                        dBuf[dRow + i] = UInt8(truncatingIfNeeded: sum >> 2)
                    }
                }
            }
        }
        return Grey(p: p, h: h2, w: w2)
    }

    /// `pyramid.level_dims(rows, cols, short0) -> ([(rows, cols); 3], [s0, s1, s2])`
    package static func levelDims(rows: Int64, cols: Int64, short0: Int64) throws -> ([(Int64, Int64)], [Int64]) {
        guard rows > 0 && cols > 0 else {
            throw FrontierError.invalidDimensions("level_dims of an empty image")
        }
        let s1d = Double(short0) * cScale + 0.5
        let s1 = Int64(s1d.rounded(.towardZero))
        let s2d = Double(s1) * cScale + 0.5
        let s2 = Int64(s2d.rounded(.towardZero))
        let s = [short0, s1, s2]
        func dim(_ sk: Int64) -> (Int64, Int64) {
            if cols < rows {
                return (divEuclid(rows * sk, cols), sk)
            } else {
                return (sk, divEuclid(cols * sk, rows))
            }
        }
        return ([dim(s[0]), dim(s[1]), dim(s[2])], s)
    }

    /// `pyramid.nodes_from_luma(Y, nlev): [node][level]` for the three scale nodes
    package static func nodesFromLuma(_ y: Grey, nlev: Int) throws -> [[Grey]] {
        let (dims, s) = try levelDims(rows: Int64(y.h), cols: Int64(y.w), short0: 384)
        var base = [y]
        for k in 1..<3 {
            let (r, c) = dims[k]
            guard r >= 0 && c >= 0 else {
                throw FrontierError.invalidDimensions("negative node size")
            }
            let b = try bilinearQ10(
                src: y,
                dstw: Int(c),
                dsth: Int(r),
                scale: tdiv(s[k] << 10, s[0]),
                cx16: 8 * (Int64(y.w) - 1),
                cy16: 8 * (Int64(y.h) - 1)
            )
            base.append(b)
        }
        let count = max(nlev, 1)
        return base.map { b in
            var lv = [b]
            lv.reserveCapacity(count)
            for _ in 1..<count {
                lv.append(halve(lv[lv.count - 1]))
            }
            return lv
        }
    }
}
