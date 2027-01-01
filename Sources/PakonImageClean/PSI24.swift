import Foundation
import PakonImageCore

package struct PSI24Tables: Sendable {
    package let cmm: Table3D
    package let cmmLin: Table3D
    package let cmm8: Table3D
    package let cmm8Lin: Table3D
    internal let cliffBits: [UInt8]
}

package enum PSI24 {
    package static let gammaCap: Double = 2.0
    package static let contrastPivotSrgb: Float = 118.0
    private static let cliffSkip: Float = 0.5

    package static let tables: PSI24Tables = {
        do {
            let u16Bytes = try PakonImageResources.loadData("cmm65.u16")
            let u8Bytes = try PakonImageResources.loadData("cmm65_u8.u8")
            let cmm = try Table3D.fromU16LE(n: 65, bytes: u16Bytes)
            let cmmLin = linearWithCliff(cmm)
            let cliffBits = computeCliffBits(cmm)
            let cmm8 = try Table3D.fromU8(n: 65, bytes: u8Bytes)
            let linData = zip(cmm8.data, cmmLin.data).map { v, l in v > 0.0 ? srgbToLin(v) : min(l, 0.0) }
            let cmm8Lin = Table3D(n: 65, data: linData)
            return PSI24Tables(cmm: cmm, cmmLin: cmmLin, cmm8: cmm8, cmm8Lin: cmm8Lin, cliffBits: cliffBits)
        } catch {
            fputs("PSI24: warning: failed to load LUT resources (cmm65.u16 / cmm65_u8.u8): \(error.localizedDescription); falling back to identity 65x65x65 LUT\n", stderr)
            // Defensive 65x65x65 identity fallback if bundle resources are corrupt/missing
            // (matches makeTetra65 stride assumptions so evalTable4/cliffBits never over-read).
            let n = 65
            let inv: Float = 1.0 / Float(n - 1)
            var data = [Float](repeating: 0, count: n * n * n * 3)
            for r in 0..<n {
                for g in 0..<n {
                    for b in 0..<n {
                        let off = ((r * n + g) * n + b) * 3
                        data[off] = Float(r) * inv
                        data[off + 1] = Float(g) * inv
                        data[off + 2] = Float(b) * inv
                    }
                }
            }
            let id = Table3D(n: n, data: data)
            return PSI24Tables(cmm: id, cmmLin: id, cmm8: id, cmm8Lin: id, cliffBits: [UInt8](repeating: 0, count: n * n * n))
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

    private static func computeCliffBits(_ t: Table3D) -> [UInt8] {
        let n = t.n
        @inline(__always) func node(_ r: Int, _ g: Int, _ b: Int) -> Int {
            (r * n + g) * n + b
        }
        var bits = [UInt8](repeating: 0, count: n * n * n)
        for r in 0..<n {
            for g in 0..<n {
                for b in 0..<n {
                    let k = node(r, g, b)
                    for c in 0..<3 where t.data[3 * k + c] <= 0.0 {
                        let mask: UInt8 = 1 << c
                        bits[k] |= mask
                        if r > 0     { bits[node(r - 1, g, b)] |= mask }
                        if r + 1 < n { bits[node(r + 1, g, b)] |= mask }
                        if g > 0     { bits[node(r, g - 1, b)] |= mask }
                        if g + 1 < n { bits[node(r, g + 1, b)] |= mask }
                        if b > 0     { bits[node(r, g, b - 1)] |= mask }
                        if b + 1 < n { bits[node(r, g, b + 1)] |= mask }
                    }
                }
            }
        }
        return bits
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
        let w0: Float, w1: Float, w2: Float
    }

    @inline(__always)
    private static func makeTetra65(_ rpd0: Float, _ rpd1: Float, _ rpd2: Float) -> Tetra {
        let inv4095: Float = 1.0 / 4095.0
        let f0 = min(max(rpd0 * inv4095, 0), 1) * 64.0
        let f1 = min(max(rpd1 * inv4095, 0), 1) * 64.0
        let f2 = min(max(rpd2 * inv4095, 0), 1) * 64.0
        let i0 = min(Int(f0), 63)
        let i1 = min(Int(f1), 63)
        let i2 = min(Int(f2), 63)
        let fr = f0 - Float(i0)
        let fg = f1 - Float(i1)
        let fb = f2 - Float(i2)

        let n0 = (i0 * 65 + i1) * 65 + i2
        let sR = 4225 // 65 * 65
        let sG = 65

        let n1: Int, n2: Int, n3: Int
        let w0: Float, w1: Float, w2: Float
        if fr >= fg {
            if fg >= fb {
                n1 = n0 + sR; n2 = n1 + sG; n3 = n2 + 1
                w0 = fr; w1 = fg; w2 = fb
            } else if fr >= fb {
                n1 = n0 + sR; n2 = n1 + 1; n3 = n2 + sG
                w0 = fr; w1 = fb; w2 = fg
            } else {
                n1 = n0 + 1; n2 = n1 + sR; n3 = n2 + sG
                w0 = fb; w1 = fr; w2 = fg
            }
        } else {
            if fr >= fb {
                n1 = n0 + sG; n2 = n1 + sR; n3 = n2 + 1
                w0 = fg; w1 = fr; w2 = fb
            } else if fg >= fb {
                n1 = n0 + sG; n2 = n1 + 1; n3 = n2 + sR
                w0 = fg; w1 = fb; w2 = fr
            } else {
                n1 = n0 + 1; n2 = n1 + sG; n3 = n2 + sR
                w0 = fb; w1 = fg; w2 = fr
            }
        }
        return Tetra(n0: n0, n1: n1, n2: n2, n3: n3, w0: w0, w1: w1, w2: w2)
    }

    @inline(__always)
    private static func evalTable4(_ tt: Tetra, _ p: UnsafePointer<SIMD4<Float>>) -> SIMD4<Float> {
        let p0 = p[tt.n0]
        let p1 = p[tt.n1]
        let p2 = p[tt.n2]
        let p3 = p[tt.n3]
        let d0: SIMD4<Float> = (p1 - p0) * tt.w0
        let d1: SIMD4<Float> = (p2 - p1) * tt.w1
        let d2: SIMD4<Float> = (p3 - p2) * tt.w2
        return p0 + d0 + d1 + d2
    }

    @inline(__always)
    private static func cliffWeightVec(_ tt: Tetra, _ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> SIMD4<Float> {
        let p0 = SIMD4<Float>(Float(b0 & 1), Float((b0 >> 1) & 1), Float((b0 >> 2) & 1), 0)
        let p1 = SIMD4<Float>(Float(b1 & 1), Float((b1 >> 1) & 1), Float((b1 >> 2) & 1), 0)
        let p2 = SIMD4<Float>(Float(b2 & 1), Float((b2 >> 1) & 1), Float((b2 >> 2) & 1), 0)
        let p3 = SIMD4<Float>(Float(b3 & 1), Float((b3 >> 1) & 1), Float((b3 >> 2) & 1), 0)
        let d0: SIMD4<Float> = (p1 - p0) * tt.w0
        let d1: SIMD4<Float> = (p2 - p1) * tt.w1
        let d2: SIMD4<Float> = (p3 - p2) * tt.w2
        return p0 + d0 + d1 + d2
    }

    @inline(__always)
    private static func applyCliff(_ s: inout SIMD4<Float>, w: SIMD4<Float>, tt: Tetra, linPtr: UnsafePointer<SIMD4<Float>>) {
        let l = evalTable4(tt, linPtr)
        if w.x != 0 { s.x = (1 - w.x) * s.x + w.x * linToSrgb(max(l.x, 0)) }
        if w.y != 0 { s.y = (1 - w.y) * s.y + w.y * linToSrgb(max(l.y, 0)) }
        if w.z != 0 { s.z = (1 - w.z) * s.z + w.z * linToSrgb(max(l.z, 0)) }
    }

    @inline(__always)
    package static func cmmFloat(_ rpd: (Float, Float, Float), cliff: Bool = true) -> (Float, Float, Float) {
        let t = tables
        let tt = makeTetra65(rpd.0, rpd.1, rpd.2)
        var s = t.cmm.data4.withUnsafeBufferPointer { evalTable4(tt, $0.baseAddress!) }
        if cliff && (s.x < cliffSkip || s.y < cliffSkip || s.z < cliffSkip) {
            let b0 = t.cliffBits[tt.n0]
            let b1 = t.cliffBits[tt.n1]
            let b2 = t.cliffBits[tt.n2]
            let b3 = t.cliffBits[tt.n3]
            if (b0 | b1 | b2 | b3) != 0 {
                let w = cliffWeightVec(tt, b0, b1, b2, b3)
                if w.x > 0 || w.y > 0 || w.z > 0 {
                    t.cmmLin.data4.withUnsafeBufferPointer { applyCliff(&s, w: w, tt: tt, linPtr: $0.baseAddress!) }
                }
            }
        }
        return (s.x, s.y, s.z)
    }

    @inline(__always)
    package static func cmm8Float(_ rpd: (Float, Float, Float), cliff: Bool = true) -> (Float, Float, Float) {
        let t = tables
        let tt = makeTetra65(rpd.0, rpd.1, rpd.2)
        var s = t.cmm8.data4.withUnsafeBufferPointer { evalTable4(tt, $0.baseAddress!) }
        if cliff && (s.x < cliffSkip || s.y < cliffSkip || s.z < cliffSkip) {
            let b0 = t.cliffBits[tt.n0]
            let b1 = t.cliffBits[tt.n1]
            let b2 = t.cliffBits[tt.n2]
            let b3 = t.cliffBits[tt.n3]
            if (b0 | b1 | b2 | b3) != 0 {
                let w = cliffWeightVec(tt, b0, b1, b2, b3)
                if w.x > 0 || w.y > 0 || w.z > 0 {
                    t.cmm8Lin.data4.withUnsafeBufferPointer { applyCliff(&s, w: w, tt: tt, linPtr: $0.baseAddress!) }
                }
            }
        }
        return (s.x, s.y, s.z)
    }

    @inline(__always)
    private static func q8(_ v: Float) -> UInt16 {
        UInt16(min(max(v * 255.0 + 0.5, 0.0), 255.0)) << 4
    }

    package static func preEbpPlanes(
        rpd: [Float],
        width w: Int,
        height h: Int,
        off: (Float, Float, Float)? = nil,
        q8On: Bool,
        fOn: Bool
    ) -> (EbpPlanes?, EbpFPlanes?) {
        if w == 0 || h == 0 {
            return (q8On ? EbpPlanes(w: w, h: h) : nil, fOn ? EbpFPlanes(w: w, h: h) : nil)
        }
        let n = w * h
        let t = tables
        let o0 = off?.0 ?? 0, o1 = off?.1 ?? 0, o2 = off?.2 ?? 0
        let hasOff = off != nil

        var qr = q8On ? [UInt16](unsafeUninitializedCapacity: n) { _, count in count = n } : []
        var qg = q8On ? [UInt16](unsafeUninitializedCapacity: n) { _, count in count = n } : []
        var qb = q8On ? [UInt16](unsafeUninitializedCapacity: n) { _, count in count = n } : []
        var fr = fOn ? [Float](unsafeUninitializedCapacity: n) { _, count in count = n } : []
        var fg = fOn ? [Float](unsafeUninitializedCapacity: n) { _, count in count = n } : []
        var fb = fOn ? [Float](unsafeUninitializedCapacity: n) { _, count in count = n } : []

        rpd.withUnsafeBufferPointer { rpdBuf in
            t.cmm.data4.withUnsafeBufferPointer { cmmBuf in
                t.cmmLin.data4.withUnsafeBufferPointer { cmmLinBuf in
                    t.cmm8.data4.withUnsafeBufferPointer { cmm8Buf in
                        t.cmm8Lin.data4.withUnsafeBufferPointer { cmm8LinBuf in
                            t.cliffBits.withUnsafeBufferPointer { cliffBuf in
                                qr.withUnsafeMutableBufferPointer { qrB in
                                    qg.withUnsafeMutableBufferPointer { qgB in
                                        qb.withUnsafeMutableBufferPointer { qbB in
                                            fr.withUnsafeMutableBufferPointer { frB in
                                                fg.withUnsafeMutableBufferPointer { fgB in
                                                    fb.withUnsafeMutableBufferPointer { fbB in
                                                        guard let rpdPtr = rpdBuf.baseAddress,
                                                              let cmmPtr = cmmBuf.baseAddress,
                                                              let cmmLinPtr = cmmLinBuf.baseAddress,
                                                              let cmm8Ptr = cmm8Buf.baseAddress,
                                                              let cmm8LinPtr = cmm8LinBuf.baseAddress,
                                                              let cliffPtr = cliffBuf.baseAddress else { return }
                                                        parallelRows(h) { y in
                                                            let rowOff = y * w
                                                            if q8On && fOn {
                                                                for x in 0..<w {
                                                                    let i = rowOff + x
                                                                    let s = 3 * i
                                                                    var p0 = rpdPtr[s], p1 = rpdPtr[s + 1], p2 = rpdPtr[s + 2]
                                                                    if hasOff {
                                                                        p0 = min(max(p0 + o0, 0), 4095)
                                                                        p1 = min(max(p1 + o1, 0), 4095)
                                                                        p2 = min(max(p2 + o2, 0), 4095)
                                                                    }
                                                                    let tt = makeTetra65(p0, p1, p2)
                                                                    var s8 = evalTable4(tt, cmm8Ptr)
                                                                    var sf = evalTable4(tt, cmmPtr)
                                                                    let need8 = s8.x < cliffSkip || s8.y < cliffSkip || s8.z < cliffSkip
                                                                    let needF = sf.x < cliffSkip || sf.y < cliffSkip || sf.z < cliffSkip
                                                                    if need8 || needF {
                                                                        let b0 = cliffPtr[tt.n0]
                                                                        let b1 = cliffPtr[tt.n1]
                                                                        let b2 = cliffPtr[tt.n2]
                                                                        let b3 = cliffPtr[tt.n3]
                                                                        if (b0 | b1 | b2 | b3) != 0 {
                                                                            let cw = cliffWeightVec(tt, b0, b1, b2, b3)
                                                                            if cw.x > 0 || cw.y > 0 || cw.z > 0 {
                                                                                if need8 { applyCliff(&s8, w: cw, tt: tt, linPtr: cmm8LinPtr) }
                                                                                if needF { applyCliff(&sf, w: cw, tt: tt, linPtr: cmmLinPtr) }
                                                                            }
                                                                        }
                                                                    }
                                                                    qrB[i] = q8(s8.x); qgB[i] = q8(s8.y); qbB[i] = q8(s8.z)
                                                                    frB[i] = min(max(sf.x * 255.0, 0), 255)
                                                                    fgB[i] = min(max(sf.y * 255.0, 0), 255)
                                                                    fbB[i] = min(max(sf.z * 255.0, 0), 255)
                                                                }
                                                            } else if q8On {
                                                                for x in 0..<w {
                                                                    let i = rowOff + x
                                                                    let s = 3 * i
                                                                    var p0 = rpdPtr[s], p1 = rpdPtr[s + 1], p2 = rpdPtr[s + 2]
                                                                    if hasOff {
                                                                        p0 = min(max(p0 + o0, 0), 4095)
                                                                        p1 = min(max(p1 + o1, 0), 4095)
                                                                        p2 = min(max(p2 + o2, 0), 4095)
                                                                    }
                                                                    let tt = makeTetra65(p0, p1, p2)
                                                                    var s8 = evalTable4(tt, cmm8Ptr)
                                                                    if s8.x < cliffSkip || s8.y < cliffSkip || s8.z < cliffSkip {
                                                                        let b0 = cliffPtr[tt.n0]
                                                                        let b1 = cliffPtr[tt.n1]
                                                                        let b2 = cliffPtr[tt.n2]
                                                                        let b3 = cliffPtr[tt.n3]
                                                                        if (b0 | b1 | b2 | b3) != 0 {
                                                                            let cw = cliffWeightVec(tt, b0, b1, b2, b3)
                                                                            if cw.x > 0 || cw.y > 0 || cw.z > 0 {
                                                                                applyCliff(&s8, w: cw, tt: tt, linPtr: cmm8LinPtr)
                                                                            }
                                                                        }
                                                                    }
                                                                    qrB[i] = q8(s8.x); qgB[i] = q8(s8.y); qbB[i] = q8(s8.z)
                                                                }
                                                            } else if fOn {
                                                                for x in 0..<w {
                                                                    let i = rowOff + x
                                                                    let s = 3 * i
                                                                    var p0 = rpdPtr[s], p1 = rpdPtr[s + 1], p2 = rpdPtr[s + 2]
                                                                    if hasOff {
                                                                        p0 = min(max(p0 + o0, 0), 4095)
                                                                        p1 = min(max(p1 + o1, 0), 4095)
                                                                        p2 = min(max(p2 + o2, 0), 4095)
                                                                    }
                                                                    let tt = makeTetra65(p0, p1, p2)
                                                                    var sf = evalTable4(tt, cmmPtr)
                                                                    if sf.x < cliffSkip || sf.y < cliffSkip || sf.z < cliffSkip {
                                                                        let b0 = cliffPtr[tt.n0]
                                                                        let b1 = cliffPtr[tt.n1]
                                                                        let b2 = cliffPtr[tt.n2]
                                                                        let b3 = cliffPtr[tt.n3]
                                                                        if (b0 | b1 | b2 | b3) != 0 {
                                                                            let cw = cliffWeightVec(tt, b0, b1, b2, b3)
                                                                            if cw.x > 0 || cw.y > 0 || cw.z > 0 {
                                                                                applyCliff(&sf, w: cw, tt: tt, linPtr: cmmLinPtr)
                                                                            }
                                                                        }
                                                                    }
                                                                    frB[i] = min(max(sf.x * 255.0, 0), 255)
                                                                    fgB[i] = min(max(sf.y * 255.0, 0), 255)
                                                                    fbB[i] = min(max(sf.z * 255.0, 0), 255)
                                                                }
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        let q = q8On ? EbpPlanes(w: w, h: h, p: [qr, qg, qb]) : nil
        let f = fOn ? EbpFPlanes(w: w, h: h, p: [fr, fg, fb]) : nil
        return (q, f)
    }

    package static func preEbp(rpd: [Float], width w: Int, height h: Int) -> EbpPlanes {
        preEbpPlanes(rpd: rpd, width: w, height: h, q8On: true, fOn: false).0!
    }

    package static func render(rpd: [Float], width w: Int, height h: Int, gamma: EbpGamma) -> (ImageU16, Double) {
        var pl = preEbp(rpd: rpd, width: w, height: h)
        let used = w > 0 && h > 0 ? EBP.enhancedBlackPrinting(&pl, gamma: gamma).1 : 1.0
        var out = ImageU16(uninitializedRows: h, cols: w, channels: 3)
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

    package static func hqDecisions(rpd: [Float], width w: Int, height h: Int, gamma: EbpGamma) -> HqParams {
        var q = preEbp(rpd: rpd, width: w, height: h)
        return EBP.hqParamsFast(&q, gamma: gamma)
    }

    package static func hqDecisionsShifted(base: [Float], width w: Int, height h: Int, off: (Float, Float, Float)?, gamma: EbpGamma) -> HqParams {
        var q = preEbpPlanes(rpd: base, width: w, height: h, off: off, q8On: true, fOn: false).0!
        return EBP.hqParamsFast(&q, gamma: gamma)
    }

    package static func renderHqGiven(rpd: [Float], width w: Int, height h: Int, params: HqParams, opts: HqOptions = HqOptions()) -> ImageU16 {
        var out = ImageU16(uninitializedRows: h, cols: w, channels: 3)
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

    package static func renderHq(rpd: [Float], width w: Int, height h: Int, gamma: EbpGamma, opts: HqOptions = HqOptions()) -> (ImageU16, Double) {
        if w == 0 || h == 0 { return (ImageU16(rows: h, cols: w, channels: 3), 1.0) }
        let (qOpt, fOpt) = preEbpPlanes(rpd: rpd, width: w, height: h, q8On: true, fOn: true)
        var q = qOpt!
        var f = fOpt!
        let params = EBP.hqParams(&q, gamma: gamma)
        EBP.hqApply(&f, params: params, opts: opts)
        var out = ImageU16(uninitializedRows: h, cols: w, channels: 3)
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
    package static func contrastCurve(_ v: Float, contrast c: Int32) -> Float {
        let k = max(1.0 + Float(c) / 1000.0, 0.05)
        let p = contrastPivotSrgb
        let vc = min(max(v, 0.0), 255.0)
        if vc <= p {
            return p * pow(vc / p, k)
        } else {
            return 255.0 - (255.0 - p) * pow((255.0 - vc) / (255.0 - p), k)
        }
    }

    package static func applyContrast(_ img: inout ImageU16, contrast c: Int32) {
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
