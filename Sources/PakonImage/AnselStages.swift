import Foundation

public final class Nra {
    public static let codes = 4096
    public static let windowSize = 11
    private static let knee = [700, 1000, 1300]
    private static let slopeBits: [UInt32] = [0x3D1E_54EA, 0x3D17_689D, 0x3D2B_B08D]

    private let sigma: [[Int16]]
    private let offsets: [(Int, Int)]

    public init(table: [[Float]], falloff: Bool = true, scale: Float = 1.0) {
        var tbl = table
        if falloff {
            Self.applyNoiseFalloff(&tbl)
        }
        var sig = [[Int16]](repeating: [Int16](repeating: 0, count: Self.codes), count: 3)
        for b in 0..<3 {
            for i in 0..<Self.codes {
                sig[b][i] = Int16(roundTiesEven(Double(scale) * Double(tbl[b][i])))
            }
        }
        self.sigma = sig
        self.offsets = Self.makeWindow(Self.windowSize)
    }

    public static func load(anselDir: URL) throws -> Nra {
        let url = anselDir.appendingPathComponent("noiseTable/negative35-0100.tbl")
        let text = try String(contentsOf: url, encoding: .utf8)
        let tbl = try readTable(text)
        return Nra(table: tbl, falloff: true, scale: 1.0)
    }

    public static func readTable(_ text: String) throws -> [[Float]] {
        var t = [[Float]](repeating: [Float](repeating: 0, count: codes), count: 3)
        var seen = 0
        var inRows = false
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for rawLine in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let noComment = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            let line = noComment.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if !inRows {
                let lower = line.lowercased()
                if lower.hasPrefix("noisetable") {
                    inRows = true
                } else if lower.hasPrefix("bands") {
                    let rest = lower.dropFirst("bands".count).trimmingCharacters(in: CharacterSet(charactersIn: " ="))
                    if rest != "3" {
                        throw PakonImageError.message("noise table: \(line)")
                    }
                }
                continue
            }
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 4, let code = Int(parts[0]), code >= 0, code < codes else {
                throw PakonImageError.message("noise table row: \(line)")
            }
            for b in 0..<3 {
                guard let v = Float(parts[b + 1]) else {
                    throw PakonImageError.message("noise table value: \(parts[b + 1])")
                }
                t[b][code] = v
            }
            seen += 1
        }
        guard seen == codes else {
            throw PakonImageError.message("noise table: \(seen) rows, not \(codes)")
        }
        return t
    }

    public static func applyNoiseFalloff(_ t: inout [[Float]]) {
        for b in 0..<3 {
            let s = Double(Float(bitPattern: slopeBits[b]))
            var v = Double(t[b][knee[b] + 1])
            for i in stride(from: knee[b], through: 0, by: -1) {
                v -= s
                if v < 0.0 {
                    for j in 0...i { t[b][j] = 0 }
                    break
                }
                t[b][i] = Float(v)
            }
        }
    }

    public static func makeWindow(_ n: Int) -> [(Int, Int)] {
        let h = n / 2
        var o: [(Int, Int)] = []
        o.reserveCapacity(4 * n - 4)
        for r in 0..<h {
            o.append((r, r)); o.append((r, h)); o.append((r, n - 1 - r))
        }
        for c in 0..<n where c != h {
            o.append((h, c))
        }
        for r in (h + 1)..<n {
            o.append((r, n - 1 - r)); o.append((r, h)); o.append((r, r))
        }
        return o
    }

    @inline(__always)
    public func sigmaAt(_ b: Int, _ v: UInt16) -> Int16 {
        sigma[b][min(Int(v), Self.codes - 1)]
    }

    public func apply(_ rgb: inout [UInt16], width w: Int, height h: Int) {
        precondition(rgb.count == w * h * 3)
        if w == 0 || h == 0 { return }
        let half = Self.windowSize / 2
        let pw = w + 2 * half
        let ph = h + 2 * half
        let planes: [[UInt16]] = (0..<3).map { b in
            var p = [UInt16](repeating: 0, count: pw * ph)
            for py in 0..<ph {
                let y = min(max(py - half, 0), h - 1)
                let pOff = py * pw
                for px in 0..<pw {
                    let x = min(max(px - half, 0), w - 1)
                    p[pOff + px] = rgb[(y * w + x) * 3 + b]
                }
            }
            return p
        }
        let recip: [UInt64] = (0..<(offsets.count + 1)).map { ((1 &<< 30) / UInt64($0 + 1)) + 1 }
        rgb.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let rowOff = y * w * 3
                for x in 0..<w {
                    for b in 0..<3 {
                        let p = planes[b]
                        let c = p[(y + half) * pw + x + half]
                        let s = Int32(sigmaAt(b, c))
                        if s == 0 { continue }
                        var sum = UInt32(c)
                        var n = 0
                        for (dy, dx) in offsets {
                            let v = p[(y + dy) * pw + x + dx]
                            let d = Int32(v) - Int32(c)
                            if d < s && d > -s {
                                sum += UInt32(v)
                                n += 1
                            }
                        }
                        dst[rowOff + x * 3 + b] = UInt16((UInt64(sum) * 4 * recip[n]) >> 32)
                    }
                }
            }
        }
    }
}

