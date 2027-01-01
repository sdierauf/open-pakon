import Foundation

package typealias FrontierPostView = FrontierPost
package typealias FrontierUoFrame = FrontierUoComp.UoFrame

package struct FrontierPost: Sendable {
    package var img: [UInt16]
    package var w: Int
    package var h: Int

    package init(img: [UInt16], w: Int, h: Int) {
        self.img = img
        self.w = w
        self.h = h
    }

    package init(img: [UInt16], h: Int, w: Int) {
        self.img = img
        self.w = w
        self.h = h
    }
}

package final class FrontierUoData: Sendable {
    package let f: FrontierFuji
    package let premask: [Int64]
    package let net: FrontierUoPrior.Net
    package let uo: FrontierUnderOver.Static
    package let tbl: [Int16]
    package let par: [UInt8]

    package init(
        negaRefFull: [UInt8],
        negaAe: [UInt8],
        negaAwb: [UInt8],
        tbl: [UInt8],
        par: [UInt8]
    ) throws {
        guard tbl.count == 8192 else {
            throw FrontierError.invalidData("tbl_36054 has \(tbl.count) bytes, needs 8192")
        }
        self.f = try FrontierFuji(negaRef: negaRefFull, negaAe: negaAe)
        self.premask = try FrontierUoPrior.premaskTable(negaRef: negaRefFull)
        self.net = try FrontierUoPrior.Net(negaAwb)
        self.uo = try FrontierUnderOver.Static(negaRef: negaRefFull)
        var t = [Int16](repeating: 0, count: 4096)
        for i in 0..<4096 {
            let u = UInt16(tbl[2 * i]) | (UInt16(tbl[2 * i + 1]) << 8)
            t[i] = Int16(bitPattern: u)
        }
        self.tbl = t
        self.par = par
    }
}

package struct FrontierOnePass: Equatable, Sendable {
    package var sBright: Double
    package var sDark: Double
    package var beta: Double
    package var densBias: Double

    package init(sBright: Double, sDark: Double, beta: Double, densBias: Double) {
        self.sBright = sBright
        self.sDark = sDark
        self.beta = beta
        self.densBias = densBias
    }
}

