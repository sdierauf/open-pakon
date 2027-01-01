import Foundation

/// The class stage's integer part (`FDIA 0x2ec88`) and upstream struct (`class_stage.rs`).
package enum FrontierClassStage {
    package struct Cls2ec88: Equatable, Sendable {
        package var a5: [[Int64]]
        package var s73c: Int64
        package var s740: Int64
        package var s744: Int64
        package var s748: Int64
        package var s74c: Int64
        package var w7a220: Int64
        package var flag: Int64
        package var n: Int64

        package init(
            a5: [[Int64]],
            s73c: Int64,
            s740: Int64,
            s744: Int64,
            s748: Int64,
            s74c: Int64,
            w7a220: Int64,
            flag: Int64,
            n: Int64
        ) {
            self.a5 = a5
            self.s73c = s73c
            self.s740 = s740
            self.s744 = s744
            self.s748 = s748
            self.s74c = s74c
            self.w7a220 = w7a220
            self.flag = flag
            self.n = n
        }
    }

    package struct ClassMaps: Equatable, Sendable {
        package var n: UInt8
        package var scores: [Int64]
        package var cls: [UInt8]

        package init(n: UInt8, scores: [Int64], cls: [UInt8]) {
            self.n = n
            self.scores = scores
            self.cls = cls
        }
    }

    @inline(__always)
    private static func divEuclid(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        let r = a % b
        if r < 0 { return b > 0 ? q - 1 : q + 1 }
        return q
    }

    /// `cls_port.class_stage_2ec88(cls, n, scores, lum, ninv)`: `nil` when `n == 0`.
    package static func classStage2ec88(
        cls: [UInt8],
        n: Int,
        scores: [Int64],
        lum: [Int64],
        ninv: Int64
    ) throws -> Cls2ec88? {
        if n == 0 { return nil }
        guard lum.count == cls.count else {
            throw FrontierError.invalidDimensions("lum has \(lum.count) values, cls \(cls.count)")
        }
        guard scores.count >= n else {
            throw FrontierError.invalidDimensions("\(scores.count) scores for \(n) classes")
        }
        let bigN = Int64(cls.count) - ninv
        let maxClsPlus1 = cls.map { Int($0) + 1 }.max() ?? 0
        let nb = max(101, maxClsPlus1)
        guard n + 1 <= nb else {
            throw FrontierError.invalidData("class \(n) is outside the bincount (length \(nb))")
        }
        var cc = [Int64](repeating: 0, count: nb)
        var ss = [Int64](repeating: 0, count: nb)
        var mn: Int64 = 0xFFFF
        var mx: Int64 = 0
        var any = false
        for i in 0..<cls.count {
            let c = cls[i]
            if c == 0 { continue }
            cc[Int(c)] += 1
            ss[Int(c)] += lum[i]
            if !any {
                mn = lum[i]
                mx = lum[i]
                any = true
            } else {
                mn = min(mn, lum[i])
                mx = max(mx, lum[i])
            }
        }
        let thr = try FrontierAnalysis.cdiv(mn + mx, 2)
        var cc2 = [Int64](repeating: 0, count: nb)
        var ss2 = [Int64](repeating: 0, count: nb)
        for i in 0..<cls.count {
            let c = cls[i]
            if c != 0 && lum[i] >= thr {
                cc2[Int(c)] += 1
                ss2[Int(c)] += lum[i]
            }
        }
        var mean1 = [Int64]()
        var mean2 = [Int64]()
        mean1.reserveCapacity(n)
        mean2.reserveCapacity(n)
        for k in 0..<n {
            let c = cc[k + 1] & 0xFFFF
            mean1.append(c != 0 ? try FrontierAnalysis.cdiv(ss[k + 1], c) : 0)
            mean2.append(cc2[k + 1] != 0 ? try FrontierAnalysis.cdiv(ss2[k + 1], cc2[k + 1]) : 0)
        }
        var mxc = max(0, (0..<n).map { cc[$0 + 1] }.max() ?? 0)
        let lim = try FrontierAnalysis.cdiv(3 * bigN, 100)
        if mxc > lim { mxc = lim }

        var s30: Int64 = 0, s38: Int64 = 0, s2c: Int64 = 0, s34: Int64 = 0
        var s40: Int64 = 0, s48: Int64 = 0, s3c: Int64 = 0, s44: Int64 = 0
        var a5 = [[Int64]]()
        a5.reserveCapacity(n)
        for k in 0..<n {
            let c = cc[k + 1]
            let score = scores[k] & 0xFFFF
            let share = bigN != 0 ? try FrontierAnalysis.cdiv(c * 1000, bigN) : 0
            let ax = min(score, 100)
            var w: Int64
            if ax >= 20 {
                w = (try FrontierAnalysis.ftol(((Double(ax) / 2.0) * 15.0) / 40.0 + 6.25)) & 0xFFFF
                let cn2 = cc2[k + 1]
                s30 += c * w
                s38 += w * cn2
                s2c += w * (mean1[k] * c)
                s34 += w * (mean2[k] * cn2)
                s40 += c
                s48 += cn2
                s3c += mean1[k] * c
                s44 += mean2[k] * cn2
            } else {
                w = 0
            }
            if c != 0 {
                var q = try FrontierAnalysis.cdiv(100 * mxc, c)
                if q < 100 { q = 100 }
                w = (try FrontierAnalysis.cdiv(w * q, 100)) & 0xFFFF
                if w >= 100 { w = 100 }
            }
            a5.append([Int64(k + 1), c, score, w, share])
        }
        let a: Int64 = a5.reduce(0) { $0 + $1[1] * $1[2] }
        let b: Int64 = (0..<n).reduce(0) { $0 + mean1[$1] * a5[$1][1] * a5[$1][2] }
        let w7a220 = a != 0 ? try FrontierAnalysis.cdiv(b, a) : 0
        let s740 = s30 != 0 ? try FrontierAnalysis.cdiv(s2c, s30) : 0
        let s748 = s38 != 0 ? try FrontierAnalysis.cdiv(s34, s38) : 0
        let s73c = s40 != 0 ? try FrontierAnalysis.cdiv(s3c, s40) : 0
        let s744 = s48 != 0 ? try FrontierAnalysis.cdiv(s44, s48) : 0
        let flag: Int64 = a5.contains { $0[3] != 0 } ? 1 : 0
        return Cls2ec88(a5: a5, s73c: s73c, s740: s740, s744: s744, s748: s748, s74c: thr, w7a220: w7a220, flag: flag, n: bigN)
    }

    package static func upstreamForFrame(
        imgS: [UInt16],
        w: Int,
        h: Int,
        post: [UInt16],
        pw: Int,
        ph: Int,
        pixS: [FrontierPx],
        lw: Int64,
        lh: Int64,
        pixLum: [FrontierPx]?,
        tbl: [Int16],
        par: [UInt8]
    ) throws -> (FrontierUpstream, ClassMaps) {
        let (n, scores, cls) = try FrontierClassOwn.classMapsOwn(imgS: imgS, w: w, h: h, post: post, pw: pw, ph: ph, tbl: tbl, par: par)
        let cm = ClassMaps(n: n, scores: scores, cls: cls)
        let (u, _) = try upstreamFromClasses(pixS: pixS, pixLum: pixLum, w: lw, h: lh, n: Int(cm.n), scores: cm.scores, cls: cm.cls)
        return (u, cm)
    }

    package static func upstreamFromClasses(
        pixS: [FrontierPx],
        pixLum: [FrontierPx]?,
        w: Int64,
        h: Int64,
        n: Int,
        scores: [Int64],
        cls: [UInt8]
    ) throws -> (FrontierUpstream, Cls2ec88?) {
        let (valid, wflag, ninv) = try FrontierAnalysis.dmask(pix: pixS, w: w, h: h, cls: n != 0 ? cls : nil)
        let lp = pixLum ?? pixS
        let lum = lp.map { divEuclid($0[0] + $0[1] + $0[2], 3) }
        let r = n != 0 ? try classStage2ec88(cls: cls, n: n, scores: scores, lum: lum, ninv: ninv) : nil
        let cl: FrontierClassU
        if let r {
            cl = FrontierClassU(
                cls: cls,
                clsw: r.a5.map { ($0[0], $0[3]) },
                usecls: true,
                nclsAny: true,
                s73c: r.s73c,
                s740: r.s740,
                s744: r.s744,
                s748: r.s748
            )
        } else {
            cl = FrontierClassU(cls: [UInt8](repeating: 0, count: Int(w * h)))
        }
        return (FrontierUpstream(valid: valid, wflag: wflag, zmap: nil, cl: cl, b: 0), r)
    }
}
