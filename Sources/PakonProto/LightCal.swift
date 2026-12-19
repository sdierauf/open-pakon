import Foundation

/// Film types supported by scanner & calibration. Discriminant values are persisted in calibration cache.
public enum FilmKind: UInt32, CaseIterable, Codable, Sendable {
    case c41 = 0
    case bw = 1
    case slide = 2
    case bwc41 = 3

    public var name: String {
        switch self {
        case .c41: return "c41"
        case .bw: return "bw"
        case .slide: return "slide"
        case .bwc41: return "bwc41"
        }
    }

    public var isGrey: Bool {
        self == .bw || self == .bwc41
    }

    public var isNegative: Bool {
        self != .slide
    }

    public var density: [Double] {
        switch self {
        case .c41: return LightCal.densityC41
        case .bw: return LightCal.densityOther
        case .slide: return LightCal.densitySlide
        case .bwc41: return LightCal.densityBwC41
        }
    }

    public init?(name: String) {
        if let found = Self.allCases.first(where: { $0.name == name }) {
            self = found
        } else {
            return nil
        }
    }
}

public struct CalStats: Equatable, Sendable {
    public var lines: Int = 0
    public var mean: [Double] = [0, 0, 0, 0]
    public var peak: [UInt16] = [0, 0, 0, 0]

    public init(lines: Int = 0, mean: [Double] = [0, 0, 0, 0], peak: [UInt16] = [0, 0, 0, 0]) {
        self.lines = lines
        self.mean = mean
        self.peak = peak
    }
}

public enum LightCal {
    public static let chR = 0
    public static let chG = 1
    public static let chB = 2
    public static let chIR = 3
    public static let nch = 4

    public static func blocks(ir: Bool) -> Int { ir ? 4 : 3 }

    public static let blackPx = 20
    public static let gainStart: Int32 = 13
    public static let gainMax: Int32 = 0x3E
    public static let offsetStart: Int32 = 10
    public static let darkTarget: Double = 300.0
    public static let darkTol: Double = 32.0
    public static let darkGain: Double = -0.013392857142857142
    public static let darkIters: UInt32 = 16
    public static let darkClipped: Double = 1.0
    public static let clipStep: Int32 = 8
    public static let refineIters: UInt32 = 32
    public static let refineTol: Double = 0.025
    public static let nearMax: UInt32 = 65000
    public static let clipped: UInt32 = 65500

    public static let densityC41: [Double] = [0.144, 0.40, 0.715, 0.0]
    public static let densityOther: [Double] = [0.0, 0.03, 0.0, 0.08]
    public static let densitySlide: [Double] = [0.12, 0.12, 0.12, 0.08]
    public static let densityBwC41: [Double] = [0.10, 0.25, 0.25, 0.08]

    public static func findOrigin(_ s: [UInt16], linePx: Int, blackPx: Int, minContrast: Double) -> Int? {
        let lLen = 4 * linePx
        let b = blackPx
        guard lLen > 0, b > 0, linePx >= 6 * b, 3 * linePx - 30 > 6 * b, linePx - 10 > 3 * b else { return nil }
        let totalLines = s.count / lLen
        guard totalLines >= 2 else { return nil }
        let lines = min(totalLines, 64)

        var c = [Double](repeating: 0, count: 3 * lLen + 1)
        for l in 0..<lines {
            let base = l * lLen
            for i in 0..<lLen {
                c[1 + i] += Double(s[base + i])
            }
        }
        let dLines = Double(lines)
        for i in 1...lLen {
            c[i] /= dLines
        }
        for k in 1..<3 {
            let dst = 1 + k * lLen
            for i in 0..<lLen {
                c[dst + i] = c[1 + i]
            }
        }
        for i in 1...(3 * lLen) {
            c[i] += c[i - 1]
        }

        func win(_ o: Int, _ a: Int, _ bIdx: Int) -> Double {
            (c[o + bIdx] - c[o + a]) / Double(bIdx - a)
        }

        let ir = 3 * linePx
        var best = -1e18
        var arg: Int? = nil
        for o in 0..<lLen {
            let sc = win(o, 6 * b, ir - 30) - win(o, 0, 3 * b) + win(o, ir + 3 * b, lLen - 10) - win(o, ir, ir + b)
            if sc > best {
                best = sc
                arg = o
            }
        }
        return best >= minContrast ? arg : nil
    }

