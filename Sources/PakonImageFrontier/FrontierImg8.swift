import Foundation

/// The face detector's 8-bit input (`img8.rs`).
package enum FrontierImg8 {
    package static let white: [Double] = [130.0, 350.0, 423.0]

    package static func arg4(pix: [FrontierPx]) throws -> (Double, Int64) {
        var h = [Int64](repeating: 0, count: 4096 * 3)
        for p in pix {
            for c in 0..<3 {
                let v = p[c]
                guard (0..<4096).contains(v) else {
                    throw FrontierError.invalidData("lattice code \(v) outside 0..4095")
                }
                h[Int(v) * 3 + c] += 1
            }
        }
        let tot = 3 * Int64(pix.count)
        let thrD = (Double(tot) / 100.0 + 0.5).rounded(.towardZero)
        let thr = Int64(thrD)
        var s: Int64 = 0
        var acc: Int64 = 0
        for lv in stride(from: 4095, through: 0, by: -1) {
            let base = lv * 3
            for c in 0..<3 {
                let cnt = h[base + c]
                s += cnt
                acc += Int64(lv) * cnt
            }
            if s >= thr { break }
        }
        if thr == 0 { return (0.0, 0) }
        guard acc < (Int64(1) << 53) else {
            throw FrontierError.invalidData("arg4 sum too large")
        }
        return ((Double(acc) / Double(thr)).rounded(.towardZero), thr)
    }

    package static func conv(img: [UInt16], white: [Double], a4: Double, lut: [UInt8]) throws -> [UInt8] {
        guard white.count >= 3 else {
            throw FrontierError.invalidDimensions("white must have 3 channels")
        }
        guard lut.count == 4096 else {
            throw FrontierError.invalidData("conv LUT must be 4096 bytes")
        }
        guard img.count % 3 == 0 else {
            throw FrontierError.invalidDimensions("image is not (..., 3)")
        }
        var out = [UInt8](repeating: 0, count: img.count)
        img.withUnsafeBufferPointer { imgBuf in
            lut.withUnsafeBufferPointer { lutBuf in
                out.withUnsafeMutableBufferPointer { outBuf in
                    for i in 0..<imgBuf.count {
                        let t = (Double(imgBuf[i]) - white[i % 3]) * 10.0 / 6.0
                        let diff = a4 - t
                        let v: Double
                        if diff < 0.0 {
                            v = 0.0
                        } else if diff > 4095.0 {
                            v = 4095.0
                        } else {
                            v = diff
                        }
                        let idx = v.isFinite ? Int(v.rounded(.towardZero)) : 0
                        outBuf[i] = lutBuf[idx]
                    }
                }
            }
        }
        return out
    }

    package static func makeImg8(post: FrontierPost, lut: [UInt8]) throws -> [UInt8] {
        let (px, _, _) = try FrontierUoComp.postLattice(post)
        let (a4, _) = try arg4(pix: px)
        return try conv(img: post.img, white: white, a4: a4, lut: lut)
    }
}
