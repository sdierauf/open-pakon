import Foundation

package enum FrontierHtFlags {
    /// `jcommon.X0` (23 values) with `in_c = 1` appended (`x[23]` is unused here: no pivot).
    package static let x0: [Double] = [
        1.0, 1.0, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0,
        0.0, 1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.0, 1.0,
    ]

    /// `engine.tables`' unit list with DCMY and CONTRAST_KEY off (the statistics image's units).
    package static func statUnits(off: Double, coff: Double, g: Double, blsl: [Double]?) -> [FrontierTableUnit] {
        let one = [1.0, 1.0, 1.0]
        let zero = [0.0, 0.0, 0.0]
        let bl: FrontierTableUnit = (blsl != nil && blsl!.contains(where: { $0 != 0.0 })) ? (blsl!, one) : (zero, one)
        return [
            ([-512.0, -512.0, -512.0], one),
            ([off, off, off], one),
            bl,
            (zero, one),
            ([coff, coff, coff], [g, g, g]),
            (zero, one),
            ([64.0, 64.0, 64.0], [0.875, 0.875, 0.875]),
        ]
    }

    /// `engine._chain(post, *tables(tab, off, coff, g, x, blsl=blsl, stat=True), x)` with no pivot: the `n*3` statistics image.
    package static func statImage(
        post: [UInt16],
        tab: [[Int64]],
        off: Double,
        coff: Double,
        g: Double,
        x: [Double],
        blsl: [Double]?
    ) throws -> [Int32] {
        guard post.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("ht_flags: post must be n*3")
        }
        var xx = x
        if xx.count == 23 {
            xx.append(1.0)
        }
        let (res, _, fe, m) = try FrontierFit.renderFit(xx)
        return try statImageWith(post: post, tab: tab, off: off, coff: coff, g: g, blsl: blsl, res: res, fe: fe, m: m)
    }

    /// `statImage` with the fit already derived (`FrontierFit.renderFit`'s `res`, `fe`, `postM`).
    package static func statImageWith(
        post: [UInt16],
        tab: [[Int64]],
        off: Double,
        coff: Double,
        g: Double,
        blsl: [Double]?,
        res: [(Double, Double)],
        fe: (matrix: [Double], gain: [Double])?,
        m: [Double]?
    ) throws -> [Int32] {
        try statImageUo(post: post, tab: tab, off: off, coff: coff, g: g, blsl: blsl, gb: nil, uo: nil, res: res, fe: fe, m: m)
    }

    /// `statImageWith` with `UNDER_OVER`: the `GRAY_BALANCE` offsets `gb` of the `SetBaseDensity` prior (`nil` = -512)
    /// and the `UNDER_OVER` table `uo` (`engine.tables(.., uo, gb=gb, stat=True)`).
    package static func statImageUo(
        post: [UInt16],
        tab: [[Int64]],
        off: Double,
        coff: Double,
        g: Double,
        blsl: [Double]?,
        gb: [Double]?,
        uo: [[Int64]]?,
        res: [(Double, Double)],
        fe: (matrix: [Double], gain: [Double])?,
        m: [Double]?
    ) throws -> [Int32] {
        guard post.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("ht_flags: post must be n*3")
        }
        var units = statUnits(off: off, coff: coff, g: g, blsl: blsl)
        if let gb {
            units[0].offset = gb
        }
        let (a, b) = try FrontierTables.tables(FrontierTablesParams(tab: tab, res: res, units: units, uo: uo, stat: true))
        let b32 = b.map { ch in ch.map { Int32(truncatingIfNeeded: $0) } }
        let x = post.map { Int32($0) }
        return try FrontierChain.chainCodes(x, params: FrontierChainParams(a: a, b: b32, mid: nil, fe: fe, m: m))
    }

    /// `Session.ht_info`: `ht_block.make`'s info on the `X0` statistics image.
    package static func info(
        post: [UInt16],
        f0: FrontierFrameFinal,
        blsl: [Double]?,
        tbl: [UInt8]
    ) throws -> FrontierHtBlock.Info? {
        let tab = try splitTab(f0.tab)
        let img = try statImage(post: post, tab: tab, off: f0.off, coff: f0.coff, g: f0.g, x: x0, blsl: blsl)
        return try FrontierHtBlock.make(img, tbl: tbl, p: 0.0, par6: 0.0, par8: 0.0, force: false)?.info
    }

    /// `Session.ht_flag`'s rule: `D1 + p > T3` or `E - p > T2`.
    package static func rule(_ i: FrontierHtBlock.Info, p: Double) -> Bool {
        i.d1 + p > Double(i.t[3]) || i.e - p > Double(i.t[2])
    }

    /// `info + rule`: `HYPER_TONE` on/off for `ht = 'flags'`.
    package static func flag(
        post: [UInt16],
        f0: FrontierFrameFinal,
        blsl: [Double]?,
        tbl: [UInt8],
        p: Double
    ) throws -> Bool {
        guard let i = try info(post: post, f0: f0, blsl: blsl, tbl: tbl) else {
            throw FrontierError.runtimeError("ht_flags: ht_block found no tail point in the X0 statistics image")
        }
        return rule(i, p: p)
    }

    /// The table when the flag is on (`Session.ht_table`, `ht = 'flags'`): `ht_block.make(force: true)` with `p`
    /// on the statistics image of the render's analysis and fit `x` (no pivot), over the preview post.
    package static func table(
        post: [UInt16],
        tab: [[Int64]],
        off: Double,
        coff: Double,
        g: Double,
        x: [Double],
        blsl: [Double]?,
        tbl: [UInt8],
        p: Double
    ) throws -> [Int64] {
        let img = try statImage(post: post, tab: tab, off: off, coff: coff, g: g, x: x, blsl: blsl)
        return try tableOf(img: img, tbl: tbl, p: p)
    }

    /// `ht_block.make(img, tbl, p, force=True)`'s table.
    package static func tableOf(img: [Int32], tbl: [UInt8], p: Double) throws -> [Int64] {
        guard let res = try FrontierHtBlock.make(img, tbl: tbl, p: p, par6: 0.0, par8: 0.0, force: true) else {
            throw FrontierError.runtimeError("ht_flags: ht_block found no tail point in the statistics image")
        }
        return res.ta
    }

    /// `FrameFinal.tab` (`3*4096` flat) as three channels.
    package static func splitTab(_ t: [Int64]) throws -> [[Int64]] {
        guard t.count == 3 * 4096 else {
            throw FrontierError.invalidDimensions("ht_flags: tab must be 3*4096, got \(t.count)")
        }
        return [
            Array(t[0..<4096]),
            Array(t[4096..<8192]),
            Array(t[8192..<12288]),
        ]
    }

    /// Per-frame flags of a roll from its `X0` analysis and preview posts (`h*w*3` each).
    package static func rollFlags(
        posts: [[UInt16]],
        f0: [FrontierFrameFinal],
        blsl: [[Double]?],
        tbl: [UInt8],
        p: [Double]
    ) throws -> [Bool] {
        guard posts.count == f0.count, blsl.count == f0.count, p.count == f0.count else {
            throw FrontierError.invalidDimensions("ht_flags: roll_flags needs one post, analysis, blsl and p per frame")
        }
        return try (0..<f0.count).map { i in
            try flag(post: posts[i], f0: f0[i], blsl: blsl[i], tbl: tbl, p: p[i])
        }
    }
}