    public static func markerOrigin(_ s: [UInt16], lineLen: Int) -> Int? {
        guard lineLen > 0 else { return nil }
        let lines = s.count / lineLen
        guard lines >= 2 else { return nil }
        var hits = [Int](repeating: 0, count: lineLen)
        let n = lines * lineLen
        for i in 0..<n {
            if (s[i] & 1) != 0 {
                hits[i % lineLen] += 1
            }
        }
        var arg = 0
        for i in 1..<lineLen {
            if hits[i] > hits[arg] { arg = i }
        }
        return (hits[arg] * 10 >= lines * 6) ? arg : nil
    }

    public static func origin(_ s: [UInt16], linePx: Int, blackPx: Int, ir: Bool, minContrast: Double) -> Int? {
        if let m = markerOrigin(s, lineLen: blocks(ir: ir) * linePx) {
            return m
        }
        return ir ? findOrigin(s, linePx: linePx, blackPx: blackPx, minContrast: minContrast) : nil
    }

    public static func markerLineLen(_ s: [UInt16]) -> Int? {
        var seen: [(Int, UInt32)] = []
        var prev: Int? = nil
        for (i, v) in s.enumerated() {
            guard (v & 1) != 0 else { continue }
            if let p = prev {
                let d = i - p
                if let k = seen.firstIndex(where: { $0.0 == d }) {
                    seen[k].1 += 1
                } else if seen.count < 64 {
                    seen.append((d, 1))
                }
            }
            prev = i
        }
        var best: (Int, UInt32)? = nil
        for (d, n) in seen where n >= 2 {
            if best == nil || n > best!.1 {
                best = (d, n)
            }
        }
        return best?.0
    }

    public static func findLinePx(_ s: [UInt16], lo: Int, hi: Int, ir: Bool) -> Int? {
        let nb = blocks(ir: ir)
        guard lo > 0, hi >= lo else { return nil }
        let totalLines = s.count / (nb * hi)
        guard totalLines >= 4 else { return nil }
        let lines = min(totalLines, 48)
        var m = [Double](repeating: 0, count: nb * hi)
        var best = -1.0
        var arg = 0
        for px in lo...hi {
            let lLen = nb * px
            for i in 0..<lLen { m[i] = 0 }
            for l in 0..<lines {
                let base = l * lLen
                for i in 0..<lLen {
                    m[i] += Double(s[base + i])
                }
            }
            var sum = 0.0
            var sq = 0.0
            for i in 0..<lLen {
                let v = m[i]
                sum += v
                sq += v * v
            }
            let n = Double(lLen)
            let varVal = sq / n - (sum / n) * (sum / n)
            if varVal > best {
                best = varVal
                arg = px
            }
        }
        return arg
    }

    public static func statsRange(_ s: [UInt16], linePx: Int, ir: Bool, origin: Int, px0: Int, px1: Int) -> CalStats? {
        guard origin >= 0, px0 >= 0, px1 > px0, px1 <= linePx else { return nil }
        let line = blocks(ir: ir) * linePx
        guard line > 0, s.count >= origin else { return nil }
        let lines = (s.count - origin) / line
        guard lines > 0 else { return nil }
        let npx = px1 - px0
        var col = [Double](repeating: 0, count: nch * npx)
        for l in 0..<lines {
            let base = origin + l * line
            for p in px0..<px1 {
                let k = p - px0
                col[k] += Double(s[base + 3 * p])
                col[npx + k] += Double(s[base + 3 * p + 1])
                col[2 * npx + k] += Double(s[base + 3 * p + 2])
                if ir {
                    col[3 * npx + k] += Double(s[base + 3 * linePx + p])
                }
            }
        }
        var out = CalStats(lines: lines)
        let dLines = Double(lines)
        for c in 0..<nch {
            var sum = 0.0
            var best = 0.0
            let off = c * npx
            for k in 0..<npx {
                let m = col[off + k] / dLines
                sum += m
                if m > best { best = m }
            }
            out.mean[c] = sum / Double(npx)
            out.peak[c] = UInt16(best + 0.5)
        }
        return out
    }