public struct Ast {
    public static let n = 4096
    public static let defaultConfig = Ast()

    public let nominalSlope: Float = 1.0
    public let slopeDelta: Int = 10
    public let minSlope: Float = -8.0
    public let maxSlope: Float = 8.0
    public let lowResponse: Float = 0.5
    public let highResponse: Float = 0.5
    public let slopeFactor: Float = 500.0

    public init() {}

    public func gains(lut: [Int16]) -> [Int32] {
        let d = min(max(slopeDelta, 1), Ast.n / 2 - 1)
        let twoD = Double(2 * d)
        var s = [Int](repeating: 0, count: Ast.n)
        for i in d..<(Ast.n - d) {
            let raw = Double(Int32(lut[i + d]) - Int32(lut[i - d])) / twoD
            let v = min(max(raw, Double(minSlope)), Double(maxSlope))
            s[i] = Int(abs(v) * Double(slopeFactor) + 0.5)
        }
        let first = s[d], last = s[Ast.n - d - 1]
        for i in 0..<d { s[i] = first }
        for i in (Ast.n - d)..<Ast.n { s[i] = last }

        let nom = Double(nominalSlope)
        func response(_ j: Int) -> Float {
            let x = Double(j) / Double(slopeFactor)
            if x >= nom {
                return Float(nom * x / ((nom - x) * Double(highResponse) + x))
            } else {
                return Float((x - nom) * Double(lowResponse) + nom)
            }
        }
        return s.map { Int32(Double(response($0)) * 16384.0 + 0.5) }
    }

    @inline(__always)
    public static func apply(_ px: (Int32, Int32, Int32), lut: [Int16], gains: [Int32]) -> (Int32, Int32, Int32) {
        let n = min(max(((px.0 + px.1 + px.2) * 0x5555 + 0x8000) >> 16, 0), Int32(Ast.n - 1))
        let idx = Int(n)
        let t = Int32(lut[idx])
        let g = gains[idx]
        return (
            max(0, t + ((g * (px.0 - n) + 0x2000) >> 14)),
            max(0, t + ((g * (px.1 - n) + 0x2000) >> 14)),
            max(0, t + ((g * (px.2 - n) + 0x2000) >> 14))
        )
    }
}

public struct Citras {
    public static let defaultConfig = Citras()

    public let sigma: Double = 8.25
    public let block: Int = 8
    public let minAvoidance: UInt8 = 70
    public let maxGradient: Int32 = 4095
    public let lowGradient: Int32 = -1
    public let highGradient: Int32 = -1

    public init() {}

    private static func mirror(_ x: Int, _ n: Int) -> Int {
        if n <= 1 { return 0 }
        let m = 2 * (n - 1)
        let t = posMod(x, m)
        return t < n ? t : (m - t)
    }

    private func radius() -> Int {
        max(0, Int(trunc(3.0 * sigma)))
    }

    private func kernel() -> [Double] {
        let r = radius()
        let k = (-r...r).map { exp(-Double($0 * $0) / (2.0 * sigma * sigma)) }
        let s = k.reduce(0, +)
        return k.map { $0 / s }
    }

