import Foundation

public struct PSI24Tables {
    public let cmm: Table3D
    public let cmmLin: Table3D
    public let cmm8: Table3D
    public let cmm8Lin: Table3D
    public let packed8: [UInt8] // 4 bytes per node: [r, g, b, cliffBits]
}

public enum PSI24 {
    public static let gammaCap: Double = 2.0
    public static let contrastPivotSrgb: Float = 118.0
    private static let cliffSkip: Float = 0.5

    private static let u8ToF64: [Double] = (0..<256).map { Double(Float($0) / 255.0) }

    public static let tables: PSI24Tables = {
        do {
            let u16Bytes = try PakonImageResources.loadData("cmm65.u16")
            let u8Bytes = try PakonImageResources.loadData("cmm65_u8.u8")
            let cmm = try Table3D.fromU16LE(n: 65, bytes: u16Bytes)
            let cmmLin = linearWithCliff(cmm)
            let cliffW = cliffWeights(cmm)
            let cmm8 = try Table3D.fromU8(n: 65, bytes: u8Bytes)
            let linData = zip(cmm8.data, cmmLin.data).map { v, l in v > 0.0 ? srgbToLin(v) : min(l, 0.0) }
            let cmm8Lin = Table3D(n: 65, data: linData)
            var packed = [UInt8](repeating: 0, count: 65 * 65 * 65 * 4)
            u8Bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                for k in 0..<(65 * 65 * 65) {
                    var bits: UInt8 = 0
                    for c in 0..<3 where cliffW.data[3 * k + c] == 1.0 {
                        bits |= (1 << c)
                    }
                    packed[4 * k] = raw[3 * k]
                    packed[4 * k + 1] = raw[3 * k + 1]
                    packed[4 * k + 2] = raw[3 * k + 2]
                    packed[4 * k + 3] = bits
                }
            }
            return PSI24Tables(cmm: cmm, cmmLin: cmmLin, cmm8: cmm8, cmm8Lin: cmm8Lin, packed8: packed)
        } catch {
            fatalError("Failed to load CMM65 tables: \(error)")
        }
    }()

    @inline(__always)
    private static func srgbToLin(_ v: Float) -> Float {
        v <= 0.04045 ? (v / 12.92) : pow((v + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    private static func linToSrgb(_ v: Float) -> Float {
        v <= 0.0031308 ? (v * 12.92) : (1.055 * pow(v, 1.0 / 2.4) - 0.055)
    }

    private static func cliffWeights(_ t: Table3D) -> Table3D {
        let n = t.n
        @inline(__always) func idx(_ r: Int, _ g: Int, _ b: Int, _ c: Int) -> Int {
            3 * ((r * n + g) * n + b) + c
        }
        var data = [Float](repeating: 0, count: t.data.count)
        for r in 0..<n {
            for g in 0..<n {
                for b in 0..<n {
                    for c in 0..<3 where t.data[idx(r, g, b, c)] <= 0.0 {
                        data[idx(r, g, b, c)] = 1.0
                        for ax in 0..<3 {
                            for s in [-1, 1] {
                                var q = [r, g, b]
                                q[ax] += s
                                if q[ax] >= 0 && q[ax] < n {
                                    data[idx(q[0], q[1], q[2], c)] = 1.0
                                }
                            }
                        }
                    }
                }
            }
        }
        return Table3D(n: n, data: data)
    }

    private static func linearWithCliff(_ t: Table3D) -> Table3D {
        let n = t.n
        @inline(__always) func idx(_ r: Int, _ g: Int, _ b: Int, _ c: Int) -> Int {
            3 * ((r * n + g) * n + b) + c
        }
        var data = t.data.map(srgbToLin)
        for r in 0..<n {
            for g in 0..<n {
                for b in 0..<n {
                    for c in 0..<3 where t.data[idx(r, g, b, c)] <= 0.0 {
                        var sum: Float = 0
                        var cnt = 0
                        for ax in 0..<3 {
                            for s in [-1, 1] {
                                func at(_ k: Int) -> Int? {
                                    var q = [r, g, b]
                                    q[ax] += s * k
                                    guard q[ax] >= 0 && q[ax] < n else { return nil }
                                    return idx(q[0], q[1], q[2], c)
                                }
                                if let i1 = at(1), let i2 = at(2), t.data[i1] > 0.0 && t.data[i2] > 0.0 {
                                    sum += 2.0 * data[i1] - data[i2]
                                    cnt += 1
                                }
                            }
                        }
                        if cnt > 0 {
                            data[idx(r, g, b, c)] = min(sum / Float(cnt), 0.0)
                        }
                    }
                }
            }
        }
        return Table3D(n: n, data: data)
    }

    private struct Tetra {
        let n0: Int, n1: Int, n2: Int, n3: Int
        let w0: Double, w1: Double, w2: Double
    }

    @inline(__always)
    private static func makeTetra(n: Int, _ r01: Float, _ g01: Float, _ b01: Float) -> Tetra {
        let nf = Float(n - 1)
        let f0 = min(max(r01, 0), 1) * nf
        let f1 = min(max(g01, 0), 1) * nf
        let f2 = min(max(b01, 0), 1) * nf
        let i0 = min(Int(f0), n - 2)
        let i1 = min(Int(f1), n - 2)
        let i2 = min(Int(f2), n - 2)
        let fr = [Double(f0) - Double(i0), Double(f1) - Double(i1), Double(f2) - Double(i2)]
        var o0 = 0, o1 = 1, o2 = 2
        if !(fr[o0] >= fr[o1]) { swap(&o0, &o1) }
        if !(fr[o1] >= fr[o2]) { swap(&o1, &o2) }
        if !(fr[o0] >= fr[o1]) { swap(&o0, &o1) }
        let s0 = n * n, s1 = n, s2 = 1
        let strides = [s0, s1, s2]
        let n0 = (i0 * n + i1) * n + i2
        let n1 = n0 + strides[o0]
        let n2 = n1 + strides[o1]
        let n3 = n2 + strides[o2]
        return Tetra(n0: n0, n1: n1, n2: n2, n3: n3, w0: fr[o0], w1: fr[o1], w2: fr[o2])
    }

    @inline(__always)
    private static func evalTable(_ tt: Tetra, _ data: [Float]) -> (Float, Float, Float) {
        @inline(__always) func ch(_ c: Int) -> Float {
            let p0 = Double(data[3 * tt.n0 + c])
            let p1 = Double(data[3 * tt.n1 + c])
            let p2 = Double(data[3 * tt.n2 + c])
            let p3 = Double(data[3 * tt.n3 + c])
            return Float(p0 + tt.w0 * (p1 - p0) + tt.w1 * (p2 - p1) + tt.w2 * (p3 - p2))
        }
        return (ch(0), ch(1), ch(2))
    }

    @inline(__always)
    public static func cmmFloat(_ rpd: (Float, Float, Float), cliff: Bool = true) -> (Float, Float, Float) {
        let t = tables
        let tt = makeTetra(n: 65, rpd.0 / 4095.0, rpd.1 / 4095.0, rpd.2 / 4095.0)
        var s = evalTable(tt, t.cmm.data)
        if !cliff { return s }
        if s.0 < cliffSkip || s.1 < cliffSkip || s.2 < cliffSkip {
            let b0 = t.packed8[4 * tt.n0 + 3]
            let b1 = t.packed8[4 * tt.n1 + 3]
            let b2 = t.packed8[4 * tt.n2 + 3]
            let b3 = t.packed8[4 * tt.n3 + 3]
            if (b0 | b1 | b2 | b3) != 0 {
                @inline(__always) func wCh(_ c: Int) -> Float {
                    let p0 = Double((b0 >> c) & 1), p1 = Double((b1 >> c) & 1), p2 = Double((b2 >> c) & 1), p3 = Double((b3 >> c) & 1)
                    return Float(p0 + tt.w0 * (p1 - p0) + tt.w1 * (p2 - p1) + tt.w2 * (p3 - p2))
                }
                let w = (wCh(0), wCh(1), wCh(2))
                if w.0 > 0 || w.1 > 0 || w.2 > 0 {
                    let l = evalTable(tt, t.cmmLin.data)
                    if w.0 != 0 { s.0 = (1 - w.0) * s.0 + w.0 * linToSrgb(max(l.0, 0)) }
                    if w.1 != 0 { s.1 = (1 - w.1) * s.1 + w.1 * linToSrgb(max(l.1, 0)) }
                    if w.2 != 0 { s.2 = (1 - w.2) * s.2 + w.2 * linToSrgb(max(l.2, 0)) }
                }
            }
        }
        return s
    }

    @inline(__always)
    public static func cmm8Float(_ rpd: (Float, Float, Float), cliff: Bool = true) -> (Float, Float, Float) {
        let t = tables
        let tt = makeTetra(n: 65, rpd.0 / 4095.0, rpd.1 / 4095.0, rpd.2 / 4095.0)
        let k0 = 4 * tt.n0, k1 = 4 * tt.n1, k2 = 4 * tt.n2, k3 = 4 * tt.n3
        @inline(__always) func eval8(_ c: Int) -> Float {
            let p0 = u8ToF64[Int(t.packed8[k0 + c])]
            let p1 = u8ToF64[Int(t.packed8[k1 + c])]
            let p2 = u8ToF64[Int(t.packed8[k2 + c])]
            let p3 = u8ToF64[Int(t.packed8[k3 + c])]
            return Float(p0 + tt.w0 * (p1 - p0) + tt.w1 * (p2 - p1) + tt.w2 * (p3 - p2))
        }
        var s = (eval8(0), eval8(1), eval8(2))
        if !cliff { return s }
        if s.0 < cliffSkip || s.1 < cliffSkip || s.2 < cliffSkip {
            let b0 = t.packed8[k0 + 3], b1 = t.packed8[k1 + 3], b2 = t.packed8[k2 + 3], b3 = t.packed8[k3 + 3]
            if (b0 | b1 | b2 | b3) != 0 {
                @inline(__always) func wCh(_ c: Int) -> Float {
                    let p0 = Double((b0 >> c) & 1), p1 = Double((b1 >> c) & 1), p2 = Double((b2 >> c) & 1), p3 = Double((b3 >> c) & 1)
                    return Float(p0 + tt.w0 * (p1 - p0) + tt.w1 * (p2 - p1) + tt.w2 * (p3 - p2))
                }
                let w = (wCh(0), wCh(1), wCh(2))
                if w.0 > 0 || w.1 > 0 || w.2 > 0 {
                    let l = evalTable(tt, t.cmm8Lin.data)
                    if w.0 != 0 { s.0 = (1 - w.0) * s.0 + w.0 * linToSrgb(max(l.0, 0)) }
                    if w.1 != 0 { s.1 = (1 - w.1) * s.1 + w.1 * linToSrgb(max(l.1, 0)) }
                    if w.2 != 0 { s.2 = (1 - w.2) * s.2 + w.2 * linToSrgb(max(l.2, 0)) }
                }
            }
        }
        return s
    }

    @inline(__always)
    private static func q8(_ v: Float) -> UInt16 {
        UInt16(min(max(v * 255.0 + 0.5, 0.0), 255.0)) << 4
    }

    public static func preEbpPlanes(
        rpd: [Float],
        width w: Int,
        height h: Int,
        off: (Float, Float, Float)? = nil,
        q8On: Bool,
        fOn: Bool
    ) -> (EbpPlanes?, EbpFPlanes?) {
        var q = q8On ? EbpPlanes(w: w, h: h) : nil
        var f = fOn ? EbpFPlanes(w: w, h: h) : nil
        if w == 0 || h == 0 { return (q, f) }
        _ = tables
        let o0 = off?.0 ?? 0, o1 = off?.1 ?? 0, o2 = off?.2 ?? 0
        let hasOff = off != nil

        var qr = q?.p[0] ?? [], qg = q?.p[1] ?? [], qb = q?.p[2] ?? []
        var fr = f?.p[0] ?? [], fg = f?.p[1] ?? [], fb = f?.p[2] ?? []

        qr.withUnsafeMutableBufferPointer { qrB in
            qg.withUnsafeMutableBufferPointer { qgB in
                qb.withUnsafeMutableBufferPointer { qbB in
                    fr.withUnsafeMutableBufferPointer { frB in
                        fg.withUnsafeMutableBufferPointer { fgB in
                            fb.withUnsafeMutableBufferPointer { fbB in
                                parallelRows(h) { y in
                                    let rowOff = y * w
                                    for x in 0..<w {
                                        let i = rowOff + x
                                        let s = 3 * i
                                        var p = (rpd[s], rpd[s + 1], rpd[s + 2])
                                        if hasOff {
                                            p = (min(max(p.0 + o0, 0), 4095), min(max(p.1 + o1, 0), 4095), min(max(p.2 + o2, 0), 4095))
                                        }
                                        if q8On {
                                            let s8 = cmm8Float(p, cliff: true)
                                            qrB[i] = q8(s8.0); qgB[i] = q8(s8.1); qbB[i] = q8(s8.2)
                                        }
                                        if fOn {
                                            let sf = cmmFloat(p, cliff: true)
                                            frB[i] = min(max(sf.0 * 255.0, 0), 255)
                                            fgB[i] = min(max(sf.1 * 255.0, 0), 255)
                                            fbB[i] = min(max(sf.2 * 255.0, 0), 255)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if q8On { q = EbpPlanes(w: w, h: h, p: [qr, qg, qb]) }
        if fOn { f = EbpFPlanes(w: w, h: h, p: [fr, fg, fb]) }
        return (q, f)
    }

    public static func preEbp(rpd: [Float], width w: Int, height h: Int) -> EbpPlanes {
        preEbpPlanes(rpd: rpd, width: w, height: h, q8On: true, fOn: false).0!
    }

    public static func render(rpd: [Float], width w: Int, height h: Int, gamma: EbpGamma) -> (ImageU16, Double) {
        var pl = preEbp(rpd: rpd, width: w, height: h)
        let used = w > 0 && h > 0 ? EBP.enhancedBlackPrinting(&pl, gamma: gamma).1 : 1.0
        var out = ImageU16(rows: h, cols: w, channels: 3)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w
                for x in 0..<w {
                    let i = off + x
                    dst[3 * i] = min(pl.p[0][i] >> 4, 255) * 257
                    dst[3 * i + 1] = min(pl.p[1][i] >> 4, 255) * 257
                    dst[3 * i + 2] = min(pl.p[2][i] >> 4, 255) * 257
                }
            }
        }
        return (out, used)
    }

    public static func hqDecisions(rpd: [Float], width w: Int, height h: Int, gamma: EbpGamma) -> HqParams {
        var q = preEbp(rpd: rpd, width: w, height: h)
        return EBP.hqParamsFast(&q, gamma: gamma)
    }

    public static func hqDecisionsShifted(base: [Float], width w: Int, height h: Int, off: (Float, Float, Float)?, gamma: EbpGamma) -> HqParams {
        var q = preEbpPlanes(rpd: base, width: w, height: h, off: off, q8On: true, fOn: false).0!
        return EBP.hqParamsFast(&q, gamma: gamma)
    }

    public static func renderHqGiven(rpd: [Float], width w: Int, height h: Int, params: HqParams, opts: HqOptions = HqOptions()) -> ImageU16 {
        var out = ImageU16(rows: h, cols: w, channels: 3)
        if w == 0 || h == 0 { return out }
        var f = preEbpPlanes(rpd: rpd, width: w, height: h, q8On: false, fOn: true).1!
        EBP.hqApply(&f, params: params, opts: opts)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w
                for x in 0..<w {
                    let i = off + x
                    for c in 0..<3 {
                        dst[3 * i + c] = UInt16(min(max(f.p[c][i] * 257.0 + 0.5, 0.0), 65535.0))
                    }
                }
            }
        }
        return out
    }

    public static func renderHq(rpd: [Float], width w: Int, height h: Int, gamma: EbpGamma, opts: HqOptions = HqOptions()) -> (ImageU16, Double) {
        if w == 0 || h == 0 { return (ImageU16(rows: h, cols: w, channels: 3), 1.0) }
        let (qOpt, fOpt) = preEbpPlanes(rpd: rpd, width: w, height: h, q8On: true, fOn: true)
        var q = qOpt!
        var f = fOpt!
        let params = EBP.hqParams(&q, gamma: gamma)
        EBP.hqApply(&f, params: params, opts: opts)
        var out = ImageU16(rows: h, cols: w, channels: 3)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w
                for x in 0..<w {
                    let i = off + x
                    for c in 0..<3 {
                        dst[3 * i + c] = UInt16(min(max(f.p[c][i] * 257.0 + 0.5, 0.0), 65535.0))
                    }
                }
            }
        }
        return (out, params.gamma)
    }

    @inline(__always)
    public static func contrastCurve(_ v: Float, contrast c: Int32) -> Float {
        let k = max(1.0 + Float(c) / 1000.0, 0.05)
        let p = contrastPivotSrgb
        let vc = min(max(v, 0.0), 255.0)
        if vc <= p {
            return p * pow(vc / p, k)
        } else {
            return 255.0 - (255.0 - p) * pow((255.0 - vc) / (255.0 - p), k)
        }
    }

    public static func applyContrast(_ img: inout ImageU16, contrast c: Int32) {
        if c == 0 { return }
        let lut: [UInt16] = (0...65535).map { v in
            UInt16(min(max(contrastCurve(Float(v) / 257.0, contrast: c) * 257.0 + 0.5, 0.0), 65535.0))
        }
        img.data.withUnsafeMutableBufferPointer { buf in
            parallelRows(img.rows) { y in
                let off = y * img.cols * 3
                for i in 0..<(img.cols * 3) {
                    buf[off + i] = lut[Int(buf[off + i])]
                }
            }
        }
    }
}
