import Foundation

package typealias FrontierPx = SIMD3<Int64>

package final class FrontierFuji: Sendable {
    package let par: [Int64]
    package let ae: [UInt8]

    package init(negaRef: [UInt8], negaAe: [UInt8]) throws {
        guard negaRef.count >= 0x4000 else {
            throw FrontierError.invalidData("nega_ref has \(negaRef.count) bytes, needs 0x4000")
        }
        var par = [Int64]()
        par.reserveCapacity(0x2000)
        for i in stride(from: 0, to: 0x4000, by: 2) {
            let u = UInt16(negaRef[i]) | (UInt16(negaRef[i + 1]) << 8)
            par.append(Int64(Int16(bitPattern: u)))
        }
        self.par = par
        self.ae = negaAe
    }

    @inline(__always)
    package func p(_ i: Int) -> Int64 {
        par[i]
    }
}

package struct FrontierStats: Equatable, Sendable {
    package var px: [FrontierPx]
    package var mask: [Int64]
    package var hiA: FrontierPx
    package var loA: FrontierPx
    package var h1: [Int64]
    package var h2: [Int64]
    package var dbl: [Double]
    package var inBox: [Bool]
    package var mean: FrontierPx
    package var sum: FrontierPx
    package var ncol: Int64

    package var n: Int64 { Int64(px.count) }
}

package struct FrontierSolve: Equatable, Sendable {
    package var b: [Double]
    package var a: [Double]
    package var idx: Int64
    package var p: Int64
    package var bb: [Double]
    package var aa: [Double]
    package var gain: FrontierPx
    package var off: FrontierPx
}

package struct FrontierFilmEnd: Equatable, Sendable {
    package var tabs: [Int64]
    package var r: FrontierSolve
    package var out: FrontierPx
    package var cnt: Int64
    package var mean: FrontierPx
}

package struct FrontierClassU: Equatable, Sendable {
    package var cls: [UInt8]
    package var clsw: [(Int64, Int64)]
    package var usecls: Bool
    package var nclsAny: Bool
    package var s73c: Int64
    package var s740: Int64
    package var s744: Int64
    package var s748: Int64

    package init(
        cls: [UInt8] = [],
        clsw: [(Int64, Int64)] = [],
        usecls: Bool = false,
        nclsAny: Bool = false,
        s73c: Int64 = 0,
        s740: Int64 = 0,
        s744: Int64 = 0,
        s748: Int64 = 0
    ) {
        self.cls = cls
        self.clsw = clsw
        self.usecls = usecls
        self.nclsAny = nclsAny
        self.s73c = s73c
        self.s740 = s740
        self.s744 = s744
        self.s748 = s748
    }

    package static func == (lhs: FrontierClassU, rhs: FrontierClassU) -> Bool {
        lhs.cls == rhs.cls
            && lhs.clsw.count == rhs.clsw.count
            && zip(lhs.clsw, rhs.clsw).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
            && lhs.usecls == rhs.usecls
            && lhs.nclsAny == rhs.nclsAny
            && lhs.s73c == rhs.s73c
            && lhs.s740 == rhs.s740
            && lhs.s744 == rhs.s744
            && lhs.s748 == rhs.s748
    }
}

package struct FrontierUpstream: Equatable, Sendable {
    package var valid: [Bool]
    package var wflag: [UInt8]
    package var zmap: [Int64]?
    package var cl: FrontierClassU
    package var b: Int64

    package init(
        valid: [Bool] = [],
        wflag: [UInt8] = [],
        zmap: [Int64]? = nil,
        cl: FrontierClassU = FrontierClassU(),
        b: Int64 = 0
    ) {
        self.valid = valid
        self.wflag = wflag
        self.zmap = zmap
        self.cl = cl
        self.b = b
    }
}

package struct FrontierFrameWord: Equatable, Sendable {
    package var d: Int64
    package var ml: Int64
    package var est: Int64
    package var densityOwn: Int64
    package var f: [Int64]
}

package struct FrontierEst: Equatable, Sendable {
    package var est: Int64
    package var f: [Int64]
    package var b: Int64
    package var density: Int64
    package var ml: Int64
    package var hbin: Int64
    package var lbin: Int64
    package var hb: Int64
    package var lb: Int64
    package var t: [Int64]
}

package struct FrontierAnalysisResult: Equatable, Sendable {
    package var tab: [[Int64]]
    package var off0: [Double]
    package var ml: [Double]
    package var g: [Double]

    package init(tab: [[Int64]], off0: [Double], ml: [Double], g: [Double]) {
        self.tab = tab
        self.off0 = off0
        self.ml = ml
        self.g = g
    }
}

package struct FrontierFrameFinal: Equatable, Sendable {
    package var tab: [Int64]
    package var off: Double
    package var coff: Double
    package var g: Double

    package init(tab: [Int64], off: Double, coff: Double, g: Double) {
        self.tab = tab
        self.off = off
        self.coff = coff
        self.g = g
    }
}

