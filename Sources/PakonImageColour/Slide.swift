import Foundation
import PakonImageCore
import PakonImageMetal

public enum Slide {
    public static let defaultFlare: Float = 0.5

    /// Applies tonal zone and highlight/shadow color adjustments in 12-bit gamma-1.8 ROMM RGB (`0...4095`).
    /// Neutral code mappings from sRGB: 16->220, 48->579, 64->786, 128->1747, 160->2291, 190->2832, 204->3094, 220->3401, 250->3994.
    /// Kept in exact parity with `applySlideZoneAdjustMSL` in `MetalShaders.swift`.
    @inline(__always)
    public static func applyRommZoneAdjust(_ v: (Float, Float, Float), zone: ZoneAdjust) -> (Float, Float, Float) {
        if !zone.isActive { return v }
        var o0 = v.0, o1 = v.1, o2 = v.2
        if zone.lights != 0 || zone.darks != 0 {
            let n = (o0 + o1 + o2) * (1.0 / 3.0)
            let wHi = zone.lights >= 0
                ? Colour.smoothstep01(1750.0, 1.0 / 1200.0, n)
                : (0.40 * Colour.smoothstep01(1750.0, 1.0 / 1100.0, n) + 0.60 * Colour.smoothstep01(2300.0, 1.0 / 1600.0, n))
            let wSh = 1.0 - Colour.smoothstep01(580.0, 1.0 / 1170.0, n)
            let dn = zone.lights * wHi + zone.darks * wSh
            o0 = min(max(o0 + dn, 0.0), 4095.0)
            o1 = min(max(o1 + dn, 0.0), 4095.0)
            o2 = min(max(o2 + dn, 0.0), 4095.0)
        }
        if zone.whites != 0 || zone.blacks != 0 {
            let nW = (o0 + o1 + o2) * (1.0 / 3.0)
            let wWht = zone.whites >= 0
                ? Colour.smoothstep01(2750.0, 1.0 / 1100.0, nW)
                : (0.35 * Colour.smoothstep01(2750.0, 1.0 / 1000.0, nW) + 0.65 * Colour.smoothstep01(3100.0, 1.0 / 995.0, nW))
            let wBlk = 1.0 - Colour.smoothstep01(220.0, 1.0 / 580.0, nW)
            let dnW = zone.whites * wWht + zone.blacks * wBlk
            o0 = min(max(o0 + dnW, 0.0), 4095.0)
            o1 = min(max(o1 + dnW, 0.0), 4095.0)
            o2 = min(max(o2 + dnW, 0.0), 4095.0)
        }
        if zone.hasColor {
            let n2 = (o0 + o1 + o2) * (1.0 / 3.0)
            // Keep highlight color tint active across sRGB 160..255 (ROMM 2250..4095) with full strength above sRGB 220 (~3400).
            let wHiCol = Colour.smoothstep01(2250.0, 1.0 / 1150.0, n2)
            let wShCol = (1.0 - Colour.smoothstep01(580.0, 1.0 / 1170.0, n2))
                * Colour.smoothstep01(220.0, 1.0 / 360.0, n2)
            o0 = min(max(o0 + zone.hi0 * wHiCol + zone.sh0 * wShCol, 0.0), 4095.0)
            o1 = min(max(o1 + zone.hi1 * wHiCol + zone.sh1 * wShCol, 0.0), 4095.0)
            o2 = min(max(o2 + zone.hi2 * wHiCol + zone.sh2 * wShCol, 0.0), 4095.0)
        }
        return (o0, o1, o2)
    }

    /// Precomputed 65,536-entry exact-density LUT for every UInt16 value 0...65535.
    private static let densityExactU16Lut: [Float] = (0..<65536).map { Colour.densityExact(Float($0)) }

    @inline(__always)
    private static func densityExactFast(_ raw: UInt16, flare: Float, lutPtr: UnsafePointer<Float>) -> Float {
        if flare == 0 {
            return lutPtr[Int(raw)]
        }
        let v = Float(raw) - flare
        if v <= 301.0 { return lutPtr[0] }
        if v < 400.0 { return Colour.densityExact(v) }
        let idx = min(Int(v), 65534)
        let frac = v - Float(idx)
        return lutPtr[idx] + frac * (lutPtr[idx + 1] - lutPtr[idx])
    }

