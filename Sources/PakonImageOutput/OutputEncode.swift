import Foundation
import Accelerate
import CoreGraphics
import ImageIO
import Synchronization
import UniformTypeIdentifiers
import PakonImageCore

extension Output {
    static func tiff16Header(pic: Picture16, film: FilmInfo?, icc: Data?, captureDate: Date? = nil) -> Data {
        let h = pic.rows
        let w = pic.cols
        let spp: UInt16
        let photometric: UInt16
        let pixelBytes: Int
        switch pic {
        case .rgb(let im):
            spp = 3; photometric = 2; pixelBytes = im.data.count * 2
        case .grey(let p):
            spp = 1; photometric = 1; pixelBytes = p.data.count * 2
        }

        var tags: [TiffTag] = []
        tags.append((256, 4, 1, longLE(UInt32(w))))
        tags.append((257, 4, 1, longLE(UInt32(h))))
        tags.append((258, 3, UInt32(spp), shortsLE([UInt16](repeating: 16, count: Int(spp)))))
        tags.append((259, 3, 1, shortLE(1)))
        tags.append((262, 3, 1, shortLE(photometric)))
        if let name = film?.name {
            let b = asciiZ(name)
            tags.append((270, 2, UInt32(b.count), b))
        }
        let make = asciiZ("Kodak"); tags.append((271, 2, UInt32(make.count), make))
        let model = asciiZ("Pakon F-135+"); tags.append((272, 2, UInt32(model.count), model))
        tags.append((273, 4, 1, longLE(0)))
        tags.append((277, 3, 1, shortLE(spp)))
        tags.append((278, 4, 1, longLE(UInt32(h))))
        tags.append((279, 4, 1, longLE(UInt32(pixelBytes))))
        tags.append((282, 5, 1, rationalLE(72, 1)))
        tags.append((283, 5, 1, rationalLE(72, 1)))
        tags.append((284, 3, 1, shortLE(1)))
        tags.append((296, 3, 1, shortLE(2)))
        let sw = asciiZ("OpenPakon"); tags.append((305, 2, UInt32(sw.count), sw))
        if let d = captureDate {
            tags.append((306, 2, 20, asciiZ(FilmMetadata.exifDate(d))))
        }
        if let x = FilmMetadata.xmp(film: film, captureDate: captureDate) {
            tags.append((700, 1, UInt32(x.count), x))
        }
        if let icc = icc, !icc.isEmpty {
            tags.append((34675, 7, UInt32(icc.count), icc))
        }

        let exifTags = FilmMetadata.exifIfdTags(film: film, captureDate: captureDate)
        return assembleTiffHeader(tags: tags, exifTags: exifTags)
    }

