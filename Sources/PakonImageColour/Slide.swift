import Foundation
import PakonImageCore
import PakonImageMetal

package enum Slide {
    package static let defaultFlare: Float = 0.5

    /// Applies tonal zone and highlight/shadow color adjustments in 12-bit gamma-1.8 ROMM RGB (`0...4095`).
    /// Neutral code mappings from sRGB: 16->220, 48->579, 64->786, 128->1747, 160->2291, 190->2832, 204->3094, 220->3401, 250->3994.
    /// Kept in exact parity with `applySlideZoneAdjustMSL` in `MetalShaders.swift`.
    @inline(__always)
    package static func applyRommZoneAdjust(_ v: (Float, Float, Float), zone: ZoneAdjust) -> (Float, Float, Float) {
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

    package static func findSlideGaps(rgb: ImageU16, minRows: Int = 80, k: Double = 3.0) -> [(Int, Int)] {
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

    package static func measureSlideFlare(rgb: ImageU16, strength: Float = defaultFlare, gaps: [(Int, Int)]? = nil) -> [Float] {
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

    private struct RommAdjustParams {
        let hasContrast: Bool
        let ck: Float
        let hasOff: Bool
        let off: (Float, Float, Float)
        let hasZone: Bool
        let zone: ZoneAdjust

        var isActive: Bool { hasContrast || hasOff || hasZone }

        init(_ adj: Adjust) {
            self.hasContrast = adj.contrast != 0
            self.ck = Float(1000.0 + Double(adj.contrast) / 2.0) * 0.001
            self.off = adj.offsets
            self.hasOff = adj.offsets.0 != 0 || adj.offsets.1 != 0 || adj.offsets.2 != 0
            self.zone = adj.zoneAdjust
            self.hasZone = adj.zoneAdjust.isActive
        }

        @inline(__always)
        func apply(_ v: (Float, Float, Float)) -> (Float, Float, Float) {
            var r0 = v.0, r1 = v.1, r2 = v.2
            if hasContrast {
                let pivot = Colour.contrastPivot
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
                return Slide.applyRommZoneAdjust((r0, r1, r2), zone: zone)
            }
            return (r0, r1, r2)
        }
    }

    private struct RenderStage: AcceleratableImageStage {
        typealias Input = ImageU16
        typealias Output = ImageU16
        typealias Accelerator = MetalEngine

        static let minGPUPixels = 500_000
        let slidePath: SlidePath
        let flare: [Float]?
        let adj: Adjust?
        let table: Table3D
        let preferGPU: Bool

        func runGPU(_ rgb: inout ImageU16, using metal: MetalEngine) -> ImageU16? {
            metal.renderSlide(
                rgb: rgb,
                slidePath: slidePath,
                densityLut: Slide.densityExactU16Lut,
                flare: flare,
                adj: adj,
                table: table
            )
        }

        func runCPU(_ rgb: inout ImageU16) -> ImageU16 {
            Slide.renderCPU(rgb: rgb, slidePath: slidePath, flare: flare, adj: adj, table: table)
        }
    }

    private static func render(
        rgb: ImageU16,
        slidePath sp: SlidePath,
        flare: [Float]?,
        adj: Adjust?,
        table: Table3D,
        preferGPU: Bool
    ) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        if h == 0 || w == 0 { return ImageU16(rows: h, cols: w, channels: 3) }
        return RenderStage(slidePath: sp, flare: flare, adj: adj, table: table, preferGPU: preferGPU).execute(rgb)
    }

    private static func renderCPU(
        rgb: ImageU16,
        slidePath sp: SlidePath,
        flare: [Float]?,
        adj: Adjust?,
        table: Table3D
    ) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        let n3 = h * w * 3
        let f0 = flare?[0] ?? 0, f1 = flare?[1] ?? 0, f2 = flare?[2] ?? 0
        let fm = Colour.FastMatrix3x10(sp.posMatrix)
        let tblN = table.n
        let inv4095: Float = 1.0 / 4095.0

        // Unsharp-free fused path (both plain renderSlide and renderSlideAdjusted with sharpness == 0).
        if adj == nil || adj?.sharpness == 0 {
            let rommAdj = adj.map(RommAdjustParams.init)
            let outData = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
                let rendered: Bool = rgb.data.withUnsafeBufferPointer { srcBuf in
                    densityExactU16Lut.withUnsafeBufferPointer { dLutBuf in
                        table.data4.withUnsafeBufferPointer { tblBuf in
                            sp.link.withContiguousPointers { link -> Bool in
                                guard let src = srcBuf.baseAddress,
                                      let dLut = dLutBuf.baseAddress,
                                      let tblPtr = tblBuf.baseAddress,
                                      let dst = dstBuf.baseAddress else { return false }
                                parallelRows(h) { y in
                                    let rowOff = y * w * 3
                                    for x in 0..<w {
                                        let p = rowOff + 3 * x
                                        let d0 = densityExactFast(src[p], flare: f0, lutPtr: dLut)
                                        let d1 = densityExactFast(src[p + 1], flare: f1, lutPtr: dLut)
                                        let d2 = densityExactFast(src[p + 2], flare: f2, lutPtr: dLut)
                                        let cmy = fm.eval(d0, d1, d2)
                                        let r = link.apply(cmy.0 * inv4095, cmy.1 * inv4095, cmy.2 * inv4095)
                                        let srgb: (Float, Float, Float)
                                        if let rommAdj {
                                            let a = rommAdj.apply((r.0 * 4095.0, r.1 * 4095.0, r.2 * 4095.0))
                                            srgb = Table3D.lookup4(ptr: tblPtr, n: tblN, a.0 * inv4095, a.1 * inv4095, a.2 * inv4095)
                                        } else {
                                            srgb = Table3D.lookup4(ptr: tblPtr, n: tblN, r.0, r.1, r.2)
                                        }
                                        dst[p] = Colour.toU16(srgb.0)
                                        dst[p + 1] = Colour.toU16(srgb.1)
                                        dst[p + 2] = Colour.toU16(srgb.2)
                                    }
                                }
                                return true
                            } ?? false
                        }
                    }
                }
                if !rendered {
                    dstBuf.initialize(repeating: 0)
                }
                initializedCount = n3
            }
            return ImageU16(rows: h, cols: w, channels: 3, data: outData)
        }

        // Sharpness path: evaluate ROMM float plane, apply tonal adjustments, unsharp, then 3D LUT.
        let activeAdj = adj!
        let rommAdj = RommAdjustParams(activeAdj)
        let rommData = [Float](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            let rendered: Bool = rgb.data.withUnsafeBufferPointer { srcBuf in
                densityExactU16Lut.withUnsafeBufferPointer { dLutBuf in
                    sp.link.withContiguousPointers { link -> Bool in
                        guard let src = srcBuf.baseAddress,
                              let dLut = dLutBuf.baseAddress,
                              let dst = dstBuf.baseAddress else { return false }
                        parallelRows(h) { y in
                            let off = y * w * 3
                            for x in 0..<w {
                                let p = off + 3 * x
                                let d0 = densityExactFast(src[p], flare: f0, lutPtr: dLut)
                                let d1 = densityExactFast(src[p + 1], flare: f1, lutPtr: dLut)
                                let d2 = densityExactFast(src[p + 2], flare: f2, lutPtr: dLut)
                                let cmy = fm.eval(d0, d1, d2)
                                let r = link.apply(cmy.0 * inv4095, cmy.1 * inv4095, cmy.2 * inv4095)
                                let scaled = (r.0 * 4095.0, r.1 * 4095.0, r.2 * 4095.0)
                                let out = rommAdj.isActive ? rommAdj.apply(scaled) : scaled
                                dst[p] = out.0
                                dst[p + 1] = out.1
                                dst[p + 2] = out.2
                            }
                        }
                        return true
                    } ?? false
                }
            }
            if !rendered {
                dstBuf.initialize(repeating: 0)
            }
            initializedCount = n3
        }
        var romm = ImageF32(rows: h, cols: w, channels: 3, data: rommData)
        ICC.unsharp(&romm, amount: activeAdj.sharpAmount)
        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            let rendered: Bool = romm.data.withUnsafeBufferPointer { srcBuf in
                table.data4.withUnsafeBufferPointer { tblBuf in
                    guard let src = srcBuf.baseAddress, let tblPtr = tblBuf.baseAddress, let dst = dstBuf.baseAddress else { return false }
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
                    return true
                }
            }
            if !rendered {
                dstBuf.initialize(repeating: 0)
            }
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }

    package static func renderSlide(rgb: ImageU16, slidePath sp: SlidePath, flare: [Float]? = nil, preferGPU: Bool = true) -> ImageU16 {
        render(rgb: rgb, slidePath: sp, flare: flare, adj: nil, table: sp.romm, preferGPU: preferGPU)
    }

    package static func renderSlideAdjusted(rgb: ImageU16, slidePath sp: SlidePath, flare: [Float]? = nil, adj: Adjust, table: Table3D, preferGPU: Bool = true) -> ImageU16 {
        render(rgb: rgb, slidePath: sp, flare: flare, adj: adj, table: table, preferGPU: preferGPU)
    }
}