    public static func findSlideGaps(rgb: ImageU16, minRows: Int = 80, k: Double = 3.0) -> [(Int, Int)] {
        let cols = rgb.cols
        let rows = rgb.rows
        let c0 = cols / 8
        let c1 = cols - cols / 8
        guard rows > 0, c1 > c0 else { return [] }
        let nCols = (c1 - c0 + 4) / 5
        let rowStride = cols * 3

        var p95 = [Float](unsafeUninitializedCapacity: rows) { _, initializedCount in
            initializedCount = rows
        }
        rgb.data.withUnsafeBufferPointer { srcBuf in
            p95.withUnsafeMutableBufferPointer { dstBuf in
                guard let srcBase = srcBuf.baseAddress, let dstBase = dstBuf.baseAddress else { return }
                parallelRowRanges(rows) { yRange in
                    var lum = [Float](unsafeUninitializedCapacity: nCols) { _, initializedCount in
                        initializedCount = nCols
                    }
                    for y in yRange {
                        let rowOff = y * rowStride
                        lum.withUnsafeMutableBufferPointer { lumBuf in
                            guard let lumPtr = lumBuf.baseAddress else { return }
                            var idx = 0
                            var x = c0
                            while x < c1 {
                                let p = rowOff + 3 * x
                                lumPtr[idx] = Stats.mean3(Float(srcBase[p]), Float(srcBase[p + 1]), Float(srcBase[p + 2])) - rawBlack
                                idx += 1
                                x += 5
                            }
                        }
                        dstBase[y] = Stats.percentile(&lum, 95.0)
                    }
                }
            }
        }
        var p95Copy = p95
        let p1 = Double(Stats.percentile(&p95Copy, 1.0))
        let thr = Float(k * max(p1, 1.0))
        let dark = p95.map { $0 < thr }
        var out: [(Int, Int)] = []
        var i = 0
        while i < dark.count {
            if dark[i] {
                let a = i
                while i < dark.count && dark[i] { i += 1 }
                if i - a >= minRows {
                    out.append((a, i - 1))
                }
            } else {
                i += 1
            }
        }
        return out
    }

    public static func measureSlideFlare(rgb: ImageU16, strength: Float = defaultFlare, gaps: [(Int, Int)]? = nil) -> [Float] {
        let usedGaps = gaps ?? findSlideGaps(rgb: rgb, minRows: 80, k: 3.0)
        if strength <= 0.0 || usedGaps.isEmpty {
            return [0, 0, 0]
        }
        guard rgb.rows > 0 else { return [0, 0, 0] }
        let cols = rgb.cols
        let c0 = cols / 8
        let c1 = cols - cols / 8
        var ch: [[Float]] = [[], [], []]
        for (a0, b0) in usedGaps {
            let a = max(0, a0)
            let b = min(rgb.rows - 1, b0)
            if a > b { continue }
            for r in a...b {
                let rowOff = r * cols * 3
                var x = c0
                while x < c1 {
                    let p = rowOff + 3 * x
                    ch[0].append(Float(rgb.data[p]))
                    ch[1].append(Float(rgb.data[p + 1]))
                    ch[2].append(Float(rgb.data[p + 2]))
                    x += 4
                }
            }
        }
        guard !ch[0].isEmpty else { return [0, 0, 0] }
        let floorVal = Float(64000.0 * pow(10.0, -3.5))
        let capVal = Float(64000.0 * pow(10.0, -2.0))
        return (0..<3).map { c in
            let level = min(Stats.median(&ch[c]) - rawBlack, capVal)
            return strength * max(level - floorVal, 0.0)
        }
    }