    @discardableResult
    public static func columnAccum(_ s: [UInt16], linePx: Int, ir: Bool, origin: Int, sum: inout [Double], lines: inout Int) -> Int {
        guard linePx > 0, origin >= 0, sum.count >= nch * linePx else { return 0 }
        let line = blocks(ir: ir) * linePx
        guard line > 0, s.count >= origin else { return 0 }
        let n = (s.count - origin) / line
        for l in 0..<n {
            let base = origin + l * line
            for p in 0..<linePx {
                sum[p] += Double(s[base + 3 * p])
                sum[linePx + p] += Double(s[base + 3 * p + 1])
                sum[2 * linePx + p] += Double(s[base + 3 * p + 2])
                if ir {
                    sum[3 * linePx + p] += Double(s[base + 3 * linePx + p])
                }
            }
        }
        lines += n
        return n
    }

    public static func flatGain(bright: Double, dark: Double, blackBright: Double, blackDark: Double) -> Double {
        let den = (bright - dark) - (blackBright - blackDark)
        if den <= 0.0 { return 0.0 }
        return min(64000.0 / den, Double(0x3FFFF) / 65536.0)
    }

    public static func smear(blackBright: Double, blackDark: Double, activeBright: Double, activeDark: Double) -> UInt32 {
        let den = activeBright - activeDark
        if den <= 0.0 { return 0 }
        let v = 65536.0 * (blackBright - blackDark) / den
        return (v >= 1.0 && v <= 699.0) ? UInt32(v) : 0
    }

    private static func roundU16(_ v: Double) -> UInt16 {
        UInt16(truncatingIfNeeded: Int64(v.rounded(.toNearestOrAwayFromZero)))
    }

    public static func darkOk(_ blackMean: Double) -> Bool {
        abs(blackMean - darkTarget) <= darkTol
    }

    public static func offsetNext(offset: Int32, blackMean: Double) -> Int32 {
        offsetStep(offset: offset, blackMean: blackMean)
    }

    public static func darkNext(offset: Int32, blackMean: Double, run: inout UInt32) -> Int32 {
        if blackMean <= darkClipped {
            let step = clipStep << min(run, 5)
            run += 1
            return min(max(offset + step, -255), 255)
        }
        run = 0
        return offsetStep(offset: offset, blackMean: blackMean)
    }

    private static func offsetStep(offset: Int32, blackMean: Double) -> Int32 {
        var next = offset + Int32((blackMean - darkTarget) * 2.0 * darkGain)
        if next == offset && !darkOk(blackMean) {
            next += blackMean > darkTarget ? -1 : 1
        }
        return min(max(next, -255), 255)
    }

    public static func peakOverCap(ch: Int, peak: UInt32) -> Bool {
        let caps: [UInt32] = [64000, 64000, 65500, 40000]
        return peak > caps[ch]
    }

    public static func peakOk(ch: Int, peak: UInt32) -> Bool {
        let hi: UInt32 = ch == chIR ? 40000 : 64000
        return peak >= (hi - 64) && peak <= hi
    }

    public static func dutyCap(period: UInt16, density: Double) -> UInt16 {
        roundU16(Double(Int32(period) - 2) / pow(10.0, density))
    }

    public static func dutyStart(cap: UInt16, current: UInt32) -> UInt16 {
        if current <= 1 { return cap / 2 }
        return roundU16(Double(cap) * Double(current - 1) / Double(current))
    }

    public static func dutyNext(ch: Int, duty: UInt16, peak: UInt32, period: UInt16) -> UInt16 {
        let target: Double = ch == chIR ? 39968.0 : 63968.0
        let maxD = Int64(period) - 2
        var next: Int64
        if peak >= clipped {
            next = Int64(duty) / 2
        } else if peak != 0 {
            next = Int64((Double(duty) * target / Double(peak)).rounded(.toNearestOrAwayFromZero))
        } else {
            next = maxD
        }
        next = min(max(next, 1), maxD)
        return UInt16(next)
    }

    public static func dutySettled(ch: Int, duty: UInt16, peak: UInt32, period: UInt16) -> Bool {
        if peak > nearMax { return false }
        let target: Double = ch == chIR ? 39968.0 : 63968.0
        let near = abs(Double(peak) - target) <= target * refineTol
        if peakOk(ch: ch, peak: peak) || near { return true }
        let next = Int32(dutyNext(ch: ch, duty: duty, peak: peak, period: period))
        return abs(next - Int32(duty)) <= 1 && next < Int32(period) - 2
    }

    public static func scanDuty(openDuty: UInt16, density: Double, period: UInt16) -> UInt16 {
        let d = Int64((Double(openDuty) * pow(10.0, density)).rounded(.toNearestOrAwayFromZero))
        return UInt16(min(d, Int64(period) - 2))
    }
}
