import Foundation

package struct FrontierLattice: Equatable, Sendable {
    package var ys: [Int64]
    package var xs: [Int64]
    package var shape: (Int64, Int64)
    package var par: (Int64, Int64, Int64, Int64)

    package init(ys: [Int64], xs: [Int64], shape: (Int64, Int64), par: (Int64, Int64, Int64, Int64)) {
        self.ys = ys
        self.xs = xs
        self.shape = shape
        self.par = par
    }

    package static func == (lhs: FrontierLattice, rhs: FrontierLattice) -> Bool {
        lhs.ys == rhs.ys && lhs.xs == rhs.xs && lhs.shape == rhs.shape && lhs.par == rhs.par
    }
}

package enum FrontierUnits {
    package static let blslBase: [Int64] = [130, 350, 423]
    package static let blslNeut: [Int64] = [297, 321, 363]
    package static let cStep: Double = 8.0
    package static let mStep: Double = 8.0
    package static let yStep: Double = 8.0
    package static let dcStep: Double = 15.0
    package static let dmStep: Double = 15.0
    package static let dyStep: Double = 15.0
    package static let keyUnit: Double = 10000.0 / 4296.0

    package static func dcmyOffsets(d: Double, c: Double, m: Double, y: Double) -> [Double] {
        [
            -(d * dcStep + c * cStep) * keyUnit,
            -(d * dmStep + m * mStep) * keyUnit,
            -(d * dyStep + y * yStep) * keyUnit,
        ]
    }

    package static func chromaMatrix(_ s: Int64) -> [[Double]] {
        if s < -8 {
            let third = 1.0 / 3.0
            return [[third, third, third], [third, third, third], [third, third, third]]
        }
        let sf = Double(s)
        let diag = 1.0 + 0.04 * sf
        let off = -0.02 * sf
        var m = [[Double]](repeating: [Double](repeating: 0.0, count: 3), count: 3)
        for i in 0..<3 {
            for j in 0..<3 {
                let e = (i == j) ? 1.0 : 0.0
                let o = 1.0 - e
                m[i][j] = e * diag + o * off
            }
        }
        return m
    }

    /// Builds a neutral-preserving Frontier CHROMA 3x3 matrix for a continuous chroma multiplier
    /// (`1.0` = identity, `0.0` = monochrome `(1/3, 1/3, 1/3)`). Equals `chromaMatrix(s)` when
    /// `chromaGain == 1.0 + 0.06 * Double(s)`.
    package static func chromaMatrixForScale(_ chromaGain: Double) -> [[Double]] {
        let g = max(0.0, chromaGain)
        let diag = (1.0 + 2.0 * g) / 3.0
        let off = (1.0 - g) / 3.0
        return [
            [diag, off, off],
            [off, diag, off],
            [off, off, diag],
        ]
    }

    package static func contrastKey(_ ckey: Double) -> (Double, Double) {
        (-(ckey / 100.0) * 512.0, (100.0 + ckey) / 100.0)
    }

    package static func step(_ v: Int64) -> Int64 {
        if v > 400 { return 6 }
        if v > 200 { return 4 }
        if v > 100 { return 2 }
        return 1
    }

    package static func lattice(h: Int64, w: Int64, pct: Int64) throws -> FrontierLattice {
        if h < 0 || w < 0 {
            throw FrontierError.invalidDimensions("negative size \(h)x\(w)")
        }
        if pct < 0 || pct > 50 {
            throw FrontierError.invalidDimensions("pct \(pct) outside 0..50")
        }
        let mx = w * pct / 100
        let my = h * pct / 100
        let cw = w - 2 * mx
        let ch = h - 2 * my
        let sx = step(cw)
        let sy = step(ch)
        let tw = (cw / sx / 2) * 2
        let th = (ch / sy / 2) * 2
        if th <= 0 {
            throw FrontierError.invalidDimensions("no lattice rows for \(h)x\(w)")
        }
        let count = Int(th * max(tw, 0))
        var ys = [Int64]()
        var xs = [Int64]()
        ys.reserveCapacity(count)
        xs.reserveCapacity(count)
        for j in 0..<th {
            let y = my + sy * j
            let shift = (j % 2 == 1) ? (sx / 2) : 0
            for i in 0..<max(tw, 0) {
                ys.append(y)
                xs.append(mx + sx * i + shift)
            }
        }
        return FrontierLattice(ys: ys, xs: xs, shape: (th, tw), par: (mx, my, sx, sy))
    }

    package static func blslOffsets(
        post: [Int64],
        h: Int64,
        w: Int64,
        ov: [Int64],
        un: [Int64],
        su: [Int64],
        base: [Int64]? = nil
    ) throws -> [Double]? {
        if ov == [0, 0, 0] && un == [0, 0, 0] && su == [0, 0, 0] {
            return nil
        }
        guard Int64(post.count) == h * w * 3 else {
            throw FrontierError.invalidDimensions("post must be \(h)x\(w)x3, got \(post.count) values")
        }
        let lat = try lattice(h: h, w: w, pct: 5)
        let n = Int64(lat.ys.count)
        if n == 0 {
            throw FrontierError.invalidDimensions("empty lattice")
        }
        let b: [Int64]
        if let bb = base, bb.count == 3, bb[0] != 0 {
            b = bb
        } else {
            b = blslBase
        }
        var out = [0.0, 0.0, 0.0]
        post.withUnsafeBufferPointer { buf in
            for c in 0..<3 {
                var sum: Int64 = 0
                for idx in 0..<lat.ys.count {
                    let y = lat.ys[idx]
                    let x = lat.xs[idx]
                    sum += buf[Int((y * w + x) * 3) + c]
                }
                let eC = sum / n - b[c]
                let d = eC - blslNeut[c]
                let s: Int64
                if d < 0 {
                    s = -(d * ov[c] / 156)
                } else if d < 280 {
                    s = d * un[c] / 280
                } else {
                    s = d * un[c] / 280 + (d - 280) * su[c] / 197
                }
                out[c] = Double((s * -233) / 100)
            }
        }
        return out.contains(where: { $0 != 0.0 }) ? out : nil
    }

    /// `fast.SETUP_UNITS` order: GRAY_BALANCE, DENSITY, BLSL, DCMY, CONTRAST, CONTRAST_KEY, RANGE_ADJ.
    package static func unitsOf(
        off: Double,
        coff: Double,
        g: Double,
        blsl: [Double]?,
        dcmy: [Double],
        ck: Double,
        gb: [Double]?,
        withKeys: Bool
    ) -> [FrontierTableUnit] {
        let one = [1.0, 1.0, 1.0]
        let zero = [0.0, 0.0, 0.0]
        let dc = dcmyOffsets(d: dcmy[0], c: dcmy[1], m: dcmy[2], y: dcmy[3])
        let blslUnit: FrontierTableUnit = (blsl != nil && blsl!.contains(where: { $0 != 0.0 })) ? (blsl!, one) : (zero, one)
        let dcmyUnit: FrontierTableUnit = (withKeys && dc.contains(where: { $0 != 0.0 })) ? (dc, one) : (zero, one)
        let ckUnit: FrontierTableUnit
        if withKeys && ck != 0.0 {
            let (o, kg) = contrastKey(ck)
            ckUnit = ([o, o, o], [kg, kg, kg])
        } else {
            ckUnit = (zero, one)
        }
        return [
            (gb ?? [-512.0, -512.0, -512.0], one),
            ([off, off, off], one),
            blslUnit,
            dcmyUnit,
            ([coff, coff, coff], [g, g, g]),
            ckUnit,
            ([64.0, 64.0, 64.0], [0.875, 0.875, 0.875]),
        ]
    }
}