    public func avoidanceTable() -> [UInt8] {
        let maxG = max(0, maxGradient)
        var high = highGradient < 0 ? Int32(trunc(8057.2168125 / (sigma * sigma))) : highGradient
        high = high < 1 ? 1 : min(high, maxG)
        var low = lowGradient < 0 ? Int32(trunc(Double(high) * 0.1273 - 18.0)) : lowGradient
        if low < 0 { low = 0 }
        var t = [UInt8](repeating: minAvoidance, count: Int(maxG) + 1)
        var i: Int32 = 0
        while i <= low && i <= maxG {
            t[Int(i)] = 100
            i += 1
        }
        if low != high {
            let amp = Double(100 - Int32(minAvoidance)) * 0.5
            let step = Double.pi / Double(high - low)
            while i < high {
                let v = cos(Double(i - low) * step) * amp + amp + Double(minAvoidance) + 0.5
                t[Int(i)] = UInt8(trunc(v))
                i += 1
            }
        }
        return t
    }

    private static func upsampleLine(_ s: [Int32], factor f: Int, out: inout [Int32], offset outBase: Int) {
        let n = s.count
        if n < 2 {
            let fill = s.first ?? 0
            for i in 0..<(n * f) { out[outBase + i] = fill }
            return
        }
        let fi = Int32(f)
        let half = Int32(f / 2)
        let twoF = 2 * fi
        var prev = s[n - 2]
        var d = (prev - s[n - 1]) * 2
        var acc = s[n - 1] * twoF - d * half - d / 2 + fi
        var o = n * f
        @inline(__always) func emit(_ count: Int32) {
            for _ in 0..<count {
                acc += d
                o -= 1
                out[outBase + o] = acc / twoF
            }
        }
        emit(half + fi)
        if n >= 3 {
            for k in 1...(n - 2) {
                let s1 = s[n - 2 - k]
                let nd = (s1 - prev) * 2
                acc += (d - nd) / 2
                d = nd
                emit(fi)
                prev = s1
            }
        }
        emit(half)
    }

    private static func upsample(_ img: [Int32], w: Int, h: Int, f: Int) -> [Int32] {
        let wf = w * f
        let hf = h * f
        var rows = [Int32](repeating: 0, count: wf * h)
        for y in 0..<h {
            let s = Array(img[(y * w)..<((y + 1) * w)])
            upsampleLine(s, factor: f, out: &rows, offset: y * wf)
        }
        var out = [Int32](repeating: 0, count: wf * hf)
        var col = [Int32](repeating: 0, count: h)
        var colOut = [Int32](repeating: 0, count: hf)
        for x in 0..<wf {
            for y in 0..<h { col[y] = rows[y * wf + x] }
            upsampleLine(col, factor: f, out: &colOut, offset: 0)
            for y in 0..<hf { out[y * wf + x] = colOut[y] }
        }
        return out
    }

