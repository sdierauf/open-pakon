import Foundation

/// The face detector's input (`detector_input.rs`).
package enum FrontierDetectorInput {
    package static let short: Int64 = 384
    package static let cubicA: Double = -0.75

    package struct Nodes: Equatable, Sendable {
        package var nodes: [[FrontierPyramid.Grey]]
        package var rgb: [UInt8]
        package var oh: Int
        package var ow: Int
        package var y: FrontierPyramid.Grey

        package init(nodes: [[FrontierPyramid.Grey]], rgb: [UInt8], oh: Int, ow: Int, y: FrontierPyramid.Grey) {
            self.nodes = nodes
            self.rgb = rgb
            self.oh = oh
            self.ow = ow
            self.y = y
        }
    }

    /// `detector_input.kernel_lut()`: 16384 values (4096 on [0, 1), 4096 on [1, 2), 8192 zeros)
    package static func kernelLut() -> [Double] {
        let a = cubicA
        var v = [Double](repeating: 0.0, count: 16384)
        for k in 0..<4096 {
            let t = Double(k) / 4096.0
            v[k] = (a + 2.0) * t * t * t - (a + 3.0) * t * t + 1.0
        }
        for k in 0..<4096 {
            let u = 1.0 + Double(k) / 4096.0
            v[4096 + k] = a * u * u * u - 5.0 * a * u * u + 8.0 * a * u - 4.0 * a
        }
        return v
    }

    private static func toI16(_ x: Double) throws -> Int16 {
        guard x.isFinite && !(x < -32768.0) && x < 32768.0 else {
            throw FrontierError.invalidData("\(x) outside int16")
        }
        return Int16(x.rounded(.towardZero))
    }

    /// `detector_input.resize_tables(n, sc) -> (Q10 weights flat (n * 4), source index (n))` as `Int16`
    package static func resizeTables(n: Int, sc: Double) throws -> (weights: [Int16], indices: [Int16]) {
        guard n >= 0 else {
            throw FrontierError.invalidDimensions("negative resize table length \(n)")
        }
        let lut = kernelLut()
        var w = [Int16](repeating: 0, count: n * 4)
        var ix = [Int16](repeating: 0, count: n)
        for j in 0..<n {
            let pos = Double(j) * (1.0 / sc) + (1.0 - sc) / (sc + sc)
            let fl = pos.rounded(.down)
            let fr = pos - fl
            let d0 = 1.0 + fr
            let d1 = 0.0 + fr
            let d2 = 1.0 - fr
            let d3 = 2.0 - fr
            let ds = (d0, d1, d2, d3)
            let idx0 = (ds.0 * 4096.0).rounded(.towardZero)
            let idx1 = (ds.1 * 4096.0).rounded(.towardZero)
            let idx2 = (ds.2 * 4096.0).rounded(.towardZero)
            let idx3 = (ds.3 * 4096.0).rounded(.towardZero)
            let idxs = [idx0, idx1, idx2, idx3]
            var l = [0.0, 0.0, 0.0, 0.0]
            for k in 0..<4 {
                let i = idxs[k]
                guard i.isFinite && !(i < 0.0) && i < 16384.0 else {
                    throw FrontierError.invalidData("kernel index \(i) outside the LUT")
                }
                l[k] = lut[Int(i)]
            }
            var s = ((0.0 + l[0]) + l[1]) + l[2]
            s += l[3]
            if s == 0.0 {
                s = 1.0
            }
            let base = j * 4
            for k in 0..<4 {
                w[base + k] = try toI16((l[k] / s * 1024.0).rounded(.towardZero))
            }
            ix[j] = try toI16(fl)
        }
        return (w, ix)
    }

    /// `detector_input.working_size(h, w) -> (outh, outw, scale)`
    package static func workingSize(h: Int, w: Int) throws -> (oh: Int, ow: Int, scale: Double) {
        let sh = min(h, w)
        guard sh > 0 else {
            throw FrontierError.invalidDimensions("empty image")
        }
        let sc = Double(short) / Double(sh)
        let oh: Int
        if h > w {
            let v = Double(short) * Double(h) / Double(sh)
            guard v.isFinite && v >= 0.0 else {
                throw FrontierError.invalidDimensions("invalid oh")
            }
            oh = Int(v.rounded(.towardZero))
        } else {
            oh = Int(short)
        }
        let ow: Int
        if w > h {
            let v = Double(short) * Double(w) / Double(sh)
            guard v.isFinite && v >= 0.0 else {
                throw FrontierError.invalidDimensions("invalid ow")
            }
            ow = Int(v.rounded(.towardZero))
        } else {
            ow = Int(short)
        }
        return (oh, ow, sc)
    }

    /// `detector_input.nodes_from_img8(img8 (h, w, 3) u8)`
    package static func nodesFromImg8(img8: [UInt8], w: Int, h: Int) throws -> Nodes {
        let (oh, ow, sc) = try workingSize(h: h, w: w)
        let (wt, ix) = try resizeTables(n: max(oh, ow), sc: sc)
        let rgb = try FrontierPyramid.resizeRgb(src: img8, w: w, h: h, wt: wt, idx: ix, outw: ow, outh: oh)
        let y = try FrontierPyramid.luma(rgb: rgb, w: ow, h: oh, cols: ow & ~1)
        let nodes = try FrontierPyramid.nodesFromLuma(y, nlev: 6)
        return Nodes(nodes: nodes, rgb: rgb, oh: oh, ow: ow, y: y)
    }
}
