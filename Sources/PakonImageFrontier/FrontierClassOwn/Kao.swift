import Foundation

/// Clean-room translation of the `kao` class-stage module (9 functions, root `0x397c8`).
package enum FrontierKao {
    package struct KaoImage {
        package var data: [UInt16]
        package var width: Int16
        package var height: Int16
        package var boxW: Int16
        package var boxH: Int16
        package var centerX: Int16
        package var centerY: Int16

        package init(
            data: [UInt16],
            width: Int16,
            height: Int16,
            boxW: Int16,
            boxH: Int16,
            centerX: Int16,
            centerY: Int16
        ) {
            self.data = data
            self.width = width
            self.height = height
            self.boxW = boxW
            self.boxH = boxH
            self.centerX = centerX
            self.centerY = centerY
        }
    }

    package struct KaoCandidate: Equatable, Sendable {
        package var x0: UInt16
        package var y0: UInt16
        package var x1: UInt16
        package var y1: UInt16
        package var score: UInt16
        package var pad: UInt16

        package init(x0: UInt16 = 0, y0: UInt16 = 0, x1: UInt16 = 0, y1: UInt16 = 0, score: UInt16 = 0, pad: UInt16 = 0) {
            self.x0 = x0
            self.y0 = y0
            self.x1 = x1
            self.y1 = y1
            self.score = score
            self.pad = pad
        }
    }

    package struct KaoTemplates: Sendable {
        package static let smallOffsets: [Int] = [0xd582, 0xd64a, 0xd712, 0xd7da]
        package static let largeOffsets: [Int] = [0xd8a2, 0xdbc2, 0xdee2, 0xe202]
        package static let minDictBytes: Int = 0xe522

        package var small: [[UInt16]] // 4 x 100
        package var large: [[UInt16]] // 4 x 400

        package init(small: [[UInt16]], large: [[UInt16]]) {
            self.small = small
            self.large = large
        }

        package static func fromDictBytes(_ dict: [UInt8]) -> KaoTemplates? {
            guard dict.count >= minDictBytes else { return nil }
            var small = [[UInt16]](repeating: [UInt16](repeating: 0, count: 100), count: 4)
            for (idx, off) in smallOffsets.enumerated() {
                for k in 0..<100 {
                    let p = off + k * 2
                    small[idx][k] = UInt16(dict[p]) | (UInt16(dict[p + 1]) << 8)
                }
            }
            var large = [[UInt16]](repeating: [UInt16](repeating: 0, count: 400), count: 4)
            for (idx, off) in largeOffsets.enumerated() {
                for k in 0..<400 {
                    let p = off + k * 2
                    large[idx][k] = UInt16(dict[p]) | (UInt16(dict[p + 1]) << 8)
                }
            }
            return KaoTemplates(small: small, large: large)
        }
    }

    @inline(__always)
    private static func truncToI32(_ x: Double) -> Int32 {
        if x.isNaN { return 0 }
        let t = x.rounded(.towardZero)
        if t >= 2147483648.0 { return Int32.max }
        if t <= -2147483649.0 { return Int32.min }
        return Int32(t)
    }

    @inline(__always)
    private static func truncToI64(_ x: Double) -> Int64 {
        if x.isNaN { return 0 }
        let t = x.rounded(.towardZero)
        if t >= 9223372036854775808.0 { return Int64.max }
        if t <= -9223372036854775808.0 { return Int64.min }
        return Int64(t)
    }

    /// RVA `0x3a540` (`FUN_1003a540`): mean squared difference between two `width x height` `UInt16` images.
    package static func fun1003a540(_ img1: [UInt16], _ img2: [UInt16], _ width: Int16, _ height: Int16) -> Int32 {
        let n = Int32(width) * Int32(height)
        var sum = 0.0
        if n > 0 {
            img1.withUnsafeBufferPointer { b1 in
                img2.withUnsafeBufferPointer { b2 in
                    for i in 0..<Int(n) {
                        let diff = Int32(b2[i]) - Int32(b1[i])
                        let sq = Darwin.pow(Double(diff), 2.0)
                        sum += sq
                    }
                }
            }
        }
        return truncToI32(sum / Double(n))
    }

    /// RVA `0x3a61c` (`FUN_1003a61c`): convert 3-channel `UInt16` image to 1-channel `UInt16` by `/ 3`.
    package static func fun1003a61c(_ src: [UInt16], _ width: Int16, _ height: Int16, _ dst: inout [UInt16]) {
        let n = Int32(width) * Int32(height)
        if n > 0 {
            src.withUnsafeBufferPointer { sBuf in
                dst.withUnsafeMutableBufferPointer { dBuf in
                    for i in 0..<Int(n) {
                        let s = UInt32(sBuf[i * 3]) + UInt32(sBuf[i * 3 + 1]) + UInt32(sBuf[i * 3 + 2])
                        dBuf[i] = UInt16(truncatingIfNeeded: s / 3)
                    }
                }
            }
        }
    }

    /// RVA `0x3a76c` (`FUN_1003a76c`): crop inclusive rectangle `[x0..=x1] x [y0..=y1]` from `src`.
    package static func fun1003a76c(
        _ src: [UInt16],
        _ srcStride: Int16,
        _ x0: Int32,
        _ y0: Int32,
        _ x1: Int32,
        _ y1: Int32,
        _ dst: inout [UInt16]
    ) {
        var srcIdx = x0 + Int32(srcStride) * y0
        var dstIdx = 0
        var y = y0
        if y <= y1 {
            src.withUnsafeBufferPointer { sBuf in
                dst.withUnsafeMutableBufferPointer { dBuf in
                    while true {
                        if x0 <= x1 {
                            for _ in x0...x1 {
                                dBuf[dstIdx] = sBuf[Int(srcIdx)]
                                srcIdx += 1
                                dstIdx += 1
                            }
                        }
                        let span = Int32((Int16(truncatingIfNeeded: x1) &- Int16(truncatingIfNeeded: x0)) &+ 1)
                        srcIdx += Int32(srcStride) - span
                        y += 1
                        if y > y1 {
                            break
                        }
                    }
                }
            }
        }
    }

    /// RVA `0x3a864` (`FUN_1003a864`): two-segment piecewise linear contrast stretch using smoothed histogram peak.
    package static func fun1003a864(
        _ src: [UInt16],
        _ width: Int16,
        _ height: Int16,
        _ outLow: Int32,
        _ outMid: Int32,
        _ outHigh: Int32,
        _ dst: inout [UInt16]
    ) {
        let n = Int32(width) * Int32(height)
        let thresh = n / 200

        var hist = [Int32](repeating: 0, count: 4096)
        if n > 0 {
            for i in 0..<Int(n) {
                hist[Int(src[i])] += 1
            }
        }

        var lowSum: Int32 = 0
        var highSum: Int32 = 0
        for idx in 0..<4096 {
            if idx < 0x15e {
                lowSum += hist[idx]
            } else {
                highSum += hist[idx]
            }
        }

        let pct = (Float(lowSum) / Float(lowSum + highSum)) * 100.0
        let minPeakIdx: Int32 = 80.0 < pct ? 0 : 0x15e

        var bestAvg: Int32 = 0
        var peakIdx: Int32 = 0
        for i in 0..<Int32(0x1000) {
            var sum: Int32 = 0
            var cnt: Int32 = 0
            for j in (i - 2)...(i + 2) {
                if j >= 0 && j < 0x1000 {
                    sum += hist[Int(j)]
                    cnt += 1
                }
            }
            let avg = sum / cnt
            if bestAvg <= avg && minPeakIdx <= i {
                bestAvg = avg
                peakIdx = i
            }
        }

        var i1: Int32 = 0
        var i4: Int32 = 0
        var cumLo: Int32 = 0
        var lowCut: Int32 = 0
        while true {
            var cnt = hist[Int(i4)]
            lowCut = i1
            i1 = i4
            if cnt != 0 {
                lowCut = i4
            }
            while true {
                cumLo += cnt
                if thresh < cumLo {
                    break
                }
                i4 = i1 + 1
                lowCut = i1
                if 0xfff < i4 {
                    break
                }
                if cumLo == 0 {
                    break
                }
                cnt = hist[Int(i4)]
                i1 = i4
            }
            if thresh < cumLo || 0xfff < i4 {
                break
            }
        }

        var j1: Int32 = 0xfff
        var j4: Int32 = 0xfff
        var cumHi: Int32 = 0
        var highCut: Int32 = 0
        while true {
            var cnt = hist[Int(j4)]
            highCut = j1
            j1 = j4
            if cnt != 0 {
                highCut = j4
            }
            while true {
                cumHi += cnt
                if thresh < cumHi {
                    break
                }
                j4 = j1 - 1
                highCut = j1
                if j4 < 0 {
                    break
                }
                if cumHi == 0 {
                    break
                }
                cnt = hist[Int(j4)]
                j1 = j4
            }
            if thresh < cumHi || j4 < 0 {
                break
            }
        }

        let slope1: Float = Float(outMid - outLow) / Float(peakIdx - lowCut)
        let intercept1: Float = (Float(outMid * lowCut) - Float(outLow * peakIdx)) / Float(lowCut - peakIdx)
        let slope2: Float = Float(outHigh - outMid) / Float(highCut - peakIdx)
        let intercept2: Float = (Float(peakIdx * outHigh) - Float(outMid * highCut)) / Float(peakIdx - highCut)

        if n < 1 { return }

        src.withUnsafeBufferPointer { sBuf in
            dst.withUnsafeMutableBufferPointer { dBuf in
                for i in 0..<Int(n) {
                    let v = Int32(sBuf[i])
                    if v < lowCut {
                        dBuf[i] = UInt16(truncatingIfNeeded: outLow)
                    } else if highCut < v {
                        dBuf[i] = UInt16(truncatingIfNeeded: outHigh)
                    } else if v <= peakIdx {
                        var val = truncToI32(Double(Float(v)) * Double(slope1) + Double(intercept1))
                        val = min(max(val, 0), 0xfff)
                        dBuf[i] = UInt16(truncatingIfNeeded: val)
                    } else {
                        var val = truncToI32(Double(Float(v)) * Double(slope2) + Double(intercept2))
                        val = min(max(val, 0), 0xfff)
                        dBuf[i] = UInt16(truncatingIfNeeded: val)
                    }
                }
            }
        }
    }

    /// RVA `0x3ad20` (`FUN_1003ad20`): compute 1% low, 99% high, and histogram-peak concentration percentage.
    package static func fun1003ad20(
        _ img: [UInt16],
        _ width: Int16,
        _ height: Int16,
        _ outLow: inout Int32,
        _ outPct: inout Int32,
        _ outHigh: inout Int32,
        _ scale: Double
    ) {
        let n = Int32(width) * Int32(height)
        let halfWin = truncToI32(60.0 * scale)
        var hist = [Int32](repeating: 0, count: 4096)

        let w = Int32(width)
        let h = Int32(height)
        if h > 0 && w > 0 {
            img.withUnsafeBufferPointer { buf in
                for y in 0..<Int(h) {
                    let row = y * Int(w)
                    for x in 0..<Int(w) {
                        hist[Int(buf[row + x])] += 1
                    }
                }
            }
        }

        outPct = 0
        var bestAvg: Int32 = 0
        for i in 0..<Int32(0x1000) {
            var sum: Int32 = 0
            var cnt: Int32 = 0
            for j in (i - 2)...(i + 2) {
                if j >= 0 && j < 0x1000 {
                    sum += hist[Int(j)]
                    cnt += 1
                }
            }
            let avg = sum / cnt
            if bestAvg <= avg {
                outPct = i
                bestAvg = avg
            }
        }

        outLow = 0
        let totalF = Double(n)
        var cum: Int32 = 0
        for i in 0..<4096 {
            cum += hist[i]
            if 1.0 <= (Double(cum) / totalF) * 100.0 {
                outLow = Int32(i)
                break
            }
        }

        outHigh = 0xfff
        var highVal: Int32 = 0xfff
        var cumHi: Int32 = 0
        for i in stride(from: 0xfff, through: 0, by: -1) {
            cumHi += hist[Int(i)]
            if 1.0 <= (Double(cumHi) / totalF) * 100.0 {
                highVal = Int32(i)
                outHigh = highVal
                break
            }
        }

        let peak = outPct
        let lowCut = outLow
        var left: Int32 = 0
        if halfWin > 0 {
            for k in 0..<halfWin {
                left = peak - k
                if left == lowCut {
                    break
                }
            }
        }

        var right: Int32 = 0
        if halfWin > 0 {
            for k in 0..<halfWin {
                right = k + peak
                if right == highVal {
                    break
                }
            }
        }

        let i5 = peak - halfWin
        if i5 < left {
            right = (halfWin + left + peak) - i5
        }
        if right < halfWin + peak {
            left = i5 - ((halfWin - right) + peak)
        }

        var winSum: Int32 = 0
        if left <= right {
            for idx in left...right {
                if idx >= 0 && idx < 0x1000 {
                    winSum += hist[Int(idx)]
                }
            }
        }
        outPct = (winSum * 100) / n
    }

    /// RVA `0x3b334` (`FUN_1003b334`): resize `src (srcW x srcH)` into `dst (dstW x dstH)`.
    package static func fun1003b334(
        _ src: [UInt16],
        _ srcW: Int16,
        _ srcH: Int16,
        _ dst: inout [UInt16],
        _ dstW: Int16,
        _ dstH: Int16
    ) {
        let sw = Int32(srcW)
        let sh = Int32(srcH)
        let dw = Int32(dstW)
        let dh = Int32(dstH)

        let fx: Float = Float(sw) / Float(dw)
        let fy: Float = Float(sh) / Float(dh)
        let one = 1.0

        if Double(fx) == one && Double(fy) == one && dh > 0 {
            for y in 0..<Int(dh) {
                if dw > 0 {
                    let dRow = y * Int(dw)
                    let sRow = y * Int(sw)
                    for i in 0..<Int(dw) {
                        dst[dRow + i] = src[sRow + i]
                    }
                }
            }
        }

        if Double(fx) > one && Double(fy) > one {
            let u1 = truncToI32(Double(fx) + 0.5)
            let halfXHi = u1 / 2
            let halfXLo = (u1 & 1) == 0 ? halfXHi - 1 : halfXHi

            let u2 = truncToI32(Double(fy) + 0.5)
            let halfYHi = u2 / 2
            let halfYLo = (u2 & 1) == 0 ? halfYHi - 1 : halfYHi

            if dh < 1 { return }
            src.withUnsafeBufferPointer { sBuf in
                dst.withUnsafeMutableBufferPointer { dBuf in
                    for yDst in 0..<dh {
                        if dw > 0 {
                            let cy = truncToI32(Double(Float(yDst) * fy))
                            let y0 = cy - halfYLo
                            let y1 = cy + halfYHi
                            let dRow = Int(yDst) * Int(dw)
                            for xDst in 0..<dw {
                                var cnt: Int32 = 0
                                var sum = 0.0
                                if y0 <= y1 {
                                    let cx = truncToI32(Double(Float(xDst)) * Double(fx))
                                    let x0 = cx - halfXLo
                                    let x1 = cx + halfXHi
                                    for yy in y0...y1 {
                                        if x0 <= x1 {
                                            for xx in x0...x1 {
                                                let val: Double
                                                if xx >= 0 && xx < sw && yy >= 0 && yy < sh {
                                                    cnt += 1
                                                    val = Double(sBuf[Int(yy * sw + xx)])
                                                } else {
                                                    val = 0.0
                                                }
                                                sum += val
                                            }
                                        }
                                    }
                                }
                                dBuf[dRow + Int(xDst)] = UInt16(truncatingIfNeeded: truncToI64(sum / Double(cnt)))
                            }
                        }
                    }
                }
            }
            return
        }

        if dh < 1 { return }
        src.withUnsafeBufferPointer { sBuf in
            dst.withUnsafeMutableBufferPointer { dBuf in
                for yDst in 0..<dh {
                    if dw > 0 {
                        let cy = truncToI32(Double(Float(yDst) * fy))
                        let dRow = Int(yDst) * Int(dw)
                        for xDst in 0..<dw {
                            let cx = truncToI32(Double(Float(xDst)) * Double(fx))
                            let val: UInt16
                            if cx < 0 || sw <= cx || cy < 0 || sh <= cy {
                                let xx = cx < sw ? cx + 1 : cx - 1
                                let yy = cy < sh ? cy + 1 : cy - 1
                                val = sBuf[Int(yy * sw + xx)]
                            } else {
                                val = sBuf[Int(cy * sw + cx)]
                            }
                            dBuf[dRow + Int(xDst)] = UInt16(truncatingIfNeeded: truncToI64(Double(val)))
                        }
                    }
                }
            }
        }
    }

    /// RVA `0x3b978` (`FUN_1003b978`): box mean filter with `kernelSize x kernelSize` window.
    package static func fun1003b978(
        _ src: [UInt16],
        _ width: Int16,
        _ height: Int16,
        _ kernelSize: Int32,
        _ dst: inout [UInt16]
    ) {
        let w = Int32(width)
        let h = Int32(height)
        let n = w * h

        if Double(kernelSize) == 1.0 {
            if n > 0 {
                for i in 0..<Int(n) {
                    dst[i] = src[i]
                }
            }
            return
        }

        let rem = kernelSize % 2
        if rem == 0 {
            if h <= 0 { return }
            let half = kernelSize / 2
            src.withUnsafeBufferPointer { sBuf in
                dst.withUnsafeMutableBufferPointer { dBuf in
                    for y in 0..<h {
                        if w > 0 {
                            let y0 = (y - half) + 1
                            let y1 = y + half
                            let dRow = Int(y) * Int(w)
                            for x in 0..<w {
                                var cnt: Int32 = 0
                                var sum = 0.0
                                if y0 <= y1 {
                                    let x0 = (x - half) + 1
                                    let x1 = x + half
                                    for yy in y0...y1 {
                                        if x0 <= x1 {
                                            for xx in x0...x1 {
                                                if xx >= 0 && xx < w && yy >= 0 && yy < h {
                                                    cnt += 1
                                                    sum += Double(sBuf[Int(yy * w + xx)])
                                                }
                                            }
                                        }
                                    }
                                }
                                dBuf[dRow + Int(x)] = UInt16(truncatingIfNeeded: truncToI64(sum / Double(cnt)))
                            }
                        }
                    }
                }
            }
        } else if rem == 1 && h > 0 {
            let half = kernelSize / 2
            src.withUnsafeBufferPointer { sBuf in
                dst.withUnsafeMutableBufferPointer { dBuf in
                    for y in 0..<h {
                        if w > 0 {
                            let y0 = y - half
                            let y1 = y + half
                            let dRow = Int(y) * Int(w)
                            for x in 0..<w {
                                var cnt: Int32 = 0
                                var sum = 0.0
                                if y0 <= y1 {
                                    let x0 = x - half
                                    let x1 = x + half
                                    for yy in y0...y1 {
                                        if x0 <= x1 {
                                            for xx in x0...x1 {
                                                if xx >= 0 && xx < w && yy >= 0 && yy < h {
                                                    cnt += 1
                                                    sum += Double(sBuf[Int(yy * w + xx)])
                                                }
                                            }
                                        }
                                    }
                                }
                                dBuf[dRow + Int(x)] = UInt16(truncatingIfNeeded: truncToI64(sum / Double(cnt)))
                            }
                        }
                    }
                }
            }
        }
    }

    /// RVA `0x3bd74` (`FUN_1003bd74`): mean absolute 3x3 neighbor difference metric.
    package static func fun1003bd74(_ img: [UInt16], _ width: Int16, _ height: Int16) -> Int32 {
        let w = Int32(width)
        let h = Int32(height)
        var total: Int32 = 0

        if h > 0 {
            img.withUnsafeBufferPointer { buf in
                for y in 0..<h {
                    if w > 0 {
                        let row = y * w
                        for x in 0..<w {
                            var cnt: Int32 = 0
                            var diffSum: Int32 = 0
                            let center = Int32(buf[Int(row + x)])
                            for yy in (y - 1)...(y + 1) {
                                for xx in (x - 1)...(x + 1) {
                                    if xx >= 0 && xx < w && yy >= 0 && yy < h {
                                        cnt += 1
                                        let nb = Int32(buf[Int(yy * w + xx)])
                                        diffSum &+= (nb - center)
                                    }
                                }
                            }
                            let absDiff = diffSum == Int32.min ? Int32.min : abs(diffSum)
                            total += absDiff / (cnt - 1)
                        }
                    }
                }
            }
        }

        return total / (w * h)
    }

    /// RVA `0x397c8` (`FUN_100397c8`): root `kao` candidate evaluation entry point.
    package static func fun100397c8(
        _ img: KaoImage,
        _ templates: KaoTemplates,
        _ numCandidates: Int8,
        _ candidates: inout [KaoCandidate]
    ) -> UInt32 {
        let width = Int32(img.width)
        let height = Int32(img.height)
        let boxW = Int32(img.boxW)
        let boxH = Int32(img.boxH)

        let halfBw = Int16(truncatingIfNeeded: (boxW - 1) / 2)
        let roiX0 = Int32(img.centerX &- halfBw)
        let roiX1 = Int32(img.centerX &+ halfBw)
        let halfBh = Int16(truncatingIfNeeded: (boxH - 1) / 2)
        let roiY0 = Int32(img.centerY &- halfBh)
        let roiY1 = Int32(img.centerY &+ halfBh)

        let pixCount = Int(width) * Int(height)
        var grey = [UInt16](repeating: 0, count: pixCount * 3)
        var buf9 = [UInt16](repeating: 0, count: pixCount)
        var buf10 = [UInt16](repeating: 0, count: pixCount)
        var buf11 = [UInt16](repeating: 0, count: pixCount)

        fun1003a61c(img.data, img.width, img.height, &grey)

        let boxArea = boxW * boxH
        var hist = [Int32](repeating: 0, count: 4096)

        let wF = Double(width)
        let hF = Double(height)
        let wLo = wF * 0.1
        let wHi = wF * 0.9
        let hLo = hF * 0.1
        let hHi = hF * 0.9

        if roiY0 < roiY1 {
            grey.withUnsafeBufferPointer { gBuf in
                for y in roiY0..<roiY1 {
                    if roiX0 < roiX1 {
                        let yF = Double(y)
                        let row = y * width
                        for x in roiX0..<roiX1 {
                            let xF = Double(x)
                            if wLo < xF && xF <= wHi && hLo < yF && yF <= hHi {
                                let val = Int(gBuf[Int(row + x)])
                                hist[val] += 1
                            }
                        }
                    }
                }
            }
        }

        let denom = Double(boxArea)
        var pctLow: Int32 = 0xfff
        var cumLo: Int32 = 0
        for i in 0..<4096 {
            cumLo += hist[i]
            if 1.0 <= (Double(cumLo) / denom) * 100.0 {
                pctLow = Int32(i)
                break
            }
        }

        var pctHigh: Int32 = 0
        var cumHi: Int32 = 0
        for i in stride(from: 0xfff, through: 0, by: -1) {
            cumHi += hist[i]
            if 1.0 <= (Double(cumHi) / denom) * 100.0 {
                pctHigh = Int32(i)
                break
            }
        }

        let range = (pctHigh - pctLow) + 1
        let scale = Double(range) / 700.0

        let nCands = Int(numCandidates)
        if nCands > 0 {
            for idx in 0..<min(nCands, candidates.count) {
                var bestErr: Int32 = 0x7fff_ffff
                var smallFlag: Int32 = 0

                let cx0 = Int32(candidates[idx].x0)
                let cy0 = Int32(candidates[idx].y0)
                let cx1 = Int32(candidates[idx].x1)
                let cy1 = Int32(candidates[idx].y1)
                let cw = Int32(Int16(truncatingIfNeeded: cx1 - cx0 + 1))
                let ch = Int32(Int16(truncatingIfNeeded: cy1 - cy0 + 1))

                let tmpls: [[UInt16]]
                let kernelSize: Int32
                let tw: Int32
                let th: Int32
                if cw < 0x14 && ch < 0x14 {
                    smallFlag = 1
                    tmpls = templates.small
                    kernelSize = 3
                    tw = 10
                    th = 10
                } else {
                    tmpls = templates.large
                    kernelSize = 5
                    tw = 20
                    th = 20
                }

                fun1003a76c(grey, img.width, cx0, cy0, cx1, cy1, &buf9)

                var outLow: Int32 = 0
                var outPct: Int32 = 0
                var outHigh: Int32 = 0
                fun1003ad20(buf9, Int16(truncatingIfNeeded: cw), Int16(truncatingIfNeeded: ch), &outLow, &outPct, &outHigh, scale)
                let diffScore = fun1003bd74(buf9, Int16(truncatingIfNeeded: cw), Int16(truncatingIfNeeded: ch))

                let finalScore: UInt16
                if outPct > 8 && outPct < 0x53 && diffScore > 10 && diffScore < 0x37 {
                    for iter in Int32(0)...Int32(1) {
                        let iterF = Double(iter)
                        let dx = truncToI32((Double(cw) * 0.2) * iterF)
                        let dy = truncToI32((0.2 * Double(ch)) * iterF)

                        fun1003a76c(grey, img.width, cx0 + dx, cy0 + dy, cx1 - dx, cy1 - dy, &buf9)

                        let cropW = Int16(truncatingIfNeeded: cw - dx * 2)
                        let cropH = Int16(truncatingIfNeeded: ch - dy * 2)
                        let tw16 = Int16(truncatingIfNeeded: tw)
                        let th16 = Int16(truncatingIfNeeded: th)
                        fun1003b334(buf9, cropW, cropH, &buf10, tw16, th16)
                        fun1003b978(buf10, tw16, th16, kernelSize, &buf11)
                        fun1003a864(buf11, tw16, th16, 0x164, 0x28a, 0x30b, &buf10)

                        let e0 = fun1003a540(buf10, tmpls[0], tw16, th16)
                        let e1 = fun1003a540(buf10, tmpls[1], tw16, th16)
                        let e2 = fun1003a540(buf10, tmpls[2], tw16, th16)
                        let e3 = fun1003a540(buf10, tmpls[3], tw16, th16)

                        var m = bestErr
                        if e0 < m { m = e0 }
                        if e1 < m { m = e1 }
                        if e2 < m { m = e2 }
                        if e3 < m { m = e3 }
                        bestErr = m
                    }

                    if smallFlag == 1 {
                        bestErr = truncToI32(Double(bestErr) * 1.21)
                    }

                    if bestErr < 0 {
                        finalScore = 0x14
                        candidates[idx].score = finalScore
                    } else if bestErr < 0x1388 {
                        finalScore = 0x64
                        candidates[idx].score = finalScore
                    } else if bestErr < 0x2710 {
                        finalScore = UInt16(truncatingIfNeeded: truncToI64(Double(bestErr) * -0.012 + 160.0))
                        candidates[idx].score = finalScore
                    } else if bestErr < 0x55f0 {
                        let v = Double(bestErr) * -0.00167 + 56.7
                        if v < 20.0 {
                            finalScore = 0x14
                            candidates[idx].score = finalScore
                        } else {
                            finalScore = UInt16(truncatingIfNeeded: truncToI64(v))
                            candidates[idx].score = finalScore
                        }
                    } else {
                        finalScore = 0x14
                        candidates[idx].score = finalScore
                    }
                } else if outPct >= 0x53 || diffScore >= 0x37 {
                    finalScore = 4
                    candidates[idx].score = finalScore
                } else if outPct <= 8 || diffScore <= 10 {
                    finalScore = 1
                    candidates[idx].score = finalScore
                } else {
                    finalScore = candidates[idx].score
                }

                if finalScore == 10 {
                    break
                }
            }
        }

        return 0
    }

    /// Convenience wrapper accepting raw dictionary bytes directly.
    /// Returns `0` on success, or `0x11` if `dict` is shorter than `KaoTemplates.minDictBytes`.
    package static func fun100397c8FromDict(
        _ img: KaoImage,
        _ dict: [UInt8],
        _ numCandidates: Int8,
        _ candidates: inout [KaoCandidate]
    ) -> UInt32 {
        guard let templates = KaoTemplates.fromDictBytes(dict) else {
            return 0x11
        }
        return fun100397c8(img, templates, numCandidates, &candidates)
    }
}
