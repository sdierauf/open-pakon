import Foundation

package struct FrontierRollLight: Equatable, Sendable {
    package var white: [Double]
    package var level: [Double]
    package var baseD: [Double]
    package var filmBase: [Int64]?
    package var pictureD: [Double]

    package init(white: [Double], level: [Double], baseD: [Double], filmBase: [Int64]?, pictureD: [Double]) {
        self.white = white
        self.level = level
        self.baseD = baseD
        self.filmBase = filmBase
        self.pictureD = pictureD
    }
}

package enum FrontierLight {
    package static let baseWindows: [(Int64, Int64)] = [(51, 307), (102, 512), (205, 716)]
    package static let codesPerD: Double = 512.0

    /// In-place 3-way Quickselect placing the `k`-th smallest element at index `k` (`O(n)` even with duplicates).
    private static func selectNth(_ buf: UnsafeMutableBufferPointer<Double>, k: Int) {
        var lo = 0
        var hi = buf.count - 1
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if buf[mid] < buf[lo] { buf.swapAt(lo, mid) }
            if buf[hi] < buf[lo] { buf.swapAt(lo, hi) }
            if buf[hi] < buf[mid] { buf.swapAt(mid, hi) }
            let pivot = buf[mid]
            var lt = lo
            var i = lo
            var gt = hi
            while i <= gt {
                if buf[i] < pivot {
                    buf.swapAt(lt, i)
                    lt += 1
                    i += 1
                } else if buf[i] > pivot {
                    buf.swapAt(i, gt)
                    gt -= 1
                } else {
                    i += 1
                }
            }
            if k < lt {
                hi = lt - 1
            } else if k > gt {
                lo = gt + 1
            } else {
                return
            }
        }
    }

    /// Sample percentile using Hyndman & Fan Type 7 linear interpolation; reorders `v` in place.
    package static func percentile(_ v: inout [Double], pct: Double) throws -> Double {
        let n = v.count
        if n == 0 {
            throw FrontierError.invalidData("percentile: no values")
        }
        if !(0.0...100.0).contains(pct) {
            throw FrontierError.invalidData("percentile: \(pct) is outside 0..100")
        }
        if v.contains(where: { $0.isNaN }) {
            throw FrontierError.invalidData("percentile: NaN in the values")
        }
        let pos = Double(n - 1) * (pct / 100.0)
        if pos >= Double(n - 1) {
            var m = -Double.infinity
            for x in v where x > m { m = x }
            return m
        }
        let loF = floor(pos)
        let lo = Int(loF)
        let frac = pos - loF
        return v.withUnsafeMutableBufferPointer { buf in
            selectNth(buf, k: lo)
            let a = buf[lo]
            var b = Double.infinity
            for i in (lo + 1)..<n {
                if buf[i] < b { b = buf[i] }
            }
            let span = b - a
            return frac >= 0.5 ? (b - span * (1.0 - frac)) : (a + span * frac)
        }
    }

    /// Per-channel `pct`-th percentile (typically 99.9) of an `n x 3` linear RGB slice.
    package static func filmBaseLevel(lin: [Double], pct: Double) throws -> [Double] {
        guard lin.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("film_base_level: \(lin.count) values is not n x 3")
        }
        let n = lin.count / 3
        var buf = [Double](repeating: 0.0, count: n)
        var out = [0.0, 0.0, 0.0]
        for c in 0..<3 {
            lin.withUnsafeBufferPointer { src in
                buf.withUnsafeMutableBufferPointer { dst in
                    for i in 0..<n {
                        dst[i] = src[i * 3 + c]
                    }
                }
            }
            out[c] = try percentile(&buf, pct: pct)
        }
        return out
    }

    private static func max3(_ v: [[Double]]) throws -> [Double] {
        guard let first = v.first else {
            throw FrontierError.invalidData("roll_light: no frames")
        }
        var m = first
        for r in v.dropFirst() {
            for c in 0..<3 {
                if r[c] > m[c] || r[c].isNaN {
                    m[c] = r[c]
                }
            }
        }
        return m
    }

    private static func dens(_ lvl: [Double], _ white: [Double]) -> [Double] {
        var d = [0.0, 0.0, 0.0]
        for c in 0..<3 {
            let t0 = lvl[c] / white[c]
            let t = t0 < 1e-9 ? 1e-9 : t0
            d[c] = -log10(t)
        }
        return d
    }

    package static func rollLight(
        bases: [[Double]],
        white: [Double]? = nil,
        baseDensity: [Double],
        baseLevel: [Double]? = nil,
        picture: [[Double]]? = nil
    ) throws -> FrontierRollLight {
        let lvl = try baseLevel ?? max3(bases)
        let resolvedWhite: [Double]
        if let white {
            resolvedWhite = white
        } else {
            var w = [0.0, 0.0, 0.0]
            for c in 0..<3 {
                w[c] = lvl[c] * pow(10.0, baseDensity[c])
            }
            resolvedWhite = w
        }
        let baseD = dens(lvl, resolvedWhite)
        var codes = [Int64]()
        codes.reserveCapacity(3)
        for d in baseD {
            let scaled = (d * codesPerD).rounded(.toNearestOrEven)
            if scaled.isFinite && abs(scaled) < 9.2e18 {
                codes.append(Int64(scaled))
            } else {
                codes.append(scaled < 0 ? Int64.min : Int64.max)
            }
        }
        let validWindows = zip(codes, baseWindows).allSatisfy { c, w in w.0 <= c && c <= w.1 }
        let filmBase: [Int64]? = validWindows ? [codes[0], codes[1], codes[2]] : nil
        let pm = try max3(picture ?? bases)
        let pd = dens(pm, resolvedWhite)
        let pictureD = [pd[0] - baseD[0], pd[1] - baseD[1], pd[2] - baseD[2]]
        return FrontierRollLight(white: resolvedWhite, level: lvl, baseD: baseD, filmBase: filmBase, pictureD: pictureD)
    }

    package static func frameLevels(
        scan: [Double],
        h: Int,
        w: Int,
        pct: Double,
        prescanLong: Int
    ) throws -> (base: [Double], small: [Double]) {
        guard scan.count == h * w * 3 else {
            throw FrontierError.invalidDimensions("frame_levels: scan must be \(h)x\(w)x3, got \(scan.count) values")
        }
        let b = try filmBaseLevel(lin: scan, pct: pct)
        let (p, _, _) = try FrontierInputCodes.prescan(img: scan, h: h, w: w, longSide: prescanLong)
        let sm = try filmBaseLevel(lin: p, pct: pct)
        return (b, sm)
    }

    package static func lightFromScans(
        scans: [([Double], Int, Int)],
        pct: Double,
        prescanLong: Int,
        baseDensity: [Double]
    ) throws -> FrontierRollLight {
        var bases = [[Double]]()
        var smalls = [[Double]]()
        bases.reserveCapacity(scans.count)
        smalls.reserveCapacity(scans.count)
        for (s, h, w) in scans {
            let (b, sm) = try frameLevels(scan: s, h: h, w: w, pct: pct, prescanLong: prescanLong)
            bases.append(b)
            smalls.append(sm)
        }
        return try rollLight(bases: bases, white: nil, baseDensity: baseDensity, baseLevel: nil, picture: smalls)
    }

    package static func calibrationMatrix(scale: [Double], mix: Double, cross: [Double]? = nil) -> [Double] {
        let shape = cross ?? [1.0, 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0, 1.0]
        let third = 1.0 / 3.0
        var m = [Double](repeating: 0.0, count: 9)
        for i in 0..<3 {
            for j in 0..<3 {
                m[i * 3 + j] = scale[i] * ((1.0 - mix) * shape[i * 3 + j] + mix * third)
            }
        }
        return m
    }
}
