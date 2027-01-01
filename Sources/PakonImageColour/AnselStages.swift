import Foundation
import PakonImageCore
import PakonImageMetal

package final class Nra: Sendable {
    package static let codes = 4096
    package static let windowSize = 11
    private static let knee = [700, 1000, 1300]
    private static let slopeBits: [UInt32] = [0x3D1E_54EA, 0x3D17_689D, 0x3D2B_B08D]

    package let sigma: [[Int16]]
    private let offsets: [(Int, Int)]

    package init(table: [[Float]], falloff: Bool = true, scale: Float = 1.0) {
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

    package static func load(anselDir: URL) throws -> Nra {
        let url = anselDir.appendingPathComponent("noiseTable/negative35-0100.tbl")
        let text = try String(contentsOf: url, encoding: .utf8)
        let tbl = try readTable(text)
        return Nra(table: tbl, falloff: true, scale: 1.0)
    }

    package static func readTable(_ text: String) throws -> [[Float]] {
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

    package static func applyNoiseFalloff(_ t: inout [[Float]]) {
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

    package static func makeWindow(_ n: Int) -> [(Int, Int)] {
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
    package func sigmaAt(_ b: Int, _ v: UInt16) -> Int16 {
        sigma[b][min(Int(v), Self.codes - 1)]
    }

    package func apply(_ rgb: inout [UInt16], width w: Int, height h: Int, preferGPU: Bool = true) {
        precondition(rgb.count == w * h * 3)
        if w == 0 || h == 0 { return }
        Stage(nra: self, width: w, height: h, preferGPU: preferGPU).execute(&rgb)
    }

    private struct Stage: AcceleratableImageStage {
        typealias Input = [UInt16]
        typealias Output = Void
        typealias Accelerator = MetalEngine

        static let minGPUPixels = 500_000
        let nra: Nra
        let width: Int
        let height: Int
        let preferGPU: Bool

        func pixelCount(for input: [UInt16]) -> Int { width * height }

        func runGPU(_ rgb: inout [UInt16], using metal: MetalEngine) -> Void? {
            metal.applyNra(&rgb, width: width, height: height, sigma: nra.sigma) ? () : nil
        }

        func runCPU(_ rgb: inout [UInt16]) {
            nra.applyCPU(&rgb, width: width, height: height)
        }
    }

    private func applyCPU(_ rgb: inout [UInt16], width w: Int, height h: Int) {
        let half = Self.windowSize / 2
        let pw = w + 2 * half
        let ph = h + 2 * half
        let linOffsets: [Int] = offsets.map { $0.0 * pw + $0.1 }
        let tapCount = linOffsets.count
        let centerOff = half * pw + half
        let recip: [UInt64] = (0..<(tapCount + 1)).map { (k: Int) -> UInt64 in
            let num: UInt64 = 1 &<< 30
            let den: UInt64 = UInt64(k + 1)
            return (num / den) + 1
        }
        let maxCode = Self.codes - 1

        var padded = [UInt16](repeating: 0, count: pw * ph)
        for b in 0..<3 {
            rgb.withUnsafeBufferPointer { srcBuf in
                padded.withUnsafeMutableBufferPointer { pBuf in
                    guard let src = srcBuf.baseAddress, let pDst = pBuf.baseAddress else { return }
                    parallelRows(ph) { py in
                        let y = min(max(py - half, 0), h - 1)
                        let srcRow = src.advanced(by: y * w * 3 + b)
                        let dstRow = pDst.advanced(by: py * pw)
                        let firstVal = srcRow[0]
                        for px in 0..<half { dstRow[px] = firstVal }
                        for x in 0..<w { dstRow[half + x] = srcRow[x * 3] }
                        let lastVal = srcRow[(w - 1) * 3]
                        for px in (half + w)..<pw { dstRow[px] = lastVal }
                    }
                }
            }
            let sigTable = sigma[b]
            rgb.withUnsafeMutableBufferPointer { dstBuf in
                padded.withUnsafeBufferPointer { pBuf in
                    sigTable.withUnsafeBufferPointer { sigBuf in
                        linOffsets.withUnsafeBufferPointer { offBuf in
                            recip.withUnsafeBufferPointer { recBuf in
                                guard let dst = dstBuf.baseAddress,
                                      let pBase = pBuf.baseAddress,
                                      let sigBase = sigBuf.baseAddress,
                                      let offPtr = offBuf.baseAddress,
                                      let recPtr = recBuf.baseAddress else { return }
                                parallelRows(h) { y in
                                    let rowOff = y * w * 3 + b
                                    let pRowOff = y * pw
                                    for x in 0..<w {
                                        let baseIdx = pRowOff + x
                                        let c16 = pBase[baseIdx + centerOff]
                                        let s = Int32(sigBase[min(Int(c16), maxCode)])
                                        if s == 0 { continue }
                                        let c = Int32(c16)
                                        let lo = c - s
                                        let hi = c + s
                                        let loV = SIMD4<Int32>(repeating: lo)
                                        let hiV = SIMD4<Int32>(repeating: hi)
                                        let ones = SIMD4<Int32>(repeating: 1)
                                        var sumV = SIMD4<Int32>.zero
                                        var cntV = SIMD4<Int32>.zero
                                        var k = 0
                                        while k + 3 < tapCount {
                                            let v = SIMD4<Int32>(
                                                Int32(pBase[baseIdx + offPtr[k]]),
                                                Int32(pBase[baseIdx + offPtr[k + 1]]),
                                                Int32(pBase[baseIdx + offPtr[k + 2]]),
                                                Int32(pBase[baseIdx + offPtr[k + 3]])
                                            )
                                            let mask = (v .> loV) .& (v .< hiV)
                                            sumV &+= SIMD4<Int32>.zero.replacing(with: v, where: mask)
                                            cntV &+= SIMD4<Int32>.zero.replacing(with: ones, where: mask)
                                            k += 4
                                        }
                                        var sum = UInt32(c) &+ UInt32(sumV.wrappedSum())
                                        var n = Int(cntV.wrappedSum())
                                        while k < tapCount {
                                            let v = Int32(pBase[baseIdx + offPtr[k]])
                                            if v > lo && v < hi {
                                                sum &+= UInt32(v)
                                                n += 1
                                            }
                                            k += 1
                                        }
                                        dst[rowOff + x * 3] = UInt16((UInt64(sum) * 4 * recPtr[n]) >> 32)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

package struct Ast: Sendable {
    package static let n = 4096
    package static let defaultConfig = Ast()

    package let nominalSlope: Float = 1.0
    package let slopeDelta: Int = 10
    package let minSlope: Float = -8.0
    package let maxSlope: Float = 8.0
    package let lowResponse: Float = 0.5
    package let highResponse: Float = 0.5
    package let slopeFactor: Float = 500.0

    package init() {}

    package func gains(lut: [Int16]) -> [Int32] {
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
    package static func apply(_ px: (Int32, Int32, Int32), lut: [Int16], gains: [Int32]) -> (Int32, Int32, Int32) {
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

package struct Citras: Sendable {
    package static let defaultConfig = Citras()

    package let sigma: Double = 8.25
    package let block: Int = 8
    package let minAvoidance: UInt8 = 70
    package let maxGradient: Int32 = 4095
    package let lowGradient: Int32 = -1
    package let highGradient: Int32 = -1

    package init() {}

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

    package func avoidanceTable() -> [UInt8] {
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

    @inline(__always)
    private static func upsampleLinePtr(_ s: UnsafePointer<Int32>, count n: Int, factor f: Int, out: UnsafeMutablePointer<Int32>) {
        if n < 2 {
            let fill = n > 0 ? s[0] : 0
            for i in 0..<(n * f) { out[i] = fill }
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
                out[o] = acc / twoF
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
        if wf == 0 || hf == 0 { return [] }
        let rows = [Int32](unsafeUninitializedCapacity: wf * h) { dstBuf, initializedCount in
            img.withUnsafeBufferPointer { srcBuf in
                guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                parallelRows(h) { y in
                    upsampleLinePtr(src.advanced(by: y * w), count: w, factor: f, out: dst.advanced(by: y * wf))
                }
            }
            initializedCount = wf * h
        }
        let stripW = 64
        let numStrips = (wf + stripW - 1) / stripW
        let fi = Int32(f)
        let half = Int32(f / 2)
        let twoF = 2 * fi
        return [Int32](unsafeUninitializedCapacity: wf * hf) { dstBuf, initializedCount in
            rows.withUnsafeBufferPointer { rowsBuf in
                guard let rPtr = rowsBuf.baseAddress, let outPtr = dstBuf.baseAddress else { return }
                parallelRows(numStrips, minChunk: 1) { stripIdx in
                    let x0 = stripIdx * stripW
                    let x1 = min(x0 + stripW, wf)
                    let sw = x1 - x0
                    if h < 2 {
                        if h == 1 {
                            let srcRow = rPtr.advanced(by: x0)
                            for y in 0..<hf {
                                let dstRow = outPtr.advanced(by: y * wf + x0)
                                for dx in 0..<sw { dstRow[dx] = srcRow[dx] }
                            }
                        }
                        return
                    }
                    var prev = [Int32](repeating: 0, count: sw)
                    var d = [Int32](repeating: 0, count: sw)
                    var acc = [Int32](repeating: 0, count: sw)
                    prev.withUnsafeMutableBufferPointer { prevB in
                        d.withUnsafeMutableBufferPointer { dB in
                            acc.withUnsafeMutableBufferPointer { accB in
                                guard let pBuf = prevB.baseAddress, let dBuf = dB.baseAddress, let aBuf = accB.baseAddress else { return }
                                let rPrev = rPtr.advanced(by: (h - 2) * wf + x0)
                                let rLast = rPtr.advanced(by: (h - 1) * wf + x0)
                                for dx in 0..<sw {
                                    let pv = rPrev[dx]
                                    let lv = rLast[dx]
                                    let dv = (pv - lv) * 2
                                    pBuf[dx] = pv
                                    dBuf[dx] = dv
                                    aBuf[dx] = lv * twoF - dv * half - dv / 2 + fi
                                }
                                var o = hf
                                @inline(__always) func emit(_ count: Int) {
                                    for _ in 0..<count {
                                        o -= 1
                                        let dstRow = outPtr.advanced(by: o * wf + x0)
                                        for dx in 0..<sw {
                                            let a = aBuf[dx] + dBuf[dx]
                                            aBuf[dx] = a
                                            dstRow[dx] = a / twoF
                                        }
                                    }
                                }
                                emit(Int(half + fi))
                                if h >= 3 {
                                    for k in 1...(h - 2) {
                                        let rS1 = rPtr.advanced(by: (h - 2 - k) * wf + x0)
                                        for dx in 0..<sw {
                                            let s1 = rS1[dx]
                                            let nd = (s1 - pBuf[dx]) * 2
                                            aBuf[dx] += (dBuf[dx] - nd) / 2
                                            dBuf[dx] = nd
                                            pBuf[dx] = s1
                                        }
                                        emit(f)
                                    }
                                }
                                emit(Int(half))
                            }
                        }
                    }
                }
            }
            initializedCount = wf * hf
        }
    }

    package func delta(neutral n: [Int16], width w: Int, height h: Int, lut: [Int16]) -> [Int16] {
        if w == 0 || h == 0 { return [] }
        let b = max(block, 1)
        let wl = (w + b - 1) / b
        let hl = (h + b - 1) / b
        let area = Int64(b * b)
        let halfArea = area / 2
        let fullBx = w / b
        let fullBy = h / b

        let low = [Int16](unsafeUninitializedCapacity: wl * hl) { dstBuf, initializedCount in
            n.withUnsafeBufferPointer { nBuf in
                guard let nPtr = nBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                parallelRows(hl) { by in
                    let dstRow = dst.advanced(by: by * wl)
                    let yStart = by * b
                    if by < fullBy {
                        for bx in 0..<fullBx {
                            let xStart = bx * b
                            var s: Int64 = 0
                            for dy in 0..<b {
                                let rowPtr = nPtr.advanced(by: (yStart + dy) * w + xStart)
                                for dx in 0..<b { s += Int64(rowPtr[dx]) }
                            }
                            let rounded = s < 0 ? (s - halfArea) : (s + halfArea)
                            dstRow[bx] = Int16(rounded / area)
                        }
                        for bx in fullBx..<wl {
                            var s: Int64 = 0
                            for dy in 0..<b {
                                let rowPtr = nPtr.advanced(by: (yStart + dy) * w)
                                for x in (bx * b)..<((bx + 1) * b) {
                                    s += Int64(rowPtr[Self.mirror(x, w)])
                                }
                            }
                            let rounded = s < 0 ? (s - halfArea) : (s + halfArea)
                            dstRow[bx] = Int16(rounded / area)
                        }
                    } else {
                        for bx in 0..<wl {
                            var s: Int64 = 0
                            for y in yStart..<(yStart + b) {
                                let rowPtr = nPtr.advanced(by: Self.mirror(y, h) * w)
                                for x in (bx * b)..<((bx + 1) * b) {
                                    s += Int64(rowPtr[Self.mirror(x, w)])
                                }
                            }
                            let rounded = s < 0 ? (s - halfArea) : (s + halfArea)
                            dstRow[bx] = Int16(rounded / area)
                        }
                    }
                }
            }
            initializedCount = wl * hl
        }

        let k = kernel()
        let kn = k.count
        let r = radius()
        let rows = [Double](unsafeUninitializedCapacity: wl * hl) { dstBuf, initializedCount in
            low.withUnsafeBufferPointer { lBuf in
                k.withUnsafeBufferPointer { kBuf in
                    guard let lPtr = lBuf.baseAddress, let kPtr = kBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(hl) { y in
                        let srcRow = lPtr.advanced(by: y * wl)
                        let dstRow = dst.advanced(by: y * wl)
                        if wl > 2 * r {
                            for x in 0..<r {
                                var s = 0.0
                                for j in 0..<kn { s += kPtr[j] * Double(srcRow[Self.mirror(x + j - r, wl)]) }
                                dstRow[x] = s
                            }
                            for x in r..<(wl - r) {
                                var s = 0.0
                                let base = x - r
                                for j in 0..<kn { s += kPtr[j] * Double(srcRow[base + j]) }
                                dstRow[x] = s
                            }
                            for x in (wl - r)..<wl {
                                var s = 0.0
                                for j in 0..<kn { s += kPtr[j] * Double(srcRow[Self.mirror(x + j - r, wl)]) }
                                dstRow[x] = s
                            }
                        } else {
                            for x in 0..<wl {
                                var s = 0.0
                                for j in 0..<kn { s += kPtr[j] * Double(srcRow[Self.mirror(x + j - r, wl)]) }
                                dstRow[x] = s
                            }
                        }
                    }
                }
            }
            initializedCount = wl * hl
        }

        let ped = [Int32](unsafeUninitializedCapacity: wl * hl) { dstBuf, initializedCount in
            rows.withUnsafeBufferPointer { rBuf in
                k.withUnsafeBufferPointer { kBuf in
                    guard let rPtr = rBuf.baseAddress, let kPtr = kBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(hl) { y in
                        let dstRow = dst.advanced(by: y * wl)
                        var srcRows = [Int](repeating: 0, count: kn)
                        for j in 0..<kn { srcRows[j] = Self.mirror(y + j - r, hl) * wl }
                        var acc = [Double](repeating: 0, count: wl)
                        acc.withUnsafeMutableBufferPointer { aBuf in
                            guard let aPtr = aBuf.baseAddress else { return }
                            for j in 0..<kn {
                                let kv = kPtr[j]
                                let row = rPtr.advanced(by: srcRows[j])
                                for x in 0..<wl { aPtr[x] += kv * row[x] }
                            }
                            for x in 0..<wl {
                                dstRow[x] = Int32(Int16(aPtr[x].rounded(.toNearestOrAwayFromZero)))
                            }
                        }
                    }
                }
            }
            initializedCount = wl * hl
        }

        let table = avoidanceTable()
        let gmax = Int64(max(0, maxGradient))
        var avoid = [Int32](repeating: Int32(minAvoidance), count: wl * hl)
        if hl > 1 && wl > 1 {
            ped.withUnsafeBufferPointer { pBuf in
                table.withUnsafeBufferPointer { tBuf in
                    avoid.withUnsafeMutableBufferPointer { aBuf in
                        guard let pPtr = pBuf.baseAddress, let tPtr = tBuf.baseAddress, let aPtr = aBuf.baseAddress else { return }
                        parallelRows(hl - 1) { y in
                            let rowOff = y * wl
                            let nextOff = (y + 1) * wl
                            for x in 0..<(wl - 1) {
                                let p = Int64(pPtr[rowOff + x])
                                let dx = p - Int64(pPtr[rowOff + x + 1])
                                let dy = p - Int64(pPtr[nextOff + x])
                                aPtr[rowOff + x] = Int32(tPtr[Int(min(dx * dx + dy * dy, gmax))])
                            }
                        }
                    }
                }
            }
        }

        let pedFull = Self.upsample(ped, w: wl, h: hl, f: b)
        let avoidFull = Self.upsample(avoid, w: wl, h: hl, f: b)
        let wf = wl * b
        return [Int16](unsafeUninitializedCapacity: w * h) { dstBuf, initializedCount in
            n.withUnsafeBufferPointer { nBuf in
                pedFull.withUnsafeBufferPointer { pBuf in
                    avoidFull.withUnsafeBufferPointer { aBuf in
                        lut.withUnsafeBufferPointer { lBuf in
                            guard let nPtr = nBuf.baseAddress, let pPtr = pBuf.baseAddress,
                                  let aPtr = aBuf.baseAddress, let lPtr = lBuf.baseAddress,
                                  let dst = dstBuf.baseAddress else { return }
                            parallelRows(h) { y in
                                let nRow = y * w
                                let fRow = y * wf
                                for x in 0..<w {
                                    let nv = Int32(nPtr[nRow + x])
                                    let p = pPtr[fRow + x]
                                    let a = aPtr[fRow + x]
                                    let idx = Int(min(max(nv - (a * (nv - p) + 50) / 100, 0), 4095))
                                    dst[nRow + x] = Int16(Int32(lPtr[idx]) - Int32(idx))
                                }
                            }
                        }
                    }
                }
            }
            initializedCount = w * h
        }
    }
}

package struct Pfd: Sendable {
    package static let n = 4096
    package static let defaultConfig = Pfd()

    package let nLevels = 8
    package let pedestalSigma = 0.9
    package let gradientThresholds = [82, 82, 74, 65, 57, 49, 49]
    package let residualThresholdFactor = 0.8
    package let controlSignalThreshold = 60
    package let controlSignalGain = 1.4
    package let nBaseFilterPasses: Int32 = 1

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

    package struct Plane {
        package var w: Int
        package var h: Int
        package var d: [Int16]

        package init(w: Int, h: Int) {
            self.w = w
            self.h = h
            self.d = [Int16](repeating: 0, count: w * h)
        }

        package init(w: Int, h: Int, d: [Int16]) {
            self.w = w
            self.h = h
            self.d = d
        }

        @inline(__always)
        package func at(_ x: Int, _ y: Int) -> Int32 {
            Int32(d[y * w + x])
        }
    }

    package init() {}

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

    @inline(__always)
    private static func expandTap(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32) -> Int16 {
        let s: Int32 = 9 * a + 3 * b + 3 * c + d + 8
        return Int16(s >> 4)
    }

    private static func expand(_ c: Plane, w: Int, h: Int) -> Plane {
        if w == 0 || h == 0 { return Plane(w: w, h: h) }
        let cw = c.w
        let rowPairs = (h + 1) / 2
        let colPairs = w / 2
        let hasOddCol = (w & 1) != 0
        let outData = [Int16](unsafeUninitializedCapacity: w * h) { (dstBuf: inout UnsafeMutableBufferPointer<Int16>, initializedCount: inout Int) in
            c.d.withUnsafeBufferPointer { (cBuf: UnsafeBufferPointer<Int16>) in
                guard let cPtr = cBuf.baseAddress, let dPtr = dstBuf.baseAddress else { return }
                parallelRows(rowPairs) { i in
                    let y0 = i << 1
                    let y1 = y0 + 1
                    let hasY1 = y1 < h
                    let src0 = cPtr.advanced(by: i * cw)
                    let src1 = cPtr.advanced(by: (i + 1) * cw)
                    let dst0 = dPtr.advanced(by: y0 * w)
                    let dst1 = hasY1 ? dPtr.advanced(by: y1 * w) : dst0
                    var a = Int32(src0[0])
                    var b = Int32(src1[0])
                    if hasY1 {
                        for j in 0..<colPairs {
                            let cc = Int32(src0[j + 1])
                            let d = Int32(src1[j + 1])
                            let x = j << 1
                            dst0[x] = Self.expandTap(a, b, cc, d)
                            dst0[x + 1] = Self.expandTap(cc, a, d, b)
                            dst1[x] = Self.expandTap(b, a, d, cc)
                            dst1[x + 1] = Self.expandTap(d, b, cc, a)
                            a = cc
                            b = d
                        }
                        if hasOddCol {
                            let cc = Int32(src0[colPairs + 1])
                            let d = Int32(src1[colPairs + 1])
                            let x = w - 1
                            dst0[x] = Self.expandTap(a, b, cc, d)
                            dst1[x] = Self.expandTap(b, a, d, cc)
                        }
                    } else {
                        for j in 0..<colPairs {
                            let cc = Int32(src0[j + 1])
                            let d = Int32(src1[j + 1])
                            let x = j << 1
                            dst0[x] = Self.expandTap(a, b, cc, d)
                            dst0[x + 1] = Self.expandTap(cc, a, d, b)
                            a = cc
                            b = d
                        }
                        if hasOddCol {
                            let cc = Int32(src0[colPairs + 1])
                            let d = Int32(src1[colPairs + 1])
                            dst0[w - 1] = Self.expandTap(a, b, cc, d)
                        }
                    }
                }
            }
            initializedCount = w * h
        }
        return Plane(w: w, h: h, d: outData)
    }

    @inline(__always)
    private static func mirror(_ i: Int, _ n: Int) -> Int {
        if i < 0 { return -1 - i }
        if i >= n { return 2 * n - 1 - i }
        return i
    }

    @inline(__always)
    private static func reflect(_ i: Int, _ n: Int) -> Int {
        if n <= 1 { return 0 }
        let m = 2 * (n - 1)
        let t = posMod(i, m)
        return t < n ? t : (m - t)
    }

    private static func kernelSize(_ sigma: Double) -> Int {
        max(1, 1 - 2 * Int(sigma * -3.0))
    }

    package static func blur(_ p: Plane, sigma: Double) -> Plane {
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

    package func levels(minDim: Int) -> Int {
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

    package func pedestal(_ n: Plane) -> Plane {
        let levels = self.levels(minDim: min(n.w, n.h))
        if levels < 2 { return n }
        var pyr: [Plane] = []
        pyr.reserveCapacity(levels)
        var cur = n
        for _ in 0..<(levels - 1) {
            let down = Self.reduce(cur)
            let up = Self.expand(down, w: cur.w, h: cur.h)
            let cw = cur.w, ch = cur.h
            cur.d.withUnsafeMutableBufferPointer { cBuf in
                up.d.withUnsafeBufferPointer { uBuf in
                    guard let cp = cBuf.baseAddress, let upP = uBuf.baseAddress else { return }
                    parallelRows(ch) { y in
                        let off = y * cw
                        for x in 0..<cw { cp[off + x] = cp[off + x] &- upP[off + x] }
                    }
                }
            }
            pyr.append(cur)
            cur = down
        }
        let start = baseStart(levels)
        let thr = thresholds(levels, start: start)

        func baseFilter(_ cur: inout Plane, _ ctrl: Plane) {
            let b = Self.blur(cur, sigma: pedestalSigma)
            let cw = cur.w, ch = cur.h
            cur.d.withUnsafeMutableBufferPointer { cBuf in
                b.d.withUnsafeBufferPointer { bBuf in
                    ctrl.d.withUnsafeBufferPointer { kBuf in
                        guard let cp = cBuf.baseAddress, let bp = bBuf.baseAddress, let kp = kBuf.baseAddress else { return }
                        parallelRows(ch) { y in
                            let off = y * cw
                            for x in 0..<cw {
                                let i = off + x
                                let c = Int32(kp[i])
                                cp[i] = Int16((Int32(cp[i]) * (128 - c) + Int32(bp[i]) * c) >> 7)
                            }
                        }
                    }
                }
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
            let dw = d.w, dh = d.h
            d.d.withUnsafeMutableBufferPointer { dBuf in
                up.d.withUnsafeBufferPointer { uBuf in
                    guard let dp = dBuf.baseAddress, let upP = uBuf.baseAddress else { return }
                    parallelRows(dh) { y in
                        let off = y * dw
                        for x in 0..<dw { dp[off + x] = dp[off + x] &+ upP[off + x] }
                    }
                }
            }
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
            let dw = d.w, dh = d.h
            d.d.withUnsafeMutableBufferPointer { dBuf in
                up.d.withUnsafeBufferPointer { uBuf in
                    fine.d.withUnsafeBufferPointer { fBuf in
                        guard let dp = dBuf.baseAddress, let upP = uBuf.baseAddress, let fp = fBuf.baseAddress else { return }
                        parallelRows(dh) { y in
                            let off = y * dw
                            for x in 0..<dw {
                                let i = off + x
                                dp[i] = Int16(((128 - Int32(fp[i])) * Int32(dp[i])) >> 7) &+ upP[i]
                            }
                        }
                    }
                }
            }
            cur = d
            prev = c
            ctrl = fine
            fresh = false
            raise = true
            level -= 1
        }
        let cw = cur.w, ch = cur.h
        cur.d.withUnsafeMutableBufferPointer { cBuf in
            guard let cp = cBuf.baseAddress else { return }
            parallelRows(ch) { y in
                let off = y * cw
                for x in 0..<cw {
                    cp[off + x] = min(max(cp[off + x], 0), 4095)
                }
            }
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

    package func apply(_ rgb: inout [Int32], width w: Int, height h: Int, lut: [Int16]) {
        let count = w * h
        if count == 0 { return }
        let nVals = [Int16](unsafeUninitializedCapacity: count) { dstBuf, initializedCount in
            rgb.withUnsafeBufferPointer { rgbBuf in
                guard let src = rgbBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                parallelRows(h) { y in
                    let rowBase = y * w
                    for x in 0..<w {
                        let i = rowBase + x
                        let p = 3 * i
                        dst[i] = Int16(Self.neutral(src[p], src[p + 1], src[p + 2]))
                    }
                }
            }
            initializedCount = count
        }
        let nPlane = Plane(w: w, h: h, d: nVals)
        let ped = pedestal(nPlane)
        rgb.withUnsafeMutableBufferPointer { rgbBuf in
            nVals.withUnsafeBufferPointer { nBuf in
                ped.d.withUnsafeBufferPointer { pBuf in
                    lut.withUnsafeBufferPointer { lBuf in
                        guard let rp = rgbBuf.baseAddress, let np = nBuf.baseAddress,
                              let pp = pBuf.baseAddress, let lp = lBuf.baseAddress else { return }
                        parallelRows(h) { y in
                            let rowBase = y * w
                            for x in 0..<w {
                                let i = rowBase + x
                                let p = 3 * i
                                let (c1, c2) = Self.colourDiff(rp[p], rp[p + 1], rp[p + 2])
                                let pv = pp[i]
                                let tex = Int32(np[i] &- pv)
                                let pidx = min(max(Int(pv), 0), 4095)
                                let nn = Int32(lp[pidx]) + tex
                                let out = Self.inverseRGB(nn, c1, c2)
                                rp[p] = out.0
                                rp[p + 1] = out.1
                                rp[p + 2] = out.2
                            }
                        }
                    }
                }
            }
        }
    }

    package func apply(_ rpd: inout [Float], width w: Int, height h: Int, lut: [Int16]) {
        let count = w * h
        if count == 0 { return }
        let nVals = [Int16](unsafeUninitializedCapacity: count) { dstBuf, initializedCount in
            rpd.withUnsafeBufferPointer { rgbBuf in
                guard let src = rgbBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                parallelRows(h) { y in
                    let rowBase = y * w
                    for x in 0..<w {
                        let i = rowBase + x
                        let p = 3 * i
                        let r = Int32(min(max(src[p] + 0.5, 0), 4095))
                        let g = Int32(min(max(src[p + 1] + 0.5, 0), 4095))
                        let b = Int32(min(max(src[p + 2] + 0.5, 0), 4095))
                        dst[i] = Int16(Self.neutral(r, g, b))
                    }
                }
            }
            initializedCount = count
        }
        let nPlane = Plane(w: w, h: h, d: nVals)
        let ped = pedestal(nPlane)
        rpd.withUnsafeMutableBufferPointer { rgbBuf in
            nVals.withUnsafeBufferPointer { nBuf in
                ped.d.withUnsafeBufferPointer { pBuf in
                    lut.withUnsafeBufferPointer { lBuf in
                        guard let rp = rgbBuf.baseAddress, let np = nBuf.baseAddress,
                              let pp = pBuf.baseAddress, let lp = lBuf.baseAddress else { return }
                        parallelRows(h) { y in
                            let rowBase = y * w
                            for x in 0..<w {
                                let i = rowBase + x
                                let p = 3 * i
                                let r = Int32(min(max(rp[p] + 0.5, 0), 4095))
                                let g = Int32(min(max(rp[p + 1] + 0.5, 0), 4095))
                                let b = Int32(min(max(rp[p + 2] + 0.5, 0), 4095))
                                let (c1, c2) = Self.colourDiff(r, g, b)
                                let pv = pp[i]
                                let tex = Int32(np[i] &- pv)
                                let pidx = min(max(Int(pv), 0), 4095)
                                let nn = Int32(lp[pidx]) + tex
                                let out = Self.inverseRGB(nn, c1, c2)
                                rp[p] = Float(out.0)
                                rp[p + 1] = Float(out.1)
                                rp[p + 2] = Float(out.2)
                            }
                        }
                    }
                }
            }
        }
    }
}