    public func delta(neutral n: [Int16], width w: Int, height h: Int, lut: [Int16]) -> [Int16] {
        if w == 0 || h == 0 { return [] }
        let b = max(block, 1)
        let wl = (w + b - 1) / b
        let hl = (h + b - 1) / b
        let area = Int64(b * b)
        var low = [Int16](repeating: 0, count: wl * hl)

        for by in 0..<hl {
            for bx in 0..<wl {
                var s: Int64 = 0
                for y in (by * b)..<((by + 1) * b) {
                    let row = Self.mirror(y, h) * w
                    for x in (bx * b)..<((bx + 1) * b) {
                        s += Int64(n[row + Self.mirror(x, w)])
                    }
                }
                let rounded = s < 0 ? (s - area / 2) : (s + area / 2)
                low[by * wl + bx] = Int16(rounded / area)
            }
        }

        let k = kernel()
        let r = radius()
        var rows = [Double](repeating: 0, count: wl * hl)
        for y in 0..<hl {
            for x in 0..<wl {
                var s = 0.0
                for (j, kv) in k.enumerated() {
                    s += kv * Double(low[y * wl + Self.mirror(x + j - r, wl)])
                }
                rows[y * wl + x] = s
            }
        }
        var ped = [Int16](repeating: 0, count: wl * hl)
        for y in 0..<hl {
            for x in 0..<wl {
                var s = 0.0
                for (j, kv) in k.enumerated() {
                    s += kv * rows[Self.mirror(y + j - r, hl) * wl + x]
                }
                ped[y * wl + x] = Int16(s.rounded(.toNearestOrAwayFromZero))
            }
        }

        let table = avoidanceTable()
        let gmax = Int64(max(0, maxGradient))
        var avoid = [UInt8](repeating: minAvoidance, count: wl * hl)
        if hl > 1 && wl > 1 {
            for y in 0..<(hl - 1) {
                for x in 0..<(wl - 1) {
                    let p = Int64(ped[y * wl + x])
                    let dx = p - Int64(ped[y * wl + x + 1])
                    let dy = p - Int64(ped[(y + 1) * wl + x])
                    avoid[y * wl + x] = table[Int(min(dx * dx + dy * dy, gmax))]
                }
            }
        }

        let pedFull = Self.upsample(ped.map { Int32($0) }, w: wl, h: hl, f: b)
        let avoidFull = Self.upsample(avoid.map { Int32($0) }, w: wl, h: hl, f: b)
        let wf = wl * b
        var out = [Int16](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let nv = Int32(n[y * w + x])
                let p = pedFull[y * wf + x]
                let a = avoidFull[y * wf + x]
                let idx = Int(min(max(nv - (a * (nv - p) + 50) / 100, 0), 4095))
                out[y * w + x] = Int16(Int32(lut[idx]) - Int32(idx))
            }
        }
        return out
    }
}

public struct Pfd {
    public static let n = 4096
    public static let defaultConfig = Pfd()

    public let nLevels = 8
    public let pedestalSigma = 0.9
    public let gradientThresholds = [82, 82, 74, 65, 57, 49, 49]
    public let residualThresholdFactor = 0.8
    public let controlSignalThreshold = 60
    public let controlSignalGain = 1.4
    public let nBaseFilterPasses: Int32 = 1

    private static let ramp: [UInt8] = [
        128, 127, 127, 126, 125, 125, 124, 124, 123, 122, 122, 121, 121, 120, 119, 119, 118, 118, 117, 116, 116, 115, 115, 114, 113, 113, 112, 112, 111,
        111, 110, 109, 109, 108, 108, 107, 107, 106, 106, 105, 105, 104, 103, 103, 102, 102, 101, 101, 100, 100, 99, 99, 98, 98, 97, 97, 96, 96, 95, 95,
        94, 94, 93, 93, 92, 92, 91, 91, 90, 90, 89, 89, 88, 88, 87, 87, 86, 86, 85, 85, 84, 84, 83, 83, 82, 82, 81, 81, 80, 80, 80, 79, 79, 78, 78, 77,
        77, 76, 76, 75, 75, 75, 74, 74, 73, 73, 72, 72, 71, 71, 71, 70, 70, 69, 69, 68, 68, 67, 67, 67, 66, 66, 65, 65, 64, 64, 64, 63, 63, 62, 62, 61,
        61, 61, 60, 60, 59, 59, 59, 58, 58, 57, 57, 56, 56, 56, 55, 55, 54, 54, 54, 53, 53, 52, 52, 52, 51, 51, 50, 50, 50, 49, 49, 48, 48, 48, 47, 47,
        46, 46, 46, 45, 45, 45, 44, 44, 43, 43, 43, 42, 42, 41, 41, 41, 40, 40, 40, 39, 39, 38, 38, 38, 37, 37, 37, 36, 36, 35, 35, 35, 34, 34, 34, 33,
        33, 32, 32, 32, 31, 31, 31, 30, 30, 30, 29, 29, 28, 28, 28, 27, 27, 27, 26, 26, 26, 25, 25, 25, 24, 24, 23, 23, 23, 22, 22, 22, 21, 21, 21, 20,
        20, 20, 19, 19, 19, 18, 18, 18, 17, 17, 17, 16, 16, 16, 15, 15, 14, 14, 14, 13, 13, 13, 12, 12, 12, 11, 11, 11, 10, 10, 10, 9, 9, 9, 8, 8, 8, 7,
        7, 7, 6, 6, 6, 5, 5, 5, 5, 4, 4, 4, 3, 3, 3, 2, 2, 2, 1, 1, 1, 0, 0,
    ]

