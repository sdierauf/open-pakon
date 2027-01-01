import Foundation

/// UNDER_OVER exposure test & table builder (`underover.rs`).
package enum FrontierUnderOver {
    package struct Static: Equatable, Sendable {
        package var k: [Int64] // 4096
        package var w: Int64
        package var h: Int64

        package init(k: [Int64], w: Int64, h: Int64) {
            self.k = k
            self.w = w
            self.h = h
        }

        package init(negaRef: [UInt8]) throws {
            func i16At(_ o: Int) throws -> Int64 {
                guard o >= 0 && o + 2 <= negaRef.count else {
                    throw FrontierError.invalidData("underover: NegaRefParam too short (\(negaRef.count) bytes, need \(o + 2))")
                }
                let lo = UInt16(negaRef[o])
                let hi = UInt16(negaRef[o + 1]) << 8
                return Int64(Int16(bitPattern: lo | hi))
            }
            var k = [Int64](repeating: 0, count: 4096)
            for i in 0..<4096 {
                k[i] = try i16At(138 + 2 * i)
            }
            self.k = k
            self.w = try i16At(2)
            self.h = try i16At(0x32)
        }
    }

    @inline(__always)
    private static func divEuclid(_ a: Int64, _ b: Int64) -> Int64 {
        let q = a / b
        let r = a % b
        if r < 0 { return b > 0 ? q - 1 : q + 1 }
        return q
    }

    @inline(__always)
    private static func i16s(_ v: Int64) throws -> Int64 {
        guard v >= Int64(Int16.min) && v <= Int64(Int16.max) else {
            throw FrontierError.invalidData("underover: Python integer \(v) out of bounds for int16")
        }
        return v
    }

    @inline(__always)
    private static func i16w(_ v: Int64) -> Int64 {
        Int64(Int16(truncatingIfNeeded: v))
    }

    @inline(__always)
    private static func truncToI64(_ x: Double) -> Int64 {
        if x.isNaN { return 0 }
        let t = x.rounded(.towardZero)
        if t >= 9223372036854775808.0 { return Int64.max }
        if t <= -9223372036854775808.0 { return Int64.min }
        return Int64(t)
    }

    /// `underover.quantile_1pct`: per channel the first bin where cumulative count reaches `(w * h) // 100` (0 if never).
    package static func quantile1Pct(px: [SIMD3<Int64>], w: Int64, h: Int64) throws -> SIMD3<Int64> {
        let n = divEuclid(w * h, 100)
        var out = SIMD3<Int64>(0, 0, 0)
        for c in 0..<3 {
            var hist = [Int64](repeating: 0, count: 4096)
            for p in px {
                let v = p[c]
                if v < 0 {
                    throw FrontierError.invalidData("underover: negative lattice value \(v)")
                }
                if v < 4096 {
                    hist[Int(v)] += 1
                }
            }
            var cum: Int64 = 0
            out[c] = 0
            for i in 0..<4096 {
                cum += hist[i]
                if cum >= n {
                    out[c] = Int64(i)
                    break
                }
            }
        }
        return out
    }

    /// `underover.exposure_words(px, base, dims)`: `dims = (tw, th)`, `nil = (N, 1)`.
    package static func exposureWords(
        px: [SIMD3<Int64>],
        base: SIMD3<Int64>,
        dims: (Int64, Int64)?
    ) throws -> SIMD3<Int64> {
        let (w, h) = dims ?? (Int64(px.count), 1)
        let p = try quantile1Pct(px: px, w: w, h: h)
        let b = base
        let below = p[0] < b[0] && p[1] < b[1] && p[2] < b[2]
        let c1 = p[0] > 4 && p[1] > 0xd1 && p[2] > 0xdc
        let c2 = p[0] <= p[1] && p[1] <= p[2]
        if below && c1 && c2 {
            return SIMD3<Int64>(
                min(max(p[0], 0), 0xfff),
                min(max(p[1], 0), 0xfff),
                min(max(p[2], 0), 0xfff)
            )
        }
        if b[0] > 4 && b[1] > 0xd1 && b[2] > 0xdc && b[0] <= b[1] && b[1] <= b[2] + 0x50 {
            return b
        }
        return SIMD3<Int64>(0, 0, 0)
    }

    /// `engine.UO_VAL`: level `0...3` -> `(enabled, value)` for `SetUnder/OverCorrection`.
    package static func uoVal(_ level: Int64) throws -> (Bool, Int64) {
        switch level {
        case 0: return (false, 0)
        case 1: return (true, -50)
        case 2: return (true, 0)
        case 3: return (true, 100)
        default: throw FrontierError.invalidData("underover: level \(level) not in 0..3")
        }
    }

    /// `underover.table(words, under, over, level)`: `3x4096` (identical channels); zeros (NOP) unless `level == 0 && words[1] != 0`.
    package static func table(
        s: Static,
        words: SIMD3<Int64>,
        under: (Bool, Int64),
        over: (Bool, Int64),
        level: Int64
    ) throws -> [[Int64]] {
        guard s.k.count == 4096 else {
            throw FrontierError.invalidData("underover: k must have 4096 entries")
        }
        let w1 = try i16s(words[1])
        if level != 0 || w1 == 0 {
            let z = [Int64](repeating: 0, count: 4096)
            return [z, z, z]
        }
        let n = s.w + s.h
        func fac(_ flag: Bool, _ val: Int64) -> Double {
            let v = min(max(val, -100), 100)
            return flag ? Double(v + 100) / 100.0 : 0.0
        }
        let u = fac(under.0, under.1)
        let o = fac(over.0, over.1)
        var a = [Int64](repeating: 0, count: 4096)
        var b = [Int64](repeating: 0, count: 4096)
        for x in 0..<4096 {
            let d = Double(s.k[x] - Int64(x))
            a[x] = Int64(x) + truncToI64(u * d + 0.5)
            b[x] = Int64(x) + truncToI64(o * d + 0.5)
        }
        var f = a
        if n < 4096 {
            guard n >= 0 else {
                throw FrontierError.invalidData("underover: w + h = \(n) is negative")
            }
            let nn = Int(n)
            for i in nn..<4096 {
                f[i] = a[nn] - b[nn] + b[i]
            }
        }
        let shift = s.h - w1
        var t = [Int64](repeating: 0, count: 4096)
        for x in 0..<4096 {
            let idx = Int(min(max(Int64(x) + shift, 0), 0xfff))
            t[x] = min(max(i16w(f[idx]), 0), 0xfff)
        }
        return [t, t, t]
    }

    /// `Session.uo_table`'s table and words for under/over levels `u`, `o` (`0...3`), from the frame's analysis lattice and the base codes.
    package static func uoTable(
        s: Static,
        lat: [SIMD3<Int64>],
        base: SIMD3<Int64>,
        dims: (Int64, Int64),
        u: Int64,
        o: Int64
    ) throws -> (words: SIMD3<Int64>, tab: [[Int64]]) {
        let w = try exposureWords(px: lat, base: base, dims: dims)
        let t = try table(s: s, words: w, under: try uoVal(u), over: try uoVal(o), level: 0)
        return (w, t)
    }
}
