import Foundation

package enum FrontierHtBlock {
    package struct Info: Equatable, Sendable {
        package var hi: Int64
        package var lo: Int64
        package var d1: Double
        package var e: Double
        package var t: [Int64]
        package var hlSh: (Double, Double)?

        package init(hi: Int64, lo: Int64, d1: Double, e: Double, t: [Int64], hlSh: (Double, Double)? = nil) {
            self.hi = hi
            self.lo = lo
            self.d1 = d1
            self.e = e
            self.t = t
            self.hlSh = hlSh
        }

        package static func == (lhs: Info, rhs: Info) -> Bool {
            lhs.hi == rhs.hi
                && lhs.lo == rhs.lo
                && lhs.d1 == rhs.d1
                && lhs.e == rhs.e
                && lhs.t == rhs.t
                && lhs.hlSh?.0 == rhs.hlSh?.0
                && lhs.hlSh?.1 == rhs.hlSh?.1
        }
    }

    package struct Mode1Info: Equatable, Sendable {
        package var a: Double
        package var b: Double
        package var c: Double
        package var d: Double
        package var e: Double
        package var f: Double
        package var g: Double
        package var k: Double
        package var gg: Double
        package var kk: Double
        package var ihi: Int64
        package var ilo: Int64
        package var hi: Int64
        package var lo: Int64
        package var bright: Double
        package var dark: Double
        package var hl: Double
        package var sh: Double

        package init(
            a: Double, b: Double, c: Double, d: Double, e: Double, f: Double,
            g: Double, k: Double, gg: Double, kk: Double,
            ihi: Int64, ilo: Int64, hi: Int64, lo: Int64,
            bright: Double, dark: Double, hl: Double, sh: Double
        ) {
            self.a = a; self.b = b; self.c = c; self.d = d; self.e = e; self.f = f
            self.g = g; self.k = k; self.gg = gg; self.kk = kk
            self.ihi = ihi; self.ilo = ilo; self.hi = hi; self.lo = lo
            self.bright = bright; self.dark = dark; self.hl = hl; self.sh = sh
        }
    }

    @inline(__always)
    private static func w16(_ tbl: [UInt8], _ off: Int) throws -> Int64 {
        guard off >= 0, off + 2 <= tbl.count else {
            throw FrontierError.invalidData(String(format: "ht: table too short for offset 0x%x", off))
        }
        let u = UInt16(tbl[off]) | (UInt16(tbl[off + 1]) << 8)
        return Int64(Int16(bitPattern: u))
    }

    private static func curveAt(_ tbl: [UInt8], _ start: Int) throws -> [Int64] {
        guard start >= 0, start + 2048 <= tbl.count else {
            throw FrontierError.invalidData("ht: table too short for the curve")
        }
        var out = [Int64]()
        out.reserveCapacity(1024)
        for i in 0..<1024 {
            let off = start + i * 2
            let u = UInt16(tbl[off]) | (UInt16(tbl[off + 1]) << 8)
            out.append(Int64(Int16(bitPattern: u)))
        }
        return out
    }

    @inline(__always)
    private static func floorDiv12(_ s: Int64) -> Int {
        let q = s / 12
        let r = s % 12
        let d = (r < 0) ? (q - 1) : q
        return Int(min(max(d, 0), 255))
    }

    package static func histogram<T: BinaryInteger>(_ htin: [T]) throws -> [Int64] {
        guard htin.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("ht: image must be n*3")
        }
        var h = [Int64](repeating: 0, count: 256)
        let n = htin.count / 3
        htin.withUnsafeBufferPointer { buf in
            h.withUnsafeMutableBufferPointer { hb in
                guard let sp = buf.baseAddress, let hp = hb.baseAddress else { return }
                for i in 0..<n {
                    let b = i * 3
                    let s = Int64(sp[b]) + Int64(sp[b + 1]) + Int64(sp[b + 2])
                    hp[floorDiv12(s)] += 1
                }
            }
        }
        for i in 0..<256 {
            h[i] &= 0xffff
        }
        return h
    }

    package static func tails(_ h: [Int64]) -> (hi: Int64, lo: Int64)? {
        guard h.count == 256 else { return nil }
        let t = h.reduce(0, +) / 100
        var cum: Int64 = 0
        var hi: Int64?
        for i in stride(from: 255, through: 0, by: -1) {
            cum += h[i]
            if cum > t {
                hi = Int64(i) << 2
                break
            }
        }
        cum = 0
        var lo: Int64?
        for i in 0..<256 {
            cum += h[i]
            if cum > t {
                lo = Int64(i) * 4
                break
            }
        }
        guard let hiVal = hi, let loVal = lo else { return nil }
        return (hiVal, loVal)
    }

    package static func monotonePost(_ ta: [Int64]) throws -> [Int64] {
        guard ta.count == 1024 else {
            throw FrontierError.invalidData("monotone_post: TA must have 1024 entries, got \(ta.count)")
        }
        var y = [Int64](repeating: 0, count: 1024)
        for i in 0..<1024 {
            y[i] = 4 * Int64(i) + ta[i]
        }
        for j in stride(from: 511, through: 0, by: -1) {
            y[j] = min(y[j], y[j + 1])
        }
        for j in 513..<1024 {
            y[j] = max(y[j], y[j - 1])
        }
        return (0..<1024).map { i in
            min(max(y[i] - 4 * Int64(i), -1024), 1024)
        }
    }

    @inline(__always)
    private static func clip(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        Double.minimum(Double.maximum(v, lo), hi)
    }

    @inline(__always)
    private static func truncToInt64Clamped(_ v: Double, _ lo: Int64, _ hi: Int64) -> Int64 {
        if v.isNaN { return 0 }
        let t = v.rounded(.towardZero)
        if t <= Double(lo) { return lo }
        if t >= Double(hi) { return hi }
        return Int64(t)
    }

    package static func make<T: BinaryInteger>(
        _ htin: [T],
        tbl: [UInt8],
        p: Double,
        par6: Double,
        par8: Double,
        force: Bool
    ) throws -> (active: Bool, ta: [Int64], info: Info)? {
        let t0 = try w16(tbl, 0x90)
        let t2 = try w16(tbl, 0x94)
        let t1 = try w16(tbl, 0x92)
        let t3 = try w16(tbl, 0x96)
        let curve = try curveAt(tbl, 0x98).map { Double($0) }
        guard let (hi, lo) = tails(try histogram(htin)) else { return nil }
        let d1 = (Double(hi) + p) - Double(t1)
        let e = Double(t0 - lo) - p
        let active = d1 > Double(t3) || e > Double(t2) || force
        var info = Info(hi: hi, lo: lo, d1: d1, e: e, t: [t0, t1, t2, t3], hlSh: nil)
        if !active {
            return (false, [Int64](repeating: 0, count: 1024), info)
        }
        let ihi = Int(truncToInt64Clamped(Double(hi) + p, 0, 1023))
        let ilo = Int(truncToInt64Clamped(Double(lo) + p, 0, 1023))
        func slope(_ tt: Int64, _ i: Int) -> Double {
            let num = Double(tt - Int64(i)) * 100.0
            if curve[i] != 0.0 {
                return num / (curve[i] * 0.25)
            } else {
                let signSource = Double(tt - Int64(i))
                return copysign(Double.infinity, signSource)
            }
        }
        let g = clip(slope(t1, ihi), 0.0, 100.0)
        let hl = clip(g + par6, 0.0, 150.0)
        let k = clip(slope(t0, ilo), 0.0, 100.0)
        let sh = clip(k + par8, 0.0, 180.0)
        info.hlSh = (hl, sh)
        let n = 0x1df
        var ta = [Int64](repeating: 0, count: 1024)
        for i in 0..<1024 {
            if i < n {
                ta[i] = truncToInt64Clamped((curve[i] * sh) * 0.01, 0, 973)
            } else {
                ta[i] = truncToInt64Clamped((curve[i] * hl) * 0.01, -973, 0)
            }
        }
        return (true, try monotonePost(ta), info)
    }

    @inline(__always)
    private static func xclip(_ v: Double, _ lo: Double, _ hi: Double) -> Double {
        if v < lo { return lo }
        if hi < v { return hi }
        return v
    }

    @inline(__always)
    private static func xdiv(_ a: Double, _ b: Double) -> Double {
        if b == 0.0 {
            if a == 0.0 { return .nan }
            return copysign(Double.infinity, a)
        }
        return a / b
    }

    package static func mode1<T: BinaryInteger>(
        _ htin: [T],
        tbl: [UInt8],
        p: Double,
        par6: Int64,
        par8: Int64,
        post: Bool
    ) throws -> (ta: [Int64], info: Mode1Info)? {
        let h = try histogram(htin)
        let tot = h.reduce(0, +)
        guard let (hi, lo) = tails(h) else { return nil }
        func share(_ n: Int64) -> Double {
            tot > 0 ? Double(n * 100) / Double(tot) : 0.0
        }
        let bright = share(h[152..<256].reduce(0, +))
        let dark = share(h[0..<99].reduce(0, +))
        var pv = [Double]()
        pv.reserveCapacity(12)
        for i in 0..<12 {
            pv.append(Double(try w16(tbl, 0x94a0 - 0x7c00 + 2 * i)))
        }
        let a0 = pv[0], a2 = pv[1], a4 = pv[2], a6 = pv[3]
        let a8 = pv[4], aa = pv[5], ac = pv[6], ae = pv[7]
        let b0 = pv[8], b2 = pv[9], b4 = pv[10], b6 = pv[11]
        func term(_ a: Double, _ c: Double, _ b: Double, _ x: Double) -> Double {
            xclip(xdiv((a - x) * b, a - c), 0.0, b)
        }
        let ta_ = term(a0, a2, b0, bright)
        let tb_ = term(a4, a6, b2, dark)
        if ta_.isNaN || tb_.isNaN { return nil }
        let cc = xclip(ta_ + tb_, 0.0, 120.0)
        let dd = term(ac, ae, b6, dark)
        let ee = term(a8, aa, b4, bright)
        if dd.isNaN || ee.isNaN { return nil }
        let ff = xclip(dd + ee, 0.0, 120.0)
        let ihi = truncToInt64Clamped(Double(hi) + p, 0, 1023)
        let ilo = truncToInt64Clamped(Double(lo) + p, 0, 1023)
        let curve = try curveAt(tbl, 0x8498 - 0x7c00)
        let t1 = try w16(tbl, 0x92)
        let t0 = try w16(tbl, 0x90)
        let g = xclip(xdiv(Double(t1 - ihi) * 100.0, Double(curve[Int(ihi)]) / 4.0), -120.0, 100.0)
        let k = xclip(xdiv(Double(t0 - ilo) * 100.0, Double(curve[Int(ilo)]) / 4.0), -120.0, 100.0)
        if g.isNaN || k.isNaN { return nil }
        let gg = xclip(g + cc, 0.0, 130.0)
        let kk = xclip(k + ff, 0.0, 130.0)
        func st(_ v: Double, _ s: Int64) -> Double {
            xclip(v * ((Double(s) + 100.0) / 100.0), 0.0, 150.0)
        }
        let hl = st(gg, par6)
        let sh = st(kk, par8)
        let cf = curve.map { Double($0) }
        var t = [Int64](repeating: 0, count: 1024)
        for i in 0..<1024 {
            if i < 512 {
                t[i] = truncToInt64Clamped((cf[i] * sh) * 0.01, 0, 732)
            } else {
                t[i] = truncToInt64Clamped((cf[i] * hl) * 0.01, -1050, 0)
            }
        }
        let out = post ? try monotonePost(t) : t
        let info = Mode1Info(
            a: ta_, b: tb_, c: cc, d: dd, e: ee, f: ff, g: g, k: k, gg: gg, kk: kk,
            ihi: ihi, ilo: ilo, hi: hi, lo: lo, bright: bright, dark: dark, hl: hl, sh: sh
        )
        return (out, info)
    }

    package static func manualTable(curve: [Int64], a: Int64, b: Int64) throws -> [Int64]? {
        if a == 0 && b == 0 {
            return nil
        }
        guard curve.count == 1024 else {
            throw FrontierError.invalidData("manual_ht_table: curve must have 1024 entries")
        }
        let fb = -Double(b) / 50.0
        let fa = -Double(a) / 50.0
        return (0..<1024).map { i in
            truncToInt64Clamped(Double(curve[i]) * (i < 512 ? fb : fa), -819, 819)
        }
    }

    package static func htTa(ana: [Int32], ch: FrontierChainParams, tbl: [UInt8], p: Double) throws -> [Int64]? {
        let x10 = try FrontierChain.chainCodes(ana, params: ch)
        return try make(x10, tbl: tbl, p: p, par6: 0.0, par8: 0.0, force: true)?.ta
    }

    package static func pOf(_ dc: [Double]) -> Double {
        guard dc.count >= 3 else { return 0.0 }
        if dc[0] == 0.0 && dc[1] == 0.0 && dc[2] == 0.0 {
            return 0.0
        }
        return 0.875 * ((dc[0] + dc[1]) + dc[2]) / 3.0
    }
}
