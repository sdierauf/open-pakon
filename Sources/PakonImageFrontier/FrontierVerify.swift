import Foundation

package typealias FrontierVerifyTables = FrontierVerify.Tables

/// The face detector's second-stage verifier (`verify.rs`).
package enum FrontierVerify {
    package static let nst: Int = 800
    package static let rotC: Double = 0.866
    package static let rotS: Double = 0.5
    package static let blobLen: Int = nst * 16 + nst * 4 + nst * 512 + 64 + 256

    package struct Tables: Equatable, Sendable {
        package var stage: [Int16]   // 800 * 8
        package var thr: [Int16]     // 800 * 2
        package var score: [Int16]   // 800 * 256
        package var lut64: [UInt8]   // 64
        package var lut256: [UInt8]  // 256

        package init(stage: [Int16], thr: [Int16], score: [Int16], lut64: [UInt8], lut256: [UInt8]) {
            self.stage = stage
            self.thr = thr
            self.score = score
            self.lut64 = lut64
            self.lut256 = lut256
        }

        package static func decode(_ b: [UInt8]) throws -> Tables {
            guard b.count == blobLen else {
                throw FrontierError.invalidData("verify blob: \(b.count) bytes, want \(blobLen)")
            }
            @inline(__always)
            func w(_ o: Int) -> Int16 {
                let lo = UInt16(b[o])
                let hi = UInt16(b[o + 1]) << 8
                return Int16(bitPattern: lo | hi)
            }
            var o = 0
            var stage = [Int16](repeating: 0, count: nst * 8)
            for i in 0..<(nst * 8) {
                stage[i] = w(o)
                o += 2
            }
            var thr = [Int16](repeating: 0, count: nst * 2)
            for i in 0..<(nst * 2) {
                thr[i] = w(o)
                o += 2
            }
            var score = [Int16](repeating: 0, count: nst * 256)
            for i in 0..<(nst * 256) {
                score[i] = w(o + 2 * i)
            }
            o += nst * 512
            let lut64 = Array(b[o..<(o + 64)])
            o += 64
            let lut256 = Array(b[o..<(o + 256)])
            for s in 0..<nst {
                let e0 = stage[s * 8]
                let e4 = stage[s * 8 + 4]
                guard (1...3).contains(e0) && (1...3).contains(e4) else {
                    throw FrontierError.invalidData("verify blob: stage level outside 1..3")
                }
            }
            return Tables(stage: stage, thr: thr, score: score, lut64: lut64, lut256: lut256)
        }
    }

    package struct Level: Equatable, Sendable {
        package var h: Int
        package var w: Int
        package var d: [UInt8] // h * w * 2

        package init(h: Int, w: Int, d: [UInt8]) {
            self.h = h
            self.w = w
            self.d = d
        }
    }

    @inline(__always)
    private static func truncToI64(_ x: Double) -> Int64 {
        if x.isNaN { return 0 }
        let t = x.rounded(.towardZero)
        if t >= 9223372036854775808.0 { return Int64.max }
        if t <= -9223372036854775808.0 { return Int64.min }
        return Int64(t)
    }

    /// `ROT_A` (`b == false`) / `ROT_B` (`b == true`) of `verify._rot_tables` at `[8:52, 8:52]`.
    package static func rot(b: Bool, r: Int, c: Int) -> (Int64, Int64) {
        let iy = Double(r) - 22.0
        let ix = Double(c) - 22.0
        if !b {
            return (
                truncToI64(rotC * ix + rotS * iy + rotS),
                truncToI64(rotC * iy - ix * rotS + rotS)
            )
        } else {
            return (
                truncToI64(rotC * ix - rotS * iy + rotS),
                truncToI64(ix * rotS + rotC * iy + rotS)
            )
        }
    }

    /// `verify._rotate`: 44x44 patch read through the rotation table, clamped, by flat index into `buf`.
    package static func rotate(buf: [UInt8], w: Int, h: Int, b: Bool) throws -> [UInt8] {
        let h2 = Int64(h / 2)
        let w2 = Int64(w / 2)
        var o = [UInt8](repeating: 0, count: 44 * 44)
        for r in 0..<44 {
            for c in 0..<44 {
                var (dx, dy) = rot(b: b, r: r, c: c)
                var ty = h2 + dy
                if ty < 0 { dy = -h2; ty = 0 }
                if ty > 0x2b { dy = 0x2b - h2 }
                var tx = w2 + dx
                if tx < 0 { dx = -w2; tx = 0 }
                if tx > 0x2b { dx = 0x2b - w2 }
                let idx = (h2 + dy) * Int64(w) + (w2 + dx)
                guard idx >= 0 && Int(idx) < buf.count else {
                    throw FrontierError.invalidDimensions("rotate: index outside the buffer")
                }
                o[r * 44 + c] = buf[Int(idx)]
            }
        }
        return o
    }

    private static func box11(_ a: [Int32], h: Int, w: Int) -> [Int32] {
        var rows = [Int64](repeating: 0, count: h * w)
        var o = [Int32](repeating: 0, count: h * w)
        let wm1 = Int64(w - 1)
        let hm1 = Int64(h - 1)
        a.withUnsafeBufferPointer { aBuf in
            rows.withUnsafeMutableBufferPointer { rBuf in
                for y in 0..<h {
                    let rowOff = y * w
                    for x in 0..<w {
                        var s: Int64 = 0
                        let x64 = Int64(x)
                        for d in Int64(-5)...Int64(5) {
                            let cx = Int(min(max(x64 + d, 0), wm1))
                            s += Int64(aBuf[rowOff + cx])
                        }
                        rBuf[rowOff + x] = s
                    }
                }
                o.withUnsafeMutableBufferPointer { oBuf in
                    for y in 0..<h {
                        let y64 = Int64(y)
                        let outOff = y * w
                        for x in 0..<w {
                            var s: Int64 = 0
                            for d in Int64(-5)...Int64(5) {
                                let cy = Int(min(max(y64 + d, 0), hm1))
                                s += rBuf[cy * w + x]
                            }
                            oBuf[outOff + x] = Int32(truncatingIfNeeded: s)
                        }
                    }
                }
            }
        }
        return o
    }

    /// `verify._smooth5` along rows (`vert == true`) or columns (`vert == false`); borders zero.
    private static func smooth5(_ a: [Int32], h: Int, w: Int, vert: Bool) -> [Int32] {
        var o = [Int32](repeating: 0, count: h * w)
        let n = vert ? h : w
        if n <= 4 { return o }
        let st = vert ? w : 1
        a.withUnsafeBufferPointer { aBuf in
            o.withUnsafeMutableBufferPointer { oBuf in
                for y in 0..<h {
                    if vert && (y < 2 || y >= n - 2) { continue }
                    let rowOff = y * w
                    for x in 0..<w {
                        if !vert && (x < 2 || x >= n - 2) { continue }
                        let p = rowOff + x
                        let s = ((aBuf[p - st] &+ aBuf[p + st]) &+ (aBuf[p] &* 3)) &* 2
                        oBuf[p] = s &- (aBuf[p - 2 * st] &+ aBuf[p + 2 * st])
                    }
                }
            }
        }
        return o
    }

    /// `verify.descriptors(img, levels)`
    package static func descriptors(img: [UInt8], h0: Int, w0: Int, levels: Int) -> [Level] {
        var m0 = [Int32](repeating: 0, count: img.count)
        for i in 0..<img.count { m0[i] = Int32(img[i]) }
        var h = h0
        var w = w0
        var out = [Level]()
        out.reserveCapacity(levels)
        for _ in 0..<levels {
            let hh = h
            let ww = w
            let hw = h * w
            var v2 = [Int32](repeating: 0, count: hw)
            if h > 2 {
                m0.withUnsafeBufferPointer { mBuf in
                    v2.withUnsafeMutableBufferPointer { vBuf in
                        for y in 1..<(h - 1) {
                            let rPrev = (y - 1) * w
                            let rCur = y * w
                            let rNext = (y + 1) * w
                            for x in 0..<w {
                                vBuf[rCur + x] = (mBuf[rPrev + x] &+ mBuf[rNext + x]) &- (mBuf[rCur + x] &* 2)
                            }
                        }
                    }
                }
            }
            var l1 = m0
            for x in 0..<w {
                l1[x] = 0
                l1[(h - 1) * w + x] = 0
            }
            if w > 4 {
                let s = smooth5(v2, h: h, w: w, vert: false)
                if h > 2 {
                    for y in 1..<(h - 1) {
                        let r = y * w
                        for x in 2..<(w - 2) {
                            l1[r + x] = s[r + x] >> 3
                        }
                    }
                }
            }
            var m1 = [Int32](repeating: 0, count: hw)
            for p in 0..<hw { m1[p] = m0[p] &* 8 }
            if h > 4 {
                let s = smooth5(m0, h: h, w: w, vert: true)
                for y in 2..<(h - 2) {
                    let r = y * w
                    for x in 0..<w {
                        m1[r + x] = s[r + x]
                    }
                }
            }
            var l0 = [Int32](repeating: 0, count: hw)
            if w > 2 {
                m1.withUnsafeBufferPointer { m1Buf in
                    l0.withUnsafeMutableBufferPointer { l0Buf in
                        for y in 0..<h {
                            let r = y * w
                            for x in 1..<(w - 1) {
                                let p = r + x
                                l0Buf[p] = ((m1Buf[p - 1] &+ m1Buf[p + 1]) &- (m1Buf[p] &* 2)) >> 3
                            }
                        }
                    }
                }
            }
            var l2 = m0
            if w > 4 {
                let s = smooth5(m1, h: h, w: w, vert: false)
                for y in 0..<h {
                    let r = y * w
                    for x in 2..<(w - 2) {
                        l2[r + x] = s[r + x] >> 6
                    }
                }
            }
            var sq = [Int32](repeating: 0, count: hw)
            for p in 0..<hw { sq[p] = m0[p] &* m0[p] }
            let b2 = box11(sq, h: h, w: w)
            let b1 = box11(m0, h: h, w: w)
            var d = [UInt8](repeating: 0, count: hw * 2)
            l0.withUnsafeBufferPointer { l0Buf in
                l1.withUnsafeBufferPointer { l1Buf in
                    b2.withUnsafeBufferPointer { b2Buf in
                        b1.withUnsafeBufferPointer { b1Buf in
                            d.withUnsafeMutableBufferPointer { dBuf in
                                for p in 0..<hw {
                                    let b = Int64(b1Buf[p])
                                    var vVar = Int32(truncatingIfNeeded: (Int64(b2Buf[p]) &* 0x79) &- (b &* b))
                                    if vVar < 0x165725 { vVar = 0x165724 }
                                    let v5 = vVar >> 5
                                    let v7 = vVar >> 7
                                    let v9 = vVar >> 9

                                    let lv0 = l0Buf[p]
                                    let e0 = Int32(truncatingIfNeeded: (Int64(lv0) &* Int64(lv0)) &* 900)
                                    let c0: UInt8 = (v5 <= e0 ? 1 : 0) + (v7 <= e0 ? 1 : 0) + (v9 <= e0 ? 1 : 0)
                                    dBuf[p * 2] = (lv0 > 0 ? 4 : 0) | c0

                                    let lv1 = l1Buf[p]
                                    let e1 = Int32(truncatingIfNeeded: (Int64(lv1) &* Int64(lv1)) &* 900)
                                    let c1: UInt8 = (v5 <= e1 ? 1 : 0) + (v7 <= e1 ? 1 : 0) + (v9 <= e1 ? 1 : 0)
                                    dBuf[p * 2 + 1] = (lv1 > 0 ? 4 : 0) | c1
                                }
                            }
                        }
                    }
                }
            }
            out.append(Level(h: hh, w: ww, d: d))
            let nh = (h + 1) / 2
            let nw = (w + 1) / 2
            var nm = [Int32](repeating: 0, count: nh * nw)
            l2.withUnsafeBufferPointer { l2Buf in
                nm.withUnsafeMutableBufferPointer { nmBuf in
                    for y in 0..<nh {
                        let sRow = (2 * y) * w
                        let dRow = y * nw
                        for x in 0..<nw {
                            nmBuf[dRow + x] = l2Buf[sRow + 2 * x]
                        }
                    }
                }
            }
            m0 = nm
            h = nh
            w = nw
        }
        return out
    }

    @inline(__always)
    private static func look(
        t: Tables,
        l: Level,
        pose: Int32,
        chan: Int64,
        row: Int64,
        col: Int64,
        x: Int64,
        y: Int64,
        sh: Int
    ) throws -> UInt8 {
        let hh = Int64(l.h)
        let ww = Int64(l.w)
        let yy = row + (y >> sh)
        let xx = col + (x >> sh)
        let ch: Int64 = (pose == 0 || pose == 2) ? chan : (chan == 0 ? 1 : 0)
        var last: Bool
        var r0: Int64
        var c0: Int64
        var r1: Int64
        var c1: Int64
        switch pose {
        case 0:
            last = (yy == hh - 1)
            r0 = yy; c0 = xx; r1 = yy + 1; c1 = xx
        case 1:
            last = (yy == ww - 1)
            r0 = xx; c0 = ww - yy - 1; r1 = xx; c1 = ww - yy - 2
        case 2:
            last = (yy == hh - 1)
            r0 = hh - yy - 1; c0 = ww - xx - 1; r1 = hh - yy - 2; c1 = ww - xx - 1
        default:
            last = (yy == ww - 1)
            r0 = hh - xx - 1; c0 = yy; r1 = hh - xx - 1; c1 = yy + 1
        }
        if last {
            switch pose {
            case 0: r0 = hh - 1; c0 = xx
            case 1: r0 = xx; c0 = 0
            case 2: r0 = 0; c0 = ww - xx - 1
            default: r0 = hh - xx - 1; c0 = ww - 1
            }
            r1 = 0
            c1 = 0
        }
        guard r0 >= 0 && r0 < hh && r1 >= 0 && r1 < hh && c0 >= 0 && c0 < ww && c1 >= 0 && c1 < ww else {
            throw FrontierError.invalidDimensions("descriptor lookup out of range")
        }
        guard ch == 0 || ch == 1 else {
            throw FrontierError.invalidData("channel")
        }
        let chInt = Int(ch)
        let wwInt = Int(ww)
        let lo = l.d[(Int(r0) * wwInt + Int(c0)) * 2 + chInt]
        let hi = l.d[(Int(r1) * wwInt + Int(c1)) * 2 + chInt] << 3
        return t.lut64[Int(last ? lo : (hi | lo))]
    }

    /// `verify.classify` for one position: `Some(score)` if it survives every stage and the final threshold.
    package static func classifyOne(
        t: Tables,
        levels: [Level],
        x: Int64,
        y: Int64,
        pose: Int32,
        stype: Int
    ) throws -> Int16? {
        let (nstCount, fin): (Int, Int16) = stype == 0 ? (800, -14) : (150, -0x1aa)
        var sc: Int16 = 0
        for s in 0..<nstCount {
            let sBase = s * 8
            let e0 = Int64(t.stage[sBase])
            let e1 = Int64(t.stage[sBase + 1])
            let e2 = Int64(t.stage[sBase + 2])
            let e3 = Int64(t.stage[sBase + 3])
            let e4 = Int64(t.stage[sBase + 4])
            let e5 = Int64(t.stage[sBase + 5])
            let e6 = Int64(t.stage[sBase + 6])
            let e7 = Int64(t.stage[sBase + 7])

            let idxA = Int(3 - e0)
            let idxB = Int(3 - e4)
            guard idxA >= 0 && idxA < levels.count && idxB >= 0 && idxB < levels.count else {
                throw FrontierError.invalidData("level")
            }
            let a = try look(t: t, l: levels[idxA], pose: pose, chan: e1, row: e2, col: e3, x: x, y: y, sh: idxA)
            let b = try look(t: t, l: levels[idxB], pose: pose, chan: e5, row: e6, col: e7, x: x, y: y, sh: idxB)
            let k = Int(b) | (Int(a) << 4)
            guard k < 256 else {
                throw FrontierError.invalidData("score index out of range")
            }
            sc = Int16(truncatingIfNeeded: Int32(sc) + Int32(t.score[s * 256 + k]))
            if sc < t.thr[s * 2 + stype] {
                return nil
            }
        }
        return sc >= fin ? sc : nil
    }

    /// `verify.best_score`: `(found, score)` over the `nx * ny` window positions.
    package static func bestScore(
        t: Tables,
        levels: [Level],
        pose: Int32,
        nx: Int,
        ny: Int
    ) throws -> (Int32, Int32) {
        var m: Int32 = 0
        for y in 0..<ny {
            for x in 0..<nx {
                if let s = try classifyOne(t: t, levels: levels, x: Int64(x), y: Int64(y), pose: pose, stype: 0) {
                    m = max(m, Int32(s))
                }
            }
        }
        return m > 0 ? (1, m) : (0, 0)
    }

    /// `verify.check_patch(buf, w, h, pose, kind) -> (r, score?)`
    package static func checkPatch(
        t: Tables,
        buf: [UInt8],
        w initialW: Int,
        h initialH: Int,
        pose: Int32,
        kind: Int32
    ) throws -> (Int32, Int32?) {
        guard (0..<4).contains(pose) else {
            throw FrontierError.invalidData("pose")
        }
        var src = buf
        var w = initialW
        var h = initialH
        if kind == 30 || kind == 120 || kind == 210 || kind == 300 {
            src = try rotate(buf: src, w: w, h: h, b: true)
            w = 44
            h = 44
        } else if kind == -30 || kind == 60 || kind == 150 || kind == 240 {
            src = try rotate(buf: src, w: w, h: h, b: false)
            w = 44
            h = 44
        }
        let (nx0, ny0) = (pose == 0 || pose == 2) ? (Int64(w), Int64(h)) : (Int64(h), Int64(w))
        let nx = nx0 - 0x20
        let ny = ny0 - 0x20
        if nx < 1 || ny < 1 {
            return (0, nil)
        }
        guard src.count >= w * h else {
            throw FrontierError.invalidDimensions("patch larger than the buffer")
        }
        let patch = src.count == w * h ? src : Array(src[0..<(w * h)])
        let (r1, sc1) = try bestScore(t: t, levels: descriptors(img: patch, h0: h, w0: w, levels: 3), pose: pose, nx: Int(nx), ny: Int(ny))
        if r1 == 1 {
            return (r1, sc1)
        }
        var eq = [UInt8](repeating: 0, count: patch.count)
        for i in 0..<patch.count {
            eq[i] = t.lut256[Int(patch[i])]
        }
        let (r2, sc2) = try bestScore(t: t, levels: descriptors(img: eq, h0: h, w0: w, levels: 3), pose: pose, nx: Int(nx), ny: Int(ny))
        return (r2, sc2)
    }
}
