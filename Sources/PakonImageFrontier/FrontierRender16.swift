import Foundation
import Metal
import PakonImageMetal

public enum FrontierRender16 {
    public static let postChunk: Int = 1 << 17
    public static let chainFChunk: Int = 1 << 17
    public static let finishChunk: Int = 1 << 17
    public static let smoothN: Int = 9

    public enum Ht: Sendable {
        case off
        case table([Int64])
        case auto(tbl: [UInt8], p: Double)
        case flags(tbl: [UInt8], p: Double, on: Bool, preview: [UInt16])
        case comp(tbl: [UInt8], p: Double, preview: [UInt16])
    }

    public struct Params {
        public var white: [Double]
        public var base: [Double]?
        public var matrix: [Double]?
        public var k: [Int64]
        public var gain: [Double]
        public var tab: [[Int64]]
        public var off: Double
        public var coff: Double
        public var g: Double
        public var fit: [Double]
        public var blsl: [Double]?
        public var dcmy: [Double]
        public var ck: Double
        public var ht: Ht
        public var sharp: Int64
        public var tone: [Int64]?
        public var sat: Int64
        public var satGain: Double?
        public var ps: Double
        public var pm: Double
        public var ph: Double
        public var bs: [Double]
        public var bh: [Double]
        public var ci: Double
        public var stdtone: [[Int64]]
        public var c3d: FrontierFloatCube
        public var out: FrontierFloatCube
        public var aza: FrontierFloatCube?
        public var sharpTabs: FrontierSharp.Tables
        public var smooth: Bool
        public var uo: [[Int64]]?
        public var gb: [Double]?
        public var workers: Int

        public init(
            white: [Double],
            base: [Double]? = nil,
            matrix: [Double]? = nil,
            k: [Int64],
            gain: [Double],
            tab: [[Int64]],
            off: Double,
            coff: Double,
            g: Double,
            fit: [Double],
            blsl: [Double]? = nil,
            dcmy: [Double],
            ck: Double,
            ht: Ht,
            sharp: Int64,
            tone: [Int64]? = nil,
            sat: Int64,
            satGain: Double? = nil,
            ps: Double = 0.0,
            pm: Double = 0.0,
            ph: Double = 0.0,
            bs: [Double] = [0.0, 0.0, 0.0],
            bh: [Double] = [0.0, 0.0, 0.0],
            ci: Double = 0.0,
            stdtone: [[Int64]],
            c3d: FrontierFloatCube,
            out: FrontierFloatCube,
            aza: FrontierFloatCube? = nil,
            sharpTabs: FrontierSharp.Tables,
            smooth: Bool = true,
            uo: [[Int64]]? = nil,
            gb: [Double]? = nil,
            workers: Int = 1
        ) {
            self.white = white
            self.base = base
            self.matrix = matrix
            self.k = k
            self.gain = gain
            self.tab = tab
            self.off = off
            self.coff = coff
            self.g = g
            self.fit = fit
            self.blsl = blsl
            self.dcmy = dcmy
            self.ck = ck
            self.ht = ht
            self.sharp = sharp
            self.tone = tone
            self.sat = sat
            self.satGain = satGain
            self.ps = ps
            self.pm = pm
            self.ph = ph
            self.bs = bs
            self.bh = bh
            self.ci = ci
            self.stdtone = stdtone
            self.c3d = c3d
            self.out = out
            self.aza = aza
            self.sharpTabs = sharpTabs
            self.smooth = smooth
            self.uo = uo
            self.gb = gb
            self.workers = workers
        }
    }

    /// `float_render.to_uint16`: `round(clip(x, 0, 255) * 257)` (round half to even), as `UInt16`.
    public static func toUInt16(_ x: [Float]) -> [UInt16] {
        var out = [UInt16](repeating: 0, count: x.count)
        x.withUnsafeBufferPointer { xb in
            out.withUnsafeMutableBufferPointer { ob in
                guard let xp = xb.baseAddress, let op = ob.baseAddress else { return }
                for i in 0..<x.count {
                    let v = Double(xp[i])
                    if v.isNaN {
                        op[i] = 0
                    } else {
                        let clamped = v < 0.0 ? 0.0 : (v > 255.0 ? 255.0 : v)
                        op[i] = UInt16((clamped * 257.0).rounded(.toNearestOrEven))
                    }
                }
            }
        }
        return out
    }

