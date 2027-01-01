import Foundation

/// The face detector's pre-stage (`skin.rs`).
package enum FrontierSkin {
    package struct Mask: Equatable, Sendable {
        package var m: [UInt8]
        package var rows: Int
        package var cols: Int

        package init(m: [UInt8], rows: Int, cols: Int) {
            self.m = m
            self.rows = rows
            self.cols = cols
        }
    }

    /// `skin.step_of(w, h)`: trunc(min(w, h) / 60.0), at least 1
    package static func stepOf(w: Int, h: Int) -> Int {
        let q = Double(min(w, h)) / 60.0
        let v = q.isFinite && q >= 0.0 ? Int(q.rounded(.towardZero)) : 0
        return max(v, 1)
    }

    /// `skin.skin_mask(img8 (h, w, 3), flag, step)`
    package static func skinMask(img8: [UInt8], w: Int, h: Int, flag: Int64, step: Int? = nil) throws -> Mask {
        guard w >= 0 && h >= 0 && img8.count == w * h * 3 else {
            throw FrontierError.invalidDimensions("img8 size")
        }
        let st = step ?? stepOf(w: w, h: h)
        guard st > 0 else {
            throw FrontierError.invalidDimensions("step 0")
        }
        let rows = h == 0 ? 0 : (h - 1) / st
        let cols = w == 0 ? 0 : (w - 1) / st
        let (loRg, hiRg, loGb, hiGb): (Int32, Int32, Int32, Int32) =
            flag == 1 ? (-20, 120, 0, 80) : (0, 100, -55, 46)
        var m = [UInt8](repeating: 0, count: rows * cols)
        img8.withUnsafeBufferPointer { src in
            m.withUnsafeMutableBufferPointer { dst in
                for j in 0..<rows {
                    let rowBase = j * st * w
                    let dstRow = j * cols
                    for i in 0..<cols {
                        let o = (rowBase + i * st) * 3
                        let r = Int32(src[o])
                        let g = Int32(src[o + 1])
                        let b = Int32(src[o + 2])
                        let rg = r - g
                        let gb = g - b
                        dst[dstRow + i] = (rg > loRg && rg < hiRg && gb > loGb && gb < hiGb) ? 1 : 0
                    }
                }
            }
        }
        return Mask(m: m, rows: rows, cols: cols)
    }

    private static func rank(_ a: Mask, r: Int, isMax: Bool) -> Mask {
        let rows = a.rows
        let cols = a.cols
        var hz = [UInt8](repeating: 0, count: rows * cols)
        var out = [UInt8](repeating: 0, count: rows * cols)
        if rows == 0 || cols == 0 {
            return Mask(m: out, rows: rows, cols: cols)
        }
        a.m.withUnsafeBufferPointer { src in
            hz.withUnsafeMutableBufferPointer { hzBuf in
                for j in 0..<rows {
                    let rowOff = j * cols
                    for i in 0..<cols {
                        let x0 = min(i > r ? i - r : 0, cols - 1)
                        var v = src[rowOff + x0]
                        if r >= 1 {
                            for d in 1...(2 * r) {
                                let id = i + d
                                let x = min(id > r ? id - r : 0, cols - 1)
                                let c = src[rowOff + x]
                                v = isMax ? max(v, c) : min(v, c)
                            }
                        }
                        hzBuf[rowOff + i] = v
                    }
                }
                out.withUnsafeMutableBufferPointer { outBuf in
                    for j in 0..<rows {
                        let y0 = min(j > r ? j - r : 0, rows - 1)
                        for i in 0..<cols {
                            var v = hzBuf[y0 * cols + i]
                            if r >= 1 {
                                for d in 1...(2 * r) {
                                    let jd = j + d
                                    let y = min(jd > r ? jd - r : 0, rows - 1)
                                    let c = hzBuf[y * cols + i]
                                    v = isMax ? max(v, c) : min(v, c)
                                }
                            }
                            outBuf[j * cols + i] = v
                        }
                    }
                }
            }
        }
        return Mask(m: out, rows: rows, cols: cols)
    }

    package static func erode(_ m: Mask, mode: Int) -> Mask {
        rank(m, r: mode, isMax: false)
    }

    package static func dilate(_ m: Mask, mode: Int) -> Mask {
        rank(m, r: mode, isMax: true)
    }

    package static func prestage(img8: [UInt8], w: Int, h: Int, flag: Int64) throws -> (Mask, Mask, Mask) {
        let m0 = try skinMask(img8: img8, w: w, h: h, flag: flag, step: nil)
        guard m0.rows > 0 && m0.cols > 0 else {
            throw FrontierError.invalidDimensions("empty skin mask grid (np.pad raises)")
        }
        let m1 = erode(m0, mode: 2)
        let m2 = dilate(m1, mode: 8)
        return (m0, m1, m2)
    }
}
