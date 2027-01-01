import Foundation

package typealias FrontierRect = [Int64] // 5 elements: [cx, cy, w, h, weight]

package final class FrontierClsData: Sendable {
    package let f: FrontierFuji
    package let tbl36054: [Int16]
    package let par: [UInt8]
    package let tbl: [Int16]

    package init(
        negaRefFull: [UInt8],
        negaAe: [UInt8],
        tbl36054: [UInt8],
        par: [UInt8],
        tbl: [UInt8]
    ) throws {
        self.f = try FrontierFuji(negaRef: negaRefFull, negaAe: negaAe)
        self.tbl36054 = try Self.words16(tbl36054, what: "tbl_36054")
        self.par = par
        self.tbl = try Self.words16(tbl, what: "tbl")
    }

    private static func words16(_ b: [UInt8], what: String) throws -> [Int16] {
        guard b.count == 8192 else {
            throw FrontierError.invalidData("\(what) has \(b.count) bytes, needs 8192")
        }
        var out = [Int16](repeating: 0, count: 4096)
        for i in 0..<4096 {
            let u = UInt16(b[2 * i]) | (UInt16(b[2 * i + 1]) << 8)
            out[i] = Int16(bitPattern: u)
        }
        return out
    }
}

/// The class stage for frames with face rectangles (`face_path.rs`).
package enum FrontierFacePath {
    package struct ClassWeights: Equatable, Sendable {
        package var a5: [[Int64]]
        package var s740: Int64
        package var s748: Int64
        package var b: Int64

        package init(a5: [[Int64]], s740: Int64, s748: Int64, b: Int64) {
            self.a5 = a5
            self.s740 = s740
            self.s748 = s748
            self.b = b
        }
    }

    package struct ClsFrame: Equatable, Sendable {
        package var off: Double
        package var ml: Int64
        package var d: Int64
        package var est: Int64
        package var nClasses: Int64

        package init(off: Double, ml: Int64, d: Int64, est: Int64, nClasses: Int64) {
            self.off = off
            self.ml = ml
            self.d = d
            self.est = est
            self.nClasses = nClasses
        }
    }

    package struct ClsRoll: Equatable, Sendable {
        package var frames: [ClsFrame]
        package var tabs: [[Int64]]
        package var contrast: [(Int64, Double, Double)]?

        package init(frames: [ClsFrame], tabs: [[Int64]], contrast: [(Int64, Double, Double)]?) {
            self.frames = frames
            self.tabs = tabs
            self.contrast = contrast
        }

        package static func == (lhs: ClsRoll, rhs: ClsRoll) -> Bool {
            guard lhs.frames == rhs.frames && lhs.tabs == rhs.tabs else { return false }
            switch (lhs.contrast, rhs.contrast) {
            case (nil, nil): return true
            case let (.some(a), .some(b)):
                return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 && $0.2 == $1.2 }
            default: return false
            }
        }
    }

    @inline(__always)
    private static func divEuclid(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        let r = a % b
        if r < 0 { return b > 0 ? q - 1 : q + 1 }
        return q
    }

    /// `face_path.paint(recs, w, h)`
    package static func paint(recs: [FrontierRect], w: Int, h: Int) throws -> [UInt8] {
        guard w > 0 && h > 0 else {
            throw FrontierError.invalidDimensions("empty map \(w)x\(h)")
        }
        guard recs.count <= 255 else {
            throw FrontierError.invalidData("\(recs.count) rectangles: class \(recs.count) does not fit uint8")
        }
        let wi = Int64(w)
        let hi = Int64(h)
        var m = [UInt8](repeating: 0, count: w * h)
        for (i, r) in recs.enumerated() {
            guard r.count >= 4 else {
                throw FrontierError.invalidData("rect must have at least 4 elements")
            }
            let cx = r[0], cy = r[1], rw = r[2], rh = r[3]
            let (x0raw, o1) = cx.subtractingReportingOverflow(try FrontierAnalysis.cdiv(rw, 2))
            let (y0raw, o2) = cy.subtractingReportingOverflow(try FrontierAnalysis.cdiv(rh, 2))
            if o1 || o2 { throw FrontierError.runtimeError("rectangle overflow") }
            let x0 = FrontierAnalysis.clampi(x0raw, 0, wi - 1)
            let y0 = FrontierAnalysis.clampi(y0raw, 0, hi - 1)
            let (x1raw, o3) = x0.addingReportingOverflow(rw)
            let (y1raw, o4) = y0.addingReportingOverflow(rh)
            if o3 || o4 { throw FrontierError.runtimeError("rectangle overflow") }
            let x1 = FrontierAnalysis.clampi(x1raw - 1, 0, wi - 1)
            let y1 = FrontierAnalysis.clampi(y1raw - 1, 0, hi - 1)
            let label = UInt8(i + 1)
            if y0 <= y1 && x0 <= x1 {
                for y in Int(y0)...Int(y1) {
                    let row = y * w
                    for x in Int(x0)...Int(x1) {
                        m[row + x] = label
                    }
                }
            }
        }
        return m
    }

    /// `face_path.label_filter(full, chroma, lum)`
    package static func labelFilter(
        full: [UInt8],
        chroma: [Int64],
        lum: [Int64],
        tbl: [Int16]
    ) throws -> ([UInt8], Int64) {
        let n = full.count
        guard chroma.count == 3 * n && lum.count == 3 * n else {
            throw FrontierError.invalidDimensions("label_filter: images do not match the map")
        }
        guard tbl.count == 4096 else {
            throw FrontierError.invalidData("label_filter: tbl must have 4096 words")
        }
        var out = [UInt8](repeating: 0, count: n)
        var cnt: Int64 = 0
        var sm: Int64 = 0
        for i in 0..<n {
            let base = 3 * i
            let c1 = (chroma[base] - chroma[base + 1]) / 4 + 25
            let c2 = (chroma[base + 2] - chroma[base + 1]) / 4 + 31
            let hit = (0..<64).contains(c1) && (0..<64).contains(c2) && tbl[Int((c2 << 6) + c1)] >= 2
            if hit && full[i] != 0 {
                out[i] = full[i]
                cnt += 1
                sm += try FrontierAnalysis.fdiv(lum[base] + lum[base + 1] + lum[base + 2], 3)
            }
        }
        return (out, cnt != 0 ? try FrontierAnalysis.cdiv(sm, cnt) : 0)
    }

    /// `face_path.class_weights(cls, n, scores, lum, ninv)` (`0x2f450`)
    package static func classWeights(
        cls: [UInt8],
        n: Int,
        scores: [Int64],
        lum: [Int64],
        ninv: Int64
    ) throws -> ClassWeights {
        guard lum.count == cls.count else {
            throw FrontierError.invalidDimensions("lum has \(lum.count) values, cls \(cls.count)")
        }
        guard scores.count >= n else {
            throw FrontierError.invalidDimensions("\(scores.count) scores for \(n) classes")
        }
        let p0 = Int64(cls.count)
        let bigN = p0 - ninv
        let maxNz = cls.filter { $0 != 0 }.map { Int($0) + 1 }.max() ?? 0
        let nb = max(101, maxNz)
        guard n + 1 <= nb else {
            throw FrontierError.invalidData("class \(n) is outside the bincount (length \(nb))")
        }
        var cc = [Int64](repeating: 0, count: nb)
        var ss = [Int64](repeating: 0, count: nb)
        for i in 0..<cls.count {
            let c = cls[i]
            if c != 0 {
                cc[Int(c)] += 1
                ss[Int(c)] += lum[i]
            }
        }
        let limit = Int64(1) << 53
        if ss.contains(where: { abs($0) >= limit }) {
            throw FrontierError.invalidData("luminance sum beyond float64's exact integers")
        }
        var mean = [Int64]()
        mean.reserveCapacity(n)
        for k in 0..<n {
            mean.append(cc[k + 1] != 0 ? try FrontierAnalysis.cdiv(ss[k + 1], cc[k + 1]) : 0)
        }
        let mx = max(0, (0..<n).map { cc[$0 + 1] }.max() ?? 0)
        var a = try FrontierAnalysis.ftol(0.03 * Double(bigN))
        var b = try FrontierAnalysis.ftol(0.0005 * Double(p0))
        if b < 4 { b = 4 }
        if a >= mx { a = mx }
        var a5 = [[Int64]]()
        a5.reserveCapacity(n)
        var sumcnt: Int64 = 0
        var summean: Int64 = 0
        for k in 0..<n {
            let c = cc[k + 1]
            let score = scores[k] & 0xFFFF
            let share = bigN != 0 ? try FrontierAnalysis.cdiv(1000 * c, bigN) : 0
            let di = min(try FrontierAnalysis.cdiv(score, 3) & 0xFFFF, 100)
            var w: Int64
            if n == 1 {
                w = di
                sumcnt = c
                summean = mean[k] * c
                if c < b || di == 0 {
                    w = 0
                    summean = 0
                }
            } else if c < b || di == 0 {
                w = 0
            } else {
                sumcnt += c
                var q = c != 0 ? try FrontierAnalysis.cdiv(100 * a, c) : 100
                if q < 100 { q = 100 }
                w = min(try FrontierAnalysis.cdiv(di * q, 100) & 0xFFFF, 100)
                summean += mean[k] * c
            }
            a5.append([Int64(k + 1), c, score, w, share])
        }
        let s = sumcnt != 0 ? try FrontierAnalysis.cdiv(summean, sumcnt) : 0
        let bb: Int64 = a5.contains { $0[3] != 0 } ? 1 : 0
        return ClassWeights(a5: a5, s740: s, s748: s, b: bb)
    }

    /// `class_stage.chroma_image(post, tab_final, stat)`
    package static func chromaImage(
        post: [UInt16],
        tab: [Int64],
        px: [FrontierPx]
    ) throws -> (chroma: [Int64], lum: [Int64]) {
        guard tab.count == 3 * 4096 else {
            throw FrontierError.invalidDimensions("chroma_image: table must be 3x4096")
        }
        guard !px.isEmpty else {
            throw FrontierError.invalidDimensions("chroma_image: empty lattice")
        }
        guard post.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("chroma_image: image is not (h, w, 3)")
        }
        let np = Int64(px.count)
        var out = [Int64](repeating: 0, count: post.count)
        var qq = [Int64](repeating: 0, count: post.count)
        for c in 0..<3 {
            let sumC = px.reduce(Int64(0)) { $0 + $1[c] }
            let m = try FrontierAnalysis.fdiv(sumC, np)
            let base = c * 4096
            let gDbl = (Double((tab[base + 3000] - tab[base + 1000]) * 1024) / 2000.0).rounded(.toNearestOrEven)
            let g = try FrontierAnalysis.ftol(gDbl)
            guard (0..<4096).contains(m) else {
                throw FrontierError.invalidData("chroma_image: lattice mean \(m) outside the table")
            }
            let off = (tab[base + Int(m)] - 512) - (try FrontierAnalysis.fdiv(m * g, 1024))
            for i in stride(from: c, to: post.count, by: 3) {
                let q = FrontierAnalysis.clampi((try FrontierAnalysis.fdiv(Int64(post[i]) * g, 1024)) + off, 0, 4095)
                qq[i] = q
                out[i] = FrontierAnalysis.clampi(((q * 800) >> 10) - 103, 0, 1023)
            }
        }
        return (out, qq)
    }

    /// `class_stage.upstream_face`
    package static func upstreamFace(
        recs: [FrontierRect],
        w: Int,
        h: Int,
        pixS: [FrontierPx],
        lw: Int64,
        lh: Int64,
        chroma: [Int64],
        lum: [Int64],
        tbl: [Int16]
    ) throws -> (FrontierUpstream, ClassWeights) {
        let full0 = try paint(recs: recs, w: w, h: h)
        let (full, s73) = try labelFilter(full: full0, chroma: chroma, lum: lum, tbl: tbl)
        let lat = try FrontierUnits.lattice(h: Int64(h), w: Int64(w), pct: 5)
        var cls = [UInt8]()
        cls.reserveCapacity(lat.ys.count)
        for idx in 0..<lat.ys.count {
            let y = lat.ys[idx]
            let x = lat.xs[idx]
            guard y >= 0 && x >= 0 && Int(y) < h && Int(x) < w else {
                throw FrontierError.invalidDimensions("lattice point \(y),\(x) outside")
            }
            cls.append(full[Int(y) * w + Int(x)])
        }
        let (valid, wflag, ninv) = try FrontierAnalysis.dmask(pix: pixS, w: lw, h: lh, cls: cls)
        let lp = pixS.map { divEuclid($0[0] + $0[1] + $0[2], 3) }
        let scores = recs.map { $0[4] }
        let r = try classWeights(cls: cls, n: recs.count, scores: scores, lum: lp, ninv: ninv)
        let cl = FrontierClassU(
            cls: cls,
            clsw: r.a5.map { ($0[0], $0[3]) },
            usecls: true,
            nclsAny: true,
            s73c: s73,
            s740: r.s740,
            s744: s73,
            s748: r.s748
        )
        return (FrontierUpstream(valid: valid, wflag: wflag, zmap: nil, cl: cl, b: r.b), r)
    }

    /// `pipeline_cls.analyse_roll(frames_post, params, faces, win)` with `uo_tables / uo_words None`.
    package static func analyseRoll(
        d: FrontierClsData,
        posts: [FrontierPostView],
        records: [[FrontierRect]]? = nil,
        tabs: [[Int64]]? = nil,
        gain: Double = 1.0,
        off: Double = 0.0,
        b: Int = 3,
        workers: Int
    ) throws -> ClsRoll {
        try analyseRoll(
            d: d,
            ims: posts,
            faces: records,
            tabs: tabs,
            densS: gain,
            densBeta: off,
            win: b,
            workers: workers
        )
    }

    /// `pipeline_cls.analyse_roll(frames_post, params, faces, win)` with `uo_tables / uo_words None`.
    package static func analyseRoll(
        d: FrontierClsData,
        ims: [FrontierPost],
        faces: [[FrontierRect]]?,
        tabs: [[Int64]]?,
        densS: Double,
        densBeta: Double,
        win: Int,
        workers: Int
    ) throws -> ClsRoll {
        let n = ims.count
        guard n > 0 else {
            throw FrontierError.invalidDimensions("empty roll")
        }
        if let faces, faces.count != n {
            throw FrontierError.invalidDimensions("faces: one list per frame")
        }
        if let tabs, tabs.count != n || tabs.contains(where: { $0.count != 3 * 4096 }) {
            throw FrontierError.invalidDimensions("tabs: one 3x4096 table per frame")
        }
        let bs = (0..<n).map { ($0, $0 + 1) }
        let lat = try FrontierBanding.parMap(bands: bs, workers: workers) { j, _ in
            let (px, lw, lh) = try FrontierUoComp.postLattice(ims[j])
            let st = try FrontierAnalysis.statsPx(f: d.f, px: px, dims: (lw, lh))
            return (st, lw, lh)
        }
        let dims = lat.map { ($0.1, $0.2) }
        let stats = lat.map { $0.0 }
        let resolvedTabs: [[Int64]]
        let contrast: [(Int64, Double, Double)]?
        if let t = tabs {
            resolvedTabs = t
            contrast = nil
        } else {
            let t = try FrontierBanding.parMap(bands: bs, workers: workers) { j, _ in
                try FrontierAnalysis.rollFilmEnd(f: d.f, stats: stats, t: j).tabs
            }
            let c = try FrontierAnalysis.rollContrast(f: d.f, stats: stats, tabs: t, dims: dims)
            resolvedTabs = t
            contrast = c
        }
        let per = try FrontierBanding.parMap(bands: bs, workers: workers) { j, _ -> (Int64, Int64, Int64, Int64) in
            let p = ims[j]
            let (lw, lh) = dims[j]
            let px = stats[j].px
            let q = try FrontierUoComp.mapShift(tabs: resolvedTabs[j], sub512: true)
            let pixS = try FrontierAnalysis.mapQ(q, px)
            let recs: [FrontierRect] = faces?[j] ?? []
            let tbl = n >= 13 ? d.tbl : d.tbl36054
            let u: FrontierUpstream
            let nc: Int64
            if !recs.isEmpty {
                let (cimg, qimg) = try chromaImage(post: p.img, tab: resolvedTabs[j], px: px)
                let (uFace, _) = try upstreamFace(recs: recs, w: p.w, h: p.h, pixS: pixS, lw: lw, lh: lh, chroma: cimg, lum: qimg, tbl: tbl)
                u = uFace
                nc = Int64(recs.count)
            } else {
                let imgS = try FrontierUoComp.mapImage(q: q, img: p.img)
                let (uCls, cm) = try FrontierClassStage.upstreamForFrame(
                    imgS: imgS,
                    w: p.w,
                    h: p.h,
                    post: p.img,
                    pw: p.w,
                    ph: p.h,
                    pixS: pixS,
                    lw: lw,
                    lh: lh,
                    pixLum: nil,
                    tbl: tbl,
                    par: d.par
                )
                u = uCls
                nc = Int64(cm.n)
            }
            let r = try FrontierAnalysis.estimateFromImage(f: d.f, pxU: px, q: q, u: u, w: lw, h: lh, baseWords: nil)
            return (512 - r.density - r.ml, r.ml, r.est, nc)
        }
        let dd = per.map { $0.0 }
        let bl = try FrontierAnalysis.blend(dd, try FrontierAnalysis.blendWeights(f: d.f, stats: stats, win: win))
        var off: [Double] = (0..<n).map { Double(512 - per[$0].1 - bl[$0]) }
        if densS != 1.0 {
            off = (0..<n).map { off[$0] + (1.0 - densS) * ((474.0 - Double(per[$0].1)) - off[$0]) }
        }
        if densBeta != 0.0 {
            let mean = FrontierPivot.pairwiseSum({ off[$0] }, lo: 0, n: n) / Double(n)
            off = off.map { $0 + densBeta * (mean - $0) }
        }
        let frames = (0..<n).map { ClsFrame(off: off[$0], ml: per[$0].1, d: per[$0].0, est: per[$0].2, nClasses: per[$0].3) }
        return ClsRoll(frames: frames, tabs: resolvedTabs, contrast: contrast)
    }
}
