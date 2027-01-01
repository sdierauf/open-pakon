import Foundation

package enum FrontierRegamma {
    package static let a5: Int64 = 0x153
    package static let a6: Int64 = 0x20E
    package static let a7: Int64 = 0x1C2

    @inline(__always)
    private static func wrapI32(_ v: Int64) -> Int64 {
        Int64(Int32(truncatingIfNeeded: v))
    }

    @inline(__always)
    private static func truncI32(_ x: Double) -> Int64 {
        if !x.isFinite {
            if x.isNaN { return 0 }
            return wrapI32(x > 0 ? Int64.max : Int64.min)
        }
        let t = x.rounded(.towardZero)
        if t >= Double(Int64.max) { return wrapI32(Int64.max) }
        if t <= Double(Int64.min) { return wrapI32(Int64.min) }
        return wrapI32(Int64(t))
    }

    /// Re-index a 3x1024 channel-major LUT `src` using per-channel midtone (`a`), shadow (`b`), and
    /// highlight (`c`) slopes around knots `(a5, a6, a7)`.
    package static func gammaLut(
        src: [Int64],
        a: [Double],
        b: [Double],
        c: [Double],
        a5: Int64 = FrontierRegamma.a5,
        a6: Int64 = FrontierRegamma.a6,
        a7: Int64 = FrontierRegamma.a7
    ) throws -> [Int64] {
        guard src.count == 3 * 1024 else {
            throw FrontierError.invalidData("src must be 3x1024, got \(src.count)")
        }
        guard a.count == 3, b.count == 3, c.count == 3 else {
            throw FrontierError.invalidDimensions("a, b, c must have 3 entries")
        }
        var out = [Int64](repeating: 0, count: 3 * 1024)
        let k5 = Double(a5)
        let k6 = Double(a6)
        let k7 = Double(a7)

        let cA5 = Int(min(max(a5, 0), 1024))
        let cA6 = Int(min(max(a6, 0), 1024))

        for ch in 0..<3 {
            let baseOff = ch * 1024
            let sa = a[ch], sb = b[ch], sc = c[ch]

            let anchorLo = truncI32(sa * (k5 - k7)) &+ a7
            for i in 0..<cA5 {
                let rawIdx = wrapI32(truncI32((Double(i) - k5) * sb) &+ anchorLo)
                let idx = Int(min(max(rawIdx, 0), 1023))
                out[baseOff + i] = src[baseOff + idx]
            }

            if cA5 < cA6 {
                for i in cA5..<cA6 {
                    let rawIdx = wrapI32(truncI32((Double(i) - k7) * sa) &+ a7)
                    let idx = Int(min(max(rawIdx, 0), 1023))
                    out[baseOff + i] = src[baseOff + idx]
                }
            }

            let anchorHi = wrapI32(truncI32((k6 - k7) * sa) &+ a7)
            for i in cA6..<1024 {
                let rawIdx = wrapI32(truncI32((Double(i) - k6) * sc) &+ anchorHi)
                let idx = Int(min(max(rawIdx, 0), 1023))
                out[baseOff + i] = src[baseOff + idx]
            }
        }

        for i in 0..<out.count {
            let s16 = Int64(Int16(truncatingIfNeeded: out[i]))
            out[i] = min(max(s16, 0x20), 0x3C0)
        }
        return out
    }

    /// Apply Pro-DI shadow/mid/highlight slope (`ps`, `pm`, `ph`) and shadow/highlight colour balance
    /// (`bs`, `bh`) to a 3x1024 STDTONE LUT.
    package static func regamma(
        st: [Int64],
        ps: Double,
        pm: Double,
        ph: Double,
        bs: [Double],
        bh: [Double]
    ) throws -> [Int64] {
        guard bs.count == 3, bh.count == 3 else {
            throw FrontierError.invalidDimensions("bs and bh must have 3 entries")
        }
        let a = [Double](repeating: 1.0 + 0.05 * pm, count: 3)
        let b = (0..<3).map { 1.0 + 0.05 * ps + 0.02 * bs[$0] }
        let c = (0..<3).map { 1.0 + 0.05 * ph - 0.02 * bh[$0] }
        return try gammaLut(src: st, a: a, b: b, c: c, a5: a5, a6: a6, a7: a7)
    }
}
