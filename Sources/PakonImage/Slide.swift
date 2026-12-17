import Foundation

public struct SlidePath {
    public let posMatrix: Matrix3x10
    public let lut: [Float]
    public let link: ICCLink
    public let romm: Table3D

    public static func load(posMatrix: Matrix3x10, profilesDir: URL) throws -> SlidePath {
        let link = try ICCLink.read(url: profilesDir.appendingPathComponent("ColRevLut1.pf"))
        let rommData = try PakonImageResources.loadData("romm.srgb52.u8")
        let romm = try Table3D.fromU8(n: 52, bytes: rommData)
        return SlidePath(posMatrix: posMatrix, lut: Colour.cachedC41Lut, link: link, romm: romm)
    }
}

public enum Slide {
    public static let defaultFlare: Float = 0.5

    public static func findSlideGaps(rgb: ImageU16, minRows: Int = 80, k: Double = 3.0) -> [(Int, Int)] {
        let cols = rgb.cols
        let rows = rgb.rows
        let c0 = cols / 8
        let c1 = cols - cols / 8
        let xCols = stride(from: c0, to: c1, by: 5).map { $0 }
        guard rows > 0, !xCols.isEmpty else { return [] }

        var p95 = [Float](repeating: 0, count: rows)
        var lum = [Float](repeating: 0, count: xCols.count)
        for y in 0..<rows {
            let rowOff = y * cols * 3
            for (idx, x) in xCols.enumerated() {
                let p = rowOff + 3 * x
                lum[idx] = Stats.mean3(Float(rgb.data[p]), Float(rgb.data[p + 1]), Float(rgb.data[p + 2])) - rawBlack
            }
            var copy = lum
            p95[y] = Stats.percentile(&copy, 95.0)
        }
        var p95Copy = p95
        let p1 = Double(Stats.percentile(&p95Copy, 1.0))
        let thr = Float(k * max(p1, 1.0))
        let dark = p95.map { $0 < thr }
        var out: [(Int, Int)] = []
        var i = 0
        while i < dark.count {
            if dark[i] {
                let a = i
                while i < dark.count && dark[i] { i += 1 }
                if i - a >= minRows {
                    out.append((a, i - 1))
                }
            } else {
                i += 1
            }
        }
        return out
    }

    public static func measureSlideFlare(rgb: ImageU16, strength: Float = defaultFlare, gaps: [(Int, Int)]? = nil) -> [Float] {
        let usedGaps = gaps ?? findSlideGaps(rgb: rgb, minRows: 80, k: 3.0)
        if strength <= 0.0 || usedGaps.isEmpty {
            return [0, 0, 0]
        }
        let cols = rgb.cols
        let c0 = cols / 8
        let c1 = cols - cols / 8
        var ch: [[Float]] = [[], [], []]
        for (a, b) in usedGaps {
            for r in a...b {
                let rowOff = r * cols * 3
                var x = c0
                while x < c1 {
                    let p = rowOff + 3 * x
                    ch[0].append(Float(rgb.data[p]))
                    ch[1].append(Float(rgb.data[p + 1]))
                    ch[2].append(Float(rgb.data[p + 2]))
                    x += 4
                }
            }
        }
        let floorVal = Float(64000.0 * pow(10.0, -3.5))
        let capVal = Float(64000.0 * pow(10.0, -2.0))
        return (0..<3).map { c in
            let level = min(Stats.median(&ch[c]) - rawBlack, capVal)
            return strength * max(level - floorVal, 0.0)
        }
    }

    public static func renderSlide(rgb: ImageU16, slidePath sp: SlidePath, flare: [Float]? = nil) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        var out = ImageU16(rows: h, cols: w, channels: 3)
        let f0 = flare?[0] ?? 0, f1 = flare?[1] ?? 0, f2 = flare?[2] ?? 0
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w * 3
                for x in 0..<w {
                    let p = off + 3 * x
                    let px = (Float(rgb.data[p]) - f0, Float(rgb.data[p + 1]) - f1, Float(rgb.data[p + 2]) - f2)
                    let cmy = Colour.rpd(px, sp.posMatrix, sp.lut, exact: true)
                    let rommIn = sp.link.apply((cmy.0 / 4095.0, cmy.1 / 4095.0, cmy.2 / 4095.0))
                    let srgb = sp.romm.lookup(rommIn.0, rommIn.1, rommIn.2)
                    dst[p] = Colour.toU16(srgb.0)
                    dst[p + 1] = Colour.toU16(srgb.1)
                    dst[p + 2] = Colour.toU16(srgb.2)
                }
            }
        }
        return out
    }

    public static func renderSlideAdjusted(rgb: ImageU16, slidePath sp: SlidePath, flare: [Float]? = nil, adj: Adjust, table: Table3D) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        let f0 = flare?[0] ?? 0, f1 = flare?[1] ?? 0, f2 = flare?[2] ?? 0
        var romm = ImageF32(rows: h, cols: w, channels: 3)
        romm.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w * 3
                for x in 0..<w {
                    let p = off + 3 * x
                    let px = (Float(rgb.data[p]) - f0, Float(rgb.data[p + 1]) - f1, Float(rgb.data[p + 2]) - f2)
                    let cmy = Colour.rpd(px, sp.posMatrix, sp.lut, exact: true)
                    let r = sp.link.apply((cmy.0 / 4095.0, cmy.1 / 4095.0, cmy.2 / 4095.0))
                    dst[p] = r.0 * 4095.0
                    dst[p + 1] = r.1 * 4095.0
                    dst[p + 2] = r.2 * 4095.0
                }
            }
        }
        ICC.adjust12bit(&romm, adj: adj)
        var out = ImageU16(rows: h, cols: w, channels: 3)
        out.data.withUnsafeMutableBufferPointer { dst in
            parallelRows(h) { y in
                let off = y * w * 3
                for x in 0..<w {
                    let p = off + 3 * x
                    let srgb = table.lookup(romm.data[p] / 4095.0, romm.data[p + 1] / 4095.0, romm.data[p + 2] / 4095.0)
                    dst[p] = Colour.toU16(srgb.0)
                    dst[p + 1] = Colour.toU16(srgb.1)
                    dst[p + 2] = Colour.toU16(srgb.2)
                }
            }
        }
        return out
    }
}
