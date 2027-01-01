import Foundation
import PakonImageCore
import PakonImageMetal

extension ICE {

    private static func shiftCols(_ a: PlaneF32, _ k: Int) -> PlaneF32 {
        let h = a.rows, w = a.cols
        if h == 0 || w == 0 { return a }
        var out = PlaneF32(rows: h, cols: w)
        for y in 0..<h {
            let off = y * w
            for x in 0..<w { out.data[off + x] = a.data[off + min(max(x + k, 0), w - 1)] }
        }
        return out
    }

    private static func shiftRows(_ a: PlaneF32, _ k: Int) -> PlaneF32 {
        let h = a.rows, w = a.cols
        if h == 0 || w == 0 { return a }
        var out = PlaneF32(rows: h, cols: w)
        for y in 0..<h {
            let sy = min(max(y + k, 0), h - 1)
            out.data.replaceSubrange((y * w)..<((y + 1) * w), with: a.data[(sy * w)..<((sy + 1) * w)])
        }
        return out
    }

    private static func shiftColsB(_ a: [Bool], w: Int, h: Int, _ k: Int) -> [Bool] {
        if h == 0 || w == 0 { return a }
        var out = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            let off = y * w
            for x in 0..<w { out[off + x] = a[off + min(max(x + k, 0), w - 1)] }
        }
        return out
    }

    private static func shiftRowsB(_ a: [Bool], w: Int, h: Int, _ k: Int) -> [Bool] {
        if h == 0 || w == 0 { return a }
        var out = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            let sy = min(max(y + k, 0), h - 1)
            out.replaceSubrange((y * w)..<((y + 1) * w), with: a[(sy * w)..<((sy + 1) * w)])
        }
        return out
    }

    package static func computeGate(red: PlaneF32, ir: PlaneF32, params p: IceParams) -> PlaneF32 {
        let c = Float(p.c), den = Float(1.0 - p.c), th = Float(p.theta)
        var out = PlaneF32(rows: red.rows, cols: red.cols)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(red.rows) { y in
                let off = y * red.cols
                for x in 0..<red.cols {
                    let i = off + x
                    dst[i] = (density(ir.data[i]) - c * density(red.data[i])) / den - th
                }
            }
        }
        return out
    }

    package static func computeConfidence(g: PlaneF32, params p: IceParams) -> PlaneF32 {
        let m: PlaneF32
        if p.min3 {
            let l = shiftCols(g, -1), r = shiftCols(g, 1)
            var mc = PlaneF32(rows: g.rows, cols: g.cols)
            for i in 0..<g.data.count { mc.data[i] = min(l.data[i], min(g.data[i], r.data[i])) }
            let u = shiftRows(mc, -1), d = shiftRows(mc, 1)
            var mr = PlaneF32(rows: g.rows, cols: g.cols)
            for i in 0..<g.data.count { mr.data[i] = min(u.data[i], min(mc.data[i], d.data[i])) }
            m = mr
        } else {
            m = g
        }
        var out = PlaneF32(rows: m.rows, cols: m.cols)
        for y in 0..<m.rows {
            let off = y * m.cols
            for x in 0..<m.cols {
                let extra = x < p.colExtra.count ? p.colExtra[x] : 0
                out.data[off + x] = p.weight(m.data[off + x] + extra)
            }
        }
        return out
    }

    private static func and3Cols(_ a: [Bool], w: Int, h: Int, k: Int) -> [Bool] {
        let l = shiftColsB(a, w: w, h: h, -k), r = shiftColsB(a, w: w, h: h, k)
        return (0..<a.count).map { l[$0] && a[$0] && r[$0] }
    }

    private static func and3Rows(_ a: [Bool], w: Int, h: Int, k: Int) -> [Bool] {
        let u = shiftRowsB(a, w: w, h: h, -k), d = shiftRowsB(a, w: w, h: h, k)
        return (0..<a.count).map { u[$0] && a[$0] && d[$0] }
    }

    /// Outer frame-border margin width/height (3% of dimension, minimum 8 px).
    /// Track B3 mirrors this exact formula in `MetalShaders.swift` (`iceDecideMaskKernel`).
    package static func borderMargin(size: Int) -> Int {
        max(8, size * 3 / 100)
    }

    package static func decideMask(g: PlaneF32, wPlane: PlaneF32, params p: IceParams) -> [Bool] {
        let h = g.rows, w = g.cols
        let phi = Float(p.phi)
        let dark = g.data.map { $0 < phi }
        let rowDark = and3Cols(and3Cols(dark, w: w, h: h, k: 1), w: w, h: h, k: 3)
        let colDark = and3Rows(and3Rows(dark, w: w, h: h, k: 1), w: w, h: h, k: 3)
        let a = shiftRowsB(rowDark, w: w, h: h, -4)
        let b = shiftRowsB(rowDark, w: w, h: h, 4)
        let c = shiftColsB(colDark, w: w, h: h, -4)
        let d = shiftColsB(colDark, w: w, h: h, 4)
        let marginX = borderMargin(size: w)
        let marginY = borderMargin(size: h)
        var out = [Bool](repeating: false, count: g.data.count)
        for y in 0..<h {
            let inRowMargin = y < marginY || y >= h - marginY
            let off = y * w
            for x in 0..<w {
                let inColMargin = x < marginX || x >= w - marginX
                let i = off + x
                let borderHit = (inRowMargin && (a[i] || b[i])) || (inColMargin && (c[i] || d[i]))
                out[i] = !borderHit && wPlane.data[i] < 1.0
            }
        }
        return out
    }

    package static func octagonSum(_ a: PlaneF32, spans: [(Int, Int, Int)]) -> PlaneF32 {
        let h = a.rows, w = a.cols
        if h == 0 || w == 0 || spans.isEmpty { return PlaneF32(rows: h, cols: w) }
        let pad = max(spans.map { max(-$0.1, $0.2) }.max() ?? 0, 0)
        var cs = [[Double]](repeating: [], count: h)
        cs.withUnsafeMutableBufferPointer { csBuf in
            parallelRows(h) { y in
                var c = [Double]()
                c.reserveCapacity(w + 2 * pad + 1)
                c.append(0.0)
                var acc = 0.0
                let rowOff = y * w
                for k in 0..<(w + 2 * pad) {
                    let x = min(max(k - pad, 0), w - 1)
                    acc += Double(a.data[rowOff + x])
                    c.append(acc)
                }
                csBuf[y] = c
            }
        }
        var accOut = [Double](repeating: 0, count: h * w)
        accOut.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let dstOff = y * w
                for (dy, lo, hi) in spans {
                    let src = y + dy
                    if src < 0 || src >= h { continue }
                    let rowCs = cs[src]
                    for x in 0..<w {
                        let xp = x + pad
                        dst[dstOff + x] += rowCs[xp + hi + 1] - rowCs[xp + lo]
                    }
                }
            }
        }
        return PlaneF32(rows: h, cols: w, data: accOut.map(Float.init))
    }

    package static func tentSum(_ a: PlaneF32) -> PlaneF32 {
        let h = a.rows, w = a.cols
        if h == 0 || w == 0 { return PlaneF32(rows: h, cols: w) }
        var tmp = [Float](repeating: 0, count: h * w)
        tmp.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w
                if w == 1 {
                    dst[off] = 2.0 * a.data[off]
                } else {
                    dst[off] = 2.0 * a.data[off] + a.data[off + 1]
                    for x in 1..<(w - 1) {
                        dst[off + x] = a.data[off + x - 1] + 2.0 * a.data[off + x] + a.data[off + x + 1]
                    }
                    dst[off + w - 1] = a.data[off + w - 2] + 2.0 * a.data[off + w - 1]
                }
            }
        }
        var out = PlaneF32(rows: h, cols: w)
        let inv16: Float = 1.0 / 16.0
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let mid = y * w
                if y > 0 && y + 1 < h {
                    let up = (y - 1) * w, dn = (y + 1) * w
                    for x in 0..<w { dst[mid + x] = (tmp[up + x] + 2.0 * tmp[mid + x] + tmp[dn + x]) * inv16 }
                } else if y + 1 < h {
                    let dn = (y + 1) * w
                    for x in 0..<w { dst[mid + x] = (2.0 * tmp[mid + x] + tmp[dn + x]) * inv16 }
                } else if y > 0 {
                    let up = (y - 1) * w
                    for x in 0..<w { dst[mid + x] = (tmp[up + x] + 2.0 * tmp[mid + x]) * inv16 }
                } else {
                    for x in 0..<w { dst[mid + x] = (2.0 * tmp[mid + x]) * inv16 }
                }
            }
        }
        return out
    }

    @inline(__always)
    private static func uniform(_ idx: UInt64, _ ch: Int) -> Float {
        var x = (idx << 2) | UInt64(ch)
        x = (x ^ (x >> 30)) &* 0xBF58476D1CE4E5B9
        x = (x ^ (x >> 27)) &* 0x94D049BB133111EB
        return Float((x ^ (x >> 31)) & 0xFFFFFF) / Float(1 << 24)
    }

    @inline(__always)
    private static func dither(_ a: Double, _ idx: UInt64, _ ch: Int, _ p: IceParams) -> Float {
        let (lo, hi) = p.eta
        let inside = a > lo && a < hi
        let span = hi - lo
        let env = 4.0 / (span * span) * (a - lo) * (hi - a)
        let d = env * Double(uniform(idx, ch) - 0.5) * alpha[ch] * a
        return (inside && a + d > lo && a + d < hi) ? Float(d) : 0.0
    }

    private static func crossMinMax(_ d: PlaneF32) -> (PlaneF32, PlaneF32) {
        let h = d.rows, w = d.cols
        var lo = d.data, hi = d.data
        lo.withUnsafeMutableBufferPointer { loB in
            hi.withUnsafeMutableBufferPointer { hiB in
                parallelRows(h) { y in
                    for x in 0..<w {
                        let i = y * w + x
                        var l = loB[i], hh = hiB[i]
                        if x > 0 { let v = d.data[i - 1]; l = min(l, v); hh = max(hh, v) }
                        if x + 1 < w { let v = d.data[i + 1]; l = min(l, v); hh = max(hh, v) }
                        if y > 0 { let v = d.data[i - w]; l = min(l, v); hh = max(hh, v) }
                        if y + 1 < h { let v = d.data[i + w]; l = min(l, v); hh = max(hh, v) }
                        loB[i] = l; hiB[i] = hh
                    }
                }
            }
        }
        return (PlaneF32(rows: h, cols: w, data: lo), PlaneF32(rows: h, cols: w, data: hi))
    }

    private static let slideHighlightFloor: Float = 0.70 * mf
    /// Covers up to ~12.6% IR dip (`log2(1 / 0.873) * 4096 ≈ 800`) on bright E-6 highlights.
    private static let slideHighlightIrDipMargin: Float = 800.0
    private static let wideScratchThreshold: Int = 7
    private static let wideScratchMaxSearch: Int = 64

    /// Marks masked pixels that lie inside a contiguous horizontal or vertical defect run wider than `wideScratchThreshold`.
    /// Returns `nil` quickly when no wide defect exists so normal dust-speck frames incur zero extra allocation.
    private static func detectWideDefectMask(_ mask: [Bool], w: Int, h: Int) -> [Bool]? {
        var found = false
        for y in 0..<h where !found {
            let off = y * w
            var run = 0
            for x in 0..<w {
                if mask[off + x] {
                    run += 1
                    if run > wideScratchThreshold { found = true; break }
                } else {
                    run = 0
                }
            }
        }
        if !found {
            for x in 0..<w where !found {
                var run = 0
                for y in 0..<h {
                    if mask[y * w + x] {
                        run += 1
                        if run > wideScratchThreshold { found = true; break }
                    } else {
                        run = 0
                    }
                }
            }
        }
        guard found else { return nil }
        var wide = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            let off = y * w
            var runStart = -1
            for x in 0...w {
                let on = x < w && mask[off + x]
                if on && runStart < 0 {
                    runStart = x
                } else if !on && runStart >= 0 {
                    if x - runStart > wideScratchThreshold {
                        for rx in runStart..<x { wide[off + rx] = true }
                    }
                    runStart = -1
                }
            }
        }
        for x in 0..<w {
            var runStart = -1
            for y in 0...h {
                let on = y < h && mask[y * w + x]
                if on && runStart < 0 {
                    runStart = y
                } else if !on && runStart >= 0 {
                    if y - runStart > wideScratchThreshold {
                        for ry in runStart..<y { wide[ry * w + x] = true }
                    }
                    runStart = -1
                }
            }
        }
        return wide
    }

    /// Reconstructs one channel's density at `(x, y)` inside a wide scratch using inverse-distance
    /// weighting of the nearest genuinely clean (`!mask && wPlane >= 1.0`) pixels along the 4 cardinal directions.
    private static func wideFillDensity(
        x: Int,
        y: Int,
        w: Int,
        h: Int,
        mask: [Bool],
        wPlane: [Float],
        densCh: [Float]
    ) -> Float? {
        var wSum: Double = 0.0
        var vSum: Double = 0.0
        let off = y * w
        let maxD = wideScratchMaxSearch

        // Left
        for d in 1...maxD {
            let nx = x - d
            if nx < 0 { break }
            let ni = off + nx
            if !mask[ni] && wPlane[ni] >= 1.0 {
                let wt = 1.0 / Double(d)
                wSum += wt
                vSum += wt * Double(densCh[ni])
                break
            }
        }
        // Right
        for d in 1...maxD {
            let nx = x + d
            if nx >= w { break }
            let ni = off + nx
            if !mask[ni] && wPlane[ni] >= 1.0 {
                let wt = 1.0 / Double(d)
                wSum += wt
                vSum += wt * Double(densCh[ni])
                break
            }
        }
        // Up
        for d in 1...maxD {
            let ny = y - d
            if ny < 0 { break }
            let ni = ny * w + x
            if !mask[ni] && wPlane[ni] >= 1.0 {
                let wt = 1.0 / Double(d)
                wSum += wt
                vSum += wt * Double(densCh[ni])
                break
            }
        }
        // Down
        for d in 1...maxD {
            let ny = y + d
            if ny >= h { break }
            let ni = ny * w + x
            if !mask[ni] && wPlane[ni] >= 1.0 {
                let wt = 1.0 / Double(d)
                wSum += wt
                vSum += wt * Double(densCh[ni])
                break
            }
        }
        guard wSum > 0.0 else { return nil }
        return Float(vSum / wSum)
    }

    package static func cleanCPU(rgb: ImageF32, ir: PlaneF32, dpi: UInt32, metering: Double, colNoise: [Float], isSlide: Bool = false) -> (ImageF32, [Bool]) {
        let h = ir.rows, w = ir.cols
        var out = rgb
        var done = [Bool](repeating: false, count: w * h)
        let n = w * h
        var redPlane = PlaneF32(rows: h, cols: w)
        for i in 0..<n { redPlane.data[i] = rgb.data[3 * i] }
        guard let cal = calibrate(red: reduce4(redPlane), ir: reduce4(ir)) else {
            return (out, done)
        }
        let p = IceParams(cal: cal, dpi: dpi, metering: metering, colNoise: colNoise)
        let g = computeGate(red: redPlane, ir: ir, params: p)
        let wPlane = computeConfidence(g: g, params: p)
        var mask = decideMask(g: g, wPlane: wPlane, params: p)

        // Slide-safe highlight protection: E-6 dye/base transmittance dips ~7% in IR on bright highlights.
        if isSlide {
            let gateFloor = Float(p.rampBias) - slideHighlightIrDipMargin
            for i in 0..<n where mask[i] {
                let r = rgb.data[3 * i]
                let avg = (r + rgb.data[3 * i + 1] + rgb.data[3 * i + 2]) * (1.0 / 3.0)
                if (r >= slideHighlightFloor || avg >= slideHighlightFloor) && g.data[i] >= gateFloor {
                    mask[i] = false
                }
            }
        }

        let wideMask = detectWideDefectMask(mask, w: w, h: h)

        let dens: [PlaneF32] = (0..<3).map { c in
            var arr = [Float](repeating: 0, count: n)
            for i in 0..<n { arr[i] = density(rgb.data[3 * i + c]) }
            return PlaneF32(rows: h, cols: w, data: arr)
        }

        let wg = PlaneF32(rows: h, cols: w, data: (0..<n).map { wPlane.data[$0] * g.data[$0] })
        let wd = (0..<3).map { c in PlaneF32(rows: h, cols: w, data: (0..<n).map { wPlane.data[$0] * dens[c].data[$0] }) }

        var lvC: [PlaneF32] = []
        var lvP: [PlaneF32] = []
        var lvL: [[PlaneF32]] = []
        for level in 0..<3 {
            func s(_ pl: PlaneF32) -> PlaneF32 {
                switch level {
                case 0:
                    var res = octagonSum(pl, spans: level0)
                    let k: Float = 1.0 / 69.0
                    for i in 0..<res.data.count { res.data[i] *= k }
                    return res
                case 1:
                    var res = octagonSum(pl, spans: level1)
                    let k: Float = 1.0 / 21.0
                    for i in 0..<res.data.count { res.data[i] *= k }
                    return res
                default:
                    return tentSum(pl)
                }
            }
            let cw = s(wPlane)
            let inv = cw.data.map { $0 > 0.0 ? (1.0 / max($0, 1e-30)) : 0.0 }
            let swg = s(wg)
            lvP.append(PlaneF32(rows: h, cols: w, data: (0..<n).map { swg.data[$0] * inv[$0] }))
            lvL.append((0..<3).map { c in
                let swd = s(wd[c])
                return PlaneF32(rows: h, cols: w, data: (0..<n).map { swd.data[$0] * inv[$0] })
            })
            lvC.append(cw)
        }
        lvC.append(wPlane)
        lvP.append(g)
        lvL.append(dens)

        let bands: [PlaneF32] = (1..<4).map { l in
            PlaneF32(rows: h, cols: w, data: (0..<n).map { lvP[l].data[$0] - lvP[l - 1].data[$0] })
        }
        let los: [PlaneF32], his: [PlaneF32]
        if p.crossBeta {
            let mm = bands.map(crossMinMax)
            los = mm.map(\.0)
            his = mm.map(\.1)
        } else {
            los = bands
            his = bands
        }

        for i in 0..<n where mask[i] {
            var rebuilt = [Float](repeating: 0, count: 3)
            if let wm = wideMask, wm[i] {
                let y = i / w
                let x = i - y * w
                for ch in 0..<3 {
                    let baseD = wideFillDensity(x: x, y: y, w: w, h: h, mask: mask, wPlane: wPlane.data, densCh: dens[ch].data)
                        ?? (lvL[0][ch].data[i] + gamma * (Float(p.irRef) - lvP[0].data[i]))
                    let a = Double(baseD)
                    rebuilt[ch] = Float(a + Double(dither(a, UInt64(i), ch, p)))
                }
            } else {
                let conf0 = min(2.0 * lvC[1].data[i], 1.0)
                let conf1 = lvC[2].data[i]
                let conf2 = lvC[3].data[i] * lvC[3].data[i]
                let conf = [conf0, conf1, conf2]
                for ch in 0..<3 {
                    let a0 = lvL[0][ch].data[i] + gamma * (Float(p.irRef) - lvP[0].data[i])
                    var a = Double(a0)
                    for l in 1..<4 {
                        let detail = (lvL[l][ch].data[i] - lvL[l - 1][ch].data[i]) * detailGain
                        let (aHi, aLo) = coeffA[ch][l - 1]
                        let hiVal = his[l - 1].data[i]
                        let loVal = los[l - 1].data[i]
                        let (alo, ahi) = hiVal < 0 ? (aHi, aLo) : (aLo, aHi)
                        let loT = alo * Double(loVal)
                        let hiT = ahi * Double(hiVal)
                        let dd = Double(detail)
                        let r = dd < loT ? (dd - loT) : (dd > hiT ? (dd - hiT) : 0.0)
                        a += r * Double(conf[l - 1])
                    }
                    rebuilt[ch] = Float(a + Double(dither(a, UInt64(i), ch, p)))
                }
            }
            if rebuilt.allSatisfy({ $0 > 0.0 }) {
                for c in 0..<3 {
                    let dFinal = max(rebuilt[c], dens[c].data[i])
                    let v = fromDensity(dFinal)
                    out.data[3 * i + c] = max(v, out.data[3 * i + c])
                }
                done[i] = true
            }
        }
        return (out, done)
    }

    private struct CleanFrameInput {
        let raw: ImageU16
        let ir: PlaneU16
        let colNoise: [Float]
    }

    private struct CleanFrameStage: AcceleratableImageStage {
        typealias Input = CleanFrameInput
        typealias Output = (ImageU16, [Bool])
        typealias Accelerator = MetalEngine

        static let minGPUPixels = 0
        let dpi: UInt32
        let needMask: Bool
        let isSlide: Bool
        let preferGPU: Bool

        func pixelCount(for input: CleanFrameInput) -> Int {
            input.raw.rows * input.raw.cols
        }

        func canUseGPU(for input: CleanFrameInput) -> Bool {
            !isSlide
        }

        func runGPU(_ input: inout CleanFrameInput, using metal: MetalEngine) -> (ImageU16, [Bool])? {
            metal.cleanICEU16(
                raw: input.raw,
                ir: input.ir,
                dpi: dpi,
                metering: ICE.pakonMetering,
                colNoise: input.colNoise,
                needMask: needMask
            )
        }

        func runCPU(_ input: inout CleanFrameInput) -> (ImageU16, [Bool]) {
            ICE.cleanFrameCPU(
                raw: input.raw,
                ir: input.ir,
                colNoise: input.colNoise,
                dpi: dpi,
                needMask: needMask,
                isSlide: isSlide
            )
        }
    }

    package static func cleanFrame(raw: ImageU16, ir: PlaneU16, irNoise: [Float], dpi: UInt32, preferGPU: Bool = true, needMask: Bool = true, isSlide: Bool = false) -> (ImageU16, [Bool]) {
        let w = raw.cols
        let tail = irTailFactor(ir)
        let k = (0..<w).map { x in max(x < irNoise.count ? irNoise[x] : 1.0, tail[x]) }
        let input = CleanFrameInput(raw: raw, ir: ir, colNoise: k)
        return CleanFrameStage(dpi: dpi, needMask: needMask, isSlide: isSlide, preferGPU: preferGPU).execute(input)
    }

    private static func cleanFrameCPU(raw: ImageU16, ir: PlaneU16, colNoise k: [Float], dpi: UInt32, needMask: Bool, isSlide: Bool) -> (ImageU16, [Bool]) {
        let h = raw.rows, w = raw.cols
        let n = h * w
        let n3 = n * 3

        let irFData = [Float](unsafeUninitializedCapacity: n) { dstBuf, initializedCount in
            if n > 0 {
                ir.data.withUnsafeBufferPointer { srcBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let off = y * w
                        for x in 0..<w {
                            dst[off + x] = Float(src[off + x])
                        }
                    }
                }
            }
            initializedCount = n
        }
        let irF = PlaneF32(rows: h, cols: w, data: irFData)

        let fData = [Float](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            if n3 > 0 {
                let rowStride = w * 3
                raw.data.withUnsafeBufferPointer { srcBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let off = y * rowStride
                        for i in 0..<rowStride {
                            dst[off + i] = min(max(Float(src[off + i]) - rawBlack, 0), mf)
                        }
                    }
                }
            }
            initializedCount = n3
        }
        let f = ImageF32(rows: h, cols: w, channels: 3, data: fData)

        let (cleaned, mask) = cleanCPU(rgb: f, ir: irF, dpi: dpi, metering: pakonMetering, colNoise: k, isSlide: isSlide)

        let u16Data = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            if n3 > 0 {
                let rowStride = w * 3
                cleaned.data.withUnsafeBufferPointer { srcBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let off = y * rowStride
                        for i in 0..<rowStride {
                            dst[off + i] = UInt16(min(max(src[off + i] + rawBlack + 0.5, 0), 65535))
                        }
                    }
                }
            }
            initializedCount = n3
        }
        let u16Out = ImageU16(rows: h, cols: w, channels: 3, data: u16Data)
        return (u16Out, needMask ? mask : [])
    }

    private static func irGain(width w: Int, flat: FlatJson, metering: Double, caller: String) throws -> [Float] {
        let rowSamples = 4 * w
        guard (flat.row_samples ?? rowSamples) == rowSamples, (flat.ir_lane ?? true) else {
            throw PakonImageError.message("\(caller): the raw has no IR lane (scanned with IR off?)")
        }
        guard flat.bright.count > 3 else {
            throw PakonImageError.message("\(caller): no IR table")
        }
        let bright = flat.bright[3]
        let end = flat.px0 + w
        guard end <= bright.count else {
            throw PakonImageError.message("\(caller): IR bright table too short (\(bright.count) < \(end))")
        }
        let ratio: Float?
        if let d = flat.duties, let s = flat.scan_duties, d.count > 3, s.count > 3, d[3] > 0.0, s[3] > 0.0 {
            ratio = Float(d[3] / s[3])
        } else {
            ratio = nil
        }
        let num = Float(metering * m)
        return (0..<w).map { x in
            let b = Float(bright[flat.px0 + x]) - rawBlack
            let g = b > 0 ? num / max(b, 1.0) : 0.0
            return ratio.map { g * $0 } ?? g
        }
    }

    package static func irPlane(samples: UnsafeBufferPointer<UInt16>, lines: Int, rowSamples lw: Int, marker: Int, flat: FlatJson, rows: Int, metering: Double) throws -> PlaneF32 {
        let w = lw / 4
        guard lines > 0, w > 0 else { throw PakonImageError.message("ir_plane: empty image") }
        let gain = try irGain(width: w, flat: flat, metering: metering, caller: "ir_plane")
        var out = PlaneF32(rows: rows, cols: w)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(rows) { y in
                let sy = min(y, lines - 1)
                let srcRow = sy * lw
                let dstRow = y * w
                for x in 0..<w {
                    let ir = Float(samples[srcRow + ((3 * w + x + marker) % lw)]) - rawBlack
                    dst[dstRow + x] = min(max(ir * gain[x], 0), mf)
                }
            }
        }
        return out
    }

    package static func irPlaneOffsets(rawBytes: UnsafeRawBufferPointer, offsets: [Int], width: Int, flat: FlatJson, rows: Int, metering: Double) throws -> PlaneF32 {
        let n = offsets.count
        guard n > 0, width > 0 else { throw PakonImageError.message("ir_plane_offsets: empty image") }
        let gain = try irGain(width: width, flat: flat, metering: metering, caller: "ir_plane_offsets")
        let rowBytes = width * 8
        for (idx, off) in offsets.enumerated() {
            guard off >= 0, off + rowBytes <= rawBytes.count else {
                throw PakonImageError.message("ir_plane_offsets: row \(idx) out of bounds")
            }
        }
        var out = PlaneF32(rows: rows, cols: width)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(rows) { y in
                let base = offsets[min(y, n - 1)]
                let dstRow = y * width
                for x in 0..<width {
                    let off = base + 2 * (3 * width + x)
                    let ir = Float(UInt16(rawBytes[off]) | (UInt16(rawBytes[off + 1]) << 8)) - rawBlack
                    dst[dstRow + x] = min(max(ir * gain[x], 0), mf)
                }
            }
        }
        return out
    }

    package static func irNoiseFactor(flat: FlatJson, width: Int) -> [Float] {
        guard width > 0, flat.bright.count > 3 else { return [Float](repeating: 1.0, count: width) }
        let bright = flat.bright[3]
        let end = flat.px0 + width
        guard end <= bright.count else { return [Float](repeating: 1.0, count: width) }
        let b = (flat.px0..<end).map { Float(bright[$0]) - rawBlack }
        var copy = b
        let top = Stats.percentile(&copy, 90.0)
        return b.map { v in
            let rel = top > 0 ? max(v / top, 1e-3) : 1.0
            return max(0.9 / rel, 1.0)
        }
    }

    @inline(__always)
    private static func median5(_ x0: Float, _ x1: Float, _ x2: Float, _ x3: Float, _ x4: Float) -> Float {
        var a = min(x0, x1), b = max(x0, x1)
        var c = min(x2, x3), d = max(x2, x3)
        if a > c {
            let tb = b
            b = d
            c = a
            d = tb
        }
        let lo = min(b, x4), hi = max(b, x4)
        return lo < c ? min(hi, c) : min(lo, d)
    }

    @inline(__always)
    private static func median5U16(_ x0: UInt16, _ x1: UInt16, _ x2: UInt16, _ x3: UInt16, _ x4: UInt16) -> UInt16 {
        var a = min(x0, x1), b = max(x0, x1)
        var c = min(x2, x3), d = max(x2, x3)
        if a > c {
            let tb = b
            b = d
            c = a
            d = tb
        }
        let lo = min(b, x4), hi = max(b, x4)
        return lo < c ? min(hi, c) : min(lo, d)
    }

    private static func irTailSmooth(_ tail: [Float], winSize: Int) -> [Float] {
        let w = tail.count
        var midSlice = Array(tail[(w / 4)..<(3 * w / 4)])
        let refv = Stats.percentile(&midSlice, 75.0)
        let r = winSize / 2
        var out = [Float](repeating: 0, count: w)
        var win = [Float](repeating: 0, count: winSize)
        for x in 0..<w {
            for k in 0..<winSize {
                win[k] = tail[min(max(x + k - r, 0), w - 1)]
            }
            out[x] = min(max(Stats.median(&win) / refv, 1.0), 4.0)
        }
        return out
    }

    package static func irTailFactor(_ ir: PlaneU16) -> [Float] {
        let winSize = 15
        let h = ir.rows, w = ir.cols
        if h < 50 || w < 4 * winSize {
            return [Float](repeating: 1.0, count: w)
        }
        var hist = [UInt32](repeating: 0, count: 65536)
        ir.data.withUnsafeBufferPointer { src in
            hist.withUnsafeMutableBufferPointer { hBuf in
                for i in 0..<src.count {
                    hBuf[Int(src[i])] &+= 1
                }
            }
        }
        let n = ir.data.count
        let medAll: Float
        if n % 2 == 1 {
            let target = n / 2 + 1
            var acc = 0
            var val = 0
            for v in 0..<65536 {
                acc += Int(hist[v])
                if acc >= target { val = v; break }
            }
            medAll = Float(val)
        } else {
            let tLo = n / 2
            let tHi = n / 2 + 1
            var acc = 0
            var vLo = -1, vHi = 0
            for v in 0..<65536 {
                acc += Int(hist[v])
                if vLo < 0 && acc >= tLo { vLo = v }
                if acc >= tHi { vHi = v; break }
            }
            medAll = (Float(vLo) + Float(vHi)) * 0.5
        }
        let scale = max(Float(Double(medAll)), 1.0)
        let invScale = 1.0 / scale

        let stripW = 64
        let m = h - 6
        let numStrips = (w + stripW - 1) / stripW
        var tail = [Float](repeating: 0, count: w)
        ir.data.withUnsafeBufferPointer { srcBuf in
            guard let src = srcBuf.baseAddress else { return }
            tail.withUnsafeMutableBufferPointer { tBuf in
                parallelRows(numStrips, minChunk: 1) { stripIdx in
                    let x0 = stripIdx * stripW
                    let x1 = min(x0 + stripW, w)
                    let sw = x1 - x0
                    var strip = [Float](repeating: 0, count: m * sw)
                    strip.withUnsafeMutableBufferPointer { sBuf in
                        guard let sBase = sBuf.baseAddress else { return }
                        for y in 3..<(h - 3) {
                            let rM2 = src.advanced(by: (y - 2) * w + x0)
                            let rM1 = src.advanced(by: (y - 1) * w + x0)
                            let r0  = src.advanced(by: y * w + x0)
                            let rP1 = src.advanced(by: (y + 1) * w + x0)
                            let rP2 = src.advanced(by: (y + 2) * w + x0)
                            let dstRow = sBase.advanced(by: (y - 3) * sw)
                            for dx in 0..<sw {
                                let c0 = r0[dx]
                                let med = median5U16(rM2[dx], rM1[dx], c0, rP1[dx], rP2[dx])
                                dstRow[dx] = Float(c0) - Float(med)
                            }
                        }
                    }
                    var col = [Float](repeating: 0, count: m)
                    strip.withUnsafeBufferPointer { sBuf in
                        guard let sBase = sBuf.baseAddress else { return }
                        for dx in 0..<sw {
                            col.withUnsafeMutableBufferPointer { cBuf in
                                for k in 0..<m {
                                    cBuf[k] = sBase[k * sw + dx]
                                }
                            }
                            tBuf[x0 + dx] = max(-Stats.percentile(&col, 0.5) * invScale, 1e-6)
                        }
                    }
                }
            }
        }
        return irTailSmooth(tail, winSize: winSize)
    }

    package static func irTailFactor(_ ir: PlaneF32) -> [Float] {
        let winSize = 15
        let h = ir.rows, w = ir.cols
        if h < 50 || w < 4 * winSize {
            return [Float](repeating: 1.0, count: w)
        }
        var all = ir.data
        let medAll = Stats.median(&all)
        let scale = max(Float(Double(medAll)), 1.0)
        let invScale = 1.0 / scale

        let stripW = 64
        let m = h - 6
        let numStrips = (w + stripW - 1) / stripW
        var tail = [Float](repeating: 0, count: w)
        ir.data.withUnsafeBufferPointer { srcBuf in
            guard let src = srcBuf.baseAddress else { return }
            tail.withUnsafeMutableBufferPointer { tBuf in
                parallelRows(numStrips, minChunk: 1) { stripIdx in
                    let x0 = stripIdx * stripW
                    let x1 = min(x0 + stripW, w)
                    let sw = x1 - x0
                    var strip = [Float](repeating: 0, count: m * sw)
                    strip.withUnsafeMutableBufferPointer { sBuf in
                        guard let sBase = sBuf.baseAddress else { return }
                        for y in 3..<(h - 3) {
                            let rM2 = src.advanced(by: (y - 2) * w + x0)
                            let rM1 = src.advanced(by: (y - 1) * w + x0)
                            let r0  = src.advanced(by: y * w + x0)
                            let rP1 = src.advanced(by: (y + 1) * w + x0)
                            let rP2 = src.advanced(by: (y + 2) * w + x0)
                            let dstRow = sBase.advanced(by: (y - 3) * sw)
                            for dx in 0..<sw {
                                let c0 = r0[dx]
                                let med = median5(rM2[dx], rM1[dx], c0, rP1[dx], rP2[dx])
                                dstRow[dx] = c0 - med
                            }
                        }
                    }
                    var col = [Float](repeating: 0, count: m)
                    strip.withUnsafeBufferPointer { sBuf in
                        guard let sBase = sBuf.baseAddress else { return }
                        for dx in 0..<sw {
                            col.withUnsafeMutableBufferPointer { cBuf in
                                for k in 0..<m {
                                    cBuf[k] = sBase[k * sw + dx]
                                }
                            }
                            tBuf[x0 + dx] = max(-Stats.percentile(&col, 0.5) * invScale, 1e-6)
                        }
                    }
                }
            }
        }
        return irTailSmooth(tail, winSize: winSize)
    }

    package static func irToU16(_ ir: PlaneF32) -> PlaneU16 {
        PlaneU16(rows: ir.rows, cols: ir.cols, data: ir.data.map { UInt16(min(max($0 + 0.5, 0), 65535)) })
    }
}