package enum FrontierAnalysis {
    // MARK: - Integer helpers

    @inline(__always)
    package static func cdiv(_ a: Int64, _ b: Int64) throws -> Int64 {
        if b == 0 {
            throw FrontierError.invalidData("integer division by zero")
        }
        return a / b
    }

    @inline(__always)
    package static func fdiv(_ a: Int64, _ b: Int64) throws -> Int64 {
        if b == 0 {
            throw FrontierError.invalidData("integer division by zero")
        }
        let q = a / b
        return ((a % b != 0) && ((a < 0) != (b < 0))) ? (q - 1) : q
    }

    @inline(__always)
    package static func s16(_ v: Int64) -> Int64 {
        ((v &+ 0x8000) & 0xFFFF) - 0x8000
    }

    @inline(__always)
    package static func ftol(_ x: Double) throws -> Int64 {
        guard x.isFinite else {
            throw FrontierError.invalidData("cannot convert float \(x) to integer")
        }
        let t = x.rounded(.towardZero)
        guard abs(t) < 9.2e18 else {
            throw FrontierError.invalidData("\(x) does not fit an i64")
        }
        return Int64(t)
    }

    @inline(__always)
    private static func truncI(_ x: Double) -> Int64 {
        let t = x.rounded(.towardZero)
        if t.isNaN { return 0 }
        if t >= 9.2e18 { return Int64.max }
        if t <= -9.2e18 { return Int64.min }
        return Int64(t)
    }

    @inline(__always)
    package static func clampi(_ v: Int64, _ lo: Int64, _ hi: Int64) -> Int64 {
        if v < lo { return lo }
        if v > hi { return hi }
        return v
    }

    package static func checkPx(_ px: [FrontierPx]) throws {
        for p in px {
            if p[0] < 0 || p[0] > 4095 { throw FrontierError.invalidData("lattice value \(p[0]) outside 0..4095") }
            if p[1] < 0 || p[1] > 4095 { throw FrontierError.invalidData("lattice value \(p[1]) outside 0..4095") }
            if p[2] < 0 || p[2] > 4095 { throw FrontierError.invalidData("lattice value \(p[2]) outside 0..4095") }
        }
    }

    // MARK: - fe_apply

    package static func feApply(v: [FrontierPx], m: [Double], g: [Double]) -> [FrontierPx] {
        if FrontierFit.allclose(m, FrontierFit.eye) && FrontierFit.allclose(g, [1.0, 1.0, 1.0]) {
            return v
        }
        var w = [Double]()
        w.reserveCapacity(v.count * 3)
        for p in v {
            w.append(Double(p[0]))
            w.append(Double(p[1]))
            w.append(Double(p[2]))
        }
        FrontierChainFloat.matmul(&w, m)
        var out = [FrontierPx]()
        out.reserveCapacity(v.count)
        w.withUnsafeBufferPointer { buf in
            for i in 0..<v.count {
                let b = i * 3
                let f0 = floor(buf[b] * g[0] + 0.5)
                let f1 = floor(buf[b + 1] * g[1] + 0.5)
                let f2 = floor(buf[b + 2] * g[2] + 0.5)
                let c0 = f0.isNaN ? 0 : Int64(min(max(f0, 0.0), 4095.0))
                let c1 = f1.isNaN ? 0 : Int64(min(max(f1, 0.0), 4095.0))
                let c2 = f2.isNaN ? 0 : Int64(min(max(f2, 0.0), 4095.0))
                out.append(FrontierPx(c0, c1, c2))
            }
        }
        return out
    }

    // MARK: - film_end / mask

    private static func chanHistSel(_ px: [FrontierPx], _ sel: (Int) -> Bool) -> [Int64] {
        var h = [Int64](repeating: 0, count: 3 * 4096)
        h.withUnsafeMutableBufferPointer { hbuf in
            for i in 0..<px.count where sel(i) {
                let p = px[i]
                hbuf[0 * 4096 + Int(p[0])] += 1
                hbuf[1 * 4096 + Int(p[1])] += 1
                hbuf[2 * 4096 + Int(p[2])] += 1
            }
        }
        return h
    }

    package static func percentilePts(h: [Int64], n: Int64, a: Int64, b: Int64) throws -> (FrontierPx, FrontierPx) {
        let thRaw = try cdiv(n * 100 - a * n, 100)
        let tlRaw = try cdiv(n * b, 100)
        let th = thRaw > 0 ? thRaw : 1
        let tl = tlRaw > 0 ? tlRaw : 1
        var hi = FrontierPx(0, 0, 0)
        var lo = FrontierPx(0, 0, 0)
        for c in 0..<3 {
            let base = c * 4096
            var cs: Int64 = 0
            var idx = 4096
            for k in 0..<4096 {
                cs += h[base + 4095 - k]
                if cs >= th {
                    idx = k
                    break
                }
            }
            if idx < 4096 {
                hi[c] = 4095 - Int64(idx)
            }
            cs = 0
            idx = 0xfff
            for k in 0..<0xfff {
                cs += h[base + k]
                if cs >= tl {
                    idx = k
                    break
                }
            }
            if idx < 0xfff {
                lo[c] = Int64(idx)
            }
        }
        for c in 0..<3 {
            if lo[c] >= hi[c] {
                if lo[c] < 0xfff {
                    hi[c] = lo[c] + 1
                } else {
                    lo[c] = 0xffe
                    hi[c] = 0xfff
                }
            }
        }
        return (hi, lo)
    }

    package static func statsPts(px: [FrontierPx], sel: (Int) -> Bool) throws -> (FrontierPx, FrontierPx)? {
        var n: Int64 = 0
        for i in 0..<px.count where sel(i) { n += 1 }
        if n == 0 { return nil }
        return try percentilePts(h: chanHistSel(px, sel), n: n, a: 99, b: 1)
    }

    @inline(__always)
    package static func norm(_ p: FrontierPx, lo: FrontierPx, rng: FrontierPx, w: Int64) -> [Int64] {
        let k = Int64(1000) &* rng[1]
        return [
            (p[0] - lo[0]) &* k / (rng[0] &* w),
            (p[1] - lo[1]) &* k / (rng[1] &* w),
            (p[2] - lo[2]) &* k / (rng[2] &* w),
        ]
    }

    private static let hueA: Double = 1.0
    private static let hueB: Double = 0.3

    private static func hueFactor(_ n0: Int64, _ n1: Int64, _ n2: Int64) throws -> Double {
        let d = n0 - n2
        let x = (887 * d) >> 10
        let y = n1 - (((n0 + n2) * 512) >> 10)
        let e1 = (591 * x) >> 10
        let e2 = (1773 * x) >> 10
        let act = (y < e1) && (x > 0)
        if !act {
            return hueA
        }
        if y <= 0 && y >= -e2 {
            return hueB
        }
        if y < -e2 {
            let ratio = try cdiv(-(x << 10), y)
            return hueB + ((hueA - hueB) * (hueA - (Double(ratio) / 591.0)))
        }
        let ratio = try cdiv(y << 10, x)
        return (((hueA - hueB) * Double(ratio)) / 591.0) + hueB
    }

    package static func passFlags(
        px: [FrontierPx],
        mask: inout [Int64],
        idx: [Int],
        lo: FrontierPx,
        rng: FrontierPx,
        w: Int64,
        thr2: [Int64],
        mode: Int32,
        a: Int64
    ) throws -> (nv: [[Int64]], seeds: [(Int64, Int64)], ncol: Int64) {
        let n = px.count
        var nv = [[Int64]]()
        nv.reserveCapacity(n)
        var seeds = [(Int64, Int64)]()
        var chroma = [Int64](repeating: 0, count: n)
        for i in 0..<n {
            let f = norm(px[i], lo: lo, rng: rng, w: w)
            let n0 = s16(f[0])
            let n1 = s16(f[1])
            let n2 = s16(f[2])
            let s = f[0] &+ f[1] &+ f[2]
            let t = n1 &* (n0 &+ n2) &+ (n0 &* n2)
            let ch = max(0, (s &* s) &- (Int64(3) &* t))
            chroma[i] = ch
            nv.append([n0, n1, n2])
            let thr = thr2[idx[i]]
            let tt = truncI(try hueFactor(n0, n1, n2) * Double(thr))
            if ch >= tt && mask[i] == 0 {
                mask[i] = 10
                if mode == 1 {
                    seeds.append((Int64(i) / a, Int64(i) % a))
                }
            }
        }
        var ncol: Int64 = 0
        for i in 0..<n where mask[i] != 0x14 && chroma[i] >= thr2[idx[i]] {
            ncol += 1
        }
        return (nv, seeds, ncol)
    }

    package static func growMask(
        mask: inout [Int64],
        nv: [[Int64]],
        idx: [Int],
        seeds: [(Int64, Int64)],
        thr2: [Int64],
        a: Int64,
        b: Int64
    ) {
        let n = Int(a * b)
        var counter = seeds.count
        for (rs, cs) in seeds {
            var q: [(Int64, Int64)] = [(rs, cs)]
            var j = 0
            while j < q.count {
                let (r0, c0) = q[j]
                j += 1
                let q0 = Int(r0 * a + c0)
                let rf = nv[q0]
                let lim = thr2[idx[q0]]
                let rLo = r0 == 0 ? 0 : r0 - 1
                let rHi = r0 == b - 1 ? b - 1 : r0 + 1
                let cLo = c0 == 0 ? 0 : c0 - 1
                let cHi = c0 == a - 1 ? a - 1 : c0 + 1
                for rr in rLo...rHi {
                    for cc in cLo...cHi {
                        let qq = Int(rr * a + cc)
                        if mask[qq] != 0 { continue }
                        let d0 = nv[qq][0] - rf[0]
                        let d1 = nv[qq][1] - rf[1]
                        let d2 = nv[qq][2] - rf[2]
                        if d0 * d0 + d1 * d1 + d2 * d2 > lim { continue }
                        mask[qq] = 0x1e
                        q.append((rr, cc))
                        counter += 1
                        if counter >= n { return }
                    }
                }
            }
        }
    }

    private struct MaskSt {
        let loD: FrontierPx
        let rngD: FrontierPx
        let ncol: Int64
    }

    private static func buildMask(_ f: FrontierFuji, _ px: [FrontierPx], _ dims: (Int64, Int64)) throws -> ([Int64], MaskSt) {
        let (a, b) = dims
        let n = px.count
        guard a > 0, b > 0, Int(a * b) == n else {
            throw FrontierError.invalidDimensions("lattice of \(n) pixels does not match dims \(a)x\(b)")
        }
        let w = f.p(0x30 / 2)
        let thr2a = (0..<300).map { i -> Int64 in let v = f.p(0x34e2 / 2 + i); return v * v }
        let thr2g = (0..<300).map { i -> Int64 in let v = f.p(0x373a / 2 + i); return v * v }
        var mask = [Int64](repeating: 0, count: n)
        guard let (hiA, loA) = try statsPts(px: px, sel: { _ in true }) else {
            throw FrontierError.invalidData("empty lattice")
        }
        let rngA = FrontierPx(hiA[0] - loA[0], hiA[1] - loA[1], hiA[2] - loA[2])
        if w == 0 { throw FrontierError.invalidData("w is 0") }
        let idx: [Int] = px.map { p in
            let fn = norm(p, lo: loA, rng: rngA, w: w)
            let mp = s16(fn[0] &+ fn[1] &+ fn[2])
            return Int(clampi(mp / 10, 0, 299))
        }
        _ = try passFlags(px: px, mask: &mask, idx: idx, lo: loA, rng: rngA, w: w, thr2: thr2a, mode: 0, a: a)
        let (hiB, loB): (FrontierPx, FrontierPx)
        do {
            let mCopy = mask
            (hiB, loB) = try statsPts(px: px, sel: { mCopy[$0] == 0 }) ?? (hiA, loA)
        }
        for i in 0..<mask.count where mask[i] == 10 {
            mask[i] = 0
        }
        let rngB = FrontierPx(hiB[0] - loB[0], hiB[1] - loB[1], hiB[2] - loB[2])
        let (nv, seeds, ncol) = try passFlags(px: px, mask: &mask, idx: idx, lo: loB, rng: rngB, w: w, thr2: thr2a, mode: 1, a: a)
        if !seeds.isEmpty && seeds.count < n {
            growMask(mask: &mask, nv: nv, idx: idx, seeds: seeds, thr2: thr2g, a: a, b: b)
        }
        let (hiD, loD): (FrontierPx, FrontierPx)
        do {
            let mCopy = mask
            (hiD, loD) = try statsPts(px: px, sel: { mCopy[$0] == 0 }) ?? (hiB, loB)
        }
        let rngD = FrontierPx(hiD[0] - loD[0], hiD[1] - loD[1], hiD[2] - loD[2])
        return (mask, MaskSt(loD: loD, rngD: rngD, ncol: ncol))
    }

    private static let c866: Double = 0.866025404
    private static let c05: Double = 0.5

    package static func weightedHists(
        px: [FrontierPx],
        mask: [Int64],
        lo: FrontierPx,
        rng: FrontierPx,
        wtab: [Int64]
    ) throws -> (h1: [Int64], h2: [Int64], dbl: [Double]) {
        var h1 = [Int64](repeating: 0, count: 3 * 4096)
        var h2f = [Double](repeating: 0.0, count: 3 * 4096)
        var dbl = [Double](repeating: 0.0, count: 3 * 4096)
        if !mask.contains(0) {
            return (h1, [Int64](repeating: 0, count: 3 * 4096), dbl)
        }
        for c in 0..<3 {
            if rng[c] == 0 {
                throw FrontierError.invalidData("zero range")
            }
        }
        for i in 0..<px.count {
            if mask[i] != 0 { continue }
            let p = px[i]
            let r = p[0], g = p[1], b = p[2]
            let n0 = ((r - lo[0]) << 10) / rng[0]
            let n1 = ((g - lo[1]) << 10) / rng[1]
            let n2 = ((b - lo[2]) << 10) / rng[2]
            let x = truncI(Double(n0 - n1) * c866 + c05)
            let yh = truncI(Double(n0 + n1) * c05 + c05)
            let yv = n2 - yh
            let z2 = truncI(((Double(yv) * c866) + (Double(x) * c05)) + c05)
            let z3 = truncI(((Double(yv) * c866) - (Double(x) * c05)) + c05)
            let entries: [(Int, Int64, Int64, Int64)] = [(0, x, r, g), (1, z2, g, b), (2, z3, b, r)]
            for (c, z, v, nxt) in entries {
                let az = Int(min(UInt64(z.magnitude), 0x3ff))
                let wv = wtab[az]
                if wv > 0 {
                    let k = c * 4096 + Int(v)
                    h1[k] += 1
                    h2f[k] += Double(wv)
                    dbl[k] += Double(wv) * Double(nxt)
                }
            }
        }
        let h2 = h2f.map { truncI($0) }
        return (h1, h2, dbl)
    }

    package static func statsPx(f: FrontierFuji, px: [FrontierPx], dims: (Int64, Int64)) throws -> FrontierStats {
        try checkPx(px)
        let n = Int64(px.count)
        let (mask, st) = try buildMask(f, px, dims)
        guard let (hiA, loA) = try statsPts(px: px, sel: { _ in true }) else {
            throw FrontierError.invalidData("empty lattice")
        }
        let wtab = Array(f.par[(0x2a8a / 2)..<(0x2a8a / 2 + 1024)])
        let (h1, h2, dbl) = try weightedHists(px: px, mask: mask, lo: st.loD, rng: st.rngD, wtab: wtab)
        var inBox = [Bool]()
        inBox.reserveCapacity(px.count)
        var sum = FrontierPx(0, 0, 0)
        for i in 0..<px.count {
            let p = px[i]
            inBox.append(
                mask[i] == 0
                    && p[0] >= loA[0] && p[0] <= hiA[0]
                    && p[1] >= loA[1] && p[1] <= hiA[1]
                    && p[2] >= loA[2] && p[2] <= hiA[2]
            )
            sum[0] += p[0]
            sum[1] += p[1]
            sum[2] += p[2]
        }
        let mean = FrontierPx(try fdiv(sum[0], n), try fdiv(sum[1], n), try fdiv(sum[2], n))
        return FrontierStats(
            px: px,
            mask: mask,
            hiA: hiA,
            loA: loA,
            h1: h1,
            h2: h2,
            dbl: dbl,
            inBox: inBox,
            mean: mean,
            sum: sum,
            ncol: st.ncol
        )
    }

    // MARK: - roll FILM_END

    private static func flatFlag(_ f: FrontierFuji, _ s: FrontierStats) throws -> Bool {
        let d = (s.hiA[0] - s.loA[0]) + (s.hiA[1] - s.loA[1]) + (s.hiA[2] - s.loA[2])
        return try fdiv(d, 3) <= fdiv(2 * f.p(1), 10)
    }

    private static func similar(_ si: FrontierStats, _ st: FrontierStats) -> Bool {
        let a = si.hiA
        let b = st.hiA
        return abs((a[1] - a[0]) - (b[1] - b[0])) <= 250 && abs((a[2] - a[1]) - (b[2] - b[1])) <= 180
    }

    package static func balanceSolve(
        f: FrontierFuji,
        h1: [Int64],
        h2: [Int64],
        dbl: [Double],
        hi: FrontierPx,
        lo: FrontierPx,
        tot: Int64,
        out: FrontierPx
    ) throws -> FrontierSolve {
        let curveBase = 0x3992 / 2
        var s0 = [0.0, 0.0, 0.0]
        var sxx = [0.0, 0.0, 0.0]
        var sx = [0.0, 0.0, 0.0]
        var sxy = [0.0, 0.0, 0.0]
        var sy = [0.0, 0.0, 0.0]
        for c in 0..<3 {
            var bi = lo[c]
            while bi <= hi[c] {
                let k = c * 4096 + Int(bi)
                if h2[k] != 0 {
                    let q = min(try fdiv(h1[k] * 10000, tot), 255)
                    if q < 0 {
                        throw FrontierError.invalidData("negative curve index \(q)")
                    }
                    let w = Double(f.par[curveBase + Int(q)])
                    let x = Double(bi)
                    let y = dbl[k] / Double(h2[k])
                    s0[c] += w
                    sxx[c] += w * x * x
                    sx[c] += w * x
                    sxy[c] += (w * x) * y
                    sy[c] += w * y
                }
                bi += 1
            }
        }
        var b = [0.0, 0.0, 0.0]
        var a = [0.0, 0.0, 0.0]
        for c in 0..<3 {
            let den = (sx[c] * sx[c]) - (s0[c] * sxx[c])
            if den == 0.0 {
                b[c] = .nan
                a[c] = .nan
                continue
            }
            b[c] = ((sx[c] * sy[c]) - (s0[c] * sxy[c])) / den
            a[c] = ((sx[c] * sxy[c]) - (sy[c] * sxx[c])) / den
        }
        let npix = f.p(0x1c / 2) * f.p(0x1e / 2)
        if !(s0[0] > Double(npix) && s0[1] > Double(npix) && s0[2] > Double(npix)) {
            b = [1.0, 1.0, 1.0]
            for c in 0..<3 {
                a[c] = Double(out[(c + 1) % 3] - out[c])
            }
        }
        let tsum = try ftol(s0[2] + (s0[1] + s0[0]))
        var idx = try cdiv(tsum, 3) - npix
        if idx >= 300 { idx = 299 }
        if idx <= 0 { idx = 0 }
        let p = f.p(0x328a / 2 + Int(idx))
        var bb = [0.0, 0.0, 0.0]
        var aa = [0.0, 0.0, 0.0]
        for c in 0..<3 {
            bb[c] = ((b[c] * Double(p)) + Double(100 - p)) / 100.0
            aa[c] = ((a[c] * Double(p)) + (Double(100 - p) * Double(out[(c + 1) % 3] - out[c]))) / 100.0
        }
        let pp = (bb[0] * bb[1]) * bb[2]
        var gain = FrontierPx(0, 1024, 0)
        var off = FrontierPx(0, 0, 0)
        gain[0] = try ftol(((bb[0] * 3.0) * 1024.0) / (pp + 2.0))
        gain[2] = try ftol((((3.0 * bb[0]) * bb[2]) * 1024.0) / ((bb[2] * ((bb[0] * 2.0) * bb[1])) + 1.0))
        off[0] = -(try ftol((((-2.0 * aa[0]) + ((bb[0] * bb[2]) * aa[1])) + (aa[2] * bb[0])) / (pp + 2.0)))
        off[2] = try ftol(((aa[0] - (aa[1] * ((2.0 * bb[0]) * bb[2]))) + (bb[0] * aa[2])) / (1.0 + (((2.0 * bb[0]) * bb[1]) * bb[2])))
        return FrontierSolve(b: b, a: a, idx: idx, p: p, bb: bb, aa: aa, gain: gain, off: off)
    }

    private static func raTables(_ f: FrontierFuji, _ r: FrontierSolve, _ mean: FrontierPx, _ n: Int64) throws -> [Int64] {
        let k = f.p(0x4a / 2 + Int(clampi(n, 0, 31)))
        let pairs: [(Int, Int)] = [(0x26, 0x20), (0x28, 0x22), (0x2a, 0x24)]
        let bnd = try pairs.map { lo, hi -> (Int64, Int64) in
            (
                try fdiv(102400 + k * (f.p(lo / 2) - 1024), 100),
                try fdiv(102400 + k * (f.p(hi / 2) - 1024), 100)
            )
        }
        var out = [Int64](repeating: 0, count: 3 * 4096)
        for c in 0..<3 {
            let gu = r.gain[c]
            let gc = min(max(gu, bnd[c].0), bnd[c].1)
            let m = mean[c]
            let t = clampi((try cdiv(m &* gu, 1024)) + r.off[c], 0, 4095) + 512
            let off = t - (try cdiv(m &* gc, 1024))
            let base = c * 4096
            out.withUnsafeMutableBufferPointer { buf in
                for x in 0..<4096 {
                    buf[base + x] = clampi((Int64(x) * gc) / 1024 + off, 0, 4095)
                }
            }
        }
        return out
    }

    package static func rollFilmEnd(f: FrontierFuji, stats: [FrontierStats], t: Int) throws -> FrontierFilmEnd {
        try rollFilmEndWords(f: f, stats: stats, t: t, words: nil)
    }

    package static func rollFilmEndWords(
        f: FrontierFuji,
        stats: [FrontierStats],
        t: Int,
        words: FrontierPx?
    ) throws -> FrontierFilmEnd {
        guard t >= 0 && t < stats.count else {
            throw FrontierError.invalidDimensions("target out of range")
        }
        let st = stats[t]
        let (hi, lo) = (st.hiA, st.loA)
        let nt = st.px.count
        var cnt: Int64 = 0
        var sums = FrontierPx(0, 0, 0)
        for si in stats {
            let l = min(si.mask.count, nt)
            if try flatFlag(f, si) {
                let lim = min(l, st.px.count)
                for i in 0..<lim where si.mask[i] == 0 {
                    cnt += 1
                    sums[0] = sums[0] &+ st.px[i][0]
                    sums[1] = sums[1] &+ st.px[i][1]
                    sums[2] = sums[2] &+ st.px[i][2]
                }
                continue
            }
            let lim = min(l, si.px.count)
            for i in 0..<lim {
                let q = si.px[i]
                if si.mask[i] == 0
                    && q[0] >= lo[0] && q[0] <= hi[0]
                    && q[1] >= lo[1] && q[1] <= hi[1]
                    && q[2] >= lo[2] && q[2] <= hi[2] {
                    cnt += 1
                    sums[0] = sums[0] &+ q[0]
                    sums[1] = sums[1] &+ q[1]
                    sums[2] = sums[2] &+ q[2]
                }
            }
        }
        let out: FrontierPx
        if let wd = words {
            var v = FrontierPx(0, 0, 0)
            for c in 0..<3 {
                v[c] = try ftol(Double(wd[c]) * 0.3 + Double(st.mean[c]) * 0.7)
            }
            let t10 = try cdiv(Int64(nt), 10)
            if cnt <= 0 {
                out = v
            } else {
                var o = FrontierPx(try fdiv(sums[0], cnt), try fdiv(sums[1], cnt), try fdiv(sums[2], cnt))
                if cnt < t10 {
                    let r = Double(cnt) / Double(t10)
                    for c in 0..<3 {
                        o[c] = try ftol(Double(o[c]) * r + Double(v[c]) * (1.0 - r))
                    }
                }
                out = o
            }
        } else {
            if cnt != 0 {
                out = FrontierPx(try fdiv(sums[0], cnt), try fdiv(sums[1], cnt), try fdiv(sums[2], cnt))
            } else {
                out = st.mean
            }
        }

        var h1 = [Int64](repeating: 0, count: 3 * 4096)
        var h2 = [Int64](repeating: 0, count: 3 * 4096)
        var dbl = [Double](repeating: 0.0, count: 3 * 4096)
        for si in stats {
            if try flatFlag(f, si) { continue }
            if similar(si, st) {
                for k in 0..<(3 * 4096) {
                    h1[k] = h1[k] &+ si.h1[k]
                    h2[k] = h2[k] &+ si.h2[k]
                    dbl[k] += si.dbl[k]
                }
            }
        }
        let r = try balanceSolve(f: f, h1: h1, h2: h2, dbl: dbl, hi: hi, lo: lo, tot: st.n, out: out)
        let tabs = try raTables(f, r, st.mean, Int64(stats.count))
        return FrontierFilmEnd(tabs: tabs, r: r, out: out, cnt: cnt, mean: st.mean)
    }

    // MARK: - CONTRAST

    private static func mapShift(tabs: [Int64], px: [FrontierPx]) throws -> [FrontierPx] {
        guard tabs.count == 3 * 4096 else {
            throw FrontierError.invalidDimensions("tables must be 3x4096")
        }
        try checkPx(px)
        var out = [FrontierPx]()
        out.reserveCapacity(px.count)
        tabs.withUnsafeBufferPointer { tb in
            for p in px {
                out.append(FrontierPx(
                    clampi(tb[0 * 4096 + Int(p[0])] - 512, 0, 4095),
                    clampi(tb[1 * 4096 + Int(p[1])] - 512, 0, 4095),
                    clampi(tb[2 * 4096 + Int(p[2])] - 512, 0, 4095)
                ))
            }
        }
        return out
    }

    private static func topMean(_ h: ArraySlice<Int64>, _ t: Int64) throws -> Int64 {
        let th = t > 0 ? t : 1
        var cum: Int64 = 0
        var s: Int64 = 0
        let base = h.startIndex
        for k in stride(from: 4095, through: 0, by: -1) {
            let c = h[base + k]
            cum += c
            s += c * Int64(k)
            if cum > th {
                return try cdiv(s - (cum - th) * Int64(k), th)
            }
        }
        return 0
    }

    private static func botMean(_ h: ArraySlice<Int64>, _ t: Int64) throws -> Int64 {
        let th = t > 0 ? t : 1
        var cum: Int64 = 0
        var s: Int64 = 0
        let base = h.startIndex
        for k in 0..<4096 {
            let c = h[base + k]
            cum += c
            s += c * Int64(k)
            if cum > th {
                return try cdiv(s - (cum - th) * Int64(k), th)
            }
        }
        return 0
    }

    private static func topBin(_ h: ArraySlice<Int64>, _ t: Int64) -> Int64 {
        let th = t > 0 ? t : 1
        var cum: Int64 = 0
        let base = h.startIndex
        for k in stride(from: 4095, through: 0, by: -1) {
            cum += h[base + k]
            if cum > th { return Int64(k) }
        }
        return 0
    }

    private static func botBin(_ h: ArraySlice<Int64>, _ t: Int64) -> Int64 {
        let th = t > 0 ? t : 1
        var cum: Int64 = 0
        let base = h.startIndex
        for k in 0..<4096 {
            cum += h[base + k]
            if cum > th { return Int64(k) }
        }
        return 0
    }

    package static func lumPoints(px: [FrontierPx], w: [Int64]) throws -> (Int64, Int64, Int64, Int64) {
        let n = Int64(px.count)
        var h = [Int64](repeating: 0, count: 4096)
        for p in px {
            let l = (clampi(p[0], 0, 4095) + clampi(p[1], 0, 4095) + clampi(p[2], 0, 4095)) / 3
            h[Int(l)] += 1
        }
        let thrTop3 = try cdiv(n * 100 - w[3] * n, 100)
        let thrBot3 = try cdiv(w[1] * n, 100)
        let thrTop1 = try cdiv(n * 100 - w[2] * n, 100)
        let thrBot1 = try cdiv(w[0] * n, 100)
        let slice = h[...]
        var hh = topBin(slice, thrTop3)
        var ll = botBin(slice, thrBot3)
        var hb = try topMean(slice, thrTop1)
        var lb = try botMean(slice, thrBot1)
        if hh <= ll {
            if ll <= 0xffe { hh = ll + 1 } else { ll = hh - 1 }
        }
        if hb <= lb {
            if lb <= 0xffe { hb = lb + 1 } else { lb = hb - 1 }
        }
        return (hh, ll, hb, lb)
    }

    package static func parW(_ f: FrontierFuji) -> [Int64] {
        [f.p(2), f.p(3), f.p(4), f.p(5)]
    }

    package static func contrastC(f: FrontierFuji, pxS: [FrontierPx], ncol: Int64, dims: (Int64, Int64)) throws -> Int64 {
        let (hh, ll, _, _) = try lumPoints(px: pxS, w: parW(f))
        let d = clampi(try cdiv(hh - ll, 2), 0, 255)
        let tv = f.p(0x208a / 2 + Int(d))
        let q = try cdiv(ncol * 100, dims.0 * dims.1)
        let r = clampi(133 - (try cdiv(q * 100, 15)), 0, 100)
        return try cdiv((tv - 1000) * r, 100) + 1000
    }

    private static func spreadCenter(_ f: FrontierFuji, _ px: [FrontierPx]) throws -> (FrontierPx, FrontierPx, [Int64]) {
        let n = Int64(px.count)
        let w = parW(f)
        let h = chanHistSel(px, { _ in true })
        var sp = FrontierPx(0, 0, 0)
        var ce = FrontierPx(0, 0, 0)
        for c in 0..<3 {
            let hc = h[(c * 4096)..<((c + 1) * 4096)]
            var hb = try topMean(hc, try cdiv(n * 100 - w[2] * n, 100))
            var lb = try botMean(hc, try cdiv(w[0] * n, 100))
            if hb <= lb {
                if lb <= 0xffe { hb = lb + 1 } else { lb = hb - 1 }
            }
            let d = hb - lb
            sp[c] = d
            ce[c] = lb + (try cdiv(d, 2))
        }
        return (sp, ce, h)
    }

    private static func weight(_ hj: [Int64], _ ht: [Int64], _ sp: FrontierPx, _ ce: FrontierPx, _ half: Int64) throws -> Int64 {
        if sp[0] == 0 || sp[1] == 0 || sp[2] == 0 { return 0 }
        var sad: Int64 = 0
        for c in 0..<3 {
            var a1 = [Int64](repeating: 0, count: 128)
            var a2 = [Int64](repeating: 0, count: 128)
            let base = c * 4096
            for s in 0..<4096 {
                let x0 = (Int64(s) - ce[c]) << 9
                let x1 = (x0 >= 0 ? (x0 / sp[c]) : -((-x0) / sp[c])) + 512
                let b = Int(clampi(x1 >= 0 ? (x1 / 8) : -((-x1) / 8), 0, 127))
                a1[b] += ht[base + s]
                a2[b] += hj[base + s]
            }
            for k in 0..<128 {
                sad += abs(a2[k] - a1[k])
            }
        }
        if half == 0 { return 0 }
        return min(max(try cdiv(-100 * sad + 100 * half, half), 0), 100)
    }

    package static func blendWeights(f: FrontierFuji, stats: [FrontierStats], win: Int) throws -> [[(Int, Int64)]] {
        let n = stats.count
        let sc = try stats.map { try spreadCenter(f, $0.px) }
        var out = [[(Int, Int64)]]()
        out.reserveCapacity(n)
        for t in 0..<n {
            let (sp, ce, ht) = sc[t]
            let half = try fdiv(3 * stats[t].n, 2)
            var v = [(Int, Int64)]()
            let lo = max(0, t - win)
            let hi = min(n - 1, t + win)
            if lo <= hi {
                for j in lo...hi where j != t {
                    v.append((j, try weight(sc[j].2, ht, sp, ce, half)))
                }
            }
            out.append(v)
        }
        return out
    }

    package static func blend(_ words: [Int64], _ w: [[(Int, Int64)]]) throws -> [Int64] {
        var out = [Int64]()
        out.reserveCapacity(words.count)
        for t in 0..<words.count {
            var num = 100 * words[t]
            var den: Int64 = 100
            for (j, wv) in w[t] {
                num += wv * words[j]
                den += wv
            }
            out.append(try cdiv(num, den))
        }
        return out
    }

    package static func rollContrast(
        f: FrontierFuji,
        stats: [FrontierStats],
        tabs: [[Int64]],
        dims: [(Int64, Int64)]
    ) throws -> [(Int64, Double, Double)] {
        let n = stats.count
        guard tabs.count == n && dims.count == n else {
            throw FrontierError.invalidDimensions("stats, tabs and dims differ in length")
        }
        var c = [Int64]()
        c.reserveCapacity(n)
        for j in 0..<n {
            let shifted = try mapShift(tabs: tabs[j], px: stats[j].px)
            c.append(try contrastC(f: f, pxS: shifted, ncol: stats[j].ncol, dims: dims[j]))
        }
        let w = try blendWeights(f: f, stats: stats, win: 3)
        let cc = try blend(c, w)
        return cc.map { v in (v, Double(v) / 1000.0, Double(1000 - v) * 512.0 / 1000.0) }
    }

    // MARK: - DENSITY: dmask

    private static let dm: [Int64] = [
        512, 512, 1, 3, 99, 97, 80, 97, 100, 50, 80, 40, 200, 100, 10, 50,
        1126, 1024, 1178, 870, 1024, 922, 512, 512, 512, 128, 5, 5, 130, 350, 423, 161,
    ]

    @inline(__always)
    private static func tdivF(_ a: Int64, _ b: Int64) -> Int64 {
        truncI(Double(a) / Double(b))
    }

    package static func dmask(
        pix: [FrontierPx],
        w: Int64,
        h: Int64,
        cls: [UInt8]? = nil
    ) throws -> (mask: [Bool], dcls: [UInt8], ninv: Int64) {
        if w <= 0 || h <= 0 {
            throw FrontierError.invalidDimensions("bad lattice dims \(w)x\(h)")
        }
        let n = Int(w * h)
        guard pix.count == n else {
            throw FrontierError.invalidDimensions("lattice does not match dims")
        }
        if let cls, cls.count != n {
            throw FrontierError.invalidDimensions("class map has \(cls.count) values, lattice \(n)")
        }
        let (_, _, hb, lb) = try lumPoints(px: pix, w: [dm[2], dm[3], dm[4], dm[5]])
        let rng = hb - lb
        if rng == 0 {
            throw FrontierError.invalidData("flat luminance (0xb1)")
        }
        var pos = [Int64]()
        pos.reserveCapacity(n)
        var q = [[Int64]]()
        q.reserveCapacity(n)
        var chroma = [Int64]()
        chroma.reserveCapacity(n)
        for qp in pix {
            pos.append(clampi(tdivF(3000 * ((qp[0] + qp[1] + qp[2]) / 3) - 3000 * lb, rng), 0, 2999))
            let q0 = tdivF(1000 * qp[0] - 1000 * lb, 512)
            let q1 = tdivF(1000 * qp[1] - 1000 * lb, 512)
            let q2 = tdivF(1000 * qp[2] - 1000 * lb, 512)
            q.append([q0, q1, q2])
            let s = q0 + q1 + q2
            let pp = q1 * (q0 + q2) + q0 * q2
            chroma.append(max(0, s * s - 3 * pp))
        }
        let pe = dm[7], p10 = dm[8], p12 = dm[9], p18 = dm[12], p1a = dm[13]
        let limit = tdivF(Int64(n) * pe, 100)
        var valid = [Int8](repeating: -1, count: n)
        var flag = [UInt8](repeating: 0, count: n)
        var seeds = [Int]()
        for i in 0..<n {
            if Int64(seeds.count) >= max(limit, 0) { break }
            let c20 = chroma[i] < p12 * p12 && pos[i] < p1a
            let c10 = !c20 && chroma[i] < p10 * p10 && pos[i] > 3000 - p18
            if c20 || c10 {
                valid[i] = c20 ? 20 : 10
                flag[i] = c20 ? 2 : 1
                seeds.append(i)
            }
        }
        @inline(__always) func thr(_ sb: Int8) -> Int64 {
            switch sb {
            case 10: return dm[10] * dm[10]
            case 20: return dm[11] * dm[11]
            default: return 0
            }
        }
        var count = Int64(seeds.count)
        var done = false
        outer: for s in seeds {
            let sb = valid[s]
            let th = thr(sb)
            let sflag = flag[s]
            var qq = [s]
            var qi = 0
            while qi < qq.count {
                let cur = qq[qi]
                qi += 1
                let r = Int64(cur) / w
                let c = Int64(cur) % w
                let rf = q[cur]
                for dr in -1...1 as ClosedRange<Int64> {
                    let nr = r + dr
                    if nr < 0 || nr >= h { continue }
                    for dc in -1...1 as ClosedRange<Int64> {
                        let nc = c + dc
                        if nc < 0 || nc >= w { continue }
                        let nb = Int(nr * w + nc)
                        if valid[nb] != -1 { continue }
                        let v = q[nb]
                        let d0 = v[0] - rf[0]
                        let d1 = v[1] - rf[1]
                        let d2 = v[2] - rf[2]
                        let dist2 = d0 * d0 + d1 * d1 + d2 * d2
                        let ok = sb == 10 ? (pos[nb] > 1500) : (sb == 20 ? (pos[nb] < 1500) : false)
                        if !ok || dist2 > th { continue }
                        valid[nb] = sb
                        flag[nb] = sflag &+ 4
                        qq.append(nb)
                        count += 1
                        if limit <= count {
                            done = true
                            break outer
                        }
                    }
                }
            }
        }
        if done {
            valid = [Int8](repeating: -1, count: n)
            flag = [UInt8](repeating: 0, count: n)
        }
        if let cls {
            for i in 0..<n where cls[i] != 0 && valid[i] != -1 {
                valid[i] = -1
                flag[i] = flag[i] &+ 8
            }
        }
        var ninv: Int64 = 0
        for v in valid where v != -1 { ninv += 1 }

        var outFlag = [UInt8](repeating: 0, count: n)
        for i in 0..<n {
            let d1 = s16(q[i][0] - q[i][1])
            let d2 = s16(q[i][1] - q[i][2])
            let skin = (0x32...0xfa).contains(d1) && (-100...100).contains(d2)
            var fl = Int64(flag[i])
            if (fl & 1) != 0 && skin { fl += 0x10 }
            let flU8 = UInt8(fl & 255)
            if valid[i] == 10 && skin { valid[i] = -1 }
            switch flU8 {
            case 1, 2, 5, 6:
                outFlag[i] = flU8 | 0x60
            case 9, 10, 13, 14:
                outFlag[i] = flU8 | 0x20
            default:
                outFlag[i] = flU8
            }
        }
        return (valid.map { $0 == -1 }, outFlag, ninv)
    }

    // MARK: - DENSITY: features & model

    private static func lumFeatures(
        _ lum: [Int64],
        _ w: Int64,
        _ h: Int64,
        _ hb: Int64,
        _ lb: Int64
    ) throws -> (f: [Int64], ml: Int64, t: [Int64], mc: Int64, mo: Int64) {
        let n = w * h
        let ml = try cdiv(lum.reduce(0, +), n)
        let diff = hb - lb
        func th(_ c: Double) throws -> Int64 { try ftol(c * Double(diff) + Double(lb)) }
        let t90 = try th(0.9)
        let t70 = try th(0.7)
        let t30 = try th(0.3)
        let t10 = try th(0.1)

        var c44: Int64 = 0, c3c: Int64 = 0, c48: Int64 = 0, c40: Int64 = 0
        for a in lum {
            if a >= t70 {
                c3c += 1
                if a > t90 { c44 += 1 }
            } else if a <= t30 {
                c48 += 1
                if a < t10 { c40 += 1 }
            }
        }

        var f = [Int64](repeating: 0, count: 52)
        f[2] = try cdiv(hb + lb, 2) - ml
        f[3] = diff
        f[4] = hb - ml
        f[5] = diff <= 0x32 ? 0x32 : clampi(try cdiv(100 * (ml - lb), diff), 0, 100)
        f[6] = try cdiv(100 * c44, n)
        f[7] = try cdiv(100 * c3c, n)
        f[8] = try cdiv(100 * c48, n)
        f[9] = try cdiv(100 * c40, n)

        let wu = Int(w), hu = Int(h)
        var s0: Int64 = 0, s1: Int64 = 0, s2: Int64 = 0, cc: Int64 = 0
        for (alen, off) in [(wu * (hu - 1), wu), ((wu - 1) * hu, 1)] {
            for k in 0..<alen {
                let a = lum[k]
                let b = lum[k + off]
                let d = abs(a - b)
                s0 += d
                if d >= 20 {
                    s1 += 1
                    s2 += a + b
                }
            }
            cc += Int64(alen)
        }
        f[12] = try cdiv(10 * s0, cc)
        f[13] = s1 != 0 ? (try fdiv(try cdiv(s2, s1), 2) - ml) : 0

        let a_ = h / 5, b_ = (4 * h) / 5, c_ = w / 5, d_ = (4 * w) / 5
        var nc: Int64 = 0, sc: Int64 = 0, h70c: Int64 = 0, h90c: Int64 = 0, l30c: Int64 = 0, l10c: Int64 = 0
        var no: Int64 = 0, so: Int64 = 0, h70o: Int64 = 0, h90o: Int64 = 0, l30o: Int64 = 0, l10o: Int64 = 0
        for k in 0..<Int(n) {
            let i = Int64(k) / w
            let j = Int64(k) % w
            let val = lum[k]
            if i > a_ && i < b_ && j > c_ && j < d_ {
                nc += 1
                sc += val
                if val >= t70 {
                    h70c += 1
                    if val > t90 { h90c += 1 }
                } else if val <= t30 {
                    l30c += 1
                    if val < t10 { l10c += 1 }
                }
            } else {
                no += 1
                so += val
                if val >= t70 {
                    h70o += 1
                    if val > t90 { h90o += 1 }
                } else if val <= t30 {
                    l30o += 1
                    if val < t10 { l10o += 1 }
                }
            }
        }
        let mc = try cdiv(sc, nc)
        let mo = try cdiv(so, no)
        f[14] = try cdiv(100 * h90c, nc)
        f[15] = try cdiv(100 * h70c, nc)
        f[16] = try cdiv(100 * l30c, nc)
        f[17] = try cdiv(100 * l10c, nc)
        f[18] = try cdiv(100 * h90o, no)
        f[19] = try cdiv(100 * h70o, no)
        f[20] = try cdiv(100 * l30o, no)
        f[21] = try cdiv(100 * l10o, no)
        f[22] = mc - ml
        f[23] = mc - mo

        let tw = w / 5
        let tth = h / 4
        let mx = try cdiv(w - 5 * tw, 2)
        let my = try cdiv(h - 4 * tth, 2)
        var means = [Int64]()
        means.reserveCapacity(20)
        for r in 0..<4 as Range<Int64> {
            for c in 0..<5 as Range<Int64> {
                let y0 = my + r * tth
                let x0 = mx + c * tw
                var s: Int64 = 0
                let y1 = min(y0 + tth, h)
                let x1 = min(x0 + tw, w)
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        s += lum[Int(y * w + x)]
                    }
                }
                means.append(try cdiv(s, tw * tth))
            }
        }
        f[39] = means.max()! - means.min()!
        return (f, ml, [t90, t70, t30, t10], mc, mo)
    }

    private static func chanPoints(_ f: FrontierFuji, _ px: [FrontierPx], _ sel: [Bool]) throws -> (FrontierPx, FrontierPx) {
        var n: Int64 = 0
        for s in sel where s { n += 1 }
        let w = parW(f)
        let thrTop3 = try cdiv(n * 100 - w[3] * n, 100)
        let thrBot3 = try cdiv(w[1] * n, 100)
        let h = chanHistSel(px, { sel[$0] })
        var hh = FrontierPx(0, 0, 0)
        var ll = FrontierPx(0, 0, 0)
        for c in 0..<3 {
            let hc = h[(c * 4096)..<((c + 1) * 4096)]
            var a = topBin(hc, thrTop3)
            var b = botBin(hc, thrBot3)
            if a <= b {
                if b <= 0xffe { a = b + 1 } else { b = a - 1 }
            }
            hh[c] = a
            ll[c] = b
        }
        return (hh, ll)
    }

    private static func maskFeatures(
        _ f: FrontierFuji,
        _ pxS: [FrontierPx],
        _ pxU: [FrontierPx],
        _ v: [Int64],
        _ w: Int64,
        _ h: Int64,
        _ valid: [Bool],
        _ wflag: [UInt8],
        _ zmap: [Int64],
        _ cu: FrontierClassU,
        _ baseWords: [Int64]?,
        _ ml: Int64,
        _ hb: Int64,
        _ lb: Int64,
        _ t: [Int64],
        _ mo: Int64,
        _ hbin: Int64,
        _ lbin: Int64,
        _ fo: inout [Int64]
    ) throws {
        let n = w * h
        let nu = Int(n)
        guard valid.count == nu && wflag.count == nu && zmap.count == nu else {
            throw FrontierError.invalidDimensions("upstream maps do not match the lattice")
        }
        let t90 = t[0], t70 = t[1], t30 = t[2], t10 = t[3]
        let all = [Bool](repeating: true, count: nu)
        let (hiA, loA) = try chanPoints(f, pxS, all)
        let (hiM, loM) = try chanPoints(f, pxS, valid)
        let a = try cdiv(hiM[0] + hiM[1] + hiM[2], 3)
        let b = try cdiv(loM[0] + loM[1] + loM[2], 3)
        fo[10] = a - b
        fo[11] = a - ml

        let rngA = [hiA[0] - loA[0], hiA[1] - loA[1], hiA[2] - loA[2]]
        let ktabBase = 0x228a / 2
        let ttabBase = 0x3b92 / 2
        var wpos = [Int64](repeating: 0, count: nu)
        var key = [Int](repeating: 0, count: nu)
        for k in 0..<nu {
            let i = Int64(k) / w
            let j = Int64(k) % w
            let rowp = Int(min((100 * i) / h, 99))
            let colp = Int(min((100 * j) / w, 99))
            let wp = f.par[ttabBase + rowp] + f.par[ttabBase + colp]
            wpos[k] = wp >= 0 ? (wp / 2) : -((-wp) / 2)
            var kk = 0
            for c in 0..<3 {
                let num = (pxS[k][c] - loA[c]) * 8
                let q = num >= 0 ? (num / rngA[c]) : -((-num) / rngA[c])
                kk = kk * 8 + Int(clampi(q, 0, 7))
            }
            key[k] = kk
        }

        func wmeans(_ sel: (Int) -> Bool, _ wp: [Int64], _ vals: [[Int64]]) throws -> [Int64?] {
            var cnt = [Int64](repeating: 0, count: 512)
            var sums = [[Int64]](repeating: [Int64](repeating: 0, count: 512), count: vals.count)
            var wsum = [Int64](repeating: 0, count: 512)
            for k in 0..<nu where sel(k) {
                let bk = key[k]
                cnt[bk] += 1
                for q in 0..<vals.count {
                    sums[q][bk] += vals[q][k]
                }
                wsum[bk] += wp[k]
            }
            var acc = [Int64](repeating: 0, count: vals.count)
            var wtot: Int64 = 0
            for bb in 0..<512 {
                let cb = cnt[bb]
                if cb == 0 { continue }
                let share = min(try cdiv(cb * 10000, n), 1023)
                if share <= 0 { continue }
                let g = try cdiv((try cdiv(wsum[bb], cb)) * f.par[ktabBase + Int(share)], 10)
                for q in 0..<vals.count {
                    acc[q] += (try cdiv(sums[q][bb], cb)) * g
                }
                wtot += g
            }
            return try acc.map { x in
                if wtot != 0 { return try cdiv(x, wtot) }
                return nil
            }
        }

        let wp1: [Int64]
        if cu.usecls {
            guard cu.cls.count == nu else {
                throw FrontierError.invalidDimensions("class map has \(cu.cls.count) values, lattice \(nu)")
            }
            var cw = [Int64](repeating: 0, count: 256)
            for (c, wv) in cu.clsw where c >= 0 && c < 256 {
                cw[Int(c)] = wv
            }
            wp1 = (0..<nu).map { k in
                let c = cu.cls[k]
                let x = c != 0 ? cw[Int(c)] : 0
                return x != 0 ? (wpos[k] &* x) : wpos[k]
            }
        } else {
            wp1 = wpos
        }

        let wm = try wmeans({ valid[$0] }, wp1, [v])[0]
        let wmean = wm ?? ml
        fo[1] = wmean - ml

        let bsel = wflag.map { (Int64($0) & 0x20) == 0 }
        func cnts(_ sel: [Bool]) -> (Int64, Int64, Int64, Int64, Int64, Int64) {
            var nn: Int64 = 0, s: Int64 = 0, h70: Int64 = 0, h90: Int64 = 0, l30: Int64 = 0, l10: Int64 = 0
            for k in 0..<nu where sel[k] {
                let x = v[k]
                nn += 1
                s += x
                if x >= t70 {
                    h70 += 1
                    if x > t90 { h90 += 1 }
                } else if x <= t30 {
                    l30 += 1
                    if x < t10 { l10 += 1 }
                }
            }
            return (nn, s, h70, h90, l30, l10)
        }
        let (na, sa, h70a, h90a, l30a, l10a) = cnts(valid)
        let (nb, _, h70b, h90b, l30b, l10b) = cnts(bsel)

        let ma: Int64
        if na != 0 {
            fo[24] = try cdiv(100 * h90a, na)
            fo[25] = try cdiv(100 * h70a, na)
            fo[26] = try cdiv(100 * l30a, na)
            fo[27] = try cdiv(100 * l10a, na)
            ma = try cdiv(sa, na)
        } else {
            fo[24] = 0; fo[25] = 0; fo[26] = 0; fo[27] = 0
            ma = 0
        }

        let mb: Int64
        if nb != 0 {
            fo[28] = try cdiv(100 * h90b, nb)
            fo[29] = try cdiv(100 * h70b, nb)
            fo[30] = try cdiv(100 * l30b, nb)
            fo[31] = try cdiv(100 * l10b, nb)
            mb = try cdiv(sa, nb) // Upstream intentionally uses `sa` here.
        } else {
            fo[28] = 0; fo[29] = 0; fo[30] = 0; fo[31] = 0
            mb = 0
        }
        fo[32] = ma - ml
        fo[33] = mb - ml
        fo[34] = ma - mo
        fo[35] = mb - mo

        let r2 = try wmeans({ bsel[$0] }, wpos, [v, zmap])
        fo[36] = (r2[0] ?? ml) - ml
        fo[37] = (r2[1] ?? ml) - ml

        let mid = try cdiv(hb + lb, 2)
        var nlo: Int64 = 0, slo: Int64 = 0, nhi: Int64 = 0, shi: Int64 = 0
        for x in v {
            if x < mid {
                nlo += 1; slo += x
            } else {
                nhi += 1; shi += x
            }
        }
        let s758 = nlo != 0 ? try cdiv(slo, nlo) : 0
        let s75c = nhi != 0 ? try cdiv(shi, nhi) : 0
        let (s73c, s740, s744, s748) = (cu.s73c, cu.s740, cu.s744, cu.s748)
        fo[38] = s73c != 0 ? (s73c - ml) : fo[1]
        fo[40] = (s740 != 0 ? s740 : wmean) - s758
        fo[46] = s744 != 0 ? (s744 - ml) : fo[1]
        fo[50] = (s744 != 0 ? s744 : wmean) - s758
        fo[47] = s748 != 0 ? (s748 - ml) : fo[1]
        fo[51] = (s748 != 0 ? s748 : wmean) - s758
        fo[49] = s75c - s758

        let d2 = hbin - lbin
        fo[43] = (d2 < 50 || hbin == lbin) ? 50 : clampi(try cdiv(100 * (wmean - lbin), d2), 0, 100)
        let d = hb - lb
        func qOf(_ m: Int64) throws -> Int64 {
            d <= 0x32 ? 50 : clampi(try cdiv(100 * (m - lb), d), 0, 100)
        }
        fo[41] = try qOf(s73c != 0 ? s73c : ml)
        fo[45] = try qOf(s744 != 0 ? s744 : ml)

        var nh: Int64 = 0, sh: Int64 = 0, sl: Int64 = 0
        for x in v {
            if x > mid {
                nh += 1; sh += x
            } else {
                sl += x
            }
        }
        let nl = n - nh
        let mh = nh != 0 ? try cdiv(sh, nh) : 0
        let ml_ = nl != 0 ? try cdiv(sl, nl) : 0
        fo[42] = (hb - lb) > 0 ? max(0, mh - ml_) : 0

        var pm: [Int64] = [0, 0, 0]
        for c in 0..<3 {
            var sumC: Int64 = 0
            for p in pxU { sumC += p[c] }
            pm[c] = try cdiv(sumC, n)
        }
        let base: [Int64]
        if let bw = baseWords, bw[0] != 0 {
            base = bw
        } else {
            base = [f.p(0x38 / 2), f.p(0x3a / 2), f.p(0x3c / 2)]
        }
        fo[44] = try cdiv((pm[0] - base[0]) + (pm[1] - base[1]) + (pm[2] - base[2]), 3)
        fo[48] = cu.nclsAny ? 2 : 1
    }

    @inline(__always)
    private static func rdI32(_ b: [UInt8], _ o: Int) throws -> Int64 {
        guard o >= 0 && o + 4 <= b.count else {
            throw FrontierError.invalidData("nega_ae too short")
        }
        let u = UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
        return Int64(Int32(bitPattern: u))
    }

    @inline(__always)
    private static func rdF64(_ b: [UInt8], _ o: Int) throws -> Double {
        guard o >= 0 && o + 8 <= b.count else {
            throw FrontierError.invalidData("nega_ae too short")
        }
        var u: UInt64 = 0
        for i in 0..<8 {
            u |= UInt64(b[o + i]) << (i * 8)
        }
        return Double(bitPattern: u)
    }

    private static func model(_ ae: [UInt8], _ f52: [Int64], _ s: Int) throws -> Int64 {
        func readSet(_ idx: Int) throws -> (Int, Int, Int, Int) {
            let b = 8 + 0x3f68 * idx
            let n = try rdI32(ae, b)
            let ncl = try rdI32(ae, b + 4)
            let nh = try rdI32(ae, b + 8)
            if n < 0 || ncl < 0 || nh < 0 {
                throw FrontierError.invalidData("bad nega_ae set")
            }
            return (b, Int(n), Int(ncl), Int(nh))
        }
        let (b0, n0, ncl, nh) = try readSet(s)
        let (b1, n1, _, _) = try readSet(1)
        func fidx(_ b: Int, _ i: Int) throws -> Double {
            let kRaw = try rdI32(ae, b + 0xc + 4 * i)
            let k = Int(kRaw < 0 ? (kRaw + 52) : kRaw)
            guard k >= 0 && k < f52.count else {
                throw FrontierError.invalidData("feature index \(k) out of range")
            }
            return Double(f52[k])
        }

        var z = [Double]()
        z.reserveCapacity(n0)
        for i in 0..<n0 {
            let v = try fidx(b0, i)
            let a = try rdF64(ae, b0 + 0x1a0 + 8 * i)
            let bb = try rdF64(ae, b0 + 0x4c0 + 8 * i)
            z.append(bb != 0.0 ? ((v - a) / bb) : 0.0)
        }
        var tmp = [Double]()
        tmp.reserveCapacity(n1)
        for i in 0..<n1 {
            tmp.append(try fidx(b1, i))
        }
        let o = 0x7ed8 + 0x4b0 * s
        for j in 0..<n0 {
            if try rdI32(ae, o + 4 * j) != 0 {
                let x = try rdF64(ae, o + 0x190 + 8 * j)
                let a = try rdF64(ae, b0 + 0x1a0 + 8 * j)
                let bb = try rdF64(ae, b0 + 0x4c0 + 8 * j)
                let p = x * bb
                let hi = p + a
                let lo = a - p
                guard j < tmp.count else {
                    throw FrontierError.invalidData("clamp index out of range")
                }
                var v = tmp[j]
                if v < lo { v = lo } else if !(hi > v) { v = hi }
                tmp[j] = v
            }
        }
        var hv = [Double]()
        hv.reserveCapacity(nh)
        for k in 0..<nh {
            var acc = 0.0
            for j in 0..<n0 {
                acc += (try rdF64(ae, b0 + 0x7e0 + 0x50 * j + 8 * k)) * z[j]
            }
            hv.append(acc)
        }
        var recs = [(Double, Int, Double)]()
        recs.reserveCapacity(ncl)
        for c in 0..<ncl {
            var acc = 0.0
            for k in 0..<nh {
                let d = hv[k] - (try rdF64(ae, b0 + 0x2720 + 8 * c + 0x38 * k))
                acc += d * d
            }
            let dist = sqrt(acc)
            var lin = 0.0
            for j in 0..<n0 {
                guard j < tmp.count else {
                    throw FrontierError.invalidData("coef index out of range")
                }
                lin += (try rdF64(ae, b0 + 0x2950 + 8 * c + 0x38 * j)) * tmp[j]
            }
            lin += try rdF64(ae, b0 + 0x3f30 + 8 * c)
            recs.append((dist, c, lin))
        }
        if recs.isEmpty {
            throw FrontierError.invalidData("no clusters")
        }
        recs.sort { lhs, rhs in
            if lhs.0.isNaN || rhs.0.isNaN {
                return lhs.1 < rhs.1
            }
            if lhs.0 != rhs.0 {
                return lhs.0 < rhs.0
            }
            return lhs.1 < rhs.1
        }
        var r = ncl == 1 ? recs[0].2 : ((recs[0].2 * 2.0 + recs[1].2 * 1.0) / 3.0)
        if r < -100.0 { r = -100.0 } else if !(100.0 >= r) { r = 100.0 }
        return truncI(r)
    }

    private static func finalEst(_ ae: [UInt8], _ f52: [Int64], _ b: Int64) throws -> Int64 {
        guard b == 0 || b == 1 else {
            throw FrontierError.invalidData("model set b = \(b) (only 0 and 1 exist)")
        }
        let e = try model(ae, f52, Int(b))
        if f52[44] > 0x100 || f52[3] > 0x17c || b != 1 {
            return e
        }
        var g = -5.913805567 + ((0.092928825 * Double(f52[38])) + 0.0)
        if g < -20.0 { g = -20.0 } else if !(10.0 >= g) { g = 10.0 }
        let u = try ftol(g - Double(e))
        let clampedU: Int64
        if u > 30 { clampedU = 30 } else if !(u > -5) { clampedU = -5 } else { clampedU = u }
        return e + clampedU
    }

    @inline(__always)
    private static func sort3(_ a: Int64, _ b: Int64, _ c: Int64) -> (Int64, Int64, Int64) {
        var x = a, y = b, z = c
        if x > y { swap(&x, &y) }
        if y > z { swap(&y, &z) }
        if x > y { swap(&x, &y) }
        return (x, y, z)
    }

    private static func frameWord(_ f: FrontierFuji, _ st: FrontierStats, _ tab: [Int64], _ w: Int64, _ h: Int64) throws -> FrontierFrameWord {
        let pxS = try mapShift(tabs: tab, px: st.px)
        guard Int64(pxS.count) == w * h else {
            throw FrontierError.invalidDimensions("lattice does not match dims")
        }
        let (valid, wflag, _) = try dmask(pix: pxS, w: w, h: h, cls: nil)
        let lum = pxS.map { ($0[0] + $0[1] + $0[2]) / 3 }
        let zmap = pxS.map { q in
            let (s0, s1, s2) = sort3(q[0], q[1], q[2])
            return (s0 + 3 * s1 + 6 * s2) / 10
        }
        let (hbin, lbin, hb, lb) = try lumPoints(px: pxS, w: parW(f))
        var (ff, ml, t, _, mo) = try lumFeatures(lum, w, h, hb, lb)
        try maskFeatures(f, pxS, st.px, lum, w, h, valid, wflag, zmap, FrontierClassU(), nil, ml, hb, lb, t, mo, hbin, lbin, &ff)
        ff[0] = 0
        let est = try finalEst(f.ae, ff, 0)
        let tt = ml + (try ftol((0.0079 * Double(est)) * 512.0)) + 0x26
        let density = 512 - tt
        return FrontierFrameWord(d: 512 - density - ml, ml: ml, est: est, densityOwn: density, f: ff)
    }

    package static func mapQ(_ q: [Int64], _ px: [FrontierPx]) throws -> [FrontierPx] {
        guard q.count == 3 * 4096 else {
            throw FrontierError.invalidDimensions("MapShift table must be 3x4096")
        }
        try checkPx(px)
        var out = [FrontierPx]()
        out.reserveCapacity(px.count)
        q.withUnsafeBufferPointer { qb in
            for p in px {
                out.append(FrontierPx(
                    qb[Int(p[0])],
                    qb[4096 + Int(p[1])],
                    qb[2 * 4096 + Int(p[2])]
                ))
            }
        }
        return out
    }

    package static func estimateFromImage(
        f: FrontierFuji,
        pxU: [FrontierPx],
        q: [Int64],
        u: FrontierUpstream,
        w: Int64,
        h: Int64,
        baseWords: [Int64]?
    ) throws -> FrontierEst {
        if w <= 0 || h <= 0 {
            throw FrontierError.invalidDimensions("bad lattice dims \(w)x\(h)")
        }
        guard u.b == 0 || u.b == 1 else {
            throw FrontierError.invalidData("model set b = \(u.b) (only 0 and 1 exist)")
        }
        let bw: [Int64]?
        if let baseWords {
            if baseWords.isEmpty {
                throw FrontierError.invalidData("base_words is empty")
            } else if baseWords[0] == 0 {
                bw = nil
            } else if baseWords.count < 3 {
                throw FrontierError.invalidData("base_words needs 3 words")
            } else {
                bw = [baseWords[0], baseWords[1], baseWords[2]]
            }
        } else {
            bw = nil
        }

        let pxS = try mapQ(q, pxU)
        guard Int64(pxS.count) == w * h else {
            throw FrontierError.invalidDimensions("lattice does not match dims")
        }
        let lum = pxS.map { ($0[0] + $0[1] + $0[2]) / 3 }
        let zmap = u.zmap ?? pxS.map { p in
            let (s0, s1, s2) = sort3(p[0], p[1], p[2])
            return (s0 + 3 * s1 + 6 * s2) / 10
        }
        let (hbin, lbin, hb, lb) = try lumPoints(px: pxS, w: parW(f))
        var (ff, ml, t, _, mo) = try lumFeatures(lum, w, h, hb, lb)
        try maskFeatures(f, pxS, pxU, lum, w, h, u.valid, u.wflag, zmap, u.cl, bw, ml, hb, lb, t, mo, hbin, lbin, &ff)
        ff[0] = 0
        var est = try finalEst(f.ae, ff, u.b)
        if bw != nil && u.b == 0 && ff[44] <= 256 {
            let diff = hbin - lbin
            let ecx: Int64
            if diff >= 460 {
                ecx = 0
            } else if diff <= 256 {
                ecx = 100
            } else {
                ecx = try cdiv(46000 - 100 * diff, 204)
            }
            est += try ftol(Double(try cdiv(-10 * ecx, 100)) * 0.5)
        }
        let tt = ml + (try ftol((0.0079 * Double(est)) * 512.0)) + 0x26
        return FrontierEst(
            est: est,
            f: ff,
            b: u.b,
            density: 512 - tt,
            ml: ml,
            hbin: hbin,
            lbin: lbin,
            hb: hb,
            lb: lb,
            t: t
        )
    }

    package static func rollDens(
        f: FrontierFuji,
        stats: [FrontierStats],
        tabs: [[Int64]],
        dims: [(Int64, Int64)]
    ) throws -> (off: [Int64], fw: [FrontierFrameWord]) {
        let n = stats.count
        guard tabs.count == n && dims.count == n else {
            throw FrontierError.invalidDimensions("stats, tabs and dims differ in length")
        }
        let fw = try (0..<n).map { j in
            try frameWord(f, stats[j], tabs[j], dims[j].0, dims[j].1)
        }
        let w = try blendWeights(f: f, stats: stats, win: 3)
        let b = try blend(fw.map(\.d), w)
        let off = (0..<n).map { t in 512 - fw[t].ml - b[t] }
        return (off, fw)
    }

    // MARK: - RollModel.analysis / frame_final

    package static func analysis(
        fuji f: FrontierFuji,
        lats: [[FrontierPx]],
        dims: [(Int64, Int64)],
        x: [Double]
    ) throws -> FrontierAnalysisResult {
        guard lats.count == dims.count else {
            throw FrontierError.invalidDimensions("lattices and dims differ in length")
        }
        guard !lats.isEmpty else {
            throw FrontierError.invalidData("empty roll")
        }
        let (fm, fg) = try FrontierFit.feParams(x)
        let stats = try zip(lats, dims).map { l, d -> FrontierStats in
            try checkPx(l)
            return try statsPx(f: f, px: feApply(v: l, m: fm, g: fg), dims: d)
        }
        let tabs = try (0..<stats.count).map { t in
            try rollFilmEnd(f: f, stats: stats, t: t).tabs
        }
        let con = try rollContrast(f: f, stats: stats, tabs: tabs, dims: dims)
        let (off, fw) = try rollDens(f: f, stats: stats, tabs: tabs, dims: dims)
        return FrontierAnalysisResult(
            tab: tabs.map { t in t.map { Int64(Int16(truncatingIfNeeded: $0)) } },
            off0: off.map { Double($0) },
            ml: fw.map { Double($0.ml) },
            g: con.map { $0.1 }
        )
    }

    package static func frameFinal(
        _ a: FrontierAnalysisResult,
        x: [Double],
        cap: Double?
    ) throws -> [FrontierFrameFinal] {
        guard x.count >= 23 else {
            throw FrontierError.invalidDimensions("frame_final: x has \(x.count) values, needs 23")
        }
        let n = a.off0.count
        let offBase = a.off0.map { $0 + 0.0 }
        let kest = (0..<n).map { i in (474.0 - a.ml[i]) - offBase[i] }
        let s = x[9], beta = x[20]
        var off = (0..<n).map { i in offBase[i] + (1.0 - s) * kest[i] }
        if beta != 0.0 && n > 0 {
            let mean = FrontierPivot.pairwiseSum({ off[$0] }, lo: 0, n: n) / Double(n)
            off = off.map { $0 + beta * (mean - $0) }
        }
        let activeCap: Double? = cap.flatMap { $0 != 0.0 ? $0 : nil }
        var out = [FrontierFrameFinal]()
        out.reserveCapacity(n)
        for i in 0..<n {
            var g = 1.0 + x[21] * (a.g[i] - 1.0)
            var coff = (1.0 - g) * (512.0 + x[22])
            if let c = activeCap {
                let gc = (g.isNaN || c.isNaN) ? Double.nan : min(g, c)
                if gc < g {
                    coff = (1.0 - gc) * (512.0 + x[22])
                }
                g = gc
            }
            out.append(FrontierFrameFinal(tab: a.tab[i], off: off[i], coff: coff, g: g))
        }
        return out
    }

    package static func frameFinalWithEmu(
        an: FrontierAnalysisResult,
        an0: FrontierAnalysisResult,
        emuOff: [Double]?,
        x: [Double],
        cap: Double?
    ) -> [FrontierFrameFinal] {
        let n = an.tab.count
        var off = [Double]()
        off.reserveCapacity(n)
        for i in 0..<n {
            let offBase: Double
            if let eo = emuOff, i < eo.count, eo[i].isFinite {
                if an.off0[i] == an0.off0[i] {
                    offBase = eo[i]
                } else {
                    offBase = an.off0[i] + (eo[i] - an0.off0[i])
                }
            } else {
                offBase = an.off0[i]
            }
            let kest = 474.0 - an.ml[i] - offBase
            off.append(offBase + (1.0 - x[9]) * kest)
        }
        if x[20] != 0.0 && n > 0 {
            let mean = FrontierPivot.pairwiseSum({ off[$0] }, lo: 0, n: n) / Double(n)
            for i in 0..<n {
                off[i] += x[20] * (mean - off[i])
            }
        }
        var out = [FrontierFrameFinal]()
        out.reserveCapacity(n)
        for i in 0..<n {
            var g = 1.0 + x[21] * (an.g[i] - 1.0)
            var coff = (1.0 - g) * (512.0 + x[22])
            if let c = cap, g > c {
                g = c
                coff = (1.0 - g) * (512.0 + x[22])
            }
            out.append(FrontierFrameFinal(tab: an.tab[i], off: off[i], coff: coff, g: g))
        }
        return out
    }

    package static func roll(
        fuji f: FrontierFuji,
        lats: [[FrontierPx]],
        dims: [(Int64, Int64)],
        x: [Double],
        cap: Double?
    ) throws -> [FrontierFrameFinal] {
        let an = try analysis(fuji: f, lats: lats, dims: dims, x: x)
        return try frameFinal(an, x: x, cap: cap)
    }
}