    public struct Plane {
        public var w: Int
        public var h: Int
        public var d: [Int16]

        public init(w: Int, h: Int) {
            self.w = w
            self.h = h
            self.d = [Int16](repeating: 0, count: w * h)
        }

        public init(w: Int, h: Int, d: [Int16]) {
            self.w = w
            self.h = h
            self.d = d
        }

        @inline(__always)
        public func at(_ x: Int, _ y: Int) -> Int32 {
            Int32(d[y * w + x])
        }
    }

    public init() {}

    private static func reduced(_ n: Int) -> Int { (n + 1) / 2 + 1 }

    private static func pairs(_ n: Int) -> [(Int, Int)] {
        let no = reduced(n)
        let last = n - 1
        var p: [(Int, Int)] = [(0, min(1, last))]
        if no > 3 {
            for o in 1..<(no - 2) {
                p.append((min(2 * o - 1, last), min(2 * o, last)))
            }
        }
        let q = 2 * no - 5 - (n & 1)
        for k in 0..<2 {
            let a = min(max(q + k, 0), last)
            p.append((a, min(a + 1, last)))
        }
        if p.count > no { p.removeLast(p.count - no) }
        return p
    }

    private static func reduce(_ p: Plane) -> Plane {
        let cx = pairs(p.w)
        let cy = pairs(p.h)
        var o = Plane(w: cx.count, h: cy.count)
        o.d.withUnsafeMutableBufferPointer { dst in
            parallelRows(cy.count) { yi in
                let (y0, y1) = cy[yi]
                let rowOff = yi * o.w
                for xi in 0..<cx.count {
                    let (x0, x1) = cx[xi]
                    dst[rowOff + xi] = Int16((p.at(x0, y0) + p.at(x1, y0) + p.at(x0, y1) + p.at(x1, y1) + 2) >> 2)
                }
            }
        }
        return o
    }