    /// Rounds float32 `0...255` values to `UInt8` matching Rust `v.clamp(0.0, 255.0).round() as u8`.
    public static func toUInt8(_ x: [Float]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: x.count)
        x.withUnsafeBufferPointer { xb in
            out.withUnsafeMutableBufferPointer { ob in
                guard let xp = xb.baseAddress, let op = ob.baseAddress else { return }
                for i in 0..<x.count {
                    let v = xp[i]
                    if v.isNaN {
                        op[i] = 0
                    } else {
                        let clamped = v < 0.0 ? Float(0.0) : (v > 255.0 ? Float(255.0) : v)
                        op[i] = UInt8(clamped.rounded(.toNearestOrAwayFromZero))
                    }
                }
            }
        }
        return out
    }

    /// Compute the post-NegaInput `Float` codes (`h*w*3`) from the linear scan (`h*w*3` `Double`).
    public static func postCodes(lin: [Double], h: Int, w: Int, params p: Params) throws -> [Float] {
        guard h >= 0, w >= 0 else {
            throw FrontierError.invalidDimensions("render16: negative dimensions \(h)x\(w)")
        }
        let n = h * w
        guard lin.count == n * 3 else {
            throw FrontierError.invalidDimensions("render16: lin must be \(h)x\(w)x3, got \(lin.count) values")
        }
        let workers = max(p.workers, 1)
        let codes = try FrontierInputCodes.densityCodesExact(
            lin: lin,
            w: w,
            white: p.white,
            codesPerD: 512.0,
            matrix: p.matrix,
            base: p.base
        )
        let kf = p.k.map { Double($0) / 8192.0 }
        let parts = try FrontierBanding.parMap(
            bands: FrontierBanding.bands(n: n, chunk: postChunk, workers: workers),
            workers: workers
        ) { s, e in
            try FrontierChainFloat.postInputF32(Array(codes[(s * 3)..<(e * 3)]), k: kf, gain: p.gain)
        }
        return parts.count == 1 ? parts[0] : parts.flatMap { $0 }
    }

    /// Compute the post-NegaInput `Float` codes (`h*w*3`) directly from raw `UInt16` RGB samples via `FrontierInputCodes.densityLut`.
    public static func postCodesFromU16(
        raw: [UInt16],
        h: Int,
        w: Int,
        lut: [[Double]],
        params p: Params
    ) throws -> [Float] {
        guard h >= 0, w >= 0 else {
            throw FrontierError.invalidDimensions("render16: negative dimensions \(h)x\(w)")
        }
        let n = h * w
        guard raw.count == n * 3 else {
            throw FrontierError.invalidDimensions("render16: raw must be \(h)x\(w)x3, got \(raw.count) values")
        }
        let workers = max(p.workers, 1)
        let codes = try FrontierInputCodes.densityCodesExactFromU16(
            raw: raw,
            w: w,
            lut: lut,
            codesPerD: 512.0,
            matrix: p.matrix,
            base: p.base
        )
        let kf = p.k.map { Double($0) / 8192.0 }
        let parts = try FrontierBanding.parMap(
            bands: FrontierBanding.bands(n: n, chunk: postChunk, workers: workers),
            workers: workers
        ) { s, e in
            try FrontierChainFloat.postInputF32(Array(codes[(s * 3)..<(e * 3)]), k: kf, gain: p.gain)
        }
        return parts.count == 1 ? parts[0] : parts.flatMap { $0 }
    }

    private static func finishStage(
        x10 initialX10: [Float],
        h: Int,
        w: Int,
        ta: [Int64]?,
        mid: [Double]?,
        params p: Params,
        workers: Int
    ) throws -> (out: [Float], mid: [Double]?, htOn: Bool) {
        let n = h * w
        var x10 = initialX10
        let htOn = (ta != nil)
        if let ta {
            let hp = FrontierHypertoneFloat.Params(
                w: [40, 48, 40],
                n: 3,
                f1: (0, 0),
                f2: (96, 512),
                tb: (0..<1024).map { Double($0) }
            )
            let tafRaw = ta.map { Double($0) }
            let taf = p.smooth ? try FrontierSmooth.dequantize(tafRaw, n: smoothN) : tafRaw
            x10 = try FrontierHypertoneFloat.hypertoneFloat(x10, h: h, w: w, params: hp, ta: taf)
        }
        if p.sharp != 0 {
            x10 = try sharpen(x10, h: h, w: w, level: p.sharp, tables: p.sharpTabs, workers: workers)
        }
        if let l = p.tone {
            let lf = l.map { Double($0) }
            x10 = try FrontierToneFloat.toneFloatCodes(x10, lf)
        }
        let pro = p.ps != 0.0 || p.pm != 0.0 || p.ph != 0.0
            || p.bs.contains(where: { $0 != 0.0 })
            || p.bh.contains(where: { $0 != 0.0 })
        let st: [[Int64]]
        if pro {
            let flat = p.stdtone[0] + p.stdtone[1] + p.stdtone[2]
            let r = try FrontierRegamma.regamma(st: flat, ps: p.ps, pm: p.pm, ph: p.ph, bs: p.bs, bh: p.bh)
            st = [
                Array(r[0..<1024]),
                Array(r[1024..<2048]),
                Array(r[2048..<3072]),
            ]
        } else {
            st = p.stdtone
        }
        var stf = [[Double]](repeating: [], count: 3)
        for c in 0..<3 {
            let t = st[c].map { Double($0) }
            stf[c] = p.smooth ? try FrontierSmooth.dequantize(t, n: smoothN) : t
        }
        let cm: [Double]?
        if let gain = p.satGain {
            if abs(gain - 1.0) > 1e-12 {
                let m = FrontierUnits.chromaMatrixForScale(gain)
                cm = [
                    m[0][0], m[0][1], m[0][2],
                    m[1][0], m[1][1], m[1][2],
                    m[2][0], m[2][1], m[2][2],
                ]
            } else {
                cm = nil
            }
        } else if p.sat != 0 {
            let m = FrontierUnits.chromaMatrix(p.sat)
            cm = [
                m[0][0], m[0][1], m[0][2],
                m[1][0], m[1][1], m[1][2],
                m[2][0], m[2][1], m[2][2],
            ]
        } else {
            cm = nil
        }
        let parts = try FrontierBanding.parMap(
            bands: FrontierBanding.bands(n: n, chunk: finishChunk, workers: workers),
            workers: workers
        ) { s, e in
            try FrontierFinishFloat.applyF32(x10[(s * 3)..<(e * 3)], st: stf, cm: cm, c3d: p.c3d, out: p.out)
        }
        var out = parts.count == 1 ? parts[0] : parts.flatMap { $0 }
        if p.ci != 0.0 {
            guard let aza = p.aza else {
                throw FrontierError.missingInput("render16: ci needs the AZA cube")
            }
            var dsat = p.ci * 0.5
            if dsat < 0.0 { dsat *= 0.5 }
            let ciParts = try FrontierBanding.parMap(
                bands: FrontierBanding.bands(n: n, chunk: finishChunk, workers: workers),
                workers: workers
            ) { s, e in
                try FrontierCiFloat.apply(out[(s * 3)..<(e * 3)], aza: aza, dsat: dsat)
            }
            out = ciParts.count == 1 ? ciParts[0] : ciParts.flatMap { $0 }
        }
        return (out, mid, htOn)
    }

    public static func render16FromPost(
        post: [Float],
        h: Int,
        w: Int,
        params p: Params
    ) throws -> (out: [Float], mid: [Double]?, htOn: Bool) {
        guard h >= 0, w >= 0, p.dcmy.count == 4 else {
            throw FrontierError.invalidDimensions("render16_from_post: invalid dimensions or dcmy")
        }
        let n = h * w
        guard post.count == n * 3 else {
            throw FrontierError.invalidDimensions("render16_from_post: post must be \(h)x\(w)x3, got \(post.count) values")
        }
        if case .auto = p.ht {
            throw FrontierError.invalidData("render16_from_post: Ht::Auto requires lin; use render16()")
        }
        let workers = max(p.workers, 1)
        let (res, x23, fe, postM) = try FrontierFit.renderFit(p.fit)
        let dc = FrontierUnits.dcmyOffsets(d: p.dcmy[0], c: p.dcmy[1], m: p.dcmy[2], y: p.dcmy[3])
        let (a, b) = try FrontierFloatTables.floatTables(FrontierFloatTables.Params(
            tab: p.tab,
            res: res,
            units: FrontierFloatTables.unitsOf(off: p.off, coff: p.coff, g: p.g, gb: p.gb, blsl: p.blsl, dcmy: dc, ckey: p.ck),
            uo: p.uo?.map { ch in ch.map { Double($0) } },
            bint: nil,
            smooth: p.smooth,
            analytic: false
        ))
        let mid: [Double]? = (x23 != 1.0) ? try FrontierPivot.pivotF32(post: post, h: h, w: w) : nil
        let ch = FrontierChainFloat.Chain(
            a: a,
            b: b,
            mid: mid,
            x23: (mid != nil) ? x23 : 1.0,
            fe: fe.map { (m: $0.matrix, g: $0.gain) },
            m: postM
        )
        let parts = try FrontierBanding.parMap(
            bands: FrontierBanding.bands(n: n, chunk: chainFChunk, workers: workers),
            workers: workers
        ) { s, e in
            try FrontierChainFloat.chainF32(post[(s * 3)..<(e * 3)], ch)
        }
        let x10 = parts.count == 1 ? parts[0] : parts.flatMap { $0 }

        let ta: [Int64]?
        switch p.ht {
        case .off:
            ta = nil
        case .table(let t):
            ta = t
        case .auto:
            fatalError("unreachable")
        case .flags(let tbl, let pd, let on, let preview):
            if !on {
                ta = nil
            } else {
                let img = try FrontierHtFlags.statImageUo(
                    post: preview, tab: p.tab, off: p.off, coff: p.coff, g: p.g,
                    blsl: p.blsl, gb: p.gb, uo: p.uo, res: res, fe: fe, m: postM
                )
                ta = try FrontierHtFlags.tableOf(img: img, tbl: tbl, p: pd)
            }
        case .comp(let tbl, let pd, let preview):
            let img = try FrontierHtFlags.statImageUo(
                post: preview, tab: p.tab, off: p.off, coff: p.coff, g: p.g,
                blsl: p.blsl, gb: p.gb, uo: p.uo, res: res, fe: fe, m: postM
            )
            guard let resHt = try FrontierHtBlock.make(img, tbl: tbl, p: pd, par6: 0.0, par8: 0.0, force: false) else {
                throw FrontierError.runtimeError("render16: ht_block found no tail point in the statistics image")
            }
            ta = resHt.active ? resHt.ta : nil
        }

        return try finishStage(x10: x10, h: h, w: w, ta: ta, mid: mid, params: p, workers: workers)
    }

    private static func hashU64(_ bytes: UnsafeRawBufferPointer, seed: UInt64 = 0xcbf29ce484222325) -> UInt64 {
        var h = seed
        let prime: UInt64 = 0x100000001b3
        h ^= UInt64(bitPattern: Int64(bytes.count))
        h = h &* prime
        let nWords = bytes.count / 8
        for i in 0..<nWords {
            h ^= bytes.loadUnaligned(fromByteOffset: i * 8, as: UInt64.self)
            h = h &* prime
        }
        for i in (nWords * 8)..<bytes.count {
            h ^= UInt64(bytes[i])
            h = h &* prime
        }
        return h
    }

    private static func makeSharpDesc(level: Int64, tables t: FrontierSharp.Tables) throws -> MetalFrontierSharpDesc {
        let p = try FrontierSharp.paramFor(code: level, tables: t)
        @inline(__always)
        func getI16(_ off: Int) -> Float {
            let u = UInt16(p[off]) | (UInt16(p[off + 1]) << 8)
            return Float(Int16(bitPattern: u))
        }
        let w9: [Float] = [0, 1, 2, 3, 4].map { getI16(0x26b8 + 2 * $0) }
        let qLut = Array(p[0..<0x800])
        let dirLut = Array(p[0x7ff..<(0x7ff + 55 * 55)])
        var tapOffsets = [Int32](repeating: 0, count: 6 * 8 * 10)
        for j in 0..<6 {
            for o in 0..<8 {
                for k in 0..<10 {
                    let b = p[0x13d0 + j * 80 + o * 10 + k]
                    tapOffsets[(j * 8 + o) * 10 + k] = Int32(Int8(bitPattern: b)) - 4
                }
            }
        }
        let w3_0 = getI16(0x26ce)
        let w3_1 = getI16(0x26d0)
        let clipLo = getI16(0x26d8)
        let clipHi = getI16(0x26da)
        let ymMed = p[0x21b0..<(0x21b0 + 512)].map { Float($0) }
        let ymFin = p[0x23b0..<(0x23b0 + 512)].map { Float($0) }
        let thY = (0..<256).map { getI16(0x2cdc + 2 * $0) }
        var thC = [Float]()
        thC.reserveCapacity(3 * 256)
        var gMed = [Float]()
        gMed.reserveCapacity(3 * 512)
        var gFin = [Float]()
        gFin.reserveCapacity(3 * 512)
        for c in 0..<3 {
            for i in 0..<256 { thC.append(getI16(0x26dc + c * 0x200 + 2 * i)) }
            for i in 0..<512 { gMed.append(Float(p[0x15b0 + c * 0x200 + i])) }
            for i in 0..<512 { gFin.append(Float(p[0x1bb0 + c * 0x200 + i])) }
        }
        var key: UInt64 = 0xcbf29ce484222325 ^ UInt64(bitPattern: level)
        key = key &* 0x100000001b3
        key = p.withUnsafeBytes { hashU64($0, seed: key) }
        return MetalFrontierSharpDesc(
            cacheKey: key,
            w9: w9,
            w3_0: w3_0,
            w3_1: w3_1,
            clipLo: clipLo,
            clipHi: clipHi,
            qLut: qLut,
            dirLut: dirLut,
            tapOffsets: tapOffsets,
            thC: thC,
            thY: thY,
            ymMed: ymMed,
            ymFin: ymFin,
            gMed: gMed,
            gFin: gFin
        )
    }

    /// Metal GPU fast path for `render16FromPost`, returning `nil` to fall back to CPU when
    /// unsupported options (`tone`, `ci`) or Metal unavailability occur.
    public static func render16FromPostGPU(
        post: [Float],
        postBuf existingBuf: MTLBuffer? = nil,
        cachedMid: [Double]? = nil,
        h: Int,
        w: Int,
        params p: Params,
        needU8: Bool,
        needU16: Bool
    ) throws -> (u8: [UInt8]?, u16: [UInt16]?)? {
        guard h > 0, w > 0, p.dcmy.count == 4, p.tone == nil, p.ci == 0.0,
              let metal = MetalEngine.shared else {
            return nil
        }
        let n = h * w
        guard post.count == n * 3 else {
            throw FrontierError.invalidDimensions("render16_from_post_gpu: post must be \(h)x\(w)x3, got \(post.count) values")
        }
        if case .auto = p.ht {
            throw FrontierError.invalidData("render16_from_post_gpu: Ht::Auto requires lin; use render16()")
        }

        let (res, x23, fe, postM) = try FrontierFit.renderFit(p.fit)
        let dc = FrontierUnits.dcmyOffsets(d: p.dcmy[0], c: p.dcmy[1], m: p.dcmy[2], y: p.dcmy[3])
        let (a, b) = try FrontierFloatTables.floatTables(FrontierFloatTables.Params(
            tab: p.tab,
            res: res,
            units: FrontierFloatTables.unitsOf(off: p.off, coff: p.coff, g: p.g, gb: p.gb, blsl: p.blsl, dcmy: dc, ckey: p.ck),
            uo: p.uo?.map { ch in ch.map { Double($0) } },
            bint: nil,
            smooth: p.smooth,
            analytic: false
        ))
        let mid: [Double]?
        if x23 != 1.0 {
            if let cm = cachedMid, cm.count == 3 {
                mid = cm
            } else {
                mid = try FrontierPivot.pivotF32(post: post, h: h, w: w)
            }
        } else {
            mid = nil
        }

        let ta: [Int64]?
        switch p.ht {
        case .off:
            ta = nil
        case .table(let t):
            ta = t
        case .auto:
            return nil
        case .flags(let tbl, let pd, let on, let preview):
            if !on {
                ta = nil
            } else {
                let img = try FrontierHtFlags.statImageUo(
                    post: preview, tab: p.tab, off: p.off, coff: p.coff, g: p.g,
                    blsl: p.blsl, gb: p.gb, uo: p.uo, res: res, fe: fe, m: postM
                )
                ta = try FrontierHtFlags.tableOf(img: img, tbl: tbl, p: pd)
            }
        case .comp(let tbl, let pd, let preview):
            let img = try FrontierHtFlags.statImageUo(
                post: preview, tab: p.tab, off: p.off, coff: p.coff, g: p.g,
                blsl: p.blsl, gb: p.gb, uo: p.uo, res: res, fe: fe, m: postM
            )
            guard let resHt = try FrontierHtBlock.make(img, tbl: tbl, p: pd, par6: 0.0, par8: 0.0, force: false) else {
                throw FrontierError.runtimeError("render16: ht_block found no tail point in the statistics image")
            }
            ta = resHt.active ? resHt.ta : nil
        }

        let htTaFloat: [Float]?
        if let ta {
            guard !ta.isEmpty else {
                throw FrontierError.invalidData("hypertoneFloat: empty table")
            }
            let tafRaw = ta.map { Double($0) }
            let taf = p.smooth ? try FrontierSmooth.dequantize(tafRaw, n: smoothN) : tafRaw
            htTaFloat = taf.map { Float($0) }
        } else {
            htTaFloat = nil
        }

        let sharpDesc: MetalFrontierSharpDesc? = (p.sharp != 0 && h > 12 && w > 12)
            ? try makeSharpDesc(level: p.sharp, tables: p.sharpTabs)
            : nil

        guard p.stdtone.count == 3 && p.stdtone.allSatisfy({ $0.count == 1024 }) else {
            throw FrontierError.invalidData("finishFloat: STDTONE must be 3x1024")
        }
        let pro = p.ps != 0.0 || p.pm != 0.0 || p.ph != 0.0
            || p.bs.contains(where: { $0 != 0.0 })
            || p.bh.contains(where: { $0 != 0.0 })
        let st: [[Int64]]
        if pro {
            let flat = p.stdtone[0] + p.stdtone[1] + p.stdtone[2]
            let r = try FrontierRegamma.regamma(st: flat, ps: p.ps, pm: p.pm, ph: p.ph, bs: p.bs, bh: p.bh)
            st = [Array(r[0..<1024]), Array(r[1024..<2048]), Array(r[2048..<3072])]
        } else {
            st = p.stdtone
        }
        var stFlat = [Float]()
        stFlat.reserveCapacity(3072)
        for c in 0..<3 {
            let t = st[c].map { Double($0) }
            let sf = p.smooth ? try FrontierSmooth.dequantize(t, n: smoothN) : t
            for v in sf { stFlat.append(Float(v)) }
        }
        let stKey = stFlat.withUnsafeBytes { hashU64($0, seed: p.smooth ? 0x1234_5678_9abc_def0 : 0x0fed_cba9_8765_4321) }

        let cmFloat: [Float]?
        if let gain = p.satGain {
            if abs(gain - 1.0) > 1e-12 {
                let m = FrontierUnits.chromaMatrixForScale(gain)
                cmFloat = [
                    Float(m[0][0]), Float(m[0][1]), Float(m[0][2]),
                    Float(m[1][0]), Float(m[1][1]), Float(m[1][2]),
                    Float(m[2][0]), Float(m[2][1]), Float(m[2][2]),
                ]
            } else {
                cmFloat = nil
            }
        } else if p.sat != 0 {
            let m = FrontierUnits.chromaMatrix(p.sat)
            cmFloat = [
                Float(m[0][0]), Float(m[0][1]), Float(m[0][2]),
                Float(m[1][0]), Float(m[1][1]), Float(m[1][2]),
                Float(m[2][0]), Float(m[2][1]), Float(m[2][2]),
            ]
        } else {
            cmFloat = nil
        }

        guard a.count == 3, b.count == 3, !a[0].isEmpty, !b[0].isEmpty,
              a[0].count == a[1].count, a[0].count == a[2].count,
              b[0].count == b[1].count, b[0].count == b[2].count else {
            return nil
        }
        let aLen = a[0].count
        let bLen = b[0].count
        var aFlat = [Float]()
        aFlat.reserveCapacity(3 * aLen)
        for c in 0..<3 { for v in a[c] { aFlat.append(Float(v)) } }
        var bFlat = [Float]()
        bFlat.reserveCapacity(3 * bLen)
        for c in 0..<3 { for v in b[c] { bFlat.append(Float(v)) } }

        let postBuf: MTLBuffer
        if let existingBuf {
            postBuf = existingBuf
        } else if let created = metal.makeFrontierPostBuffer(post) {
            postBuf = created
        } else {
            return nil
        }

        let c3dDesc = MetalFrontierCubeDesc(
            cacheKey: p.c3d.cacheKey,
            k: p.c3d.k,
            idx: p.c3d.idx,
            base: p.c3d.base,
            inv: p.c3d.inv,
            n1: p.c3d.n1,
            outmax: p.c3d.outmax
        )
        let outDesc = MetalFrontierCubeDesc(
            cacheKey: p.out.cacheKey,
            k: p.out.k,
            idx: p.out.idx,
            base: p.out.base,
            inv: p.out.inv,
            n1: p.out.n1,
            outmax: p.out.outmax
        )
        let gpuParams = MetalFrontierRenderParams(
            h: h,
            w: w,
            aLut: aFlat,
            bLut: bFlat,
            aLen: aLen,
            bLen: bLen,
            mid: mid.map { (Float($0[0]), Float($0[1]), Float($0[2])) },
            x23: Float(mid != nil ? x23 : 1.0),
            feM: fe?.matrix.map { Float($0) },
            feG: fe?.gain.map { Float($0) },
            postM: postM?.map { Float($0) },
            htTa: htTaFloat,
            sharp: sharpDesc,
            stdtoneKey: stKey,
            stdtoneLut: stFlat,
            cm: cmFloat,
            c3d: c3dDesc,
            out: outDesc,
            needU8: needU8,
            needU16: needU16
        )
        return metal.renderFrontier(postBuf: postBuf, params: gpuParams)
    }

    public static func render16(
        lin: [Double],
        h: Int,
        w: Int,
        params p: Params
    ) throws -> (out: [Float], mid: [Double]?, htOn: Bool) {
        let post = try postCodes(lin: lin, h: h, w: w, params: p)
        guard case .auto(let tbl, let pd) = p.ht else {
            return try render16FromPost(post: post, h: h, w: w, params: p)
        }
        let n = h * w
        let workers = max(p.workers, 1)
        let (res, x23, fe, postM) = try FrontierFit.renderFit(p.fit)
        let dc = FrontierUnits.dcmyOffsets(d: p.dcmy[0], c: p.dcmy[1], m: p.dcmy[2], y: p.dcmy[3])
        let (a, b) = try FrontierFloatTables.floatTables(FrontierFloatTables.Params(
            tab: p.tab,
            res: res,
            units: FrontierFloatTables.unitsOf(off: p.off, coff: p.coff, g: p.g, gb: p.gb, blsl: p.blsl, dcmy: dc, ckey: p.ck),
            uo: p.uo?.map { ch in ch.map { Double($0) } },
            bint: nil,
            smooth: p.smooth,
            analytic: false
        ))
        let mid: [Double]? = (x23 != 1.0) ? try FrontierPivot.pivotF32(post: post, h: h, w: w) : nil
        let ch = FrontierChainFloat.Chain(
            a: a,
            b: b,
            mid: mid,
            x23: (mid != nil) ? x23 : 1.0,
            fe: fe.map { (m: $0.matrix, g: $0.gain) },
            m: postM
        )
        let parts = try FrontierBanding.parMap(
            bands: FrontierBanding.bands(n: n, chunk: chainFChunk, workers: workers),
            workers: workers
        ) { s, e in
            try FrontierChainFloat.chainF32(post[(s * 3)..<(e * 3)], ch)
        }
        let x10 = parts.count == 1 ? parts[0] : parts.flatMap { $0 }

        let ci = try FrontierInputCodes.densityCodes(lin: lin, w: w, white: p.white, codesPerD: 512.0, matrix: p.matrix, base: p.base)
        let pi = try FrontierPostInput.postInput(x: ci, k: p.k, gain: p.gain)
        let (ah, bh) = try FrontierTables.tables(FrontierTablesParams(
            tab: p.tab,
            res: res,
            units: FrontierFloatTables.unitsOf(off: p.off, coff: p.coff, g: p.g, gb: p.gb, blsl: p.blsl, dcmy: nil, ckey: 0.0),
            uo: p.uo,
            stat: true
        ))
        let bh32 = bh.map { ch in ch.map { Int32(truncatingIfNeeded: $0) } }
        let midi: [Double]? = (x23 != 1.0) ? try FrontierPivot.pivot(post: pi, h: h, w: w) : nil
        let chh = FrontierChainParams(a: ah, b: bh32, mid: midi.map { ($0, x23) }, fe: fe, m: postM)
        let pi32 = pi.map { Int32($0) }
        let imgParts = try FrontierBanding.parMap(
            bands: FrontierBanding.bands(n: n, chunk: FrontierBanding.chainChunk, workers: workers),
            workers: workers
        ) { s, e in
            try FrontierChain.chainCodes(Array(pi32[(s * 3)..<(e * 3)]), params: chh)
        }
        let img = imgParts.count == 1 ? imgParts[0] : imgParts.flatMap { $0 }
        guard let resHt = try FrontierHtBlock.make(img, tbl: tbl, p: pd, par6: 0.0, par8: 0.0, force: false) else {
            throw FrontierError.runtimeError("render16: ht_block found no tail point in the statistics image")
        }
        let ta: [Int64]? = resHt.active ? resHt.ta : nil

        return try finishStage(x10: x10, h: h, w: w, ta: ta, mid: mid, params: p, workers: workers)
    }

    private static func sharpen(
        _ x10: [Float],
        h: Int,
        w: Int,
        level: Int64,
        tables t: FrontierSharp.Tables,
        workers: Int
    ) throws -> [Float] {
        let denom = 2 * workers
        let rows = max(256, (h + denom - 1) / denom)
        if h <= rows || workers == 1 {
            return try FrontierSharpFloat.ymixFloat(x10, h: h, w: w, level: level, tables: t)
        }
        var bs = [(Int, Int)]()
        var a = 0
        while a < h {
            bs.append((a, min(a + rows, h)))
            a += rows
        }
        let halo = FrontierBanding.bandHalo
        let parts = try FrontierBanding.parMap(bands: bs, workers: workers) { a, b in
            let a0 = max(0, a - halo)
            let b0 = min(b + halo, h)
            let o = try FrontierSharpFloat.ymixFloat(x10[(a0 * w * 3)..<(b0 * w * 3)], h: b0 - a0, w: w, level: level, tables: t)
            let start = (a - a0) * w * 3
            let len = (b - a) * w * 3
            return Array(o[start..<(start + len)])
        }
        return parts.flatMap { $0 }
    }
}