/// UNDER_OVER compensation glue & roll compensation (`uo_comp.rs`).
package enum FrontierUoComp {
    package struct UoComp: Equatable, Sendable {
        package var off: Double
        package var coff: Double
        package var g: Double
        package var dDelta: Double

        package init(off: Double, coff: Double, g: Double, dDelta: Double) {
            self.off = off
            self.coff = coff
            self.g = g
            self.dDelta = dDelta
        }
    }

    package struct UoFrame: Equatable, Sendable {
        package var words: [Int64]
        package var t: [Int64]
        package var tab1: [Int64]
        package var gb: [Int64]
        package var comp: UoComp

        package init(words: [Int64], t: [Int64], tab1: [Int64], gb: [Int64], comp: UoComp) {
            self.words = words
            self.t = t
            self.tab1 = tab1
            self.gb = gb
            self.comp = comp
        }
    }

    private static func chk(_ t: [Int64], _ what: String) throws {
        guard t.count == 3 * 4096 else {
            throw FrontierError.invalidDimensions("\(what) must be 3x4096, has \(t.count) values")
        }
    }

    package static func mapShift(tabs: [Int64], sub512: Bool) throws -> [Int64] {
        try chk(tabs, "tables")
        let d: Int64 = sub512 ? 512 : 0
        return tabs.map { FrontierAnalysis.clampi($0 - d, 0, 4095) }
    }

    package static func lut2(t: [Int64], q: [Int64]) throws -> [Int64] {
        try chk(t, "UNDER_OVER table")
        try chk(q, "tables")
        var out = [Int64](repeating: 0, count: 3 * 4096)
        for c in 0..<3 {
            let cOff = c * 4096
            for x in 0..<4096 {
                let v = q[cOff + x]
                guard (0...4095).contains(v) else {
                    throw FrontierError.invalidData("table value \(v) outside 0..4095")
                }
                out[cOff + x] = t[cOff + Int(v)]
            }
        }
        return out
    }

    package static func mapShiftWithUo(tabs: [Int64], uo: [Int64]) throws -> [Int64] {
        try mapShift(tabs: try lut2(t: uo, q: try mapShift(tabs: tabs, sub512: true)), sub512: false)
    }

    package static func contrastFrom(
        f: FrontierFuji,
        px: [FrontierPx],
        ncol: Int64,
        dims: (Int64, Int64),
        q: [Int64]
    ) throws -> (Int64, Double, Double) {
        let pxS = try FrontierAnalysis.mapQ(q, px)
        let c = try FrontierAnalysis.contrastC(f: f, pxS: pxS, ncol: ncol, dims: dims)
        return (c, Double(c) / 1000.0, Double((1000 - c) * 512) / 1000.0)
    }

    package static func glue(
        ffOff: Double,
        dDelta: Double,
        ffG: Double,
        ffCoff: Double,
        g0: Double,
        g1: Double,
        x21: Double,
        x22: Double,
        cap: Double?
    ) -> (Double, Double, Double) {
        let off = ffOff + dDelta
        if g1 == g0 { return (off, ffCoff, ffG) }
        var g = 1.0 + x21 * (g1 - 1.0)
        if let c = cap, g > c { g = c }
        return (off, (1.0 - g) * (512.0 + x22), g)
    }

    package static func uoMaps(
        tab: [Int64],
        tab1: [Int64],
        gb: [Int64],
        t: [Int64]
    ) throws -> (ms0: [Int64], ms1c: [Int64], ms1: [Int64]) {
        try chk(tab1, "tab1")
        let ms0 = try mapShift(tabs: tab, sub512: true)
        var q1 = [Int64](repeating: 0, count: 3 * 4096)
        for i in 0..<(3 * 4096) {
            q1[i] = FrontierAnalysis.clampi(tab1[i] + gb[i / 4096], 0, 4095)
        }
        let ms1c = try mapShift(tabs: q1, sub512: false)
        let ms1 = try mapShift(tabs: try lut2(t: t, q: q1), sub512: false)
        return (ms0, ms1c, ms1)
    }

    package static func uoComp(
        f: FrontierFuji,
        lat: [FrontierPx],
        dims: (Int64, Int64),
        ncol0: Int64,
        ncol1: Int64,
        tab: [Int64],
        tab1: [Int64],
        gb: [Int64],
        t: [Int64],
        ffOff: Double,
        ffCoff: Double,
        ffG: Double,
        dDelta: Double,
        x21: Double,
        x22: Double,
        cap: Double?
    ) throws -> UoComp {
        let (ms0, ms1c, _) = try uoMaps(tab: tab, tab1: tab1, gb: gb, t: t)
        let (_, g0, _) = try contrastFrom(f: f, px: lat, ncol: ncol0, dims: dims, q: ms0)
        let (_, g1, _) = try contrastFrom(f: f, px: lat, ncol: ncol1, dims: dims, q: ms1c)
        let (off, coff, g) = glue(ffOff: ffOff, dDelta: dDelta, ffG: ffG, ffCoff: ffCoff, g0: g0, g1: g1, x21: x21, x22: x22, cap: cap)
        return UoComp(off: off, coff: coff, g: g, dDelta: dDelta)
    }

    package static func postLattice(_ p: FrontierPost) throws -> (px: [FrontierPx], lw: Int64, lh: Int64) {
        guard p.w >= 0 && p.h >= 0 && p.img.count == p.w * p.h * 3 else {
            throw FrontierError.invalidDimensions("post image size")
        }
        let l = try FrontierUnits.lattice(h: Int64(p.h), w: Int64(p.w), pct: 5)
        var px = [FrontierPx]()
        px.reserveCapacity(l.ys.count)
        try p.img.withUnsafeBufferPointer { buf in
            for idx in 0..<l.ys.count {
                let y = l.ys[idx]
                let x = l.xs[idx]
                guard y >= 0 && x >= 0 && Int(y) < p.h && Int(x) < p.w else {
                    throw FrontierError.invalidDimensions("lattice point \(y),\(x) outside")
                }
                let o = (Int(y) * p.w + Int(x)) * 3
                px.append(FrontierPx(Int64(buf[o]), Int64(buf[o + 1]), Int64(buf[o + 2])))
            }
        }
        return (px, l.shape.1, l.shape.0)
    }

    package static func mapImage(q: [Int64], img: [UInt16]) throws -> [UInt16] {
        guard q.count == 3 * 4096 else {
            throw FrontierError.invalidDimensions("MapShift table must be 3x4096")
        }
        var out = [UInt16](repeating: 0, count: img.count)
        try img.withUnsafeBufferPointer { srcBuf in
            try q.withUnsafeBufferPointer { qBuf in
                try out.withUnsafeMutableBufferPointer { dstBuf in
                    for i in 0..<srcBuf.count {
                        let v = srcBuf[i]
                        guard v <= 4095 else {
                            throw FrontierError.invalidData("post code \(v) outside 0..4095")
                        }
                        let r = qBuf[(i % 3) * 4096 + Int(v)]
                        guard (0...65535).contains(r) else {
                            throw FrontierError.invalidData("mapped value outside u16")
                        }
                        dstBuf[i] = UInt16(r)
                    }
                }
            }
        }
        return out
    }

    package static func dens(
        d: FrontierUoData,
        p: FrontierPost,
        ms: [Int64],
        msc: [Int64],
        bw: [Int64]?,
        recs: [FrontierRect]?,
        tab0: [Int64]?
    ) throws -> FrontierEst {
        let (imPx, lw, lh) = try postLattice(p)
        let imgC = try mapImage(q: msc, img: p.img)
        let pixC = try FrontierAnalysis.mapQ(msc, imPx)
        let u: FrontierUpstream
        if let r = recs, !r.isEmpty {
            let chroma: [Int64]
            let lum: [Int64]
            if let t0 = tab0 {
                (chroma, lum) = try FrontierFacePath.chromaImage(post: p.img, tab: t0, px: imPx)
            } else {
                let imgU = try mapImage(q: ms, img: p.img)
                chroma = imgC.map { FrontierAnalysis.clampi(((Int64($0) * 800) >> 10) - 103, 0, 1023) }
                lum = imgU.map { Int64($0) }
            }
            u = try FrontierFacePath.upstreamFace(recs: r, w: p.w, h: p.h, pixS: pixC, lw: lw, lh: lh, chroma: chroma, lum: lum, tbl: d.tbl).0
        } else {
            let pixL = try FrontierAnalysis.mapQ(ms, imPx)
            u = try FrontierClassStage.upstreamForFrame(
                imgS: imgC,
                w: p.w,
                h: p.h,
                post: p.img,
                pw: p.w,
                ph: p.h,
                pixS: pixC,
                lw: lw,
                lh: lh,
                pixLum: pixL,
                tbl: d.tbl,
                par: d.par
            ).0
        }
        return try FrontierAnalysis.estimateFromImage(f: d.f, pxU: imPx, q: ms, u: u, w: lw, h: lh, baseWords: bw)
    }

    package static func uoTableFor(d: FrontierUoData, words: SIMD3<Int64>, u: Int64, o: Int64) throws -> [Int64] {
        let t = try FrontierUnderOver.table(
            s: d.uo,
            words: words,
            under: try FrontierUnderOver.uoVal(u),
            over: try FrontierUnderOver.uoVal(o),
            level: 0
        )
        return t.flatMap { $0 }
    }

    package static func uoRollDens(
        d: FrontierUoData,
        rp: FrontierUoPrior.RollPrior,
        dims: [(Int64, Int64)],
        posts: [FrontierPost],
        u: Int64,
        o: Int64,
        workers: Int,
        faces: [[FrontierRect]]?
    ) throws -> [Double] {
        try uoRollDensBase(d: d, rp: rp, dims: dims, posts: posts, u: u, o: o, useBaseWords: false, workers: workers, faces: faces)
    }

    package static func uoRollDensBase(
        d: FrontierUoData,
        rp: FrontierUoPrior.RollPrior,
        dims: [(Int64, Int64)],
        posts: [FrontierPost],
        u: Int64,
        o: Int64,
        useBaseWords: Bool,
        workers: Int,
        faces: [[FrontierRect]]?
    ) throws -> [Double] {
        let n = rp.lat.count
        guard dims.count == n && posts.count == n && rp.t0.count == n && rp.t1.count == n && rp.words.count == n else {
            throw FrontierError.invalidDimensions("uo_roll_dens: inputs differ in length")
        }
        let bs = (0..<n).map { ($0, $0 + 1) }
        let lutOn = u > 0 || o > 0
        let per = try FrontierBanding.parMap(bands: bs, workers: workers) { j, _ -> (Int64, Int64, Int64, Int64, FrontierStats, FrontierStats) in
            let wj = [rp.words[j][0], rp.words[j][1], rp.words[j][2]]
            let gb = try FrontierUoPrior.grayBalance(f: d.f, net: d.net, px: rp.lat[j], dims: dims[j], words: wj, feTab: rp.t1[j])
            let t1 = rp.t1[j]
            guard t1.count == 3 * 4096 else {
                throw FrontierError.invalidDimensions("tabs1 must be 3x4096")
            }
            var q1 = [Int64](repeating: 0, count: 3 * 4096)
            for i in 0..<(3 * 4096) {
                q1[i] = FrontierAnalysis.clampi(t1[i] + gb[i / 4096], 0, 4095)
            }
            let frec = faces?[j]
            let ms0 = try mapShift(tabs: rp.t0[j], sub512: true)
            let r0 = try dens(d: d, p: posts[j], ms: ms0, msc: ms0, bw: nil, recs: frec, tab0: rp.t0[j])
            let msc = try mapShift(tabs: q1, sub512: false)
            let ms: [Int64]
            if lutOn {
                let t = try uoTableFor(d: d, words: rp.words[j], u: u, o: o)
                ms = try mapShift(tabs: try lut2(t: t, q: q1), sub512: false)
            } else {
                ms = msc
            }
            let bw: [Int64]? = useBaseWords ? wj : nil
            let r = try dens(d: d, p: posts[j], ms: ms, msc: msc, bw: bw, recs: frec, tab0: nil)
            let s0 = try FrontierAnalysis.statsPx(f: d.f, px: rp.lat[j], dims: dims[j])
            let s1 = try FrontierUoPrior.statsFromPx(f: d.f, premask: d.premask, px: rp.lat[j], dims: dims[j], words: wj)
            return (512 - r0.density - r0.ml, r0.ml, 512 - r.density - r.ml, r.ml, s0, s1)
        }
        let dd0 = per.map { $0.0 }
        let ml0 = per.map { $0.1 }
        let dd = per.map { $0.2 }
        let ml = per.map { $0.3 }
        let s0 = per.map { $0.4 }
        let s1 = per.map { $0.5 }
        let b0 = try FrontierAnalysis.blend(dd0, try FrontierAnalysis.blendWeights(f: d.f, stats: s0, win: 3))
        let b1 = try FrontierAnalysis.blend(dd, try FrontierAnalysis.blendWeights(f: d.f, stats: s1, win: 3))
        return (0..<n).map { Double(512 - ml[$0] - b1[$0]) - Double(512 - ml0[$0] - b0[$0]) }
    }

    package static func uoCompFrame(
        d: FrontierUoData,
        lat: [FrontierPx],
        dims: (Int64, Int64),
        ff: FrontierFrameFinal,
        words: [Int64],
        l: [FrontierPx],
        t0: [Int64],
        t1: [Int64],
        t: [Int64],
        post: FrontierPost,
        dRoll: Double?,
        x21: Double,
        x22: Double,
        cap: Double?,
        recs: [FrontierRect]?
    ) throws -> (UoComp, [Int64], [Int64]) {
        let (tab1, gb, ncol0, ncol1) = try FrontierUoPrior.priorFrame(
            f: d.f,
            premask: d.premask,
            net: d.net,
            px: l,
            dims: dims,
            words: words,
            tab: ff.tab,
            t0: t0,
            t1: t1
        )
        let dDelta: Double
        if let v = dRoll {
            dDelta = v
        } else {
            let (ms0, ms1c, ms1) = try uoMaps(tab: ff.tab, tab1: tab1, gb: gb, t: t)
            let a = try dens(d: d, p: post, ms: ms1, msc: ms1c, bw: words, recs: recs, tab0: nil).density
            let b = try dens(d: d, p: post, ms: ms0, msc: ms0, bw: nil, recs: recs, tab0: ff.tab).density
            dDelta = Double(a - b)
        }
        let r = try uoComp(
            f: d.f,
            lat: lat,
            dims: dims,
            ncol0: ncol0,
            ncol1: ncol1,
            tab: ff.tab,
            tab1: tab1,
            gb: gb,
            t: t,
            ffOff: ff.off,
            ffCoff: ff.coff,
            ffG: ff.g,
            dDelta: dDelta,
            x21: x21,
            x22: x22,
            cap: cap
        )
        return (r, tab1, gb)
    }

    package static func rollUoComp(
        d: FrontierUoData,
        lats: [[FrontierPx]],
        dims: [(Int64, Int64)],
        posts: [FrontierPost],
        x: [Double],
        base: [Int64],
        ff: [FrontierFrameFinal],
        u: Int64,
        o: Int64,
        cap: Double?,
        workers: Int,
        faces: [[FrontierRect]]?
    ) throws -> [UoFrame?] {
        guard base.count >= 3 else {
            throw FrontierError.invalidDimensions("base must have 3 elements")
        }
        return try rollUoComp(
            d: d,
            lats: lats,
            dims: dims,
            posts: posts,
            x: x,
            base: SIMD3<Int64>(base[0], base[1], base[2]),
            ff: ff,
            u: u,
            o: o,
            cap: cap,
            workers: workers,
            faces: faces
        )
    }

    package static func rollUoComp(
        d: FrontierUoData,
        lats: [[FrontierPx]],
        dims: [(Int64, Int64)],
        posts: [FrontierPost],
        x: [Double],
        base: SIMD3<Int64>,
        ff: [FrontierFrameFinal],
        u: Int64,
        o: Int64,
        cap: Double?,
        workers: Int,
        faces: [[FrontierRect]]?
    ) throws -> [UoFrame?] {
        let n = lats.count
        guard dims.count == n && posts.count == n && ff.count == n else {
            throw FrontierError.invalidDimensions("roll_uo_comp: inputs differ in length")
        }
        guard x.count >= 23 else {
            throw FrontierError.invalidDimensions("roll_uo_comp: x needs 23 values")
        }
        let rp = try FrontierUoPrior.rollPrior(f: d.f, premask: d.premask, lats: lats, dims: dims, x: x, base: base, workers: workers)
        let any = rp.words.contains { $0[1] != 0 }
        let rd = (n > 1 && any) ? try uoRollDens(d: d, rp: rp, dims: dims, posts: posts, u: u, o: o, workers: workers, faces: faces) : nil
        let bs = (0..<n).map { ($0, $0 + 1) }
        return try FrontierBanding.parMap(bands: bs, workers: workers) { m, _ in
            let w = rp.words[m]
            if w[1] == 0 { return nil }
            let t = try uoTableFor(d: d, words: w, u: u, o: o)
            let frec = faces?[m]
            let wArr = [w[0], w[1], w[2]]
            let (comp, tab1, gb) = try uoCompFrame(
                d: d,
                lat: lats[m],
                dims: dims[m],
                ff: ff[m],
                words: wArr,
                l: rp.lat[m],
                t0: rp.t0[m],
                t1: rp.t1[m],
                t: t,
                post: posts[m],
                dRoll: rd?[m],
                x21: x[21],
                x22: x[22],
                cap: cap,
                recs: frec
            )
            return UoFrame(words: wArr, t: t, tab1: tab1, gb: gb, comp: comp)
        }
    }

    package static func rollBaseComp(
        d: FrontierUoData,
        lats: [[FrontierPx]],
        dims: [(Int64, Int64)],
        posts: [FrontierPost],
        x: [Double],
        base: [Int64],
        ff: [FrontierFrameFinal],
        u: Int64,
        o: Int64,
        cap: Double?,
        workers: Int,
        faces: [[FrontierRect]]?
    ) throws -> [UoFrame?] {
        guard base.count >= 3 else {
            throw FrontierError.invalidDimensions("base must have 3 elements")
        }
        return try rollBaseComp(
            d: d,
            lats: lats,
            dims: dims,
            posts: posts,
            x: x,
            base: SIMD3<Int64>(base[0], base[1], base[2]),
            ff: ff,
            u: u,
            o: o,
            cap: cap,
            workers: workers,
            faces: faces
        )
    }

    package static func rollBaseComp(
        d: FrontierUoData,
        lats: [[FrontierPx]],
        dims: [(Int64, Int64)],
        posts: [FrontierPost],
        x: [Double],
        base: SIMD3<Int64>,
        ff: [FrontierFrameFinal],
        u: Int64,
        o: Int64,
        cap: Double?,
        workers: Int,
        faces: [[FrontierRect]]?
    ) throws -> [UoFrame?] {
        let n = lats.count
        guard dims.count == n && posts.count == n && ff.count == n else {
            throw FrontierError.invalidDimensions("roll_base_comp: inputs differ in length")
        }
        guard x.count >= 23 else {
            throw FrontierError.invalidDimensions("roll_base_comp: x needs 23 values")
        }
        let rp = try FrontierUoPrior.rollPrior(f: d.f, premask: d.premask, lats: lats, dims: dims, x: x, base: base, workers: workers)
        let any = rp.words.contains { $0[1] != 0 }
        let rd = (n > 1 && any) ? try uoRollDensBase(d: d, rp: rp, dims: dims, posts: posts, u: u, o: o, useBaseWords: true, workers: workers, faces: faces) : nil
        let lutOn = u > 0 || o > 0
        let tId: [Int64] = lutOn ? [] : (0..<3).flatMap { _ in (0..<Int64(4096)) }
        let bs = (0..<n).map { ($0, $0 + 1) }
        return try FrontierBanding.parMap(bands: bs, workers: workers) { m, _ in
            let w = rp.words[m]
            if w[1] == 0 { return nil }
            let tUse = lutOn ? try uoTableFor(d: d, words: w, u: u, o: o) : tId
            let frec = faces?[m]
            let wArr = [w[0], w[1], w[2]]
            let (comp, tab1, gb) = try uoCompFrame(
                d: d,
                lat: lats[m],
                dims: dims[m],
                ff: ff[m],
                words: wArr,
                l: rp.lat[m],
                t0: rp.t0[m],
                t1: rp.t1[m],
                t: tUse,
                post: posts[m],
                dRoll: rd?[m],
                x21: x[21],
                x22: x[22],
                cap: cap,
                recs: frec
            )
            return UoFrame(words: wArr, t: lutOn ? tUse : [], tab1: tab1, gb: gb, comp: comp)
        }
    }

    package static func onePassOffs(ml1: [Double], b1: [Double], op: FrontierOnePass) throws -> [Double] {
        guard ml1.count == b1.count && !ml1.isEmpty else {
            throw FrontierError.invalidDimensions("one_pass_offs: ml1 and b1 differ in length or are empty")
        }
        let n = ml1.count
        var off: [Double] = (0..<n).map { i in
            let ob = 512.0 - ml1[i] - b1[i] + op.densBias
            let k = 474.0 - ml1[i] - ob
            return ob + (1.0 - (k >= 0.0 ? op.sDark : op.sBright)) * k
        }
        if op.beta != 0.0 && n > 1 {
            let mean = FrontierPivot.pairwiseSum({ off[$0] }, lo: 0, n: n) / Double(n)
            off = off.map { $0 + op.beta * (mean - $0) }
        }
        return off
    }

    package static func uoRollDensParts(
        d: FrontierUoData,
        rp: FrontierUoPrior.RollPrior,
        dims: [(Int64, Int64)],
        posts: [FrontierPost],
        u: Int64,
        o: Int64,
        useBaseWords: Bool,
        workers: Int,
        faces: [[FrontierRect]]?
    ) throws -> ([Double], [Double]) {
        let n = rp.lat.count
        guard dims.count == n && posts.count == n && rp.t0.count == n && rp.t1.count == n && rp.words.count == n else {
            throw FrontierError.invalidDimensions("uo_roll_dens_parts: inputs differ in length")
        }
        let bs = (0..<n).map { ($0, $0 + 1) }
        let lutOn = u > 0 || o > 0
        let per = try FrontierBanding.parMap(bands: bs, workers: workers) { j, _ -> (Int64, Int64, FrontierStats) in
            let wj = [rp.words[j][0], rp.words[j][1], rp.words[j][2]]
            let gb = try FrontierUoPrior.grayBalance(f: d.f, net: d.net, px: rp.lat[j], dims: dims[j], words: wj, feTab: rp.t1[j])
            let t1 = rp.t1[j]
            guard t1.count == 3 * 4096 else {
                throw FrontierError.invalidDimensions("tabs1 must be 3x4096")
            }
            var q1 = [Int64](repeating: 0, count: 3 * 4096)
            for i in 0..<(3 * 4096) {
                q1[i] = FrontierAnalysis.clampi(t1[i] + gb[i / 4096], 0, 4095)
            }
            let frec = faces?[j]
            let msc = try mapShift(tabs: q1, sub512: false)
            let ms: [Int64]
            if lutOn {
                ms = try mapShift(tabs: try lut2(t: try uoTableFor(d: d, words: rp.words[j], u: u, o: o), q: q1), sub512: false)
            } else {
                ms = msc
            }
            let bw: [Int64]? = useBaseWords ? wj : nil
            let r = try dens(d: d, p: posts[j], ms: ms, msc: msc, bw: bw, recs: frec, tab0: nil)
            let s1 = try FrontierUoPrior.statsFromPx(f: d.f, premask: d.premask, px: rp.lat[j], dims: dims[j], words: wj)
            return (512 - r.density - r.ml, r.ml, s1)
        }
        let dd = per.map { $0.0 }
        let ml = per.map { $0.1 }
        let s1 = per.map { $0.2 }
        let b1 = try FrontierAnalysis.blend(dd, try FrontierAnalysis.blendWeights(f: d.f, stats: s1, win: 3))
        return (ml.map { Double($0) }, b1.map { Double($0) })
    }

    package static func rollBaseCompOne(
        d: FrontierUoData,
        lats: [[FrontierPx]],
        dims: [(Int64, Int64)],
        posts: [FrontierPost],
        x: [Double],
        base: [Int64],
        ff: [FrontierFrameFinal],
        u: Int64,
        o: Int64,
        cap: Double?,
        onePass op: FrontierOnePass,
        baseMode useBw: Bool,
        workers: Int,
        faces: [[FrontierRect]]?
    ) throws -> [UoFrame?] {
        guard base.count >= 3 else {
            throw FrontierError.invalidDimensions("base must have 3 elements")
        }
        return try rollBaseCompOne(
            d: d,
            lats: lats,
            dims: dims,
            posts: posts,
            x: x,
            base: SIMD3<Int64>(base[0], base[1], base[2]),
            ff: ff,
            u: u,
            o: o,
            cap: cap,
            op: op,
            useBw: useBw,
            workers: workers,
            faces: faces
        )
    }

    package static func rollBaseCompOne(
        d: FrontierUoData,
        lats: [[FrontierPx]],
        dims: [(Int64, Int64)],
        posts: [FrontierPost],
        x: [Double],
        base: SIMD3<Int64>,
        ff: [FrontierFrameFinal],
        u: Int64,
        o: Int64,
        cap: Double?,
        op: FrontierOnePass,
        useBw: Bool,
        workers: Int,
        faces: [[FrontierRect]]?
    ) throws -> [UoFrame?] {
        let n = lats.count
        guard dims.count == n && posts.count == n && ff.count == n else {
            throw FrontierError.invalidDimensions("roll_base_comp_one: inputs differ in length")
        }
        guard x.count >= 23 else {
            throw FrontierError.invalidDimensions("roll_base_comp_one: x needs 23 values")
        }
        let rp = try FrontierUoPrior.rollPrior(f: d.f, premask: d.premask, lats: lats, dims: dims, x: x, base: base, workers: workers)
        let any = rp.words.contains { $0[1] != 0 }
        let offs: [Double]?
        if n > 1 && any {
            let (ml1, b1) = try uoRollDensParts(d: d, rp: rp, dims: dims, posts: posts, u: u, o: o, useBaseWords: useBw, workers: workers, faces: faces)
            offs = try onePassOffs(ml1: ml1, b1: b1, op: op)
        } else {
            offs = nil
        }
        let lutOn = u > 0 || o > 0
        let tId: [Int64] = lutOn ? [] : (0..<3).flatMap { _ in (0..<Int64(4096)) }
        let bs = (0..<n).map { ($0, $0 + 1) }
        return try FrontierBanding.parMap(bands: bs, workers: workers) { m, _ in
            let w = rp.words[m]
            if w[1] == 0 { return nil }
            let tUse = lutOn ? try uoTableFor(d: d, words: w, u: u, o: o) : tId
            let frec = faces?[m]
            let wArr = [w[0], w[1], w[2]]
            let (tab1, gb, ncol0, ncol1) = try FrontierUoPrior.priorFrame(
                f: d.f,
                premask: d.premask,
                net: d.net,
                px: rp.lat[m],
                dims: dims[m],
                words: wArr,
                tab: ff[m].tab,
                t0: rp.t0[m],
                t1: rp.t1[m]
            )
            let off: Double
            if let offs {
                off = offs[m]
            } else {
                let (_, ms1c, ms1) = try uoMaps(tab: ff[m].tab, tab1: tab1, gb: gb, t: tUse)
                let r = try dens(d: d, p: posts[m], ms: ms1, msc: ms1c, bw: useBw ? wArr : nil, recs: frec, tab0: nil)
                off = try onePassOffs(ml1: [Double(r.ml)], b1: [Double(512 - r.density - r.ml)], op: op)[0]
            }
            var comp = try uoComp(
                f: d.f,
                lat: lats[m],
                dims: dims[m],
                ncol0: ncol0,
                ncol1: ncol1,
                tab: ff[m].tab,
                tab1: tab1,
                gb: gb,
                t: tUse,
                ffOff: ff[m].off,
                ffCoff: ff[m].coff,
                ffG: ff[m].g,
                dDelta: off - ff[m].off,
                x21: x[21],
                x22: x[22],
                cap: cap
            )
            comp.off = off
            return UoFrame(words: wArr, t: lutOn ? tUse : [], tab1: tab1, gb: gb, comp: comp)
        }
    }
}