    private static func expand(_ c: Plane, w: Int, h: Int) -> Plane {
        var o = Plane(w: w, h: h)
        o.d.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let i = y >> 1
                let dy = y & 1
                let rowOff = y * w
                for x in 0..<w {
                    let j = x >> 1
                    let dx = x & 1
                    let a = c.at(j, i)
                    let b = c.at(j, i + 1)
                    let cc = c.at(j + 1, i)
                    let d = c.at(j + 1, i + 1)
                    let s: Int32
                    switch (dy, dx) {
                    case (0, 0): s = 9 * a + 3 * b + 3 * cc + d
                    case (1, 0): s = 9 * b + 3 * a + 3 * d + cc
                    case (0, _): s = 9 * cc + 3 * a + 3 * d + b
                    default: s = 9 * d + 3 * b + 3 * cc + a
                    }
                    dst[rowOff + x] = Int16((s + 8) >> 4)
                }
            }
        }
        return o
    }

    @inline(__always)
    private static func mirror(_ i: Int, _ n: Int) -> Int {
        if i < 0 { return -1 - i }
        if i >= n { return 2 * n - 1 - i }
        return i
    }

    @inline(__always)
    private static func reflect(_ i: Int, _ n: Int) -> Int {
        if i < 0 { return -i }
        if i >= n { return 2 * n - 2 - i }
        return i
    }

    private static func kernelSize(_ sigma: Double) -> Int {
        max(1, 1 - 2 * Int(sigma * -3.0))
    }

    public static func blur(_ p: Plane, sigma: Double) -> Plane {
        let k = kernelSize(sigma)
        let r = k / 2
        var t = (0..<k).map { i -> Double in
            let d = Double(i - r)
            return exp(-(d * d) / (2.0 * sigma * sigma))
        }
        let s = t.reduce(0, +)
        t = t.map { $0 / s }
        let w = p.w, h = p.h
        var tmp = [Int32](repeating: 0, count: w * h)
        tmp.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w
                for x in 0..<w {
                    var sum = 0.0
                    for (i, kv) in t.enumerated() {
                        sum += kv * Double(p.at(x, reflect(y + i - r, h)))
                    }
                    dst[off + x] = Int32(sum.rounded(.toNearestOrAwayFromZero))
                }
            }
        }
        var o = Plane(w: w, h: h)
        o.d.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w
                for x in 0..<w {
                    var sum = 0.0
                    for (i, kv) in t.enumerated() {
                        sum += kv * Double(tmp[off + reflect(x + i - r, w)])
                    }
                    dst[off + x] = Int16(sum.rounded(.toNearestOrAwayFromZero))
                }
            }
        }
        return o
    }

    public func levels(minDim: Int) -> Int {
        let k = Self.kernelSize(pedestalSigma)
        var l = 1
        var d = minDim
        while true {
            d /= 2
            if d < k { break }
            l += 1
        }
        return min(l, nLevels)
    }

    private func baseStart(_ levels: Int) -> Int {
        let l0 = Int32(nLevels)
        let p0 = nBaseFilterPasses
        if p0 == -1 { return 0 }
        let p = (p0 > 0 && p0 < l0) ? max(0, Int32(levels) - (l0 - p0 - 1) - 1) : p0
        return Int(max(0, Int32(levels) - p - 1))
    }

    private func thresholds(_ levels: Int, start: Int) -> [Int32] {
        let g = gradientThresholds
        return (0..<(levels - 1)).map { i in
            let v = i == levels - 2 ? g[0] : g[min(i, g.count - 1)]
            return i < start ? Int32(Double(v) * residualThresholdFactor) : Int32(v)
        }
    }

    private func computeControl(cur: Plane, prev: Plane?, thr: Int32, raise: Bool, ctrl: inout Plane) {
        let doRaise = raise && prev != nil
        if doRaise, let prev = prev {
            ctrl = Self.expand(prev, w: cur.w, h: cur.h)
        }
        var tbl = [Int32](repeating: thr, count: 129)
        if doRaise {
            let at = (controlSignalThreshold * 128 + 50) / 100
            for i in 0..<129 {
                let d = i - at
                if d > 0 { tbl[i] += Int32(Double(d) * controlSignalGain) }
            }
        }
        var k = Int32(Self.kernelSize(pedestalSigma) / 2 + 1)
        if (k & 1) == 0 { k += 1 }
        k = min(k, 7)
        let r = Int(k / 2)
        let k4 = k * k * 4
        let w = cur.w, h = cur.h
        ctrl.d.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w
                let up = Self.mirror(y - r, h)
                let dn = Self.mirror(y + r, h)
                for x in 0..<w {
                    let cIdx = min(max(Int(dst[off + x]), 0), 128)
                    let t = tbl[cIdx]
                    var lim = t * t * k4
                    let l = Self.mirror(x - r, w)
                    let rt = Self.mirror(x + r, w)
                    var gx: Int32 = 0
                    var gy: Int32 = 0
                    for i in (-r)...r {
                        gx += cur.at(l, Self.mirror(y + i, h)) - cur.at(rt, Self.mirror(y + i, h))
                        gy += cur.at(Self.mirror(x + i, w), up) - cur.at(Self.mirror(x + i, w), dn)
                    }
                    var g = gx * gx + gy * gy
                    if g <= lim {
                        dst[off + x] = 128
                    } else if g >= 4 * lim {
                        dst[off + x] = 0
                    } else {
                        if lim >= 1_000_000 {
                            g >>= 10
                            lim >>= 10
                        }
                        let idx = min(max(Int((g * 100 + (lim >> 1)) / lim - 100), 0), 300)
                        dst[off + x] = Int16(Self.ramp[idx])
                    }
                }
            }
        }
    }

    public func pedestal(_ n: Plane) -> Plane {
        let levels = self.levels(minDim: min(n.w, n.h))
        if levels < 2 { return n }
        var pyr: [Plane] = []
        pyr.reserveCapacity(levels)
        var cur = n
        for _ in 0..<(levels - 1) {
            let down = Self.reduce(cur)
            let up = Self.expand(down, w: cur.w, h: cur.h)
            for i in 0..<cur.d.count { cur.d[i] = cur.d[i] &- up.d[i] }
            pyr.append(cur)
            cur = down
        }
        let start = baseStart(levels)
        let thr = thresholds(levels, start: start)

        func baseFilter(_ cur: inout Plane, _ ctrl: Plane) {
            let b = Self.blur(cur, sigma: pedestalSigma)
            for i in 0..<cur.d.count {
                let c = Int32(ctrl.d[i])
                cur.d[i] = Int16((Int32(cur.d[i]) * (128 - c) + Int32(b.d[i]) * c) >> 7)
            }
        }

        var prev: Plane?
        var ctrl: Plane?
        var raise = false
        var level = levels - 2
        while level >= start {
            prev = ctrl
            var c = Plane(w: cur.w, h: cur.h)
            computeControl(cur: cur, prev: prev, thr: thr[level], raise: raise, ctrl: &c)
            baseFilter(&cur, c)
            ctrl = c
            var d = pyr[level]
            let up = Self.expand(cur, w: d.w, h: d.h)
            for i in 0..<d.d.count { d.d[i] = d.d[i] &+ up.d[i] }
            cur = d
            raise = true
            level -= 1
        }
        var fresh = false
        if levels - 2 < start {
            if level >= 0 {
                prev = ctrl
                ctrl = Plane(w: cur.w, h: cur.h)
            }
        } else {
            prev = ctrl
            var c = Plane(w: cur.w, h: cur.h)
            computeControl(cur: cur, prev: prev, thr: thr[start], raise: true, ctrl: &c)
            baseFilter(&cur, c)
            ctrl = c
            fresh = true
            raise = true
        }
        while level >= 0 {
            var c = ctrl ?? Plane(w: cur.w, h: cur.h)
            if !fresh {
                computeControl(cur: cur, prev: prev, thr: thr[level], raise: raise, ctrl: &c)
            }
            var d = pyr[level]
            let up = Self.expand(cur, w: d.w, h: d.h)
            let fine = Self.expand(c, w: d.w, h: d.h)
            for i in 0..<d.d.count {
                d.d[i] = Int16(((128 - Int32(fine.d[i])) * Int32(d.d[i])) >> 7) &+ up.d[i]
            }
            cur = d
            prev = c
            ctrl = fine
            fresh = false
            raise = true
            level -= 1
        }
        for i in 0..<cur.d.count {
            cur.d[i] = min(max(cur.d[i], 0), 4095)
        }
        return cur
    }

    @inline(__always)
    private static func neutral(_ r: Int32, _ g: Int32, _ b: Int32) -> Int32 {
        ((r + g + b) * 0x5555 + 0x8000) >> 16
    }

    @inline(__always)
    private static func colourDiff(_ r: Int32, _ g: Int32, _ b: Int32) -> (Int32, Int32) {
        let x = 2 * g - r - b
        let y = r - b
        return (x < 0 ? (x - 2) >> 2 : (x + 2) >> 2, y < 0 ? (y - 1) >> 1 : (y + 1) >> 1)
    }

    @inline(__always)
    private static func inverseRGB(_ n: Int32, _ c1: Int32, _ c2: Int32) -> (Int32, Int32, Int32) {
        let t = c1 < 0 ? c1 * 0x15554 - 0x8000 : c1 * 0x15554 + 0x8000
        let r = min(max(n - (t >> 17) + c2, 0), 4095)
        let g = min(max(n + (t >> 16), 0), 4095)
        let b = min(max(n - (t >> 17) - c2, 0), 4095)
        return (r, g, b)
    }

    public func apply(_ rgb: inout [Int32], width w: Int, height h: Int, lut: [Int16]) {
        let count = w * h
        let nVals: [Int16] = (0..<count).map { i in
            let p = 3 * i
            return Int16(Self.neutral(rgb[p], rgb[p + 1], rgb[p + 2]))
        }
        let nPlane = Plane(w: w, h: h, d: nVals)
        let ped = pedestal(nPlane)
        for i in 0..<count {
            let p = 3 * i
            let (c1, c2) = Self.colourDiff(rgb[p], rgb[p + 1], rgb[p + 2])
            let tex = Int32(nVals[i] &- ped.d[i])
            let pidx = min(max(Int(ped.d[i]), 0), 4095)
            let nn = Int32(lut[pidx]) + tex
            let out = Self.inverseRGB(nn, c1, c2)
            rgb[p] = out.0
            rgb[p + 1] = out.1
            rgb[p + 2] = out.2
        }
    }
}
