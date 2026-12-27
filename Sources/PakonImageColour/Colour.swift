import Foundation
import Accelerate
import PakonImageCore
import PakonImageMetal

extension Colour {

    @inline(__always)
    public static func rpd(_ px: (Float, Float, Float), _ m: Matrix3x10, _ lut: [Float], exact: Bool = false) -> (Float, Float, Float) {
        let d0 = exact ? densityExact(px.0) : densityLut(px.0, lut)
        let d1 = exact ? densityExact(px.1) : densityLut(px.1, lut)
        let d2 = exact ? densityExact(px.2) : densityLut(px.2, lut)
        return (
            min(max(poly(m[0], d0, d1, d2), 0), 4095),
            min(max(poly(m[1], d0, d1, d2), 0), 4095),
            min(max(poly(m[2], d0, d1, d2), 0), 4095)
        )
    }

    public static func rpdImage(_ rgb: ImageU16, _ m: Matrix3x10, _ lut: [Float]) -> ImageF32 {
        var out = ImageF32(rows: rgb.rows, cols: rgb.cols, channels: 3)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(rgb.rows) { y in
                let rowOff = y * rgb.cols * 3
                for x in 0..<rgb.cols {
                    let p = rowOff + x * 3
                    let v = rpd((Float(rgb.data[p]), Float(rgb.data[p + 1]), Float(rgb.data[p + 2])), m, lut)
                    dst[p] = v.0
                    dst[p + 1] = v.1
                    dst[p + 2] = v.2
                }
            }
        }
        return out
    }

    public static func smoothScp(_ luts: [[UInt16]], width: Int) -> [[Float]] {
        let r = width / 2
        var out = [[Float]](repeating: [Float](repeating: 0, count: 4096), count: 3)
        for c in 0..<3 {
            for i in 0..<4096 {
                let lo = max(0, i - r)
                let hi = min(4095, i + r)
                var sum = 0.0
                for j in lo...hi { sum += Double(luts[c][j]) }
                let avg = sum / Double(hi - lo + 1)
                let v = Double(luts[c][i])
                out[c][i] = Float(min(max(avg, v - 0.5), v + 0.5))
            }
        }
        return out
    }

    @inline(__always)
    public static func rpdBase(_ r: UInt16, _ g: UInt16, _ b: UInt16, _ m: Matrix3x10, _ lut: [Float]) -> (Float, Float, Float) {
        let d0 = densityLut(Float(r), lut)
        let d1 = densityLut(Float(g), lut)
        let d2 = densityLut(Float(b), lut)
        return (
            min(max(poly(m[0], d0, d1, d2), 0), 4095),
            min(max(poly(m[1], d0, d1, d2), 0), 4095),
            min(max(poly(m[2], d0, d1, d2), 0), 4095)
        )
    }

    @inline(__always)
    public static func smoothstep01(_ edge0: Float, _ invSpan: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) * invSpan, 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    @inline(__always)
    private static func softHighlightStep(_ base: Float, _ delta: Float) -> Float {
        guard delta > 0.0 else { return delta }
        let knee: Float = 3200.0
        let ceilVal: Float = 4095.0
        if base + delta <= knee { return delta }
        let linearRoom = max(knee - base, 0.0)
        let dLin = min(delta, linearRoom)
        let dOver = delta - dLin
        let remH = max(ceilVal - (base + dLin), 0.0)
        let dSoft = (dOver > 0.0 && remH > 0.0) ? (remH * dOver) / (remH + dOver) : 0.0
        return dLin + dSoft
    }

    @inline(__always)
    public static func applyZoneAdjust(_ v: (Float, Float, Float), zone: ZoneAdjust) -> (Float, Float, Float) {
        if !zone.isActive { return v }
        var o0 = v.0, o1 = v.1, o2 = v.2
        if zone.lights != 0 || zone.darks != 0 {
            let n = (o0 + o1 + o2) * (1.0 / 3.0)
            let wHi = zone.lights >= 0
                ? smoothstep01(1350.0, 1.0 / 900.0, n)
                : (0.40 * smoothstep01(1300.0, 1.0 / 900.0, n) + 0.60 * smoothstep01(1850.0, 1.0 / 1500.0, n))
            let wSh = 1.0 - smoothstep01(850.0, 1.0 / 900.0, n)
            let dn = zone.lights * wHi + zone.darks * wSh
            let step: Float = dn > 0.0 ? softHighlightStep(max(o0, max(o1, o2)), dn) : dn
            o0 = min(max(o0 + step, 0.0), 4095.0)
            o1 = min(max(o1 + step, 0.0), 4095.0)
            o2 = min(max(o2 + step, 0.0), 4095.0)
        }
        if zone.whites != 0 || zone.blacks != 0 {
            let nW = (o0 + o1 + o2) * (1.0 / 3.0)
            let wWht = zone.whites >= 0
                ? smoothstep01(1600.0, 1.0 / 700.0, nW)
                : (0.35 * smoothstep01(1600.0, 1.0 / 750.0, nW) + 0.65 * smoothstep01(2000.0, 1.0 / 1300.0, nW))
            let wBlk = 1.0 - smoothstep01(750.0, 1.0 / 650.0, nW)
            let dnW = zone.whites * wWht + zone.blacks * wBlk
            let stepW: Float = dnW > 0.0 ? softHighlightStep(max(o0, max(o1, o2)), dnW) : dnW
            o0 = min(max(o0 + stepW, 0.0), 4095.0)
            o1 = min(max(o1 + stepW, 0.0), 4095.0)
            o2 = min(max(o2 + stepW, 0.0), 4095.0)
        }
        if zone.hasColor {
            let n2 = (o0 + o1 + o2) * (1.0 / 3.0)
            let wHi = smoothstep01(1350.0, 1.0 / 900.0, n2)
            let wSh = 1.0 - smoothstep01(850.0, 1.0 / 900.0, n2)
            let wHiCol = wHi * (1.0 - 0.5 * smoothstep01(2350.0, 1.0 / 750.0, n2))
            let wShCol = wSh * smoothstep01(450.0, 1.0 / 450.0, n2)
            let d0 = zone.hi0 * wHiCol + zone.sh0 * wShCol
            let d1 = zone.hi1 * wHiCol + zone.sh1 * wShCol
            let d2 = zone.hi2 * wHiCol + zone.sh2 * wShCol
            var s: Float = 1.0
            if d0 > 1e-6 && o0 + d0 > 3200.0 { s = min(s, softHighlightStep(o0, d0) / d0) }
            if d1 > 1e-6 && o1 + d1 > 3200.0 { s = min(s, softHighlightStep(o1, d1) / d1) }
            if d2 > 1e-6 && o2 + d2 > 3200.0 { s = min(s, softHighlightStep(o2, d2) / d2) }
            o0 = min(max(o0 + d0 * s, 0.0), 4095.0)
            o1 = min(max(o1 + d1 * s, 0.0), 4095.0)
            o2 = min(max(o2 + d2 * s, 0.0), 4095.0)
        }
        return (o0, o1, o2)
    }

    @inline(__always)
    public static func rpdAfter(
        _ base: (Float, Float, Float),
        contrast: Float,
        scpF: [[Float]]? = nil,
        scpU: [[UInt16]]? = nil,
        bal: Balance?,
        fall: (Float, Float),
        tone: [Float]?,
        off: (Float, Float, Float)?,
        zone: ZoneAdjust = .zero
    ) -> (Float, Float, Float) {
        @inline(__always)
        func step(_ v: Float, _ c: Int) -> Float {
            var o = v
            if let scp = scpF {
                let i0 = min(max(Int(o), 0), 4094)
                let frac = o - Float(i0)
                o = min(max(scp[c][i0] + frac * (scp[c][i0 + 1] - scp[c][i0]), 0), 4095)
            } else if let scp = scpU {
                let i0 = min(max(Int(o), 0), 4094)
                let frac = o - Float(i0)
                let a = Float(scp[c][i0])
                let b = Float(scp[c][i0 + 1])
                o = min(max(a + frac * (b - a), 0), 4095)
            }
            if let b = bal {
                o = min(max(o * b.gain[c] + b.offset[c], 0), 4095)
            }
            return min(o + fall.0, fall.1)
        }

        var o0 = step(base.0, 0)
        var o1 = step(base.1, 1)
        var o2 = step(base.2, 2)

        if let t = tone {
            let n = (o0 + o1 + o2) / 3.0
            let i0 = min(max(Int(n), 0), 4094)
            let frac = n - Float(i0)
            let dn = t[i0] + frac * (t[i0 + 1] - t[i0]) - n
            o0 = min(max(o0 + dn, 0), 4095)
            o1 = min(max(o1 + dn, 0), 4095)
            o2 = min(max(o2 + dn, 0), 4095)
        }
        return rpdUser((o0, o1, o2), contrast: contrast, off: off, zone: zone)
    }

    @inline(__always)
    public static func rpdUser(
        _ o: (Float, Float, Float),
        contrast: Float,
        off: (Float, Float, Float)?,
        zone: ZoneAdjust = .zero
    ) -> (Float, Float, Float) {
        @inline(__always) func adj(_ v: Float, _ ov: Float) -> Float {
            var x = v
            if contrast != 0 {
                x = min(max((x - contrastPivot) * contrast / 1000.0 + contrastPivot, 0), 4095)
            }
            return min(max(x + ov, 0), 4095)
        }
        let res: (Float, Float, Float)
        if let off = off {
            res = (adj(o.0, off.0), adj(o.1, off.1), adj(o.2, off.2))
        } else if contrast != 0 {
            res = (
                min(max((o.0 - contrastPivot) * contrast / 1000.0 + contrastPivot, 0), 4095),
                min(max((o.1 - contrastPivot) * contrast / 1000.0 + contrastPivot, 0), 4095),
                min(max((o.2 - contrastPivot) * contrast / 1000.0 + contrastPivot, 0), 4095)
            )
        } else {
            res = o
        }
        return zone.isActive ? applyZoneAdjust(res, zone: zone) : res
    }

    @inline(__always)
    public static func toU16(_ v: Float) -> UInt16 {
        let x = v * 65535.0 + 0.5
        if x <= 0 { return 0 }
        if x >= 65535 { return 65535 }
        return UInt16(x)
    }

    internal struct FastMatrix3x10 {
        let m00, m01, m02, m03, m04, m05, m06, m07, m08, m09: Float
        let m10, m11, m12, m13, m14, m15, m16, m17, m18, m19: Float
        let m20, m21, m22, m23, m24, m25, m26, m27, m28, m29: Float
        let isLinear: Bool

        init(_ m: Matrix3x10) {
            let r0 = m[0], r1 = m[1], r2 = m[2]
            m00 = r0[0]; m01 = r0[1]; m02 = r0[2]; m03 = r0[3]; m04 = r0[4]
            m05 = r0[5]; m06 = r0[6]; m07 = r0[7]; m08 = r0[8]; m09 = r0[9]
            m10 = r1[0]; m11 = r1[1]; m12 = r1[2]; m13 = r1[3]; m14 = r1[4]
            m15 = r1[5]; m16 = r1[6]; m17 = r1[7]; m18 = r1[8]; m19 = r1[9]
            m20 = r2[0]; m21 = r2[1]; m22 = r2[2]; m23 = r2[3]; m24 = r2[4]
            m25 = r2[5]; m26 = r2[6]; m27 = r2[7]; m28 = r2[8]; m29 = r2[9]
            isLinear = (m03 == 0 && m04 == 0 && m05 == 0 && m06 == 0 && m07 == 0 && m08 == 0
                && m13 == 0 && m14 == 0 && m15 == 0 && m16 == 0 && m17 == 0 && m18 == 0
                && m23 == 0 && m24 == 0 && m25 == 0 && m26 == 0 && m27 == 0 && m28 == 0)
        }

        @inline(__always)
        func eval(_ d0: Float, _ d1: Float, _ d2: Float) -> (Float, Float, Float) {
            if isLinear {
                let o0 = m00 * d0 + m01 * d1 + m02 * d2 + m09
                let o1 = m10 * d0 + m11 * d1 + m12 * d2 + m19
                let o2 = m20 * d0 + m21 * d1 + m22 * d2 + m29
                return (min(max(o0, 0), 4095), min(max(o1, 0), 4095), min(max(o2, 0), 4095))
            }
            let d00 = d0 * d0, d11 = d1 * d1, d22 = d2 * d2
            let d01 = d0 * d1, d20 = d2 * d0, d12 = d1 * d2
            let o0 = m00 * d0 + m01 * d1 + m02 * d2 + m03 * d00 + m04 * d11 + m05 * d22 + m06 * d01 + m07 * d20 + m08 * d12 + m09
            let o1 = m10 * d0 + m11 * d1 + m12 * d2 + m13 * d00 + m14 * d11 + m15 * d22 + m16 * d01 + m17 * d20 + m18 * d12 + m19
            let o2 = m20 * d0 + m21 * d1 + m22 * d2 + m23 * d00 + m24 * d11 + m25 * d22 + m26 * d01 + m27 * d20 + m28 * d12 + m29
            return (min(max(o0, 0), 4095), min(max(o1, 0), 4095), min(max(o2, 0), 4095))
        }
    }

    @inline(__always)
    private static func densityLutFast(_ v: UInt16, _ lutPtr: UnsafePointer<Float>) -> Float {
        let x = min(max((Float(v) - rawBlack) * 0.25, 1.0), 16383.0)
        return lutPtr[Int(UInt16(x))]
    }

    private static func bakeScpAndBal(scpF: [[Float]]?, scpU: [[UInt16]]?, bal: Balance?) -> [[Float]]? {
        guard scpF != nil || scpU != nil else { return nil }
        var out = [[Float]](repeating: [Float](repeating: 0, count: 4096), count: 3)
        for c in 0..<3 {
            let g = bal?.gain[c] ?? 1.0
            let o = bal?.offset[c] ?? 0.0
            if let sf = scpF {
                for i in 0..<4096 {
                    let s = min(max(sf[c][i], 0), 4095)
                    out[c][i] = s * g + o
                }
            } else if let su = scpU {
                for i in 0..<4096 {
                    let s = min(max(Float(su[c][i]), 0), 4095)
                    out[c][i] = s * g + o
                }
            }
        }
        return out
    }

    @inline(__always)
    private static func applyAfterFast(
        _ base: (Float, Float, Float),
        hasBakedScp: Bool,
        scp0: UnsafePointer<Float>?,
        scp1: UnsafePointer<Float>?,
        scp2: UnsafePointer<Float>?,
        hasBalOnly: Bool,
        balG0: Float, balG1: Float, balG2: Float,
        balO0: Float, balO1: Float, balO2: Float,
        fallVal: Float,
        fallMax: Float,
        tonePtr: UnsafePointer<Float>?,
        contrast: Float,
        hasOff: Bool,
        off0: Float, off1: Float, off2: Float,
        zone: ZoneAdjust = .zero
    ) -> (Float, Float, Float) {
        var o0 = base.0
        var o1 = base.1
        var o2 = base.2
        if hasBakedScp {
            let i0 = min(max(Int(o0), 0), 4094)
            let f0 = o0 - Float(i0)
            let p0 = scp0!
            o0 = min(max(p0[i0] + f0 * (p0[i0 + 1] - p0[i0]), 0), 4095)

            let i1 = min(max(Int(o1), 0), 4094)
            let f1 = o1 - Float(i1)
            let p1 = scp1!
            o1 = min(max(p1[i1] + f1 * (p1[i1 + 1] - p1[i1]), 0), 4095)

            let i2 = min(max(Int(o2), 0), 4094)
            let f2 = o2 - Float(i2)
            let p2 = scp2!
            o2 = min(max(p2[i2] + f2 * (p2[i2 + 1] - p2[i2]), 0), 4095)
        } else if hasBalOnly {
            o0 = min(max(o0 * balG0 + balO0, 0), 4095)
            o1 = min(max(o1 * balG1 + balO1, 0), 4095)
            o2 = min(max(o2 * balG2 + balO2, 0), 4095)
        }
        if fallVal != 0 || fallMax != 4095 {
            o0 = min(o0 + fallVal, fallMax)
            o1 = min(o1 + fallVal, fallMax)
            o2 = min(o2 + fallVal, fallMax)
        }
        if let tp = tonePtr {
            let n = (o0 + o1 + o2) * (1.0 / 3.0)
            let i0 = min(max(Int(n), 0), 4094)
            let frac = n - Float(i0)
            let dn = tp[i0] + frac * (tp[i0 + 1] - tp[i0]) - n
            o0 = min(max(o0 + dn, 0), 4095)
            o1 = min(max(o1 + dn, 0), 4095)
            o2 = min(max(o2 + dn, 0), 4095)
        }
        if contrast != 0 {
            let ck = contrast * 0.001
            o0 = min(max((o0 - contrastPivot) * ck + contrastPivot, 0), 4095)
            o1 = min(max((o1 - contrastPivot) * ck + contrastPivot, 0), 4095)
            o2 = min(max((o2 - contrastPivot) * ck + contrastPivot, 0), 4095)
        }
        if hasOff {
            o0 = min(max(o0 + off0, 0), 4095)
            o1 = min(max(o1 + off1, 0), 4095)
            o2 = min(max(o2 + off2, 0), 4095)
        }
        if zone.isActive {
            return applyZoneAdjust((o0, o1, o2), zone: zone)
        }
        return (o0, o1, o2)
    }

    public static func unsharpRow(rpd: [Float], w: Int, h: Int, y: Int, sharp: Float) -> [Float] {
        let stride = 3 * w
        return [Float](unsafeUninitializedCapacity: stride) { dstBuf, initializedCount in
            if w > 0 {
                rpd.withUnsafeBufferPointer { srcBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    let uBase = src.advanced(by: max(0, y - 1) * stride)
                    let vBase = src.advanced(by: y * stride)
                    let dBase = src.advanced(by: min(h - 1, y + 1) * stride)
                    @inline(__always) func vBlur(_ x: Int) -> SIMD4<Float> {
                        let k = 3 * x
                        let u = SIMD4<Float>(uBase[k], uBase[k + 1], uBase[k + 2], 0)
                        let v = SIMD4<Float>(vBase[k], vBase[k + 1], vBase[k + 2], 0)
                        let d = SIMD4<Float>(dBase[k], dBase[k + 1], dBase[k + 2], 0)
                        return 0.25 * u + 0.5 * v + 0.25 * d
                    }
                    var prev = vBlur(0)
                    var cur = prev
                    for x in 0..<w {
                        let next = (x + 1 < w) ? vBlur(x + 1) : cur
                        let blur = 0.25 * prev + 0.5 * cur + 0.25 * next
                        let k = 3 * x
                        let s0 = vBase[k], s1 = vBase[k + 1], s2 = vBase[k + 2]
                        dst[k] = min(max(s0 + sharp * (s0 - blur.x), 0), 4095)
                        dst[k + 1] = min(max(s1 + sharp * (s1 - blur.y), 0), 4095)
                        dst[k + 2] = min(max(s2 + sharp * (s2 - blur.z), 0), 4095)
                        prev = cur
                        cur = next
                    }
                }
            }
            initializedCount = stride
        }
    }

    public static func renderOem(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        table: Table3D,
        bal: Balance? = nil,
        adj: Adjust? = nil,
        grey: Bool = false
    ) -> ImageU16 {
        renderOemScp(rgb: rgb, matrix: matrix, lut: lut, table: table, bal: bal, adj: adj, grey: grey)
    }

    public static func renderOemScp(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        table: Table3D,
        scpF: [[Float]]? = nil,
        scpU: [[UInt16]]? = nil,
        bal: Balance? = nil,
        falloff: Falloff? = nil,
        tone: ToneScale? = nil,
        nra: Nra? = nil,
        adj: Adjust? = nil,
        grey: Bool = false,
        preferGPU: Bool = true
    ) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        if h == 0 || w == 0 { return ImageU16(rows: h, cols: w, channels: 3) }

        let fallField = falloff?.field(width: w, height: h)
        let contrast = adj?.contrastSlope ?? 0
        let off = adj?.offsets
        let off0 = off?.0 ?? 0, off1 = off?.1 ?? 0, off2 = off?.2 ?? 0
        let hasOff = off0 != 0 || off1 != 0 || off2 != 0
        let zone = adj?.zoneAdjust ?? .zero
        let sharp = adj?.sharpAmount ?? 0
        let fm = FastMatrix3x10(matrix)

        let bakedScp = bakeScpAndBal(scpF: scpF, scpU: scpU, bal: bal)
        let hasBakedScp = bakedScp != nil
        let hasBalOnly = !hasBakedScp && bal != nil
        let balG0 = bal?.gain[0] ?? 1, balG1 = bal?.gain[1] ?? 1, balG2 = bal?.gain[2] ?? 1
        let balO0 = bal?.offset[0] ?? 0, balO1 = bal?.offset[1] ?? 0, balO2 = bal?.offset[2] ?? 0

        let pointTone: [Float]? = if case .point(let t) = tone { t } else { nil }
        let deferTone: Bool
        switch tone {
        case .citras, .ast, .pfd: deferTone = true
        default: deferTone = false
        }

        let fallMax = fallField?.maxVal ?? 4095
        let fallCx = fallField?.cx ?? 0
        let fallCy = fallField?.cy ?? 0
        let fallMaxIdx = (fallField?.byRadius.count ?? 1) - 1

        // Fast fused path: skip 72 MB rpdBuf allocation completely
        if nra == nil && !deferTone && sharp == 0 {
            if preferGPU, w * h >= 16_384,
               let gpuOut = MetalEngine.shared?.renderOemScp(
                   rgb: rgb,
                   matrix: matrix,
                   lut: lut,
                   table: table,
                   bakedScp: bakedScp,
                   bal: bal,
                   fallField: fallField,
                   pointTone: pointTone,
                   contrast: contrast,
                   offsets: off,
                   zone: zone,
                   grey: grey
               ) {
                return gpuOut
            }
            let n3 = h * w * 3
            let tblN = table.n
            let outData = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
                rgb.data.withUnsafeBufferPointer { srcBuf in
                    lut.withUnsafeBufferPointer { lutBuf in
                        table.data4.withUnsafeBufferPointer { tblBuf in
                            let scp0Arr = bakedScp?[0] ?? []
                            let scp1Arr = bakedScp?[1] ?? []
                            let scp2Arr = bakedScp?[2] ?? []
                            let fallArr = fallField?.byRadius ?? []
                            let toneArr = pointTone ?? []
                            scp0Arr.withUnsafeBufferPointer { s0B in
                                scp1Arr.withUnsafeBufferPointer { s1B in
                                    scp2Arr.withUnsafeBufferPointer { s2B in
                                        fallArr.withUnsafeBufferPointer { fB in
                                            toneArr.withUnsafeBufferPointer { tB in
                                                guard let src = srcBuf.baseAddress,
                                                      let lutPtr = lutBuf.baseAddress,
                                                      let tblPtr = tblBuf.baseAddress,
                                                      let dst = dstBuf.baseAddress else { return }
                                                let s0Ptr = hasBakedScp ? s0B.baseAddress : nil
                                                let s1Ptr = hasBakedScp ? s1B.baseAddress : nil
                                                let s2Ptr = hasBakedScp ? s2B.baseAddress : nil
                                                let fallPtr = fallField != nil ? fB.baseAddress : nil
                                                let tonePtr = pointTone != nil ? tB.baseAddress : nil
                                                parallelRows(h) { y in
                                                    let rOff = y * w * 3
                                                    let dy = Float(y - fallCy)
                                                    let dy2 = dy * dy
                                                    for x in 0..<w {
                                                        let p = rOff + x * 3
                                                        let d0 = densityLutFast(src[p], lutPtr)
                                                        let d1 = densityLutFast(src[p + 1], lutPtr)
                                                        let d2 = densityLutFast(src[p + 2], lutPtr)
                                                        let base = fm.eval(d0, d1, d2)
                                                        let fVal: Float = fallPtr != nil ? fallField!.atFast(ptr: fallPtr!, maxIdx: fallMaxIdx, dx: Float(x - fallCx), dy2: dy2) : 0
                                                        var v = applyAfterFast(
                                                            base,
                                                            hasBakedScp: hasBakedScp, scp0: s0Ptr, scp1: s1Ptr, scp2: s2Ptr,
                                                            hasBalOnly: hasBalOnly, balG0: balG0, balG1: balG1, balG2: balG2, balO0: balO0, balO1: balO1, balO2: balO2,
                                                            fallVal: fVal, fallMax: fallMax,
                                                            tonePtr: tonePtr,
                                                            contrast: contrast, hasOff: hasOff, off0: off0, off1: off1, off2: off2,
                                                            zone: zone
                                                        )
                                                        if grey {
                                                            let mean = (v.0 + v.1 + v.2) * (1.0 / 3.0)
                                                            v = (mean, mean, mean)
                                                        }
                                                        let s = Table3D.lookup4(ptr: tblPtr, n: tblN, v.0 / 4095.0, v.1 / 4095.0, v.2 / 4095.0)
                                                        dst[p] = toU16(s.0)
                                                        dst[p + 1] = toU16(s.1)
                                                        dst[p + 2] = toU16(s.2)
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
                initializedCount = n3
            }
            return ImageU16(rows: h, cols: w, channels: 3, data: outData)
        }

        // Full-frame Metal path (supports nra, falloff, pointTone, contrast, offsets, sharp, and grey)
        if !deferTone && preferGPU && w * h >= 500_000,
           let metal = MetalEngine.shared,
           let gpuOut = metal.renderOemFull(
               rgb: rgb,
               matrix: matrix,
               lut: lut,
               table: table,
               bakedScp: bakedScp,
               bal: bal,
               fallField: fallField,
               pointTone: pointTone,
               nraSigma: nra?.sigma,
               contrast: contrast,
               offsets: off,
               zone: zone,
               sharp: sharp,
               grey: grey
           ) {
            return gpuOut
        }

        var rpdBuf: [Float]
        if deferTone && preferGPU && w * h >= 500_000,
           let metal = MetalEngine.shared,
           let front = metal.renderRpdFrontHalf(
               rgb: rgb,
               matrix: matrix,
               lut: lut,
               bakedScp: bakedScp,
               bal: bal,
               fallField: fallField,
               nraSigma: nra?.sigma
           ) {
            rpdBuf = front
        } else {
            var filtered: [UInt16]?
            if let nra = nra {
                let n3 = h * w * 3
                var base = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
                    rgb.data.withUnsafeBufferPointer { srcBuf in
                        lut.withUnsafeBufferPointer { lutBuf in
                            guard let src = srcBuf.baseAddress, let lutPtr = lutBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                            parallelRows(h) { y in
                                let rOff = y * w * 3
                                for x in 0..<w {
                                    let p = rOff + x * 3
                                    let o = fm.eval(
                                        densityLutFast(src[p], lutPtr),
                                        densityLutFast(src[p + 1], lutPtr),
                                        densityLutFast(src[p + 2], lutPtr)
                                    )
                                    dst[p] = UInt16(o.0 + 0.5)
                                    dst[p + 1] = UInt16(o.1 + 0.5)
                                    dst[p + 2] = UInt16(o.2 + 0.5)
                                }
                            }
                        }
                    }
                    initializedCount = n3
                }
                nra.apply(&base, width: w, height: h, preferGPU: preferGPU)
                filtered = base
            }

            let n3 = h * w * 3
            rpdBuf = [Float](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
                rgb.data.withUnsafeBufferPointer { srcBuf in
                    lut.withUnsafeBufferPointer { lutBuf in
                        let filtArr = filtered ?? []
                        let scp0Arr = bakedScp?[0] ?? []
                        let scp1Arr = bakedScp?[1] ?? []
                        let scp2Arr = bakedScp?[2] ?? []
                        let fallArr = fallField?.byRadius ?? []
                        let toneArr = (!deferTone ? pointTone : nil) ?? []
                        filtArr.withUnsafeBufferPointer { filtB in
                            scp0Arr.withUnsafeBufferPointer { s0B in
                                scp1Arr.withUnsafeBufferPointer { s1B in
                                    scp2Arr.withUnsafeBufferPointer { s2B in
                                        fallArr.withUnsafeBufferPointer { fB in
                                            toneArr.withUnsafeBufferPointer { tB in
                                                guard let src = srcBuf.baseAddress,
                                                      let lutPtr = lutBuf.baseAddress,
                                                      let dst = dstBuf.baseAddress else { return }
                                                let filtPtr = filtered != nil ? filtB.baseAddress : nil
                                                let s0Ptr = hasBakedScp ? s0B.baseAddress : nil
                                                let s1Ptr = hasBakedScp ? s1B.baseAddress : nil
                                                let s2Ptr = hasBakedScp ? s2B.baseAddress : nil
                                                let fallPtr = fallField != nil ? fB.baseAddress : nil
                                                let tonePtr = (!deferTone && pointTone != nil) ? tB.baseAddress : nil
                                                let effContrast = deferTone ? 0 : contrast
                                                let effHasOff = deferTone ? false : hasOff
                                                let effZone = deferTone ? ZoneAdjust.zero : zone
                                                parallelRows(h) { y in
                                                    let rOff = y * w * 3
                                                    let dy = Float(y - fallCy)
                                                    let dy2 = dy * dy
                                                    for x in 0..<w {
                                                        let p = rOff + x * 3
                                                        let base: (Float, Float, Float)
                                                        if let fp = filtPtr {
                                                            base = (Float(fp[p]), Float(fp[p + 1]), Float(fp[p + 2]))
                                                        } else {
                                                            base = fm.eval(
                                                                densityLutFast(src[p], lutPtr),
                                                                densityLutFast(src[p + 1], lutPtr),
                                                                densityLutFast(src[p + 2], lutPtr)
                                                            )
                                                        }
                                                        let fVal: Float = fallPtr != nil ? fallField!.atFast(ptr: fallPtr!, maxIdx: fallMaxIdx, dx: Float(x - fallCx), dy2: dy2) : 0
                                                        let v = applyAfterFast(
                                                            base,
                                                            hasBakedScp: hasBakedScp, scp0: s0Ptr, scp1: s1Ptr, scp2: s2Ptr,
                                                            hasBalOnly: hasBalOnly, balG0: balG0, balG1: balG1, balG2: balG2, balO0: balO0, balO1: balO1, balO2: balO2,
                                                            fallVal: fVal, fallMax: fallMax,
                                                            tonePtr: tonePtr,
                                                            contrast: effContrast, hasOff: effHasOff, off0: off0, off1: off1, off2: off2,
                                                            zone: effZone
                                                        )
                                                        dst[p] = v.0
                                                        dst[p + 1] = v.1
                                                        dst[p + 2] = v.2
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
                initializedCount = n3
            }
            filtered = nil
        }

        let n3 = h * w * 3
        if deferTone {
            switch tone {
            case .citras(let t): citrasTone(&rpdBuf, width: w, height: h, tone: t)
            case .ast(let t): astTone(&rpdBuf, width: w, height: h, tone: t)
            case .pfd(let t): pfdTone(&rpdBuf, width: w, height: h, tone: t)
            default: break
            }
            if preferGPU && w * h >= 500_000,
               let metal = MetalEngine.shared,
               let gpuOut = metal.finishRpdUnsharpLut(
                   rpd: rpdBuf, width: w, height: h,
                   contrast: contrast, offsets: off, zone: zone,
                   sharp: sharp, grey: grey, table: table
               ) {
                return gpuOut
            }
            if contrast != 0 || hasOff || zone.isActive {
                rpdBuf.withUnsafeMutableBufferPointer { buf in
                    guard let ptr = buf.baseAddress else { return }
                    let ck = contrast * 0.001
                    let hasZone = zone.isActive
                    parallelRows(h) { y in
                        let rOff = y * w * 3
                        for x in 0..<w {
                            let p = rOff + x * 3
                            var v0 = ptr[p], v1 = ptr[p + 1], v2 = ptr[p + 2]
                            if contrast != 0 {
                                v0 = min(max((v0 - contrastPivot) * ck + contrastPivot, 0), 4095)
                                v1 = min(max((v1 - contrastPivot) * ck + contrastPivot, 0), 4095)
                                v2 = min(max((v2 - contrastPivot) * ck + contrastPivot, 0), 4095)
                            }
                            if hasOff {
                                v0 = min(max(v0 + off0, 0), 4095)
                                v1 = min(max(v1 + off1, 0), 4095)
                                v2 = min(max(v2 + off2, 0), 4095)
                            }
                            if hasZone {
                                let z = applyZoneAdjust((v0, v1, v2), zone: zone)
                                v0 = z.0; v1 = z.1; v2 = z.2
                            }
                            ptr[p] = v0
                            ptr[p + 1] = v1
                            ptr[p + 2] = v2
                        }
                    }
                }
            }
        }

        let tblN = table.n
        let stride = 3 * w
        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            rpdBuf.withUnsafeBufferPointer { rpdB in
                table.data4.withUnsafeBufferPointer { tblBuf in
                    guard let rpdPtr = rpdB.baseAddress,
                          let tblPtr = tblBuf.baseAddress,
                          let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let rOff = y * stride
                        if sharp != 0 {
                            let uBase = rpdPtr.advanced(by: max(0, y - 1) * stride)
                            let vBase = rpdPtr.advanced(by: rOff)
                            let dBase = rpdPtr.advanced(by: min(h - 1, y + 1) * stride)
                            @inline(__always) func vBlur(_ x: Int) -> SIMD4<Float> {
                                let k = 3 * x
                                let u = SIMD4<Float>(uBase[k], uBase[k + 1], uBase[k + 2], 0)
                                let v = SIMD4<Float>(vBase[k], vBase[k + 1], vBase[k + 2], 0)
                                let d = SIMD4<Float>(dBase[k], dBase[k + 1], dBase[k + 2], 0)
                                return 0.25 * u + 0.5 * v + 0.25 * d
                            }
                            var prev = vBlur(0)
                            var cur = prev
                            for x in 0..<w {
                                let next = (x + 1 < w) ? vBlur(x + 1) : cur
                                let blur = 0.25 * prev + 0.5 * cur + 0.25 * next
                                let k = 3 * x
                                let s0 = vBase[k], s1 = vBase[k + 1], s2 = vBase[k + 2]
                                var p0 = min(max(s0 + sharp * (s0 - blur.x), 0), 4095)
                                var p1 = min(max(s1 + sharp * (s1 - blur.y), 0), 4095)
                                var p2 = min(max(s2 + sharp * (s2 - blur.z), 0), 4095)
                                prev = cur
                                cur = next
                                if grey {
                                    let mean = (p0 + p1 + p2) * (1.0 / 3.0)
                                    p0 = mean; p1 = mean; p2 = mean
                                }
                                let s = Table3D.lookup4(ptr: tblPtr, n: tblN, p0 / 4095.0, p1 / 4095.0, p2 / 4095.0)
                                let outIdx = rOff + k
                                dst[outIdx] = toU16(s.0)
                                dst[outIdx + 1] = toU16(s.1)
                                dst[outIdx + 2] = toU16(s.2)
                            }
                        } else {
                            for x in 0..<w {
                                let idx = rOff + 3 * x
                                var p0 = rpdPtr[idx]
                                var p1 = rpdPtr[idx + 1]
                                var p2 = rpdPtr[idx + 2]
                                if grey {
                                    let mean = (p0 + p1 + p2) * (1.0 / 3.0)
                                    p0 = mean; p1 = mean; p2 = mean
                                }
                                let s = Table3D.lookup4(ptr: tblPtr, n: tblN, p0 / 4095.0, p1 / 4095.0, p2 / 4095.0)
                                dst[idx] = toU16(s.0)
                                dst[idx + 1] = toU16(s.1)
                                dst[idx + 2] = toU16(s.2)
                            }
                        }
                    }
                }
            }
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }

    public static func computePostNraBase(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        nra: Nra?,
        preferGPU: Bool = true
    ) -> [UInt16] {
        let h = rgb.rows, w = rgb.cols
        let n3 = h * w * 3
        guard n3 > 0 else { return [] }
        let fm = FastMatrix3x10(matrix)
        var base = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            rgb.data.withUnsafeBufferPointer { srcBuf in
                lut.withUnsafeBufferPointer { lutBuf in
                    guard let src = srcBuf.baseAddress, let lutPtr = lutBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let rOff = y * w * 3
                        for x in 0..<w {
                            let p = rOff + x * 3
                            let o = fm.eval(
                                densityLutFast(src[p], lutPtr),
                                densityLutFast(src[p + 1], lutPtr),
                                densityLutFast(src[p + 2], lutPtr)
                            )
                            dst[p] = UInt16(o.0 + 0.5)
                            dst[p + 1] = UInt16(o.1 + 0.5)
                            dst[p + 2] = UInt16(o.2 + 0.5)
                        }
                    }
                }
            }
            initializedCount = n3
        }
        if let nra = nra {
            nra.apply(&base, width: w, height: h, preferGPU: preferGPU)
        }
        return base
    }

    /// Computes the adjustment-invariant RPD base directly from raw sensor RGB when NRA is disabled,
    /// preserving full unrounded Float precision after matrix evaluation to match `renderOemScp`.
    public static func computePostPfdBase(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        scpF: [[Float]]? = nil,
        scpU: [[UInt16]]? = nil,
        bal: Balance? = nil,
        falloff: Falloff? = nil,
        tone: ToneScale? = nil,
        preferGPU: Bool = true
    ) -> [Float] {
        let h = rgb.rows, w = rgb.cols
        let n3 = h * w * 3
        guard h > 0, w > 0, rgb.channels == 3, rgb.data.count == n3 else { return [] }
        let fm = FastMatrix3x10(matrix)
        let fallField = falloff?.field(width: w, height: h)

        let bakedScp = bakeScpAndBal(scpF: scpF, scpU: scpU, bal: bal)
        let hasBakedScp = bakedScp != nil
        let hasBalOnly = !hasBakedScp && bal != nil
        let balG0 = bal?.gain[0] ?? 1, balG1 = bal?.gain[1] ?? 1, balG2 = bal?.gain[2] ?? 1
        let balO0 = bal?.offset[0] ?? 0, balO1 = bal?.offset[1] ?? 0, balO2 = bal?.offset[2] ?? 0

        let pointTone: [Float]? = if case .point(let t) = tone { t } else { nil }
        let deferTone: Bool
        switch tone {
        case .citras, .ast, .pfd: deferTone = true
        default: deferTone = false
        }

        var rpdBuf: [Float]
        if deferTone && preferGPU && w * h >= 500_000,
           let metal = MetalEngine.shared,
           let front = metal.renderRpdFrontHalf(
               rgb: rgb,
               matrix: matrix,
               lut: lut,
               bakedScp: bakedScp,
               bal: bal,
               fallField: fallField,
               nraSigma: nil
           ) {
            rpdBuf = front
        } else {
            let fallMax = fallField?.maxVal ?? 4095
            let fallCx = fallField?.cx ?? 0
            let fallCy = fallField?.cy ?? 0
            let fallMaxIdx = (fallField?.byRadius.count ?? 1) - 1

            rpdBuf = [Float](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
                rgb.data.withUnsafeBufferPointer { srcBuf in
                    lut.withUnsafeBufferPointer { lutBuf in
                        let scp0Arr = bakedScp?[0] ?? []
                        let scp1Arr = bakedScp?[1] ?? []
                        let scp2Arr = bakedScp?[2] ?? []
                        let fallArr = fallField?.byRadius ?? []
                        let toneArr = (!deferTone ? pointTone : nil) ?? []
                        scp0Arr.withUnsafeBufferPointer { s0B in
                            scp1Arr.withUnsafeBufferPointer { s1B in
                                scp2Arr.withUnsafeBufferPointer { s2B in
                                    fallArr.withUnsafeBufferPointer { fB in
                                        toneArr.withUnsafeBufferPointer { tB in
                                            guard let src = srcBuf.baseAddress,
                                                  let lutPtr = lutBuf.baseAddress,
                                                  let dst = dstBuf.baseAddress else { return }
                                            let s0Ptr = hasBakedScp ? s0B.baseAddress : nil
                                            let s1Ptr = hasBakedScp ? s1B.baseAddress : nil
                                            let s2Ptr = hasBakedScp ? s2B.baseAddress : nil
                                            let fallPtr = fallField != nil ? fB.baseAddress : nil
                                            let tonePtr = (!deferTone && pointTone != nil) ? tB.baseAddress : nil
                                            parallelRows(h) { y in
                                                let rOff = y * w * 3
                                                let dy = Float(y - fallCy)
                                                let dy2 = dy * dy
                                                for x in 0..<w {
                                                    let p = rOff + x * 3
                                                    let bVal = fm.eval(
                                                        densityLutFast(src[p], lutPtr),
                                                        densityLutFast(src[p + 1], lutPtr),
                                                        densityLutFast(src[p + 2], lutPtr)
                                                    )
                                                    let fVal: Float = fallPtr != nil ? fallField!.atFast(ptr: fallPtr!, maxIdx: fallMaxIdx, dx: Float(x - fallCx), dy2: dy2) : 0
                                                    let v = applyAfterFast(
                                                        bVal,
                                                        hasBakedScp: hasBakedScp, scp0: s0Ptr, scp1: s1Ptr, scp2: s2Ptr,
                                                        hasBalOnly: hasBalOnly, balG0: balG0, balG1: balG1, balG2: balG2, balO0: balO0, balO1: balO1, balO2: balO2,
                                                        fallVal: fVal, fallMax: fallMax,
                                                        tonePtr: tonePtr,
                                                        contrast: 0, hasOff: false, off0: 0, off1: 0, off2: 0,
                                                        zone: .zero
                                                    )
                                                    dst[p] = v.0
                                                    dst[p + 1] = v.1
                                                    dst[p + 2] = v.2
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                initializedCount = n3
            }
        }

        if deferTone {
            switch tone {
            case .citras(let t): citrasTone(&rpdBuf, width: w, height: h, tone: t)
            case .ast(let t): astTone(&rpdBuf, width: w, height: h, tone: t)
            case .pfd(let t): pfdTone(&rpdBuf, width: w, height: h, tone: t)
            default: break
            }
        }
        return rpdBuf
    }

    /// Computes the adjustment-invariant RPD base after SCP, balance, falloff, and tone scale
    /// (including deferred CITRAS/AST/PFD tone passes).
    /// Caching this allows interactive slider drags to skip SCP/balance/falloff/PFD completely.
    public static func computePostPfdBase(
        base: [UInt16],
        rows h: Int,
        cols w: Int,
        scpF: [[Float]]? = nil,
        scpU: [[UInt16]]? = nil,
        bal: Balance? = nil,
        falloff: Falloff? = nil,
        tone: ToneScale? = nil
    ) -> [Float] {
        let n3 = h * w * 3
        guard h > 0, w > 0, base.count == n3 else { return [] }
        let fallField = falloff?.field(width: w, height: h)

        let bakedScp = bakeScpAndBal(scpF: scpF, scpU: scpU, bal: bal)
        let hasBakedScp = bakedScp != nil
        let hasBalOnly = !hasBakedScp && bal != nil
        let balG0 = bal?.gain[0] ?? 1, balG1 = bal?.gain[1] ?? 1, balG2 = bal?.gain[2] ?? 1
        let balO0 = bal?.offset[0] ?? 0, balO1 = bal?.offset[1] ?? 0, balO2 = bal?.offset[2] ?? 0

        let pointTone: [Float]? = if case .point(let t) = tone { t } else { nil }
        let deferTone: Bool
        switch tone {
        case .citras, .ast, .pfd: deferTone = true
        default: deferTone = false
        }

        let fallMax = fallField?.maxVal ?? 4095
        let fallCx = fallField?.cx ?? 0
        let fallCy = fallField?.cy ?? 0
        let fallMaxIdx = (fallField?.byRadius.count ?? 1) - 1

        var rpdBuf = [Float](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            let scp0Arr = bakedScp?[0] ?? []
            let scp1Arr = bakedScp?[1] ?? []
            let scp2Arr = bakedScp?[2] ?? []
            let fallArr = fallField?.byRadius ?? []
            let toneArr = (!deferTone ? pointTone : nil) ?? []
            base.withUnsafeBufferPointer { bB in
                scp0Arr.withUnsafeBufferPointer { s0B in
                    scp1Arr.withUnsafeBufferPointer { s1B in
                        scp2Arr.withUnsafeBufferPointer { s2B in
                            fallArr.withUnsafeBufferPointer { fB in
                                toneArr.withUnsafeBufferPointer { tB in
                                    guard let fp = bB.baseAddress, let dst = dstBuf.baseAddress else { return }
                                    let s0Ptr = hasBakedScp ? s0B.baseAddress : nil
                                    let s1Ptr = hasBakedScp ? s1B.baseAddress : nil
                                    let s2Ptr = hasBakedScp ? s2B.baseAddress : nil
                                    let fallPtr = fallField != nil ? fB.baseAddress : nil
                                    let tonePtr = (!deferTone && pointTone != nil) ? tB.baseAddress : nil
                                    parallelRows(h) { y in
                                        let rOff = y * w * 3
                                        let dy = Float(y - fallCy)
                                        let dy2 = dy * dy
                                        for x in 0..<w {
                                            let p = rOff + x * 3
                                            let bVal = (Float(fp[p]), Float(fp[p + 1]), Float(fp[p + 2]))
                                            let fVal: Float = fallPtr != nil ? fallField!.atFast(ptr: fallPtr!, maxIdx: fallMaxIdx, dx: Float(x - fallCx), dy2: dy2) : 0
                                            let v = applyAfterFast(
                                                bVal,
                                                hasBakedScp: hasBakedScp, scp0: s0Ptr, scp1: s1Ptr, scp2: s2Ptr,
                                                hasBalOnly: hasBalOnly, balG0: balG0, balG1: balG1, balG2: balG2, balO0: balO0, balO1: balO1, balO2: balO2,
                                                fallVal: fVal, fallMax: fallMax,
                                                tonePtr: tonePtr,
                                                contrast: 0, hasOff: false, off0: 0, off1: 0, off2: 0,
                                                zone: .zero
                                            )
                                            dst[p] = v.0
                                            dst[p + 1] = v.1
                                            dst[p + 2] = v.2
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            initializedCount = n3
        }

        if deferTone {
            switch tone {
            case .citras(let t): citrasTone(&rpdBuf, width: w, height: h, tone: t)
            case .ast(let t): astTone(&rpdBuf, width: w, height: h, tone: t)
            case .pfd(let t): pfdTone(&rpdBuf, width: w, height: h, tone: t)
            default: break
            }
        }
        return rpdBuf
    }

    /// Applies user adjustments (contrast, RGB/density offsets, zones, unsharp mask, grey, 3D LUT)
    /// onto a cached post-PFD RPD buffer without mutating the input array.
    public static func renderFromPostPfdBase(
        postPfd: [Float],
        rows h: Int,
        cols w: Int,
        table: Table3D,
        adj: Adjust? = nil,
        grey: Bool = false,
        preferGPU: Bool = true
    ) -> ImageU16 {
        let n3 = h * w * 3
        guard h > 0, w > 0, postPfd.count == n3 else { return ImageU16(rows: h, cols: w, channels: 3) }
        let contrast = adj?.contrastSlope ?? 0
        let off = adj?.offsets
        let off0 = off?.0 ?? 0, off1 = off?.1 ?? 0, off2 = off?.2 ?? 0
        let hasOff = off0 != 0 || off1 != 0 || off2 != 0
        let zone = adj?.zoneAdjust ?? .zero
        let sharp = adj?.sharpAmount ?? 0

        if preferGPU && w * h >= 500_000,
           let metal = MetalEngine.shared,
           let gpuOut = metal.finishRpdUnsharpLut(
               rpd: postPfd,
               width: w,
               height: h,
               contrast: contrast,
               offsets: off,
               zone: zone,
               sharp: sharp,
               grey: grey,
               table: table
           ) {
            return gpuOut
        }

        let rpdBuf: [Float]
        if contrast != 0 || hasOff || zone.isActive {
            let ck = contrast * 0.001
            let hasZone = zone.isActive
            rpdBuf = [Float](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
                postPfd.withUnsafeBufferPointer { srcB in
                    guard let src = srcB.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let rOff = y * w * 3
                        for x in 0..<w {
                            let p = rOff + x * 3
                            var v0 = src[p], v1 = src[p + 1], v2 = src[p + 2]
                            if contrast != 0 {
                                v0 = min(max((v0 - contrastPivot) * ck + contrastPivot, 0), 4095)
                                v1 = min(max((v1 - contrastPivot) * ck + contrastPivot, 0), 4095)
                                v2 = min(max((v2 - contrastPivot) * ck + contrastPivot, 0), 4095)
                            }
                            if hasOff {
                                v0 = min(max(v0 + off0, 0), 4095)
                                v1 = min(max(v1 + off1, 0), 4095)
                                v2 = min(max(v2 + off2, 0), 4095)
                            }
                            if hasZone {
                                let z = applyZoneAdjust((v0, v1, v2), zone: zone)
                                v0 = z.0; v1 = z.1; v2 = z.2
                            }
                            dst[p] = v0; dst[p + 1] = v1; dst[p + 2] = v2
                        }
                    }
                }
                initializedCount = n3
            }
        } else {
            rpdBuf = postPfd
        }

        let tblN = table.n
        let stride = 3 * w
        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            rpdBuf.withUnsafeBufferPointer { rpdB in
                table.data4.withUnsafeBufferPointer { tblBuf in
                    guard let rpdPtr = rpdB.baseAddress, let tblPtr = tblBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let rOff = y * stride
                        if sharp != 0 {
                            let uBase = rpdPtr.advanced(by: max(0, y - 1) * stride)
                            let vBase = rpdPtr.advanced(by: rOff)
                            let dBase = rpdPtr.advanced(by: min(h - 1, y + 1) * stride)
                            @inline(__always) func vBlur(_ x: Int) -> SIMD4<Float> {
                                let k = 3 * x
                                let u = SIMD4<Float>(uBase[k], uBase[k + 1], uBase[k + 2], 0)
                                let v = SIMD4<Float>(vBase[k], vBase[k + 1], vBase[k + 2], 0)
                                let d = SIMD4<Float>(dBase[k], dBase[k + 1], dBase[k + 2], 0)
                                return 0.25 * u + 0.5 * v + 0.25 * d
                            }
                            var prev = vBlur(0)
                            var cur = prev
                            for x in 0..<w {
                                let next = (x + 1 < w) ? vBlur(x + 1) : cur
                                let blur = 0.25 * prev + 0.5 * cur + 0.25 * next
                                let k = 3 * x
                                let s0 = vBase[k], s1 = vBase[k + 1], s2 = vBase[k + 2]
                                var p0 = min(max(s0 + sharp * (s0 - blur.x), 0), 4095)
                                var p1 = min(max(s1 + sharp * (s1 - blur.y), 0), 4095)
                                var p2 = min(max(s2 + sharp * (s2 - blur.z), 0), 4095)
                                prev = cur; cur = next
                                if grey {
                                    let mean = (p0 + p1 + p2) * (1.0 / 3.0)
                                    p0 = mean; p1 = mean; p2 = mean
                                }
                                let s = Table3D.lookup4(ptr: tblPtr, n: tblN, p0 / 4095.0, p1 / 4095.0, p2 / 4095.0)
                                let outIdx = rOff + k
                                dst[outIdx] = toU16(s.0)
                                dst[outIdx + 1] = toU16(s.1)
                                dst[outIdx + 2] = toU16(s.2)
                            }
                        } else {
                            for x in 0..<w {
                                let idx = rOff + 3 * x
                                var p0 = rpdPtr[idx], p1 = rpdPtr[idx + 1], p2 = rpdPtr[idx + 2]
                                if grey {
                                    let mean = (p0 + p1 + p2) * (1.0 / 3.0)
                                    p0 = mean; p1 = mean; p2 = mean
                                }
                                let s = Table3D.lookup4(ptr: tblPtr, n: tblN, p0 / 4095.0, p1 / 4095.0, p2 / 4095.0)
                                dst[idx] = toU16(s.0)
                                dst[idx + 1] = toU16(s.1)
                                dst[idx + 2] = toU16(s.2)
                            }
                        }
                    }
                }
            }
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }

    public static func renderFromPostNraBase(
        base: [UInt16],
        rows h: Int,
        cols w: Int,
        table: Table3D,
        scpF: [[Float]]? = nil,
        scpU: [[UInt16]]? = nil,
        bal: Balance? = nil,
        falloff: Falloff? = nil,
        tone: ToneScale? = nil,
        adj: Adjust? = nil,
        grey: Bool = false,
        preferGPU: Bool = true
    ) -> ImageU16 {
        let n3 = h * w * 3
        if h == 0 || w == 0 || base.count != n3 { return ImageU16(rows: h, cols: w, channels: 3) }
        let postPfd = computePostPfdBase(
            base: base,
            rows: h,
            cols: w,
            scpF: scpF,
            scpU: scpU,
            bal: bal,
            falloff: falloff,
            tone: tone
        )
        return renderFromPostPfdBase(
            postPfd: postPfd,
            rows: h,
            cols: w,
            table: table,
            adj: adj,
            grey: grey,
            preferGPU: preferGPU
        )
    }

    public static func rpdField(
        rgb: ImageU16,
        matrix: Matrix3x10,
        lut: [Float],
        scpF: [[Float]]? = nil,
        scpU: [[UInt16]]? = nil,
        bal: Balance? = nil,
        adj: Adjust? = nil
    ) -> [Float] {
        let h = rgb.rows
        let w = rgb.cols
        if h == 0 || w == 0 { return [] }
        let contrast = adj?.contrastSlope ?? 0
        let off = adj?.offsets
        let off0 = off?.0 ?? 0, off1 = off?.1 ?? 0, off2 = off?.2 ?? 0
        let hasOff = off0 != 0 || off1 != 0 || off2 != 0
        let zone = adj?.zoneAdjust ?? .zero
        let sharp = adj?.sharpAmount ?? 0
        let fm = FastMatrix3x10(matrix)
        let bakedScp = bakeScpAndBal(scpF: scpF, scpU: scpU, bal: bal)
        let hasBakedScp = bakedScp != nil
        let hasBalOnly = !hasBakedScp && bal != nil
        let balG0 = bal?.gain[0] ?? 1, balG1 = bal?.gain[1] ?? 1, balG2 = bal?.gain[2] ?? 1
        let balO0 = bal?.offset[0] ?? 0, balO1 = bal?.offset[1] ?? 0, balO2 = bal?.offset[2] ?? 0

        let n3 = h * w * 3
        let rpd = [Float](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            rgb.data.withUnsafeBufferPointer { srcBuf in
                lut.withUnsafeBufferPointer { lutBuf in
                    let scp0Arr = bakedScp?[0] ?? []
                    let scp1Arr = bakedScp?[1] ?? []
                    let scp2Arr = bakedScp?[2] ?? []
                    scp0Arr.withUnsafeBufferPointer { s0B in
                        scp1Arr.withUnsafeBufferPointer { s1B in
                            scp2Arr.withUnsafeBufferPointer { s2B in
                                guard let src = srcBuf.baseAddress, let lutPtr = lutBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                                let s0Ptr = hasBakedScp ? s0B.baseAddress : nil
                                let s1Ptr = hasBakedScp ? s1B.baseAddress : nil
                                let s2Ptr = hasBakedScp ? s2B.baseAddress : nil
                                parallelRows(h) { y in
                                    let rOff = y * w * 3
                                    for x in 0..<w {
                                        let p = rOff + 3 * x
                                        let b = fm.eval(
                                            densityLutFast(src[p], lutPtr),
                                            densityLutFast(src[p + 1], lutPtr),
                                            densityLutFast(src[p + 2], lutPtr)
                                        )
                                        let v = applyAfterFast(
                                            b,
                                            hasBakedScp: hasBakedScp, scp0: s0Ptr, scp1: s1Ptr, scp2: s2Ptr,
                                            hasBalOnly: hasBalOnly, balG0: balG0, balG1: balG1, balG2: balG2, balO0: balO0, balO1: balO1, balO2: balO2,
                                            fallVal: 0, fallMax: 4095,
                                            tonePtr: nil,
                                            contrast: contrast, hasOff: hasOff, off0: off0, off1: off1, off2: off2,
                                            zone: zone
                                        )
                                        dst[p] = v.0
                                        dst[p + 1] = v.1
                                        dst[p + 2] = v.2
                                    }
                                }
                            }
                        }
                    }
                }
            }
            initializedCount = n3
        }
        if sharp == 0 { return rpd }

        let stride = 3 * w
        return [Float](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            rpd.withUnsafeBufferPointer { srcBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                parallelRows(h) { y in
                    let rOff = y * stride
                    let uBase = src.advanced(by: max(0, y - 1) * stride)
                    let vBase = src.advanced(by: rOff)
                    let dBase = src.advanced(by: min(h - 1, y + 1) * stride)
                    let outRow = dst.advanced(by: rOff)
                    @inline(__always) func vBlur(_ x: Int) -> SIMD4<Float> {
                        let k = 3 * x
                        let u = SIMD4<Float>(uBase[k], uBase[k + 1], uBase[k + 2], 0)
                        let v = SIMD4<Float>(vBase[k], vBase[k + 1], vBase[k + 2], 0)
                        let d = SIMD4<Float>(dBase[k], dBase[k + 1], dBase[k + 2], 0)
                        return 0.25 * u + 0.5 * v + 0.25 * d
                    }
                    var prev = vBlur(0)
                    var cur = prev
                    for x in 0..<w {
                        let next = (x + 1 < w) ? vBlur(x + 1) : cur
                        let blur = 0.25 * prev + 0.5 * cur + 0.25 * next
                        let k = 3 * x
                        let s0 = vBase[k], s1 = vBase[k + 1], s2 = vBase[k + 2]
                        outRow[k] = min(max(s0 + sharp * (s0 - blur.x), 0), 4095)
                        outRow[k + 1] = min(max(s1 + sharp * (s1 - blur.y), 0), 4095)
                        outRow[k + 2] = min(max(s2 + sharp * (s2 - blur.z), 0), 4095)
                        prev = cur
                        cur = next
                    }
                }
            }
            initializedCount = n3
        }
    }

    public static func toGrey(_ rgb: ImageU16) -> PlaneU16 {
        var out = PlaneU16(rows: rgb.rows, cols: rgb.cols)
        let n = rgb.rows * rgb.cols
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(rgb.rows) { y in
                let pOff = y * rgb.cols
                for x in 0..<rgb.cols {
                    let i = pOff + x
                    let s = i * 3
                    let luma = Float(rgb.data[s]) * 0.2126 + Float(rgb.data[s + 1]) * 0.7152 + Float(rgb.data[s + 2]) * 0.0722
                    dst[i] = UInt16(min(max(luma + 0.5, 0), 65535))
                }
            }
        }
        _ = n
        return out
    }

    private static func pfdTone(_ rpd: inout [Float], width w: Int, height h: Int, tone t: [Float]) {
        guard w > 0, h > 0 else { return }
        let lut = t.prefix(4096).map { Int16(min(max(floor($0 + 0.5), 0), 4095)) }
        Pfd.defaultConfig.apply(&rpd, width: w, height: h, lut: lut)
    }

    private static func astTone(_ rpd: inout [Float], width w: Int, height h: Int, tone t: [Float]) {
        guard w > 0, h > 0 else { return }
        let lut = t.prefix(4096).map { Int16(min(max(floor($0 + 0.5), 0), 4095)) }
        let gains = Ast.defaultConfig.gains(lut: lut)
        rpd.withUnsafeMutableBufferPointer { buf in
            parallelRows(h) { y in
                let off = y * w * 3
                for x in 0..<w {
                    let p = off + 3 * x
                    let o = Ast.apply(
                        (Int32(buf[p] + 0.5), Int32(buf[p + 1] + 0.5), Int32(buf[p + 2] + 0.5)),
                        lut: lut,
                        gains: gains
                    )
                    buf[p] = min(max(Float(o.0), 0), 4095)
                    buf[p + 1] = min(max(Float(o.1), 0), 4095)
                    buf[p + 2] = min(max(Float(o.2), 0), 4095)
                }
            }
        }
    }

    private static func citrasTone(_ rpd: inout [Float], width w: Int, height h: Int, tone t: [Float]) {
        guard w > 0, h > 0 else { return }
        let pxCount = w * h
        let n = [Int16](unsafeUninitializedCapacity: pxCount) { dstBuf, initializedCount in
            rpd.withUnsafeBufferPointer { srcBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                parallelRows(h) { y in
                    let rowBase = y * w
                    for x in 0..<w {
                        let i = rowBase + x
                        let p = i * 3
                        let s = Int32(src[p] + 0.5) + Int32(src[p + 1] + 0.5) + Int32(src[p + 2] + 0.5)
                        dst[i] = Int16((s + 1) / 3)
                    }
                }
            }
            initializedCount = pxCount
        }
        let lut = t.prefix(4096).map { Int16(min(max(floor($0 + 0.5), 0), 4095)) }
        let delta = Citras.defaultConfig.delta(neutral: n, width: w, height: h, lut: lut)
        rpd.withUnsafeMutableBufferPointer { buf in
            delta.withUnsafeBufferPointer { dBuf in
                guard let ptr = buf.baseAddress, let dPtr = dBuf.baseAddress else { return }
                parallelRows(h) { y in
                    let rowBase = y * w
                    for x in 0..<w {
                        let idx = rowBase + x
                        let dv = Float(dPtr[idx])
                        let p = idx * 3
                        ptr[p] = min(max(ptr[p] + dv, 0), 4095)
                        ptr[p + 1] = min(max(ptr[p + 1] + dv, 0), 4095)
                        ptr[p + 2] = min(max(ptr[p + 2] + dv, 0), 4095)
                    }
                }
            }
        }
    }

    private static let rawLog2Lut: [Float] = (0..<65536).map { i in
        log2f(max(Float(i) - rawBlack, 1.0))
    }

    /// Applies the Pakon separable 3x3 `[1/4, 1/2, 1/4]` unsharp mask in log2 density space
    /// (`d = log2(max(raw - 300, 1))`, `d' = d + amount * (d - blur(d))`, `out = 300 + exp2(d')`)
    /// so linear raw negative exports (Linear DNG / NLP) sharpen identically across shadows and
    /// highlights without black-floor clipping or inversion halos.
    public static func unsharpRawLinear(_ rgb: ImageU16, amount: Float) -> ImageU16 {
        guard amount > 0, rgb.rows > 0, rgb.cols > 0, rgb.channels == 3 else { return rgb }
        let h = rgb.rows
        let w = rgb.cols
        let rowLen = w * 3
        let maxLog2: Float = log2f(65535.0 - rawBlack)
        var out = ImageU16(uninitializedRows: h, cols: w, channels: 3)

        rawLog2Lut.withUnsafeBufferPointer { lutBuf in
            rgb.data.withUnsafeBufferPointer { srcBuf in
                out.data.withUnsafeMutableBufferPointer { dstBuf in
                    guard let lut = lutBuf.baseAddress,
                          let src = srcBuf.baseAddress,
                          let dst = dstBuf.baseAddress else { return }

                    parallelRowRanges(h) { yRange in
                        var vRow = [Float](repeating: 0, count: rowLen)
                        var outLog = [Float](repeating: 0, count: rowLen)
                        var outLin = [Float](repeating: 0, count: rowLen)
                        var count32 = Int32(rowLen)

                        vRow.withUnsafeMutableBufferPointer { vBuf in
                            outLog.withUnsafeMutableBufferPointer { logBuf in
                                outLin.withUnsafeMutableBufferPointer { linBuf in
                                    guard let vp = vBuf.baseAddress,
                                          let lp = logBuf.baseAddress,
                                          let ep = linBuf.baseAddress else { return }

                                    for y in yRange {
                                        let uOff = max(0, y - 1) * rowLen
                                        let yOff = y * rowLen
                                        let dOff = min(h - 1, y + 1) * rowLen

                                        for k in 0..<rowLen {
                                            vp[k] = 0.25 * lut[Int(src[uOff + k])]
                                                + 0.5 * lut[Int(src[yOff + k])]
                                                + 0.25 * lut[Int(src[dOff + k])]
                                        }

                                        if w == 1 {
                                            for c in 0..<3 {
                                                let s = lut[Int(src[yOff + c])]
                                                let sharpened = s + amount * (s - vp[c])
                                                lp[c] = min(max(sharpened, 0.0), maxLog2)
                                            }
                                        } else {
                                            // x = 0 (left border replicated)
                                            for c in 0..<3 {
                                                let blur = 0.75 * vp[c] + 0.25 * vp[3 + c]
                                                let s = lut[Int(src[yOff + c])]
                                                lp[c] = min(max(s + amount * (s - blur), 0.0), maxLog2)
                                            }
                                            // interior x = 1 ..< w - 1
                                            if w > 2 {
                                                for x in 1..<(w - 1) {
                                                    let p = x * 3
                                                    for c in 0..<3 {
                                                        let blur = 0.25 * vp[p - 3 + c] + 0.5 * vp[p + c] + 0.25 * vp[p + 3 + c]
                                                        let s = lut[Int(src[yOff + p + c])]
                                                        lp[p + c] = min(max(s + amount * (s - blur), 0.0), maxLog2)
                                                    }
                                                }
                                            }
                                            // x = w - 1 (right border replicated)
                                            let last = (w - 1) * 3
                                            for c in 0..<3 {
                                                let blur = 0.25 * vp[last - 3 + c] + 0.75 * vp[last + c]
                                                let s = lut[Int(src[yOff + last + c])]
                                                lp[last + c] = min(max(s + amount * (s - blur), 0.0), maxLog2)
                                            }
                                        }

                                        vvexp2f(ep, lp, &count32)
                                        for k in 0..<rowLen {
                                            let v = ep[k] + rawBlack + 0.5
                                            dst[yOff + k] = UInt16(min(max(v, rawBlack + 1.0), 65535.0))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return out
    }
}