    static func appendTiff16Pixels(to fh: FileHandle, pic: Picture16) throws {
        switch pic {
        case .rgb(let im):
            try im.data.withUnsafeBytes { raw in
                if !raw.isEmpty {
                    try fh.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none))
                }
            }
        case .grey(let p):
            try p.data.withUnsafeBytes { raw in
                if !raw.isEmpty {
                    try fh.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none))
                }
            }
        }
    }

    package static func tiff16Bytes(pic: Picture16, film: FilmInfo? = nil, captureDate: Date? = nil) -> Data {
        let icc: Data = switch pic {
        case .rgb: srgbIccProfile
        case .grey: grayGamma22IccProfile
        }
        return tiff16Bytes(pic: pic, film: film, icc: icc, captureDate: captureDate)
    }

    package static func tiff16BytesRaw(pic: Picture16, film: FilmInfo? = nil, captureDate: Date? = nil) -> Data {
        tiff16Bytes(pic: pic, film: film, icc: nil, captureDate: captureDate)
    }

    package static func tiff16Bytes(pic: Picture16, film: FilmInfo?, icc: Data?, captureDate: Date? = nil) -> Data {
        var out = tiff16Header(pic: pic, film: film, icc: icc, captureDate: captureDate)
        switch pic {
        case .rgb(let im):
            im.data.withUnsafeBytes { out.append(contentsOf: $0) }
        case .grey(let p):
            p.data.withUnsafeBytes { out.append(contentsOf: $0) }
        }
        return out
    }

    package static func writeTiff16(url: URL, pic: Picture16, film: FilmInfo? = nil, captureDate: Date? = nil) throws {
        let icc: Data = switch pic {
        case .rgb: srgbIccProfile
        case .grey: grayGamma22IccProfile
        }
        try writeTiff16(url: url, pic: pic, film: film, icc: icc, captureDate: captureDate)
    }

    package static func writeTiff16Raw(url: URL, pic: Picture16, film: FilmInfo? = nil, captureDate: Date? = nil) throws {
        try writeTiff16(url: url, pic: pic, film: film, icc: nil, captureDate: captureDate)
    }

    static func applyCaptureTimestamp(_ date: Date?, to url: URL) {
        guard let date = date else { return }
        try? FileManager.default.setAttributes(
            [.creationDate: date, .modificationDate: date],
            ofItemAtPath: url.path
        )
    }

    static func writeFileAtomically(url: URL, captureDate: Date? = nil, _ writer: (FileHandle) throws -> Void) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: nil) else {
            throw PakonImageError.message("\(url.path): failed to create temporary file")
        }
        do {
            let fh = try FileHandle(forWritingTo: tmp)
            do {
                try writer(fh)
                try fh.close()
            } catch {
                try? fh.close()
                throw error
            }
            if Darwin.rename(tmp.path, url.path) != 0 {
                let code = errno
                throw PakonImageError.message("\(url.path): atomic rename failed (errno \(code))")
            }
            applyCaptureTimestamp(captureDate, to: url)
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
    }

    package static func writeTiff16(url: URL, pic: Picture16, film: FilmInfo?, icc: Data?, captureDate: Date? = nil) throws {
        try writeFileAtomically(url: url, captureDate: captureDate) { fh in
            try fh.write(contentsOf: tiff16Header(pic: pic, film: film, icc: icc, captureDate: captureDate))
            try appendTiff16Pixels(to: fh, pic: pic)
        }
    }

    package static func readTiff16RGB(url: URL) throws -> ImageU16 {
        let b = try Data(contentsOf: url)
        func bad() -> Error { PakonImageError.message("\(url.path): not a 16-bit RGB TIFF written by this app") }
        func u16At(_ i: Int) -> UInt16? {
            guard i >= 0, i + 2 <= b.count else { return nil }
            return UInt16(b[i]) | (UInt16(b[i + 1]) << 8)
        }
        func u32At(_ i: Int) -> UInt32? {
            guard i >= 0, i + 4 <= b.count else { return nil }
            return UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
        }
        guard b.count >= 8, Array(b[0..<4]) == [0x49, 0x49, 0x2A, 0x00],
              let ifd = u32At(4).map(Int.init),
              let n = u16At(ifd).map(Int.init),
              ifd + 2 + 12 * n <= b.count else { throw bad() }

        var w: Int?, h: Int?, off: Int?, spp: Int?
        var compression: Int = 1
        var bpsOk = false
        var stripCount: UInt32 = 0
        var stripBytes: Int?
        var stripByteCountEntries: UInt32 = 0

        for k in 0..<n {
            let e = ifd + 2 + 12 * k
            guard let tag = u16At(e), let ty = u16At(e + 2), let cnt = u32At(e + 4), let val = u32At(e + 8) else { throw bad() }
            let val16 = u16At(e + 8) ?? 0
            switch tag {
            case 256:
                guard cnt == 1 else { throw bad() }
                w = Int(ty == 3 ? UInt32(val16) : val)
            case 257:
                guard cnt == 1 else { throw bad() }
                h = Int(ty == 3 ? UInt32(val16) : val)
            case 258:
                guard ty == 3, cnt == 3 || cnt == 1 else { throw bad() }
                if cnt == 1 {
                    bpsOk = (val16 == 16)
                } else {
                    let bpsOff = Int(val)
                    guard bpsOff >= 0, bpsOff + 6 <= b.count,
                          u16At(bpsOff) == 16, u16At(bpsOff + 2) == 16, u16At(bpsOff + 4) == 16 else {
                        throw bad()
                    }
                    bpsOk = true
                }
            case 259:
                guard cnt == 1 else { throw bad() }
                compression = Int(ty == 3 ? UInt32(val16) : val)
            case 273:
                stripCount = cnt
                off = Int(ty == 3 ? UInt32(val16) : val)
            case 277:
                guard cnt == 1 else { throw bad() }
                spp = Int(ty == 3 ? UInt32(val16) : val)
            case 279:
                stripByteCountEntries = cnt
                stripBytes = Int(ty == 3 ? UInt32(val16) : val)
            default: break
            }
        }
        guard let width = w, let height = h, width > 0, height > 0,
              let stripOff = off, stripOff >= 0,
              spp == 3, bpsOk, compression == 1, stripCount == 1 else { throw bad() }

        let (wh, ov1) = width.multipliedReportingOverflow(by: height)
        let (sampleCount, ov2) = wh.multipliedReportingOverflow(by: 3)
        let (byteCount, ov3) = sampleCount.multipliedReportingOverflow(by: 2)
        guard !ov1 && !ov2 && !ov3 else { throw bad() }
        if let sb = stripBytes {
            guard stripByteCountEntries == 1, sb >= byteCount else { throw bad() }
        }
        guard byteCount <= b.count - stripOff else { throw bad() }

        var out = ImageU16(uninitializedRows: height, cols: width, channels: 3)
        b.withUnsafeBytes { raw in
            let src = raw.baseAddress!.advanced(by: stripOff)
            _ = out.data.withUnsafeMutableBytes { dst in
                memcpy(dst.baseAddress!, src, byteCount)
            }
        }
        return out
    }

    static let densityExactLut: [Float] = {
        var lut = [Float](repeating: 0, count: 65536)
        for v in 0..<65536 {
            lut[v] = Colour.densityExact(Float(v))
        }
        return lut
    }()

    static let rawLog10Lut: [Float] = {
        let rb = Double(rawBlack)
        var lut = [Float](repeating: 0, count: 65536)
        for v in 0..<65536 {
            lut[v] = Float(log10(max(Double(v) - rb, 1.0)))
        }
        return lut
    }()

    @inline(__always)
    static func linearToProphoto(_ lIn: Float) -> UInt16 {
        let l = min(max(lIn, 0.0), 1.0)
        let s: Float = l < (1.0 / 512.0) ? 16.0 * l : pow(l, 1.0 / 1.8)
        return UInt16(min(max((s * 65535.0).rounded(), 0.0), 65535.0))
    }

    package static func nlpNegative(raw: ImageU16, negmat: Matrix3x10?, base: [Double]?) -> ImageU16 {
        let openGate: Float = 64300.0
        let openSpan: Float = 64000.0
        let baseHeadroom: Float = 0.95
        let baseOk = base.flatMap { b in (b.count >= 3 && b.prefix(3).allSatisfy { $0 > 4000.0 && $0 < 64000.0 }) ? b : nil }
        let h = raw.rows, w = raw.cols
        guard h > 0, w > 0 else { return ImageU16(rows: h, cols: w, channels: 3) }
        var out = ImageU16(uninitializedRows: h, cols: w, channels: 3)

        if let m = negmat {
            let (refRaw, scale): ([Float], Float) = baseOk.map { ([Float($0[0]), Float($0[1]), Float($0[2])], baseHeadroom) } ?? ([openGate, openGate, openGate], 1.0)
            let dRef = refRaw.map(Colour.densityExact)
            let rpdRef0 = Colour.poly(m[0], dRef[0], dRef[1], dRef[2])
            let rpdRef1 = Colour.poly(m[1], dRef[0], dRef[1], dRef[2])
            let rpdRef2 = Colour.poly(m[2], dRef[0], dRef[1], dRef[2])

            let m0 = m[0], m1 = m[1], m2 = m[2]
            let m00 = m0[0], m01 = m0[1], m02 = m0[2], m03 = m0[3], m04 = m0[4], m05 = m0[5], m06 = m0[6], m07 = m0[7], m08 = m0[8], m09 = m0[9] - rpdRef0
            let m10 = m1[0], m11 = m1[1], m12 = m1[2], m13 = m1[3], m14 = m1[4], m15 = m1[5], m16 = m1[6], m17 = m1[7], m18 = m1[8], m19 = m1[9] - rpdRef1
            let m20 = m2[0], m21 = m2[1], m22 = m2[2], m23 = m2[3], m24 = m2[4], m25 = m2[5], m26 = m2[6], m27 = m2[7], m28 = m2[8], m29 = m2[9] - rpdRef2

            let log2Scale = Float(log2(Double(scale)))
            let negLog2_10Over1000 = Float(-log2(10.0) / 1000.0)
            let invGamma: Float = 1.0 / 1.8
            let rowElems = w * 3

            raw.data.withUnsafeBufferPointer { srcBuf in
                out.data.withUnsafeMutableBufferPointer { dstBuf in
                    densityExactLut.withUnsafeBufferPointer { dLutBuf in
                        guard let src = srcBuf.baseAddress,
                              let dst = dstBuf.baseAddress,
                              let dLut = dLutBuf.baseAddress else { return }
                        parallelRowRanges(h) { yRange in
                            var expBuf = [Float](repeating: 0, count: rowElems)
                            var n32 = Int32(rowElems)
                            expBuf.withUnsafeMutableBufferPointer { eBuf in
                                guard let ePtr = eBuf.baseAddress else { return }
                                for y in yRange {
                                    let off = y * rowElems
                                    for x in 0..<w {
                                        let p = off + 3 * x
                                        let q = 3 * x
                                        let d0 = dLut[Int(src[p])]
                                        let d1 = dLut[Int(src[p + 1])]
                                        let d2 = dLut[Int(src[p + 2])]
                                        let d00 = d0 * d0
                                        let d11 = d1 * d1
                                        let d22 = d2 * d2
                                        let d01 = d0 * d1
                                        let d20 = d2 * d0
                                        let d12 = d1 * d2

                                        let p0 = m00 * d0 + m01 * d1 + m02 * d2 + m03 * d00 + m04 * d11 + m05 * d22 + m06 * d01 + m07 * d20 + m08 * d12 + m09
                                        let p1 = m10 * d0 + m11 * d1 + m12 * d2 + m13 * d00 + m14 * d11 + m15 * d22 + m16 * d01 + m17 * d20 + m18 * d12 + m19
                                        let p2 = m20 * d0 + m21 * d1 + m22 * d2 + m23 * d00 + m24 * d11 + m25 * d22 + m26 * d01 + m27 * d20 + m28 * d12 + m29

                                        let l0 = log2Scale + p0 * negLog2_10Over1000
                                        let l1 = log2Scale + p1 * negLog2_10Over1000
                                        let l2 = log2Scale + p2 * negLog2_10Over1000

                                        ePtr[q]     = l0 >= 0.0 ? 0.0 : (l0 >= -9.0 ? l0 * invGamma : max(l0 + 4.0, -30.0))
                                        ePtr[q + 1] = l1 >= 0.0 ? 0.0 : (l1 >= -9.0 ? l1 * invGamma : max(l1 + 4.0, -30.0))
                                        ePtr[q + 2] = l2 >= 0.0 ? 0.0 : (l2 >= -9.0 ? l2 * invGamma : max(l2 + 4.0, -30.0))
                                    }
                                    vvexp2f(ePtr, ePtr, &n32)
                                    let dRow = dst.advanced(by: off)
                                    for j in 0..<rowElems {
                                        let s = ePtr[j]
                                        dRow[j] = UInt16(min(max((s * 65535.0 + 0.5), 0.0), 65535.0))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else {
            let (denom, scale): ([Float], Float) = baseOk.map {
                ([Float($0[0]) - rawBlack, Float($0[1]) - rawBlack, Float($0[2]) - rawBlack], baseHeadroom)
            } ?? ([openSpan, openSpan, openSpan], 1.0)

            func buildChannelLut(_ den: Float) -> [UInt16] {
                var lut = [UInt16](repeating: 0, count: 65536)
                let invDen = scale / den
                for v in 0..<65536 {
                    let t = min(max((Float(v) - rawBlack) * invDen, 0.0), 1.0)
                    lut[v] = linearToProphoto(t)
                }
                return lut
            }
            let lut0 = buildChannelLut(denom[0])
            let lut1 = (denom[1] == denom[0]) ? lut0 : buildChannelLut(denom[1])
            let lut2 = (denom[2] == denom[0]) ? lut0 : ((denom[2] == denom[1]) ? lut1 : buildChannelLut(denom[2]))

            raw.data.withUnsafeBufferPointer { srcBuf in
                out.data.withUnsafeMutableBufferPointer { dstBuf in
                    lut0.withUnsafeBufferPointer { l0 in
                        lut1.withUnsafeBufferPointer { l1 in
                            lut2.withUnsafeBufferPointer { l2 in
                                guard let src = srcBuf.baseAddress,
                                      let dst = dstBuf.baseAddress,
                                      let p0 = l0.baseAddress,
                                      let p1 = l1.baseAddress,
                                      let p2 = l2.baseAddress else { return }
                                parallelRowRanges(h) { yRange in
                                    for y in yRange {
                                        let off = y * w * 3
                                        for x in 0..<w {
                                            let p = off + 3 * x
                                            dst[p]     = p0[Int(src[p])]
                                            dst[p + 1] = p1[Int(src[p + 1])]
                                            dst[p + 2] = p2[Int(src[p + 2])]
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    package static func writeNlpTiff16(url: URL, raw: ImageU16, negmat: Matrix3x10?, base: [Double]?, film: FilmInfo?, captureDate: Date? = nil) throws {
        let prepared = nlpNegative(raw: raw, negmat: negmat, base: base)
        try writeTiff16(url: url, pic: .rgb(prepared), film: film, icc: prophotoIccProfile, captureDate: captureDate)
    }

    static let pakonToCameraDensity: [[Double]] = [
        [0.5011, 0.1671, -0.0107],
        [0.1666, 0.4723, 0.1775],
        [-0.0184, -0.0710, 1.0227],
    ]

    static let cmPakonCamD65: [Double] = [
        1.5885, -0.3118, -0.1819,
        -0.4282, 1.3041, 0.0946,
        -0.1258, 0.2979, 0.7547,
    ]

    static let cmProphotoD65: [Double] = [
        1.4032, -0.2231, -0.1016,
        -0.5263, 1.4817, 0.0170,
        -0.0112, 0.0182, 0.9114,
    ]

    package static func pakonCameraDngPixels(raw: ImageU16, base: [Double]?, c41: Bool, redScale: Double) -> ImageU16 {
        let openSpan = 64000.0
        let baseHeadroom = 0.95
        let sr = (redScale.isFinite && redScale > 0.0) ? redScale : 1.0
        let baseOk = base.flatMap { b in (b.count >= 3 && b.prefix(3).allSatisfy { $0 > 4000.0 && $0 < 64000.0 }) ? b : nil }
        let (denom, scale): ([Double], Double) = baseOk.map {
            ([$0[0] - Double(rawBlack), $0[1] - Double(rawBlack), $0[2] - Double(rawBlack)], baseHeadroom)
        } ?? ([openSpan, openSpan, openSpan], 1.0)

        let h = raw.rows, w = raw.cols
        guard h > 0, w > 0 else { return ImageU16(rows: h, cols: w, channels: 3) }
        var out = ImageU16(uninitializedRows: h, cols: w, channels: 3)
        let rb = Double(rawBlack)

        if c41 {
            let log2_10 = log2(10.0)
            let log2Scale = log2(scale)
            let l0 = log10(denom[0])
            let l1 = log10(denom[1])
            let l2 = log10(denom[2])
            let r0 = pakonToCameraDensity[0]
            let r1 = pakonToCameraDensity[1]
            let r2 = pakonToCameraDensity[2]

            let a00 = Float(log2_10 * r0[0] * sr), a01 = Float(log2_10 * r0[1]), a02 = Float(log2_10 * r0[2])
            let a10 = Float(log2_10 * r1[0] * sr), a11 = Float(log2_10 * r1[1]), a12 = Float(log2_10 * r1[2])
            let a20 = Float(log2_10 * r2[0] * sr), a21 = Float(log2_10 * r2[1]), a22 = Float(log2_10 * r2[2])

            let b0 = Float(log2Scale - log2_10 * (r0[0] * sr * l0 + r0[1] * l1 + r0[2] * l2))
            let b1 = Float(log2Scale - log2_10 * (r1[0] * sr * l0 + r1[1] * l1 + r1[2] * l2))
            let b2 = Float(log2Scale - log2_10 * (r2[0] * sr * l0 + r2[1] * l1 + r2[2] * l2))

            let rowElems = w * 3
            raw.data.withUnsafeBufferPointer { srcBuf in
                out.data.withUnsafeMutableBufferPointer { dstBuf in
                    rawLog10Lut.withUnsafeBufferPointer { lutBuf in
                        guard let src = srcBuf.baseAddress,
                              let dst = dstBuf.baseAddress,
                              let logLut = lutBuf.baseAddress else { return }
                        parallelRowRanges(h) { yRange in
                            var expBuf = [Float](repeating: 0, count: rowElems)
                            var n32 = Int32(rowElems)
                            expBuf.withUnsafeMutableBufferPointer { eBuf in
                                guard let ePtr = eBuf.baseAddress else { return }
                                for y in yRange {
                                    let off = y * rowElems
                                    for x in 0..<w {
                                        let p = off + 3 * x
                                        let q = 3 * x
                                        let x0 = logLut[Int(src[p])]
                                        let x1 = logLut[Int(src[p + 1])]
                                        let x2 = logLut[Int(src[p + 2])]
                                        ePtr[q]     = min(max(b0 + a00 * x0 + a01 * x1 + a02 * x2, -30.0), 0.0)
                                        ePtr[q + 1] = min(max(b1 + a10 * x0 + a11 * x1 + a12 * x2, -30.0), 0.0)
                                        ePtr[q + 2] = min(max(b2 + a20 * x0 + a21 * x1 + a22 * x2, -30.0), 0.0)
                                    }
                                    vvexp2f(ePtr, ePtr, &n32)
                                    let dRow = dst.advanced(by: off)
                                    for j in 0..<rowElems {
                                        dRow[j] = UInt16(min(max(ePtr[j] * 65535.0 + 0.5, 0.0), 65535.0))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        } else {
            func buildLut(_ den: Double) -> [UInt16] {
                var lut = [UInt16](repeating: 0, count: 65536)
                let k = scale / den
                for v in 0..<65536 {
                    let t = min(max((Double(v) - rb) * k, 0.0), 1.0)
                    lut[v] = UInt16(min(max((t * 65535.0).rounded(), 0.0), 65535.0))
                }
                return lut
            }
            let lut0 = buildLut(denom[0])
            let lut1 = (denom[1] == denom[0]) ? lut0 : buildLut(denom[1])
            let lut2 = (denom[2] == denom[0]) ? lut0 : ((denom[2] == denom[1]) ? lut1 : buildLut(denom[2]))

            raw.data.withUnsafeBufferPointer { srcBuf in
                out.data.withUnsafeMutableBufferPointer { dstBuf in
                    lut0.withUnsafeBufferPointer { l0 in
                        lut1.withUnsafeBufferPointer { l1 in
                            lut2.withUnsafeBufferPointer { l2 in
                                guard let src = srcBuf.baseAddress,
                                      let dst = dstBuf.baseAddress,
                                      let p0 = l0.baseAddress,
                                      let p1 = l1.baseAddress,
                                      let p2 = l2.baseAddress else { return }
                                parallelRowRanges(h) { yRange in
                                    for y in yRange {
                                        let off = y * w * 3
                                        for x in 0..<w {
                                            let p = off + 3 * x
                                            dst[p]     = p0[Int(src[p])]
                                            dst[p + 1] = p1[Int(src[p + 1])]
                                            dst[p + 2] = p2[Int(src[p + 2])]
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    static func dngSrats(_ vals: [Double]) -> Data {
        var d = Data(capacity: vals.count * 8)
        for v in vals {
            let num = Int32((v * 10000.0).rounded()).littleEndian
            let den = Int32(10000).littleEndian
            withUnsafeBytes(of: num) { d.append(contentsOf: $0) }
            withUnsafeBytes(of: den) { d.append(contentsOf: $0) }
        }
        return d
    }

    static func dngRats(_ vals: [Double]) -> Data {
        var d = Data(capacity: vals.count * 8)
        for v in vals {
            let num = UInt32(max((v * 10000.0).rounded(), 0.0)).littleEndian
            let den = UInt32(10000).littleEndian
            withUnsafeBytes(of: num) { d.append(contentsOf: $0) }
            withUnsafeBytes(of: den) { d.append(contentsOf: $0) }
        }
        return d
    }

    static func linearDngHeader(w: Int, h: Int, c41: Bool, film: FilmInfo?, captureDate: Date? = nil) -> Data {
        let pixelBytes = w * h * 6
        let cm = c41 ? cmPakonCamD65 : cmProphotoD65
        var tags: [TiffTag] = []
        tags.append((254, 4, 1, longLE(0)))
        tags.append((256, 4, 1, longLE(UInt32(w))))
        tags.append((257, 4, 1, longLE(UInt32(h))))
        tags.append((258, 3, 3, shortsLE([16, 16, 16])))
        tags.append((259, 3, 1, shortLE(1)))
        tags.append((262, 3, 1, shortLE(34892)))
        if let name = film?.name {
            let b = asciiZ(name)
            tags.append((270, 2, UInt32(b.count), b))
        }
        let make = asciiZ("Kodak"); tags.append((271, 2, UInt32(make.count), make))
        let model = asciiZ("Pakon F-135+"); tags.append((272, 2, UInt32(model.count), model))
        tags.append((273, 4, 1, longLE(0)))
        tags.append((274, 3, 1, shortLE(1)))
        tags.append((277, 3, 1, shortLE(3)))
        tags.append((278, 4, 1, longLE(UInt32(h))))
        tags.append((279, 4, 1, longLE(UInt32(pixelBytes))))
        tags.append((284, 3, 1, shortLE(1)))
        let sw = asciiZ("OpenPakon"); tags.append((305, 2, UInt32(sw.count), sw))
        if let d = captureDate {
            tags.append((306, 2, 20, asciiZ(FilmMetadata.exifDate(d))))
        }
        tags.append((339, 3, 3, shortsLE([1, 1, 1])))
        if let x = FilmMetadata.xmp(film: film, captureDate: captureDate) {
            tags.append((700, 1, UInt32(x.count), x))
        }
        tags.append((50706, 1, 4, Data([1, 4, 0, 0])))
        tags.append((50707, 1, 4, Data([1, 1, 0, 0])))
        let ucm = asciiZ(c41 ? "Kodak Pakon F-135+" : "Kodak Pakon F-135+ (Linear)"); tags.append((50708, 2, UInt32(ucm.count), ucm))
        tags.append((50714, 4, 3, longsLE([0, 0, 0])))
        tags.append((50717, 4, 3, longsLE([65535, 65535, 65535])))
        tags.append((50718, 5, 2, dngRats([1.0, 1.0])))
        tags.append((50719, 4, 2, longsLE([0, 0])))
        tags.append((50720, 4, 2, longsLE([UInt32(w), UInt32(h)])))
        tags.append((50721, 10, 9, dngSrats(cm)))
        tags.append((50722, 10, 9, dngSrats(cm)))
        tags.append((50728, 5, 3, dngRats([1.0, 1.0, 1.0])))
        tags.append((50778, 3, 1, shortLE(17)))
        tags.append((50779, 3, 1, shortLE(21)))
        tags.append((50829, 4, 4, longsLE([0, 0, UInt32(h), UInt32(w)])))

        let exifTags = FilmMetadata.exifIfdTags(film: film, captureDate: captureDate)
        return assembleTiffHeader(tags: tags, exifTags: exifTags)
    }

    package static func linearDngBytes(raw: ImageU16, base: [Double]?, c41: Bool, redScale: Double, film: FilmInfo?, captureDate: Date? = nil) -> Data {
        let prepared = pakonCameraDngPixels(raw: raw, base: base, c41: c41, redScale: redScale)
        var out = linearDngHeader(w: prepared.cols, h: prepared.rows, c41: c41, film: film, captureDate: captureDate)
        prepared.data.withUnsafeBytes { out.append(contentsOf: $0) }
        return out
    }

    package static func writeLinearDng(url: URL, raw: ImageU16, base: [Double]?, c41: Bool, redScale: Double, film: FilmInfo?, captureDate: Date? = nil) throws {
        let prepared = pakonCameraDngPixels(raw: raw, base: base, c41: c41, redScale: redScale)
        try writeFileAtomically(url: url, captureDate: captureDate) { fh in
            try fh.write(contentsOf: linearDngHeader(w: prepared.cols, h: prepared.rows, c41: c41, film: film, captureDate: captureDate))
            try appendTiff16Pixels(to: fh, pic: .rgb(prepared))
        }
    }

    package static func pakonF135DcpBytes() -> Data {
        let hueDivs = 90, satDivs = 30, valDivs = 1
        func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
            let t = min(max((x - a) / (b - a), 0.0), 1.0)
            return t * t * (3.0 - 2.0 * t)
        }
        func angDist(_ a: Double, _ b: Double) -> Double {
            let d = (a - b + 180.0).truncatingRemainder(dividingBy: 360.0)
            return abs((d >= 0 ? d : d + 360.0) - 180.0)
        }
        var lutFloats: [Float] = []
        lutFloats.reserveCapacity(hueDivs * satDivs * valDivs * 3)
        for h in 0..<hueDivs {
            let hueDeg = Double(h) * (360.0 / Double(hueDivs))
            let dGc = angDist(hueDeg, 145.0)
            let wGc = 0.5 * (1.0 + cos(Double.pi * min(dGc / 70.0, 1.0)))
            let dMr = angDist(hueDeg, 330.0)
            let wMr = 0.5 * (1.0 + cos(Double.pi * min(dMr / 55.0, 1.0)))
            let maxCut = 0.02 + 0.22 * wGc + 0.08 * wMr
            for s in 0..<satDivs {
                let sat = Double(s) / Double(satDivs - 1)
                let satScale = Float(1.0 - maxCut * smoothstep(0.42, 1.0, sat))
                lutFloats.append(0.0)
                lutFloats.append(satScale)
                lutFloats.append(1.0)
            }
        }
        func floatsLE(_ vs: [Float]) -> Data {
            var d = Data(capacity: vs.count * 4)
            for v in vs {
                var bits = v.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { d.append(contentsOf: $0) }
            }
            return d
        }
        var tags: [TiffTag] = []
        let ucm = asciiZ("Kodak Pakon F-135+"); tags.append((50708, 2, UInt32(ucm.count), ucm))
        tags.append((50721, 10, 9, dngSrats(cmPakonCamD65)))
        tags.append((50722, 10, 9, dngSrats(cmPakonCamD65)))
        tags.append((50778, 3, 1, shortLE(17)))
        tags.append((50779, 3, 1, shortLE(21)))
        let name = asciiZ("OpenPakon Pakon F-135+"); tags.append((50936, 2, UInt32(name.count), name))
        tags.append((50940, 11, 4, floatsLE([0.0, 0.0, 1.0, 1.0])))
        tags.append((50941, 4, 1, longsLE([0])))
        let cprt = asciiZ("OpenPakon (Public Domain)"); tags.append((50942, 2, UInt32(cprt.count), cprt))
        tags.append((50981, 4, 3, longsLE([UInt32(hueDivs), UInt32(satDivs), UInt32(valDivs)])))
        tags.append((50982, 11, UInt32(lutFloats.count), floatsLE(lutFloats)))

        tags.sort { $0.tag < $1.tag }
        let ifdAt = 8
        let (entries, extra) = ifdEntries(tags, dataAt: ifdAt + ifdLen(tags.count))
        var out = Data([0x49, 0x49])
        out.append(shortLE(0x4352)) // "CR"
        out.append(longLE(UInt32(ifdAt)))
        pushIfd(&out, entries: entries)
        out.append(extra)
        return out
    }

    package static func writePakonF135Dcp(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try pakonF135DcpBytes().write(to: url, options: .atomic)
    }

    package static func writePlanarRaw(url: URL, rgb: ImageU16, captureDate: Date? = nil) throws {
        guard rgb.channels == 3 else {
            throw PakonImageError.message("\(url.path): a planar raw needs RGB, not \(rgb.channels) channels")
        }
        let h = rgb.rows, w = rgb.cols
        let planeLen = w * h
        let planes: [UInt16]
        if planeLen > 0 {
            let totalCount = planeLen * 3
            planes = [UInt16](unsafeUninitializedCapacity: totalCount) { dstBuf, initializedCount in
                rgb.data.withUnsafeBufferPointer { srcBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    let dstR = dst
                    let dstG = dst.advanced(by: planeLen)
                    let dstB = dst.advanced(by: planeLen * 2)
                    parallelRowRanges(h) { yRange in
                        for y in yRange {
                            let pxOff = y * w
                            let sOff = pxOff * 3
                            for x in 0..<w {
                                let sp = sOff + 3 * x
                                let dp = pxOff + x
                                let r = Int32(src[sp])
                                let g = Int32(src[sp + 1])
                                let b = Int32(src[sp + 2])
                                dstR[dp] = UInt16(truncatingIfNeeded: ((r > 300 ? (r &- 300) : 0) &+ 2) >> 2)
                                dstG[dp] = UInt16(truncatingIfNeeded: ((g > 300 ? (g &- 300) : 0) &+ 2) >> 2)
                                dstB[dp] = UInt16(truncatingIfNeeded: ((b > 300 ? (b &- 300) : 0) &+ 2) >> 2)
                            }
                        }
                    }
                }
                initializedCount = totalCount
            }
        } else {
            planes = []
        }
        try writeFileAtomically(url: url, captureDate: captureDate) { fh in
            try fh.write(contentsOf: longsLE([16, UInt32(w), UInt32(h), 48]))
            if !planes.isEmpty {
                try planes.withUnsafeBytes { raw in
                    try fh.write(contentsOf: Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: raw.baseAddress!), count: raw.count, deallocator: .none))
                }
            }
        }
    }

    package static func cgImage(fromRGB8 img: ImageU8) -> CGImage? {
        let h = img.rows, w = img.cols, ch = img.channels
        guard w > 0, h > 0, (ch == 1 || ch == 3) else { return nil }
        let colorSpace: CGColorSpace = ch == 1
            ? (CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) ?? CGColorSpaceCreateDeviceGray())
            : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        let bytesPerRow = w * ch
        let data = Data(img.data) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 8 * ch,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    static func encodeJpeg(cgImage cg: CGImage, quality: Int, isColour: Bool, film: FilmInfo?, captureDate: Date? = nil) throws -> Data {
        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw PakonImageError.message("failed to create JPEG destination")
        }
        let opts: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: Double(quality) / 100.0
        ]
        CGImageDestinationAddImage(dest, cg, opts as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw PakonImageError.message("JPEG encode failed")
        }

        let baseData = mutable as Data
        return injectJpegMetadata(
            baseData,
            film: film,
            icc: isColour ? srgbIccProfile : grayGamma22IccProfile,
            captureDate: captureDate
        )
    }

    package static func jpegBytes(img: ImageU8, quality: Int = 92, film: FilmInfo? = nil, captureDate: Date? = nil) throws -> Data {
        let h = img.rows, w = img.cols, ch = img.channels
        guard w > 0, h > 0, (ch == 1 || ch == 3) else {
            throw PakonImageError.message("failed to create CGImage for JPEG")
        }
        let colorSpace: CGColorSpace = ch == 1
            ? (CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) ?? CGColorSpaceCreateDeviceGray())
            : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        let bytesPerRow = w * ch
        return try img.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else {
                throw PakonImageError.message("failed to create CGImage for JPEG")
            }
            let nsData = NSData(bytesNoCopy: UnsafeMutableRawPointer(mutating: base), length: raw.count, freeWhenDone: false)
            guard let provider = CGDataProvider(data: nsData as CFData),
                  let cg = CGImage(
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bitsPerPixel: 8 * ch,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                    provider: provider,
                    decode: nil,
                    shouldInterpolate: true,
                    intent: .defaultIntent
                  ) else {
                throw PakonImageError.message("failed to create CGImage for JPEG")
            }
            return try encodeJpeg(cgImage: cg, quality: quality, isColour: ch == 3, film: film, captureDate: captureDate)
        }
    }

    static func injectJpegMetadata(_ jpeg: Data, film: FilmInfo?, icc: Data?, captureDate: Date? = nil) -> Data {
        guard jpeg.count >= 2, jpeg[0] == 0xFF, jpeg[1] == 0xD8 else { return jpeg }

        let maxAppPayload = 65_533
        let maxIccChunk = 65_519 // 65533 - 12 ("ICC_PROFILE\0") - 2 (seq, total)
        let exifPayload: Data? = FilmMetadata.exif(film: film, captureDate: captureDate).flatMap { $0.count <= maxAppPayload ? $0 : nil }
        let xmpRaw: Data? = FilmMetadata.xmp(film: film, captureDate: captureDate)
        let xmpPrefix = Data("http://ns.adobe.com/xap/1.0/\0".utf8)
        let xmpPayloadOk: Data? = xmpRaw.flatMap { (xmpPrefix.count + $0.count) <= maxAppPayload ? $0 : nil }
        let exifPrefix = Data("Exif\0\0".utf8)
        let iccPrefix = Data("ICC_PROFILE\0".utf8)
        let iccChunks: Int = icc.map { $0.isEmpty ? 0 : (($0.count + maxIccChunk - 1) / maxIccChunk) } ?? 0
        let hasIcc = (icc != nil && iccChunks > 0 && iccChunks <= 255)

        var extraLen = 0
        if let e = exifPayload { extraLen += 4 + e.count }
        if let x = xmpPayloadOk { extraLen += 4 + xmpPrefix.count + x.count }
        if hasIcc, let icc = icc { extraLen += iccChunks * (4 + iccPrefix.count + 2) + icc.count }

        var out = Data()
        out.reserveCapacity(jpeg.count + extraLen)
        out.append(contentsOf: [0xFF, 0xD8])

        func appendSegmentHeader(_ marker: UInt8, payloadCount: Int) {
            precondition(payloadCount >= 0 && payloadCount <= maxAppPayload)
            let len = UInt16(payloadCount + 2)
            out.append(0xFF)
            out.append(marker)
            out.append(UInt8(len >> 8))
            out.append(UInt8(len & 0xFF))
        }

        // Emit EXIF APP1 immediately after SOI, BEFORE JFIF APP0 (EXIF 2.31 / DCF)
        // so Apple ImageIO / Preview reads {TIFF} (Software, ImageDescription, DateTime).
        if let e = exifPayload {
            appendSegmentHeader(0xE1, payloadCount: e.count)
            out.append(e)
        }

        // Preserve JFIF APP0 if present right at byte 2
        var bodyStart = 2
        if jpeg.count >= 6 && jpeg[2] == 0xFF && jpeg[3] == 0xE0 {
            let app0Len = Int(UInt16(jpeg[4]) << 8 | UInt16(jpeg[5]))
            let end = 4 + app0Len
            if app0Len >= 2 && end <= jpeg.count {
                out.append(jpeg[2..<end])
                bodyStart = end
            }
        }

        if let x = xmpPayloadOk {
            appendSegmentHeader(0xE1, payloadCount: xmpPrefix.count + x.count)
            out.append(xmpPrefix)
            out.append(x)
        }
        if hasIcc, let icc = icc {
            for seq in 0..<iccChunks {
                let start = seq * maxIccChunk
                let end = min(start + maxIccChunk, icc.count)
                let chunkLen = end - start
                appendSegmentHeader(0xE2, payloadCount: iccPrefix.count + 2 + chunkLen)
                out.append(iccPrefix)
                out.append(UInt8(seq + 1))
                out.append(UInt8(iccChunks))
                let sIdx = icc.index(icc.startIndex, offsetBy: start)
                let eIdx = icc.index(icc.startIndex, offsetBy: end)
                out.append(icc[sIdx..<eIdx])
            }
        }

        if hasIcc || exifPayload != nil || xmpPayloadOk != nil {
            var pos = bodyStart
            while pos < jpeg.count && jpeg[pos] == 0xFF {
                var mPos = pos + 1
                while mPos < jpeg.count && jpeg[mPos] == 0xFF { mPos += 1 }
                guard mPos < jpeg.count else { break }
                let marker = jpeg[mPos]
                // Stop scanning at SOS, EOI, or stuffed zero
                if marker == 0xDA || marker == 0xD9 || marker == 0x00 {
                    break
                }
                // Standalone markers (RST0..RST7, TEM) have no length field
                if (0xD0...0xD7).contains(marker) || marker == 0x01 {
                    out.append(jpeg[pos..<(mPos + 1)])
                    pos = mPos + 1
                    continue
                }
                guard mPos + 2 < jpeg.count else { break }
                let segLen = Int(UInt16(jpeg[mPos + 1]) << 8 | UInt16(jpeg[mPos + 2]))
                let segEnd = mPos + 1 + segLen
                guard segLen >= 2 && segEnd <= jpeg.count else { break }
                let payloadStart = mPos + 3
                let isExistingIcc = hasIcc
                    && marker == 0xE2
                    && segLen >= 2 + iccPrefix.count
                    && jpeg[payloadStart..<(payloadStart + iccPrefix.count)].elementsEqual(iccPrefix)
                let isExistingExif = exifPayload != nil
                    && marker == 0xE1
                    && segLen >= 2 + exifPrefix.count
                    && jpeg[payloadStart..<(payloadStart + exifPrefix.count)].elementsEqual(exifPrefix)
                let isExistingXmp = xmpPayloadOk != nil
                    && marker == 0xE1
                    && segLen >= 2 + xmpPrefix.count
                    && jpeg[payloadStart..<(payloadStart + xmpPrefix.count)].elementsEqual(xmpPrefix)
                if !isExistingIcc && !isExistingExif && !isExistingXmp {
                    out.append(jpeg[pos..<segEnd])
                }
                pos = segEnd
            }
            out.append(jpeg[pos..<jpeg.count])
        } else {
            out.append(jpeg[bodyStart..<jpeg.count])
        }
        return out
    }

    package static func writeJpeg(url: URL, img: ImageU8, quality: Int = 92, film: FilmInfo? = nil, captureDate: Date? = nil) throws {
        let data = try jpegBytes(img: img, quality: quality, film: film, captureDate: captureDate)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        applyCaptureTimestamp(captureDate, to: url)
    }

    package static func toU8(_ pic: Picture16) -> ImageU8 {
        switch pic {
        case .rgb(let im):
            let h = im.rows, w = im.cols
            guard h > 0, w > 0 else { return ImageU8(rows: h, cols: w, channels: 3) }
            var out = ImageU8(uninitializedRows: h, cols: w, channels: 3)
            let rowLen = w * 3
            im.data.withUnsafeBufferPointer { srcBuf in
                out.data.withUnsafeMutableBufferPointer { dstBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRowRanges(h) { yRange in
                        let start = yRange.lowerBound * rowLen
                        let end = yRange.upperBound * rowLen
                        for i in start..<end {
                            dst[i] = UInt8(min((Int(src[i]) + 128) >> 8, 255))
                        }
                    }
                }
            }
            return out
        case .grey(let p):
            let h = p.rows, w = p.cols
            guard h > 0, w > 0 else { return ImageU8(rows: h, cols: w, channels: 1) }
            var out = ImageU8(uninitializedRows: h, cols: w, channels: 1)
            p.data.withUnsafeBufferPointer { srcBuf in
                out.data.withUnsafeMutableBufferPointer { dstBuf in
                    guard let src = srcBuf.baseAddress, let dst = dstBuf.baseAddress else { return }
                    parallelRowRanges(h) { yRange in
                        let start = yRange.lowerBound * w
                        let end = yRange.upperBound * w
                        for i in start..<end {
                            dst[i] = UInt8(min((Int(src[i]) + 128) >> 8, 255))
                        }
                    }
                }
            }
            return out
        }
    }

    static let srgbU16ToLinearLut: [Float] = (0..<65536).map { i in
        let s = Float(i) / 65535.0
        return s <= 0.04045 ? (s / 12.92) : pow((s + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    static func srgbToLinear(_ v: UInt16) -> Float {
        srgbU16ToLinearLut[Int(v)]
    }

    @inline(__always)
    static func linearToSrgb(_ lIn: Float) -> UInt16 {
        let l = min(max(lIn, 0.0), 1.0)
        let s = l <= 0.0031308 ? (12.92 * l) : (1.055 * pow(l, 1.0 / 2.4) - 0.055)
        return UInt16(min(max((s * 65535.0).rounded(), 0.0), 65535.0))
    }

    package static func insetPx(_ n: Int, inset: Float) -> Int {
        let clamped = min(max(inset, 0.0), 0.45)
        return min(Int((Float(n) * clamped).rounded()), max(0, n - 1) / 2)
    }

    package static func autoBlackPointWithin(_ plane: inout PlaneU16, inset: Float = 0.0) {
        let h = plane.rows, w = plane.cols
        guard h > 0, w > 0, plane.data.count == h * w else { return }
        let dy = insetPx(h, inset: inset)
        let dx = insetPx(w, inset: inset)
        let innerH = h - 2 * dy
        let innerW = w - 2 * dx
        guard innerH > 0, innerW > 0 else { return }
        let partialsState = Mutex<[[UInt64]]>([])
        plane.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            parallelRowRanges(innerH) { relRange in
                var local = [UInt64](repeating: 0, count: 65536)
                local.withUnsafeMutableBufferPointer { lBuf in
                    guard let lPtr = lBuf.baseAddress else { return }
                    for relY in relRange {
                        let off = (dy + relY) * w
                        let xStart = off + dx
                        let xEnd = off + (w - dx)
                        for i in xStart..<xEnd {
                            lPtr[Int(ptr[i])] += 1
                        }
                    }
                }
                partialsState.withLock { $0.append(local) }
            }
        }
        var partials = partialsState.withLock { $0 }
        guard !partials.isEmpty else { return }
        var hist = partials.removeFirst()
        for p in partials {
            for i in 0..<65536 { hist[i] += p[i] }
        }
        let innerCount = innerH * innerW
        let want = UInt64(Double(innerCount) * 0.001)
        var acc: UInt64 = 0
        var at: UInt16 = 0
        for i in 0..<65536 {
            acc += hist[i]
            if acc > want { at = UInt16(i); break }
        }
        let b = min(srgbToLinear(at), 0.12)
        if b <= 0.0 { return }
        let lut: [UInt16] = (0...65535).map { v in linearToSrgb((srgbToLinear(UInt16(v)) - b) / (1.0 - b)) }
        plane.data.withUnsafeMutableBufferPointer { buf in
            lut.withUnsafeBufferPointer { lBuf in
                guard let ptr = buf.baseAddress, let lPtr = lBuf.baseAddress else { return }
                parallelRowRanges(h) { yRange in
                    let start = yRange.lowerBound * w
                    let end = yRange.upperBound * w
                    for i in start..<end {
                        ptr[i] = lPtr[Int(ptr[i])]
                    }
                }
            }
        }
    }

    package static func autoBlackPointWithin(_ rgb: inout ImageU16, inset: Float = 0.0) {
        let h = rgb.rows, w = rgb.cols, ch = rgb.channels
        guard h > 0, w > 0, ch > 0, rgb.data.count == h * w * ch else { return }
        let dy = insetPx(h, inset: inset)
        let dx = insetPx(w, inset: inset)
        let innerH = h - 2 * dy
        let innerW = w - 2 * dx
        guard innerH > 0, innerW > 0 else { return }
        let rowLen = w * ch
        let partialsState = Mutex<[[UInt64]]>([])
        rgb.data.withUnsafeBufferPointer { buf in
            guard let ptr = buf.baseAddress else { return }
            parallelRowRanges(innerH) { relRange in
                var local = [UInt64](repeating: 0, count: 65536)
                local.withUnsafeMutableBufferPointer { lBuf in
                    guard let lPtr = lBuf.baseAddress else { return }
                    for relY in relRange {
                        let rowOff = (dy + relY) * rowLen
                        let xStart = rowOff + dx * ch
                        let xEnd = rowOff + (w - dx) * ch
                        for i in xStart..<xEnd {
                            lPtr[Int(ptr[i])] += 1
                        }
                    }
                }
                partialsState.withLock { $0.append(local) }
            }
        }
        var partials = partialsState.withLock { $0 }
        guard !partials.isEmpty else { return }
        var hist = partials.removeFirst()
        for p in partials {
            for i in 0..<65536 { hist[i] += p[i] }
        }
        let innerCount = innerH * innerW * ch
        let want = UInt64(Double(innerCount) * 0.001)
        var acc: UInt64 = 0
        var at: UInt16 = 0
        for i in 0..<65536 {
            acc += hist[i]
            if acc > want { at = UInt16(i); break }
        }
        let b = min(srgbToLinear(at), 0.12)
        if b <= 0.0 { return }
        let lut: [UInt16] = (0...65535).map { v in linearToSrgb((srgbToLinear(UInt16(v)) - b) / (1.0 - b)) }
        rgb.data.withUnsafeMutableBufferPointer { buf in
            lut.withUnsafeBufferPointer { lBuf in
                guard let ptr = buf.baseAddress, let lPtr = lBuf.baseAddress else { return }
                parallelRowRanges(h) { yRange in
                    let start = yRange.lowerBound * rowLen
                    let end = yRange.upperBound * rowLen
                    for i in start..<end {
                        ptr[i] = lPtr[Int(ptr[i])]
                    }
                }
            }
        }
    }


}