    public static func renderSlide(rgb: ImageU16, slidePath sp: SlidePath, flare: [Float]? = nil, preferGPU: Bool = true) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        if h == 0 || w == 0 { return ImageU16(rows: h, cols: w, channels: 3) }
        if preferGPU, w * h >= 500_000,
           let gpuOut = MetalEngine.shared?.renderSlide(
               rgb: rgb, slidePath: sp, densityLut: densityExactU16Lut, flare: flare, adj: nil, table: sp.romm
           ) {
            return gpuOut
        }
        let f0 = flare?[0] ?? 0, f1 = flare?[1] ?? 0, f2 = flare?[2] ?? 0
        let fm = Colour.FastMatrix3x10(sp.posMatrix)
        let n3 = h * w * 3
        let clutN = sp.link.clut.n
        let rommN = sp.romm.n
        let inpNm1 = (sp.link.inp[0].count - 1, sp.link.inp[1].count - 1, sp.link.inp[2].count - 1)
        let outNm1 = (sp.link.outp[0].count - 1, sp.link.outp[1].count - 1, sp.link.outp[2].count - 1)
        let inv4095: Float = 1.0 / 4095.0

        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            rgb.data.withUnsafeBufferPointer { srcBuf in
                densityExactU16Lut.withUnsafeBufferPointer { dLutBuf in
                    sp.link.inp[0].withUnsafeBufferPointer { in0B in
                        sp.link.inp[1].withUnsafeBufferPointer { in1B in
                            sp.link.inp[2].withUnsafeBufferPointer { in2B in
                                sp.link.clut.data4.withUnsafeBufferPointer { clutBuf in
                                    sp.link.outp[0].withUnsafeBufferPointer { out0B in
                                        sp.link.outp[1].withUnsafeBufferPointer { out1B in
                                            sp.link.outp[2].withUnsafeBufferPointer { out2B in
                                                sp.romm.data4.withUnsafeBufferPointer { rommBuf in
                                                    guard let src = srcBuf.baseAddress,
                                                          let dLut = dLutBuf.baseAddress,
                                                          let in0 = in0B.baseAddress, let in1 = in1B.baseAddress, let in2 = in2B.baseAddress,
                                                          let clutPtr = clutBuf.baseAddress,
                                                          let out0 = out0B.baseAddress, let out1 = out1B.baseAddress, let out2 = out2B.baseAddress,
                                                          let rommPtr = rommBuf.baseAddress,
                                                          let dst = dstBuf.baseAddress else { return }
                                                    parallelRows(h) { y in
                                                        let off = y * w * 3
                                                        for x in 0..<w {
                                                            let p = off + 3 * x
                                                            let d0 = densityExactFast(src[p], flare: f0, lutPtr: dLut)
                                                            let d1 = densityExactFast(src[p + 1], flare: f1, lutPtr: dLut)
                                                            let d2 = densityExactFast(src[p + 2], flare: f2, lutPtr: dLut)
                                                            let cmy = fm.eval(d0, d1, d2)
                                                            let i0 = ICCLink.interpPtr(cmy.0 * inv4095, in0, inpNm1.0)
                                                            let i1 = ICCLink.interpPtr(cmy.1 * inv4095, in1, inpNm1.1)
                                                            let i2 = ICCLink.interpPtr(cmy.2 * inv4095, in2, inpNm1.2)
                                                            let m = Table3D.lookup4(ptr: clutPtr, n: clutN, i0, i1, i2)
                                                            let r0 = ICCLink.interpPtr(m.0, out0, outNm1.0)
                                                            let r1 = ICCLink.interpPtr(m.1, out1, outNm1.1)
                                                            let r2 = ICCLink.interpPtr(m.2, out2, outNm1.2)
                                                            let srgb = Table3D.lookup4(ptr: rommPtr, n: rommN, r0, r1, r2)
                                                            dst[p] = Colour.toU16(srgb.0)
                                                            dst[p + 1] = Colour.toU16(srgb.1)
                                                            dst[p + 2] = Colour.toU16(srgb.2)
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
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }

    public static func renderSlideAdjusted(rgb: ImageU16, slidePath sp: SlidePath, flare: [Float]? = nil, adj: Adjust, table: Table3D, preferGPU: Bool = true) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        if h == 0 || w == 0 { return ImageU16(rows: h, cols: w, channels: 3) }
        if preferGPU, w * h >= 500_000,
           let gpuOut = MetalEngine.shared?.renderSlide(
               rgb: rgb, slidePath: sp, densityLut: densityExactU16Lut, flare: flare, adj: adj, table: table
           ) {
            return gpuOut
        }
        let f0 = flare?[0] ?? 0, f1 = flare?[1] ?? 0, f2 = flare?[2] ?? 0
        let fm = Colour.FastMatrix3x10(sp.posMatrix)
        let n3 = h * w * 3
        let clutN = sp.link.clut.n
        let tblN = table.n
        let inpNm1 = (sp.link.inp[0].count - 1, sp.link.inp[1].count - 1, sp.link.inp[2].count - 1)
        let outNm1 = (sp.link.outp[0].count - 1, sp.link.outp[1].count - 1, sp.link.outp[2].count - 1)
        let inv4095: Float = 1.0 / 4095.0

        if adj.sharpness == 0 {
            let hasContrast = adj.contrast != 0
            let ck = Float(1000.0 + Double(adj.contrast) / 2.0) * 0.001
            let pivot = Colour.contrastPivot
            let off = adj.offsets
            let hasOff = off.0 != 0 || off.1 != 0 || off.2 != 0
            let zone = adj.zoneAdjust
            let hasZone = zone.isActive
            let outData = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
                rgb.data.withUnsafeBufferPointer { srcBuf in
                    densityExactU16Lut.withUnsafeBufferPointer { dLutBuf in
                        sp.link.inp[0].withUnsafeBufferPointer { in0B in
                            sp.link.inp[1].withUnsafeBufferPointer { in1B in
                                sp.link.inp[2].withUnsafeBufferPointer { in2B in
                                    sp.link.clut.data4.withUnsafeBufferPointer { clutBuf in
                                        sp.link.outp[0].withUnsafeBufferPointer { out0B in
                                            sp.link.outp[1].withUnsafeBufferPointer { out1B in
                                                sp.link.outp[2].withUnsafeBufferPointer { out2B in
                                                    table.data4.withUnsafeBufferPointer { tblBuf in
                                                        guard let src = srcBuf.baseAddress,
                                                              let dLut = dLutBuf.baseAddress,
                                                              let in0 = in0B.baseAddress, let in1 = in1B.baseAddress, let in2 = in2B.baseAddress,
                                                              let clutPtr = clutBuf.baseAddress,
                                                              let out0 = out0B.baseAddress, let out1 = out1B.baseAddress, let out2 = out2B.baseAddress,
                                                              let tblPtr = tblBuf.baseAddress,
                                                              let dst = dstBuf.baseAddress else { return }
                                                        parallelRows(h) { y in
                                                            let rowOff = y * w * 3
                                                            for x in 0..<w {
                                                                let p = rowOff + 3 * x
                                                                let d0 = densityExactFast(src[p], flare: f0, lutPtr: dLut)
                                                                let d1 = densityExactFast(src[p + 1], flare: f1, lutPtr: dLut)
                                                                let d2 = densityExactFast(src[p + 2], flare: f2, lutPtr: dLut)
                                                                let cmy = fm.eval(d0, d1, d2)
                                                                let i0 = ICCLink.interpPtr(cmy.0 * inv4095, in0, inpNm1.0)
                                                                let i1 = ICCLink.interpPtr(cmy.1 * inv4095, in1, inpNm1.1)
                                                                let i2 = ICCLink.interpPtr(cmy.2 * inv4095, in2, inpNm1.2)
                                                                let m = Table3D.lookup4(ptr: clutPtr, n: clutN, i0, i1, i2)
                                                                var r0 = ICCLink.interpPtr(m.0, out0, outNm1.0) * 4095.0
                                                                var r1 = ICCLink.interpPtr(m.1, out1, outNm1.1) * 4095.0
                                                                var r2 = ICCLink.interpPtr(m.2, out2, outNm1.2) * 4095.0
                                                                if hasContrast {
                                                                    r0 = min(max((r0 - pivot) * ck + pivot, 0), 4095)
                                                                    r1 = min(max((r1 - pivot) * ck + pivot, 0), 4095)
                                                                    r2 = min(max((r2 - pivot) * ck + pivot, 0), 4095)
                                                                }
                                                                if hasOff {
                                                                    r0 = min(max(r0 + off.0, 0), 4095)
                                                                    r1 = min(max(r1 + off.1, 0), 4095)
                                                                    r2 = min(max(r2 + off.2, 0), 4095)
                                                                }
                                                                if hasZone {
                                                                    let z = applyRommZoneAdjust((r0, r1, r2), zone: zone)
                                                                    r0 = z.0; r1 = z.1; r2 = z.2
                                                                }
                                                                let srgb = Table3D.lookup4(ptr: tblPtr, n: tblN, r0 * inv4095, r1 * inv4095, r2 * inv4095)
                                                                dst[p] = Colour.toU16(srgb.0)
                                                                dst[p + 1] = Colour.toU16(srgb.1)
                                                                dst[p + 2] = Colour.toU16(srgb.2)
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
                initializedCount = n3
            }
            return ImageU16(rows: h, cols: w, channels: 3, data: outData)
        }

        let rommData = [Float](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            rgb.data.withUnsafeBufferPointer { srcBuf in
                densityExactU16Lut.withUnsafeBufferPointer { dLutBuf in
                    sp.link.inp[0].withUnsafeBufferPointer { in0B in
                        sp.link.inp[1].withUnsafeBufferPointer { in1B in
                            sp.link.inp[2].withUnsafeBufferPointer { in2B in
                                sp.link.clut.data4.withUnsafeBufferPointer { clutBuf in
                                    sp.link.outp[0].withUnsafeBufferPointer { out0B in
                                        sp.link.outp[1].withUnsafeBufferPointer { out1B in
                                            sp.link.outp[2].withUnsafeBufferPointer { out2B in
                                                guard let src = srcBuf.baseAddress,
                                                      let dLut = dLutBuf.baseAddress,
                                                      let in0 = in0B.baseAddress, let in1 = in1B.baseAddress, let in2 = in2B.baseAddress,
                                                      let clutPtr = clutBuf.baseAddress,
                                                      let out0 = out0B.baseAddress, let out1 = out1B.baseAddress, let out2 = out2B.baseAddress,
                                                      let dst = dstBuf.baseAddress else { return }
                                                parallelRows(h) { y in
                                                    let off = y * w * 3
                                                    for x in 0..<w {
                                                        let p = off + 3 * x
                                                        let d0 = densityExactFast(src[p], flare: f0, lutPtr: dLut)
                                                        let d1 = densityExactFast(src[p + 1], flare: f1, lutPtr: dLut)
                                                        let d2 = densityExactFast(src[p + 2], flare: f2, lutPtr: dLut)
                                                        let cmy = fm.eval(d0, d1, d2)
                                                        let i0 = ICCLink.interpPtr(cmy.0 * inv4095, in0, inpNm1.0)
                                                        let i1 = ICCLink.interpPtr(cmy.1 * inv4095, in1, inpNm1.1)
                                                        let i2 = ICCLink.interpPtr(cmy.2 * inv4095, in2, inpNm1.2)
                                                        let m = Table3D.lookup4(ptr: clutPtr, n: clutN, i0, i1, i2)
                                                        dst[p] = ICCLink.interpPtr(m.0, out0, outNm1.0) * 4095.0
                                                        dst[p + 1] = ICCLink.interpPtr(m.1, out1, outNm1.1) * 4095.0
                                                        dst[p + 2] = ICCLink.interpPtr(m.2, out2, outNm1.2) * 4095.0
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
            initializedCount = n3
        }
        var romm = ImageF32(rows: h, cols: w, channels: 3, data: rommData)
        let hasContrast = adj.contrast != 0
        let ck = Float(1000.0 + Double(adj.contrast) / 2.0) * 0.001
        let pivot = Colour.contrastPivot
        let off = adj.offsets
        let hasOff = off.0 != 0 || off.1 != 0 || off.2 != 0
        let zone = adj.zoneAdjust
        let hasZone = zone.isActive
        if hasContrast || hasOff || hasZone {
            romm.data.withUnsafeMutableBufferPointer { buf in
                guard let ptr = buf.baseAddress else { return }
                parallelRows(h) { y in
                    let rOff = y * w * 3
                    for x in 0..<w {
                        let idx = rOff + 3 * x
                        var v0 = ptr[idx], v1 = ptr[idx + 1], v2 = ptr[idx + 2]
                        if hasContrast {
                            v0 = min(max((v0 - pivot) * ck + pivot, 0), 4095)
                            v1 = min(max((v1 - pivot) * ck + pivot, 0), 4095)
                            v2 = min(max((v2 - pivot) * ck + pivot, 0), 4095)
                        }
                        if hasOff {
                            v0 = min(max(v0 + off.0, 0), 4095)
                            v1 = min(max(v1 + off.1, 0), 4095)
                            v2 = min(max(v2 + off.2, 0), 4095)
                        }
                        if hasZone {
                            let z = applyRommZoneAdjust((v0, v1, v2), zone: zone)
                            v0 = z.0; v1 = z.1; v2 = z.2
                        }
                        ptr[idx] = v0
                        ptr[idx + 1] = v1
                        ptr[idx + 2] = v2
                    }
                }
            }
        }
        ICC.unsharp(&romm, amount: adj.sharpAmount)
        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            romm.data.withUnsafeBufferPointer { srcBuf in
                table.data4.withUnsafeBufferPointer { tblBuf in
                    guard let src = srcBuf.baseAddress, let tblPtr = tblBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let off = y * w * 3
                        for x in 0..<w {
                            let p = off + 3 * x
                            let srgb = Table3D.lookup4(ptr: tblPtr, n: tblN, src[p] * inv4095, src[p + 1] * inv4095, src[p + 2] * inv4095)
                            dst[p] = Colour.toU16(srgb.0)
                            dst[p + 1] = Colour.toU16(srgb.1)
                            dst[p + 2] = Colour.toU16(srgb.2)
                        }
                    }
                }
            }
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }
}
