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

    /// Precomputed 65,536-entry exact-density LUT for every UInt16 value 0...65535.
    private static let densityExactU16Lut: [Float] = (0..<65536).map { Colour.densityExact(Float($0)) }

    @inline(__always)
    private static func densityExactFast(_ raw: UInt16, flare: Float, lutPtr: UnsafePointer<Float>) -> Float {
        if flare == 0 {
            return lutPtr[Int(raw)]
        }
        let v = Float(raw) - flare
        if v <= 301.0 { return lutPtr[0] }
        if v < 400.0 { return Colour.densityExact(v) }
        let idx = min(Int(v), 65534)
        let frac = v - Float(idx)
        return lutPtr[idx] + frac * (lutPtr[idx + 1] - lutPtr[idx])
    }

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
        if h == 0 || w == 0 { return ImageU16(rows: h, cols: w, channels: 3) }
        let f0 = flare?[0] ?? 0, f1 = flare?[1] ?? 0, f2 = flare?[2] ?? 0
        let fm = Colour.FastMatrix3x10(sp.posMatrix)
        let n3 = h * w * 3
        let clutN = sp.link.clut.n
        let rommN = sp.romm.n
        let inpNm1 = (sp.link.inp[0].count - 1, sp.link.inp[1].count - 1, sp.link.inp[2].count - 1)
        let outNm1 = (sp.link.outp[0].count - 1, sp.link.outp[1].count - 1, sp.link.outp[2].count - 1)
        let inv4095: Float = 1.0 / 4095.0

        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            rgb.data.withUnsafeBufferPointer { srcBuf in
                densityExactU16Lut.withUnsafeBufferPointer { dLutBuf in
                    sp.link.inp[0].withUnsafeBufferPointer { in0B in
                        sp.link.inp[1].withUnsafeBufferPointer { in1B in
                            sp.link.inp[2].withUnsafeBufferPointer { in2B in
                                sp.link.clut.data4.withUnsafeBufferPointer { clutBuf in
                                    sp.link.outp[0].withUnsafeBufferPointer { out0B in
                                        sp.link.outp[1].withUnsafeBufferPointer { out1B in
                                            sp.link.outp[2].withUnsafeBufferPointer { out2B in
                                                sp.romm.data4.withUnsafeBufferPointer { rommBuf in
                                                    guard let src = srcBuf.baseAddress,
                                                          let dLut = dLutBuf.baseAddress,
                                                          let in0 = in0B.baseAddress, let in1 = in1B.baseAddress, let in2 = in2B.baseAddress,
                                                          let clutPtr = clutBuf.baseAddress,
                                                          let out0 = out0B.baseAddress, let out1 = out1B.baseAddress, let out2 = out2B.baseAddress,
                                                          let rommPtr = rommBuf.baseAddress,
                                                          let dst = dstBuf.baseAddress else { return }
                                                    parallelRows(h) { y in
                                                        let off = y * w * 3
                                                        for x in 0..<w {
                                                            let p = off + 3 * x
                                                            let d0 = densityExactFast(src[p], flare: f0, lutPtr: dLut)
                                                            let d1 = densityExactFast(src[p + 1], flare: f1, lutPtr: dLut)
                                                            let d2 = densityExactFast(src[p + 2], flare: f2, lutPtr: dLut)
                                                            let cmy = fm.eval(d0, d1, d2)
                                                            let i0 = ICCLink.interpPtr(cmy.0 * inv4095, in0, inpNm1.0)
                                                            let i1 = ICCLink.interpPtr(cmy.1 * inv4095, in1, inpNm1.1)
                                                            let i2 = ICCLink.interpPtr(cmy.2 * inv4095, in2, inpNm1.2)
                                                            let m = Table3D.lookup4(ptr: clutPtr, n: clutN, i0, i1, i2)
                                                            let r0 = ICCLink.interpPtr(m.0, out0, outNm1.0)
                                                            let r1 = ICCLink.interpPtr(m.1, out1, outNm1.1)
                                                            let r2 = ICCLink.interpPtr(m.2, out2, outNm1.2)
                                                            let srgb = Table3D.lookup4(ptr: rommPtr, n: rommN, r0, r1, r2)
                                                            dst[p] = Colour.toU16(srgb.0)
                                                            dst[p + 1] = Colour.toU16(srgb.1)
                                                            dst[p + 2] = Colour.toU16(srgb.2)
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
                }
            }
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }

    public static func renderSlideAdjusted(rgb: ImageU16, slidePath sp: SlidePath, flare: [Float]? = nil, adj: Adjust, table: Table3D) -> ImageU16 {
        let h = rgb.rows
        let w = rgb.cols
        if h == 0 || w == 0 { return ImageU16(rows: h, cols: w, channels: 3) }
        let f0 = flare?[0] ?? 0, f1 = flare?[1] ?? 0, f2 = flare?[2] ?? 0
        let fm = Colour.FastMatrix3x10(sp.posMatrix)
        let n3 = h * w * 3
        let clutN = sp.link.clut.n
        let tblN = table.n
        let inpNm1 = (sp.link.inp[0].count - 1, sp.link.inp[1].count - 1, sp.link.inp[2].count - 1)
        let outNm1 = (sp.link.outp[0].count - 1, sp.link.outp[1].count - 1, sp.link.outp[2].count - 1)
        let inv4095: Float = 1.0 / 4095.0

        let rommData = [Float](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            rgb.data.withUnsafeBufferPointer { srcBuf in
                densityExactU16Lut.withUnsafeBufferPointer { dLutBuf in
                    sp.link.inp[0].withUnsafeBufferPointer { in0B in
                        sp.link.inp[1].withUnsafeBufferPointer { in1B in
                            sp.link.inp[2].withUnsafeBufferPointer { in2B in
                                sp.link.clut.data4.withUnsafeBufferPointer { clutBuf in
                                    sp.link.outp[0].withUnsafeBufferPointer { out0B in
                                        sp.link.outp[1].withUnsafeBufferPointer { out1B in
                                            sp.link.outp[2].withUnsafeBufferPointer { out2B in
                                                guard let src = srcBuf.baseAddress,
                                                      let dLut = dLutBuf.baseAddress,
                                                      let in0 = in0B.baseAddress, let in1 = in1B.baseAddress, let in2 = in2B.baseAddress,
                                                      let clutPtr = clutBuf.baseAddress,
                                                      let out0 = out0B.baseAddress, let out1 = out1B.baseAddress, let out2 = out2B.baseAddress,
                                                      let dst = dstBuf.baseAddress else { return }
                                                parallelRows(h) { y in
                                                    let off = y * w * 3
                                                    for x in 0..<w {
                                                        let p = off + 3 * x
                                                        let d0 = densityExactFast(src[p], flare: f0, lutPtr: dLut)
                                                        let d1 = densityExactFast(src[p + 1], flare: f1, lutPtr: dLut)
                                                        let d2 = densityExactFast(src[p + 2], flare: f2, lutPtr: dLut)
                                                        let cmy = fm.eval(d0, d1, d2)
                                                        let i0 = ICCLink.interpPtr(cmy.0 * inv4095, in0, inpNm1.0)
                                                        let i1 = ICCLink.interpPtr(cmy.1 * inv4095, in1, inpNm1.1)
                                                        let i2 = ICCLink.interpPtr(cmy.2 * inv4095, in2, inpNm1.2)
                                                        let m = Table3D.lookup4(ptr: clutPtr, n: clutN, i0, i1, i2)
                                                        dst[p] = ICCLink.interpPtr(m.0, out0, outNm1.0) * 4095.0
                                                        dst[p + 1] = ICCLink.interpPtr(m.1, out1, outNm1.1) * 4095.0
                                                        dst[p + 2] = ICCLink.interpPtr(m.2, out2, outNm1.2) * 4095.0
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
            }
            initializedCount = n3
        }
        var romm = ImageF32(rows: h, cols: w, channels: 3, data: rommData)
        ICC.adjust12bit(&romm, adj: adj)
        let outData = [UInt16](unsafeUninitializedCapacity: n3) { dstBuf, initializedCount in
            romm.data.withUnsafeBufferPointer { srcBuf in
                table.data4.withUnsafeBufferPointer { tblBuf in
                    guard let src = srcBuf.baseAddress, let tblPtr = tblBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRows(h) { y in
                        let off = y * w * 3
                        for x in 0..<w {
                            let p = off + 3 * x
                            let srgb = Table3D.lookup4(ptr: tblPtr, n: tblN, src[p] * inv4095, src[p + 1] * inv4095, src[p + 2] * inv4095)
                            dst[p] = Colour.toU16(srgb.0)
                            dst[p + 1] = Colour.toU16(srgb.1)
                            dst[p + 2] = Colour.toU16(srgb.2)
                        }
                    }
                }
            }
            initializedCount = n3
        }
        return ImageU16(rows: h, cols: w, channels: 3, data: outData)
    }
}
