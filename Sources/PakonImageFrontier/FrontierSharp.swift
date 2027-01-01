import Foundation

package enum FrontierSharp {
    package static let paramLen: Int = 0x2ede
    package static let fujiStruct: Int = 0x3000
    package static let fujiVar: (Int, Int) = (0x15b0, 0x25b0)
    package static let fujiCodeBase: Int64 = 1000

    package static let fujiSlotCutoffs: [(Int64, Int64, Int64)] = [
        (222, 145, 79),   // slot 0: FilmKind 2, 3, 6 or 1 portrait (non-print)
        (222, 145, 79),   // slot 1: FilmKind 2, 3, 6 or 1 portrait (print)
        (258, 161, 83),   // slot 2: FilmKind 0 or 1 landscape (non-print)
        (258, 161, 83),   // slot 3: FilmKind 0 or 1 landscape (print; baked in hyper_sharp_fuji.bin)
        (294, 214, 131),  // slot 4: present in Sharp_Scnrng.prf, unused by FUN_10008108
        (329, 238, 157),  // slot 5: FilmKind 4, 5 portrait
        (328, 256, 197),  // slot 6: FilmKind 4, 5 landscape
    ]

    package struct Tables: Sendable {
        package var stat: [UInt8]
        package var fuji: [UInt8]?

        package init(stat: [UInt8] = [], fuji: [UInt8]? = nil) {
            self.stat = stat
            self.fuji = fuji
        }
    }

    package struct Plane: Sendable {
        package var h: Int
        package var w: Int
        package var d: [Int32]

        package init(h: Int, w: Int, d: [Int32]) {
            self.h = h
            self.w = w
            self.d = d
        }
    }

    @inline(__always)
    private static func putI16(_ p: inout [UInt8], _ off: Int, _ v: Int16) {
        let u = UInt16(bitPattern: v)
        p[off] = UInt8(u & 0xFF)
        p[off + 1] = UInt8(u >> 8)
    }

    @inline(__always)
    private static func pyround(_ x: Double) -> Int64 {
        if !x.isFinite {
            if x.isNaN { return 0 }
            return x > 0 ? Int64.max : Int64.min
        }
        let r = x.rounded(.toNearestOrEven)
        if r >= Double(Int64.max) { return Int64.max }
        if r <= Double(Int64.min) { return Int64.min }
        return Int64(r)
    }

    package static func fujiSlot(kind: Int64, portrait: Bool) -> Int {
        switch kind {
        case 2, 3, 6:
            return 1
        case 1:
            return portrait ? 1 : 3
        case 4, 5:
            return portrait ? 5 : 6
        default:
            return 3
        }
    }

    package static func fujiExposureClass(feature: Int64, kind: Int64, portrait: Bool) -> Int64 {
        let (c0, c1, c2) = fujiSlotCutoffs[fujiSlot(kind: kind, portrait: portrait)]
        if feature <= 0 || feature < c2 { return -3 }
        if feature < c1 { return -2 }
        if feature < c0 { return -1 }
        return 0
    }

    package static func fujiFeature68(negaRef: [UInt8], tOwn: Int64, wordsG: Int64) throws -> Int64 {
        func i16At(_ o: Int) throws -> Int64 {
            guard o >= 0, o + 2 <= negaRef.count else {
                throw FrontierError.invalidData("ValueError: NegaRefParam too short (\(negaRef.count) bytes, need \(o + 2))")
            }
            let u = UInt16(negaRef[o]) | (UInt16(negaRef[o + 1]) << 8)
            return Int64(Int16(bitPattern: u))
        }
        if wordsG == 0 {
            return tOwn - (try i16At(0x3a))
        }
        _ = try i16At(138 + 2 * 4095)
        let h = try i16At(0x32)
        guard (0..<4096).contains(h) else {
            throw FrontierError.invalidData("ValueError: NegaRefParam h=\(h) out of 0..4095")
        }
        let idx = Int(min(max(h + tOwn - wordsG, 0), 4095))
        return (try i16At(138 + 2 * idx)) - (try i16At(138 + 2 * Int(h)))
    }

    package static func fujiCode(step: Int64, under: Int64, exposureClass: Int64) throws -> Int64 {
        guard (-3...3).contains(step), (-2...0).contains(under), (-3...0).contains(exposureClass) else {
            throw FrontierError.invalidData("ValueError: (\(step), \(under), \(exposureClass))")
        }
        return fujiCodeBase + 100 * (-exposureClass) + 10 * (-under) + step + 3
    }

    package static func paramFor(code: Int64, tables t: Tables) throws -> [UInt8] {
        if code < fujiCodeBase {
            return try sharpParamBlock(level: code, stat: t.stat)
        }
        guard let fuji = t.fuji else {
            throw FrontierError.missingInput("sharp code \(code) needs hyper_sharp_fuji.bin")
        }
        let c = code - fujiCodeBase
        let ci = c / 100
        let ui = (c / 10) % 10
        let si = c % 10
        guard (0...3).contains(ci), (0...2).contains(ui), (0...6).contains(si) else {
            throw FrontierError.invalidData("ValueError: bad Fuji sharp code \(code)")
        }
        let i = Int(ci * 21 + ui * 7 + si)
        let (lo, hi) = fujiVar
        let n = hi - lo
        guard fuji.count >= fujiStruct + (i + 1) * n else {
            throw FrontierError.invalidData("hyper_sharp_fuji.bin too short (\(fuji.count) bytes)")
        }
        var p = Array(fuji[0..<fujiStruct])
        p.replaceSubrange(lo..<hi, with: fuji[(fujiStruct + i * n)..<(fujiStruct + (i + 1) * n)])
        return p
    }

    package static func sharpParamBlock(level lv: Int64, stat: [UInt8]) throws -> [UInt8] {
        guard !stat.isEmpty && stat.count <= paramLen else {
            throw FrontierError.invalidData("sharpness needs sharp_static.bin (got \(stat.count) bytes)")
        }
        var p = [UInt8](repeating: 0, count: paramLen)
        p.replaceSubrange(0..<stat.count, with: stat)
        putI16(&p, 0x26b0, 0)
        let weights: [Int16] = [70, 56, 28, 8, 1]
        for (i, w) in weights.enumerated() {
            putI16(&p, 0x26b8 + 2 * i, w)
        }
        putI16(&p, 0x26ce, 2)
        putI16(&p, 0x26d0, 1)
        let clipV: Int16 = lv.magnitude > 6 ? 220 : Int16(60 + 30 * lv.magnitude)
        putI16(&p, 0x26d8, -clipV)
        putI16(&p, 0x26da, clipV)
        let step = Double.pi / 8.0
        for o in 0..<8 {
            let ang = Double(o) * step
            let nx = cos(ang)
            let ny = sin(ang)
            let tx = -ny
            let ty = nx
            for k in 0..<10 {
                let t = (Double(k) - 4.5) * 0.4
                let px = min(max(pyround(4.0 + nx + tx * t), 2), 6)
                let py = min(max(pyround(3.5 + ny + ty * t), 2), 5)
                let mx = min(max(pyround(4.0 - nx + tx * t), 2), 6)
                let my = min(max(pyround(3.5 - ny + ty * t), 2), 5)
                func at(_ j: Int) -> Int { 0x13d0 + j * 80 + o * 10 + k }
                p[at(0)] = UInt8(px)
                p[at(1)] = UInt8(py)
                p[at(2)] = UInt8(mx)
                p[at(3)] = UInt8(my)
                let yx = Int64(4 + (k % 3 - 1))
                let yy = Int64(3 + (k / 3 - 1))
                p[at(4)] = UInt8(min(max(yx, 2), 6))
                p[at(5)] = UInt8(min(max(yy, 2), 5))
            }
        }
        for i in 0..<512 {
            let ramp = min(Double(i) / 96.0, 1.0)
            let gm: Int64
            let gf: Int64
            if lv > 0 {
                gm = min(pyround(64.0 + (Double(lv) * 16.0) * ramp), 255)
                gf = min(pyround((Double(lv) * 4.0) * ramp), 64)
            } else {
                gm = max(pyround(64.0 + (Double(lv) * 18.0) * (1.0 - 0.5 * ramp)), 0)
                gf = 0
            }
            for c in 0..<3 {
                p[0x15b0 + c * 0x200 + i] = UInt8(gm)
                p[0x1bb0 + c * 0x200 + i] = UInt8(gf)
            }
            p[0x21b0 + i] = lv > 0 ? UInt8(pyround(64.0 - 52.0 * ramp)) : 64
            p[0x23b0 + i] = 8
        }
        for i in 0..<256 {
            let th = max(36 - Int16(i) / 10, 12)
            for off in [0x26dc, 0x28dc, 0x2adc, 0x2cdc] {
                putI16(&p, off + 2 * i, th)
            }
        }
        return p
    }

    /// `_classify_5x5`: orientation `0...7` per pixel.
    package static func classify(_ hp: Plane, qLut: ArraySlice<UInt8>, dirLut: ArraySlice<UInt8>) -> [UInt8] {
        let h = hp.h
        let w = hp.w
        var out = [UInt8](repeating: 0, count: h * w)
        guard h > 4, w > 6 else { return out }
        let last = Int32(qLut.count - 1)
        var csum = [Int32](repeating: 0, count: w)
        var cdif = [Int32](repeating: 0, count: w)

        hp.d.withUnsafeBufferPointer { hpb in
            qLut.withUnsafeBufferPointer { qb in
                dirLut.withUnsafeBufferPointer { db in
                    out.withUnsafeMutableBufferPointer { ob in
                        csum.withUnsafeMutableBufferPointer { csb in
                            cdif.withUnsafeMutableBufferPointer { cdb in
                                guard let hpp = hpb.baseAddress,
                                      let qp = qb.baseAddress,
                                      let dp = db.baseAddress,
                                      let op = ob.baseAddress,
                                      let csp = csb.baseAddress,
                                      let cdp = cdb.baseAddress else { return }
                                for r in 2..<(h - 2) {
                                    let rm2 = (r - 2) * w
                                    let rm1 = (r - 1) * w
                                    let r0 = r * w
                                    let rp1 = (r + 1) * w
                                    let rp2 = (r + 2) * w
                                    for c in 0..<w {
                                        let t2 = hpp[rm2 + c] &+ hpp[rm1 + c]
                                        let b2 = hpp[rp1 + c] &+ hpp[rp2 + c]
                                        csp[c] = t2 &+ hpp[r0 + c] &+ b2
                                        cdp[c] = t2 &- b2
                                    }
                                    for c in 3..<(w - 3) {
                                        let gy = cdp[c - 2] &+ cdp[c - 1] &+ cdp[c] &+ cdp[c + 1] &+ cdp[c + 2]
                                        let gx = (csp[c + 1] &+ csp[c + 2]) &- (csp[c - 2] &+ csp[c - 1])
                                        let iyRaw = ((gy &* 0x3333) >> 17) &+ 0x3ff
                                        let ixRaw = ((gx &* 0x3333) >> 17) &+ 0x3ff
                                        let iy = Int(iyRaw < 0 ? 0 : (iyRaw > last ? last : iyRaw))
                                        let ix = Int(ixRaw < 0 ? 0 : (ixRaw > last ? last : ixRaw))
                                        op[r0 + c] = dp[Int(qp[iy]) * 55 + Int(qp[ix])]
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
