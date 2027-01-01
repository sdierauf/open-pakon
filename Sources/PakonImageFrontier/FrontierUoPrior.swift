import Foundation

/// UNDER_OVER's SetBaseDensity prior (`uo_prior.rs`).
package enum FrontierUoPrior {
    package static func premaskTable(negaRef: [UInt8]) throws -> [Int64] {
        let start = 0x3c60
        let end = start + 4096
        guard negaRef.count >= end else {
            throw FrontierError.invalidData("uo_prior: NegaRefParam has \(negaRef.count) bytes, needs \(end)")
        }
        var out = [Int64](repeating: 0, count: 1024)
        for i in 0..<1024 {
            let o = start + i * 4
            let u = UInt32(negaRef[o])
                | (UInt32(negaRef[o + 1]) << 8)
                | (UInt32(negaRef[o + 2]) << 16)
                | (UInt32(negaRef[o + 3]) << 24)
            out[i] = Int64(Int32(bitPattern: u))
        }
        return out
    }

    package struct FeMask: Equatable, Sendable {
        package var sh: FrontierPx
        package var ncol: Int64
        package var r: FrontierSolve
        package var mask: [Int64]
    }

    @inline(__always)
    private static func rngOf(_ hi: FrontierPx, _ lo: FrontierPx) -> FrontierPx {
        FrontierPx(hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2])
    }

    /// `dc_analysis._fe_and_mask(px, dims, words)`. `words == nil` or `words[1] == 0`: plain analysis.
    package static func feAndMask(
        f: FrontierFuji,
        premask: [Int64],
        px: [FrontierPx],
        dims: (Int64, Int64),
        words: [Int64]?
    ) throws -> FeMask {
        let n = px.count
        let a = dims.0
        guard a > 0 && dims.1 > 0 && Int(a * dims.1) == n else {
            throw FrontierError.invalidDimensions("uo_prior: lattice of \(n) pixels does not match dims \(a)x\(dims.1)")
        }
        guard premask.count == 1024 else {
            throw FrontierError.invalidData("uo_prior: premask table must have 1024 entries")
        }
        let base = words.map { $0.count >= 3 && $0[1] != 0 } ?? false
        var mask = [Int64](repeating: 0, count: n)
        guard let (hiA, loA) = try FrontierAnalysis.statsPts(px: px, sel: { _ in true }) else {
            throw FrontierError.invalidDimensions("uo_prior: empty lattice")
        }
        let rngA = rngOf(hiA, loA)
        let w = f.p(0x30 / 2)
        guard w != 0 else {
            throw FrontierError.invalidData("w is 0")
        }
        let thr2a: [Int64] = (0..<300).map { let v = f.p(0x34e2 / 2 + $0); return v * v }
        let thr2g: [Int64] = (0..<300).map { let v = f.p(0x373a / 2 + $0); return v * v }
        let mp: [Int64] = px.map { q in
            let v = FrontierAnalysis.norm(q, lo: loA, rng: rngA, w: w)
            return FrontierAnalysis.s16(v[0] &+ v[1] &+ v[2])
        }
        var idx: [Int] = mp.map { Int(FrontierAnalysis.clampi($0 / 10, 0, 299)) }
        var hi1 = hiA
        var lo1 = loA
        var rng1 = rngA
        var seeds0 = [(Int64, Int64)]()
        if base, let wd = words {
            let wd0 = wd[0], wd1 = wd[1], wd2 = wd[2]
            let shift = try FrontierAnalysis.cdiv(try FrontierAnalysis.cdiv((loA[1] - wd1) * 3000, w), 10)
            for i in 0..<n {
                idx[i] = Int(FrontierAnalysis.clampi(mp[i] / 10 + shift, 0, 299))
            }
            for (i, q) in px.enumerated() {
                let d0 = q[0] - wd0
                let d1 = q[1] - wd1
                let d2 = q[2] - wd2
                let s = d0 + d1 + d2
                let ch = max(s * s - 3 * (d1 * (d0 + d2) + d0 * d2), 0)
                if ch >= premask[Int(FrontierAnalysis.clampi(s / 3, 0, 1023))] + 0x28a4 {
                    mask[i] = 0x14
                    seeds0.append((Int64(i) / a, Int64(i) % a))
                }
            }
            if !seeds0.isEmpty && seeds0.count < n {
                let mSnap = mask
                guard let (h, l) = try FrontierAnalysis.statsPts(px: px, sel: { mSnap[$0] == 0 }) else {
                    throw FrontierError.invalidDimensions("uo_prior: empty selection")
                }
                hi1 = h
                lo1 = l
                rng1 = rngOf(h, l)
            }
        }
        _ = try FrontierAnalysis.passFlags(px: px, mask: &mask, idx: idx, lo: lo1, rng: rng1, w: w, thr2: thr2a, mode: 0, a: a)
        let (hiB, loB) = try FrontierAnalysis.statsPts(px: px, sel: { mask[$0] == 0 }) ?? (hi1, lo1)
        for i in 0..<n where mask[i] == 10 { mask[i] = 0 }
        let rngB = rngOf(hiB, loB)
        let (nv, seeds1, ncol) = try FrontierAnalysis.passFlags(px: px, mask: &mask, idx: idx, lo: loB, rng: rngB, w: w, thr2: thr2a, mode: 1, a: a)
        var seeds = seeds0
        seeds.append(contentsOf: seeds1)
        if !seeds.isEmpty && seeds.count < n {
            FrontierAnalysis.growMask(mask: &mask, nv: nv, idx: idx, seeds: seeds, thr2: thr2g, a: a, b: dims.1)
        }
        let (hiD, loD) = try FrontierAnalysis.statsPts(px: px, sel: { mask[$0] == 0 }) ?? (hiB, loB)
        let rngD = rngOf(hiD, loD)
        let wtab = Array(f.par[(0x2a8a / 2)..<(0x2a8a / 2 + 1024)])
        let (h1, h2, dbl) = try FrontierAnalysis.weightedHists(px: px, mask: mask, lo: loD, rng: rngD, wtab: wtab)
        var cnt: Int64 = 0
        var bs = [Int64](repeating: 0, count: 3)
        var sm = [Int64](repeating: 0, count: 3)
        for (i, q) in px.enumerated() {
            for c in 0..<3 { sm[c] &+= q[c] }
            if mask[i] == 0 && q[0] >= loA[0] && q[0] <= hiA[0] && q[1] >= loA[1] && q[1] <= hiA[1] && q[2] >= loA[2] && q[2] <= hiA[2] {
                cnt += 1
                for c in 0..<3 { bs[c] &+= q[c] }
            }
        }
        let nn = Int64(n)
        let mean = FrontierPx(
            try FrontierAnalysis.fdiv(sm[0], nn),
            try FrontierAnalysis.fdiv(sm[1], nn),
            try FrontierAnalysis.fdiv(sm[2], nn)
        )
        let out: FrontierPx
        if base, let wd = words {
            let v = FrontierPx(
                try FrontierAnalysis.ftol(Double(wd[0]) * 0.3 + Double(mean[0]) * 0.7),
                try FrontierAnalysis.ftol(Double(wd[1]) * 0.3 + Double(mean[1]) * 0.7),
                try FrontierAnalysis.ftol(Double(wd[2]) * 0.3 + Double(mean[2]) * 0.7)
            )
            let t10 = try FrontierAnalysis.cdiv(nn, 10)
            if cnt == 0 {
                out = v
            } else {
                var o = FrontierPx(
                    try FrontierAnalysis.fdiv(bs[0], cnt),
                    try FrontierAnalysis.fdiv(bs[1], cnt),
                    try FrontierAnalysis.fdiv(bs[2], cnt)
                )
                if cnt < t10 {
                    let r = Double(cnt) / Double(t10)
                    for c in 0..<3 {
                        o[c] = try FrontierAnalysis.ftol(Double(o[c]) * r + Double(v[c]) * (1.0 - r))
                    }
                }
                out = o
            }
        } else if cnt != 0 {
            out = FrontierPx(
                try FrontierAnalysis.fdiv(bs[0], cnt),
                try FrontierAnalysis.fdiv(bs[1], cnt),
                try FrontierAnalysis.fdiv(bs[2], cnt)
            )
        } else {
            out = mean
        }
        let r = try FrontierAnalysis.balanceSolve(f: f, h1: h1, h2: h2, dbl: dbl, hi: hiA, lo: loA, tot: nn, out: out)
        var sh = FrontierPx(0, 0, 0)
        for c in 0..<3 {
            let t = FrontierAnalysis.clampi((try FrontierAnalysis.cdiv(mean[c] &* r.gain[c], 1024)) + r.off[c], 0, 4095)
            sh[c] = t - mean[c]
        }
        return FeMask(sh: sh, ncol: ncol, r: r, mask: mask)
    }

    package static func statsFromPx(
        f: FrontierFuji,
        premask: [Int64],
        px: [FrontierPx],
        dims: (Int64, Int64),
        words: [Int64]?
    ) throws -> FrontierStats {
        let hasWords = words.map { $0.count >= 3 && $0[1] != 0 } ?? false
        if !hasWords {
            return try FrontierAnalysis.statsPx(f: f, px: px, dims: dims)
        }
        try FrontierAnalysis.checkPx(px)
        let n = Int64(px.count)
        guard let (hiA, loA) = try FrontierAnalysis.statsPts(px: px, sel: { _ in true }) else {
            throw FrontierError.invalidDimensions("uo_prior: empty lattice")
        }
        let mask = try feAndMask(f: f, premask: premask, px: px, dims: dims, words: words).mask
        let (hiD, loD) = try FrontierAnalysis.statsPts(px: px, sel: { mask[$0] == 0 }) ?? (hiA, loA)
        let wtab = Array(f.par[(0x2a8a / 2)..<(0x2a8a / 2 + 1024)])
        let (h1, h2, dbl) = try FrontierAnalysis.weightedHists(px: px, mask: mask, lo: loD, rng: rngOf(hiD, loD), wtab: wtab)
        let inBox: [Bool] = px.enumerated().map { (i, p) in
            mask[i] == 0 && p[0] >= loA[0] && p[0] <= hiA[0] && p[1] >= loA[1] && p[1] <= hiA[1] && p[2] >= loA[2] && p[2] <= hiA[2]
        }
        var sum = FrontierPx(0, 0, 0)
        for p in px {
            sum[0] += p[0]; sum[1] += p[1]; sum[2] += p[2]
        }
        let mean = FrontierPx(
            try FrontierAnalysis.fdiv(sum[0], n),
            try FrontierAnalysis.fdiv(sum[1], n),
            try FrontierAnalysis.fdiv(sum[2], n)
        )
        return FrontierStats(px: px, mask: mask, hiA: hiA, loA: loA, h1: h1, h2: h2, dbl: dbl, inBox: inBox, mean: mean, sum: sum, ncol: 0)
    }

    // ------------------------------------------------------------------ GRAY_BALANCE trim network
    @inline(__always)
    private static func pdiv(_ a: Double, _ b: Double) throws -> Double {
        guard b != 0.0 else { throw FrontierError.runtimeError("float division by zero") }
        return a / b
    }

    @inline(never)
    private static func bb(_ v: Double) -> Double {
        v
    }

    @inline(never)
    private static func pw(_ x: Double, _ e: Double) -> Double {
        Darwin.pow(bb(x), bb(e))
    }

    @inline(__always)
    private static func psqrt(_ x: Double) throws -> Double {
        guard x >= 0.0 else { throw FrontierError.runtimeError("math domain error") }
        return x.squareRoot()
    }

    @inline(__always)
    private static func i32w(_ x: Int64) -> Int64 {
        Int64(Int32(truncatingIfNeeded: x))
    }

    package struct Net: Sendable {
        package var norm: [(Int64, Double, Double)]
        package var w: [[Double]]
        package var c: [[Double]]
        package var protos: [(i1: [Int64], i2: [Int64], w1: [Double], w2: [Double])]

        package init(_ b: [UInt8]) throws {
            func rdI(_ o: Int) throws -> Int64 {
                guard o >= 0 && o + 4 <= b.count else {
                    throw FrontierError.invalidData("NegaAwbParam too short at \(o)")
                }
                let u = UInt32(b[o]) | (UInt32(b[o + 1]) << 8) | (UInt32(b[o + 2]) << 16) | (UInt32(b[o + 3]) << 24)
                return Int64(Int32(bitPattern: u))
            }
            func rdD(_ o: Int) throws -> Double {
                guard o >= 0 && o + 8 <= b.count else {
                    throw FrontierError.invalidData("NegaAwbParam too short at \(o)")
                }
                var v: UInt64 = 0
                for k in 0..<8 { v |= UInt64(b[o + k]) << (k * 8) }
                return Double(bitPattern: v)
            }
            func cnt(_ v: Int64) throws -> Int {
                guard (0...10000).contains(v) else {
                    throw FrontierError.invalidData("NegaAwbParam: bad count \(v)")
                }
                return Int(v)
            }
            let nIn = try cnt(try rdI(0))
            let n1 = try cnt(try rdI(4))
            let n2 = try cnt(try rdI(8))
            let npr = try cnt(try rdI(12))
            var cn = [Int]()
            cn.reserveCapacity(2 * npr)
            for i in 0..<(2 * npr) {
                cn.append(try cnt(try rdI(16 + 4 * i)))
            }
            var norm = [(Int64, Double, Double)]()
            norm.reserveCapacity(nIn)
            for k in 0..<nIn {
                norm.append((try rdI(1744 + 24 * k), try rdD(1744 + 24 * k + 8), try rdD(1744 + 24 * k + 16)))
            }
            var w = [[Double]]()
            w.reserveCapacity(n1)
            for j in 0..<n1 {
                var row = [Double]()
                row.reserveCapacity(nIn)
                for i in 0..<nIn { row.append(try rdD(2344 + 200 * j + 8 * i)) }
                w.append(row)
            }
            var c = [[Double]]()
            c.reserveCapacity(n2)
            for k in 0..<n2 {
                var row = [Double]()
                row.reserveCapacity(n1)
                for i in 0..<n1 { row.append(try rdD(3344 + 40 * k + 8 * i)) }
                c.append(row)
            }
            var protos = [(i1: [Int64], i2: [Int64], w1: [Double], w2: [Double])]()
            protos.reserveCapacity(npr)
            for p in 0..<npr {
                let a1 = cn[2 * p]
                let a2 = cn[2 * p + 1]
                let i1 = try (0..<a1).map { try rdI(64 + 140 * p + 4 * $0) }
                let i2 = try (0..<a2).map { try rdI(904 + 140 * p + 4 * $0) }
                let w1 = try (0..<a1).map { try rdD(3584 + 280 * p + 8 * $0) }
                let w2 = try (0..<a2).map { try rdD(5264 + 280 * p + 8 * $0) }
                protos.append((i1: i1, i2: i2, w1: w1, w2: w2))
            }
            self.norm = norm
            self.w = w
            self.c = c
            self.protos = protos
        }
    }

    private static func rhaz(_ x: Double) throws -> Int64 {
        if x >= 0.0 {
            return try FrontierAnalysis.ftol(x + 0.5)
        } else {
            return -(try FrontierAnalysis.ftol(-x + 0.5))
        }
    }

    private static func featAt(_ feat: [Double], _ i: Int64) throws -> Double {
        let n = Int64(feat.count)
        let j = i < 0 ? i + n : i
        guard j >= 0 && j < n else {
            throw FrontierError.invalidData("feature index \(i) out of range")
        }
        return feat[Int(j)]
    }

    package static func forward(
        feat: [Double],
        net: Net,
        words: [Int64],
        mean: FrontierPx,
        pdef: [Int64]
    ) throws -> [Int64] {
        let x0 = try net.norm.map { try featAt(feat, $0.0) }
        var x1 = [Double]()
        x1.reserveCapacity(net.norm.count)
        for i in 0..<net.norm.count {
            x1.append(try pdiv(x0[i] - net.norm[i].1, net.norm[i].2))
        }
        var h = [Double]()
        h.reserveCapacity(net.w.count)
        for row in net.w {
            var acc = 0.0
            for i in 0..<x1.count {
                guard i < row.count else { throw FrontierError.invalidData("network row too short") }
                acc += x1[i] * row[i]
            }
            h.append(acc)
        }
        var dist = [Double]()
        dist.reserveCapacity(net.c.count)
        for cRow in net.c {
            var acc = 0.0
            for j in 0..<h.count {
                guard j < cRow.count else { throw FrontierError.invalidData("prototype too short") }
                acc += pw(cRow[j] - h[j], 2.0)
            }
            dist.append(acc)
        }
        var l4 = [Int64]()
        l4.reserveCapacity(net.protos.count * 2)
        for p in net.protos {
            for (idx, w) in [(p.i1, p.w1), (p.i2, p.w2)] {
                var acc = 0.0
                for i in 0..<idx.count {
                    acc += w[i] * (try featAt(feat, idx[i]))
                }
                l4.append(try rhaz(acc))
            }
        }
        guard !dist.isEmpty else {
            throw FrontierError.invalidData("network has no prototypes")
        }
        var best = dist[0]
        var k = 0
        for j in 0..<dist.count where dist[j] < best {
            best = dist[j]
            k = j
        }
        guard 2 * k + 1 < l4.count else {
            throw FrontierError.invalidData("prototype pair missing")
        }
        let a = l4[2 * k]
        let b = l4[2 * k + 1]
        let v = (words[0] != 0 ? Double(words[0] + words[1] + words[2]) : Double(pdef[0] + pdef[1] + pdef[2])) / 3.0
        let mm = Double(mean[0] + mean[1] + mean[1]) / 3.0
        let t: Double
        let rr: Double
        if v + 230.4 >= mm {
            t = v > mm ? v : mm
            rr = (t - v) / 230.4
        } else {
            t = mm
            rr = 1.0
        }
        let g: Double
        if v + 588.8 > t {
            g = 1.0
        } else if t <= v + 1228.8 {
            g = 1.92 + ((v > t ? v : t) - v) * -0.0015625
        } else {
            g = 0.0
        }
        let m: Double
        if a < 0 && b < 0 {
            let u = 0.5 * Double(a)
            let w_ = 0.866025404 * Double(a)
            let d = pw(w_ * w_ + (Double(b) - u) * (Double(b) - u), 0.5)
            if d < 50.0 {
                m = 1.0
            } else if 100.0 < d {
                m = 0.0
            } else {
                m = d * -0.02 + 2.0
            }
        } else {
            m = 1.0
        }
        let t38 = (abs(a) >= 200 || abs(b) >= 200) ? 0.0 : 1.0
        let s = m * (t38 * (g * rr))
        return [try rhaz(Double(a) * s), 0, try rhaz(Double(b) * s)]
    }

    private static func pct(px: [FrontierPx], sel: [Bool]) throws -> (Int64, FrontierPx, FrontierPx) {
        var n: Int64 = 0
        for s in sel where s { n += 1 }
        let t = try FrontierAnalysis.ftol(Double(n) / 100.0 + 0.5)
        var hi = FrontierPx(0, 0, 0)
        var lo = FrontierPx(0, 0, 0)
        for c in 0..<3 {
            var h = [Int64](repeating: 0, count: 4096)
            for i in 0..<px.count where sel[i] {
                let v = px[i][c]
                if v < 0 { throw FrontierError.invalidData("negative value \(v) in bincount") }
                if v < 4096 { h[Int(v)] += 1 }
            }
            var cs: Int64 = 0
            for k in 0..<4096 {
                cs += h[4095 - k]
                if cs >= t { hi[c] = Int64(4095 - k); break }
            }
            cs = 0
            for k in 0..<4096 {
                cs += h[k]
                if cs >= t { lo[c] = Int64(k); break }
            }
            if hi[c] <= lo[c] {
                if lo[c] < 0xfff {
                    hi[c] = lo[c] + 1
                } else {
                    lo[c] = 0xffe
                    hi[c] = 0xfff
                }
            }
        }
        return (n, hi, lo)
    }

    private static func chrom(_ m: (Double, Double, Double)) throws -> (Double, Double) {
        let s = (m.1 + m.0) + m.2
        return (try pdiv(m.0, s), try pdiv(m.2, s))
    }

    private static func stats43c0c(px: [FrontierPx], ok: [Bool], pas: Int32) throws -> ([Double], FrontierPx, FrontierPx) {
        let bigN = px.count
        let (n, hi, lo) = try pct(px: px, sel: ok)
        var s0 = 0.0, s1 = 0.0, s2 = 0.0
        for i in 0..<px.count where ok[i] {
            s0 += Double(px[i][0])
            s1 += Double(px[i][1])
            s2 += Double(px[i][2])
        }
        let nd = Double(n)
        let m: (Double, Double, Double) = n != 0 ? (s0 / nd, s1 / nd, s2 / nd) : (0.0, 0.0, 0.0)
        let (ch0, ch2) = n != 0 ? try chrom(m) : (0.0, 0.0)
        var v0 = 0.0, v1 = 0.0, v2 = 0.0
        var a110 = 0.0, a118 = 0.0, a120 = 0.0
        for i in 0..<px.count where ok[i] {
            let r = Double(px[i][0])
            let g = Double(px[i][1])
            let b = Double(px[i][2])
            v0 += pw(r - m.0, 2.0)
            v1 += pw(g - m.1, 2.0)
            v2 += pw(b - m.2, 2.0)
            a110 += (r - m.0) * (g - m.1)
            a118 += (g - m.1) * (b - m.2)
            a120 += (b - m.2) * (r - m.0)
        }
        let sd0 = n > 1 ? try psqrt(try pdiv(v0, Double(n - 1))) : 0.0
        let sd1 = n > 1 ? try psqrt(try pdiv(v1, Double(n - 1))) : 0.0
        let sd2 = n > 1 ? try psqrt(try pdiv(v2, Double(n - 1))) : 0.0
        let t80 = v0, t90 = v1, ta0 = v2
        let c140 = (t80 == 0.0 || t90 == 0.0) ? 1.0 : try pdiv(a110, try psqrt(t80 * t90))
        let c148 = (t90 == 0.0 || ta0 == 0.0) ? 1.0 : try pdiv(a118, try psqrt(t90 * ta0))
        let c150 = (ta0 == 0.0 || t80 == 0.0) ? 1.0 : try pdiv(a120, try psqrt(ta0 * t80))
        let x1 = t80 != 0.0 ? a110 / t80 : 0.0
        let x2 = t90 != 0.0 ? a118 / t90 : 0.0
        let x3 = ta0 != 0.0 ? a120 / ta0 : 0.0
        let f188: Double
        let f198: Double
        if x1 == 0.0 || x2 == 0.0 || x3 == 0.0 {
            (f188, f198) = (1.0, 1.0)
        } else {
            let pp = (x1 * x2) * x3
            let t3 = 3.0 * x1
            f188 = try pdiv(t3, pp + 2.0)
            f198 = try pdiv(t3 * x3, (((2.0 * x1) * x2) * x3) + 1.0)
        }
        let f0 = pas == 0 ? 1.0 : try pdiv(nd, Double(bigN))
        let fv: [Double] = [
            f0,
            m.1 - m.0,
            m.1 - m.2,
            ch0,
            ch2,
            Double(hi[0] - lo[0]),
            Double(hi[1] - lo[1]),
            Double(hi[2] - lo[2]),
            Double(hi[0]) - m.0,
            Double(hi[1]) - m.1,
            Double(hi[2]) - m.2,
            sd0, sd1, sd2,
            c140, c148, c150,
            f188, f198,
        ]
        return (fv, hi, lo)
    }

    private static func center44b54(px: [FrontierPx], ok: [Bool], pas: Int32, w: Int64, h: Int64) throws -> [Double] {
        var n: Int64 = 0
        var no: Int64 = 0
        var s0 = 0.0, s1 = 0.0, s2 = 0.0
        for i in 0..<px.count {
            let r = Int64(i) / w
            let c = Int64(i) % w
            let cen = r > h / 5 && r < (4 * h) / 5 && c > w / 5 && c < (4 * w) / 5
            if cen && ok[i] {
                n += 1
                s0 += Double(px[i][0])
                s1 += Double(px[i][1])
                s2 += Double(px[i][2])
            }
            if !cen && ok[i] { no += 1 }
        }
        let m: (Double, Double, Double) = n != 0 ? (s0 / Double(n), s1 / Double(n), s2 / Double(n)) : (0.0, 0.0, 0.0)
        let (c0, c2) = n != 0 ? try chrom(m) : (0.0, 0.0)
        let f = [m.1 - m.0, m.1 - m.2, c0, c2]
        if pas != 0 {
            return [try pdiv(Double(n), Double(no + n))] + f
        }
        return f
    }

    private static func band5(_ v: Int64, _ n: Int64) -> Int {
        let b0 = n / 5
        let b1 = (2 * n) / 5
        let b2 = (3 * n) / 5
        let b3 = (4 * n) / 5
        if v < b0 { return 0 }
        if v < b1 { return 1 }
        if v < b2 { return 2 }
        if v < b3 { return 3 }
        return 4
    }

    private static func grid44f88(px: [FrontierPx], ok: [Bool], w: Int64, h: Int64) -> [Double] {
        var mm = [[Double]](repeating: [Double](repeating: 0.0, count: 25), count: 3)
        var blkCnt = [Int](repeating: 0, count: 25)
        var blkSum0 = [Double](repeating: 0.0, count: 25)
        var blkSum1 = [Double](repeating: 0.0, count: 25)
        var blkSum2 = [Double](repeating: 0.0, count: 25)
        for q in 0..<px.count {
            if ok[q] {
                let k = band5(Int64(q) / w, h) * 5 + band5(Int64(q) % w, w)
                blkCnt[k] += 1
                blkSum0[k] += Double(px[q][0])
                blkSum1[k] += Double(px[q][1])
                blkSum2[k] += Double(px[q][2])
            }
        }
        for k in 0..<25 where blkCnt[k] != 0 {
            let n = Double(blkCnt[k])
            mm[0][k] = blkSum0[k] / n
            mm[1][k] = blkSum1[k] / n
            mm[2][k] = blkSum2[k] / n
        }
        var nb = [[Double]](repeating: [Double](repeating: 0.0, count: 9), count: 3)
        var i = 0
        let offsets = [-5, -4, -1, 0, 1, 4, 5, 6]
        for r in 1..<4 {
            for c in 1..<4 {
                let k = r * 5 + c
                for ch in 0..<3 {
                    var s = mm[ch][k - 6]
                    for o in offsets { s += mm[ch][k + o] }
                    nb[ch][i] = s / 9.0
                }
                i += 1
            }
        }
        let rr = nb[0], gg = nb[1], bb = nb[2]
        var f = [Double]()
        f.reserveCapacity(8)
        for (a, b) in [(0, 8), (1, 7), (2, 6), (3, 5)] {
            f.append(((gg[a] - rr[a]) + (gg[b] - rr[b])) / 2.0)
            f.append(((gg[a] - bb[a]) + (gg[b] - bb[b])) / 2.0)
        }
        return f
    }

    private static func bands458c8(px: [FrontierPx], ok: [Bool]) throws -> ([Double], Double, Double) {
        var okp = [FrontierPx]()
        okp.reserveCapacity(px.count)
        for i in 0..<px.count where ok[i] { okp.append(px[i]) }
        let nOk = Int64(okp.count)
        var nb = [Int64](repeating: 0, count: 5)
        var mean = [[Double]](repeating: [0.0, 0.0, 0.0], count: 5)
        var rr = [Double](repeating: 0.0, count: 5)
        var bb = [Double](repeating: 0.0, count: 5)
        var chromArr = [Int64](repeating: 0, count: 5)
        var rng: Int64 = 0
        if nOk > 1 {
            let s = okp.map { $0[0] + $0[1] + $0[2] }
            let hi = s.max()!
            let lo = s.min()!
            rng = hi - lo
            if rng > 4 {
                let b = (0..<6).map { k in lo + ((try? FrontierAnalysis.fdiv(rng * Int64(k), 5)) ?? 0) }
                let band: [Int] = s.map { v in
                    if v >= b[0] && v <= b[1] { return 0 }
                    if v > b[1] && v <= b[2] { return 1 }
                    if v > b[2] && v <= b[3] { return 2 }
                    if v > b[3] && v <= b[4] { return 3 }
                    return 4
                }
                for k in 0..<5 {
                    var cnt: Int64 = 0
                    var sm0 = 0.0, sm1 = 0.0, sm2 = 0.0
                    for i in 0..<okp.count where band[i] == k {
                        cnt += 1
                        sm0 += Double(okp[i][0])
                        sm1 += Double(okp[i][1])
                        sm2 += Double(okp[i][2])
                    }
                    nb[k] = cnt
                    if cnt == 0 { continue }
                    let nd = Double(cnt)
                    let mr = sm0 / nd, mg = sm1 / nd, mb = sm2 / nd
                    mean[k] = [mr, mg, mb]
                    let a = mr + mg
                    let p = (mr * mg + mg * mb) + mb * mr
                    let ss = a + mb
                    rr[k] = try pdiv(mr, ss)
                    bb[k] = try pdiv(mb, ss)
                    chromArr[k] = try FrontierAnalysis.ftol(ss * ss - 3.0 * p)
                }
            }
        }
        var f = [Double]()
        f.reserveCapacity(30)
        for k in 0..<5 {
            f.append(Double(nb[k]) / Double(nOk))
            f.append(mean[k][1] - mean[k][0])
            f.append(mean[k][1] - mean[k][2])
            f.append(rr[k])
            f.append(bb[k])
            f.append(Double(chromArr[k]))
        }
        let tot = chromArr.reduce(0, +) & 0xffff_ffff
        return (f, Double(tot), Double(rng))
    }

    package static func sector(_ r: Int64, _ g: Int64, _ b: Int64) -> Int64 {
        let x = (887 * (r - g)) >> 10
        let y = b - (((r + g) << 9) >> 10)
        let a = 100 * x
        let bv = 100 * y
        let t = (591 * a) >> 10
        let nt = -t
        if a > 0 {
            if !(bv < t) { return 0 }
            if !(bv < nt) { return 1 }
        } else if bv < t && !(bv < nt) {
            return 1
        }
        func tail(_ bv: Int64) -> Int64 {
            if bv > t { return bv < nt ? 4 : 5 }
            return 3
        }
        if bv >= nt {
            if a < 0 { return tail(bv) }
            if bv > t { return bv < nt ? 4 : 5 }
            return 5
        }
        if a < 0 { return tail(bv) }
        return 2
    }

    private static func huePart(px: [FrontierPx], ok: [Bool], sec: [Int64]) -> [Double] {
        var n: Int64 = 0
        var cnt = [Int64](repeating: 0, count: 6)
        var s0 = [Int64](repeating: 0, count: 6)
        var s1 = [Int64](repeating: 0, count: 6)
        var s2 = [Int64](repeating: 0, count: 6)
        for k in 0..<px.count {
            if !ok[k] { continue }
            n += 1
            let q = sec[k]
            if q < 0 { continue }
            let qi = Int(q)
            cnt[qi] += 1
            s0[qi] += px[k][0]
            s1[qi] += px[k][1]
            s2[qi] += px[k][2]
        }
        var best = 0
        var mc: Int64 = cnt[0] > 0 ? cnt[0] : 0
        for k in 1..<6 where mc < cnt[k] {
            best = k
            mc = cnt[k]
        }
        let m0 = Double(s0[best]) / Double(mc)
        let m1 = Double(s1[best]) / Double(mc)
        let m2 = Double(s2[best]) / Double(mc)
        var f = (0..<6).map { Double(cnt[$0]) / Double(n) }
        f.append(m1 - m0)
        f.append(m1 - m2)
        return f
    }

    private static func hue4666c(px: [FrontierPx], ok: [Bool], hi: FrontierPx, lo: FrontierPx) throws -> [Double] {
        let sec1 = px.map { p -> Int64 in
            (p[0] == p[1] && p[1] == p[2]) ? -1 : sector(p[0], p[1], p[2])
        }
        let r1 = Double(hi[1] - lo[1])
        let r0 = Double(hi[0] - lo[0])
        let r2 = Double(hi[2] - lo[2])
        var sec2 = [Int64]()
        sec2.reserveCapacity(px.count)
        let dens = (r0, r1, r2)
        for p in px {
            var q = [Int64](repeating: 0, count: 3)
            let ds = [dens.0, dens.1, dens.2]
            for c in 0..<3 {
                var x = (Double(p[c] - lo[c]) * r1) / ds[c]
                if !(x >= 0.0) { x = 0.0 }
                q[c] = try FrontierAnalysis.ftol(x + 0.5)
            }
            sec2.append((q[0] == q[1] && q[1] == q[2]) ? -1 : sector(q[0], q[1], q[2]))
        }
        return huePart(px: px, ok: ok, sec: sec1) + huePart(px: px, ok: ok, sec: sec2)
    }

    private static func lin47130(px: [FrontierPx], ok: [Bool], pas: Int32) throws -> [Double] {
        var okk = [Int]()
        okk.reserveCapacity(px.count)
        for i in 0..<px.count where ok[i] { okk.append(i) }
        let bigN = px.count
        var lmax = 0.0
        var t88 = 0.0
        for k in okk {
            let r = px[k][0], g = px[k][1], b = px[k][2]
            let l = try psqrt(Double(r * r + g * g + b * b))
            if l >= lmax {
                lmax = l
                let v0 = pw(10.0, Double(r) / 512.0)
                let v1 = pw(10.0, Double(g) / 512.0)
                let v2 = pw(10.0, Double(b) / 512.0)
                t88 = try psqrt((v0 * v0 + v1 * v1) + v2 * v2)
            }
        }
        var w = [(Double, Double)]()
        w.reserveCapacity(okk.count)
        var s = [0.0, 0.0, 0.0]
        var mx = [0.0, 0.0, 0.0]
        var mn = [1.0, 1.0, 1.0]
        for k in okk {
            var row = [0.0, 0.0, 0.0]
            for c in 0..<3 {
                let x = pw(10.0, Double(px[k][c]) / 512.0) / t88
                row[c] = x
                s[c] += x
                if x > mx[c] { mx[c] = x }
                if !(x >= mn[c]) { mn[c] = x }
            }
            w.append((row[0], row[2]))
        }
        let n = Double(okk.count)
        let m0 = s[0] / n
        let m2 = s[2] / n
        var saa = 0.0, sbb = 0.0, sab = 0.0
        for row in w {
            let a = row.0 - m0
            let b = row.1 - m2
            saa += a * a
            sab += a * b
            sbb += b * b
        }
        let sda = try psqrt(saa / n)
        let sdb = try psqrt(sbb / n)
        let corr = (saa != 0.0 && sbb != 0.0) ? try pdiv(sab, try psqrt(sbb * saa)) : 1.0
        let slope = saa != 0.0 ? (sab / saa) : (m0 != 0.0 ? (m2 / m0) : 0.0)
        let f = [mx[0] - mn[0], mx[2] - mn[2], sda, sdb, corr, slope]
        if pas != 0 {
            return [try pdiv(n, Double(bigN))] + f
        }
        return f
    }

    private static func mask4379c(px: [FrontierPx]) throws -> ([Bool], FrontierPx, FrontierPx) {
        let all = [Bool](repeating: true, count: px.count)
        let (_, hi, lo) = try pct(px: px, sel: all)
        let d1k = i32w(1000 * (hi[1] - lo[1]))
        let den = (
            Double(i32w((hi[0] - lo[0]) << 9)),
            Double(i32w((hi[1] - lo[1]) << 9)),
            Double(i32w((hi[2] - lo[2]) << 9))
        )
        let dens = [den.0, den.1, den.2]
        var ok = [Bool](repeating: true, count: px.count)
        for (k, p) in px.enumerated() {
            var x = [0.0, 0.0, 0.0]
            for c in 0..<3 {
                var v = Double(i32w((p[c] - lo[c]) * d1k)) / dens[c]
                if !(v >= 0.0) { v = 0.0 }
                x[c] = v
            }
            var s = (x[0] + 0.0) + x[1]
            s += x[2]
            let pp = x[0] * x[2] + (x[0] * x[1] + x[1] * x[2])
            let c_ = s * s - 3.0 * pp
            if try FrontierAnalysis.ftol(c_ + 0.5) >= 0x9c40 { ok[k] = false }
        }
        return (ok, hi, lo)
    }

    private static func neigh44a1c(ok: [Bool], w: Int64, h: Int64) -> Double {
        let wi = Int(w)
        @inline(__always)
        func at(_ r: Int64, _ c: Int64) -> Bool { ok[Int(r) * wi + Int(c)] }
        var e: Int64 = 0
        var s: Int64 = 0
        for r in 0..<h {
            for c in 0..<w {
                if !at(r, c) { continue }
                e += 4
                if r != 0 && at(r - 1, c) { s += 1 }
                if r != h - 1 && at(r + 1, c) { s += 1 }
                if c != w - 1 && at(r, c + 1) { s += 1 }
                if c != 0 && at(r, c - 1) { s += 1 }
            }
        }
        return Double(s) / Double(e)
    }

    package static func features(px: [FrontierPx], w: Int64, h: Int64) throws -> [Double] {
        guard w > 0 && h > 0 && Int(w * h) == px.count else {
            throw FrontierError.invalidDimensions("features: \(px.count) pixels do not match \(w)x\(h)")
        }
        var f = [Double](repeating: 0.0, count: 200)
        let z = [Bool](repeating: true, count: px.count)
        let (a0, hi, lo) = try stats43c0c(px: px, ok: z, pas: 0)
        f.replaceSubrange(0..<19, with: a0)
        f.replaceSubrange(19..<23, with: try center44b54(px: px, ok: z, pas: 0, w: w, h: h))
        f.replaceSubrange(23..<31, with: grid44f88(px: px, ok: z, w: w, h: h))
        let (b0, tot0, rng0) = try bands458c8(px: px, ok: z)
        f.replaceSubrange(31..<61, with: b0)
        f[61] = tot0
        f[171] = rng0
        f.replaceSubrange(62..<78, with: try hue4666c(px: px, ok: z, hi: hi, lo: lo))
        f.replaceSubrange(78..<84, with: try lin47130(px: px, ok: z, pas: 0))

        let (m, hi1, lo1) = try mask4379c(px: px)
        let (a1, _, _) = try stats43c0c(px: px, ok: m, pas: 1)
        f.replaceSubrange(84..<103, with: a1)
        f[103] = neigh44a1c(ok: m, w: w, h: h)
        f.replaceSubrange(104..<109, with: try center44b54(px: px, ok: m, pas: 1, w: w, h: h))
        f.replaceSubrange(109..<117, with: grid44f88(px: px, ok: m, w: w, h: h))
        let (b1, tot1, rng1) = try bands458c8(px: px, ok: m)
        f.replaceSubrange(117..<147, with: b1)
        f[147] = tot1
        f[172] = rng1
        f.replaceSubrange(148..<164, with: try hue4666c(px: px, ok: m, hi: hi1, lo: lo1))
        f.replaceSubrange(164..<171, with: try lin47130(px: px, ok: m, pas: 1))
        return f
    }

    package static func applies(px: [FrontierPx], words: [Int64]?) throws -> Bool {
        guard let w = words, w.count >= 3 && w[0] != 0 && w[1] != 0 && w[2] != 0 else {
            return false
        }
        guard let (hi, lo) = try FrontierAnalysis.statsPts(px: px, sel: { _ in true }) else {
            throw FrontierError.invalidDimensions("uo_prior: empty lattice")
        }
        let r = (hi[0] - lo[0]) + (hi[1] - lo[1]) + (hi[2] - lo[2])
        let m = (try FrontierAnalysis.fdiv(abs(r), 3)) * (r >= 0 ? 1 : -1)
        return 102 < m && m < 921
    }

    @inline(__always)
    private static func remEuclid4096(_ v: Int64) -> Int {
        let r = Int(v % 4096)
        return r < 0 ? r + 4096 : r
    }

    package static func grayBalance(
        f: FrontierFuji,
        net: Net,
        px: [FrontierPx],
        dims: (Int64, Int64),
        words: [Int64]?,
        feTab: [Int64]
    ) throws -> [Int64] {
        guard try applies(px: px, words: words) else {
            return [-512, -512, -512]
        }
        let wd = words!
        guard feTab.count == 3 * 4096 else {
            throw FrontierError.invalidDimensions("fe_tab must be 3x4096")
        }
        var prep = [FrontierPx]()
        prep.reserveCapacity(px.count)
        for p in px {
            var o = FrontierPx(0, 0, 0)
            for c in 0..<3 {
                let v = p[c]
                guard (-4096..<4096).contains(v) else {
                    throw FrontierError.invalidData("index \(v) is out of bounds for axis 0 with size 4096")
                }
                o[c] = feTab[c * 4096 + remEuclid4096(v)]
            }
            prep.append(o)
        }
        let n = Int64(px.count)
        var sm = FrontierPx(0, 0, 0)
        for p in px {
            sm[0] &+= p[0]; sm[1] &+= p[1]; sm[2] &+= p[2]
        }
        let mean = FrontierPx(
            try FrontierAnalysis.fdiv(sm[0], n),
            try FrontierAnalysis.fdiv(sm[1], n),
            try FrontierAnalysis.fdiv(sm[2], n)
        )
        let pdef = [f.p(0x38 / 2), f.p(0x3a / 2), f.p(0x3c / 2)]
        let tr = try forward(feat: try features(px: prep, w: dims.0, h: dims.1), net: net, words: [wd[0], wd[1], wd[2]], mean: mean, pdef: pdef)
        return [tr[0] - 512, tr[1] - 512, tr[2] - 512]
    }

    // ------------------------------------------------------------------ Session.uo_roll_prior / uo_prior
    package struct RollPrior: Equatable, Sendable {
        package var lat: [[FrontierPx]]
        package var t0: [[Int64]]
        package var t1: [[Int64]]
        package var words: [SIMD3<Int64>]
    }

    package static func rollPrior(
        f: FrontierFuji,
        premask: [Int64],
        lats: [[FrontierPx]],
        dims: [(Int64, Int64)],
        x: [Double],
        base: SIMD3<Int64>,
        workers: Int
    ) throws -> RollPrior {
        let n = lats.count
        guard dims.count == n else {
            throw FrontierError.invalidDimensions("uo_prior: lats and dims differ in length")
        }
        let (fm, fg) = try FrontierFit.feParams(x)
        let bs = (0..<n).map { ($0, $0 + 1) }
        let per = try FrontierBanding.parMap(bands: bs, workers: workers) { j, _ -> ([FrontierPx], SIMD3<Int64>, FrontierStats, FrontierStats) in
            let l = FrontierAnalysis.feApply(v: lats[j], m: fm, g: fg)
            let w = try FrontierUnderOver.exposureWords(px: l, base: base, dims: dims[j])
            let s0 = try FrontierAnalysis.statsPx(f: f, px: l, dims: dims[j])
            let s1 = try statsFromPx(f: f, premask: premask, px: l, dims: dims[j], words: [w[0], w[1], w[2]])
            return (l, w, s0, s1)
        }
        let lat = per.map { $0.0 }
        let words = per.map { $0.1 }
        let s0 = per.map { $0.2 }
        let s1 = per.map { $0.3 }
        let tabs = try FrontierBanding.parMap(bands: bs, workers: workers) { t, _ -> ([Int64], [Int64]) in
            let a = try FrontierAnalysis.rollFilmEnd(f: f, stats: s0, t: t).tabs
            let wt: FrontierPx? = words[t][1] != 0 ? words[t] : nil
            let b = try FrontierAnalysis.rollFilmEndWords(f: f, stats: s1, t: t, words: wt).tabs
            return (a, b)
        }
        return RollPrior(lat: lat, t0: tabs.map { $0.0 }, t1: tabs.map { $0.1 }, words: words)
    }

    package static func prior(
        f: FrontierFuji,
        premask: [Int64],
        net: Net,
        rp: RollPrior,
        dims: (Int64, Int64),
        m: Int,
        words: [Int64],
        tab: [Int64]
    ) throws -> ([Int64], [Int64], Int64, Int64) {
        guard m >= 0 && m < rp.words.count else {
            throw FrontierError.invalidDimensions("uo_prior: frame out of range")
        }
        let w = rp.words[m]
        let wArr = [w[0], w[1], w[2]]
        guard words == wArr else {
            throw FrontierError.invalidData("uo_prior: words \(words) differ from the roll's \(wArr)")
        }
        return try priorFrame(f: f, premask: premask, net: net, px: rp.lat[m], dims: dims, words: words, tab: tab, t0: rp.t0[m], t1: rp.t1[m])
    }

    package static func priorFrame(
        f: FrontierFuji,
        premask: [Int64],
        net: Net,
        px: [FrontierPx],
        dims: (Int64, Int64),
        words: [Int64],
        tab: [Int64],
        t0: [Int64],
        t1: [Int64]
    ) throws -> ([Int64], [Int64], Int64, Int64) {
        let ncol0 = try feAndMask(f: f, premask: premask, px: px, dims: dims, words: nil).ncol
        let ncol1 = try feAndMask(f: f, premask: premask, px: px, dims: dims, words: words).ncol
        guard tab.count == 3 * 4096 && t0.count == 3 * 4096 && t1.count == 3 * 4096 else {
            throw FrontierError.invalidDimensions("uo_prior: tables must be 3x4096")
        }
        let tab1: [Int64]
        if tab == t0 {
            tab1 = t1
        } else {
            var arr = [Int64](repeating: 0, count: 3 * 4096)
            for i in 0..<(3 * 4096) {
                arr[i] = FrontierAnalysis.clampi(tab[i] + t1[i] - t0[i], 0, 4095)
            }
            tab1 = arr
        }
        let gb = try grayBalance(f: f, net: net, px: px, dims: dims, words: words, feTab: tab1)
        return (tab1, gb, ncol0, ncol1)
    }

    /// `Session.uo_base`'s codes: `round(bd * codes_per_d)` (half to even), `nil` when a code is outside its window.
    package static func baseCodes(
        bd: [Double],
        codesPerD: Double,
        windows: [(Int64, Int64)]
    ) -> [Int64]? {
        guard bd.count >= 3 && windows.count >= 3 else { return nil }
        var c = [Int64](repeating: 0, count: 3)
        for k in 0..<3 {
            let v = (bd[k] * codesPerD).rounded(.toNearestOrEven)
            guard v.isFinite && !(v < -9223372036854775808.0) && v < 9223372036854775808.0 else {
                return nil
            }
            c[k] = Int64(v)
        }
        if (0..<3).allSatisfy({ windows[$0].0 <= c[$0] && c[$0] <= windows[$0].1 }) {
            return c
        }
        return nil
    }
}
