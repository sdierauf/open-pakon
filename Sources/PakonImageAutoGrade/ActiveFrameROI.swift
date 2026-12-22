import Foundation
import PakonImageCore
import PakonImageContracts

extension AutoGrade {
    /// Active image rectangle in pixel coordinates `[x0, x1) × [y0, y1)`, excluding detected
    /// letterbox bars, film rebates, or scanner borders while defaulting to a classic 6% inset
    /// on borderless frames.
    public struct ActiveROI: Equatable, Sendable {
        public let x0: Int
        public let x1: Int
        public let y0: Int
        public let y1: Int

        public init(x0: Int, x1: Int, y0: Int, y1: Int) {
            self.x0 = x0
            self.x1 = x1
            self.y0 = y0
            self.y1 = y1
        }
    }

    public static func detectActiveROI(
        image: ImageU8,
        defaultInsetFraction: Double = 0.06,
        maxTrimFraction: Double = 0.22
    ) -> ActiveROI {
        let rows = image.rows
        let cols = image.cols
        let ch = image.channels
        guard rows > 0, cols > 0, ch > 0, image.data.count >= rows * cols * ch else {
            return ActiveROI(x0: 0, x1: max(1, cols), y0: 0, y1: max(1, rows))
        }

        let defFrac = min(max(defaultInsetFraction, 0.0), 0.45)
        let maxFrac = min(max(maxTrimFraction, 0.0), 0.45)
        let defX = min(cols / 4, Int((Double(cols) * defFrac).rounded()))
        let defY = min(rows / 4, Int((Double(rows) * defFrac).rounded()))
        let maxTrimX = min(cols / 4, Int((Double(cols) * maxFrac).rounded()))
        let maxTrimY = min(rows / 4, Int((Double(rows) * maxFrac).rounded()))
        let startX = Int((Double(cols) * 0.02).rounded())
        let startY = Int((Double(rows) * 0.02).rounded())

        let rowStride = cols * ch

        return image.data.withUnsafeBufferPointer { buf -> ActiveROI in
            guard let ptr = buf.baseAddress else {
                return ActiveROI(x0: 0, x1: max(1, cols), y0: 0, y1: max(1, rows))
            }

            @inline(__always)
            func lumaAt(_ offset: Int) -> Double {
                if ch >= 3 {
                    let r = Int(ptr[offset])
                    let g = Int(ptr[offset + 1])
                    let b = Int(ptr[offset + 2])
                    return Double((54 * r + 183 * g + 19 * b) >> 8)
                }
                return Double(ptr[offset])
            }

            @inline(__always)
            func isBorderRow(_ y: Int) -> Bool {
                let sampleCount = min(64, cols)
                let base = y * rowStride
                var sum = 0.0
                var sumSq = 0.0
                if sampleCount <= 1 {
                    let v = lumaAt(base)
                    sum = v
                    sumSq = v * v
                } else {
                    let span = Double(cols - 1)
                    let denom = Double(sampleCount - 1)
                    for i in 0..<sampleCount {
                        let x = Int((Double(i) * span / denom).rounded())
                        let v = lumaAt(base + x * ch)
                        sum += v
                        sumSq += v * v
                    }
                }
                let n = Double(sampleCount)
                let mean = sum / n
                let variance = max(0.0, sumSq / n - mean * mean)
                let stdDev = variance.squareRoot()
                return stdDev < 7.0 && (mean < 16.0 || mean > 242.0)
            }

            @inline(__always)
            func isBorderCol(_ x: Int) -> Bool {
                let sampleCount = min(64, rows)
                let xOff = x * ch
                var sum = 0.0
                var sumSq = 0.0
                if sampleCount <= 1 {
                    let v = lumaAt(xOff)
                    sum = v
                    sumSq = v * v
                } else {
                    let span = Double(rows - 1)
                    let denom = Double(sampleCount - 1)
                    for i in 0..<sampleCount {
                        let y = Int((Double(i) * span / denom).rounded())
                        let v = lumaAt(y * rowStride + xOff)
                        sum += v
                        sumSq += v * v
                    }
                }
                let n = Double(sampleCount)
                let mean = sum / n
                let variance = max(0.0, sumSq / n - mean * mean)
                let stdDev = variance.squareRoot()
                return stdDev < 7.0 && (mean < 16.0 || mean > 242.0)
            }

            // Scan top inward
            var topBorderSeenPastDef = false
            var topLastBorder = -1
            var topNonBorderRun = 0
            if startY <= maxTrimY {
                for y in startY...maxTrimY {
                    if isBorderRow(y) {
                        topLastBorder = y
                        topNonBorderRun = 0
                        if y >= defY { topBorderSeenPastDef = true }
                    } else {
                        topNonBorderRun += 1
                        if topNonBorderRun >= 2 { break }
                    }
                }
            }

            // Scan bottom inward
            var botBorderSeenPastDef = false
            var botLastBorder = rows
            var botNonBorderRun = 0
            let botStart = rows - 1 - startY
            let botLimit = rows - 1 - maxTrimY
            let botDefLine = rows - defY
            if botStart >= botLimit {
                var y = botStart
                while y >= botLimit {
                    if isBorderRow(y) {
                        botLastBorder = y
                        botNonBorderRun = 0
                        if y < botDefLine { botBorderSeenPastDef = true }
                    } else {
                        botNonBorderRun += 1
                        if botNonBorderRun >= 2 { break }
                    }
                    y -= 1
                }
            }

            // Scan left inward
            var leftBorderSeenPastDef = false
            var leftLastBorder = -1
            var leftNonBorderRun = 0
            if startX <= maxTrimX {
                for x in startX...maxTrimX {
                    if isBorderCol(x) {
                        leftLastBorder = x
                        leftNonBorderRun = 0
                        if x >= defX { leftBorderSeenPastDef = true }
                    } else {
                        leftNonBorderRun += 1
                        if leftNonBorderRun >= 2 { break }
                    }
                }
            }

            // Scan right inward
            var rightBorderSeenPastDef = false
            var rightLastBorder = cols
            var rightNonBorderRun = 0
            let rightStart = cols - 1 - startX
            let rightLimit = cols - 1 - maxTrimX
            let rightDefLine = cols - defX
            if rightStart >= rightLimit {
                var x = rightStart
                while x >= rightLimit {
                    if isBorderCol(x) {
                        rightLastBorder = x
                        rightNonBorderRun = 0
                        if x < rightDefLine { rightBorderSeenPastDef = true }
                    } else {
                        rightNonBorderRun += 1
                        if rightNonBorderRun >= 2 { break }
                    }
                    x -= 1
                }
            }

            var y0 = topBorderSeenPastDef ? max(defY, topLastBorder + 1 + 2) : defY
            var y1 = botBorderSeenPastDef ? min(rows - defY, botLastBorder - 2) : (rows - defY)
            var x0 = leftBorderSeenPastDef ? max(defX, leftLastBorder + 1 + 2) : defX
            var x1 = rightBorderSeenPastDef ? min(cols - defX, rightLastBorder - 2) : (cols - defX)

            // Guarantee each side trim does not exceed maxTrim (active span >= 56% for default 0.22).
            y0 = min(max(0, y0), maxTrimY)
            y1 = max(min(rows, y1), rows - maxTrimY)
            x0 = min(max(0, x0), maxTrimX)
            x1 = max(min(cols, x1), cols - maxTrimX)

            if y1 <= y0 {
                y0 = 0
                y1 = rows
            }
            if x1 <= x0 {
                x0 = 0
                x1 = cols
            }

            return ActiveROI(x0: x0, x1: x1, y0: y0, y1: y1)
        }
    }
}
